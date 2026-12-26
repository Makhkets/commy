package dev.commy.app.tunnel

import dev.commy.app.wire.Wire
import dev.commy.app.wire.WireException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class StopConfirmationTest {
    private val connected = StatusEvent.connected(17, LocalListener(2080, true))
    private val status = MutableStateFlow(connected)

    @Test
    fun aStopCommandWaitsForAnIdleEvent() = runBlocking {
        var requests = 0
        val stop = async(start = CoroutineStart.UNDISPATCHED) {
            stopAndAwaitIdle(status, 2_000, { true }) { requests++ }
        }
        assertEquals(StatusEvent.STOPPING, status.value)
        assertFalse(stop.isCompleted)
        assertEquals(1, requests)
        status.value = StatusEvent.IDLE
        stop.await()
        assertEquals(StatusEvent.IDLE, status.value)
    }

    @Test
    fun aStalledStopCannotClaimAnActiveTunnelIsGone() = runBlocking {
        val error = runCatching {
            stopAndAwaitIdle(status, 5, { true }) { }
        }.exceptionOrNull()
        assertTrue(error is WireException)
        assertEquals(Wire.Errors.HELPER_UNAVAILABLE, (error as WireException).code)
        assertEquals(connected, status.value)
    }

    @Test
    fun aStalledStopCannotConfirmAnUnobservedShutdown() = runBlocking {
        val error = runCatching {
            stopAndAwaitIdle(status, 5, { false }) { }
        }.exceptionOrNull()
        assertTrue(error is WireException)
        assertEquals(Wire.States.ERROR, status.value.state)
    }

    @Test
    fun aNewerConnectionSurvivesALateStopReply() = runBlocking {
        val next = StatusEvent.connected(42)
        val stop = async(start = CoroutineStart.UNDISPATCHED) {
            runCatching {
                stopAndAwaitIdle(status, 2_000, { true }) { }
            }
        }
        status.value = StatusEvent.IDLE
        yield()
        status.value = next
        stop.await()
        assertEquals(next, status.value)
    }

    @Test
    fun aConcurrentStartCannotBeReplacedByATimeout() = runBlocking {
        val next = StatusEvent.connected(42)
        val error = runCatching {
            stopAndAwaitIdle(status, 5, { true }) { status.value = next }
        }.exceptionOrNull()
        assertTrue(error is WireException)
        assertEquals(next, status.value)
    }

    @Test
    fun anErrorIsNotAConfirmation() = runBlocking {
        val failure = StatusEvent.error(Wire.Errors.CORE_CRASHED, "Unexpected termination")
        val error = runCatching {
            stopAndAwaitIdle(status, 2_000, { false }) { status.value = failure }
        }.exceptionOrNull()
        assertTrue(error is WireException)
        assertEquals(Wire.Errors.CORE_CRASHED, (error as WireException).code)
        assertEquals(failure, status.value)
    }

    @Test
    fun anImmediateReplyIsObserved() = runBlocking {
        stopAndAwaitIdle(status, 2_000, { false }) { status.value = StatusEvent.IDLE }
        assertEquals(StatusEvent.IDLE, status.value)
    }
}
