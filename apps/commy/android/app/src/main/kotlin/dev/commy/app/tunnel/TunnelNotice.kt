package dev.commy.app.tunnel

import dev.commy.app.wire.Wire

/**
 * Visible content of the persistent notification. Comparing formatted speeds
 * and the fixed start time lets System UI run the timer without extra posts.
 */
@ConsistentCopyVisibility
internal data class TunnelNotice private constructor(
    val state: String,
    val connectedAt: Long?,
    val speed: String?,
    val language: String?,
) {
    val showServers: Boolean get() = state == Wire.States.CONNECTED

    companion object {
        fun create(
            state: String,
            since: Long?,
            speed: String?,
            language: String?,
            now: Long = System.currentTimeMillis(),
        ): TunnelNotice {
            val connected = state == Wire.States.CONNECTED
            return TunnelNotice(
                state,
                since?.takeIf { connected && it in 1..now },
                speed.takeIf { connected },
                language,
            )
        }
    }
}
