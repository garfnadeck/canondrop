package cloud.tsbp.canondrop.ui

import android.graphics.BitmapFactory
import android.widget.Toast
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.CloudDone
import androidx.compose.material.icons.filled.CloudOff
import androidx.compose.material.icons.filled.CloudUpload
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.LocationOn
import androidx.compose.material.icons.filled.PowerSettingsNew
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.StarOutline
import androidx.compose.material.icons.filled.ZoomIn
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import cloud.tsbp.canondrop.core.CurationFlag
import cloud.tsbp.canondrop.core.FtpServer
import cloud.tsbp.canondrop.core.LightroomSyncState
import cloud.tsbp.canondrop.core.MediaFormat
import cloud.tsbp.canondrop.core.TransferRepository
import cloud.tsbp.canondrop.core.TransferredItem
import cloud.tsbp.canondrop.data.RawDestination
import cloud.tsbp.canondrop.ui.theme.CanonRed
import cloud.tsbp.canondrop.ui.theme.StatusCyan
import cloud.tsbp.canondrop.ui.theme.StatusGreen
import cloud.tsbp.canondrop.ui.theme.StatusOrange
import cloud.tsbp.canondrop.ui.theme.StudioBorder
import cloud.tsbp.canondrop.ui.theme.StudioCard
import cloud.tsbp.canondrop.ui.theme.StudioCardElevated

@Composable
fun DashboardScreen(
    repository: TransferRepository,
    onNavigate: (AppTab) -> Unit
) {
    val uiState by repository.uiState.collectAsStateWithLifecycle()
    val driveState by repository.driveSync.state.collectAsStateWithLifecycle()
    val lrState by repository.lightroomSync.state.collectAsStateWithLifecycle()
    val locState by repository.locationTracker.state.collectAsStateWithLifecycle()
    val config = LocalConfiguration.current
    val isTwoPane = config.screenWidthDp >= 900
    var zoomItemId by remember { mutableStateOf<String?>(null) }
    var showLrAlbumPicker by remember { mutableStateOf(false) }

    val zoomItem = remember(zoomItemId, uiState.items) {
        zoomItemId?.let { id -> uiState.items.firstOrNull { it.id == id } }
    }

    if (zoomItem != null) {
        TetherPhotoViewerDialog(
            item = zoomItem,
            onDismiss = { zoomItemId = null },
            onSetFlag = { flag -> repository.setCurationFlag(zoomItem.id, flag) }
        )
    }

    if (showLrAlbumPicker) {
        LightroomAlbumPickerDialog(
            repository = repository,
            onDismiss = { showLrAlbumPicker = false }
        )
    }

    if (isTwoPane) {
        // Tab S9 Ultra Studio Split Layout: Controls Left (44%) | Instant Tether Monitor Right (56%)
        Row(
            modifier = Modifier
                .fillMaxSize()
                .padding(20.dp),
            horizontalArrangement = Arrangement.spacedBy(20.dp)
        ) {
            Column(
                modifier = Modifier
                    .weight(0.44f)
                    .fillMaxHeight()
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(14.dp)
            ) {
                DashboardHeader(onRefresh = { repository.networkMonitor.refresh() })
                QuickStatusStrip(
                    uiState = uiState,
                    locState = locState,
                    driveState = driveState,
                    lrState = lrState,
                    onPickLightroomAlbum = {
                        showLrAlbumPicker = true
                    },
                    onOpenSettings = { onNavigate(AppTab.SETTINGS) }
                )
                ServerStatusCard(repository, uiState)
                if (uiState.activeTransfer != null) {
                    ActiveTransferCard(uiState.activeTransfer!!.filename, uiState.activeTransfer!!.bytesReceived, uiState.activeTransfer!!.bytesPerSecond)
                }
                if (driveState.isUploading || driveState.pendingCount > 0) {
                    DriveSyncCard(repository, uiState, driveState, onOpenSettings = { onNavigate(AppTab.SETTINGS) })
                }
                if (lrState.isUploading || lrState.pendingCount > 0) {
                    LightroomSyncBannerCard(repository, lrState)
                }
                StatsStrip(uiState)
            }

            Column(
                modifier = Modifier
                    .weight(0.56f)
                    .fillMaxHeight(),
                verticalArrangement = Arrangement.spacedBy(14.dp)
            ) {
                TetherPreviewCard(
                    item = uiState.latestTetherItem,
                    modifier = Modifier.weight(0.62f),
                    onInspect = { zoomItemId = it.id },
                    onSetFlag = { item, flag -> repository.setCurationFlag(item.id, flag) }
                )
                RecentListCard(
                    items = uiState.items.take(6),
                    modifier = Modifier.weight(0.38f),
                    onSelect = { zoomItemId = it.id }
                )
            }
        }
    } else {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            DashboardHeader(onRefresh = { repository.networkMonitor.refresh() })
            QuickStatusStrip(
                uiState = uiState,
                locState = locState,
                driveState = driveState,
                lrState = lrState,
                onPickLightroomAlbum = {
                    showLrAlbumPicker = true
                },
                onOpenSettings = { onNavigate(AppTab.SETTINGS) }
            )
            ServerStatusCard(repository, uiState)
            if (uiState.activeTransfer != null) {
                ActiveTransferCard(uiState.activeTransfer!!.filename, uiState.activeTransfer!!.bytesReceived, uiState.activeTransfer!!.bytesPerSecond)
            }
            if (driveState.isUploading || driveState.pendingCount > 0) {
                DriveSyncCard(repository, uiState, driveState, onOpenSettings = { onNavigate(AppTab.SETTINGS) })
            }
            if (lrState.isUploading || lrState.pendingCount > 0) {
                LightroomSyncBannerCard(repository, lrState)
            }
            StatsStrip(uiState)
            if (uiState.latestTetherItem != null) {
                TetherPreviewCard(
                    item = uiState.latestTetherItem,
                    modifier = Modifier.fillMaxWidth().height(320.dp),
                    onInspect = { zoomItemId = it.id },
                    onSetFlag = { item, flag -> repository.setCurationFlag(item.id, flag) }
                )
            }
            if (uiState.items.isNotEmpty()) {
                RecentListCard(
                    items = uiState.items.take(6),
                    modifier = Modifier.fillMaxWidth().height(280.dp),
                    onSelect = { zoomItemId = it.id }
                )
            }
        }
    }
}

