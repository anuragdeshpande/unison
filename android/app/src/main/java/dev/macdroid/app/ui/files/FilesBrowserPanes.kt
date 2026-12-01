package dev.macdroid.app.ui.files

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.widget.Toast
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.DriveFileMove
import androidx.compose.material.icons.automirrored.rounded.Sort
import androidx.compose.material.icons.rounded.ArrowDownward
import androidx.compose.material.icons.rounded.ArrowUpward
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.CloudUpload
import androidx.compose.material.icons.rounded.CreateNewFolder
import androidx.compose.material.icons.rounded.Description
import androidx.compose.material.icons.rounded.Download
import androidx.compose.material.icons.rounded.Folder
import androidx.compose.material.icons.rounded.GridView
import androidx.compose.material.icons.rounded.MoreVert
import androidx.compose.material.icons.rounded.PhoneAndroid
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.ViewList
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedCard
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.macdroid.app.platform.files.MacFilesBridge
import dev.macdroid.app.platform.files.MacFilesUiState
import dev.macdroid.app.platform.files.PhoneFileBrowser
import dev.macdroid.app.platform.files.PhonePaneState
import dev.macdroid.app.service.ConnectionService
import dev.macdroid.core.files.BrowsableFileItem
import dev.macdroid.core.files.FileBrowserFilter
import dev.macdroid.core.files.FileSortField
import dev.macdroid.core.files.FileViewMode
import dev.macdroid.core.protocol.MacSharedRootBody

data class PaneFilterState(
    val query: String = "",
    val viewMode: FileViewMode = FileViewMode.LIST,
    val sortField: FileSortField = FileSortField.NAME,
    val ascending: Boolean = true,
    val foldersFirst: Boolean = true,
)

@Composable
fun PhoneBrowserPane(
    phoneState: PhonePaneState,
    browser: PhoneFileBrowser,
    connected: Boolean,
    writableMacRoots: List<MacSharedRootBody>,
    macFilesBridge: MacFilesBridge,
    onJumpToMacPane: () -> Unit,
) {
    val context = LocalContext.current
    var filter by remember { mutableStateOf(PaneFilterState()) }
    var actionTarget by remember { mutableStateOf<BrowsableFileItem?>(null) }

    val visibleItems = remember(phoneState.items, filter) {
        FileBrowserFilter.apply(
            items = phoneState.items,
            query = filter.query,
            sortField = filter.sortField,
            ascending = filter.ascending,
            foldersFirst = filter.foldersFirst,
        )
    }

    Column(Modifier.fillMaxSize()) {
        PaneHeaderBar(
            title = "Phone Storage",
            subtitle = phoneState.relativePath,
            canGoUp = browser.canNavigateUp(),
            filter = filter,
            onUp = { browser.navigateUp() },
            onRefresh = { browser.refresh() },
            onFilterChange = { filter = it },
        )

        if (!phoneState.hasAllFilesAccess && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Card(
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.secondaryContainer),
                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
            ) {
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        "Grant All Files access to browse your full phone storage",
                        style = MaterialTheme.typography.bodySmall,
                        modifier = Modifier.weight(1f),
                    )
                    TextButton(onClick = {
                        runCatching {
                            val intent = Intent(
                                Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                                Uri.parse("package:${context.packageName}"),
                            )
                            context.startActivity(intent)
                        }
                    }) { Text("Allow") }
                }
            }
        }

        PaneItemCollection(
            items = visibleItems,
            viewMode = filter.viewMode,
            emptyText = if (filter.query.isBlank()) "Folder is empty." else "No matching files.",
            onDirectoryClick = { browser.openSubdir(it.name) },
            onFileClick = { actionTarget = it },
        )
    }

    actionTarget?.let { target ->
        DropdownMenuHostDialog(
            title = target.name,
            connected = connected,
            writableRoots = writableMacRoots,
            onDismiss = { actionTarget = null },
            onCopyToMacDownloads = {
                val uri = browser.uriForFile(target.name)
                if (uri != null && connected) {
                    ConnectionService.sendFiles(context, listOf(uri))
                    Toast.makeText(context, "Copying ${target.name} to Mac Downloads…", Toast.LENGTH_SHORT).show()
                }
                actionTarget = null
            },
            onCopyToMacRoot = { root ->
                val uri = browser.uriForFile(target.name)
                if (uri != null && connected) {
                    macFilesBridge.uploadToRoot(root.id, listOf(uri), context)
                    Toast.makeText(context, "Uploading ${target.name} to ${root.name}…", Toast.LENGTH_SHORT).show()
                    onJumpToMacPane()
                }
                actionTarget = null
            },
            onMoveToMacDownloads = {
                val uri = browser.uriForFile(target.name)
                if (uri != null && connected) {
                    ConnectionService.sendFiles(context, listOf(uri))
                    browser.deleteFile(target.name)
                    Toast.makeText(context, "Moving ${target.name} to Mac…", Toast.LENGTH_SHORT).show()
                }
                actionTarget = null
            },
        )
    }
}

