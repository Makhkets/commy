import 'dart:async';

import 'package:commy/src/state/access_check.dart';
import 'package:commy/src/state/failover_watchdog.dart';
import 'package:commy/src/state/library_providers.dart';
import 'package:commy/src/state/settings_controller.dart';
import 'package:commy/src/state/tunnel_controller.dart';
import 'package:commy_config/commy_config.dart';
import 'package:commy_core/commy_core.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/commy_test_app.dart';

/// Failover: the chosen server stops answering, and the traffic moves to the
/// fastest live one — inside the running core, without a restart.
void main() {
  final chosen = testNode(id: 'node-a', subscriptionId: 'sub-1');
  final sibling = testNode(
    id: 'node-b',
    name: 'Frankfurt 01',
    subscriptionId: 'sub-1',
    latency: const Duration(milliseconds: 90),
  );
  final stranger = testNode(
    id: 'node-c',
    name: 'Warsaw 10',
    subscriptionId: 'sub-2',
    latency: const Duration(milliseconds: 20),
  );

  late CommyTestHarness harness;
  late ProviderContainer container;
  late _ControlledCore core;

  Future<FailoverWatchdog> connect({
    bool failover = true,
    bool autoSelect = false,
    List<ProxyNode>? others,
    String probe = AppSettings.defaultLatencyProbeUrl,
  }) async {
    final nodes = <ProxyNode>[
      chosen,
      ...(others ?? [sibling, stranger]),
    ];
    core = _ControlledCore(
      groups: <ProxyGroup>[
        ProxyGroup(
          tag: SingBoxTags.proxyGroup,
          type: 'selector',
          now: SingBoxTags.forNode(chosen),
          all: <String>[
            for (final node in nodes) SingBoxTags.forNode(node),
          ],
        ),
      ],
    );
    harness = CommyTestHarness(nodes: nodes, customCore: core);
    await harness.settingsRepository.write(
      AppSettings(
        failover: failover,
        autoSelect: autoSelect,
        latencyProbeUrl: probe,
      ),
    );
    container = ProviderContainer(
      overrides: <Override>[
        ...harness.overrides(),
        // Never fires by itself: the tests call check() one at a time.
        failoverIntervalProvider.overrideWithValue(const Duration(hours: 1)),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await harness.dispose();
    });
    for (final provider in <ProviderListenable<Object?>>[
      nodesProvider,
      coreStatusProvider,
      selectedNodeIdProvider,
      settingsProvider,
    ]) {
      container.listen(provider, (_, __) {});
    }
    final watchdog = container.read(failoverWatchdogProvider);
    await container
        .read(tunnelControllerProvider.notifier)
        .connect(nodeId: chosen.id);
    await harness.core.status
        .firstWhere((status) => status is TunnelConnected)
        .timeout(const Duration(seconds: 5));
    await Future<void>.delayed(Duration.zero);
    return watchdog;
  }

  test('a dead server is left after two misses, for the fastest live one',
      () async {
    final watchdog = await connect();
    expect(watchdog.isWatching, isTrue);
    const quick = Duration(milliseconds: 30);
    const slower = Duration(milliseconds: 80);
    harness.core
      ..setLatency(SingBoxTags.forNode(chosen), null)
      ..setLatency(SingBoxTags.forNode(sibling), slower)
      ..setLatency(SingBoxTags.forNode(stranger), quick);
    var restarted = false;
    harness.core.status.listen((status) {
      if (status is TunnelIdle || status is TunnelStopping) {
        restarted = true;
      }
    });

    await watchdog.check();
    // One miss is a hiccup.
    expect(harness.settingsRepository.selectedNodeId, chosen.id);
    await watchdog.check();

    expect(harness.settingsRepository.selectedNodeId, stranger.id);
    expect(restarted, isFalse);
    final notice = container.read(tunnelControllerProvider).notice;
    expect(notice?.kind, TunnelNoticeKind.failedOver);
    expect(
      container.read(accessCheckProvider),
      const AccessCheck(passed: true, milliseconds: 30),
    );
  });

  test('scheduled answers refresh access without a toast or an extra request',
      () async {
    final watchdog = await connect(others: []);
    container.listen(accessCheckProvider, (_, __) {});
    final current = SingBoxTags.forNode(chosen);
    container.read(tunnelControllerProvider.notifier).clearNotice();
    core.seen.clear();
    core.setLatency(current, const Duration(milliseconds: 74));
    await watchdog.check();
    expect(
      container.read(accessCheckProvider),
      const AccessCheck(passed: true, milliseconds: 74),
    );
    core.setLatency(current, null);
    await watchdog.check();
    expect(
      container.read(accessCheckProvider),
      const AccessCheck(passed: false),
    );
    await watchdog.check();
    core.setLatency(current, const Duration(milliseconds: 21));
    await watchdog.check();
    expect(
      container.read(accessCheckProvider),
      const AccessCheck(passed: true, milliseconds: 21),
    );
    expect(core.seen, List.filled(4, current));
    expect(container.read(tunnelControllerProvider).notice, isNull);
  });

  test('a check in progress already has the route and skips the next tick',
      () async {
    final watchdog = await connect();
    final selected = SingBoxTags.forNode(chosen);
    core.seen.clear();
    final held = core.hold(selected);
    final manual = container.read(tunnelControllerProvider.notifier).check();
    await pumpEventQueue();
    expect(container.read(tunnelControllerProvider).isChecking, isTrue);
    await watchdog.check();
    held.complete(const Duration(milliseconds: 57));
    await manual;
    expect(core.seen, [selected]);
    expect(
      container.read(accessCheckProvider),
      const AccessCheck(passed: true, milliseconds: 57),
    );
  });

  test('a fresh manual answer supersedes an older timeout and its misses',
      () async {
    final watchdog = await connect();
    final selected = SingBoxTags.forNode(chosen);
    core.setLatency(selected, null);
    await watchdog.check();
    final held = core.hold(selected);
    final older = watchdog.check();
    core.setLatency(selected, const Duration(milliseconds: 42));
    await container.read(tunnelControllerProvider.notifier).check();
    held.complete(null);
    await older;
    expect(
      container.read(accessCheckProvider),
      const AccessCheck(passed: true, milliseconds: 42),
    );
    core.setLatency(selected, null);
    await watchdog.check();
    expect(harness.settingsRepository.selectedNodeId, chosen.id);
  });

  test('a manual success between ticks breaks a run of missed checks',
      () async {
    final watchdog = await connect();
    final selected = SingBoxTags.forNode(chosen);
    core.setLatency(selected, null);
    await watchdog.check();
    core.setLatency(selected, const Duration(milliseconds: 19));
    await container.read(tunnelControllerProvider.notifier).check();
    core.setLatency(selected, null);
    await watchdog.check();
    expect(harness.settingsRepository.selectedNodeId, chosen.id);
    expect(core.seen, isNot(contains(SingBoxTags.forNode(sibling))));
  });

  test('a late candidate cannot replace a server just verified by the user',
      () async {
    final watchdog = await connect();
    final selected = SingBoxTags.forNode(chosen);
    core.setLatency(selected, null);
    await watchdog.check();
    final held = core.hold(SingBoxTags.forNode(sibling));
    final older = watchdog.check();
    await pumpEventQueue();
    expect(core.seen, contains(SingBoxTags.forNode(sibling)));
    core.setLatency(selected, const Duration(milliseconds: 19));
    await container.read(tunnelControllerProvider.notifier).check();
    held.complete(const Duration(milliseconds: 3));
    await older;
    expect(harness.settingsRepository.selectedNodeId, chosen.id);
    expect(
      container.read(accessCheckProvider),
      const AccessCheck(passed: true, milliseconds: 19),
    );
  });

  test('a server that answers is never moved off', () async {
    final watchdog = await connect();
    harness.core.setLatency(
      SingBoxTags.forNode(chosen),
      const Duration(milliseconds: 300),
    );

    await watchdog.check();
    await watchdog.check();
    await watchdog.check();

    expect(harness.settingsRepository.selectedNodeId, chosen.id);
  });

  test('when nothing answers, it is the network: nothing moves', () async {
    final watchdog = await connect();
    for (final node in <ProxyNode>[chosen, sibling, stranger]) {
      harness.core.setLatency(SingBoxTags.forNode(node), null);
    }

    await watchdog.check();
    await watchdog.check();

    expect(harness.settingsRepository.selectedNodeId, chosen.id);
  });

  test('off, or with Auto choosing, it does not watch at all', () async {
    expect((await connect(failover: false)).isWatching, isFalse);
  });

  test('Auto already keeps traffic on a live server', () async {
    expect((await connect(autoSelect: true)).isWatching, isFalse);
  });

  test('a manual choice starts its own count of consecutive misses', () async {
    final watchdog = await connect();
    core
      ..setLatency(SingBoxTags.forNode(chosen), null)
      ..setLatency(SingBoxTags.forNode(sibling), null);
    await watchdog.check();
    await container.read(tunnelControllerProvider.notifier).selectNode(sibling);
    core.seen.clear();
    await watchdog.check();
    expect(core.seen, [SingBoxTags.forNode(sibling)]);
    expect(harness.settingsRepository.selectedNodeId, sibling.id);
    await watchdog.check();
    expect(core.seen, hasLength(4));
    expect(harness.settingsRepository.selectedNodeId, stranger.id);
  });

  test('an old destination cannot trigger probes for other servers', () async {
    final watchdog = await connect();
    final selected = SingBoxTags.forNode(chosen);
    core.setLatency(selected, null);
    await watchdog.check();
    final held = core.hold(selected);
    final old = watchdog.check();
    await pumpEventQueue();
    expect(core.seen.last, selected);
    await container
        .read(settingsControllerProvider.notifier)
        .setLatencyProbeUrl('https://new.test/check');
    await pumpEventQueue();
    core.seen.clear();
    held.complete(null);
    await old;
    expect(core.seen, isEmpty);
    expect(harness.settingsRepository.selectedNodeId, chosen.id);
    await watchdog.check();
    expect(harness.settingsRepository.selectedNodeId, chosen.id);
  });

  test('switching off and back on invalidates pending candidates', () async {
    final watchdog = await connect();
    core.setLatency(SingBoxTags.forNode(chosen), null);
    await watchdog.check();
    final held = core.hold(SingBoxTags.forNode(sibling));
    final old = watchdog.check();
    await pumpEventQueue();
    expect(core.seen, contains(SingBoxTags.forNode(sibling)));
    final settings = container.read(settingsControllerProvider.notifier);
    await settings.setFailover(enabled: false);
    await pumpEventQueue();
    expect(watchdog.isWatching, isFalse);
    await settings.setFailover(enabled: true);
    await pumpEventQueue();
    held.complete(const Duration(milliseconds: 1));
    await old;
    expect(harness.settingsRepository.selectedNodeId, chosen.id);
    expect(watchdog.isWatching, isTrue);
  });

  test('a deleted candidate is not selected by a late answer', () async {
    final watchdog = await connect();
    core
      ..setLatency(SingBoxTags.forNode(chosen), null)
      ..setLatency(SingBoxTags.forNode(stranger), null);
    await watchdog.check();
    final held = core.hold(SingBoxTags.forNode(sibling));
    final old = watchdog.check();
    await pumpEventQueue();
    await harness.nodeRepository.deleteById(sibling.id);
    await pumpEventQueue();
    held.complete(const Duration(milliseconds: 1));
    await old;
    expect(harness.settingsRepository.selectedNodeId, chosen.id);
  });

  test('a failed batch gives later servers a turn within the same budget',
      () async {
    final alternatives = <ProxyNode>[
      for (var i = 0; i < FailoverWatchdog.maxCandidates + 2; i++)
        testNode(
          id: 'alternative-$i',
          subscriptionId: chosen.subscriptionId,
          latency: Duration(milliseconds: 10 + i),
        ),
    ];
    final watchdog = await connect(others: alternatives);
    for (final node in [
      chosen,
      ...alternatives.take(alternatives.length - 1),
    ]) {
      core.setLatency(SingBoxTags.forNode(node), null);
    }
    core.seen.clear();
    await watchdog.check();
    await watchdog.check();
    expect(harness.settingsRepository.selectedNodeId, chosen.id);
    expect(core.seen, hasLength(FailoverWatchdog.maxCandidates + 2));
    core.seen.clear();
    await watchdog.check();
    await watchdog.check();
    expect(harness.settingsRepository.selectedNodeId, alternatives.last.id);
    expect(core.seen, hasLength(4));
  });

  test('a disabled check destination also stops failover', () async {
    final watchdog = await connect(probe: '');
    expect(watchdog.isWatching, isFalse);
    core.seen.clear();
    await watchdog.check();
    expect(core.seen, isEmpty);
  });

  test('a successful probe clears a single miss', () async {
    final watchdog = await connect();
    final current = SingBoxTags.forNode(chosen);
    core.setLatency(current, null);
    await watchdog.check();
    core.setLatency(current, const Duration(milliseconds: 2));
    await watchdog.check();
    core.setLatency(current, null);
    await watchdog.check();
    expect(harness.settingsRepository.selectedNodeId, chosen.id);
  });

  test('while disabled even an explicit check does no work', () async {
    final watchdog = await connect(failover: false);
    core.seen.clear();
    await watchdog.check();
    expect(core.seen, isEmpty);
  });
}

class _ControlledCore extends FakeCoreClient {
  _ControlledCore({required super.groups})
      : super(
          startDelay: const Duration(milliseconds: 10),
          checkDelay: const Duration(milliseconds: 10),
          stopDelay: const Duration(milliseconds: 10),
          tick: const Duration(milliseconds: 50),
        );
  final seen = <String>[];
  final _held = <String, Completer<Duration?>>{};

  Completer<Duration?> hold(String tag) => _held[tag] = Completer<Duration?>();

  @override
  Future<Duration?> urlTest(String tag, Uri probe) {
    seen.add(tag);
    return _held.remove(tag)?.future ?? super.urlTest(tag, probe);
  }
}
