package cloud.tsbp.canondrop.core

import android.content.Context
import android.net.Uri
import android.util.Base64
import androidx.browser.customtabs.CustomTabsIntent
import cloud.tsbp.canondrop.data.AppSettings
import cloud.tsbp.canondrop.data.DriveNetworkPolicy
import cloud.tsbp.canondrop.data.OAuthConfig
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileInputStream
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.security.MessageDigest
import java.security.SecureRandom
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.UUID

data class LightroomQueueEntry(
    val id: String = UUID.randomUUID().toString(),
    val localFilename: String,
    val originalFilename: String,
    val byteCount: Long,
    val status: String = "pending", // pending, uploading, failed, completed
    val lastError: String? = null,
    val retryCount: Int = 0,
    val latitude: Double? = null,
    val longitude: Double? = null,
    val altitude: Double? = null
)

data class LightroomCompletedRecord(
    val filename: String,
    val byteCount: Long,
    val albumName: String,
    val uploadedAtMs: Long = System.currentTimeMillis()
)

data class LightroomAlbum(
    val id: String,
    val name: String,
    val subtype: String = "collection"
)

data class LightroomSyncState(
    val isSignedIn: Boolean = false,
    val isAuthenticating: Boolean = false,
    val connectedAccountName: String? = null,
    val catalogId: String? = null,
    val authError: String? = null,
    val isUploading: Boolean = false,
    val activeFilename: String? = null,
    val activeProgress: Float = 0f,
    val pendingCount: Int = 0,
    val uploadedCountSession: Int = 0,
    val waitingForNetworkReason: String? = null,
    val entries: List<LightroomQueueEntry> = emptyList(),
    val completedRecords: List<LightroomCompletedRecord> = emptyList(),
    val availableAlbums: List<LightroomAlbum> = emptyList(),
    val isLoadingAlbums: Boolean = false,
    val albumsError: String? = null,
    val lastAlbumsSyncMs: Long? = null
)

