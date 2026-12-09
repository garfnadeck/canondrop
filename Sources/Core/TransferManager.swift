import CoreLocation
import Foundation
import Observation
import Photos
import UIKit
import UserNotifications

struct LogEntry: Identifiable {
    let id = UUID()
    let timestamp: Date
    let message: String
}

struct ActiveTransferState {
    let filename: String
    let bytesReceived: UInt64
    let bytesPerSecond: Double
}

@Observable
@MainActor
final class TransferManager {
    let settings = AppSettings()
    let networkMonitor = NetworkMonitor()
    let backgroundKeeper = BackgroundKeeper()
    let photoImporter = PhotoImporter()
    let driveSync: GoogleDriveSyncManager
    let lightroomSync: LightroomSyncManager
    let ccapi: CCAPIClient
    let youtubeLive = YouTubeLiveStreamer()
    let otaUpdater = OTAUpdateManager()

    private var ftpServer: FTPServer!
    private let historyFileURL: URL

    var isServerRunning = false
    var serverError: String?
    var connectedClientCount = 0
    var connectedClientIPs: [String] = []
    var activeTransfer: ActiveTransferState?
    var transferredItems: [TransferredMediaItem] = []
    var logs: [LogEntry] = []

    var totalBytesTransferred: UInt64 = 0
    var photosPermissionStatus: PHAuthorizationStatus = .notDetermined

    var isCameraConnected: Bool {
        connectedClientCount > 0 || ccapi.isConnected
    }

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let stagingDir = caches.appendingPathComponent("FTPStaging", isDirectory: true)
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let historyDir = appSupport.appendingPathComponent("CanonDrop", isDirectory: true)
        try? FileManager.default.createDirectory(at: historyDir, withIntermediateDirectories: true)
        self.historyFileURL = historyDir.appendingPathComponent("session_history.json")

        self.driveSync = GoogleDriveSyncManager(settings: settings, networkMonitor: networkMonitor)
        self.lightroomSync = LightroomSyncManager(settings: settings, networkMonitor: networkMonitor)
        self.ccapi = CCAPIClient(settings: settings, stagingDirectory: stagingDir)

        self.ftpServer = FTPServer(
            stagingDirectory: stagingDir,
            configProvider: { [weak settings] in
                FTPServerConfig(
                    port: settings?.ftpPort ?? 2121,
                    allowAnonymous: settings?.allowAnonymous ?? true,
                    username: settings?.ftpUsername ?? "canon",
                    password: settings?.ftpPassword ?? "1234"
                )
            },
            localIPResolver: { [weak networkMonitor] remoteIP in
                networkMonitor?.bestLocalIP(forRemoteIP: remoteIP) ?? "172.20.10.1"
            }
        )

        setupCallbacks()
        loadHistory()
        photosPermissionStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        networkMonitor.start()

        if settings.autoStartServer {
            startServer()
        }

