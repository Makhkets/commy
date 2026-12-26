package dev.commy.app.tunnel

import dev.commy.app.wire.Wire
import org.json.JSONArray
import org.json.JSONObject

/**
 * Plain copies of the libbox values that cross the channel.
 *
 * Everything gomobile hands a callback is a proxy over a Go object whose
 * lifetime ends with the callback. Reading a field after the handler returns is
 * a use-after-free with no exception to catch, so every handler copies what it
 * needs into one of these and lets the proxy go.
 */
internal data class GroupSnapshot(
    val tag: String,
    val type: String,
    val selected: String?,
    val selectable: Boolean,
    val items: List<GroupItemSnapshot>,
) {
    fun toJson(): JSONObject = JSONObject().apply {
        put(Wire.Keys.TAG, tag)
        put(Wire.Keys.TYPE, type)
        put(Wire.Keys.SELECTED, selected)
        put(Wire.Keys.SELECTABLE, selectable)
        put(Wire.Keys.ITEMS, JSONArray(items.map(GroupItemSnapshot::toJson)))
    }
}

internal data class GroupItemSnapshot(
    val tag: String,
    val type: String?,
    /** Milliseconds. `0` means "never measured", not "instant". */
    val urlTestDelay: Int,
) {
    fun toJson(): JSONObject = JSONObject().apply {
        put(Wire.Keys.TAG, tag)
        put(Wire.Keys.TYPE, type)
        put(Wire.Keys.URL_TEST_DELAY, urlTestDelay)
    }
}

/**
 * One row of the `/connections` snapshot.
 *
 * `up` and `down` are cumulative byte counts for the connection, matching
 * `ConnectionInfo.uploadTotal` / `downloadTotal` on the Dart side — not rates.
 */
internal data class ConnectionRow(
    val id: String,
    val host: String,
    val rule: String,
    val outbound: String,
    val up: Long,
    val down: Long,
    val start: Long,
    val network: String,
) {
    fun toJson(): JSONObject = JSONObject().apply {
        put(Wire.Keys.ID, id)
        put(Wire.Keys.HOST, host)
        put(Wire.Keys.RULE, rule)
        put(Wire.Keys.OUTBOUND, outbound)
        put(Wire.Keys.UP, up)
        put(Wire.Keys.DOWN, down)
        put(Wire.Keys.START, start)
        put(Wire.Keys.NETWORK, network)
    }
}

/** Reject missing or recycled keys, including default timestamps. */
internal fun Map<String, ConnectionRow>.matchesLive(id: String, start: Long): Boolean =
    id.isNotBlank() && start > 0L && get(id)?.start == start

/**
 * libbox includes recent history as NEW events in a reset snapshot. A
 * nonzero ClosedAt on the connection itself is the only difference from a
 * live row. Skip it before reading host or rule information through JNI.
 */
internal inline fun MutableMap<String, ConnectionRow>.putLive(
    id: String,
    closedAt: Long,
    row: () -> ConnectionRow,
) {
    if (closedAt != 0L) {
        remove(id)
    } else {
        this[id] = row()
    }
}

internal object CoreSnapshots {

    /** `proxies()` answers an empty array when the core is not running. */
    const val NO_GROUPS = "[]"

    /** The connection table while no tunnel runs: there is nothing open. */
    const val NO_CONNECTIONS = "[]"

    fun encodeGroups(groups: List<GroupSnapshot>): String =
        JSONArray(groups.map(GroupSnapshot::toJson)).toString()

    fun encodeConnections(rows: Collection<ConnectionRow>): String =
        JSONArray(rows.map(ConnectionRow::toJson)).toString()