@Composable
private fun QuickStatusStrip(
    uiState: cloud.tsbp.canondrop.core.AppUiState,
    locState: cloud.tsbp.canondrop.core.LocationTrackerState,
    driveState: cloud.tsbp.canondrop.core.DriveSyncState,
    lrState: LightroomSyncState,
    onPickLightroomAlbum: () -> Unit,
    onOpenSettings: () -> Unit
) {
    val context = LocalContext.current
    val s = uiState.settings
    val gpsReady = s.geotagPhotos && locState.hasPermission && locState.latitude != null && locState.longitude != null
    val gpsColor = when {
        !s.geotagPhotos -> Color.Gray
        gpsReady -> StatusGreen
        else -> StatusOrange
    }
    val gpsLabel = when {
        !s.geotagPhotos -> "GPS off"
        gpsReady -> "GPS ✓"
        !locState.hasPermission -> "GPS sem permissão"
        else -> "GPS buscando..."
    }

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .horizontalScroll(rememberScrollState()),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Surface(
            shape = RoundedCornerShape(50),
            color = gpsColor.copy(alpha = 0.16f),
            border = BorderStroke(1.dp, gpsColor.copy(alpha = 0.45f)),
            modifier = Modifier
                .clip(RoundedCornerShape(50))
                .clickable {
                    if (gpsReady) {
                        Toast.makeText(
                            context,
                            "GPS travado: ${"%.5f".format(locState.latitude)}, ${"%.5f".format(locState.longitude)}",
                            Toast.LENGTH_SHORT
                        ).show()
                    } else {
                        onOpenSettings()
                    }
                }
        ) {
            Row(
                modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp)
            ) {
                Icon(Icons.Default.LocationOn, contentDescription = null, tint = gpsColor, modifier = Modifier.size(14.dp))
                Text(gpsLabel, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = gpsColor)
            }
        }

        if (lrState.isSignedIn) {
            val albumLabel = s.lightroomAlbumName.ifBlank { "Todas as Fotos" }
            Surface(
                shape = RoundedCornerShape(50),
                color = StatusCyan.copy(alpha = 0.16f),
                border = BorderStroke(1.dp, StatusCyan.copy(alpha = 0.45f)),
                modifier = Modifier
                    .clip(RoundedCornerShape(50))
                    .clickable(onClick = onPickLightroomAlbum)
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp)
                ) {
                    Icon(Icons.Default.Folder, contentDescription = null, tint = StatusCyan, modifier = Modifier.size(14.dp))
                    Text(
                        "LR: $albumLabel",
                        fontSize = 11.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = StatusCyan,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }
        } else if (driveState.isSignedIn) {
            val folderLabel = s.googleDriveFolderName.ifBlank { "CanonDrop" }
            Surface(
                shape = RoundedCornerShape(50),
                color = StatusGreen.copy(alpha = 0.16f),
                border = BorderStroke(1.dp, StatusGreen.copy(alpha = 0.45f)),
                modifier = Modifier
                    .clip(RoundedCornerShape(50))
                    .clickable(onClick = onOpenSettings)
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp)
                ) {
                    Icon(Icons.Default.CloudUpload, contentDescription = null, tint = StatusGreen, modifier = Modifier.size(14.dp))
                    Text("Drive: $folderLabel", fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = StatusGreen)
                }
            }
        }

        if (s.curationApprovalBeforeCloud) {
            Surface(
                shape = RoundedCornerShape(50),
                color = Color(0xFFFFC107).copy(alpha = 0.16f),
                border = BorderStroke(1.dp, Color(0xFFFFC107).copy(alpha = 0.45f)),
                modifier = Modifier
                    .clip(RoundedCornerShape(50))
                    .clickable(onClick = onOpenSettings)
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp)
                ) {
                    Icon(Icons.Default.Star, contentDescription = null, tint = Color(0xFFFFC107), modifier = Modifier.size(13.dp))
                    Text("Curadoria ★", fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = Color(0xFFFFC107))
                }
            }
        }
    }
}

