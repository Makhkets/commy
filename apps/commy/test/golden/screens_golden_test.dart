import 'dart:io';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/screens/diagnosis/diagnosis_sheet.dart';
import 'package:commy/src/screens/diagnostics/config_screen.dart';
import 'package:commy/src/screens/diagnostics/config_viewer.dart';
import 'package:commy/src/screens/diagnostics/connection_sheet.dart';
import 'package:commy/src/screens/diagnostics/connections_screen.dart';
import 'package:commy/src/screens/diagnostics/logs_screen.dart';
import 'package:commy/src/screens/diagnostics/stats_screen.dart';
import 'package:commy/src/screens/home/home_screen.dart';
import 'package:commy/src/screens/home/widgets/node_picker_sheet.dart';
import 'package:commy/src/screens/home/widgets/user_agent_sheet.dart';
import 'package:commy/src/screens/import/import_result_panel.dart';
import 'package:commy/src/screens/import/qr_scan_sheet.dart';
import 'package:commy/src/screens/settings/about_screen.dart';
import 'package:commy/src/screens/settings/backup_password_sheet.dart';
import 'package:commy/src/screens/settings/lan_access_sheet.dart';
import 'package:commy/src/screens/settings/routing_screen.dart';
import 'package:commy/src/screens/settings/rule_sets_screen.dart';
import 'package:commy/src/screens/settings/service_address_sheet.dart';
import 'package:commy/src/screens/settings/settings_screen.dart';
import 'package:commy/src/state/import_controller.dart';
import 'package:commy/src/state/measurement_controller.dart';
import 'package:commy/src/state/measurement_report.dart';
import 'package:commy/src/state/tunnel_controller.dart';
import 'package:commy/src/widgets/notice_host.dart';
import 'package:commy/src/widgets/toast_messenger.dart';
import 'package:commy_config/commy_config.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../support/commy_fonts.dart';
import '../support/commy_test_app.dart';
import '../support/connection_fixtures.dart';
import '../support/fake_scanner.dart';
import '../support/xray_fixture.dart';

