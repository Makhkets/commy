package dev.commy.app.tunnel

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The JSON that crosses the channel, checked by the literal field names the
 * Dart side reads (packages/commy_core/docs/wire-protocol.md) — not by the
 * `Wire.Keys` constants, which is where a typo would be.
 */
class CoreSnapshotsTest {

    /** `keys()`, not `keySet()`: the test compiles against Android's org.json, which has only the first. */
    private fun JSONObject.fieldNames(): Set<String> = keys().asSequence().toSet()

    // ── /status ───────────────────────────────────────────────────────────

    @Test
    fun `a status event leaves out what it does not know`() {
        val json = JSONObject(StatusEvent.IDLE.toJson())

        assertEquals("idle", json.getString("state"))
        assertEquals(setOf("state"), json.fieldNames())
    }

    @Test
    fun `a block is only reported while disconnected`() {
        val error = StatusEvent.error("core_crashed", "the core stopped")
        for (event in listOf(StatusEvent.IDLE, error)) {
            assertEquals(true, JSONObject(event.toJson(blocking = true)).getBoolean("blocking"))
            assertFalse(JSONObject(event.toJson()).has("blocking"))
        }
        for (event in listOf(StatusEvent.STARTING, StatusEvent.STOPPING, StatusEvent.connected(17))) {
            assertFalse(JSONObject(event.toJson(blocking = true)).has("blocking"))
        }
    }

    @Test
    fun `connected carries the moment the tunnel came up`() {
        val json = JSONObject(StatusEvent.connected(1_727_000_000_000).toJson())

        assertEquals("connected", json.getString("state"))
        assertEquals(1_727_000_000_000, json.getLong("since"))
    }

    @Test
    fun `an error carries its code and its reason`() {
        val json = JSONObject(StatusEvent.error("core_crashed", "the core stopped").toJson())

        assertEquals("error", json.getString("state"))
        assertEquals("core_crashed", json.getString("code"))
        assertEquals("the core stopped", json.getString("reason"))
        assertFalse(json.has("since"))
    }

    // ── proxies() ─────────────────────────────────────────────────────────

    @Test
    fun `groups carry what the node list draws`() {
        val groups = listOf(
            GroupSnapshot(
                tag = "select",
                type = "selector",
                selected = "Finland",
                selectable = true,
                items = listOf(GroupItemSnapshot("Finland", "vless", 124)),
            ),
        )

        val group = JSONArray(CoreSnapshots.encodeGroups(groups)).getJSONObject(0)

        assertEquals("select", group.getString("tag"))
        assertEquals("selector", group.getString("type"))
        assertEquals("Finland", group.getString("selected"))
        assertTrue(group.getBoolean("selectable"))
        val item = group.getJSONArray("items").getJSONObject(0)
        assertEquals("Finland", item.getString("tag"))
        assertEquals("vless", item.getString("type"))
        assertEquals(124, item.getInt("urlTestDelay"))
        // Native only: the protocol has no use for when it was measured.
        assertFalse(item.has("urlTestTime"))
    }

    @Test
    fun `a group with nothing selected has no selected field`() {
        val groups = listOf(GroupSnapshot("auto", "urltest", null, false, emptyList()))

        val group = JSONArray(CoreSnapshots.encodeGroups(groups)).getJSONObject(0)

        assertFalse(group.has("selected"))
    }

    @Test
    fun `no core is an empty array, not an error`() {
        assertEquals(0, JSONArray(CoreSnapshots.NO_GROUPS).length())
    }

    // ── /traffic and /connections ─────────────────────────────────────────

    @Test
    fun `a traffic tick names rates and totals apart`() {
        val json = JSONObject(CoreSnapshots.encodeTraffic(1, 2, 3, 4, 5))

        assertEquals(1, json.getLong("up"))
        assertEquals(2, json.getLong("down"))
        assertEquals(3, json.getLong("upTotal"))
        assertEquals(4, json.getLong("downTotal"))
        assertEquals(5, json.getLong("at"))
    }

    @Test
    fun `the tick after a live reload carries no negative rate`() {
        // libbox subtracts the old session's totals from the new core's,
        // which start from zero: 850 MB and 3 MB carried before the reload.
        val json = JSONObject(CoreSnapshots.encodeTraffic(-850_000_000, -3_000_000, 1_024, 2_048, 5))

        assertEquals(0, json.getLong("up"))
        assertEquals(0, json.getLong("down"))
        // The totals are the new core's own and pass as they are.
        assertEquals(1_024, json.getLong("upTotal"))
        assertEquals(2_048, json.getLong("downTotal"))
    }

    @Test
    fun `a connection row carries every column of the connections screen`() {
        val row = ConnectionRow("id1", "example.org:443", "final", "Finland", 10, 20, 30, "tcp")

        val json = JSONArray(CoreSnapshots.encodeConnections(listOf(row))).getJSONObject(0)

        assertEquals(
            setOf("id", "host", "rule", "outbound", "up", "down", "start", "network"),
            json.fieldNames(),
        )
        assertEquals("example.org:443", json.getString("host"))
        assertEquals(20, json.getLong("down"))
    }

    // ── /logs ─────────────────────────────────────────────────────────────

    @Test
    fun `log lines carry a level only when the core gave a real one`() {
        val lines = JSONArray(CoreSnapshots.encodeLogs(listOf("warn" to "slow", null to "plain")))

        assertEquals("warn", lines.getJSONObject(0).getString("level"))
        assertEquals("slow", lines.getJSONObject(0).getString("message"))
        assertFalse(lines.getJSONObject(1).has("level"))
        assertTrue(lines.getJSONObject(1).has("at"))
    }

    @Test
    fun `log levels are logrus numbers and zero is not a panic`() {
        assertNull(CoreSnapshots.logLevelName(0))
        assertEquals("fatal", CoreSnapshots.logLevelName(1))
        assertEquals("error", CoreSnapshots.logLevelName(2))
        assertEquals("warn", CoreSnapshots.logLevelName(3))
        assertEquals("info", CoreSnapshots.logLevelName(4))
        assertEquals("debug", CoreSnapshots.logLevelName(5))
        assertEquals("trace", CoreSnapshots.logLevelName(6))
        assertNull(CoreSnapshots.logLevelName(7))
    }

    @Test
    fun `the log threshold is the level the config names`() {
        assertEquals(4, CoreSnapshots.options("""{"log":{"level":"info"}}""").logThreshold)
        assertEquals(3, CoreSnapshots.options("""{"log":{"level":"warning"}}""").logThreshold)
        assertEquals(2, CoreSnapshots.options("""{"log":{"level":"error"}}""").logThreshold)
    }

    @Test
    fun `a disabled log lets nothing through`() {
        assertEquals(
            CoreSnapshots.LOG_NONE,
            CoreSnapshots.options("""{"log":{"disabled":true,"level":"info"}}""").logThreshold,
        )
    }

    @Test
    fun `no level, or no log at all, is trace, as in sing-box`() {
        assertEquals(6, CoreSnapshots.options("""{"log":{}}""").logThreshold)
        assertEquals(6, CoreSnapshots.options("""{"outbounds":[]}""").logThreshold)
        assertEquals(6, CoreSnapshots.options("not json").logThreshold)
    }
}