@Composable
private fun DashboardHeader(onRefresh: () -> Unit) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Text("CanonDrop", fontSize = 26.sp, fontWeight = FontWeight.Bold, color = MaterialTheme.colorScheme.onBackground)
            Text("Canon EOS • Studio Receiver", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        IconButton(onClick = onRefresh) {
            Icon(Icons.Default.Refresh, contentDescription = "Atualizar Rede", tint = MaterialTheme.colorScheme.onBackground)
        }
    }
}

@Composable
private fun ServerStatusCard(repository: TransferRepository, uiState: cloud.tsbp.canondrop.core.AppUiState) {
    val ccapiState by repository.ccapi.state.collectAsStateWithLifecycle()
    val ftpConnected = uiState.connectedClients > 0
    val ccapiConnected = ccapiState.isConnected
    val connected = ftpConnected || ccapiConnected
    val statusColor = when {
        connected -> StatusGreen
        !uiState.isServerRunning -> Color.Gray
        else -> CanonRed
    }
    val title = when {
        ccapiConnected -> "${ccapiState.cameraName} (CCAPI)"
        ftpConnected -> "Câmera Canon Conectada (FTP)"
        !uiState.isServerRunning -> "Receptor Desligado"
        else -> "Aguardando Câmera Canon"
    }
    val subtitle = when {
        ccapiConnected -> "${ccapiState.cameraName} • Auto-Download ${if (uiState.settings.ccapiAutoDownload) "ativo (Galeria + Drive)" else "desativado"}."
        ftpConnected -> "Sessão FTP ativa (${uiState.connectedClientIps.joinToString()}) • 2º plano nativo ativo."
        !uiState.isServerRunning -> "Toque no botão ao lado para ligar FTP ou conecte na aba Live View (CCAPI)."
        else -> "Serviço em 2º plano ativo na porta ${uiState.settings.ftpPort}. Conecte por FTP ou pela aba Live View."
    }

    Card(
        colors = CardDefaults.cardColors(containerColor = StudioCard),
        shape = RoundedCornerShape(18.dp),
        border = BorderStroke(1.dp, statusColor.copy(alpha = if (connected) 0.65f else 0.25f))
    ) {
        Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Box(
                            modifier = Modifier
                                .size(11.dp)
                                .clip(CircleShape)
                                .background(statusColor)
                        )
                        Text(title, fontWeight = FontWeight.Bold, fontSize = 17.sp, color = MaterialTheme.colorScheme.onSurface)
                    }
                    Text(subtitle, fontSize = 12.sp, color = Color(0xFFA0A0AB))
                }
                IconButton(
                    onClick = { repository.toggleServer() },
                    modifier = Modifier
                        .size(52.dp)
                        .clip(CircleShape)
                        .background(if (uiState.isServerRunning) CanonRed.copy(alpha = 0.2f) else Color.White.copy(alpha = 0.08f))
                ) {
                    Icon(
                        Icons.Default.PowerSettingsNew,
                        contentDescription = "Ligar/Desligar",
                        tint = if (uiState.isServerRunning) CanonRed else Color.LightGray,
                        modifier = Modifier.size(30.dp)
                    )
                }
            }

            if (uiState.serverError != null) {
                Text(
                    text = uiState.serverError,
                    color = StatusOrange,
                    fontSize = 12.sp
                )
            }

            if (!ccapiConnected) {
                if (ccapiState.isReconnecting) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(12.dp))
                            .background(StatusOrange.copy(alpha = 0.14f))
                            .padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Text(
                            "Câmera em standby — reconectando automaticamente...",
                            fontSize = 12.sp,
                            color = StatusOrange,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier.weight(1f)
                        )
                        OutlinedButton(onClick = { repository.ccapi.disconnect() }) {
                            Text("Parar", fontSize = 12.sp)
                        }
                    }
                } else {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                        Button(
                            onClick = {
                                repository.networkMonitor.refresh()
                                if (uiState.settings.ccapiCameraIp.isBlank()) {
                                    repository.ccapi.autoDiscoverAndConnect(
                                        knownPeerIps = uiState.connectedClientIps,
                                        wifiIp = uiState.network.wifiIp,
                                        autoStartLiveView = false
                                    )
                                } else {
                                    repository.ccapi.connect(
                                        autoStartLiveView = false,
                                        knownPeerIps = uiState.connectedClientIps,
                                        wifiIp = uiState.network.wifiIp
                                    )
                                }
                            },
                            enabled = !ccapiState.isConnecting && !ccapiState.isScanning,
                            modifier = Modifier.weight(1f)
                        ) {
                            Text(
                                if (ccapiState.isConnecting || ccapiState.isScanning) "Conectando na câmera Canon..."
                                else "Conectar Auto-Sync (Sem Live View)"
                            )
                        }
                        if (uiState.settings.ccapiCameraIp.isNotBlank()) {
                            OutlinedButton(
                                onClick = {
                                    repository.networkMonitor.refresh()
                                    repository.ccapi.autoDiscoverAndConnect(
                                        knownPeerIps = uiState.connectedClientIps,
                                        wifiIp = uiState.network.wifiIp,
                                        autoStartLiveView = false
                                    )
                                },
                                enabled = !ccapiState.isConnecting && !ccapiState.isScanning
                            ) {
                                Text("Buscar IP")
                            }
                        }
                    }
                    if (ccapiState.connectionError != null) {
                        Text(
                            text = ccapiState.connectionError!!,
                            color = StatusOrange,
                            fontSize = 12.sp,
                            lineHeight = 16.sp
                        )
                    }
                }
            } else {
                OutlinedButton(
                    onClick = { repository.ccapi.disconnect() },
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text("Desconectar CCAPI")
                }
            }
        }
    }
}

