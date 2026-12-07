package cloud.tsbp.canondrop.core

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.util.Base64
import androidx.browser.customtabs.CustomTabsIntent
import cloud.tsbp.canondrop.data.AppSettings
import cloud.tsbp.canondrop.data.DriveNetworkPolicy
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.File
import java.io.FileInputStream
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.security.MessageDigest
import java.security.SecureRandom
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.UUID

enum class DriveEntryStatus { PENDING, UPLOADING, FAILED, COMPLETED }

data class DriveQueueEntry(
    val id: String,
    val localFilename: String,
    val originalFilename: String,
    val dateFolder: String,
    val byteCount: Long,
    val status: DriveEntryStatus = DriveEntryStatus.PENDING,
    val lastError: String? = null,
    val retryCount: Int = 0
)

data class DriveCompletedRecord(
    val id: String = UUID.randomUUID().toString(),
    val filename: String,
    val byteCount: Long,
    val driveFolderPath: String,
    val uploadedAtMs: Long = System.currentTimeMillis()
)

data class DriveSyncState(
    val isSignedIn: Boolean = false,
    val connectedEmail: String? = null,
    val isAuthenticating: Boolean = false,
    val authError: String? = null,
    val isUploading: Boolean = false,
    val activeFilename: String? = null,
    val activeProgress: Float = 0f,
    val uploadedCountSession: Int = 0,
    val entries: List<DriveQueueEntry> = emptyList(),
    val completedRecords: List<DriveCompletedRecord> = emptyList(),
    val waitingReason: String? = null
) {
    val pendingCount: Int get() = entries.count { it.status != DriveEntryStatus.COMPLETED }
}

