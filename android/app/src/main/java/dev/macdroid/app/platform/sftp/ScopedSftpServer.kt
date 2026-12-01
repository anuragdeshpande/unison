package dev.macdroid.app.platform.sftp

import android.content.Context
import dev.macdroid.core.connection.ConnectionManager
import dev.macdroid.core.connection.ConnectionState
import dev.macdroid.core.protocol.Message
import dev.macdroid.core.protocol.SftpStatusBody
import dev.macdroid.core.sftp.SftpAccessPolicy
import dev.macdroid.core.sftp.SftpAccessScope
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.net.Inet4Address
import java.net.NetworkInterface
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.security.SecureRandom
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * Toggleable, path-jailed SFTP v3 server on Android allowing Mac file managers and CLI tools
 * to browse and transfer files strictly within the user-selected root directory ([SftpAccessScope]).
 */
class ScopedSftpServer(
    private val context: Context,
    val prefs: SftpPrefs,
    private val manager: ConnectionManager,
    private val scope: CoroutineScope,
) {
    private val _status = MutableStateFlow(buildStatus(enabled = false, port = prefs.config.value.port))
    val status: StateFlow<SftpStatusBody> = _status.asStateFlow()

    private val random = SecureRandom()
    private val sessionPassword = generatePassword()
    private var acceptJob: Job? = null
    private var serverSocket: ServerSocket? = null

    fun startBridge() {
        if (prefs.config.value.enabled) {
            startServer()
        }
        scope.launch {
            manager.state.collect { state ->
                if (state is ConnectionState.Connected) {
                    manager.send(Message.SftpStatus(_status.value))
                }
            }
        }
        scope.launch {
            manager.incoming.collect { msg ->
                if (msg is Message.SftpControl) {
                    setEnabled(msg.body.enable)
                }
            }
        }
    }

    fun setEnabled(enable: Boolean) {
        prefs.update { it.copy(enabled = enable) }
        if (enable) startServer() else stopServer()
    }

    fun setScope(accessScope: SftpAccessScope, customPath: String? = null) {
        prefs.update {
            it.copy(
                scope = accessScope,
                customRootPath = customPath ?: it.customRootPath,
            )
        }
        publishStatus()
    }

    fun setReadOnly(readOnly: Boolean) {
        prefs.update { it.copy(readOnly = readOnly) }
        publishStatus()
    }

    @Synchronized
    private fun startServer() {
        if (acceptJob?.isActive == true) {
            publishStatus()
            return
        }
        val cfg = prefs.config.value
        val bound = runCatching { ServerSocket(cfg.port) }.getOrElse { ServerSocket(0) }
        serverSocket = bound
        val boundPort = bound.localPort
        _status.value = buildStatus(enabled = true, port = boundPort)
        manager.send(Message.SftpStatus(_status.value))

        acceptJob = scope.launch(Dispatchers.IO) {
            while (isActive && !bound.isClosed) {
                val client = runCatching { bound.accept() }.getOrNull() ?: break
                launch { handleSftpClient(client) }
            }
        }
    }

    @Synchronized
    private fun stopServer() {
        acceptJob?.cancel()
        acceptJob = null
        runCatching { serverSocket?.close() }
        serverSocket = null
        publishStatus()
    }

    private fun publishStatus() {
        val cfg = prefs.config.value
        val port = serverSocket?.localPort ?: cfg.port
        val body = buildStatus(enabled = serverSocket != null && cfg.enabled, port = port)
        _status.value = body
        manager.send(Message.SftpStatus(body))
    }

    private fun buildStatus(enabled: Boolean, port: Int): SftpStatusBody {
        val cfg = prefs.config.value
        val root = prefs.resolveRootDirectory(cfg)
        return SftpStatusBody(
            enabled = enabled,
            host = resolveWifiIpv4() ?: "0.0.0.0",
            port = port,
            username = cfg.username,
            password = if (enabled) sessionPassword else null,
            rootLabel = "${cfg.scope.label} (${root.name})",
            readOnly = cfg.readOnly,
        )
    }

    /** Handles binary length-prefixed SFTP v3 frames (SSH_FXP_INIT/OPENDIR/READDIR/OPEN/READ/WRITE/STAT). */
    private fun handleSftpClient(socket: Socket) {
        socket.use { sock ->
            val input = DataInputStream(sock.getInputStream())
            val output = DataOutputStream(sock.getOutputStream())
            val openFiles = ConcurrentHashMap<String, File>()
            val listedDirs = ConcurrentHashMap<String, Boolean>()

            while (!sock.isClosed) {
                val length = runCatching { input.readInt() }.getOrNull() ?: break
                if (length <= 0 || length > 16 * 1024 * 1024) break
                val packet = ByteArray(length)
                input.readFully(packet)
                val buf = ByteBuffer.wrap(packet)
                val type = buf.get().toInt() and 0xFF
                val cfg = prefs.config.value
                val root = prefs.resolveRootDirectory(cfg)

                when (type) {
                    SSH_FXP_INIT -> {
                        val out = ByteBuffer.allocate(9).putInt(5).put(SSH_FXP_VERSION.toByte()).putInt(3).array()
                        output.write(out)
                        output.flush()
                    }
                    SSH_FXP_REALPATH -> {
                        val reqId = buf.getInt()
                        val path = readSftpString(buf)
                        val jailed = SftpAccessPolicy.resolveJailedPath(root, path, cfg.readOnly, isWrite = false) ?: root
                        val rel = jailed.relativeToOrSelf(root).path.let { if (it.isEmpty()) "/" else "/$it" }
                        writeNameResponse(output, reqId, listOf(rel to jailed))
                    }
                    SSH_FXP_STAT, SSH_FXP_LSTAT -> {
                        val reqId = buf.getInt()
                        val path = readSftpString(buf)
                        val target = SftpAccessPolicy.resolveJailedPath(root, path, cfg.readOnly, isWrite = false)
                        if (target == null || !target.exists()) {
                            writeStatus(output, reqId, SSH_FX_NO_SUCH_FILE, "Unavailable or outside shared folder")
                        } else {
                            writeAttrsResponse(output, reqId, target)
                        }
                    }
                    SSH_FXP_OPENDIR -> {
                        val reqId = buf.getInt()
                        val path = readSftpString(buf)
                        val dir = SftpAccessPolicy.resolveJailedPath(root, path, cfg.readOnly, isWrite = false)
                        if (dir == null || !dir.isDirectory) {
                            writeStatus(output, reqId, SSH_FX_NO_SUCH_FILE, "Directory unavailable")
                        } else {
                            val handle = UUID.randomUUID().toString()
                            openFiles[handle] = dir
                            listedDirs[handle] = false
                            writeHandle(output, reqId, handle)
                        }
                    }
                    SSH_FXP_READDIR -> {
                        val reqId = buf.getInt()
                        val handle = readSftpString(buf)
                        val dir = openFiles[handle]
                        if (dir == null || listedDirs[handle] == true) {
                            writeStatus(output, reqId, SSH_FX_EOF, "EOF")
                        } else {
                            listedDirs[handle] = true
                            val entries = dir.listFiles()?.sortedBy { it.name.lowercase() }?.map { it.name to it }.orEmpty()
                            writeNameResponse(output, reqId, entries)
                        }
                    }
                    SSH_FXP_OPEN -> {
                        val reqId = buf.getInt()
                        val path = readSftpString(buf)
                        val pflags = buf.getInt()
                        val wantsWrite = (pflags and (SSH_FXF_WRITE or SSH_FXF_CREAT or SSH_FXF_TRUNC)) != 0
                        val target = SftpAccessPolicy.resolveJailedPath(root, path, cfg.readOnly, isWrite = wantsWrite)
                        if (target == null) {
                            writeStatus(output, reqId, SSH_FX_PERMISSION_DENIED, "Access denied by Relay SFTP policy")
                        } else {
                            if (wantsWrite && !target.exists()) {
                                target.parentFile?.mkdirs()
                                target.createNewFile()
                            }
                            if (!target.exists() || target.isDirectory) {
                                writeStatus(output, reqId, SSH_FX_NO_SUCH_FILE, "Not found")
                            } else {
                                val handle = UUID.randomUUID().toString()
                                openFiles[handle] = target
                                writeHandle(output, reqId, handle)
                            }
                        }
                    }
                    SSH_FXP_READ -> {
                        val reqId = buf.getInt()
                        val handle = readSftpString(buf)
                        val offset = buf.getLong()
                        val len = buf.getInt().coerceIn(1, 256 * 1024)
                        val file = openFiles[handle]
                        if (file == null || !file.isFile) {
                            writeStatus(output, reqId, SSH_FX_FAILURE, "Bad handle")
                        } else {
                            val chunk = java.io.RandomAccessFile(file, "r").use { raf ->
                                if (offset >= raf.length()) ByteArray(0) else {
                                    raf.seek(offset)
                                    val arr = ByteArray(minOf(len.toLong(), raf.length() - offset).toInt())
                                    raf.readFully(arr)
                                    arr
                                }
                            }
                            if (chunk.isEmpty()) writeStatus(output, reqId, SSH_FX_EOF, "EOF")
                            else writeData(output, reqId, chunk)
                        }
                    }
                    SSH_FXP_WRITE -> {
                        val reqId = buf.getInt()
                        val handle = readSftpString(buf)
                        val offset = buf.getLong()
                        val data = readSftpBytes(buf)
                        val file = openFiles[handle]
                        if (cfg.readOnly || file == null) {
                            writeStatus(output, reqId, SSH_FX_PERMISSION_DENIED, "Read-only or invalid handle")
                        } else {
                            java.io.RandomAccessFile(file, "rw").use { raf ->
                                raf.seek(offset)
                                raf.write(data)
                            }
                            writeStatus(output, reqId, SSH_FX_OK, "OK")
                        }
                    }
                    SSH_FXP_CLOSE -> {
                        val reqId = buf.getInt()
                        val handle = readSftpString(buf)
                        openFiles.remove(handle)
                        listedDirs.remove(handle)
                        writeStatus(output, reqId, SSH_FX_OK, "Closed")
                    }
                    SSH_FXP_REMOVE -> {
                        val reqId = buf.getInt()
                        val path = readSftpString(buf)
                        val target = SftpAccessPolicy.resolveJailedPath(root, path, cfg.readOnly, isWrite = true)
                        if (cfg.readOnly || target == null) {
                            writeStatus(output, reqId, SSH_FX_PERMISSION_DENIED, "Delete denied by Relay SFTP policy")
                        } else if (!target.exists() || target == root) {
                            writeStatus(output, reqId, SSH_FX_NO_SUCH_FILE, "File not found")
                        } else if (target.delete()) {
                            writeStatus(output, reqId, SSH_FX_OK, "Removed")
                        } else {
                            writeStatus(output, reqId, SSH_FX_FAILURE, "Unable to delete file")
                        }
                    }
                    else -> {
                        val reqId = if (buf.remaining() >= 4) buf.getInt() else 0
                        writeStatus(output, reqId, SSH_FX_OP_UNSUPPORTED, "Unsupported op $type")
                    }
                }
            }
        }
    }

    private fun readSftpString(buf: ByteBuffer): String = String(readSftpBytes(buf), Charsets.UTF_8)

    private fun readSftpBytes(buf: ByteBuffer): ByteArray {
        val len = buf.getInt().coerceIn(0, buf.remaining())
        return ByteArray(len).also { buf.get(it) }
    }

    private fun writeSftpString(out: DataOutputStream, text: String) {
        val bytes = text.toByteArray(Charsets.UTF_8)
        out.writeInt(bytes.size)
        out.write(bytes)
    }

    private fun writeFrame(out: DataOutputStream, payload: ByteArray) {
        out.writeInt(payload.size)
        out.write(payload)
        out.flush()
    }

    private fun writeStatus(out: DataOutputStream, reqId: Int, code: Int, message: String) {
        val baos = ByteArrayOutputStream()
        DataOutputStream(baos).use { d ->
            d.writeByte(SSH_FXP_STATUS)
            d.writeInt(reqId)
            d.writeInt(code)
            writeSftpString(d, message)
            writeSftpString(d, "en")
        }
        writeFrame(out, baos.toByteArray())
    }

    private fun writeHandle(out: DataOutputStream, reqId: Int, handle: String) {
        val baos = ByteArrayOutputStream()
        DataOutputStream(baos).use { d ->
            d.writeByte(SSH_FXP_HANDLE)
            d.writeInt(reqId)
            writeSftpString(d, handle)
        }
        writeFrame(out, baos.toByteArray())
    }

    private fun writeData(out: DataOutputStream, reqId: Int, data: ByteArray) {
        val baos = ByteArrayOutputStream()
        DataOutputStream(baos).use { d ->
            d.writeByte(SSH_FXP_DATA)
            d.writeInt(reqId)
            d.writeInt(data.size)
            d.write(data)
        }
        writeFrame(out, baos.toByteArray())
    }

    private fun writeAttrsResponse(out: DataOutputStream, reqId: Int, file: File) {
        val baos = ByteArrayOutputStream()
        DataOutputStream(baos).use { d ->
            d.writeByte(SSH_FXP_ATTRS)
            d.writeInt(reqId)
            writeAttrs(d, file)
        }
        writeFrame(out, baos.toByteArray())
    }

    private fun writeNameResponse(out: DataOutputStream, reqId: Int, items: List<Pair<String, File>>) {
        val baos = ByteArrayOutputStream()
        DataOutputStream(baos).use { d ->
            d.writeByte(SSH_FXP_NAME)
            d.writeInt(reqId)
            d.writeInt(items.size)
            for ((name, file) in items) {
                writeSftpString(d, name)
                writeSftpString(d, name)
                writeAttrs(d, file)
            }
        }
        writeFrame(out, baos.toByteArray())
    }

    private fun writeAttrs(d: DataOutputStream, file: File) {
        d.writeInt(0x01 or 0x04) // size + permissions
        d.writeLong(if (file.isDirectory) 0L else file.length())
        d.writeInt(if (file.isDirectory) 0x41ED else 0x81A4)
    }

    private fun generatePassword(): String {
        val alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789"
        return (1..12).map { alphabet[random.nextInt(alphabet.length)] }.joinToString("")
    }

    private fun resolveWifiIpv4(): String? = runCatching {
        NetworkInterface.getNetworkInterfaces().toList()
            .asSequence()
            .filter { !it.isLoopback && it.isUp }
            .flatMap { it.inetAddresses.toList().asSequence() }
            .filterIsInstance<Inet4Address>()
            .mapNotNull { it.hostAddress }
            .firstOrNull()
    }.getOrNull()

    companion object {
        private const val SSH_FXP_INIT = 1
        private const val SSH_FXP_VERSION = 2
        private const val SSH_FXP_OPEN = 3
        private const val SSH_FXP_CLOSE = 4
        private const val SSH_FXP_READ = 5
        private const val SSH_FXP_WRITE = 6
        private const val SSH_FXP_LSTAT = 7
        private const val SSH_FXP_OPENDIR = 11
        private const val SSH_FXP_READDIR = 12
        private const val SSH_FXP_REMOVE = 13
        private const val SSH_FXP_REALPATH = 16
        private const val SSH_FXP_STAT = 17
        private const val SSH_FXP_STATUS = 101
        private const val SSH_FXP_HANDLE = 102
        private const val SSH_FXP_DATA = 103
        private const val SSH_FXP_NAME = 104
        private const val SSH_FXP_ATTRS = 105

        private const val SSH_FX_OK = 0
        private const val SSH_FX_EOF = 1
        private const val SSH_FX_NO_SUCH_FILE = 2
        private const val SSH_FX_PERMISSION_DENIED = 3
        private const val SSH_FX_FAILURE = 4
        private const val SSH_FX_OP_UNSUPPORTED = 8

        private const val SSH_FXF_WRITE = 0x00000002
        private const val SSH_FXF_CREAT = 0x00000008
        private const val SSH_FXF_TRUNC = 0x00000010
    }
}
