package dev.macdroid.app.platform.debug

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import androidx.core.app.RemoteInput
import dev.macdroid.app.graph
import dev.macdroid.core.debug.WirelessDebugRules
import dev.macdroid.core.protocol.AdbPairCodeBody
import dev.macdroid.core.protocol.Message

/**
 * Handles inline 6-digit pairing code submissions from [AdbPairingService]'s notification [RemoteInput]
 * and forwards them to the connected Mac without leaving Android's Wireless Debugging dialog.
 */
class AdbPairingReplyReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            AdbPairingService.ACTION_STOP -> {
                AdbPairingService.stop(context)
            }

            ACTION_SUBMIT_CODE -> {
                val results = RemoteInput.getResultsFromIntent(intent) ?: return
                val rawCode = results.getCharSequence(AdbPairingService.KEY_PAIRING_CODE)?.toString().orEmpty()
                val code = WirelessDebugRules.extractPairingCode(rawCode)
                val status = context.applicationContext.graph.wirelessDebugManager.refresh()
                val extraPort = intent.getIntExtra(AdbPairingService.EXTRA_PAIRING_PORT, 0).takeIf { it > 0 }
                val port = AdbPairingService.discoveredPort.value ?: extraPort ?: status.pairingPort ?: 0
                val ip = status.ip

                if (code == null) {
                    AdbPairingService.postNotification(
                        context = context,
                        title = "Invalid pairing code",
                        body = "Enter all 6 digits from \"Pair device with pairing code\".",
                        pairingPort = port.takeIf { it > 0 },
                        allowInlineInput = true,
                    )
                    return
                }

                if (ip == null || port <= 0) {
                    AdbPairingService.postNotification(
                        context = context,
                        title = "Pairing port not ready yet",
                        body = "Keep \"Pair device with pairing code\" open on screen so Relay detects its port, then enter $code again.",
                        pairingPort = null,
                        allowInlineInput = true,
                    )
                    return
                }

                context.applicationContext.graph.connectionManager.send(
                    Message.AdbPairCode(AdbPairCodeBody(ip = ip, pairingPort = port, code = code)),
                )
                AdbPairingService.publishResult(
                    context = context,
                    title = "Pairing code sent to Mac",
                    body = "Running adb pair $ip:$port with code $code on your Mac.",
                )
            }
        }
    }

    companion object {
        const val ACTION_SUBMIT_CODE = "dev.macdroid.app.adb.ACTION_SUBMIT_PAIRING_CODE"
    }
}
