package dev.macdroid.app.ui.files

import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Description
import androidx.compose.material.icons.rounded.Laptop
import androidx.compose.material.icons.rounded.PhoneAndroid
import androidx.compose.material.icons.rounded.PhotoLibrary
import androidx.compose.material.icons.rounded.SwapVert
import androidx.compose.material3.Badge
import androidx.compose.material3.BadgedBox
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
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
import dev.macdroid.app.platform.files.PhoneFileBrowser
import kotlinx.coroutines.launch

/** Solid Explorer–style 2-pane swipeable file browser (Phone Storage <-> Mac Shared Folders) with bottom page indicators. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FilesScreen(viewModel: FilesViewModel = viewModel()) {
    val ui by viewModel.ui.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val macFilesBridge = context.graph.macFilesBridge
    val macFiles by macFilesBridge.state.collectAsStateWithLifecycle()
    val phoneBrowser = remember { PhoneFileBrowser(context) }
    val phoneState by phoneBrowser.state.collectAsStateWithLifecycle()
    val pickers = rememberSendPickers(viewModel::send)
    val pagerState = rememberPagerState(initialPage = 0, pageCount = { 2 })
    val scope = rememberCoroutineScope()
    var showTransfersSheet by remember { mutableStateOf(false) }

    val uploadPicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        val targetId = macFiles.selectedRoot?.id
        if (uris.isNotEmpty() && targetId != null) {
            macFilesBridge.uploadToRoot(targetId, uris, context)
            Toast.makeText(context, "Uploading ${uris.size} file(s) to ${macFiles.selectedRoot?.name}", Toast.LENGTH_SHORT).show()
        }
    }

    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) {
        viewModel.refresh()
        phoneBrowser.refresh()
        if (ui.connected) macFilesBridge.refreshRoots()
    }

    val writableRoots = remember(macFiles.roots) {
        macFiles.roots.filter { MacFilesBridge.isWriteOnly(it) }
    }

    Column(Modifier.fillMaxSize()) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 24.dp, end = 12.dp, top = 14.dp, bottom = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text("Files", style = MaterialTheme.typography.headlineMedium, modifier = Modifier.weight(1f))
            IconButton(onClick = { showTransfersSheet = true }) {
                val activeCount = ui.snapshot.active.size
                if (activeCount > 0) {
                    BadgedBox(badge = { Badge { Text("$activeCount") } }) {
                        Icon(Icons.Rounded.SwapVert, contentDescription = "Transfers")
                    }
                } else {
                    Icon(Icons.Rounded.SwapVert, contentDescription = "Transfers")
                }
            }
        }

        if (ui.folderProblem) {
            Card(
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.errorContainer),
                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
            ) {
                Text(
                    "Can't save to your chosen folder — choose it again in Settings. Until then Archipelago asks where to save each file.",
                    modifier = Modifier.padding(12.dp),
                    color = MaterialTheme.colorScheme.onErrorContainer,
                    style = MaterialTheme.typography.bodySmall,
                )
            }
        }

        HorizontalPager(
            state = pagerState,
            modifier = Modifier
                .fillMaxWidth()
                .weight(1f),
        ) { page ->
            if (page == 0) {
                PhoneBrowserPane(
                    phoneState = phoneState,
                    browser = phoneBrowser,
                    connected = ui.connected,
                    writableMacRoots = writableRoots,
                    macFilesBridge = macFilesBridge,
                    onJumpToMacPane = {
                        scope.launch { pagerState.animateScrollToPage(1) }
                    },
                )
            } else {
                MacBrowserPane(
                    macState = macFiles,
                    connected = ui.connected,
                    macFilesBridge = macFilesBridge,
                    onPickUploadFiles = { uploadPicker.launch(arrayOf("*/*")) },
                )
            }
        }

        HorizontalDivider()
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            PaneIndicatorChip(
                label = "Phone",
                icon = Icons.Rounded.PhoneAndroid,
                selected = pagerState.currentPage == 0,
                onClick = { scope.launch { pagerState.animateScrollToPage(0) } },
            )
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                repeat(2) { idx ->
                    val active = pagerState.currentPage == idx
                    Box(
                        modifier = Modifier
                            .size(if (active) 9.dp else 7.dp)
                            .clip(CircleShape)
                            .background(
                                if (active) MaterialTheme.colorScheme.primary
                                else MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.35f),
                            )
                            .clickable { scope.launch { pagerState.animateScrollToPage(idx) } },
                    )
                }
            }
            PaneIndicatorChip(
                label = "Mac",
                icon = Icons.Rounded.Laptop,
                selected = pagerState.currentPage == 1,
                onClick = { scope.launch { pagerState.animateScrollToPage(1) } },
            )
        }
    }

    if (showTransfersSheet) {
        ModalBottomSheet(onDismissRequest = { showTransfersSheet = false }) {
            LazyColumn(Modifier.fillMaxWidth().padding(bottom = 24.dp)) {
                item {
                    Text(
                        "Transfers",
                        style = MaterialTheme.typography.titleLarge,
                        modifier = Modifier.padding(horizontal = 20.dp, vertical = 8.dp),
                    )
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
                        Text(
                            "Files you send or receive appear here.",
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(horizontal = 24.dp, vertical = 8.dp),
                        )
                    }
                }
                items(ui.snapshot.history, key = { "h-" + it.id }) { record ->
                    TransferRow(record, null, { viewModel.cancel(record.id) }, { viewModel.retry(record.id) }, { context.openReceived(record, record.id !in ui.deleted) }, savedFileExists = record.id !in ui.deleted)
                }
            }
        }
    }
}

@Composable
private fun PaneIndicatorChip(
    label: String,
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    selected: Boolean,
    onClick: () -> Unit,
) {
    Surface(
        shape = RoundedCornerShape(999.dp),
        color = if (selected) MaterialTheme.colorScheme.secondaryContainer else Color.Transparent,
        modifier = Modifier.clip(RoundedCornerShape(999.dp)).clickable(onClick = onClick),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                icon,
                contentDescription = null,
                modifier = Modifier.size(16.dp),
                tint = if (selected) MaterialTheme.colorScheme.onSecondaryContainer else MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Spacer(Modifier.width(6.dp))
            Text(
                label,
                style = MaterialTheme.typography.labelLarge,
                color = if (selected) MaterialTheme.colorScheme.onSecondaryContainer else MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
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
    Text(
        title,
        style = MaterialTheme.typography.labelLarge,
        color = MaterialTheme.colorScheme.primary,
        modifier = Modifier.padding(start = 24.dp, top = 16.dp, bottom = 4.dp),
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
