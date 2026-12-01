package dev.macdroid.app.ui.files

import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.CloudUpload
import androidx.compose.material.icons.rounded.Description
import androidx.compose.material.icons.rounded.Download
import androidx.compose.material.icons.rounded.Folder
import androidx.compose.material.icons.rounded.PhotoLibrary
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import dev.macdroid.app.graph
import dev.macdroid.app.platform.files.MacFilesBridge
import dev.macdroid.core.protocol.MacFileEntryBody
import dev.macdroid.core.protocol.MacSharedRootBody

@Composable
fun FilesScreen(viewModel: FilesViewModel = viewModel()) {
    val ui by viewModel.ui.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val macFilesBridge = context.graph.macFilesBridge
    val macFiles by macFilesBridge.state.collectAsStateWithLifecycle()
    val pickers = rememberSendPickers(viewModel::send)
    var subTab by rememberSaveable { mutableIntStateOf(0) }
    val uploadPicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        val targetId = macFiles.selectedRoot?.id
        if (uris.isNotEmpty() && targetId != null) {
            macFilesBridge.uploadToRoot(targetId, uris, context)
            Toast.makeText(context, "Uploading ${uris.size} file(s) to ${macFiles.selectedRoot?.name}", Toast.LENGTH_SHORT).show()
        }
    }

    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) {
        viewModel.refresh()
        if (ui.connected) macFilesBridge.refreshRoots()
    }

    LazyColumn(Modifier.fillMaxSize()) {
        item {
            Text(
                "Files",
                style = MaterialTheme.typography.headlineMedium,
                modifier = Modifier.padding(start = 24.dp, top = 16.dp, bottom = 8.dp),
            )
        }
        item {
            SingleChoiceSegmentedButtonRow(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 6.dp),
            ) {
                SegmentedButton(
                    selected = subTab == 0,
                    onClick = { subTab = 0 },
                    shape = SegmentedButtonDefaults.itemShape(index = 0, count = 2),
                ) { Text("Transfers") }
                SegmentedButton(
                    selected = subTab == 1,
                    onClick = {
                        subTab = 1
                        if (ui.connected) macFilesBridge.refreshRoots()
                    },
                    shape = SegmentedButtonDefaults.itemShape(index = 1, count = 2),
                ) { Text("Mac Files") }
            }
        }

        if (subTab == 0) {
            if (ui.folderProblem) {
                item {
                    Card(
                        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.errorContainer),
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
                    ) {
                        Text(
                            "Can't save to your chosen folder — choose it again in Settings. Until then Archipelago asks where to save each file.",
                            modifier = Modifier.padding(16.dp),
                            color = MaterialTheme.colorScheme.onErrorContainer,
                        )
                    }
                }
            }
            item { SendCard(ui.connected, pickers) }
            if (ui.snapshot.active.isNotEmpty()) {
                item { SectionTitle("In progress") }
                items(ui.snapshot.active, key = { it.id }) { record ->
                    TransferRow(
                        record, ui.snapshot.rates[record.id], { viewModel.cancel(record.id) }, { viewModel.retry(record.id) }, { context.openReceived(record, record.id !in ui.deleted) },
                        onChooseLocation = { context.startActivity(SaveAsActivity.intent(context, record.id, record.name, record.mime)) },
                    )
                }
            }
            item { SectionTitle("Recent") }
            if (ui.snapshot.history.isEmpty()) {
                item {
                    Text("Files you send or receive appear here.", color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(horizontal = 24.dp))
                }
            }
            items(ui.snapshot.history, key = { "h-" + it.id }) { record ->
                TransferRow(record, null, { viewModel.cancel(record.id) }, { viewModel.retry(record.id) }, { context.openReceived(record, record.id !in ui.deleted) }, savedFileExists = record.id !in ui.deleted)
            }
        } else {
            val selectedRoot = macFiles.selectedRoot
            if (!ui.connected) {
                item {
                    Card(Modifier.fillMaxWidth().padding(16.dp)) {
                        Text(
                            "Connect to your Mac to browse shared folders.",
                            modifier = Modifier.padding(16.dp),
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            } else if (selectedRoot == null) {
                item {
                    Row(
                        modifier = Modifier.fillMaxWidth().padding(start = 24.dp, end = 12.dp, top = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            "Shared Mac Folders",
                            style = MaterialTheme.typography.titleMedium,
                            modifier = Modifier.weight(1f),
                        )
                        IconButton(onClick = { macFilesBridge.refreshRoots() }) {
                            Icon(Icons.Rounded.Refresh, contentDescription = "Refresh folders")
                        }
                    }
                }
                if (macFiles.loading) {
                    item { LinearProgressIndicator(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp)) }
                }
                if (macFiles.roots.isEmpty()) {
                    item {
                        Card(Modifier.fillMaxWidth().padding(16.dp)) {
                            Text(
                                "No folders shared from your Mac yet. Add Read-Only or Write-Only folders under Relay → Files on your Mac.",
                                modifier = Modifier.padding(16.dp),
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                } else {
                    items(macFiles.roots, key = { it.id }) { root ->
                        MacRootRow(root = root, onClick = { macFilesBridge.openRoot(root) })
                    }
                }
            } else {
                item {
                    Row(
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        IconButton(onClick = { macFilesBridge.navigateUp() }) {
                            Icon(Icons.AutoMirrored.Rounded.ArrowBack, contentDescription = "Back")
                        }
                        Column(Modifier.weight(1f)) {
                            Text(selectedRoot.name, style = MaterialTheme.typography.titleMedium)
                            Text(
                                if (MacFilesBridge.isWriteOnly(selectedRoot)) "Write-Only Drop Folder" else macFiles.currentPath,
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        AccessModeBadge(isWriteOnly = MacFilesBridge.isWriteOnly(selectedRoot))
                        if (!MacFilesBridge.isWriteOnly(selectedRoot)) {
                            IconButton(onClick = { macFilesBridge.refreshCurrentDirectory() }) {
                                Icon(Icons.Rounded.Refresh, contentDescription = "Refresh")
                            }
                        }
                    }
                }
                if (MacFilesBridge.isWriteOnly(selectedRoot)) {
                    item {
                        Card(Modifier.fillMaxWidth().padding(16.dp)) {
                            Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                                Text("Upload to ${selectedRoot.name}", style = MaterialTheme.typography.titleMedium)
                                Text(
                                    "This folder is configured as Write-Only on your Mac. Browsing and downloading existing files are disabled.",
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                                FilledTonalButton(onClick = { uploadPicker.launch(arrayOf("*/*")) }) {
                                    Icon(Icons.Rounded.CloudUpload, contentDescription = null)
                                    Text("Choose Files to Upload", modifier = Modifier.padding(start = 8.dp))
                                }
                            }
                        }
                    }
                } else {
                    if (macFiles.loading) {
                        item { LinearProgressIndicator(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp)) }
                    }
                    macFiles.error?.let { err ->
                        item {
                            Card(
                                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.errorContainer),
                                modifier = Modifier.fillMaxWidth().padding(16.dp),
                            ) {
                                Text(err, modifier = Modifier.padding(16.dp), color = MaterialTheme.colorScheme.onErrorContainer)
                            }
                        }
                    }
                    if (!macFiles.loading && macFiles.error == null && macFiles.entries.isEmpty()) {
                        item {
                            Text(
                                "This folder is empty.",
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(24.dp),
                            )
                        }
                    }
                    items(macFiles.entries, key = { "${it.isDirectory}-${it.name}" }) { entry ->
                        MacEntryRow(
                            entry = entry,
                            onClick = {
                                if (entry.isDirectory) {
                                    macFilesBridge.openSubdir(entry.name)
                                } else {
                                    macFilesBridge.pullFile(entry.name)
                                    Toast.makeText(context, "Downloading ${entry.name} from Mac…", Toast.LENGTH_SHORT).show()
                                }
                            },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun MacRootRow(root: MacSharedRootBody, onClick: () -> Unit) {
    val isWriteOnly = MacFilesBridge.isWriteOnly(root)
    ListItem(
        headlineContent = { Text(root.name) },
        supportingContent = { Text(root.path) },
        leadingContent = { Icon(Icons.Rounded.Folder, contentDescription = null) },
        trailingContent = { AccessModeBadge(isWriteOnly = isWriteOnly) },
        modifier = Modifier.clickable(onClick = onClick),
    )
}

@Composable
private fun MacEntryRow(entry: MacFileEntryBody, onClick: () -> Unit) {
    ListItem(
        headlineContent = { Text(entry.name) },
        supportingContent = { Text(if (entry.isDirectory) "Folder" else "${entry.size} bytes") },
        leadingContent = {
            Icon(
                if (entry.isDirectory) Icons.Rounded.Folder else Icons.Rounded.Description,
                contentDescription = null,
            )
        },
        trailingContent = {
            if (!entry.isDirectory) {
                OutlinedButton(onClick = onClick) {
                    Icon(Icons.Rounded.Download, contentDescription = "Download")
                    Text("Get", modifier = Modifier.padding(start = 6.dp))
                }
            } else {
                TextButton(onClick = onClick) { Text("Open") }
            }
        },
        modifier = Modifier.clickable(onClick = onClick),
    )
}

@Composable
fun AccessModeBadge(isWriteOnly: Boolean) {
    val bg = if (isWriteOnly) Color(0x22FF9F0A) else Color(0x220A84FF)
    val fg = if (isWriteOnly) Color(0xFFD97706) else Color(0xFF0A84FF)
    Surface(color = bg, shape = RoundedCornerShape(999.dp)) {
        Text(
            text = if (isWriteOnly) "Write-Only" else "Read-Only",
            color = fg,
            style = MaterialTheme.typography.labelSmall,
            fontWeight = FontWeight.SemiBold,
            modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp),
        )
    }
}

@Composable
fun SendCard(connected: Boolean, pickers: SendPickers) {
    Card(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
        Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text("Send to Mac", style = MaterialTheme.typography.titleMedium)
            if (!connected) Text("Connect to your Mac first", color = MaterialTheme.colorScheme.onSurfaceVariant)
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                FilledTonalButton(onClick = pickers.pickPhotos, enabled = connected) {
                    Icon(Icons.Rounded.PhotoLibrary, contentDescription = null)
                    Text("Photos", modifier = Modifier.padding(start = 8.dp))
                }
                FilledTonalButton(onClick = pickers.pickFiles, enabled = connected) {
                    Icon(Icons.Rounded.Description, contentDescription = null)
                    Text("Files", modifier = Modifier.padding(start = 8.dp))
                }
            }
        }
    }
}

@Composable
private fun SectionTitle(title: String) {
    Text(title, style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary,
        modifier = Modifier.padding(start = 24.dp, top = 20.dp, bottom = 4.dp))
}