@Composable
private fun ActiveTransferCard(filename: String, bytes: Long, bps: Double) {
    Card(
        colors = CardDefaults.cardColors(containerColor = CanonRed.copy(alpha = 0.16f)),
        shape = RoundedCornerShape(16.dp),
        border = BorderStroke(1.dp, CanonRed.copy(alpha = 0.5f))
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Recebendo $filename", fontWeight = FontWeight.SemiBold, fontSize = 14.sp, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text("${"%.1f".format(bps / 1_048_576.0)} MB/s", color = CanonRed, fontWeight = FontWeight.Bold, fontSize = 13.sp)
            }
            LinearProgressIndicator(modifier = Modifier.fillMaxWidth(), color = CanonRed)
            Text(FtpServer.formatBytes(bytes), fontSize = 11.sp, color = Color(0xFFB5B5C0))
        }
    }
}

@Composable
private fun DriveSyncCard(
    repository: TransferRepository,
    uiState: cloud.tsbp.canondrop.core.AppUiState,
    driveState: cloud.tsbp.canondrop.core.DriveSyncState,
    onOpenSettings: () -> Unit
) {
    Card(
        colors = CardDefaults.cardColors(containerColor = StudioCard),
        shape = RoundedCornerShape(18.dp),
        border = BorderStroke(1.dp, (if (driveState.isSignedIn) StatusGreen else StatusOrange).copy(alpha = 0.35f))
    ) {
        Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(
                    if (driveState.isSignedIn) Icons.Default.CloudUpload else Icons.Default.CloudOff,
                    contentDescription = null,
                    tint = if (driveState.isSignedIn) StatusGreen else StatusOrange,
                    modifier = Modifier.size(20.dp)
                )
                Spacer(Modifier.width(8.dp))
                Text(
                    if (driveState.isSignedIn) "Google Drive Sync" else "Google Drive (Conectar)",
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 14.sp,
                    modifier = Modifier.weight(1f)
                )
                Surface(
                    shape = RoundedCornerShape(50),
                    color = Color.White.copy(alpha = 0.08f)
                ) {
                    Text(
                        uiState.settings.driveNetworkPolicy.shortLabel,
                        fontSize = 10.sp,
                        color = Color(0xFFCCCCD4),
                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp)
                    )
                }
            }

            when {
                driveState.isUploading && driveState.activeFilename != null -> {
                    Row {
                        Text("Subindo ${driveState.activeFilename}", fontSize = 12.sp, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text("${(driveState.activeProgress * 100).toInt()}%", fontSize = 12.sp, fontWeight = FontWeight.Bold)
                    }
                    LinearProgressIndicator(
                        progress = { driveState.activeProgress },
                        modifier = Modifier.fillMaxWidth(),
                        color = StatusGreen
                    )
                }
                !driveState.isSignedIn -> {
                    Text(
                        if (driveState.pendingCount > 0) "${driveState.pendingCount} cRAW(s) na fila. Conecte nos Ajustes para subir."
                        else "Configure sua conta Google nos Ajustes para upload automático dos cRAWs.",
                        fontSize = 12.sp,
                        color = Color(0xFFA0A0AB)
                    )
                    OutlinedButton(onClick = onOpenSettings) {
                        Text("Configurar Google Drive")
                    }
                }
                driveState.pendingCount > 0 -> {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            if (driveState.waitingReason != null) "${driveState.waitingReason} • ${driveState.pendingCount} na fila"
                            else "${driveState.pendingCount} arquivo(s) aguardando envio",
                            fontSize = 12.sp,
                            color = if (driveState.waitingReason != null) StatusOrange else Color(0xFFA0A0AB),
                            modifier = Modifier.weight(1f)
                        )
                        OutlinedButton(onClick = { repository.driveSync.retryFailedAndProcess(forceNetwork = driveState.waitingReason != null) }) {
                            Text(if (driveState.waitingReason != null) "Forçar" else "Enviar")
                        }
                    }
                }
                else -> {
                    Text(
                        "Pasta: Meu Drive / ${uiState.settings.googleDriveFolderName} (${driveState.uploadedCountSession} enviados ✓)",
                        fontSize = 12.sp,
                        color = Color(0xFFA0A0AB)
                    )
                    driveState.completedRecords.take(3).forEach { rec ->
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            Icon(Icons.Default.CloudDone, contentDescription = null, tint = StatusGreen, modifier = Modifier.size(14.dp))
                            Text(rec.filename, fontSize = 11.sp, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(FtpServer.formatBytes(rec.byteCount), fontSize = 10.sp, color = Color(0xFF9A9AA6))
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun NetworkEndpointsCard(uiState: cloud.tsbp.canondrop.core.AppUiState) {
    val clipboard = LocalClipboardManager.current
    val context = LocalContext.current

    Card(
        colors = CardDefaults.cardColors(containerColor = StudioCard),
        shape = RoundedCornerShape(18.dp),
        border = BorderStroke(1.dp, StudioBorder)
    ) {
        Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Endereços FTP para a Câmera Canon", fontWeight = FontWeight.SemiBold, fontSize = 14.sp, modifier = Modifier.weight(1f))
                Surface(shape = RoundedCornerShape(50), color = Color.White.copy(alpha = 0.08f)) {
                    Text("Porta ${uiState.settings.ftpPort}", fontSize = 11.sp, modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp))
                }
            }

            if (uiState.network.endpoints.isEmpty()) {
                Text("Conecte o Tab S9 Ultra ao Wi-Fi ou ative o Roteador Wi-Fi (Hotspot).", fontSize = 12.sp, color = StatusOrange)
            } else {
                uiState.network.endpoints.forEach { ep ->
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(12.dp))
                            .background(Color.White.copy(alpha = 0.04f))
                            .padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(ep.label, fontSize = 11.sp, color = StatusGreen)
                            Text(ep.ipAddress, fontSize = 18.sp, fontFamily = FontFamily.Monospace, fontWeight = FontWeight.Bold)
                        }
                        IconButton(onClick = {
                            clipboard.setText(AnnotatedString(ep.ipAddress))
                            Toast.makeText(context, "Copiado: ${ep.ipAddress}", Toast.LENGTH_SHORT).show()
                        }) {
                            Icon(Icons.Default.ContentCopy, contentDescription = "Copiar IP")
                        }
                    }
                }
            }

            Text(
                if (uiState.settings.allowAnonymous) "Login na câmera: Anônimo"
                else "Login na câmera: ${uiState.settings.ftpUsername} / senha dos Ajustes",
                fontSize = 11.sp,
                color = Color(0xFF8E8E98)
            )
        }
    }
}

