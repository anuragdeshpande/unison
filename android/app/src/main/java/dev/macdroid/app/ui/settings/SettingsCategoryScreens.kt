package dev.macdroid.app.ui.settings

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.widget.Toast
import androidx.activity.compose.LocalActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.rounded.BatteryChargingFull
import androidx.compose.material.icons.rounded.Call
import androidx.compose.material.icons.rounded.Folder
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.Laptop
import androidx.compose.material.icons.rounded.Lightbulb
import androidx.compose.material.icons.rounded.LinkOff
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.PhotoLibrary
import androidx.compose.material.icons.rounded.Public
import androidx.compose.material.icons.rounded.Restore
import androidx.compose.material.icons.rounded.SaveAs
import androidx.compose.material.icons.rounded.Shield
import androidx.compose.material.icons.rounded.Sync
import androidx.compose.material.icons.rounded.TouchApp
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.core.app.ActivityCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import dev.macdroid.app.BuildConfig
import dev.macdroid.app.graph
import dev.macdroid.app.ui.disclosure.Gated
import dev.macdroid.app.ui.disclosure.rememberDisclosed
import dev.macdroid.app.ui.main.FilesSettingsViewModel
import dev.macdroid.app.ui.main.SettingsViewModel
import dev.macdroid.app.ui.main.SftpSettingsItems
import dev.macdroid.app.ui.presentation.PhotosAccessText
import dev.macdroid.app.ui.setup.openAppSettings
import dev.macdroid.app.ui.share.SharePrefs
import dev.macdroid.app.ui.tour.LocalTour
import dev.macdroid.app.ui.tour.TourTarget
import dev.macdroid.app.ui.tour.tourTarget

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun CategoryScaffold(
    title: String,
    onBack: () -> Unit,
    content: LazyListScope.() -> Unit,
) {
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(title) },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Rounded.ArrowBack, contentDescription = "Back")
                    }
                },
            )
        },
    ) { padding ->
        LazyColumn(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding),
            content = content,
        )
    }
}

@Composable
fun ConnectionSettingsScreen(
    onBack: () -> Unit,
    viewModel: SettingsViewModel = viewModel(),
) {
    val ui by viewModel.ui.collectAsStateWithLifecycle()
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { viewModel.refresh() }
    var showMac by remember { mutableStateOf(false) }

    CategoryScaffold(title = "Connected Mac & Sync", onBack = onBack) {
        item {
            ListItem(
                headlineContent = { Text("Paired Mac") },
                supportingContent = { Text(ui.macSummary) },
                leadingContent = { Icon(Icons.Rounded.Laptop, contentDescription = null) },
                modifier = Modifier.clickable(enabled = ui.mac != null) { showMac = true },
            )
        }
        item {
            ListItem(
                headlineContent = { Text("Keep connected in background") },
                supportingContent = { Text("Stays connected while you use other apps") },
                leadingContent = { Icon(Icons.Rounded.Sync, contentDescription = null) },
                trailingContent = { Switch(checked = ui.keepConnected, onCheckedChange = viewModel::setKeepConnected) },
            )
        }
    }

    val mac = ui.mac
    if (showMac && mac != null) {
        AlertDialog(
            onDismissRequest = { showMac = false },
            title = { Text(mac.name) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("Address: ${mac.host}:${mac.port}")
                    Text("Fingerprint")
                    Text(mac.fingerprint.uppercase().chunked(4).joinToString(" "), fontFamily = FontFamily.Monospace)
                }
            },
            confirmButton = { TextButton(onClick = { showMac = false }) { Text("Done") } },
        )
    }
}

