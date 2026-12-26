package dev.commy.app.tunnel

import dev.commy.app.wire.Wire
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class WidgetLayoutTest {
    @Test
    fun `a launcher with no size data gets a safe single line and a power target`() {
        val face = WidgetLayout(1f).fit(0f, 0f)
        assertFalse(face.showButtonText)
        assertFalse(face.showTitle)
        assertTrue(face.shortStatus)
        assertTrue(face.dense)
    }

    @Test
    fun `narrow widgets keep status ahead of branding and action text`() {
        val layout = WidgetLayout(1f)
        // The launcher removes its own padding before reporting the size.
        val smallest = layout.fit(164f, 40f)
        assertFalse(smallest.showTitle)
        assertTrue(smallest.shortStatus)
        assertFalse(smallest.showButtonText)
        assertFalse(smallest.dense)

        val regular = layout.fit(214f, 54f)
        assertTrue(regular.showTitle)
        assertFalse(regular.shortStatus)
        assertFalse(regular.showButtonText)
        assertTrue(layout.fit(294f, 64f).showButtonText)
    }

    @Test
    fun `double size text takes the space of the dot before the label is truncated`() {
        val layout = WidgetLayout(2f)
        assertTrue(layout.fit(164f, 40f).dense)
        val wider = layout.fit(344f, 76f)
        assertFalse(wider.dense)
        assertFalse(wider.shortStatus)
        assertFalse(wider.showButtonText)
        assertFalse(wider.showTitle)
    }

    @Test
    fun `each responsive layout fits its advertised minimum size`() {
        for (scale in listOf(0.85f, 1f, 1.3f, 1.5f, 2f)) {
            val layout = WidgetLayout(scale)
            assertFalse(layout.fit(layout.dotWidth, 1f).dense)
            assertTrue(layout.fit(layout.dotWidth, 1f).shortStatus)
            assertFalse(layout.fit(layout.fullStatusWidth, 1f).shortStatus)
            assertFalse(layout.fit(layout.fullStatusWidth, 1f).showButtonText)
            assertTrue(layout.fit(layout.buttonWidth, 1f).showButtonText)
            assertTrue(layout.fit(1f, layout.titleHeight).showTitle)
        }
    }

    @Test
    fun `only idle and failed states lead to a new connection`() {
        assertEquals(WidgetAction.CONNECT, WidgetAction.forState(Wire.States.IDLE))
        assertEquals(WidgetAction.CONNECT, WidgetAction.forState(Wire.States.ERROR))
        assertEquals(WidgetAction.DISCONNECT, WidgetAction.forState(Wire.States.CONNECTED))
        assertEquals(WidgetAction.CANCEL, WidgetAction.forState(Wire.States.STARTING))
        assertEquals(WidgetAction.WAIT, WidgetAction.forState(Wire.States.STOPPING))
        assertEquals(WidgetAction.WAIT, WidgetAction.forState("unknown"))
    }
}
