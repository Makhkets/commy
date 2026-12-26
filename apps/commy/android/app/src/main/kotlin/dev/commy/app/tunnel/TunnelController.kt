package dev.commy.app.tunnel

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log
import androidx.core.content.ContextCompat
import dev.commy.app.wire.Wire
import dev.commy.app.wire.WireException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull

/**
 * The seam between the method channel and the tunnel service.
 *
 * A process-wide object rather than a binding, because the service and the
 * Flutter engine live in the same process (docs/03-platform-tunnel.md: no
 * process boundary on Android) and because it has to outlive the engine. A hot
 * restart, or the user dismissing the app and coming back, destroys the engine
 * and builds a new one on top of a tunnel that never stopped; the state it
 * re-subscribes to has to still be here.
 *
 * The trade-off that buys: a Go panic takes the UI down with it, where the
 * upstream sing-box client isolates the core in a `:box` process. Recovering
 * that isolation means AIDL and a second Flutter-free entry point, and is a
 * decision for a later milestone — noted in android/README.md.
 *
 * ## What it deliberately does not hold
 *
 * The configuration. It passes through on the way to the service and is dropped
 * the moment the core has it. The generated config carries every credential the
 * user owns, rule R2 keeps it in the encrypted store on the Dart side, and a
 * copy cached here "so boot can reconnect" would quietly undo that.
 */
internal object TunnelController {

    private const val TAG = "CommyTunnel"

    /** How long `start` waits for the service to report back. */
    private const val START_TIMEOUT_MS = 30_000L

    /** How long `stop` waits for the core to wind down before answering anyway. */
    private const val STOP_TIMEOUT_MS = 10_000L

    private val statusState = MutableStateFlow(StatusEvent.IDLE)
    private val blockingState = MutableStateFlow(false)

    /** Called only by the slot, never inferred from the user's preferences. */
    fun onBlockingChanged(blocking: Boolean) {
        blockingState.value = blocking
    }

    /**
     * `/status`.
     *
     * Replay both facts on subscription. The blocking interface may also
     * go away while the core remains idle, without a new status transition.
     */
    val status: Flow<String> = statusState.combine(blockingState) { event, blocking ->
        event.toJson(blocking)
    }.distinctUntilChanged()

    private val trafficFlow = events()
    private val logsFlow = events()

    /**
     * The last connection table, `[]` while no tunnel runs.
     *
     * A state rather than an event stream, for the reason `/status` is one:
     * the table is a snapshot, and a subscriber is owed the current one the
     * moment it subscribes. As an event stream it got nothing until the table
     * next changed. Opening the Connections tab with the tunnel down showed a
     * skeleton for good, because no tunnel means no change; "Refresh" on a
     * quiet tunnel did nothing; and a tunnel that went down left its last
     * table on screen, ages still counting, next to "Disconnected". Only the
     * latest table matters (wire-protocol.md), which is all a state keeps.
     */
    private val connectionsState = MutableStateFlow(CoreSnapshots.NO_CONNECTIONS)

    val traffic: Flow<String> = trafficFlow.asSharedFlow()
    val logs: Flow<String> = logsFlow.asSharedFlow()
    val connections: Flow<String> = connectionsState.asStateFlow()

    /**
     * Whether anyone reads [connections] right now: the Connections tab,
     * through its event channel. The core streams connections only while this
     * is true, see [OnDemandStream].
     */
    val connectionsWanted: Flow<Boolean> = connectionsState.subscriptionCount.map { it > 0 }

    @Volatile
    private var service: CommyVpnService? = null

    private val lock = Any()
    private var pendingConfig: String? = null
    private var startGate: CompletableDeferred<Unit>? = null
    private var stopGate: CompletableDeferred<Unit>? = null

    val isRunning: Boolean get() = service?.isCoreUp == true

    @Volatile
    private var widgetWatcher: Job? = null

