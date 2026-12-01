package dev.macdroid.app.ui.share

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.rounded.ContentPaste
import androidx.compose.material.icons.rounded.CreateNewFolder
import androidx.compose.material.icons.rounded.Description
import androidx.compose.material.icons.rounded.Download
import androidx.compose.material3.Checkbox
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import androidx.core.content.IntentCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.lifecycleScope
import dev.macdroid.app.graph
import dev.macdroid.app.service.ConnectionService
import dev.macdroid.app.ui.MainActivity
import dev.macdroid.app.ui.presentation.ClipboardPresentation
import dev.macdroid.app.ui.presentation.OpenOnMacDecision
import dev.macdroid.app.ui.presentation.ShareDecision
import dev.macdroid.app.ui.presentation.SharedImageSource
import dev.macdroid.app.ui.theme.MacDroidTheme
import dev.macdroid.core.connection.ConnectionState
import dev.macdroid.core.protocol.LinkOpenBody
import dev.macdroid.core.protocol.MacSharedRootBody
import dev.macdroid.core.protocol.Message
import dev.macdroid.core.share.ClassifiedShare
import dev.macdroid.core.share.ShareContentClassifier
import java.io.File
import kotlinx.coroutines.launch

/** Unified Android Share Sheet destination for Archipelago: classifies payload and presents a context-aware delivery sheet. */
class ShareHubActivity : ComponentActivity() {
    private lateinit var prefs: SharePrefs

    @OptIn(ExperimentalMaterial3Api::class)
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        prefs = SharePrefs(this)

        val uris = extractUris(intent)
        val rawText = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
        val classified = ShareContentClassifier.classify(intent.type, rawText, uris.size)
        if (classified == null) {
            Toast.makeText(this, "Nothing to share with Archipelago", Toast.LENGTH_SHORT).show()
            finish()
            return
        }

        val paired = graph.pairingStore.paired.value != null
        val connected = graph.connectionManager.state.value is ConnectionState.Connected
        if (!paired) {
            Toast.makeText(this, "Pair your Mac in Archipelago first", Toast.LENGTH_LONG).show()
            startActivity(Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            finish()
            return
        }

        val savedDefault = prefs.defaultActionFor(classified.kind)
        if (savedDefault != null && canExecuteDefault(savedDefault)) {
            executeAction(savedDefault, classified, rawText, uris, rememberChoice = false)
            return
        }

        if (connected) {
            graph.macFilesBridge.refreshRoots()
        }

        setContent {
            MacDroidTheme {
                val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
                val macFiles by graph.macFilesBridge.state.collectAsStateWithLifecycle()
                val writableFolders = macFiles.roots.filter {
                    it.mode.equals("write_only", ignoreCase = true) || it.mode.equals("writeOnly", ignoreCase = true)
                }
                val macName = graph.pairingStore.paired.value?.name ?: "Mac"

                ModalBottomSheet(
                    onDismissRequest = { finish() },
                    sheetState = sheetState,
                ) {
                    ShareSheetContent(
                        macName = macName,
                        connected = connected,
                        classified = classified,
                        writableFolders = writableFolders,
                        onSelect = { action, rememberChoice ->
                            executeAction(action, classified, rawText, uris, rememberChoice)
                        },
                    )
                }
            }
        }
    }

    private fun canExecuteDefault(action: String): Boolean {
        if (!action.startsWith(SharePrefs.ACTION_PREFIX_MAC_FOLDER)) return true
        val rootId = action.removePrefix(SharePrefs.ACTION_PREFIX_MAC_FOLDER)
        return graph.macFilesBridge.writableRoots().any { it.id == rootId }
    }