    /**
     * A `/traffic` tick.
     *
     * Only ever called when `StatusMessage.getTrafficAvailable()` was true: a
     * zero from "statistics are off" and a zero from "no traffic" are the same
     * number, and sending the first one makes a working tunnel look dead.
     *
     * The rates go through [rate]; the totals are passed as they are.
     */
    fun encodeTraffic(
        up: Long,
        down: Long,
        upTotal: Long,
        downTotal: Long,
        at: Long,
    ): String = JSONObject().apply {
        put(Wire.Keys.UP, rate(up))
        put(Wire.Keys.DOWN, rate(down))
        put(Wire.Keys.UP_TOTAL, upTotal)
        put(Wire.Keys.DOWN_TOTAL, downTotal)
        put(Wire.Keys.AT, at)
    }.toString()

    /**
     * A rate from a status tick, never below zero.
     *
     * libbox computes a tick's rate as the total now minus the total it saw on
     * the previous tick, and keeps that baseline across a live reload. The
     * reload builds a new core whose totals start again from zero, so the
     * first tick after it is minus everything the session had carried: the
     * home screen read "↑ -850 MB/s" for a second after a routing edit. Nothing
     * moved backwards, so the honest rate is zero.
     */
    fun rate(delta: Long): Long = delta.coerceAtLeast(0)

    /**
     * A batch of `/logs` lines.
     *
     * Raw. Redaction is rule R3 and it happens in Dart's `AppLogger`, because
     * this side has no idea which substring is a credential and a regex written
     * here would cut the useful half while leaving the dangerous half
     * (`wire-protocol.md`, "/logs").
     */
    fun encodeLogs(lines: List<Pair<String?, String>>): String = JSONArray(
        lines.map { (level, message) ->
            JSONObject().apply {
                put(Wire.Keys.LEVEL, level)
                put(Wire.Keys.MESSAGE, message)
                put(Wire.Keys.AT, System.currentTimeMillis())
            }
        },
    ).toString()

    /**
     * Maps a `LogEntry.level` onto the names the protocol lists.
     *
     * The numbering is logrus's, which sing-box inherits: panic 0 … trace 6.
     * Level 0 is returned as `null` rather than `panic` on purpose — zero is
     * also what an unset int field holds, and labelling ordinary output as a
     * panic is a worse failure than not labelling it at all. Dart recovers the
     * level from the text itself when the field is absent, which the protocol
     * explicitly allows.
     */
    fun logLevelName(level: Int): String? = when (level) {
        1 -> "fatal"
        2 -> "error"
        3 -> "warn"
        4 -> "info"
        5 -> "debug"
        6 -> "trace"
        else -> null
    }

    /** A threshold no line passes: the config switched the log off. */
    const val LOG_NONE = -1

    /** The app's default level, `info`, for before a config is known. */
    const val LOG_INFO = 4

    /** Only the log threshold and listener survive this parse. */
    data class Options(val logThreshold: Int, val listener: LocalListener?)

    fun options(config: String): Options {
        val document = runCatching { JSONObject(config) }.getOrNull()
        return Options(logThreshold(document?.optJSONObject("log")), LocalListener.fromConfig(document))
    }

    /**
     * The most verbose level [log] asks for, numbered like [logLevelName].
     *
     * The core does not apply it to us. libbox hands its platform writer every
     * line at every level (`log/observable.go`, v1.13.16) and leaves the choice
     * to the client — sing-box's own app filters in its log screen. Ours did
     * not filter at all, so an app set to `info` received every trace line the
     * core wrote: per-packet Vision padding while traffic flowed, and a burst
     * of several hundred lines whenever "Check" measured the servers. The
     * config is the one place the user's choice is written down, so it is read
     * from there: the same rules as `log.New` — off when disabled, the named
     * level when there is one, trace when there is none.
     */
    private fun logThreshold(log: JSONObject?): Int {
        if (log == null) return LEVEL_TRACE
        if (log.optBoolean("disabled")) {
            return LOG_NONE
        }
        return when (log.optString("level")) {
            "panic" -> 0
            "fatal" -> 1
            "error" -> 2
            "warn", "warning" -> 3
            "info" -> LOG_INFO
            "debug" -> 5
            else -> LEVEL_TRACE
        }
    }

    private const val LEVEL_TRACE = 6
}
