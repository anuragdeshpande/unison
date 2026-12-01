package dev.macdroid.app.platform.debug

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.RemoteInput
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import dev.macdroid.app.R
import dev.macdroid.app.graph
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * Shizuku-style foreground pairing service that discovers `_adb-tls-pairing._tcp.` via NsdManager
 * and keeps an interactive notification with inline [RemoteInput] so the user can enter the
 * 6-digit pairing code directly from the notification shade without leaving Developer Options.
 */
class AdbPairingService : Service() {
    private var nsdManager: NsdManager? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        nsdManager = getSystemService(NsdManager::class.java)
        ensureChannel(this)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopDiscovery()
            _running.value = false
            _statusMessage.value = null
            ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }

        _running.value = true
        val currentPort = _discoveredPort.value ?: applicationContext.graph.wirelessDebugManager.status.value.pairingPort
        if (currentPort != null) {
            _discoveredPort.value = currentPort
        }
        val title = if (currentPort != null) {
            "Pairing service found (port $currentPort)"
        } else {
            "Searching for Wireless Debugging pairing"
        }
        val body = if (currentPort != null) {
            "Tap \"Pair with code\" below and enter the 6-digit code without leaving Settings."
        } else {
            "In Wireless Debugging, tap \"Pair device with pairing code\"."
        }
        val notification = buildPairingNotification(
            context = this,
            title = title,
            body = body,
            pairingPort = currentPort,
            allowInlineInput = true,
        )
        ServiceCompat.startForeground(
            this,
            NOTIFICATION_ID,
            notification,
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE else 0,
        )
        startDiscovery()
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        stopDiscovery()
        _running.value = false
        super.onDestroy()
    }

    private fun startDiscovery() {
        if (discoveryListener != null) return
        val manager = nsdManager ?: return
        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(regType: String) {
                _statusMessage.value = "Listening for pairing service…"
            }

            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                @Suppress("DEPRECATION")
                runCatching {
                    manager.resolveService(serviceInfo, object : NsdManager.ResolveListener {
                        override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) {}
                        override fun onServiceResolved(info: NsdServiceInfo) {
                            if (info.port <= 0) return
                            _discoveredPort.value = info.port
                            _statusMessage.value = "Found pairing service on port ${info.port}. Pull down shade to enter code."
                            applicationContext.graph.wirelessDebugManager.updatePairingPort(info.port)
                            postNotification(
                                context = this@AdbPairingService,
                                title = "Pairing service found (port ${info.port})",
                                body = "Enter the 6-digit pairing code below without leaving Developer Options.",
                                pairingPort = info.port,
                                allowInlineInput = true,
                            )
                        }
                    })
                }
            }

            override fun onServiceLost(serviceInfo: NsdServiceInfo) {
                _statusMessage.value = "Pairing dialog closed; tap \"Pair device with pairing code\" again."
            }

            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                _statusMessage.value = "Discovery start failed ($errorCode)"
            }

            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
        }
        discoveryListener = listener
        runCatching { manager.discoverServices("_adb-tls-pairing._tcp.", NsdManager.PROTOCOL_DNS_SD, listener) }
    }

    private fun stopDiscovery() {
        val listener = discoveryListener ?: return
        discoveryListener = null
        runCatching { nsdManager?.stopServiceDiscovery(listener) }
    }

    companion object {
        const val CHANNEL_ID = "relay_adb_pairing"
        const val NOTIFICATION_ID = 4102
        const val KEY_PAIRING_CODE = "key_adb_pairing_code"
        const val EXTRA_PAIRING_PORT = "extra_adb_pairing_port"
        const val ACTION_START = "dev.macdroid.app.adb.ACTION_START_PAIRING"
        const val ACTION_STOP = "dev.macdroid.app.adb.ACTION_STOP_PAIRING"

        private val _running = MutableStateFlow(false)
        val running: StateFlow<Boolean> = _running.asStateFlow()

        private val _discoveredPort = MutableStateFlow<Int?>(null)
        val discoveredPort: StateFlow<Int?> = _discoveredPort.asStateFlow()

        private val _statusMessage = MutableStateFlow<String?>(null)
        val statusMessage: StateFlow<String?> = _statusMessage.asStateFlow()

        fun start(context: Context) {
            val intent = Intent(context, AdbPairingService::class.java).setAction(ACTION_START)
            ContextCompat.startForegroundService(context, intent)
        }

        fun stop(context: Context) {
            _running.value = false
            runCatching {
                context.stopService(Intent(context, AdbPairingService::class.java))
            }
            val nm = context.getSystemService(NotificationManager::class.java)
            nm?.cancel(NOTIFICATION_ID)
        }

        fun publishResult(context: Context, title: String, body: String) {
            _statusMessage.value = body
            postNotification(context, title = title, body = body, pairingPort = _discoveredPort.value, allowInlineInput = false)
        }

        internal fun postNotification(
            context: Context,
            title: String,
            body: String,
            pairingPort: Int?,
            allowInlineInput: Boolean,
        ) {
            ensureChannel(context)
            val nm = context.getSystemService(NotificationManager::class.java) ?: return
            nm.notify(NOTIFICATION_ID, buildPairingNotification(context, title, body, pairingPort, allowInlineInput))
        }

        private fun ensureChannel(context: Context) {
            val nm = context.getSystemService(NotificationManager::class.java) ?: return
            val existing = nm.getNotificationChannel(CHANNEL_ID)
            if (existing == null) {
                val channel = NotificationChannel(
                    CHANNEL_ID,
                    "Wireless Debugging Pairing",
                    NotificationManager.IMPORTANCE_HIGH,
                ).apply {
                    description = "Enter the 6-digit Wireless Debugging pairing code without leaving Settings"
                }
                nm.createNotificationChannel(channel)
            }
        }

        internal fun buildPairingNotification(
            context: Context,
            title: String,
            body: String,
            pairingPort: Int?,
            allowInlineInput: Boolean,
        ): Notification {
            val builder = NotificationCompat.Builder(context, CHANNEL_ID)
                .setSmallIcon(R.drawable.ic_stat_macdroid)
                .setContentTitle(title)
                .setContentText(body)
                .setStyle(NotificationCompat.BigTextStyle().bigText(body))
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setCategory(NotificationCompat.CATEGORY_STATUS)
                .setOnlyAlertOnce(true)
                .setOngoing(allowInlineInput)

            if (allowInlineInput) {
                val remoteInput = RemoteInput.Builder(KEY_PAIRING_CODE)
                    .setLabel("6-digit pairing code")
                    .build()
                val submitIntent = Intent(context, AdbPairingReplyReceiver::class.java).apply {
                    action = AdbPairingReplyReceiver.ACTION_SUBMIT_CODE
                    if (pairingPort != null) putExtra(EXTRA_PAIRING_PORT, pairingPort)
                }
                val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                    (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0)
                val replyPending = PendingIntent.getBroadcast(context, 1, submitIntent, flags)
                val inputAction = NotificationCompat.Action.Builder(
                    R.drawable.ic_stat_macdroid,
                    if (pairingPort != null) "Enter pairing code ($pairingPort)" else "Enter pairing code",
                    replyPending,
                )
                    .addRemoteInput(remoteInput)
                    .setAllowGeneratedReplies(false)
                    .build()
                builder.addAction(inputAction)
            }

            val stopIntent = Intent(context, AdbPairingReplyReceiver::class.java).apply {
                action = AdbPairingService.ACTION_STOP
            }
            val stopFlags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            val stopPending = PendingIntent.getBroadcast(context, 2, stopIntent, stopFlags)
            builder.addAction(0, if (allowInlineInput) "Stop" else "Dismiss", stopPending)

            return builder.build()
        }
    }
}