/// A photograph of each screen, in both themes.
///
/// The design system has had goldens since it existed; the application had
/// none, and it is the application that assembles those components into
/// something a person looks at. A widget test says the row is there. Only a
/// picture says the row is legible, that light is still a derivation of dark
/// rather than an approximation of it, and that the hero area has not walked
/// off the bottom of a phone.
///
/// The screens are the shipping ones, pumped through the shipping providers on
/// [CommyTestHarness] — the same fakes every other test in this package uses —
/// so a golden moves when the app changes, not when a mock does. Everything
/// they show is pinned: the clock is a constant, the traffic sample is a
/// literal, and no case reads `DateTime.now()`.
///
/// To refresh after a deliberate UI change, on Linux:
///
/// ```bash
/// cd apps/commy && flutter test --update-goldens --tags golden
/// ```
///
/// and look at the diff before committing it. See
/// `.github/workflows/goldens.yml` for the same thing on CI.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCommyFonts);

  final nodes = <ProxyNode>[
    testNode(id: 'sub-1-1', subscriptionId: 'sub-1'),
    testNode(
      id: 'sub-1-2',
      name: 'Frankfurt 01',
      countryCode: 'DE',
      subscriptionId: 'sub-1',
      latency: const Duration(milliseconds: 62),
    ),
    testNode(
      id: 'sub-1-3',
      name: 'Warsaw 10',
      countryCode: 'PL',
      subscriptionId: 'sub-1',
      latency: const Duration(milliseconds: 91),
    ),
  ];

  final subscription = Subscription(
    id: 'sub-1',
    name: 'My panel',
    url: Uri.parse('https://panel.example.net/sub/token'),
    announcement: 'id: example · support @example',
    lastUpdatedAt: CommyTestHarness.now.subtract(const Duration(hours: 2)),
    autoUpdate: true,
    updateIntervalHours: 1,
    userInfo: SubscriptionUserInfo(
      upload: 120 * 1024 * 1024 * 1024,
      download: 1000 * 1024 * 1024 * 1024,
      total: 2000 * 1024 * 1024 * 1024,
      expire: CommyTestHarness.now.add(const Duration(days: 18)),
    ),
  );

  // The fake core only produces samples while it runs, and a hero area of
  // zeroes says nothing about what a connected screen looks like.
  final liveTraffic = trafficProvider.overrideWith(
    (ref) => Stream<TrafficSample>.value(
      TrafficSample(
        uplink: 384 * 1024,
        downlink: 3 * 1024 * 1024,
        uplinkTotal: 214 * 1024 * 1024,
        downlinkTotal: 3 * 1024 * 1024 * 1024,
        at: CommyTestHarness.now,
      ),
    ),
  );

  final anchor = CommyTestHarness.now;
  const mib = 1024 * 1024;
  final days = [
    for (final (ago, received) in [
      (6, 480),
      (5, 2530),
      (4, 1540),
      (2, 620),
      (1, 3930),
      (0, 3250),
    ])
      TrafficDay(
        day: DateTime(anchor.year, anchor.month, anchor.day - ago),
        scope: TrafficDay.allScope,
        upBytes: received * mib ~/ 8,
        downBytes: received * mib,
      ),
  ];
  final stream = trafficProvider.overrideWith(
    (ref) => Stream.fromIterable([
      for (var index = 0; index <= 60; index++)
        TrafficSample(
          at: anchor.subtract(Duration(seconds: 60 - index)),
          uplink: 384 * 1024,
          downlink: (index ~/ 8 % 4 + 1) * mib + (index * 73 % 13) * mib ~/ 20,
          uplinkTotal: 214 * mib,
          downlinkTotal: 3072 * mib,
        ),
    ]),
  );
  screenGolden(
    'stats_live',
    screen: const StatsScreen(),
    harness: () => CommyTestHarness(trafficDays: days),
    status: TunnelStatus.connected(
      since: anchor.subtract(const Duration(minutes: 42)),
      nodeId: 'sub-1-1',
    ),
    extra: [stream],
  );
  screenGolden(
    'stats_day',
    screen: const StatsScreen(),
    harness: () => CommyTestHarness(trafficDays: days),
    status: const TunnelStatus.idle(),
    act: (tester) async {
      await tester.tap(find.byKey(ValueKey(days[1].day)));
      await settle(tester);
    },
  );

  screenGolden(
    'connections',
    screen: const ConnectionsScreen(),
    act: settle,
    status: TunnelStatus.connected(since: anchor, nodeId: 'sub-1-1'),
    extra: [
      connectionsProvider.overrideWith(
        (_) => Stream.value(connectionFixtures()),
      ),
    ],
  );
  final captured = DateTime(2026, 8, 4, 12);
  final capturedFlow = connectionFixtures().first.copyWith(
        rule: 'domain_suffix=example.org && network=udp',
        start: captured.subtract(const Duration(minutes: 2, seconds: 12)),
      );
  for (final name in [
    'connection_details',
    'connection_confirm',
    'connection_ended',
  ]) {
    final confirm = name == 'connection_confirm';
    screenGolden(
      name,
      size: const Size(390, 720),
      includeOverlay: confirm,
      status: TunnelStatus.connected(since: anchor, nodeId: 'sub-1-1'),
      extra: [
        connectionsProvider.overrideWith(
          (_) => Stream.value([if (name != 'connection_ended') capturedFlow]),
        ),
      ],
      screen: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: CommySheetSurface(
            title: Translations().diagnostics.connectionTitle,
            child: ConnectionSheet(
              connection: capturedFlow,
              captured: captured,
            ),
          ),
        ),
      ),
      act: confirm
          ? (tester) async {
              await tester
                  .tap(find.text(Translations().diagnostics.connectionEnd));
              await tester.pumpAndSettle();
            }
          : null,
    );
  }

  screenGolden(
    'home_first_run',
    screen: const HomeScreen(),
    status: const TunnelStatus.idle(),
  );

  screenGolden(
    'home_connected',
    screen: const HomeScreen(),
    harness: () => CommyTestHarness(
      nodes: nodes,
      subscriptions: <Subscription>[subscription],
    ),
    seed: (harness) =>
        harness.settingsRepository.writeSelectedNodeId('sub-1-1'),
    status: TunnelStatus.connected(
      since: CommyTestHarness.now.subtract(const Duration(minutes: 42)),
      nodeId: 'sub-1-1',
    ),
    extra: <Override>[liveTraffic],
  );

  screenGolden(
    'lan_sharing',
    screen: const HomeScreen(),
    harness: () => CommyTestHarness(
      nodes: nodes,
      subscriptions: <Subscription>[subscription],
      settings: const AppSettings(allowLan: true, mixedPort: 8088),
    ),
    seed: (harness) =>
        harness.settingsRepository.writeSelectedNodeId('sub-1-1'),
    status: TunnelStatus.connected(
      since: CommyTestHarness.now.subtract(const Duration(minutes: 42)),
      nodeId: 'sub-1-1',
      listener: (port: 8088, shared: true),
    ),
    extra: <Override>[liveTraffic],
  );

  screenGolden(
    'lan_refused',
    screen: const HomeScreen(),
    harness: () => CommyTestHarness(
      nodes: nodes,
      subscriptions: <Subscription>[subscription],
    ),
    seed: (harness) =>
        harness.settingsRepository.writeSelectedNodeId('sub-1-1'),
    status: TunnelStatus.connected(
      since: CommyTestHarness.now.subtract(const Duration(minutes: 42)),
      nodeId: 'sub-1-1',
      listener: (port: 8088, shared: true),
    ),
    extra: <Override>[
      liveTraffic,
      tunnelControllerProvider.overrideWith(
        () => _PinnedTunnel(
          const TunnelActionState(
            failure: ConfigInvalidFailure('Port unavailable'),
            configRefused: true,
          ),
        ),
      ),
    ],
  );

  // Only the window above the keyboard is photographed. The Android 16
  // landscape keyboard occupies the other 285 logical pixels.
  screenGolden(
    'home_landscape_search',
    size: const Size(914, 126),
    screen: const ClipRect(
      child: OverflowBox(
        alignment: Alignment.topCenter,
        minHeight: 411,
        maxHeight: 411,
        child: MediaQuery(
          data: MediaQueryData(
            size: Size(914, 411),
            viewInsets: EdgeInsets.only(bottom: 285),
            textScaler: TextScaler.linear(2),
            disableAnimations: true,
          ),
          child: HomeScreen(),
        ),
      ),
    ),
    harness: () => CommyTestHarness(
      nodes: nodes,
      subscriptions: [subscription],
    ),
    status: const TunnelStatus.idle(),
    act: (tester) async {
      await tester.enterText(find.byType(SearchField), 'Amsterdam');
      await settle(tester);
    },
  );

  screenGolden(
    'home_favorites',
    screen: const HomeScreen(),
    harness: () => CommyTestHarness(
      nodes: [
        nodes.first.copyWith(isFavorite: true),
        nodes[1],
        nodes.last.copyWith(isFavorite: true),
      ],
      subscriptions: [subscription.copyWith(isCollapsed: true)],
    ),
    seed: (harness) =>
        harness.settingsRepository.writeSelectedNodeId('sub-1-2'),
    status: const TunnelStatus.idle(),
    act: (tester) async {
      await tester.tap(find.byIcon(CommyIcons.search));
      await settle(tester);
      await tester.tap(find.byIcon(CommyIcons.favorite).first);
      await settle(tester);
      FocusManager.instance.primaryFocus?.unfocus();
    },
  );

  screenGolden(
    'import_xray_members',
    size: const Size(390, 320),
    screen: const Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: CommySheetSurface(child: ImportResultPanel()),
      ),
    ),
    act: (tester) async {
      final scope = ProviderScope.containerOf(
        tester.element(find.byType(ImportResultPanel)),
        listen: false,
      );
      await scope
          .read(importControllerProvider.notifier)
          .importText(xrayWithBalancer);
      await settle(tester);
      expect(scope.read(importControllerProvider).succeeded, isTrue);
    },
  );

  for (final allServers in [false, true]) {
    screenGolden(
      allServers ? 'notification_servers' : 'server_picker',
      screen: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: CommySheetSurface(
            child: NodePickerSheet(everyServer: allServers),
          ),
        ),
      ),
      harness: () => CommyTestHarness(
        nodes: [
          nodes.first.copyWith(isFavorite: true),
          ...nodes.skip(1),
          testNode(id: 'another', name: 'Berlin West', countryCode: 'DE'),
        ],
        subscriptions: [subscription],
      ),
      seed: (harness) =>
          harness.settingsRepository.writeSelectedNodeId('sub-1-1'),
      status: const TunnelStatus.idle(),
    );
  }

  screenGolden(
    'home_connected_desktop',
    size: const Size(1440, 900),
    screen: const HomeScreen(),
    harness: () => CommyTestHarness(
      nodes: nodes,
      subscriptions: <Subscription>[subscription],
    ),
    seed: (harness) =>
        harness.settingsRepository.writeSelectedNodeId('sub-1-1'),
    status: TunnelStatus.connected(
      since: CommyTestHarness.now.subtract(const Duration(minutes: 42)),
      nodeId: 'sub-1-1',
    ),
    extra: <Override>[liveTraffic],
  );

  // The route at rest: dashed legs, the chosen server at the middle stop,
  // and the one action of the screen in the action fill (docs/04 §8).
  screenGolden(
    'home_idle',
    screen: const HomeScreen(),
    harness: () => CommyTestHarness(
      nodes: nodes,
      subscriptions: <Subscription>[subscription],
    ),
    // A first import previews exactly what Connect will choose.
    status: const TunnelStatus.idle(),
  );

  screenGolden(
    'home_blocked',
    screen: const HomeScreen(),
    harness: () => CommyTestHarness(
      nodes: nodes,
      subscriptions: <Subscription>[subscription],
    ),
    seed: (harness) =>
        harness.settingsRepository.writeSelectedNodeId('sub-1-1'),
    status: const TunnelStatus.idle(isBlocking: true),
  );

  // The route broken on the way to the server: the cross on the server's
  // stop, the leg to it in the error fill, the banner with its ways out.
  screenGolden(
    'home_error',
    screen: const HomeScreen(),
    harness: () => CommyTestHarness(
      nodes: nodes,
      subscriptions: <Subscription>[subscription],
    ),
    seed: (harness) =>
        harness.settingsRepository.writeSelectedNodeId('sub-1-1'),
    status: const TunnelStatus.error(CoreCrashedFailure('core exited')),
  );

  screenGolden(
    'home_interrupted',
    screen: const HomeScreen(),
    harness: () => CommyTestHarness(
      nodes: nodes,
      subscriptions: <Subscription>[subscription],
    ),
    seed: (harness) =>
        harness.settingsRepository.writeSelectedNodeId('sub-1-1'),
    status: const TunnelStatus.error(
      CoreCrashedFailure('core exited'),
      isBlocking: true,
    ),
  );

  // While the core comes up, with motion reduced: the first leg is half
  // drawn and still, the server's stop a ring in the transition hue.
  screenGolden(
    'home_connecting',
    screen: const HomeScreen(),
    harness: () => CommyTestHarness(
      nodes: nodes,
      subscriptions: <Subscription>[subscription],
    ),
    seed: (harness) =>
        harness.settingsRepository.writeSelectedNodeId('sub-1-1'),
    status: const TunnelStatus.starting(),
  );

  // A provider's signed move waiting for the user (ADR-0019): the question
  // sits at the top of the card, above the servers it may be about to
  // replace, with both addresses named.
  final pendingMove = SubscriptionRecovery(
    id: 'axm',
    key: 'ZZ-IjUywx42vyrjuILWOaydXicDWaFHOOeI9qM4Q6MY',
    seq: 3,
    name: 'AXM VPN',
    rendezvous: <Uri>[Uri.parse('https://commy.example.net/r/axm')],
    pending: PendingDomainChange(
      manifest: RecoveryManifest(
        id: 'axm',
        seq: 4,
        issuedAt: CommyTestHarness.now,
        origin: Uri.parse('https://sub.example.online'),
        key: 'ZZ-IjUywx42vyrjuILWOaydXicDWaFHOOeI9qM4Q6MY',
        name: 'AXM VPN',
      ),
      source: RecoverySource.rendezvous,
    ),
  );
  screenGolden(
    'home_domain_change',
    size: const Size(390, 1040),
    screen: const HomeScreen(),
    harness: () => CommyTestHarness(
      nodes: nodes,
      subscriptions: <Subscription>[
        subscription.copyWith(recovery: pendingMove),
      ],
    ),
    status: const TunnelStatus.idle(),
  );

  // The owner, 2026-09-24: results at the top, and a ping that answers. The
  // longest sentence a run produces — who answered, the best, the skipped —
  // over the list it measured: the toast has to clear the status area, stay
  // inside the gutters and leave the list readable around it. The list says
  // the same as the toast: Warsaw timed out, Helsinki is on UDP and was
  // left alone.
  final pinged = <ProxyNode>[
    nodes[0],
    nodes[1],
    nodes[2].copyWith(latency: null, lastCheckedAt: CommyTestHarness.now),
    const ProxyNode(
      id: 'sub-1-4',
      name: 'Helsinki 02',
      protocol: Protocol.hysteria2,
      host: 'fi-02.example.net',
      port: 443,
      countryCode: 'FI',
      subscriptionId: 'sub-1',
    ),
  ];
  screenGolden(
    'home_ping_toast',
    screen: const HomeScreen(),
    harness: () => CommyTestHarness(
      nodes: pinged,
      subscriptions: <Subscription>[subscription],
    ),
    seed: (harness) =>
        harness.settingsRepository.writeSelectedNodeId('sub-1-1'),
    status: const TunnelStatus.idle(),
    extra: <Override>[measurementProvider.overrideWith(_Reporting.new)],
    toast: (tester) async {
      final container = ProviderScope.containerOf(
        tester.element(find.byType(HomeScreen)),
      );
      (container.read(measurementProvider.notifier) as _Reporting).finish(
        MeasurementReport.of(
          <(ProxyNode, Duration?)>[
            for (final node in pinged.take(3)) (node, node.latency),
          ],
          skipped: 1,
        ),
      );
    },
  );

  screenGolden(
    'rule_sets',
    screen: const RuleSetsScreen(),
    harness: () => CommyTestHarness(
      ruleSets: <RuleSet>[
        RuleSet(
          tag: 'geoip-ru',
          sizeBytes: 2118246,
          updatedAt: CommyTestHarness.now.subtract(const Duration(days: 2)),
        ),
      ],
    ),
    seed: (harness) => harness.routingRepository.write(
      const RoutingPolicy(
        blockAds: true,
        rules: <RoutingRule>[
          RoutingRule(
            id: 'r1',
            matcher: 'geoip:ru,private',
            action: RuleAction.direct,
          ),
          RoutingRule(
            id: 'r2',
            matcher: 'geosite:ru',
            action: RuleAction.block,
            sortIndex: 1,
          ),
        ],
      ),
    ),
  );

  screenGolden(
    'routing',
    screen: const RoutingScreen(),
    seed: (harness) => harness.routingRepository.write(
      const RoutingPolicy(
        rules: <RoutingRule>[
          RoutingRule(
            id: 'r1',
            matcher: 'geosite:ru',
            action: RuleAction.direct,
          ),
          RoutingRule(
            id: 'r2',
            matcher: 'geoip:private',
            action: RuleAction.direct,
            sortIndex: 1,
          ),
          RoutingRule(
            id: 'r3',
            matcher: 'domain_suffix:ads.example',
            action: RuleAction.block,
            sortIndex: 2,
          ),
        ],
      ),
    ),
  );

  // Two profiles, the second in force: the chip row a person switches
  // "home" and "travel" with (D10).
  screenGolden(
    'routing_profiles',
    size: const Size(390, 420),
    screen: const RoutingScreen(),
    seed: (harness) => harness.routingRepository.writeProfiles(
      const RoutingProfiles(
        activeId: 'travel',
        profiles: <RoutingProfile>[
          RoutingProfile(
            id: 'home',
            name: 'Дома',
            policy: RoutingPolicy.defaults,
          ),
          RoutingProfile(
            id: 'travel',
            name: 'В поездке',
            policy: RoutingPolicy(mode: RoutingMode.global),
          ),
        ],
      ),
      live: const RoutingPolicy(mode: RoutingMode.global),
    ),
  );

  Future<void> seedLog(CommyTestHarness harness) async {
    const lines = <(LogLevel, String, String)>[
      (LogLevel.info, 'core', 'sing-box 1.13.21 started'),
      (LogLevel.info, 'tunnel', 'inbound/tun: started at 172.19.0.1/30'),
      (LogLevel.info, 'tunnel', 'reachability confirmed in 48 ms'),
      (LogLevel.warn, 'dns', 'exchange timed out, falling back'),
      (LogLevel.info, 'router', 'match[0] geosite:ru => direct'),
      (LogLevel.error, 'outbound', 'trojan[jp-01]: i/o timeout'),
    ];
    for (var index = 0; index < lines.length; index++) {
      final (level, tag, message) = lines[index];
      await harness.logRepository.append(
        LogLine(
          level: level,
          message: message,
          at: CommyTestHarness.now.add(Duration(seconds: index * 5)),
          tag: tag,
        ),
      );
    }
  }

  screenGolden(
    'logs',
    screen: const LogsScreen(),
    seed: seedLog,
  );

  screenGolden(
    'logs_compact',
    size: const Size(320, 420),
    screen: const LogsScreen(),
    seed: seedLog,
  );

  screenGolden(
    'logs_export',
    includeOverlay: true,
    screen: const LogsScreen(),
    seed: seedLog,
    act: (tester) async {
      final labels = Translations().diagnostics;
      await tester.tap(find.text(labels.export));
      await tester.pumpAndSettle();
      expect(find.text(labels.exportWarning.share), findsOneWidget);
    },
  );

  // Where "show the config" on a refused connect lands: the refused document
  // under the core's own complaint. The UUID is what the redaction has to
  // take out before the document reaches a screenshot.
  List<Override> refusedConfig() => <Override>[
        tunnelControllerProvider.overrideWith(
          () => _PinnedTunnel(
            const TunnelActionState(
              failure: ConfigInvalidFailure(
                'outbounds[0].tls.reality: public_key: '
                'illegal base64 data at input byte 42',
              ),
              rejectedConfig: CoreConfig(<String, Object?>{
                'log': <String, Object?>{'level': 'info'},
                'outbounds': <Object?>[
                  <String, Object?>{
                    'type': 'vless',
                    'tag': 'proxy',
                    'server': 'nl-03.example.net',
                    'server_port': 443,
                    'uuid': '11111111-2222-3333-4444-555555555555',
                    'tls': <String, Object?>{
                      'enabled': true,
                      'reality': <String, Object?>{
                        'enabled': true,
                        'public_key':
                            'xJ7bV3nQmR0cTfKzL2sYd8HqPwE1oUiA5gN6vB4r',
                      },
                    },
                  },
                ],
              }),
              configRefused: true,
            ),
          ),
        ),
      ];

  screenGolden(
    'config_refused',
    screen: const ConfigScreen(),
    status: const TunnelStatus.idle(),
    extra: refusedConfig(),
  );

  screenGolden(
    'config_addresses',
    screen: const ConfigScreen(),
    status: const TunnelStatus.idle(),
    extra: refusedConfig(),
    act: (tester) async {
      await tester.tap(find.byIcon(CommyIcons.show));
      await settle(tester);
    },
  );

  screenGolden(
    'config_find',
    screen: const ConfigScreen(),
    status: const TunnelStatus.idle(),
    extra: refusedConfig(),
    act: (tester) async {
      await tester.tap(find.byIcon(CommyIcons.search));
      await settle(tester);
      await tester.enterText(find.byType(SearchField), 'server');
      await settle(tester);
      await tester.tap(find.byIcon(CommyIcons.chevronDown));
      FocusManager.instance.primaryFocus?.unfocus();
    },
  );

  screenGolden(
    'config_large_find',
    screen: MediaQuery(
      data: const MediaQueryData(
        size: _phone,
        textScaler: TextScaler.linear(2),
        disableAnimations: true,
      ),
      child: ConfigViewer(
        text: [
          '{',
          '  "outbounds": [',
          for (var i = 1; i <= 500; i++) ...[
            '    {',
            '      "type": "vless",',
            '      "tag": "node-$i",',
            '      "server": "[server]"',
            '    },',
          ],
          '    {',
          '      "type": "direct"',
          '    }',
          '  ]',
          '}',
        ].join('\n'),
        onCopy: () {},
      ),
    ),
    status: const TunnelStatus.idle(),
    act: (tester) async {
      await tester.tap(find.byIcon(CommyIcons.search));
      await settle(tester);
      await tester.enterText(find.byType(SearchField), 'node-500');
      await settle(tester);
      FocusManager.instance.primaryFocus?.unfocus();
    },
  );

  // Taller than a phone on purpose: the silence panel is the middle of this
  // screen and the whole point of photographing it. The row that says ad
  // blocking is switched on with no list on disk is in the picture, and so
  // are the three ways of timing a server under "Ping".
  screenGolden(
    'settings',
    size: const Size(390, 2900),
    screen: const SettingsScreen(),
    harness: () => CommyTestHarness(
      settings: const AppSettings(ipCheckUrl: 'https://exit.example/ip'),
    ),
    seed: (harness) => harness.routingRepository.write(
      RoutingPolicy.defaults.copyWith(blockAds: true),
    ),
  );

  // The sheet that chooses a backup password: the warning above the fields
  // is the one sentence standing between a user and a backup nobody can
  // open, so it is photographed, not just asserted.
  final t = Translations();
  screenGolden(
    'settings_search',
    screen: const SettingsScreen(),
    act: (tester) async {
      await tester.tap(find.byIcon(CommyIcons.search));
      await settle(tester);
      await tester.enterText(
        find.byType(SearchField),
        t.settings.connection.title,
      );
      await settle(tester);
      FocusManager.instance.primaryFocus?.unfocus();
    },
  );
  screenGolden('about', screen: const AboutScreen());
  screenGolden(
    'ip_check_service',
    size: const Size(390, 560),
    screen: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: CommySheetSurface(
          title: t.settings.silence.editIpCheck,
          child: ServiceAddressSheet(
            current: 'https://exit.example/ip',
            onSave: (_) async => true,
          ),
        ),
      ),
    ),
  );
  screenGolden(
    'lan_access',
    size: const Size(390, 590),
    screen: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: CommySheetSurface(
          title: t.settings.connection.allowLan,
          child: LanAccessSheet(
            port: AppSettings.defaultMixedPort,
            grantAccess: true,
            canShare: (_) async => true,
            onSave: (_) async => true,
          ),
        ),
      ),
    ),
  );
  screenGolden(
    'rule_set_source',
    size: const Size(390, 560),
    screen: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: CommySheetSurface(
          title: t.ruleSets.source,
          child: ServiceAddressSheet.ruleSets(
            current: AppSettings.defaultRuleSetSource,
            onSave: (_) async => true,
          ),
        ),
      ),
    ),
  );
  screenGolden(
    'proxy_check_service',
    size: const Size(390, 560),
    screen: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: CommySheetSurface(
          title: t.settings.silence.probeHost,
          child: ServiceAddressSheet(
            service: ServiceEndpoint.latency,
            current: AppSettings.defaultLatencyProbeUrl,
            onSave: (_) async => true,
          ),
        ),
      ),
    ),
  );
  screenGolden(
    'backup_password',
    size: const Size(390, 560),
    screen: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: CommySheetSurface(
          title: t.settings.backup.password.exportTitle,
          child: BackupPasswordSheet(
            confirm: true,
            body: t.settings.backup.password.exportBody,
            submitLabel: t.settings.backup.password.save,
            onSubmit: (_) async => null,
          ),
        ),
      ),
    ),
  );

  // The subscription's User-Agent: the presets with the strings they send,
  // and the user's own one open under them — the row a subscription that a
  // panel will not serve is fixed from.
  screenGolden(
    'user_agent',
    size: const Size(390, 1100),
    screen: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: CommySheetSurface(
          title: t.subscription.userAgent.title,
          child: const UserAgentSheet(current: 'Happ/3.9.0'),
        ),
      ),
    ),
  );

  // "Why does it not connect?" answered: name, port and TLS fine, the
  // protocol refused — the verdict and what to do about it.
  screenGolden(
    'diagnosis',
    size: const Size(390, 640),
    screen: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: CommySheetSurface(
          title: t.diagnosis.title,
          child: DiagnosisSheet(node: nodes.first),
        ),
      ),
    ),
    harness: () {
      final host = CommyTestHarness(nodes: nodes);
      host.core.setLatency(SingBoxTags.forNode(nodes.first), null);
      return host;
    },
  );

  // Several codes in a row: the switch on, two codes collected, and the one
  // button that adds them — what an operator's leaflet of keys is scanned
  // with (docs/19-commy-cloud.md, §3.1). The camera is a fake that draws
  // nothing; the frame around it is what is being photographed.
  late FakeScanner scanner;
  late MobileScannerPlatform camera;
  setUp(() {
    camera = MobileScannerPlatform.instance;
    scanner = FakeScanner();
    MobileScannerPlatform.instance = scanner;
  });
  tearDown(() async {
    MobileScannerPlatform.instance = camera;
    MobileScannerController.resetPlatformSessionOwner();
    await scanner.close();
  });
  screenGolden(
    'qr_batch',
    size: const Size(390, 760),
    screen: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: CommySheetSurface(
          title: t.import.qr.title,
          child: const QrScanSheet(),
        ),
      ),
    ),
    act: (tester) async {
      await tester.tap(find.text(t.import.qr.batch));
      await tester.pump();
      scanner
        ..show('https://panel.example.net/sub/first')
        ..show('vless://11111111-2222-3333-4444-555555555555@a.example:443');
      await tester.pump();
    },
  );
}

