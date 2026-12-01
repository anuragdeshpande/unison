package dev.macdroid.app.platform.files

import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Environment
import androidx.core.content.FileProvider
import dev.macdroid.core.files.BrowsableFileItem
import java.io.File
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

data class PhonePaneState(
    val rootPath: String,
    val currentPath: String,
    val relativePath: String,
    val items: List<BrowsableFileItem> = emptyList(),
    val hasAllFilesAccess: Boolean = true,
    val error: String? = null,
)

class PhoneFileBrowser(private val context: Context) {
    private val rootDir: File = run {
        val ext = Environment.getExternalStorageDirectory()
        if (ext != null && ext.exists()) ext else Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
    }

    private var currentDir: File = initialDirectory()

    private val _state = MutableStateFlow(buildState())
    val state: StateFlow<PhonePaneState> = _state.asStateFlow()

    private fun initialDirectory(): File {
        val downloads = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
        return if (hasManageAllFiles()) rootDir else (downloads ?: rootDir)
    }

    fun refresh() {
        _state.value = buildState()
    }

    fun canNavigateUp(): Boolean {
        val cur = currentDir.canonicalFile
        val root = rootDir.canonicalFile
        return cur != root && cur.path.startsWith(root.path + File.separator)
    }

    fun openSubdir(name: String) {
        val candidate = File(currentDir, name)
        if (!candidate.exists() || !candidate.isDirectory) return
        val canRoot = rootDir.canonicalPath
        if (!candidate.canonicalPath.startsWith(canRoot)) return
        currentDir = candidate
        refresh()
    }

    fun navigateUp() {
        if (!canNavigateUp()) return
        currentDir = currentDir.parentFile ?: rootDir
        refresh()
    }

    fun uriForFile(name: String): Uri? {
        val target = File(currentDir, name)
        if (!target.exists() || !target.isFile) return null
        return runCatching {
            FileProvider.getUriForFile(context, "${context.packageName}.clipboard", target)
        }.getOrNull()
    }

    fun deleteFile(name: String): Boolean {
        val target = File(currentDir, name)
        val ok = runCatching { target.exists() && target.isFile && target.delete() }.getOrDefault(false)
        if (ok) refresh()
        return ok
    }

    private fun hasManageAllFiles(): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Environment.isExternalStorageManager()
        } else {
            true
        }

    private fun buildState(): PhonePaneState {
        val hasAll = hasManageAllFiles()
        if (!currentDir.exists() || !currentDir.isDirectory) {
            currentDir = initialDirectory()
        }
        val listed = runCatching {
            currentDir.listFiles()
                ?.filter { !it.name.startsWith(".") }
                ?.map { file ->
                    val isDir = file.isDirectory
                    BrowsableFileItem(
                        id = file.absolutePath,
                        name = file.name,
                        isDirectory = isDir,
                        sizeBytes = if (isDir) 0L else file.length(),
                        modifiedAtMs = file.lastModified(),
                    )
                }.orEmpty()
        }
        val rel = currentDir.canonicalPath.removePrefix(rootDir.canonicalPath).ifEmpty { "/" }
        return PhonePaneState(
            rootPath = rootDir.canonicalPath,
            currentPath = currentDir.canonicalPath,
            relativePath = rel,
            items = listed.getOrElse { emptyList() },
            hasAllFilesAccess = hasAll,
            error = listed.exceptionOrNull()?.localizedMessage,
        )
    }
}
