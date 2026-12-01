package dev.macdroid.app.platform.debug

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.provider.Settings
import dev.macdroid.core.connection.ConnectionManager
import dev.macdroid.core.connection.ConnectionState
import dev.macdroid.core.debug.WirelessDebugRules
import dev.macdroid.core.protocol.AdbStatusBody
import dev.macdroid.core.protocol.Message
import java.net.Inet4Address
import java.net.NetworkInterface
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/**
 * Inspects Android Developer Options & Wireless Debugging state, discovers `_adb-tls-connect._tcp`
 * and `_adb-tls-pairing._tcp` endpoints via NsdManager, and publishes live `adb.status` to Mac.
 */
class WirelessDebugManager(
    private val context: Context,
    private val manager: ConnectionManager,
    private val scope: CoroutineScope,
) {
    private val nsd = context.getSystemService(NsdManager::class.java)
    private val _status = MutableStateFlow(inspectSystemSettings())
    val status: StateFlow<AdbStatusBody> = _status.asStateFlow()

    private var connectPort: Int? = null
    private var pairingPort: Int? = null
    private var discovering = false

    fun start() {
        scope.launch {
            manager.state.collect { state ->
                if (state is ConnectionState.Connected) {
                    refresh()
                }
            }
        }
        scope.launch {
            manager.incoming.collect { msg ->
                if (msg is Message.AdbRefresh) {
                    refresh()
                }
            }
        }
        startNsdDiscovery()
    }

    fun refresh(): AdbStatusBody {
        val next = inspectSystemSettings()
        _status.value = next
        manager.send(Message.AdbStatus(next))
        return next
    }

    fun updatePairingPort(port: Int) {
        if (port <= 0) return
        pairingPort = port
        refresh()
    }

    private fun inspectSystemSettings(): AdbStatusBody {
        val resolver = context.contentResolver
        val devGlobal = runCatching {
            Settings.Global.getInt(resolver, Settings.Global.DEVELOPMENT_SETTINGS_ENABLED, 0) == 1
        }.getOrDefault(false)
        @Suppress("DEPRECATION")
        val devSecure = runCatching {
            Settings.Secure.getInt(resolver, Settings.Secure.DEVELOPMENT_SETTINGS_ENABLED, 0) == 1
        }.getOrDefault(false)
        val adbEnabled = runCatching {
            Settings.Global.getInt(resolver, Settings.Global.ADB_ENABLED, 0) == 1
        }.getOrDefault(false)
        val adbWifi = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            runCatching { Settings.Global.getInt(resolver, "adb_wifi_enabled", 0) == 1 }.getOrDefault(false)
        } else {
            false
        }
        return WirelessDebugRules.resolveEffectiveStatus(
            rawDevGlobal = devGlobal,
            rawDevSecure = devSecure,
            rawAdbEnabled = adbEnabled,
            rawAdbWifi = adbWifi,
            ip = resolveWifiIpv4(),
            connectPort = connectPort,
            pairingPort = pairingPort,
        )
    }

    private fun startNsdDiscovery() {
        if (discovering || nsd == null) return
        discovering = true
        discoverType("_adb-tls-connect._tcp.") { port ->
            connectPort = port
            refresh()
        }
        discoverType("_adb-tls-pairing._tcp.") { port ->
            pairingPort = port
            refresh()
        }
    }

    private fun discoverType(serviceType: String, onPort: (Int) -> Unit) {
        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(regType: String) {}
            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                runCatching {
                    @Suppress("DEPRECATION")
                    nsd?.resolveService(serviceInfo, object : NsdManager.ResolveListener {
                        override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) {}
                        override fun onServiceResolved(info: NsdServiceInfo) {
                            if (info.port > 0) onPort(info.port)
                        }
                    })
                }
            }
            override fun onServiceLost(serviceInfo: NsdServiceInfo) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
        }
        runCatching { nsd?.discoverServices(serviceType, NsdManager.PROTOCOL_DNS_SD, listener) }
    }

    private fun resolveWifiIpv4(): String? = runCatching {
        NetworkInterface.getNetworkInterfaces().toList()
            .asSequence()
            .filter { !it.isLoopback && it.isUp }
            .flatMap { it.inetAddresses.toList().asSequence() }
            .filterIsInstance<Inet4Address>()
            .mapNotNull { it.hostAddress }
            .firstOrNull()
    }.getOrNull()
}
