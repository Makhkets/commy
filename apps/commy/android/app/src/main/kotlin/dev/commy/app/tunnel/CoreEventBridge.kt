package dev.commy.app.tunnel

import dev.commy.app.wire.Wire
import dev.commy.app.wire.WireException
import io.nekohasekai.libbox.CommandClient
import io.nekohasekai.libbox.CommandClientOptions
import io.nekohasekai.libbox.Connection
import io.nekohasekai.libbox.ConnectionEvents
import io.nekohasekai.libbox.Libbox
import io.nekohasekai.libbox.LogIterator
import io.nekohasekai.libbox.OutboundGroupIterator
import io.nekohasekai.libbox.StatusMessage
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/**
 * Everything coming back out of the core.
 *
 * On Android the return path is libbox's own command server, not the Clash API:
 * an HTTP server inside the tunnel process is memory we do not want and attack
 * surface we do not need, and Clash stays a desktop concern (ADR-0005).
 *
 * libbox wants one `CommandClient` per subscription, so there are four — status,
 * logs, groups and connections. The group client also carries selector
 * changes. The connections client is open only while the Connections tab
 * reads it ([OnDemandStream]).
 */
internal class CoreEventBridge(
    private val scope: CoroutineScope,
    private val onCoreLost: (String) -> Unit,
    private val onTraffic: (up: Long, down: Long) -> Unit,
) {

    private val closing = AtomicBoolean(false)
    private val lossReported = AtomicBoolean(false)

    private val clients = mutableListOf<CommandClient>()

    private var statusClient: CommandClient? = null

    @Volatile
    private var groupClient: CommandClient? = null

    @Volatile
    private var connectionsClient: CommandClient? = null

    /** Streams with a resubscribe in flight, so a burst of ends asks once. */
    private val resubscribing: MutableSet<Int> = ConcurrentHashMap.newKeySet()

    /**
     * Which subscription of each stream is the current one. A client let go
     * of may still report its own end afterwards; only the current one's end
     * is a reason to subscribe again, or the fresh stream would be replaced
     * every time the old one said goodbye.
     */
    private val groupGeneration = AtomicInteger()
    private val connectionsGeneration = AtomicInteger()

    private val connections = linkedMapOf<String, ConnectionRow>()
    private var connectionsDirty = false
    private var connectionsJob: Job? = null

    private val connectionsDemand = OnDemandStream(
        open = ::openConnections,
        close = ::closeConnections,
    )
    private var demandJob: Job? = null

    @Volatile
    private var lastGroups: List<GroupSnapshot> = emptyList()

    /** The most verbose log level passed on, see [CoreSnapshots.logThreshold]. */
    @Volatile
    private var logThreshold = CoreSnapshots.LOG_INFO

    /**
     * Subscribes to the status stream, which is the one to open before the
     * core starts: libbox serves it in any state, and its end is how a core
     * that died is noticed at all.
     */
    suspend fun start() {
        statusClient = open(Libbox.CommandStatus, StatusHandler())
    }

    /**
     * Subscribes to logs and groups, and to connections whenever they are
     * read. Only once the service has started.
     *
     * libbox refuses all three while the service is idle, each in its own way
     * (`daemon/started_service.go`, v1.13.16): the log stream opens with
     * `GetDefaultLogLevel`, and groups and connections with `waitForStarted`,
     * and both answer `os.ErrInvalid` unless the service is starting or
     * started. On that error the stream is over, for good and without a word.
     *
     * The log stream was the first to be caught — not one line of the core's
     * reached the screen in a release build. Groups lost the same race on a
     * fast device, and that one cost more: "Check" and "measure all" wait for
     * the group refresh a url test produces, the refresh never came, and every
     * server was reported down — and drawn grey — while traffic flowed through
     * it. Nothing is lost by waiting: the log starts with the lines the core
     * has kept (512, see `CoreSetup`), groups and connections with a full
     * snapshot.
     */
    suspend fun startStreams() {
        open(Libbox.CommandLog, LogHandler())
        groupClient = open(Libbox.CommandGroup, GroupHandler(groupGeneration.incrementAndGet()))
        demandJob = scope.launch {
            connectionsDemand.follow(TunnelController.connectionsWanted)
        }
    }

    /** Applies the log level of the config the core is about to run. */
    fun useConfig(options: CoreSnapshots.Options) {
        logThreshold = options.logThreshold
    }

    fun close() {
        closing.set(true)
        demandJob?.cancel()
        demandJob = null
        connectionsJob?.cancel()
        connectionsJob = null
        val all = synchronized(clients) { clients.toList().also { clients.clear() } }
        for (client in all) {
            runCatching { client.disconnect() }
        }
        statusClient = null
        groupClient = null
        connectionsClient = null
        // A tunnel that is down has nothing open. Said out loud, or the
        // Connections tab goes on listing the last table next to
        // "Disconnected". Under the lock the ticker emits under, after
        // `closing` is set: a tick that took its snapshot a moment ago cannot
        // put the old table back over this one.
        synchronized(connections) {
            connections.clear()
            TunnelController.emitConnections(CoreSnapshots.NO_CONNECTIONS)
        }
    }

    /** `getStartedAt`, or null when the core has not told us. */
    fun startedAtMillis(): Long? =
        runCatching { statusClient?.startedAt }.getOrNull()?.takeIf { it > 0 }

    fun proxies(): String = CoreSnapshots.encodeGroups(lastGroups)

    /** The detail sheet may have stayed open across a disconnect or a stream reset. */
    suspend fun closeConnection(id: String, start: Long): Boolean = withContext(Dispatchers.IO) {
        val client = connectionsClient ?: return@withContext false
        val live = synchronized(connections) { connections.matchesLive(id, start) }
        if (!live || connectionsClient !== client || closing.get()) return@withContext false
        // Do not hold the events lock over an RPC. The close itself produces
        // a removal event, and only that event may remove the current row.
        runCatching { client.closeConnection(id) }
            .getOrElse { throw WireException.from(Wire.Errors.UNKNOWN, it) }
        true
    }

    /** Points a group at one of its members, without touching the tunnel. */
    suspend fun select(group: String, tag: String) {
        val client = groupClient ?: throw notRunning()
        withContext(Dispatchers.IO) {
            runCatching { client.selectOutbound(group, tag) }
                .getOrElse { throw WireException.from(Wire.Errors.CONFIG_INVALID, it) }
        }
    }

    // ── plumbing ──────────────────────────────────────────────────────────

    private suspend fun open(command: Int, handler: CommandClientAdapter): CommandClient {
        val options = CommandClientOptions().apply {
            addCommand(command)
            // Go durations are nanoseconds. Passing milliseconds here gives a
            // status tick every 16 minutes and a traffic graph that never moves.
            setStatusInterval(STATUS_INTERVAL_NANOS)
        }
        val client = Libbox.newCommandClient(handler, options)
        connect(client)
        synchronized(clients) { clients += client }
        return client
    }

    /**
     * Connects, retrying while the command server comes up.
     *
     * The server is started a few instructions earlier on another thread, so
     * the first attempt losing the race is normal rather than exceptional.
     */
    private suspend fun connect(client: CommandClient) {
        var attempt = 0
        while (true) {
            val error = withContext(Dispatchers.IO) {
                runCatching { client.connect() }.exceptionOrNull()
            } ?: return
            attempt++
            if (attempt >= CONNECT_ATTEMPTS) {
                throw WireException.from(Wire.Errors.HELPER_UNAVAILABLE, error)
            }
            delay(CONNECT_RETRY_MS)
        }
    }

    /** Opens the connections subscription, for [connectionsDemand]. */
    private suspend fun openConnections() {
        connectionsClient = open(
            Libbox.CommandConnections,
            ConnectionHandler(connectionsGeneration.incrementAndGet()),
        )
        startConnectionTicker()
    }

    /** Lets the connections subscription go, for [connectionsDemand]. */
    private fun closeConnections() {
        // The generation moves first, so the handler let go of here does not
        // take the end of its stream for a reason to subscribe again.
        connectionsGeneration.incrementAndGet()
        release(connectionsClient)
        connectionsClient = null
        connectionsJob?.cancel()
        connectionsJob = null
        synchronized(connections) {
            connections.clear()
            connectionsDirty = false
        }
    }

    /**
     * Publishes the connection snapshot at most once a second.
     *
     * libbox reports deltas; the snapshot is assembled here because Dart cannot
     * tell a closed connection from a lost event. One hertz is the protocol's
     * ceiling and it is not arbitrary — a busy tunnel produces thousands of
     * events a second, and forwarding them raw floods the channel and stalls
     * the UI on a screen most users never open.
     */
    private fun startConnectionTicker() {
        connectionsJob = scope.launch {
            while (isActive) {
                delay(CONNECTIONS_INTERVAL_MS)
                val snapshot = synchronized(connections) {
                    if (!connectionsDirty) {
                        return@synchronized null
                    }
                    connectionsDirty = false
                    connections.values.toList()
                } ?: continue
                // Encoded outside the lock, which the Go thread delivering
                // connection events waits on; emitted inside it, and only
                // while open, so it cannot land after close() emptied the table.
                val json = CoreSnapshots.encodeConnections(snapshot)
                synchronized(connections) {
                    if (!closing.get()) {
                        TunnelController.emitConnections(json)
                    }
                }
            }
        }
    }

    /**
     * Opens a group or connections subscription again after it ended.
     *
     * libbox ends either stream the moment an update finds the service in
     * any state but started — and a reload puts it in another state for the
     * length of the restart. Left alone, the next "Check" after a routing edit
     * would wait on a stream that is gone. So the stream is reopened after a
     * short pause, until it holds or the bridge is closed; while the core is
     * still coming back, the new subscription fails the same way and asks
     * again. One attempt at a time per stream.
     */
    private fun resubscribe(command: Int) {
        if (closing.get() || !resubscribing.add(command)) {
            return
        }
        scope.launch {
            try {
                delay(RESUBSCRIBE_FIRST_MS)
                if (closing.get()) {
                    return@launch
                }
                if (command == Libbox.CommandGroup) {
                    val next = groupGeneration.incrementAndGet()
                    release(groupClient)
                    groupClient = open(Libbox.CommandGroup, GroupHandler(next))
                } else {
                    // Nothing, if the tab stopped reading in the meantime.
                    connectionsDemand.reopen()
                }
            } catch (error: Exception) {
                // The command server itself is gone; the status stream says
                // so on its own, and there is nothing left to subscribe to.
            } finally {
                resubscribing.remove(command)
            }
        }
    }

    /** Lets go of a client whose stream has ended. */
    private fun release(client: CommandClient?) {
        client ?: return
        runCatching { client.disconnect() }
        synchronized(clients) { clients.remove(client) }
    }

    private fun reportLoss(message: String) {
        if (closing.get() || !lossReported.compareAndSet(false, true)) {
            return
        }
        onCoreLost(message.ifBlank { "the core stopped responding" })
    }

    private fun notRunning() =
        WireException(Wire.Errors.NOT_RUNNING, "the core is not running")

    // ── handlers, all of them on Go threads ───────────────────────────────

    private inner class StatusHandler : CommandClientAdapter() {
        override fun writeStatus(message: StatusMessage) {
            // No event at all when statistics are off. A zero from "not
            // measuring" and a zero from "no traffic" are the same number, and
            // sending the first makes a working tunnel look dead.
            if (!message.trafficAvailable) {
                return
            }
            TunnelController.emitTraffic(
                CoreSnapshots.encodeTraffic(
                    up = message.uplink,
                    down = message.downlink,
                    upTotal = message.uplinkTotal,
                    downTotal = message.downlinkTotal,
                    at = System.currentTimeMillis(),
                ),
            )
            // The same tick drives the speed line on the notification, which is
            // the only readout a user has while the app is closed.
            onTraffic(CoreSnapshots.rate(message.uplink), CoreSnapshots.rate(message.downlink))
        }

        override fun disconnected(message: String?) = reportLoss(message.orEmpty())
    }

    private inner class LogHandler : CommandClientAdapter() {
        override fun writeLogs(messageList: LogIterator) {
            val threshold = logThreshold
            val lines = mutableListOf<Pair<String?, String>>()
            while (messageList.hasNext()) {
                val entry = messageList.next()
                if (entry.level > threshold) {
                    continue
                }
                lines += CoreSnapshots.logLevelName(entry.level) to entry.message
            }
            if (lines.isNotEmpty()) {
                TunnelController.emitLogs(CoreSnapshots.encodeLogs(lines))
            }
        }
    }

    private inner class GroupHandler(private val generation: Int) : CommandClientAdapter() {
        override fun writeGroups(message: OutboundGroupIterator) {
            val groups = mutableListOf<GroupSnapshot>()
            while (message.hasNext()) {
                val group = message.next()
                val items = mutableListOf<GroupItemSnapshot>()
                val itemIterator = group.items
                while (itemIterator.hasNext()) {
                    val item = itemIterator.next()
                    items += GroupItemSnapshot(
                        tag = item.tag,
                        type = item.type,
                        // getURLTestDelay(), not `.urlTestDelay`: Kotlin keeps
                        // the leading capitals of a getter that runs them
                        // together, so the synthetic property is `URLTestDelay`
                        // and the obvious spelling does not resolve.
                        urlTestDelay = item.getURLTestDelay(),
                    )
                }
                groups += GroupSnapshot(
                    tag = group.tag,
                    type = group.type,
                    selected = group.selected?.takeIf(String::isNotBlank),
                    selectable = group.selectable,
                    items = items,
                )
            }
            lastGroups = groups
        }

        override fun disconnected(message: String?) {
            if (generation == groupGeneration.get()) {
                resubscribe(Libbox.CommandGroup)
            }
        }
    }

    private inner class ConnectionHandler(private val generation: Int) : CommandClientAdapter() {
        override fun writeConnectionEvents(events: ConnectionEvents) {
            synchronized(connections) {
                // A batch still in flight from a subscription already let go
                // of would put its rows back into a table that was cleared.
                if (generation != connectionsGeneration.get()) {
                    return
                }
                if (events.reset) {
                    connections.clear()
                }
                val iterator = events.iterator()
                while (iterator.hasNext()) {
                    val event = iterator.next()
                    // getID(), not `.id` — see the note on getURLTestDelay().
                    val id = event.getID() ?: continue
                    when (event.type.toLong()) {
                        Libbox.ConnectionEventClosed -> connections.remove(id)
                        else -> merge(id, event.connection, event.uplinkDelta, event.downlinkDelta)
                    }
                }
                connectionsDirty = true
            }
        }

        override fun disconnected(message: String?) {
            if (generation == connectionsGeneration.get()) {
                resubscribe(Libbox.CommandConnections)
            }
        }

        /** Caller holds the `connections` monitor. */
        private fun merge(id: String, source: Connection?, up: Long, down: Long) {
            if (source != null) {
                connections.putLive(id, source.closedAt) { source.toRow(id) }
                return
            }
            // An update with no connection body carries deltas only, and only
            // for a row we were told about earlier. Nothing to fold them into
            // means the event that created it went missing; dropping it is
            // correct, the next full event will bring the row back.
            val existing = connections[id] ?: return
            connections[id] = existing.copy(up = existing.up + up, down = existing.down + down)
        }
    }

    private fun Connection.toRow(id: String): ConnectionRow = ConnectionRow(
        id = id,
        // displayDestination() is the domain when the core resolved one and the
        // address when it did not, which is what the screen wants to show.
        host = runCatching { displayDestination() }.getOrNull().orEmpty(),
        // Without the rule the connections screen answers nothing: "why is this
        // host going direct" is the only question it exists for.
        rule = rule.orEmpty(),
        outbound = outbound.orEmpty(),
        up = uplinkTotal,
        down = downlinkTotal,
        start = createdAt,
        network = network?.takeIf(String::isNotBlank) ?: DEFAULT_NETWORK,
    )

    private companion object {
        /** One second, in nanoseconds, because Go durations are nanoseconds. */
        const val STATUS_INTERVAL_NANOS = 1_000_000_000L

        const val CONNECTIONS_INTERVAL_MS = 1_000L
        const val CONNECT_ATTEMPTS = 20
        const val CONNECT_RETRY_MS = 100L
        const val RESUBSCRIBE_FIRST_MS = 500L
        const val DEFAULT_NETWORK = "tcp"
    }
}
