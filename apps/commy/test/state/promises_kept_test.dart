/// Each test here pins one promise the app used to make and not keep.
///
/// They are grouped in one file on purpose: the defect they cover is the same
/// defect four times over — a control that writes a value, and no layer that
/// reads it. A regression in any of them looks identical to the user (nothing
/// happens) and identical in CI (everything green), which is exactly why they
/// are worth asserting rather than eyeballing.
library;

import 'dart:async';

import 'package:commy/src/config/selector_config_generator.dart';
import 'package:commy/src/di/infrastructure_providers.dart';
import 'package:commy/src/di/repository_providers.dart';
import 'package:commy/src/di/use_case_providers.dart';
import 'package:commy/src/state/library_providers.dart';
import 'package:commy/src/state/settings_controller.dart';
import 'package:commy/src/state/tunnel_controller.dart';
import 'package:commy_config/commy_config.dart';
import 'package:commy_core/commy_core.dart';
import 'package:commy_data/commy_data.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
// `Override` lives in misc.dart, not in the default export set.
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/commy_test_app.dart';

void main() {
  group('hideUnavailable', () {
    final probedAndSilent = testNode(id: 'dead', latency: null)
        .copyWith(lastCheckedAt: DateTime.utc(2026, 8, 4));
    final neverProbed = testNode(id: 'fresh', latency: null);
    final answered = testNode(id: 'alive');

    test('off, every server stays in the list', () {
      const filter = NodeFilter(hideUnavailable: false);

      expect(
        filter.apply(<ProxyNode>[probedAndSilent, neverProbed, answered]),
        hasLength(3),
      );
    });

    test('on, only the server that was asked and stayed silent goes', () {
      const filter = NodeFilter(hideUnavailable: true);

      final visible = filter.apply(
        <ProxyNode>[probedAndSilent, neverProbed, answered],
      );

      expect(visible.map((node) => node.id), <String>['fresh', 'alive']);
    });

    test('a server nobody has measured yet is not "unavailable"', () {
      // docs/05-ux-flows.md: a timeout does not mean the server is gone. A
      // fresh import has measured nothing, and hiding all of it would make a
      // working import look like a broken one.
      const filter = NodeFilter(hideUnavailable: true);

      expect(filter.isVisible(neverProbed), isTrue);
    });
  });

  group('config build warnings', () {
    test('a geosite rule with no rule set on disk is reported, not silent', () {
      final reported = <List<RoutingWarning>>[];
      final node = testNode();
      final generator = SelectorConfigGenerator(
        platform: ConfigPlatform.android,
        knownNodes: () => <ProxyNode>[node],
        onWarnings: reported.add,
      );

      final result = generator.build(
        node: node,
        routing: const RoutingPolicy(
          rules: <RoutingRule>[
            RoutingRule(
              id: 'r1',
              matcher: 'geosite:ru',
              action: RuleAction.direct,
            ),
          ],
        ),
        dns: DnsSettings.defaults,
        settings: AppSettings.defaults,
        includeClashApi: false,
      );

      expect(result.isOk, isTrue, reason: 'the tunnel must still come up');
      expect(reported, hasLength(1));
      expect(reported.single, <RoutingWarning>[
        const RoutingWarning(
          RoutingWarningKind.ruleSetsMissing,
          'geosite:ru',
          missing: <String>['geosite-ru'],
        ),
      ]);
    });

    test('a clean build reports an empty list, so a stale warning clears', () {
      final reported = <List<RoutingWarning>>[];
      final node = testNode();
      final generator = SelectorConfigGenerator(
        platform: ConfigPlatform.android,
        knownNodes: () => <ProxyNode>[node],
        onWarnings: reported.add,
      );

      final result = generator.build(
        node: node,
        routing: RoutingPolicy.defaults,
        dns: DnsSettings.defaults,
        settings: AppSettings.defaults,
        includeClashApi: false,
      );

      expect(result.isOk, isTrue);
      expect(reported.single, isEmpty);
    });
  });

  group('the checking state', () {
    late CommyTestHarness harness;

    setUp(() => harness = CommyTestHarness(nodes: <ProxyNode>[testNode()]));
    tearDown(() => harness.dispose());

    test('a tunnel that comes up is probed, and says so while it probes',
        () async {
      final core = _GatedProbeCore();
      addTearDown(core.dispose);
      await harness.settingsRepository.writeSelectedNodeId('node-1');

      // Built by hand rather than from `harness.overrides()`: that list
      // already pins the core, and Riverpod refuses the same provider twice.
      final container = ProviderContainer(
        overrides: <Override>[
          coreClientProvider.overrideWithValue(core),
          nodeRepositoryProvider.overrideWithValue(harness.nodeRepository),
          settingsRepositoryProvider
              .overrideWithValue(harness.settingsRepository),
          routingRepositoryProvider
              .overrideWithValue(harness.routingRepository),
          logRepositoryProvider.overrideWithValue(harness.logRepository),
          clipboardProvider.overrideWithValue(harness.clipboard),
          // The status is pinned so the fake's own transitions cannot stand in
          // for the derivation under test.
          coreStatusProvider.overrideWith(
            (ref) => Stream<TunnelStatus>.value(
              TunnelStatus.connected(
                since: CommyTestHarness.now,
                nodeId: 'node-1',
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      // Both have to have landed before the probe runs: `check()` resolves the
      // selected node against the stored list and gives up quietly if either
      // is still in flight.
      await container.read(selectedNodeIdProvider.future);
      container
        ..listen(nodesProvider, (_, __) {})
        ..listen(autoCheckProvider, (_, __) {});
      await pumpEventQueue();

      expect(
        container.read(tunnelStatusProvider),
        isA<TunnelChecking>(),
        reason: 'the core never reports this state; the app derives it',
      );

      core.answer(const Duration(milliseconds: 42));
      await pumpEventQueue();

      expect(container.read(tunnelStatusProvider), isA<TunnelConnected>());
      expect(
        container.read(tunnelControllerProvider).notice,
        const TunnelNotice(TunnelNoticeKind.checkPassed, milliseconds: 42),
      );
    });
  });

  /// Found on a device: one link imported, no row tapped, and the only large
  /// control on the screen did nothing at all.
  group('the connect button with nothing picked yet', () {
    test('a removed selection previews the same fallback the button uses',
        () async {
      final harness = CommyTestHarness(
        nodes: [
          testNode(name: 'Warsaw'),
          testNode(id: 'node-2', name: 'Berlin'),
        ],
      );
      addTearDown(harness.dispose);
      await harness.settingsRepository.writeSelectedNodeId('removed');
      final container = ProviderContainer(overrides: harness.overrides());
      addTearDown(container.dispose);
      container
        ..listen(activeNodeIdProvider, (_, __) {})
        ..listen(coreStatusProvider, (_, __) {});
      await container.read(nodesProvider.future);
      await container.read(selectedNodeIdProvider.future);

      expect(container.read(activeNodeIdProvider), 'node-1');
      expect(container.read(manualRouteNodeProvider)?.name, 'Warsaw');
      expect(container.read(selectedNodeIdProvider).value, 'removed');

      await container.read(tunnelControllerProvider.notifier).toggle();
      expect(container.read(selectedNodeIdProvider).value, 'node-1');
    });

    test('connects to the first server and makes it the selection', () async {
      final harness = CommyTestHarness(
        nodes: <ProxyNode>[
          testNode(),
          testNode(id: 'node-2', name: 'Warsaw 01', countryCode: 'PL'),
        ],
      );
      addTearDown(harness.dispose);
      final container = ProviderContainer(overrides: harness.overrides());
      addTearDown(container.dispose);
      container
        ..listen(nodesProvider, (_, __) {})
        ..listen(coreStatusProvider, (_, __) {});
      await container.read(nodesProvider.future);
      await container.read(selectedNodeIdProvider.future);

      final acted =
          await container.read(tunnelControllerProvider.notifier).toggle();

      expect(acted, isTrue, reason: 'A dead button is the defect.');
      expect(harness.core.isRunning, isTrue);
      expect(container.read(selectedNodeIdProvider).value, 'node-1');
    });

    // Found on the emulator: the notification that says the tunnel is down
    // opens the app with a connect request, and that request lands before the
    // database has answered. It used to find no selection and no servers, and
    // do nothing.
    test('a connect that arrives with the process waits for the list',
        () async {
      final harness = CommyTestHarness(nodes: <ProxyNode>[testNode()]);
      addTearDown(harness.dispose);
      final container = ProviderContainer(overrides: harness.overrides());
      addTearDown(container.dispose);
      container.listen(coreStatusProvider, (_, __) {});

      final acted =
          await container.read(tunnelControllerProvider.notifier).connect();

      expect(acted, isTrue);
      expect(harness.core.isRunning, isTrue);
      expect(container.read(selectedNodeIdProvider).value, 'node-1');
    });

    test('with no server at all it still answers false, for the import sheet',
        () async {
      final harness = CommyTestHarness();
      addTearDown(harness.dispose);
      final container = ProviderContainer(overrides: harness.overrides());
      addTearDown(container.dispose);
      container
        ..listen(nodesProvider, (_, __) {})
        ..listen(coreStatusProvider, (_, __) {});
      await container.read(nodesProvider.future);
      await container.read(selectedNodeIdProvider.future);

      final acted =
          await container.read(tunnelControllerProvider.notifier).toggle();

      expect(acted, isFalse);
      expect(harness.core.isRunning, isFalse);
    });
  });

  group('a panel notice is not a server', () {
    /// What a panel that will not serve this client sends instead of a list:
    /// one entry addressed at nowhere, with the reason where the name goes.
    ProxyNode notice({String name = 'App not supported'}) => ProxyNode(
          id: 'notice-1',
          name: name,
          protocol: Protocol.vless,
          host: '0.0.0.0',
          port: 1,
          subscriptionId: 'sub-1',
        );

    test('never reaches the server list', () async {
      // The filter lives on `nodesProvider`, which is the one place the whole
      // app reads the list from — so this also keeps it out of the Auto
      // group, out of the generated document, and out of the row the connect
      // button falls back to.
      final harness = CommyTestHarness(
        nodes: <ProxyNode>[notice(), testNode()],
      );
      addTearDown(harness.dispose);
      final container = ProviderContainer(overrides: harness.overrides());
      addTearDown(container.dispose);
      container.listen(nodesProvider, (_, __) {});

      final listed = await container.read(nodesProvider.future);

      expect(listed.map((node) => node.id), <String>['node-1']);
    });

    test('the connect button does not fall back to it', () async {
      // The failure this closes: one entry imported, nothing selected, and
      // the large control on the screen dialling `0.0.0.0`.
      final harness = CommyTestHarness(nodes: <ProxyNode>[notice()]);
      addTearDown(harness.dispose);
      final container = ProviderContainer(overrides: harness.overrides());
      addTearDown(container.dispose);
      container
        ..listen(nodesProvider, (_, __) {})
        ..listen(coreStatusProvider, (_, __) {});
      await container.read(nodesProvider.future);
      await container.read(selectedNodeIdProvider.future);

      final acted =
          await container.read(tunnelControllerProvider.notifier).toggle();

      // False, not "connected to nothing": there is no server, so the caller
      // sends the user to the import sheet.
      expect(acted, isFalse);
      expect(harness.core.isRunning, isFalse);
    });

    test('what the panel said is kept, under its subscription', () async {
      final harness = CommyTestHarness(
        nodes: <ProxyNode>[notice(name: 'Device limit reached')],
      );
      addTearDown(harness.dispose);
      final container = ProviderContainer(overrides: harness.overrides());
      addTearDown(container.dispose);
      container.listen(storedRowsProvider, (_, __) {});
      await container.read(storedRowsProvider.future);

      expect(
        container.read(panelNoticesProvider),
        <String, List<String>>{
          'sub-1': <String>['Device limit reached'],
        },
      );
    });
  });

  group('the log after a connect', () {
    /// Silent: the default sink writes to the platform log viewer, which in a
    /// test run is just noise.
    AppLogger silentLogger() => AppLogger(
          sink: (_) {},
          clock: () => CommyTestHarness.now,
        );

    test('names the server the tunnel was pointed at', () async {
      // "connect requested" on its own answered none of the questions a
      // failed connect raises: which of the user's servers, over what, at
      // what address. The owner reading that log had nothing to act on.
      final logger = silentLogger();
      addTearDown(logger.dispose);
      final harness = CommyTestHarness(nodes: <ProxyNode>[testNode()]);
      addTearDown(harness.dispose);
      final container = ProviderContainer(
        overrides: harness.overrides(
          extra: <Override>[appLoggerProvider.overrideWithValue(logger)],
        ),
      );
      addTearDown(container.dispose);
      container
        ..listen(nodesProvider, (_, __) {})
        ..listen(coreStatusProvider, (_, __) {});
      await container.read(nodesProvider.future);
      await container.read(selectedNodeIdProvider.future);

      await container.read(tunnelControllerProvider.notifier).connect();

      final connectLine = logger.buffer
          .map((line) => line.message)
          .firstWhere((message) => message.startsWith('connect requested'));
      expect(connectLine, contains('Amsterdam 03'));
      expect(connectLine, contains('vless'));
      expect(connectLine, contains('nl-03.example.net:443'));
    });

    test('never writes the credential that gets the tunnel up', () async {
      // Rule R3 from the other side: the line above is worth having only if
      // widening it did not put the uuid next to the address.
      final logger = silentLogger();
      addTearDown(logger.dispose);
      final harness = CommyTestHarness(nodes: <ProxyNode>[testNode()]);
      addTearDown(harness.dispose);
      final container = ProviderContainer(
        overrides: harness.overrides(
          extra: <Override>[appLoggerProvider.overrideWithValue(logger)],
        ),
      );
      addTearDown(container.dispose);
      container
        ..listen(nodesProvider, (_, __) {})
        ..listen(coreStatusProvider, (_, __) {});
      await container.read(nodesProvider.future);
      await container.read(selectedNodeIdProvider.future);

      await container.read(tunnelControllerProvider.notifier).connect();

      for (final line in logger.buffer) {
        expect(
          line.message,
          isNot(contains('11111111-2222-3333-4444-555555555555')),
        );
      }
    });
  });

  group('autoConnect', () {
    test('on, the tunnel comes up with nobody touching the button', () async {
      final harness = CommyTestHarness(
        nodes: <ProxyNode>[testNode()],
        settings: const AppSettings(autoConnect: true),
      );
      addTearDown(harness.dispose);
      await harness.settingsRepository.writeSelectedNodeId('node-1');

      final container = ProviderContainer(overrides: harness.overrides());
      addTearDown(container.dispose);

      await container.read(selectedNodeIdProvider.future);
      container.listen(autoConnectProvider, (_, __) {});
      await pumpEventQueue();

      expect(harness.core.isRunning, isTrue);
    });

    test('on, a selection that is no longer a server lands on the first one',
        () async {
      // Its subscription was deleted since the last launch. Autoconnect used
      // to pass the stored id straight through and fail the launch.
      final harness = CommyTestHarness(
        nodes: <ProxyNode>[testNode()],
        settings: const AppSettings(autoConnect: true),
      );
      addTearDown(harness.dispose);
      await harness.settingsRepository.writeSelectedNodeId('gone');

      final container = ProviderContainer(overrides: harness.overrides());
      addTearDown(container.dispose);

      await container.read(selectedNodeIdProvider.future);
      container.listen(autoConnectProvider, (_, __) {});
      for (var tries = 0; tries < 50 && !harness.core.isRunning; tries++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(harness.core.isRunning, isTrue);
      expect(container.read(tunnelControllerProvider).failure, isNull);
      expect(harness.settingsRepository.selectedNodeId, 'node-1');
    });

    test('off, nothing starts on its own', () async {
      final harness = CommyTestHarness(nodes: <ProxyNode>[testNode()]);
      addTearDown(harness.dispose);
      await harness.settingsRepository.writeSelectedNodeId('node-1');

      final container = ProviderContainer(overrides: harness.overrides());
      addTearDown(container.dispose);

      await container.read(selectedNodeIdProvider.future);
      container.listen(autoConnectProvider, (_, __) {});
      await pumpEventQueue();

      expect(harness.core.isRunning, isFalse);
    });

    test('enabling it later does not connect mid-session', () async {
      // "Автоподключение при запуске" is what the row says. Reacting to the
      // switch itself would make it mean something else.
      final harness = CommyTestHarness(nodes: <ProxyNode>[testNode()]);
      addTearDown(harness.dispose);
      await harness.settingsRepository.writeSelectedNodeId('node-1');

      final container = ProviderContainer(overrides: harness.overrides());
      addTearDown(container.dispose);

      await container.read(selectedNodeIdProvider.future);
      container.listen(autoConnectProvider, (_, __) {});
      await pumpEventQueue();

      await harness.settingsRepository.write(
        const AppSettings(autoConnect: true),
      );
      await pumpEventQueue();

      expect(harness.core.isRunning, isFalse);
    });
  });

  group('live reload', () {
    late CommyTestHarness harness;
    late ProviderContainer container;

    /// Past the settle window, with room for the fake core to restart.
    const settled = Duration(milliseconds: 600);

    setUp(() async {
      harness = CommyTestHarness(nodes: <ProxyNode>[testNode()]);
      await harness.settingsRepository.writeSelectedNodeId('node-1');
      container = ProviderContainer(overrides: harness.overrides())
        ..listen(liveReloadProvider, (_, __) {});
      await container.read(selectedNodeIdProvider.future);
      await container.read(routingPolicyProvider.future);
      await container.read(settingsProvider.future);
      await pumpEventQueue();
    });

    tearDown(() async {
      container.dispose();
      await harness.dispose();
    });

    Future<void> connectAndSettle() async {
      await container.read(tunnelControllerProvider.notifier).connect();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await pumpEventQueue();
      expect(harness.core.isRunning, isTrue);
    }

    test('a routing edit reaches the running core without a reconnect',
        () async {
      await connectAndSettle();
      final before = harness.core.lastConfig;

      await harness.routingRepository.write(
        RoutingPolicy.defaults.copyWith(blockAds: true),
      );
      await Future<void>.delayed(settled);
      await pumpEventQueue();

      expect(harness.core.lastConfig, isNot(same(before)));
      expect(harness.core.startCalls, 1, reason: 'reload, not restart');
      expect(harness.core.stopCalls, 0);
      expect(harness.core.isRunning, isTrue);
      expect(
        container.read(tunnelControllerProvider).notice,
        const TunnelNotice(TunnelNoticeKind.reloaded),
      );
    });

    test('a theme change is not a reason to restart the core', () async {
      await connectAndSettle();
      final before = harness.core.lastConfig;

      await harness.settingsRepository.write(
        AppSettings.defaults.copyWith(themeMode: AppThemeMode.dark),
      );
      await Future<void>.delayed(settled);
      await pumpEventQueue();

      expect(harness.core.lastConfig, same(before));
    });

    test('a setting the builder reads restarts the core', () async {
      await connectAndSettle();
      final before = harness.core.lastConfig;

      await harness.settingsRepository.write(
        AppSettings.defaults.copyWith(allowLan: true),
      );
      await Future<void>.delayed(settled);
      await pumpEventQueue();

      expect(harness.core.lastConfig, isNot(same(before)));
    });

    test('with the tunnel down, nothing is sent anywhere', () async {
      await harness.routingRepository.write(
        RoutingPolicy.defaults.copyWith(blockAds: true),
      );
      await Future<void>.delayed(settled);
      await pumpEventQueue();

      expect(harness.core.lastConfig, isNull);
      expect(harness.core.isRunning, isFalse);
    });

    test('a burst of edits costs one reload', () async {
      await connectAndSettle();
      final restarts = <TunnelStatus>[];
      final watching = harness.core.status.listen((status) {
        if (status is TunnelStarting) {
          restarts.add(status);
        }
      });
      addTearDown(watching.cancel);

      await harness.routingRepository.write(
        RoutingPolicy.defaults.copyWith(blockAds: true),
      );
      await harness.routingRepository.write(
        RoutingPolicy.defaults.copyWith(blockAds: true, bypassLan: false),
      );
      await harness.settingsRepository.write(
        AppSettings.defaults.copyWith(allowLan: true),
      );
      await Future<void>.delayed(settled);
      await pumpEventQueue();

      expect(restarts, hasLength(1));
    });
  });

  group('the IP check, exception E-1', () {
    const answer = IpCheckResult(ip: '203.0.113.7', country: 'NL');
    final endpoint = Uri.parse('https://ip.example/json');
    late CommyTestHarness harness;
    late ProviderContainer container;
    late _RecordingProbe probe;

    Future<void> connectWith(AppSettings settings) async {
      harness = CommyTestHarness(
        nodes: <ProxyNode>[testNode()],
        settings: settings,
      );
      addTearDown(harness.dispose);
      await harness.settingsRepository.writeSelectedNodeId('node-1');
      probe = _RecordingProbe(answer);
      container = ProviderContainer(
        overrides: harness.overrides(
          extra: <Override>[ipCheckProbeProvider.overrideWithValue(probe)],
        ),
      );
      addTearDown(container.dispose);
      await container.read(selectedNodeIdProvider.future);
      // `check()` resolves the selection against the stored list, and the
      // list only loads while somebody is listening.
      container.listen(nodesProvider, (_, __) {});
      await pumpEventQueue();
      await container.read(tunnelControllerProvider.notifier).connect();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await pumpEventQueue();
      expect(harness.core.isRunning, isTrue);
    }

    TunnelNotice? notice() => container.read(tunnelControllerProvider).notice;

    test('the button asks the configured endpoint and shows the answer',
        () async {
      await connectWith(AppSettings(ipCheckUrl: endpoint.toString()));

      await container
          .read(tunnelControllerProvider.notifier)
          .check(includeIp: true);
      await pumpEventQueue();

      expect(probe.endpoints, <Uri>[endpoint]);
      expect(notice()?.kind, TunnelNoticeKind.checkPassed);
      expect(notice()?.name, answer.label);
    });

    test('the automatic probe after a connect never asks', () async {
      // docs/09: E-1 fires by button press only. `autoCheckProvider` calls
      // `check()` without the flag, and this pins that the flag is what
      // decides.
      await connectWith(AppSettings(ipCheckUrl: endpoint.toString()));

      await container.read(tunnelControllerProvider.notifier).check();
      await pumpEventQueue();

      expect(probe.endpoints, isEmpty);
      expect(notice()?.kind, TunnelNoticeKind.checkPassed);
      expect(notice()?.name, isNull);
    });

    test('off, the button asks nobody', () async {
      await connectWith(AppSettings.defaults);

      await container
          .read(tunnelControllerProvider.notifier)
          .check(includeIp: true);
      await pumpEventQueue();

      expect(probe.endpoints, isEmpty);
      expect(notice()?.kind, TunnelNoticeKind.checkPassed);
      expect(notice()?.name, isNull);
    });

    test('an endpoint that does not answer is said out loud', () async {
      await connectWith(AppSettings(ipCheckUrl: endpoint.toString()));
      probe.answers = false;

      await container
          .read(tunnelControllerProvider.notifier)
          .check(includeIp: true);
      await pumpEventQueue();

      expect(notice()?.kind, TunnelNoticeKind.ipCheckFailed);
      expect(notice()?.milliseconds, isNotNull);
    });
  });

  group('startOnBoot', () {
    test('on, the setting is written and the boot receiver hears about it',
        () async {
      final harness = CommyTestHarness();
      addTearDown(harness.dispose);
      final system = _RecordingSystemSettings();

      final container = ProviderContainer(
        overrides: harness.overrides(
          extra: <Override>[systemSettingsProvider.overrideWithValue(system)],
        ),
      );
      addTearDown(container.dispose);

      await container
          .read(settingsControllerProvider.notifier)
          .setStartOnBoot(enabled: true);

      final stored = await harness.settingsRepository.read();
      expect(stored.valueOrNull?.startOnBoot, isTrue);
      expect(system.startOnBoot, <bool>[true]);
    });

    test('at launch, the receiver is brought in line with the stored setting',
        () async {
      // A reinstall or a restored backup can leave the two apart. The switch
      // is the truth; the receiver follows it.
      final harness = CommyTestHarness(
        settings: const AppSettings(startOnBoot: true),
      );
      addTearDown(harness.dispose);
      final system = _RecordingSystemSettings();

      final container = ProviderContainer(
        overrides: harness.overrides(
          extra: <Override>[systemSettingsProvider.overrideWithValue(system)],
        ),
      );
      addTearDown(container.dispose);

      container.listen(startOnBootSyncProvider, (_, __) {});
      await pumpEventQueue();

      expect(system.startOnBoot, <bool>[true]);
    });
  });

  group('the log pump', () {
    /// Silent: the default sink writes to the platform log viewer, which in a
    /// test run is just noise.
    AppLogger silentLogger() => AppLogger(
          sink: (_) {},
          clock: () => CommyTestHarness.now,
        );

    Future<List<String>> messages(LogRepository repository) async {
      final lines = (await repository.read()).valueOrNull!;
      return lines.map((line) => line.message).toList();
    }

    test(
        'lines written before the pump attaches reach the repository, once, '
        'in order', () async {
      final logger = silentLogger();
      addTearDown(logger.dispose);
      // What `main()` and `CoreClientFactory` write: before any provider
      // exists, and before anything could be listening.
      logger
        ..warn('database file is not encrypted', tag: 'boot')
        ..info('running on the fake core', tag: FakeCoreClient.logTag);
      final harness = CommyTestHarness();
      addTearDown(harness.dispose);

      final container = ProviderContainer(
        overrides: harness.overrides(
          extra: <Override>[appLoggerProvider.overrideWithValue(logger)],
        ),
      );
      addTearDown(container.dispose);
      container.listen(logPumpProvider, (_, __) {});
      await pumpEventQueue();
      logger.info('after attach');
      await pumpEventQueue();

      expect(await messages(harness.logRepository), <String>[
        'database file is not encrypted',
        'running on the fake core',
        'after attach',
      ]);
    });

    test('an empty ring appends nothing', () async {
      final logger = silentLogger();
      addTearDown(logger.dispose);
      final harness = CommyTestHarness();
      addTearDown(harness.dispose);

      final container = ProviderContainer(
        overrides: harness.overrides(
          extra: <Override>[appLoggerProvider.overrideWithValue(logger)],
        ),
      );
      addTearDown(container.dispose);
      container.listen(logPumpProvider, (_, __) {});
      await pumpEventQueue();

      expect(harness.logRepository.length, 0);
    });

    test('a fake core line is recorded once, not once per feed', () async {
      // On desktop the factory hands the fake the app's logger. The pump
      // follows both the logger and the core's log stream, so a fake that
      // wrote its synthetic core lines to both would show every one twice.
      final logger = silentLogger();
      addTearDown(logger.dispose);
      final core = FakeCoreClient(
        logger: logger,
        startDelay: const Duration(milliseconds: 10),
        checkDelay: const Duration(milliseconds: 10),
        tick: const Duration(milliseconds: 50),
      );
      addTearDown(core.dispose);
      final repository = RingBufferLogRepository();
      addTearDown(repository.dispose);
      // Built by hand: `harness.overrides()` already pins the core, and
      // Riverpod refuses the same provider twice.
      final container = ProviderContainer(
        overrides: <Override>[
          coreClientProvider.overrideWithValue(core),
          appLoggerProvider.overrideWithValue(logger),
          logRepositoryProvider.overrideWithValue(repository),
        ],
      );
      addTearDown(container.dispose);
      container.listen(logPumpProvider, (_, __) {});
      await pumpEventQueue();

      // Waited for on the core's own stream rather than on the clock: the two
      // start lines come out of chained timers, and a fixed sleep long enough
      // on this machine is a flake on a loaded runner. `logs` is broadcast, so
      // this second subscription costs the pump nothing, and the repository
      // has already recorded both lines by the time it completes — `append`
      // mutates the buffer before its first await.
      final firstTwo = core.logs.take(2).toList().timeout(
            const Duration(seconds: 2),
          );

      await core.start(const CoreConfig(<String, Object?>{}));
      await firstTwo;
      await pumpEventQueue();

      final seen = await messages(repository);
      expect(seen.take(2), <String>[
        'inbound/tun: started at 172.19.0.1/30',
        'reachability confirmed',
      ]);
      for (var index = 1; index < seen.length; index++) {
        expect(seen[index], isNot(seen[index - 1]));
      }
    });
  });
}

/// An `IpCheckProbe` that remembers every endpoint it was pointed at.
class _RecordingProbe implements IpCheckProbe {
  _RecordingProbe(this.answer);

  /// What a successful probe reports.
  final IpCheckResult answer;

  /// Whether the endpoint answers at all.
  bool answers = true;

  /// Every endpoint asked, in order.
  final List<Uri> endpoints = <Uri>[];

  @override
  Future<Result<IpCheckResult, CommyFailure>> probe(Uri endpoint) async {
    endpoints.add(endpoint);
    if (!answers) {
      return const Err<IpCheckResult, CommyFailure>(
        ConfigInvalidFailure('no answer'),
      );
    }
    return Ok<IpCheckResult, CommyFailure>(answer);
  }
}

/// A `SystemSettings` that remembers what it was asked instead of calling
/// into a platform that is not there.
class _RecordingSystemSettings extends SystemSettings {
  _RecordingSystemSettings();

  /// Every value handed to [setStartOnBoot], in order.
  final List<bool> startOnBoot = <bool>[];

  @override
  Future<bool> setStartOnBoot({required bool enabled}) async {
    startOnBoot.add(enabled);
    return true;
  }

  /// Answers what a device would, without a channel.
  ///
  /// The real one invokes a method channel, and awaiting that inside a
  /// widget test never completes — the reply arrives on a queue the test's
  /// fake clock does not drive.
  @override
  Future<DeviceDescription?> deviceInfo() async =>
      const DeviceDescription(os: 'Android', osVersion: '16');
}

/// A core whose reachability probe answers only when the test says so.
///
/// `FakeCoreClient.urlTest` returns immediately, which makes the transient
/// `checking` state impossible to observe without a race.
class _GatedProbeCore extends FakeCoreClient {
  _GatedProbeCore()
      : super(
          startDelay: const Duration(milliseconds: 10),
          stopDelay: const Duration(milliseconds: 10),
        );

  final Completer<Duration?> _gate = Completer<Duration?>();

  /// Lets the pending probe finish with [value].
  void answer(Duration? value) => _gate.complete(value);

  @override
  Future<Duration?> urlTest(String tag, Uri probe) => _gate.future;
}
