package cloud.tsbp.canondrop.ui

import android.content.Intent
import android.net.Uri
import android.provider.Settings
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.CameraAlt
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Clear
import androidx.compose.material.icons.filled.CloudDone
import androidx.compose.material.icons.filled.CloudUpload
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.HelpOutline
import androidx.compose.material.icons.filled.Palette
import androidx.compose.material.icons.filled.RadioButtonUnchecked
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.SystemUpdate
import androidx.compose.material.icons.filled.Wifi
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import cloud.tsbp.canondrop.core.FtpServer
import cloud.tsbp.canondrop.core.OtaUpdateManager
import cloud.tsbp.canondrop.core.TransferRepository
import cloud.tsbp.canondrop.data.AppTheme
import cloud.tsbp.canondrop.data.DriveNetworkPolicy
import cloud.tsbp.canondrop.data.OAuthConfig
import cloud.tsbp.canondrop.data.RawDestination
import cloud.tsbp.canondrop.data.SaveDestination
import cloud.tsbp.canondrop.ui.theme.CanonRed
import cloud.tsbp.canondrop.ui.theme.LocalStudioPalette
import cloud.tsbp.canondrop.ui.theme.StatusCyan
import cloud.tsbp.canondrop.ui.theme.StatusGreen
import cloud.tsbp.canondrop.ui.theme.StatusOrange
import cloud.tsbp.canondrop.ui.theme.StudioBorder
import cloud.tsbp.canondrop.ui.theme.StudioCard
import cloud.tsbp.canondrop.ui.theme.StudioCardElevated
import cloud.tsbp.canondrop.ui.theme.paletteFor

private enum class SettingsTab(val label: String, val icon: ImageVector) {
    NETWORK("Rede", Icons.Default.Wifi),
    CAMERA("Câmera", Icons.Default.CameraAlt),
    DRIVE("Drive", Icons.Default.CloudUpload),
    LIGHTROOM("Lightroom", Icons.Default.AutoAwesome),
    THEME("Tema", Icons.Default.Palette),
    OTA("OTA", Icons.Default.SystemUpdate)
}

