package dev.macdroid.core.debug

import dev.macdroid.core.protocol.AdbStatusBody

enum class WirelessDebugStep {
    EnableDeveloperOptions,
    EnableWirelessDebugging,
    PairOrConnectWithMac,
    Ready,
}

object WirelessDebugRules {
    fun currentStep(status: AdbStatusBody, hasConnectedEndpoint: Boolean = false): WirelessDebugStep = when {
        !status.developerOptionsEnabled -> WirelessDebugStep.EnableDeveloperOptions
        !status.wirelessDebugEnabled -> WirelessDebugStep.EnableWirelessDebugging
        status.ip != null && status.connectPort != null && hasConnectedEndpoint -> WirelessDebugStep.Ready
        else -> WirelessDebugStep.PairOrConnectWithMac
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
