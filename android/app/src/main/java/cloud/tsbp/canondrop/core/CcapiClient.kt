package cloud.tsbp.canondrop.core

import android.annotation.SuppressLint
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.Base64
import cloud.tsbp.canondrop.data.AppSettings
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.cert.X509Certificate
import java.util.UUID
import java.util.concurrent.atomic.AtomicInteger
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManager
import javax.net.ssl.X509TrustManager

enum class CcapiLiveViewSize(val apiValue: String, val label: String) {
    SMALL("small", "Rápido (SD)"),
    MEDIUM("medium", "HD (Médio)")
}

data class CcapiProperty(
    val value: String = "--",
    val ability: List<String> = emptyList()
)

data class CcapiState(
    val isConnected: Boolean = false,
    val isConnecting: Boolean = false,
    val isScanning: Boolean = false,
    val isReconnecting: Boolean = false,
    val cameraName: String = "Câmera Canon EOS",
    val batteryLevel: String = "--",
    val shootingMode: String = "",
    val connectionError: String? = null,
    val isLiveViewActive: Boolean = false,
    val liveViewStatus: String? = null,
    val currentFrame: Bitmap? = null,
    val frameWidth: Int = 960,
    val frameHeight: Int = 640,
    val liveViewSize: CcapiLiveViewSize = CcapiLiveViewSize.MEDIUM,
    val cameraDisplayOn: Boolean = true,
    val fps: Double = 0.0,
    val shutterAfEnabled: Boolean = true,
    val isCapturing: Boolean = false,
    val tv: CcapiProperty = CcapiProperty(),
    val av: CcapiProperty = CcapiProperty(),
    val iso: CcapiProperty = CcapiProperty(),
    val exposure: CcapiProperty = CcapiProperty()
)

private class DigestChallenge(
    val realm: String,
    val nonce: String,
    val opaque: String?,
    val qop: String?,
    val algorithm: String
) {
    private val ncCounter = AtomicInteger(0)

    fun buildHeader(method: String, uri: String, username: String, password: String): String {
        val ncHex = "%08x".format(ncCounter.incrementAndGet())
        val cnonce = UUID.randomUUID().toString().replace("-", "").take(16).lowercase()
        val digestAlgo = if (algorithm.uppercase().contains("SHA-256")) "SHA-256" else "MD5"

        fun hashHex(input: String): String {
            val bytes = MessageDigest.getInstance(digestAlgo).digest(input.toByteArray(Charsets.UTF_8))
            return bytes.joinToString("") { "%02x".format(it) }
        }

        val ha1 = hashHex("$username:$realm:$password")
        val ha2 = hashHex("${method.uppercase()}:$uri")

        val parts = mutableListOf(
            "username=\"$username\"",
            "realm=\"$realm\"",
            "nonce=\"$nonce\"",
            "uri=\"$uri\""
        )

        val response = if (qop?.contains("auth") == true) {
            parts.add("algorithm=$algorithm")
            parts.add("qop=auth")
            parts.add("nc=$ncHex")
            parts.add("cnonce=\"$cnonce\"")
            hashHex("$ha1:$nonce:$ncHex:$cnonce:auth:$ha2")
        } else {
            parts.add("algorithm=$algorithm")
            hashHex("$ha1:$nonce:$ha2")
        }

        parts.add("response=\"$response\"")
        if (!opaque.isNullOrEmpty()) {
            parts.add("opaque=\"$opaque\"")
        }
        return "Digest " + parts.joinToString(", ")
    }

    companion object {
        private val regex = Regex("""([a-zA-Z0-9_-]+)=(?:"([^"]*)"|([^,\s]*))""")

        fun parse(header: String): DigestChallenge? {
            if (!header.startsWith("Digest ", ignoreCase = true)) return null
            val body = header.substring(7)
            val params = mutableMapOf<String, String>()
            for (m in regex.findAll(body)) {
                val key = m.groupValues[1].lowercase()
                val value = m.groupValues[2].ifEmpty { m.groupValues[3] }
                params[key] = value
            }
            val realm = params["realm"] ?: return null
            val nonce = params["nonce"] ?: return null
            return DigestChallenge(
                realm = realm,
                nonce = nonce,
                opaque = params["opaque"],
                qop = params["qop"],
                algorithm = params["algorithm"] ?: "MD5"
            )
        }
    }
}

private data class HttpResult(
    val code: Int,
    val bytes: ByteArray,
    val wwwAuthenticate: String?
)

