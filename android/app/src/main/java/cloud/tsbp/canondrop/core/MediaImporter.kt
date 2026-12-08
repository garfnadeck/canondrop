package cloud.tsbp.canondrop.core

import android.content.ContentValues
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.location.Location
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import androidx.documentfile.provider.DocumentFile
import androidx.exifinterface.media.ExifInterface
import cloud.tsbp.canondrop.data.RawDestination
import cloud.tsbp.canondrop.data.SaveDestination
import cloud.tsbp.canondrop.data.SettingsState
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.UUID

enum class MediaFormat(val label: String) {
    JPEG("JPG"),
    HEIF("HEIF"),
    RAW("RAW"),
    VIDEO("VIDEO"),
    OTHER("ARQ");

    val isVideo: Boolean get() = this == VIDEO

    companion object {
        fun detect(filename: String): MediaFormat {
            return when (filename.substringAfterLast('.', "").lowercase()) {
                "jpg", "jpeg" -> JPEG
                "hif", "heif", "heic" -> HEIF
                "cr3", "cr2", "crw", "dng", "raw" -> RAW
                "mp4", "mov", "m4v", "crm" -> VIDEO
                else -> OTHER
            }
        }
    }
}

enum class CurationFlag {
    NONE,
    FAVORITE,
    REJECTED
}

data class TransferredItem(
    val id: String = UUID.randomUUID().toString(),
    val filename: String,
    val format: MediaFormat,
    val byteCount: Long,
    val durationSeconds: Double,
    val timestampMs: Long = System.currentTimeMillis(),
    val destinationLabel: String,
    val localFilePath: String?,
    val previewImagePath: String?,
    val mediaStoreUri: String?,
    val queuedForGoogleDrive: Boolean = false,
    val uploadedToGoogleDrive: Boolean = false,
    val queuedForLightroom: Boolean = false,
    val uploadedToLightroom: Boolean = false,
    val hadGeotag: Boolean = false,
    val curationFlag: CurationFlag = CurationFlag.NONE,
    val pendingApprovalForCloud: Boolean = false,
    val latitude: Double? = null,
    val longitude: Double? = null,
    val altitude: Double? = null,
    val errorMessage: String? = null
) {
    val speedMBps: Double
        get() = if (durationSeconds > 0) (byteCount / 1_048_576.0) / durationSeconds else 0.0
    val formattedSize: String get() = FtpServer.formatBytes(byteCount)
}

class MediaImporter(private val context: Context) {
    private val thumbDir = File(context.cacheDir, "Thumbnails").apply { mkdirs() }
    private val localMediaDir = File(context.filesDir, "CanonR5II").apply { mkdirs() }

