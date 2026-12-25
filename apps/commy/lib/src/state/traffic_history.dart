import 'dart:async';
import 'dart:collection';

import 'package:commy/src/di/infrastructure_providers.dart';
import 'package:commy/src/di/repository_providers.dart';
import 'package:commy/src/state/tunnel_controller.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The last sixty seconds of throughput, kept in memory.
///
/// A ring rather than a growing list: the chart draws a fixed window, so
/// anything older is not "history", it is a leak that grows for as long as the
/// tunnel is up.
final trafficHistoryProvider =
    NotifierProvider<TrafficHistory, TrafficWindow>(TrafficHistory.new);

/// A snapshot of the window.
@immutable
class TrafficWindow {
  /// Creates the snapshot.
  const TrafficWindow(this.samples);

  /// Nothing recorded yet.
  static const TrafficWindow empty = TrafficWindow(<TrafficSample>[]);

  /// Oldest first.
  final List<TrafficSample> samples;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TrafficWindow && listEquals(other.samples, samples);

  @override
  int get hashCode => Object.hashAll(samples);

  @override
  String toString() => 'TrafficWindow(${samples.length} samples)';
}

/// Collects traffic samples into a bounded window.
class TrafficHistory extends Notifier<TrafficWindow> {
  /// How many samples the window holds.
  ///
  /// The core sends one a second and the chart shows
  /// `CommyThresholds.chartWindow`, so this is that window plus a couple of
  /// samples of slack for a late tick.
  static const int capacity = 64;

  final ListQueue<TrafficSample> _samples = ListQueue<TrafficSample>();

  @override
  TrafficWindow build() {
    _samples.clear();
    ref
      ..listen<AsyncValue<TunnelStatus>>(coreStatusProvider, (_, next) {
        if (_ended(next.value)) {
          _samples.clear();
          state = TrafficWindow.empty;
        }
      })
      ..listen<AsyncValue<TrafficSample>>(trafficProvider, (_, next) {
        final sample = next.value;
        if (sample != null && !_ended(ref.read(coreStatusProvider).value)) {
          state = _add(sample);
        }
      });
    // A user can open the statistics tab mid-session. Seed the window
    // directly so build() cannot replace a synchronous first sample.
    final initial = ref.read(trafficProvider).value;
    if (initial == null || _ended(ref.read(coreStatusProvider).value)) {
      return TrafficWindow.empty;
    }
    return _add(initial);
  }

  static bool _ended(TunnelStatus? status) =>
      status is TunnelIdle || status is TunnelError;

  TrafficWindow _add(TrafficSample sample) {
    if (_samples.isNotEmpty && sample.at.isBefore(_samples.last.at)) {
      _samples.clear();
    }
    _samples.addLast(sample);
    final start = sample.at.subtract(window);
    while (_samples.length > capacity || _samples.first.at.isBefore(start)) {
      _samples.removeFirst();
    }
    return TrafficWindow(List<TrafficSample>.unmodifiable(_samples));
  }

  /// The window the chart draws, for tests and for the widget alike.
  static Duration get window => CommyThresholds.chartWindow;
}

const String _tag = 'traffic';

/// Writes what the tunnel carries into the daily totals.
///
/// Watched from the root like the log pump: recording must not depend on the
/// statistics screen ever having been opened. The store keeps a baseline
/// between samples, and the baseline is dropped when the tunnel goes down so
/// the first sample of the next session is not read as a change from the
/// last one of the previous.
///
/// The store writes in batches rather than once a tick, so the pump also
/// tells it when a batch must not wait: when the tunnel goes down, and when
/// the app leaves the foreground — after either the process may end before
/// another tick comes.
final trafficHistoryPumpProvider = Provider<void>((ref) {
  final repository = ref.watch(trafficHistoryRepositoryProvider);
  final logger = ref.watch(appLoggerProvider);
  // Once, not once a second: a database that refused one write will refuse
  // the next, and the log has better things to hold.
  var warned = false;

  void report(Result<void, CommyFailure> result) {
    final failure = result.failureOrNull;
    if (failure != null && !warned) {
      warned = true;
      logger.warn('traffic history write failed: ${failure.code}', tag: _tag);
    }
  }

  void flush() => unawaited(repository.flush().then(report));

  final lifecycle = AppLifecycleListener(onHide: flush);
  ref
    ..onDispose(lifecycle.dispose)
    ..listen<AsyncValue<TrafficSample>>(trafficProvider, (previous, next) {
      final sample = next.value;
      if (sample == null) {
        return;
      }
      unawaited(repository.recordSample(sample).then(report));
    })
    ..listen<AsyncValue<TunnelStatus>>(coreStatusProvider, (previous, next) {
      switch (next.value) {
        case TunnelIdle() || TunnelError():
          repository.resetSession();
          flush();
        case TunnelStarting() ||
              TunnelConnected() ||
              TunnelChecking() ||
              TunnelStopping() ||
              null:
          break;
      }
    });
});

/// How many days the statistics screen lists.
const int trafficDaysShown = TrafficWeek.length;

/// The shared local calendar boundary for both the query and its chart.
final Provider<DateTime> trafficTodayProvider =
    Provider.autoDispose<DateTime>((ref) {
  return ref.watch(
    clockProvider.select((clock) => _dayOf(clock.value ?? DateTime.now())),
  );
});

/// The last [trafficDaysShown] days of totals, oldest first.
///
/// Keyed on the *day* of the clock, not on its every tick: the database watch
/// is re-opened at midnight, not once a second. Auto-disposed, so a visit to
/// the screen tomorrow asks for tomorrow's week.
final StreamProvider<List<TrafficDay>> trafficDaysProvider =
    StreamProvider.autoDispose((ref) {
  final today = ref.watch(trafficTodayProvider);
  return ref.watch(trafficHistoryRepositoryProvider).watchRange(
        // Arithmetic on the day number, not a Duration: across a daylight
        // saving change six times 24 hours is not six days.
        from:
            DateTime(today.year, today.month, today.day - trafficDaysShown + 1),
        to: today,
      );
});

DateTime _dayOf(DateTime moment) {
  final local = moment.toLocal();
  return DateTime(local.year, local.month, local.day);
}
