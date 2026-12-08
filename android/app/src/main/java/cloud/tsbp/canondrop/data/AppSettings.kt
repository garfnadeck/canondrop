package cloud.tsbp.canondrop.data

import android.content.Context
import android.content.SharedPreferences
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

enum class SaveDestination(val key: String, val title: String, val subtitle: String) {
    GALLERY_ONLY("gallery", "Galeria (Fotos)", "Salva direto no álbum da câmera na Galeria do tablet."),
    FILES_ONLY("files", "Pasta Local / microSD", "Salva na pasta escolhida ou em Documentos/CanonDrop."),
    BOTH("both", "Galeria + Pasta Local", "Salva na Galeria e mantém cópia na pasta local.")
}

enum class RawDestination(val key: String, val title: String, val subtitle: String) {
    GOOGLE_DRIVE("google_drive", "Google Drive (Upload Automático)", "Sobe cRAW (.CR3) direto para o Google Drive em 2º plano sem encher a Galeria."),
    ADOBE_LIGHTROOM("adobe_lightroom", "Adobe Lightroom Cloud (Direto)", "Envia cRAW (.CR3) direto para seu catálogo e álbum no Adobe Lightroom Cloud."),
    EXTERNAL_FOLDER("external_folder", "Pasta / Cartão microSD (SAF)", "Salva cada cRAW direto na pasta ou cartão microSD que você escolher."),
    LOCAL_QUEUE("local_queue", "Fila Local (Enviar pro Lightroom)", "Guarda fora da Galeria para enviar em lote para o Lightroom Android."),
    FOLLOW_GENERAL("follow_general", "Mesmo destino das fotos", "Usa o mesmo destino configurado acima para JPEG/HEIF.")
}

enum class DriveNetworkPolicy(val key: String, val title: String, val shortLabel: String, val subtitle: String) {
    WIFI_ONLY("wifi_only", "Apenas Wi-Fi (Recomendado)", "Apenas Wi-Fi", "Guarda os cRAWs na fila e sobe automaticamente quando conectar no Wi-Fi."),
    WIFI_AND_CELLULAR("wifi_and_cellular", "Wi-Fi + Dados Móveis (5G/4G)", "Wi-Fi + 5G/4G", "Sobe imediatamente em qualquer rede com internet."),
    CELLULAR_ONLY("cellular_only", "Apenas Dados Móveis (5G/4G)", "Apenas 5G/4G", "Sobe somente quando estiver nos dados móveis.")
}

enum class AppTheme(
    val key: String,
    val title: String,
    val badge: String,
    val subtitle: String
) {
    L_SERIES_OLED("l_series_oled", "Canon L-Series OLED", "Cinema Pro", "Preto OLED puro com anel vermelho Canon L."),
    GRAPHITE_EDITORIAL("graphite_editorial", "Graphite Editorial", "Minimalista", "Grafite acetinado estilo Lightroom com acento âmbar."),
    LIQUID_GLASS_PRO("liquid_glass_pro", "Liquid Glass Pro", "Translúcido", "Azul-noite translúcido com acento safira moderno."),
    DAYLIGHT_FIELD("daylight_field", "Daylight Field (Sol)", "Claro / Sol", "Tema claro de alto contraste para usar sob sol forte.")
}