    suspend fun importFile(
        completed: FtpCompletedFile,
        settings: SettingsState,
        location: Location? = null,
        onLog: ((String) -> Unit)? = null,
        enqueueToDrive: suspend (File, String, Long) -> File?,
        enqueueToLightroom: suspend (File, String, Long, Location?) -> File?
    ): TransferredItem = withContext(Dispatchers.IO) {
        val format = MediaFormat.detect(completed.filename)

        // Losslessly inject EXIF GPS (JPEG/HEIF) or in-place XMP GPS (Canon .CR3) BEFORE saving or cloud upload
        var hadGeotag = false
        if (settings.geotagPhotos && location != null) {
            val stamped = Cr3GpsInjector.injectGps(completed.tempFile, format, location)
            hadGeotag = stamped
            if (stamped) {
                onLog?.invoke("GPS gravado em ${completed.filename} (${"%.5f".format(Locale.US, location.latitude)}, ${"%.5f".format(Locale.US, location.longitude)})")
            }
        }

        val effectiveByteCount = completed.tempFile.length().takeIf { it > 0L } ?: completed.byteCount
        val previewPath = generatePreview(completed.tempFile, format)

        var localFilePath: String? = null
        var mediaStoreUri: String? = null
        var queuedDrive = false
        var queuedLr = false
        var pendingApproval = false
        val labels = mutableListOf<String>()
        var errorMsg: String? = null

        if (format == MediaFormat.RAW && settings.rawDestination != RawDestination.FOLLOW_GENERAL) {
            when (settings.rawDestination) {
                RawDestination.GOOGLE_DRIVE -> {
                    if (settings.curationApprovalBeforeCloud) {
                        localFilePath = copyToLocalAppFolder(completed.tempFile, completed.filename, "PendingApproval").absolutePath
                        pendingApproval = true
                        labels.add("Aguardando ★ (Drive)")
                    } else {
                        val queued = enqueueToDrive(completed.tempFile, completed.filename, effectiveByteCount)
                        if (queued != null) {
                            localFilePath = queued.absolutePath
                            queuedDrive = true
                            labels.add("Google Drive")
                        } else {
                            errorMsg = "Falha ao enfileirar no Google Drive"
                        }
                    }
                }
                RawDestination.ADOBE_LIGHTROOM -> {
                    if (settings.curationApprovalBeforeCloud) {
                        localFilePath = copyToLocalAppFolder(completed.tempFile, completed.filename, "PendingApproval").absolutePath
                        pendingApproval = true
                        labels.add("Aguardando ★ (Lightroom)")
                    } else {
                        val queued = enqueueToLightroom(completed.tempFile, completed.filename, effectiveByteCount, location)
                        if (queued != null) {
                            localFilePath = queued.absolutePath
                            queuedLr = true
                            labels.add("Adobe Lightroom")
                        } else {
                            errorMsg = "Falha ao enfileirar no Adobe Lightroom"
                        }
                    }
                }
                RawDestination.EXTERNAL_FOLDER -> {
                    val treeUriStr = settings.externalTreeUri
                    if (!treeUriStr.isNullOrBlank()) {
                        runCatching {
                            saveToSafFolder(completed.tempFile, completed.filename, Uri.parse(treeUriStr), settings.googleDriveOrganizeByDate)
                        }.onSuccess {
                            labels.add(settings.externalTreeLabel ?: "Pasta/microSD")
                        }.onFailure { err ->
                            errorMsg = "Pasta/microSD: ${err.message}"
                            localFilePath = copyToLocalAppFolder(completed.tempFile, completed.filename, "RAW").absolutePath
                            labels.add("Pasta Local")
                        }
                    } else {
                        errorMsg = "Nenhuma pasta/microSD selecionada. Salvo localmente."
                        localFilePath = copyToLocalAppFolder(completed.tempFile, completed.filename, "RAW").absolutePath
                        labels.add("Pasta Local")
                    }
                }
                RawDestination.LOCAL_QUEUE -> {
                    localFilePath = copyToLocalAppFolder(completed.tempFile, completed.filename, "LightroomQueue").absolutePath
                    labels.add("Fila Lightroom")
                }
                RawDestination.FOLLOW_GENERAL -> Unit
            }
        } else {
            // Standard JPEG / HEIF / Video flow
            val saveGallery = settings.destination == SaveDestination.GALLERY_ONLY || settings.destination == SaveDestination.BOTH
            val saveLocal = settings.destination == SaveDestination.FILES_ONLY || settings.destination == SaveDestination.BOTH

            if (saveGallery) {
                runCatching {
                    saveToMediaStore(completed.tempFile, completed.filename, format, settings.albumName)
                }.onSuccess { uri ->
                    mediaStoreUri = uri.toString()
                    labels.add("Galeria (${settings.albumName})")
                }.onFailure { err ->
                    errorMsg = "Galeria: ${err.message}"
                    localFilePath = copyToLocalAppFolder(completed.tempFile, completed.filename, "Fotos").absolutePath
                    labels.add("Pasta Local")
                }
            }

            if (saveLocal) {
                val treeUriStr = settings.externalTreeUri
                if (!treeUriStr.isNullOrBlank()) {
                    runCatching {
                        saveToSafFolder(completed.tempFile, completed.filename, Uri.parse(treeUriStr), settings.googleDriveOrganizeByDate)
                    }.onSuccess {
                        labels.add(settings.externalTreeLabel ?: "Pasta/microSD")
                    }.onFailure {
                        localFilePath = copyToLocalAppFolder(completed.tempFile, completed.filename, "Fotos").absolutePath
                        labels.add("Pasta Local")
                    }
                } else {
                    localFilePath = copyToLocalAppFolder(completed.tempFile, completed.filename, "Fotos").absolutePath
                    labels.add("Pasta Local")
                }
            }

            if (settings.googleDriveSyncAllFormats) {
                if (settings.curationApprovalBeforeCloud) {
                    if (localFilePath == null) {
                        localFilePath = copyToLocalAppFolder(completed.tempFile, completed.filename, "PendingApproval").absolutePath
                    }
                    pendingApproval = true
                    labels.add("Aguardando ★ (Drive)")
                } else {
                    val queued = enqueueToDrive(completed.tempFile, completed.filename, effectiveByteCount)
                    if (queued != null) {
                        queuedDrive = true
                        labels.add("Google Drive")
                    }
                }
            }

            if (settings.lightroomSyncAllFormats) {
                if (settings.curationApprovalBeforeCloud) {
                    if (localFilePath == null) {
                        localFilePath = copyToLocalAppFolder(completed.tempFile, completed.filename, "PendingApproval").absolutePath
                    }
                    pendingApproval = true
                    labels.add("Aguardando ★ (Lightroom)")
                } else {
                    val queued = enqueueToLightroom(completed.tempFile, completed.filename, effectiveByteCount, location)
                    if (queued != null) {
                        queuedLr = true
                        labels.add("Adobe Lightroom")
                    }
                }
            }
        }

        completed.tempFile.delete()

        TransferredItem(
            filename = completed.filename,
            format = format,
            byteCount = effectiveByteCount,
            durationSeconds = completed.durationSeconds,
            destinationLabel = labels.ifEmpty { listOf("Pasta Local") }.joinToString(" + "),
            localFilePath = localFilePath,
            previewImagePath = previewPath,
            mediaStoreUri = mediaStoreUri,
            queuedForGoogleDrive = queuedDrive,
            queuedForLightroom = queuedLr,
            hadGeotag = hadGeotag,
            pendingApprovalForCloud = pendingApproval,
            latitude = location?.latitude,
            longitude = location?.longitude,
            altitude = location?.takeIf { it.hasAltitude() }?.altitude,
            errorMessage = errorMsg
        )
    }

