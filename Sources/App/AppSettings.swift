import Foundation
import Observation

enum SaveDestination: String, CaseIterable, Identifiable {
    case photosOnly = "photos"
    case filesOnly = "files"
    case both = "both"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .photosOnly: return "Fototeca (Fotos)"
        case .filesOnly: return "Arquivos (Files)"
        case .both: return "Fototeca + Arquivos"
        }
    }

    var description: String {
        switch self {
        case .photosOnly: return "Salva direto no álbum da câmera no app Fotos."
        case .filesOnly: return "Salva na pasta CanonDrop dentro do app Arquivos."
        case .both: return "Salva no app Fotos e mantém cópia em Arquivos."
        }
    }
}

enum RAWDestination: String, CaseIterable, Identifiable {
    case googleDrive = "google_drive"
    case adobeLightroom = "adobe_lightroom"
    case externalFolder = "external_folder"
    case localQueueOnly = "local_queue"
    case followGeneral = "follow_general"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .googleDrive: return "Google Drive (Upload Automático)"
        case .adobeLightroom: return "Adobe Lightroom Cloud (API Oficial)"
        case .externalFolder: return "Pasta Externa (Arquivos / iCloud / Drive)"
        case .localQueueOnly: return "Fila Local (Enviar pro Lightroom)"
        case .followGeneral: return "Mesmo destino das fotos"
        }
    }

    var subtitle: String {
        switch self {
        case .googleDrive:
            return "Envia cRAW (.CR3) direto para o Google Drive em 2º plano sem passar pelo Fotos/iCloud."
        case .adobeLightroom:
            return "Envia cRAW (.CR3) direto para o seu catálogo e álbum no Adobe Lightroom Cloud."
        case .externalFolder:
            return "Salva cada cRAW direto na pasta que você escolher no app Arquivos (ex.: iCloud Drive ou Google Drive)."
        case .localQueueOnly:
            return "Guarda os cRAW fora do app Fotos para compartilhar em lote para o Lightroom."
        case .followGeneral:
            return "Usa o mesmo destino configurado acima para JPEG/HEIF."
        }
    }
}

enum BackgroundKeepAliveMode: String, CaseIterable, Identifiable {
    case silentAudio = "silent_audio"
    case locationAndAudio = "location_and_audio"
    case locationOnly = "location_only"
    case off = "off"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .silentAudio: return "Áudio Silencioso (Recomendado)"
        case .locationAndAudio: return "Áudio Silencioso + GPS"
        case .locationOnly: return "Apenas GPS em Segundo Plano"
        case .off: return "Desativado (somente app aberto)"
        }
    }

    var subtitle: String {
        switch self {
        case .silentAudio:
            return "Mantém o servidor 100% ativo com a tela bloqueada sem pausar sua música."
        case .locationAndAudio:
            return "Máxima estabilidade em segundo plano + grava GPS automático nas fotos."
        case .locationOnly:
            return "Usa atualizações de GPS para manter vivo e gravar localização nas fotos."
        case .off:
            return "O iOS suspende a transferência ~30s após sair do app."
        }
    }

    var usesAudio: Bool {
        self == .silentAudio || self == .locationAndAudio
    }

    var usesLocation: Bool {
        self == .locationOnly || self == .locationAndAudio
    }
}

enum DriveUploadNetworkPolicy: String, CaseIterable, Identifiable {
    case wifiOnly = "wifi_only"
    case wifiAndCellular = "wifi_and_cellular"
    case cellularOnly = "cellular_only"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .wifiOnly: return "Apenas Wi-Fi (Recomendado)"
        case .wifiAndCellular: return "Wi-Fi + Dados Móveis (5G/4G)"
        case .cellularOnly: return "Apenas Dados Móveis (5G/4G)"
        }
    }

    var shortLabel: String {
        switch self {
        case .wifiOnly: return "Apenas Wi-Fi"
        case .wifiAndCellular: return "Wi-Fi + 5G/4G"
        case .cellularOnly: return "Apenas 5G/4G"
        }
    }

    var subtitle: String {
        switch self {
        case .wifiOnly:
            return "Guarda os cRAWs no iPhone enquanto você fotografa na rua e sobe automaticamente ao conectar no Wi-Fi."
        case .wifiAndCellular:
            return "Sobe imediatamente usando Wi-Fi ou 5G/4G."
        case .cellularOnly:
            return "Sobe somente quando estiver nos dados móveis (5G/4G)."
        }
    }
}

