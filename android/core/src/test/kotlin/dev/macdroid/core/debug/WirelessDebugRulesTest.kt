package dev.macdroid.core.debug

import dev.macdroid.core.protocol.AdbStatusBody
import org.junit.Assert.assertEquals
import org.junit.Test

class WirelessDebugRulesTest {
    @Test fun progressesCleanlyThroughGuidedSteps() {
        val s1 = AdbStatusBody(developerOptionsEnabled = false, wirelessDebugEnabled = false)
        assertEquals(WirelessDebugStep.EnableDeveloperOptions, WirelessDebugRules.currentStep(s1))

        val s2 = AdbStatusBody(developerOptionsEnabled = true, wirelessDebugEnabled = false)
        assertEquals(WirelessDebugStep.EnableWirelessDebugging, WirelessDebugRules.currentStep(s2))

        val s3 = AdbStatusBody(developerOptionsEnabled = true, wirelessDebugEnabled = true, ip = "192.168.1.44", connectPort = 41235)
        assertEquals(WirelessDebugStep.PairOrConnectWithMac, WirelessDebugRules.currentStep(s3, hasConnectedEndpoint = false))
        assertEquals(WirelessDebugStep.Ready, WirelessDebugRules.currentStep(s3, hasConnectedEndpoint = true))
        assertEquals("192.168.1.44:41235", WirelessDebugRules.formatConnectEndpoint(s3))
        assertEquals("adb pair 192.168.1.44:37891 123456", WirelessDebugRules.formatPairCommand("192.168.1.44", 37891, "123456"))
    }
}