@Composable
fun SettingsScreen(repository: TransferRepository) {
    val uiState by repository.uiState.collectAsStateWithLifecycle()
    val driveState by repository.driveSync.state.collectAsStateWithLifecycle()
    val lrState by repository.lightroomSync.state.collectAsStateWithLifecycle()
    val otaState by repository.otaUpdater.state.collectAsStateWithLifecycle()
    val palette = LocalStudioPalette.current
    val s = uiState.settings
    val context = LocalContext.current
    val clipboard = LocalClipboardManager.current

    var selectedTab by remember { mutableStateOf(SettingsTab.NETWORK) }
    var portText by remember { mutableStateOf(s.ftpPort.toString()) }
    var albumText by remember { mutableStateOf(s.albumName) }
    var driveClientIdText by remember { mutableStateOf(s.googleClientId) }
    var driveFolderText by remember { mutableStateOf(s.googleDriveFolderName) }
    var adobeClientIdText by remember { mutableStateOf(s.adobeClientId) }
    var adobeClientSecretText by remember { mutableStateOf(s.adobeClientSecret) }
    var lrAlbumText by remember { mutableStateOf(s.lightroomAlbumName) }
    var showLogs by remember { mutableStateOf(false) }
    var showDriveFaq by remember { mutableStateOf(false) }
    var showAdvancedDriveClientId by remember { mutableStateOf(false) }
    var showAdvancedAdobeClientId by remember { mutableStateOf(false) }
    var showLrAlbumPicker by remember { mutableStateOf(false) }
    var lrAlbumSearch by remember { mutableStateOf("") }
    var showLrFaq by remember { mutableStateOf(false) }

    val sha1 = remember { repository.driveSync.getAppSigningSha1() }

    val folderPickerLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocumentTree()
    ) { uri: Uri? ->
        if (uri != null) {
            runCatching {
                context.contentResolver.takePersistableUriPermission(
                    uri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                )
            }
            repository.saveExternalFolderUri(uri)
        }
    }

    LaunchedEffect(selectedTab) {
        if (selectedTab == SettingsTab.OTA && otaState.latestRelease == null && !otaState.isChecking) {
            repository.otaUpdater.checkForUpdates()
        }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .padding(20.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Text("Ajustes", fontSize = 26.sp, fontWeight = FontWeight.Bold)
            Surface(
                shape = RoundedCornerShape(50),
                color = CanonRed.copy(alpha = 0.16f)
            ) {
                Text(
                    "v${otaState.currentVersion}",
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Bold,
                    color = CanonRed,
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp)
                )
            }
        }

        // Clean 5-Tab Bar (Rede | Câmera | Drive | Tema | OTA)
        Surface(
            shape = RoundedCornerShape(14.dp),
            color = StudioCard,
            border = BorderStroke(1.dp, StudioBorder),
            modifier = Modifier.fillMaxWidth()
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .padding(5.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                SettingsTab.entries.forEach { tab ->
                    val active = selectedTab == tab
                    Surface(
                        modifier = Modifier
                            .clip(RoundedCornerShape(10.dp))
                            .clickable { selectedTab = tab },
                        shape = RoundedCornerShape(10.dp),
                        color = if (active) palette.accent else Color.Transparent
                    ) {
                        Row(
                            modifier = Modifier.padding(vertical = 10.dp, horizontal = 14.dp),
                            horizontalArrangement = Arrangement.Center,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Icon(
                                tab.icon,
                                contentDescription = tab.label,
                                modifier = Modifier.size(16.dp),
                                tint = if (active) palette.onAccent else palette.textSecondary
                            )
                            Spacer(Modifier.width(6.dp))
                            Text(
                                tab.label,
                                fontSize = 13.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = if (active) palette.onAccent else palette.textSecondary,
                                maxLines = 1
                            )
                            if (tab == SettingsTab.OTA && otaState.hasUpdate) {
                                Spacer(Modifier.width(5.dp))
                                Box(modifier = Modifier.size(7.dp).clip(CircleShape).background(StatusGreen))
                            }
                        }
                    }
                }
            }
        }

        Column(
            modifier = Modifier
                .weight(1f)
                .verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            when (selectedTab) {
                SettingsTab.NETWORK -> {
                    SettingsSection("Endereços para a Câmera Canon") {
                        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                            Text(
                                "Porta FTP ${s.ftpPort} • Modo Passivo",
                                fontSize = 12.sp,
                                color = palette.textSecondary,
                                modifier = Modifier.weight(1f)
                            )
                            IconButton(onClick = { repository.networkMonitor.refresh() }) {
                                Icon(Icons.Default.Refresh, contentDescription = "Atualizar Rede")
                            }
                        }

                        if (uiState.network.endpoints.isEmpty()) {
                            Text(
                                "Conecte o tablet no Wi-Fi ou Hotspot para exibir o IP local.",
                                fontSize = 12.sp,
                                color = StatusOrange
                            )
                        } else {
                            uiState.network.endpoints.forEach { ep ->
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clip(RoundedCornerShape(12.dp))
                                        .background(StudioCardElevated)
                                        .padding(horizontal = 12.dp, vertical = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(ep.label, fontSize = 11.sp, color = palette.textSecondary)
                                        Text(ep.ipAddress, fontSize = 16.sp, fontWeight = FontWeight.Bold, fontFamily = FontFamily.Monospace)
                                    }
                                    IconButton(onClick = {
                                        clipboard.setText(AnnotatedString(ep.ipAddress))
                                        Toast.makeText(context, "IP copiado: ${ep.ipAddress}", Toast.LENGTH_SHORT).show()
                                    }) {
                                        Icon(Icons.Default.ContentCopy, contentDescription = "Copiar IP", modifier = Modifier.size(18.dp))
                                    }
                                }
                            }
                        }
                    }

                    SettingsSection("Servidor FTP") {
                        ToggleRow("Iniciar servidor FTP ao abrir app", s.autoStartServer) { v ->
                            repository.settings.update { it.copy(autoStartServer = v) }
                        }
                        ToggleRow("Permitir login FTP Anônimo", s.allowAnonymous) { v ->
                            repository.settings.update { it.copy(allowAnonymous = v) }
                        }

                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                            OutlinedTextField(
                                value = portText,
                                onValueChange = { portText = it },
                                label = { Text("Porta FTP") },
                                singleLine = true,
                                modifier = Modifier.width(120.dp)
                            )
                            Button(
                                onClick = {
                                    val parsed = portText.toIntOrNull()?.coerceIn(1024, 65535) ?: 2121
                                    portText = parsed.toString()
                                    repository.settings.update { it.copy(ftpPort = parsed) }
                                    repository.restartServer()
                                }
                            ) {
                                Text("Aplicar e Reiniciar FTP")
                            }
                        }
                    }

                    SettingsSection("Diagnóstico — Console ao Vivo (${uiState.logs.size})") {
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            OutlinedButton(onClick = { showLogs = !showLogs }) {
                                Text(if (showLogs) "Ocultar Console" else "Abrir Console")
                            }
                            if (uiState.logs.isNotEmpty()) {
                                OutlinedButton(onClick = {
                                    val text = uiState.logs.take(60).joinToString("\n") { "[${it.time}] ${it.message}" }
                                    clipboard.setText(AnnotatedString(text))
                                    Toast.makeText(context, "Logs copiados", Toast.LENGTH_SHORT).show()
                                }) {
                                    Text("Copiar")
                                }
                                OutlinedButton(onClick = { repository.clearLogs() }) {
                                    Text("Limpar")
                                }
                            }
                        }
                        if (showLrAlbumPicker) {
        val query = lrAlbumSearch.trim()
        val filteredAlbums = if (query.isEmpty()) lrState.availableAlbums
        else lrState.availableAlbums.filter { it.name.contains(query, ignoreCase = true) }

        AlertDialog(
            onDismissRequest = { showLrAlbumPicker = false },
            title = {
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                    Text("Escolher Álbum Lightroom", fontSize = 16.sp, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
                    IconButton(onClick = { repository.lightroomSync.fetchAlbums() }, enabled = !lrState.isLoadingAlbums) {
                        Icon(Icons.Default.Refresh, contentDescription = "Atualizar álbuns")
                    }
                }
            },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    OutlinedTextField(
                        value = lrAlbumSearch,
                        onValueChange = { lrAlbumSearch = it },
                        label = { Text("Filtrar (ex.: casamento)") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )

                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(280.dp)
                            .verticalScroll(rememberScrollState()),
                        verticalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(10.dp))
                                .background(StudioCardElevated)
                                .clickable {
                                    lrAlbumText = ""
                                    repository.settings.update { st -> st.copy(lightroomAlbumName = "", lightroomAlbumId = "") }
                                    showLrAlbumPicker = false
                                }
                                .padding(horizontal = 12.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text("Todas as Fotos (sem álbum)", fontSize = 13.sp, modifier = Modifier.weight(1f))
                            if (s.lightroomAlbumName.isBlank()) {
                                Icon(Icons.Default.CheckCircle, null, tint = StatusCyan, modifier = Modifier.size(18.dp))
                            }
                        }

                        if (lrState.isLoadingAlbums && lrState.availableAlbums.isEmpty()) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                                modifier = Modifier.padding(12.dp)
                            ) {
                                CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                                Text("Carregando álbuns da nuvem Adobe...", fontSize = 12.sp, color = palette.textSecondary)
                            }
                        } else if (lrState.albumsError != null) {
                            Text(lrState.albumsError!!, fontSize = 12.sp, color = StatusOrange)
                        } else if (filteredAlbums.isEmpty()) {
                            Text(
                                if (query.isEmpty()) "Nenhum álbum encontrado. Crie um álbum no Lightroom e toque em Atualizar."
                                else "Nenhum álbum encontrado para \"$query\".",
                                fontSize = 12.sp,
                                color = palette.textSecondary,
                                modifier = Modifier.padding(8.dp)
                            )
                        } else {
                            filteredAlbums.forEach { album ->
                                val selected = s.lightroomAlbumId == album.id ||
                                    (s.lightroomAlbumId.isBlank() && s.lightroomAlbumName.equals(album.name, ignoreCase = true))
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clip(RoundedCornerShape(10.dp))
                                        .background(if (selected) StatusCyan.copy(alpha = 0.16f) else StudioCardElevated)
                                        .clickable {
                                            lrAlbumText = album.name
                                            repository.settings.update { st ->
                                                st.copy(lightroomAlbumName = album.name, lightroomAlbumId = album.id)
                                            }
                                            showLrAlbumPicker = false
                                        }
                                        .padding(horizontal = 12.dp, vertical = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    Icon(Icons.Default.Folder, null, tint = if (selected) StatusCyan else palette.textSecondary, modifier = Modifier.size(18.dp))
                                    Spacer(Modifier.width(8.dp))
                                    Text(album.name, fontSize = 13.sp, modifier = Modifier.weight(1f))
                                    if (selected) {
                                        Icon(Icons.Default.CheckCircle, null, tint = StatusCyan, modifier = Modifier.size(18.dp))
                                    }
                                }
                            }
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = { showLrAlbumPicker = false }) {
                    Text("Fechar")
                }
            }
        )
    }

    if (showLogs) {
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(Color.Black)
                                    .padding(10.dp),
                                verticalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                uiState.logs.take(50).forEach { entry ->
                                    Text(
                                        "[${entry.time}] ${entry.message}",
                                        fontSize = 11.sp,
                                        fontFamily = FontFamily.Monospace,
                                        color = Color(0xFFCCCCCC)
                                    )
                                }
                            }
                        }
                    }
                }

                SettingsTab.CAMERA -> {
                    SettingsSection("Onde Salvar") {
                        Text("JPEG / HEIF / Vídeos", fontWeight = FontWeight.SemiBold, fontSize = 13.sp, color = palette.textSecondary)
                        SaveDestination.entries.forEach { dest ->
                            Row(
                                modifier = Modifier.fillMaxWidth().clickable { repository.settings.update { it.copy(destination = dest) } },
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                RadioButton(selected = s.destination == dest, onClick = { repository.settings.update { it.copy(destination = dest) } })
                                Column {
                                    Text(dest.title, fontSize = 14.sp)
                                    Text(dest.subtitle, fontSize = 11.sp, color = palette.textSecondary)
                                }
                            }
                        }

                        OutlinedTextField(
                            value = albumText,
                            onValueChange = {
                                albumText = it
                                repository.settings.update { st -> st.copy(albumName = it) }
                            },
                            label = { Text("Álbum na Galeria") },
                            singleLine = true,
                            modifier = Modifier.fillMaxWidth()
                        )

                        Spacer(Modifier.height(4.dp))
                        Text("Destino Exclusivo para cRAW / RAW (.CR3)", fontWeight = FontWeight.SemiBold, fontSize = 13.sp, color = CanonRed)
                        RawDestination.entries.forEach { dest ->
                            Row(
                                modifier = Modifier.fillMaxWidth().clickable { repository.settings.update { it.copy(rawDestination = dest) } },
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                RadioButton(selected = s.rawDestination == dest, onClick = { repository.settings.update { it.copy(rawDestination = dest) } })
                                Column {
                                    Text(dest.title, fontSize = 14.sp)
                                    Text(dest.subtitle, fontSize = 11.sp, color = palette.textSecondary)
                                }
                            }
                        }

                        OutlinedButton(
                            onClick = { folderPickerLauncher.launch(null) },
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Text(
                                if (s.externalTreeLabel != null) "Pasta / microSD selecionada: ${s.externalTreeLabel} (Trocar)"
                                else "Escolher Pasta Local / Cartão microSD"
                            )
                        }
                    }

                    SettingsSection("Formatos e Segundo Plano") {
                        ToggleRow("Aceitar JPEG / HEIF (.JPG, .HIF)", s.acceptJpegAndHeif) { v ->
                            repository.settings.update { it.copy(acceptJpegAndHeif = v) }
                        }
                        ToggleRow("Aceitar RAW Canon (.CR3, .CR2, .DNG)", s.acceptRaw) { v ->
                            repository.settings.update { it.copy(acceptRaw = v) }
                        }
                        ToggleRow("Aceitar Vídeos (.MP4, .MOV)", s.acceptVideo) { v ->
                            repository.settings.update { it.copy(acceptVideo = v) }
                        }
                        ToggleRow("Manter tela acesa quando aberto", s.keepScreenOnWhenOpen) { v ->
                            repository.settings.update { it.copy(keepScreenOnWhenOpen = v) }
                        }

                        OutlinedButton(
                            onClick = {
                                runCatching {
                                    val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                                        data = Uri.parse("package:${context.packageName}")
                                    }
                                    context.startActivity(intent)
                                }
                            },
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Text("Desativar otimização de bateria (Recomendado Samsung One UI)")
                        }
                    }
                }

                SettingsTab.DRIVE -> {
                    SettingsSection("Google Drive Sync") {
                        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    if (driveState.isSignedIn) "Conectado: ${driveState.connectedEmail ?: "Conta Google"}"
                                    else "Desconectado",
                                    color = if (driveState.isSignedIn) StatusGreen else StatusOrange,
                                    fontWeight = FontWeight.SemiBold,
                                    fontSize = 14.sp
                                )
                                Text(
                                    "Pasta: Meu Drive / ${s.googleDriveFolderName.ifBlank { "CanonDrop" }}${if (s.googleDriveOrganizeByDate) " / AAAA-MM-DD" else ""}",
                                    fontSize = 12.sp,
                                    color = palette.textSecondary
                                )
                            }
                            Surface(shape = RoundedCornerShape(50), color = StudioCardElevated) {
                                Text(
                                    s.driveNetworkPolicy.shortLabel,
                                    fontSize = 11.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp)
                                )
                            }
                        }

                        if (driveState.isUploading && driveState.activeFilename != null) {
                            Text("Subindo ${driveState.activeFilename} (${(driveState.activeProgress * 100).toInt()}%)", fontSize = 12.sp)
                            LinearProgressIndicator(
                                progress = { driveState.activeProgress },
                                modifier = Modifier.fillMaxWidth().height(6.dp).clip(RoundedCornerShape(4.dp)),
                                color = StatusGreen
                            )
                        } else if (driveState.pendingCount > 0) {
                            Button(
                                onClick = { repository.driveSync.retryFailedAndProcess(forceNetwork = true) },
                                colors = ButtonDefaults.buttonColors(containerColor = StatusGreen, contentColor = Color.Black),
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Text("Enviar ${driveState.pendingCount} arquivo(s) na fila agora")
                            }
                        }

                        if (driveState.completedRecords.isNotEmpty()) {
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(StudioCardElevated)
                                    .padding(10.dp),
                                verticalArrangement = Arrangement.spacedBy(5.dp)
                            ) {
                                Text("Últimos enviados (${driveState.uploadedCountSession}):", fontSize = 11.sp, color = palette.textSecondary)
                                driveState.completedRecords.take(4).forEach { rec ->
                                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                        Icon(Icons.Default.CloudDone, null, tint = StatusGreen, modifier = Modifier.size(14.dp))
                                        Text(rec.filename, fontSize = 12.sp, modifier = Modifier.weight(1f), maxLines = 1)
                                        Text(FtpServer.formatBytes(rec.byteCount), fontSize = 11.sp, color = palette.textSecondary)
                                    }
                                }
                            }
                        }

                        if (driveState.authError != null) {
                            Text(driveState.authError!!, color = StatusOrange, fontSize = 12.sp)
                        }

                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            Button(
                                onClick = {
                                    repository.settings.update { st -> st.copy(googleClientId = driveClientIdText.trim()) }
                                    repository.driveSync.startSignIn(context)
                                },
                                enabled = s.effectiveGoogleClientId.isNotBlank() && !driveState.isAuthenticating,
                                colors = ButtonDefaults.buttonColors(containerColor = palette.accent, contentColor = palette.onAccent),
                                modifier = Modifier.weight(1f)
                            ) {
                                Text(
                                    when {
                                        driveState.isAuthenticating -> "Aguardando Google..."
                                        driveState.isSignedIn -> "Reconectar Google"
                                        else -> "Conectar Conta Google"
                                    }
                                )
                            }
                            if (driveState.isAuthenticating) {
                                OutlinedButton(onClick = { repository.driveSync.resetAuthState() }) {
                                    Text("Cancelar")
                                }
                            } else if (driveState.isSignedIn) {
                                OutlinedButton(onClick = { repository.driveSync.signOut() }) {
                                    Text("Sair")
                                }
                            }
                        }

                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable { showAdvancedDriveClientId = !showAdvancedDriveClientId }
                                .padding(top = 4.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(
                                if (showAdvancedDriveClientId) "Ocultar opções avançadas"
                                else "Avançado: usar credencial Google personalizada",
                                fontSize = 11.sp,
                                color = palette.textSecondary,
                                modifier = Modifier.weight(1f)
                            )
                            Icon(
                                if (showAdvancedDriveClientId) Icons.Default.ExpandLess else Icons.Default.ExpandMore,
                                contentDescription = null,
                                tint = palette.textSecondary,
                                modifier = Modifier.size(16.dp)
                            )
                        }

                        if (showAdvancedDriveClientId) {
                            Text(
                                if (OAuthConfig.hasBuiltInGoogleClientId)
                                    "Usando credencial oficial embutida (oculta por segurança). Deixe em branco para manter o padrão oficial."
                                else
                                    "Cole um Android Client ID (.apps.googleusercontent.com) do seu projeto Google Cloud.",
                                fontSize = 11.sp,
                                color = palette.textSecondary
                            )

                            OutlinedTextField(
                                value = driveClientIdText,
                                onValueChange = {
                                    driveClientIdText = it
                                    repository.driveSync.resetAuthState()
                                    repository.settings.update { st -> st.copy(googleClientId = it.trim()) }
                                },
                                label = { Text("Opcional: substituir Google Client ID") },
                                singleLine = true,
                                visualTransformation = PasswordVisualTransformation(),
                                trailingIcon = {
                                    if (driveClientIdText.isNotEmpty()) {
                                        IconButton(onClick = {
                                            driveClientIdText = ""
                                            repository.driveSync.resetAuthState()
                                            repository.settings.update { st -> st.copy(googleClientId = "") }
                                        }) {
                                            Icon(Icons.Default.Clear, contentDescription = "Limpar Client ID")
                                        }
                                    }
                                },
                                modifier = Modifier.fillMaxWidth()
                            )

                            if (driveClientIdText.isNotBlank() && OAuthConfig.hasBuiltInGoogleClientId) {
                                OutlinedButton(
                                    onClick = {
                                        driveClientIdText = ""
                                        repository.driveSync.resetAuthState()
                                        repository.settings.update { st -> st.copy(googleClientId = "") }
                                        Toast.makeText(context, "Voltando para credencial oficial!", Toast.LENGTH_SHORT).show()
                                    },
                                    modifier = Modifier.fillMaxWidth()
                                ) {
                                    Text("Voltar para credencial oficial")
                                }
                            }

                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(StudioCardElevated)
                                    .padding(10.dp),
                                verticalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                Text("Dados do app para projeto próprio no Google Cloud:", fontSize = 11.sp, color = palette.textSecondary)
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text("Pacote: cloud.tsbp.canondrop", fontSize = 11.sp, fontFamily = FontFamily.Monospace, modifier = Modifier.weight(1f))
                                    Text(
                                        "Copiar",
                                        fontSize = 11.sp,
                                        color = CanonRed,
                                        fontWeight = FontWeight.Bold,
                                        modifier = Modifier.clickable {
                                            clipboard.setText(AnnotatedString("cloud.tsbp.canondrop"))
                                            Toast.makeText(context, "Pacote copiado", Toast.LENGTH_SHORT).show()
                                        }
                                    )
                                }
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text("SHA-1: $sha1", fontSize = 10.sp, fontFamily = FontFamily.Monospace, modifier = Modifier.weight(1f))
                                    Text(
                                        "Copiar",
                                        fontSize = 11.sp,
                                        color = CanonRed,
                                        fontWeight = FontWeight.Bold,
                                        modifier = Modifier.clickable {
                                            clipboard.setText(AnnotatedString(sha1))
                                            Toast.makeText(context, "SHA-1 copiado", Toast.LENGTH_SHORT).show()
                                        }
                                    )
                                }
                            }
                        }
                    }

                    // Expandable Google Drive API Authorization FAQ
                    SettingsSection("FAQ — Como Autorizar a API do Google Drive") {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable { showDriveFaq = !showDriveFaq },
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Icon(Icons.Default.HelpOutline, contentDescription = null, tint = palette.accent, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(8.dp))
                            Text(
                                if (showDriveFaq) "Ocultar passo a passo e solução de erros"
                                else "Ver passo a passo completo + solução de erros OAuth",
                                fontSize = 13.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = palette.accent,
                                modifier = Modifier.weight(1f)
                            )
                            Icon(
                                if (showDriveFaq) Icons.Default.ExpandLess else Icons.Default.ExpandMore,
                                contentDescription = null,
                                tint = palette.accent
                            )
                        }

                        if (showDriveFaq) {
                            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                                Text(
                                    """
                                    1. Acesse console.cloud.google.com e crie (ou selecione) um projeto.
                                    2. No menu esquerdo, vá em APIs e serviços → Biblioteca, pesquise "Google Drive API" e clique em ATIVAR.
                                    3. Vá em APIs e serviços → Tela de permissão OAuth (ou Google Auth Platform → Público-alvo):
                                       • Escolha tipo Externo (External) e salve.
                                       • Em "Usuários de teste" (Test users), clique em + ADD USERS e adicione o seu Gmail (obrigatório!).
                                    4. Vá em APIs e serviços → Credenciais → + Criar credenciais → ID do cliente OAuth:
                                       • Tipo de aplicativo: Android.
                                       • Nome do pacote: cloud.tsbp.canondrop (copie acima).
                                       • Impressão digital SHA-1: copie o SHA-1 exibido acima.
                                    5. Copie o Client ID gerado (termina em .apps.googleusercontent.com), cole no campo acima e toque em "Conectar Conta Google".
                                    """.trimIndent(),
                                    fontSize = 12.sp,
                                    color = palette.textSecondary,
                                    lineHeight = 18.sp
                                )

                                Column(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clip(RoundedCornerShape(10.dp))
                                        .background(StudioCardElevated)
                                        .padding(10.dp),
                                    verticalArrangement = Arrangement.spacedBy(6.dp)
                                ) {
                                    Text("Erros comuns e como resolver:", fontSize = 12.sp, fontWeight = FontWeight.Bold)
                                    Text(
                                        "• Erro 403 access_denied / App não verificado: faltou adicionar seu Gmail em 'Usuários de teste' na Tela de permissão OAuth.",
                                        fontSize = 11.sp,
                                        color = palette.textSecondary,
                                        lineHeight = 16.sp
                                    )
                                    Text(
                                        "• Erro 403 Google Drive API has not been used: ative a 'Google Drive API' na Biblioteca do projeto.",
                                        fontSize = 11.sp,
                                        color = palette.textSecondary,
                                        lineHeight = 16.sp
                                    )
                                    Text(
                                        "• Erro 400 invalid_client / Client ID errado: volte para o CanonDrop, toque no X no campo Client ID, cole o código correto (tipo Android) e conecte novamente.",
                                        fontSize = 11.sp,
                                        color = palette.textSecondary,
                                        lineHeight = 16.sp
                                    )
                                }

                                OutlinedButton(
                                    onClick = {
                                        runCatching {
                                            context.startActivity(
                                                Intent(Intent.ACTION_VIEW, Uri.parse("https://console.cloud.google.com/apis/credentials"))
                                            )
                                        }
                                    },
                                    modifier = Modifier.fillMaxWidth()
                                ) {
                                    Text("Abrir Google Cloud Console no Navegador")
                                }
                            }
                        }
                    }

                    SettingsSection("Rede e Preferências de Upload") {
                        Text("Rede para Upload (Wi-Fi / 5G-4G)", fontWeight = FontWeight.SemiBold, fontSize = 13.sp, color = palette.textSecondary)
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                            DriveNetworkPolicy.entries.forEach { policy ->
                                FilterChip(
                                    selected = s.driveNetworkPolicy == policy,
                                    onClick = {
                                        repository.settings.update { it.copy(driveNetworkPolicy = policy) }
                                        repository.driveSync.refreshNetworkStateAndProcess()
                                    },
                                    label = { Text(policy.shortLabel, fontSize = 11.sp) }
                                )
                            }
                        }
                        Text(s.driveNetworkPolicy.subtitle, fontSize = 11.sp, color = palette.textSecondary)

                        OutlinedTextField(
                            value = driveFolderText,
                            onValueChange = {
                                driveFolderText = it
                                repository.settings.update { st -> st.copy(googleDriveFolderName = it) }
                            },
                            label = { Text("Pasta no Google Drive") },
                            singleLine = true,
                            modifier = Modifier.fillMaxWidth()
                        )

                        ToggleRow("Criar subpasta por data (desligue p/ Lightroom Classic)", s.googleDriveOrganizeByDate) { v ->
                            repository.settings.update { it.copy(googleDriveOrganizeByDate = v) }
                        }
                        ToggleRow("Apagar cópia local após confirmar no Drive", s.deleteLocalAfterDriveUpload) { v ->
                            repository.settings.update { it.copy(deleteLocalAfterDriveUpload = v) }
                        }
                        ToggleRow("Também subir JPEG/HEIF/Vídeo pro Drive", s.googleDriveSyncAllFormats) { v ->
                            repository.settings.update { it.copy(googleDriveSyncAllFormats = v) }
                        }
                    }
                }

                SettingsTab.LIGHTROOM -> {
                    SettingsSection("Adobe Lightroom Cloud (API v2)") {
                        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    if (lrState.isSignedIn) "Conectado: ${lrState.connectedAccountName ?: "Conta Adobe"}"
                                    else "Desconectado",
                                    color = if (lrState.isSignedIn) StatusCyan else StatusOrange,
                                    fontWeight = FontWeight.SemiBold,
                                    fontSize = 14.sp
                                )
                                Text(
                                    if (lrState.isSignedIn) "Álbum: ${s.lightroomAlbumName.ifBlank { "Todas as Fotos" }}"
                                    else "Envie cRAW (.CR3) direto para seu catálogo do Lightroom Cloud.",
                                    fontSize = 12.sp,
                                    color = palette.textSecondary
                                )
                            }
                            Surface(shape = RoundedCornerShape(50), color = StudioCardElevated) {
                                Text(
                                    s.driveNetworkPolicy.shortLabel,
                                    fontSize = 11.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp)
                                )
                            }
                        }

                        val lrQueueError = lrState.entries.firstOrNull { !it.lastError.isNullOrBlank() }?.lastError
                        if (lrQueueError != null) {
                            Text(lrQueueError, color = StatusOrange, fontSize = 11.sp)
                        }

                        if (lrState.isUploading && lrState.activeFilename != null) {
                            Text("Subindo ${lrState.activeFilename} (${(lrState.activeProgress * 100).toInt()}%)", fontSize = 12.sp)
                            LinearProgressIndicator(
                                progress = { lrState.activeProgress },
                                modifier = Modifier.fillMaxWidth().height(6.dp).clip(RoundedCornerShape(4.dp)),
                                color = StatusCyan
                            )
                        } else if (lrState.pendingCount > 0) {
                            Button(
                                onClick = { repository.lightroomSync.retryFailedAndProcess(forceNetwork = true) },
                                colors = ButtonDefaults.buttonColors(containerColor = StatusCyan, contentColor = Color.Black),
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Text("Enviar ${lrState.pendingCount} arquivo(s) ao Lightroom agora")
                            }
                        }

                        if (lrState.completedRecords.isNotEmpty()) {
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(StudioCardElevated)
                                    .padding(10.dp),
                                verticalArrangement = Arrangement.spacedBy(5.dp)
                            ) {
                                Text("Últimos enviados (${lrState.uploadedCountSession}):", fontSize = 11.sp, color = palette.textSecondary)
                                lrState.completedRecords.take(4).forEach { rec ->
                                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                        Icon(Icons.Default.CloudDone, null, tint = StatusCyan, modifier = Modifier.size(14.dp))
                                        Text(rec.filename, fontSize = 12.sp, modifier = Modifier.weight(1f), maxLines = 1)
                                        Text(FtpServer.formatBytes(rec.byteCount), fontSize = 11.sp, color = palette.textSecondary)
                                    }
                                }
                            }
                        }

                        if (lrState.authError != null) {
                            Text(lrState.authError!!, color = StatusOrange, fontSize = 12.sp)
                        }

                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            Button(
                                onClick = {
                                    repository.settings.update { st ->
                                        st.copy(
                                            adobeClientId = adobeClientIdText.trim(),
                                            adobeClientSecret = adobeClientSecretText.trim()
                                        )
                                    }
                                    repository.lightroomSync.startSignIn(context)
                                },
                                enabled = s.effectiveAdobeClientId.isNotBlank() && !lrState.isAuthenticating,
                                colors = ButtonDefaults.buttonColors(containerColor = palette.accent, contentColor = palette.onAccent),
                                modifier = Modifier.weight(1f)
                            ) {
                                Text(
                                    when {
                                        lrState.isAuthenticating -> "Aguardando Adobe..."
                                        lrState.isSignedIn -> "Reconectar Adobe"
                                        else -> "Conectar Conta Adobe Lightroom"
                                    }
                                )
                            }
                            if (lrState.isAuthenticating) {
                                OutlinedButton(onClick = { repository.lightroomSync.resetAuthState() }) {
                                    Text("Cancelar")
                                }
                            } else if (lrState.isSignedIn) {
                                OutlinedButton(onClick = { repository.lightroomSync.signOut() }) {
                                    Text("Sair")
                                }
                            }
                        }

                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable { showAdvancedAdobeClientId = !showAdvancedAdobeClientId }
                                .padding(top = 4.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(
                                if (showAdvancedAdobeClientId) "Ocultar opções avançadas"
                                else "Avançado: usar credencial Adobe personalizada",
                                fontSize = 11.sp,
                                color = palette.textSecondary,
                                modifier = Modifier.weight(1f)
                            )
                            Icon(
                                if (showAdvancedAdobeClientId) Icons.Default.ExpandLess else Icons.Default.ExpandMore,
                                contentDescription = null,
                                tint = palette.textSecondary,
                                modifier = Modifier.size(16.dp)
                            )
                        }

                        if (showAdvancedAdobeClientId) {
                            Text(
                                if (OAuthConfig.hasBuiltInAdobeClientId)
                                    "Usando credencial oficial embutida (oculta por segurança). Deixe em branco para manter o padrão oficial."
                                else
                                    "Informe um Adobe Client ID criado no Adobe Developer Console.",
                                fontSize = 11.sp,
                                color = palette.textSecondary
                            )

                            OutlinedTextField(
                                value = adobeClientIdText,
                                onValueChange = {
                                    adobeClientIdText = it
                                    repository.lightroomSync.resetAuthState()
                                    repository.settings.update { st -> st.copy(adobeClientId = it.trim()) }
                                },
                                label = { Text("Opcional: substituir Adobe Client ID") },
                                singleLine = true,
                                visualTransformation = PasswordVisualTransformation(),
                                trailingIcon = {
                                    if (adobeClientIdText.isNotEmpty()) {
                                        IconButton(onClick = {
                                            adobeClientIdText = ""
                                            repository.lightroomSync.resetAuthState()
                                            repository.settings.update { st -> st.copy(adobeClientId = "") }
                                        }) {
                                            Icon(Icons.Default.Clear, contentDescription = "Limpar Adobe Client ID")
                                        }
                                    }
                                },
                                modifier = Modifier.fillMaxWidth()
                            )

                            OutlinedTextField(
                                value = adobeClientSecretText,
                                onValueChange = {
                                    adobeClientSecretText = it
                                    repository.settings.update { st -> st.copy(adobeClientSecret = it.trim()) }
                                },
                                label = { Text("Client Secret (opcional p/ Native PKCE)") },
                                singleLine = true,
                                visualTransformation = PasswordVisualTransformation(),
                                trailingIcon = {
                                    if (adobeClientSecretText.isNotEmpty()) {
                                        IconButton(onClick = {
                                            adobeClientSecretText = ""
                                            repository.settings.update { st -> st.copy(adobeClientSecret = "") }
                                        }) {
                                            Icon(Icons.Default.Clear, contentDescription = "Limpar Client Secret")
                                        }
                                    }
                                },
                                modifier = Modifier.fillMaxWidth()
                            )

                            if ((adobeClientIdText.isNotBlank() || adobeClientSecretText.isNotBlank()) && OAuthConfig.hasBuiltInAdobeClientId) {
                                OutlinedButton(
                                    onClick = {
                                        adobeClientIdText = ""
                                        adobeClientSecretText = ""
                                        repository.lightroomSync.resetAuthState()
                                        repository.settings.update { st -> st.copy(adobeClientId = "", adobeClientSecret = "") }
                                        Toast.makeText(context, "Voltando para credencial oficial!", Toast.LENGTH_SHORT).show()
                                    },
                                    modifier = Modifier.fillMaxWidth()
                                ) {
                                    Text("Voltar para credencial oficial")
                                }
                            }

                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(StudioCardElevated)
                                    .padding(10.dp),
                                verticalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                Text("Redirect URI (Adobe Developer Console):", fontSize = 11.sp, color = palette.textSecondary)
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text(
                                        "https://garfnadeck.github.io/canondrop/lightroom-callback.html",
                                        fontSize = 11.sp,
                                        fontFamily = FontFamily.Monospace,
                                        modifier = Modifier.weight(1f)
                                    )
                                    Text(
                                        "Copiar",
                                        fontSize = 11.sp,
                                        color = CanonRed,
                                        fontWeight = FontWeight.Bold,
                                        modifier = Modifier.clickable {
                                            clipboard.setText(AnnotatedString("https://garfnadeck.github.io/canondrop/lightroom-callback.html"))
                                            Toast.makeText(context, "Redirect URI copiado", Toast.LENGTH_SHORT).show()
                                        }
                                    )
                                }
                            }
                        }
                    }

                    SettingsSection("Preferências do Catálogo Lightroom") {
                        if (lrState.isSignedIn) {
                            OutlinedButton(
                                onClick = {
                                    lrAlbumSearch = ""
                                    showLrAlbumPicker = true
                                    repository.lightroomSync.fetchAlbums()
                                },
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Icon(Icons.Default.Folder, contentDescription = null, modifier = Modifier.size(18.dp))
                                Spacer(Modifier.width(8.dp))
                                Text(
                                    if (s.lightroomAlbumName.isBlank()) "Escolher Álbum (Todas as Fotos)"
                                    else "Escolher Álbum: ${s.lightroomAlbumName}",
                                    maxLines = 1
                                )
                            }
                        }

                        OutlinedTextField(
                            value = lrAlbumText,
                            onValueChange = {
                                lrAlbumText = it
                                val match = lrState.availableAlbums.firstOrNull { a -> a.name.equals(it.trim(), ignoreCase = true) }
                                repository.settings.update { st ->
                                    st.copy(lightroomAlbumName = it, lightroomAlbumId = match?.id ?: "")
                                }
                            },
                            label = { Text("Nome manual do álbum (vazio = Todas as Fotos)") },
                            singleLine = true,
                            modifier = Modifier.fillMaxWidth()
                        )

                        ToggleRow("Também enviar JPEG/HEIF além do RAW", s.lightroomSyncAllFormats) { v ->
                            repository.settings.update { it.copy(lightroomSyncAllFormats = v) }
                        }

                        if (s.rawDestination != RawDestination.ADOBE_LIGHTROOM) {
                            OutlinedButton(
                                onClick = {
                                    repository.settings.update { it.copy(rawDestination = RawDestination.ADOBE_LIGHTROOM) }
                                    Toast.makeText(context, "cRAW configurado para ir direto ao Lightroom!", Toast.LENGTH_SHORT).show()
                                },
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Text("Definir Lightroom como destino dos cRAW (.CR3)")
                            }
                        } else {
                            Text(
                                "✓ cRAW (.CR3) configurado para ir direto ao Adobe Lightroom Cloud.",
                                fontSize = 12.sp,
                                color = StatusCyan,
                                fontWeight = FontWeight.SemiBold
                            )
                        }
                    }

                    SettingsSection("FAQ — Como Autorizar a API do Lightroom") {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable { showLrFaq = !showLrFaq },
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Icon(Icons.Default.HelpOutline, contentDescription = null, tint = palette.accent, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(8.dp))
                            Text(
                                if (showLrFaq) "Ocultar passo a passo Adobe"
                                else "Ver passo a passo no Adobe Developer Console",
                                fontSize = 13.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = palette.accent,
                                modifier = Modifier.weight(1f)
                            )
                            Icon(
                                if (showLrFaq) Icons.Default.ExpandLess else Icons.Default.ExpandMore,
                                contentDescription = null,
                                tint = palette.accent
                            )
                        }

                        if (showLrFaq) {
                            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                                Text(
                                    """
                                    1. Acesse developer.adobe.com/console e faça login com sua conta Adobe Creative Cloud.
                                    2. Crie um projeto → "+ Add API" → selecione "Lightroom Services".
                                    3. Configure o Redirect URI na credencial OAuth:
                                       • Default Redirect URI: https://garfnadeck.github.io/canondrop/lightroom-callback.html
                                       • Redirect URI Pattern: https://garfnadeck\.github\.io/canondrop/lightroom-callback\.html
                                    4. Copie o Client ID (API Key) gerado e cole no campo acima.
                                    5. Toque em "Conectar Conta Adobe". As fotos sobem direto para seu catálogo (Lightroom Mobile, Web e Classic Sync).
                                    """.trimIndent(),
                                    fontSize = 12.sp,
                                    color = palette.textSecondary,
                                    lineHeight = 18.sp
                                )

                                OutlinedButton(
                                    onClick = {
                                        runCatching {
                                            context.startActivity(
                                                Intent(Intent.ACTION_VIEW, Uri.parse("https://developer.adobe.com/console"))
                                            )
                                        }
                                    },
                                    modifier = Modifier.fillMaxWidth()
                                ) {
                                    Text("Abrir Adobe Developer Console")
                                }
                            }
                        }
                    }
                }

                SettingsTab.THEME -> {
                    SettingsSection("Aparência do CanonDrop") {
                        Text(
                            "Troque o tema em tempo real. Use L-Series OLED em estúdio ou Daylight Field para fotografar sob sol forte.",
                            fontSize = 12.sp,
                            color = palette.textSecondary
                        )

                        AppTheme.entries.forEach { option ->
                            val optPalette = paletteFor(option)
                            val isSelected = s.appTheme == option
                            Surface(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(14.dp))
                                    .clickable { repository.settings.update { it.copy(appTheme = option) } },
                                shape = RoundedCornerShape(14.dp),
                                color = StudioCardElevated,
                                border = BorderStroke(if (isSelected) 2.dp else 1.dp, if (isSelected) optPalette.accent else StudioBorder)
                            ) {
                                Column(
                                    modifier = Modifier.padding(14.dp),
                                    verticalArrangement = Arrangement.spacedBy(10.dp)
                                ) {
                                    Row(verticalAlignment = Alignment.CenterVertically) {
                                        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                                Text(option.title, fontWeight = FontWeight.Bold, fontSize = 14.sp)
                                                Surface(
                                                    shape = RoundedCornerShape(50),
                                                    color = optPalette.accent.copy(alpha = 0.2f)
                                                ) {
                                                    Text(
                                                        option.badge,
                                                        fontSize = 10.sp,
                                                        fontWeight = FontWeight.Bold,
                                                        color = optPalette.accent,
                                                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp)
                                                    )
                                                }
                                            }
                                            Text(option.subtitle, fontSize = 12.sp, color = palette.textSecondary)
                                        }
                                        Icon(
                                            if (isSelected) Icons.Default.CheckCircle else Icons.Default.RadioButtonUnchecked,
                                            contentDescription = null,
                                            tint = if (isSelected) optPalette.accent else palette.textSecondary
                                        )
                                    }

                                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                                        listOf(optPalette.background, optPalette.card, optPalette.accent, StatusGreen).forEach { swatch ->
                                            Box(
                                                modifier = Modifier
                                                    .size(22.dp)
                                                    .clip(CircleShape)
                                                    .background(swatch)
                                                    .border(1.dp, Color.Gray.copy(alpha = 0.4f), CircleShape)
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                SettingsTab.OTA -> {
                    SettingsSection("Atualizações OTA (Sem Cabo USB)") {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Column(modifier = Modifier.weight(1f)) {
                                Text("CanonDrop v${otaState.currentVersion}", fontWeight = FontWeight.Bold, fontSize = 16.sp)
                                Text(
                                    "github.com/${OtaUpdateManager.GITHUB_REPO}",
                                    fontSize = 11.sp,
                                    fontFamily = FontFamily.Monospace,
                                    color = palette.textSecondary
                                )
                            }
                            if (otaState.hasUpdate) {
                                Surface(shape = RoundedCornerShape(50), color = StatusGreen.copy(alpha = 0.2f)) {
                                    Text(
                                        "NOVA VERSÃO",
                                        fontSize = 10.sp,
                                        fontWeight = FontWeight.Bold,
                                        color = StatusGreen,
                                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp)
                                    )
                                }
                            }
                        }

                        Text(
                            otaState.statusMessage,
                            fontSize = 13.sp,
                            color = if (otaState.hasUpdate) StatusGreen else palette.textSecondary
                        )

                        if (otaState.errorMessage != null) {
                            Text(otaState.errorMessage!!, fontSize = 12.sp, color = StatusOrange)
                        }

                        if (otaState.isDownloading) {
                            LinearProgressIndicator(
                                progress = { otaState.downloadProgress },
                                modifier = Modifier.fillMaxWidth().height(8.dp).clip(RoundedCornerShape(4.dp)),
                                color = palette.accent
                            )
                            Text(
                                "Baixando APK... ${(otaState.downloadProgress * 100).toInt()}%",
                                fontSize = 12.sp,
                                fontFamily = FontFamily.Monospace
                            )
                        }

                        Button(
                            onClick = { repository.otaUpdater.checkForUpdates() },
                            enabled = !otaState.isChecking && !otaState.isDownloading,
                            colors = ButtonDefaults.buttonColors(containerColor = palette.accent, contentColor = palette.onAccent),
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Text(if (otaState.isChecking) "Consultando GitHub..." else "Verificar Atualizações Agora")
                        }
                    }

                    val rel = otaState.latestRelease
                    if (rel != null) {
                        SettingsSection("Último Release: ${rel.title} (${rel.tagName})") {
                            if (rel.notes.isNotBlank()) {
                                Text(rel.notes, fontSize = 12.sp, color = palette.textSecondary, lineHeight = 18.sp)
                            }
                            Row(horizontalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.fillMaxWidth()) {
                                if (rel.apkDownloadUrl != null) {
                                    Button(
                                        onClick = { repository.otaUpdater.downloadAndInstallApk(context) },
                                        enabled = !otaState.isDownloading,
                                        colors = ButtonDefaults.buttonColors(containerColor = StatusGreen, contentColor = Color.Black),
                                        modifier = Modifier.weight(1f)
                                    ) {
                                        Text(
                                            if (otaState.hasUpdate) "Baixar e Atualizar via Wi-Fi"
                                            else "Reinstalar APK (${rel.tagName})",
                                            fontWeight = FontWeight.Bold
                                        )
                                    }
                                }
                                if (rel.htmlUrl != null) {
                                    OutlinedButton(onClick = {
                                        runCatching {
                                            context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(rel.htmlUrl)))
                                        }
                                    }) {
                                        Text("GitHub")
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun SettingsSection(title: String, content: @Composable () -> Unit) {
    Card(
        modifier = Modifier.fillMaxWidth(),
        colors = CardDefaults.cardColors(containerColor = StudioCard),
        shape = RoundedCornerShape(18.dp),
        border = BorderStroke(1.dp, StudioBorder)
    ) {
        Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(title, fontWeight = FontWeight.Bold, fontSize = 16.sp, color = MaterialTheme.colorScheme.onSurface)
            content()
        }
    }
}

@Composable
private fun ToggleRow(label: String, checked: Boolean, onCheckedChange: (Boolean) -> Unit) {
    Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(label, fontSize = 13.sp, modifier = Modifier.weight(1f))
        Switch(checked = checked, onCheckedChange = onCheckedChange)
    }
}
