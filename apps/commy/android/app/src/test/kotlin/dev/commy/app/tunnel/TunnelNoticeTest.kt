package dev.commy.app.tunnel

import dev.commy.app.wire.Wire
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TunnelNoticeTest {
    @Test
    fun `idle ticks keep the timer origin unchanged and do not invalidate the row`() {
        val early = notice(now = 1000)
        val later = notice(now = 120000)
        assertEquals(1000L, early.connectedAt)
        assertEquals(early, later)
    }

    @Test
    fun `a reconnect language change or visible speed change refreshes the row`() {
        val initial = notice()
        assertNotEquals(initial, notice(since = 1100))
        assertNotEquals(initial, notice(language = "ru"))
        val moving = notice(speed = "10 KB/s")
        assertNotEquals(initial, moving)
        assertEquals(initial.connectedAt, moving.connectedAt)
    }

    @Test
    fun `the old session cannot leak into a non-connected state`() {
        for (state in listOf(Wire.States.IDLE, Wire.States.STARTING, Wire.States.STOPPING, Wire.States.ERROR)) {
            val result = notice(state = state, speed = "20 B/s")
            assertNull(result.connectedAt)
            assertNull(result.speed)
            assertFalse(result.showServers)
        }
    }

    @Test
    fun `the picker is available throughout a connected session even without a timer`() {
        assertTrue(notice().showServers)
        assertTrue(notice(since = null).showServers)
    }

    @Test
    fun `invalid or future timestamps never start a misleading chronometer`() {
        for (invalid in listOf(null, 0L, -5L, 2001L)) {
            assertNull(notice(since = invalid).connectedAt)
        }
    }

    private fun notice(
        state: String = Wire.States.CONNECTED,
        since: Long? = 1000L,
        speed: String? = null,
        language: String? = "en",
        now: Long = 2000L,
    ) = TunnelNotice.create(state, since, speed, language, now)
}
