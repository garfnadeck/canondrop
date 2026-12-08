package cloud.tsbp.canondrop.core

import android.location.Location
import androidx.exifinterface.media.ExifInterface
import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.roundToLong

/**
 * Lossless GPS metadata injector for:
 * - JPEG / HEIF via AndroidX ExifInterface
 * - Canon CR3 (ISOBMFF) via in-place zero-offset-shift XMP UUID box (`be7acfcb-97a9-42e8-9c71-999491e3afac`)
 *   or in-place split of an existing top-level `free` box before `mdat`.
 *   Never shifts `moov`, `stco`, `co64`, or `mdat` byte offsets!
 */
object Cr3GpsInjector {
    private val XMP_UUID = byteArrayOf(
        0xBE.toByte(), 0x7A.toByte(), 0xCF.toByte(), 0xCB.toByte(),
        0x97.toByte(), 0xA9.toByte(), 0x42.toByte(), 0xE8.toByte(),
        0x9C.toByte(), 0x71.toByte(), 0x99.toByte(), 0x94.toByte(),
        0x91.toByte(), 0xE3.toByte(), 0xAF.toByte(), 0xAC.toByte()
    )

    fun injectGps(file: File, format: MediaFormat, location: Location): Boolean {
        return when (format) {
            MediaFormat.JPEG, MediaFormat.HEIF -> injectExifGps(file, location)
            MediaFormat.RAW -> {
                if (file.name.endsWith(".cr3", ignoreCase = true)) {
                    injectCr3XmpGps(file, location)
                } else {
                    false
                }
            }
            else -> false
        }
    }

    private fun injectExifGps(file: File, location: Location): Boolean {
        return runCatching {
            val exif = ExifInterface(file.absolutePath)
            // Preserve camera's own GPS if already stamped
            if (exif.latLong != null) return@runCatching true
            exif.setLatLong(location.latitude, location.longitude)
            if (location.hasAltitude()) {
                exif.setAltitude(location.altitude)
            }
            val tsDate = Date(if (location.time > 0) location.time else System.currentTimeMillis())
            val utcDate = SimpleDateFormat("yyyy:MM:dd", Locale.US).apply {
                timeZone = TimeZone.getTimeZone("UTC")
            }.format(tsDate)
            val utcTime = SimpleDateFormat("HH:mm:ss", Locale.US).apply {
                timeZone = TimeZone.getTimeZone("UTC")
            }.format(tsDate)
            exif.setAttribute(ExifInterface.TAG_GPS_DATESTAMP, utcDate)
            exif.setAttribute(ExifInterface.TAG_GPS_TIMESTAMP, utcTime)
            exif.saveAttributes()
            true
        }.getOrDefault(false)
    }

