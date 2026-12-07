package cloud.tsbp.canondrop.core

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.BufferedReader
import java.io.BufferedWriter
import java.io.File
import java.io.FileOutputStream
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

data class FtpConfig(
    val port: Int,
    val allowAnonymous: Boolean,
    val username: String,
    val password: String
)

data class FtpTransferProgress(
    val filename: String,
    val bytesReceived: Long,
    val bytesPerSecond: Double
)

data class FtpCompletedFile(
    val tempFile: File,
    val filename: String,
    val virtualPath: String,
    val byteCount: Long,
    val durationSeconds: Double,
    val remoteAddress: String
)

class FtpServer(
    private val stagingDir: File,
    private val configProvider: () -> FtpConfig,
    private val localIpResolver: (String?) -> String,
    private val onStateChanged: (Boolean, String?) -> Unit,
    private val onClientsChanged: (Int, List<String>) -> Unit,
    private val onProgress: (FtpTransferProgress) -> Unit,
    private val onFileCompleted: (FtpCompletedFile) -> Unit,
    private val onLog: (String) -> Unit
) {
    private var scope: CoroutineScope? = null
    private var serverSocket: ServerSocket? = null
    private var acceptJob: Job? = null
    private val activeClients = ConcurrentHashMap<String, ClientSession>()

    @Volatile
    var isRunning: Boolean = false
        private set

    @Volatile
    var boundPort: Int = 0
        private set

    fun start() {
        if (isRunning) return
        val config = configProvider()
        stagingDir.mkdirs()

        val newScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        scope = newScope

        acceptJob = newScope.launch {
            try {
                val ss = ServerSocket().apply {
                    reuseAddress = true
                    bind(InetSocketAddress(config.port))
                }
                serverSocket = ss
                boundPort = ss.localPort
                isRunning = true
                onLog("Servidor FTP ativo na porta $boundPort")
                onStateChanged(true, null)

                while (isActive && !ss.isClosed) {
                    val clientSocket = ss.accept()
                    val sessionId = UUID.randomUUID().toString()
                    val session = ClientSession(sessionId, clientSocket)
                    activeClients[sessionId] = session
                    notifyClients()

                    launch {
                        try {
                            session.run()
                        } finally {
                            activeClients.remove(sessionId)
                            notifyClients()
                        }
                    }
                }
            } catch (e: Exception) {
                if (isRunning) {
                    isRunning = false
                    onLog("Servidor FTP encerrado: ${e.message}")
                    onStateChanged(false, if (serverSocket == null) e.message else null)
                }
            } finally {
                isRunning = false
            }
        }
    }

    fun stop() {
        isRunning = false
        runCatching { serverSocket?.close() }
        serverSocket = null
        activeClients.values.forEach { it.close() }
        activeClients.clear()
        acceptJob?.cancel()
        scope?.cancel()
        scope = null
        notifyClients()
        onLog("Servidor FTP parado")
        onStateChanged(false, null)
    }

    fun restart() {
        stop()
        start()
    }

    private fun notifyClients() {
        val ips = activeClients.values.map { it.remoteIp }.distinct().sorted()
        onClientsChanged(activeClients.size, ips)
    }

    private inner class ClientSession(
        val id: String,
        private val controlSocket: Socket
    ) {
        val remoteIp: String = controlSocket.inetAddress?.hostAddress ?: "unknown"
        private var currentDir = "/"
        private var pendingUser: String? = null
        private var renameFrom: String? = null
        private val stagedFiles = mutableMapOf<String, File>()
        private val knownSizes = mutableMapOf<String, Long>()

        private var pasvServer: ServerSocket? = null
        private var activeTarget: Pair<String, Int>? = null

        private val reader = BufferedReader(InputStreamReader(controlSocket.getInputStream(), Charsets.UTF_8))
        private val writer = BufferedWriter(OutputStreamWriter(controlSocket.getOutputStream(), Charsets.UTF_8))

        fun run() {
            controlSocket.tcpNoDelay = true
            onLog("Conexão FTP iniciada de $remoteIp")
            send("220 CanonDrop Android FTP Server Ready")

            try {
                while (!controlSocket.isClosed) {
                    val rawLine = reader.readLine() ?: break
                    val line = rawLine.trim()
                    if (line.isEmpty()) continue
                    handleLine(line)
                }
            } catch (e: Exception) {
                if (!controlSocket.isClosed) {
                    onLog("Conexão encerrada ($remoteIp): ${e.message}")
                }
            } finally {
                onLog("Cliente desconectou ($remoteIp)")
                close()
            }
        }

        private fun send(msg: String) {
            runCatching {
                if (!msg.startsWith("211-")) {
                    onLog("← ${msg.replace("\r\n", " | ")}")
                }
                writer.write(if (msg.endsWith("\r\n")) msg else "$msg\r\n")
                writer.flush()
            }
        }

        private fun handleLine(line: String) {
            val spaceIdx = line.indexOf(' ')
            val cmd = (if (spaceIdx > 0) line.substring(0, spaceIdx) else line).uppercase()
            val arg = if (spaceIdx > 0) line.substring(spaceIdx + 1).trim() else ""

            if (cmd == "PASS") onLog("→ PASS ****") else onLog("→ $line")

            when (cmd) {
                "USER" -> {
                    pendingUser = arg
                    val cfg = configProvider()
                    if (cfg.allowAnonymous && (arg.equals("anonymous", true) || arg.equals("ftp", true) || arg.isEmpty())) {
                        send("230 Anonymous user logged in")
                    } else {
                        send("331 Password required for $arg")
                    }
                }
                "PASS" -> {
                    val cfg = configProvider()
                    if (cfg.allowAnonymous || (pendingUser == cfg.username && arg == cfg.password)) {
                        send("230 User logged in")
                    } else {
                        send("530 Login incorrect")
                    }
                }
                "SYST" -> send("215 UNIX Type: L8")
                "FEAT" -> send("211-Features:\r\n PASV\r\n EPSV\r\n SIZE\r\n UTF8\r\n TVFS\r\n211 End")
                "OPTS" -> send("200 Option accepted")
                "TYPE" -> send("200 Type set to ${arg.ifEmpty { "I" }.uppercase()}")
                "MODE" -> send("200 Mode set to S")
                "STRU" -> send("200 Structure set to F")
                "NOOP" -> send("200 OK")
                "PWD", "XPWD" -> send("257 \"$currentDir\" is current directory")
                "CWD" -> {
                    currentDir = normalizePath(arg)
                    send("250 Directory changed to $currentDir")
                }
                "CDUP", "XCUP" -> {
                    currentDir = normalizePath("..")
                    send("250 Directory changed to $currentDir")
                }
                "MKD", "XMKD" -> {
                    val target = normalizePath(arg)
                    send("257 \"$target\" directory created")
                }
                "RMD", "XRMD" -> send("250 Directory removed")
                "PASV" -> handlePasv(extended = false)
                "EPSV" -> handlePasv(extended = true)
                "PORT" -> handlePort(arg)
                "SIZE" -> handleSize(arg)
                "MDTM" -> send("550 File not found")
                "LIST", "NLST", "MLSD" -> handleList(cmd)
                "STOR", "APPE" -> handleStor(arg)
                "RNFR" -> {
                    renameFrom = normalizePath(arg)
                    send("350 Ready for RNTO")
                }
                "RNTO" -> handleRnto(arg)
                "DELE" -> handleDele(arg)
                "ABOR" -> {
                    closeDataChannel()
                    send("226 Abort successful")
                }
                "QUIT" -> {
                    send("221 Goodbye")
                    close()
                }
                else -> send("502 Command not implemented")
            }
        }

        private fun normalizePath(raw: String): String {
            val trimmed = raw.trim()
            if (trimmed.isEmpty() || trimmed == ".") return currentDir
            val combined = when {
                trimmed.startsWith("/") -> trimmed
                currentDir == "/" -> "/$trimmed"
                else -> "$currentDir/$trimmed"
            }
            val stack = ArrayDeque<String>()
            for (part in combined.split("/")) {
                when {
                    part.isEmpty() || part == "." -> continue
                    part == ".." -> if (stack.isNotEmpty()) stack.removeLast()
                    else -> stack.addLast(part)
                }
            }
            return "/" + stack.joinToString("/")
        }

        private fun closeDataChannel() {
            runCatching { pasvServer?.close() }
            pasvServer = null
            activeTarget = null
        }

        private fun handlePasv(extended: Boolean) {
            closeDataChannel()
            try {
                val ds = ServerSocket(0).apply { soTimeout = 20_000 }
                pasvServer = ds
                val port = ds.localPort
                if (extended) {
                    send("229 Entering Extended Passive Mode (|||$port|)")
                } else {
                    val localIp = controlSocket.localAddress?.hostAddress
                        ?.takeIf { it.count { c -> c == '.' } == 3 && it != "0.0.0.0" }
                        ?: localIpResolver(remoteIp)
                    val octets = localIp.split(".")
                    if (octets.size == 4) {
                        val p1 = port / 256
                        val p2 = port % 256
                        send("227 Entering Passive Mode (${octets[0]},${octets[1]},${octets[2]},${octets[3]},$p1,$p2).")
                    } else {
                        send("425 Can't resolve local IPv4 address")
                    }
                }
            } catch (e: Exception) {
                onLog("Erro PASV: ${e.message}")
                send("425 Can't open data connection")
            }
        }

        private fun handlePort(arg: String) {
            closeDataChannel()
            val nums = arg.split(",").mapNotNull { it.trim().toIntOrNull() }
            if (nums.size != 6 || nums.any { it !in 0..255 }) {
                send("501 Invalid PORT syntax")
                return
            }
            val host = "${nums[0]}.${nums[1]}.${nums[2]}.${nums[3]}"
            val port = nums[4] * 256 + nums[5]
            activeTarget = host to port
            send("200 PORT command successful")
        }

        private fun openDataSocket(): Socket? {
            val active = activeTarget
            if (active != null) {
                activeTarget = null
                return Socket().apply {
                    connect(InetSocketAddress(InetAddress.getByName(active.first), active.second), 10_000)
                }
            }
            val server = pasvServer ?: return null
            val socket = server.accept()
            runCatching { server.close() }
            pasvServer = null
            return socket
        }

        private fun handleSize(arg: String) {
            val vPath = normalizePath(arg)
            val size = knownSizes[vPath] ?: stagedFiles[vPath]?.takeIf { it.exists() }?.length()
            if (size != null) send("213 $size") else send("550 File not found")
        }

        private fun handleList(cmd: String) {
            send("150 Opening ASCII mode data connection for $cmd")
            runCatching {
                openDataSocket()?.use { ds ->
                    ds.getOutputStream().flush()
                }
            }
            closeDataChannel()
            send("226 Transfer complete")
        }

        private fun handleStor(arg: String) {
            val vPath = normalizePath(arg)
            val filename = vPath.substringAfterLast('/')
            if (filename.isEmpty()) {
                send("553 Invalid filename")
                return
            }

            stagingDir.mkdirs()
            val tempFile = File(stagingDir, "${UUID.randomUUID()}_$filename")
            send("150 Opening binary mode data connection for $filename")

            val startNs = System.nanoTime()
            var totalBytes = 0L
            var lastReportMs = System.currentTimeMillis()

            try {
                val dataSocket = openDataSocket()
                if (dataSocket == null) {
                    send("425 Can't open data connection")
                    return
                }
                dataSocket.use { ds ->
                    ds.receiveBufferSize = 262_144
                    val input = ds.getInputStream()
                    FileOutputStream(tempFile).use { fos ->
                        val buffer = ByteArray(131_072)
                        while (true) {
                            val read = input.read(buffer)
                            if (read <= 0) break
                            fos.write(buffer, 0, read)
                            totalBytes += read

                            val nowMs = System.currentTimeMillis()
                            if (nowMs - lastReportMs >= 100) {
                                lastReportMs = nowMs
                                val elapsedSec = ((System.nanoTime() - startNs) / 1_000_000_000.0).coerceAtLeast(0.001)
                                onProgress(FtpTransferProgress(filename, totalBytes, totalBytes / elapsedSec))
                            }
                        }
                        fos.fd.sync()
                    }
                }
                closeDataChannel()

                val durationSec = ((System.nanoTime() - startNs) / 1_000_000_000.0).coerceAtLeast(0.001)
                knownSizes[vPath] = totalBytes
                val mbps = (totalBytes / 1_048_576.0) / durationSec
                onLog("Recebido $filename (${formatBytes(totalBytes)}) em ${"%.2f".format(durationSec)}s (${"%.1f".format(mbps)} MB/s)")
                send("226 Transfer complete")

                if (isTemporaryFilename(filename)) {
                    stagedFiles[vPath] = tempFile
                    onLog("Aguardando RNFR/RNTO para $filename")
                } else {
                    onFileCompleted(
                        FtpCompletedFile(
                            tempFile = tempFile,
                            filename = filename,
                            virtualPath = vPath,
                            byteCount = totalBytes,
                            durationSeconds = durationSec,
                            remoteAddress = remoteIp
                        )
                    )
                }
            } catch (e: Exception) {
                tempFile.delete()
                closeDataChannel()
                onLog("Erro ao receber $filename: ${e.message}")
                send("426 Transfer aborted")
            }
        }

        private fun handleRnto(arg: String) {
            val from = renameFrom
            renameFrom = null
            if (from == null) {
                send("503 RNFR required")
                return
            }
            val toPath = normalizePath(arg)
            val newName = toPath.substringAfterLast('/')
            val staged = stagedFiles.remove(from)
            if (staged != null && staged.exists()) {
                val renamed = File(stagingDir, "${UUID.randomUUID()}_$newName")
                if (staged.renameTo(renamed)) {
                    val size = knownSizes[from] ?: renamed.length()
                    knownSizes[toPath] = size
                    send("250 Rename successful")
                    onFileCompleted(
                        FtpCompletedFile(
                            tempFile = renamed,
                            filename = newName,
                            virtualPath = toPath,
                            byteCount = size,
                            durationSeconds = 0.1,
                            remoteAddress = remoteIp
                        )
                    )
                } else {
                    send("550 Rename failed")
                }
            } else {
                send("250 Rename successful")
            }
        }

        private fun handleDele(arg: String) {
            val vPath = normalizePath(arg)
            knownSizes.remove(vPath)
            stagedFiles.remove(vPath)?.delete()
            send("250 File deleted")
        }

        fun close() {
            closeDataChannel()
            stagedFiles.values.forEach { it.delete() }
            stagedFiles.clear()
            runCatching { controlSocket.close() }
        }
    }

    companion object {
        fun isTemporaryFilename(name: String): Boolean {
            val lower = name.lowercase()
            return lower.endsWith(".tmp") || lower.endsWith(".part") || lower.startsWith("~") || lower.startsWith(".")
        }

        fun formatBytes(bytes: Long): String {
            return when {
                bytes >= 1_073_741_824 -> "%.2f GB".format(bytes / 1_073_741_824.0)
                bytes >= 1_048_576 -> "%.1f MB".format(bytes / 1_048_576.0)
                bytes >= 1024 -> "%.0f KB".format(bytes / 1024.0)
                else -> "$bytes B"
            }
        }
    }
}