@Composable
fun FilesStorageSettingsScreen(
    onBack: () -> Unit,
    viewModel: SettingsViewModel = viewModel(),
    filesViewModel: FilesSettingsViewModel = viewModel(),
) {
    val context = LocalContext.current
    val activity = LocalActivity.current
    val ui by viewModel.ui.collectAsStateWithLifecycle()
    val files by filesViewModel.ui.collectAsStateWithLifecycle()
    val folderPicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        if (uri != null) filesViewModel.chooseFolder(uri)
    }
    val photosAccess = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { result ->
        viewModel.photosPromptAnswered()
        val canAskAgain = activity != null && PhotosAccessText.permissions(Build.VERSION.SDK_INT)
            .any { ActivityCompat.shouldShowRequestPermissionRationale(activity, it) }
        if (PhotosAccessText.openSettingsAfter(result, canAskAgain)) context.openAppSettings()
    }
    val askPhotos = rememberDisclosed(Gated.Photos) { photosAccess.launch(PhotosAccessText.permissions(Build.VERSION.SDK_INT)) }
    val sharePrefs = remember { SharePrefs(context) }

    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) {
        viewModel.refresh()
        filesViewModel.refresh()
    }

    CategoryScaffold(title = "Files & Storage", onBack = onBack) {
        item {
            ListItem(
                headlineContent = { Text("Save files from your Mac to") },
                supportingContent = {
                    Text(
                        if (files.folderProblem) "Can't save to your chosen folder — choose it again" else files.folderLabel,
                        color = if (files.folderProblem) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                },
                leadingContent = { Icon(Icons.Rounded.Folder, contentDescription = null) },
                trailingContent = {
                    if (files.customFolder) {
                        TextButton(onClick = filesViewModel::useDefaultFolder) { Text("Use default") }
                    }
                },
                modifier = Modifier.clickable { folderPicker.launch(null) },
            )
        }
        item {
            ListItem(
                headlineContent = { Text("Ask where to save each time") },
                supportingContent = { Text("Choose a place for every file instead of saving automatically") },
                leadingContent = { Icon(Icons.Rounded.SaveAs, contentDescription = null) },
                trailingContent = { Switch(checked = files.askEachTime, onCheckedChange = filesViewModel::setAskEachTime) },
            )
        }
        if (BuildConfig.PHOTOS_GALLERY) {
            item {
                ListItem(
                    headlineContent = { Text("Photos on your Mac") },
                    supportingContent = { Text(ui.photosSummary) },
                    leadingContent = { Icon(Icons.Rounded.PhotoLibrary, contentDescription = null) },
                    modifier = Modifier.clickable { askPhotos() },
                )
            }
        }
        item {
            ListItem(
                headlineContent = { Text("Reset Share Sheet defaults") },
                supportingContent = { Text("Always ask how to send links, text, and files from Android Share") },
                leadingContent = { Icon(Icons.Rounded.Restore, contentDescription = null) },
                modifier = Modifier.clickable {
                    sharePrefs.clearAll()
                    Toast.makeText(context, "Share Sheet defaults cleared", Toast.LENGTH_SHORT).show()
                },
            )
        }
    }
}

