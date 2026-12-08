package cloud.tsbp.canondrop.core

import android.content.Context
import android.net.Uri
import androidx.documentfile.provider.DocumentFile
import cloud.tsbp.canondrop.data.AppSettings
import cloud.tsbp.canondrop.data.SettingsState
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

data class LogEntry(
    val time: String,
    val message: String
)

data class AppUiState(
    val settings: SettingsState = SettingsState(),
    val network: NetworkStatus = NetworkStatus(),
    val isServerRunning: Boolean = false,
    val serverError: String? = null,
    val connectedClients: Int = 0,
    val connectedClientIps: List<String> = emptyList(),
    val activeTransfer: FtpTransferProgress? = null,
    val items: List<TransferredItem> = emptyList(),
    val totalBytes: Long = 0L,
    val logs: List<LogEntry> = emptyList(),
    val latestTetherItem: TransferredItem? = null
)

class TransferRepository(private val appContext: Context) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    val settings = AppSettings(appContext)
    val networkMonitor = NetworkMonitor(appContext)
    val locationTracker = LocationTracker(appContext, onLog = ::appendLog)
    val mediaImporter = MediaImporter(appContext)
    val driveSync = GoogleDriveSyncManager(
        context = appContext,
        settings = settings,
        networkMonitor = networkMonitor,
        onLog = ::appendLog,
        onEntryUploaded = ::markItemUploaded
    )
    val lightroomSync = LightroomSyncManager(
        context = appContext,
        settings = settings,
        networkMonitor = networkMonitor,
        onLog = ::appendLog,
        onEntryUploaded = ::markItemLightroomUploaded
    )
    val ccapi = CcapiClient(
        settings = settings,
        stagingDir = File(appContext.cacheDir, "FtpStaging"),
        onProgress = { progress ->
            _uiState.update { it.copy(activeTransfer = progress) }
        },
        onFileDownloaded = { completed ->
            scope.launch { handleCompletedFile(completed) }
        },
        onLog = ::appendLog
    )
    val youtubeLive = YouTubeLiveStreamer(
        context = appContext,
        onLog = ::appendLog
    )
    val otaUpdater = OtaUpdateManager(
        context = appContext,
        onLog = ::appendLog
    )

    private val _uiState = MutableStateFlow(AppUiState(settings = settings.current))
    val uiState: StateFlow<AppUiState> = _uiState.asStateFlow()

    private val ftpServer = FtpServer(
        stagingDir = File(appContext.cacheDir, "FtpStaging"),
        configProvider = {
            val s = settings.current
            FtpConfig(s.ftpPort, s.allowAnonymous, s.ftpUsername, s.ftpPassword)
        },
        localIpResolver = { remote -> networkMonitor.bestLocalIpFor(remote) },
        onStateChanged = { running, err ->
            _uiState.update { it.copy(isServerRunning = running, serverError = err) }
        },
        onClientsChanged = { count, ips ->
            _uiState.update {
                it.copy(
                    connectedClients = count,
                    connectedClientIps = ips,
                    activeTransfer = if (count == 0) null else it.activeTransfer
                )
            }
        },
        onProgress = { progress ->
            _uiState.update { it.copy(activeTransfer = progress) }
        },
        onFileCompleted = { completed ->
            scope.launch { handleCompletedFile(completed) }
        },
        onLog = ::appendLog
    )

    init {
        networkMonitor.onNetworkChanged = {
            driveSync.refreshNetworkStateAndProcess()
            lightroomSync.refreshNetworkStateAndProcess()
        }
        networkMonitor.start()

        scope.launch {
            combine(settings.state, networkMonitor.status) { s, n -> s to n }.collect { (s, n) ->
                _uiState.update { it.copy(settings = s, network = n) }
            }
        }

        scope.launch {
            ccapi.state.collect { st ->
                if (st.currentFrame != null) {
                    youtubeLive.updateLatestFrame(st.currentFrame)
                }
                if (!st.isConnected && (youtubeLive.state.value.isLive || youtubeLive.state.value.isConnecting)) {
                    youtubeLive.stop()
                }
            }
        }
    }

    fun requestStartServer() {
        FtpForegroundService.start(appContext)
    }

    fun requestStopServer() {
        FtpForegroundService.stop(appContext)
    }

    fun toggleServer() {
        if (_uiState.value.isServerRunning) requestStopServer() else requestStartServer()
    }

    fun restartServer() {
        if (_uiState.value.isServerRunning) {
            ftpServer.restart()
        } else {
            requestStartServer()
        }
    }

    internal fun startServerInternal() {
        ftpServer.start()
        driveSync.processQueueIfPossible()
        lightroomSync.processQueueIfPossible()
    }

    internal fun stopServerInternal() {
        ftpServer.stop()
        _uiState.update { it.copy(activeTransfer = null) }
    }

    fun saveExternalFolderUri(uri: Uri) {
        val label = DocumentFile.fromTreeUri(appContext, uri)?.name ?: uri.lastPathSegment ?: "Pasta Externa"
        settings.update { it.copy(externalTreeUri = uri.toString(), externalTreeLabel = label) }
        appendLog("Pasta externa / microSD selecionada: $label")
    }

    fun clearHistory() {
        _uiState.update { it.copy(items = emptyList(), totalBytes = 0L, latestTetherItem = null) }
    }

    fun clearLogs() {
        _uiState.update { it.copy(logs = emptyList()) }
    }

    fun shareableLocalRawFiles(): List<File> {
        return _uiState.value.items
            .filter { it.format == MediaFormat.RAW }
            .mapNotNull { it.localFilePath?.let(::File) }
            .filter { it.exists() }
    }

    fun setCurationFlag(itemId: String, flag: CurationFlag) {
        val current = _uiState.value.items.firstOrNull { it.id == itemId } ?: return
        val nextFlag = if (current.curationFlag == flag) CurationFlag.NONE else flag

        val immediateUpdate = current.copy(curationFlag = nextFlag)
        _uiState.update { st ->
            st.copy(
                items = st.items.map { if (it.id == itemId) immediateUpdate else it },
                latestTetherItem = if (st.latestTetherItem?.id == itemId) immediateUpdate else st.latestTetherItem
            )
        }

        // When Curation approval mode is active, tapping ★ immediately sends the photo to configured cloud(s)
        if (nextFlag == CurationFlag.FAVORITE && current.pendingApprovalForCloud) {
            scope.launch {
                val file = current.localFilePath?.let(::File)?.takeIf { it.exists() } ?: return@launch
                val s = settings.current
                var qDrive = current.queuedForGoogleDrive
                var qLr = current.queuedForLightroom
                val newLabels = mutableListOf<String>()

                val wantLr = (current.format == MediaFormat.RAW && s.rawDestination == cloud.tsbp.canondrop.data.RawDestination.ADOBE_LIGHTROOM) ||
                    (current.format != MediaFormat.RAW && s.lightroomSyncAllFormats)
                val wantDrive = (current.format == MediaFormat.RAW && s.rawDestination == cloud.tsbp.canondrop.data.RawDestination.GOOGLE_DRIVE) ||
                    (current.format != MediaFormat.RAW && s.googleDriveSyncAllFormats)

                if (wantLr && !qLr) {
                    val enq = lightroomSync.enqueueFile(
                        sourceFile = file,
                        originalFilename = current.filename,
                        byteCount = file.length(),
                        latitude = current.latitude,
                        longitude = current.longitude,
                        altitude = current.altitude
                    )
                    if (enq != null) {
                        qLr = true
                        newLabels.add("Adobe Lightroom")
                    }
                }
                if (wantDrive && !qDrive) {
                    val enq = driveSync.enqueueFile(file, current.filename, file.length())
                    if (enq != null) {
                        qDrive = true
                        newLabels.add("Google Drive")
                    }
                }
                if (qLr || qDrive) {
                    val finalLabel = newLabels.joinToString(" + ").ifEmpty { current.destinationLabel }
                    _uiState.update { st ->
                        st.copy(
                            items = st.items.map { item ->
                                if (item.id == itemId) item.copy(
                                    queuedForLightroom = qLr,
                                    queuedForGoogleDrive = qDrive,
                                    pendingApprovalForCloud = false,
                                    destinationLabel = finalLabel
                                ) else item
                            },
                            latestTetherItem = st.latestTetherItem?.let { latest ->
                                if (latest.id == itemId) latest.copy(
                                    queuedForLightroom = qLr,
                                    queuedForGoogleDrive = qDrive,
                                    pendingApprovalForCloud = false,
                                    destinationLabel = finalLabel
                                ) else latest
                            }
                        )
                    }
                    appendLog("★ Aprovada ${current.filename} → enviada para $finalLabel")
                }
            }
        }
    }

    private suspend fun handleCompletedFile(completed: FtpCompletedFile) {
        _uiState.update { it.copy(activeTransfer = null) }

        val currentSettings = settings.current
        if (!currentSettings.shouldAccept(completed.filename)) {
            completed.tempFile.delete()
            appendLog("Ignorado pelo filtro de formato: ${completed.filename}")
            return
        }

        val location = if (currentSettings.geotagPhotos) locationTracker.latestLocation() else null
        val item = mediaImporter.importFile(
            completed = completed,
            settings = currentSettings,
            location = location,
            onLog = ::appendLog,
            enqueueToDrive = { file, name, bytes ->
                driveSync.enqueueFile(file, name, bytes)
            },
            enqueueToLightroom = { file, name, bytes, loc ->
                lightroomSync.enqueueFile(
                    sourceFile = file,
                    originalFilename = name,
                    byteCount = bytes,
                    latitude = loc?.latitude,
                    longitude = loc?.longitude,
                    altitude = loc?.takeIf { it.hasAltitude() }?.altitude
                )
            }
        )

        _uiState.update { st ->
            st.copy(
                items = listOf(item) + st.items,
                totalBytes = st.totalBytes + item.byteCount,
                latestTetherItem = item
            )
        }

        if (item.errorMessage != null) {
            appendLog("Aviso (${item.filename}): ${item.errorMessage}")
        } else {
            appendLog("Salvo ${item.filename} → ${item.destinationLabel}")
        }
    }

    private fun markItemUploaded(filename: String) {
        _uiState.update { st ->
            var marked = false
            val updated = st.items.map { item ->
                if (!marked && item.filename == filename && item.queuedForGoogleDrive && !item.uploadedToGoogleDrive) {
                    marked = true
                    item.copy(uploadedToGoogleDrive = true)
                } else item
            }
            st.copy(items = updated)
        }
    }

    private fun markItemLightroomUploaded(filename: String) {
        _uiState.update { st ->
            var marked = false
            val updated = st.items.map { item ->
                if (!marked && item.filename == filename && item.queuedForLightroom && !item.uploadedToLightroom) {
                    marked = true
                    item.copy(uploadedToLightroom = true)
                } else item
            }
            st.copy(items = updated)
        }
    }

    fun appendLog(message: String) {
        val time = SimpleDateFormat("HH:mm:ss", Locale.getDefault()).format(Date())
        _uiState.update { st ->
            st.copy(logs = (listOf(LogEntry(time, message)) + st.logs).take(300))
        }
    }
}
