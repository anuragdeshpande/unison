package dev.macdroid.app.ui.debug

import android.Manifest
import android.content.Intent
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.DeveloperMode
import androidx.compose.material.icons.rounded.NotificationsActive
import androidx.compose.material.icons.rounded.Wifi
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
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
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.macdroid.app.graph
import dev.macdroid.app.platform.Permissions
import dev.macdroid.app.platform.debug.AdbPairingService
import dev.macdroid.core.debug.WirelessDebugRules
import dev.macdroid.core.debug.WirelessDebugStep
import dev.macdroid.core.protocol.AdbPairCodeBody
import dev.macdroid.core.protocol.Message

/**
 * Guided Material 3 onboarding screen matching Archipelago's setup design language
 * for enabling Developer Options, Wireless Debugging, and Shizuku-style notification pairing.
 */
@Composable
fun WirelessDebugSetupScreen(onBack: () -> Unit) {
    val context = LocalContext.current
    val debugManager = context.graph.wirelessDebugManager
    val status by debugManager.status.collectAsStateWithLifecycle()
    val serviceRunning by AdbPairingService.running.collectAsStateWithLifecycle()
    val discoveredPort by AdbPairingService.discoveredPort.collectAsStateWithLifecycle()
    val serviceNotice by AdbPairingService.statusMessage.collectAsStateWithLifecycle()

    var showManualFallback by remember { mutableStateOf(false) }
    var pairingPortText by remember { mutableStateOf("") }
    var pairingCodeText by remember { mutableStateOf("") }
    var handoffSent by remember { mutableStateOf(false) }

    val launchNotificationPairing: () -> Unit = {
        AdbPairingService.start(context)
        runCatching { context.startActivity(Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS)) }
    }
    val notificationPermLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) launchNotificationPairing()
    }

    BackHandler(onBack = onBack)

    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) {
        debugManager.refresh()
    }

    val step = WirelessDebugRules.currentStep(status, hasConnectedEndpoint = status.connectPort != null && status.wirelessDebugEnabled)
    val progress = when (step) {
        WirelessDebugStep.EnableDeveloperOptions -> 0.33f
        WirelessDebugStep.EnableWirelessDebugging -> 0.66f
        WirelessDebugStep.PairOrConnectWithMac, WirelessDebugStep.Ready -> 1.0f
    }

    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        Column(Modifier.fillMaxSize().safeDrawingPadding().padding(20.dp).verticalScroll(rememberScrollState())) {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                IconButton(onClick = onBack) {
                    Icon(Icons.AutoMirrored.Rounded.ArrowBack, contentDescription = "Back")
                }
                Text("Wireless Debugging Setup", style = MaterialTheme.typography.titleLarge, modifier = Modifier.weight(1f))
                TextButton(onClick = { debugManager.refresh() }) {
                    Text("Refresh")
                }
            }
            Spacer(Modifier.height(8.dp))
            LinearProgressIndicator(progress = { progress }, modifier = Modifier.fillMaxWidth())
            Spacer(Modifier.height(20.dp))

            StepCard(
                stepNumber = "Step 1",
                title = "Enable Developer Options",
                done = status.developerOptionsEnabled,
                body = "Open About Phone and tap Build Number 7 times if Developer Options isn't enabled yet.",
                primaryLabel = if (status.developerOptionsEnabled) "Enabled ✓" else "Open About Phone",
                primaryEnabled = !status.developerOptionsEnabled,
                onPrimary = {
                    runCatching { context.startActivity(Intent(Settings.ACTION_DEVICE_INFO_SETTINGS)) }
                },
            )
            Spacer(Modifier.height(12.dp))

            StepCard(
                stepNumber = "Step 2",
                title = "Turn on Wireless Debugging",
                done = status.wirelessDebugEnabled,
                body = "In Developer Options, toggle Wireless Debugging on and allow this Wi-Fi network.",
                primaryLabel = if (status.wirelessDebugEnabled) "Enabled ✓" else "Open Developer Options",
                primaryEnabled = true,
                onPrimary = {
                    runCatching { context.startActivity(Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS)) }
                },
            )
            Spacer(Modifier.height(12.dp))

            Card(Modifier.fillMaxWidth()) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Icon(
                            if (status.wirelessDebugEnabled) Icons.Rounded.NotificationsActive else Icons.Rounded.Wifi,
                            contentDescription = null,
                            tint = if (serviceRunning || status.wirelessDebugEnabled) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Text("Step 3 · Pair via Notification (Shizuku-style)", style = MaterialTheme.typography.titleMedium)
                    }
                    val endpoint = WirelessDebugRules.formatConnectEndpoint(status)
                    Text(
                        if (endpoint != null) "ADB endpoint: $endpoint" else "Wi-Fi IP: ${status.ip ?: "Unavailable"}",
                        fontFamily = FontFamily.Monospace,
                        style = MaterialTheme.typography.bodySmall,
                    )
                    Text(
                        "Because Android dismisses the 6-digit pairing code if you leave Developer Options, Archipelago posts a persistent notification with an inline reply field. Stay in Wireless Debugging → tap \"Pair device with pairing code\" → pull down the shade and enter the 6 digits directly there.",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    if (serviceRunning || discoveredPort != null || !serviceNotice.isNullOrBlank()) {
                        val activePort = discoveredPort ?: status.pairingPort
                        val statusLine = serviceNotice ?: if (activePort != null) {
                            "Listening · Pairing service found on port $activePort"
                        } else {
                            "Listening for Wireless Debugging pairing service…"
                        }
                        Text(statusLine, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.primary)
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(
                            onClick = {
                                if (Permissions.needsNotifications && !Permissions.hasNotifications(context) &&
                                    Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU
                                ) {
                                    notificationPermLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
                                } else {
                                    launchNotificationPairing()
                                }
                            },
                        ) {
                            Text(if (serviceRunning) "Open Wireless Debugging" else "Start Pairing Notification")
                        }
                        if (serviceRunning) {
                            OutlinedButton(onClick = { AdbPairingService.stop(context) }) {
                                Text("Stop")
                            }
                        }
                    }

                    TextButton(onClick = { showManualFallback = !showManualFallback }) {
                        Text(if (showManualFallback) "Hide Manual Entry" else "Manual Entry Fallback")
                    }

                    AnimatedVisibility(visible = showManualFallback) {
                        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            OutlinedTextField(
                                value = pairingPortText.ifEmpty { status.pairingPort?.toString() ?: "" },
                                onValueChange = { pairingPortText = it },
                                label = { Text("Pairing Port") },
                                singleLine = true,
                                modifier = Modifier.fillMaxWidth(),
                            )
                            OutlinedTextField(
                                value = pairingCodeText,
                                onValueChange = { pairingCodeText = it },
                                label = { Text("6-Digit Wi-Fi Pairing Code") },
                                singleLine = true,
                                modifier = Modifier.fillMaxWidth(),
                            )
                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                OutlinedButton(onClick = { debugManager.refresh() }) {
                                    Text("Refresh")
                                }
                                Button(
                                    enabled = status.ip != null && WirelessDebugRules.extractPairingCode(pairingCodeText) != null,
                                    onClick = {
                                        val port = (pairingPortText.toIntOrNull() ?: discoveredPort ?: status.pairingPort) ?: 0
                                        val ip = status.ip ?: return@Button
                                        val code = WirelessDebugRules.extractPairingCode(pairingCodeText) ?: return@Button
                                        if (port > 0) {
                                            context.graph.connectionManager.send(
                                                Message.AdbPairCode(AdbPairCodeBody(ip, port, code)),
                                            )
                                            handoffSent = true
                                        }
                                    },
                                ) {
                                    Text("Send to Mac")
                                }
                            }
                            if (handoffSent) {
                                Text("Sent pairing details to Mac for automatic adb pairing.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.primary)
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun StepCard(
    stepNumber: String,
    title: String,
    done: Boolean,
    body: String,
    primaryLabel: String,
    primaryEnabled: Boolean,
    onPrimary: () -> Unit,
) {
    Card(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Icon(
                    if (done) Icons.Rounded.CheckCircle else Icons.Rounded.DeveloperMode,
                    contentDescription = null,
                    tint = if (done) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Column {
                    Text(stepNumber, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.primary)
                    Text(title, style = MaterialTheme.typography.titleMedium)
                }
            }
            Text(body, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Button(onClick = onPrimary, enabled = primaryEnabled) {
                Text(primaryLabel)
            }
        }
    }
}