class CcapiClient(
    private val settings: AppSettings,
    private val stagingDir: File,
    private val onProgress: (FtpTransferProgress?) -> Unit,
    private val onFileDownloaded: (FtpCompletedFile) -> Unit,
    private val onLog: (String) -> Unit
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val _state = MutableStateFlow(CcapiState())
    val state: StateFlow<CcapiState> = _state.asStateFlow()

    private val endpoints = mutableMapOf<String, String>()
    private val endpointsBySuffix = mutableMapOf<String, MutableList<String>>()
    private val downloadedPaths = mutableSetOf<String>()
    private var workingPollingUrl: String? = null
    private var pollingUnsupported = false
    private var cachedContentsRootPath: String? = null
    @Volatile
    private var digestChallenge: DigestChallenge? = null
    @Volatile
    private var isDownloadingContent: Boolean = false
    @Volatile
    private var userRequestedDisconnect: Boolean = false
    @Volatile
    private var lastAutoStartLiveView: Boolean = false
    private var liveViewJob: Job? = null
    private var eventPollingJob: Job? = null
    private var statusJob: Job? = null
    private var reconnectJob: Job? = null
    private var lastEventPollNs: Long = 0L

    private val trustAllSslContext: SSLContext = SSLContext.getInstance("TLS").apply {
        val tm = arrayOf<TrustManager>(@SuppressLint("CustomX509TrustManager") object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) = Unit
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) = Unit
            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        })
        init(null, tm, SecureRandom())
    }

    private fun baseUrl(): String {
        val s = settings.current
        val scheme = if (s.ccapiUseHttps) "https" else "http"
        val host = sanitizeHost(s.ccapiCameraIp)
        return "$scheme://$host:${s.ccapiPort}"
    }

    private fun openRawConnection(
        urlStr: String,
        method: String,
        timeoutMs: Int,
        authHeader: String?,
        closeConnection: Boolean = false
    ): HttpURLConnection {
        val conn = URL(urlStr).openConnection() as HttpURLConnection
        if (conn is HttpsURLConnection) {
            conn.sslSocketFactory = trustAllSslContext.socketFactory
            conn.setHostnameVerifier { _, _ -> true }
        }
        conn.requestMethod = method
        conn.connectTimeout = timeoutMs
        conn.readTimeout = timeoutMs
        conn.useCaches = false
        conn.setRequestProperty("Connection", if (closeConnection) "close" else "keep-alive")
        if (!authHeader.isNullOrBlank()) {
            conn.setRequestProperty("Authorization", authHeader)
        }
        return conn
    }

    private fun executeSingle(
        urlStr: String,
        method: String,
        jsonBody: String?,
        timeoutMs: Int,
        authHeader: String?,
        closeConnection: Boolean = false
    ): HttpResult {
        val conn = openRawConnection(urlStr, method, timeoutMs, authHeader, closeConnection)
        try {
            if (jsonBody != null) {
                conn.doOutput = true
                conn.setRequestProperty("Content-Type", "application/json")
                OutputStreamWriter(conn.outputStream, Charsets.UTF_8).use { it.write(jsonBody) }
            }
            val code = conn.responseCode
            val wwwAuth = conn.getHeaderField("WWW-Authenticate")
            val stream = if (code in 200..299) conn.inputStream else conn.errorStream
            val bytes = stream?.use { it.readBytes() } ?: ByteArray(0)
            return HttpResult(code, bytes, wwwAuth)
        } finally {
            if (closeConnection) {
                runCatching { conn.disconnect() }
            }
        }
    }

    private fun executeAuthenticated(urlStr: String, method: String = "GET", jsonBody: String? = null, timeoutMs: Int = 6000): HttpResult {
        val urlObj = URL(urlStr)
        val uriPath = if (urlObj.query.isNullOrEmpty()) urlObj.path.ifEmpty { "/" } else "${urlObj.path}?${urlObj.query}"
        val user = settings.current.ccapiUsername
        val pass = settings.current.ccapiPassword

        val initialAuth = digestChallenge?.takeIf { user.isNotEmpty() || pass.isNotEmpty() }
            ?.buildHeader(method, uriPath, user, pass)

        val first = executeSingle(urlStr, method, jsonBody, timeoutMs, initialAuth)
        if (first.code == 401 && !first.wwwAuthenticate.isNullOrBlank() && (user.isNotEmpty() || pass.isNotEmpty())) {
            val parsedDigest = DigestChallenge.parse(first.wwwAuthenticate)
            if (parsedDigest != null) {
                digestChallenge = parsedDigest
                val retryAuth = parsedDigest.buildHeader(method, uriPath, user, pass)
                return executeSingle(urlStr, method, jsonBody, timeoutMs, retryAuth)
            } else if (first.wwwAuthenticate.startsWith("Basic", ignoreCase = true)) {
                val basic = "Basic " + Base64.encodeToString("$user:$pass".toByteArray(Charsets.UTF_8), Base64.NO_WRAP)
                return executeSingle(urlStr, method, jsonBody, timeoutMs, basic)
            }
        }
        return first
    }

    private fun endpointUrl(suffix: String, defaultVer: String = "ver100"): String {
        val path = endpoints[suffix] ?: "/ccapi/$defaultVer/$suffix"
        return "${baseUrl()}$path"
    }

    fun autoDiscoverAndConnect(knownPeerIps: List<String>, wifiIp: String?, autoStartLiveView: Boolean = true) {
        if (_state.value.isScanning || _state.value.isConnecting) return
        scope.launch {
            _state.update { it.copy(isScanning = true, connectionError = null) }
            try {
                val candidates = linkedSetOf<Triple<String, Int, Boolean>>()
                // 1. Saved IP & known FTP peers FIRST for instant reconnect
                val saved = sanitizeHost(settings.current.ccapiCameraIp)
                if (saved.isNotBlank()) {
                    candidates.add(Triple(saved, settings.current.ccapiPort, settings.current.ccapiUseHttps))
                    candidates.add(Triple(saved, 443, true))
                    candidates.add(Triple(saved, 8080, false))
                }
                knownPeerIps.filter { it.isNotBlank() && it != "unknown" }.forEach { ip ->
                    candidates.add(Triple(ip, 443, true))
                    candidates.add(Triple(ip, 8080, false))
                }
                // 2. Priority hosts on current Wi-Fi subnet (.1..30)
                if (!wifiIp.isNullOrBlank()) {
                    val parts = wifiIp.split(".")
                    if (parts.size == 4) {
                        val prefix = "${parts[0]}.${parts[1]}.${parts[2]}"
                        val myHost = parts[3].toIntOrNull()
                        for (ph in 1..30) {
                            if (ph != myHost) {
                                candidates.add(Triple("$prefix.$ph", 8080, false))
                                candidates.add(Triple("$prefix.$ph", 443, true))
                            }
                        }
                    }
                }
                // 3. Canon Camera Access Point default IPs
                for (apIp in listOf("192.168.1.2", "192.168.1.1", "192.168.0.1", "192.168.0.2")) {
                    candidates.add(Triple(apIp, 443, true))
                    candidates.add(Triple(apIp, 8080, false))
                }
                // 4. Full local Wi-Fi /24 scan
                if (!wifiIp.isNullOrBlank()) {
                    val parts = wifiIp.split(".")
                    if (parts.size == 4) {
                        val prefix = "${parts[0]}.${parts[1]}.${parts[2]}"
                        val myHost = parts[3].toIntOrNull()
                        for (h in 1..254) {
                            if (h != myHost) {
                                candidates.add(Triple("$prefix.$h", 443, true))
                                candidates.add(Triple("$prefix.$h", 8080, false))
                            }
                        }
                    }
                }
                for (host in 2..14) {
                    candidates.add(Triple("172.20.10.$host", 443, true))
                    candidates.add(Triple("172.20.10.$host", 8080, false))
                }

                onLog("CCAPI: procurando câmera Canon na rede...")
                var found: Triple<String, Int, Boolean>? = null
                for (chunk in candidates.toList().chunked(40)) {
                    if (found != null) break
                    val results = coroutineScope {
                        chunk.map { item ->
                            async(Dispatchers.IO) { probeCamera(item.first, item.second, item.third) }
                        }.awaitAll()
                    }
                    found = results.firstOrNull { it != null }
                }

                if (found != null) {
                    settings.update {
                        it.copy(
                            ccapiCameraIp = found.first,
                            ccapiPort = found.second,
                            ccapiUseHttps = found.third
                        )
                    }
                    onLog("CCAPI: câmera encontrada em ${if (found.third) "https" else "http"}://${found.first}:${found.second}")
                    _state.update { it.copy(isScanning = false) }
                    connectInternal(autoStartLiveView = autoStartLiveView)
                } else {
                    _state.update {
                        it.copy(
                            isScanning = false,
                            connectionError = "Nenhuma câmera CCAPI encontrada. Ative 'Camera Control API' na câmera Canon e confira o IP na tela."
                        )
                    }
                }
            } catch (e: Exception) {
                _state.update { it.copy(isScanning = false, connectionError = e.message) }
            }
        }
    }

    private fun probeCamera(ip: String, port: Int, https: Boolean): Triple<String, Int, Boolean>? {
        return runCatching {
            val scheme = if (https) "https" else "http"
            val res = executeSingle("$scheme://$ip:$port/ccapi", "GET", null, 700, null, closeConnection = true)
            if (res.code == 401 && res.wwwAuthenticate?.contains("CameraControlApi") == true) {
                return Triple(ip, port, https)
            }
            if (res.code == 403 && String(res.bytes, Charsets.UTF_8).contains("Not access")) {
                return Triple(ip, port, https)
            }
            if (res.code in 200..299) {
                val json = JSONObject(String(res.bytes, Charsets.UTF_8))
                if (json.keys().asSequence().any { it.startsWith("ver") }) {
                    return Triple(ip, port, https)
                }
            }
            null
        }.getOrNull()
    }

    fun connect(
        autoStartLiveView: Boolean = true,
        knownPeerIps: List<String> = emptyList(),
        wifiIp: String? = null,
        allowAutoScanFallback: Boolean = true
    ) {
        userRequestedDisconnect = false
        reconnectJob?.cancel()
        reconnectJob = null
        scope.launch {
            connectInternal(
                autoStartLiveView = autoStartLiveView,
                isReconnectAttempt = false,
                knownPeerIps = knownPeerIps,
                wifiIp = wifiIp,
                allowAutoScanFallback = allowAutoScanFallback
            )
        }
    }

    private suspend fun connectInternal(
        autoStartLiveView: Boolean,
        isReconnectAttempt: Boolean = false,
        knownPeerIps: List<String> = emptyList(),
        wifiIp: String? = null,
        allowAutoScanFallback: Boolean = false
    ) {
        val ip = sanitizeHost(settings.current.ccapiCameraIp)
        settings.update { it.copy(ccapiCameraIp = ip) }
        if (ip.isBlank()) {
            _state.update { it.copy(connectionError = "Informe o IP da câmera Canon ou toque em Auto-Detectar.") }
            return
        }

        disconnectInternal(sendOff = false, keepReconnectingState = isReconnectAttempt)
        digestChallenge = null
        isDownloadingContent = false
        onProgress(null)
        _state.update {
            it.copy(
                isConnecting = !isReconnectAttempt,
                isReconnecting = isReconnectAttempt,
                connectionError = if (isReconnectAttempt) it.connectionError else null
            )
        }

        runCatching {
            var res: HttpResult
            try {
                res = executeAuthenticated("${baseUrl()}/ccapi", "GET", null, 3000)
            } catch (primaryErr: Exception) {
                // Automatic HTTPS:443 <-> HTTP:8080 fallback when camera switches between authenticated & anonymous mode
                val wasHttps = settings.current.ccapiUseHttps
                val altPort = if (wasHttps) 8080 else 443
                val altHttps = !wasHttps
                val altScheme = if (altHttps) "https" else "http"
                onLog("CCAPI: falha em ${baseUrl()} (${primaryErr.message}), tentando $altScheme://$ip:$altPort...")
                try {
                    res = executeAuthenticated("$altScheme://$ip:$altPort/ccapi", "GET", null, 3000)
                    settings.update { it.copy(ccapiPort = altPort, ccapiUseHttps = altHttps) }
                    onLog("CCAPI: câmera respondeu em $altScheme://$ip:$altPort (salvo automaticamente)")
                } catch (altErr: Exception) {
                    if (allowAutoScanFallback && !isReconnectAttempt && !wifiIp.isNullOrBlank()) {
                        onLog("CCAPI: IP salvo $ip não respondeu — buscando novo IP na rede...")
                        _state.update { it.copy(isConnecting = false) }
                        autoDiscoverAndConnect(knownPeerIps = knownPeerIps, wifiIp = wifiIp, autoStartLiveView = autoStartLiveView)
                        return
                    }
                    throw altErr
                }
            }
            if (res.code == 401) {
                throw IllegalStateException("Usuário ou senha recusados pela câmera (HTTP 401). Confira maiúsculas/minúsculas ou desative a autenticação no CCAPI da câmera (modo anônimo).")
            }
            if (res.code == 403) {
                throw IllegalStateException("Câmera ocupada por outro aparelho (HTTP 403 Not access). Dica: desativar a autenticação de usuário no CCAPI da câmera (modo anônimo) permite conectar iPhone e Tablet ao mesmo tempo sem erro 403.")
            }
            if (res.code !in 200..299) {
                throw IllegalStateException("Erro HTTP ${res.code} ao conectar na CCAPI.")
            }
            val rawDiscovery = String(res.bytes, Charsets.UTF_8)
            parseDiscovery(rawDiscovery)
            downloadedPaths.clear()
            workingPollingUrl = null
            pollingUnsupported = false
            cachedContentsRootPath = null

            userRequestedDisconnect = false
            lastAutoStartLiveView = autoStartLiveView
            if (!isReconnectAttempt) {
                reconnectJob?.cancel()
                reconnectJob = null
            }
            _state.update { it.copy(isConnected = true, isConnecting = false, isReconnecting = false, connectionError = null) }
            val contentsEp = endpointsBySuffix["contents"]?.firstOrNull() ?: "none"
            val pollingEp = endpointsBySuffix["event/polling"]?.firstOrNull() ?: "none"
            val storageEp = endpointsBySuffix["devicestatus/storage"]?.firstOrNull() ?: "none"
            onLog("CCAPI conectado em ${baseUrl()} (${endpoints.size} endpoints | contents=$contentsEp | polling=$pollingEp | storage=$storageEp)")
            if (endpoints.isEmpty()) {
                onLog("CCAPI /ccapi JSON bruto: ${rawDiscovery.take(220)}")
            }

            fetchDeviceInfo()
            refreshCameraStatus()
            scanCardsForNewFiles(snapshotOnly = true)
            pollAddedContentsOnce(discardOnly = true)

            if (autoStartLiveView) {
                startLiveViewInternal()
            } else {
                startBackgroundEventPollingIfNeeded()
            }
        }.onFailure { err ->
            if (!isReconnectAttempt) {
                _state.update { it.copy(isConnected = false, isConnecting = false, isReconnecting = false, connectionError = err.message) }
                onLog("CCAPI erro: ${err.message}")
            } else {
                _state.update { it.copy(isConnected = false, isConnecting = false) }
            }
        }
    }

    fun disconnect() {
        userRequestedDisconnect = true
        reconnectJob?.cancel()
        reconnectJob = null
        scope.launch { disconnectInternal(sendOff = _state.value.isConnected, keepReconnectingState = false) }
    }

    private fun triggerAutoReconnect(reason: String) {
        if (userRequestedDisconnect || !settings.current.ccapiAutoReconnect) return
        if (reconnectJob?.isActive == true) return
        onLog("CCAPI desconectada ($reason) — iniciando reconexão automática...")
        disconnectInternal(sendOff = false, keepReconnectingState = true)
        _state.update {
            it.copy(
                isReconnecting = true,
                connectionError = "Câmera em standby/desligada — reconectando automaticamente..."
            )
        }
        reconnectJob = scope.launch {
            while (isActive && !userRequestedDisconnect && settings.current.ccapiAutoReconnect && !_state.value.isConnected) {
                delay(4500)
                if (userRequestedDisconnect || !settings.current.ccapiAutoReconnect) break
                connectInternal(autoStartLiveView = lastAutoStartLiveView, isReconnectAttempt = true)
            }
            if (!_state.value.isConnected) {
                _state.update { it.copy(isReconnecting = false) }
            }
        }
    }

    private fun disconnectInternal(sendOff: Boolean, keepReconnectingState: Boolean = false) {
        liveViewJob?.cancel()
        liveViewJob = null
        eventPollingJob?.cancel()
        eventPollingJob = null
        statusJob?.cancel()
        statusJob = null
        val pollUrl = workingPollingUrl
        if (sendOff) {
            runCatching { sendLiveViewConfig("off", "on") }
            if (!pollUrl.isNullOrBlank()) {
                runCatching { executeSingle(pollUrl, "DELETE", null, 2000, null, closeConnection = true) }
            }
        }
        digestChallenge = null
        isDownloadingContent = false
        onProgress(null)
        _state.update {
            it.copy(
                isConnected = false,
                isConnecting = false,
                isScanning = false,
                isReconnecting = if (keepReconnectingState) it.isReconnecting else false,
                isLiveViewActive = false,
                currentFrame = null,
                fps = 0.0
            )
        }
    }

    private fun parseDiscovery(jsonText: String) {
        endpoints.clear()
        endpointsBySuffix.clear()
        val root = JSONObject(jsonText)
        for (ver in root.keys().asSequence().toList().sorted()) {
            val arr = root.optJSONArray(ver) ?: continue
            for (i in 0 until arr.length()) {
                val obj = arr.optJSONObject(i) ?: continue
                val rawPath = obj.optString("path").ifBlank { obj.optString("url") }
                if (rawPath.isBlank()) continue
                val path = normalizeToPath(rawPath)

                val hasFlags = obj.has("get") || obj.has("post") || obj.has("put") || obj.has("delete")
                if (hasFlags) {
                    val anyAllowed = obj.optBoolean("get", false)
                        || obj.optBoolean("post", false)
                        || obj.optBoolean("put", false)
                        || obj.optBoolean("delete", false)
                    if (!anyAllowed) continue
                }

                val parts = path.split("/").filter { it.isNotEmpty() }
                if (parts.size >= 3 && parts[0] == "ccapi") {
                    val suffix = parts.drop(2).joinToString("/")
                    endpoints[suffix] = path
                    val list = endpointsBySuffix.getOrPut(suffix) { mutableListOf() }
                    if (path !in list) list.add(0, path)
                }
            }
        }
    }

    private fun fetchDeviceInfo() {
        runCatching {
            val res = executeAuthenticated(endpointUrl("deviceinformation"), "GET", null, 4000)
            if (res.code in 200..299) {
                val json = JSONObject(String(res.bytes, Charsets.UTF_8))
                val name = json.optString("productname", "Câmera Canon EOS")
                _state.update { it.copy(cameraName = name) }
            }
        }
    }

    private fun startStatusPolling() {
        statusJob?.cancel()
        statusJob = scope.launch {
            while (isActive && _state.value.isConnected) {
                delay(4000)
                refreshCameraStatus()
            }
        }
    }

    private fun refreshCameraStatus() {
        if (!_state.value.isConnected || isDownloadingContent) return
        runCatching {
            val res = executeAuthenticated(endpointUrl("devicestatus/batterylist", "ver110"), "GET", null, 4000)
            if (res.code in 200..299) {
                val json = JSONObject(String(res.bytes, Charsets.UTF_8))
                val level = json.optJSONArray("batterylist")?.optJSONObject(0)?.optString("level")
                if (!level.isNullOrBlank()) {
                    _state.update { it.copy(batteryLevel = formatBattery(level)) }
                }
            }
        }
        runCatching {
            val res = executeAuthenticated(endpointUrl("shooting/settings"), "GET", null, 4000)
            if (res.code in 200..299) {
                val json = JSONObject(String(res.bytes, Charsets.UTF_8))
                val tvProp = parseProp(json.optJSONObject("tv"))
                val avProp = parseProp(json.optJSONObject("av"))
                val isoProp = parseProp(json.optJSONObject("iso"))
                val expProp = parseProp(json.optJSONObject("exposure"))
                val mode = json.optJSONObject("shootingmodedial")?.optString("value", "")?.uppercase() ?: ""
                _state.update {
                    it.copy(
                        tv = tvProp ?: it.tv,
                        av = avProp ?: it.av,
                        iso = isoProp ?: it.iso,
                        exposure = expProp ?: it.exposure,
                        shootingMode = mode.ifBlank { it.shootingMode }
                    )
                }
            }
        }
    }

    private fun parseProp(obj: JSONObject?): CcapiProperty? {
        if (obj == null) return null
        val value = obj.optString("value", "--")
        val arr = obj.optJSONArray("ability")
        val ability = if (arr != null) List(arr.length()) { arr.optString(it) } else emptyList()
        return CcapiProperty(value, ability)
    }

    private fun formatBattery(raw: String): String {
        if (raw.toIntOrNull() != null) return "$raw%"
        return when (raw.lowercase()) {
            "full" -> "100%"
            "high" -> "75%"
            "half" -> "50%"
            "low" -> "20%"
            "charge" -> "Carregando"
            else -> raw
        }
    }

    // MARK: - Live View

    fun startLiveView() {
        scope.launch { startLiveViewInternal() }
    }

    fun stopLiveView() {
        scope.launch {
            liveViewJob?.cancel()
            liveViewJob = null
            _state.update { it.copy(isLiveViewActive = false, fps = 0.0) }
            if (_state.value.isConnected) {
                runCatching { sendLiveViewConfig("off", "on") }
                startBackgroundEventPollingIfNeeded()
            }
        }
    }

    private fun startBackgroundEventPollingIfNeeded() {
        if (!_state.value.isConnected || _state.value.isLiveViewActive || !settings.current.ccapiAutoDownload) return
        if (eventPollingJob?.isActive == true) return
        onLog("CCAPI Auto-Sync: monitorando cartões em 2º plano (sem Live View)...")
        eventPollingJob = scope.launch {
            var tick = 0
            var heartbeatFails = 0
            while (isActive && _state.value.isConnected && !_state.value.isLiveViewActive) {
                if (settings.current.ccapiAutoDownload) {
                    val fromEvents = pollAddedContentsOnce(discardOnly = false)
                    for (path in fromEvents) {
                        downloadContent(path)
                    }
                    if (tick % 2 == 0) {
                        val fromCards = scanCardsForNewFiles(snapshotOnly = false)
                        for (path in fromCards) {
                            downloadContent(path)
                        }
                    }
                    if (tick > 0 && tick % 5 == 0 && !isDownloadingContent) {
                        val alive = runCatching {
                            val hb = executeAuthenticated("${baseUrl()}/ccapi", "GET", null, 2500)
                            hb.code in 200..499
                        }.getOrDefault(false)
                        if (alive) {
                            heartbeatFails = 0
                        } else {
                            heartbeatFails++
                            if (heartbeatFails >= 2) {
                                triggerAutoReconnect("câmera inacessível no Wi-Fi")
                                break
                            }
                        }
                    }
                    tick++
                }
                delay(1100)
            }
        }
    }

    private fun normalizeToPath(raw: String): String {
        return if (raw.startsWith("http", ignoreCase = true)) {
            runCatching { URL(raw).path }.getOrDefault(raw)
        } else raw
    }

    private fun extractPathArray(bytes: ByteArray): List<String> {
        return runCatching {
            val json = JSONObject(String(bytes, Charsets.UTF_8))
            val arr = json.optJSONArray("path") ?: json.optJSONArray("url") ?: return emptyList()
            List(arr.length()) { arr.optString(it) }.filter { it.isNotBlank() }
        }.getOrDefault(emptyList())
    }

    private fun discoverStorages(snapshotOnly: Boolean): List<String> {
        val candidates = LinkedHashSet<String>()
        cachedContentsRootPath?.let { candidates.add(it) }
        endpointsBySuffix["contents"]?.let { candidates.addAll(it) }
        candidates.add("/ccapi/ver120/contents")
        candidates.add("/ccapi/ver110/contents")
        candidates.add("/ccapi/ver100/contents")

        var lastErr: String? = null
        for (path in candidates) {
            val res = runCatching { executeAuthenticated("${baseUrl()}$path", "GET", null, 4000) }.getOrNull()
            if (res != null && res.code in 200..299) {
                val storages = extractPathArray(res.bytes)
                if (storages.isNotEmpty()) {
                    cachedContentsRootPath = path
                    return storages
                }
                if (snapshotOnly) lastErr = "$path 200 vazio: ${String(res.bytes, Charsets.UTF_8).take(100)}"
            } else if (snapshotOnly) {
                lastErr = "$path HTTP ${res?.code ?: 0}"
            }
        }

        // Strategy 2: fallback to devicestatus/storage
        val storageCandidates = LinkedHashSet<String>()
        endpointsBySuffix["devicestatus/storage"]?.let { storageCandidates.addAll(it) }
        storageCandidates.add("/ccapi/ver110/devicestatus/storage")
        storageCandidates.add("/ccapi/ver100/devicestatus/storage")

        for (path in storageCandidates) {
            val res = runCatching { executeAuthenticated("${baseUrl()}$path", "GET", null, 4000) }.getOrNull() ?: continue
            if (res.code !in 200..299) continue
            val list = runCatching { JSONObject(String(res.bytes, Charsets.UTF_8)).optJSONArray("storagelist") }.getOrNull() ?: continue
            val ver = path.split("/").filter { it.isNotEmpty() }.getOrNull(1) ?: "ver110"
            val paths = mutableListOf<String>()
            for (i in 0 until list.length()) {
                val item = list.optJSONObject(i) ?: continue
                val p = item.optString("path").ifBlank { item.optString("url") }
                if (p.isNotBlank()) {
                    paths.add(normalizeToPath(p))
                } else {
                    val name = item.optString("name")
                    if (name.isNotBlank()) paths.add("/ccapi/$ver/contents/$name")
                }
            }
            if (paths.isNotEmpty()) {
                if (snapshotOnly) onLog("CCAPI cartões via $path: ${paths.joinToString()}")
                return paths
            }
        }

        if (snapshotOnly && lastErr != null) {
            onLog("CCAPI não conseguiu listar cartões ($lastErr)")
        }
        return emptyList()
    }

    private fun scanCardsForNewFiles(snapshotOnly: Boolean): List<String> {
        if (!_state.value.isConnected) return emptyList()
        return runCatching {
            val storages = discoverStorages(snapshotOnly)
            if (storages.isEmpty()) return emptyList()
            val newlyFound = mutableListOf<String>()
            val summary = mutableListOf<String>()

            for (rawStorage in storages) {
                val storagePath = normalizeToPath(rawStorage)
                val sRes = executeAuthenticated("${baseUrl()}$storagePath", "GET", null, 4000)
                if (sRes.code !in 200..299) {
                    if (snapshotOnly) onLog("CCAPI cartão $storagePath HTTP ${sRes.code}")
                    continue
                }
                val folders = extractPathArray(sRes.bytes)
                val latestFolderRaw = folders.lastOrNull()
                if (latestFolderRaw == null) {
                    if (snapshotOnly) onLog("CCAPI cartão $storagePath sem pastas")
                    continue
                }
                val folderPath = normalizeToPath(latestFolderRaw)
                val folderUrl = "${baseUrl()}$folderPath"

                var pageNum: Int? = null
                for (q in listOf("kind=number", "type=all&kind=number")) {
                    val numRes = runCatching { executeAuthenticated("$folderUrl?$q", "GET", null, 4000) }.getOrNull()
                    if (numRes != null && numRes.code in 200..299) {
                        val p = runCatching { JSONObject(String(numRes.bytes, Charsets.UTF_8)).optInt("pagenumber", 0) }.getOrDefault(0)
                        if (p >= 1) {
                            pageNum = p
                            break
                        }
                    }
                }

                val listUrls = mutableListOf<String>()
                if (pageNum != null && pageNum >= 1) {
                    listUrls.add("$folderUrl?page=$pageNum")
                    listUrls.add("$folderUrl?type=all&page=$pageNum")
                }
                listUrls.add("$folderUrl?order=desc")
                listUrls.add(folderUrl)

                var fRes: HttpResult? = null
                for (u in listUrls) {
                    val res = executeAuthenticated(u, "GET", null, 4000)
                    fRes = res
                    if (res.code in 200..299) break
                }

                if (fRes == null || fRes.code !in 200..299) {
                    if (snapshotOnly) onLog("CCAPI pasta $folderPath HTTP ${fRes?.code ?: 0}")
                    continue
                }
                val files = extractPathArray(fRes.bytes)
                val pageTag = pageNum?.let { " pág $it" } ?: ""
                summary.add("${storagePath.substringAfterLast('/')}/${folderPath.substringAfterLast('/')}$pageTag (${files.size})")

                if (snapshotOnly) {
                    files.forEach { downloadedPaths.add(normalizeToPath(it)) }
                } else {
                    files.forEach { f ->
                        val norm = normalizeToPath(f)
                        if (norm !in downloadedPaths) newlyFound.add(norm)
                    }
                }
            }
            if (snapshotOnly && summary.isNotEmpty()) {
                onLog("CCAPI monitorando cartões: ${summary.joinToString()}")
            } else if (newlyFound.isNotEmpty()) {
                onLog("CCAPI detectou ${newlyFound.size} novo(s) arquivo(s) no cartão!")
            }
            newlyFound
        }.getOrDefault(emptyList())
    }

    private fun parseAddedContents(bytes: ByteArray): List<String> {
        return runCatching {
            val json = JSONObject(String(bytes, Charsets.UTF_8))
            val arr = json.optJSONArray("addedcontents") ?: return emptyList()
            val result = mutableListOf<String>()
            for (i in 0 until arr.length()) {
                val obj = arr.optJSONObject(i)
                val raw = if (obj != null) {
                    obj.optString("path").ifBlank { obj.optString("url") }
                } else {
                    arr.optString(i)
                }
                if (raw.isNotBlank()) result.add(normalizeToPath(raw))
            }
            result
        }.getOrDefault(emptyList())
    }

    private fun pollAddedContentsOnce(discardOnly: Boolean): List<String> {
        if (!_state.value.isConnected || pollingUnsupported) return emptyList()

        val cached = workingPollingUrl
        if (cached != null) {
            return runCatching {
                val res = executeAuthenticated(cached, "GET", null, 3500)
                if (res.code == 404) {
                    workingPollingUrl = null
                    return emptyList()
                }
                if (res.code !in 200..299 || res.bytes.isEmpty()) return emptyList()
                val list = parseAddedContents(res.bytes)
                if (discardOnly) {
                    downloadedPaths.addAll(list)
                    emptyList()
                } else {
                    val fresh = list.filter { it !in downloadedPaths }
                    if (fresh.isNotEmpty()) onLog("CCAPI event/polling detectou ${fresh.size} nova(s) foto(s)!")
                    fresh
                }
            }.getOrDefault(emptyList())
        }

        val pathCandidates = LinkedHashSet<String>()
        endpointsBySuffix["event/polling"]?.let { pathCandidates.addAll(it) }
        pathCandidates.add("/ccapi/ver110/event/polling")
        pathCandidates.add("/ccapi/ver120/event/polling")
        pathCandidates.add("/ccapi/ver100/event/polling")

        var sawOnly404 = true
        for (path in pathCandidates) {
            val queries = if (path.contains("/ver100/")) {
                listOf("continue=off", "timeout=immediately")
            } else {
                listOf("timeout=immediately", "continue=off")
            }
            for (q in queries) {
                val testUrl = "${baseUrl()}$path?$q"
                val res = runCatching { executeAuthenticated(testUrl, "GET", null, 3000) }.getOrNull()
                if (res == null) {
                    sawOnly404 = false
                    continue
                }
                if (res.code in 200..299) {
                    workingPollingUrl = testUrl
                    onLog("CCAPI event/polling ativo em $path?$q")
                    val list = parseAddedContents(res.bytes)
                    return if (discardOnly) {
                        downloadedPaths.addAll(list)
                        emptyList()
                    } else {
                        list.filter { it !in downloadedPaths }
                    }
                } else if (res.code == 404) {
                    break
                } else if (res.code == 400) {
                    sawOnly404 = false
                    continue
                } else {
                    sawOnly404 = false
                    break
                }
            }
        }

        if (sawOnly404) {
            pollingUnsupported = true
            onLog("CCAPI event/polling não disponível nesta câmera (404) — usando monitoramento direto dos cartões.")
        }
        return emptyList()
    }

    private fun downloadContent(contentPath: String) {
        if (contentPath in downloadedPaths) return
        downloadedPaths.add(contentPath)

        val fullUrl = if (contentPath.startsWith("http", ignoreCase = true)) contentPath else "${baseUrl()}$contentPath"
        val filename = contentPath.substringAfterLast('/').substringBefore('?')
        if (filename.isBlank()) return

        if (!settings.current.shouldAccept(filename)) {
            onLog("CCAPI ignorou $filename (formato desativado nos Ajustes)")
            return
        }

        isDownloadingContent = true
        val startNs = System.nanoTime()
        onLog("CCAPI baixando $filename...")
        onProgress(FtpTransferProgress(filename, 0L, 0.0))

        var tempFile: File? = null
        var delivered = false
        try {
            val urlObj = URL(fullUrl)
            val uriPath = if (urlObj.query.isNullOrEmpty()) urlObj.path.ifEmpty { "/" } else "${urlObj.path}?${urlObj.query}"
            val user = settings.current.ccapiUsername
            val pass = settings.current.ccapiPassword

            fun openDownloadConn(auth: String?): HttpURLConnection =
                openRawConnection(fullUrl, "GET", 10_000, auth, closeConnection = false).apply {
                    readTimeout = 30_000
                }

            val initialAuth = digestChallenge?.takeIf { user.isNotEmpty() || pass.isNotEmpty() }
                ?.buildHeader("GET", uriPath, user, pass)

            var conn = openDownloadConn(initialAuth)
            var code = conn.responseCode
            if (code == 401 && (user.isNotEmpty() || pass.isNotEmpty())) {
                val wwwAuth = conn.getHeaderField("WWW-Authenticate")
                runCatching { conn.errorStream?.use { it.readBytes() } }
                val parsed = wwwAuth?.let { DigestChallenge.parse(it) }
                if (parsed != null) {
                    digestChallenge = parsed
                    conn = openDownloadConn(parsed.buildHeader("GET", uriPath, user, pass))
                    code = conn.responseCode
                } else if (wwwAuth?.startsWith("Basic", ignoreCase = true) == true) {
                    val basic = "Basic " + Base64.encodeToString("$user:$pass".toByteArray(Charsets.UTF_8), Base64.NO_WRAP)
                    conn = openDownloadConn(basic)
                    code = conn.responseCode
                }
            }

            if (code !in 200..299) {
                runCatching { conn.errorStream?.use { it.readBytes() } }
                throw IllegalStateException("HTTP $code")
            }

            stagingDir.mkdirs()
            val target = File(stagingDir, "${UUID.randomUUID()}_$filename")
            tempFile = target

            var totalBytes = 0L
            var lastProgressNs = startNs
            val buf = ByteArray(65_536)

            conn.inputStream.use { input ->
                FileOutputStream(target).use { out ->
                    while (true) {
                        val read = input.read(buf)
                        if (read <= 0) break
                        out.write(buf, 0, read)
                        totalBytes += read

                        val now = System.nanoTime()
                        if (now - lastProgressNs >= 150_000_000L) {
                            lastProgressNs = now
                            val sec = ((now - startNs) / 1_000_000_000.0).coerceAtLeast(0.05)
                            val bps = totalBytes / sec
                            onProgress(FtpTransferProgress(filename, totalBytes, bps))
                        }
                    }
                }
            }

            if (totalBytes <= 0L) {
                throw IllegalStateException("Arquivo vazio recebido da câmera")
            }

            val durationSec = ((System.nanoTime() - startNs) / 1_000_000_000.0).coerceAtLeast(0.001)
            val mbps = (totalBytes / 1_048_576.0) / durationSec
            onLog("CCAPI recebido $filename (${FtpServer.formatBytes(totalBytes)}) em ${"%.2f".format(durationSec)}s (${"%.1f".format(mbps)} MB/s)")

            delivered = true
            onFileDownloaded(
                FtpCompletedFile(
                    tempFile = target,
                    filename = filename,
                    virtualPath = contentPath,
                    byteCount = totalBytes,
                    durationSeconds = durationSec,
                    remoteAddress = settings.current.ccapiCameraIp
                )
            )
        } catch (err: Exception) {
            downloadedPaths.remove(contentPath)
            runCatching { tempFile?.delete() }
            onLog("CCAPI erro ao baixar $filename: ${err.message}")
        } finally {
            isDownloadingContent = false
            if (!delivered) {
                onProgress(null)
            }
        }
    }

    fun setLiveViewSize(size: CcapiLiveViewSize) {
        _state.update { it.copy(liveViewSize = size) }
        if (_state.value.isConnected && _state.value.isLiveViewActive) {
            scope.launch {
                sendLiveViewConfig(size.apiValue, if (_state.value.cameraDisplayOn) "on" else "off")
            }
        }
    }

    fun toggleCameraDisplay() {
        val next = !_state.value.cameraDisplayOn
        _state.update { it.copy(cameraDisplayOn = next) }
        if (_state.value.isConnected && _state.value.isLiveViewActive) {
            scope.launch {
                sendLiveViewConfig(_state.value.liveViewSize.apiValue, if (next) "on" else "off")
            }
        }
    }

    fun toggleShutterAf() {
        _state.update { it.copy(shutterAfEnabled = !it.shutterAfEnabled) }
    }

    private fun startLiveViewInternal() {
        if (!_state.value.isConnected) return
        eventPollingJob?.cancel()
        eventPollingJob = null
        liveViewJob?.cancel()

        val size = _state.value.liveViewSize.apiValue
        val display = if (_state.value.cameraDisplayOn) "on" else "off"
        if (!sendLiveViewConfig(size, display) && size != "small") {
            sendLiveViewConfig("small", display)
        }

        _state.update { it.copy(isLiveViewActive = true) }
        liveViewJob = scope.launch { runLiveViewLoop() }
    }

    private fun sendLiveViewConfig(size: String, display: String): Boolean {
        return runCatching {
            val body = JSONObject().put("liveviewsize", size).put("cameradisplay", display).toString()
            val res = executeAuthenticated(endpointUrl("shooting/liveview"), "POST", body, 5000)
            if (res.code !in 200..299) {
                val msg = String(res.bytes, Charsets.UTF_8).take(120)
                onLog("CCAPI POST liveview HTTP ${res.code}: $msg")
                _state.update { it.copy(liveViewStatus = "POST liveview HTTP ${res.code}: $msg") }
            }
            res.code in 200..299
        }.getOrDefault(false)
    }

    private suspend fun runLiveViewLoop() {
        val flipUrl = endpointUrl("shooting/liveview/flip")
        onLog("CCAPI Live View: stream Keep-Alive ativo ($flipUrl)")
        _state.update { it.copy(liveViewStatus = "Aguardando primeiro quadro...") }

        var frames = 0
        var windowStartNs = System.nanoTime()
        var consecutiveErrors = 0

        while (scope.isActive && _state.value.isConnected && _state.value.isLiveViewActive) {
            try {
                val res = executeAuthenticated(flipUrl, "GET", null, 4000)
                if (res.code == 200 && res.bytes.isNotEmpty()) {
                    consecutiveErrors = 0
                    val bmp = BitmapFactory.decodeByteArray(res.bytes, 0, res.bytes.size)
                    if (bmp != null) {
                        frames++
                        val now = System.nanoTime()
                        val elapsedSec = (now - windowStartNs) / 1_000_000_000.0
                        val updatedFps = if (elapsedSec >= 0.75) {
                            val f = frames / elapsedSec
                            frames = 0
                            windowStartNs = now
                            f
                        } else _state.value.fps

                        _state.update {
                            it.copy(
                                currentFrame = bmp,
                                frameWidth = bmp.width,
                                frameHeight = bmp.height,
                                fps = updatedFps,
                                liveViewStatus = null
                            )
                        }

                        if (settings.current.ccapiAutoDownload && (now - lastEventPollNs >= 2_500_000_000L)) {
                            lastEventPollNs = now
                            var added = pollAddedContentsOnce(discardOnly = false)
                            if (added.isEmpty()) {
                                added = scanCardsForNewFiles(snapshotOnly = false)
                            }
                            for (path in added) {
                                downloadContent(path)
                            }
                        }
                    }
                } else if (res.code == 503) {
                    val body = String(res.bytes, Charsets.UTF_8).take(100)
                    _state.update { it.copy(liveViewStatus = "Câmera ocupada (503) — feche o menu na câmera. $body") }
                    delay(120)
                } else if (res.code == 401) {
                    digestChallenge = null
                    _state.update { it.copy(liveViewStatus = "Renovando autenticação (401)...") }
                    delay(100)
                } else {
                    consecutiveErrors++
                    val body = String(res.bytes, Charsets.UTF_8).take(120)
                    _state.update { it.copy(liveViewStatus = "HTTP ${res.code}: $body") }
                    if (consecutiveErrors == 1) onLog("CCAPI Live View HTTP ${res.code}: $body")
                    delay(200)
                }
            } catch (e: Exception) {
                consecutiveErrors++
                _state.update { it.copy(liveViewStatus = "Reconectando: ${e.message}") }
                if (consecutiveErrors == 1) onLog("CCAPI Live View erro temporário: ${e.message}")
                if (consecutiveErrors >= 15) {
                    val ok = sendLiveViewConfig(
                        _state.value.liveViewSize.apiValue,
                        if (_state.value.cameraDisplayOn) "on" else "off"
                    )
                    if (!ok && settings.current.ccapiAutoReconnect && !userRequestedDisconnect) {
                        triggerAutoReconnect("Live View interrompido")
                        break
                    }
                    consecutiveErrors = 0
                }
                delay(250)
            }
        }
    }

    /**
     * Connects to Canon CCAPI /shooting/liveview/scroll for continuous high-FPS JPEG streaming
     * over a single persistent TLS connection (no per-frame handshake!).
     */
    private fun runScrollStream(scrollUrl: String): Boolean {
        val urlObj = URL(scrollUrl)
        val uriPath = if (urlObj.query.isNullOrEmpty()) urlObj.path.ifEmpty { "/" } else "${urlObj.path}?${urlObj.query}"
        val user = settings.current.ccapiUsername
        val pass = settings.current.ccapiPassword

        fun openStreamConn(auth: String?): HttpURLConnection =
            openRawConnection(scrollUrl, "GET", 5000, auth).apply { readTimeout = 8000 }

        val initialAuth = digestChallenge?.takeIf { user.isNotEmpty() || pass.isNotEmpty() }
            ?.buildHeader("GET", uriPath, user, pass)

        var conn = openStreamConn(initialAuth)
        var code = conn.responseCode
        if (code == 401 && (user.isNotEmpty() || pass.isNotEmpty())) {
            val wwwAuth = conn.getHeaderField("WWW-Authenticate")
            conn.errorStream?.use { it.readBytes() }
            val parsed = wwwAuth?.let { DigestChallenge.parse(it) } ?: return false
            digestChallenge = parsed
            val retryAuth = parsed.buildHeader("GET", uriPath, user, pass)
            conn = openStreamConn(retryAuth)
            code = conn.responseCode
        }

        if (code != 200) {
            conn.errorStream?.use { it.readBytes() }
            return false
        }

        onLog("CCAPI Live View: modo stream contínuo (/scroll) ativo")
        var receivedAnyFrame = false
        var frames = 0
        var windowStartNs = System.nanoTime()

        try {
            val input = conn.inputStream
            val readBuf = ByteArray(32_768)
            var accum = ByteArray(256_000)
            var accumLen = 0

            while (scope.isActive && _state.value.isConnected && _state.value.isLiveViewActive) {
                val n = input.read(readBuf)
                if (n <= 0) break

                if (accumLen + n > accum.size) {
                    val newSize = maxOf(accum.size * 2, accumLen + n)
                    if (newSize > 4 * 1024 * 1024) {
                        accumLen = 0 // Guard against runaway buffer
                    } else {
                        accum = accum.copyOf(newSize)
                    }
                }
                System.arraycopy(readBuf, 0, accum, accumLen, n)
                accumLen += n

                // Extract all complete JPEG frames (FF D8 FF ... FF D9)
                var searchFrom = 0
                var latestJpegStart = -1
                var latestJpegEnd = -1
                var consumedUpTo = 0

                while (searchFrom < accumLen - 3) {
                    val soi = findMarker(accum, searchFrom, accumLen, 0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte())
                    if (soi < 0) {
                        consumedUpTo = maxOf(0, accumLen - 3)
                        break
                    }
                    val eoi = findTwoBytes(accum, soi + 3, accumLen, 0xFF.toByte(), 0xD9.toByte())
                    if (eoi < 0) {
                        consumedUpTo = soi
                        break
                    }
                    latestJpegStart = soi
                    latestJpegEnd = eoi + 2
                    consumedUpTo = latestJpegEnd
                    searchFrom = latestJpegEnd
                }

                // Decode only the newest complete frame in this read burst to minimize latency!
                if (latestJpegStart >= 0 && latestJpegEnd > latestJpegStart) {
                    val bmp = BitmapFactory.decodeByteArray(accum, latestJpegStart, latestJpegEnd - latestJpegStart)
                    if (bmp != null) {
                        receivedAnyFrame = true
                        frames++
                        val now = System.nanoTime()
                        val elapsedSec = (now - windowStartNs) / 1_000_000_000.0
                        val updatedFps = if (elapsedSec >= 0.75) {
                            val f = frames / elapsedSec
                            frames = 0
                            windowStartNs = now
                            f
                        } else _state.value.fps

                        _state.update {
                            it.copy(
                                currentFrame = bmp,
                                frameWidth = bmp.width,
                                frameHeight = bmp.height,
                                fps = updatedFps
                            )
                        }

                        if (settings.current.ccapiAutoDownload && (now - lastEventPollNs >= 2_500_000_000L)) {
                            lastEventPollNs = now
                            var added = pollAddedContentsOnce(discardOnly = false)
                            if (added.isEmpty()) {
                                added = scanCardsForNewFiles(snapshotOnly = false)
                            }
                            for (path in added) {
                                downloadContent(path)
                            }
                        }
                    }
                }

                if (consumedUpTo > 0) {
                    val remaining = accumLen - consumedUpTo
                    if (remaining > 0) {
                        System.arraycopy(accum, consumedUpTo, accum, 0, remaining)
                    }
                    accumLen = remaining
                }
            }
        } finally {
            runCatching { conn.disconnect() }
        }

        return receivedAnyFrame
    }

    private fun findMarker(buf: ByteArray, start: Int, end: Int, b0: Byte, b1: Byte, b2: Byte): Int {
        var i = start
        val limit = end - 2
        while (i < limit) {
            if (buf[i] == b0 && buf[i + 1] == b1 && buf[i + 2] == b2) return i
            i++
        }
        return -1
    }

    private fun findTwoBytes(buf: ByteArray, start: Int, end: Int, b0: Byte, b1: Byte): Int {
        var i = start
        val limit = end - 1
        while (i < limit) {
            if (buf[i] == b0 && buf[i + 1] == b1) return i
            i++
        }
        return -1
    }

    // MARK: - Remote Shutter, Touch AF, Exposure

    fun capturePhoto() {
        if (!_state.value.isConnected || _state.value.isCapturing) return
        scope.launch {
            _state.update { it.copy(isCapturing = true) }
            try {
                val body = JSONObject().put("af", _state.value.shutterAfEnabled).toString()
                val res = executeAuthenticated(endpointUrl("shooting/control/shutterbutton"), "POST", body, 8000)
                if (res.code in 200..299) {
                    onLog("CCAPI: foto disparada remotamente")
                } else {
                    onLog("CCAPI disparo falhou (HTTP ${res.code})")
                }
            } catch (e: Exception) {
                onLog("CCAPI erro ao disparar: ${e.message}")
            } finally {
                _state.update { it.copy(isCapturing = false) }
            }
        }
    }

    fun touchAf(normalizedX: Float, normalizedY: Float) {
        if (!_state.value.isConnected) return
        scope.launch {
            val w = _state.value.frameWidth
            val h = _state.value.frameHeight
            val px = (normalizedX * w).toInt().coerceIn(0, w)
            val py = (normalizedY * h).toInt().coerceIn(0, h)
            runCatching {
                val body = JSONObject().put("positionx", px).put("positiony", py).toString()
                val res = executeAuthenticated(endpointUrl("shooting/liveview/afframeposition"), "POST", body, 4000)
                if (res.code in 200..299) onLog("CCAPI Touch AF → ($px, $py)")
            }
        }
    }

    fun updateSetting(suffix: String, value: String) {
        if (!_state.value.isConnected) return
        scope.launch {
            runCatching {
                val body = JSONObject().put("value", value).toString()
                val res = executeAuthenticated(endpointUrl("shooting/settings/$suffix"), "PUT", body, 4000)
                if (res.code in 200..299) refreshCameraStatus()
            }
        }
    }

    companion object {
        fun sanitizeHost(raw: String): String {
            var cleaned = raw.trim().replace(",", ".")
            if (cleaned.startsWith("http://", true) || cleaned.startsWith("https://", true)) {
                runCatching { URL(cleaned).host }.getOrNull()?.takeIf { it.isNotBlank() }?.let { cleaned = it }
            }
            return cleaned
        }
    }
}
