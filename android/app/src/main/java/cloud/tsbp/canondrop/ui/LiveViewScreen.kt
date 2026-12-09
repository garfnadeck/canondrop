package cloud.tsbp.canondrop.ui

import android.Manifest
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.BatteryStd
import androidx.compose.material.icons.filled.CenterFocusStrong
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.GridOn
import androidx.compose.material.icons.filled.LiveTv
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material.icons.filled.MicOff
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Radar
import androidx.compose.material.icons.filled.Stop
import androidx.compose.material.icons.filled.Tv
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import cloud.tsbp.canondrop.core.CcapiLiveViewSize
import cloud.tsbp.canondrop.core.CcapiState
import cloud.tsbp.canondrop.core.TransferRepository
import cloud.tsbp.canondrop.core.YouTubeLiveState
import cloud.tsbp.canondrop.ui.theme.CanonRed
import cloud.tsbp.canondrop.ui.theme.StatusGreen
import cloud.tsbp.canondrop.ui.theme.StatusOrange
import cloud.tsbp.canondrop.ui.theme.StudioBorder
import cloud.tsbp.canondrop.ui.theme.StudioCard
import cloud.tsbp.canondrop.ui.theme.StudioCardElevated
import kotlinx.coroutines.delay
import kotlin.math.min
import kotlin.math.roundToInt

private enum class ExposureControl(val label: String, val suffix: String) {
    TV("Tv", "tv"),
    AV("Av", "av"),
    ISO("ISO", "iso"),
    EV("EV", "exposure")
}

@Composable
fun LiveViewScreen(repository: TransferRepository) {
    val ccapiState by repository.ccapi.state.collectAsStateWithLifecycle()
    val uiState by repository.uiState.collectAsStateWithLifecycle()

    if (ccapiState.isConnected) {
        ConnectedLiveViewMonitor(repository, ccapiState)
    } else {
        DisconnectedCcapiSetup(repository, uiState, ccapiState)
    }
}

