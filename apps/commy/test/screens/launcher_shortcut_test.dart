import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/screens/home/home_screen.dart';
import 'package:commy/src/screens/home/widgets/node_picker_sheet.dart';
import 'package:commy/src/screens/import/paste_sheet.dart';
import 'package:commy/src/screens/import/qr_scan_sheet.dart';
import 'package:commy/src/state/system_intent_listener.dart';
import 'package:commy_core/commy_core.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../support/commy_test_app.dart';
import '../support/fake_scanner.dart';

/// The launcher icon's long-press entries (AppShortcuts.kt): each opens the
/// app with an event, and the home screen answers it with the sheet.
void main() {
  const link = 'vless://11111111-2222-3333-4444-555555555555'
      '@nl-03.example.net:443?security=reality#Amsterdam%2003';

  late MobileScannerPlatform original;
  late FakeScanner scanner;

  setUp(() {
    original = MobileScannerPlatform.instance;
    scanner = FakeScanner();
    MobileScannerPlatform.instance = scanner;
  });

  tearDown(() async {
    MobileScannerPlatform.instance = original;
    MobileScannerController.resetPlatformSessionOwner();
    await scanner.close();
  });

  Future<CommyTestHarness> pumpHome(
    WidgetTester tester, {
    String? clipboard,
    List<ProxyNode>? nodes,
    List<Subscription> subscriptions = const [],
  }) async {
    tester.view
      ..physicalSize = const Size(420, 1600)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final harness = CommyTestHarness(
      nodes: nodes ?? <ProxyNode>[testNode()],
      subscriptions: subscriptions,
      clipboard: clipboard,
    );
    addTearDown(harness.dispose);
    await tester.pumpWidget(
      harness.wrap(const HomeScreen(), status: const TunnelStatus.idle()),
    );
    await settle(tester);
    return harness;
  }

  void raise(WidgetTester tester, SystemIntentKind kind) {
    ProviderScope.containerOf(
      tester.element(find.byType(HomeScreen)),
      listen: false,
    ).read(pendingShortcutProvider.notifier).offer(kind);
  }

  testWidgets('"Import from clipboard" opens the paste sheet with it',
      (tester) async {
    await pumpHome(tester, clipboard: '  $link\n');

    raise(tester, SystemIntentKind.paste);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    final sheet = tester.widget<PasteSheet>(find.byType(PasteSheet));
    expect(sheet.initialText, link);
  });

  testWidgets('with nothing on the clipboard the sheet opens empty',
      (tester) async {
    await pumpHome(tester);

    raise(tester, SystemIntentKind.paste);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    final sheet = tester.widget<PasteSheet>(find.byType(PasteSheet));
    expect(sheet.initialText, isNull);
  });

  testWidgets('"Scan a QR code" opens the scanner', (tester) async {
    await pumpHome(tester);

    raise(tester, SystemIntentKind.scan);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.byType(QrScanSheet), findsOneWidget);
  });

  testWidgets('the notification opens all groups once and keeps the selection',
      (tester) async {
    final harness = await pumpHome(
      tester,
      nodes: [
        testNode(id: 'a', name: 'Oslo', subscriptionId: 'first'),
        testNode(id: 'b', name: 'Toronto', subscriptionId: 'second'),
      ],
    );
    final selected = harness.settingsRepository.selectedNodeId;
    raise(tester, SystemIntentKind.servers);
    await settle(tester);
    raise(tester, SystemIntentKind.servers);
    await settle(tester);

    final picker = find.byType(NodePickerSheet, skipOffstage: false);
    expect(picker, findsOneWidget);
    expect(tester.widget<NodePickerSheet>(picker).everyServer, isTrue);
    expect(tester.widget<NodePickerSheet>(picker).connectOnPick, isFalse);
    for (final name in ['Oslo', 'Toronto']) {
      expect(
        find.descendant(of: picker, matching: find.text(name)),
        findsOneWidget,
      );
    }
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(picker, findsNothing);
    expect(harness.settingsRepository.selectedNodeId, selected);
  });

  testWidgets('a mixed picker labels identical names and searches their group',
      (tester) async {
    await pumpHome(
      tester,
      nodes: [
        testNode(id: 'a', name: 'Oslo', subscriptionId: 'first'),
        testNode(id: 'b', name: 'Oslo', subscriptionId: 'second'),
        testNode(id: 'c', name: 'Oslo'),
      ],
      subscriptions: [
        testSubscription(id: 'first', name: 'Panel East'),
        testSubscription(id: 'second', name: 'Panel West'),
      ],
    );
    raise(tester, SystemIntentKind.servers);
    await tester.pumpAndSettle();
    final manual = Translations().home.manualGroup;
    Finder inside(Finder target) =>
        find.descendant(of: find.byType(NodePickerSheet), matching: target);
    expect(inside(find.text('Oslo')), findsNWidgets(3));
    for (final group in ['Panel East', 'Panel West', manual]) {
      expect(inside(find.text(group)), findsOneWidget);
    }
    for (final group in ['Panel West', manual]) {
      await tester.enterText(inside(find.byType(EditableText)), '$group oslo');
      await settle(tester);
      expect(inside(find.text('Oslo')), findsOneWidget);
      expect(inside(find.text(group)), findsOneWidget);
    }
  });

  testWidgets(
      'a notification left over after the last removal opens no empty picker',
      (tester) async {
    await pumpHome(tester, nodes: []);
    raise(tester, SystemIntentKind.servers);
    await settle(tester);
    expect(find.byType(NodePickerSheet), findsNothing);
    expect(find.byType(PasteSheet), findsNothing);
  });

  for (final fromLink in [false, true]) {
    testWidgets('an early ${fromLink ? 'link' : 'notification'} waits for home',
        (tester) async {
      final ready = ValueNotifier(false);
      addTearDown(ready.dispose);
      final harness = CommyTestHarness(nodes: [testNode()]);
      addTearDown(harness.dispose);
      const waiting = Key('waiting');
      await tester.pumpWidget(
        harness.wrap(
          ValueListenableBuilder<bool>(
            valueListenable: ready,
            builder: (_, loaded, __) =>
                loaded ? const HomeScreen() : const SizedBox(key: waiting),
          ),
          status: const TunnelStatus.idle(),
        ),
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byKey(waiting)),
        listen: false,
      );
      if (fromLink) {
        container.read(pendingImportProvider.notifier).offer(link);
      } else {
        container.read(pendingShortcutProvider.notifier).offer(
              SystemIntentKind.servers,
            );
      }
      ready.value = true;
      await tester.pumpAndSettle();
      expect(container.read(pendingImportProvider), isNull);
      expect(container.read(pendingShortcutProvider), isNull);
      final sheet = find.byType(fromLink ? PasteSheet : NodePickerSheet);
      expect(sheet, findsOneWidget);
      if (fromLink) {
        expect(tester.widget<PasteSheet>(sheet).initialText, link);
      }
    });
  }

  testWidgets('a shortcut is answered once', (tester) async {
    await pumpHome(tester);

    raise(tester, SystemIntentKind.scan);
    await tester.pump();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(HomeScreen)),
      listen: false,
    );
    expect(container.read(pendingShortcutProvider), isNull);
  });
}
