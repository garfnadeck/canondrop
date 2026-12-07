package cloud.tsbp.canondrop.core

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL

data class OtaReleaseInfo(
    val tagName: String,
    val version: String,
    val title: String,
    val notes: String,
    val htmlUrl: String?,
    val apkDownloadUrl: String?,
    val apkSizeBytes: Long
)

data class OtaState(
    val currentVersion: String = "1.1.0",
    val isChecking: Boolean = false,
    val isDownloading: Boolean = false,
    val downloadProgress: Float = 0f,
    val hasUpdate: Boolean = false,
    val latestRelease: OtaReleaseInfo? = null,
    val statusMessage: String = "Toque para verificar atualizações no GitHub.",
    val errorMessage: String? = null
)

class OtaUpdateManager(
    private val context: Context,
    private val onLog: (String) -> Unit
) {
    companion object {
        const val GITHUB_REPO = "garfnadeck/canondrop"
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val installedVersion: String = runCatching {
        context.packageManager.getPackageInfo(context.packageName, 0).versionName ?: "1.1.0"
    }.getOrDefault("1.1.0")

    private val _state = MutableStateFlow(OtaState(currentVersion = installedVersion))
    val state: StateFlow<OtaState> = _state.asStateFlow()

    fun checkForUpdates() {
        if (_state.value.isChecking || _state.value.isDownloading) return
        _state.update {
            it.copy(
                isChecking = true,
                errorMessage = null,
                statusMessage = "Consultando GitHub Releases..."
            )
        }

        scope.launch {
            runCatching {
                val url = URL("https://api.github.com/repos/$GITHUB_REPO/releases/latest")
                val conn = (url.openConnection() as HttpURLConnection).apply {
                    connectTimeout = 10_000
                    readTimeout = 10_000
                    setRequestProperty("Accept", "application/vnd.github+json")
                    setRequestProperty("User-Agent", "CanonDrop-Android/$installedVersion")
                }
                val code = conn.responseCode
                if (code == 404) {
                    _state.update {
                        it.copy(
                            isChecking = false,
                            hasUpdate = false,
                            statusMessage = "Nenhum release publicado ainda no GitHub."
                        )
                    }
                    return@launch
                }
                if (code !in 200..299) {
                    throw IllegalStateException("GitHub retornou HTTP $code.")
                }
                val body = conn.inputStream.bufferedReader().readText()
                val json = JSONObject(body)
                val tag = json.optString("tag_name")
                val cleanVer = tag.trim().removePrefix("v").removePrefix("V")
                val title = json.optString("name").ifBlank { tag }
                val notes = json.optString("body")
                val htmlUrl = json.optString("html_url").ifBlank { null }

                var apkUrl: String? = null
                var apkSize = 0L
                val assets = json.optJSONArray("assets")
                if (assets != null) {
                    for (i in 0 until assets.length()) {
                        val a = assets.optJSONObject(i) ?: continue
                        val name = a.optString("name").lowercase()
                        if (name.endsWith(".apk")) {
                            apkUrl = a.optString("browser_download_url").ifBlank { null }
                            apkSize = a.optLong("size", 0L)
                            break
                        }
                    }
                }

                val release = OtaReleaseInfo(tag, cleanVer, title, notes, htmlUrl, apkUrl, apkSize)
                val newer = isNewer(cleanVer, installedVersion)
                _state.update {
                    it.copy(
                        isChecking = false,
                        hasUpdate = newer,
                        latestRelease = release,
                        statusMessage = if (newer) "Nova versão $tag disponível!" else "Você já está na versão mais recente (v$installedVersion)."
                    )
                }
                onLog("OTA: versão instalada v$installedVersion, último release $tag")
            }.onFailure { err ->
                _state.update {
                    it.copy(
                        isChecking = false,
                        errorMessage = "Erro ao consultar GitHub: ${err.message}",
                        statusMessage = "Não foi possível verificar atualizações."
                    )
                }
            }
        }
    }

    fun downloadAndInstallApk(activityContext: Context) {
        val apkUrl = _state.value.latestRelease?.apkDownloadUrl ?: return
        if (_state.value.isDownloading) return

        // On Android 8+, check "Install unknown apps" permission first
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !context.packageManager.canRequestPackageInstalls()) {
            _state.update {
                it.copy(
                    errorMessage = "Ative 'Permitir desta fonte' para o CanonDrop nas configurações do Android e toque novamente em Baixar e Instalar."
                )
            }
            runCatching {
                val intent = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES).apply {
                    data = Uri.parse("package:${context.packageName}")
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                activityContext.startActivity(intent)
            }
            return
        }

        _state.update {
            it.copy(
                isDownloading = true,
                downloadProgress = 0f,
                errorMessage = null,
                statusMessage = "Baixando atualização via Wi-Fi..."
            )
        }

        scope.launch {
            runCatching {
                val dir = File(context.cacheDir, "OtaUpdates").apply { mkdirs() }
                val outFile = File(dir, "CanonDrop-update.apk")
                if (outFile.exists()) outFile.delete()

                val conn = (URL(apkUrl).openConnection() as HttpURLConnection).apply {
                    instanceFollowRedirects = true
                    connectTimeout = 15_000
                    readTimeout = 30_000
                    setRequestProperty("User-Agent", "CanonDrop-Android/$installedVersion")
                }
                val code = conn.responseCode
                if (code !in 200..299) {
                    throw IllegalStateException("Download falhou (HTTP $code)")
                }
                val total = conn.contentLengthLong.takeIf { it > 0 } ?: (_state.value.latestRelease?.apkSizeBytes ?: 0L)
                var received = 0L
                val buf = ByteArray(32 * 1024)
                conn.inputStream.use { input ->
                    FileOutputStream(outFile).use { output ->
                        while (true) {
                            val n = input.read(buf)
                            if (n < 0) break
                            output.write(buf, 0, n)
                            received += n
                            if (total > 0) {
                                _state.update { it.copy(downloadProgress = (received.toFloat() / total.toFloat()).coerceIn(0f, 1f)) }
                            }
                        }
                    }
                }

                _state.update {
                    it.copy(
                        isDownloading = false,
                        downloadProgress = 1f,
                        statusMessage = "Download concluído! Abrindo instalador..."
                    )
                }
                onLog("OTA: APK baixado (${outFile.length() / 1024} KB), iniciando instalação")

                val apkUri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", outFile)
                val installIntent = Intent(Intent.ACTION_VIEW).apply {
                    setDataAndType(apkUri, "application/vnd.android.package-archive")
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                activityContext.startActivity(installIntent)
            }.onFailure { err ->
                _state.update {
                    it.copy(
                        isDownloading = false,
                        errorMessage = "Falha ao baixar APK: ${err.message}",
                        statusMessage = "Erro no download OTA."
                    )
                }
            }
        }
    }

    private fun isNewer(remote: String, local: String): Boolean {
        val r = remote.split(".").mapNotNull { it.toIntOrNull() }
        val l = local.split(".").mapNotNull { it.toIntOrNull() }
        val max = maxOf(r.size, l.size)
        for (i in 0 until max) {
            val rv = r.getOrElse(i) { 0 }
            val lv = l.getOrElse(i) { 0 }
            if (rv != lv) return rv > lv
        }
        return false
    }
}