@Composable
private fun DisconnectedCcapiSetup(
    repository: TransferRepository,
    uiState: cloud.tsbp.canondrop.core.AppUiState,
    ccapiState: CcapiState
) {
    var ipText by remember(uiState.settings.ccapiCameraIp) { mutableStateOf(uiState.settings.ccapiCameraIp) }
    var portText by remember(uiState.settings.ccapiPort) { mutableStateOf(uiState.settings.ccapiPort.toString()) }
    var userText by remember(uiState.settings.ccapiUsername) { mutableStateOf(uiState.settings.ccapiUsername) }
    var passText by remember(uiState.settings.ccapiPassword) { mutableStateOf(uiState.settings.ccapiPassword) }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(20.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        Text("Live View (Canon CCAPI)", fontSize = 26.sp, fontWeight = FontWeight.Bold)

        Card(
            colors = CardDefaults.cardColors(containerColor = StudioCard),
            shape = RoundedCornerShape(18.dp),
            border = BorderStroke(1.dp, CanonRed.copy(alpha = 0.4f))
        ) {
            Column(modifier = Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text("Monitor em Tempo Real (Live View)", fontWeight = FontWeight.Bold, fontSize = 17.sp)
                Text(
                    "Conecta na API oficial (CCAPI) de câmeras Canon EOS para Live View fluido, Touch AF com dedo ou S Pen, disparo remoto, Live no YouTube e controles de Tv / Av / ISO / EV.",
                    fontSize = 13.sp,
                    color = Color(0xFFA0A0AB)
                )
                Button(
                    onClick = {
                        repository.settings.update {
                            it.copy(
                                ccapiCameraIp = ipText.trim(),
                                ccapiPort = portText.toIntOrNull() ?: 8080,
                                ccapiUsername = userText,
                                ccapiPassword = passText
                            )
                        }
                        repository.ccapi.autoDiscoverAndConnect(
                            knownPeerIps = uiState.connectedClientIps,
                            wifiIp = uiState.network.wifiIp
                        )
                    },
                    enabled = !ccapiState.isScanning && !ccapiState.isConnecting,
                    colors = ButtonDefaults.buttonColors(containerColor = CanonRed),
                    modifier = Modifier.fillMaxWidth().height(50.dp)
                ) {
                    if (ccapiState.isScanning) {
                        CircularProgressIndicator(modifier = Modifier.size(18.dp), color = Color.White, strokeWidth = 2.dp)
                        Spacer(Modifier.width(10.dp))
                        Text("Procurando câmera Canon na rede...")
                    } else {
                        Icon(Icons.Default.Radar, contentDescription = null)
                        Spacer(Modifier.width(8.dp))
                        Text("Auto-Detectar e Abrir Live View", fontWeight = FontWeight.Bold)
                    }
                }
            }
        }

        Card(
            colors = CardDefaults.cardColors(containerColor = StudioCard),
            shape = RoundedCornerShape(18.dp),
            border = BorderStroke(1.dp, StudioBorder)
        ) {
            Column(modifier = Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text("Conexão Manual", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)

                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    OutlinedTextField(
                        value = ipText,
                        onValueChange = { raw ->
                            val clean = raw.replace(",", ".")
                            if (clean.startsWith("http://", true) || clean.startsWith("https://", true)) {
                                runCatching { java.net.URL(clean) }.getOrNull()?.let { u ->
                                    val https = u.protocol.equals("https", true)
                                    val p = if (u.port > 0) u.port else if (https) 443 else 8080
                                    ipText = u.host
                                    portText = p.toString()
                                    repository.settings.update { it.copy(ccapiUseHttps = https, ccapiPort = p, ccapiCameraIp = u.host) }
                                } ?: run { ipText = clean }
                            } else {
                                ipText = clean
                            }
                        },
                        label = { Text("IP da Câmera (ex.: 192.168.15.2)") },
                        singleLine = true,
                        modifier = Modifier.weight(1f)
                    )
                    OutlinedTextField(
                        value = portText,
                        onValueChange = { portText = it },
                        label = { Text("Porta") },
                        singleLine = true,
                        modifier = Modifier.width(100.dp)
                    )
                }

                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Usar HTTPS (padrão EOS recentes = porta 443)", fontSize = 13.sp, modifier = Modifier.weight(1f))
                    Switch(
                        checked = uiState.settings.ccapiUseHttps,
                        onCheckedChange = { useHttps ->
                            val nextPort = if (useHttps && portText == "8080") 443 else if (!useHttps && portText == "443") 8080 else (portText.toIntOrNull() ?: 443)
                            portText = nextPort.toString()
                            repository.settings.update { it.copy(ccapiUseHttps = useHttps, ccapiPort = nextPort) }
                        }
                    )
                }

                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Auto-baixar fotos tiradas (Galeria + Google Drive)", fontSize = 13.sp, modifier = Modifier.weight(1f))
                    Switch(
                        checked = uiState.settings.ccapiAutoDownload,
                        onCheckedChange = { enabled ->
                            repository.settings.update { it.copy(ccapiAutoDownload = enabled) }
                        }
                    )
                }

                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    OutlinedTextField(
                        value = userText,
                        onValueChange = { userText = it },
                        label = { Text("Usuário CCAPI (opcional)") },
                        singleLine = true,
                        modifier = Modifier.weight(1f)
                    )
                    OutlinedTextField(
                        value = passText,
                        onValueChange = { passText = it },
                        label = { Text("Senha CCAPI (opcional)") },
                        singleLine = true,
                        modifier = Modifier.weight(1f)
                    )
                }

                if (ccapiState.connectionError != null) {
                    Text(ccapiState.connectionError, color = StatusOrange, fontSize = 12.sp)
                }

                OutlinedButton(
                    onClick = {
                        repository.settings.update {
                            it.copy(
                                ccapiCameraIp = ipText.trim(),
                                ccapiPort = portText.toIntOrNull() ?: 8080,
                                ccapiUsername = userText,
                                ccapiPassword = passText
                            )
                        }
                        repository.ccapi.connect(autoStartLiveView = true)
                    },
                    enabled = ipText.isNotBlank() && !ccapiState.isConnecting,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(if (ccapiState.isConnecting) "Conectando..." else "Conectar no IP acima")
                }
            }
        }

        Card(
            colors = CardDefaults.cardColors(containerColor = StudioCard),
            shape = RoundedCornerShape(18.dp),
            border = BorderStroke(1.dp, StudioBorder)
        ) {
            Column(modifier = Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("Como ativar na Câmera Canon", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                Text(
                    "1. Menu de Rede (aba roxa) → Configurações de conexão → Camera Control API.\n" +
                        "2. Conecte no mesmo Wi-Fi do tablet (ou no Roteador Wi-Fi/Hotspot).\n" +
                        "3. Confira a porta exibida na tela da câmera (HTTPS 443 nas EOS mais novas ou HTTP 8080 nas anteriores).\n" +
                        "4. Toque em \"Auto-Detectar e Abrir Live View\" acima.",
                    fontSize = 13.sp,
                    color = Color(0xFFA0A0AB),
                    lineHeight = 20.sp
                )
            }
        }
    }
}