@Composable
fun FeaturesExtensionsSettingsScreen(
    onBack: () -> Unit,
    viewModel: SettingsViewModel = viewModel(),
) {
    val context = LocalContext.current
    val activity = LocalActivity.current
    val ui by viewModel.ui.collectAsStateWithLifecycle()
    val appGraph = context.graph
    val wallpaperEnabled by appGraph.wallpaperBridge.enabled.collectAsStateWithLifecycle()
    val hasCustomWallpaper by appGraph.wallpaperBridge.hasCustomWallpaper.collectAsStateWithLifecycle()
    val wallpaperPicker = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        if (uri != null) {
            appGraph.wallpaperBridge.setCustomWallpaper(uri)
            Toast.makeText(context, "Updated Mac mockup wallpaper", Toast.LENGTH_SHORT).show()
        }
    }
    val callsPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        val canAskAgain = activity != null && ActivityCompat.shouldShowRequestPermissionRationale(activity, Manifest.permission.CALL_PHONE)
        if (!granted && !canAskAgain) context.openAppSettings()
        viewModel.refresh()
    }
    val tour = LocalTour.current
    val askControl = rememberDisclosed(Gated.Accessibility, onNotNow = { tour?.declined(TourTarget.ControlAgree) }) {
        tour?.done(TourTarget.ControlAgree)
        context.startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
    }
    LaunchedEffect(ui.controlOn) { if (ui.controlOn) tour?.skipGroup(4) }
    val askMicrophone = rememberDisclosed(Gated.Microphone) { context.openAppSettings() }
    val askCalls = rememberDisclosed(Gated.Calls) { callsPermission.launch(Manifest.permission.CALL_PHONE) }

    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { viewModel.refresh() }

    CategoryScaffold(title = "Phone Features & Extensions", onBack = onBack) {
        item {
            ListItem(
                headlineContent = { Text("Archipelago control") },
                supportingContent = { Text(if (ui.controlOn) "On" else "Off: tap to turn on in Accessibility") },
                leadingContent = { Icon(Icons.Rounded.TouchApp, contentDescription = null) },
                modifier = Modifier
                    .tourTarget(TourTarget.ControlSwitch)
                    .clickable {
                        if (ui.controlOn) {
                            context.startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                        } else {
                            tour?.done(TourTarget.ControlSwitch)
                            askControl()
                        }
                    },
            )
        }
        item {
            ListItem(
                headlineContent = { Text("Microphone for phone audio") },
                supportingContent = { Text(if (ui.microphoneAllowed) "Allowed" else "Not allowed") },
                leadingContent = { Icon(Icons.Rounded.Mic, contentDescription = null) },
                modifier = Modifier.clickable { if (ui.microphoneAllowed) context.openAppSettings() else askMicrophone() },
            )
        }
        item {
            ListItem(
                headlineContent = { Text("Make calls from your Mac") },
                supportingContent = { Text(if (ui.callsAllowed) "Allowed" else "Off: tap to allow") },
                leadingContent = { Icon(Icons.Rounded.Call, contentDescription = null) },
                modifier = Modifier.clickable { if (!ui.callsAllowed) askCalls() },
            )
        }
        item {
            ListItem(
                headlineContent = { Text("Share wallpaper with Mac") },
                supportingContent = { Text(if (wallpaperEnabled) "Syncs wallpaper & theme palette to Relay Dock Widget" else "Off") },
                leadingContent = { Icon(Icons.Rounded.PhotoLibrary, contentDescription = null) },
                trailingContent = { Switch(checked = wallpaperEnabled, onCheckedChange = appGraph.wallpaperBridge::setEnabled) },
            )
        }
        if (wallpaperEnabled) {
            item {
                ListItem(
                    headlineContent = { Text("Capture live wallpaper snapshot") },
                    supportingContent = { Text("Temporarily hides icons to capture your actual live wallpaper") },
                    leadingContent = { Icon(Icons.Rounded.PhotoLibrary, contentDescription = null) },
                    modifier = Modifier.clickable {
                        dev.macdroid.app.platform.wallpaper.WallpaperCaptureActivity.launch(context)
                    },
                )
            }
            item {
                ListItem(
                    headlineContent = { Text("Mac mockup wallpaper source") },
                    supportingContent = { Text(if (hasCustomWallpaper) "Captured / custom image synced" else "Automatic (system / live theme colors)") },
                    leadingContent = { Icon(Icons.Rounded.PhotoLibrary, contentDescription = null) },
                    trailingContent = {
                        if (hasCustomWallpaper) {
                            TextButton(onClick = { appGraph.wallpaperBridge.clearCustomWallpaper() }) {
                                Text("Reset")
                            }
                        }
                    },
                    modifier = Modifier.clickable { wallpaperPicker.launch("image/*") },
                )
            }
        }
        item { SftpSettingsItems(appGraph = appGraph) }
    }
}