    /**
     * In-place XMP GPS injection into Canon .CR3 files without shifting ANY ISOBMFF offset.
     */
    fun injectCr3XmpGps(file: File, location: Location): Boolean {
        return runCatching {
            RandomAccessFile(file, "rw").use { raf ->
                val fileLen = raf.length()
                if (fileLen < 32) return@runCatching false

                // Verify ISOBMFF CR3 header: bytes 4..11 == "ftypcrx "
                val sig = ByteArray(12)
                raf.seek(0)
                raf.readFully(sig)
                val ftyp = String(sig, 4, 4, Charsets.US_ASCII)
                val brand = String(sig, 8, 4, Charsets.US_ASCII)
                if (ftyp != "ftyp" || !brand.startsWith("crx")) return@runCatching false

                var offset = 0L
                val maxHeaderScan = minOf(fileLen, 16L * 1024L * 1024L)
                var freeBoxOffset = -1L
                var freeBoxSize = 0L

                val headerBuf = ByteArray(16)
                val uuidBuf = ByteArray(16)

                while (offset + 8 <= maxHeaderScan) {
                    raf.seek(offset)
                    raf.readFully(headerBuf, 0, 8)
                    val bb = ByteBuffer.wrap(headerBuf).order(ByteOrder.BIG_ENDIAN)
                    val size32 = bb.int.toLong() and 0xFFFFFFFFL
                    val type = String(headerBuf, 4, 4, Charsets.US_ASCII)

                    val headerSize: Long
                    val boxSize: Long
                    when (size32) {
                        0L -> break
                        1L -> {
                            if (offset + 16 > fileLen) break
                            raf.readFully(headerBuf, 8, 8)
                            boxSize = ByteBuffer.wrap(headerBuf, 8, 8).order(ByteOrder.BIG_ENDIAN).long
                            headerSize = 16L
                        }
                        else -> {
                            boxSize = size32
                            headerSize = 8L
                        }
                    }

                    if (boxSize < headerSize || offset + boxSize > fileLen) break
                    if (type == "mdat") break // Never scan or shift past mdat

                    if (type == "uuid" && boxSize >= headerSize + 16L) {
                        raf.seek(offset + headerSize)
                        raf.readFully(uuidBuf)
                        if (uuidBuf.contentEquals(XMP_UUID)) {
                            val payloadOffset = offset + headerSize + 16L
                            val payloadLen = (boxSize - headerSize - 16L).toInt()
                            if (payloadLen in 64..(2 * 1024 * 1024)) {
                                val existingBytes = ByteArray(payloadLen)
                                raf.seek(payloadOffset)
                                raf.readFully(existingBytes)
                                val patched = patchExistingXmpPacket(existingBytes, location)
                                if (patched != null && patched.size == payloadLen) {
                                    raf.seek(payloadOffset)
                                    raf.write(patched)
                                    return@runCatching true
                                }
                            }
                            // Existing XMP box found (either already had GPS or no room)
                            return@runCatching false
                        }
                    } else if (type == "free" && freeBoxOffset < 0 && boxSize >= 1024L) {
                        freeBoxOffset = offset
                        freeBoxSize = boxSize
                    }

                    offset += boxSize
                }

                // Case 2: No existing XMP box before mdat — carve in-place from top-level `free` box
                if (freeBoxOffset >= 0 && freeBoxSize <= Int.MAX_VALUE) {
                    val xmpBytes = buildStandaloneXmpPacket(location).toByteArray(Charsets.UTF_8)
                    val xmpBoxSize = 24L + xmpBytes.size
                    if (freeBoxSize == xmpBoxSize || freeBoxSize >= xmpBoxSize + 8L) {
                        raf.seek(freeBoxOffset)
                        val boxHeader = ByteBuffer.allocate(24).order(ByteOrder.BIG_ENDIAN).apply {
                            putInt(xmpBoxSize.toInt())
                            put("uuid".toByteArray(Charsets.US_ASCII))
                            put(XMP_UUID)
                        }.array()
                        raf.write(boxHeader)
                        raf.write(xmpBytes)

                        val remaining = freeBoxSize - xmpBoxSize
                        if (remaining >= 8L) {
                            val freeHdr = ByteBuffer.allocate(8).order(ByteOrder.BIG_ENDIAN).apply {
                                putInt(remaining.toInt())
                                put("free".toByteArray(Charsets.US_ASCII))
                            }.array()
                            raf.write(freeHdr)
                            val zeros = ByteArray(minOf(4096, (remaining - 8L).toInt()))
                            var left = remaining - 8L
                            while (left > 0) {
                                val chunk = minOf(zeros.size.toLong(), left).toInt()
                                raf.write(zeros, 0, chunk)
                                left -= chunk
                            }
                        }
                        return@runCatching true
                    }
                }
                false
            }
        }.getOrDefault(false)
    }

    private fun buildGpsElementsXml(location: Location): String {
        val latStr = formatXmpCoord(location.latitude, 'N', 'S')
        val lonStr = formatXmpCoord(location.longitude, 'E', 'W')
        val tsDate = Date(if (location.time > 0) location.time else System.currentTimeMillis())
        val isoUtc = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US).apply {
            timeZone = TimeZone.getTimeZone("UTC")
        }.format(tsDate)

