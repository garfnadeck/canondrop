package cloud.tsbp.canondrop.ui

import android.content.Intent
import android.graphics.BitmapFactory
import android.util.LruCache
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.CloudDone
import androidx.compose.material.icons.filled.CloudUpload
import androidx.compose.material.icons.filled.DeleteOutline
import androidx.compose.material.icons.filled.LocationOn
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.StarOutline
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.FileProvider
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import cloud.tsbp.canondrop.core.CurationFlag
import cloud.tsbp.canondrop.core.MediaFormat
import cloud.tsbp.canondrop.core.TransferRepository
import cloud.tsbp.canondrop.core.TransferredItem
import cloud.tsbp.canondrop.ui.theme.CanonRed
import cloud.tsbp.canondrop.ui.theme.StatusCyan
import cloud.tsbp.canondrop.ui.theme.StatusGreen
import cloud.tsbp.canondrop.ui.theme.StatusOrange
import cloud.tsbp.canondrop.ui.theme.StudioCard
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File

/**
 * Memory-bounded LRU cache of downsampled grid thumbnails so scrolling through
 * hundreds of received photos stays locked at 120Hz with zero main-thread jank.
 */
private object GalleryThumbnailCache {
    private val cache = object : LruCache<String, ImageBitmap>(48 * 1024) {
        override fun sizeOf(key: String, value: ImageBitmap): Int {
            // Size in KB (width * height * 4 bytes / 1024)
            return ((value.width.toLong() * value.height.toLong() * 4L) / 1024L).toInt().coerceAtLeast(1)
        }
    }

    fun get(path: String): ImageBitmap? = cache.get(path)

    fun put(path: String, bitmap: ImageBitmap) {
        cache.put(path, bitmap)
    }