/// A phone, in logical pixels. The design is drawn at this size.
const Size _phone = Size(390, 844);

/// How far down the system draws its status bar, for the toast golden.
const double _statusBar = 24;

/// The frame each golden photographs.
const ValueKey<String> _frame = ValueKey<String>('commy-golden-frame');

/// The two themes every golden is taken in.
enum _Theme {
  slate,
  dark,
  light;

  ThemeData get data => switch (this) {
        _Theme.dark => CommyTheme.dark,
        _Theme.light => CommyTheme.light,
        _Theme.slate => CommyTheme.slate,
      };
}

/// Registers one golden per theme for [screen].
///
/// [act], when given, does what a user would before the photograph — taps,
/// scanned codes — and the screen settles again after it.
///
/// [toast], when given, raises a toast once the screen has settled. The
/// frame then takes in the whole window instead of the route: toasts are
/// drawn above the navigator, where the app's `ToastHost` sits, and a frame
/// around the route would photograph the screen without them. `NoticeHost`
/// goes around the screen, as the app puts it around the navigator, so the
/// toast is worded by the code that words it in the app.
void screenGolden(
  String name, {
  required Widget screen,
  Size size = _phone,
  bool includeOverlay = false,
  CommyTestHarness Function() harness = CommyTestHarness.new,
  Future<void> Function(CommyTestHarness harness)? seed,
  TunnelStatus? status,
  List<Override> extra = const <Override>[],
  Future<void> Function(WidgetTester tester)? toast,
  Future<void> Function(WidgetTester tester)? act,
}) {
  for (final theme in _Theme.values) {
    testWidgets(
      '$name · ${theme.name}',
      (tester) async {
        final host = harness();
        addTearDown(host.dispose);
        await seed?.call(host);

        tester.view
          ..physicalSize = size
          ..devicePixelRatio = 1;
        // A status bar for the toast to clear. Only the toast sees it: the
        // screen gets its own `MediaQuery` below, padding and all zero, so
        // every other picture is as it was.
        if (toast != null) {
          tester.view.padding = const FakeViewPadding(top: _statusBar);
        }
        addTearDown(tester.view.reset);

        // Inside the app, not around it: `MaterialApp` installs its own
        // `MediaQuery` from the view, so one wrapped outside would be
        // shadowed and the animations it turns off would keep running.
        final still = MediaQuery(
          data: MediaQueryData(size: size, disableAnimations: true),
          child: screen,
        );
        await tester.pumpWidget(
          toast == null && !includeOverlay
              ? host.wrap(
                  RepaintBoundary(key: _frame, child: still),
                  status: status,
                  extra: extra,
                  theme: theme.data,
                )
              : RepaintBoundary(
                  key: _frame,
                  child: host.wrap(
                    toast == null ? still : NoticeHost(child: still),
                    status: status,
                    extra: extra,
                    theme: theme.data,
                  ),
                ),
        );
        await settle(tester);
        if (act != null) {
          await act(tester);
          await settle(tester);
        }

        if (toast != null) {
          await toast(tester);
          // Through the entrance — the toast layer runs its own motion, off
          // the window's `MediaQuery` — and well short of the three seconds
          // it stays up.
          await tester.pump();
          await tester.pump(const Duration(seconds: 1));
        }

        await expectLater(
          find.byKey(_frame),
          matchesGoldenFile('goldens/$name.${theme.name}.png'),
        );

        if (toast != null) {
          // Out the other side, so its timer does not outlive the test.
          await tester.pump(ToastMessenger.duration);
          await tester.pump(const Duration(seconds: 1));
        }
      },
      tags: 'golden',
      // Golden images are Skia output, and Skia rasterises text differently on
      // every platform — the same widget differs by percents between Windows
      // and Linux, which is enough to fail every comparison. Linux owns them,
      // because that is where CI runs; elsewhere the comparison is skipped
      // rather than loosened, since a tolerance wide enough to absorb a font
      // difference also hides the layout regression this is for.
      skip: !Platform.isLinux,
    );
  }
}

/// A tunnel controller frozen at [_state]: the config tab is drawn for a
/// refusal without a core to refuse anything.
class _PinnedTunnel extends TunnelController {
  _PinnedTunnel(this._state);

  final TunnelActionState _state;

  @override
  TunnelActionState build() => _state;
}

/// A measurement controller the toast golden can finish a run on.
///
/// The real one needs probes that answer differently per server to produce
/// a "best", and the fake probe answers every server alike; what the golden
/// photographs is what `NoticeHost` makes of a finished run.
class _Reporting extends MeasurementController {
  /// Writes the end of a run the way `measureAll` does.
  void finish(MeasurementReport report) =>
      state = MeasurementState(skipped: report.skipped, report: report);
}
