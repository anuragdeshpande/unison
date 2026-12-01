package dev.macdroid.app.ui.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.DeveloperMode
import androidx.compose.material.icons.rounded.Devices
import androidx.compose.material.icons.rounded.Folder
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.Laptop
import androidx.compose.material.icons.rounded.Notifications
import androidx.compose.material.icons.rounded.Security
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import dev.macdroid.app.BuildConfig
import dev.macdroid.app.graph
import dev.macdroid.app.ui.main.FilesSettingsViewModel
import dev.macdroid.app.ui.main.SettingsViewModel
import dev.macdroid.app.ui.navigation.Routes
import dev.macdroid.app.ui.tour.TourTarget
import dev.macdroid.app.ui.tour.tourTarget

/** Pixel-style grouped Settings hub with color-tinted category rows and nested sub-panels. */
@Composable
fun SettingsHubScreen(
    onOpenCategory: (String) -> Unit,
    onOpenWirelessDebug: () -> Unit,
    viewModel: SettingsViewModel = viewModel(),
    filesViewModel: FilesSettingsViewModel = viewModel(),
) {
    val context = LocalContext.current
    val ui by viewModel.ui.collectAsStateWithLifecycle()
    val files by filesViewModel.ui.collectAsStateWithLifecycle()
    val appGraph = context.graph
    val adbStatus by appGraph.wirelessDebugManager.status.collectAsStateWithLifecycle()

    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) {
        viewModel.refresh()
        filesViewModel.refresh()
    }

    val notifSummary = rememberNotificationSummary(appGraph)
    val adbSummary = when {
        adbStatus.ip != null && adbStatus.connectPort != null -> "Ready · ${adbStatus.ip}:${adbStatus.connectPort}"
        adbStatus.wirelessDebugEnabled -> "Wireless debugging on · waiting for port"
        adbStatus.developerOptionsEnabled -> "Developer options on · enable Wireless Debugging"
        else -> "Guided Wi-Fi debugging setup"
    }

    LazyColumn(Modifier.fillMaxSize()) {
        item {
            Text(
                "Settings",
                style = MaterialTheme.typography.headlineMedium,
                modifier = Modifier.padding(start = 24.dp, top = 16.dp, bottom = 12.dp),
            )
        }

        item {
            SettingsGroupHeader("Connectivity & Phone")
            SettingsGroupCard {
                SettingsCategoryRow(
                    title = "Connected Mac & Sync",
                    subtitle = ui.macSummary,
                    icon = Icons.Rounded.Laptop,
                    tint = Color(0xFF0A84FF),
                    onClick = { onOpenCategory(Routes.SETTINGS_CONNECTION) },
                )
                SettingsCategoryRow(
                    title = "Notifications",
                    subtitle = notifSummary,
                    icon = Icons.Rounded.Notifications,
                    tint = Color(0xFFFF6D00),
                    onClick = { onOpenCategory(Routes.SETTINGS_NOTIFICATIONS) },
                )
                SettingsCategoryRow(
                    title = "Files & Storage",
                    subtitle = if (files.folderProblem) "Choose save folder again" else "Save to: ${files.folderLabel}",
                    icon = Icons.Rounded.Folder,
                    tint = Color(0xFF2E7D32),
                    onClick = { onOpenCategory(Routes.SETTINGS_FILES) },
                )
            }
        }

        item {
            SettingsGroupHeader("Features & Extensions")
            SettingsGroupCard {
                SettingsCategoryRow(
                    title = "Phone Features & Extensions",
                    subtitle = "Control, audio, calls, wallpaper & phone SFTP",
                    icon = Icons.Rounded.Devices,
                    tint = Color(0xFF7B1FA2),
                    modifier = Modifier.tourTarget(TourTarget.ControlSwitch),
                    onClick = { onOpenCategory(Routes.SETTINGS_FEATURES) },
                )
                SettingsCategoryRow(
                    title = "Developer & Wireless Debugging",
                    subtitle = adbSummary,
                    icon = Icons.Rounded.DeveloperMode,
                    tint = Color(0xFF00897B),
                    onClick = onOpenWirelessDebug,
                )
            }
        }

        item {
            SettingsGroupHeader("System & Info")
            SettingsGroupCard {
                SettingsCategoryRow(
                    title = "Permissions & Battery",
                    subtitle = "${ui.permissionsSummary} · ${if (ui.batteryUnrestricted) "Unrestricted" else "Battery optimized"}",
                    icon = Icons.Rounded.Security,
                    tint = Color(0xFFC62828),
                    onClick = { onOpenCategory(Routes.SETTINGS_SYSTEM) },
                )
                SettingsCategoryRow(
                    title = "About Archipelago",
                    subtitle = "Version ${BuildConfig.VERSION_NAME} · Guided tour & pairing",
                    icon = Icons.Rounded.Info,
                    tint = Color(0xFF546E7A),
                    onClick = { onOpenCategory(Routes.SETTINGS_ABOUT) },
                )
            }
        }
    }
}

@Composable
private fun rememberNotificationSummary(graph: dev.macdroid.app.AppGraph): String {
    val state by graph.notificationBridge.forwarder.state.collectAsStateWithLifecycle()
    return when {
        !state.access -> "Turn on notification access"
        !state.forwarding -> "Paused (${state.apps.size} apps configured)"
        else -> "Active · ${state.apps.count { !it.muted }} apps enabled"
    }
}

@Composable
private fun SettingsGroupHeader(title: String) {
    Text(
        title,
        style = MaterialTheme.typography.labelLarge,
        color = MaterialTheme.colorScheme.primary,
        modifier = Modifier.padding(start = 24.dp, top = 14.dp, bottom = 6.dp),
    )
}

@Composable
private fun SettingsGroupCard(content: @Composable () -> Unit) {
    Card(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 4.dp),
        shape = RoundedCornerShape(24.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerHigh),
    ) {
        Column(Modifier.padding(vertical = 4.dp)) {
            content()
        }
    }
}

@Composable
private fun SettingsCategoryRow(
    title: String,
    subtitle: String,
    icon: ImageVector,
    tint: Color,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    Row(
        modifier = modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            modifier = Modifier
                .size(40.dp)
                .clip(CircleShape)
                .background(tint.copy(alpha = 0.16f)),
            contentAlignment = Alignment.Center,
        ) {
            Icon(icon, contentDescription = null, tint = tint, modifier = Modifier.size(22.dp))
        }
        Spacer(Modifier.width(16.dp))
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.titleMedium)
            Text(
                subtitle,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Icon(
            Icons.AutoMirrored.Rounded.KeyboardArrowRight,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}
