package dev.macdroid.core.debug

import dev.macdroid.core.protocol.AdbStatusBody

enum class WirelessDebugStep {
    EnableDeveloperOptions,
    EnableWirelessDebugging,
    PairOrConnectWithMac,
    Ready,
}

object WirelessDebugRules {
    fun resolveEffectiveStatus(
        rawDevGlobal: Boolean,
        rawDevSecure: Boolean,
        rawAdbEnabled: Boolean,
        rawAdbWifi: Boolean,
        ip: String?,
        connectPort: Int?,
        pairingPort: Int?,
    ): AdbStatusBody {
        val effectiveWifi = rawAdbWifi || connectPort != null || pairingPort != null
        val effectiveDev = rawDevGlobal || rawDevSecure || rawAdbEnabled || effectiveWifi
        return AdbStatusBody(
            developerOptionsEnabled = effectiveDev,
            wirelessDebugEnabled = effectiveWifi,
            ip = ip,
            connectPort = connectPort,
            pairingPort = pairingPort,
        )
    }

    fun currentStep(status: AdbStatusBody, hasConnectedEndpoint: Boolean = false): WirelessDebugStep {
        val inferredWifi = status.wirelessDebugEnabled || status.connectPort != null || status.pairingPort != null
        val inferredDev = status.developerOptionsEnabled || inferredWifi
        return when {
            !inferredDev -> WirelessDebugStep.EnableDeveloperOptions
            !inferredWifi -> WirelessDebugStep.EnableWirelessDebugging
            status.ip != null && status.connectPort != null && hasConnectedEndpoint -> WirelessDebugStep.Ready
            else -> WirelessDebugStep.PairOrConnectWithMac
        }
    }

    fun formatConnectEndpoint(status: AdbStatusBody): String? {
        val ip = status.ip?.takeIf { it.isNotBlank() } ?: return null
        val port = status.connectPort ?: return null
        return "$ip:$port"
    }

    fun formatPairCommand(ip: String, pairingPort: Int, code: String): String =
        "adb pair $ip:$pairingPort $code"

    fun extractPairingCode(rawInput: String): String? {
        val digits = rawInput.filter { it.isDigit() }
        return if (digits.length == 6) digits else null
    }
}