        driveSync.processQueueIfPossible()
        lightroomSync.processQueueIfPossible()
    }

    private func setupCallbacks() {
        backgroundKeeper.onLog = { [weak self] msg in
            Task { @MainActor in self?.appendLog(msg) }
        }

        driveSync.onLog = { [weak self] msg in
            Task { @MainActor in self?.appendLog(msg) }
        }

        lightroomSync.onLog = { [weak self] msg in
            Task { @MainActor in self?.appendLog(msg) }
        }

        ccapi.onLog = { [weak self] msg in
            Task { @MainActor in self?.appendLog(msg) }
        }

        youtubeLive.onLog = { [weak self] msg in
            Task { @MainActor in self?.appendLog(msg) }
        }

        ccapi.onLiveViewFrame = { [weak self] frame in
            self?.youtubeLive.updateLatestFrame(frame)
        }

        ccapi.onConnectionChanged = { [weak self] connected in
            Task { @MainActor in
                if !connected {
                    self?.youtubeLive.stop()
                }
                self?.syncBackgroundKeeper()
            }
        }

        ccapi.onTransferProgress = { [weak self] progress in
            Task { @MainActor in
                if let progress {
                    self?.activeTransfer = ActiveTransferState(
                        filename: progress.filename,
                        bytesReceived: progress.bytesReceived,
                        bytesPerSecond: progress.bytesPerSecond
                    )
                } else {
                    self?.activeTransfer = nil
                }
            }
        }

        ccapi.onFileDownloaded = { [weak self] completed in
            Task { @MainActor in
                await self?.handleCompletedFile(completed)
            }
        }

        driveSync.onEntryUploaded = { [weak self] filename in
            Task { @MainActor in
                guard let self else { return }
                if let idx = self.transferredItems.firstIndex(where: { $0.filename == filename && $0.queuedForGoogleDrive && !$0.uploadedToGoogleDrive }) {
                    self.transferredItems[idx].uploadedToGoogleDrive = true
                    self.saveHistory()
                }
            }
        }

        lightroomSync.onEntryUploaded = { [weak self] filename in
            Task { @MainActor in
                guard let self else { return }
                if let idx = self.transferredItems.firstIndex(where: { $0.filename == filename && $0.queuedForLightroom && !$0.uploadedToLightroom }) {
                    self.transferredItems[idx].uploadedToLightroom = true
                    self.saveHistory()
                }
            }
        }

        networkMonitor.onNetworkChanged = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                let ipSummary = self.networkMonitor.allEndpoints.map { "\($0.label): \($0.ipAddress)" }.joined(separator: " | ")
                if !ipSummary.isEmpty {
                    self.appendLog("Rede atualizada → \(ipSummary)")
                }
                self.driveSync.handleNetworkOrPolicyChange()
                self.lightroomSync.handleNetworkOrPolicyChange()
            }
        }

        ftpServer.onStateChanged = { [weak self] running, error in
            Task { @MainActor in
                guard let self else { return }
                self.isServerRunning = running
                self.serverError = error
                self.syncBackgroundKeeper()
                self.syncIdleTimer()
            }
        }

        ftpServer.onClientCountChanged = { [weak self] count, ips in
            Task { @MainActor in
                guard let self else { return }
                self.connectedClientCount = count
                self.connectedClientIPs = ips
                if count == 0 {
                    self.activeTransfer = nil
                }
            }
        }

        ftpServer.onTransferProgress = { [weak self] progress in
            Task { @MainActor in
                self?.activeTransfer = ActiveTransferState(
                    filename: progress.filename,
                    bytesReceived: progress.bytesReceived,
                    bytesPerSecond: progress.bytesPerSecond
                )
            }
        }

        ftpServer.onFileCompleted = { [weak self] completed in
            Task { @MainActor in
                await self?.handleCompletedFile(completed)
            }
        }

        ftpServer.onLog = { [weak self] msg in
            Task { @MainActor in
                self?.appendLog(msg)
            }
        }
    }

    // MARK: - External Folder Bookmark

    func saveExternalFolder(url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        do {
            let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            settings.externalFolderBookmark = bookmark
            settings.externalFolderName = url.lastPathComponent
            appendLog("Pasta externa selecionada: \(url.lastPathComponent)")
        } catch {
            appendLog("Erro ao salvar pasta externa: \(error.localizedDescription)")
        }
    }

    func clearExternalFolder() {
        settings.externalFolderBookmark = nil
        settings.externalFolderName = nil
    }

    // MARK: - Server Controls

    func startServer() {
        serverError = nil
        requestPermissionsIfNeeded()
        ftpServer.start()
        syncBackgroundKeeper()
        syncIdleTimer()
    }

    func stopServer() {
        ftpServer.stop()
        activeTransfer = nil
        backgroundKeeper.stopAll()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func toggleServer() {
        if isServerRunning {
            stopServer()
        } else {
            startServer()
        }
    }

    func restartServer() {
        ftpServer.restart()
    }

    func syncBackgroundKeeper() {
        let needsKeepAlive = isServerRunning || (ccapi.isConnected && settings.ccapiAutoDownload)
        backgroundKeeper.update(
            serverRunning: needsKeepAlive,
            mode: settings.backgroundMode,
            geotagEnabled: settings.geotagPhotos
        )
    }

    func syncIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = isServerRunning && settings.keepScreenAwakeWhenOpen
    }

    func requestPermissionsIfNeeded() {
        Task {
            let status = await photoImporter.requestPhotosPermission()
            await MainActor.run {
                self.photosPermissionStatus = status
            }
        }

        if settings.notificationStyle != .off {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge]) { _, _ in }
        }
    }

    func clearHistory() {
        transferredItems.removeAll()
        totalBytesTransferred = 0
        try? FileManager.default.removeItem(at: historyFileURL)
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let thumbsDir = appSupport.appendingPathComponent("CanonDrop/Thumbnails", isDirectory: true)
        if let files = try? FileManager.default.contentsOfDirectory(at: thumbsDir, includingPropertiesForKeys: nil) {
            for f in files { try? FileManager.default.removeItem(at: f) }
        }
    }

    func clearLogs() {
        logs.removeAll()
    }

    func shareableLocalRAWURLs() -> [URL] {
        var urls: [URL] = []
        for item in transferredItems where item.format == .raw {
            if let url = item.savedFileURL, FileManager.default.fileExists(atPath: url.path) {
                urls.append(url)
            }
        }
        return urls
    }

    func shareableFavoriteURLs() -> [URL] {
        var urls: [URL] = []
        for item in transferredItems where item.curationFlag == .favorite {
            if let url = item.savedFileURL, FileManager.default.fileExists(atPath: url.path) {
                urls.append(url)
            } else if let thumb = item.thumbnailPath, FileManager.default.fileExists(atPath: thumb) {
                urls.append(URL(fileURLWithPath: thumb))
            }
        }
        return urls
    }

    private func saveHistory() {
        let snapshot = Array(transferredItems.prefix(500))
        let targetURL = historyFileURL
        Task.detached(priority: .utility) {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            if let data = try? encoder.encode(snapshot) {
                try? data.write(to: targetURL, options: .atomic)
            }
        }
    }

    private func loadHistory() {
        guard FileManager.default.fileExists(atPath: historyFileURL.path),
              let data = try? Data(contentsOf: historyFileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let items = try? decoder.decode([TransferredMediaItem].self, from: data) {
            transferredItems = items
            totalBytesTransferred = items.reduce(0) { $0 + $1.byteCount }
        }
    }

    func setCurationFlag(itemID: UUID, flag: CurationFlag) {
        guard let idx = transferredItems.firstIndex(where: { $0.id == itemID }) else { return }
        let current = transferredItems[idx]
        let nextFlag: CurationFlag = (current.curationFlag == flag) ? .none : flag
        transferredItems[idx].curationFlag = nextFlag

        // When curation approval mode is active, tapping ★ immediately sends the photo to cloud
        if nextFlag == .favorite && current.pendingApprovalForCloud,
           let fileURL = current.savedFileURL,
           FileManager.default.fileExists(atPath: fileURL.path) {
            let wantLR = (current.format == .raw && settings.rawDestination == .adobeLightroom) ||
                (current.format != .raw && settings.lightroomSyncAllFormats)
            let wantDrive = (current.format == .raw && settings.rawDestination == .googleDrive) ||
                (current.format != .raw && settings.googleDriveSyncAllFormats)

            let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? UInt64) ?? current.byteCount
            let loc: CLLocation? = {
                if let lat = current.latitude, let lon = current.longitude {
                    return CLLocation(
                        coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                        altitude: current.altitude ?? 0,
                        horizontalAccuracy: 10,
                        verticalAccuracy: current.altitude != nil ? 10 : -1,
                        timestamp: current.timestamp
                    )
                }
                return nil
            }()

            var labels: [String] = []
            if wantLR && !current.queuedForLightroom {
                if lightroomSync.enqueueFile(from: fileURL, originalFilename: current.filename, byteCount: size, location: loc) != nil {
                    transferredItems[idx].queuedForLightroom = true
                    labels.append("Adobe Lightroom")
                }
            }
            if wantDrive && !current.queuedForGoogleDrive {
                if driveSync.enqueueFile(from: fileURL, originalFilename: current.filename, byteCount: size) != nil {
                    transferredItems[idx].queuedForGoogleDrive = true
                    labels.append("Google Drive")
                }
            }
            if !labels.isEmpty {
                transferredItems[idx].pendingApprovalForCloud = false
                transferredItems[idx].savedDestinationLabel = labels.joined(separator: " + ")
                appendLog("★ Aprovada \(current.filename) → enviada para \(transferredItems[idx].savedDestinationLabel)")
            }
        }
        saveHistory()
    }

    // MARK: - File Import Pipeline

    private func handleCompletedFile(_ completed: FTPCompletedFile) async {
        activeTransfer = nil

        guard settings.shouldAccept(filename: completed.filename) else {
            try? FileManager.default.removeItem(at: completed.tempFileURL)
            appendLog("Arquivo ignorado pelo filtro de formato: \(completed.filename)")
            return
        }

        let location = settings.geotagPhotos ? backgroundKeeper.latestLocation : nil
        let item = await photoImporter.importFile(
            tempURL: completed.tempFileURL,
            filename: completed.filename,
            byteCount: completed.byteCount,
            durationSeconds: completed.durationSeconds,
            destination: settings.destination,
            rawDestination: settings.rawDestination,
            albumName: settings.albumName,
            externalFolderBookmark: settings.externalFolderBookmark,
            externalFolderName: settings.externalFolderName,
            organizeByDate: settings.googleDriveOrganizeByDate,
            syncAllToGoogleDrive: settings.googleDriveSyncAllFormats,
            syncAllToLightroom: settings.lightroomSyncAllFormats,
            curationApprovalBeforeCloud: settings.curationApprovalBeforeCloud,
            location: location,
            enqueueToGoogleDrive: { [weak driveSync] url, filename, byteCount in
                driveSync?.enqueueFile(from: url, originalFilename: filename, byteCount: byteCount)
            },
            enqueueToLightroom: { [weak lightroomSync] url, filename, byteCount, location in
                lightroomSync?.enqueueFile(from: url, originalFilename: filename, byteCount: byteCount, location: location)
            }
        )

        transferredItems.insert(item, at: 0)
        if transferredItems.count > 500 {
            transferredItems.removeLast(transferredItems.count - 500)
        }
        totalBytesTransferred += item.byteCount
        saveHistory()

        if let err = item.errorMessage {
            appendLog("Aviso ao importar \(item.filename): \(err)")
        } else {
            appendLog("Salvo \(item.filename) → \(item.savedDestinationLabel)")
        }

        if UIApplication.shared.applicationState != .active {
            sendTransferNotification(for: item)
        }
    }

    private func appendLog(_ message: String) {
        logs.insert(LogEntry(timestamp: Date(), message: message), at: 0)
        if logs.count > 300 {
            logs.removeLast(logs.count - 300)
        }
    }

    private func sendTransferNotification(for item: TransferredMediaItem) {
        let style = settings.notificationStyle
        guard style != .off else { return }

        let content = UNMutableNotificationContent()
        content.sound = nil

        let identifier: String
        switch style {
        case .singlePassiveSummary:
            let count = transferredItems.count
            let camLabel = ccapi.isConnected ? ccapi.cameraName : "CanonDrop"
            content.title = count == 1 ? "\(camLabel) • 1 foto recebida" : "\(camLabel) • \(count) fotos recebidas"
            content.body = "Última: \(item.filename) (\(item.format.rawValue) • \(item.formattedSize)) → \(item.savedDestinationLabel)"
            content.interruptionLevel = .passive
            identifier = "canondrop.transfer.summary"
        case .everyPhoto:
            content.title = "Foto recebida: \(item.filename)"
            content.body = "\(item.format.rawValue) • \(item.formattedSize) → \(item.savedDestinationLabel)"
            content.interruptionLevel = .active
            identifier = UUID().uuidString
        case .off:
            return
        }

        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