class LightroomSyncManager(
    private val context: Context,
    private val settings: AppSettings,
    private val networkMonitor: NetworkMonitor,
    private val onLog: (String) -> Unit,
    private val onEntryUploaded: (String) -> Unit
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val prefs = context.getSharedPreferences("canondrop_lightroom_auth", Context.MODE_PRIVATE)
    private val queueDir = File(context.filesDir, "LightroomQueue").apply { mkdirs() }
    private val manifestFile = File(queueDir, "manifest.json")

    private val redirectUri: String get() = OAuthConfig.builtInAdobeRedirectUri

    private val _state = MutableStateFlow(LightroomSyncState())
    val state: StateFlow<LightroomSyncState> = _state.asStateFlow()

    @Volatile private var pendingCodeVerifier: String? = null
    @Volatile private var pendingClientId: String? = null
    @Volatile private var uploadJob: Job? = null
    @Volatile private var fetchAlbumsJob: Job? = null
    @Volatile private var cachedAlbumId: String? = null
    @Volatile private var cachedAlbumName: String? = null

    init {
        val hasTokens = !prefs.getString("access_token", "").isNullOrBlank() ||
            !prefs.getString("refresh_token", "").isNullOrBlank()
        val loadedEntries = loadManifest()
        _state.update {
            it.copy(
                isSignedIn = hasTokens,
                connectedAccountName = prefs.getString("user_name", null),
                catalogId = prefs.getString("catalog_id", null),
                entries = loadedEntries,
                pendingCount = loadedEntries.count { e -> e.status != "completed" }
            )
        }
    }

    // MARK: - Adobe IMS OAuth 2.0 PKCE

    fun startSignIn(activityContext: Context) {
        val clientId = settings.current.effectiveAdobeClientId
        if (clientId.isEmpty()) {
            _state.update { it.copy(authError = "Informe o Adobe Client ID (API Key) do Adobe Developer Console.") }
            return
        }

        val verifier = generateCodeVerifier()
        val challenge = generateCodeChallenge(verifier)
        pendingCodeVerifier = verifier
        pendingClientId = clientId

        val authUri = Uri.parse("https://ims-na1.adobelogin.com/ims/authorize/v2")
            .buildUpon()
            .appendQueryParameter("client_id", clientId)
            .appendQueryParameter("redirect_uri", redirectUri)
            .appendQueryParameter("response_type", "code")
            .appendQueryParameter("scope", "openid,AdobeID,lr_partner_apis,offline_access")
            .appendQueryParameter("code_challenge", challenge)
            .appendQueryParameter("code_challenge_method", "S256")
            .build()

        _state.update { it.copy(isAuthenticating = true, authError = null) }
        onLog("Abrindo login Adobe Lightroom (OAuth2 PKCE)...")

        runCatching {
            val customTabs = CustomTabsIntent.Builder().setShowTitle(true).build()
            customTabs.launchUrl(activityContext, authUri)
        }.onFailure { err ->
            _state.update { it.copy(isAuthenticating = false, authError = "Não foi possível abrir navegador: ${err.message}") }
        }
    }

    fun onAppResumedWithoutRedirect() {
        if (_state.value.isAuthenticating) {
            _state.update {
                it.copy(
                    isAuthenticating = false,
                    authError = it.authError ?: "Login Adobe cancelado ou interrompido. Confira o Client ID e tente novamente."
                )
            }
            pendingCodeVerifier = null
            pendingClientId = null
        }
    }

    fun resetAuthState() {
        pendingCodeVerifier = null
        pendingClientId = null
        _state.update { it.copy(isAuthenticating = false, authError = null) }
    }

    fun handleOAuthRedirect(uri: Uri) {
        val error = uri.getQueryParameter("error")
        if (!error.isNullOrBlank()) {
            val desc = uri.getQueryParameter("error_description") ?: error
            _state.update { it.copy(isAuthenticating = false, authError = "Adobe OAuth: $desc") }
            onLog("Adobe Lightroom erro OAuth: $desc")
            return
        }

        val code = uri.getQueryParameter("code")
        val verifier = pendingCodeVerifier
        val clientId = pendingClientId ?: settings.current.effectiveAdobeClientId
        if (code.isNullOrBlank() || verifier.isNullOrBlank() || clientId.isEmpty()) {
            _state.update { it.copy(isAuthenticating = false, authError = "Retorno OAuth Adobe incompleto.") }
            return
        }

        scope.launch {
            runCatching {
                exchangeAuthCode(code, verifier, clientId)
                verifyAccountAndCatalog()
            }.onSuccess {
                pendingCodeVerifier = null
                pendingClientId = null
                _state.update {
                    it.copy(
                        isSignedIn = true,
                        isAuthenticating = false,
                        authError = null,
                        connectedAccountName = prefs.getString("user_name", null),
                        catalogId = prefs.getString("catalog_id", null)
                    )
                }
                onLog("Adobe Lightroom conectado (${prefs.getString("user_name", "Conta Adobe")})")
                fetchAlbums()
                processQueueIfPossible()
            }.onFailure { err ->
                _state.update { it.copy(isAuthenticating = false, authError = err.message ?: "Falha ao autenticar Adobe") }
                onLog("Adobe Lightroom falha no login: ${err.message}")
            }
        }
    }

    fun signOut() {
        uploadJob?.cancel()
        uploadJob = null
        fetchAlbumsJob?.cancel()
        fetchAlbumsJob = null
        cachedAlbumId = null
        cachedAlbumName = null
        prefs.edit().clear().apply()
        _state.update {
            it.copy(
                isSignedIn = false,
                isAuthenticating = false,
                connectedAccountName = null,
                catalogId = null,
                authError = null,
                isUploading = false,
                activeFilename = null,
                activeProgress = 0f,
                availableAlbums = emptyList(),
                isLoadingAlbums = false,
                albumsError = null,
                lastAlbumsSyncMs = null
            )
        }
        onLog("Adobe Lightroom desconectado.")
    }

    private fun exchangeAuthCode(code: String, verifier: String, clientId: String) {
        val params = mutableMapOf(
            "grant_type" to "authorization_code",
            "client_id" to clientId,
            "code" to code,
            "code_verifier" to verifier,
            "redirect_uri" to redirectUri
        )
        val secret = settings.current.effectiveAdobeClientSecret
        if (secret.isNotEmpty()) {
            params["client_secret"] = secret
        }
        requestToken(params)
    }

    private fun validAccessToken(forceRefresh: Boolean = false): String {
        val nowSec = System.currentTimeMillis() / 1000L
        val existing = prefs.getString("access_token", null)
        val expiry = prefs.getLong("token_expiry", 0L)
        if (!forceRefresh && !existing.isNullOrBlank() && expiry > nowSec + 60L) {
            return existing
        }

        val refresh = prefs.getString("refresh_token", null)
        val clientId = settings.current.effectiveAdobeClientId
        if (refresh.isNullOrBlank() || clientId.isEmpty()) {
            throw IllegalStateException("Sessão Adobe expirada. Conecte sua conta novamente.")
        }

        val params = mutableMapOf(
            "grant_type" to "refresh_token",
            "client_id" to clientId,
            "refresh_token" to refresh
        )
        val secret = settings.current.effectiveAdobeClientSecret
        if (secret.isNotEmpty()) {
            params["client_secret"] = secret
        }
        requestToken(params)
        return prefs.getString("access_token", null)
            ?: throw IllegalStateException("Falha ao renovar token Adobe.")
    }

    private fun requestToken(params: Map<String, String>) {
        val formBody = params.entries.joinToString("&") { (k, v) ->
            "${URLEncoder.encode(k, "UTF-8")}=${URLEncoder.encode(v, "UTF-8")}"
        }
        val conn = (URL("https://ims-na1.adobelogin.com/ims/token/v3").openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"
            connectTimeout = 25_000
            readTimeout = 30_000
            doOutput = true
            setRequestProperty("Content-Type", "application/x-www-form-urlencoded")
        }
        try {
            conn.outputStream.use { it.write(formBody.toByteArray(Charsets.UTF_8)) }
            val code = conn.responseCode
            val raw = readResponseBody(conn, code)
            if (code !in 200..299) {
                throw IllegalStateException("Adobe token HTTP $code: ${raw.take(180)}")
            }
            val json = JSONObject(raw)
            val access = json.optString("access_token")
            if (access.isBlank()) throw IllegalStateException("Token Adobe ausente na resposta.")
            val expiresIn = json.optLong("expires_in", 3600L)
            val expiry = (System.currentTimeMillis() / 1000L) + maxOf(120L, expiresIn - 60L)
            val refresh = json.optString("refresh_token", "")

            prefs.edit().apply {
                putString("access_token", access)
                putLong("token_expiry", expiry)
                if (refresh.isNotBlank()) putString("refresh_token", refresh)
                apply()
            }
        } finally {
            conn.disconnect()
        }
    }

    // MARK: - Lightroom Cloud API v2 (strips `while (1) {}`)

    private fun parseLightroomJson(raw: String): JSONObject {
        var trimmed = raw.trim()
        if (trimmed.startsWith("while (1) {}")) {
            trimmed = trimmed.removePrefix("while (1) {}").trim()
        }
        return JSONObject(trimmed)
    }

    private fun httpJsonRequest(
        method: String,
        urlString: String,
        token: String,
        apiKey: String,
        jsonBody: String? = null
    ): Pair<Int, String> {
        val conn = (URL(urlString).openConnection() as HttpURLConnection).apply {
            requestMethod = method
            useCaches = false
            connectTimeout = 25_000
            readTimeout = 60_000
            setRequestProperty("Authorization", "Bearer $token")
            setRequestProperty("X-API-Key", apiKey)
            setRequestProperty("Cache-Control", "no-cache, no-store, max-age=0")
            setRequestProperty("Pragma", "no-cache")
            if (jsonBody != null) {
                doOutput = true
                setRequestProperty("Content-Type", "application/json")
            }
        }
        return try {
            if (jsonBody != null) {
                conn.outputStream.use { it.write(jsonBody.toByteArray(Charsets.UTF_8)) }
            }
            val code = conn.responseCode
            code to readResponseBody(conn, code)
        } finally {
            conn.disconnect()
        }
    }

    private fun readResponseBody(conn: HttpURLConnection, code: Int): String {
        val stream = if (code in 200..299) conn.inputStream else conn.errorStream
        return stream?.bufferedReader()?.use { it.readText() }.orEmpty()
    }

    private fun verifyAccountAndCatalog() {
        val token = validAccessToken()
        val apiKey = settings.current.effectiveAdobeClientId

        // 1. Account check
        val (accCode, accBody) = httpJsonRequest("GET", "https://lr.adobe.io/v2/account", token, apiKey)
        if (accCode in 200..299 && accBody.isNotBlank()) {
            val json = parseLightroomJson(accBody)
            val name = json.optString("full_name").ifBlank { json.optString("email", "Conta Adobe") }
            val accId = json.optString("id", "").trim()
            prefs.edit().apply {
                putString("user_name", name)
                if (accId.isNotBlank()) putString("account_id", accId)
                apply()
            }
            val status = json.optJSONObject("entitlement")?.optString("status")
            if (!status.isNullOrBlank() && status != "subscriber" && status != "trial") {
                throw IllegalStateException("Assinatura Adobe Lightroom Cloud inativa (status: $status).")
            }
        }

        // 2. Catalog ID
        val (catCode, catBody) = httpJsonRequest("GET", "https://lr.adobe.io/v2/catalog", token, apiKey)
        if (catCode !in 200..299) {
            throw IllegalStateException("Catálogo Lightroom HTTP $catCode. Abra o app oficial do Lightroom 1 vez. (${catBody.take(100)})")
        }
        val cid = parseLightroomJson(catBody).optString("id")
        if (cid.isBlank()) {
            throw IllegalStateException("ID do catálogo Lightroom não retornado.")
        }
        prefs.edit().putString("catalog_id", cid).apply()
    }

    // MARK: - Persistent Queue & Upload

    fun enqueueFile(
        sourceFile: File,
        originalFilename: String,
        byteCount: Long,
        latitude: Double? = null,
        longitude: Double? = null,
        altitude: Double? = null
    ): File? {
        return runCatching {
            queueDir.mkdirs()
            val localName = "${UUID.randomUUID()}_$originalFilename"
            val dst = File(queueDir, localName)
            sourceFile.copyTo(dst, overwrite = true)

            val entry = LightroomQueueEntry(
                localFilename = localName,
                originalFilename = originalFilename,
                byteCount = byteCount,
                latitude = latitude,
                longitude = longitude,
                altitude = altitude
            )
            synchronized(this) {
                val updated = _state.value.entries + entry
                saveManifest(updated)
                _state.update { it.copy(entries = updated, pendingCount = updated.count { e -> e.status != "completed" }) }
            }
            val gpsTag = if (latitude != null && longitude != null) " (com GPS)" else ""
            onLog("Lightroom: $originalFilename adicionado à fila$gpsTag")
            processQueueIfPossible()
            dst
        }.onFailure { err ->
            onLog("Lightroom erro ao enfileirar $originalFilename: ${err.message}")
        }.getOrNull()
    }

    fun refreshNetworkStateAndProcess() {
        processQueueIfPossible(forceNetwork = false)
    }

    fun retryFailedAndProcess(forceNetwork: Boolean = false) {
        synchronized(this) {
            val updated = _state.value.entries.map {
                if (it.status == "failed") it.copy(status = "pending", retryCount = 0, lastError = null) else it
            }
            saveManifest(updated)
            _state.update { it.copy(entries = updated, pendingCount = updated.count { e -> e.status != "completed" }) }
        }
        processQueueIfPossible(forceNetwork = forceNetwork)
    }

    fun processQueueIfPossible(forceNetwork: Boolean = false) {
        if (!_state.value.isSignedIn) return
        if (uploadJob?.isActive == true) return
        if (_state.value.entries.none { it.status == "pending" }) {
            _state.update { it.copy(waitingForNetworkReason = null) }
            return
        }

        val blockReason = if (forceNetwork) null else networkBlockReason()
        if (blockReason != null) {
            _state.update { it.copy(waitingForNetworkReason = blockReason) }
            return
        }
        _state.update { it.copy(waitingForNetworkReason = null) }

        uploadJob = scope.launch {
            runUploadLoop(forceNetwork)
        }
    }

    private fun networkBlockReason(): String? {
        val net = networkMonitor.status.value
        val hasWifi = !net.wifiIp.isNullOrBlank()
        val hasInternet = net.hasInternet
        return when (settings.current.driveNetworkPolicy) {
            DriveNetworkPolicy.WIFI_ONLY -> {
                if (!hasInternet) "Sem internet"
                else if (!hasWifi) "Aguardando Wi-Fi"
                else null
            }
            DriveNetworkPolicy.WIFI_AND_CELLULAR -> {
                if (!hasInternet) "Sem internet" else null
            }
            DriveNetworkPolicy.CELLULAR_ONLY -> {
                if (!hasInternet) "Sem internet"
                else if (hasWifi) "Aguardando 5G/4G"
                else null
            }
        }
    }

    private suspend fun runUploadLoop(forceNetwork: Boolean) {
        _state.update { it.copy(isUploading = true) }
        try {
            while (true) {
                if (!forceNetwork) {
                    val reason = networkBlockReason()
                    if (reason != null) {
                        _state.update { it.copy(waitingForNetworkReason = reason) }
                        break
                    }
                }

                val next = _state.value.entries.firstOrNull { it.status == "pending" } ?: break
                val localFile = File(queueDir, next.localFilename)
                if (!localFile.exists()) {
                    removeEntry(next.id)
                    continue
                }

                updateEntry(next.id) { it.copy(status = "uploading", lastError = null) }
                _state.update { it.copy(activeFilename = next.originalFilename, activeProgress = 0.05f) }

                val result = runCatching {
                    uploadFileToLightroom(localFile, next.originalFilename, next.byteCount, next.latitude, next.longitude, next.altitude) { p ->
                        _state.update { it.copy(activeProgress = p) }
                    }
                }

                if (result.isSuccess) {
                    if (settings.current.deleteLocalAfterDriveUpload) {
                        localFile.delete()
                    }
                    val albumName = settings.current.lightroomAlbumName.trim()
                    removeEntry(next.id)
                    val record = LightroomCompletedRecord(
                        filename = next.originalFilename,
                        byteCount = next.byteCount,
                        albumName = albumName
                    )
                    _state.update {
                        it.copy(
                            uploadedCountSession = it.uploadedCountSession + 1,
                            completedRecords = (listOf(record) + it.completedRecords).take(50)
                        )
                    }
                    onEntryUploaded(next.originalFilename)
                    onLog("Lightroom OK: ${next.originalFilename}" + if (albumName.isNotEmpty()) " → álbum '$albumName'" else "")
                } else {
                    val err = result.exceptionOrNull()?.message ?: "Erro desconhecido"
                    val retries = next.retryCount + 1
                    val nextStatus = if (retries >= 4) "failed" else "pending"
                    updateEntry(next.id) { it.copy(status = nextStatus, retryCount = retries, lastError = err) }
                    onLog("Lightroom erro (${next.originalFilename}): $err")
                    if (nextStatus == "pending") {
                        delay(3000L * retries)
                    }
                }
            }
        } finally {
            _state.update { it.copy(isUploading = false, activeFilename = null, activeProgress = 0f) }
            uploadJob = null
        }
    }

    private fun uploadFileToLightroom(
        file: File,
        filename: String,
        byteCount: Long,
        latitude: Double? = null,
        longitude: Double? = null,
        altitude: Double? = null,
        onProgress: (Float) -> Unit
    ) {
        val token = validAccessToken()
        val apiKey = settings.current.effectiveAdobeClientId
        var cid = prefs.getString("catalog_id", null)
        var accId = prefs.getString("account_id", null)
        if (cid.isNullOrBlank() || accId.isNullOrBlank()) {
            verifyAccountAndCatalog()
            cid = prefs.getString("catalog_id", null)
                ?: throw IllegalStateException("Catálogo Lightroom indisponível.")
            accId = prefs.getString("account_id", null)
        }

        // Lightroom asset IDs are 32-char lowercase hex UUIDs (no hyphens)
        val assetId = UUID.randomUUID().toString().replace("-", "").lowercase(Locale.US)
        val subtype = detectAssetSubtype(filename)
        val isoNow = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US).apply {
            timeZone = TimeZone.getTimeZone("UTC")
        }.format(Date())

        val locationObj = if (latitude != null && longitude != null) {
            JSONObject().apply {
                put("latitude", latitude)
                put("longitude", longitude)
                if (altitude != null && altitude.isFinite()) put("altitude", altitude)
            }
        } else null

        // Step 1: Create Asset metadata placeholder
        val importSource = JSONObject().apply {
            put("fileName", filename)
            put("importedOnDevice", "CanonDrop Android")
            put("importTimestamp", isoNow)
            if (!accId.isNullOrBlank()) {
                put("importedBy", accId)
            }
        }
        fun buildMetaPayload(includeLoc: Boolean): String {
            return JSONObject().apply {
                put("subtype", subtype)
                put("payload", JSONObject().apply {
                    put("captureDate", "0000-00-00T00:00:00")
                    put("userCreated", isoNow)
                    put("userUpdated", isoNow)
                    put("importSource", importSource)
                    if (includeLoc && locationObj != null) {
                        put("location", locationObj)
                    }
                })
            }.toString()
        }

        var (createCode, createBody) = httpJsonRequest(
            "PUT",
            "https://lr.adobe.io/v2/catalogs/$cid/assets/$assetId",
            token,
            apiKey,
            buildMetaPayload(locationObj != null)
        )
        if (createCode == 400 && locationObj != null) {
            val retry = httpJsonRequest(
                "PUT",
                "https://lr.adobe.io/v2/catalogs/$cid/assets/$assetId",
                token,
                apiKey,
                buildMetaPayload(false)
            )
            createCode = retry.first
            createBody = retry.second
        }
        if (createCode !in 200..299) {
            throw IllegalStateException("Criar asset HTTP $createCode: ${createBody.take(140)}")
        }
        onProgress(0.15f)

        // Step 2: Stream original binary master (cRAW / JPEG / HEIF)
        val total = maxOf(1L, file.length())
        val masterConn = (URL("https://lr.adobe.io/v2/catalogs/$cid/assets/$assetId/master").openConnection() as HttpURLConnection).apply {
            requestMethod = "PUT"
            connectTimeout = 25_000
            readTimeout = 180_000
            doOutput = true
            setFixedLengthStreamingMode(file.length())
            setRequestProperty("Authorization", "Bearer $token")
            setRequestProperty("X-API-Key", apiKey)
            setRequestProperty("Content-Type", "application/octet-stream")
        }
        try {
            masterConn.outputStream.use { out ->
                val buf = ByteArray(131_072)
                var sent = 0L
                FileInputStream(file).use { input ->
                    while (true) {
                        val read = input.read(buf)
                        if (read <= 0) break
                        out.write(buf, 0, read)
                        sent += read
                        val frac = 0.15f + (sent.toFloat() / total.toFloat()) * 0.78f
                        onProgress(frac.coerceIn(0.15f, 0.93f))
                    }
                }
            }
            val masterCode = masterConn.responseCode
            val masterBody = readResponseBody(masterConn, masterCode)
            if (masterCode !in 200..299) {
                throw IllegalStateException("Upload master HTTP $masterCode: ${masterBody.take(140)}")
            }
        } finally {
            masterConn.disconnect()
        }
        onProgress(0.92f)

        // Step 2.5: Also send GPS location metadata POST as fallback alongside embedded EXIF/XMP GPS
        if (locationObj != null) {
            runCatching {
                val locBody = JSONObject().apply {
                    put("payload", JSONObject().apply {
                        put("location", locationObj)
                    })
                }.toString()
                httpJsonRequest(
                    "POST",
                    "https://lr.adobe.io/v2/catalogs/$cid/assets/$assetId",
                    token,
                    apiKey,
                    locBody
                )
            }
        }
        onProgress(0.95f)

        // Step 3: Optionally place into Lightroom Album
        val targetAlbum = settings.current.lightroomAlbumName.trim()
        val savedAlbumId = settings.current.lightroomAlbumId.trim()
        if (savedAlbumId.isNotEmpty() || targetAlbum.isNotEmpty()) {
            val albumId = if (savedAlbumId.isNotEmpty()) savedAlbumId else ensureAlbum(cid, targetAlbum, token, apiKey)
            if (!albumId.isNullOrBlank()) {
                val addPayload = JSONObject().apply {
                    put("resources", JSONArray().apply {
                        put(JSONObject().apply { put("id", assetId) })
                    })
                }
                runCatching {
                    val (addCode, addBody) = httpJsonRequest(
                        "PUT",
                        "https://lr.adobe.io/v2/catalogs/$cid/albums/$albumId/assets",
                        token,
                        apiKey,
                        addPayload.toString()
                    )
                    if (addCode in 200..299) {
                        onLog("Lightroom: $filename adicionado ao álbum '$targetAlbum'")
                    } else {
                        onLog("Lightroom aviso ao adicionar no álbum '$targetAlbum' HTTP $addCode: ${addBody.take(140)}")
                    }
                }
            }
        }
        onProgress(1f)
    }

    private class UnauthorizedAlbumsException : Exception()

    fun fetchAlbums() {
        if (!_state.value.isSignedIn) return
        fetchAlbumsJob?.cancel()
        val job = scope.launch {
            _state.update { it.copy(isLoadingAlbums = true, albumsError = null) }
            cachedAlbumId = null
            cachedAlbumName = null
            val result = runCatching {
                var token = validAccessToken()
                val apiKey = settings.current.effectiveAdobeClientId
                var cid = prefs.getString("catalog_id", null)
                if (cid.isNullOrBlank()) {
                    verifyAccountAndCatalog()
                    cid = prefs.getString("catalog_id", null)
                        ?: throw IllegalStateException("Catálogo Lightroom indisponível.")
                }

                try {
                    fetchAllAlbumsOnce(cid, token, apiKey)
                } catch (_: UnauthorizedAlbumsException) {
                    // Token may have been revoked or expired early — force-refresh and retry once
                    token = validAccessToken(forceRefresh = true)
                    fetchAllAlbumsOnce(cid, token, apiKey)
                }
            }

            result.onSuccess { albums ->
                _state.update {
                    it.copy(
                        availableAlbums = albums,
                        isLoadingAlbums = false,
                        albumsError = null,
                        lastAlbumsSyncMs = System.currentTimeMillis()
                    )
                }
                onLog("Lightroom: ${albums.size} álbum(ns) sincronizado(s)")
            }.onFailure { err ->
                if (err is kotlinx.coroutines.CancellationException) throw err
                _state.update {
                    it.copy(
                        isLoadingAlbums = false,
                        albumsError = err.message ?: "Erro ao listar álbuns"
                    )
                }
                onLog("Lightroom erro ao listar álbuns: ${err.message}")
            }
        }
        fetchAlbumsJob = job
    }

    private fun fetchAllAlbumsOnce(cid: String, token: String, apiKey: String): List<LightroomAlbum> {
        val collected = mutableListOf<LightroomAlbum>()
        val visitedUrls = mutableSetOf<String>()
        var nextUrl: String? = "https://lr.adobe.io/v2/catalogs/$cid/albums?subtype=collection&limit=100"
        var pages = 0

        while (nextUrl != null && pages < 20) {
            if (!visitedUrls.add(nextUrl)) break
            pages++
            val (code, body) = httpJsonRequest("GET", nextUrl, token, apiKey)
            if (code == 401) throw UnauthorizedAlbumsException()
            if (code !in 200..299) {
                throw IllegalStateException("Erro ao buscar álbuns HTTP $code: ${body.take(100)}")
            }
            val json = parseLightroomJson(body)
            val resources = json.optJSONArray("resources")
            if (resources != null) {
                for (i in 0 until resources.length()) {
                    val item = resources.optJSONObject(i) ?: continue
                    if (item.optBoolean("deleted", false)) continue
                    val payload = item.optJSONObject("payload") ?: continue
                    if (payload.optBoolean("deleted", false)) continue
                    val id = item.optString("id", "").trim()
                    val name = payload.optString("name", "").trim()
                    val subtype = item.optString("subtype", "collection")
                    if (id.isNotEmpty() && name.isNotEmpty()) {
                        collected.add(LightroomAlbum(id = id, name = name, subtype = subtype))
                    }
                }
            }
            val nextHref = json.optJSONObject("links")?.optJSONObject("next")?.optString("href", "")?.trim().orEmpty()
            nextUrl = if (nextHref.isNotEmpty()) {
                val base = json.optString("base", "https://lr.adobe.io/v2/catalogs/$cid/")
                if (nextHref.startsWith("http")) {
                    nextHref
                } else {
                    runCatching { URL(URL(base), nextHref).toString() }.getOrElse {
                        if (base.endsWith("/")) "$base$nextHref" else "$base/$nextHref"
                    }
                }
            } else null
        }

        return collected.distinctBy { it.id }.sortedBy { it.name.lowercase(Locale.getDefault()) }
    }

    private fun ensureAlbum(catalogId: String, albumName: String, token: String, apiKey: String): String? {
        if (cachedAlbumName == albumName && !cachedAlbumId.isNullOrBlank()) {
            return cachedAlbumId
        }

        // List albums to find existing
        val foundId: String? = runCatching {
            val (code, body) = httpJsonRequest(
                "GET",
                "https://lr.adobe.io/v2/catalogs/$catalogId/albums?subtype=collection&limit=100",
                token,
                apiKey
            )
            if (code in 200..299 && body.isNotBlank()) {
                val json = parseLightroomJson(body)
                val resources = json.optJSONArray("resources")
                var match: String? = null
                if (resources != null) {
                    for (i in 0 until resources.length()) {
                        val item = resources.optJSONObject(i) ?: continue
                        val name = item.optJSONObject("payload")?.optString("name")
                        val id = item.optString("id")
                        if (name.equals(albumName, ignoreCase = true) && id.isNotBlank()) {
                            match = id
                            break
                        }
                    }
                }
                match
            } else null
        }.getOrNull()

        if (!foundId.isNullOrBlank()) {
            cachedAlbumName = albumName
            cachedAlbumId = foundId
            return foundId
        }

        // Create new album
        val newAlbumId = UUID.randomUUID().toString().replace("-", "").lowercase(Locale.US)
        val isoNow = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US).apply {
            timeZone = TimeZone.getTimeZone("UTC")
        }.format(Date())

        val body = JSONObject().apply {
            put("subtype", "collection")
            put("serviceId", apiKey)
            put("payload", JSONObject().apply {
                put("name", albumName)
                put("userCreated", isoNow)
                put("userUpdated", isoNow)
            })
        }

        return runCatching {
            val (code, _) = httpJsonRequest(
                "PUT",
                "https://lr.adobe.io/v2/catalogs/$catalogId/albums/$newAlbumId",
                token,
                apiKey,
                body.toString()
            )
            if (code in 200..299) {
                cachedAlbumName = albumName
                cachedAlbumId = newAlbumId
                newAlbumId
            } else null
        }.getOrNull()
    }

    private fun detectAssetSubtype(filename: String): String {
        return when (filename.substringAfterLast('.', "").lowercase(Locale.US)) {
            "mp4", "mov", "m4v", "crm" -> "video"
            else -> "image"
        }
    }

    // MARK: - Persistence Helpers

    private fun updateEntry(id: String, transform: (LightroomQueueEntry) -> LightroomQueueEntry) {
        synchronized(this) {
            val updated = _state.value.entries.map { if (it.id == id) transform(it) else it }
            saveManifest(updated)
            _state.update { it.copy(entries = updated, pendingCount = updated.count { e -> e.status != "completed" }) }
        }
    }

    private fun removeEntry(id: String) {
        synchronized(this) {
            val updated = _state.value.entries.filterNot { it.id == id }
            saveManifest(updated)
            _state.update { it.copy(entries = updated, pendingCount = updated.count { e -> e.status != "completed" }) }
        }
    }

    private fun loadManifest(): List<LightroomQueueEntry> {
        if (!manifestFile.exists()) return emptyList()
        return runCatching {
            val arr = JSONArray(manifestFile.readText())
            buildList {
                for (i in 0 until arr.length()) {
                    val o = arr.getJSONObject(i)
                    val rawStatus = o.optString("status", "pending")
                    val rawError = o.optString("lastError").ifBlank { null }
                    val shouldAutoRetry = rawStatus == "uploading" || (rawStatus == "failed" && rawError?.contains("importedBy") == true)
                    add(
                        LightroomQueueEntry(
                            id = o.optString("id", UUID.randomUUID().toString()),
                            localFilename = o.getString("localFilename"),
                            originalFilename = o.getString("originalFilename"),
                            byteCount = o.optLong("byteCount", 0L),
                            status = if (shouldAutoRetry) "pending" else rawStatus,
                            lastError = if (shouldAutoRetry) null else rawError,
                            retryCount = if (shouldAutoRetry) 0 else o.optInt("retryCount", 0),
                            latitude = if (o.has("latitude") && !o.isNull("latitude")) o.optDouble("latitude") else null,
                            longitude = if (o.has("longitude") && !o.isNull("longitude")) o.optDouble("longitude") else null,
                            altitude = if (o.has("altitude") && !o.isNull("altitude")) o.optDouble("altitude") else null
                        )
                    )
                }
            }
        }.getOrDefault(emptyList())
    }

    private fun saveManifest(entries: List<LightroomQueueEntry>) {
        runCatching {
            val arr = JSONArray()
            entries.forEach { e ->
                arr.put(JSONObject().apply {
                    put("id", e.id)
                    put("localFilename", e.localFilename)
                    put("originalFilename", e.originalFilename)
                    put("byteCount", e.byteCount)
                    put("status", e.status)
                    if (e.lastError != null) put("lastError", e.lastError)
                    put("retryCount", e.retryCount)
                    if (e.latitude != null) put("latitude", e.latitude)
                    if (e.longitude != null) put("longitude", e.longitude)
                    if (e.altitude != null) put("altitude", e.altitude)
                })
            }
            manifestFile.writeText(arr.toString())
        }
    }

    private fun generateCodeVerifier(): String {
        val bytes = ByteArray(32)
        SecureRandom().nextBytes(bytes)
        return Base64.encodeToString(bytes, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
    }

    private fun generateCodeChallenge(verifier: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(verifier.toByteArray(Charsets.US_ASCII))
        return Base64.encodeToString(digest, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
    }
}
