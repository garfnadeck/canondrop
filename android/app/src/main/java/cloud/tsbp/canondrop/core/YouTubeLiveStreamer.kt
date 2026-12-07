package cloud.tsbp.canondrop.core

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaRecorder
import androidx.core.content.ContextCompat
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
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URI
import java.nio.ByteBuffer
import java.security.SecureRandom
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import javax.net.ssl.SSLSocketFactory

data class YouTubeLiveState(
    val isConnecting: Boolean = false,
    val isLive: Boolean = false,
    val isMuted: Boolean = false,
    val elapsedSeconds: Int = 0,
    val currentBitrateKbps: Int = 0,
    val statusMessage: String = "Pronto para transmitir",
    val errorMessage: String? = null
) {
    val formattedElapsed: String
        get() {
            val h = elapsedSeconds / 3600
            val m = (elapsedSeconds % 3600) / 60
            val s = elapsedSeconds % 60
            return if (h > 0) String.format("%02d:%02d:%02d", h, m, s)
            else String.format("%02d:%02d", m, s)
        }
}

// MARK: - Minimal AMF0 Encoder & Decoder

private sealed class Amf0Value {
    data class Num(val v: Double) : Amf0Value()
    data class Bool(val v: Boolean) : Amf0Value()
    data class Str(val v: String) : Amf0Value()
    data class Obj(val pairs: List<Pair<String, Amf0Value>>) : Amf0Value()
    data class Ecma(val pairs: List<Pair<String, Amf0Value>>) : Amf0Value()
    data object Null : Amf0Value()

    fun prop(key: String): Amf0Value? = when (this) {
        is Obj -> pairs.firstOrNull { it.first == key }?.second
        is Ecma -> pairs.firstOrNull { it.first == key }?.second
        else -> null
    }
}

private object Amf0 {
    fun encodeList(values: List<Amf0Value>): ByteArray {
        val out = ByteArrayOutputStream()
        for (v in values) writeValue(out, v)
        return out.toByteArray()
    }

    private fun writeValue(out: ByteArrayOutputStream, v: Amf0Value) {
        when (v) {
            is Amf0Value.Num -> {
                out.write(0x00)
                val bits = java.lang.Double.doubleToRawLongBits(v.v)
                for (i in 7 downTo 0) out.write(((bits ushr (i * 8)) and 0xFF).toInt())
            }
            is Amf0Value.Bool -> {
                out.write(0x01)
                out.write(if (v.v) 1 else 0)
            }
            is Amf0Value.Str -> {
                val utf8 = v.v.toByteArray(Charsets.UTF_8)
                out.write(0x02)
                out.write((utf8.size ushr 8) and 0xFF)
                out.write(utf8.size and 0xFF)
                out.write(utf8)
            }
            is Amf0Value.Obj -> {
                out.write(0x03)
                for ((k, pv) in v.pairs) {
                    writeKey(out, k)
                    writeValue(out, pv)
                }
                out.write(0x00); out.write(0x00); out.write(0x09)
            }
            is Amf0Value.Ecma -> {
                out.write(0x08)
                val c = v.pairs.size
                out.write((c ushr 24) and 0xFF)
                out.write((c ushr 16) and 0xFF)
                out.write((c ushr 8) and 0xFF)
                out.write(c and 0xFF)
                for ((k, pv) in v.pairs) {
                    writeKey(out, k)
                    writeValue(out, pv)
                }
                out.write(0x00); out.write(0x00); out.write(0x09)
            }
            Amf0Value.Null -> out.write(0x05)
        }
    }

    private fun writeKey(out: ByteArrayOutputStream, key: String) {
        val utf8 = key.toByteArray(Charsets.UTF_8)
        out.write((utf8.size ushr 8) and 0xFF)
        out.write(utf8.size and 0xFF)
        out.write(utf8)
    }

    fun decodeAll(data: ByteArray): List<Amf0Value> {
        val pos = IntArray(1) { 0 }
        val result = mutableListOf<Amf0Value>()
        while (pos[0] < data.size) {
            val v = decodeOne(data, pos) ?: break
            result.add(v)
        }
        return result
    }

    private fun decodeOne(data: ByteArray, pos: IntArray): Amf0Value? {
        if (pos[0] >= data.size) return null
        val marker = data[pos[0]++].toInt() and 0xFF
        return when (marker) {
            0x00 -> {
                if (pos[0] + 8 > data.size) return null
                var bits = 0L
                for (i in 0 until 8) bits = (bits shl 8) or (data[pos[0]++].toLong() and 0xFF)
                Amf0Value.Num(java.lang.Double.longBitsToDouble(bits))
            }
            0x01 -> {
                if (pos[0] >= data.size) return null
                Amf0Value.Bool(data[pos[0]++].toInt() != 0)
            }
            0x02 -> {
                if (pos[0] + 2 > data.size) return null
                val len = ((data[pos[0]++].toInt() and 0xFF) shl 8) or (data[pos[0]++].toInt() and 0xFF)
                if (pos[0] + len > data.size) return null
                val s = String(data, pos[0], len, Charsets.UTF_8)
                pos[0] += len
                Amf0Value.Str(s)
            }
            0x03 -> Amf0Value.Obj(decodeProps(data, pos))
            0x05, 0x06 -> Amf0Value.Null
            0x08 -> {
                if (pos[0] + 4 > data.size) return null
                pos[0] += 4
                Amf0Value.Ecma(decodeProps(data, pos))
            }
            0x0A -> {
                if (pos[0] + 4 > data.size) return null
                val count = ((data[pos[0]++].toInt() and 0xFF) shl 24) or
                    ((data[pos[0]++].toInt() and 0xFF) shl 16) or
                    ((data[pos[0]++].toInt() and 0xFF) shl 8) or
                    (data[pos[0]++].toInt() and 0xFF)
                repeat(count) { decodeOne(data, pos) }
                Amf0Value.Null
            }
            else -> null
        }
    }

