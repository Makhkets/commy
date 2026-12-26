import 'dart:async';

import 'package:commy/src/di/infrastructure_providers.dart';
import 'package:commy/src/state/library_providers.dart';
import 'package:commy/src/state/service_endpoint.dart';
import 'package:commy/src/state/tunnel_controller.dart';
import 'package:commy_config/commy_config.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// How often the chosen server is asked whether it still works.
///
/// Its own provider so tests can make it short. Thirty seconds: a dead
/// server is noticed within a minute (two misses in a row), and one tiny
/// request through the tunnel every half minute is lost in the traffic of a
/// phone that is using it.
final failoverIntervalProvider = Provider<Duration>(
  (ref) => const Duration(seconds: 30),
);

/// Moves the traffic off a server that stopped answering
/// (`AppSettings.failover`; docs/19-commy-cloud.md, §3.1).
///
/// Watched from the root, like the reachability check. Runs only while all of
/// these hold: the switch is on, the tunnel is up, and the user chose a
/// server by hand — the Auto group already keeps traffic on a live one, and
/// a watchdog second-guessing it would only fight it.
///
/// Every [failoverIntervalProvider] the core measures the chosen server
/// through its own outbound — no request leaves around the tunnel, and none
/// to a host the user did not configure: the probe address is the one "Ping"
/// already uses. Two misses in a row and the candidates are measured the same
/// way: up to [FailoverWatchdog.maxCandidates] servers, the chosen server's
/// own subscription first, the quickest by the last ping first. The fastest
/// that answers is selected inside the running core — open connections to
/// other hosts are not dropped — and the user is told. When no candidate
/// answers, the next pair of misses tries the next batch, keeping the
/// per-round limit even for large subscriptions.
final failoverWatchdogProvider = Provider<FailoverWatchdog>((ref) {
  final watchdog = FailoverWatchdog(ref);
  ref
    ..onDispose(watchdog.stop)
    ..listen<AsyncValue<TunnelStatus>>(
      coreStatusProvider,
      (_, __) => watchdog.reconsider(),
    )
    ..listen<String?>(
      selectedNodeProvider.select((node) => node?.id),
      (_, __) => watchdog.reconsider(),
    )
    ..listen<AsyncValue<AppSettings>>(
      settingsProvider,
      (_, __) => watchdog.reconsider(),
    );
  watchdog.reconsider();
  return watchdog;
});

/// The timer and the count of misses behind [failoverWatchdogProvider].
class FailoverWatchdog {
  /// Creates the watchdog for [_ref].
  FailoverWatchdog(this._ref);

  final Ref _ref;
  Timer? _timer;
  _FailoverSession? _session;

  /// Misses in a row before the server is called dead.
  static const int threshold = 2;

  /// Maximum number of alternative servers tested in one round.
  static const int maxCandidates = 6;

  /// Whether it is running.
  bool get isWatching => _timer != null;

  _WatchTarget? _target() {
    if (!_ref.mounted) return null;
    final settings = _ref.read(settingsProvider).value;
    if (settings == null || !settings.failover || settings.autoSelect) {
      return null;
    }
    final since = switch (_ref.read(coreStatusProvider).value) {
      TunnelConnected(:final since) || TunnelChecking(:final since) => since,
      _ => null,
    };
    final nodeId = _ref.read(selectedNodeProvider)?.id;
    final probe = ServiceEndpoint.latency.parse(settings.latencyProbeUrl);
    if (since == null || nodeId == null || probe == null) return null;
    return (since: since, nodeId: nodeId, probe: probe);
  }

  /// Tracks one server, one check destination and one connected session.
  void reconsider() {
    final target = _target();
    if (_session?.target == target) return;
    stop();
    if (target == null) return;
    _session = _FailoverSession(target);
    _timer = Timer.periodic(
      _ref.read(failoverIntervalProvider),
      (_) => unawaited(check()),
    );
  }

  /// Invalidates pending probes even if the same server is chosen again.
  void stop() {
    _timer?.cancel();
    _timer = null;
    _session = null;
  }

  /// One look at the chosen server, and a switch when it has failed
  /// [threshold] times in a row. Public for tests.
  Future<void> check() async {
    if (_session == null || !_ref.mounted) return;
    // A selected node is derived lazily. Resolve the latest value before
    // capturing the session, even on a tick just after a manual selection.
    reconsider();
    final session = _session;
    if (session == null || session.checking) return;
    session.checking = true;
    try {
      await _check(session);
    } finally {
      session.checking = false;
    }
  }

