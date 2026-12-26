package dev.commy.app.tunnel

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.json.JSONArray
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * `/connections` as a subscriber sees it: the current table the moment it
 * subscribes, and an empty one once the tunnel is gone.
 *
 * The Connections tab subscribes when it opens and again on "Refresh". As an
 * event stream the channel answered neither until the table next changed, so
 * with the tunnel down the tab showed a skeleton for good.
 */
class ConnectionsTableTest {

    @Test
    fun `an end request matches one live flow and its opening time only`() {
        val row = ConnectionRow("first", "example.net", "", "direct", 10, 20, 42, "tcp")
        val table = linkedMapOf(row.id to row, "second" to row.copy(id = "second"))
        assertTrue(table.matchesLive("first", 42))
        assertFalse(table.matchesLive("first", 41))
        assertFalse(table.matchesLive("unknown", 42))
        table["first"] = row.copy(start = 43)
        assertFalse(table.matchesLive("first", 42))
        assertTrue(table.matchesLive("second", 42))
        table.remove("second")
        assertFalse(table.matchesLive("second", 42))
        table[""] = row.copy(id = "")
        assertFalse(table.matchesLive("", 42))
        table["first"] = row.copy(start = 0)
        assertFalse(table.matchesLive("first", 0))
    }

    @Test
    fun `a reset snapshot skips recent history before reading any destination`() {
        val table = linkedMapOf<String, ConnectionRow>()
        val live = ConnectionRow("live", "example.net", "", "direct", 10, 20, 42, "tcp")
        table.putLive(live.id, closedAt = 0) { live }
        table.putLive("past", closedAt = 100) { error("history must not be read") }

        assertEquals(listOf(live), table.values.toList())
        table.putLive(live.id, closedAt = 101) { error("closed rows need no metadata") }
        assertEquals(CoreSnapshots.NO_CONNECTIONS, CoreSnapshots.encodeConnections(table.values))
    }

    @Test
    fun `a new subscriber gets the current table straight away`() = runBlocking {
        TunnelController.emitConnections(TABLE)

        assertEquals(TABLE, withTimeout(TIMEOUT_MS) { TunnelController.connections.first() })
    }

    @Test
    fun `a closed bridge leaves an empty table behind`() = runBlocking {
        TunnelController.emitConnections(TABLE)
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

        CoreEventBridge(scope, onCoreLost = {}, onTraffic = { _, _ -> }).close()
        scope.cancel()

        assertEquals(
            CoreSnapshots.NO_CONNECTIONS,
            withTimeout(TIMEOUT_MS) { TunnelController.connections.first() },
        )
    }

    @Test
    fun `the empty table is the one the ticker would send for no rows`() {
        assertEquals(CoreSnapshots.encodeConnections(emptyList()), CoreSnapshots.NO_CONNECTIONS)
        assertEquals(0, JSONArray(CoreSnapshots.NO_CONNECTIONS).length())
    }

    private companion object {
        const val TIMEOUT_MS = 1_000L
        const val TABLE = """[{"id":"c-1","host":"example.com:443"}]"""
    }
}
