import AuthenticationServices
import CoreLocation
import CryptoKit
import Foundation
import Observation
import UIKit

struct LightroomQueueEntry: Codable, Identifiable {
    let id: UUID
    let localFilename: String
    let originalFilename: String
    let byteCount: UInt64
    var status: String // pending, uploading, failed, completed
    var lastError: String?
    var retryCount: Int
    var latitude: Double?
    var longitude: Double?
    var altitude: Double?
}

struct LightroomCompletedRecord: Codable, Identifiable {
    let id: UUID
    let filename: String
    let byteCount: UInt64
    let albumName: String
    let uploadedAt: Date
}

struct LightroomAlbum: Identifiable, Hashable {
    let id: String
    let name: String
    let subtype: String
}

@Observable
@MainActor
final class LightroomSyncManager: NSObject {
    private let settings: AppSettings
    private let networkMonitor: NetworkMonitor

    var isSignedIn = false
    var isAuthenticating = false
    var connectedAccountName: String?
    var catalogId: String?
    var authError: String?

    var entries: [LightroomQueueEntry] = []
    var completedRecords: [LightroomCompletedRecord] = []
    var availableAlbums: [LightroomAlbum] = []
    var isLoadingAlbums = false
    var albumsError: String?
    var lastAlbumsSyncDate: Date?
    var isUploading = false
    var activeUploadFilename: String?
    var activeUploadProgress: Double = 0
    var uploadedCountThisSession: Int = 0
    var waitingForNetworkReason: String?

    var onLog: ((String) -> Void)?
    var onEntryUploaded: ((String) -> Void)?

    private var authSession: ASWebAuthenticationSession?
    private var uploadTask: Task<Void, Never>?
    private var fetchAlbumsGeneration: Int = 0
    private var cachedAlbumId: String?
    private var cachedAlbumName: String?