    fun decodeDownsampled(path: String, maxDim: Int): ImageBitmap? {
        return runCatching {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(path, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null

            var sample = 1
            val largest = maxOf(bounds.outWidth, bounds.outHeight)
            while (largest / sample > maxDim * 2) {
                sample *= 2
            }

            val opts = BitmapFactory.Options().apply {
                inSampleSize = sample
                inPreferredConfig = android.graphics.Bitmap.Config.RGB_565
            }
            BitmapFactory.decodeFile(path, opts)?.asImageBitmap()
        }.getOrNull()
    }
}

private enum class GalleryFilter(val label: String) {
    ALL("Todas"),
    FAVORITES("★ Favoritas"),
    RAW("RAW"),
    JPEG("JPG / HEIF"),
    REJECTED("✕ Rejeitadas")
}

@Composable
fun GalleryScreen(repository: TransferRepository) {
    val uiState by repository.uiState.collectAsStateWithLifecycle()
    val context = LocalContext.current
    var selectedItemId by remember { mutableStateOf<String?>(null) }
    var activeFilter by remember { mutableStateOf(GalleryFilter.ALL) }

    val selectedItem = remember(selectedItemId, uiState.items) {
        selectedItemId?.let { id -> uiState.items.firstOrNull { it.id == id } }
    }

    if (selectedItem != null) {
        TetherPhotoViewerDialog(
            item = selectedItem,
            onDismiss = { selectedItemId = null },
            onSetFlag = { flag -> repository.setCurationFlag(selectedItem.id, flag) }
        )
    }

    val filteredItems = remember(uiState.items, activeFilter) {
        when (activeFilter) {
            GalleryFilter.ALL -> uiState.items.filter { it.curationFlag != CurationFlag.REJECTED }
            GalleryFilter.FAVORITES -> uiState.items.filter { it.curationFlag == CurationFlag.FAVORITE }
            GalleryFilter.RAW -> uiState.items.filter { it.format == MediaFormat.RAW }
            GalleryFilter.JPEG -> uiState.items.filter { it.format == MediaFormat.JPEG || it.format == MediaFormat.HEIF }
            GalleryFilter.REJECTED -> uiState.items.filter { it.curationFlag == CurationFlag.REJECTED }
        }
    }

    val favCount = remember(uiState.items) { uiState.items.count { it.curationFlag == CurationFlag.FAVORITE } }
    val favFiles = remember(uiState.items) { repository.shareableFavoriteFiles() }
    val rawFiles = remember(uiState.items) { repository.shareableLocalRawFiles() }

    Column(modifier = Modifier.fillMaxSize().padding(18.dp)) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(bottom = 10.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                "Recebidas (${uiState.items.size})",
                fontSize = 22.sp,
                fontWeight = FontWeight.Bold,
                modifier = Modifier.weight(1f)
            )
            if (favFiles.isNotEmpty()) {
                Button(
                    onClick = { shareFiles(context, favFiles) },
                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFFFFC107), contentColor = Color.Black)
                ) {
                    Icon(Icons.Default.Star, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(4.dp))
                    Text("${favFiles.size}", fontWeight = FontWeight.Bold)
                }
                Spacer(Modifier.width(6.dp))
            }
            if (rawFiles.isNotEmpty()) {
                Button(
                    onClick = { shareFiles(context, rawFiles) },
                    colors = ButtonDefaults.buttonColors(containerColor = CanonRed)
                ) {
                    Icon(Icons.Default.Share, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(4.dp))
                    Text("${rawFiles.size} RAW")
                }
                Spacer(Modifier.width(6.dp))
            }
            if (uiState.items.isNotEmpty()) {
                OutlinedButton(onClick = { repository.clearHistory() }) {
                    Icon(Icons.Default.DeleteOutline, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(4.dp))
                    Text("Limpar")
                }
            }
        }

        if (uiState.items.isNotEmpty()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(bottom = 12.dp)
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                GalleryFilter.entries.forEach { f ->
                    val label = if (f == GalleryFilter.FAVORITES && favCount > 0) "★ Favoritas ($favCount)" else f.label
                    FilterChip(
                        selected = activeFilter == f,
                        onClick = { activeFilter = f },
                        label = { Text(label, fontSize = 12.sp) }
                    )
                }
            }
        }

        if (filteredItems.isEmpty()) {
            Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Text(
                    if (uiState.items.isEmpty())
                        "As fotos recebidas da sua câmera Canon aparecerão aqui com zoom 8x e curadoria ★ para conferência de foco."
                    else
                        "Nenhuma foto neste filtro (${activeFilter.label}).",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    fontSize = 14.sp
                )
            }
        } else {
            LazyVerticalGrid(
                columns = GridCells.Adaptive(minSize = 148.dp),
                contentPadding = PaddingValues(bottom = 24.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                items(
                    items = filteredItems,
                    key = { it.id },
                    contentType = { "photo_tile" }
                ) { item ->
                    GalleryPhotoTile(
                        item = item,
                        onClick = { selectedItemId = item.id },
                        onToggleFavorite = { repository.setCurationFlag(item.id, CurationFlag.FAVORITE) }
                    )
                }
            }
        }
    }
}

