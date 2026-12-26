import 'dart:async';

import 'package:commy/app.dart';
import 'package:commy/src/di/infrastructure_providers.dart';
import 'package:commy/src/router/app_router.dart';
import 'package:commy/src/router/app_routes.dart';
import 'package:commy/src/screens/home/widgets/node_picker_sheet.dart';
import 'package:commy/src/screens/settings/settings_screen.dart';
import 'package:commy/src/state/app_visibility.dart';
import 'package:commy/src/state/system_intent_listener.dart';
import 'package:commy/src/state/traffic_history.dart';
import 'package:commy/src/state/tunnel_controller.dart';
import 'package:commy_core/commy_core.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/commy_test_app.dart';

/// The root widget, which everything else is rebuilt under.
void main() {
  testWidgets('the server notification returns to the underlying settings page',
      (tester) async {
    final events = StreamController<SystemIntent>.broadcast();
    addTearDown(events.close);
    final harness = CommyTestHarness(nodes: [testNode()]);
    addTearDown(harness.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: harness.overrides(
          extra: [
            systemSettingsProvider.overrideWithValue(const _QuietSystem()),
            systemIntentsProvider
                .overrideWithValue(_TestIntents(events.stream)),
          ],
        ),
        child: const CommyApp(),
      ),
    );
    await settle(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(CommyApp)),
      listen: false,
    );
    container.read(routerProvider).go(AppRoutes.settings);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsOneWidget);
    events.add(const SystemIntent(kind: SystemIntentKind.servers));
    await tester.pumpAndSettle();
    expect(find.byType(NodePickerSheet), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(NodePickerSheet), findsNothing);
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(harness.settingsRepository.selectedNodeId, isNull);
  });

  testWidgets('a traffic tick does not rebuild the app shell', (tester) async {
    // The root keeps the traffic window awake for the statistics screen. It
    // used to watch it, and the window is a new value every second while
    // connected: the whole shell — MaterialApp, the router, both themes built
    // from scratch — was rebuilt once a second for a value it never reads.
    final harness = CommyTestHarness(nodes: <ProxyNode>[testNode()]);
    addTearDown(harness.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: harness.overrides(
          extra: <Override>[
            systemSettingsProvider.overrideWithValue(const _QuietSystem()),
            systemIntentsProvider.overrideWithValue(const _TestIntents()),
          ],
        ),
        child: const CommyApp(),
      ),
    );
    await settle(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(CommyApp)),
      listen: false,
    );

    await container.read(tunnelControllerProvider.notifier).connect();
    await tester.pump(const Duration(milliseconds: 200));
    final shell = tester.widget<MaterialApp>(find.byType(MaterialApp));
    final window = container.read(trafficHistoryProvider);

    // The fake core samples every 50 ms.
    await tester.pump(const Duration(milliseconds: 200));

    expect(container.read(trafficHistoryProvider), isNot(window));
    expect(
      identical(tester.widget<MaterialApp>(find.byType(MaterialApp)), shell),
      isTrue,
    );

    await container.read(tunnelControllerProvider.notifier).disconnect();
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('the app says when it is off screen', (tester) async {
    // What the Auto poll stops for: the process outlives the screen while the
    // tunnel is up, and nothing else tells a provider the app went away.
    final harness = CommyTestHarness();
    addTearDown(harness.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: harness.overrides(
          extra: <Override>[
            systemSettingsProvider.overrideWithValue(const _QuietSystem()),
            systemIntentsProvider.overrideWithValue(const _TestIntents()),
          ],
        ),
        child: const CommyApp(),
      ),
    );
    await settle(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(CommyApp)),
      listen: false,
    );
    // One step at a time, as the engine reports them.
    void walk(List<AppLifecycleState> states) =>
        states.forEach(tester.binding.handleAppLifecycleStateChanged);

    walk(<AppLifecycleState>[
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]);
    expect(container.read(appVisibleProvider), isFalse);

    walk(<AppLifecycleState>[
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]);
    expect(container.read(appVisibleProvider), isTrue);
  });
}

/// Answers the platform questions the root asks, without a channel.
class _QuietSystem extends SystemSettings {
  const _QuietSystem();

  @override
  Future<bool> setStartOnBoot({required bool enabled}) async => true;

  @override
  Future<DeviceDescription?> deviceInfo() async => null;
}

/// The stream from the platform, empty unless the test sends an intent.
class _TestIntents implements SystemIntents {
  const _TestIntents([this.events = const Stream<SystemIntent>.empty()]);

  @override
  final Stream<SystemIntent> events;
}