    private fun decodeProps(data: ByteArray, pos: IntArray): List<Pair<String, Amf0Value>> {
        val pairs = mutableListOf<Pair<String, Amf0Value>>()
        while (pos[0] + 2 <= data.size) {
            val len = ((data[pos[0]++].toInt() and 0xFF) shl 8) or (data[pos[0]++].toInt() and 0xFF)
            if (len == 0) {
                if (pos[0] < data.size && (data[pos[0]].toInt() and 0xFF) == 0x09) pos[0]++
                break
            }
            if (pos[0] + len > data.size) break
            val key = String(data, pos[0], len, Charsets.UTF_8)
            pos[0] += len
            val v = decodeOne(data, pos) ?: break
            pairs.add(key to v)
        }
        return pairs
    }
}

// MARK: - Low-Level RTMP / RTMPS Client

private data class RtmpMsg(
    val typeId: Int,
    val timestamp: Long,
    val streamId: Int,
    val payload: ByteArray
)

private class RtmpClient(
    private val onBytesSent: (Int) -> Unit
) {
    private var socket: Socket? = null
    private var input: BufferedInputStream? = null
    private var output: BufferedOutputStream? = null
    private val writeLock = Any()
    private var inChunkSize = 128
    private val outChunkSize = 4096
    private var streamId = 1

    private class InChunkState {
        var timestamp: Long = 0
        var timestampDelta: Long = 0
        var length: Int = 0
        var typeId: Int = 0
        var streamId: Int = 0
        val buf = ByteArrayOutputStream()
    }
    private val inChunks = mutableMapOf<Int, InChunkState>()

    fun connectAndPublish(serverUrl: String, streamKey: String, width: Int, height: Int, bitrateKbps: Int) {
        val trimmed = serverUrl.trim()
        val uri = runCatching { URI(trimmed) }.getOrNull()
        val scheme = uri?.scheme?.lowercase()
        val host = uri?.host
        if (scheme !in listOf("rtmp", "rtmps") || host.isNullOrBlank()) {
            throw IllegalArgumentException("URL RTMP inválida. Use rtmps://a.rtmps.youtube.com/live2 ou rtmp://...")
        }
        val cleanKey = streamKey.trim()
        if (cleanKey.isBlank()) {
            throw IllegalArgumentException("Cole sua Chave de Transmissão (Stream Key) do YouTube Studio.")
        }
        val useTls = (scheme == "rtmps")
        val port = if (uri.port > 0) uri.port else if (useTls) 443 else 1935
        val app = uri.path?.trim('/')?.ifBlank { "live2" } ?: "live2"
        val tcUrl = trimmed.trimEnd('/')

        val rawSocket = Socket()
        rawSocket.tcpNoDelay = true
        rawSocket.soTimeout = 12_000
        rawSocket.connect(InetSocketAddress(host, port), 10_000)

        val sock = if (useTls) {
            val ssl = (SSLSocketFactory.getDefault() as SSLSocketFactory).createSocket(rawSocket, host, port, true)
            ssl.tcpNoDelay = true
            ssl.soTimeout = 12_000
            ssl
        } else rawSocket

        socket = sock
        input = BufferedInputStream(sock.getInputStream(), 65536)
        output = BufferedOutputStream(sock.getOutputStream(), 65536)

        // 1. Handshake
        val c0c1 = ByteArray(1 + 1536)
        c0c1[0] = 0x03
        val rnd = ByteArray(1528)
        SecureRandom().nextBytes(rnd)
        System.arraycopy(rnd, 0, c0c1, 9, rnd.size)
        writeRaw(c0c1)

        val s0 = readExact(1)
        if ((s0[0].toInt() and 0xFF) != 0x03) {
            throw IllegalStateException("Servidor RTMP respondeu versão incompatível.")
        }
        val s1 = readExact(1536)
        readExact(1536) // S2
        writeRaw(s1) // C2

        // 2. Set Chunk Size = 4096
        val csPayload = byteArrayOf(
            ((outChunkSize ushr 24) and 0xFF).toByte(),
            ((outChunkSize ushr 16) and 0xFF).toByte(),
            ((outChunkSize ushr 8) and 0xFF).toByte(),
            (outChunkSize and 0xFF).toByte()
        )
        sendMessage(2, 1, 0L, 0, csPayload)

        // 3. connect
        val connectPayload = Amf0.encodeList(listOf(
            Amf0Value.Str("connect"),
            Amf0Value.Num(1.0),
            Amf0Value.Obj(listOf(
                "app" to Amf0Value.Str(app),
                "type" to Amf0Value.Str("nonprivate"),
                "flashVer" to Amf0Value.Str("FMLE/3.0 (compatible; CanonDrop/1.0)"),
                "tcUrl" to Amf0Value.Str(tcUrl),
                "fpad" to Amf0Value.Bool(false),
                "capabilities" to Amf0Value.Num(15.0),
                "audioCodecs" to Amf0Value.Num(0x0400.toDouble()),
                "videoCodecs" to Amf0Value.Num(0x0080.toDouble()),
                "videoFunction" to Amf0Value.Num(1.0)
            ))
        ))
        sendMessage(3, 20, 0L, 0, connectPayload)
        waitForCommandResult(1.0)

        // 4. releaseStream, FCPublish, createStream
        sendMessage(3, 20, 0L, 0, Amf0.encodeList(listOf(
            Amf0Value.Str("releaseStream"), Amf0Value.Num(2.0), Amf0Value.Null, Amf0Value.Str(cleanKey)
        )))
        sendMessage(3, 20, 0L, 0, Amf0.encodeList(listOf(
            Amf0Value.Str("FCPublish"), Amf0Value.Num(3.0), Amf0Value.Null, Amf0Value.Str(cleanKey)
        )))
        sendMessage(3, 20, 0L, 0, Amf0.encodeList(listOf(
            Amf0Value.Str("createStream"), Amf0Value.Num(4.0), Amf0Value.Null
        )))
        val createRes = waitForCommandResult(4.0)
        val sid = (createRes.getOrNull(3) as? Amf0Value.Num)?.v?.toInt()
        streamId = if (sid != null && sid > 0) sid else 1

        // 5. publish
        sendMessage(8, 20, 0L, streamId, Amf0.encodeList(listOf(
            Amf0Value.Str("publish"),
            Amf0Value.Num(0.0),
            Amf0Value.Null,
            Amf0Value.Str(cleanKey),
            Amf0Value.Str("live")
        )))
        waitForPublishStart()

        // 6. @setDataFrame / onMetaData
        val meta = Amf0.encodeList(listOf(
            Amf0Value.Str("@setDataFrame"),
            Amf0Value.Str("onMetaData"),
            Amf0Value.Ecma(listOf(
                "width" to Amf0Value.Num(width.toDouble()),
                "height" to Amf0Value.Num(height.toDouble()),
                "videodatarate" to Amf0Value.Num(bitrateKbps.toDouble()),
                "framerate" to Amf0Value.Num(30.0),
                "videocodecid" to Amf0Value.Num(7.0),
                "audiodatarate" to Amf0Value.Num(128.0),
                "audiosamplerate" to Amf0Value.Num(44100.0),
                "audiosamplesize" to Amf0Value.Num(16.0),
                "stereo" to Amf0Value.Bool(true),
                "audiocodecid" to Amf0Value.Num(10.0),
                "encoder" to Amf0Value.Str("CanonDrop Android")
            ))
        ))
        sendMessage(4, 18, 0L, streamId, meta)
        sock.soTimeout = 0
    }

    fun sendVideoPacket(timestampMs: Long, flvPayload: ByteArray) {
        sendMessage(6, 9, timestampMs, streamId, flvPayload)
    }

    fun sendAudioPacket(timestampMs: Long, flvPayload: ByteArray) {
        sendMessage(4, 8, timestampMs, streamId, flvPayload)
    }

    fun pumpIncomingOnce() {
        readNextMessage()
    }

    fun close() {
        runCatching { socket?.close() }
        socket = null
        input = null
        output = null
    }

    private fun writeRaw(bytes: ByteArray) {
        synchronized(writeLock) {
            val out = output ?: throw EOFException("RTMP fechado")
            out.write(bytes)
            out.flush()
            onBytesSent(bytes.size)
        }
    }

    private fun sendMessage(csid: Int, typeId: Int, timestamp: Long, streamId: Int, payload: ByteArray) {
        val useExtTs = timestamp >= 0xFFFFFFL
        val tsField = if (useExtTs) 0xFFFFFFL else timestamp
        val out = ByteArrayOutputStream(payload.size + 32)

        out.write(csid and 0x3F)
        out.write(((tsField ushr 16) and 0xFF).toInt())
        out.write(((tsField ushr 8) and 0xFF).toInt())
        out.write((tsField and 0xFF).toInt())

        val len = payload.size
        out.write((len ushr 16) and 0xFF)
        out.write((len ushr 8) and 0xFF)
        out.write(len and 0xFF)

        out.write(typeId and 0xFF)

        // Little-endian message stream ID
        out.write(streamId and 0xFF)
        out.write((streamId ushr 8) and 0xFF)
        out.write((streamId ushr 16) and 0xFF)
        out.write((streamId ushr 24) and 0xFF)

        if (useExtTs) {
            out.write(((timestamp ushr 24) and 0xFF).toInt())
            out.write(((timestamp ushr 16) and 0xFF).toInt())
            out.write(((timestamp ushr 8) and 0xFF).toInt())
            out.write((timestamp and 0xFF).toInt())
        }

        var offset = 0
        while (offset < payload.size) {
            if (offset > 0) {
                out.write(0xC0 or (csid and 0x3F))
                if (useExtTs) {
                    out.write(((timestamp ushr 24) and 0xFF).toInt())
                    out.write(((timestamp ushr 16) and 0xFF).toInt())
                    out.write(((timestamp ushr 8) and 0xFF).toInt())
                    out.write((timestamp and 0xFF).toInt())
                }
            }
            val chunkLen = minOf(outChunkSize, payload.size - offset)
            out.write(payload, offset, chunkLen)
            offset += chunkLen
        }
        writeRaw(out.toByteArray())
    }

    private fun readExact(count: Int): ByteArray {
        val inp = input ?: throw EOFException("RTMP fechado")
        val buf = ByteArray(count)
        var read = 0
        while (read < count) {
            val n = inp.read(buf, read, count - read)
            if (n < 0) throw EOFException("Servidor encerrou a conexão RTMP (verifique a Stream Key).")
            read += n
        }
        return buf
    }

    private fun readNextMessage(): RtmpMsg {
        while (true) {
            val b0 = readExact(1)[0].toInt() and 0xFF
            val fmt = (b0 ushr 6) and 0x03
            var csid = b0 and 0x3F
            if (csid == 0) {
                csid = 64 + (readExact(1)[0].toInt() and 0xFF)
            } else if (csid == 1) {
                val b = readExact(2)
                csid = 64 + (b[0].toInt() and 0xFF) + 256 * (b[1].toInt() and 0xFF)
            }

            val st = inChunks.getOrPut(csid) { InChunkState() }
            when (fmt) {
                0 -> {
                    val h = readExact(11)
                    var ts = (((h[0].toLong() and 0xFF) shl 16) or ((h[1].toLong() and 0xFF) shl 8) or (h[2].toLong() and 0xFF))
                    val len = ((h[3].toInt() and 0xFF) shl 16) or ((h[4].toInt() and 0xFF) shl 8) or (h[5].toInt() and 0xFF)
                    val type = h[6].toInt() and 0xFF
                    val sid = (h[7].toInt() and 0xFF) or ((h[8].toInt() and 0xFF) shl 8) or
                        ((h[9].toInt() and 0xFF) shl 16) or ((h[10].toInt() and 0xFF) shl 24)
                    if (ts == 0xFFFFFFL) {
                        val ext = readExact(4)
                        ts = ((ext[0].toLong() and 0xFF) shl 24) or ((ext[1].toLong() and 0xFF) shl 16) or
                            ((ext[2].toLong() and 0xFF) shl 8) or (ext[3].toLong() and 0xFF)
                    }
                    st.timestamp = ts
                    st.timestampDelta = 0
                    st.length = len
                    st.typeId = type
                    st.streamId = sid
                    st.buf.reset()
                }
                1 -> {
                    val h = readExact(7)
                    var delta = (((h[0].toLong() and 0xFF) shl 16) or ((h[1].toLong() and 0xFF) shl 8) or (h[2].toLong() and 0xFF))
                    val len = ((h[3].toInt() and 0xFF) shl 16) or ((h[4].toInt() and 0xFF) shl 8) or (h[5].toInt() and 0xFF)
                    val type = h[6].toInt() and 0xFF
                    if (delta == 0xFFFFFFL) {
                        val ext = readExact(4)
                        delta = ((ext[0].toLong() and 0xFF) shl 24) or ((ext[1].toLong() and 0xFF) shl 16) or
                            ((ext[2].toLong() and 0xFF) shl 8) or (ext[3].toLong() and 0xFF)
                    }
                    st.timestampDelta = delta
                    st.timestamp += delta
                    st.length = len
                    st.typeId = type
                    st.buf.reset()
                }
                2 -> {
                    val h = readExact(3)
                    var delta = (((h[0].toLong() and 0xFF) shl 16) or ((h[1].toLong() and 0xFF) shl 8) or (h[2].toLong() and 0xFF))
                    if (delta == 0xFFFFFFL) {
                        val ext = readExact(4)
                        delta = ((ext[0].toLong() and 0xFF) shl 24) or ((ext[1].toLong() and 0xFF) shl 16) or
                            ((ext[2].toLong() and 0xFF) shl 8) or (ext[3].toLong() and 0xFF)
                    }
                    st.timestampDelta = delta
                    st.timestamp += delta
                    st.buf.reset()
                }
                else -> {
                    if (st.buf.size() == 0) st.timestamp += st.timestampDelta
                }
            }

            val remaining = maxOf(0, st.length - st.buf.size())
            val toRead = minOf(inChunkSize, remaining)
            if (toRead > 0) st.buf.write(readExact(toRead))

            if (st.buf.size() >= st.length) {
                val msg = RtmpMsg(st.typeId, st.timestamp, st.streamId, st.buf.toByteArray())
                st.buf.reset()

                if (msg.typeId == 1 && msg.payload.size >= 4) {
                    val newCs = ((msg.payload[0].toInt() and 0xFF) shl 24) or
                        ((msg.payload[1].toInt() and 0xFF) shl 16) or
                        ((msg.payload[2].toInt() and 0xFF) shl 8) or
                        (msg.payload[3].toInt() and 0xFF)
                    if (newCs in 1..16_777_216) inChunkSize = newCs
                    continue
                }
                if (msg.typeId == 4 && msg.payload.size >= 6) {
                    val evt = ((msg.payload[0].toInt() and 0xFF) shl 8) or (msg.payload[1].toInt() and 0xFF)
                    if (evt == 6) {
                        val pong = msg.payload.copyOf()
                        pong[0] = 0x00
                        pong[1] = 0x07
                        runCatching { sendMessage(2, 4, 0L, 0, pong) }
                    }
                    continue
                }
                if (msg.typeId == 5 || msg.typeId == 6 || msg.typeId == 3) continue
                return msg
            }
        }
    }

    private fun waitForCommandResult(txId: Double): List<Amf0Value> {
        repeat(25) {
            val msg = readNextMessage()
            if (msg.typeId != 20) return@repeat
            val vals = Amf0.decodeAll(msg.payload)
            val cmd = (vals.getOrNull(0) as? Amf0Value.Str)?.v ?: return@repeat
            val tx = (vals.getOrNull(1) as? Amf0Value.Num)?.v ?: return@repeat
            if (tx == txId) {
                if (cmd == "_result") return vals
                if (cmd == "_error") {
                    val desc = vals.drop(2).mapNotNull { (it.prop("description") as? Amf0Value.Str)?.v }.firstOrNull()
                    throw IllegalStateException("YouTube recusou a conexão: ${desc ?: "erro RTMP"}.")
                }
            }
        }
        throw IllegalStateException("Tempo esgotado aguardando resposta do YouTube.")
    }

    private fun waitForPublishStart() {
        repeat(25) {
            val msg = readNextMessage()
            if (msg.typeId != 20) return@repeat
            val vals = Amf0.decodeAll(msg.payload)
            val cmd = (vals.getOrNull(0) as? Amf0Value.Str)?.v ?: return@repeat
            if (cmd == "onStatus") {
                val info = vals.getOrNull(3) ?: vals.lastOrNull()
                val code = (info?.prop("code") as? Amf0Value.Str)?.v ?: ""
                val desc = (info?.prop("description") as? Amf0Value.Str)?.v ?: code
                if (code == "NetStream.Publish.Start") return
                if (code.contains("Failed") || code.contains("BadName") || code.contains("Rejected")) {
                    throw IllegalStateException("Chave recusada pelo YouTube ($desc). Confira sua Stream Key.")
                }
            }
        }
        throw IllegalStateException("O servidor não confirmou início da live (NetStream.Publish.Start).")
    }
}