    private fun executeAction(
        action: String,
        classified: ClassifiedShare,
        rawText: String?,
        uris: List<Uri>,
        rememberChoice: Boolean,
    ) {
        if (rememberChoice) {
            prefs.setDefaultAction(classified.kind, action)
        }

        val appCtx = applicationContext
        when {
            action == SharePrefs.ACTION_OPEN_ON_MAC && classified is ClassifiedShare.Link -> {
                val decision = OpenOnMacDecision.decide(classified.rawText, graph.connectionManager.state.value)
                val sent = graph.connectionManager.send(Message.LinkOpen(LinkOpenBody(classified.url)))
                Toast.makeText(appCtx, if (sent) decision.toast else "Not connected to your Mac", Toast.LENGTH_SHORT).show()
                finish()
            }
            action == SharePrefs.ACTION_COPY_CLIPBOARD -> {
                val imageUri = uris.firstOrNull()
                    ?.takeIf { classified is ClassifiedShare.SingleImage }
                    ?.takeIf { SharedImageSource.allowed(it.scheme, it.authority, "$packageName.clipboard") }
                val text = when (classified) {
                    is ClassifiedShare.Link -> classified.url
                    is ClassifiedShare.Text -> classified.text
                    else -> rawText
                }
                lifecycleScope.launch {
                    val res = graph.clipboardBridge.sendShared(text, imageUri)
                    Toast.makeText(appCtx, ClipboardPresentation.toast(res), Toast.LENGTH_SHORT).show()
                    finish()
                }
            }
            action == SharePrefs.ACTION_SEND_TEXT_FILE && rawText != null -> {
                val noteUri = createSharedNoteUri(rawText)
                if (noteUri == null) {
                    Toast.makeText(appCtx, "Couldn't package text note", Toast.LENGTH_SHORT).show()
                    finish()
                    return
                }
                sendUrisToMac(listOf(noteUri))
            }
            action == SharePrefs.ACTION_SEND_FILES && uris.isNotEmpty() -> {
                sendUrisToMac(uris)
            }
            action.startsWith(SharePrefs.ACTION_PREFIX_MAC_FOLDER) && uris.isNotEmpty() -> {
                val rootId = action.removePrefix(SharePrefs.ACTION_PREFIX_MAC_FOLDER)
                graph.macFilesBridge.uploadToRoot(rootId, uris, this)
                Toast.makeText(appCtx, "Uploading ${uris.size} item(s) to Mac shared folder", Toast.LENGTH_SHORT).show()
                finish()
            }
            else -> finish()
        }
    }

    private fun sendUrisToMac(uris: List<Uri>) {
        val decision = ShareDecision.decide(
            paired = graph.pairingStore.paired.value != null,
            connected = graph.connectionManager.state.value is ConnectionState.Connected,
            count = uris.size,
        )
        when (decision) {
            ShareDecision.Send -> {
                ConnectionService.sendFiles(this, uris)
                Toast.makeText(applicationContext, ShareDecision.sendingText(uris.size), Toast.LENGTH_SHORT).show()
            }
            ShareDecision.ConnectFirst -> {
                Toast.makeText(applicationContext, "Connect to your Mac first", Toast.LENGTH_LONG).show()
            }
            ShareDecision.Nothing -> Unit
        }
        finish()
    }

    private fun createSharedNoteUri(text: String): Uri? = runCatching {
        val dir = File(cacheDir, "clipboard").apply { mkdirs() }
        val file = File(dir, "Note-${System.currentTimeMillis()}.txt")
        file.writeText(text)
        FileProvider.getUriForFile(this, "$packageName.clipboard", file)
    }.getOrNull()

    private fun extractUris(intent: Intent): List<Uri> = when (intent.action) {
        Intent.ACTION_SEND -> listOfNotNull(IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java))
        Intent.ACTION_SEND_MULTIPLE -> IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
        else -> emptyList()
    }
}

