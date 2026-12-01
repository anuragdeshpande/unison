package dev.macdroid.app.platform.files

import android.content.Context
import android.net.Uri
import dev.macdroid.app.service.ConnectionService
import dev.macdroid.core.connection.ConnectionManager
import dev.macdroid.core.connection.ConnectionState
import dev.macdroid.core.protocol.MacFileEntryBody
import dev.macdroid.core.protocol.MacFilesListRequestBody
import dev.macdroid.core.protocol.MacFilesPullRequestBody
import dev.macdroid.core.protocol.MacFilesUploadTargetBody
import dev.macdroid.core.protocol.MacSharedRootBody
import dev.macdroid.core.protocol.Message
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class MacFilesUiState(
    val roots: List<MacSharedRootBody> = emptyList(),
    val selectedRoot: MacSharedRootBody? = null,
    val currentPath: String = "/",
    val entries: List<MacFileEntryBody> = emptyList(),
    val loading: Boolean = false,
    val error: String? = null,
)

class MacFilesBridge(
    private val connectionManager: ConnectionManager,
    private val scope: CoroutineScope,
) {
    private val _state = MutableStateFlow(MacFilesUiState())
    val state: StateFlow<MacFilesUiState> = _state.asStateFlow()

    private var started = false

    fun start() {
        if (started) return
        started = true
        scope.launch {
            connectionManager.state.collect { conn ->
                if (conn is ConnectionState.Connected) {
                    refreshRoots()
                }
            }
        }
        scope.launch {
            connectionManager.incoming.collect { message ->
                when (message) {
                    is Message.MacFilesRootsList -> {
                        val roots = message.body.roots
                        _state.update { current ->
                            val updatedSelected = current.selectedRoot?.let { sel ->
                                roots.firstOrNull { it.id == sel.id }
                            }
                            current.copy(
                                roots = roots,
                                selectedRoot = updatedSelected,
                                loading = false,
                            )
                        }
                    }
                    is Message.MacFilesEntries -> {
                        val body = message.body
                        _state.update { current ->
                            if (current.selectedRoot?.id == body.rootId) {
                                current.copy(
                                    currentPath = body.path.ifBlank { "/" },
                                    entries = body.entries,
                                    loading = false,
                                    error = body.error,
                                )
                            } else {
                                current
                            }
                        }
                    }
                    else -> Unit
                }
            }
        }
    }

    fun refreshRoots() {
        _state.update { it.copy(loading = true, error = null) }
        connectionManager.send(Message.MacFilesRootsGet)
    }

    fun openRoot(root: MacSharedRootBody) {
        if (isWriteOnly(root)) {
            _state.update {
                it.copy(
                    selectedRoot = root,
                    currentPath = "/",
                    entries = emptyList(),
                    loading = false,
                    error = null,
                )
            }
            return
        }
        _state.update {
            it.copy(
                selectedRoot = root,
                currentPath = "/",
                entries = emptyList(),
                loading = true,
                error = null,
            )
        }
        connectionManager.send(Message.MacFilesList(MacFilesListRequestBody(root.id, "/")))
    }

    fun openSubdir(dirName: String) {
        val root = _state.value.selectedRoot ?: return
        val nextPath = joinPath(_state.value.currentPath, dirName)
        _state.update { it.copy(currentPath = nextPath, loading = true, error = null) }
        connectionManager.send(Message.MacFilesList(MacFilesListRequestBody(root.id, nextPath)))
    }

    fun refreshCurrentDirectory() {
        val root = _state.value.selectedRoot ?: return
        if (isWriteOnly(root)) return
        val path = _state.value.currentPath
        _state.update { it.copy(loading = true, error = null) }
        connectionManager.send(Message.MacFilesList(MacFilesListRequestBody(root.id, path)))
    }

    fun navigateUp() {
        val current = _state.value
        val root = current.selectedRoot ?: return
        val normalized = current.currentPath.trim().trim('/')
        if (normalized.isEmpty()) {
            closeRoot()
            return
        }
        val parent = normalized.substringBeforeLast('/', "")
        val nextPath = if (parent.isEmpty()) "/" else "/$parent"
        _state.update { it.copy(currentPath = nextPath, loading = true, error = null) }
        connectionManager.send(Message.MacFilesList(MacFilesListRequestBody(root.id, nextPath)))
    }

    fun closeRoot() {
        _state.update {
            it.copy(
                selectedRoot = null,
                currentPath = "/",
                entries = emptyList(),
                loading = false,
                error = null,
            )
        }
    }

    fun pullFile(fileName: String) {
        val root = _state.value.selectedRoot ?: return
        val fullPath = joinPath(_state.value.currentPath, fileName)
        connectionManager.send(Message.MacFilesPull(MacFilesPullRequestBody(root.id, fullPath)))
    }

    fun uploadToRoot(rootId: String, uris: List<Uri>, context: Context) {
        if (uris.isEmpty()) return
        connectionManager.send(Message.MacFilesUploadTarget(MacFilesUploadTargetBody(rootId, null)))
        ConnectionService.sendFiles(context, uris)
    }

    fun writableRoots(): List<MacSharedRootBody> = _state.value.roots.filter(::isWriteOnly)

    companion object {
        fun isWriteOnly(root: MacSharedRootBody): Boolean =
            root.mode.equals("write_only", ignoreCase = true) || root.mode.equals("writeOnly", ignoreCase = true)

        private fun joinPath(base: String, segment: String): String {
            val cleanBase = base.trim().trim('/')
            val cleanSeg = segment.trim().trim('/')
            return if (cleanBase.isEmpty()) "/$cleanSeg" else "/$cleanBase/$cleanSeg"
        }
    }
}