@Composable
fun MacBrowserPane(
    macState: MacFilesUiState,
    connected: Boolean,
    macFilesBridge: MacFilesBridge,
    onPickUploadFiles: () -> Unit,
) {
    val context = LocalContext.current
    var filter by remember { mutableStateOf(PaneFilterState()) }

    val selectedRoot = macState.selectedRoot
    val rawItems = remember(macState.roots, macState.entries, selectedRoot) {
        if (selectedRoot == null) {
            macState.roots.map { root ->
                BrowsableFileItem(
                    id = root.id,
                    name = root.name,
                    isDirectory = true,
                    sizeBytes = if (MacFilesBridge.isWriteOnly(root)) 1L else 0L,
                )
            }
        } else {
            macState.entries.map { entry ->
                BrowsableFileItem(
                    id = "${selectedRoot.id}:${entry.name}",
                    name = entry.name,
                    isDirectory = entry.isDirectory,
                    sizeBytes = entry.size,
                )
            }
        }
    }

    val visibleItems = remember(rawItems, filter) {
        FileBrowserFilter.apply(
            items = rawItems,
            query = filter.query,
            sortField = filter.sortField,
            ascending = filter.ascending,
            foldersFirst = filter.foldersFirst,
        )
    }

    Column(Modifier.fillMaxSize()) {
        PaneHeaderBar(
            title = selectedRoot?.name ?: "Mac Shared Folders",
            subtitle = when {
                !connected -> "Connect to your Mac"
                selectedRoot == null -> "Swipe right for Phone · Tap a folder"
                MacFilesBridge.isWriteOnly(selectedRoot) -> "Write-Only Drop Folder"
                else -> macState.currentPath
            },
            canGoUp = selectedRoot != null,
            filter = filter,
            onUp = { macFilesBridge.navigateUp() },
            onRefresh = {
                if (selectedRoot == null) macFilesBridge.refreshRoots() else macFilesBridge.refreshCurrentDirectory()
            },
            onFilterChange = { filter = it },
        )

        if (!connected) {
            Box(Modifier.fillMaxSize().padding(24.dp), contentAlignment = Alignment.Center) {
                Text("Connect to your Mac to browse shared folders.", color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            return
        }

        if (macState.loading) {
            LinearProgressIndicator(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp))
        }

        if (selectedRoot != null && MacFilesBridge.isWriteOnly(selectedRoot)) {
            Card(Modifier.fillMaxWidth().padding(16.dp)) {
                Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(selectedRoot.name, style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f))
                        AccessModeBadge(isWriteOnly = true)
                    }
                    Text(
                        "Write-Only folder on your Mac. Choose files here or swipe to the Phone pane to copy/move items into ${selectedRoot.name}.",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    FilledTonalButton(onClick = onPickUploadFiles) {
                        Icon(Icons.Rounded.CloudUpload, contentDescription = null)
                        Text("Choose Files to Upload", modifier = Modifier.padding(start = 8.dp))
                    }
                }
            }
            return
        }

        macState.error?.let { err ->
            Card(
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.errorContainer),
                modifier = Modifier.fillMaxWidth().padding(16.dp),
            ) {
                Text(err, modifier = Modifier.padding(16.dp), color = MaterialTheme.colorScheme.onErrorContainer)
            }
        }

        if (selectedRoot == null) {
            PaneItemCollection(
                items = visibleItems,
                viewMode = filter.viewMode,
                emptyText = if (filter.query.isBlank()) "No folders shared from your Mac yet." else "No matching shared folders.",
                trailingBadgeForItem = { item ->
                    val root = macState.roots.firstOrNull { it.id == item.id }
                    if (root != null) {
                        AccessModeBadge(isWriteOnly = MacFilesBridge.isWriteOnly(root))
                    }
                },
                onDirectoryClick = { item ->
                    macState.roots.firstOrNull { it.id == item.id }?.let { macFilesBridge.openRoot(it) }
                },
                onFileClick = {},
            )
        } else {
            PaneItemCollection(
                items = visibleItems,
                viewMode = filter.viewMode,
                emptyText = if (filter.query.isBlank()) "This folder is empty." else "No matching items.",
                onDirectoryClick = { macFilesBridge.openSubdir(it.name) },
                onFileClick = {
                    macFilesBridge.pullFile(it.name)
                    Toast.makeText(context, "Downloading ${it.name} to Phone…", Toast.LENGTH_SHORT).show()
                },
            )
        }
    }
}

