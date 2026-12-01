package dev.macdroid.core.sftp

import java.io.File

enum class SftpAccessScope(val id: String, val label: String) {
    RelayFolder("relay", "Relay Received Folder"),
    Downloads("downloads", "Downloads Folder"),
    CustomFolder("custom", "Custom Folder"),
    ;

    companion object {
        fun fromId(id: String?): SftpAccessScope = entries.firstOrNull { it.id == id } ?: RelayFolder
    }
}

data class SftpConfig(
    val enabled: Boolean = false,
    val scope: SftpAccessScope = SftpAccessScope.RelayFolder,
    val customRootPath: String? = null,
    val readOnly: Boolean = false,
    val port: Int = 2222,
    val username: String = "relay",
)

object SftpAccessPolicy {
    /**
     * Resolves a client-requested SFTP path strictly inside [rootDir].
     * Returns null on any path traversal (`..`, NUL bytes, symlink/canonical escape)
     * or if a write operation is attempted when [readOnly] is true.
     */
    fun resolveJailedPath(rootDir: File, requestedPath: String, readOnly: Boolean, isWrite: Boolean): File? {
        if (readOnly && isWrite) return null
        if (requestedPath.contains('\u0000')) return null
        val canonicalRoot = runCatching { rootDir.canonicalFile }.getOrNull() ?: return null
        val cleaned = requestedPath.trim().trimStart('/')
        val candidate = if (cleaned.isEmpty() || cleaned == ".") canonicalRoot else File(canonicalRoot, cleaned)
        val canonicalTarget = runCatching { candidate.canonicalFile }.getOrNull() ?: return null
        val rootPath = canonicalRoot.path
        val targetPath = canonicalTarget.path
        val inside = targetPath == rootPath || targetPath.startsWith(rootPath + File.separator)
        return if (inside) canonicalTarget else null
    }
}