// MARK: - Android Hardware H.264 + AAC YouTube Live Streamer

class YouTubeLiveStreamer(
    private val context: Context,
    private val onLog: (String) -> Unit
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val _state = MutableStateFlow(YouTubeLiveState())
    val state: StateFlow<YouTubeLiveState> = _state.asStateFlow()

    private val videoWidth = 1280
    private val videoHeight = 720
    private val running = AtomicBoolean(false)
    private val muted = AtomicBoolean(false)
    private val bytesWindow = AtomicLong(0L)

    @Volatile
    private var latestBitmap: Bitmap? = null
    private var rtmpClient: RtmpClient? = null
    private var startJob: Job? = null
    private var videoPacerJob: Job? = null
    private var videoDrainJob: Job? = null
    private var audioJob: Job? = null
    private var readerJob: Job? = null
    private var statsJob: Job? = null

    fun updateLatestFrame(bitmap: Bitmap?) {
        if (bitmap != null && !bitmap.isRecycled) {
            latestBitmap = bitmap
        }
    }

    fun toggleMute() {
        val next = !muted.get()
        muted.set(next)
        _state.update { it.copy(isMuted = next) }
    }

    fun start(serverUrl: String, streamKey: String, bitrateKbps: Int, initialFrame: Bitmap?) {
        if (_state.value.isConnecting || _state.value.isLive) return
        updateLatestFrame(initialFrame)
        _state.update {
            it.copy(
                isConnecting = true,
                isLive = false,
                elapsedSeconds = 0,
                currentBitrateKbps = 0,
                statusMessage = "Conectando ao YouTube Live...",
                errorMessage = null
            )
        }
        onLog("YouTube Live: conectando em $serverUrl...")

        startJob = scope.launch {
            try {
                val client = RtmpClient { sent -> bytesWindow.addAndGet(sent.toLong()) }
                rtmpClient = client
                client.connectAndPublish(serverUrl, streamKey, videoWidth, videoHeight, bitrateKbps)

                running.set(true)
                val streamStartMs = System.currentTimeMillis()
                _state.update {
                    it.copy(
                        isConnecting = false,
                        isLive = true,
                        statusMessage = "AO VIVO no YouTube"
                    )
                }
                onLog("YouTube Live: transmissão iniciada (720p @ 30fps, $bitrateKbps kbps)")

                launchVideoPipeline(client, bitrateKbps, streamStartMs)
                launchAudioPipeline(client, streamStartMs)
                launchReaderLoop(client)
                launchStatsLoop()
            } catch (e: Exception) {
                val msg = e.message ?: "Erro ao conectar no YouTube Live"
                onLog("YouTube Live falhou: $msg")
                stopInternal(errorMsg = msg)
            }
        }
    }

    fun stop() {
        val elapsed = _state.value.formattedElapsed
        val wasLive = _state.value.isLive
        stopInternal(errorMsg = null)
        if (wasLive) onLog("YouTube Live: transmissão encerrada ($elapsed)")
    }

    private fun stopInternal(errorMsg: String?) {
        running.set(false)
        startJob?.cancel()
        videoPacerJob?.cancel()
        videoDrainJob?.cancel()
        audioJob?.cancel()
        readerJob?.cancel()
        statsJob?.cancel()
        rtmpClient?.close()
        rtmpClient = null
        _state.update {
            it.copy(
                isConnecting = false,
                isLive = false,
                currentBitrateKbps = 0,
                statusMessage = if (errorMsg != null) "Falha na transmissão" else "Transmissão encerrada",
                errorMessage = errorMsg
            )
        }
    }

    private fun launchVideoPipeline(client: RtmpClient, bitrateKbps: Int, streamStartMs: Long) {
        val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, videoWidth, videoHeight).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, bitrateKbps * 1000)
            setInteger(MediaFormat.KEY_FRAME_RATE, 30)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 2)
        }
        val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        val inputSurface = codec.createInputSurface()
        codec.start()

        val paint = Paint(Paint.FILTER_BITMAP_FLAG)

        // 30fps constant pacer drawing latest clean camera frame onto hardware encoder Surface
        videoPacerJob = scope.launch {
            try {
                while (isActive && running.get()) {
                    val t0 = System.nanoTime()
                    val canvas = inputSurface.lockCanvas(null)
                    try {
                        canvas.drawColor(Color.BLACK)
                        val bmp = latestBitmap
                        if (bmp != null && !bmp.isRecycled && bmp.width > 0 && bmp.height > 0) {
                            val scale = minOf(
                                videoWidth.toFloat() / bmp.width.toFloat(),
                                videoHeight.toFloat() / bmp.height.toFloat()
                            )
                            val dw = bmp.width * scale
                            val dh = bmp.height * scale
                            val left = (videoWidth - dw) / 2f
                            val top = (videoHeight - dh) / 2f
                            canvas.drawBitmap(bmp, null, RectF(left, top, left + dw, top + dh), paint)
                        }
                    } finally {
                        inputSurface.unlockCanvasAndPost(canvas)
                    }
                    val elapsedMs = (System.nanoTime() - t0) / 1_000_000L
                    val sleepMs = (33L - elapsedMs).coerceAtLeast(4L)
                    delay(sleepMs)
                }
            } catch (_: Exception) {
            }
        }

        // Drain encoded H.264 buffers and package into FLV/RTMP
        videoDrainJob = scope.launch {
            val info = MediaCodec.BufferInfo()
            var sentHeader = false
            try {
                while (isActive && running.get()) {
                    val idx = codec.dequeueOutputBuffer(info, 25_000)
                    if (idx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                        val outFmt = codec.outputFormat
                        val sps = outFmt.getByteBuffer("csd-0")?.let { stripStartCode(byteBufferToArray(it)) }
                        val pps = outFmt.getByteBuffer("csd-1")?.let { stripStartCode(byteBufferToArray(it)) }
                        if (sps != null && pps != null && sps.size >= 4 && pps.isNotEmpty()) {
                            client.sendVideoPacket(0L, buildAvcSeqHeader(sps, pps))
                            sentHeader = true
                        }
                    } else if (idx >= 0) {
                        val buf = codec.getOutputBuffer(idx)
                        if (buf != null && info.size > 0) {
                            buf.position(info.offset)
                            buf.limit(info.offset + info.size)
                            val raw = ByteArray(info.size)
                            buf.get(raw)

                            val isConfig = (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0
                            if (isConfig) {
                                if (!sentHeader) {
                                    val nalus = splitAnnexBNalus(raw)
                                    val sps = nalus.firstOrNull { (it[0].toInt() and 0x1F) == 7 }
                                    val pps = nalus.firstOrNull { (it[0].toInt() and 0x1F) == 8 }
                                    if (sps != null && pps != null && sps.size >= 4) {
                                        client.sendVideoPacket(0L, buildAvcSeqHeader(sps, pps))
                                        sentHeader = true
                                    }
                                }
                            } else if (sentHeader) {
                                val isKey = (info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME) != 0
                                val avcc = annexBToAvcc(raw)
                                if (avcc.isNotEmpty()) {
                                    val flv = ByteArray(5 + avcc.size)
                                    flv[0] = if (isKey) 0x17 else 0x27
                                    flv[1] = 0x01
                                    flv[2] = 0x00; flv[3] = 0x00; flv[4] = 0x00
                                    System.arraycopy(avcc, 0, flv, 5, avcc.size)
                                    val ts = maxOf(0L, System.currentTimeMillis() - streamStartMs)
                                    client.sendVideoPacket(ts, flv)
                                }
                            }
                        }
                        codec.releaseOutputBuffer(idx, false)
                    }
                }
            } catch (e: Exception) {
                if (running.get()) {
                    onLog("YouTube Live erro de vídeo: ${e.message}")
                    stopInternal("Conexão de vídeo interrompida: ${e.message}")
                }
            } finally {
                runCatching { codec.stop() }
                runCatching { codec.release() }
                runCatching { inputSurface.release() }
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun launchAudioPipeline(client: RtmpClient, streamStartMs: Long) {
        // Send AAC AudioSpecificConfig: AAC-LC 44100Hz Stereo => 0x12 0x10
        runCatching {
            client.sendAudioPacket(0L, byteArrayOf(0xAF.toByte(), 0x00, 0x12, 0x10))
        }

        val hasMicPerm = ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED

        if (!hasMicPerm) {
            onLog("YouTube Live: sem permissão de microfone — enviando áudio silencioso.")
            launchSilentAudioLoop(client, streamStartMs)
            return
        }

        audioJob = scope.launch {
            var recorder: AudioRecord? = null
            var aacCodec: MediaCodec? = null
            try {
                val sampleRate = 44100
                var channelConfig = AudioFormat.CHANNEL_IN_STEREO
                var inputChannels = 2
                var minBuf = AudioRecord.getMinBufferSize(sampleRate, channelConfig, AudioFormat.ENCODING_PCM_16BIT)
                if (minBuf <= 0) {
                    channelConfig = AudioFormat.CHANNEL_IN_MONO
                    inputChannels = 1
                    minBuf = AudioRecord.getMinBufferSize(sampleRate, channelConfig, AudioFormat.ENCODING_PCM_16BIT)
                }
                val rec = AudioRecord(
                    MediaRecorder.AudioSource.MIC,
                    sampleRate,
                    channelConfig,
                    AudioFormat.ENCODING_PCM_16BIT,
                    maxOf(minBuf * 2, 8192)
                )
                if (rec.state != AudioRecord.STATE_INITIALIZED) {
                    rec.release()
                    onLog("YouTube Live: microfone indisponível — usando faixa silenciosa.")
                    launchSilentAudioLoop(client, streamStartMs)
                    return@launch
                }
                recorder = rec

                val aacFmt = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, sampleRate, 2).apply {
                    setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
                    setInteger(MediaFormat.KEY_BIT_RATE, 128_000)
                    setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16384)
                }
                val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
                codec.configure(aacFmt, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                codec.start()
                aacCodec = codec

                rec.startRecording()
                onLog("YouTube Live: microfone do tablet ativo (AAC 44.1kHz 128kbps)")

                val pcmSamples = 1024
                val readBytes = pcmSamples * inputChannels * 2
                val rawBuf = ByteArray(readBytes)
                val stereoBuf = ByteArray(pcmSamples * 2 * 2)
                val info = MediaCodec.BufferInfo()

                while (isActive && running.get()) {
                    val n = rec.read(rawBuf, 0, rawBuf.size)
                    if (n <= 0) continue

                    val feedBytes: ByteArray
                    val feedLen: Int
                    if (muted.get()) {
                        stereoBuf.fill(0)
                        feedBytes = stereoBuf
                        feedLen = if (inputChannels == 2) n else n * 2
                    } else if (inputChannels == 2) {
                        feedBytes = rawBuf
                        feedLen = n
                    } else {
                        // Upmix mono PCM16 to stereo PCM16
                        var dst = 0
                        var src = 0
                        while (src + 1 < n && dst + 3 < stereoBuf.size) {
                            val lo = rawBuf[src]
                            val hi = rawBuf[src + 1]
                            stereoBuf[dst] = lo; stereoBuf[dst + 1] = hi
                            stereoBuf[dst + 2] = lo; stereoBuf[dst + 3] = hi
                            src += 2
                            dst += 4
                        }
                        feedBytes = stereoBuf
                        feedLen = dst
                    }

                    val inIdx = codec.dequeueInputBuffer(10_000)
                    if (inIdx >= 0) {
                        val inBuf = codec.getInputBuffer(inIdx)
                        if (inBuf != null) {
                            inBuf.clear()
                            val putLen = minOf(feedLen, inBuf.remaining())
                            inBuf.put(feedBytes, 0, putLen)
                            val ptsUs = maxOf(0L, (System.currentTimeMillis() - streamStartMs) * 1000L)
                            codec.queueInputBuffer(inIdx, 0, putLen, ptsUs, 0)
                        }
                    }

                    var outIdx = codec.dequeueOutputBuffer(info, 0)
                    while (outIdx >= 0) {
                        val outBuf = codec.getOutputBuffer(outIdx)
                        val isConfig = (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0
                        if (outBuf != null && info.size > 0 && !isConfig) {
                            outBuf.position(info.offset)
                            outBuf.limit(info.offset + info.size)
                            val flv = ByteArray(2 + info.size)
                            flv[0] = 0xAF.toByte()
                            flv[1] = 0x01
                            outBuf.get(flv, 2, info.size)
                            val ts = maxOf(0L, System.currentTimeMillis() - streamStartMs)
                            client.sendAudioPacket(ts, flv)
                        }
                        codec.releaseOutputBuffer(outIdx, false)
                        outIdx = codec.dequeueOutputBuffer(info, 0)
                    }
                }
            } catch (e: Exception) {
                if (running.get()) {
                    onLog("YouTube Live aviso de áudio: ${e.message}")
                }
            } finally {
                runCatching { recorder?.stop() }
                runCatching { recorder?.release() }
                runCatching { aacCodec?.stop() }
                runCatching { aacCodec?.release() }
            }
        }
    }

    private fun launchSilentAudioLoop(client: RtmpClient, streamStartMs: Long) {
        val silentFlv = byteArrayOf(0xAF.toByte(), 0x01, 0x21, 0x10, 0x04, 0x60, 0x8C.toByte(), 0x1C)
        audioJob = scope.launch {
            while (isActive && running.get()) {
                val ts = maxOf(0L, System.currentTimeMillis() - streamStartMs)
                runCatching { client.sendAudioPacket(ts, silentFlv) }
                delay(23)
            }
        }
    }

    private fun launchReaderLoop(client: RtmpClient) {
        readerJob = scope.launch {
            try {
                while (isActive && running.get()) {
                    client.pumpIncomingOnce()
                }
            } catch (e: Exception) {
                if (running.get()) {
                    onLog("YouTube Live conexão encerrada: ${e.message}")
                    stopInternal("Conexão com o YouTube caiu: ${e.message}")
                }
            }
        }
    }

    private fun launchStatsLoop() {
        statsJob = scope.launch {
            while (isActive && running.get()) {
                delay(1000)
                if (!running.get()) break
                val sent = bytesWindow.getAndSet(0L)
                val kbps = ((sent * 8L) / 1000L).toInt()
                _state.update { it.copy(elapsedSeconds = it.elapsedSeconds + 1, currentBitrateKbps = kbps) }
            }
        }
    }

    private fun byteBufferToArray(buf: ByteBuffer): ByteArray {
        val dup = buf.duplicate()
        val arr = ByteArray(dup.remaining())
        dup.get(arr)
        return arr
    }

    private fun stripStartCode(data: ByteArray): ByteArray {
        return when {
            data.size >= 4 && data[0] == 0.toByte() && data[1] == 0.toByte() && data[2] == 0.toByte() && data[3] == 1.toByte() ->
                data.copyOfRange(4, data.size)
            data.size >= 3 && data[0] == 0.toByte() && data[1] == 0.toByte() && data[2] == 1.toByte() ->
                data.copyOfRange(3, data.size)
            else -> data
        }
    }

    private fun splitAnnexBNalus(data: ByteArray): List<ByteArray> {
        val nalus = mutableListOf<ByteArray>()
        var i = 0
        var naluStart = -1
        while (i < data.size) {
            val is4 = i + 3 < data.size && data[i] == 0.toByte() && data[i + 1] == 0.toByte() && data[i + 2] == 0.toByte() && data[i + 3] == 1.toByte()
            val is3 = !is4 && i + 2 < data.size && data[i] == 0.toByte() && data[i + 1] == 0.toByte() && data[i + 2] == 1.toByte()
            if (is4 || is3) {
                if (naluStart >= 0 && i > naluStart) {
                    nalus.add(data.copyOfRange(naluStart, i))
                }
                i += if (is4) 4 else 3
                naluStart = i
            } else {
                i++
            }
        }
        if (naluStart >= 0 && naluStart < data.size) {
            nalus.add(data.copyOfRange(naluStart, data.size))
        } else if (naluStart == -1 && data.isNotEmpty()) {
            nalus.add(data)
        }
        return nalus
    }

    private fun annexBToAvcc(data: ByteArray): ByteArray {
        val nalus = splitAnnexBNalus(data)
        val out = ByteArrayOutputStream(data.size + 16)
        for (nalu in nalus) {
            if (nalu.isEmpty()) continue
            val naluType = nalu[0].toInt() and 0x1F
            if (naluType == 7 || naluType == 8) continue // SPS/PPS already sent in sequence header
            val len = nalu.size
            out.write((len ushr 24) and 0xFF)
            out.write((len ushr 16) and 0xFF)
            out.write((len ushr 8) and 0xFF)
            out.write(len and 0xFF)
            out.write(nalu)
        }
        return out.toByteArray()
    }

    private fun buildAvcSeqHeader(sps: ByteArray, pps: ByteArray): ByteArray {
        val out = ByteArrayOutputStream(16 + sps.size + pps.size)
        out.write(0x17); out.write(0x00); out.write(0x00); out.write(0x00); out.write(0x00)
        out.write(0x01)
        out.write(sps[1].toInt() and 0xFF)
        out.write(sps[2].toInt() and 0xFF)
        out.write(sps[3].toInt() and 0xFF)
        out.write(0xFF)
        out.write(0xE1)
        out.write((sps.size ushr 8) and 0xFF)
        out.write(sps.size and 0xFF)
        out.write(sps)
        out.write(0x01)
        out.write((pps.size ushr 8) and 0xFF)
        out.write(pps.size and 0xFF)
        out.write(pps)
        return out.toByteArray()
    }
}
