import 'dart:async';

import 'package:commy/src/state/library_providers.dart';
import 'package:commy/src/state/subscription_controller.dart';
import 'package:commy/src/state/tunnel_controller.dart';
import 'package:commy_config/commy_config.dart';
import 'package:commy_core/commy_core.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/commy_test_app.dart';

/// The tunnel controller where two things happen at once.
///
/// `FakeCoreClient` answers `start` and `reload` the moment they are called,
/// so every other test sees a controller that is never busy for long. The
/// device is not like that: a start waits for the service for up to half a
/// minute, and a reload closes one box and builds the next. These cases hold
/// the core's answer open and act in the gap.
void main() {
  late _HeldHarness harness;
  late ProviderContainer container;

  /// Past the live-reload settle window, with room for the core to restart.
  const settled = Duration(milliseconds: 600);

  Future<void> start({
    List<ProxyNode>? nodes,
    List<Subscription> subscriptions = const <Subscription>[],
    String? selected = 'node-1',
    Duration startDelay = const Duration(milliseconds: 10),
  }) async {
    harness = _HeldHarness(
      nodes: nodes ?? <ProxyNode>[testNode()],
      subscriptions: subscriptions,
      startDelay: startDelay,
    );
    if (selected != null) {
      await harness.settingsRepository.writeSelectedNodeId(selected);
    }
    container = ProviderContainer(overrides: harness.overrides());
    addTearDown(() async {
      container.dispose();
      await harness.dispose();
    });
    // What the app keeps listened to from its root and its home screen.
    final handles = <ProviderSubscription<Object?>>[
      container.listen(liveReloadProvider, (_, __) {}),
      container.listen(coreStatusProvider, (_, __) {}),
      container.listen(tunnelControllerProvider, (_, __) {}),
      container.listen(nodesProvider, (_, __) {}),
      container.listen(selectedNodeIdProvider, (_, __) {}),
      container.listen(routingPolicyProvider, (_, __) {}),
      container.listen(settingsProvider, (_, __) {}),
    ];
    addTearDown(() {
      for (final handle in handles) {
        handle.close();
      }
    });
    await container.read(nodesProvider.future);
    await container.read(routingPolicyProvider.future);
    await container.read(settingsProvider.future);
    await pumpEventQueue();
  }

  TunnelController tunnel() =>
      container.read(tunnelControllerProvider.notifier);

  Future<void> waitFor(bool Function() done) async {
    for (var tries = 0; tries < 200 && !done(); tries++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(done(), isTrue, reason: 'timed out');
  }

  Future<void> connected() async {
    expect(await tunnel().connect(), isTrue);
    await waitFor(
      () => container.read(coreStatusProvider).value is TunnelConnected,
    );
  }

  group('diagnostic snapshots', () {
    const first = AppSettings(allowLan: true, mixedPort: 8088);
    const second = AppSettings(allowLan: true, mixedPort: 8899);

    test('a later edit cannot rewrite a submitted start', () async {
      await start();
      await harness.settingsRepository.write(first);
      await pumpEventQueue();
      harness.core.holdStarts();
      final pending = tunnel().connect();
      await waitFor(() => harness.core.startCalls == 1);
      await harness.settingsRepository.write(second);
      await pumpEventQueue();
      harness.core.releaseStarts();
      await pending;
      final preview = container.read(tunnelControllerProvider).lastConfig!;
      expect(preview.encode(), contains('8088'));
      expect(preview.encode(), isNot(contains('8899')));
      expect(
        ConfigRedactor.export(preview),
        ConfigRedactor.export(harness.core.lastConfig!),
      );
    });

    test('a refused reload keeps the submitted port and the working copy',
        () async {
      await start();
      await connected();
      final working = container.read(tunnelControllerProvider).lastConfig;
      await harness.settingsRepository.write(first);
      await pumpEventQueue();
      harness.core
        ..holdReloads()
        ..rejectNextReload = true;
      final pending = tunnel().reload();
      await waitFor(() => harness.core.reloadCalls == 1);
      await harness.settingsRepository.write(second);
      await pumpEventQueue();
      harness.core.releaseReloads();
      expect(await pending, isFalse);
      final state = container.read(tunnelControllerProvider);
      expect(state.lastConfig, same(working));
      expect(state.rejectedConfig!.encode(), contains('8088'));
      expect(state.rejectedConfig!.encode(), isNot(contains('8899')));
      expect(
        state.rejectedConfig!.encode(),
        isNot(contains(testNode().params['uuid'])),
      );
    });

    test('an accepted reload records the document before the next edit',
        () async {
      await start();
      await connected();
      await harness.settingsRepository.write(first);
      await pumpEventQueue();
      harness.core.holdReloads();
      final pending = tunnel().reload();
      await waitFor(() => harness.core.reloadCalls == 1);
      await harness.settingsRepository.write(second);
      await pumpEventQueue();
      harness.core.releaseReloads();
      expect(await pending, isTrue);
      final state = container.read(tunnelControllerProvider);
      expect(state.rejectedConfig, isNull);
      expect(state.lastConfig!.encode(), contains('8088'));
      expect(state.lastConfig!.encode(), isNot(contains('8899')));
      expect(
        state.lastConfig!.document,
        ConfigRedactor.snapshot(harness.core.lastConfig!).document,
      );
    });

    test('only the core receives the unredacted document', () async {
      await start();
      await connected();
      final sent = harness.core.lastConfig!;
      final kept = container.read(tunnelControllerProvider).lastConfig!;
      final uuid = testNode().params['uuid']!;
      expect(sent.encode(), contains(uuid));
      expect(kept.encode(), isNot(contains(uuid)));
      expect(kept.encode(), contains(Redact.placeholder));
    });
  });

  test('dismissal applies only to the current native failure', () async {
    await start();
    await connected();
    harness.core.crash();
    await waitFor(() => container.read(tunnelStatusProvider) is TunnelError);

    tunnel().clearFailure();
    expect(container.read(tunnelStatusProvider), isA<TunnelIdle>());
    expect(container.read(coreStatusProvider).value, isA<TunnelError>());

    harness.core.crash(const PermissionDeniedFailure());
    await waitFor(() => container.read(tunnelStatusProvider) is TunnelError);
    tunnel().clearFailure();
    await connected();
    harness.core.crash(const PermissionDeniedFailure());
    await waitFor(() => container.read(tunnelStatusProvider) is TunnelError);
  });

  group('revoking LAN access', () {
    const shared = AppSettings(allowLan: true, mixedPort: 8899);

    test('a change during the first connect survives a delayed start reply',
        () async {
      await start(selected: null);
      await harness.settingsRepository.write(shared);
      await pumpEventQueue();
      harness.core.holdStarts();
      final connecting = tunnel().connect();
      await waitFor(
        () => container.read(coreStatusProvider).value is TunnelConnected,
      );
      expect(harness.core.lastConfig!.encode(), contains('0.0.0.0"'));
      await harness.settingsRepository.write(AppSettings.defaults);
      await Future<void>.delayed(settled);
      expect(harness.core.reloadCalls, 0);
      harness.core.releaseStarts();
      await connecting;
      await waitFor(() => harness.core.reloadCalls == 1);
      expect(harness.core.lastConfig!.encode(), isNot(contains('0.0.0.0"')));
      expect(harness.core.startCalls, 1);
      expect(harness.core.stopCalls, 0);
    });

    test('the newer edit survives an unrelated refused reload', () async {
      await start();
      await harness.settingsRepository.write(shared);
      await pumpEventQueue();
      await connected();
      harness.core
        ..holdReloads()
        ..rejectNextReload = true;
      final reload = tunnel().reload();
      await waitFor(() => harness.core.reloadCalls == 1);
      await harness.settingsRepository.write(AppSettings.defaults);
      await Future<void>.delayed(settled);
      expect(harness.core.reloadCalls, 1);
      harness.core.releaseReloads();
      await reload;
      await waitFor(() => harness.core.reloadCalls == 2);
      await waitFor(() => !container.read(tunnelControllerProvider).isBusy);
      expect(harness.core.lastConfig!.encode(), isNot(contains('0.0.0.0"')));
      expect(container.read(tunnelControllerProvider).failure, isNull);
      expect(harness.core.isRunning, isTrue);
    });

    test('a refused document alone does not loop', () async {
      await start();
      await connected();
      harness.core.rejectNextReload = true;
      expect(await tunnel().reload(), isFalse);
      await Future<void>.delayed(settled);
      expect(harness.core.reloadCalls, 1);
      expect(
        container.read(tunnelControllerProvider).failure,
        isA<ConfigInvalidFailure>(),
      );
    });
  });

  group('an edit that lands while a reload is running', () {
    test('is applied by one more reload once that one is done', () async {
      await start();
      await connected();
      harness.core.holdReloads();

      await harness.routingRepository.write(
        RoutingPolicy.defaults.copyWith(blockAds: true),
      );
      await waitFor(() => harness.core.reloadCalls == 1);
      // The first reload read the stores before this one.
      await harness.routingRepository.write(
        RoutingPolicy.defaults.copyWith(blockAds: true, bypassLan: false),
      );
      await Future<void>.delayed(settled);
      expect(harness.core.reloadCalls, 1, reason: 'still waiting its turn');

      harness.core.releaseReloads();
      await waitFor(() => harness.core.reloadCalls == 2);
      await waitFor(() => !container.read(tunnelControllerProvider).isBusy);

      // Without bypassLan the private-address rule is gone from the document.
      expect(
        harness.core.lastConfig!.encode(),
        isNot(contains('ip_is_private')),
      );
    });
  });

  group('the spinning button', () {
    // A core that stays on "starting" until it is told otherwise.
    const slowStart = Duration(hours: 1);

    test('a second tap cancels before the target lookup even finishes',
        () async {
      await start();
      final firstTap = tunnel().toggle();
      expect(container.read(tunnelStatusProvider), isA<TunnelStarting>());
      await tunnel().toggle();
      expect(container.read(tunnelStatusProvider), isA<TunnelIdle>());
      expect(await firstTap, isTrue);
      expect(harness.core.startCalls, 0);
      expect(harness.core.stopCalls, 0);
    });

    test('a cancelled preparation does not cancel the next start', () async {
      await start();
      final first = tunnel().connect(nodeId: 'node-1');
      expect(container.read(tunnelStatusProvider), isA<TunnelStarting>());
      await tunnel().toggle();
      final retry = tunnel().connect(nodeId: 'node-1');
      await Future.wait([first, retry]);
      await waitFor(
        () => container.read(coreStatusProvider).value is TunnelConnected,
      );
      expect(harness.core.startCalls, 1);
      expect(harness.core.stopCalls, 0);
      expect(container.read(tunnelControllerProvider).isBusy, isFalse);
    });

    test('can cancel a retry while the last native state is still error',
        () async {
      await start();
      harness.core.crash();
      await waitFor(() => container.read(tunnelStatusProvider) is TunnelError);
      final retry = tunnel().connect(nodeId: 'node-1');
      await tunnel().toggle();
      await retry;
      expect(harness.core.startCalls, 0);
      expect(harness.core.stopCalls, 0);
      expect(container.read(tunnelControllerProvider).isBusy, isFalse);
    });

    test('calls off a connect the core has not answered yet', () async {
      await start(startDelay: slowStart);
      harness.core.holdStarts();

      final connecting = tunnel().connect();
      await waitFor(() => harness.core.startCalls == 1);
      expect(container.read(tunnelControllerProvider).isBusy, isTrue);
      expect(container.read(coreStatusProvider).value, isA<TunnelStarting>());

      // What the button does on a tap while it spins.
      await tunnel().toggle();
      harness.core.releaseStarts();
      await connecting;
      await waitFor(
        () => container.read(coreStatusProvider).value is TunnelIdle,
      );

      expect(harness.core.stopCalls, greaterThanOrEqualTo(1));
      expect(harness.core.isRunning, isFalse);
      final state = container.read(tunnelControllerProvider);
      expect(state.isBusy, isFalse);
      expect(state.failure, isNull);
    });

    test('a start that came up after the cancel is taken down again', () async {
      // A stop sent before the service existed could not reach the start,
      // which then went ahead: the connect sees it was called off.
      await start(startDelay: slowStart);
      harness.core
        ..holdStarts()
        ..ignoreStops = true;

      final connecting = tunnel().connect();
      await waitFor(() => harness.core.startCalls == 1);
      final stopping = tunnel().disconnect();
      await stopping;
      harness.core
        ..ignoreStops = false
        ..releaseStarts();
      await connecting;
      await waitFor(() => !harness.core.isRunning);

      expect(harness.core.stopCalls, 2);
      expect(container.read(tunnelControllerProvider).isBusy, isFalse);
    });
  });

  group('a check that outlives its tunnel', () {
    test('says nothing once the tunnel is gone', () async {
      await start();
      await connected();
      await waitFor(
        () => !container.read(tunnelControllerProvider).isChecking,
      );
      harness.core.holdProbes();

      final checking = tunnel().check();
      await waitFor(() => container.read(tunnelControllerProvider).isChecking);
      await tunnel().disconnect();
      harness.core.releaseProbes(null);
      await checking;

      final state = container.read(tunnelControllerProvider);
      expect(state.notice, isNull);
      expect(state.failure, isNull);
      expect(state.isChecking, isFalse);
    });
  });

  group('the checked exit or service changes', () {
    const otherUrl = 'http://203.0.113.10/generate_204';

    test(
        'a new probe URL clears the displayed answer without reloading a '
        'manual selector', () async {
      await start();
      await connected();
      await tunnel().check();
      expect(container.read(tunnelControllerProvider).lastCheck, isNotNull);
      await harness.settingsRepository.write(
        const AppSettings(latencyProbeUrl: otherUrl),
      );
      await Future<void>.delayed(settled);
      final state = container.read(tunnelControllerProvider);
      expect(state.lastCheck, isNull);
      expect(state.notice, isNull);
      expect(harness.core.reloadCalls, 0);
      expect(harness.core.isRunning, isTrue);
    });

    test('a host-only IP service edit leaves the inbound up', () async {
      await start();
      await harness.settingsRepository.write(
        const AppSettings(ipCheckUrl: 'https://first.example'),
      );
      await pumpEventQueue();
      await connected();
      await tunnel().check();
      await harness.settingsRepository.write(
        const AppSettings(ipCheckUrl: 'https://second.example'),
      );
      await Future<void>.delayed(settled);
      expect(harness.core.reloadCalls, 0);
      expect(container.read(tunnelControllerProvider).lastCheck, isNull);
      await harness.settingsRepository.write(AppSettings.defaults);
      await waitFor(() => harness.core.reloadCalls == 1);
    });

    test('a live Auto group receives its new destination', () async {
      await start(nodes: [testNode(), testNode(id: 'node-2')]);
      await tunnel().selectAuto();
      await pumpEventQueue();
      await connected();
      await harness.settingsRepository.write(
        const AppSettings(autoSelect: true, latencyProbeUrl: otherUrl),
      );
      await waitFor(() => harness.core.reloadCalls == 1);
      expect(harness.core.lastConfig!.encode(), contains(otherUrl));
    });

    test('an inactive Auto group cannot keep the previous target', () async {
      final next = testNode(id: 'node-2');
      await start(nodes: [testNode(), next]);
      await tunnel().selectAuto();
      await pumpEventQueue();
      await connected();
      await tunnel().selectNode(next);
      await harness.settingsRepository.write(
        const AppSettings(latencyProbeUrl: otherUrl),
      );
      await waitFor(() => harness.core.reloadCalls == 1);
      expect(
        harness.core.lastConfig!.encode(),
        isNot(contains(AppSettings.defaultLatencyProbeUrl)),
      );
    });

    for (final change in ['target', 'server', 'service stop']) {
      test('an old answer cannot land after a change of $change', () async {
        final next = testNode(id: 'node-2');
        await start(nodes: [testNode(), next]);
        await connected();
        harness.core.holdProbes();
        final pending = tunnel().check();
        await waitFor(
          () => container.read(tunnelControllerProvider).isChecking,
        );
        switch (change) {
          case 'target':
            await harness.settingsRepository.write(
              const AppSettings(latencyProbeUrl: otherUrl),
            );
          case 'server':
            await tunnel().selectNode(next);
          case 'service stop':
            await harness.core.stop();
        }
        await waitFor(
          () => !container.read(tunnelControllerProvider).isChecking,
        );
        harness.core.releaseProbes(const Duration(milliseconds: 12));
        await pending;
        final state = container.read(tunnelControllerProvider);
        expect(state.lastCheck, isNull);
        expect(state.notice?.kind, isNot(TunnelNoticeKind.checkPassed));
        expect(state.failure, isNull);
      });
    }
  });

  for (final firstConnection in [true, false]) {
    test(
      firstConnection
          ? 'the first connection is checked before the selection is saved'
          : 'a pending start checks the submitted server, not the old one',
      () async {
        final next = testNode(id: 'node-2');
        final previous = firstConnection ? null : 'node-1';
        await start(nodes: [next, testNode()], selected: previous);
        final listener = container.listen(autoCheckProvider, (_, __) {});
        addTearDown(listener.close);
        harness.core.holdStarts();
        final pending =
            tunnel().connect(nodeId: firstConnection ? null : next.id);
        try {
          await waitFor(
            () => container.read(coreStatusProvider).value is TunnelConnected,
          );
          await pumpEventQueue();
          expect(container.read(selectedNodeIdProvider).value, previous);
          expect(harness.core.probedTags, [SingBoxTags.forNode(next)]);
        } finally {
          harness.core.releaseStarts();
          await pending;
        }
        await pumpEventQueue();
        expect(container.read(selectedNodeIdProvider).value, next.id);
        expect(harness.core.probedTags, hasLength(1));
        expect(
          container.read(tunnelControllerProvider).lastCheck?.kind,
          TunnelNoticeKind.checkPassed,
        );
      },
    );
  }

  group('a selection that is no longer a server', () {
    test('the button connects to the first server there is', () async {
      await start(selected: 'gone');

      expect(await tunnel().connect(), isTrue);

      expect(container.read(tunnelControllerProvider).failure, isNull);
      expect(harness.settingsRepository.selectedNodeId, 'node-1');
    });

    test("deleting the running server's subscription stops the tunnel",
        () async {
      final subscription = testSubscription();
      await start(
        nodes: <ProxyNode>[
          testNode(subscriptionId: subscription.id),
          testNode(id: 'node-2', name: 'Manual'),
        ],
        subscriptions: <Subscription>[subscription],
      );
      await connected();

      await container
          .read(subscriptionControllerProvider.notifier)
          .delete(subscription.id);
      await waitFor(
        () => container.read(coreStatusProvider).value is TunnelIdle,
      );

      expect(harness.core.isRunning, isFalse);
      expect(harness.settingsRepository.selectedNodeId, isNull);
      expect(harness.subscriptionRepository.items, isEmpty);
    });
  });

  group('a rule set that arrives while the tunnel is up', () {
    test('reaches the running core without a reconnect', () async {
      await start();
      await harness.routingRepository.write(
        RoutingPolicy.defaults.copyWith(
          mode: RoutingMode.rules,
          rules: const <RoutingRule>[
            RoutingRule(
              id: 'ru',
              matcher: 'geosite:ru',
              action: RuleAction.direct,
            ),
          ],
        ),
      );
      await Future<void>.delayed(settled);
      await connected();
      expect(harness.core.lastConfig!.encode(), isNot(contains('geosite-ru')));

      await harness.ruleSetRepository.download(
        tag: 'geosite-ru',
        from: Uri.parse('https://mirror.example/geosite-ru.srs'),
      );
      await Future<void>.delayed(settled);
      await waitFor(
        () => harness.core.lastConfig!.encode().contains('geosite-ru'),
      );

      expect(harness.core.startCalls, 1, reason: 'reload, not restart');
    });
  });
}

/// The harness, over a core whose answers the test can hold open.
class _HeldHarness extends CommyTestHarness {
  _HeldHarness({
    required this.startDelay,
    super.nodes,
    super.subscriptions,
  });

  /// How long the core stays on "starting" once it has been started.
  final Duration startDelay;

  @override
  // The harness's core is a field, and this is the one test that needs a
  // different one behind every override the harness hands out.
  // ignore: overridden_fields
  late final _HeldCore core = _HeldCore(startDelay: startDelay);
}

/// A fake core that answers `start`, `reload` and `urlTest` when told to.
class _HeldCore extends FakeCoreClient {
  _HeldCore({required super.startDelay})
      : super(
          checkDelay: const Duration(milliseconds: 10),
          stopDelay: const Duration(milliseconds: 10),
          tick: const Duration(milliseconds: 50),
        );

  Completer<void>? _starts;
  Completer<void>? _reloads;
  Completer<Duration?>? _probes;
  final probedTags = <String>[];

  /// Stops that are counted and do nothing, like one sent before the
  /// service that would carry it out exists.
  bool ignoreStops = false;
  bool rejectNextReload = false;

  void holdStarts() => _starts = Completer<void>();
  void releaseStarts() => _starts?.complete();
  void holdReloads() => _reloads = Completer<void>();
  void releaseReloads() => _reloads?.complete();
  void holdProbes() => _probes = Completer<Duration?>();
  void releaseProbes(Duration? value) => _probes?.complete(value);

  /// Reports "starting" straight away, as the service does, and answers
  /// only when the test releases it.
  @override
  Future<void> start(CoreConfig config) async {
    await super.start(config);
    final gate = _starts;
    if (gate != null) {
      await gate.future;
    }
  }

  @override
  Future<void> stop() async {
    if (ignoreStops) {
      stopCalls++;
      return;
    }
    await super.stop();
  }

  @override
  Future<void> reload(CoreConfig config) async {
    final gate = _reloads;
    if (rejectNextReload) {
      // The service rejected the document before touching the old core.
      rejectNextReload = false;
      reloadCalls++;
      if (gate != null) await gate.future;
      throw const CoreClientException(ConfigInvalidFailure('Port busy'));
    }
    await super.reload(config);
    if (gate != null) {
      await gate.future;
    }
  }

  @override
  Future<Duration?> urlTest(String tag, Uri probe) {
    probedTags.add(tag);
    final gate = _probes;
    return gate == null ? super.urlTest(tag, probe) : gate.future;
  }
}
