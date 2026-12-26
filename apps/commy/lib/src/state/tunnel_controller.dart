/// The connect flow: status in, actions out.
///
/// The status the button draws is **not** simply the core's status. Two things
/// the core cannot know are folded in here:
///
/// * a call that failed before the core was ever reached — a config that would
///   not build, a node that vanished — has to look like an error, not like
///   nothing happening;
/// * the gap between tapping connect and the core's first `starting` event has
///   to look busy, or the button reads as dead for a few hundred milliseconds.
///
/// Closing a native error acknowledges that event only. The raw status
/// remains available for diagnostics and drives the blocking indicator.
library;

import 'dart:async';

import 'package:commy/src/di/infrastructure_providers.dart';
import 'package:commy/src/di/repository_providers.dart';
import 'package:commy/src/di/use_case_providers.dart';
import 'package:commy/src/state/app_visibility.dart';
import 'package:commy/src/state/core_status_provider.dart';
import 'package:commy/src/state/library_providers.dart';
import 'package:commy/src/state/settings_editor.dart';
import 'package:commy_config/commy_config.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

export 'package:commy/src/state/core_status_provider.dart';

/// The tag the log lines from this file carry.
const String _tag = 'tunnel';

/// The manual destination shown beside the connect button.
///
/// Resolve against the same unfiltered panel order as [TunnelController].
/// A first import or a removed server may leave no stored selection. An
/// already running tunnel, however, must never be labelled with a guess.
final manualRouteNodeProvider = Provider<ProxyNode?>((ref) {
  final status = ref.watch(coreStatusProvider).value;
  if (status is TunnelConnected ||
      status is TunnelChecking ||
      status is TunnelStopping) {
    return ref.watch(selectedNodeProvider);
  }
  final choice = ref.watch(selectedNodeIdProvider);
  if (choice.isLoading && !choice.hasValue) {
    return null;
  }
  final all = ref.watch(nodesProvider).value ?? const <ProxyNode>[];
  return _manualTarget(all, choice.value);
});

ProxyNode? _manualTarget(List<ProxyNode> all, String? selectedId) {
  if (selectedId != null) {
    for (final node in all) {
      if (node.id == selectedId) {
        return node;
      }
    }
  }
  return all.firstOrNull;
}

/// The server whose row is marked as the active one, or `null` when none is.
///
/// Deliberately not the same question as "what is stored". On Auto the core
/// chooses, and the stored id is only the server the list leads with — marking
/// it would tell the user their traffic is on a server that may well not be
/// carrying any. Every list in the app asks this, not the selection.
final activeNodeIdProvider = Provider<String?>((ref) {
  if (ref.watch(autoSelectedProvider)) {
    return null;
  }
  return ref.watch(manualRouteNodeProvider)?.id;
});

/// Live throughput. One sample a second while the tunnel is up.
final trafficProvider = StreamProvider<TrafficSample>((ref) {
  return ref.watch(coreClientProvider).traffic;
});

/// Open connections, refreshed by the core.
///
/// Auto-disposed, so leaving the Connections tab cancels the subscription.
/// Kept, it was only paused: a paused subscription to the channel's broadcast
/// stream queues every event, and the core sends the whole table once a second
/// while there is traffic — an hour in the background after one look at the
/// tab was thousands of snapshots, all decoded at once on the UI isolate when
/// the tab was opened again. On Android the core also streams connections
/// only while this channel has a listener (a JNI crossing per connection event
/// and a JSON encode of the table every second). The data is a snapshot, so
/// nothing is lost by letting go: a new listener gets the current table
/// straight away.
///
/// Let go of while the app is hidden too. The tab on top of the stack with
/// the app in the background is not left, so nothing pauses it, and the
/// tunnel keeps the process alive: the table went on arriving once a second,
/// decoded on the UI isolate, for a screen nobody could see.
final StreamProvider<List<ConnectionInfo>> connectionsProvider =
    StreamProvider.autoDispose((ref) {
  if (!ref.watch(appVisibleProvider)) {
    return const Stream<List<ConnectionInfo>>.empty();
  }
  return ref.watch(coreClientProvider).connections;
});

/// Everything the log screen shows: core lines and our own, merged.
///
/// Kept when the screen is left, so coming back shows the log at once. Kept
/// is paused, and a paused stream queues; the repository's stream lets go
/// while it is paused and hands back the current view when it resumes, so a
/// log screen visited once costs nothing while the user is elsewhere.
///
/// And let go of while the app is hidden, for the same reason as
/// [connectionsProvider]: the log screen on top of the stack is not left
/// when the whole app goes into the background, and every line the core
/// wrote copied the whole view for it. Shown again, the watch starts afresh
/// with the view as it is by then.
final logLinesProvider = StreamProvider<List<LogLine>>((ref) {
  if (!ref.watch(appVisibleProvider)) {
    return const Stream<List<LogLine>>.empty();
  }
  return ref.watch(logRepositoryProvider).watch();
});

/// A second-resolution clock for the session timer and connection ages.
///
/// One ticker for the whole app: a `Timer.periodic` per row is how a list of
/// forty connections turns into forty rebuilds a second.
final clockProvider = StreamProvider<DateTime>((ref) {
  return Stream<DateTime>.periodic(
    const Duration(seconds: 1),
    (_) => DateTime.now(),
  );
});

/// How often the app asks the core which member each group is pointed at.
///
/// Five seconds, and the number is picked against what actually moves: the
/// Auto group re-measures every five minutes and only switches when a member
/// comes back at least `autoGroupTolerance` better. This is not tracking
/// anything live — it is the delay between the core changing its mind and the
/// screen saying so.
const Duration _groupPoll = Duration(seconds: 5);

/// What the running core says its outbound groups are pointed at.
///
/// Polled, because there is nothing to subscribe to: libbox pushes status,
/// traffic, logs and connections, and answers about groups only when asked.
///
/// It asks nothing at all unless the user is on Auto and the tunnel is up.
/// With a server chosen by hand the app already knows the answer — it is the
/// one the user tapped — and a poll that answers a question nobody asked is
/// how a battery goes missing.
///
/// For the same reason it asks only while somebody can see the answer: while
/// a screen that shows it is listening, and while the app is on screen. Home
/// stays mounted under Settings, and the process stays alive in the
/// background for the tunnel's sake; the poll used to go on through both,
/// every five seconds for hours, queueing each answer behind the paused
/// subscription until Home was shown again. When it starts again it asks at
/// once, so the label is current without waiting out an interval.
final proxyGroupsProvider = StreamProvider<List<ProxyGroup>>((ref) {
  final core = ref.watch(coreClientProvider);
  final isUp = switch (ref.watch(coreStatusProvider).value) {
    TunnelConnected() || TunnelChecking() => true,
    _ => false,
  };
  if (!isUp || !ref.watch(autoSelectedProvider)) {
    return Stream<List<ProxyGroup>>.value(const <ProxyGroup>[]);
  }

  final controller = StreamController<List<ProxyGroup>>();
  var asking = false;
  Future<void> ask() async {
    // One question at a time: a channel that answers slower than the interval
    // would otherwise queue calls until it answers them all at once.
    if (asking || controller.isClosed) {
      return;
    }
    asking = true;
    try {
      final groups = await core.proxies();
      if (!controller.isClosed) {
        controller.add(groups);
      }
    } on Object catch (error) {
      // Deliberately not an error state. This drives one line of a row; a
      // core that will not answer must not turn the server list into a
      // failure screen.
      ref.read(appLoggerProvider).debug('proxies failed: $error', tag: _tag);
    } finally {
      asking = false;
    }
  }

  Timer? timer;
  var listened = true;
  var visible = true;
  // Reads no provider: it runs inside `onCancel` and `onResume`, where
  // Riverpod does not allow it. Visibility comes in through the listener.
  void poll() {
    if (!listened || !visible || controller.isClosed) {
      timer?.cancel();
      timer = null;
      return;
    }
    if (timer == null) {
      timer = Timer.periodic(_groupPoll, (_) => unawaited(ask()));
      unawaited(ask());
    }
  }

  ref
    ..listen<bool>(
      appVisibleProvider,
      (_, next) {
        visible = next;
        poll();
      },
      fireImmediately: true,
    )
    ..onCancel(() {
      listened = false;
      poll();
    })
    ..onResume(() {
      listened = true;
      poll();
    })
    ..onDispose(() {
      timer?.cancel();
      unawaited(controller.close());
    });
  return controller.stream;
});