@Composable
private fun GalleryPhotoTile(
    item: TransferredItem,
    onClick: () -> Unit,
    onToggleFavorite: () -> Unit
) {
    val path = item.previewImagePath
    val cachedInitial = remember(path) { path?.let { GalleryThumbnailCache.get(it) } }
    val thumb by produceState(initialValue = cachedInitial, key1 = path) {
        if (value == null && path != null) {
            val decoded = withContext(Dispatchers.IO) {
                GalleryThumbnailCache.decodeDownsampled(path, maxDim = 420)
            }
            if (decoded != null) {
                GalleryThumbnailCache.put(path, decoded)
                value = decoded
            }
        }
    }

    val isFav = item.curationFlag == CurationFlag.FAVORITE
    val isRej = item.curationFlag == CurationFlag.REJECTED

    Box(
        modifier = Modifier
            .aspectRatio(1.35f)
            .clip(RoundedCornerShape(12.dp))
            .background(StudioCard)
            .clickable(onClick = onClick)
    ) {
        if (thumb != null) {
            Image(
                bitmap = thumb!!,
                contentDescription = item.filename,
                contentScale = ContentScale.Crop,
                alpha = if (isRej) 0.4f else 1f,
                modifier = Modifier.fillMaxSize()
            )
        }

        // Top-right quick favorite / rejected badge
        Row(
            modifier = Modifier
                .align(Alignment.TopEnd)
                .padding(6.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            if (isRej) {
                Surface(shape = CircleShape, color = CanonRed.copy(alpha = 0.85f)) {
                    Icon(Icons.Default.Close, contentDescription = "Rejeitada", tint = Color.White, modifier = Modifier.padding(4.dp).size(14.dp))
                }
            }
            Surface(
                shape = CircleShape,
                color = if (isFav) Color(0xFFFFC107) else Color.Black.copy(alpha = 0.5f),
                modifier = Modifier
                    .clip(CircleShape)
                    .clickable(onClick = onToggleFavorite)
            ) {
                Icon(
                    if (isFav) Icons.Default.Star else Icons.Default.StarOutline,
                    contentDescription = "Favoritar",
                    tint = if (isFav) Color.Black else Color.White,
                    modifier = Modifier.padding(4.dp).size(15.dp)
                )
            }
        }

        Row(
            modifier = Modifier
                .align(Alignment.BottomStart)
                .fillMaxWidth()
                .background(Color.Black.copy(alpha = 0.72f))
                .padding(horizontal = 8.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            FormatChip(item.format)
            Spacer(Modifier.width(6.dp))
            Text(
                item.filename,
                fontSize = 11.sp,
                color = Color.White,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
            if (item.hadGeotag) {
                Icon(
                    Icons.Default.LocationOn,
                    contentDescription = "GPS",
                    tint = StatusGreen,
                    modifier = Modifier.size(13.dp)
                )
                Spacer(Modifier.width(3.dp))
            }
            if (item.queuedForLightroom) {
                Icon(
                    if (item.uploadedToLightroom) Icons.Default.CloudDone else Icons.Default.CloudUpload,
                    contentDescription = null,
                    tint = if (item.uploadedToLightroom) StatusCyan else StatusOrange,
                    modifier = Modifier.size(15.dp)
                )
            } else if (item.queuedForGoogleDrive) {
                Icon(
                    if (item.uploadedToGoogleDrive) Icons.Default.CloudDone else Icons.Default.CloudUpload,
                    contentDescription = null,
                    tint = if (item.uploadedToGoogleDrive) StatusGreen else StatusCyan,
                    modifier = Modifier.size(15.dp)
                )
            }
        }
    }
}

@Composable
fun TetherPhotoViewerDialog(
    item: TransferredItem,
    onDismiss: () -> Unit,
    onSetFlag: ((CurationFlag) -> Unit)? = null
) {
    val context = LocalContext.current
    val path = item.previewImagePath
    val fullBitmap by produceState<ImageBitmap?>(initialValue = null, key1 = path) {
        if (path != null) {
            value = withContext(Dispatchers.IO) {
                runCatching { BitmapFactory.decodeFile(path)?.asImageBitmap() }.getOrNull()
            }
        }
    }
    var scale by remember { mutableFloatStateOf(1f) }
    var offset by remember { mutableStateOf(Offset.Zero) }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Box(modifier = Modifier.fillMaxSize().background(Color.Black)) {
            if (fullBitmap != null) {
                Image(
                    bitmap = fullBitmap!!,
                    contentDescription = item.filename,
                    contentScale = ContentScale.Fit,
                    modifier = Modifier
                        .fillMaxSize()
                        .pointerInput(Unit) {
                            detectTapGestures(
                                onDoubleTap = {
                                    if (scale > 1.2f) {
                                        scale = 1f
                                        offset = Offset.Zero
                                    } else {
                                        scale = 3.5f
                                    }
                                }
                            )
                        }
                        .pointerInput(Unit) {
                            detectTransformGestures { _, pan, zoom, _ ->
                                val nextScale = (scale * zoom).coerceIn(1f, 8f)
                                scale = nextScale
                                offset = if (nextScale > 1f) offset + pan else Offset.Zero
                            }
                        }
                        .graphicsLayer {
                            scaleX = scale
                            scaleY = scale
                            translationX = offset.x
                            translationY = offset.y
                        }
                )
            } else {
                CircularProgressIndicator(color = Color.White, modifier = Modifier.align(Alignment.Center))
            }

            // Top Info Bar
            Row(
                modifier = Modifier
                    .align(Alignment.TopStart)
                    .fillMaxWidth()
                    .background(Color.Black.copy(alpha = 0.65f))
                    .padding(horizontal = 16.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                FormatChip(item.format)
                Spacer(Modifier.width(10.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text(item.filename, fontWeight = FontWeight.Bold, fontSize = 15.sp, color = Color.White)
                    Text(
                        "${item.formattedSize} • ${"%.1f".format(item.speedMBps)} MB/s • ${item.destinationLabel} • Zoom ${"%.1f".format(scale)}x",
                        fontSize = 12.sp,
                        color = Color(0xFFCCCCD4)
                    )
                }
                val shareFile = item.localFilePath?.let(::File)?.takeIf { it.exists() }
                if (shareFile != null) {
                    IconButton(onClick = { shareFiles(context, listOf(shareFile)) }) {
                        Icon(Icons.Default.Share, contentDescription = "Compartilhar", tint = Color.White)
                    }
                }
                IconButton(onClick = onDismiss) {
                    Icon(Icons.Default.Close, contentDescription = "Fechar", tint = Color.White)
                }
            }

            // Bottom Curation Action Bar (★ Favoritar / ✕ Rejeitar)
            if (onSetFlag != null) {
                val isFav = item.curationFlag == CurationFlag.FAVORITE
                val isRej = item.curationFlag == CurationFlag.REJECTED
                Row(
                    modifier = Modifier
                        .align(Alignment.BottomCenter)
                        .fillMaxWidth()
                        .background(Color.Black.copy(alpha = 0.72f))
                        .padding(horizontal = 20.dp, vertical = 14.dp),
                    horizontalArrangement = Arrangement.spacedBy(14.dp, Alignment.CenterHorizontally),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Button(
                        onClick = { onSetFlag(CurationFlag.FAVORITE) },
                        colors = ButtonDefaults.buttonColors(
                            containerColor = if (isFav) Color(0xFFFFC107) else Color(0xFF2A2A32),
                            contentColor = if (isFav) Color.Black else Color.White
                        )
                    ) {
                        Icon(if (isFav) Icons.Default.Star else Icons.Default.StarOutline, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(Modifier.width(6.dp))
                        Text(
                            if (isFav) "Favoritada ★"
                            else if (item.pendingApprovalForCloud) "Aprovar e Subir ★"
                            else "Favoritar",
                            fontWeight = FontWeight.Bold
                        )
                    }
                    Button(
                        onClick = { onSetFlag(CurationFlag.REJECTED) },
                        colors = ButtonDefaults.buttonColors(
                            containerColor = if (isRej) CanonRed else Color(0xFF2A2A32),
                            contentColor = Color.White
                        )
                    ) {
                        Icon(Icons.Default.Close, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(Modifier.width(6.dp))
                        Text(if (isRej) "Rejeitada" else "Rejeitar", fontWeight = FontWeight.SemiBold)
                    }
                }
            }
        }
    }
}

private fun shareFiles(context: android.content.Context, files: List<File>) {
    if (files.isEmpty()) return
    val uris = ArrayList<android.net.Uri>(files.map {
        FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", it)
    })
    val intent = if (uris.size == 1) {
        Intent(Intent.ACTION_SEND).apply {
            type = "*/*"
            putExtra(Intent.EXTRA_STREAM, uris.first())
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
    } else {
        Intent(Intent.ACTION_SEND_MULTIPLE).apply {
            type = "*/*"
            putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
    }
    context.startActivity(Intent.createChooser(intent, "Enviar RAW para Lightroom / Apps"))
}
