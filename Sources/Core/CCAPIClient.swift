import CryptoKit
import Foundation
import Observation
import UIKit

enum CCAPILiveViewSize: String, CaseIterable, Identifiable {
    case small = "small"
    case medium = "medium"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .small: return "Rápido (SD)"
        case .medium: return "HD (Médio)"
        }
    }
}

struct CCAPISettingProperty: Equatable {
    var value: String = "--"
    var ability: [String] = []
}

private struct DigestChallenge {
    let realm: String
    let nonce: String
    let opaque: String?
    let qop: String?
    let algorithm: String
    var nc: Int = 0

    mutating func authorizationHeader(
        method: String,
        uri: String,
        username: String,
        password: String
    ) -> String {
        nc += 1
        let ncHex = String(format: "%08x", nc)
        let cnonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()

        let useSHA256 = algorithm.uppercased().contains("SHA-256")
        func hashHex(_ input: String) -> String {
            let data = Data(input.utf8)
            if useSHA256 {
                return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            } else {
                return Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
            }
        }

        let ha1 = hashHex("\(username):\(realm):\(password)")
        let ha2 = hashHex("\(method.uppercased()):\(uri)")

        let response: String
        var fields: [String] = [
            "username=\"\(username)\"",
            "realm=\"\(realm)\"",
            "nonce=\"\(nonce)\"",
            "uri=\"\(uri)\""
        ]

        if let qop, qop.contains("auth") {
            let selectedQop = "auth"
            response = hashHex("\(ha1):\(nonce):\(ncHex):\(cnonce):\(selectedQop):\(ha2)")
            fields.append("algorithm=\(algorithm)")
            fields.append("qop=\(selectedQop)")
            fields.append("nc=\(ncHex)")
            fields.append("cnonce=\"\(cnonce)\"")
        } else {
            response = hashHex("\(ha1):\(nonce):\(ha2)")
            fields.append("algorithm=\(algorithm)")
        }

        fields.append("response=\"\(response)\"")
        if let opaque, !opaque.isEmpty {
            fields.append("opaque=\"\(opaque)\"")
        }

        return "Digest " + fields.joined(separator: ", ")
    }

    static func parse(header: String) -> DigestChallenge? {
        guard header.lowercased().hasPrefix("digest ") else { return nil }
        let body = String(header.dropFirst(7))
        var params: [String: String] = [:]

        let pattern = #"([a-zA-Z0-9_-]+)=(?:"([^"]*)"|([^,\s]*))"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let nsRange = NSRange(body.startIndex..., in: body)
            for match in regex.matches(in: body, range: nsRange) {
                if let keyRange = Range(match.range(at: 1), in: body) {
                    let key = body[keyRange].lowercased()
                    let valRange = Range(match.range(at: 2), in: body) ?? Range(match.range(at: 3), in: body)
                    if let valRange {
                        params[key] = String(body[valRange])
                    }
                }
            }
        }

        guard let realm = params["realm"], let nonce = params["nonce"] else { return nil }
        return DigestChallenge(
            realm: realm,
            nonce: nonce,
            opaque: params["opaque"],
            qop: params["qop"],
            algorithm: params["algorithm"] ?? "MD5"
        )
    }
}

@Observable
@MainActor
final class CCAPIClient {
    private let settings: AppSettings

    // Connection state
    var isConnected = false
    var isConnecting = false
    var isScanning = false
    var isReconnecting = false
    var cameraName: String = "Câmera Canon EOS"
    var firmwareVersion: String = ""
    var batteryLevel: String = "--"
    var connectionError: String?

    // Live View state
    var isLiveViewActive = false
    var currentFrame: UIImage?
    var liveViewSize: CCAPILiveViewSize = .medium
    var cameraDisplayOn: Bool = true
    var fps: Double = 0
    var frameNativeSize: CGSize = CGSize(width: 960, height: 640)

    // Shooting controls state
    var shutterAFEnabled = true
    var isCapturing = false
    var iso = CCAPISettingProperty()
    var av = CCAPISettingProperty()
    var tv = CCAPISettingProperty()
    var exposure = CCAPISettingProperty()
    var shootingMode: String = ""

    var onLog: ((String) -> Void)?
    var onConnectionChanged: ((Bool) -> Void)?
    var onLiveViewFrame: ((UIImage) -> Void)?
    var onTransferProgress: ((FTPTransferProgress?) -> Void)?
    var onFileDownloaded: ((FTPCompletedFile) -> Void)?

    private let stagingDirectory: URL
    private var endpoints: [String: String] = [:]
    private var endpointsBySuffix: [String: [String]] = [:]
    private var workingPollingURL: URL?
    private var pollingUnsupported = false
    private var cachedContentsRootPath: String?
    private var digestChallenge: DigestChallenge?
    private var session: URLSession!
    private var sessionDelegate: CCAPISessionDelegate!
    private var streamSession: URLSession?
    private var streamTask: URLSessionDataTask?
    private var liveViewTask: Task<Void, Never>?
    private var eventPollingTask: Task<Void, Never>?
    private var statusRefreshTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var userRequestedDisconnect = false
    private var lastAutoStartLiveView = false
    private var downloadedPaths = Set<String>()
    private var lastEventPollTime: CFAbsoluteTime = 0
    private var isDownloadingContent = false

    var baseURLString: String {
        let scheme = settings.ccapiUseHTTPS ? "https" : "http"
        let ip = Self.sanitizeHostInput(settings.ccapiCameraIP)
        return "\(scheme)://\(ip):\(settings.ccapiPort)"
    }

    init(settings: AppSettings, stagingDirectory: URL) {
        self.settings = settings
        self.stagingDirectory = stagingDirectory
        rebuildSession()
    }

    static func sanitizeHostInput(_ raw: String) -> String {
        var cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        if let url = URL(string: cleaned), let host = url.host, !host.isEmpty {
            cleaned = host
        }
        return cleaned
    }