enum NotificationStyle: String, CaseIterable, Identifiable {
    case singlePassiveSummary = "summary"
    case off = "off"
    case everyPhoto = "every"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .singlePassiveSummary: return "Resumo único silencioso (Recomendado)"
        case .off: return "Desativadas"
        case .everyPhoto: return "Uma por foto"
        }
    }

    var subtitle: String {
        switch self {
        case .singlePassiveSummary:
            return "Atualiza 1 única notificação sem acender a tela nem acumular alertas."
        case .off:
            return "Nenhuma notificação na tela bloqueada."
        case .everyPhoto:
            return "Mostra uma notificação individual para cada foto recebida."
        }
    }
}

@Observable
final class AppSettings {
    private let defaults = UserDefaults.standard

    var autoStartServer: Bool {
        didSet { defaults.set(autoStartServer, forKey: "autoStartServer") }
    }

    var ftpPort: UInt16 {
        didSet { defaults.set(Int(ftpPort), forKey: "ftpPort") }
    }

    var allowAnonymous: Bool {
        didSet { defaults.set(allowAnonymous, forKey: "allowAnonymous") }
    }

    var ftpUsername: String {
        didSet { defaults.set(ftpUsername, forKey: "ftpUsername") }
    }

    var ftpPassword: String {
        didSet { defaults.set(ftpPassword, forKey: "ftpPassword") }
    }

    var destination: SaveDestination {
        didSet { defaults.set(destination.rawValue, forKey: "destination") }
    }

    var rawDestination: RAWDestination {
        didSet { defaults.set(rawDestination.rawValue, forKey: "rawDestination") }
    }

    var albumName: String {
        didSet { defaults.set(albumName, forKey: "albumName") }
    }

    var acceptJPEGAndHEIF: Bool {
        didSet { defaults.set(acceptJPEGAndHEIF, forKey: "acceptJPEGAndHEIF") }
    }

    var acceptRAW: Bool {
        didSet { defaults.set(acceptRAW, forKey: "acceptRAW") }
    }

    var acceptVideo: Bool {
        didSet { defaults.set(acceptVideo, forKey: "acceptVideo") }
    }

    var backgroundMode: BackgroundKeepAliveMode {
        didSet { defaults.set(backgroundMode.rawValue, forKey: "backgroundMode") }
    }

    var geotagPhotos: Bool {
        didSet { defaults.set(geotagPhotos, forKey: "geotagPhotos") }
    }

    var notificationStyle: NotificationStyle {
        didSet { defaults.set(notificationStyle.rawValue, forKey: "notificationStyle") }
    }

    var keepScreenAwakeWhenOpen: Bool {
        didSet { defaults.set(keepScreenAwakeWhenOpen, forKey: "keepScreenAwakeWhenOpen") }
    }

    // Google Drive Direct Sync Settings (optional custom override; built-in official key stays hidden in OAuthConfig)
    var googleClientID: String {
        didSet { defaults.set(googleClientID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "googleClientID") }
    }

    var effectiveGoogleClientID: String {
        let custom = googleClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        return custom.isEmpty ? OAuthConfig.builtInGoogleClientID : custom
    }

    var googleDriveFolderName: String {
        didSet { defaults.set(googleDriveFolderName, forKey: "googleDriveFolderName") }
    }

    var googleDriveOrganizeByDate: Bool {
        didSet { defaults.set(googleDriveOrganizeByDate, forKey: "googleDriveOrganizeByDate") }
    }

    var googleDriveSyncAllFormats: Bool {
        didSet { defaults.set(googleDriveSyncAllFormats, forKey: "googleDriveSyncAllFormats") }
    }

    var deleteLocalAfterDriveUpload: Bool {
        didSet { defaults.set(deleteLocalAfterDriveUpload, forKey: "deleteLocalAfterDriveUpload") }
    }

    var googleDriveNetworkPolicy: DriveUploadNetworkPolicy {
        didSet { defaults.set(googleDriveNetworkPolicy.rawValue, forKey: "googleDriveNetworkPolicy") }
    }

    // External Folder Bookmark (Files / iCloud Drive / Google Drive File Provider)
    var externalFolderBookmark: Data? {
        didSet { defaults.set(externalFolderBookmark, forKey: "externalFolderBookmark") }
    }

    var externalFolderName: String? {
        didSet { defaults.set(externalFolderName, forKey: "externalFolderName") }
    }

