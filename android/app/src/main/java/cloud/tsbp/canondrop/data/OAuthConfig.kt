package cloud.tsbp.canondrop.data

import android.util.Base64
import cloud.tsbp.canondrop.BuildConfig
import org.json.JSONObject

/**
 * Decodes build-time obfuscated OAuth credentials injected from local `secrets.properties`.
 * Official keys are never committed to Git and never displayed in the app UI.
 */
object OAuthConfig {
    private data class Decoded(
        val googleAndroidClientId: String = "",
        val adobeClientId: String = "",
        val adobeClientSecret: String = "",
        val adobeRedirectUri: String = ""
    )

    private val decoded: Decoded by lazy {
        runCatching {
            val raw = Base64.decode(BuildConfig.OAUTH_CONFIG_BLOB, Base64.DEFAULT)
            if (raw.size <= 36) return@runCatching Decoded()
            val magic = String(raw, 0, 4, Charsets.US_ASCII)
            if (magic != "CD01") return@runCatching Decoded()
            val pad = raw.copyOfRange(4, 36)
            val plain = ByteArray(raw.size - 36)
            for (i in plain.indices) {
                plain[i] = (raw[36 + i].toInt() xor pad[i % pad.size].toInt()).toByte()
            }
            val json = JSONObject(String(plain, Charsets.UTF_8))
            Decoded(
                googleAndroidClientId = json.optString("google_android_client_id", "").trim(),
                adobeClientId = json.optString("adobe_lightroom_client_id", "").trim(),
                adobeClientSecret = json.optString("adobe_lightroom_client_secret", "").trim(),
                adobeRedirectUri = json.optString("adobe_lightroom_redirect_uri", "").trim()
            )
        }.getOrDefault(Decoded())
    }

    val builtInGoogleClientId: String get() = decoded.googleAndroidClientId
    val builtInAdobeClientId: String get() = decoded.adobeClientId
    val builtInAdobeClientSecret: String get() = decoded.adobeClientSecret
    val builtInAdobeRedirectUri: String
        get() = decoded.adobeRedirectUri.ifBlank { "https://garfnadeck.github.io/canondrop/lightroom-callback.html" }
    val builtInAdobeRedirectScheme: String
        get() {
            val uri = builtInAdobeRedirectUri
            val idx = uri.indexOf("://")
            if (idx > 0) {
                val scheme = uri.substring(0, idx)
                if (scheme != "http" && scheme != "https") return scheme
            }
            return ""
        }

    val hasBuiltInGoogleClientId: Boolean get() = builtInGoogleClientId.isNotEmpty()
    val hasBuiltInAdobeClientId: Boolean get() = builtInAdobeClientId.isNotEmpty()
}
