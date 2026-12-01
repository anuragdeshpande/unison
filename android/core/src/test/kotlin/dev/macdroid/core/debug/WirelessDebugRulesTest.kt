package dev.macdroid.core.debug

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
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
}