@Composable
private fun StatsStrip(uiState: cloud.tsbp.canondrop.core.AppUiState) {
    Row(horizontalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.fillMaxWidth()) {
        StatBox("Recebidas", "${uiState.items.size}", Modifier.weight(1f))
        StatBox("Volume", FtpServer.formatBytes(uiState.totalBytes), Modifier.weight(1f))
        StatBox("cRAW", uiState.settings.rawDestination.title.substringBefore(" "), Modifier.weight(1f))
    }
}

@Composable
private fun StatBox(label: String, value: String, modifier: Modifier) {
    Card(
        modifier = modifier,
        colors = CardDefaults.cardColors(containerColor = StudioCard),
        shape = RoundedCornerShape(14.dp)
    ) {
        Column(modifier = Modifier.padding(12.dp)) {
            Text(value, fontWeight = FontWeight.Bold, fontSize = 16.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(label, fontSize = 11.sp, color = Color(0xFF8E8E98))
        }
    }
}

@Composable
private fun TetherPreviewCard(
    item: TransferredItem?,
    modifier: Modifier,
    onInspect: (TransferredItem) -> Unit,
    onSetFlag: (TransferredItem, CurationFlag) -> Unit
) {
    Card(
        modifier = modifier.fillMaxWidth(),
        colors = CardDefaults.cardColors(containerColor = StudioCard),
        shape = RoundedCornerShape(18.dp),
        border = BorderStroke(1.dp, StudioBorder)
    ) {
        if (item == null) {
            Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("Tether Instantâneo", fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
                    Text("Cada foto tirada na sua câmera Canon aparecerá grande aqui na hora.", fontSize = 13.sp, color = Color(0xFF8E8E98))
                }
            }
        } else {
            val bitmap = remember(item.previewImagePath) {
                item.previewImagePath?.let { BitmapFactory.decodeFile(it) }
            }
            val isFav = item.curationFlag == CurationFlag.FAVORITE
            val isRej = item.curationFlag == CurationFlag.REJECTED
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(Color.Black)
                    .clickable { onInspect(item) }
            ) {
                if (bitmap != null) {
                    Image(
                        bitmap = bitmap.asImageBitmap(),
                        contentDescription = item.filename,
                        contentScale = ContentScale.Fit,
                        modifier = Modifier.fillMaxSize()
                    )
                }
                Row(
                    modifier = Modifier
                        .align(Alignment.BottomStart)
                        .fillMaxWidth()
                        .background(Color.Black.copy(alpha = 0.72f))
                        .padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    FormatChip(item.format)
                    Spacer(Modifier.width(8.dp))
                    Column(modifier = Modifier.weight(1f)) {
                        Text(item.filename, fontWeight = FontWeight.SemiBold, fontSize = 14.sp, maxLines = 1, color = Color.White)
                        Text("${item.formattedSize} • ${"%.1f".format(item.speedMBps)} MB/s • ${item.destinationLabel}", fontSize = 11.sp, color = Color(0xFFCCCCD4))
                    }
                    IconButton(onClick = { onSetFlag(item, CurationFlag.FAVORITE) }) {
                        Icon(
                            if (isFav) Icons.Default.Star else Icons.Default.StarOutline,
                            contentDescription = "Favoritar",
                            tint = if (isFav) Color(0xFFFFC107) else Color.White
                        )
                    }
                    IconButton(onClick = { onSetFlag(item, CurationFlag.REJECTED) }) {
                        Icon(
                            Icons.Default.Close,
                            contentDescription = "Rejeitar",
                            tint = if (isRej) CanonRed else Color(0xFFB0B0BA)
                        )
                    }
                    Icon(Icons.Default.ZoomIn, contentDescription = "Ampliar", tint = Color.White)
                }
            }
        }
    }
}