    private func rebuildSession(allowCellular: Bool = false) {
        session?.invalidateAndCancel()
        let delegate = CCAPISessionDelegate()
        self.sessionDelegate = delegate

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 15
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        // Force local Wi-Fi routing on en0 so iOS doesn't divert 192.168.x.x to 5G on no-internet Camera APs,
        // while keeping cellular allowed for iPhone Personal Hotspot (172.20.10.x / bridge100).
        config.allowsCellularAccess = allowCellular
        // Single persistent HTTP/1.1 Keep-Alive TLS connection prevents extra TLS handshakes
        // and prevents out-of-order HTTP Digest `nc` counters on Canon R5 Mark II!
        config.httpMaximumConnectionsPerHost = 1
        config.waitsForConnectivity = false
        self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    // MARK: - Authenticated Request Helper (RFC 2617 Digest + Basic fallback)

    private func performRequest(_ originalRequest: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var req = originalRequest
        let method = req.httpMethod ?? "GET"
        let pathAndQuery: String = {
            guard let url = req.url else { return "/ccapi" }
            if let query = url.query, !query.isEmpty {
                return "\(url.path)?\(query)"
            }
            return url.path.isEmpty ? "/" : url.path
        }()

        let user = settings.ccapiUsername
        let pass = settings.ccapiPassword

        if var cached = digestChallenge, (!user.isEmpty || !pass.isEmpty) {
            let auth = cached.authorizationHeader(method: method, uri: pathAndQuery, username: user, password: pass)
            digestChallenge = cached
            req.setValue(auth, forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw NSError(domain: "CCAPI", code: 0, userInfo: [NSLocalizedDescriptionKey: "Resposta inválida da câmera."])
        }

        if http.statusCode == 401,
           let wwwAuth = http.value(forHTTPHeaderField: "WWW-Authenticate") {
            if var parsed = DigestChallenge.parse(header: wwwAuth) {
                if user.isEmpty && pass.isEmpty {
                    return (data, http)
                }
                let authHeader = parsed.authorizationHeader(method: method, uri: pathAndQuery, username: user, password: pass)
                self.digestChallenge = parsed

                var retryReq = originalRequest
                retryReq.setValue(authHeader, forHTTPHeaderField: "Authorization")
                let (retryData, retryResp) = try await session.data(for: retryReq)
                guard let retryHTTP = retryResp as? HTTPURLResponse else {
                    throw NSError(domain: "CCAPI", code: 0, userInfo: [NSLocalizedDescriptionKey: "Resposta inválida da câmera."])
                }
                return (retryData, retryHTTP)
            } else if wwwAuth.lowercased().hasPrefix("basic") && (!user.isEmpty || !pass.isEmpty) {
                let creds = Data("\(user):\(pass)".utf8).base64EncodedString()
                var retryReq = originalRequest
                retryReq.setValue("Basic \(creds)", forHTTPHeaderField: "Authorization")
                let (retryData, retryResp) = try await session.data(for: retryReq)
                guard let retryHTTP = retryResp as? HTTPURLResponse else {
                    throw NSError(domain: "CCAPI", code: 0, userInfo: [NSLocalizedDescriptionKey: "Resposta inválida da câmera."])
                }
                return (retryData, retryHTTP)
            }
        }

        return (data, http)
    }

    // MARK: - Auto-Discovery & Connection

    func autoDiscoverAndConnect(knownPeerIPs: [String], wifiIP: String?, autoStartLiveView: Bool = true) async {
        guard !isScanning && !isConnecting else { return }
        isScanning = true
        connectionError = nil

        var candidates: [(ip: String, port: Int, https: Bool)] = []

        // 1. Saved IP & previously connected FTP peers FIRST
        let savedIP = Self.sanitizeHostInput(settings.ccapiCameraIP)
        if !savedIP.isEmpty {
            candidates.append((savedIP, settings.ccapiPort, settings.ccapiUseHTTPS))
            candidates.append((savedIP, 8080, false))
            candidates.append((savedIP, 443, true))
        }
        for ip in knownPeerIPs where !ip.isEmpty && ip != "unknown" {
            candidates.append((ip, 8080, false))
            candidates.append((ip, 443, true))
        }

        // 2. Current Wi-Fi subnet priority hosts (.1 ... .30) FIRST — instant hit on home/studio routers!
        if let wifiIP {
            let parts = wifiIP.split(separator: ".")
            if parts.count == 4, let myHost = Int(parts[3]) {
                let prefix = "\(parts[0]).\(parts[1]).\(parts[2])"
                for host in 1...30 where host != myHost {
                    candidates.append(("\(prefix).\(host)", 8080, false))
                    candidates.append(("\(prefix).\(host)", 443, true))
                }
            }
        }

        // 3. Canon Camera Access Point default IPs (when connected to camera's own Wi-Fi)
        for apIP in ["192.168.1.2", "192.168.1.1", "192.168.0.1", "192.168.0.2"] {
            candidates.append((apIP, 8080, false))
            candidates.append((apIP, 443, true))
        }

        // 4. iPhone Personal Hotspot client IPs (172.20.10.2 ... 172.20.10.14)
        for lastOctet in 2...14 {
            let ip = "172.20.10.\(lastOctet)"
            candidates.append((ip, 8080, false))
            candidates.append((ip, 443, true))
        }

        // 5. Remaining local Wi-Fi /24 hosts (.31 ... .254)
        if let wifiIP {
            let parts = wifiIP.split(separator: ".")
            if parts.count == 4, let myHost = Int(parts[3]) {
                let prefix = "\(parts[0]).\(parts[1]).\(parts[2])"
                for host in 31...254 where host != myHost {
                    candidates.append(("\(prefix).\(host)", 8080, false))
                    candidates.append(("\(prefix).\(host)", 443, true))
                }
            }
        }

        var seen = Set<String>()
        let uniqueCandidates = candidates.filter { item in
            let key = "\(item.https ? "s" : "h"):\(item.ip):\(item.port)"
            return seen.insert(key).inserted
        }

        onLog?("CCAPI: procurando câmera Canon (Wi-Fi atual: \(wifiIP ?? "nenhum"))...")

        let probeDelegate = CCAPISessionDelegate()
        let wifiProbeConfig = URLSessionConfiguration.ephemeral
        wifiProbeConfig.timeoutIntervalForRequest = 1.5
        wifiProbeConfig.timeoutIntervalForResource = 2.0
        wifiProbeConfig.allowsCellularAccess = (wifiIP == nil)
        let wifiProbeSession = URLSession(configuration: wifiProbeConfig, delegate: probeDelegate, delegateQueue: nil)

        let hotspotProbeConfig = URLSessionConfiguration.ephemeral
        hotspotProbeConfig.timeoutIntervalForRequest = 1.5
        hotspotProbeConfig.timeoutIntervalForResource = 2.0
        hotspotProbeConfig.allowsCellularAccess = true
        let hotspotProbeSession = URLSession(configuration: hotspotProbeConfig, delegate: probeDelegate, delegateQueue: nil)

        defer {
            wifiProbeSession.invalidateAndCancel()
            hotspotProbeSession.invalidateAndCancel()
        }

        var found: (ip: String, port: Int, https: Bool)?
        var sawLocalNetworkDenied = false
        var startIndex = 0
        let batchSize = 36

        while startIndex < uniqueCandidates.count && found == nil {
            let endIndex = min(startIndex + batchSize, uniqueCandidates.count)
            let batch = Array(uniqueCandidates[startIndex..<endIndex])
            startIndex = endIndex

            let batchOutcome = await withTaskGroup(of: (hit: (ip: String, port: Int, https: Bool)?, localNetDenied: Bool).self) { group in
                for item in batch {
                    let activeSession = item.ip.hasPrefix("172.20.10.") ? hotspotProbeSession : wifiProbeSession
                    group.addTask {
                        let scheme = item.https ? "https" : "http"
                        guard let url = URL(string: "\(scheme)://\(item.ip):\(item.port)/ccapi") else { return (nil, false) }
                        var req = URLRequest(url: url)
                        req.timeoutInterval = 1.5
                        do {
                            let (data, resp) = try await activeSession.data(for: req)
                            if let http = resp as? HTTPURLResponse {
                                if http.statusCode == 401,
                                   let www = http.value(forHTTPHeaderField: "WWW-Authenticate"),
                                   www.localizedCaseInsensitiveContains("CameraControlApi") {
                                    return (item, false)
                                }
                                if http.statusCode == 403,
                                   let body = String(data: data, encoding: .utf8),
                                   body.localizedCaseInsensitiveContains("Not access") {
                                    return (item, false)
                                }
                                if (200...299).contains(http.statusCode),
                                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                                   json.keys.contains(where: { $0.hasPrefix("ver") }) {
                                    return (item, false)
                                }
                            }
                        } catch {
                            let nsErr = error as NSError
                            let underlying = (nsErr.userInfo[NSUnderlyingErrorKey] as? NSError)
                            let code = underlying?.code ?? nsErr.code
                            let denied = (nsErr.code == NSURLErrorNotConnectedToInternet) || code == 65 || code == 1
                            return (nil, denied)
                        }
                        return (nil, false)
                    }
                }
                var anyDenied = false
                for await result in group {
                    if result.localNetDenied { anyDenied = true }
                    if let hit = result.hit {
                        group.cancelAll()
                        return (Optional(hit), false)
                    }
                }
                return (nil, anyDenied)
            }
            found = batchOutcome.0
            if batchOutcome.1 { sawLocalNetworkDenied = true }
        }

        isScanning = false

        if let hit = found {
            settings.ccapiCameraIP = hit.ip
            settings.ccapiPort = hit.port
            settings.ccapiUseHTTPS = hit.https
            onLog?("CCAPI: câmera encontrada em \(hit.https ? "https" : "http")://\(hit.ip):\(hit.port)")
            await connect(autoStartLiveView: autoStartLiveView, allowAutoScanFallback: false)
        } else {
            if sawLocalNetworkDenied && wifiIP != nil {
                connectionError = "Nenhuma câmera encontrada na rede \(wifiIP!). Verifique em Ajustes do iPhone → CanonDrop → Rede Local (ativado) e confira o IP na tela da câmera."
            } else {
                connectionError = "Nenhuma câmera CCAPI encontrada (Wi-Fi: \(wifiIP ?? "desconectado")). Ative 'Camera Control API' na câmera Canon e confira o IP exibido na tela."
            }
            onLog?("CCAPI: nenhuma câmera encontrada na varredura (Wi-Fi: \(wifiIP ?? "nenhum"))")
        }
    }

    func connect(
        autoStartLiveView: Bool = true,
        isReconnectAttempt: Bool = false,
        knownPeerIPs: [String] = [],
        wifiIP: String? = nil,
        allowAutoScanFallback: Bool = true
    ) async {
        let ip = Self.sanitizeHostInput(settings.ccapiCameraIP)
        settings.ccapiCameraIP = ip
        guard !ip.isEmpty else {
            if allowAutoScanFallback && !isReconnectAttempt {
                await autoDiscoverAndConnect(knownPeerIPs: knownPeerIPs, wifiIP: wifiIP, autoStartLiveView: autoStartLiveView)
            } else {
                connectionError = "Informe o IP exibido na tela da câmera Canon ou toque em Auto-Detectar."
            }
            return
        }

        if !isReconnectAttempt {
            userRequestedDisconnect = false
            reconnectTask?.cancel()
            reconnectTask = nil
        }
        let allowCellular = ip.hasPrefix("172.20.10.") || (wifiIP == nil && !ip.hasPrefix("192.168.1."))
        disconnectInternal(keepReconnectingState: isReconnectAttempt)
        rebuildSession(allowCellular: allowCellular)
        digestChallenge = nil
        isConnecting = !isReconnectAttempt
        if !isReconnectAttempt {
            isReconnecting = false
            connectionError = nil
        }
        defer { isConnecting = false }

        do {
            guard let rootURL = URL(string: "\(baseURLString)/ccapi") else {
                throw NSError(domain: "CCAPI", code: 0, userInfo: [NSLocalizedDescriptionKey: "Endereço inválido: \(baseURLString)"])
            }

            let data: Data
            let http: HTTPURLResponse
            do {
                var primaryReq = URLRequest(url: rootURL)
                primaryReq.timeoutInterval = 3.0
                (data, http) = try await performRequest(primaryReq)
            } catch {
                // Automatic HTTPS:443 <-> HTTP:8080 fallback when camera toggles authenticated/anonymous CCAPI mode
                let wasHTTPS = settings.ccapiUseHTTPS
                let altPort = wasHTTPS ? 8080 : 443
                let altHTTPS = !wasHTTPS
                let altScheme = altHTTPS ? "https" : "http"
                guard let altURL = URL(string: "\(altScheme)://\(ip):\(altPort)/ccapi") else { throw error }
                onLog?("CCAPI: falha em \(baseURLString) (\(error.localizedDescription)), tentando \(altScheme)://\(ip):\(altPort)...")
                do {
                    var altReq = URLRequest(url: altURL)
                    altReq.timeoutInterval = 3.0
                    (data, http) = try await performRequest(altReq)
                    settings.ccapiPort = altPort
                    settings.ccapiUseHTTPS = altHTTPS
                    onLog?("CCAPI: câmera respondeu em \(altScheme)://\(ip):\(altPort) (salvo automaticamente)")
                } catch let altError {
                    // Saved IP unreachable (e.g. router changed camera DHCP IP) -> auto-scan subnet!
                    if allowAutoScanFallback && !isReconnectAttempt {
                        onLog?("CCAPI: IP salvo \(ip) não respondeu — buscando novo IP da câmera na rede...")
                        isConnecting = false
                        await autoDiscoverAndConnect(
                            knownPeerIPs: knownPeerIPs,
                            wifiIP: wifiIP,
                            autoStartLiveView: autoStartLiveView
                        )
                        return
                    }
                    throw altError
                }
            }

            if http.statusCode == 401 {
                throw NSError(
                    domain: "CCAPI",
                    code: 401,
                    userInfo: [NSLocalizedDescriptionKey: "Usuário ou senha recusados pela câmera (HTTP 401). Confira maiúsculas/minúsculas ou desative a autenticação no CCAPI da câmera (modo anônimo)."]
                )
            }
            if http.statusCode == 403 {
                throw NSError(
                    domain: "CCAPI",
                    code: 403,
                    userInfo: [NSLocalizedDescriptionKey: "Câmera ocupada por outro aparelho (HTTP 403 Not access). Dica: desativar a autenticação de usuário no CCAPI da câmera (modo anônimo) permite conectar iPhone e Tablet ao mesmo tempo sem erro 403."]
                )
            }
            guard (200...299).contains(http.statusCode) else {
                throw NSError(domain: "CCAPI", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "Erro HTTP \(http.statusCode) ao conectar na CCAPI."])
            }

            parseDiscoveryMap(data)
            downloadedPaths.removeAll()
            workingPollingURL = nil
            pollingUnsupported = false
            cachedContentsRootPath = nil
            userRequestedDisconnect = false
            lastAutoStartLiveView = autoStartLiveView
            isConnected = true
            isReconnecting = false
            connectionError = nil
            onConnectionChanged?(true)
            let contentsEp = endpointsBySuffix["contents"]?.first ?? "none"
            let pollingEp = endpointsBySuffix["event/polling"]?.first ?? "none"
            let storageEp = endpointsBySuffix["devicestatus/storage"]?.first ?? "none"
            onLog?("CCAPI conectado em \(baseURLString) (\(endpoints.count) endpoints | contents=\(contentsEp) | polling=\(pollingEp) | storage=\(storageEp))")
            if endpoints.isEmpty {
                let rawSnippet = String(data: data, encoding: .utf8)?.prefix(220) ?? ""
                onLog?("CCAPI /ccapi JSON bruto: \(rawSnippet)")
            }

            await fetchDeviceInfo()
            await refreshCameraStatus()
            // Snapshot existing files on all cards + drain pre-connection events so we catch 100% of NEW shots!
            await snapshotExistingCardContents()
            _ = await pollAddedContentsOnce(discardOnly: true)

            if autoStartLiveView {
                await startLiveView()
            } else {
                startBackgroundEventPollingIfNeeded()
            }
        } catch {
            isConnected = false
            if !isReconnectAttempt {
                isReconnecting = false
                connectionError = error.localizedDescription
                onLog?("CCAPI erro ao conectar: \(error.localizedDescription)")
            }
        }
    }

    func disconnect() {
        userRequestedDisconnect = true
        reconnectTask?.cancel()
        reconnectTask = nil
        disconnectInternal(keepReconnectingState: false)
    }

    private func triggerAutoReconnect(reason: String) {
        guard !userRequestedDisconnect, settings.ccapiAutoReconnect else { return }
        if reconnectTask != nil { return }
        onLog?("CCAPI desconectada (\(reason)) — iniciando reconexão automática...")
        disconnectInternal(keepReconnectingState: true)
        isReconnecting = true
        connectionError = "Câmera em standby/desligada — reconectando automaticamente..."
        reconnectTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(4500))
                guard let self, !Task.isCancelled else { break }
                if self.userRequestedDisconnect || !self.settings.ccapiAutoReconnect || self.isConnected {
                    break
                }
                await self.connect(autoStartLiveView: self.lastAutoStartLiveView, isReconnectAttempt: true)
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.reconnectTask = nil
                if !self.isConnected {
                    self.isReconnecting = false
                }
            }
        }
    }

    private func disconnectInternal(keepReconnectingState: Bool) {
        let wasConnected = isConnected
        let oldSession = session
        let pollingToCancel = workingPollingURL

        stopLiveView(sendOffCommand: wasConnected && !keepReconnectingState, resumeBackgroundPolling: false)
        eventPollingTask?.cancel()
        eventPollingTask = nil
        statusRefreshTask?.cancel()
        statusRefreshTask = nil
        isConnected = false
        if !keepReconnectingState {
            isReconnecting = false
        }
        currentFrame = nil
        fps = 0
        digestChallenge = nil
        onTransferProgress?(nil)

        if wasConnected && !keepReconnectingState {
            onConnectionChanged?(false)
            // Send DELETE event/polling with Connection: close and tear down Keep-Alive TCP socket so the camera releases the slot cleanly
            Task { [weak self] in
                if let url = pollingToCancel {
                    var delReq = URLRequest(url: url)
                    delReq.httpMethod = "DELETE"
                    delReq.setValue("close", forHTTPHeaderField: "Connection")
                    delReq.timeoutInterval = 2
                    _ = try? await self?.performRequest(delReq)
                }
                try? await Task.sleep(for: .milliseconds(250))
                oldSession?.invalidateAndCancel()
                if let self, self.session === oldSession {
                    self.rebuildSession()
                }
            }
        } else {
            if wasConnected { onConnectionChanged?(false) }
            oldSession?.invalidateAndCancel()
            rebuildSession()
        }
    }

    // MARK: - Discovery Map

    private func parseDiscoveryMap(_ data: Data) {
        endpoints.removeAll()
        endpointsBySuffix.removeAll()
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }

        let sortedVersions = root.keys.sorted()
        for version in sortedVersions {
            guard let list = root[version] as? [[String: Any]] else { continue }
            for item in list {
                let rawPath = (item["path"] as? String) ?? (item["url"] as? String)
                guard let rawPath, !rawPath.isEmpty else { continue }
                let path = normalizeToPath(rawPath)

                // Skip explicitly disabled endpoints where all HTTP methods are false
                let hasMethodFlags = item["get"] != nil || item["post"] != nil || item["put"] != nil || item["delete"] != nil
                if hasMethodFlags {
                    let anyAllowed = (item["get"] as? Bool == true)
                        || (item["post"] as? Bool == true)
                        || (item["put"] as? Bool == true)
                        || (item["delete"] as? Bool == true)
                    if !anyAllowed { continue }
                }

                let parts = path.split(separator: "/")
                if parts.count >= 3 && parts[0] == "ccapi" {
                    let suffix = parts.dropFirst(2).joined(separator: "/")
                    endpoints[suffix] = path
                    var listForSuffix = endpointsBySuffix[suffix] ?? []
                    if !listForSuffix.contains(path) {
                        // Keep newest version first
                        listForSuffix.insert(path, at: 0)
                        endpointsBySuffix[suffix] = listForSuffix
                    }
                }
            }
        }
    }

    private func endpointURL(suffix: String, defaultVersion: String = "ver100") -> URL? {
        let path = endpoints[suffix] ?? "/ccapi/\(defaultVersion)/\(suffix)"
        return URL(string: "\(baseURLString)\(path)")
    }

    // MARK: - Device Info & Shooting Settings

    private func fetchDeviceInfo() async {
        guard let url = endpointURL(suffix: "deviceinformation") else { return }
        if let (data, http) = try? await performRequest(URLRequest(url: url)),
           (200...299).contains(http.statusCode),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let name = json["productname"] as? String { self.cameraName = name }
            if let fw = json["firmwareversion"] as? String { self.firmwareVersion = fw }
        }
    }

    func refreshCameraStatus() async {
        guard isConnected else { return }

        if let batListURL = endpointURL(suffix: "devicestatus/batterylist", defaultVersion: "ver110"),
           let (data, http) = try? await performRequest(URLRequest(url: batListURL)),
           (200...299).contains(http.statusCode),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let list = json["batterylist"] as? [[String: Any]],
           let first = list.first,
           let level = first["level"] as? String {
            self.batteryLevel = formatBattery(level)
        } else if let batURL = endpointURL(suffix: "devicestatus/battery"),
                  let (data, http) = try? await performRequest(URLRequest(url: batURL)),
                  (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let level = json["level"] as? String {
            self.batteryLevel = formatBattery(level)
        }

        if let settingsURL = endpointURL(suffix: "shooting/settings"),
           let (data, http) = try? await performRequest(URLRequest(url: settingsURL)),
           (200...299).contains(http.statusCode),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let isoDict = json["iso"] as? [String: Any] { self.iso = parseProperty(isoDict) }
            if let avDict = json["av"] as? [String: Any] { self.av = parseProperty(avDict) }
            if let tvDict = json["tv"] as? [String: Any] { self.tv = parseProperty(tvDict) }
            if let expDict = json["exposure"] as? [String: Any] { self.exposure = parseProperty(expDict) }
            if let modeDict = json["shootingmodedial"] as? [String: Any],
               let modeVal = modeDict["value"] as? String {
                self.shootingMode = modeVal.uppercased()
            }
        }
    }

    private func startPeriodicStatusRefresh() {
        statusRefreshTask?.cancel()
        statusRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                guard let self, self.isConnected else { break }
                await self.refreshCameraStatus()
            }
        }
    }

    private func parseProperty(_ dict: [String: Any]) -> CCAPISettingProperty {
        CCAPISettingProperty(
            value: dict["value"] as? String ?? "--",
            ability: dict["ability"] as? [String] ?? []
        )
    }

    private func formatBattery(_ raw: String) -> String {
        if Int(raw) != nil { return "\(raw)%" }
        switch raw.lowercased() {
        case "full": return "100%"
        case "high": return "75%"
        case "half": return "50%"
        case "low": return "20%"
        case "charge": return "Carregando"
        default: return raw
        }
    }

    // MARK: - Live View Stream (Flip Loop)

    func startLiveView() async {
        guard isConnected else { return }
        eventPollingTask?.cancel()
        eventPollingTask = nil
        stopLiveView(sendOffCommand: false, resumeBackgroundPolling: false)

        let started = await sendLiveViewConfig(size: liveViewSize.rawValue, display: cameraDisplayOn ? "on" : "off")
        if !started && liveViewSize != .small {
            _ = await sendLiveViewConfig(size: "small", display: cameraDisplayOn ? "on" : "off")
        }

        isLiveViewActive = true
        liveViewTask = Task { [weak self] in
            guard let self else { return }
            await self.runLiveViewLoop()
        }
    }

    func stopLiveView(sendOffCommand: Bool = true, resumeBackgroundPolling: Bool = true) {
        liveViewTask?.cancel()
        liveViewTask = nil
        streamTask?.cancel()
        streamTask = nil
        streamSession?.invalidateAndCancel()
        streamSession = nil
        isLiveViewActive = false
        fps = 0

        if sendOffCommand && isConnected {
            Task { [weak self] in
                guard let self else { return }
                _ = await self.sendLiveViewConfig(size: "off", display: "on")
                if resumeBackgroundPolling {
                    self.startBackgroundEventPollingIfNeeded()
                }
            }
        } else if resumeBackgroundPolling && isConnected {
            startBackgroundEventPollingIfNeeded()
        }
    }

    func startBackgroundEventPollingIfNeeded() {
        guard isConnected, !isLiveViewActive, settings.ccapiAutoDownload else { return }
        if eventPollingTask != nil { return }

        onLog?("CCAPI Auto-Sync: monitorando cartões em 2º plano (sem Live View)...")
        eventPollingTask = Task { [weak self] in
            var tick = 0
            var heartbeatFails = 0
            while !Task.isCancelled {
                guard let self, self.isConnected, !self.isLiveViewActive else { break }
                if self.settings.ccapiAutoDownload {
                    let fromEvents = await self.pollAddedContentsOnce(discardOnly: false)
                    for path in fromEvents {
                        await self.downloadContent(atPath: path)
                    }
                    // Also check card folder listings every ~2.2s as 100% reliable fallback
                    if tick % 2 == 0 {
                        let fromCards = await self.scanCardsForNewFiles(snapshotOnly: false)
                        for path in fromCards {
                            await self.downloadContent(atPath: path)
                        }
                    }
                    // Lightweight heartbeat every ~5.5s to detect camera standby / battery swap
                    if tick > 0 && tick % 5 == 0 && !self.isDownloadingContent,
                       let hbURL = URL(string: "\(self.baseURLString)/ccapi") {
                        var hbReq = URLRequest(url: hbURL)
                        hbReq.timeoutInterval = 2.5
                        if let (_, hbResp) = try? await self.performRequest(hbReq), (200...499).contains(hbResp.statusCode) {
                            heartbeatFails = 0
                        } else {
                            heartbeatFails += 1
                            if heartbeatFails >= 2 {
                                self.triggerAutoReconnect(reason: "câmera inacessível no Wi-Fi")
                                break
                            }
                        }
                    }
                    tick += 1
                }
                try? await Task.sleep(for: .milliseconds(1100))
            }
            await MainActor.run { [weak self] in
                self?.eventPollingTask = nil
            }
        }
    }

    // MARK: - Bulletproof Card Content Watcher (/contents)

    private func snapshotExistingCardContents() async {
        _ = await scanCardsForNewFiles(snapshotOnly: true)
    }

    private func extractPathArray(from data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        if let paths = json["path"] as? [String] { return paths }
        if let urls = json["url"] as? [String] { return urls }
        return []
    }

    private func normalizeToPath(_ raw: String) -> String {
        if raw.lowercased().hasPrefix("http"), let url = URL(string: raw) {
            return url.path
        }
        return raw
    }

    private func discoverStorages(snapshotOnly: Bool) async -> [String] {
        // Strategy 1: Query /contents endpoint (discovered versions first, then ver120/ver110/ver100)
        var candidates: [String] = []
        if let cached = cachedContentsRootPath {
            candidates.append(cached)
        }
        if let discovered = endpointsBySuffix["contents"] {
            candidates.append(contentsOf: discovered)
        }
        candidates.append(contentsOf: [
            "/ccapi/ver120/contents",
            "/ccapi/ver110/contents",
            "/ccapi/ver100/contents"
        ])

        var seen = Set<String>()
        let uniqueCandidates = candidates.filter { seen.insert($0).inserted }

        var lastErrorMsg: String?
        for path in uniqueCandidates {
            guard let url = URL(string: "\(baseURLString)\(path)") else { continue }
            var req = URLRequest(url: url)
            req.setValue("keep-alive", forHTTPHeaderField: "Connection")
            do {
                let (data, http) = try await performRequest(req)
                if (200...299).contains(http.statusCode) {
                    let storages = extractPathArray(from: data)
                    if !storages.isEmpty {
                        cachedContentsRootPath = path
                        return storages
                    }
                    if snapshotOnly {
                        let body = String(data: data, encoding: .utf8) ?? ""
                        lastErrorMsg = "\(path) 200 vazio: \(body.prefix(120))"
                    }
                } else {
                    if snapshotOnly {
                        let body = String(data: data, encoding: .utf8) ?? ""
                        lastErrorMsg = "\(path) HTTP \(http.statusCode): \(body.prefix(100))"
                    }
                }
            } catch {
                if snapshotOnly {
                    lastErrorMsg = "\(path) erro: \(error.localizedDescription)"
                }
            }
        }

        // Strategy 2: Fallback to devicestatus/storage (returns storagelist with exact card paths!)
        var storageCandidates: [String] = []
        if let discovered = endpointsBySuffix["devicestatus/storage"] {
            storageCandidates.append(contentsOf: discovered)
        }
        storageCandidates.append(contentsOf: [
            "/ccapi/ver110/devicestatus/storage",
            "/ccapi/ver100/devicestatus/storage"
        ])
        var seenStorage = Set<String>()
        for path in storageCandidates where seenStorage.insert(path).inserted {
            guard let url = URL(string: "\(baseURLString)\(path)") else { continue }
            var req = URLRequest(url: url)
            req.setValue("keep-alive", forHTTPHeaderField: "Connection")
            if let (data, http) = try? await performRequest(req),
               (200...299).contains(http.statusCode),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let list = json["storagelist"] as? [[String: Any]] {
                let ver = path.split(separator: "/").dropFirst().first.map(String.init) ?? "ver110"
                let paths: [String] = list.compactMap { item in
                    if let p = item["path"] as? String, !p.isEmpty { return normalizeToPath(p) }
                    if let u = item["url"] as? String, !u.isEmpty { return normalizeToPath(u) }
                    if let name = item["name"] as? String, !name.isEmpty {
                        return "/ccapi/\(ver)/contents/\(name)"
                    }
                    return nil
                }
                if !paths.isEmpty {
                    if snapshotOnly {
                        onLog?("CCAPI cartões via \(path): \(paths.joined(separator: ", "))")
                    }
                    return paths
                }
            }
        }

        if snapshotOnly, let lastErrorMsg {
            onLog?("CCAPI não conseguiu listar cartões (\(lastErrorMsg))")
        }
        return []
    }

    private func scanCardsForNewFiles(snapshotOnly: Bool) async -> [String] {
        guard isConnected else { return [] }

        do {
            let storages = await discoverStorages(snapshotOnly: snapshotOnly)
            guard !storages.isEmpty else { return [] }

            var newlyFound: [String] = []
            var summaryParts: [String] = []

            for rawStorage in storages {
                let storagePath = normalizeToPath(rawStorage)
                guard let storageURL = URL(string: "\(baseURLString)\(storagePath)") else { continue }
                var sReq = URLRequest(url: storageURL)
                sReq.setValue("keep-alive", forHTTPHeaderField: "Connection")
                let (sData, sHTTP) = try await performRequest(sReq)
                guard (200...299).contains(sHTTP.statusCode) else {
                    if snapshotOnly {
                        let body = String(data: sData, encoding: .utf8) ?? ""
                        onLog?("CCAPI cartão \(storagePath) HTTP \(sHTTP.statusCode): \(body.prefix(100))")
                    }
                    continue
                }

                let folders = extractPathArray(from: sData)
                guard let latestFolderRaw = folders.last else {
                    if snapshotOnly {
                        let body = String(data: sData, encoding: .utf8) ?? ""
                        onLog?("CCAPI cartão \(storagePath) sem pastas: \(body.prefix(100))")
                    }
                    continue
                }
                let folderPath = normalizeToPath(latestFolderRaw)
                guard let folderBaseURL = URL(string: "\(baseURLString)\(folderPath)") else { continue }

                // Find total page count (each page holds up to 100 items on Canon CCAPI).
                var pageCount: Int?
                for numQuery in [
                    [URLQueryItem(name: "kind", value: "number")],
                    [URLQueryItem(name: "type", value: "all"), URLQueryItem(name: "kind", value: "number")]
                ] {
                    if var numComps = URLComponents(url: folderBaseURL, resolvingAgainstBaseURL: false) {
                        numComps.queryItems = numQuery
                        if let numURL = numComps.url {
                            var nReq = URLRequest(url: numURL)
                            nReq.setValue("keep-alive", forHTTPHeaderField: "Connection")
                            if let (nData, nHTTP) = try? await performRequest(nReq),
                               (200...299).contains(nHTTP.statusCode),
                               let nJson = try? JSONSerialization.jsonObject(with: nData) as? [String: Any],
                               let p = nJson["pagenumber"] as? Int, p >= 1 {
                                pageCount = p
                                break
                            }
                        }
                    }
                }

                // Fetch latest page (newest photos!) with safe fallbacks across ver100/ver110/ver120
                var listURLCandidates: [URL] = []
                if let p = pageCount, p >= 1 {
                    if var c1 = URLComponents(url: folderBaseURL, resolvingAgainstBaseURL: false) {
                        c1.queryItems = [URLQueryItem(name: "page", value: String(p))]
                        if let u = c1.url { listURLCandidates.append(u) }
                    }
                    if var c2 = URLComponents(url: folderBaseURL, resolvingAgainstBaseURL: false) {
                        c2.queryItems = [URLQueryItem(name: "type", value: "all"), URLQueryItem(name: "page", value: String(p))]
                        if let u = c2.url { listURLCandidates.append(u) }
                    }
                }
                if var descComps = URLComponents(url: folderBaseURL, resolvingAgainstBaseURL: false) {
                    descComps.queryItems = [URLQueryItem(name: "order", value: "desc")]
                    if let u = descComps.url { listURLCandidates.append(u) }
                }
                listURLCandidates.append(folderBaseURL)

                var fData = Data()
                var fHTTPStatus = 0
                for candidateURL in listURLCandidates {
                    var fReq = URLRequest(url: candidateURL)
                    fReq.setValue("keep-alive", forHTTPHeaderField: "Connection")
                    let (data, http) = try await performRequest(fReq)
                    fData = data
                    fHTTPStatus = http.statusCode
                    if (200...299).contains(http.statusCode) { break }
                }

                guard (200...299).contains(fHTTPStatus) else {
                    if snapshotOnly {
                        let body = String(data: fData, encoding: .utf8) ?? ""
                        onLog?("CCAPI pasta \(folderPath) HTTP \(fHTTPStatus): \(body.prefix(120))")
                    }
                    continue
                }

                let files = extractPathArray(from: fData)
                let storageName = (storagePath as NSString).lastPathComponent
                let folderName = (folderPath as NSString).lastPathComponent
                let pageTag = pageCount.map { " pág \($0)" } ?? ""
                summaryParts.append("\(storageName)/\(folderName)\(pageTag) (\(files.count))")

                if snapshotOnly {
                    for f in files {
                        downloadedPaths.insert(normalizeToPath(f))
                    }
                } else {
                    for f in files {
                        let norm = normalizeToPath(f)
                        if !downloadedPaths.contains(norm) {
                            newlyFound.append(norm)
                        }
                    }
                }
            }

            if snapshotOnly && !summaryParts.isEmpty {
                onLog?("CCAPI monitorando cartões: \(summaryParts.joined(separator: ", "))")
            } else if !newlyFound.isEmpty {
                onLog?("CCAPI detectou \(newlyFound.count) novo(s) arquivo(s) no cartão!")
            }
            return newlyFound
        } catch {
            if snapshotOnly {
                onLog?("CCAPI erro ao ler cartões: \(error.localizedDescription)")
            }
            return []
        }
    }

    /// Queries Canon CCAPI event/polling for newly captured photos/videos (`addedcontents`).
    /// Auto-discovers the exact working version (`ver100`/`ver110`/`ver120`) and query parameter,
    /// caching it so it never spams HTTP 404.
    private func pollAddedContentsOnce(discardOnly: Bool) async -> [String] {
        guard isConnected, !pollingUnsupported else { return [] }

        func parseAddedContents(from data: Data) -> [String] {
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
            if let added = json["addedcontents"] as? [String] {
                return added
            }
            if let addedObjs = json["addedcontents"] as? [[String: Any]] {
                return addedObjs.compactMap { ($0["path"] as? String) ?? ($0["url"] as? String) }
            }
            return []
        }

        // Fast path: reuse already-verified working polling URL
        if let workingURL = workingPollingURL {
            do {
                var req = URLRequest(url: workingURL)
                req.timeoutInterval = 3.5
                req.setValue("keep-alive", forHTTPHeaderField: "Connection")
                let (data, http) = try await performRequest(req)
                guard (200...299).contains(http.statusCode) else {
                    if http.statusCode == 404 {
                        workingPollingURL = nil
                    }
                    return []
                }
                let foundPaths = parseAddedContents(from: data).map(normalizeToPath)
                guard !foundPaths.isEmpty else { return [] }
                if discardOnly {
                    for p in foundPaths { downloadedPaths.insert(p) }
                    return []
                }
                let fresh = foundPaths.filter { !downloadedPaths.contains($0) }
                if !fresh.isEmpty {
                    onLog?("CCAPI event/polling detectou \(fresh.count) nova(s) foto(s)!")
                }
                return fresh
            } catch {
                return []
            }
        }

        // Discovery path: try discovered versions first, then common Canon versions
        var pathCandidates: [String] = []
        if let discovered = endpointsBySuffix["event/polling"] {
            pathCandidates.append(contentsOf: discovered)
        }
        pathCandidates.append(contentsOf: [
            "/ccapi/ver110/event/polling",
            "/ccapi/ver120/event/polling",
            "/ccapi/ver100/event/polling"
        ])
        var seen = Set<String>()
        let uniquePaths = pathCandidates.filter { seen.insert($0).inserted }

        var sawOnly404 = true
        for path in uniquePaths {
            guard let baseURL = URL(string: "\(baseURLString)\(path)") else { continue }
            let queries: [URLQueryItem] = path.contains("/ver100/")
                ? [URLQueryItem(name: "continue", value: "off"), URLQueryItem(name: "timeout", value: "immediately")]
                : [URLQueryItem(name: "timeout", value: "immediately"), URLQueryItem(name: "continue", value: "off")]

            for q in queries {
                guard var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { continue }
                comps.queryItems = [q]
                guard let testURL = comps.url else { continue }
                do {
                    var req = URLRequest(url: testURL)
                    req.timeoutInterval = 3.0
                    req.setValue("keep-alive", forHTTPHeaderField: "Connection")
                    let (data, http) = try await performRequest(req)
                    if (200...299).contains(http.statusCode) {
                        workingPollingURL = testURL
                        onLog?("CCAPI event/polling ativo em \(testURL.path)?\(testURL.query ?? "")")
                        let foundPaths = parseAddedContents(from: data).map(normalizeToPath)
                        if discardOnly {
                            for p in foundPaths { downloadedPaths.insert(p) }
                            return []
                        }
                        return foundPaths.filter { !downloadedPaths.contains($0) }
                    } else if http.statusCode == 404 {
                        // This version path doesn't exist — move to next version path
                        break
                    } else if http.statusCode == 400 {
                        sawOnly404 = false
                        // Wrong query parameter — try the other query parameter on this same path
                        continue
                    } else {
                        sawOnly404 = false
                        break
                    }
                } catch {
                    sawOnly404 = false
                    // Might have timed out (e.g., long-poll) — try next query param
                    continue
                }
            }
        }

        if sawOnly404 {
            pollingUnsupported = true
            onLog?("CCAPI event/polling não disponível nesta câmera (404) — usando monitoramento direto dos cartões.")
        }
        return []
    }

    private func downloadContent(atPath contentPath: String) async {
        let normPath = normalizeToPath(contentPath)
        guard !downloadedPaths.contains(normPath) else { return }
        downloadedPaths.insert(normPath)

        let urlString = normPath.lowercased().hasPrefix("http") ? normPath : "\(baseURLString)\(normPath)"
        guard let url = URL(string: urlString) else { return }
        let filename = url.lastPathComponent
        guard !filename.isEmpty else { return }

        // Pre-filter BEFORE downloading so we don't waste Wi-Fi bandwidth on unwanted formats!
        guard settings.shouldAccept(filename: filename) else {
            onLog?("CCAPI ignorou \(filename) (formato desativado nos Ajustes)")
            return
        }

        isDownloadingContent = true
        var delivered = false
        defer {
            isDownloadingContent = false
            if !delivered {
                onTransferProgress?(nil)
            }
        }

        let start = CFAbsoluteTimeGetCurrent()
        let transferSessionID = UUID()
        onLog?("CCAPI baixando \(filename)...")
        onTransferProgress?(FTPTransferProgress(sessionID: transferSessionID, filename: filename, bytesReceived: 0, bytesPerSecond: 0))

        do {
            try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
            let tempURL = stagingDirectory.appendingPathComponent("\(UUID().uuidString)_\(filename)")

            let (httpCode, bytes) = try await streamDownloadFile(
                url: url,
                destinationURL: tempURL,
                sessionID: transferSessionID,
                filename: filename,
                startTime: start
            )

            guard (200...299).contains(httpCode), bytes > 0 else {
                try? FileManager.default.removeItem(at: tempURL)
                onLog?("CCAPI erro HTTP \(httpCode) ao baixar \(filename)")
                downloadedPaths.remove(normPath)
                return
            }

            let duration = max(0.001, CFAbsoluteTimeGetCurrent() - start)
            let mbps = (Double(bytes) / 1_048_576.0) / duration
            onLog?("CCAPI recebido \(filename) (\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))) em \(String(format: "%.2f", duration))s (\(String(format: "%.1f", mbps)) MB/s)")

            let completed = FTPCompletedFile(
                tempFileURL: tempURL,
                filename: filename,
                virtualPath: contentPath,
                byteCount: bytes,
                durationSeconds: duration,
                remoteAddress: settings.ccapiCameraIP
            )
            delivered = true
            onFileDownloaded?(completed)
        } catch {
            onLog?("CCAPI erro ao baixar \(filename): \(error.localizedDescription)")
            downloadedPaths.remove(normPath)
        }
    }

    /// Streams a Canon CCAPI photo/cRAW directly to disk using URLSessionDataDelegate
    /// so huge 30–50 MB .CR3 files use minimal RAM and report live MB/s progress every ~150ms.
    private func streamDownloadFile(
        url: URL,
        destinationURL: URL,
        sessionID: UUID,
        filename: String,
        startTime: CFAbsoluteTime
    ) async throws -> (Int, UInt64) {
        let user = settings.ccapiUsername
        let pass = settings.ccapiPassword
        let pathAndQuery = url.query.map { "\(url.path)?\($0)" } ?? (url.path.isEmpty ? "/" : url.path)

        func runAttempt(authHeader: String?) async throws -> (Int, String?, UInt64) {
            try? FileManager.default.removeItem(at: destinationURL)
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = 90
            req.setValue("keep-alive", forHTTPHeaderField: "Connection")
            if let authHeader {
                req.setValue(authHeader, forHTTPHeaderField: "Authorization")
            }

            let delegate = CCAPIFileStreamDelegate(
                destinationURL: destinationURL,
                startTime: startTime,
                onProgress: { [weak self] received, bps in
                    Task { @MainActor in
                        self?.onTransferProgress?(FTPTransferProgress(
                            sessionID: sessionID,
                            filename: filename,
                            bytesReceived: received,
                            bytesPerSecond: bps
                        ))
                    }
                }
            )
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 120
            config.allowsCellularAccess = false
            config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            let dlSession = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            defer { dlSession.invalidateAndCancel() }

            return try await withCheckedThrowingContinuation { cont in
                delegate.onFinished = { result in
                    cont.resume(with: result)
                }
                dlSession.dataTask(with: req).resume()
            }
        }

        var initialAuth: String?
        if var cached = digestChallenge, (!user.isEmpty || !pass.isEmpty) {
            initialAuth = cached.authorizationHeader(method: "GET", uri: pathAndQuery, username: user, password: pass)
            digestChallenge = cached
        }

        let (code, wwwAuth, bytes) = try await runAttempt(authHeader: initialAuth)
        if code == 401, let wwwAuth, (!user.isEmpty || !pass.isEmpty) {
            if var parsed = DigestChallenge.parse(header: wwwAuth) {
                let auth = parsed.authorizationHeader(method: "GET", uri: pathAndQuery, username: user, password: pass)
                digestChallenge = parsed
                let (retryCode, _, retryBytes) = try await runAttempt(authHeader: auth)
                return (retryCode, retryBytes)
            } else if wwwAuth.lowercased().hasPrefix("basic") {
                let creds = Data("\(user):\(pass)".utf8).base64EncodedString()
                let (retryCode, _, retryBytes) = try await runAttempt(authHeader: "Basic \(creds)")
                return (retryCode, retryBytes)
            }
        }
        return (code, bytes)
    }

    func updateLiveViewOptions() async {
        guard isConnected && isLiveViewActive else { return }
        _ = await sendLiveViewConfig(size: liveViewSize.rawValue, display: cameraDisplayOn ? "on" : "off")
    }

    private func sendLiveViewConfig(size: String, display: String) async -> Bool {
        guard let url = endpointURL(suffix: "shooting/liveview") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "liveviewsize": size,
            "cameradisplay": display
        ])

        do {
            let (data, http) = try await performRequest(req)
            if (200...299).contains(http.statusCode) { return true }
            onLog?("CCAPI liveview aviso (\(http.statusCode)): \(String(data: data, encoding: .utf8) ?? "")")
            return false
        } catch {
            onLog?("CCAPI liveview erro: \(error.localizedDescription)")
            return false
        }
    }

    private func runLiveViewLoop() async {
        // Use single-socket Keep-Alive /flip loop:
        // - Zero TLS re-handshakes (reuses the single persistent HTTP/1.1 Keep-Alive connection)
        // - Never locks the camera sensor or drops on shutter/AF (unlike /scroll)
        // - Zero concurrent Digest `nc` races
        guard let flipURL = endpointURL(suffix: "shooting/liveview/flip") else {
            isLiveViewActive = false
            return
        }

        onLog?("CCAPI Live View: stream Keep-Alive ativo")
        var frameCount = 0
        var windowStart = CFAbsoluteTimeGetCurrent()
        var consecutiveErrors = 0

        while !Task.isCancelled && isConnected && isLiveViewActive {
            do {
                var req = URLRequest(url: flipURL)
                req.setValue("keep-alive", forHTTPHeaderField: "Connection")
                let (data, http) = try await performRequest(req)

                if http.statusCode == 200, !data.isEmpty {
                    consecutiveErrors = 0
                    let decodedImage = await Task.detached(priority: .userInitiated) {
                        UIImage(data: data)
                    }.value

                    if let decodedImage {
                        self.currentFrame = decodedImage
                        self.frameNativeSize = decodedImage.size
                        self.onLiveViewFrame?(decodedImage)
                        frameCount += 1

                        let now = CFAbsoluteTimeGetCurrent()
                        let elapsed = now - windowStart
                        if elapsed >= 0.75 {
                            self.fps = Double(frameCount) / elapsed
                            frameCount = 0
                            windowStart = now
                        }

                        // Piggyback event/polling + card scan sequentially on the same single socket every 2.5s
                        // so Auto-Download works seamlessly DURING Live View with ZERO Digest `nc` races!
                        if self.settings.ccapiAutoDownload && (now - self.lastEventPollTime >= 2.5) {
                            self.lastEventPollTime = now
                            var added = await self.pollAddedContentsOnce(discardOnly: false)
                            if added.isEmpty {
                                added = await self.scanCardsForNewFiles(snapshotOnly: false)
                            }
                            for path in added {
                                await self.downloadContent(atPath: path)
                            }
                        }
                    }
                } else if http.statusCode == 503 {
                    // Camera temporarily busy (AF / shutter / menu) — wait briefly and keep streaming
                    try? await Task.sleep(for: .milliseconds(50))
                } else if http.statusCode == 401 {
                    // Reset cached digest challenge and retry cleanly
                    self.digestChallenge = nil
                    try? await Task.sleep(for: .milliseconds(100))
                } else {
                    consecutiveErrors += 1
                    if consecutiveErrors == 1 {
                        onLog?("CCAPI Live View HTTP \(http.statusCode) — aguardando câmera...")
                    }
                    try? await Task.sleep(for: .milliseconds(200))
                }
            } catch {
                if Task.isCancelled { break }
                consecutiveErrors += 1
                if consecutiveErrors == 1 {
                    onLog?("CCAPI Live View erro temporário: \(error.localizedDescription)")
                }
                if consecutiveErrors >= 15 {
                    // Re-initialize live view config in case camera turned EVF off briefly
                    let ok = await sendLiveViewConfig(size: liveViewSize.rawValue, display: cameraDisplayOn ? "on" : "off")
                    if !ok && settings.ccapiAutoReconnect && !userRequestedDisconnect {
                        triggerAutoReconnect(reason: "Live View interrompido")
                        break
                    }
                    consecutiveErrors = 0
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    // MARK: - Remote Shutter, Touch AF & Exposure Controls

    func capturePhoto() async {
        guard isConnected, !isCapturing else { return }
        guard let url = endpointURL(suffix: "shooting/control/shutterbutton") else { return }

        isCapturing = true
        defer { isCapturing = false }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["af": shutterAFEnabled])

        do {
            let (data, http) = try await performRequest(req)
            if !(200...299).contains(http.statusCode) {
                onLog?("CCAPI disparo falhou (\(http.statusCode)): \(String(data: data, encoding: .utf8) ?? "")")
            } else {
                onLog?("CCAPI: foto disparada remotamente")
                if settings.ccapiAutoDownload {
                    try? await Task.sleep(for: .milliseconds(1100))
                    var added = await pollAddedContentsOnce(discardOnly: false)
                    if added.isEmpty {
                        added = await scanCardsForNewFiles(snapshotOnly: false)
                    }
                    for path in added {
                        await downloadContent(atPath: path)
                    }
                }
            }
        } catch {
            onLog?("CCAPI erro ao disparar: \(error.localizedDescription)")
        }
    }

    func touchAF(normalizedX: Double, normalizedY: Double) async {
        guard isConnected else { return }
        guard let url = endpointURL(suffix: "shooting/liveview/afframeposition") else { return }

        let px = max(0, min(Int(frameNativeSize.width), Int(normalizedX * frameNativeSize.width)))
        let py = max(0, min(Int(frameNativeSize.height), Int(normalizedY * frameNativeSize.height)))

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "positionx": px,
            "positiony": py
        ])

        do {
            let (_, http) = try await performRequest(req)
            if (200...299).contains(http.statusCode) {
                onLog?("CCAPI Touch AF → (\(px), \(py))")
            }
        } catch {
            onLog?("CCAPI Touch AF erro: \(error.localizedDescription)")
        }
    }

    func updateShootingSetting(suffix: String, value: String) async {
        guard isConnected else { return }
        guard let url = endpointURL(suffix: "shooting/settings/\(suffix)") else { return }

        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["value": value])

        do {
            let (_, http) = try await performRequest(req)
            if (200...299).contains(http.statusCode) {
                await refreshCameraStatus()
            }
        } catch {
            onLog?("CCAPI erro ao ajustar \(suffix): \(error.localizedDescription)")
        }
    }
}