@Composable
private fun ConnectedLiveViewMonitor(
    repository: TransferRepository,
    ccapiState: CcapiState
) {
    val config = LocalConfiguration.current
    val isWideMonitor = config.screenWidthDp >= 780
    val liveState by repository.youtubeLive.state.collectAsStateWithLifecycle()
    var showGrid by remember { mutableStateOf(true) }
    var selectedControl by remember { mutableStateOf<ExposureControl?>(null) }
    var shutterFlash by remember { mutableStateOf(false) }
    var showYouTubeDialog by remember { mutableStateOf(false) }

    LaunchedEffect(shutterFlash) {
        if (shutterFlash) {
            delay(150)
            shutterFlash = false
        }
    }

    if (showYouTubeDialog) {
        YouTubeLiveDialog(
            repository = repository,
            ccapiState = ccapiState,
            liveState = liveState,
            onDismiss = { showYouTubeDialog = false }
        )
    }

    if (isWideMonitor) {
        // Galaxy Tab S9 Ultra Studio Monitor Layout: 74% Canvas | 26% Pro Control Deck
        Row(modifier = Modifier.fillMaxSize().background(Color.Black)) {
            Box(modifier = Modifier.weight(0.74f).fillMaxHeight()) {
                LiveViewCanvas(
                    ccapiState = ccapiState,
                    liveState = liveState,
                    showGrid = showGrid,
                    shutterFlash = shutterFlash,
                    onTouchAf = { nx, ny -> repository.ccapi.touchAf(nx, ny) },
                    onToggleMute = { repository.youtubeLive.toggleMute() },
                    onStopLive = { repository.youtubeLive.stop() }
                )
            }

            Column(
                modifier = Modifier
                    .weight(0.26f)
                    .fillMaxHeight()
                    .background(StudioCard)
                    .padding(14.dp)
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                LiveViewHeaderHud(ccapiState, onDisconnect = { repository.ccapi.disconnect() })
                LiveViewControlDeck(
                    repository = repository,
                    ccapiState = ccapiState,
                    liveState = liveState,
                    showGrid = showGrid,
                    onToggleGrid = { showGrid = !showGrid },
                    onOpenYouTubeLive = { showYouTubeDialog = true },
                    selectedControl = selectedControl,
                    onSelectControl = { selectedControl = if (selectedControl == it) null else it },
                    onShutter = {
                        shutterFlash = true
                        repository.ccapi.capturePhoto()
                    }
                )
            }
        }
    } else {
        Column(modifier = Modifier.fillMaxSize().background(Color.Black)) {
            Box(modifier = Modifier.fillMaxWidth().background(StudioCard).padding(horizontal = 12.dp, vertical = 8.dp)) {
                LiveViewHeaderHud(ccapiState, onDisconnect = { repository.ccapi.disconnect() })
            }
            Box(modifier = Modifier.weight(1f).fillMaxWidth()) {
                LiveViewCanvas(
                    ccapiState = ccapiState,
                    liveState = liveState,
                    showGrid = showGrid,
                    shutterFlash = shutterFlash,
                    onTouchAf = { nx, ny -> repository.ccapi.touchAf(nx, ny) },
                    onToggleMute = { repository.youtubeLive.toggleMute() },
                    onStopLive = { repository.youtubeLive.stop() }
                )
            }
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(max = 280.dp)
                    .background(StudioCard)
                    .verticalScroll(rememberScrollState())
                    .padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                LiveViewControlDeck(
                    repository = repository,
                    ccapiState = ccapiState,
                    liveState = liveState,
                    showGrid = showGrid,
                    onToggleGrid = { showGrid = !showGrid },
                    onOpenYouTubeLive = { showYouTubeDialog = true },
                    selectedControl = selectedControl,
                    onSelectControl = { selectedControl = if (selectedControl == it) null else it },
                    onShutter = {
                        shutterFlash = true
                        repository.ccapi.capturePhoto()
                    }
                )
            }
        }
    }
}