    // Canon CCAPI (Live View & Remote Control)
    var ccapiCameraIP: String {
        didSet { defaults.set(ccapiCameraIP.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "ccapiCameraIP") }
    }

    var ccapiPort: Int {
        didSet { defaults.set(ccapiPort, forKey: "ccapiPort") }
    }

    var ccapiUseHTTPS: Bool {
        didSet { defaults.set(ccapiUseHTTPS, forKey: "ccapiUseHTTPS") }
    }

    var ccapiUsername: String {
        didSet { defaults.set(ccapiUsername, forKey: "ccapiUsername") }
    }

    var ccapiPassword: String {
        didSet { defaults.set(ccapiPassword, forKey: "ccapiPassword") }
    }

    var ccapiAutoDownload: Bool {
        didSet { defaults.set(ccapiAutoDownload, forKey: "ccapiAutoDownload") }
    }

    var ccapiAutoReconnect: Bool {
        didSet { defaults.set(ccapiAutoReconnect, forKey: "ccapiAutoReconnect") }
    }

    var curationApprovalBeforeCloud: Bool {
        didSet { defaults.set(curationApprovalBeforeCloud, forKey: "curationApprovalBeforeCloud") }
    }

    // YouTube / RTMP Live Streaming Settings
    var rtmpServerURL: String {
        didSet { defaults.set(rtmpServerURL.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "rtmpServerURL") }
    }

    var rtmpStreamKey: String {
        didSet { defaults.set(rtmpStreamKey.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "rtmpStreamKey") }
    }

    var rtmpBitrateKbps: Int {
        didSet { defaults.set(rtmpBitrateKbps, forKey: "rtmpBitrateKbps") }
    }

    // Visual Theme
    var appTheme: AppTheme {
        didSet { defaults.set(appTheme.rawValue, forKey: "appTheme") }
    }

    // Adobe Lightroom Cloud API Settings (optional custom override; built-in official key stays hidden in OAuthConfig)
    var adobeClientId: String {
        didSet { defaults.set(adobeClientId.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "adobeClientId") }
    }

    var adobeClientSecret: String {
        didSet { defaults.set(adobeClientSecret.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "adobeClientSecret") }
    }

    var effectiveAdobeClientID: String {
        let custom = adobeClientId.trimmingCharacters(in: .whitespacesAndNewlines)
        return custom.isEmpty ? OAuthConfig.builtInAdobeClientID : custom
    }

    var effectiveAdobeClientSecret: String {
        let custom = adobeClientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        return custom.isEmpty ? OAuthConfig.builtInAdobeClientSecret : custom
    }

    var lightroomAlbumName: String {
        didSet { defaults.set(lightroomAlbumName, forKey: "lightroomAlbumName") }
    }

    var lightroomAlbumId: String {
        didSet { defaults.set(lightroomAlbumId, forKey: "lightroomAlbumId") }
    }

    var lightroomSyncAllFormats: Bool {
        didSet { defaults.set(lightroomSyncAllFormats, forKey: "lightroomSyncAllFormats") }
    }

