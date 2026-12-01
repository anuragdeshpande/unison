package dev.macdroid.core.sftp

import java.io.File
import java.net.URLDecoder
import java.nio.charset.StandardCharsets

enum class SftpAccessScope(val id: String, val label: String) {
    FullStorage("full_storage", "Full Internal Storage"),
    Downloads("downloads", "Downloads"),
    Documents("documents", "Documents"),
    Pictures("pictures", "Pictures"),
    DCIM("dcim", "Camera (DCIM)"),
    RelayFolder("relay", "Relay Folder"),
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

    /**
     * Converts a Storage Access Framework `content://com.android.externalstorage.documents/tree/...`
     * URI or raw path into a local POSIX filesystem directory path when possible.
     */
    fun resolveSafTreeUriPath(
        rawPath: String,
        externalStorageRoot: String = "/storage/emulated/0",
    ): String? {
        val trimmed = rawPath.trim()
        if (trimmed.isEmpty()) return null
        if (trimmed.startsWith("/")) {
            return trimmed.trimEnd('/').ifEmpty { "/" }
        }
        if (!trimmed.startsWith("content://")) return null

        val normalizedRoot = externalStorageRoot.trimEnd('/').ifEmpty { "/storage/emulated/0" }
        val decoded = runCatching { URLDecoder.decode(trimmed, StandardCharsets.UTF_8.name()) }
            .getOrDefault(trimmed)

        val docMarker = "/document/"
        val treeMarker = "/tree/"
        val token = when {
            decoded.contains(docMarker) -> decoded.substringAfterLast(docMarker)
            decoded.contains(treeMarker) -> decoded.substringAfterLast(treeMarker)
            else -> return null
        }.substringBefore('?')

        val colonIndex = token.indexOf(':')
        if (colonIndex < 0) return null
        val volume = token.substring(0, colonIndex)
        val relative = token.substring(colonIndex + 1).trimStart('/')

        val volumeRoot = if (volume.equals("primary", ignoreCase = true)) {
            normalizedRoot
        } else {
            "/storage/$volume"
        }
        return if (relative.isEmpty()) volumeRoot else "$volumeRoot/${relative.trimEnd('/')}"
    }
}
