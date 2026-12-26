package dev.commy.app.tunnel

import org.json.JSONException
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Check literal Dart keys, including the URL previously discarded on Android. */
class LiveProbeTest {
    private val request = JSONObject()
        .put("tag", "node-7")
        .put("url", "http://203.0.113.10/generate_204")

    @Test
    fun `the binding gets the exact destination and member once`() {
        request.put("group", "my-group").put("timeoutMs", 6_000)
        var calls = 0
        val delay = LiveProbe(request, 5_000).measure { group, tag, url, timeout ->
            calls++
            assertEquals("my-group", group)
            assertEquals("node-7", tag)
            assertEquals("http://203.0.113.10/generate_204", url)
            assertEquals(6_000, timeout)
            19
        }
        assertEquals(19L, delay)
        assertEquals(1, calls)
    }

    @Test
    fun `only the group and timeout have defaults`() {
        for (groupValue in listOf(null, "   ")) {
            request.put("group", groupValue)
            val delay = LiveProbe(request, 5_000).measure { group, _, _, timeout ->
                assertEquals("proxy", group)
                assertEquals(5_000, timeout)
                3
            }
            assertEquals(3L, delay)
        }
    }

    @Test(expected = JSONException::class)
    fun `a missing target cannot select a built-in site`() {
        request.remove("url")
        LiveProbe(request, 5_000)
    }

    @Test
    fun `a blank target does not reach the core`() {
        request.put("url", " ")
        assertNull(LiveProbe(request, 5_000).measure { _, _, _, _ -> error("unexpected probe") })
    }

    @Test
    fun `a blank outbound is never replaced with the default`() {
        request.put("tag", " ")
        assertNull(LiveProbe(request, 5_000).measure { _, _, _, _ -> error("unexpected probe") })
    }

    @Test
    fun `timeouts cannot wrap when crossing the binding`() {
        for (timeout in listOf(-1L, 0L, Int.MAX_VALUE + 1L)) {
            request.put("timeoutMs", timeout)
            assertNull(LiveProbe(request, 5_000).measure { _, _, _, _ -> error("unexpected probe") })
        }
    }

    @Test
    fun `an unanswered retry does not reuse the previous measurement`() {
        val probe = LiveProbe(request, 5_000)
        assertEquals(10L, probe.measure { _, _, _, _ -> 10 })
        assertNull(probe.measure { _, _, _, _ -> 0 })
        assertNull(probe.measure { _, _, _, _ -> -1 })
    }
}
