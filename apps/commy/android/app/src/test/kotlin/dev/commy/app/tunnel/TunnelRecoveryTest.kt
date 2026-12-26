package dev.commy.app.tunnel

import org.junit.Assert.assertEquals
import org.junit.Test

class TunnelRecoveryTest {

    @Test
    fun `a lost tunnel on this boot is reported even without a stale notification`() {
        for (lockdown in listOf(false, true)) {
            assertEquals(TunnelRecovery.REPORT_LOSS, plan(lockdown = lockdown))
        }
    }

    @Test
    fun `a clean disconnect including a block is never reported as a crash`() {
        assertEquals(TunnelRecovery.NONE, plan(tunnelUp = false))
        assertEquals(TunnelRecovery.CLEAR, plan(tunnelUp = false, lockdown = true))
        assertEquals(TunnelRecovery.CLEAR, plan(tunnelUp = false, orphaned = true))
    }

    @Test
    fun `a reboot clears the evidence of a lost process but retains lockdown`() {
        assertEquals(TunnelRecovery.NONE, plan(currentBoot = 43))
        assertEquals(TunnelRecovery.CLEAR, plan(currentBoot = 43, lockdown = true))
    }

    @Test
    fun `an older installation or inaccessible boot counter falls back to the notification`() {
        assertEquals(TunnelRecovery.NONE, plan(tunnelBoot = -1))
        assertEquals(TunnelRecovery.NONE, plan(tunnelBoot = -1, currentBoot = -1))
        assertEquals(TunnelRecovery.NONE, plan(currentBoot = -1))
        assertEquals(TunnelRecovery.REPORT_LOSS, plan(tunnelBoot = -1, orphaned = true))
    }

    private fun plan(
        tunnelUp: Boolean = true,
        lockdown: Boolean = false,
        orphaned: Boolean = false,
        tunnelBoot: Int = 42,
        currentBoot: Int = 42,
    ) = TunnelRecovery.plan(tunnelUp, lockdown, orphaned, tunnelBoot, currentBoot)
}
