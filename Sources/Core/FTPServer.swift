import Foundation
import Network

final class FTPServer: FTPSessionDelegate {
    private let queue = DispatchQueue(label: "com.personal.canondrop.ftpserver")
    private var listener: NWListener?
    private var sessions: [UUID: FTPSession] = [:]
    private let stagingDirectory: URL
    private let configProvider: () -> FTPServerConfig
    private let localIPResolver: (String?) -> String

    var onStateChanged: ((Bool, String?) -> Void)?
    var onClientCountChanged: ((Int, [String]) -> Void)?
    var onTransferProgress: ((FTPTransferProgress) -> Void)?
    var onFileCompleted: ((FTPCompletedFile) -> Void)?
    var onLog: ((String) -> Void)?

    private(set) var isRunning = false
    private(set) var boundPort: UInt16 = 0

    init(
        stagingDirectory: URL,
        configProvider: @escaping () -> FTPServerConfig,
        localIPResolver: @escaping (String?) -> String
    ) {
        self.stagingDirectory = stagingDirectory
        self.configProvider = configProvider
        self.localIPResolver = localIPResolver
    }

    func start() {
        queue.async { [weak self] in
            self?.startOnQueue()
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopOnQueue()
        }
    }

    func restart() {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopOnQueue()
            self.startOnQueue()
        }
    }

    private func startOnQueue() {
        if listener != nil { return }

        let config = configProvider()
        guard let port = NWEndpoint.Port(rawValue: config.port) else {
            onStateChanged?(false, "Porta inválida: \(config.port)")
            return
        }

        // Clean up any leftover staging files from a prior crash
        try? FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.acceptLocalOnly = false

        do {
            let newListener = try NWListener(using: params, on: port)
            self.listener = newListener

            newListener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.isRunning = true
                    self.boundPort = newListener.port?.rawValue ?? config.port
                    self.onLog?("Servidor FTP ativo na porta \(self.boundPort)")
                    self.onStateChanged?(true, nil)
                case .failed(let error):
                    self.isRunning = false
                    self.onLog?("Falha no servidor FTP: \(error.localizedDescription)")
                    self.listener?.cancel()
                    self.listener = nil
                    self.onStateChanged?(false, error.localizedDescription)
                case .waiting(let error):
                    self.onLog?("Aguardando rede: \(error.localizedDescription)")
                case .cancelled:
                    self.isRunning = false
                    self.onStateChanged?(false, nil)
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] conn in
                guard let self else {
                    conn.cancel()
                    return
                }
                let session = FTPSession(
                    connection: conn,
                    stagingDirectory: self.stagingDirectory,
                    configProvider: self.configProvider,
                    delegate: self
                )
                self.sessions[session.id] = session
                self.notifyClientsChanged()
                session.start()
            }

            newListener.start(queue: queue)
        } catch {
            isRunning = false
            onLog?("Não foi possível iniciar servidor na porta \(config.port): \(error.localizedDescription)")
            onStateChanged?(false, error.localizedDescription)
        }
    }

    private func stopOnQueue() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        isRunning = false

        let activeSessions = Array(sessions.values)
        sessions.removeAll()
        for session in activeSessions {
            session.stop()
        }
        notifyClientsChanged()
        onLog?("Servidor FTP encerrado")
        onStateChanged?(false, nil)
    }

    private func notifyClientsChanged() {
        let addresses = Array(Set(sessions.values.map(\.remoteAddress))).sorted()
        onClientCountChanged?(sessions.count, addresses)
    }

    // MARK: - FTPSessionDelegate

    func ftpSessionDidLog(_ session: FTPSession, message: String) {
        onLog?(message)
    }

    func ftpSessionDidUpdateProgress(_ session: FTPSession, progress: FTPTransferProgress) {
        onTransferProgress?(progress)
    }

    func ftpSessionDidCompleteFile(_ session: FTPSession, file: FTPCompletedFile) {
        onFileCompleted?(file)
    }

    func ftpSessionDidClose(_ session: FTPSession) {
        queue.async { [weak self] in
            guard let self else { return }
            self.sessions.removeValue(forKey: session.id)
            self.notifyClientsChanged()
        }
    }

    func ftpSessionResolveLocalIP(_ session: FTPSession, forRemoteIP remoteIP: String?) -> String {
        localIPResolver(remoteIP)
    }
}