private final class CCAPISessionDelegate: NSObject, URLSessionDelegate {
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let method = challenge.protectionSpace.authenticationMethod
        if method == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        // Let our custom RFC 2617 Digest/Basic handler in performRequest() handle HTTP 401 cleanly
        if method == NSURLAuthenticationMethodHTTPDigest || method == NSURLAuthenticationMethodHTTPBasic {
            completionHandler(.rejectProtectionSpace, nil)
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }
}

private final class CCAPIStreamDelegate: NSObject, URLSessionDataDelegate {
    private let onStatusCode: (Int) -> Void
    private let onFrameData: (Data) -> Void
    private let onCompleted: () -> Void
    private var buffer = Data()
    private let soiMarker = Data([0xFF, 0xD8, 0xFF])
    private let eoiMarker = Data([0xFF, 0xD9])

    init(
        onStatusCode: @escaping (Int) -> Void,
        onFrameData: @escaping (Data) -> Void,
        onCompleted: @escaping () -> Void
    ) {
        self.onStatusCode = onStatusCode
        self.onFrameData = onFrameData
        self.onCompleted = onCompleted
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        onStatusCode(code)
        completionHandler(code == 200 ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if buffer.count + data.count > 4 * 1024 * 1024 {
            buffer.removeAll(keepingCapacity: true)
        }
        buffer.append(data)

        var latestFrame: Data?
        while let soiRange = buffer.range(of: soiMarker) {
            if soiRange.lowerBound > buffer.startIndex {
                buffer.removeSubrange(buffer.startIndex..<soiRange.lowerBound)
            }
            let searchStart = buffer.index(buffer.startIndex, offsetBy: 3, limitedBy: buffer.endIndex) ?? buffer.endIndex
            guard let eoiRange = buffer.range(of: eoiMarker, in: searchStart..<buffer.endIndex) else {
                break
            }
            latestFrame = buffer.subdata(in: buffer.startIndex..<eoiRange.upperBound)
            buffer.removeSubrange(buffer.startIndex..<eoiRange.upperBound)
        }

        if let latestFrame {
            onFrameData(latestFrame)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        onCompleted()
    }
}

/// Streams a Canon CCAPI photo/cRAW directly to a file on disk while reporting real-time MB/s.
private final class CCAPIFileStreamDelegate: NSObject, URLSessionDataDelegate {
    private let destinationURL: URL
    private let startTime: CFAbsoluteTime
    private let onProgress: (UInt64, Double) -> Void
    var onFinished: ((Result<(Int, String?, UInt64), Error>) -> Void)?

    private var fileHandle: FileHandle?
    private var statusCode: Int = 0
    private var wwwAuthenticate: String?
    private var totalBytes: UInt64 = 0
    private var lastProgressTime: CFAbsoluteTime
    private var finished = false

    init(
        destinationURL: URL,
        startTime: CFAbsoluteTime,
        onProgress: @escaping (UInt64, Double) -> Void
    ) {
        self.destinationURL = destinationURL
        self.startTime = startTime
        self.lastProgressTime = startTime
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse {
            statusCode = http.statusCode
            wwwAuthenticate = http.value(forHTTPHeaderField: "WWW-Authenticate")
        }
        if (200...299).contains(statusCode) {
            FileManager.default.createFile(atPath: destinationURL.path, contents: nil)
            fileHandle = try? FileHandle(forWritingTo: destinationURL)
            completionHandler(.allow)
        } else {
            completionHandler(.allow)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard (200...299).contains(statusCode), let fh = fileHandle else { return }
        try? fh.write(contentsOf: data)
        totalBytes += UInt64(data.count)

        let now = CFAbsoluteTimeGetCurrent()
        if now - lastProgressTime >= 0.15 {
            lastProgressTime = now
            let elapsed = max(0.05, now - startTime)
            let bps = Double(totalBytes) / elapsed
            onProgress(totalBytes, bps)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? fileHandle?.close()
        fileHandle = nil
        guard !finished else { return }
        finished = true
        if let error {
            onFinished?(.failure(error))
        } else {
            onFinished?(.success((statusCode, wwwAuthenticate, totalBytes)))
        }
    }
}