@Composable
private fun LiveViewHeaderHud(ccapiState: CcapiState, onDisconnect: () -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
        Box(
            modifier = Modifier
                .size(9.dp)
                .clip(CircleShape)
                .background(if (ccapiState.isLiveViewActive) StatusGreen else StatusOrange)
        )
        Spacer(Modifier.width(6.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(ccapiState.cameraName, fontWeight = FontWeight.Bold, fontSize = 13.sp, maxLines = 1)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                if (ccapiState.shootingMode.isNotBlank()) {
                    Text(ccapiState.shootingMode, color = CanonRed, fontSize = 11.sp, fontWeight = FontWeight.Bold)
                }
                Text("${"%.0f".format(ccapiState.fps)} fps", fontSize = 11.sp, color = Color(0xFF9A9AA6))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Default.BatteryStd, contentDescription = null, modifier = Modifier.size(13.dp), tint = Color(0xFF9A9AA6))
                    Text(ccapiState.batteryLevel, fontSize = 11.sp, color = Color(0xFF9A9AA6))
                }
            }
        }
        IconButton(onClick = onDisconnect) {
            Icon(Icons.Default.Close, contentDescription = "Desconectar", tint = Color(0xFF9A9AA6))
        }
    }
}

@Composable
private fun LiveViewCanvas(
    ccapiState: CcapiState,
    liveState: YouTubeLiveState,
    showGrid: Boolean,
    shutterFlash: Boolean,
    onTouchAf: (Float, Float) -> Unit,
    onToggleMute: () -> Unit,
    onStopLive: () -> Unit
) {
    var boxSize by remember { mutableStateOf(IntSize.Zero) }
    var reticleOffset by remember { mutableStateOf<Offset?>(null) }

    LaunchedEffect(reticleOffset) {
        if (reticleOffset != null) {
            delay(1400)
            reticleOffset = null
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black)
            .onSizeChanged { boxSize = it }
            .pointerInput(ccapiState.frameWidth, ccapiState.frameHeight, boxSize) {
                detectTapGestures { tap ->
                    if (boxSize.width <= 0 || boxSize.height <= 0 || ccapiState.frameWidth <= 0 || ccapiState.frameHeight <= 0) return@detectTapGestures
                    val scale = min(
                        boxSize.width.toFloat() / ccapiState.frameWidth,
                        boxSize.height.toFloat() / ccapiState.frameHeight
                    )
                    val imgW = ccapiState.frameWidth * scale
                    val imgH = ccapiState.frameHeight * scale
                    val left = (boxSize.width - imgW) / 2f
                    val top = (boxSize.height - imgH) / 2f
                    if (tap.x in left..(left + imgW) && tap.y in top..(top + imgH)) {
                        val nx = (tap.x - left) / imgW
                        val ny = (tap.y - top) / imgH
                        reticleOffset = tap
                        onTouchAf(nx, ny)
                    }
                }
            },
        contentAlignment = Alignment.Center
    ) {
        val frame = ccapiState.currentFrame
        if (frame != null) {
            Image(
                bitmap = frame.asImageBitmap(),
                contentDescription = "Live View",
                contentScale = ContentScale.Fit,
                modifier = Modifier.fillMaxSize()
            )
            if (showGrid) {
                Canvas(modifier = Modifier.fillMaxSize()) {
                    val scale = min(size.width / frame.width, size.height / frame.height)
                    val imgW = frame.width * scale
                    val imgH = frame.height * scale
                    val left = (size.width - imgW) / 2f
                    val top = (size.height - imgH) / 2f
                    val gridColor = Color.White.copy(alpha = 0.24f)
                    drawLine(gridColor, Offset(left + imgW / 3f, top), Offset(left + imgW / 3f, top + imgH), 1.5f)
                    drawLine(gridColor, Offset(left + 2f * imgW / 3f, top), Offset(left + 2f * imgW / 3f, top + imgH), 1.5f)
                    drawLine(gridColor, Offset(left, top + imgH / 3f), Offset(left + imgW, top + imgH / 3f), 1.5f)
                    drawLine(gridColor, Offset(left, top + 2f * imgH / 3f), Offset(left + imgW, top + 2f * imgH / 3f), 1.5f)
                }
            }
        } else {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.padding(24.dp)) {
                CircularProgressIndicator(color = CanonRed)
                Text(
                    if (ccapiState.isLiveViewActive) "Iniciando imagem ao vivo..." else "Live View pausado",
                    fontSize = 14.sp,
                    color = Color.White
                )
                if (!ccapiState.liveViewStatus.isNullOrBlank()) {
                    Text(
                        ccapiState.liveViewStatus,
                        fontSize = 12.sp,
                        color = StatusOrange
                    )
                }
            }
        }

        if (reticleOffset != null) {
            val halfPx = with(LocalDensity.current) { 30.dp.toPx() }
            Box(
                modifier = Modifier
                    .align(Alignment.TopStart)
                    .offset {
                        IntOffset(
                            (reticleOffset!!.x - halfPx).roundToInt(),
                            (reticleOffset!!.y - halfPx).roundToInt()
                        )
                    }
                    .size(60.dp)
                    .border(2.dp, StatusGreen, RoundedCornerShape(8.dp))
            )
        }

        if (shutterFlash) {
            Box(modifier = Modifier.fillMaxSize().background(Color.White.copy(alpha = 0.55f)))
        }

        // Local On-Air HUD pill (never baked into the YouTube broadcast!)
        if (liveState.isLive || liveState.isConnecting) {
            Surface(
                modifier = Modifier
                    .align(Alignment.TopCenter)
                    .padding(top = 12.dp),
                shape = RoundedCornerShape(50),
                color = Color.Black.copy(alpha = 0.75f),
                border = BorderStroke(1.dp, CanonRed.copy(alpha = 0.8f))
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Box(modifier = Modifier.size(9.dp).clip(CircleShape).background(CanonRed))
                    Text(
                        if (liveState.isConnecting) "CONECTANDO..."
                        else "AO VIVO • ${liveState.formattedElapsed}",
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Bold,
                        color = Color.White,
                        fontFamily = FontFamily.Monospace
                    )
                    if (liveState.isLive && liveState.currentBitrateKbps > 0) {
                        Text(
                            "${liveState.currentBitrateKbps} kbps",
                            fontSize = 11.sp,
                            color = Color.White.copy(alpha = 0.85f),
                            fontFamily = FontFamily.Monospace
                        )
                    }
                    IconButton(onClick = onToggleMute, modifier = Modifier.size(28.dp)) {
                        Icon(
                            if (liveState.isMuted) Icons.Default.MicOff else Icons.Default.Mic,
                            contentDescription = "Mudo",
                            tint = if (liveState.isMuted) StatusOrange else Color.White,
                            modifier = Modifier.size(16.dp)
                        )
                    }
                    IconButton(onClick = onStopLive, modifier = Modifier.size(28.dp)) {
                        Icon(
                            Icons.Default.Stop,
                            contentDescription = "Parar Live",
                            tint = CanonRed,
                            modifier = Modifier.size(18.dp)
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun LiveViewControlDeck(
    repository: TransferRepository,
    ccapiState: CcapiState,
    liveState: YouTubeLiveState,
    showGrid: Boolean,
    onToggleGrid: () -> Unit,
    onOpenYouTubeLive: () -> Unit,
    selectedControl: ExposureControl?,
    onSelectControl: (ExposureControl) -> Unit,
    onShutter: () -> Unit
) {
    // YouTube Live Broadcast Button
    Button(
        onClick = onOpenYouTubeLive,
        colors = ButtonDefaults.buttonColors(
            containerColor = if (liveState.isLive) CanonRed else CanonRed.copy(alpha = 0.25f),
            contentColor = Color.White
        ),
        border = BorderStroke(1.dp, CanonRed.copy(alpha = 0.75f)),
        modifier = Modifier.fillMaxWidth()
    ) {
        Icon(Icons.Default.LiveTv, contentDescription = null, modifier = Modifier.size(18.dp))
        Spacer(Modifier.width(8.dp))
        Text(
            if (liveState.isLive) "AO VIVO • ${liveState.formattedElapsed}"
            else if (liveState.isConnecting) "Conectando YouTube..."
            else "Live para o YouTube",
            fontSize = 13.sp,
            fontWeight = FontWeight.Bold
        )
    }
    // Resolution & Display Toggles
    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.fillMaxWidth()) {
        CcapiLiveViewSize.entries.forEach { size ->
            FilterChip(
                selected = ccapiState.liveViewSize == size,
                onClick = { repository.ccapi.setLiveViewSize(size) },
                label = { Text(size.label, fontSize = 11.sp) },
                modifier = Modifier.weight(1f)
            )
        }
    }

    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
        FilterChip(
            selected = showGrid,
            onClick = onToggleGrid,
            leadingIcon = { Icon(Icons.Default.GridOn, null, modifier = Modifier.size(16.dp)) },
            label = { Text("Grade", fontSize = 11.sp) },
            modifier = Modifier.weight(1f)
        )
        FilterChip(
            selected = ccapiState.cameraDisplayOn,
            onClick = { repository.ccapi.toggleCameraDisplay() },
            leadingIcon = { Icon(Icons.Default.Tv, null, modifier = Modifier.size(16.dp)) },
            label = { Text(if (ccapiState.cameraDisplayOn) "LCD On" else "LCD Off", fontSize = 11.sp) },
            modifier = Modifier.weight(1f)
        )
    }

    // Exposure Readout Grid
    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.fillMaxWidth()) {
        ExposureTile("Tv", ccapiState.tv.value, selectedControl == ExposureControl.TV, ccapiState.tv.ability.isNotEmpty(), Modifier.weight(1f)) {
            onSelectControl(ExposureControl.TV)
        }
        ExposureTile("Av", ccapiState.av.value, selectedControl == ExposureControl.AV, ccapiState.av.ability.isNotEmpty(), Modifier.weight(1f)) {
            onSelectControl(ExposureControl.AV)
        }
    }
    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.fillMaxWidth()) {
        ExposureTile("ISO", ccapiState.iso.value, selectedControl == ExposureControl.ISO, ccapiState.iso.ability.isNotEmpty(), Modifier.weight(1f)) {
            onSelectControl(ExposureControl.ISO)
        }
        ExposureTile("EV", ccapiState.exposure.value, selectedControl == ExposureControl.EV, ccapiState.exposure.ability.isNotEmpty(), Modifier.weight(1f)) {
            onSelectControl(ExposureControl.EV)
        }
    }

    // Expandable Ability Strip
    if (selectedControl != null) {
        val prop = when (selectedControl) {
            ExposureControl.TV -> ccapiState.tv
            ExposureControl.AV -> ccapiState.av
            ExposureControl.ISO -> ccapiState.iso
            ExposureControl.EV -> ccapiState.exposure
        }
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            prop.ability.forEach { opt ->
                val active = opt == prop.value
                Surface(
                    shape = RoundedCornerShape(50),
                    color = if (active) CanonRed else StudioCardElevated,
                    modifier = Modifier.clickable { repository.ccapi.updateSetting(selectedControl.suffix, opt) }
                ) {
                    Text(
                        opt,
                        fontSize = 12.sp,
                        fontFamily = FontFamily.Monospace,
                        fontWeight = if (active) FontWeight.Bold else FontWeight.Normal,
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 7.dp)
                    )
                }
            }
        }
    }

    Spacer(Modifier.height(4.dp))

    // Shutter Row
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceEvenly
    ) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            modifier = Modifier.clickable { repository.ccapi.toggleShutterAf() }
        ) {
            Icon(
                Icons.Default.CenterFocusStrong,
                contentDescription = "AF",
                tint = if (ccapiState.shutterAfEnabled) StatusGreen else Color.Gray,
                modifier = Modifier.size(26.dp)
            )
            Text(if (ccapiState.shutterAfEnabled) "AF On" else "Sem AF", fontSize = 10.sp, color = Color(0xFFA0A0AB))
        }

        // Tactile Shutter Button
        Box(
            modifier = Modifier
                .size(72.dp)
                .clip(CircleShape)
                .border(4.dp, MaterialTheme.colorScheme.onSurface, CircleShape)
                .padding(6.dp)
                .clip(CircleShape)
                .background(if (ccapiState.isCapturing) Color.Gray else CanonRed)
                .clickable(enabled = !ccapiState.isCapturing) { onShutter() },
            contentAlignment = Alignment.Center
        ) {
            if (ccapiState.isCapturing) {
                CircularProgressIndicator(color = Color.White, modifier = Modifier.size(22.dp), strokeWidth = 2.dp)
            }
        }

        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            modifier = Modifier.clickable {
                if (ccapiState.isLiveViewActive) repository.ccapi.stopLiveView() else repository.ccapi.startLiveView()
            }
        ) {
            Icon(
                if (ccapiState.isLiveViewActive) Icons.Default.Pause else Icons.Default.PlayArrow,
                contentDescription = "Pausar/Retomar",
                tint = MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.size(26.dp)
            )
            Text(if (ccapiState.isLiveViewActive) "Pausar" else "Retomar", fontSize = 10.sp, color = Color(0xFFA0A0AB))
        }
    }
}