/// The server the Auto group is sending traffic through right now.
///
/// `null` until the core has answered, and `null` for good on a tunnel that
/// is down: Auto without a running core is a preference, not a destination.
final autoNodeProvider = Provider<ProxyNode?>((ref) {
  final groups = ref.watch(proxyGroupsProvider).value ?? const <ProxyGroup>[];
  String? id;
  for (final group in groups) {
    final member = group.now;
    if (group.tag == SingBoxTags.autoGroup && member != null) {
      id = SingBoxTags.nodeIdOf(member);
      break;
    }
  }
  if (id == null) {
    return null;
  }
  for (final node in ref.watch(nodesProvider).value ?? const <ProxyNode>[]) {
    if (node.id == id) {
      return node;
    }
  }
  return null;
});

/// Pipes the core's log stream and our own logger into the log repository.
///
/// Watched once, from the root widget, so the buffer keeps filling while the
/// user is on any screen — a log that only records while the log screen is
/// open answers no question anybody has.
///
/// The logger's ring buffer is replayed before the stream is followed.
/// `AppLogger.lines` is broadcast, so a late subscriber sees nothing written
/// before it — and the lines written before this provider builds are exactly
/// the ones a bug report opens with: the boot warning from `main()`, and the
/// factory's "running on the fake core" note, which is written *inside* the
/// `coreClientProvider` watch below. `AppLogger` prescribes the order used
/// here: read `buffer` once on attach, then follow `lines`.
final logPumpProvider = Provider<void>((ref) {
  final core = ref.watch(coreClientProvider);
  final logger = ref.watch(appLoggerProvider);
  final repository = ref.watch(logRepositoryProvider);

  // No deduplication, on purpose. `AppLogger.add` is synchronous and there is
  // no await between this snapshot and the subscription below, so a line is
  // either in the backlog or on the stream, never both. A check by `LogLine`
  // equality would only ever drop a line the app genuinely wrote twice.
  //
  // The drain runs once because the three providers above never rebuild.
  // Queue item #17 gave them disposal, not a new lifecycle: they are closed
  // with the scope and never invalidated inside one. The day one of them is,
  // the backlog would be replayed — the guard belongs with that change.
  final backlog = logger.buffer;
  if (backlog.isNotEmpty) {
    unawaited(repository.appendAll(backlog));
  }

  final fromCore = core.logs.listen(
    (line) => unawaited(repository.append(line)),
    onError: (Object error) {
      logger.warn('core log stream failed: $error', tag: _tag);
    },
  );
  final fromApp = logger.lines.listen(
    (line) => unawaited(repository.append(line)),
  );

  ref.onDispose(() {
    unawaited(fromCore.cancel());
    unawaited(fromApp.cancel());
  });
});

/// The status the connect button draws.
final tunnelStatusProvider = Provider<TunnelStatus>((ref) {
  final action = ref.watch(tunnelControllerProvider);
  final reported =
      ref.watch(coreStatusProvider).value ?? const TunnelStatus.idle();
  final failure = action.failure;
  if (failure != null) {
    return TunnelStatus.error(failure, isBlocking: reported.isBlocking);
  }
  if (action.isBusy && (reported is TunnelIdle || reported is TunnelError)) {
    return const TunnelStatus.starting();
  }
  if (reported is TunnelError && action.coreFailureDismissed) {
    return TunnelStatus.idle(isBlocking: reported.isBlocking);
  }
  // `checking` is the one state the core never reports. It is derived here,
  // which is exactly the asymmetry scripts/check_wire_contract.py records when
  // it lists `checking` under DART_ONLY_STATES.
  if (action.isChecking && reported is TunnelConnected) {
    return TunnelStatus.checking(
      since: reported.since,
      nodeId: reported.nodeId,
      listener: reported.listener,
    );
  }
  return reported;
});

/// Probes reachability once each time the tunnel comes up.
///
/// docs/05-ux-flows.md puts `checking` between `connected` and "готово", and
/// says why: a raised tunnel is not working internet — the server may be dead,
/// the quota spent, the provider filtering. Without this the state exists in
/// the domain, in the codec and in the button, and never once happens on a
/// device.
///
/// Watched from the root, like the log pump: the probe belongs to the
/// connection, not to whichever screen is on top when it comes up.
final autoCheckProvider = Provider<void>((ref) {
  // Keyed on `since` rather than a bool: reconnecting produces a new timestamp,
  // so each connection is probed exactly once and a rebuild probes none.
  DateTime? probed;
  ref.listen<AsyncValue<TunnelStatus>>(coreStatusProvider, (previous, next) {
    final status = next.value;
    // Checking is part of the same session. Its return to connected must
    // not start a second request or discard the first answer.
    if (status == null || status is TunnelChecking) {
      return;
    }
    if (status is! TunnelConnected) {
      probed = null;
      return;
    }
    if (probed == status.since) {
      return;
    }
    probed = status.since;
    if (ref.read(settingsProvider).value?.isLatencyProbeEnabled == false) {
      return;
    }
    unawaited(ref.read(tunnelControllerProvider.notifier).check());
  });
});

/// Connects on launch when the user asked for it.
///
/// Deliberately decided **once**, off the first settled read of both settings
/// and the stored selection. Reacting to every later change would turn the
/// switch into "connect the moment this is enabled", which is not what
/// "автоподключение при запуске" says on the settings screen.
final autoConnectProvider = Provider<void>((ref) {
  var decided = false;
  void consider() {
    if (decided) {
      return;
    }
    final settings = ref.read(settingsProvider).value;
    final selected = ref.read(selectedNodeIdProvider);
    if (settings == null || selected.isLoading) {
      return;
    }
    decided = true;
    if (!settings.autoConnect || selected.value == null) {
      return;
    }
    // No id passed: the connect then checks the selection against the
    // servers there are, as the button does, and a selection whose
    // subscription was deleted lands on the first server instead of
    // failing the launch with "the selected node no longer exists".
    unawaited(ref.read(tunnelControllerProvider.notifier).connect());
  }

  ref
    ..listen<AsyncValue<AppSettings>>(settingsProvider, (_, __) => consider())
    ..listen<AsyncValue<String?>>(
      selectedNodeIdProvider,
      (_, __) => consider(),
    );
  consider();
});

