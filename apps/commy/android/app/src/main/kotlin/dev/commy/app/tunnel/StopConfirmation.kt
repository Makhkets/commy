package dev.commy.app.tunnel

import dev.commy.app.wire.Wire
import dev.commy.app.wire.WireException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.getAndUpdate
import kotlinx.coroutines.withTimeoutOrNull

/**
 * A stop is confirmed by the service, never by the clock. Backup restore
 * depends on this distinction before it can replace the server library.
 * Observing the state itself also handles a reply inside [requestStop].
 */
internal suspend fun stopAndAwaitIdle(
    status: MutableStateFlow<StatusEvent>,
    timeoutMs: Long,
    isCoreUp: () -> Boolean,
    requestStop: () -> Unit,
) {
    val previous = status.getAndUpdate { StatusEvent.STOPPING }
    if (previous != StatusEvent.STOPPING) requestStop()
    val reply = withTimeoutOrNull(timeoutMs) {
        status.first { it == StatusEvent.IDLE || it.state == Wire.States.ERROR }
    }
    if (reply == StatusEvent.IDLE) return
    if (reply != null) {
        throw WireException(
            reply.code ?: Wire.Errors.HELPER_UNAVAILABLE,
            reply.reason ?: "the tunnel service failed during shutdown",
        )
    }

    // A live core still needs a working Disconnect button and the original
    // listener warning. A newer event must win over the timeout.
    val code = Wire.Errors.HELPER_UNAVAILABLE
    val detail = "the tunnel service did not confirm shutdown within ${timeoutMs}ms"
    val fallback = if (previous.state == Wire.States.CONNECTED && isCoreUp()) {
        previous
    } else {
        StatusEvent.error(code, detail)
    }
    status.compareAndSet(StatusEvent.STOPPING, fallback)
    throw WireException(code, detail)
}