@Composable
private fun ExposureTile(
    title: String,
    value: String,
    selected: Boolean,
    enabled: Boolean,
    modifier: Modifier,
    onClick: () -> Unit
) {
    Surface(
        modifier = modifier.clickable(enabled = enabled) { onClick() },
        shape = RoundedCornerShape(10.dp),
        color = if (selected) CanonRed.copy(alpha = 0.22f) else StudioCardElevated,
        border = BorderStroke(1.dp, if (selected) CanonRed else Color.Transparent)
    ) {
        Column(
            modifier = Modifier.padding(vertical = 8.dp, horizontal = 6.dp),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Text(title, fontSize = 10.sp, color = if (selected) CanonRed else Color(0xFF9A9AA6), fontWeight = FontWeight.SemiBold)
            Text(value, fontSize = 13.sp, fontFamily = FontFamily.Monospace, fontWeight = FontWeight.Bold, maxLines = 1)
        }
    }
}

@Composable
private fun YouTubeLiveDialog(
    repository: TransferRepository,
    ccapiState: CcapiState,
    liveState: YouTubeLiveState,
    onDismiss: () -> Unit
) {
    val context = LocalContext.current
    val settings = repository.settings.current
    var serverUrl by remember { mutableStateOf(settings.rtmpServerUrl) }
    var streamKey by remember { mutableStateOf(settings.rtmpStreamKey) }
    var bitrateKbps by remember { mutableStateOf(settings.rtmpBitrateKbps) }
    var revealKey by remember { mutableStateOf(false) }

    fun launchStream() {
        repository.settings.update {
            it.copy(
                rtmpServerUrl = serverUrl.trim(),
                rtmpStreamKey = streamKey.trim(),
                rtmpBitrateKbps = bitrateKbps
            )
        }
        if (!ccapiState.isLiveViewActive) {
            repository.ccapi.startLiveView()
        }
        repository.youtubeLive.start(
            serverUrl = serverUrl.trim(),
            streamKey = streamKey.trim(),
            bitrateKbps = bitrateKbps,
            initialFrame = ccapiState.currentFrame
        )
    }

    val micPermLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { _ ->
        // Start regardless — if denied, streamer gracefully uses silent AAC fallback so YouTube still connects!
        launchStream()
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = StudioCard,
        title = {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Icon(Icons.Default.LiveTv, contentDescription = null, tint = CanonRed)
                Text("Live para o YouTube", fontWeight = FontWeight.Bold, fontSize = 18.sp)
            }
        },
        text = {
            Column(
                modifier = Modifier.verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                // Status pill
                Surface(
                    shape = RoundedCornerShape(10.dp),
                    color = if (liveState.isLive) CanonRed.copy(alpha = 0.2f) else Color.White.copy(alpha = 0.05f),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column(modifier = Modifier.padding(10.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        Text(
                            if (liveState.isLive) "AO VIVO • ${liveState.formattedElapsed}" else liveState.statusMessage,
                            fontWeight = FontWeight.SemiBold,
                            fontSize = 13.sp,
                            color = if (liveState.isLive) CanonRed else Color.White
                        )
                        if (liveState.isLive) {
                            Text(
                                "720p @ 30fps H.264 + AAC • ${liveState.currentBitrateKbps} kbps",
                                fontSize = 11.sp,
                                color = Color(0xFFA0A0AB)
                            )
                        }
                        if (liveState.errorMessage != null) {
                            Text(liveState.errorMessage, fontSize = 12.sp, color = StatusOrange)
                        }
                    }
                }

                // Quick Server Presets
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(
                        onClick = { serverUrl = "rtmps://a.rtmps.youtube.com/live2" },
                        enabled = !liveState.isLive && !liveState.isConnecting,
                        modifier = Modifier.weight(1f)
                    ) {
                        Text("YouTube RTMPS", fontSize = 11.sp)
                    }
                    OutlinedButton(
                        onClick = { serverUrl = "rtmp://a.rtmp.youtube.com/live2" },
                        enabled = !liveState.isLive && !liveState.isConnecting,
                        modifier = Modifier.weight(1f)
                    ) {
                        Text("YouTube RTMP", fontSize = 11.sp)
                    }
                }

                OutlinedTextField(
                    value = serverUrl,
                    onValueChange = { serverUrl = it },
                    label = { Text("URL do servidor RTMP") },
                    singleLine = true,
                    enabled = !liveState.isLive && !liveState.isConnecting,
                    modifier = Modifier.fillMaxWidth()
                )

                OutlinedTextField(
                    value = streamKey,
                    onValueChange = { streamKey = it },
                    label = { Text("Chave de transmissão (YouTube Studio)") },
                    singleLine = true,
                    enabled = !liveState.isLive && !liveState.isConnecting,
                    visualTransformation = if (revealKey) VisualTransformation.None else PasswordVisualTransformation(),
                    trailingIcon = {
                        IconButton(onClick = { revealKey = !revealKey }) {
                            Icon(
                                if (revealKey) Icons.Default.VisibilityOff else Icons.Default.Visibility,
                                contentDescription = "Mostrar chave"
                            )
                        }
                    },
                    modifier = Modifier.fillMaxWidth()
                )

                Text("Bitrate de vídeo (720p @ 30fps)", fontSize = 12.sp, color = Color(0xFFA0A0AB))
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.fillMaxWidth()) {
                    listOf(1500 to "1.5M", 2500 to "2.5M", 4000 to "4.0M").forEach { (bps, lbl) ->
                        FilterChip(
                            selected = bitrateKbps == bps,
                            onClick = { if (!liveState.isLive && !liveState.isConnecting) bitrateKbps = bps },
                            label = { Text(lbl, fontSize = 11.sp) },
                            modifier = Modifier.weight(1f)
                        )
                    }
                }

                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                    Icon(
                        if (liveState.isMuted) Icons.Default.MicOff else Icons.Default.Mic,
                        contentDescription = null,
                        tint = if (liveState.isMuted) StatusOrange else StatusGreen,
                        modifier = Modifier.size(18.dp)
                    )
                    Spacer(Modifier.width(8.dp))
                    Text(
                        if (liveState.isMuted) "Microfone no mudo" else "Microfone do tablet / USB-C / Bluetooth",
                        fontSize = 12.sp,
                        modifier = Modifier.weight(1f)
                    )
                    Switch(
                        checked = !liveState.isMuted,
                        onCheckedChange = { repository.youtubeLive.toggleMute() }
                    )
                }

                Text(
                    "A transmissão sai limpa (sem grade ou ícones da tela). Pelo Wi-Fi CCAPI a câmera não envia áudio — use o microfone do tablet ou conecte um microfone USB-C/Bluetooth nele.",
                    fontSize = 11.sp,
                    color = Color(0xFF8E8E99),
                    lineHeight = 16.sp
                )
            }
        },
        confirmButton = {
            if (liveState.isLive || liveState.isConnecting) {
                Button(
                    onClick = { repository.youtubeLive.stop() },
                    colors = ButtonDefaults.buttonColors(containerColor = CanonRed)
                ) {
                    Text("Encerrar Live")
                }
            } else {
                Button(
                    onClick = {
                        val hasMic = ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) ==
                            PackageManager.PERMISSION_GRANTED
                        if (hasMic) {
                            launchStream()
                        } else {
                            micPermLauncher.launch(Manifest.permission.RECORD_AUDIO)
                        }
                    },
                    enabled = streamKey.isNotBlank(),
                    colors = ButtonDefaults.buttonColors(containerColor = CanonRed)
                ) {
                    Text("Iniciar Live")
                }
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text("Fechar")
            }
        }
    )
}
