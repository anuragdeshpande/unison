package dev.macdroid.app.ui.main

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Folder
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.Security
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.ListItem
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Switch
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
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.macdroid.app.AppGraph
import dev.macdroid.core.sftp.SftpAccessPolicy
import dev.macdroid.core.sftp.SftpAccessScope

@Composable
internal fun SftpSettingsItems(appGraph: AppGraph) {
    val context = LocalContext.current
    val sftpConfig by appGraph.sftpPrefs.config.collectAsStateWithLifecycle()
    val sftpStatus by appGraph.sftpServer.status.collectAsStateWithLifecycle()
    var allFilesAccess by remember { mutableStateOf(appGraph.sftpPrefs.hasAllFilesAccess()) }
    var showScopeDialog by remember { mutableStateOf(false) }

    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) {
        allFilesAccess = appGraph.sftpPrefs.hasAllFilesAccess()
    }

    val sftpFolderPicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        if (uri != null) {
            runCatching {
                context.contentResolver.takePersistableUriPermission(
                    uri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
                )
            }
            val externalRoot = Environment.getExternalStorageDirectory().absolutePath
            val resolved = SftpAccessPolicy.resolveSafTreeUriPath(uri.toString(), externalRoot) ?: uri.toString()
            appGraph.sftpServer.setScope(SftpAccessScope.CustomFolder, customPath = resolved)
        }
    }

    Column {
        ListItem(
            headlineContent = { Text("Local SFTP File Server") },
            supportingContent = {
                val subtitle = if (sftpStatus.enabled) {
                    "${sftpStatus.host}:${sftpStatus.port} · ${sftpStatus.rootLabel} · user ${sftpStatus.username}"
                } else {
                    "Access ${sftpConfig.scope.label} over local Wi-Fi"
                }
                Text(subtitle)
            },
            leadingContent = { Icon(Icons.Rounded.Folder, contentDescription = null) },
            trailingContent = {
                Switch(
                    checked = sftpConfig.enabled,
                    onCheckedChange = { wantEnable ->
                        if (wantEnable && !allFilesAccess && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            context.openAllFilesAccessSettings()
                        }
                        appGraph.sftpServer.setEnabled(wantEnable)
                    },
                )
            },
        )

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            ListItem(
                headlineContent = { Text("All Files Access") },
                supportingContent = {
                    Text(
                        if (allFilesAccess) {
                            "Granted ✓ · Full storage & existing folders accessible"
                        } else {
                            "Required for full internal storage & existing system folders — tap to allow"
                        },
                    )
                },
                leadingContent = { Icon(Icons.Rounded.Security, contentDescription = null) },
                modifier = Modifier.clickable { context.openAllFilesAccessSettings() },
            )
        }

        val resolvedRootPath = remember(sftpConfig) { appGraph.sftpPrefs.resolveRootDirectory(sftpConfig).absolutePath }
        ListItem(
            headlineContent = { Text("SFTP Access Scope · ${sftpConfig.scope.label}") },
            supportingContent = {
                Text(
                    buildString {
                        append(resolvedRootPath)
                        sftpStatus.password?.let { append(" · pass: $it") }
                    },
                )
            },
            leadingContent = { Icon(Icons.Rounded.FolderOpen, contentDescription = null) },
            trailingContent = {
                TextButton(onClick = { showScopeDialog = true }) { Text("Choose") }
            },
            modifier = Modifier.clickable { showScopeDialog = true },
        )

        ListItem(
            headlineContent = { Text("SFTP Read-Only Access") },
            supportingContent = {
                Text(
                    if (sftpConfig.readOnly) {
                        "Writes blocked by Relay access policy"
                    } else {
                        "Mac can read and write within chosen folder"
                    },
                )
            },
            trailingContent = { Switch(checked = sftpConfig.readOnly, onCheckedChange = appGraph.sftpServer::setReadOnly) },
        )
    }

    if (showScopeDialog) {
        SftpScopeDialog(
            currentScope = sftpConfig.scope,
            onSelectScope = { scope ->
                if (scope == SftpAccessScope.CustomFolder) {
                    showScopeDialog = false
                    sftpFolderPicker.launch(null)
                } else {
                    if (scope != SftpAccessScope.RelayFolder && !allFilesAccess && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        context.openAllFilesAccessSettings()
                    }
                    appGraph.sftpServer.setScope(scope)
                    showScopeDialog = false
                }
            },
            onBrowseExisting = {
                showScopeDialog = false
                sftpFolderPicker.launch(null)
            },
            onDismiss = { showScopeDialog = false },
        )
    }
}

@Composable
private fun SftpScopeDialog(
    currentScope: SftpAccessScope,
    onSelectScope: (SftpAccessScope) -> Unit,
    onBrowseExisting: () -> Unit,
    onDismiss: () -> Unit,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("SFTP Shared Folder") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                SftpAccessScope.entries.forEach { scope ->
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { onSelectScope(scope) }
                            .padding(vertical = 4.dp),
                    ) {
                        RadioButton(selected = currentScope == scope, onClick = { onSelectScope(scope) })
                        Text(scope.label, modifier = Modifier.padding(start = 8.dp))
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = onBrowseExisting) { Text("Browse Existing Folder…") }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("Close") }
        },
    )
}

private fun android.content.Context.openAllFilesAccessSettings() {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
    val appSpecific = Intent(
        Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
        Uri.parse("package:$packageName"),
    ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    runCatching { startActivity(appSpecific) }
        .onFailure {
            runCatching {
                startActivity(
                    Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                )
            }
        }
}