data class SettingsState(
    val autoStartServer: Boolean = true,
    val ftpPort: Int = 2121,
    val allowAnonymous: Boolean = true,
    val ftpUsername: String = "canon",
    val ftpPassword: String = "1234",
    val destination: SaveDestination = SaveDestination.GALLERY_ONLY,
    val rawDestination: RawDestination = RawDestination.GOOGLE_DRIVE,
    val albumName: String = "CanonDrop",
    val acceptJpegAndHeif: Boolean = true,
    val acceptRaw: Boolean = true,
    val acceptVideo: Boolean = true,
    val autoOpenTetherPreview: Boolean = true,
    val keepScreenOnWhenOpen: Boolean = false,
    val googleClientId: String = "",
    val googleDriveFolderName: String = "CanonDrop",
    val googleDriveOrganizeByDate: Boolean = false,
    val googleDriveSyncAllFormats: Boolean = false,
    val deleteLocalAfterDriveUpload: Boolean = true,
    val driveNetworkPolicy: DriveNetworkPolicy = DriveNetworkPolicy.WIFI_ONLY,
    val externalTreeUri: String? = null,
    val externalTreeLabel: String? = null,
    val ccapiCameraIp: String = "",
    val ccapiPort: Int = 443,
    val ccapiUseHttps: Boolean = true,
    val ccapiUsername: String = "",
    val ccapiPassword: String = "",
    val ccapiAutoDownload: Boolean = true,
    val rtmpServerUrl: String = "rtmps://a.rtmps.youtube.com/live2",
    val rtmpStreamKey: String = "",
    val rtmpBitrateKbps: Int = 2500,
    val appTheme: AppTheme = AppTheme.L_SERIES_OLED,
    val adobeClientId: String = "",
    val adobeClientSecret: String = "",
    val lightroomAlbumName: String = "",
    val lightroomAlbumId: String = "",
    val lightroomSyncAllFormats: Boolean = false,
    val geotagPhotos: Boolean = true,
    val ccapiAutoReconnect: Boolean = true,
    val curationApprovalBeforeCloud: Boolean = false
) {
    val effectiveGoogleClientId: String
        get() = googleClientId.trim().ifBlank { OAuthConfig.builtInGoogleClientId }

    val effectiveAdobeClientId: String
        get() = adobeClientId.trim().ifBlank { OAuthConfig.builtInAdobeClientId }

    val effectiveAdobeClientSecret: String
        get() = adobeClientSecret.trim().ifBlank { OAuthConfig.builtInAdobeClientSecret }

    fun shouldAccept(filename: String): Boolean {
        val ext = filename.substringAfterLast('.', "").lowercase()
        return when (ext) {
            "jpg", "jpeg", "hif", "heif", "heic", "png", "tif", "tiff" -> acceptJpegAndHeif
            "cr3", "cr2", "crw", "dng", "raw" -> acceptRaw
            "mp4", "mov", "m4v", "crm" -> acceptVideo
            else -> true
        }
    }
}

class AppSettings(context: Context) {
    private val prefs: SharedPreferences =
        context.getSharedPreferences("canondrop_prefs", Context.MODE_PRIVATE)

    private val _state = MutableStateFlow(load())
    val state: StateFlow<SettingsState> = _state.asStateFlow()

    val current: SettingsState get() = _state.value

    private fun load(): SettingsState {
        return SettingsState(
            autoStartServer = prefs.getBoolean("autoStartServer", true),
            ftpPort = prefs.getInt("ftpPort", 2121).coerceIn(1024, 65535),
            allowAnonymous = prefs.getBoolean("allowAnonymous", true),
            ftpUsername = prefs.getString("ftpUsername", "canon") ?: "canon",
            ftpPassword = prefs.getString("ftpPassword", "1234") ?: "1234",
            destination = SaveDestination.entries.firstOrNull { it.key == prefs.getString("destination", null) }
                ?: SaveDestination.GALLERY_ONLY,
            rawDestination = RawDestination.entries.firstOrNull { it.key == prefs.getString("rawDestination", null) }
                ?: RawDestination.GOOGLE_DRIVE,
            albumName = prefs.getString("albumName", "CanonDrop") ?: "CanonDrop",
            acceptJpegAndHeif = prefs.getBoolean("acceptJpegAndHeif", true),
            acceptRaw = prefs.getBoolean("acceptRaw", true),
            acceptVideo = prefs.getBoolean("acceptVideo", true),
            autoOpenTetherPreview = prefs.getBoolean("autoOpenTetherPreview", true),
            keepScreenOnWhenOpen = prefs.getBoolean("keepScreenOnWhenOpen", false),
            googleClientId = prefs.getString("googleClientId", "")?.trim().orEmpty().let { saved ->
                if (OAuthConfig.hasBuiltInGoogleClientId && saved == OAuthConfig.builtInGoogleClientId) {
                    prefs.edit().remove("googleClientId").apply()
                    ""
                } else saved
            },
            googleDriveFolderName = prefs.getString("googleDriveFolderName", "CanonDrop") ?: "CanonDrop",
            googleDriveOrganizeByDate = prefs.getBoolean("googleDriveOrganizeByDate", false),
            googleDriveSyncAllFormats = prefs.getBoolean("googleDriveSyncAllFormats", false),
            deleteLocalAfterDriveUpload = prefs.getBoolean("deleteLocalAfterDriveUpload", true),
            driveNetworkPolicy = DriveNetworkPolicy.entries.firstOrNull { it.key == prefs.getString("driveNetworkPolicy", null) }
                ?: DriveNetworkPolicy.WIFI_ONLY,
            externalTreeUri = prefs.getString("externalTreeUri", null),
            externalTreeLabel = prefs.getString("externalTreeLabel", null),
            ccapiCameraIp = prefs.getString("ccapiCameraIp", "") ?: "",
            ccapiPort = prefs.getInt("ccapiPort", 443).coerceIn(1, 65535),
            ccapiUseHttps = prefs.getBoolean("ccapiUseHttps", true),
            ccapiUsername = prefs.getString("ccapiUsername", "") ?: "",
            ccapiPassword = prefs.getString("ccapiPassword", "") ?: "",
            ccapiAutoDownload = prefs.getBoolean("ccapiAutoDownload", true),
            rtmpServerUrl = prefs.getString("rtmpServerUrl", "rtmps://a.rtmps.youtube.com/live2") ?: "rtmps://a.rtmps.youtube.com/live2",
            rtmpStreamKey = prefs.getString("rtmpStreamKey", "") ?: "",
            rtmpBitrateKbps = prefs.getInt("rtmpBitrateKbps", 2500).coerceIn(800, 8000),
            appTheme = AppTheme.entries.firstOrNull { it.key == prefs.getString("appTheme", null) }
                ?: AppTheme.L_SERIES_OLED,
            adobeClientId = prefs.getString("adobeClientId", "")?.trim().orEmpty().let { saved ->
                if (OAuthConfig.hasBuiltInAdobeClientId && saved == OAuthConfig.builtInAdobeClientId) {
                    prefs.edit().remove("adobeClientId").apply()
                    ""
                } else saved
            },
            adobeClientSecret = prefs.getString("adobeClientSecret", "") ?: "",
            lightroomAlbumName = prefs.getString("lightroomAlbumName", "") ?: "",
            lightroomAlbumId = prefs.getString("lightroomAlbumId", "") ?: "",
            lightroomSyncAllFormats = prefs.getBoolean("lightroomSyncAllFormats", false),
            geotagPhotos = prefs.getBoolean("geotagPhotos", true),
            ccapiAutoReconnect = prefs.getBoolean("ccapiAutoReconnect", true),
            curationApprovalBeforeCloud = prefs.getBoolean("curationApprovalBeforeCloud", false)
        )
    }