    /**
     * Keeps the home-screen widgets in step with [status], for as long as the
     * process lives. Started the first time anything with a context touches
     * the tunnel; idempotent. A state flow of a few strings and a redraw per
     * change — nothing runs while nothing changes.
     */
    fun watchWidgets(context: Context) {
        if (widgetWatcher != null) {
            return
        }
        val app = context.applicationContext
        synchronized(this) {
            if (widgetWatcher != null) {
                return
            }
            widgetWatcher = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate).launch {
                statusState.collect { event ->
                    runCatching { CommyWidgetProvider.refresh(app, event.state) }
                }
            }
        }
    }

    val state: String get() = statusState.value.state

    /** Same wall-clock start as the app's uptime, for the notification timer. */
    val connectedSince: Long? get() = statusState.value.since

    /** Published only after libbox accepted and started the listener. */
    val localListener: LocalListener? get() = statusState.value.listener

    fun onReloaded(listener: LocalListener?) {
        statusState.update { previous ->
            if (previous.state == Wire.States.CONNECTED) previous.copy(listener = listener) else previous
        }
    }

    // ── called from the method channel ────────────────────────────────────

    /**
     * Brings the tunnel up.
     *
     * Answers `already_running` rather than restarting. The protocol allows
     * either, and Dart reads that code as success, so a double tap on Connect
     * does nothing visible — which is the point of the double-start acceptance
     * test. Changing the running configuration is `reload`, and changing the
     * node is `select`; neither of them belongs here.
     */
    suspend fun start(context: Context, config: String) {
        watchWidgets(context)
        if (isRunning) {
            throw WireException(Wire.Errors.ALREADY_RUNNING, "the tunnel is already up")
        }
        val gate = CompletableDeferred<Unit>()
        synchronized(lock) {
            pendingConfig = config
            startGate = gate
        }
        statusState.value = StatusEvent.STARTING
        try {
            ContextCompat.startForegroundService(
                context,
                Intent(context, CommyVpnService::class.java)
                    .setAction(CommyVpnService.ACTION_START),
            )
        } catch (error: Throwable) {
            forget()
            fail(Wire.Errors.HELPER_UNAVAILABLE, error.message.orEmpty())
            throw WireException.from(Wire.Errors.HELPER_UNAVAILABLE, error)
        }
        try {
            withTimeout(START_TIMEOUT_MS) { gate.await() }
        } catch (error: TimeoutCancellationException) {
            forget()
            service?.requestStop()
            val message = "the tunnel service did not report back in ${START_TIMEOUT_MS}ms"
            fail(Wire.Errors.HELPER_UNAVAILABLE, message)
            throw WireException(Wire.Errors.HELPER_UNAVAILABLE, message, error)
        }
    }

    /** Takes the tunnel down. Stopping an already stopped tunnel is a success. */
    suspend fun stop() {
        val running = service
        if (running == null) {
            statusState.value = StatusEvent.IDLE
            return
        }
        val gate = CompletableDeferred<Unit>()
        synchronized(lock) { stopGate = gate }
        statusState.value = StatusEvent.STOPPING
        running.requestStop()
        withTimeoutOrNull(STOP_TIMEOUT_MS) { gate.await() }
        synchronized(lock) { stopGate = null }
        // Reported idle even on timeout. A core that will not wind down is a
        // bug worth a log line, but leaving the UI stuck on "disconnecting"
        // with no way out is worse than being optimistic here.
        statusState.value = StatusEvent.IDLE
    }

    suspend fun reload(config: String) {
        val running = service ?: throw notRunning("reload")
        running.reload(config)
    }

    suspend fun closeConnection(id: String, start: Long): Boolean =
        service?.closeConnection(id, start) ?: false

    suspend fun select(group: String, tag: String) {
        val running = service ?: throw notRunning("select")
        running.select(group, tag)
    }

    /**
     * Measures one outbound.
     *
     * Returns null for "the probe did not come back", which is not an error:
     * an unreachable node and a broken app have to look different, and
     * `MeasureLatencyUseCase` draws a dash for null.
     */
    suspend fun urlTest(probe: LiveProbe): Long? {
        val running = service ?: throw notRunning(Wire.Methods.URL_TEST)
        return running.urlTest(probe)
    }

    /** The last groups the core reported, or an empty array when it is not up. */
    fun proxies(): String = service?.proxies() ?: CoreSnapshots.NO_GROUPS

    /**
     * Clears a tunnel notification that has no tunnel behind it.
     *
     * The core lives in this process, so when the process dies the tunnel dies
     * with it — and on Android 16 the service record, and with it the last
     * "Connected" the service posted, can outlive both (see
     * `CommyVpnService.reportTunnelLost` for why the restart that should
     * clean up never comes). Every app is on the open network by then, and
     * the shade says the opposite.
     *
     * Called when the activity starts, which is the next moment this process
     * is allowed to start a service: it asks the orphaned service to go away
     * and, if a tunnel was up ([TunnelMarks.tunnelUp]), reports the loss as
     * `core_crashed`, so the app opens on the error rather than on a quiet
     * "Disconnected" that hides what happened. A stale card of the blocking
     * interface is not a crash: the user had disconnected.
     *
     * The same start puts the blocking interface back when the kill switch was
     * on the last time anyone could ask (ADR-0016) — with no service alive,
     * nothing else would, and names would leak until the user connects. The
     * service confirms with the interface up and stands down if the answer
     * changed.
     *
     * Android 11 may remove the notification without restarting the service.
     * A start recorded on this boot is independent evidence of that loss.
     * A clean stop, including a stop into the block, clears that start.
     */
    fun clearOrphan(context: Context) {
        if (service != null || statusState.value.state != Wire.States.IDLE) {
            return
        }
        val orphaned = runCatching {
            val manager = context.getSystemService(NotificationManager::class.java)
            manager?.activeNotifications?.any { it.id == TunnelNotifications.ID_TUNNEL } == true
        }.getOrDefault(false)
        when (TunnelMarks(context).recovery(orphaned)) {
            TunnelRecovery.NONE -> return
            TunnelRecovery.REPORT_LOSS -> {
                val how = lastExit(context)
                Log.w(TAG, "the last process stopped with an active tunnel ($how)")
                fail(Wire.Errors.CORE_CRASHED, "the tunnel stopped with the last process: $how")
            }
            TunnelRecovery.CLEAR -> Log.i(TAG, "restoring what the kill switch needs")
        }
        runCatching {
            context.startService(
                Intent(context, CommyVpnService::class.java)
                    .setAction(CommyVpnService.ACTION_CLEAR),
            )
        }.onFailure { Log.w(TAG, "could not clear the orphaned tunnel: ${it.message}") }
    }

    /** How the last process of this app ended, in words, for the log. */
    private fun lastExit(context: Context): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            return "the system does not say how"
        }
        val info = runCatching {
            context.getSystemService(ActivityManager::class.java)
                ?.getHistoricalProcessExitReasons(context.packageName, 0, 1)
                ?.firstOrNull()
        }.getOrNull() ?: return "the system does not say how"
        return when (info.reason) {
            ApplicationExitInfo.REASON_CRASH, ApplicationExitInfo.REASON_CRASH_NATIVE -> "crashed"
            ApplicationExitInfo.REASON_SIGNALED -> "killed by signal ${info.status}"
            ApplicationExitInfo.REASON_LOW_MEMORY -> "killed to free memory"
            ApplicationExitInfo.REASON_EXIT_SELF -> "exited with status ${info.status}"
            else -> "ended, reason ${info.reason}"
        }
    }

    // ── called from the service ───────────────────────────────────────────

    fun attach(instance: CommyVpnService) {
        service = instance
        watchWidgets(instance)
    }

    fun detach(instance: CommyVpnService) {
        if (service === instance) {
            service = null
        }
        synchronized(lock) {
            stopGate?.complete(Unit)
            stopGate = null
        }
    }

    /**
     * Hands the configuration to the service exactly once.
     *
     * Cleared on read: it is a secret, and the shorter it is reachable the
     * better. A service started without one — always-on VPN, a system restart —
     * gets null and says so.
     */
    fun takePendingConfig(): String? = synchronized(lock) {
        val config = pendingConfig
        pendingConfig = null
        config
    }

    fun onStarted(since: Long, listener: LocalListener?) {
        statusState.value = StatusEvent.connected(since, listener)
        synchronized(lock) {
            startGate?.complete(Unit)
            startGate = null
        }
    }

    /**
     * A start that a later stop called off.
     *
     * Not a failure: the user tapped Disconnect on "Connecting…", and the stop
     * that won reports the state. Answering the waiting `start` now is what
     * keeps the app from sitting busy for the whole start timeout and then
     * showing an error for something the user did on purpose. The
     * configuration, a secret, goes with it.
     */
    fun onStartAborted() {
        synchronized(lock) {
            pendingConfig = null
            startGate?.complete(Unit)
            startGate = null
        }
    }

    fun onStartFailed(error: WireException) {
        statusState.value = StatusEvent.error(error.code, error.detail)
        synchronized(lock) {
            startGate?.completeExceptionally(error)
            startGate = null
        }
    }

    fun onStopped() {
        statusState.value = StatusEvent.IDLE
        synchronized(lock) {
            stopGate?.complete(Unit)
            stopGate = null
        }
    }

    /**
     * The core went away without being asked to.
     *
     * An external kill, a Go panic, a `serviceStop` we did not initiate, or the
     * system revoking the VPN. Sitting in `connected` with a dead core is the
     * named failure of manual scenario 9, so this always lands as an error
     * state even if nothing is listening at the time.
     */
    fun onCoreFailure(code: String, reason: String) {
        Log.w(TAG, "core failure: $code")
        fail(code, reason)
        synchronized(lock) {
            startGate?.completeExceptionally(WireException(code, reason))
            startGate = null
            stopGate?.complete(Unit)
            stopGate = null
        }
    }

    fun emitTraffic(json: String) {
        trafficFlow.tryEmit(json)
    }

    fun emitLogs(json: String) {
        logsFlow.tryEmit(json)
    }

    fun emitConnections(json: String) {
        connectionsState.value = json
    }

    // ── internals ─────────────────────────────────────────────────────────

    private fun fail(code: String, reason: String) {
        statusState.value = StatusEvent.error(code, reason)
    }

    private fun forget() = synchronized(lock) {
        pendingConfig = null
        startGate = null
    }

    private fun notRunning(what: String) =
        WireException(Wire.Errors.NOT_RUNNING, "$what needs a running core")

    /**
     * A hot event stream.
     *
     * `DROP_OLDEST` rather than back pressure: these are samples of a live
     * system, and a slow subscriber should see the recent ones, not stall the
     * Go thread that produced them. `tryEmit` never blocks with this policy,
     * which is what makes it safe to call from a libbox callback.
     */
    private fun events() = MutableSharedFlow<String>(
        replay = 0,
        extraBufferCapacity = 16,
        onBufferOverflow = BufferOverflow.DROP_OLDEST,
    )
}