        return buildString {
            append("\n   <exif:GPSVersionID>2.3.0.0</exif:GPSVersionID>")
            append("\n   <exif:GPSLatitude>").append(latStr).append("</exif:GPSLatitude>")
            append("\n   <exif:GPSLongitude>").append(lonStr).append("</exif:GPSLongitude>")
            append("\n   <exif:GPSTimeStamp>").append(isoUtc).append("</exif:GPSTimeStamp>")
            if (location.hasAltitude()) {
                val altRef = if (location.altitude >= 0.0) 0 else 1
                val altNum = (abs(location.altitude) * 100.0).roundToLong()
                append("\n   <exif:GPSAltitudeRef>").append(altRef).append("</exif:GPSAltitudeRef>")
                append("\n   <exif:GPSAltitude>").append(altNum).append("/100</exif:GPSAltitude>")
            }
        }
    }

    private fun formatXmpCoord(value: Double, posHemisphere: Char, negHemisphere: Char): String {
        val hemi = if (value >= 0.0) posHemisphere else negHemisphere
        val absVal = abs(value)
        val degrees = floor(absVal).toInt()
        val minutes = (absVal - degrees) * 60.0
        return String.format(Locale.US, "%d,%.6f%c", degrees, minutes, hemi)
    }

    private fun buildStandaloneXmpPacket(location: Location): String {
        val gpsXml = buildGpsElementsXml(location)
        return """<?xpacket begin="${"\uFEFF"}" id="W5M0MpCehiHzreSzNTczkc9d"?>
<x:xmpmeta xmlns:x="adobe:ns:meta/">
 <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
  <rdf:Description rdf:about=""
    xmlns:exif="http://ns.adobe.com/exif/1.0/">$gpsXml
  </rdf:Description>
 </rdf:RDF>
</x:xmpmeta>
<?xpacket end="w"?>"""
    }

    private fun patchExistingXmpPacket(existingBytes: ByteArray, location: Location): ByteArray? {
        val raw = String(existingBytes, Charsets.UTF_8)
        // Skip if camera already wrote GPS into XMP
        if (raw.contains("GPSLatitude", ignoreCase = true)) return null

        val endPacketIdx = raw.lastIndexOf("<?xpacket end=")
        val closeMetaIdx = raw.lastIndexOf("</x:xmpmeta>")
        if (endPacketIdx < 0 || closeMetaIdx < 0 || closeMetaIdx > endPacketIdx) return null

        val trailer = raw.substring(endPacketIdx).trimEnd('\u0000')
        val prefix = raw.substring(0, closeMetaIdx + "</x:xmpmeta>".length)
        val gpsXml = buildGpsElementsXml(location)

        val updatedPrefix = if (prefix.contains("</rdf:Description>")) {
            var p = prefix
            if (!p.contains("xmlns:exif=")) {
                val descIdx = p.indexOf("<rdf:Description")
                if (descIdx < 0) return null
                p = p.substring(0, descIdx + "<rdf:Description".length) +
                    " xmlns:exif=\"http://ns.adobe.com/exif/1.0/\"" +
                    p.substring(descIdx + "<rdf:Description".length)
            }
            val closeDescIdx = p.lastIndexOf("</rdf:Description>")
            p.substring(0, closeDescIdx) + gpsXml + "\n  " + p.substring(closeDescIdx)
        } else {
            // Self-closing <rdf:Description .../>
            val descStart = prefix.indexOf("<rdf:Description")
            if (descStart < 0) return null
            val selfClose = prefix.indexOf("/>", descStart)
            if (selfClose < 0) return null
            val needsNs = !prefix.contains("xmlns:exif=")
            val nsInsert = if (needsNs) " xmlns:exif=\"http://ns.adobe.com/exif/1.0/\"" else ""
            prefix.substring(0, selfClose) + nsInsert + ">" + gpsXml + "\n  </rdf:Description>" + prefix.substring(selfClose + 2)
        }

        val headBytes = updatedPrefix.toByteArray(Charsets.UTF_8)
        val tailBytes = ("\n" + trailer).toByteArray(Charsets.UTF_8)
        val padNeeded = existingBytes.size - headBytes.size - tailBytes.size
        if (padNeeded < 0) return null

        val out = ByteArray(existingBytes.size)
        System.arraycopy(headBytes, 0, out, 0, headBytes.size)
        for (i in headBytes.size until headBytes.size + padNeeded) {
            out[i] = ' '.code.toByte()
        }
        System.arraycopy(tailBytes, 0, out, headBytes.size + padNeeded, tailBytes.size)
        return out
    }
}
