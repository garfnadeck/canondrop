import AuthenticationServices
import CryptoKit
import Foundation
import Observation
import UIKit

enum DriveUploadStatus: String, Codable {
    case pending
    case uploading
    case failed
    case completed
}

struct DriveQueueEntry: Identifiable, Codable, Equatable {
    let id: UUID
    let localFilename: String
    let originalFilename: String
    let dateFolder: String
    let byteCount: UInt64
    let createdAt: Date
    var status: DriveUploadStatus
    var lastError: String?
    var retryCount: Int
}

struct DriveCompletedRecord: Identifiable, Codable, Equatable {
    let id: UUID
    let filename: String
    let byteCount: UInt64
    let driveFolderPath: String
    let uploadedAt: Date
}

@Observable
@MainActor
final class GoogleDriveSyncManager: NSObject {
    private let settings: AppSettings
    private let networkMonitor: NetworkMonitor
    private let queueDirectory: URL
    private let manifestURL: URL

    var isSignedIn: Bool = false
    var connectedEmail: String?
    var isAuthenticating: Bool = false
    var authError: String?

    var queuedEntries: [DriveQueueEntry] = []
    var completedRecords: [DriveCompletedRecord] = []
    var isUploading: Bool = false
    var activeUploadFilename: String?
    var activeUploadProgress: Double = 0
    var uploadedCountThisSession: Int = 0

    var targetFolderDisplayPath: String {
        let root = settings.googleDriveFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "CanonDrop"
            : settings.googleDriveFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        return settings.googleDriveOrganizeByDate ? "Meu Drive / \(root) / AAAA-MM-DD" : "Meu Drive / \(root)"
    }

    var onLog: ((String) -> Void)?
    var onEntryUploaded: ((String) -> Void)?

    private var accessToken: String?
    private var tokenExpirationDate: Date = .distantPast
    private var refreshToken: String?

    private var cachedRootFolderName: String?
    private var cachedRootFolderID: String?
    private var cachedDateFolders: [String: String] = [:]

    private var authSession: ASWebAuthenticationSession?
    private var uploadTask: Task<Void, Never>?

    var pendingCount: Int {
        queuedEntries.filter { $0.status != .completed }.count
    }

    var isNetworkAllowedNow: Bool {
        switch settings.googleDriveNetworkPolicy {
        case .wifiOnly:
            return networkMonitor.isConnectedToWiFi
        case .cellularOnly:
            return networkMonitor.isConnectedToCellular
        case .wifiAndCellular:
            return networkMonitor.hasInternet
        }
    }

    var waitingForNetworkReason: String? {
        guard !isNetworkAllowedNow else { return nil }
        switch settings.googleDriveNetworkPolicy {
        case .wifiOnly:
            return "Aguardando Wi-Fi"
        case .cellularOnly:
            return "Aguardando 5G/4G"
        case .wifiAndCellular:
            return "Sem conexão com a internet"
        }
    }

    init(settings: AppSettings, networkMonitor: NetworkMonitor) {
        self.settings = settings
        self.networkMonitor = networkMonitor
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.queueDirectory = docs.appendingPathComponent("DriveQueue", isDirectory: true)
        self.manifestURL = queueDirectory.appendingPathComponent("queue.json")
        super.init()

        try? FileManager.default.createDirectory(at: queueDirectory, withIntermediateDirectories: true)
        loadStoredCredentials()
        loadManifest()
    }

    // MARK: - Credentials & OAuth2 (PKCE)

    private func loadStoredCredentials() {
        self.refreshToken = KeychainStore.load(forKey: "google_refresh_token")
        self.accessToken = KeychainStore.load(forKey: "google_access_token")
        self.connectedEmail = KeychainStore.load(forKey: "google_user_email")
        if let expStr = KeychainStore.load(forKey: "google_token_expiry"),
           let exp = Double(expStr) {
            self.tokenExpirationDate = Date(timeIntervalSince1970: exp)
        }
        self.isSignedIn = (refreshToken != nil && !(refreshToken?.isEmpty ?? true))
    }

