import Foundation
import Network

struct FTPServerConfig {
    var port: UInt16
    var allowAnonymous: Bool
    var username: String
    var password: String
}

struct FTPCompletedFile {
    let tempFileURL: URL
    let filename: String
    let virtualPath: String
    let byteCount: UInt64
    let durationSeconds: Double
    let remoteAddress: String
}

struct FTPTransferProgress {
    let sessionID: UUID
    let filename: String
    let bytesReceived: UInt64
    let bytesPerSecond: Double
}

protocol FTPSessionDelegate: AnyObject {
    func ftpSessionDidLog(_ session: FTPSession, message: String)
    func ftpSessionDidUpdateProgress(_ session: FTPSession, progress: FTPTransferProgress)
    func ftpSessionDidCompleteFile(_ session: FTPSession, file: FTPCompletedFile)
    func ftpSessionDidClose(_ session: FTPSession)
    func ftpSessionResolveLocalIP(_ session: FTPSession, forRemoteIP remoteIP: String?) -> String
}

final class FTPSession {
    let id = UUID()
    let remoteAddress: String

    private let controlConnection: NWConnection
    private let queue: DispatchQueue
    private let stagingDirectory: URL
    private let configProvider: () -> FTPServerConfig
    private weak var delegate: FTPSessionDelegate?

    private var isClosed = false
    private var isAuthenticated = false
    private var pendingUsername: String?
    private var currentDirectory: String = "/"
    private var controlBuffer = Data()
    private var renameFromPath: String?

    // Track recently uploaded files within this session for SIZE / RNFR / RNTO / DELE
    private var stagedFiles: [String: URL] = [:]
    private var knownFileSizes: [String: UInt64] = [:]

    // Data channel state
    private var passiveListener: NWListener?
    private var activeDataTarget: (host: String, port: UInt16)?
    private var dataConnection: NWConnection?
    private var pendingDataReadyHandler: ((NWConnection) -> Void)?
    private var isTransferring = false

    // Active upload state
    private var activeUploadHandle: FileHandle?
    private var activeUploadURL: URL?
    private var activeUploadFilename: String?
    private var activeUploadVirtualPath: String?
    private var activeUploadBytes: UInt64 = 0
    private var activeUploadStartTime: CFAbsoluteTime = 0
    private var lastProgressReportTime: CFAbsoluteTime = 0

    init(
        connection: NWConnection,
        stagingDirectory: URL,
        configProvider: @escaping () -> FTPServerConfig,
        delegate: FTPSessionDelegate
    ) {
        self.controlConnection = connection
        self.stagingDirectory = stagingDirectory
        self.configProvider = configProvider
        self.delegate = delegate
        self.queue = DispatchQueue(label: "com.personal.canondrop.ftpsession.\(id.uuidString.prefix(8))")
        self.remoteAddress = Self.extractIPString(from: connection.endpoint) ?? "unknown"
    }