@Composable
fun SystemSettingsScreen(
    onBack: () -> Unit,
    viewModel: SettingsViewModel = viewModel(),
) {
    val context = LocalContext.current
    val ui by viewModel.ui.collectAsStateWithLifecycle()
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { viewModel.refresh() }

    CategoryScaffold(title = "Permissions & Battery", onBack = onBack) {
        item {
            ListItem(
                headlineContent = { Text("Permissions") },
                supportingContent = { Text(ui.permissionsSummary) },
                leadingContent = { Icon(Icons.Rounded.Shield, contentDescription = null) },
                modifier = Modifier.clickable { context.openNotificationSettings() },
            )
        }
        item {
            ListItem(
                headlineContent = { Text("Battery") },
                supportingContent = { Text(if (ui.batteryUnrestricted) "Unrestricted ✓" else "Optimized — tap to allow background use") },
                leadingContent = { Icon(Icons.Rounded.BatteryChargingFull, contentDescription = null) },
                modifier = Modifier.clickable { context.openBatterySettings() },
            )
        }
    }
}

@Composable
fun AboutSettingsScreen(
    onBack: () -> Unit,
    onForget: () -> Unit,
    onShowTour: () -> Unit,
    viewModel: SettingsViewModel = viewModel(),
) {
    val context = LocalContext.current
    val ui by viewModel.ui.collectAsStateWithLifecycle()
    val tour = LocalTour.current
    var confirmForget by remember { mutableStateOf(false) }

    CategoryScaffold(title = "About Archipelago", onBack = onBack) {
        item {
            ListItem(
                headlineContent = { Text("Show the tour again") },
                supportingContent = { Text("A quick hands-on walk through Archipelago") },
                leadingContent = { Icon(Icons.Rounded.Lightbulb, contentDescription = null) },
                modifier = Modifier.clickable {
                    tour?.restart()
                    onShowTour()
                },
            )
        }
        item {
            ListItem(
                headlineContent = { Text("Version") },
                supportingContent = { Text(BuildConfig.VERSION_NAME) },
                leadingContent = { Icon(Icons.Rounded.Info, contentDescription = null) },
            )
        }
        item {
            ListItem(
                headlineContent = { Text("Archipelago website") },
                supportingContent = { Text("venu005.github.io/unison") },
                leadingContent = { Icon(Icons.Rounded.Public, contentDescription = null) },
                trailingContent = { Icon(Icons.AutoMirrored.Rounded.OpenInNew, contentDescription = null) },
                modifier = Modifier.clickable { context.openWebsite() },
            )
        }
        item {
            ListItem(
                headlineContent = { Text("Forget this Mac", color = MaterialTheme.colorScheme.error) },
                leadingContent = { Icon(Icons.Rounded.LinkOff, contentDescription = null, tint = MaterialTheme.colorScheme.error) },
                modifier = Modifier.clickable(enabled = ui.mac != null) { confirmForget = true },
            )
        }
    }

    if (confirmForget) {
        AlertDialog(
            onDismissRequest = { confirmForget = false },
            title = { Text("Forget ${ui.mac?.name ?: "this Mac"}?") },
            text = { Text("Archipelago will disconnect, and you'll need to pair again to reconnect.") },
            confirmButton = {
                TextButton(onClick = {
                    confirmForget = false
                    onForget()
                }) { Text("Forget", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = { TextButton(onClick = { confirmForget = false }) { Text("Cancel") } },
        )
    }
}

private fun Context.openNotificationSettings() {
    runCatching {
        startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, packageName))
    }
}

private fun Context.openBatterySettings() {
    runCatching { startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)) }
}

private fun Context.openWebsite() {
    try {
        startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://venu005.github.io/unison/")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    } catch (_: ActivityNotFoundException) {
        Toast.makeText(this, "No browser to open the website", Toast.LENGTH_SHORT).show()
    }
}