    private fun saveToMediaStore(file: File, filename: String, format: MediaFormat, albumName: String): Uri {
        val resolver = context.contentResolver
        val safeAlbum = albumName.trim().ifEmpty { "CanonDrop" }
        val mime = mimeTypeFor(filename)

        val collection = when {
            format.isVideo -> MediaStore.Video.Media.EXTERNAL_CONTENT_URI
            format == MediaFormat.JPEG || format == MediaFormat.HEIF -> MediaStore.Images.Media.EXTERNAL_CONTENT_URI
            else -> MediaStore.Files.getContentUri("external")
        }

        val relativeBase = when {
            format.isVideo -> Environment.DIRECTORY_MOVIES
            else -> Environment.DIRECTORY_PICTURES
        }

        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, filename)
            put(MediaStore.MediaColumns.MIME_TYPE, mime)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                put(MediaStore.MediaColumns.RELATIVE_PATH, "$relativeBase/$safeAlbum")
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
        }

        val uri = resolver.insert(collection, values)
            ?: throw IllegalStateException("Não foi possível criar item no MediaStore")

        resolver.openOutputStream(uri)?.use { out ->
            FileInputStream(file).use { input ->
                input.copyTo(out, bufferSize = 131_072)
            }
        } ?: throw IllegalStateException("Não foi possível abrir OutputStream do MediaStore")

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val done = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
            resolver.update(uri, done, null, null)
        }
        return uri
    }

    private fun saveToSafFolder(file: File, filename: String, treeUri: Uri, byDate: Boolean) {
        val root = DocumentFile.fromTreeUri(context, treeUri)
            ?: throw IllegalStateException("Pasta SAF inacessível")
        var targetDir = root
        if (byDate) {
            val dateStr = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(Date())
            targetDir = root.findFile(dateStr)?.takeIf { it.isDirectory }
                ?: root.createDirectory(dateStr)
                ?: root
        }
        val mime = mimeTypeFor(filename)
        val doc = targetDir.createFile(mime, filename)
            ?: throw IllegalStateException("Falha ao criar arquivo na pasta externa")
        context.contentResolver.openOutputStream(doc.uri)?.use { out ->
            FileInputStream(file).use { input ->
                input.copyTo(out, bufferSize = 131_072)
            }
        } ?: throw IllegalStateException("Falha ao gravar arquivo SAF")
    }

    private fun copyToLocalAppFolder(file: File, filename: String, subfolder: String): File {
        val dateStr = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(Date())
        val dir = File(File(localMediaDir, subfolder), dateStr).apply { mkdirs() }
        var target = File(dir, filename)
        var counter = 1
        val stem = filename.substringBeforeLast('.', filename)
        val ext = filename.substringAfterLast('.', "")
        while (target.exists()) {
            target = File(dir, if (ext.isEmpty()) "${stem}_$counter" else "${stem}_$counter.$ext")
            counter++
        }
        file.copyTo(target, overwrite = true)
        return target
    }

    /**
     * Generates a high-quality preview JPEG (up to 1600px) so the Galaxy Tab S9 Ultra's 14.6" AMOLED
     * screen can display razor-sharp instant Tether Review even for JPEG, HEIF, Video, and CR3 RAW!
     */
    private fun generatePreview(file: File, format: MediaFormat): String? {
        return runCatching {
            val bitmap: Bitmap? = when {
                format.isVideo -> {
                    val mmr = MediaMetadataRetriever()
                    try {
                        mmr.setDataSource(file.absolutePath)
                        mmr.getFrameAtTime(0)
                    } finally {
                        mmr.release()
                    }
                }
                format == MediaFormat.RAW -> extractEmbeddedJpegFromCr3OrDecode(file)
                else -> decodeScaledBitmap(file, maxDim = 1600)
            }
            if (bitmap != null) {
                val outFile = File(thumbDir, "${UUID.randomUUID()}.jpg")
                FileOutputStream(outFile).use { fos ->
                    bitmap.compress(Bitmap.CompressFormat.JPEG, 88, fos)
                }
                bitmap.recycle()
                outFile.absolutePath
            } else null
        }.getOrNull()
    }

    private fun decodeScaledBitmap(file: File, maxDim: Int): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.absolutePath, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null

        var sample = 1
        while (bounds.outWidth / sample > maxDim * 2 || bounds.outHeight / sample > maxDim * 2) {
            sample *= 2
        }
        val opts = BitmapFactory.Options().apply { inSampleSize = sample }
        val raw = BitmapFactory.decodeFile(file.absolutePath, opts) ?: return null
        return applyExifOrientation(file, raw)
    }

    /**
     * Canon CR3 files embed a full-size JPEG preview (PRVW box) inside the ISO-BMFF container!
     * Scanning for the largest embedded JPEG SOI..EOI gives instant razor-sharp RAW previews on Android!
     */
    private fun extractEmbeddedJpegFromCr3OrDecode(file: File): Bitmap? {
        // First try Android's native decoder (works on some Samsung/Android 14+ devices)
        decodeScaledBitmap(file, 1600)?.let { return it }

        // Scan first 6 MB of CR3 for embedded JPEG preview (SOI = FF D8 FF, EOI = FF D9)
        val scanLimit = minOf(file.length().toInt(), 6 * 1024 * 1024)
        val bytes = ByteArray(scanLimit)
        FileInputStream(file).use { it.read(bytes) }

        var bestStart = -1
        var bestLength = 0
        var i = 0
        while (i < bytes.size - 4) {
            if (bytes[i] == 0xFF.toByte() && bytes[i + 1] == 0xD8.toByte() && bytes[i + 2] == 0xFF.toByte()) {
                // Find matching EOI
                var j = i + 3
                while (j < bytes.size - 1) {
                    if (bytes[j] == 0xFF.toByte() && bytes[j + 1] == 0xD9.toByte()) {
                        val len = (j + 2) - i
                        if (len > bestLength && len > 20_000) {
                            bestStart = i
                            bestLength = len
                        }
                        i = j + 2
                        break
                    }
                    j++
                }
                if (j >= bytes.size - 1) break
            } else {
                i++
            }
        }

        if (bestStart >= 0 && bestLength > 20_000) {
            val opts = BitmapFactory.Options().apply { inSampleSize = 1 }
            return BitmapFactory.decodeByteArray(bytes, bestStart, bestLength, opts)
        }
        return null
    }

    private fun applyExifOrientation(file: File, bitmap: Bitmap): Bitmap {
        val orientation = runCatching {
            ExifInterface(file.absolutePath).getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL
            )
        }.getOrDefault(ExifInterface.ORIENTATION_NORMAL)

        val degrees = when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> 90f
            ExifInterface.ORIENTATION_ROTATE_180 -> 180f
            ExifInterface.ORIENTATION_ROTATE_270 -> 270f
            else -> return bitmap
        }
        val matrix = Matrix().apply { postRotate(degrees) }
        val rotated = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
        if (rotated != bitmap) bitmap.recycle()
        return rotated
    }

    companion object {
        fun mimeTypeFor(filename: String): String {
            return when (filename.substringAfterLast('.', "").lowercase()) {
                "jpg", "jpeg" -> "image/jpeg"
                "hif", "heif", "heic" -> "image/heif"
                "cr3" -> "image/x-canon-cr3"
                "dng" -> "image/x-adobe-dng"
                "mp4" -> "video/mp4"
                "mov" -> "video/quicktime"
                else -> "application/octet-stream"
            }
        }
    }
}