/// How long a burst of edits is allowed to settle before one reload.
///
/// Three switches flipped in a row should cost the core one restart, not
/// three. Long enough to cover a hand moving between rows, short enough that
/// the change still feels immediate.
const Duration _reloadSettle = Duration(milliseconds: 400);

/// The settings the configuration builder actually reads, and nothing else.
///
/// A record, so equality is structural and a field the builder starts reading
/// has exactly one place to be added. Everything not listed — theme, language,
/// the hide-unavailable filter, the launch and boot switches — is the app's
/// business and must never restart the core.
///
/// Auto and its probe destination have separate handling below.
/// `TunnelController` applies it itself, and only rebuilds when the running
/// core genuinely lacks the group; listing it here would turn every tap on a
/// server row into a restart, because turning Auto off is part of that tap.
typedef _CoreInputs = ({
  bool allowLan,
  bool ipCheckEnabled,
  LogLevel logLevel,
  int mixedPort,
  TunStack tunStack,
});

_CoreInputs _coreInputsOf(AppSettings settings) => (
      allowLan: settings.allowLan,
      // E-1 only adds or removes an inbound. The host is read per check.
      ipCheckEnabled: settings.isIpCheckEnabled,
      logLevel: settings.logLevel,
      mixedPort: settings.mixedPort,
      tunStack: settings.tunStack,
    );

/// Applies routing, DNS and settings changes to a running tunnel.
///
/// Before this, an edit on the routing screen was visible only after the next
/// reconnect, and nothing said so. Now the change is rebuilt into a whole
/// configuration and handed to the running core through `reload`, which
/// keeps the TUN device (rule R6: a pause, not a window).
///
/// Three things keep it from firing when it should not:
///
/// * only the settings the builder reads are compared ([_CoreInputs]) — a
///   theme or language change must not restart the core;
/// * the tunnel has to be up. Down, the next connect reads the same stores.
///   Starting, the change is remembered and applied once the core reports
///   `connected`, because the start in flight was built from the old values;
/// * edits are coalesced over [_reloadSettle].
///
/// Watched from the root, like the log pump: a routing edit is made on one
/// screen and has to land whichever screen is on top when the timer fires.
final liveReloadProvider = Provider<void>((ref) {
  Timer? settle;
  var pending = false;

  void schedule() {
    pending = false;
    settle?.cancel();
    settle = Timer(_reloadSettle, () {
      unawaited(ref.read(tunnelControllerProvider.notifier).reload());
    });
  }

  void onChange() {
    switch (ref.read(coreStatusProvider).value) {
      case TunnelConnected() || TunnelChecking():
        schedule();
      case TunnelStarting():
        pending = true;
      case TunnelIdle() || TunnelStopping() || TunnelError() || null:
        pending = false;
    }
  }

  Future<void> onProbeChanged(AppSettings settings) async {
    // A selector without an Auto group reads the URL on each call.
    // Rebuilding it would interrupt active transfers and reset the counters.
    // Switching out of Auto leaves the group in memory, so the preference
    // alone cannot tell us whether the running document embeds this URL.
    final status = ref.read(coreStatusProvider).value;
    if (!settings.autoSelect &&
        (status is TunnelConnected || status is TunnelChecking)) {
      try {
        final groups = await ref.read(coreClientProvider).proxies();
        if (groups.any((group) => group.tag == SingBoxTags.proxyGroup) &&
            !groups.any((group) => group.tag == SingBoxTags.autoGroup)) {
          return;
        }
      } on Object {
        // If the snapshot is unavailable, update the document as before.
      }
    }
    if (ref.mounted) {
      onChange();
    }
  }

  ref
    ..onDispose(() => settle?.cancel())
    ..listen<AsyncValue<RoutingPolicy>>(routingPolicyProvider,
        (previous, next) {
      final before = previous?.value;
      final after = next.value;
      // The first value is a load, not a change.
      if (before != null && after != null && before != after) {
        onChange();
      }
    })
    ..listen<AsyncValue<DnsSettings>>(dnsSettingsProvider, (previous, next) {
      final before = previous?.value;
      final after = next.value;
      if (before != null && after != null && before != after) {
        onChange();
      }
    })
    ..listen<AsyncValue<AppSettings>>(settingsProvider, (previous, next) {
      final before = previous?.value;
      final after = next.value;
      if (before == null || after == null) {
        return;
      }
      if (_coreInputsOf(before) != _coreInputsOf(after)) {
        onChange();
      } else if (before.latencyProbeUrl != after.latencyProbeUrl) {
        unawaited(onProbeChanged(after));
      }
    })
    // A rule set downloaded or deleted while the tunnel is up: the rules
    // that point at it were left out of the running document, or point at a
    // file that is gone. Only the tags matter — a refreshed file keeps its
    // path, and the core reloads it from disk by itself.
    ..listen<AsyncValue<List<RuleSet>>>(ruleSetsProvider, (previous, next) {
      final before = previous?.value;
      final after = next.value;
      if (before != null &&
          after != null &&
          !setEquals(
            before.map((set) => set.tag).toSet(),
            after.map((set) => set.tag).toSet(),
          )) {
        onChange();
      }
    })
    ..listen<AsyncValue<TunnelStatus>>(coreStatusProvider, (previous, next) {
      if (pending &&
          next.value is TunnelConnected &&
          previous?.value is TunnelStarting) {
        schedule();
      }
    });
});

/// Actions on the tunnel, plus whatever the last one produced.
final tunnelControllerProvider =
    NotifierProvider<TunnelController, TunnelActionState>(
  TunnelController.new,
);

/// What the last tunnel action left behind.
@immutable
class TunnelActionState {
  /// Creates the state.
  const TunnelActionState({
    this.isBusy = false,
    this.isChecking = false,
    this.failure,
    this.coreFailureDismissed = false,
    this.notice,
    this.lastCheck,
    this.lastConfig,
    this.rejectedConfig,
    this.configRefused = false,
  });

  /// Nothing has been tried yet.
  static const TunnelActionState initial = TunnelActionState();

  /// A start or stop call is in flight.
  final bool isBusy;

  /// A reachability probe is in flight.
  ///
  /// Kept apart from [isBusy]: the tunnel is up and usable while this is set,
  /// so the button must stay a "disconnect", not become a spinner.
  final bool isChecking;

  /// The failure the last action produced, if it produced one.
  final CommyFailure? failure;

  /// Whether this particular native error was dismissed. The native status
  /// remains available to diagnostics, even after its banner is closed.
  final bool coreFailureDismissed;

  /// A one-line success message worth showing once, e.g. the check result.
  final TunnelNotice? notice;

  /// Latest answer for the route's internet stop. Foreground checks also
  /// produce a toast. The watchdog updates the route silently. Cleared on a
  /// new foreground check or a change to an untested server.
  final TunnelNotice? lastCheck;

