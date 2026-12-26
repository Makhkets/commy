import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/di/infrastructure_providers.dart';
import 'package:commy/src/di/repository_providers.dart';
import 'package:commy/src/di/use_case_providers.dart';
import 'package:commy/src/state/tunnel_controller.dart';
import 'package:commy/src/widgets/toast_host.dart';
import 'package:commy_core/commy_core.dart';
import 'package:commy_data/commy_data.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
// `Override` is not in flutter_riverpod's default export set; it lives in
// misc.dart. Without this the harness cannot name the type it returns.
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_network_diagnostics.dart';
import 'fake_repositories.dart';

/// The harness every widget test in this package pumps through.
///
/// It stands the real provider graph up on fake repositories and a
/// `FakeCoreClient`, so the code under test is the same code that ships —
/// the same controllers, the same use cases, the same `commy_ui` widgets — and
/// only the four things that need a device are swapped.
///
/// Two overrides are about test hygiene rather than isolation. The clock is
/// pinned so a session timer cannot make an assertion flaky, and it also stops
/// `Stream.periodic` from leaving a pending timer that fails the test at
/// teardown.
class CommyTestHarness {
  /// Builds a harness.
  CommyTestHarness({
    List<ProxyNode> nodes = const <ProxyNode>[],
    List<Subscription> subscriptions = const <Subscription>[],
    String? clipboard,
    AppSettings settings = AppSettings.defaults,
    List<ProxyGroup>? coreGroups,
    FakeCoreClient? customCore,
    List<TrafficDay> trafficDays = const <TrafficDay>[],
    List<RuleSet> ruleSets = const <RuleSet>[],
    Stream<DateTime>? clock,
  })  : _customCore = customCore,
        _coreGroups = coreGroups,
        _clock = clock,
        ruleSetRepository = FakeRuleSetRepository(ruleSets),
        trafficHistory = FakeTrafficHistoryRepository(trafficDays),
        nodeRepository = FakeNodeRepository(nodes),
        subscriptionRepository = FakeSubscriptionRepository(subscriptions),
        settingsRepository = FakeSettingsRepository(settings: settings),
        routingRepository = FakeRoutingRepository(),
        clipboard = FakeClipboard(clipboard);

  /// Where the device identifier lands, so a test can look at it.
  final InMemorySecureStore secureStore = InMemorySecureStore();

  /// What answers a latency probe while the fake tunnel is down.
  final FakeLatencyProbe latencyProbe = FakeLatencyProbe();

  /// A fixed moment, so the session timer never moves under an assertion.
  static final DateTime now = DateTime.utc(2026, 8, 4, 12);

  /// Servers.
  final FakeNodeRepository nodeRepository;

  /// Subscriptions.
  final FakeSubscriptionRepository subscriptionRepository;

  /// Settings, including the selected server.
  final FakeSettingsRepository settingsRepository;

  /// Routing policy and DNS.
  final FakeRoutingRepository routingRepository;

  /// The system clipboard.
  final FakeClipboard clipboard;

  /// The subscription server. Answers from a field, never opens a socket.
  final FakeSubscriptionFetcher subscriptionFetcher = FakeSubscriptionFetcher();

  /// A provider's meeting points. Exception E-4, without a socket.
  final FakeRendezvousFetcher rendezvous = FakeRendezvousFetcher();

  /// A diagnosis's DNS and TLS checks, without a socket.
  final FakeNetworkDiagnostics network = FakeNetworkDiagnostics();

  /// The geoip and geosite files. Exception E-2, without a socket.
  final FakeRuleSetRepository ruleSetRepository;

  /// Daily traffic totals.
  final FakeTrafficHistoryRepository trafficHistory;

  /// The save and open dialogs a backup goes through.
  final FakeBackupFiles backupFiles = FakeBackupFiles();

  /// Seals backups without the real cipher's seconds of key derivation.
  final FakeBackupCipher backupCipher = FakeBackupCipher();

  final FakeCoreClient? _customCore;
  final List<ProxyGroup>? _coreGroups;

  /// A clock the test drives itself, for what changes as time passes. The
  /// pinned [now] when there is none.
  final Stream<DateTime>? _clock;

  /// The tunnel. Deterministic, seeded, and never touches a device.
  ///
  /// `groups` matters for anything that calls `select`: the fake refuses a tag
  /// that is not in the group, exactly as a real core does, so a switching
  /// test has to declare the outbounds it expects to exist.
  late final FakeCoreClient core = _customCore ??
      FakeCoreClient(
        startDelay: const Duration(milliseconds: 10),
        checkDelay: const Duration(milliseconds: 10),
        stopDelay: const Duration(milliseconds: 10),
        tick: const Duration(milliseconds: 50),
        groups: _coreGroups,
      );

  /// The log ring the diagnostics screen reads.
  final RingBufferLogRepository logRepository = RingBufferLogRepository();

  /// Releases everything the harness opened.
  Future<void> dispose() async {
    await core.dispose();
    await logRepository.dispose();
    await nodeRepository.dispose();
    await subscriptionRepository.dispose();
    await settingsRepository.dispose();
    await routingRepository.dispose();
    await ruleSetRepository.dispose();
    await trafficHistory.dispose();
  }