class GoogleDriveSyncManager(
    private val context: Context,
    private val settings: AppSettings,
    private val networkMonitor: NetworkMonitor,
    private val onLog: (String) -> Unit,
    private val onEntryUploaded: (String) -> Unit
) {
    private val prefs = context.getSharedPreferences("canondrop_drive_auth", Context.MODE_PRIVATE)
    private val queueDir = File(context.filesDir, "DriveQueue").apply { mkdirs() }
    private val manifestFile = File(queueDir, "queue.json")
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val _state = MutableStateFlow(DriveSyncState())
    val state: StateFlow<DriveSyncState> = _state.asStateFlow()

    private var pendingCodeVerifier: String? = null
    private var uploadJob: Job? = null

    private var cachedRootName: String? = null
    private var cachedRootId: String? = null
    private val cachedDateFolders = mutableMapOf<String, String>()

    init {
        val refresh = prefs.getString("refresh_token", null)
        val email = prefs.getString("user_email", null)
        val loaded = loadManifest()
        _state.update {
            it.copy(
                isSignedIn = !refresh.isNullOrBlank(),
                connectedEmail = email,
                entries = loaded,
                waitingReason = computeWaitingReason()
            )
        }
    }

    fun isNetworkAllowedNow(): Boolean {
        val net = networkMonitor.status.value
        return when (settings.current.driveNetworkPolicy) {
            DriveNetworkPolicy.WIFI_ONLY -> net.isWifiConnected
            DriveNetworkPolicy.CELLULAR_ONLY -> net.isCellularConnected
            DriveNetworkPolicy.WIFI_AND_CELLULAR -> net.hasInternet
        }
    }

    fun computeWaitingReason(): String? {
        if (isNetworkAllowedNow()) return null
        return when (settings.current.driveNetworkPolicy) {
            DriveNetworkPolicy.WIFI_ONLY -> "Aguardando Wi-Fi"
            DriveNetworkPolicy.CELLULAR_ONLY -> "Aguardando 5G/4G"
            DriveNetworkPolicy.WIFI_AND_CELLULAR -> "Sem conexão com a internet"
        }
    }

    fun refreshNetworkStateAndProcess() {
        val reason = computeWaitingReason()
        _state.update { it.copy(waitingReason = reason) }
        if (_state.value.isUploading && reason != null) {
            uploadJob?.cancel()
            uploadJob = null
            _state.update { st ->
                st.copy(
                    isUploading = false,
                    activeFilename = null,
                    activeProgress = 0f,
                    entries = st.entries.map { if (it.status == DriveEntryStatus.UPLOADING) it.copy(status = DriveEntryStatus.PENDING) else it }
                )
            }
            saveManifest()
            onLog("Google Drive pausado: $reason")
            return
        }
        processQueueIfPossible()
    }

    // MARK: - OAuth2 PKCE (Custom Tabs)

    fun resetAuthState() {
        pendingCodeVerifier = null
        _state.update { it.copy(isAuthenticating = false, authError = null) }
    }

    fun onAppResumedWithoutRedirect() {
        if (_state.value.isAuthenticating && pendingCodeVerifier != null) {
            // User pressed Back from Chrome Custom Tabs (e.g., invalid Client ID error page)
            // Unlock UI cleanly so they can edit the Client ID and try again!
            pendingCodeVerifier = null
            _state.update {
                it.copy(
                    isAuthenticating = false,
                    authError = it.authError ?: "Login não concluído. Confira o Client ID acima (ou veja a FAQ abaixo) e tente novamente."
                )
            }
        }
    }

    fun startSignIn(activityContext: Context) {
        val clientId = settings.current.googleClientId.trim().ifBlank { AppSettings.DEFAULT_GOOGLE_CLIENT_ID }.ifBlank { AppSettings.DEFAULT_GOOGLE_CLIENT_ID }
        if (!clientId.endsWith(".apps.googleusercontent.com")) {
            _state.update { it.copy(authError = "Client ID inválido. Deve terminar com .apps.googleusercontent.com") }
            return
        }

        val verifier = generateCodeVerifier()
        pendingCodeVerifier = verifier
        val challenge = generateCodeChallenge(verifier)
        val redirectUri = "cloud.tsbp.canondrop:/oauth2redirect"

        val authUri = Uri.parse("https://accounts.google.com/o/oauth2/v2/auth").buildUpon()
            .appendQueryParameter("client_id", clientId)
            .appendQueryParameter("redirect_uri", redirectUri)
            .appendQueryParameter("response_type", "code")
            .appendQueryParameter("scope", "https://www.googleapis.com/auth/drive.file https://www.googleapis.com/auth/userinfo.email")
            .appendQueryParameter("code_challenge", challenge)
            .appendQueryParameter("code_challenge_method", "S256")
            .appendQueryParameter("access_type", "offline")
            .appendQueryParameter("prompt", "consent")
            .build()

        _state.update { it.copy(isAuthenticating = true, authError = null) }
        runCatching {
            val customTabs = CustomTabsIntent.Builder().build()
            customTabs.launchUrl(activityContext, authUri)
        }.onFailure {
            val fallback = Intent(Intent.ACTION_VIEW, authUri).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            activityContext.startActivity(fallback)
        }
    }

    fun handleOAuthRedirect(uri: Uri) {
        val error = uri.getQueryParameter("error")
        if (!error.isNullOrBlank()) {
            _state.update { it.copy(isAuthenticating = false, authError = "Login cancelado/negado: $error") }
            return
        }
        val code = uri.getQueryParameter("code")
        val verifier = pendingCodeVerifier
        pendingCodeVerifier = null

        if (code.isNullOrBlank() || verifier.isNullOrBlank()) {
            _state.update { it.copy(isAuthenticating = false, authError = "Código de autorização não recebido.") }
            return
        }

        scope.launch {
            exchangeCode(code, verifier)
        }
    }

    private suspend fun exchangeCode(code: String, verifier: String) {
        val clientId = settings.current.googleClientId.trim().ifBlank { AppSettings.DEFAULT_GOOGLE_CLIENT_ID }.ifBlank { AppSettings.DEFAULT_GOOGLE_CLIENT_ID }
        val body = formEncode(
            mapOf(
                "client_id" to clientId,
                "code" to code,
                "code_verifier" to verifier,
                "redirect_uri" to "cloud.tsbp.canondrop:/oauth2redirect",
                "grant_type" to "authorization_code"
            )
        )

        runCatching {
            val (status, resp) = httpPostForm("https://oauth2.googleapis.com/token", body)
            if (status !in 200..299) {
                throw IllegalStateException("Erro HTTP $status ao autenticar: $resp")
            }
            val json = JSONObject(resp)
            val accessToken = json.getString("access_token")
            val expiresIn = json.optInt("expires_in", 3600)
            val refreshToken = json.optString("refresh_token", "")
            val expiryMs = System.currentTimeMillis() + (expiresIn - 60) * 1000L

            prefs.edit().apply {
                putString("access_token", accessToken)
                putLong("token_expiry", expiryMs)
                if (refreshToken.isNotBlank()) putString("refresh_token", refreshToken)
                apply()
            }

            val email = fetchUserEmail(accessToken)
            if (!email.isNullOrBlank()) {
                prefs.edit().putString("user_email", email).apply()
            }

            _state.update {
                it.copy(
                    isSignedIn = true,
                    isAuthenticating = false,
                    connectedEmail = email ?: it.connectedEmail,
                    authError = null
                )
            }
            onLog("Google Drive conectado (${email ?: "conta Google"})")
            processQueueIfPossible()
        }.onFailure { err ->
            _state.update { it.copy(isAuthenticating = false, authError = err.message) }
        }
    }

    fun signOut() {
        uploadJob?.cancel()
        uploadJob = null
        prefs.edit().clear().apply()
        cachedRootId = null
        cachedDateFolders.clear()
        _state.update {
            it.copy(
                isSignedIn = false,
                connectedEmail = null,
                isUploading = false,
                activeFilename = null,
                activeProgress = 0f
            )
        }
        onLog("Conta Google desconectada")
    }

    private fun validAccessToken(): String {
        val cached = prefs.getString("access_token", null)
        val expiry = prefs.getLong("token_expiry", 0L)
        if (!cached.isNullOrBlank() && System.currentTimeMillis() < expiry) {
            return cached
        }
        val refresh = prefs.getString("refresh_token", null)
            ?: throw IllegalStateException("Conta Google não conectada.")
        val clientId = settings.current.googleClientId.trim().ifBlank { AppSettings.DEFAULT_GOOGLE_CLIENT_ID }
        val body = formEncode(
            mapOf(
                "client_id" to clientId,
                "refresh_token" to refresh,
                "grant_type" to "refresh_token"
            )
        )
        val (status, resp) = httpPostForm("https://oauth2.googleapis.com/token", body)
        if (status !in 200..299) {
            throw IllegalStateException("Falha ao renovar token Google ($status): $resp")
        }
        val json = JSONObject(resp)
        val accessToken = json.getString("access_token")
        val expiresIn = json.optInt("expires_in", 3600)
        prefs.edit()
            .putString("access_token", accessToken)
            .putLong("token_expiry", System.currentTimeMillis() + (expiresIn - 60) * 1000L)
            .apply()
        return accessToken
    }

    private fun fetchUserEmail(token: String): String? {
        return runCatching {
            val conn = (URL("https://www.googleapis.com/oauth2/v2/userinfo").openConnection() as HttpURLConnection).apply {
                setRequestProperty("Authorization", "Bearer $token")
                connectTimeout = 8000
                readTimeout = 8000
            }
            val text = conn.inputStream.bufferedReader().use { it.readText() }
            JSONObject(text).optString("email", null)
        }.getOrNull()
    }

    // MARK: - Queue & Resumable Upload

    suspend fun enqueueFile(sourceFile: File, originalFilename: String, byteCount: Long): File? = withContext(Dispatchers.IO) {
        runCatching {
            queueDir.mkdirs()
            val id = UUID.randomUUID().toString()
            val localName = "${id}_$originalFilename"
            val dest = File(queueDir, localName)
            sourceFile.copyTo(dest, overwrite = true)

            val dateStr = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(Date())
            val entry = DriveQueueEntry(
                id = id,
                localFilename = localName,
                originalFilename = originalFilename,
                dateFolder = dateStr,
                byteCount = byteCount
            )
            _state.update { it.copy(entries = it.entries + entry, waitingReason = computeWaitingReason()) }
            saveManifest()

            if (_state.value.isSignedIn) {
                processQueueIfPossible()
            } else {
                onLog("Google Drive: $originalFilename salvo na fila (conecte nos Ajustes para enviar)")
            }
            dest
        }.onFailure { err ->
            onLog("Erro ao enfileirar $originalFilename: ${err.message}")
        }.getOrNull()
    }

    fun retryFailedAndProcess(forceNetwork: Boolean = false) {
        _state.update { st ->
            st.copy(
                entries = st.entries.map {
                    if (it.status == DriveEntryStatus.FAILED) {
                        it.copy(status = DriveEntryStatus.PENDING, retryCount = 0, lastError = null)
                    } else it
                }
            )
        }
        saveManifest()
        processQueueIfPossible(forceNetwork)
    }

    fun clearAllQueue() {
        uploadJob?.cancel()
        uploadJob = null
        _state.value.entries.forEach { File(queueDir, it.localFilename).delete() }
        _state.update {
            it.copy(entries = emptyList(), isUploading = false, activeFilename = null, activeProgress = 0f)
        }
        saveManifest()
    }

    fun processQueueIfPossible(forceNetwork: Boolean = false) {
        val current = _state.value
        if (!current.isSignedIn || current.isUploading) return
        if (current.entries.none { it.status == DriveEntryStatus.PENDING || (it.status == DriveEntryStatus.FAILED && it.retryCount < 5) }) {
            return
        }
        if (!forceNetwork && !isNetworkAllowedNow()) {
            val reason = computeWaitingReason()
            _state.update { it.copy(waitingReason = reason) }
            if (reason != null) onLog("Google Drive em espera: $reason (${current.pendingCount} na fila)")
            return
        }

        _state.update { it.copy(isUploading = true, waitingReason = null) }
        uploadJob = scope.launch {
            runUploadLoop(forceNetwork)
        }
    }

    private suspend fun runUploadLoop(forceNetwork: Boolean) {
        try {
            while (scope.isActive) {
                if (!_state.value.isSignedIn) break
                if (!forceNetwork && !isNetworkAllowedNow()) break

                val next = _state.value.entries.firstOrNull {
                    it.status == DriveEntryStatus.PENDING || (it.status == DriveEntryStatus.FAILED && it.retryCount < 5)
                } ?: break

                val localFile = File(queueDir, next.localFilename)
                if (!localFile.exists()) {
                    _state.update { st -> st.copy(entries = st.entries.filterNot { it.id == next.id }) }
                    saveManifest()
                    continue
                }

                updateEntry(next.id) { it.copy(status = DriveEntryStatus.UPLOADING, lastError = null) }
                _state.update { it.copy(activeFilename = next.originalFilename, activeProgress = 0f) }

                runCatching {
                    val token = validAccessToken()
                    val folderId = resolveTargetFolderId(next.dateFolder, token)
                    uploadFileResumable(localFile, next.originalFilename, folderId, token)
                }.onSuccess {
                    val rootName = settings.current.googleDriveFolderName.trim().ifEmpty { "CanonDrop" }
                    val folderPath = if (settings.current.googleDriveOrganizeByDate) "Meu Drive / $rootName / ${next.dateFolder}" else "Meu Drive / $rootName"
                    val record = DriveCompletedRecord(
                        filename = next.originalFilename,
                        byteCount = next.byteCount,
                        driveFolderPath = folderPath
                    )
                    if (settings.current.deleteLocalAfterDriveUpload) {
                        localFile.delete()
                        _state.update { st ->
                            st.copy(
                                entries = st.entries.filterNot { it.id == next.id },
                                uploadedCountSession = st.uploadedCountSession + 1,
                                completedRecords = (listOf(record) + st.completedRecords).take(100)
                            )
                        }
                    } else {
                        updateEntry(next.id) { it.copy(status = DriveEntryStatus.COMPLETED) }
                        _state.update { st ->
                            st.copy(
                                uploadedCountSession = st.uploadedCountSession + 1,
                                completedRecords = (listOf(record) + st.completedRecords).take(100)
                            )
                        }
                    }
                    saveManifest()
                    onLog("Google Drive ✓ Enviado: ${next.originalFilename} → $folderPath")
                    onEntryUploaded(next.originalFilename)
                }.onFailure { err ->
                    updateEntry(next.id) {
                        it.copy(
                            status = DriveEntryStatus.FAILED,
                            retryCount = it.retryCount + 1,
                            lastError = err.message ?: "Erro de rede"
                        )
                    }
                    saveManifest()
                    onLog("Google Drive erro (${next.originalFilename}): ${err.message}")
                    delay(4000)
                    return
                }
            }
        } finally {
            _state.update {
                it.copy(
                    isUploading = false,
                    activeFilename = null,
                    activeProgress = 0f,
                    waitingReason = computeWaitingReason()
                )
            }
        }
    }

    private fun resolveTargetFolderId(dateFolder: String, token: String): String {
        val rootName = settings.current.googleDriveFolderName.trim().ifEmpty { "CanonDrop" }
        val rootId = if (cachedRootName == rootName && cachedRootId != null) {
            cachedRootId!!
        } else {
            val id = findOrCreateFolder(rootName, null, token)
            cachedRootName = rootName
            cachedRootId = id
            cachedDateFolders.clear()
            id
        }
        if (!settings.current.googleDriveOrganizeByDate) return rootId
        return cachedDateFolders.getOrPut(dateFolder) {
            findOrCreateFolder(dateFolder, rootId, token)
        }
    }

    private fun findOrCreateFolder(name: String, parentId: String?, token: String): String {
        val escaped = name.replace("'", "\\'")
        val q = buildString {
            append("mimeType = 'application/vnd.google-apps.folder' and name = '$escaped' and trashed = false")
            if (parentId != null) append(" and '$parentId' in parents")
        }
        val searchUrl = "https://www.googleapis.com/drive/v3/files?q=${URLEncoder.encode(q, "UTF-8")}&fields=files(id,name)&pageSize=1"
        val searchConn = (URL(searchUrl).openConnection() as HttpURLConnection).apply {
            setRequestProperty("Authorization", "Bearer $token")
            connectTimeout = 10_000
            readTimeout = 15_000
        }
        val searchCode = searchConn.responseCode
        val searchBody = readResponseText(searchConn)
        if (searchCode !in 200..299) {
            throw IllegalStateException("Erro HTTP $searchCode ao consultar pasta: ${extractGoogleError(searchBody)}")
        }
        val files = JSONObject(searchBody).optJSONArray("files")
        if (files != null && files.length() > 0) {
            return files.getJSONObject(0).getString("id")
        }

        val createConn = (URL("https://www.googleapis.com/drive/v3/files").openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"
            doOutput = true
            setRequestProperty("Authorization", "Bearer $token")
            setRequestProperty("Content-Type", "application/json; charset=UTF-8")
            connectTimeout = 10_000
            readTimeout = 15_000
        }
        val meta = JSONObject().apply {
            put("name", name)
            put("mimeType", "application/vnd.google-apps.folder")
            if (parentId != null) put("parents", JSONArray().put(parentId))
        }
        OutputStreamWriter(createConn.outputStream, Charsets.UTF_8).use { it.write(meta.toString()) }
        val createCode = createConn.responseCode
        val createBody = readResponseText(createConn)
        if (createCode !in 200..299) {
            throw IllegalStateException("Erro HTTP $createCode ao criar pasta $name: ${extractGoogleError(createBody)}")
        }
        return JSONObject(createBody).getString("id")
    }

    private fun uploadFileResumable(file: File, filename: String, parentFolderId: String, token: String) {
        val mime = MediaImporter.mimeTypeFor(filename)
        val fileSize = file.length()

        val initConn = (URL("https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable").openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"
            doOutput = true
            setRequestProperty("Authorization", "Bearer $token")
            setRequestProperty("Content-Type", "application/json; charset=UTF-8")
            setRequestProperty("X-Upload-Content-Type", mime)
            setRequestProperty("X-Upload-Content-Length", fileSize.toString())
            connectTimeout = 15_000
            readTimeout = 20_000
        }
        val meta = JSONObject().apply {
            put("name", filename)
            put("parents", JSONArray().put(parentFolderId))
        }
        OutputStreamWriter(initConn.outputStream, Charsets.UTF_8).use { it.write(meta.toString()) }
        val initCode = initConn.responseCode
        val location = initConn.getHeaderField("Location")
        if (initCode !in 200..299 || location.isNullOrBlank()) {
            val errBody = readResponseText(initConn)
            throw IllegalStateException("Erro HTTP $initCode ao iniciar upload: ${extractGoogleError(errBody)}")
        }

        val putConn = (URL(location).openConnection() as HttpURLConnection).apply {
            requestMethod = "PUT"
            doOutput = true
            setFixedLengthStreamingMode(fileSize)
            setRequestProperty("Content-Type", mime)
            connectTimeout = 20_000
            readTimeout = 120_000
        }

        BufferedInputStream(FileInputStream(file), 131_072).use { input ->
            putConn.outputStream.use { out ->
                val buf = ByteArray(131_072)
                var sent = 0L
                var lastReportMs = 0L
                while (true) {
                    val n = input.read(buf)
                    if (n <= 0) break
                    out.write(buf, 0, n)
                    sent += n
                    val now = System.currentTimeMillis()
                    if (now - lastReportMs >= 120 && fileSize > 0) {
                        lastReportMs = now
                        val progress = (sent.toFloat() / fileSize.toFloat()).coerceIn(0f, 1f)
                        _state.update { it.copy(activeProgress = progress) }
                    }
                }
                out.flush()
            }
        }

        val putCode = putConn.responseCode
        if (putCode !in 200..299) {
            val errBody = readResponseText(putConn)
            throw IllegalStateException("Erro HTTP $putCode no upload: ${extractGoogleError(errBody)}")
        }
        _state.update { it.copy(activeProgress = 1f) }
    }

    // MARK: - Helpers & Persistence

    private fun updateEntry(id: String, transform: (DriveQueueEntry) -> DriveQueueEntry) {
        _state.update { st ->
            st.copy(entries = st.entries.map { if (it.id == id) transform(it) else it })
        }
    }

    private fun saveManifest() {
        runCatching {
            val arr = JSONArray()
            _state.value.entries.forEach { e ->
                arr.put(JSONObject().apply {
                    put("id", e.id)
                    put("localFilename", e.localFilename)
                    put("originalFilename", e.originalFilename)
                    put("dateFolder", e.dateFolder)
                    put("byteCount", e.byteCount)
                    put("status", e.status.name)
                    put("lastError", e.lastError)
                    put("retryCount", e.retryCount)
                })
            }
            manifestFile.writeText(arr.toString())
        }
    }

    private fun loadManifest(): List<DriveQueueEntry> {
        if (!manifestFile.exists()) return emptyList()
        return runCatching {
            val arr = JSONArray(manifestFile.readText())
            List(arr.length()) { idx ->
                val o = arr.getJSONObject(idx)
                val rawStatus = runCatching { DriveEntryStatus.valueOf(o.getString("status")) }.getOrDefault(DriveEntryStatus.PENDING)
                DriveQueueEntry(
                    id = o.getString("id"),
                    localFilename = o.getString("localFilename"),
                    originalFilename = o.getString("originalFilename"),
                    dateFolder = o.getString("dateFolder"),
                    byteCount = o.getLong("byteCount"),
                    status = if (rawStatus == DriveEntryStatus.UPLOADING) DriveEntryStatus.PENDING else rawStatus,
                    lastError = o.optString("lastError", "").ifBlank { null },
                    retryCount = o.optInt("retryCount", 0)
                )
            }
        }.getOrDefault(emptyList())
    }

    fun getAppSigningSha1(): String {
        return runCatching {
            val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val info = context.packageManager.getPackageInfo(context.packageName, PackageManager.GET_SIGNING_CERTIFICATES)
                info.signingInfo?.apkContentsSigners
            } else {
                @Suppress("DEPRECATION")
                context.packageManager.getPackageInfo(context.packageName, PackageManager.GET_SIGNATURES).signatures
            }
            val certBytes = signatures?.firstOrNull()?.toByteArray() ?: return "Indisponível"
            val digest = MessageDigest.getInstance("SHA-1").digest(certBytes)
            digest.joinToString(":") { "%02X".format(it) }
        }.getOrDefault("Indisponível")
    }

    private fun httpPostForm(urlStr: String, encodedBody: String): Pair<Int, String> {
        val conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"
            doOutput = true
            setRequestProperty("Content-Type", "application/x-www-form-urlencoded")
            connectTimeout = 10_000
            readTimeout = 15_000
        }
        OutputStreamWriter(conn.outputStream, Charsets.UTF_8).use { it.write(encodedBody) }
        return conn.responseCode to readResponseText(conn)
    }

    private fun readResponseText(conn: HttpURLConnection): String {
        val stream = if (conn.responseCode in 200..299) conn.inputStream else conn.errorStream
        return stream?.bufferedReader()?.use { it.readText() } ?: ""
    }

    private fun extractGoogleError(body: String): String {
        return runCatching {
            JSONObject(body).optJSONObject("error")?.optString("message")
        }.getOrNull()?.takeIf { it.isNotBlank() } ?: body.take(180).ifBlank { "Sem detalhes" }
    }

    private fun formEncode(map: Map<String, String>): String =
        map.entries.joinToString("&") { (k, v) ->
            "${URLEncoder.encode(k, "UTF-8")}=${URLEncoder.encode(v, "UTF-8")}"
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