@Composable
private fun RecentListCard(
    items: List<TransferredItem>,
    modifier: Modifier,
    onSelect: (TransferredItem) -> Unit
) {
    Card(
        modifier = modifier.fillMaxWidth(),
        colors = CardDefaults.cardColors(containerColor = StudioCard),
        shape = RoundedCornerShape(18.dp),
        border = BorderStroke(1.dp, StudioBorder)
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(14.dp)
                .verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Text("Últimas Recebidas", fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
            if (items.isEmpty()) {
                Text("Nenhuma foto recebida ainda nesta sessão.", fontSize = 12.sp, color = Color(0xFF8E8E98))
            } else {
                items.forEach { item ->
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(10.dp))
                            .background(StudioCardElevated)
                            .clickable { onSelect(item) }
                            .padding(8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        val thumb = remember(item.previewImagePath) {
                            item.previewImagePath?.let { BitmapFactory.decodeFile(it) }
                        }
                        if (thumb != null) {
                            Image(
                                bitmap = thumb.asImageBitmap(),
                                contentDescription = null,
                                contentScale = ContentScale.Crop,
                                modifier = Modifier.size(44.dp).clip(RoundedCornerShape(8.dp))
                            )
                        }
                        Column(modifier = Modifier.weight(1f)) {
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                Text(item.filename, fontSize = 13.sp, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                FormatChip(item.format)
                            }
                            Text("${item.formattedSize} • ${item.destinationLabel}", fontSize = 11.sp, color = Color(0xFF9A9AA6))
                        }
                        when {
                            item.queuedForLightroom && item.uploadedToLightroom ->
                                Icon(Icons.Default.CloudDone, contentDescription = null, tint = StatusCyan, modifier = Modifier.size(20.dp))
                            item.queuedForLightroom ->
                                Icon(Icons.Default.AutoAwesome, contentDescription = null, tint = StatusOrange, modifier = Modifier.size(20.dp))
                            item.queuedForGoogleDrive && item.uploadedToGoogleDrive ->
                                Icon(Icons.Default.CloudDone, contentDescription = null, tint = StatusGreen, modifier = Modifier.size(20.dp))
                            item.queuedForGoogleDrive ->
                                Icon(Icons.Default.CloudUpload, contentDescription = null, tint = StatusCyan, modifier = Modifier.size(20.dp))
                            else ->
                                Icon(Icons.Default.CheckCircle, contentDescription = null, tint = StatusGreen, modifier = Modifier.size(20.dp))
                        }
                    }
                }
            }
        }
    }
}