@Composable
private fun PaneHeaderBar(
    title: String,
    subtitle: String,
    canGoUp: Boolean,
    filter: PaneFilterState,
    onUp: () -> Unit,
    onRefresh: () -> Unit,
    onFilterChange: (PaneFilterState) -> Unit,
) {
    var showSortMenu by remember { mutableStateOf(false) }

    Column(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
            if (canGoUp) {
                IconButton(onClick = onUp) {
                    Icon(Icons.AutoMirrored.Rounded.ArrowBack, contentDescription = "Up")
                }
            }
            Column(Modifier.weight(1f).padding(start = if (canGoUp) 0.dp else 8.dp)) {
                Text(title, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            IconButton(onClick = { onFilterChange(filter.copy(viewMode = if (filter.viewMode == FileViewMode.LIST) FileViewMode.GRID else FileViewMode.LIST)) }) {
                Icon(
                    if (filter.viewMode == FileViewMode.LIST) Icons.Rounded.GridView else Icons.Rounded.ViewList,
                    contentDescription = if (filter.viewMode == FileViewMode.LIST) "Switch to Grid view" else "Switch to List view",
                )
            }
            Box {
                IconButton(onClick = { showSortMenu = true }) {
                    Icon(Icons.AutoMirrored.Rounded.Sort, contentDescription = "Sort options")
                }
                DropdownMenu(expanded = showSortMenu, onDismissRequest = { showSortMenu = false }) {
                    FileSortField.entries.forEach { field ->
                        DropdownMenuItem(
                            text = { Text("Sort by ${field.label}") },
                            leadingIcon = {
                                if (filter.sortField == field) Icon(Icons.Rounded.Check, contentDescription = null)
                            },
                            onClick = {
                                onFilterChange(filter.copy(sortField = field))
                                showSortMenu = false
                            },
                        )
                    }
                    HorizontalDivider()
                    DropdownMenuItem(
                        text = { Text(if (filter.ascending) "Order: Ascending" else "Order: Descending") },
                        leadingIcon = {
                            Icon(if (filter.ascending) Icons.Rounded.ArrowUpward else Icons.Rounded.ArrowDownward, contentDescription = null)
                        },
                        onClick = {
                            onFilterChange(filter.copy(ascending = !filter.ascending))
                            showSortMenu = false
                        },
                    )
                    DropdownMenuItem(
                        text = { Text("Folders first") },
                        leadingIcon = {
                            if (filter.foldersFirst) Icon(Icons.Rounded.Check, contentDescription = null)
                        },
                        onClick = {
                            onFilterChange(filter.copy(foldersFirst = !filter.foldersFirst))
                            showSortMenu = false
                        },
                    )
                }
            }
            IconButton(onClick = onRefresh) {
                Icon(Icons.Rounded.Refresh, contentDescription = "Refresh")
            }
        }

        OutlinedTextField(
            value = filter.query,
            onValueChange = { onFilterChange(filter.copy(query = it)) },
            placeholder = { Text("Search folders & files…") },
            leadingIcon = { Icon(Icons.Rounded.Search, contentDescription = null) },
            trailingIcon = {
                if (filter.query.isNotEmpty()) {
                    IconButton(onClick = { onFilterChange(filter.copy(query = "")) }) {
                        Icon(Icons.Rounded.Close, contentDescription = "Clear search")
                    }
                }
            },
            singleLine = true,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 4.dp),
        )
    }
}