  /// The overrides a test scope needs.
  ///
  /// [status] pins what the core reports, for the six-state screen tests.
  /// Leaving it out lets the fake core drive the status itself, which is what
  /// the end-to-end flow test wants. [extra] is for the odd provider one test
  /// needs pinned; it comes last so it can shadow nothing above it.
  List<Override> overrides({
    TunnelStatus? status,
    List<Override> extra = const <Override>[],
  }) {
    return <Override>[
      coreClientProvider.overrideWithValue(core),
      clipboardProvider.overrideWithValue(clipboard),
      nodeRepositoryProvider.overrideWithValue(nodeRepository),
      subscriptionRepositoryProvider.overrideWithValue(subscriptionRepository),
      settingsRepositoryProvider.overrideWithValue(settingsRepository),
      routingRepositoryProvider.overrideWithValue(routingRepository),
      logRepositoryProvider.overrideWithValue(logRepository),
      subscriptionFetcherProvider.overrideWithValue(subscriptionFetcher),
      rendezvousFetcherProvider.overrideWithValue(rendezvous),
      networkDiagnosticsProvider.overrideWithValue(network),
      ruleSetRepositoryProvider.overrideWithValue(ruleSetRepository),
      trafficHistoryRepositoryProvider.overrideWithValue(trafficHistory),
      // Never the real one: it opens a socket, and a test that dials out is
      // rule R1 with a different blast radius.
      latencyProbeProvider.overrideWithValue(latencyProbe),
      // In memory, so `deviceIdentityProvider` — the one reader of this store
      // a screen test can reach — builds instead of throwing "must override".
      secureStoreProvider.overrideWithValue(secureStore),
      clockProvider.overrideWith(
        (ref) => _clock ?? Stream<DateTime>.value(now),
      ),
      backupFilesProvider.overrideWithValue(backupFiles),
      backupCipherProvider.overrideWithValue(backupCipher),
      libraryStoreProvider.overrideWithValue(
        FakeLibraryStore(nodeRepository, subscriptionRepository),
      ),
      if (status != null)
        coreStatusProvider.overrideWith(
          (ref) => Stream<TunnelStatus>.value(status),
        ),
      ...extra,
    ];
  }

  /// Wraps [child] in the provider scope, the theme and the translations.
  ///
  /// Not `MaterialApp.router`: a screen test that also stood the router up
  /// would be testing go_router, and a failure in either would look like a
  /// failure in both.
  ///
  /// [theme] is dark unless a caller says otherwise. Only the goldens do:
  /// every other test asserts on widgets and values, which are the same in
  /// both themes, and pinning one keeps those tests reading as one case.
  Widget wrap(
    Widget child, {
    TunnelStatus? status,
    List<Override> extra = const <Override>[],
    ThemeData? theme,
  }) {
    return ProviderScope(
      overrides: overrides(status: status, extra: extra),
      child: TranslationProvider(
        child: Builder(
          builder: (context) => MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: theme ?? CommyTheme.dark,
            locale: TranslationProvider.of(context).flutterLocale,
            supportedLocales: AppLocaleUtils.supportedLocales,
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            // Where the app puts it, so a screen that raises a toast raises
            // it here too. `NoticeHost` is left out: a test that wants the
            // notices pumps its own.
            builder: (context, navigator) =>
                ToastHost(child: navigator ?? const SizedBox.shrink()),
            home: child,
          ),
        ),
      ),
    );
  }
}

/// A server with enough filled in to render a full row.
ProxyNode testNode({
  String id = 'node-1',
  String name = 'Amsterdam 03',
  String? countryCode = 'NL',
  String? subscriptionId,
  Duration? latency = const Duration(milliseconds: 48),
}) {
  return ProxyNode(
    id: id,
    name: name,
    protocol: Protocol.vless,
    host: 'nl-03.example.net',
    port: 443,
    countryCode: countryCode,
    subscriptionId: subscriptionId,
    latency: latency,
    params: const <String, Object?>{
      'uuid': '11111111-2222-3333-4444-555555555555',
      'security': 'reality',
      'type': 'tcp',
      'pbk': 'xJ7bV3nQmR0cTfKzL2sYd8HqPwE1oUiA5gN6vB4rC9k',
      'sid': 'ab12cd34',
    },
  );
}

/// A subscription with enough filled in to render a card and its menu.
Subscription testSubscription({
  String id = 'sub-1',
  String name = 'My panel',
  bool autoUpdate = true,
  int? updateIntervalHours = 12,
  Duration? updatedAgo = const Duration(hours: 2),
}) {
  return Subscription(
    id: id,
    name: name,
    url: Uri.parse('https://panel.example.net/sub/token'),
    autoUpdate: autoUpdate,
    updateIntervalHours: updateIntervalHours,
    lastUpdatedAt:
        updatedAgo == null ? null : CommyTestHarness.now.subtract(updatedAgo),
  );
}

/// Pumps a frame and lets microtasks and the fake core's timers run.
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}