  /// Redacted copy of the exact document the last start or reload used.
  /// Credentials are removed before the document reaches provider state.
  final CoreConfig? lastConfig;

  /// The configuration the core refused, when that is what [failure] is.
  ///
  /// "Show the config" on a refused connect leads to the config tab, and the
  /// tab read [lastConfig] alone: after a first connect it said nothing had
  /// been built yet and pointed at the connect that had just failed, and
  /// after an earlier session it showed the old document instead of the one
  /// refused. Kept apart from [lastConfig] because a refused reload leaves
  /// the tunnel running on the previous document, which that field goes on
  /// describing. Null when the builder refused before the core saw anything:
  /// there was no document, and the failure's own detail is all there is.
  /// As for [lastConfig], only the redacted copy reaches this state.
  final CoreConfig? rejectedConfig;

  /// Whether [failure] is a connect or a reload whose document was refused,
  /// by the builder or by the core.
  ///
  /// The type of the failure does not say so. [ConfigInvalidFailure] is also
  /// what a switch comes back with when the Clash API does not know the
  /// outbound, and what a check comes back with when the probe URL is not
  /// one; in both the tunnel is up on [lastConfig] and nothing was refused.
  /// The config tab headlined them as a configuration that could not be
  /// built, above the very document that was running.
  final bool configRefused;