    fun update(transform: (SettingsState) -> SettingsState) {
        val next = transform(_state.value)
        _state.update { next }
        prefs.edit().apply {
            putBoolean("autoStartServer", next.autoStartServer)
            putInt("ftpPort", next.ftpPort)
            putBoolean("allowAnonymous", next.allowAnonymous)
            putString("ftpUsername", next.ftpUsername)
            putString("ftpPassword", next.ftpPassword)
            putString("destination", next.destination.key)
            putString("rawDestination", next.rawDestination.key)
            putString("albumName", next.albumName)
            putBoolean("acceptJpegAndHeif", next.acceptJpegAndHeif)
            putBoolean("acceptRaw", next.acceptRaw)
            putBoolean("acceptVideo", next.acceptVideo)
            putBoolean("autoOpenTetherPreview", next.autoOpenTetherPreview)
            putBoolean("keepScreenOnWhenOpen", next.keepScreenOnWhenOpen)
            putString("googleClientId", next.googleClientId.trim())
            putString("googleDriveFolderName", next.googleDriveFolderName)
            putBoolean("googleDriveOrganizeByDate", next.googleDriveOrganizeByDate)
            putBoolean("googleDriveSyncAllFormats", next.googleDriveSyncAllFormats)
            putBoolean("deleteLocalAfterDriveUpload", next.deleteLocalAfterDriveUpload)
            putString("driveNetworkPolicy", next.driveNetworkPolicy.key)
            putString("externalTreeUri", next.externalTreeUri)
            putString("externalTreeLabel", next.externalTreeLabel)
            putString("ccapiCameraIp", next.ccapiCameraIp.trim())
            putInt("ccapiPort", next.ccapiPort)
            putBoolean("ccapiUseHttps", next.ccapiUseHttps)
            putString("ccapiUsername", next.ccapiUsername)
            putString("ccapiPassword", next.ccapiPassword)
            putBoolean("ccapiAutoDownload", next.ccapiAutoDownload)
            putString("rtmpServerUrl", next.rtmpServerUrl.trim())
            putString("rtmpStreamKey", next.rtmpStreamKey.trim())
            putInt("rtmpBitrateKbps", next.rtmpBitrateKbps)
            putString("appTheme", next.appTheme.key)
            putString("adobeClientId", next.adobeClientId.trim())
            putString("adobeClientSecret", next.adobeClientSecret.trim())
            putString("lightroomAlbumName", next.lightroomAlbumName)
            putString("lightroomAlbumId", next.lightroomAlbumId)
            putBoolean("lightroomSyncAllFormats", next.lightroomSyncAllFormats)
            putBoolean("geotagPhotos", next.geotagPhotos)
            putBoolean("ccapiAutoReconnect", next.ccapiAutoReconnect)
            putBoolean("curationApprovalBeforeCloud", next.curationApprovalBeforeCloud)
            apply()
        }
    }
}