  bool _isCurrent(_FailoverSession session) =>
      _target() == session.target && identical(_session, session);

  Future<void> _check(_FailoverSession session) async {
    final current = _ref.read(selectedNodeProvider);
    if (current == null) return;
    final tunnel = _ref.read(tunnelControllerProvider.notifier);
    final revision = tunnel.watchdogRevision;
    if (revision == null) return;
    if (revision != session.revision) {
      session
        ..resetMisses()
        ..revision = revision;
    }
    final probe = session.target.probe;
    final delay = await _measure(current, probe);
    // Never overwrite a newer check or probe a target since replaced.
    if (!_isCurrent(session) || tunnel.watchdogRevision != revision) return;
    tunnel.reportWatchdogCheck(delay);
    if (delay != null) {
      session.resetMisses();
      return;
    }
    if (++session.misses < threshold) return;
    session.misses = 0;
    final candidates = _candidates(current, session.tried);
    if (candidates.isEmpty) return;
    final logger = _ref.read(appLoggerProvider)
      ..warn(
        'the chosen server missed $threshold checks; looking for another',
        tag: 'failover',
      );
    final measured = await Future.wait(<Future<(String, Duration?)>>[
      for (final node in candidates)
        _measure(node, probe).then((latency) => (node.id, latency)),
    ]);
    if (!_isCurrent(session) || tunnel.watchdogRevision != revision) return;
    // A subscription refresh can remove candidates while their requests run.
    final available = <String, ProxyNode>{
      for (final node in _ref.read(nodesProvider).value ?? const <ProxyNode>[])
        node.id: node,
    };
    ProxyNode? best;
    Duration? bestLatency;
    for (final (id, latency) in measured) {
      final node = available[id];
      if (node != null &&
          latency != null &&
          (bestLatency == null || latency < bestLatency)) {
        best = node;
        bestLatency = latency;
      }
    }
    if (best == null || bestLatency == null) {
      session.tried.addAll(candidates.map((node) => node.id));
      logger.info(
        'no candidate in this batch answered; staying',
        tag: 'failover',
      );
      return;
    }
    await tunnel.selectNode(best);
    final after = _target();
    if (after != null &&
        after.nodeId == best.id &&
        after.since == session.target.since &&
        after.probe == probe) {
      tunnel.reportFailover(best, bestLatency);
      logger.info('switched to another server', tag: 'failover');
    }
  }

  List<ProxyNode> _candidates(ProxyNode current, Set<String> tried) {
    final all = _ref.read(nodesProvider).value ?? const <ProxyNode>[];
    final others = <ProxyNode>[
      for (final node in all)
        if (node.id != current.id) node,
    ]..sort((a, b) {
        final sameA = a.subscriptionId == current.subscriptionId ? 0 : 1;
        final sameB = b.subscriptionId == current.subscriptionId ? 0 : 1;
        if (sameA != sameB) {
          return sameA - sameB;
        }
        final la = a.latency;
        final lb = b.latency;
        if (la == null || lb == null) {
          return la == null ? (lb == null ? 0 : 1) : -1;
        }
        return la.compareTo(lb);
      });
    final remaining = others.where((node) => !tried.contains(node.id));
    if (remaining.isNotEmpty) return remaining.take(maxCandidates).toList();
    tried.clear();
    return others.take(maxCandidates).toList();
  }

  Future<Duration?> _measure(ProxyNode node, Uri probe) async {
    try {
      return await _ref
          .read(coreClientProvider)
          .urlTest(SingBoxTags.forNode(node), probe);
    } on Object {
      return null;
    }
  }
}

typedef _WatchTarget = ({DateTime since, String nodeId, Uri probe});

/// All mutable state belongs to this watch. An old request completing after a
/// reconnect cannot release the new watch's guard or increment its counters.
final class _FailoverSession {
  _FailoverSession(this.target);

  final _WatchTarget target;
  final tried = <String>{};
  int? revision;
  int misses = 0;
  bool checking = false;

  void resetMisses() {
    misses = 0;
    tried.clear();
  }
}
