package dev.commy.app.tunnel

import dev.commy.app.wire.Wire
import kotlin.math.max

/** Breakpoints account for launcher padding (already removed from the options)
 * and the longest of the two translations. Keep the controls in place across
 * state changes. A host that omits sizes gets a single line and a power icon.
 */
internal class WidgetLayout(fontScale: Float) {
    // 16 sp state label, dot, margins, and either the 48 dp icon target or
    // a padded 14 sp command. The two labels scale independently of the insets.
    private val scale = fontScale.coerceAtLeast(1f)
    val dotWidth = 84f + 56f * scale
    val fullStatusWidth = 84f + 124f * scale
    val buttonWidth = fullStatusWidth - 48f + max(120f, 40f + 88f * scale)
    val titleHeight = 8f + 36f * scale

    fun fit(width: Float, height: Float) = Face(
        showTitle = height >= titleHeight,
        dense = width < dotWidth,
        showButtonText = width >= buttonWidth,
        shortStatus = width < fullStatusWidth,
    )

    data class Face(
        val showTitle: Boolean,
        val dense: Boolean,
        val showButtonText: Boolean,
        val shortStatus: Boolean,
    )
}

/** A delayed tap must never turn a stale Stop button into a fresh connection. */
internal enum class WidgetAction {
    CONNECT,
    CANCEL,
    DISCONNECT,
    WAIT;

    companion object {
        fun forState(state: String) = when (state) {
            Wire.States.STARTING -> CANCEL
            Wire.States.CONNECTED -> DISCONNECT
            Wire.States.IDLE, Wire.States.ERROR -> CONNECT
            else -> WAIT
        }
    }
}