    func signOut() {
        uploadTask?.cancel()
        uploadTask = nil
        isUploading = false
        activeUploadFilename = nil
        activeUploadProgress = 0

        KeychainStore.delete(forKey: "google_refresh_token")
        KeychainStore.delete(forKey: "google_access_token")
        KeychainStore.delete(forKey: "google_token_expiry")
        KeychainStore.delete(forKey: "google_user_email")

        refreshToken = nil
        accessToken = nil
        connectedEmail = nil
        tokenExpirationDate = .distantPast
        cachedRootFolderID = nil
        cachedDateFolders.removeAll()
        isSignedIn = false
        onLog?("Conta Google desconectada")
    }

    static func reversedScheme(from clientID: String) -> String? {
        let trimmed = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(".apps.googleusercontent.com") else { return nil }
        let prefix = trimmed.replacingOccurrences(of: ".apps.googleusercontent.com", with: "")
        guard !prefix.isEmpty else { return nil }
        return "com.googleusercontent.apps.\(prefix)"
    }

    func signIn() {
        authError = nil
        let rawClientID = settings.googleClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientID = rawClientID.isEmpty ? AppSettings.defaultGoogleClientID : rawClientID
        guard let callbackScheme = Self.reversedScheme(from: clientID) else {
            authError = "Client ID inválido. Ele deve terminar com .apps.googleusercontent.com"
            return
        }

        let redirectURI = "\(callbackScheme):/oauth2redirect"
        let codeVerifier = Self.generateCodeVerifier()
        let codeChallenge = Self.generateCodeChallenge(from: codeVerifier)

        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "https://www.googleapis.com/auth/drive.file https://www.googleapis.com/auth/userinfo.email"),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent")
        ]

        guard let authURL = components.url else {
            authError = "Não foi possível montar URL de autenticação."
            return
        }

        isAuthenticating = true
        let session = ASWebAuthenticationSession(url: authURL, callbackURLScheme: callbackScheme) { [weak self] callbackURL, error in
            Task { @MainActor in
                guard let self else { return }
                self.authSession = nil

                if let error {
                    self.isAuthenticating = false
                    if (error as NSError).code != ASWebAuthenticationSessionError.canceledLogin.rawValue {
                        self.authError = error.localizedDescription
                    }
                    return
                }

                guard let callbackURL,
                      let comps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
                      let code = comps.queryItems?.first(where: { $0.name == "code" })?.value else {
                    self.isAuthenticating = false
                    self.authError = "Código de autorização não retornado pelo Google."
                    return
                }

                await self.exchangeCodeForTokens(
                    code: code,
                    clientID: clientID,
                    redirectURI: redirectURI,
                    codeVerifier: codeVerifier
                )
            }
        }
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = false
        self.authSession = session
        session.start()
    }

    private func exchangeCodeForTokens(
        code: String,
        clientID: String,
        redirectURI: String,
        codeVerifier: String
    ) async {
        defer { isAuthenticating = false }

        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let params: [String: String] = [
            "client_id": clientID,
            "code": code,
            "code_verifier": codeVerifier,
            "redirect_uri": redirectURI,
            "grant_type": "authorization_code"
        ]
        request.httpBody = Self.formEncode(params)

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                let body = String(data: data, encoding: .utf8) ?? ""
                authError = "Erro ao autenticar no Google: \(body)"
                return
            }

            struct TokenResponse: Decodable {
                let access_token: String
                let expires_in: Int
                let refresh_token: String?
            }

            let decoded = try JSONDecoder().decode(TokenResponse.self, from: data)
            self.accessToken = decoded.access_token
            self.tokenExpirationDate = Date().addingTimeInterval(TimeInterval(decoded.expires_in - 60))
            KeychainStore.save(decoded.access_token, forKey: "google_access_token")
            KeychainStore.save(String(self.tokenExpirationDate.timeIntervalSince1970), forKey: "google_token_expiry")

            if let refresh = decoded.refresh_token, !refresh.isEmpty {
                self.refreshToken = refresh
                KeychainStore.save(refresh, forKey: "google_refresh_token")
            }

            self.isSignedIn = true
            await fetchConnectedEmail()
            onLog?("Google Drive conectado (\(connectedEmail ?? "conta Google"))")
            processQueueIfPossible()
        } catch {
            authError = "Falha na troca de token: \(error.localizedDescription)"
        }
    }

    private func fetchConnectedEmail() async {
        guard let token = try? await validAccessToken() else { return }
        var req = URLRequest(url: URL(string: "https://www.googleapis.com/oauth2/v2/userinfo")!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let (data, _) = try? await URLSession.shared.data(for: req),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let email = json["email"] as? String {
            self.connectedEmail = email
            KeychainStore.save(email, forKey: "google_user_email")
        }
    }

    private func validAccessToken() async throws -> String {
        if let token = accessToken, Date() < tokenExpirationDate {
            return token
        }

        guard let refreshToken, !refreshToken.isEmpty else {
            throw NSError(domain: "CanonDrop.Drive", code: 401, userInfo: [NSLocalizedDescriptionKey: "Conta Google não conectada."])
        }

        let rawClientID = settings.googleClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientID = rawClientID.isEmpty ? AppSettings.defaultGoogleClientID : rawClientID
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formEncode([
            "client_id": clientID,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token"
        ])

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw NSError(domain: "CanonDrop.Drive", code: 401, userInfo: [NSLocalizedDescriptionKey: "Falha ao renovar token Google: \(body)"])
        }

        struct RefreshResponse: Decodable {
            let access_token: String
            let expires_in: Int
        }
        let decoded = try JSONDecoder().decode(RefreshResponse.self, from: data)
        self.accessToken = decoded.access_token
        self.tokenExpirationDate = Date().addingTimeInterval(TimeInterval(decoded.expires_in - 60))
        KeychainStore.save(decoded.access_token, forKey: "google_access_token")
        KeychainStore.save(String(self.tokenExpirationDate.timeIntervalSince1970), forKey: "google_token_expiry")
        return decoded.access_token
    }

    // MARK: - Persistent Upload Queue

    func enqueueFile(from sourceURL: URL, originalFilename: String, byteCount: UInt64) -> URL? {
        try? FileManager.default.createDirectory(at: queueDirectory, withIntermediateDirectories: true)
        let entryID = UUID()
        let localFilename = "\(entryID.uuidString)_\(originalFilename)"
        let destinationURL = queueDirectory.appendingPathComponent(localFilename)

        do {
            try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd"
            let dateFolder = formatter.string(from: Date())

            let entry = DriveQueueEntry(
                id: entryID,
                localFilename: localFilename,
                originalFilename: originalFilename,
                dateFolder: dateFolder,
                byteCount: byteCount,
                createdAt: Date(),
                status: .pending,
                lastError: nil,
                retryCount: 0
            )
            queuedEntries.append(entry)
            saveManifest()

            if isSignedIn {
                processQueueIfPossible()
            } else {
                onLog?("Google Drive: \(originalFilename) salvo na fila (conecte sua conta Google nos Ajustes para subir)")
            }
            return destinationURL
        } catch {
            onLog?("Erro ao enfileirar \(originalFilename) para Google Drive: \(error.localizedDescription)")
            return nil
        }
    }

    func localURL(for entry: DriveQueueEntry) -> URL {
        queueDirectory.appendingPathComponent(entry.localFilename)
    }

    func pendingFileURLs() -> [URL] {
        queuedEntries
            .filter { $0.status != .completed }
            .map { localURL(for: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func retryFailedAndProcess(forceNetwork: Bool = false) {
        for idx in queuedEntries.indices where queuedEntries[idx].status == .failed {
            queuedEntries[idx].status = .pending
            queuedEntries[idx].retryCount = 0
            queuedEntries[idx].lastError = nil
        }
        saveManifest()
        processQueueIfPossible(forceNetwork: forceNetwork)
    }

    func clearCompletedAndLocalFiles() {
        for entry in queuedEntries where entry.status == .completed {
            try? FileManager.default.removeItem(at: localURL(for: entry))
        }
        queuedEntries.removeAll { $0.status == .completed }
        saveManifest()
    }

    func clearAllQueue() {
        uploadTask?.cancel()
        uploadTask = nil
        isUploading = false
        for entry in queuedEntries {
            try? FileManager.default.removeItem(at: localURL(for: entry))
        }
        queuedEntries.removeAll()
        saveManifest()
    }

    func handleNetworkOrPolicyChange() {
        if isUploading && !isNetworkAllowedNow {
            uploadTask?.cancel()
            uploadTask = nil
            isUploading = false
            activeUploadFilename = nil
            activeUploadProgress = 0
            for idx in queuedEntries.indices where queuedEntries[idx].status == .uploading {
                queuedEntries[idx].status = .pending
            }
            saveManifest()
            if let reason = waitingForNetworkReason {
                onLog?("Google Drive pausado: \(reason)")
            }
            return
        }
        processQueueIfPossible()
    }

    func processQueueIfPossible(forceNetwork: Bool = false) {
        guard isSignedIn, !isUploading else { return }
        guard queuedEntries.contains(where: { $0.status == .pending || $0.status == .failed }) else { return }

        if !forceNetwork && !isNetworkAllowedNow {
            if let reason = waitingForNetworkReason {
                onLog?("Google Drive em espera: \(reason) (\(pendingCount) na fila)")
            }
            return
        }

        isUploading = true
        uploadTask = Task { [weak self] in
            guard let self else { return }
            await self.runUploadLoop(forceNetwork: forceNetwork)
        }
    }

    private func runUploadLoop(forceNetwork: Bool) async {
        defer {
            isUploading = false
            activeUploadFilename = nil
            activeUploadProgress = 0
            uploadTask = nil
        }

        while !Task.isCancelled {
            guard isSignedIn else { break }
            if !forceNetwork && !isNetworkAllowedNow {
                break
            }
            guard let index = queuedEntries.firstIndex(where: { $0.status == .pending || ($0.status == .failed && $0.retryCount < 5) }) else {
                break
            }

            let entry = queuedEntries[index]
            let fileURL = localURL(for: entry)
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                queuedEntries.remove(at: index)
                saveManifest()
                continue
            }

            queuedEntries[index].status = .uploading
            queuedEntries[index].lastError = nil
            activeUploadFilename = entry.originalFilename
            activeUploadProgress = 0
            saveManifest()

            do {
                let session = makeUploadSession(forceNetwork: forceNetwork)
                defer { session.finishTasksAndInvalidate() }
                let token = try await validAccessToken()
                let targetFolderID = try await resolveTargetFolderID(dateFolder: entry.dateFolder, token: token)
                try await uploadFileResumable(
                    fileURL: fileURL,
                    filename: entry.originalFilename,
                    parentFolderID: targetFolderID,
                    token: token,
                    session: session
                )

                if let currentIdx = queuedEntries.firstIndex(where: { $0.id == entry.id }) {
                    queuedEntries[currentIdx].status = .completed
                    if settings.deleteLocalAfterDriveUpload {
                        try? FileManager.default.removeItem(at: fileURL)
                        queuedEntries.remove(at: currentIdx)
                    }
                    saveManifest()
                }
                uploadedCountThisSession += 1
                let rootName = settings.googleDriveFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "CanonDrop"
                    : settings.googleDriveFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                let folderPath = settings.googleDriveOrganizeByDate ? "Meu Drive / \(rootName) / \(entry.dateFolder)" : "Meu Drive / \(rootName)"
                completedRecords.insert(
                    DriveCompletedRecord(
                        id: UUID(),
                        filename: entry.originalFilename,
                        byteCount: entry.byteCount,
                        driveFolderPath: folderPath,
                        uploadedAt: Date()
                    ),
                    at: 0
                )
                if completedRecords.count > 100 {
                    completedRecords.removeLast(completedRecords.count - 100)
                }
                onLog?("Google Drive ✓ Enviado: \(entry.originalFilename) → \(folderPath)")
                onEntryUploaded?(entry.originalFilename)
            } catch {
                if let currentIdx = queuedEntries.firstIndex(where: { $0.id == entry.id }) {
                    queuedEntries[currentIdx].status = .failed
                    queuedEntries[currentIdx].retryCount += 1
                    queuedEntries[currentIdx].lastError = error.localizedDescription
                    saveManifest()
                }
                onLog?("Google Drive erro (\(entry.originalFilename)): \(error.localizedDescription)")
                // Brief pause before attempting next/retry to avoid spinning offline
                try? await Task.sleep(for: .seconds(4))
                break
            }
        }
    }

    // MARK: - Google Drive REST API v3

    private func resolveTargetFolderID(dateFolder: String, token: String) async throws -> String {
        let rootName = settings.googleDriveFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "CanonDrop"
            : settings.googleDriveFolderName.trimmingCharacters(in: .whitespacesAndNewlines)

        let rootID: String
        if cachedRootFolderName == rootName, let existing = cachedRootFolderID {
            rootID = existing
        } else {
            rootID = try await findOrCreateFolder(named: rootName, parentID: nil, token: token)
            cachedRootFolderName = rootName
            cachedRootFolderID = rootID
            cachedDateFolders.removeAll()
        }

        guard settings.googleDriveOrganizeByDate else {
            return rootID
        }

        if let cachedDateID = cachedDateFolders[dateFolder] {
            return cachedDateID
        }
        let dateID = try await findOrCreateFolder(named: dateFolder, parentID: rootID, token: token)
        cachedDateFolders[dateFolder] = dateID
        return dateID
    }

    private func findOrCreateFolder(named name: String, parentID: String?, token: String) async throws -> String {
        let escapedName = name.replacingOccurrences(of: "'", with: "\\'")
        var query = "mimeType = 'application/vnd.google-apps.folder' and name = '\(escapedName)' and trashed = false"
        if let parentID {
            query += " and '\(parentID)' in parents"
        }

        var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "fields", value: "files(id,name)"),
            URLQueryItem(name: "pageSize", value: "1")
        ]

        var searchReq = URLRequest(url: components.url!)
        searchReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (searchData, searchResp) = try await URLSession.shared.data(for: searchReq)
        guard let http = searchResp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let status = (searchResp as? HTTPURLResponse)?.statusCode ?? 0
            let detail = Self.extractGoogleErrorMessage(from: searchData)
            throw NSError(domain: "CanonDrop.Drive", code: status, userInfo: [NSLocalizedDescriptionKey: "Erro HTTP \(status) ao consultar pasta: \(detail)"])
        }

        struct FileList: Decodable {
            struct Item: Decodable { let id: String }
            let files: [Item]
        }
        let list = try JSONDecoder().decode(FileList.self, from: searchData)
        if let existing = list.files.first {
            return existing.id
        }

        // Create folder
        var createReq = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files")!)
        createReq.httpMethod = "POST"
        createReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        createReq.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")

        var meta: [String: Any] = [
            "name": name,
            "mimeType": "application/vnd.google-apps.folder"
        ]
        if let parentID {
            meta["parents"] = [parentID]
        }
        createReq.httpBody = try JSONSerialization.data(withJSONObject: meta)

        let (createData, createResp) = try await URLSession.shared.data(for: createReq)
        guard let createHttp = createResp as? HTTPURLResponse, (200...299).contains(createHttp.statusCode) else {
            let status = (createResp as? HTTPURLResponse)?.statusCode ?? 0
            let detail = Self.extractGoogleErrorMessage(from: createData)
            throw NSError(domain: "CanonDrop.Drive", code: status, userInfo: [NSLocalizedDescriptionKey: "Erro HTTP \(status) ao criar pasta \(name): \(detail)"])
        }

        struct CreatedFolder: Decodable { let id: String }
        return try JSONDecoder().decode(CreatedFolder.self, from: createData).id
    }

    private func makeUploadSession(forceNetwork: Bool) -> URLSession {
        let config = URLSessionConfiguration.default
        if !forceNetwork && settings.googleDriveNetworkPolicy == .wifiOnly {
            config.allowsCellularAccess = false
        } else {
            config.allowsCellularAccess = true
        }
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }

    private func uploadFileResumable(
        fileURL: URL,
        filename: String,
        parentFolderID: String,
        token: String,
        session: URLSession
    ) async throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let fileSize = (attrs[.size] as? UInt64) ?? 0
        let mimeType = Self.mimeType(for: filename)

        // Step 1: Initiate resumable upload session
        var initReq = URLRequest(url: URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable")!)
        initReq.httpMethod = "POST"
        initReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        initReq.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        initReq.setValue(mimeType, forHTTPHeaderField: "X-Upload-Content-Type")
        initReq.setValue(String(fileSize), forHTTPHeaderField: "X-Upload-Content-Length")

        let metadata: [String: Any] = [
            "name": filename,
            "parents": [parentFolderID]
        ]
        initReq.httpBody = try JSONSerialization.data(withJSONObject: metadata)

        let (initData, initResp) = try await session.data(for: initReq)
        guard let initHTTP = initResp as? HTTPURLResponse,
              (200...299).contains(initHTTP.statusCode),
              let locationStr = initHTTP.value(forHTTPHeaderField: "Location"),
              let uploadURL = URL(string: locationStr) else {
            let status = (initResp as? HTTPURLResponse)?.statusCode ?? 0
            let detail = Self.extractGoogleErrorMessage(from: initData)
            throw NSError(domain: "CanonDrop.Drive", code: status, userInfo: [NSLocalizedDescriptionKey: "Erro HTTP \(status) ao iniciar upload: \(detail)"])
        }

        // Step 2: Stream file from disk with live progress
        var uploadReq = URLRequest(url: uploadURL)
        uploadReq.httpMethod = "PUT"
        uploadReq.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        uploadReq.setValue(String(fileSize), forHTTPHeaderField: "Content-Length")

        let progressDelegate = UploadProgressDelegate { [weak self] fraction in
            Task { @MainActor in
                self?.activeUploadProgress = fraction
            }
        }

        let (uploadData, uploadResp) = try await session.upload(for: uploadReq, fromFile: fileURL, delegate: progressDelegate)
        guard let uploadHTTP = uploadResp as? HTTPURLResponse, (200...299).contains(uploadHTTP.statusCode) else {
            let body = String(data: uploadData, encoding: .utf8) ?? ""
            throw NSError(domain: "CanonDrop.Drive", code: 500, userInfo: [NSLocalizedDescriptionKey: "Falha no envio ao Drive: \(body)"])
        }
        activeUploadProgress = 1.0
    }

    // MARK: - Persistence & Helpers

    private func saveManifest() {
        if let data = try? JSONEncoder().encode(queuedEntries) {
            try? data.write(to: manifestURL, options: .atomic)
        }
    }

    private func loadManifest() {
        guard let data = try? Data(contentsOf: manifestURL),
              let entries = try? JSONDecoder().decode([DriveQueueEntry].self, from: data) else {
            return
        }
        self.queuedEntries = entries.map { entry in
            var copy = entry
            if copy.status == .uploading { copy.status = .pending }
            return copy
        }
    }

    private static func generateCodeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URLEncode(Data(bytes))
    }

    private static func generateCodeChallenge(from verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URLEncode(Data(digest))
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func formEncode(_ params: [String: String]) -> Data {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let body = params.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return Data(body.utf8)
    }

    private static func extractGoogleErrorMessage(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let errorObj = json["error"] as? [String: Any],
           let message = errorObj["message"] as? String {
            return message
        }
        let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? "Sem detalhes" : String(raw.prefix(200))
    }

    private static func mimeType(for filename: String) -> String {
        switch (filename as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "hif", "heif", "heic": return "image/heif"
        case "cr3": return "image/x-canon-cr3"
        case "dng": return "image/x-adobe-dng"
        case "mp4": return "video/mp4"
        case "mov": return "video/quicktime"
        default: return "application/octet-stream"
        }
    }
}

extension GoogleDriveSyncManager: ASWebAuthenticationPresentationContextProviding {
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            return scenes.first?.windows.first(where: \.isKeyWindow) ?? scenes.first?.windows.first ?? ASPresentationAnchor()
        }
    }
}

private final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate {
    private let onProgress: (Double) -> Void

    init(onProgress: @escaping (Double) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        guard totalBytesExpectedToSend > 0 else { return }
        onProgress(min(1.0, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
    }
}