@Composable
private fun PaneItemCollection(
    items: List<BrowsableFileItem>,
    viewMode: FileViewMode,
    emptyText: String,
    trailingBadgeForItem: @Composable ((BrowsableFileItem) -> Unit)? = null,
    onDirectoryClick: (BrowsableFileItem) -> Unit,
    onFileClick: (BrowsableFileItem) -> Unit,
) {
    if (items.isEmpty()) {
        Box(Modifier.fillMaxSize().padding(24.dp), contentAlignment = Alignment.Center) {
            Text(emptyText, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        return
    }

    if (viewMode == FileViewMode.GRID) {
        LazyVerticalGrid(
            columns = GridCells.Fixed(2),
            contentPadding = PaddingValues(12.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier.fillMaxSize(),
        ) {
            items(items, key = { it.id }) { item ->
                OutlinedCard(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable { if (item.isDirectory) onDirectoryClick(item) else onFileClick(item) },
                ) {
                    Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Icon(
                                if (item.isDirectory) Icons.Rounded.Folder else Icons.Rounded.Description,
                                contentDescription = null,
                                tint = if (item.isDirectory) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                            Spacer(Modifier.weight(1f))
                            trailingBadgeForItem?.invoke(item)
                        }
                        Text(item.name, style = MaterialTheme.typography.titleSmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
                        Text(
                            if (item.isDirectory) "Folder" else formatBytes(item.sizeBytes),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
        }
    } else {
        LazyColumn(Modifier.fillMaxSize()) {
            items(items, key = { it.id }) { item ->
                ListItem(
                    headlineContent = { Text(item.name, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    supportingContent = { Text(if (item.isDirectory) "Folder" else formatBytes(item.sizeBytes)) },
                    leadingContent = {
                        Icon(
                            if (item.isDirectory) Icons.Rounded.Folder else Icons.Rounded.Description,
                            contentDescription = null,
                            tint = if (item.isDirectory) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    },
                    trailingContent = {
                        if (trailingBadgeForItem != null) {
                            trailingBadgeForItem(item)
                        } else if (!item.isDirectory) {
                            Icon(Icons.Rounded.MoreVert, contentDescription = "File actions", tint = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    },
                    modifier = Modifier.clickable {
                        if (item.isDirectory) onDirectoryClick(item) else onFileClick(item)
                    },
                )
            }
        }
    }
}

@Composable
private fun DropdownMenuHostDialog(
    title: String,
    connected: Boolean,
    writableRoots: List<MacSharedRootBody>,
    onDismiss: () -> Unit,
    onCopyToMacDownloads: () -> Unit,
    onCopyToMacRoot: (MacSharedRootBody) -> Unit,
    onMoveToMacDownloads: () -> Unit,
) {
    androidx.compose.material3.AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title, maxLines = 2, overflow = TextOverflow.Ellipsis) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                if (!connected) {
                    Text("Connect to your Mac to copy or move this file.", color = MaterialTheme.colorScheme.error)
                }
                ListItem(
                    headlineContent = { Text("Copy to Mac Downloads") },
                    leadingContent = { Icon(Icons.Rounded.CloudUpload, contentDescription = null) },
                    modifier = Modifier.clickable(enabled = connected, onClick = onCopyToMacDownloads),
                )
                ListItem(
                    headlineContent = { Text("Move to Mac Downloads") },
                    supportingContent = { Text("Sends to Mac and deletes local copy") },
                    leadingContent = { Icon(Icons.AutoMirrored.Rounded.DriveFileMove, contentDescription = null) },
                    modifier = Modifier.clickable(enabled = connected, onClick = onMoveToMacDownloads),
                )
                writableRoots.forEach { root ->
                    ListItem(
                        headlineContent = { Text("Upload to ${root.name}") },
                        supportingContent = { Text("Write-Only Mac folder") },
                        leadingContent = { Icon(Icons.Rounded.CreateNewFolder, contentDescription = null) },
                        modifier = Modifier.clickable(enabled = connected) { onCopyToMacRoot(root) },
                    )
                }
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss) { Text("Close") }
        },
    )
}

private fun formatBytes(bytes: Long): String = when {
    bytes < 1024 -> "$bytes B"
    bytes < 1024 * 1024 -> "${bytes / 1024} KB"
    else -> String.format("%.1f MB", bytes / (1024.0 * 1024.0))
}