  /// A copy with the given fields replaced.
  ///
  /// [rejectedConfig] and [configRefused] travel with the failure they were
  /// refused with: a copy that clears or replaces [failure] takes whatever
  /// is passed alongside — no document and no refusal when nothing is — so
  /// a later failure never inherits an old one.
  TunnelActionState copyWith({
    bool? isBusy,
    bool? isChecking,
    CommyFailure? failure,
    TunnelNotice? notice,
    TunnelNotice? lastCheck,
    CoreConfig? lastConfig,
    CoreConfig? rejectedConfig,
    bool? configRefused,
    bool clearFailure = false,
    bool? coreFailureDismissed,
    bool clearNotice = false,
    bool clearLastCheck = false,
  }) {
    final failureChanges = clearFailure || failure != null;
    return TunnelActionState(
      isBusy: isBusy ?? this.isBusy,
      isChecking: isChecking ?? this.isChecking,
      failure: clearFailure ? null : failure ?? this.failure,
      coreFailureDismissed: coreFailureDismissed ?? this.coreFailureDismissed,
      notice: clearNotice ? null : notice ?? this.notice,
      lastCheck: clearLastCheck ? null : lastCheck ?? this.lastCheck,
      lastConfig: lastConfig ?? this.lastConfig,
      rejectedConfig: failureChanges ? rejectedConfig : this.rejectedConfig,
      configRefused:
          failureChanges ? configRefused ?? false : this.configRefused,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TunnelActionState &&
          other.isBusy == isBusy &&
          other.isChecking == isChecking &&
          other.failure == failure &&
          other.coreFailureDismissed == coreFailureDismissed &&
          other.notice == notice &&
          other.lastCheck == lastCheck &&
          other.lastConfig == lastConfig &&
          other.rejectedConfig == rejectedConfig &&
          other.configRefused == configRefused;

  @override
  int get hashCode => Object.hash(
        isBusy,
        isChecking,
        failure,
        coreFailureDismissed,
        notice,
        lastCheck,
        lastConfig,
        rejectedConfig,
        configRefused,
      );

  @override
  String toString() => 'TunnelActionState(busy: $isBusy, $failure)';
}

/// A transient message with no failure behind it.
enum TunnelNoticeKind {
  /// The reachability probe answered.
  checkPassed,

  /// The reachability probe did not answer.
  checkFailed,

  /// The outbound was switched inside a running core.
  switched,

  /// The choice of server was handed to the core's own latency group.
  switchedToAuto,

  /// The running core took a changed configuration.
  reloaded,

  /// The reachability probe passed, but the IP check (E-1) did not answer.
  ipCheckFailed,

  /// The chosen server stopped answering and failover moved the traffic to
  /// another one (`AppSettings.failover`). [TunnelNotice.name] is the new
  /// server.
  failedOver,
}

/// A transient message and the one number or name it carries.
@immutable
class TunnelNotice {
  /// Creates the notice.
  const TunnelNotice(this.kind, {this.milliseconds, this.name});

  /// Which message to show.
  final TunnelNoticeKind kind;

  /// Round trip of the probe, when the notice is a check result.
  final int? milliseconds;

  /// Node name when the notice is a switch; the exit address when it is a
  /// passed check with the IP check on.
  final String? name;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TunnelNotice &&
          other.kind == kind &&
          other.milliseconds == milliseconds &&
          other.name == name;

  @override
  int get hashCode => Object.hash(kind, milliseconds, name);

  @override
  String toString() => 'TunnelNotice(${kind.name})';
}

/// One tap, including the time spent loading the selection and rule sets.
/// A cancelled read can finish after the next tap has begun its own read.
final class _StartAttempt {
  String? submittedId;
  bool cancelled = false;

  /// A setting changed after the service reported connected but before
  /// start returned and the first selection was stored.
  bool reloadAfterStart = false;

  bool get submitted => submittedId != null;
}

/// Connect, disconnect, switch and check.
class TunnelController extends Notifier<TunnelActionState> {
  _StartAttempt? _start;

  bool get _connecting => _start != null;

  /// A stop is between its tap and the core's answer.
  bool _stopping = false;
  bool _replacingLibrary = false;

  /// An edit landed while a reload was in flight, which read the stores
  /// before it: one more reload is owed once that one is done.
  bool _reloadAgain = false;

  /// Counts checks, and connects and disconnects, so that a check that comes
  /// back after its tunnel is gone is recognised and dropped.
  int _checkEpoch = 0;

  @override
  TunnelActionState build() {
    // Awake for as long as this controller lives. The configuration generator
    // reads these three without waiting, and a provider nobody listens to is
    // paused: its value stays where the last screen that watched it left it.
    // The rule sets were watched only by the settings screens, so a set
    // downloaded or deleted since — by the scheduler, say — was invisible to
    // the next connect. [_loadConfigInputs] covers the first read.
    ref
      ..listen(nodesProvider, (_, __) {})
      ..listen(ruleSetsProvider, (_, __) {})
      ..listen(ruleSetDirectoryProvider, (_, __) {})
      ..listen(localProxyAuthProvider, (_, __) {})
      ..listen<AsyncValue<AppSettings>>(settingsProvider, (previous, next) {
        final before = previous?.value;
        final after = next.value;
        if (before != null &&
            after != null &&
            (before.latencyProbeUrl != after.latencyProbeUrl ||
                before.ipCheckUrl != after.ipCheckUrl)) {
          _invalidateCheck();
        }
      })
      ..listen<AsyncValue<TunnelStatus>>(coreStatusProvider, (previous, next) {
        final before = previous?.value;
        final after = next.value;
        if (state.coreFailureDismissed &&
            (before is! TunnelError ||
                after is! TunnelError ||
                before.failure != after.failure)) {
          state = state.copyWith(coreFailureDismissed: false);
        }
        if (previous?.value is TunnelConnected &&
            next.value != null &&
            next.value is! TunnelConnected &&
            next.value is! TunnelChecking) {
          _invalidateCheck();
        }
      });
    return TunnelActionState.initial;
  }

  // A stale answer may include the old exit IP. Invalidate in-flight
  // requests as well as a result already displayed on the route.
  void _invalidateCheck() {
    _checkEpoch++;
    if (state.isChecking || state.lastCheck != null) {
      state = state.copyWith(
        isChecking: false,
        clearNotice: state.notice == state.lastCheck,
        clearLastCheck: true,
      );
    }
  }

  /// Starts the tunnel on [nodeId], or on the current selection, or — when
  /// nothing was ever picked — on the first server there is.
  ///
  /// That last fallback is what the button owes a first-time user. Someone who
  /// imported one link and pressed the only large control on the screen has
  /// made their choice; answering with nothing, because no row had been
  /// tapped, read on a device as a dead button. The server it lands on becomes
  /// the selection, so the chip under the button names it the moment the
  /// tunnel is up.
  ///
  /// Returns `false` only when there is no server at all, so the caller can
  /// send the user to the import sheet instead of showing an error about a
  /// choice they never made.
  Future<bool> connect({String? nodeId}) async {
    if (_replacingLibrary || state.isBusy) {
      return true;
    }
    final attempt = _StartAttempt();
    _start = attempt;
    _checkEpoch++;
    state = state.copyWith(
      isBusy: true,
      isChecking: false,
      clearFailure: true,
      clearNotice: true,
      clearLastCheck: true,
    );
    try {
      final target = nodeId ?? await _connectTarget();
      if (attempt.cancelled) {
        return true;
      }
      if (target == null) {
        state = state.copyWith(isBusy: false);
        return false;
      }
      final logger = ref.read(appLoggerProvider)
        ..info('connect requested: ${_describe(target)}', tag: _tag);
      await _loadConfigInputs();
      if (attempt.cancelled) {
        return true;
      }
      attempt.submittedId = target;
      CoreConfig? snapshot;
      final result = await ref.read(connectUseCaseProvider)(
        nodeId: target,
        onPrepared: (config) => snapshot = ConfigRedactor.snapshot(config),
      );
      if (attempt.cancelled) {
        // Called off while the core was starting. A stop that reached the
        // service wound the start down; one that arrived before the service
        // existed could not, and the start went ahead — so a start that
        // came back up is stopped once more. Stopping twice is harmless.
        logger.info('connect cancelled', tag: _tag);
        _start = null;
        state = state.copyWith(isBusy: _stopping);
        if (result.isOk && !_stopping) {
          await disconnect();
        }
        return true;
      }
      final failure = result.failureOrNull;
      if (failure != null) {
        // The failure itself, not just its code. The code is what the screen
        // translates; the detail inside it — which resolver, which field,
        // which exception — is the only part that says what to change, and
        // dropping it here is what left the log with nothing to read after a
        // failed connect.
        logger.error('connect failed: $failure', tag: _tag);
        state = state.copyWith(
          isBusy: false,
          failure: failure,
          rejectedConfig: failure is ConfigInvalidFailure ? snapshot : null,
          configRefused: failure is ConfigInvalidFailure,
        );
        return true;
      }
      await ref.read(selectedNodeIdProvider.notifier).select(target);
      if (attempt.cancelled) {
        state = state.copyWith(isBusy: _stopping);
      } else {
        _start = null;
        state = state.copyWith(isBusy: false, lastConfig: snapshot);
        if (attempt.reloadAfterStart) await reload();
      }
      return true;
    } finally {
      if (identical(_start, attempt)) {
        _start = null;
      }
    }
  }

  /// Replaces the library only after the core confirms it is idle. No
  /// shortcut, selection or live reload may start using a partial library.
  /// A null result means the replacement never began.
  Future<T?> replaceWhileStopped<T extends Object>(
    Future<T> Function() replace, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    if (_replacingLibrary) return null;
    _replacingLibrary = true;
    // The settings flow also works before the home screen has subscribed
    // to the initial status event.
    final activeStatus = ref.listen(coreStatusProvider, (_, __) {});
    try {
      // Let an existing start or reload settle before issuing a stop.
      const poll = Duration(milliseconds: 100);
      for (var waited = Duration.zero;
          state.isBusy && waited < timeout;
          waited += poll) {
        await Future<void>.delayed(poll);
      }
      if (state.isBusy) return null;
      final TunnelStatus status;
      try {
        status = await ref.read(coreStatusProvider.future).timeout(timeout);
      } on Object {
        return null;
      }
      if (status is! TunnelIdle) {
        if (status is! TunnelStopping) {
          await disconnect();
          if (state.failure != null) return null;
        }
        // Returning from stop can mean the command was only accepted.
        // A missing event or a failed stream is never an acknowledgement.
        if (!await _confirmedIdle(timeout)) return null;
      }
      if (ref.read(coreStatusProvider).asData?.value is! TunnelIdle) {
        return null;
      }
      _checkEpoch++;
      _reloadAgain = false;
      state = TunnelActionState.initial;
      return await replace();
    } finally {
      activeStatus.close();
      _replacingLibrary = false;
    }
  }

  Future<bool> _confirmedIdle(Duration timeout) async {
    final answer = Completer<bool>();
    final subscription = ref.listen<AsyncValue<TunnelStatus>>(
      coreStatusProvider,
      (_, next) {
        if (answer.isCompleted) return;
        final status = next.asData?.value;
        if (status is TunnelIdle) {
          answer.complete(true);
        } else if (next.hasError || status is TunnelError) {
          answer.complete(false);
        }
      },
      fireImmediately: true,
    );
    try {
      return await answer.future.timeout(timeout, onTimeout: () => false);
    } finally {
      subscription.close();
    }
  }

  /// Stops the tunnel — or calls off a connect that has not finished.
  ///
  /// docs/05-ux-flows.md promises "Отмена" on the spinning button, and a
  /// connect holds the controller busy until the core answers, which on a
  /// slow server is up to half a minute. The stop used to wait for "not
  /// busy" and so did nothing at all; now it goes through, and the connect in
  /// flight sees that it was called off. A reload in flight is still waited
  /// for: stopping in the middle of one is not what the tap asked for.
  Future<void> disconnect() async {
    if (_stopping || (state.isBusy && !_connecting)) {
      return;
    }
    final attempt = _start;
    if (attempt != null) {
      attempt.cancelled = true;
      if (!attempt.submitted) {
        // Nothing reached the core. Release the button immediately, without
        // asking a service that might not even exist to stop.
        _start = null;
        state = state.copyWith(isBusy: false);
        return;
      }
    }
    _stopping = true;
    _checkEpoch++;
    state = state.copyWith(
      isBusy: true,
      isChecking: false,
      clearFailure: true,
      clearNotice: true,
      clearLastCheck: true,
    );
    try {
      final result = await ref.read(disconnectUseCaseProvider)();
      state = state.copyWith(
        isBusy: _connecting,
        failure: result.failureOrNull,
      );
    } finally {
      _stopping = false;
    }
  }

  /// Connect or disconnect, whichever the current status calls for.
  ///
  /// `starting` counts as up: the tap on a spinning button is a cancel, which
  /// is what docs/05-ux-flows.md promises for that state.
  ///
  /// It reads `coreStatusProvider`, not `tunnelStatusProvider`. The latter
  /// folds this notifier's own state back in, so reading it from here is a
  /// cycle — and Riverpod says so at runtime rather than at compile time,
  /// which is exactly the kind of bug that only shows up under a user's
  /// finger.
  Future<bool> toggle() async {
    final shouldStop = _connecting ||
        switch (_reportedStatus) {
          TunnelConnected() || TunnelChecking() || TunnelStarting() => true,
          TunnelIdle() || TunnelStopping() || TunnelError() => false,
        };
    if (shouldStop) {
      await disconnect();
      return true;
    }
    return connect();
  }

  /// What the core last said, with no local state folded in.
  TunnelStatus get _reportedStatus =>
      ref.read(coreStatusProvider).value ?? const TunnelStatus.idle();

  /// Whether the core is running and usable. `starting` is not: nothing can
  /// be switched or reloaded inside a core that has not come up yet.
  bool get _isUp => switch (_reportedStatus) {
        TunnelConnected() || TunnelChecking() => true,
        TunnelIdle() ||
        TunnelStarting() ||
        TunnelStopping() ||
        TunnelError() =>
          false,
      };

  /// Picks [node]. Switches the outbound in place when the tunnel is up.
  ///
  /// A restart would drop every open connection, which is exactly what
  /// docs/05-ux-flows.md forbids: "не отключаемся и не подключаемся заново".
  ///
  /// Tapping a server is also how Auto is turned off, and the order below is
  /// the reason this method is not three lines. Auto is ended **last**, once
  /// the new server is the stored one: turned off first, the mark would leave
  /// Auto, land for a frame on whichever server the list happened to lead
  /// with, and only then reach the one under the finger. A switch that failed
  /// leaves Auto on, because nothing moved.
  ///
  /// No rebuild when the running document holds the server, which is the usual
  /// case: every server known at start is in the selector, so pointing it at
  /// one of them is the whole change, and the Auto group stays in that document
  /// until the next start, unused and unpointed at.
  ///
  /// A server the document does not hold is the other case, and it is not
  /// rare: one imported while the tunnel was up, or one a subscription refresh
  /// brought in an hour into the session. The core answers a `select` of a tag
  /// it has never heard of with an error, and the user — who did nothing but
  /// tap a server they can see in the list — got "could not switch" until they
  /// thought of disconnecting first. So the core is asked, as [selectAuto]
  /// asks it, and the document is rebuilt around the new server when it has to
  /// be. The VPN service stays up while Android replaces the interface.
  Future<void> selectNode(ProxyNode node) async {
    if (_replacingLibrary) return;
    if (!_isUp) {
      if (await _setAutoSelect(enabled: false)) {
        await ref.read(selectedNodeIdProvider.notifier).select(node.id);
      }
      return;
    }
    final tag = SingBoxTags.forNode(node);
    if (!await _runningCoreHolds(tag)) {
      final previous = ref.read(selectedNodeIdProvider).value;
      final wasAuto = ref.read(autoSelectedProvider);
      // Auto ends before the rebuild here, not after it: the document is
      // built from the stored settings, and with Auto still on its selector
      // defaulted to the group — the list marked the tapped server while the
      // traffic went on through Auto's pick.
      if (!await _setAutoSelect(enabled: false)) {
        return;
      }
      await ref.read(selectedNodeIdProvider.notifier).select(node.id);
      if (!await reload()) {
        // Nothing moved: the tunnel still runs through the old server, and a
        // list that marks the new one would be lying about where traffic goes.
        if (previous != null) {
          await ref.read(selectedNodeIdProvider.notifier).select(previous);
        }
        if (wasAuto) {
          await _setAutoSelect(enabled: true);
        }
        return;
      }
      state = state.copyWith(
        notice: TunnelNotice(
          TunnelNoticeKind.switched,
          name: NodeLabel.of(node).text,
        ),
        clearLastCheck: true,
      );
      return;
    }
    final result = await ref.read(switchNodeUseCaseProvider)(
      nodeId: node.id,
      outboundTag: tag,
    );
    final failure = result.failureOrNull;
    if (failure != null) {
      state = state.copyWith(failure: failure);
      return;
    }
    _invalidateCheck();
    await ref.read(selectedNodeIdProvider.notifier).select(node.id);
    if (!await _setAutoSelect(enabled: false)) {
      return;
    }
    state = state.copyWith(
      clearFailure: true,
      notice: TunnelNotice(
        TunnelNoticeKind.switched,
        name: NodeLabel.of(node).text,
      ),
      // The answer was about the server traffic left.
      clearLastCheck: true,
    );
  }

  /// Hands the choice of server to the core's own latency group.
  ///
  /// Auto is part of the document, not a runtime flag: a core started without
  /// it has no such outbound for the selector to point at. So the running core
  /// is asked first and rebuilt only when the group is genuinely missing —
  /// which makes coming back to Auto inside one session a switch rather than a
  /// restart, and every open connection survives it.
  ///
  /// The stored selection is left alone. It is the server the list leads with
  /// and the one the user returns to when they turn Auto off; overwriting it
  /// with whatever the core happens to prefer this minute would quietly lose
  /// the choice they made by hand.
  Future<void> selectAuto() async {
    if (_replacingLibrary) return;
    if (ref.read(settingsProvider).value?.isLatencyProbeEnabled == false) {
      return;
    }
    final wasAuto = ref.read(autoSelectedProvider);
    if (!await _setAutoSelect(enabled: true) || !_isUp) {
      return;
    }
    final nodeId = ref.read(selectedNodeIdProvider).value;
    if (nodeId == null || await _autoGroup() == null) {
      if (!await reload() && !_reloadAgain && !wasAuto) {
        await _setAutoSelect(enabled: false);
      }
      return;
    }
    final result = await ref.read(switchNodeUseCaseProvider)(
      nodeId: nodeId,
      outboundTag: SingBoxTags.autoGroup,
    );
    final failure = result.failureOrNull;
    if (failure != null) {
      if (!wasAuto) {
        await _setAutoSelect(enabled: false);
      }
      state = state.copyWith(failure: failure, clearNotice: true);
      return;
    }
    _invalidateCheck();
    state = state.copyWith(
      clearFailure: true,
      notice: const TunnelNotice(TunnelNoticeKind.switchedToAuto),
      clearLastCheck: true,
    );
  }

  /// Applies the current routing, DNS and settings to the running core.
  ///
  /// The service applies a complete configuration while the tunnel is up.
  /// When disconnected, the next connect builds from the same stores.
  ///
  /// An edit that lands while a reload is in flight is not dropped: the one
  /// running read the stores before it, so another pass follows. On Android
  /// the status stays `connected` through a reload, and nothing else would
  /// ever apply that edit.
  ///
  /// Returns whether a reload ran and the core took it.
  Future<bool> reload() async {
    if (_replacingLibrary || !_isUp || _stopping) return false;
    final attempt = _start;
    if (attempt != null) {
      if (!attempt.cancelled) attempt.reloadAfterStart = true;
      return false;
    }
    if (state.isBusy) {
      _reloadAgain = true;
      return false;
    }
    final nodeId = ref.read(selectedNodeIdProvider).value;
    if (nodeId == null) return false;
    _reloadAgain = false;
    state = state.copyWith(
      isBusy: true,
      clearFailure: true,
      clearNotice: true,
    );
    final logger = ref.read(appLoggerProvider)
      ..info('reload requested', tag: _tag);

    await _loadConfigInputs();
    CoreConfig? snapshot;
    final result = await ref.read(reloadUseCaseProvider)(
      nodeId: nodeId,
      onPrepared: (config) => snapshot = ConfigRedactor.snapshot(config),
    );
    final failure = result.failureOrNull;
    if (failure != null) {
      logger.error('reload failed: $failure', tag: _tag);
      // A newer edit may have already corrected the refused document or
      // revoked access. Never retry a refusal without a new edit.
      if (_reloadAgain && _isUp && !_stopping) {
        _reloadAgain = false;
        state = state.copyWith(isBusy: false);
        return reload();
      }
      _reloadAgain = false;
      state = state.copyWith(
        isBusy: false,
        failure: failure,
        rejectedConfig: failure is ConfigInvalidFailure ? snapshot : null,
        configRefused: failure is ConfigInvalidFailure,
      );
      return false;
    }
    _invalidateCheck();
    state = state.copyWith(
      isBusy: false,
      lastConfig: snapshot,
      notice: const TunnelNotice(TunnelNoticeKind.reloaded),
    );
    if (_reloadAgain) {
      _reloadAgain = false;
      return reload();
    }
    return true;
  }

  /// Runs the reachability probe behind the "Проверить" button.
  ///
  /// A live tunnel is not working internet: the server may have died, the
  /// quota may be spent, the provider may be filtering. Showing "connected"
  /// and staying silent is how the app gets blamed for the server.
  ///
  /// [includeIp] adds the external IP check — exception E-1 of
  /// docs/09-security-privacy.md, allowed **by button press only**. The
  /// automatic probe after a connect leaves it `false`, and nothing else may
  /// pass `true`. With the feature off the flag changes nothing: the use
  /// case reads the setting and answers nothing.
  ///
  /// What gets measured is the outbound traffic actually leaves through, which
  /// on Auto is the core's pick and not the server the user last tapped. A
  /// check that answers for a different server than the one carrying the
  /// traffic is worse than no check at all.
  ///
  /// A result that comes back after the tunnel it measured is gone — a
  /// disconnect or a new connect in between — is dropped: "the check failed"
  /// after the user has already disconnected is a report about nothing.
  Future<void> check({bool includeIp = false}) async {
    final preparation = ++_checkEpoch;
    final tag = await _liveOutboundTag();
    if (!ref.mounted || preparation != _checkEpoch) {
      return;
    }
    if (tag == null) {
      _invalidateCheck();
      return;
    }
    // Invalidate a background check started while resolving the live tag.
    final epoch = ++_checkEpoch;
    state = state.copyWith(
      isChecking: true,
      clearNotice: true,
      clearFailure: true,
      clearLastCheck: true,
    );
    final result = await ref.read(checkReachabilityUseCaseProvider)(
      outboundTag: tag,
    );
    if (!ref.mounted || epoch != _checkEpoch) {
      return;
    }
    final logger = ref.read(appLoggerProvider);
    final failure = result.failureOrNull;
    if (failure != null) {
      logger.error(
        'reachability check failed through $tag: $failure',
        tag: _tag,
      );
      state = state.copyWith(isChecking: false, failure: failure);
      return;
    }
    final latency = result.valueOrNull;
    if (latency == null) {
      // The tunnel is up and nothing came back through it. This is the exact
      // shape of "connected but the internet does not work", and the log is
      // where the next question gets answered — so it says so here rather than
      // only as a toast the user has already dismissed.
      logger.warn(
        'reachability check found no way out through $tag; the tunnel is up '
        'but the probe did not come back',
        tag: _tag,
      );
      const notice = TunnelNotice(TunnelNoticeKind.checkFailed);
      state = state.copyWith(
        isChecking: false,
        notice: notice,
        lastCheck: notice,
      );
      return;
    }
    final milliseconds = latency.inMilliseconds;
    logger.info(
      'reachability check passed through $tag in ${milliseconds}ms',
      tag: _tag,
    );
    if (!includeIp) {
      final notice = TunnelNotice(
        TunnelNoticeKind.checkPassed,
        milliseconds: milliseconds,
      );
      state = state.copyWith(
        isChecking: false,
        notice: notice,
        lastCheck: notice,
      );
      return;
    }
    // Still `isChecking`: the spinner covers both steps, and the address
    // is the second one.
    final ipResult = await ref.read(checkIpUseCaseProvider)();
    if (!ref.mounted || epoch != _checkEpoch) {
      return;
    }
    final ipFailure = ipResult.failureOrNull;
    if (ipFailure != null) {
      logger.warn('ip check failed: $ipFailure', tag: _tag);
      final notice = TunnelNotice(
        TunnelNoticeKind.ipCheckFailed,
        milliseconds: milliseconds,
      );
      state = state.copyWith(
        isChecking: false,
        notice: notice,
        lastCheck: notice,
      );
      return;
    }
    final notice = TunnelNotice(
      TunnelNoticeKind.checkPassed,
      milliseconds: milliseconds,
      name: ipResult.valueOrNull?.label,
    );
    state = state.copyWith(
      isChecking: false,
      notice: notice,
      lastCheck: notice,
    );
  }

  /// Drops the last failure, e.g. when the user dismisses the banner.
  void clearFailure() {
    state = state.copyWith(
      clearFailure: true,
      coreFailureDismissed: ref.read(coreStatusProvider).value is TunnelError,
    );
  }

  /// Drops the last notice once it has been shown.
  void clearNotice() => state = state.copyWith(clearNotice: true);

  /// Background measurements are valid only while this revision stays the
  /// same. A foreground check, a new target or a transition takes precedence.
  int? get watchdogRevision =>
      _stopping || _connecting || state.isChecking || state.isBusy || !_isUp
          ? null
          : _checkEpoch;

  /// Reuses a watchdog measurement on the route without sending a notice.
  void reportWatchdogCheck(Duration? latency) {
    state = state.copyWith(
      lastCheck: latency == null
          ? const TunnelNotice(TunnelNoticeKind.checkFailed)
          : TunnelNotice(
              TunnelNoticeKind.checkPassed,
              milliseconds: latency.inMilliseconds,
            ),
    );
  }

  /// Says that failover moved the traffic to [to] — after [selectNode] did
  /// the moving and said "switched", which reads as if the user had tapped.
  void reportFailover(ProxyNode to, Duration latency) {
    state = state.copyWith(
      notice: TunnelNotice(
        TunnelNoticeKind.failedOver,
        name: NodeLabel.of(to).text,
      ),
      lastCheck: state.isChecking || state.lastCheck != null
          ? null
          : TunnelNotice(
              TunnelNoticeKind.checkPassed,
              milliseconds: latency.inMilliseconds,
            ),
    );
  }

  /// Serialize Auto with every other change to the same settings document.
  /// Its errors belong to server selection, never to the preferences screen.
  Future<bool> _setAutoSelect({required bool enabled}) async {
    final result = await SettingsEditor.of(ref).update(
      (current) => current.autoSelect == enabled
          ? current
          : current.copyWith(autoSelect: enabled),
    );
    if (result.failureOrNull case final CommyFailure failure) {
      state = state.copyWith(failure: failure, clearNotice: true);
      return false;
    }
    return true;
  }

  /// Whether the selector of the running core has [tag] among its members.
  ///
  /// A core that will not answer counts as one that has it: the switch is then
  /// tried the ordinary way, and its own failure is the one that gets shown.
  /// Rebuilding on a guess would restart a core that may be perfectly fine.
  Future<bool> _runningCoreHolds(String tag) async {
    try {
      for (final group in await ref.read(coreClientProvider).proxies()) {
        if (group.tag == SingBoxTags.proxyGroup) {
          return group.all.contains(tag);
        }
      }
    } on Object catch (error) {
      ref.read(appLoggerProvider).debug('proxies failed: $error', tag: _tag);
    }
    return true;
  }

  /// The Auto group as the running core reports it, or `null` when it has none.
  ///
  /// A core that will not answer counts as one without the group: the caller
  /// then rebuilds, which is the answer that works either way.
  Future<ProxyGroup?> _autoGroup() async {
    try {
      for (final group in await ref.read(coreClientProvider).proxies()) {
        if (group.tag == SingBoxTags.autoGroup) {
          return group;
        }
      }
    } on Object catch (error) {
      ref.read(appLoggerProvider).debug('proxies failed: $error', tag: _tag);
    }
    return null;
  }

  /// The outbound traffic is leaving through right now, or `null`.
  ///
  /// On Auto the core is asked rather than guessed at: its answer is a member
  /// tag, and it is used as it comes instead of being resolved to a node and
  /// back, so a server deleted from the list a moment ago still measures the
  /// outbound that is carrying the traffic.
  Future<String?> _liveOutboundTag() async {
    final attempt = _start;
    if (_stopping || (attempt?.cancelled ?? false)) {
      return null;
    }
    if (ref.read(autoSelectedProvider)) {
      final picked = (await _autoGroup())?.now;
      if (picked != null) {
        return picked;
      }
    }
    // Android can report connected before the start call returns. The
    // selection is only persisted on success, so it may still be empty or
    // point to the previous server when the automatic check runs.
    final submitted = attempt?.submittedId;
    final node = submitted == null
        ? ref.read(selectedNodeProvider)
        : _nodeById(submitted);
    return node == null ? null : SingBoxTags.forNode(node);
  }

  /// The server a start begins from when nothing was ever picked.
  ///
  /// On Auto the document needs a node to lead with even though the selector
  /// defaults to the group, and a user who has only ever tapped Auto has picked
  /// none. With Auto off it is the same answer for a plainer reason: there are
  /// servers, the user asked to connect, and the first one in the list is the
  /// one they are looking at. The core reorders by latency on Auto the moment
  /// it has measured them; off Auto the user can switch without reconnecting.
  /// The server a connect with no explicit choice lands on: the selection,
  /// or the first server there is.
  ///
  /// Awaited rather than read. A connect that arrives with the process — the
  /// notification that says the tunnel is down, the Quick Settings tile on a
  /// cold app — gets here before the database has answered, and a
  /// synchronous read then finds neither a selection nor a single server and
  /// returns as if there were nothing to connect to. On a device that was the
  /// tap on "open the app to bring the tunnel up" opening the app and leaving
  /// the tunnel down, with nothing in the log but the intent itself.
  ///
  /// Both are listened to for the length of the wait: a provider nobody
  /// listens to is paused, and a paused stream never delivers the first value
  /// its `future` is waiting for.
  Future<String?> _connectTarget() async {
    final selection = ref.listen(selectedNodeIdProvider, (_, __) {});
    final servers = ref.listen(nodesProvider, (_, __) {});
    try {
      final all = await ref.read(nodesProvider.future);
      try {
        final selected = await ref.read(selectedNodeIdProvider.future);
        // Only a selection that is still a server. Its subscription may have
        // been deleted, or a refresh may have given the server a new id; a
        // connect to it failed with "the selected node no longer exists"
        // while the chip under the button named nothing at all.
        return _manualTarget(all, selected)?.id;
      } on Object {
        // A selection that cannot be read is no selection: fall through to
        // the first server, as a user who never picked one gets.
      }
      return _manualTarget(all, null)?.id;
    } on Object {
      return null;
    } finally {
      selection.close();
      servers.close();
    }
  }

  /// Waits for what the configuration generator reads without waiting.
  ///
  /// The generator is a synchronous port: it takes the server list, the rule
  /// sets on disk, their directory and the loopback proxy's password from
  /// providers with `ref.read`. Until their first value has arrived that
  /// read is "loading", and the build went ahead without them — so on a cold
  /// start the first connect, autoconnect included, dropped every `geosite:`
  /// and `geoip:` rule and the ad list. Once loaded the wait is free: [build]
  /// keeps them listened to.
  Future<void> _loadConfigInputs() async {
    // Listened to here as well, for the same reason [_connectTarget] does:
    // autoconnect can call before any screen listens to this controller, and
    // an unlistened controller's own subscriptions are paused with it.
    final handles = <ProviderSubscription<Object?>>[
      ref.listen(nodesProvider, (_, __) {}),
      ref.listen(ruleSetsProvider, (_, __) {}),
      ref.listen(ruleSetDirectoryProvider, (_, __) {}),
      ref.listen(localProxyAuthProvider, (_, __) {}),
    ];
    try {
      await Future.wait<Object?>(<Future<Object?>>[
        ref.read(nodesProvider.future),
        ref.read(ruleSetsProvider.future),
        ref.read(ruleSetDirectoryProvider.future),
        ref.read(localProxyAuthProvider.future),
      ]).timeout(_configInputsTimeout);
    } on Object catch (error) {
      // What did not load reads as empty, as it always has; the generator
      // reports the rules that had nothing to point at.
      ref
          .read(appLoggerProvider)
          .warn('configuration inputs not ready: $error', tag: _tag);
    } finally {
      for (final handle in handles) {
        handle.close();
      }
    }
  }

  /// How long a connect waits for [_loadConfigInputs] before building anyway.
  static const Duration _configInputsTimeout = Duration(seconds: 5);

  /// One line naming the server a connect is about to use.
  ///
  /// Name, protocol and address — the three things that identify which of the
  /// user's servers this was, and no more than that. The credentials stay out
  /// by construction rather than by redaction: nothing here reads them.
  String _describe(String nodeId) {
    final node = _nodeById(nodeId);
    if (node == null) {
      return nodeId;
    }
    return '${NodeLabel.of(node).text} · ${node.protocol.wireName} · '
        '${node.host}:${node.port}';
  }

  ProxyNode? _nodeById(String id) {
    final all = ref.read(nodesProvider).value ?? const <ProxyNode>[];
    for (final node in all) {
      if (node.id == id) {
        return node;
      }
    }
    return null;
  }
}