    func start() {
        controlConnection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.log("Conexão FTP iniciada de \(self.remoteAddress)")
                self.sendResponse("220 CanonDrop FTP Server Ready")
                self.receiveControlData()
            case .failed(let error):
                self.log("Conexão encerrada com erro (\(self.remoteAddress)): \(error.localizedDescription)")
                self.close()
            case .cancelled:
                self.close()
            default:
                break
            }
        }
        controlConnection.start(queue: queue)
    }

    func stop() {
        queue.async { [weak self] in
            self?.close()
        }
    }

    // MARK: - Control Channel I/O

    private func receiveControlData() {
        guard !isClosed else { return }
        controlConnection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            guard let self, !self.isClosed else { return }

            if let data, !data.isEmpty {
                self.controlBuffer.append(data)
                self.processControlBuffer()
            }

            if isComplete || error != nil {
                self.log("Cliente desconectou (\(self.remoteAddress))")
                self.close()
            } else {
                self.receiveControlData()
            }
        }
    }

    private func processControlBuffer() {
        let newline = Data([0x0A]) // \n
        while let range = controlBuffer.range(of: newline) {
            let lineData = controlBuffer.subdata(in: controlBuffer.startIndex..<range.lowerBound)
            controlBuffer.removeSubrange(controlBuffer.startIndex..<range.upperBound)

            if let rawLine = String(data: lineData, encoding: .utf8) ?? String(data: lineData, encoding: .isoLatin1) {
                let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
                if !line.isEmpty {
                    handleCommandLine(line)
                }
            }
        }
    }

    private func sendResponse(_ message: String) {
        guard !isClosed else { return }
        let wire = message.hasSuffix("\r\n") ? message : "\(message)\r\n"
        if !message.hasPrefix("211-") {
            log("← \(message.replacingOccurrences(of: "\r\n", with: " | "))")
        }
        let data = Data(wire.utf8)
        controlConnection.send(content: data, completion: .contentProcessed { [weak self] error in
            if let error, let self, !self.isClosed {
                self.log("Erro ao enviar resposta: \(error.localizedDescription)")
            }
        })
    }

    // MARK: - Command Dispatcher

    private func handleCommandLine(_ line: String) {
        let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard let rawCmd = parts.first else { return }
        let command = String(rawCmd).uppercased()
        let argument = parts.count > 1 ? String(parts[1]) : ""

        if command == "PASS" {
            log("→ PASS ****")
        } else {
            log("→ \(line)")
        }

        switch command {
        case "USER":
            handleUSER(argument)
        case "PASS":
            handlePASS(argument)
        case "SYST":
            sendResponse("215 UNIX Type: L8")
        case "FEAT":
            sendResponse("211-Features:\r\n PASV\r\n EPSV\r\n SIZE\r\n UTF8\r\n TVFS\r\n211 End")
        case "OPTS":
            if argument.uppercased().hasPrefix("UTF8") {
                sendResponse("200 UTF8 mode enabled")
            } else {
                sendResponse("200 Option accepted")
            }
        case "TYPE":
            let mode = argument.uppercased().isEmpty ? "I" : argument.uppercased()
            sendResponse("200 Type set to \(mode)")
        case "MODE":
            sendResponse("200 Mode set to S")
        case "STRU":
            sendResponse("200 Structure set to F")
        case "NOOP":
            sendResponse("200 OK")
        case "PWD", "XPWD":
            sendResponse("257 \"\(currentDirectory)\" is current directory")
        case "CWD":
            handleCWD(argument)
        case "CDUP", "XCUP":
            handleCDUP()
        case "MKD", "XMKD":
            handleMKD(argument)
        case "RMD", "XRMD":
            sendResponse("250 Directory removed")
        case "PASV":
            handlePASV(extended: false)
        case "EPSV":
            handlePASV(extended: true)
        case "PORT":
            handlePORT(argument)
        case "SIZE":
            handleSIZE(argument)
        case "MDTM":
            sendResponse("550 File not found")
        case "LIST", "NLST", "MLSD":
            handleLIST(command: command)
        case "STOR", "APPE":
            handleSTOR(argument)
        case "RNFR":
            handleRNFR(argument)
        case "RNTO":
            handleRNTO(argument)
        case "DELE":
            handleDELE(argument)
        case "ABOR":
            abortActiveTransfer()
            sendResponse("226 Abort successful")
        case "QUIT":
            sendResponse("221 Goodbye")
            queue.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.close()
            }
        default:
            sendResponse("502 Command not implemented")
        }
    }

    // MARK: - Auth

    private func handleUSER(_ user: String) {
        let config = configProvider()
        pendingUsername = user
        if config.allowAnonymous && (user.lowercased() == "anonymous" || user.lowercased() == "ftp" || user.isEmpty) {
            isAuthenticated = true
            sendResponse("230 Anonymous user logged in")
        } else {
            sendResponse("331 Password required for \(user)")
        }
    }

    private func handlePASS(_ pass: String) {
        let config = configProvider()
        if config.allowAnonymous {
            isAuthenticated = true
            sendResponse("230 User logged in")
            return
        }

        if pendingUsername == config.username && pass == config.password {
            isAuthenticated = true
            sendResponse("230 User logged in")
        } else {
            isAuthenticated = false
            sendResponse("530 Login incorrect")
        }
    }

    // MARK: - Directory Navigation

    private func normalizePath(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." {
            return currentDirectory
        }
        let combined: String
        if trimmed.hasPrefix("/") {
            combined = trimmed
        } else if currentDirectory == "/" {
            combined = "/\(trimmed)"
        } else {
            combined = "\(currentDirectory)/\(trimmed)"
        }
        var components: [String] = []
        for comp in combined.split(separator: "/") {
            if comp == "." || comp.isEmpty { continue }
            if comp == ".." {
                if !components.isEmpty { components.removeLast() }
            } else {
                components.append(String(comp))
            }
        }
        return "/" + components.joined(separator: "/")
    }

    private func handleCWD(_ arg: String) {
        currentDirectory = normalizePath(arg)
        sendResponse("250 Directory changed to \(currentDirectory)")
    }

    private func handleCDUP() {
        currentDirectory = normalizePath("..")
        sendResponse("250 Directory changed to \(currentDirectory)")
    }

    private func handleMKD(_ arg: String) {
        let target = normalizePath(arg)
        sendResponse("257 \"\(target)\" directory created")
    }

    // MARK: - Data Channel (PASV / EPSV / PORT)

    private func teardownDataChannel() {
        pendingDataReadyHandler = nil
        activeDataTarget = nil
        dataConnection?.stateUpdateHandler = nil
        dataConnection?.cancel()
        dataConnection = nil
        passiveListener?.stateUpdateHandler = nil
        passiveListener?.newConnectionHandler = nil
        passiveListener?.cancel()
        passiveListener = nil
    }

    private func handlePASV(extended: Bool) {
        teardownDataChannel()

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true

        do {
            let listener = try NWListener(using: params, on: .any)
            self.passiveListener = listener

            listener.stateUpdateHandler = { [weak self] state in
                guard let self, !self.isClosed else { return }
                switch state {
                case .ready:
                    guard let port = listener.port?.rawValue else {
                        self.sendResponse("425 Can't open data connection")
                        return
                    }
                    if extended {
                        self.sendResponse("229 Entering Extended Passive Mode (|||\(port)|)")
                    } else {
                        let ip = self.resolveLocalIPv4()
                        let octets = ip.split(separator: ".")
                        if octets.count == 4 {
                            let p1 = port / 256
                            let p2 = port % 256
                            self.sendResponse("227 Entering Passive Mode (\(octets[0]),\(octets[1]),\(octets[2]),\(octets[3]),\(p1),\(p2)).")
                        } else {
                            self.sendResponse("425 Can't resolve local IPv4 address")
                        }
                    }
                case .failed(let error):
                    self.log("Erro no listener PASV: \(error.localizedDescription)")
                    self.sendResponse("425 Can't open data connection")
                default:
                    break
                }
            }

            listener.newConnectionHandler = { [weak self] conn in
                guard let self, !self.isClosed else {
                    conn.cancel()
                    return
                }
                // Stop accepting further connections on this single-use passive port
                self.passiveListener?.newConnectionHandler = nil
                self.passiveListener?.cancel()
                self.passiveListener = nil

                self.dataConnection = conn
                conn.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        if let handler = self.pendingDataReadyHandler {
                            self.pendingDataReadyHandler = nil
                            handler(conn)
                        }
                    case .failed(let err):
                        self.log("Erro na conexão de dados: \(err.localizedDescription)")
                    default:
                        break
                    }
                }
                conn.start(queue: self.queue)
            }

            listener.start(queue: queue)
        } catch {
            log("Falha ao criar porta PASV: \(error.localizedDescription)")
            sendResponse("425 Can't open passive data connection")
        }
    }

    private func handlePORT(_ arg: String) {
        teardownDataChannel()
        let nums = arg.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard nums.count == 6,
              nums[0...3].allSatisfy({ $0 >= 0 && $0 <= 255 }),
              nums[4] >= 0 && nums[4] <= 255,
              nums[5] >= 0 && nums[5] <= 255 else {
            sendResponse("501 Invalid PORT syntax")
            return
        }
        let host = "\(nums[0]).\(nums[1]).\(nums[2]).\(nums[3])"
        let port = UInt16(nums[4] * 256 + nums[5])
        activeDataTarget = (host: host, port: port)
        sendResponse("200 PORT command successful")
    }

    private func acquireDataConnection(then handler: @escaping (NWConnection) -> Void) {
        // Case 1: Active mode (PORT)
        if let target = activeDataTarget {
            activeDataTarget = nil
            guard let nwPort = NWEndpoint.Port(rawValue: target.port) else {
                sendResponse("425 Invalid active port")
                return
            }
            let conn = NWConnection(host: NWEndpoint.Host(target.host), port: nwPort, using: .tcp)
            self.dataConnection = conn
            conn.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    handler(conn)
                case .failed(let err):
                    self.log("Falha ao conectar via PORT \(target.host):\(target.port): \(err.localizedDescription)")
                    self.sendResponse("425 Can't open active data connection")
                    self.teardownDataChannel()
                default:
                    break
                }
            }
            conn.start(queue: queue)
            return
        }

        // Case 2: Passive connection already connected & ready
        if let conn = dataConnection, conn.state == .ready {
            handler(conn)
            return
        }

        // Case 3: Passive listener active or connection still completing handshake
        if dataConnection != nil || passiveListener != nil {
            pendingDataReadyHandler = handler
            return
        }

        sendResponse("425 Use PASV, EPSV, or PORT first")
    }

    // MARK: - LIST / SIZE / STOR / RNFR / RNTO / DELE

    private func handleSIZE(_ arg: String) {
        let virtualPath = normalizePath(arg)
        if let size = knownFileSizes[virtualPath] {
            sendResponse("213 \(size)")
        } else if let url = stagedFiles[virtualPath],
                  let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = attrs[.size] as? UInt64 {
            sendResponse("213 \(size)")
        } else {
            sendResponse("550 File not found")
        }
    }

    private func handleLIST(command: String) {
        sendResponse("150 Opening ASCII mode data connection for \(command)")
        acquireDataConnection { [weak self] conn in
            guard let self else { return }
            let listingData = Data()
            conn.send(content: listingData, isComplete: true, completion: .contentProcessed { [weak self] _ in
                guard let self else { return }
                self.teardownDataChannel()
                self.sendResponse("226 Transfer complete")
            })
        }
    }

    private func handleSTOR(_ arg: String) {
        let virtualPath = normalizePath(arg)
        let filename = (virtualPath as NSString).lastPathComponent
        guard !filename.isEmpty && filename != "/" else {
            sendResponse("553 Invalid filename")
            return
        }

        let uniqueTempName = "\(UUID().uuidString)_\(filename)"
        let tempURL = stagingDirectory.appendingPathComponent(uniqueTempName)

        do {
            try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: tempURL.path, contents: nil)
            let handle = try FileHandle(forWritingTo: tempURL)

            self.activeUploadHandle = handle
            self.activeUploadURL = tempURL
            self.activeUploadFilename = filename
            self.activeUploadVirtualPath = virtualPath
            self.activeUploadBytes = 0
            self.activeUploadStartTime = CFAbsoluteTimeGetCurrent()
            self.lastProgressReportTime = self.activeUploadStartTime
            self.isTransferring = true

            sendResponse("150 Opening binary mode data connection for \(filename)")
            acquireDataConnection { [weak self] conn in
                self?.pumpUploadData(from: conn)
            }
        } catch {
            log("Erro ao criar arquivo temporário para \(filename): \(error.localizedDescription)")
            sendResponse("451 Local error creating file")
            teardownDataChannel()
        }
    }

    private func pumpUploadData(from conn: NWConnection) {
        guard !isClosed, isTransferring else { return }

        conn.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] data, _, isComplete, error in
            guard let self, !self.isClosed, self.isTransferring else { return }

            if let data, !data.isEmpty {
                do {
                    try self.activeUploadHandle?.write(contentsOf: data)
                    self.activeUploadBytes += UInt64(data.count)

                    let now = CFAbsoluteTimeGetCurrent()
                    if now - self.lastProgressReportTime >= 0.1 {
                        self.lastProgressReportTime = now
                        let elapsed = max(0.001, now - self.activeUploadStartTime)
                        let speed = Double(self.activeUploadBytes) / elapsed
                        let progress = FTPTransferProgress(
                            sessionID: self.id,
                            filename: self.activeUploadFilename ?? "",
                            bytesReceived: self.activeUploadBytes,
                            bytesPerSecond: speed
                        )
                        self.delegate?.ftpSessionDidUpdateProgress(self, progress: progress)
                    }
                } catch {
                    self.log("Erro ao gravar arquivo em disco: \(error.localizedDescription)")
                    self.abortActiveTransfer()
                    self.sendResponse("451 Disk write error")
                    return
                }
            }

            if isComplete {
                self.finishUploadSuccessfully()
            } else if let error {
                // On some clients, TCP FIN surfaces as POSIX ECONNRESET only after EOF; check if bytes > 0
                self.log("Erro na transferência de dados: \(error.localizedDescription)")
                self.abortActiveTransfer()
                self.sendResponse("426 Connection closed; transfer aborted")
            } else {
                self.pumpUploadData(from: conn)
            }
        }
    }

    private func finishUploadSuccessfully() {
        isTransferring = false

        let duration = max(0.001, CFAbsoluteTimeGetCurrent() - activeUploadStartTime)
        let bytes = activeUploadBytes
        let url = activeUploadURL
        let filename = activeUploadFilename ?? "photo.jpg"
        let virtualPath = activeUploadVirtualPath ?? "/\(filename)"

        try? activeUploadHandle?.synchronize()
        try? activeUploadHandle?.close()
        activeUploadHandle = nil
        activeUploadURL = nil
        activeUploadFilename = nil
        activeUploadVirtualPath = nil
        activeUploadBytes = 0

        teardownDataChannel()

        knownFileSizes[virtualPath] = bytes

        let mbPerSec = (Double(bytes) / 1_048_576.0) / duration
        log("Recebido \(filename) (\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))) em \(String(format: "%.2f", duration))s (\(String(format: "%.1f", mbPerSec)) MB/s)")

        sendResponse("226 Transfer complete")

        guard let url else { return }

        // If camera uploaded using a temp name (e.g. .tmp or ~prefix), wait for RNFR/RNTO before importing
        if Self.isTemporaryFilename(filename) {
            stagedFiles[virtualPath] = url
            log("Aguardando RNFR/RNTO para arquivo temporário: \(filename)")
        } else {
            let completed = FTPCompletedFile(
                tempFileURL: url,
                filename: filename,
                virtualPath: virtualPath,
                byteCount: bytes,
                durationSeconds: duration,
                remoteAddress: remoteAddress
            )
            delegate?.ftpSessionDidCompleteFile(self, file: completed)
        }
    }

    private func abortActiveTransfer() {
        isTransferring = false
        try? activeUploadHandle?.close()
        activeUploadHandle = nil
        if let url = activeUploadURL {
            try? FileManager.default.removeItem(at: url)
        }
        activeUploadURL = nil
        activeUploadFilename = nil
        activeUploadVirtualPath = nil
        activeUploadBytes = 0
        teardownDataChannel()
    }

    private func handleRNFR(_ arg: String) {
        let virtualPath = normalizePath(arg)
        renameFromPath = virtualPath
        sendResponse("350 Ready for RNTO")
    }

    private func handleRNTO(_ arg: String) {
        guard let fromPath = renameFromPath else {
            sendResponse("503 Bad sequence of commands (RNFR required)")
            return
        }
        renameFromPath = nil
        let toPath = normalizePath(arg)
        let newFilename = (toPath as NSString).lastPathComponent

        if let existingURL = stagedFiles.removeValue(forKey: fromPath) {
            let newURL = stagingDirectory.appendingPathComponent("\(UUID().uuidString)_\(newFilename)")
            do {
                try FileManager.default.moveItem(at: existingURL, to: newURL)
                let size = knownFileSizes[fromPath] ?? ((try? FileManager.default.attributesOfItem(atPath: newURL.path)[.size] as? UInt64) ?? 0)
                knownFileSizes[toPath] = size
                sendResponse("250 Rename successful")

                let completed = FTPCompletedFile(
                    tempFileURL: newURL,
                    filename: newFilename,
                    virtualPath: toPath,
                    byteCount: size,
                    durationSeconds: 0.1,
                    remoteAddress: remoteAddress
                )
                delegate?.ftpSessionDidCompleteFile(self, file: completed)
            } catch {
                log("Erro ao renomear arquivo temporário: \(error.localizedDescription)")
                sendResponse("550 Rename failed")
            }
        } else {
            // File may already have been imported immediately on STOR; acknowledge cleanly
            sendResponse("250 Rename successful")
        }
    }

    private func handleDELE(_ arg: String) {
        let virtualPath = normalizePath(arg)
        knownFileSizes.removeValue(forKey: virtualPath)
        if let url = stagedFiles.removeValue(forKey: virtualPath) {
            try? FileManager.default.removeItem(at: url)
        }
        sendResponse("250 File deleted")
    }

    // MARK: - Helpers

    private func resolveLocalIPv4() -> String {
        if let localEndpoint = controlConnection.currentPath?.localEndpoint,
           let ip = Self.extractIPString(from: localEndpoint),
           ip.split(separator: ".").count == 4,
           ip != "0.0.0.0" {
            return ip
        }
        return delegate?.ftpSessionResolveLocalIP(self, forRemoteIP: remoteAddress) ?? "172.20.10.1"
    }

    static func extractIPString(from endpoint: NWEndpoint) -> String? {
        guard case let .hostPort(host, _) = endpoint else { return nil }
        switch host {
        case .ipv4(let addr):
            let bytes = addr.rawValue
            guard bytes.count == 4 else { return nil }
            return "\(bytes[0]).\(bytes[1]).\(bytes[2]).\(bytes[3])"
        case .ipv6(let addr):
            let bytes = addr.rawValue
            // Check IPv4-mapped IPv6 address (::ffff:a.b.c.d)
            if bytes.count == 16,
               bytes[0..<10].allSatisfy({ $0 == 0 }),
               bytes[10] == 0xFF, bytes[11] == 0xFF {
                return "\(bytes[12]).\(bytes[13]).\(bytes[14]).\(bytes[15])"
            }
            return nil
        case .name(let name, _):
            return name
        @unknown default:
            return nil
        }
    }

    static func isTemporaryFilename(_ filename: String) -> Bool {
        let lower = filename.lowercased()
        return lower.hasSuffix(".tmp")
            || lower.hasSuffix(".part")
            || lower.hasPrefix("~")
            || lower.hasPrefix(".")
    }

    private func log(_ message: String) {
        delegate?.ftpSessionDidLog(self, message: message)
    }

    private func close() {
        guard !isClosed else { return }
        isClosed = true
        abortActiveTransfer()
        for (_, url) in stagedFiles {
            try? FileManager.default.removeItem(at: url)
        }
        stagedFiles.removeAll()
        controlConnection.stateUpdateHandler = nil
        controlConnection.cancel()
        delegate?.ftpSessionDidClose(self)
    }
}