@Composable
fun FormatChip(format: MediaFormat) {
    val color = when (format) {
        MediaFormat.JPEG -> Color(0xFF3A86FF)
        MediaFormat.HEIF -> Color(0xFF2EC4B6)
        MediaFormat.RAW -> StatusOrange
        MediaFormat.VIDEO -> Color(0xFF9B5DE5)
        MediaFormat.OTHER -> Color.Gray
    }
    Surface(shape = RoundedCornerShape(50), color = color.copy(alpha = 0.22f)) {
        Text(
            format.label,
            color = color,
            fontSize = 10.sp,
            fontWeight = FontWeight.Bold,
            modifier = Modifier.padding(horizontal = 7.dp, vertical = 2.dp)
        )
    }
}

@Composable
private fun LightroomSyncBannerCard(
    repository: TransferRepository,
    lrState: LightroomSyncState
) {
    Card(
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(containerColor = StudioCard),
        border = BorderStroke(1.dp, StatusCyan.copy(alpha = 0.35f))
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (lrState.isUploading && lrState.activeFilename != null) {
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                    Icon(Icons.Default.AutoAwesome, contentDescription = null, tint = StatusCyan, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(8.dp))
                    Text(
                        "Enviando ${lrState.activeFilename} ao Lightroom",
                        fontSize = 13.sp,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f)
                    )
                    Text(
                        "${(lrState.activeProgress * 100).toInt()}%",
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Bold,
                        color = StatusCyan
                    )
                }
                LinearProgressIndicator(
                    progress = { lrState.activeProgress },
                    modifier = Modifier.fillMaxWidth().height(6.dp).clip(RoundedCornerShape(4.dp)),
                    color = StatusCyan
                )
            } else if (lrState.pendingCount > 0) {
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                    Icon(Icons.Default.AutoAwesome, contentDescription = null, tint = StatusOrange, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(8.dp))
                    Text(
                        if (lrState.waitingForNetworkReason != null)
                            "${lrState.waitingForNetworkReason} • ${lrState.pendingCount} na fila LR"
                        else
                            "${lrState.pendingCount} arquivo(s) na fila do Lightroom",
                        fontSize = 13.sp,
                        fontWeight = FontWeight.SemiBold,
                        modifier = Modifier.weight(1f)
                    )
                    OutlinedButton(onClick = { repository.lightroomSync.retryFailedAndProcess(forceNetwork = true) }) {
                        Text("Enviar", fontSize = 12.sp)
                    }
                }
            }
        }
    }
}