    init() {
        self.autoStartServer = defaults.object(forKey: "autoStartServer") as? Bool ?? true
        let savedPort = defaults.integer(forKey: "ftpPort")
        self.ftpPort = (savedPort >= 1024 && savedPort <= 65535) ? UInt16(savedPort) : 2121
        self.allowAnonymous = defaults.object(forKey: "allowAnonymous") as? Bool ?? true
        self.ftpUsername = defaults.string(forKey: "ftpUsername") ?? "canon"
        self.ftpPassword = defaults.string(forKey: "ftpPassword") ?? "1234"
        self.destination = SaveDestination(rawValue: defaults.string(forKey: "destination") ?? "") ?? .photosOnly
        self.rawDestination = RAWDestination(rawValue: defaults.string(forKey: "rawDestination") ?? "") ?? .googleDrive
        self.albumName = defaults.string(forKey: "albumName") ?? "CanonDrop"
        self.acceptJPEGAndHEIF = defaults.object(forKey: "acceptJPEGAndHEIF") as? Bool ?? true
        self.acceptRAW = defaults.object(forKey: "acceptRAW") as? Bool ?? true
        self.acceptVideo = defaults.object(forKey: "acceptVideo") as? Bool ?? true
        self.backgroundMode = BackgroundKeepAliveMode(rawValue: defaults.string(forKey: "backgroundMode") ?? "") ?? .silentAudio
        self.geotagPhotos = defaults.object(forKey: "geotagPhotos") as? Bool ?? false
        self.notificationStyle = NotificationStyle(rawValue: defaults.string(forKey: "notificationStyle") ?? "") ?? .singlePassiveSummary
        self.keepScreenAwakeWhenOpen = defaults.object(forKey: "keepScreenAwakeWhenOpen") as? Bool ?? false

        let savedGoogleClientID = (defaults.string(forKey: "googleClientID") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // Clear any legacy saved value that matches the official built-in key so it never shows in UI
        if !OAuthConfig.builtInGoogleClientID.isEmpty && savedGoogleClientID == OAuthConfig.builtInGoogleClientID {
            defaults.removeObject(forKey: "googleClientID")
            self.googleClientID = ""
        } else {
            self.googleClientID = savedGoogleClientID
        }
        self.googleDriveFolderName = defaults.string(forKey: "googleDriveFolderName") ?? "CanonDrop"
        self.googleDriveOrganizeByDate = defaults.object(forKey: "googleDriveOrganizeByDate") as? Bool ?? true
        self.googleDriveSyncAllFormats = defaults.object(forKey: "googleDriveSyncAllFormats") as? Bool ?? false
        self.deleteLocalAfterDriveUpload = defaults.object(forKey: "deleteLocalAfterDriveUpload") as? Bool ?? true
        self.googleDriveNetworkPolicy = DriveUploadNetworkPolicy(rawValue: defaults.string(forKey: "googleDriveNetworkPolicy") ?? "") ?? .wifiOnly

        self.externalFolderBookmark = defaults.data(forKey: "externalFolderBookmark")
        self.externalFolderName = defaults.string(forKey: "externalFolderName")

        self.ccapiCameraIP = defaults.string(forKey: "ccapiCameraIP") ?? ""
        let savedCCAPIPort = defaults.integer(forKey: "ccapiPort")
        self.ccapiPort = savedCCAPIPort > 0 ? savedCCAPIPort : 443
        self.ccapiUseHTTPS = defaults.object(forKey: "ccapiUseHTTPS") as? Bool ?? true
        self.ccapiUsername = defaults.string(forKey: "ccapiUsername") ?? ""
        self.ccapiPassword = defaults.string(forKey: "ccapiPassword") ?? ""
        self.ccapiAutoDownload = defaults.object(forKey: "ccapiAutoDownload") as? Bool ?? true
        self.ccapiAutoReconnect = defaults.object(forKey: "ccapiAutoReconnect") as? Bool ?? true
        self.curationApprovalBeforeCloud = defaults.object(forKey: "curationApprovalBeforeCloud") as? Bool ?? false

        self.rtmpServerURL = defaults.string(forKey: "rtmpServerURL") ?? "rtmps://a.rtmps.youtube.com/live2"
        self.rtmpStreamKey = defaults.string(forKey: "rtmpStreamKey") ?? ""
        let savedBitrate = defaults.integer(forKey: "rtmpBitrateKbps")
        self.rtmpBitrateKbps = savedBitrate > 0 ? savedBitrate : 2500
        self.appTheme = AppTheme(rawValue: defaults.string(forKey: "appTheme") ?? "") ?? .lSeriesOled

        let savedAdobeId = (defaults.string(forKey: "adobeClientId") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !OAuthConfig.builtInAdobeClientID.isEmpty && savedAdobeId == OAuthConfig.builtInAdobeClientID {
            defaults.removeObject(forKey: "adobeClientId")
            self.adobeClientId = ""
        } else {
            self.adobeClientId = savedAdobeId
        }
        self.adobeClientSecret = defaults.string(forKey: "adobeClientSecret") ?? ""
        self.lightroomAlbumName = defaults.string(forKey: "lightroomAlbumName") ?? ""
        self.lightroomAlbumId = defaults.string(forKey: "lightroomAlbumId") ?? ""
        self.lightroomSyncAllFormats = defaults.object(forKey: "lightroomSyncAllFormats") as? Bool ?? false
    }

    func shouldAccept(filename: String) -> Bool {
        let ext = (filename as NSString).pathExtension.lowercased()
        switch ext {
        case "jpg", "jpeg", "hif", "heif", "heic", "png", "tif", "tiff":
            return acceptJPEGAndHEIF
        case "cr3", "cr2", "crw", "dng", "raw":
            return acceptRAW
        case "mp4", "mov", "m4v", "crm":
            return acceptVideo
        default:
            return true
        }
    }
}
