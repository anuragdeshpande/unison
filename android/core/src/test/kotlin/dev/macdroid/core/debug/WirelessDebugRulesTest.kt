package dev.macdroid.core.debug

import dev.macdroid.core.protocol.AdbStatusBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class WirelessDebugRulesTest {
    @Test
    fun extractPairingCodeAcceptsSixDigits() {
        assertEquals("688123", WirelessDebugRules.extractPairingCode("688123"))
        assertEquals("688123", WirelessDebugRules.extractPairingCode(" 688 123 "))
        assertEquals("012345", WirelessDebugRules.extractPairingCode("012-345"))
        assertNull(WirelessDebugRules.extractPairingCode("12345"))
        assertNull(WirelessDebugRules.extractPairingCode("1234567"))
        assertNull(WirelessDebugRules.extractPairingCode("abc"))
    }

    @Test
    fun infersDeveloperOptionsFromAdbOrNsdSignals() {
        val statusFromWifi = WirelessDebugRules.resolveEffectiveStatus(
            rawDevGlobal = false,
            rawDevSecure = false,
            rawAdbEnabled = false,
            rawAdbWifi = true,
            ip = "192.168.1.50",
            connectPort = 45899,
            pairingPort = null,
        )
        assertTrue(statusFromWifi.developerOptionsEnabled)
        assertTrue(statusFromWifi.wirelessDebugEnabled)
        assertEquals(WirelessDebugStep.PairOrConnectWithMac, WirelessDebugRules.currentStep(statusFromWifi))

        val statusFromNsd = WirelessDebugRules.resolveEffectiveStatus(
            rawDevGlobal = false,
            rawDevSecure = false,
            rawAdbEnabled = false,
            rawAdbWifi = false,
            ip = "192.168.1.50",
            connectPort = 39100,
            pairingPort = null,
        )
        assertTrue(statusFromNsd.developerOptionsEnabled)
        assertTrue(statusFromNsd.wirelessDebugEnabled)
        assertEquals(WirelessDebugStep.Ready, WirelessDebugRules.currentStep(statusFromNsd, hasConnectedEndpoint = true))

        val rawStatusFallback = AdbStatusBody(
            developerOptionsEnabled = false,
            wirelessDebugEnabled = false,
            ip = "192.168.1.50",
            connectPort = 39100,
        )
        assertEquals(WirelessDebugStep.PairOrConnectWithMac, WirelessDebugRules.currentStep(rawStatusFallback))
    }
}