    @ObservationIgnored private let apiSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 60
        return URLSession(configuration: cfg)
    }()

    private var redirectURI: String { OAuthConfig.builtInAdobeRedirectURI }
    private var callbackScheme: String { OAuthConfig.builtInAdobeCallbackScheme }

    private let kcAccessToken = "adobe_lr_access_token"
    private let kcRefreshToken = "adobe_lr_refresh_token"
    private let kcTokenExpiry = "adobe_lr_token_expiry"
    private let kcUserName = "adobe_lr_user_name"
    private let kcAccountId = "adobe_lr_account_id"
    private let kcCatalogId = "adobe_lr_catalog_id"

    private var accountId: String?

    private let queueDirectory: URL
    private let manifestURL: URL

    var pendingCount: Int {
        entries.filter { $0.status != "completed" }.count
    }

    init(settings: AppSettings, networkMonitor: NetworkMonitor) {
        self.settings = settings
        self.networkMonitor = networkMonitor

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.queueDirectory = appSupport.appendingPathComponent("LightroomQueue", isDirectory: true)
        self.manifestURL = queueDirectory.appendingPathComponent("manifest.json")

        super.init()

        try? FileManager.default.createDirectory(at: queueDirectory, withIntermediateDirectories: true)
        loadSavedAuthState()
        loadManifest()
    }

    private func loadSavedAuthState() {
        let access = KeychainStore.load(forKey: kcAccessToken)
        let refresh = KeychainStore.load(forKey: kcRefreshToken)
        self.isSignedIn = !(access ?? "").isEmpty || !(refresh ?? "").isEmpty
        self.connectedAccountName = KeychainStore.load(forKey: kcUserName)
        self.accountId = KeychainStore.load(forKey: kcAccountId)
        self.catalogId = KeychainStore.load(forKey: kcCatalogId)
    }

    // MARK: - Adobe IMS OAuth 2.0 PKCE

    func signIn() async {
        let clientId = settings.effectiveAdobeClientID
        guard !clientId.isEmpty else {
            authError = "Credencial Adobe Lightroom não configurada."
            return
        }

        isAuthenticating = true
        authError = nil
        defer { isAuthenticating = false }

        let verifier = Self.generateCodeVerifier()
        let challenge = Self.generateCodeChallenge(for: verifier)

        var comps = URLComponents(string: "https://ims-na1.adobelogin.com/ims/authorize/v2")!
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "openid,AdobeID,lr_partner_apis,offline_access"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ]

        guard let authURL = comps.url else {
            authError = "URL de login Adobe inválida."
            return
        }

        do {
            let callbackURL: URL = try await withCheckedThrowingContinuation { cont in
                let session = ASWebAuthenticationSession(
                    url: authURL,
                    callbackURLScheme: callbackScheme
                ) { url, error in
                    if let error {
                        cont.resume(throwing: error)
                    } else if let url {
                        cont.resume(returning: url)
                    } else {
                        cont.resume(throwing: NSError(domain: "AdobeOAuth", code: -1, userInfo: [
                            NSLocalizedDescriptionKey: "Login Adobe cancelado."
                        ]))
                    }
                }
                session.presentationContextProvider = self
                session.prefersEphemeralWebBrowserSession = false
                self.authSession = session
                session.start()
            }
            self.authSession = nil

            let cbComps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)
            if let err = cbComps?.queryItems?.first(where: { $0.name == "error" })?.value {
                authError = "Adobe recusou o login: \(err)"
                return
            }
            guard let code = cbComps?.queryItems?.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
                authError = "Código de autorização Adobe não recebido."
                return
            }

            try await exchangeAuthCode(code: code, verifier: verifier, clientId: clientId)
            try await verifyAccountAndCatalog()
            onLog?("Adobe Lightroom conectado (\(connectedAccountName ?? "Conta Adobe"))")
            await fetchAlbums()
            processQueueIfPossible()
        } catch {
            self.authSession = nil
            let nsErr = error as NSError
            if nsErr.domain == ASWebAuthenticationSessionErrorDomain && nsErr.code == ASWebAuthenticationSessionError.canceledLogin.rawValue {
                return
            }
            authError = error.localizedDescription
            onLog?("Adobe Lightroom erro no login: \(error.localizedDescription)")
        }
    }

    func signOut() {
        uploadTask?.cancel()
        uploadTask = nil
        isUploading = false
        activeUploadFilename = nil
        activeUploadProgress = 0
        KeychainStore.delete(forKey: kcAccessToken)
        KeychainStore.delete(forKey: kcRefreshToken)
        KeychainStore.delete(forKey: kcTokenExpiry)
        KeychainStore.delete(forKey: kcUserName)
        KeychainStore.delete(forKey: kcAccountId)
        KeychainStore.delete(forKey: kcCatalogId)
        isSignedIn = false
        connectedAccountName = nil
        accountId = nil
        catalogId = nil
        cachedAlbumId = nil
        cachedAlbumName = nil
        availableAlbums = []
        albumsError = nil
        lastAlbumsSyncDate = nil
        authError = nil
        onLog?("Adobe Lightroom desconectado.")
    }

    private func exchangeAuthCode(code: String, verifier: String, clientId: String) async throws {
        var params = [
            "grant_type": "authorization_code",
            "client_id": clientId,
            "code": code,
            "code_verifier": verifier,
            "redirect_uri": redirectURI
        ]
        let secret = settings.effectiveAdobeClientSecret
        if !secret.isEmpty {
            params["client_secret"] = secret
        }
        try await requestToken(params: params)
    }

    private func validAccessToken(forceRefresh: Bool = false) async throws -> String {
        let now = Date().timeIntervalSince1970
        if !forceRefresh,
           let token = KeychainStore.load(forKey: kcAccessToken),
           let expiryStr = KeychainStore.load(forKey: kcTokenExpiry),
           let expiry = Double(expiryStr),
           expiry > now + 60, !token.isEmpty {
            return token
        }

        guard let refresh = KeychainStore.load(forKey: kcRefreshToken), !refresh.isEmpty else {
            throw NSError(domain: "Lightroom", code: 401, userInfo: [
                NSLocalizedDescriptionKey: "Sessão Adobe expirada. Reconecte sua conta Adobe em Ajustes → Lightroom."
            ])
        }

        let clientId = settings.effectiveAdobeClientID
        var params = [
            "grant_type": "refresh_token",
            "client_id": clientId,
            "refresh_token": refresh
        ]
        let secret = settings.effectiveAdobeClientSecret
        if !secret.isEmpty {
            params["client_secret"] = secret
        }
        try await requestToken(params: params)
        guard let fresh = KeychainStore.load(forKey: kcAccessToken), !fresh.isEmpty else {
            throw NSError(domain: "Lightroom", code: 401, userInfo: [
                NSLocalizedDescriptionKey: "Não foi possível renovar o token Adobe."
            ])
        }
        return fresh
    }

    private static let formURLEncodedAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    private static func formURLEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: formURLEncodedAllowed) ?? value
    }

    private func requestToken(params: [String: String]) async throws {
        let url = URL(string: "https://ims-na1.adobelogin.com/ims/token/v3")!
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("no-cache, no-store, max-age=0", forHTTPHeaderField: "Cache-Control")
        req.httpBody = params
            .map { "\(Self.formURLEncode($0.key))=\(Self.formURLEncode($0.value))" }
            .joined(separator: "&")
            .data(using: .utf8)

        let (data, resp) = try await apiSession.data(for: req)
        let http = resp as? HTTPURLResponse
        guard let code = http?.statusCode, (200...299).contains(code) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw NSError(domain: "Lightroom", code: http?.statusCode ?? 0, userInfo: [
                NSLocalizedDescriptionKey: "Adobe token HTTP \(http?.statusCode ?? 0): \(body.prefix(160))"
            ])
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = json["access_token"] as? String else {
            throw NSError(domain: "Lightroom", code: 0, userInfo: [
                NSLocalizedDescriptionKey: "Resposta de token Adobe inválida."
            ])
        }
        let expiresIn = (json["expires_in"] as? Double) ?? 3600
        let expiry = Date().timeIntervalSince1970 + max(120, expiresIn - 60)

        KeychainStore.save(accessToken, forKey: kcAccessToken)
        KeychainStore.save(String(expiry), forKey: kcTokenExpiry)
        if let refreshToken = json["refresh_token"] as? String, !refreshToken.isEmpty {
            KeychainStore.save(refreshToken, forKey: kcRefreshToken)
        }
        isSignedIn = true
    }

    // MARK: - Lightroom API v2 Helpers (strips Adobe's `while (1) {}` JSON prefix)

    private static func parseLightroomJSON(_ data: Data) -> [String: Any]? {
        guard var str = String(data: data, encoding: .utf8) else { return nil }
        str = str.trimmingCharacters(in: .whitespacesAndNewlines)
        if str.hasPrefix("while (1) {}") {
            str = String(str.dropFirst("while (1) {}".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let cleanData = str.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: cleanData) as? [String: Any]
    }

    private func verifyAccountAndCatalog() async throws {
        let token = try await validAccessToken()
        let apiKey = settings.effectiveAdobeClientID

        // 1. Verify active Lightroom subscription
        var accReq = URLRequest(url: URL(string: "https://lr.adobe.io/v2/account")!, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        accReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        accReq.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        accReq.setValue("no-cache, no-store, max-age=0", forHTTPHeaderField: "Cache-Control")
        accReq.setValue("no-cache", forHTTPHeaderField: "Pragma")
        let (accData, accResp) = try await apiSession.data(for: accReq)
        if let http = accResp as? HTTPURLResponse, (200...299).contains(http.statusCode),
           let json = Self.parseLightroomJSON(accData) {
            let name = (json["full_name"] as? String) ?? (json["email"] as? String) ?? "Conta Adobe"
            self.connectedAccountName = name
            KeychainStore.save(name, forKey: kcUserName)
            if let accId = json["id"] as? String, !accId.isEmpty {
                self.accountId = accId
                KeychainStore.save(accId, forKey: kcAccountId)
            }
            if let ent = json["entitlement"] as? [String: Any],
               let status = ent["status"] as? String,
               status != "subscriber" && status != "trial" {
                throw NSError(domain: "Lightroom", code: 403, userInfo: [
                    NSLocalizedDescriptionKey: "Assinatura Adobe Lightroom Cloud não ativa (status: \(status))."
                ])
            }
        }

        // 2. Fetch catalog ID
        var catReq = URLRequest(url: URL(string: "https://lr.adobe.io/v2/catalog")!, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        catReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        catReq.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        catReq.setValue("no-cache, no-store, max-age=0", forHTTPHeaderField: "Cache-Control")
        catReq.setValue("no-cache", forHTTPHeaderField: "Pragma")
        let (catData, catResp) = try await apiSession.data(for: catReq)
        guard let http = catResp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let catJson = Self.parseLightroomJSON(catData),
              let cid = catJson["id"] as? String, !cid.isEmpty else {
            let body = String(data: catData, encoding: .utf8) ?? ""
            throw NSError(domain: "Lightroom", code: (catResp as? HTTPURLResponse)?.statusCode ?? 0, userInfo: [
                NSLocalizedDescriptionKey: "Catálogo Lightroom não encontrado. Abra o Adobe Lightroom oficial uma vez para inicializar sua nuvem. (\(body.prefix(100)))"
            ])
        }
        self.catalogId = cid
        KeychainStore.save(cid, forKey: kcCatalogId)
    }

    // MARK: - Queue & Upload Pipeline

    @discardableResult
    func enqueueFile(from sourceURL: URL, originalFilename: String, byteCount: UInt64, location: CLLocation? = nil) -> URL? {
        let localName = "\(UUID().uuidString)_\(originalFilename)"
        let dstURL = queueDirectory.appendingPathComponent(localName)
        do {
            try FileManager.default.createDirectory(at: queueDirectory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: sourceURL, to: dstURL)
            let entry = LightroomQueueEntry(
                id: UUID(),
                localFilename: localName,
                originalFilename: originalFilename,
                byteCount: byteCount,
                status: "pending",
                lastError: nil,
                retryCount: 0,
                latitude: location?.coordinate.latitude,
                longitude: location?.coordinate.longitude,
                altitude: location?.altitude
            )
            entries.append(entry)
            saveManifest()
            let gpsTag = location != nil ? " (com GPS)" : ""
            onLog?("Lightroom: \(originalFilename)\(gpsTag) adicionado à fila")
            processQueueIfPossible()
            return dstURL
        } catch {
            onLog?("Lightroom erro ao enfileirar \(originalFilename): \(error.localizedDescription)")
            return nil
        }
    }

    func handleNetworkOrPolicyChange() {
        processQueueIfPossible()
    }

    func retryFailedAndProcess(forceNetwork: Bool = false) {
        for idx in entries.indices where entries[idx].status == "failed" {
            entries[idx].status = "pending"
            entries[idx].retryCount = 0
            entries[idx].lastError = nil
        }
        saveManifest()
        processQueueIfPossible(forceNetwork: forceNetwork)
    }

    func processQueueIfPossible(forceNetwork: Bool = false) {
        guard isSignedIn else { return }
        guard uploadTask == nil else { return }
        guard entries.contains(where: { $0.status == "pending" }) else {
            waitingForNetworkReason = nil
            return
        }

        if !forceNetwork, let reason = networkBlockReason() {
            waitingForNetworkReason = reason
            return
        }
        waitingForNetworkReason = nil

        uploadTask = Task { [weak self] in
            guard let self else { return }
            await self.runUploadLoop(forceNetwork: forceNetwork)
            self.uploadTask = nil
        }
    }

    private func networkBlockReason() -> String? {
        switch settings.googleDriveNetworkPolicy {
        case .wifiOnly:
            return networkMonitor.isConnectedToWiFi ? nil : "Aguardando Wi-Fi"
        case .cellularOnly:
            return networkMonitor.isConnectedToCellular ? nil : "Aguardando 5G/4G"
        case .wifiAndCellular:
            return (networkMonitor.isConnectedToWiFi || networkMonitor.isConnectedToCellular) ? nil : "Sem internet"
        }
    }

    private func runUploadLoop(forceNetwork: Bool) async {
        isUploading = true
        defer {
            isUploading = false
            activeUploadFilename = nil
            activeUploadProgress = 0
        }

        while !Task.isCancelled {
            if !forceNetwork, let reason = networkBlockReason() {
                waitingForNetworkReason = reason
                break
            }
            guard let idx = entries.firstIndex(where: { $0.status == "pending" }) else { break }
            let entry = entries[idx]
            entries[idx].status = "uploading"
            activeUploadFilename = entry.originalFilename
            activeUploadProgress = 0.05

            let fileURL = queueDirectory.appendingPathComponent(entry.localFilename)
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                entries.remove(at: idx)
                saveManifest()
                continue
            }

            do {
                try await uploadAssetToLightroom(
                    fileURL: fileURL,
                    originalFilename: entry.originalFilename,
                    latitude: entry.latitude,
                    longitude: entry.longitude,
                    altitude: entry.altitude
                )
                try? FileManager.default.removeItem(at: fileURL)
                entries.removeAll { $0.id == entry.id }
                uploadedCountThisSession += 1
                let album = settings.lightroomAlbumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "CanonDrop" : settings.lightroomAlbumName
                completedRecords.insert(
                    LightroomCompletedRecord(
                        id: UUID(),
                        filename: entry.originalFilename,
                        byteCount: entry.byteCount,
                        albumName: album,
                        uploadedAt: Date()
                    ),
                    at: 0
                )
                if completedRecords.count > 50 { completedRecords.removeLast(completedRecords.count - 50) }
                saveManifest()
                onLog?("Lightroom Cloud: \(entry.originalFilename) enviado com sucesso!")
                onEntryUploaded?(entry.originalFilename)
            } catch {
                if let currentIdx = entries.firstIndex(where: { $0.id == entry.id }) {
                    entries[currentIdx].retryCount += 1
                    entries[currentIdx].lastError = error.localizedDescription
                    entries[currentIdx].status = entries[currentIdx].retryCount >= 3 ? "failed" : "pending"
                    saveManifest()
                }
                onLog?("Lightroom erro ao enviar \(entry.originalFilename): \(error.localizedDescription)")
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func uploadAssetToLightroom(
        fileURL: URL,
        originalFilename: String,
        latitude: Double?,
        longitude: Double?,
        altitude: Double?
    ) async throws {
        let token = try await validAccessToken()
        let apiKey = settings.effectiveAdobeClientID
        if catalogId == nil || accountId == nil {
            try await verifyAccountAndCatalog()
        }
        guard let cid = catalogId else {
            throw NSError(domain: "Lightroom", code: 0, userInfo: [NSLocalizedDescriptionKey: "Catálogo Lightroom indisponível."])
        }

        let assetId = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let ext = (originalFilename as NSString).pathExtension.lowercased()
        let isVideo = ["mp4", "mov", "m4v", "crm"].contains(ext)
        let nowIso = ISO8601DateFormatter().string(from: Date())
        let captureDate = String(nowIso.prefix(19))

        // Step 1: Create Asset metadata record (include GPS location when available, with automatic fallback)
        let metaURL = URL(string: "https://lr.adobe.io/v2/catalogs/\(cid)/assets/\(assetId)")!
        var importSource: [String: Any] = [
            "fileName": originalFilename,
            "importedOnDevice": "CanonDrop iOS",
            "importTimestamp": nowIso
        ]
        if let accId = accountId, !accId.isEmpty {
            importSource["importedBy"] = accId
        }

        var locationDict: [String: Any]?
        if let lat = latitude, let lon = longitude {
            var loc: [String: Any] = [
                "latitude": lat,
                "longitude": lon
            ]
            if let alt = altitude, alt.isFinite {
                loc["altitude"] = alt
            }
            locationDict = loc
        }

        func sendCreateAsset(includeLocation: Bool) async throws -> (Int, Data) {
            var payload: [String: Any] = [
                "captureDate": captureDate,
                "userCreated": nowIso,
                "userUpdated": nowIso,
                "importSource": importSource
            ]
            if includeLocation, let locationDict {
                payload["location"] = locationDict
            }
            var metaReq = URLRequest(url: metaURL)
            metaReq.httpMethod = "PUT"
            metaReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            metaReq.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
            metaReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            metaReq.httpBody = try JSONSerialization.data(withJSONObject: [
                "subtype": isVideo ? "video" : "image",
                "payload": payload
            ])
            let (data, resp) = try await URLSession.shared.data(for: metaReq)
            return ((resp as? HTTPURLResponse)?.statusCode ?? 0, data)
        }

        var (mCode, metaRespData) = try await sendCreateAsset(includeLocation: locationDict != nil)
        if mCode == 400 && locationDict != nil {
            let errPreview = String(data: metaRespData, encoding: .utf8)?.prefix(120) ?? ""
            onLog?("Lightroom: retry criar asset sem location no PUT (\(errPreview))")
            (mCode, metaRespData) = try await sendCreateAsset(includeLocation: false)
        }
        guard (200...299).contains(mCode) else {
            let body = String(data: metaRespData, encoding: .utf8) ?? ""
            throw NSError(domain: "Lightroom", code: mCode, userInfo: [
                NSLocalizedDescriptionKey: "Criar asset HTTP \(mCode): \(body.prefix(140))"
            ])
        }
        activeUploadProgress = 0.25

        // Step 2: Upload Master binary (chunked if > 64 MB, single PUT otherwise)
        let masterURL = URL(string: "https://lr.adobe.io/v2/catalogs/\(cid)/assets/\(assetId)/master")!
        let fileData = try Data(contentsOf: fileURL, options: .mappedIfSafe)
        var putReq = URLRequest(url: masterURL)
        putReq.httpMethod = "PUT"
        putReq.timeoutInterval = 180
        putReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        putReq.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        putReq.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (upData, upResp) = try await URLSession.shared.upload(for: putReq, from: fileData)
        guard let uCode = (upResp as? HTTPURLResponse)?.statusCode, (200...299).contains(uCode) else {
            let body = String(data: upData, encoding: .utf8) ?? ""
            throw NSError(domain: "Lightroom", code: (upResp as? HTTPURLResponse)?.statusCode ?? 0, userInfo: [
                NSLocalizedDescriptionKey: "Upload master HTTP \((upResp as? HTTPURLResponse)?.statusCode ?? 0): \(body.prefix(140))"
            ])
        }
        activeUploadProgress = 0.85

        // Step 2.5: Ensure GPS location is applied on Lightroom asset metadata after master ingestion
        if let locationDict {
            var locReq = URLRequest(url: metaURL)
            locReq.httpMethod = "POST"
            locReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            locReq.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
            locReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            locReq.httpBody = try? JSONSerialization.data(withJSONObject: [
                "payload": [
                    "location": locationDict
                ]
            ])
            if let (locData, locResp) = try? await URLSession.shared.data(for: locReq),
               let lCode = (locResp as? HTTPURLResponse)?.statusCode {
                if (200...299).contains(lCode) {
                    onLog?("Lightroom: GPS gravado em \(originalFilename)")
                } else {
                    let body = String(data: locData, encoding: .utf8) ?? ""
                    onLog?("Lightroom aviso GPS POST HTTP \(lCode): \(body.prefix(120))")
                }
            }
        }
        activeUploadProgress = 0.90

        // Step 3: Add asset to user's Lightroom album
        let targetAlbum = settings.lightroomAlbumName.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedAlbumId = settings.lightroomAlbumId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !savedAlbumId.isEmpty || !targetAlbum.isEmpty {
            let resolvedAlbumId: String?
            if !savedAlbumId.isEmpty {
                resolvedAlbumId = savedAlbumId
            } else {
                resolvedAlbumId = try? await ensureAlbum(catalogId: cid, name: targetAlbum, token: token, apiKey: apiKey)
            }
            if let albumId = resolvedAlbumId {
                let addURL = URL(string: "https://lr.adobe.io/v2/catalogs/\(cid)/albums/\(albumId)/assets")!
                var addReq = URLRequest(url: addURL)
                addReq.httpMethod = "PUT"
                addReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                addReq.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
                addReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
                addReq.httpBody = try JSONSerialization.data(withJSONObject: [
                    "resources": [["id": assetId]]
                ])
                let (addData, addResp) = try await URLSession.shared.data(for: addReq)
                if let addCode = (addResp as? HTTPURLResponse)?.statusCode {
                    if (200...299).contains(addCode) {
                        onLog?("Lightroom: \(originalFilename) adicionado ao álbum '\(targetAlbum)'")
                    } else {
                        let body = String(data: addData, encoding: .utf8) ?? ""
                        onLog?("Lightroom aviso ao adicionar no álbum '\(targetAlbum)' HTTP \(addCode): \(body.prefix(140))")
                    }
                }
            }
        }
        activeUploadProgress = 1.0
    }

    private enum AlbumsFetchError: Error {
        case unauthorized
    }

    func fetchAlbums() async {
        guard isSignedIn else { return }
        fetchAlbumsGeneration += 1
        let gen = fetchAlbumsGeneration
        isLoadingAlbums = true
        albumsError = nil
        cachedAlbumId = nil
        cachedAlbumName = nil
        defer {
            if fetchAlbumsGeneration == gen {
                isLoadingAlbums = false
            }
        }

        do {
            var token = try await validAccessToken()
            let apiKey = settings.effectiveAdobeClientID
            if catalogId == nil {
                try await verifyAccountAndCatalog()
            }
            guard let cid = catalogId else {
                if fetchAlbumsGeneration == gen {
                    albumsError = "Catálogo Lightroom indisponível."
                }
                return
            }

            let unique: [LightroomAlbum]
            do {
                unique = try await performAlbumsFetch(catalogId: cid, token: token, apiKey: apiKey)
            } catch AlbumsFetchError.unauthorized {
                // Token may have been revoked or expired early — force-refresh and retry once
                token = try await validAccessToken(forceRefresh: true)
                unique = try await performAlbumsFetch(catalogId: cid, token: token, apiKey: apiKey)
            }

            guard fetchAlbumsGeneration == gen else { return }
            self.availableAlbums = unique
            self.lastAlbumsSyncDate = Date()
            self.albumsError = nil
            onLog?("Lightroom: \(unique.count) álbum(ns) sincronizado(s)")
        } catch {
            guard fetchAlbumsGeneration == gen else { return }
            albumsError = error.localizedDescription
            onLog?("Lightroom erro ao listar álbuns: \(error.localizedDescription)")
        }
    }

    private func performAlbumsFetch(catalogId cid: String, token: String, apiKey: String) async throws -> [LightroomAlbum] {
        var collected: [LightroomAlbum] = []
        var visitedURLs = Set<String>()
        var nextPath: String? = "https://lr.adobe.io/v2/catalogs/\(cid)/albums?subtype=collection&limit=100"
        var pages = 0

        while let urlStr = nextPath, let url = URL(string: urlStr), pages < 20 {
            guard visitedURLs.insert(urlStr).inserted else { break }
            pages += 1
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
            req.httpMethod = "GET"
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
            req.setValue("no-cache, no-store, max-age=0", forHTTPHeaderField: "Cache-Control")
            req.setValue("no-cache", forHTTPHeaderField: "Pragma")
            URLCache.shared.removeCachedResponse(for: req)

            let (data, resp) = try await apiSession.data(for: req)
            let statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if statusCode == 401 {
                throw AlbumsFetchError.unauthorized
            }
            guard (200...299).contains(statusCode) else {
                let body = String(data: data, encoding: .utf8) ?? ""
                throw NSError(domain: "Lightroom", code: statusCode, userInfo: [
                    NSLocalizedDescriptionKey: "Erro ao buscar álbuns HTTP \(statusCode): \(body.prefix(100))"
                ])
            }
            guard let json = Self.parseLightroomJSON(data) else { break }
            if let resources = json["resources"] as? [[String: Any]] {
                for res in resources {
                    if (res["deleted"] as? Bool) == true { continue }
                    guard let id = res["id"] as? String, !id.isEmpty,
                          let payload = res["payload"] as? [String: Any],
                          (payload["deleted"] as? Bool) != true,
                          let name = (payload["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !name.isEmpty else { continue }
                    let subtype = (res["subtype"] as? String) ?? "collection"
                    collected.append(LightroomAlbum(id: id, name: name, subtype: subtype))
                }
            }
            if let links = json["links"] as? [String: Any],
               let next = links["next"] as? [String: Any],
               let href = (next["href"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !href.isEmpty {
                let baseStr = (json["base"] as? String) ?? "https://lr.adobe.io/v2/catalogs/\(cid)/"
                if href.hasPrefix("http") {
                    nextPath = href
                } else if let baseURL = URL(string: baseStr),
                          let resolved = URL(string: href, relativeTo: baseURL)?.absoluteURL {
                    nextPath = resolved.absoluteString
                } else {
                    nextPath = baseStr.hasSuffix("/") ? (baseStr + href) : (baseStr + "/" + href)
                }
            } else {
                nextPath = nil
            }
        }

        var seen = Set<String>()
        return collected
            .filter { seen.insert($0.id).inserted }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func ensureAlbum(catalogId: String, name: String, token: String, apiKey: String) async throws -> String {
        if cachedAlbumName == name, let id = cachedAlbumId {
            return id
        }
        // Check existing albums
        let listURL = URL(string: "https://lr.adobe.io/v2/catalogs/\(catalogId)/albums?subtype=collection")!
        var listReq = URLRequest(url: listURL)
        listReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        listReq.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        if let (data, resp) = try? await URLSession.shared.data(for: listReq),
           let code = (resp as? HTTPURLResponse)?.statusCode, (200...299).contains(code),
           let json = Self.parseLightroomJSON(data),
           let resources = json["resources"] as? [[String: Any]] {
            for res in resources {
                if let payload = res["payload"] as? [String: Any],
                   let existingName = payload["name"] as? String,
                   existingName.caseInsensitiveCompare(name) == .orderedSame,
                   let id = res["id"] as? String {
                    cachedAlbumId = id
                    cachedAlbumName = name
                    return id
                }
            }
        }

        // Create album
        let newAlbumId = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let createURL = URL(string: "https://lr.adobe.io/v2/catalogs/\(catalogId)/albums/\(newAlbumId)")!
        var createReq = URLRequest(url: createURL)
        createReq.httpMethod = "PUT"
        createReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        createReq.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        createReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let nowIso = ISO8601DateFormatter().string(from: Date())
        let createBody: [String: Any] = [
            "subtype": "collection",
            "serviceId": apiKey,
            "payload": [
                "name": name,
                "userCreated": nowIso,
                "userUpdated": nowIso
            ]
        ]
        createReq.httpBody = try JSONSerialization.data(withJSONObject: createBody)
        let (cData, cResp) = try await URLSession.shared.data(for: createReq)
        if let code = (cResp as? HTTPURLResponse)?.statusCode, !(200...299).contains(code) {
            let body = String(data: cData, encoding: .utf8) ?? ""
            onLog?("Lightroom aviso ao criar álbum '\(name)' HTTP \(code): \(body.prefix(120))")
        }
        cachedAlbumId = newAlbumId
        cachedAlbumName = name
        return newAlbumId
    }

    private func loadManifest() {
        guard let data = try? Data(contentsOf: manifestURL),
              let decoded = try? JSONDecoder().decode([LightroomQueueEntry].self, from: data) else { return }
        entries = decoded.map {
            var e = $0
            if e.status == "uploading" || (e.status == "failed" && (e.lastError?.contains("importedBy") == true)) {
                e.status = "pending"
                e.retryCount = 0
                e.lastError = nil
            }
            return e
        }
    }

    private func saveManifest() {
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: manifestURL, options: .atomic)
        }
    }

    private static func generateCodeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func generateCodeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

extension LightroomSyncManager: ASWebAuthenticationPresentationContextProviding {
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }
                .first(where: { $0.isKeyWindow }) ?? ASPresentationAnchor()
        }
    }
}