@Composable
private fun ShareSheetContent(
    macName: String,
    connected: Boolean,
    classified: ClassifiedShare,
    writableFolders: List<MacSharedRootBody>,
    onSelect: (action: String, rememberChoice: Boolean) -> Unit,
) {
    var rememberChoice by remember { mutableStateOf(false) }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .navigationBarsPadding()
            .padding(bottom = 16.dp),
    ) {
        Column(Modifier.padding(horizontal = 24.dp, vertical = 8.dp)) {
            Text("Send to $macName", style = MaterialTheme.typography.titleLarge)
            val preview = when (classified) {
                is ClassifiedShare.Link -> classified.url
                is ClassifiedShare.Text -> classified.text
                is ClassifiedShare.SingleImage -> "1 photo selected"
                is ClassifiedShare.Files -> "${classified.uriCount} file(s) selected"
            }
            Text(
                preview,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            if (!connected) {
                Text(
                    "Offline — open Archipelago or reconnect Wi-Fi before sending",
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.error,
                    modifier = Modifier.padding(top = 4.dp),
                )
            }
        }
        HorizontalDivider(Modifier.padding(vertical = 8.dp))

        when (classified) {
            is ClassifiedShare.Link -> {
                ShareOptionRow(
                    title = "Open in Mac browser",
                    subtitle = "Launch URL immediately on $macName",
                    icon = Icons.AutoMirrored.Rounded.OpenInNew,
                    onClick = { onSelect(SharePrefs.ACTION_OPEN_ON_MAC, rememberChoice) },
                )
                ShareOptionRow(
                    title = "Copy link to Mac clipboard",
                    subtitle = "Paste anywhere with ⌘V",
                    icon = Icons.Rounded.ContentPaste,
                    onClick = { onSelect(SharePrefs.ACTION_COPY_CLIPBOARD, rememberChoice) },
                )
            }
            is ClassifiedShare.Text -> {
                ShareOptionRow(
                    title = "Copy text to Mac clipboard",
                    subtitle = "Paste anywhere with ⌘V",
                    icon = Icons.Rounded.ContentPaste,
                    onClick = { onSelect(SharePrefs.ACTION_COPY_CLIPBOARD, rememberChoice) },
                )
                ShareOptionRow(
                    title = "Save as .txt note on Mac",
                    subtitle = "Deliver as a text file into Downloads",
                    icon = Icons.Rounded.Description,
                    onClick = { onSelect(SharePrefs.ACTION_SEND_TEXT_FILE, rememberChoice) },
                )
            }
            is ClassifiedShare.SingleImage -> {
                ShareOptionRow(
                    title = "Save photo to Mac Downloads",
                    subtitle = "Full-resolution transfer",
                    icon = Icons.Rounded.Download,
                    onClick = { onSelect(SharePrefs.ACTION_SEND_FILES, rememberChoice) },
                )
                ShareOptionRow(
                    title = "Copy image to Mac clipboard",
                    subtitle = "Ready to paste in docs, Slack, or notes",
                    icon = Icons.Rounded.ContentPaste,
                    onClick = { onSelect(SharePrefs.ACTION_COPY_CLIPBOARD, rememberChoice) },
                )
            }
            is ClassifiedShare.Files -> {
                ShareOptionRow(
                    title = "Save to Mac Downloads",
                    subtitle = "Send directly using Relay",
                    icon = Icons.Rounded.Download,
                    onClick = { onSelect(SharePrefs.ACTION_SEND_FILES, rememberChoice) },
                )
            }
        }

        if ((classified is ClassifiedShare.SingleImage || classified is ClassifiedShare.Files) && writableFolders.isNotEmpty()) {
            writableFolders.forEach { folder ->
                ShareOptionRow(
                    title = "Upload to ${folder.name}",
                    subtitle = "Mac Write-Only folder (${folder.path})",
                    icon = Icons.Rounded.CreateNewFolder,
                    onClick = { onSelect(SharePrefs.ACTION_PREFIX_MAC_FOLDER + folder.id, rememberChoice) },
                )
            }
        }

        Spacer(Modifier.height(4.dp))
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clickable { rememberChoice = !rememberChoice }
                .padding(horizontal = 20.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Checkbox(checked = rememberChoice, onCheckedChange = { rememberChoice = it })
            Text(
                "Remember my choice for ${classified.kind.label}",
                style = MaterialTheme.typography.bodyMedium,
            )
        }
    }
}

@Composable
private fun ShareOptionRow(
    title: String,
    subtitle: String,
    icon: ImageVector,
    onClick: () -> Unit,
) {
    ListItem(
        headlineContent = { Text(title) },
        supportingContent = { Text(subtitle, maxLines = 1, overflow = TextOverflow.Ellipsis) },
        leadingContent = { Icon(icon, contentDescription = null) },
        modifier = Modifier.clickable(onClick = onClick),
    )
}
