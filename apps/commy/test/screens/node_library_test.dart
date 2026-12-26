import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/screens/home/home_screen.dart';
import 'package:commy/src/screens/home/widgets/auto_row.dart';
import 'package:commy/src/screens/home/widgets/node_menu_sheet.dart';
import 'package:commy/src/screens/home/widgets/node_picker_sheet.dart';
import 'package:commy/src/screens/home/widgets/node_row.dart';
import 'package:commy/src/state/library_providers.dart';
import 'package:commy/src/state/tunnel_controller.dart';
import 'package:commy/src/widgets/toast_messenger.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/commy_fonts.dart';
import '../support/commy_test_app.dart';

void main() {
  setUpAll(loadCommyFonts);
  final t = Translations();
  final amsterdam = testNode(subscriptionId: 'sub-1');
  final berlin = testNode(
    id: 'berlin',
    subscriptionId: 'sub-1',
    name: 'Berlin West',
    countryCode: 'DE',
  );

  test('matches multiple terms without looking into credentials', () {
    const all = NodeFilter(hideUnavailable: false);
    bool matches(String term) => all
        .search(term, favoritesOnly: false)
        .matches(berlin, subscriptionName: 'North');
    expect(matches('  North   de REALITY  Vless  '), isTrue);
    expect(matches('berlin tcp'), isTrue);
    expect(matches('berlin quic'), isFalse);
    expect(matches(berlin.param('uuid')!), isFalse);
    expect(matches(berlin.param('sid')!), isFalse);
    expect(matches('north Warsaw'), isFalse);
  });

  Future<CommyTestHarness> pumpLibrary(
    WidgetTester tester, {
    List<ProxyNode>? nodes,
    bool collapsed = false,
    bool hideUnavailable = false,
    bool shareLan = false,
    TunnelStatus status = const TunnelStatus.idle(),
    Size size = const Size(390, 1050),
    double scale = 1,
    double keyboardHeight = 0,
    ValueNotifier<double>? keyboard,
    SubscriptionUserInfo? quota,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final harness = CommyTestHarness(
      nodes: nodes ?? [amsterdam, berlin],
      subscriptions: [
        testSubscription().copyWith(isCollapsed: collapsed, userInfo: quota),
      ],
      settings: AppSettings(
        hideUnavailable: hideUnavailable,
        allowLan: shareLan,
      ),
    );
    addTearDown(harness.dispose);
    await harness.settingsRepository.writeSelectedNodeId(amsterdam.id);
    final inset = keyboard ?? ValueNotifier<double>(keyboardHeight);
    if (keyboard == null) {
      addTearDown(inset.dispose);
    }
    await tester.pumpWidget(
      harness.wrap(
        ValueListenableBuilder<double>(
          valueListenable: inset,
          builder: (_, height, child) => MediaQuery(
            data: MediaQueryData(
              size: size,
              viewInsets: EdgeInsets.only(bottom: height),
              textScaler: TextScaler.linear(scale),
              disableAnimations: true,
            ),
            child: child!,
          ),
          child: const HomeScreen(),
        ),
        status: status,
      ),
    );
    await settle(tester);
    return harness;
  }

  testWidgets('the active port can be closed from the home screen',
      (tester) async {
    final harness = await pumpLibrary(
      tester,
      shareLan: true,
      status: TunnelStatus.connected(
        since: CommyTestHarness.now,
        nodeId: amsterdam.id,
        listener: (port: 8899, shared: true),
      ),
    );
    final labels = t.settings.connection;
    // The listener has not switched to the stored port yet.
    final notice = labels.lanNotice(port: 8899);
    expect(find.text(notice), findsOneWidget);
    await tester.tap(find.text(labels.lanStop));
    await settle(tester);
    expect(find.text(notice), findsNothing);
    expect(find.text(labels.lanStop), findsNothing);
    expect(find.text(labels.lanClosing(port: 8899)), findsOneWidget);
    expect(
      (await harness.settingsRepository.read()).valueOrNull!.allowLan,
      isFalse,
    );
  });

  testWidgets('a refused update still offers to disconnect the old listener',
      (tester) async {
    final harness = await pumpLibrary(
      tester,
      status: TunnelStatus.connected(
        since: CommyTestHarness.now,
        nodeId: amsterdam.id,
        listener: (port: 8800, shared: true),
      ),
    );
    final scope = ProviderScope.containerOf(
      tester.element(find.byType(HomeScreen)),
      listen: false,
    );
    // The test status reports a pre-existing tunnel. The fake itself
    // refuses the update because it did not start this instance.
    final accepted =
        await scope.read(tunnelControllerProvider.notifier).reload();
    expect(accepted, isFalse);
    await settle(tester);
    final labels = t.settings.connection;
    expect(find.text(labels.lanStopFailed(port: 8800)), findsOneWidget);
    expect(
      tester.widget<ConnectButton>(find.byType(ConnectButton)).label,
      t.route.disconnect,
    );
    await tester.ensureVisible(find.text(t.route.disconnect));
    await tester.tap(find.text(t.route.disconnect));
    await settle(tester);
    expect(harness.core.stopCalls, 1);
    expect(harness.core.startCalls, 0);
  });

  testWidgets('a pending setting cannot advertise a private listener',
      (tester) async {
    await pumpLibrary(
      tester,
      shareLan: true,
      status: TunnelStatus.connected(
        since: CommyTestHarness.now,
        nodeId: amsterdam.id,
        listener: (port: 2080, shared: false),
      ),
    );
    expect(find.text(t.settings.connection.lanStop), findsNothing);
  });

  testWidgets('an inactive tunnel does not advertise an open port',
      (tester) async {
    await pumpLibrary(tester, shareLan: true);
    expect(find.text(t.settings.connection.lanStop), findsNothing);
  });

  Future<void> startSearch(WidgetTester tester, [String text = '']) async {
    await tester.tap(find.byIcon(CommyIcons.search).first);
    await settle(tester);
    if (text.isNotEmpty) {
      await tester.enterText(find.byType(SearchField), text);
      await settle(tester);
    }
  }

  Finder command(String label) => find.byWidgetPredicate(
        (w) => w is CommyIconButton && w.semanticLabel == label,
      );

  testWidgets('a match opens a folded group only for the search',
      (tester) async {
    final harness = await pumpLibrary(tester, collapsed: true);
    expect(find.byType(NodeRow), findsNothing);
    await startSearch(tester, 'Berlin de');
    expect(find.text(berlin.name), findsOneWidget);
    expect(find.byType(AutoRow), findsNothing);
    await tester.tap(command(t.home.search.close));
    await settle(tester);
    expect(find.byType(NodeRow), findsNothing);
    expect(find.byType(SearchField), findsNothing);
    final stored = await harness.subscriptionRepository.getAll();
    expect(stored.valueOrNull!.single.isCollapsed, isTrue);
  });

  testWidgets('a refresh leaving just one server drops invisible filters',
      (tester) async {
    final harness = await pumpLibrary(tester);
    await startSearch(tester, 'Berlin');
    await harness.nodeRepository.deleteById(berlin.id);
    await settle(tester);
    expect(find.byType(SearchField), findsNothing);
    expect(find.byType(NodeRow), findsOneWidget);
    expect(find.text(t.home.search.nothing), findsNothing);
    await harness.nodeRepository.upsertAll([berlin]);
    await settle(tester);
    expect(find.byType(NodeRow), findsNWidgets(2));
    expect(find.byType(SearchField), findsNothing);
  });

  testWidgets('a bookmark limits results and survives closing search',
      (tester) async {
    final harness = await pumpLibrary(tester);
    await tester.longPress(find.text(berlin.name));
    await tester.pumpAndSettle();
    expect(find.byType(NodeMenuSheet), findsOneWidget);
    await tester.tap(find.text(t.node.favorite));
    await tester.pumpAndSettle();
    expect(harness.nodeRepository.nodes.last.isFavorite, isTrue);
    expect(find.byType(NodeMenuSheet), findsNothing);
    await tester.pump(ToastMessenger.duration);
    await tester.pumpAndSettle();

    await startSearch(tester);
    await tester.tap(command(t.home.search.onlyFavorites));
    await settle(tester);
    expect(find.byType(NodeRow), findsOneWidget);
    expect(find.text(berlin.name), findsOneWidget);
    expect(find.byType(AutoRow), findsNothing);
    expect(
      (await harness.settingsRepository.readSelectedNodeId()).valueOrNull,
      amsterdam.id,
    );
    await tester.tap(command(t.home.search.close));
    await settle(tester);
    expect(find.byType(NodeRow), findsNWidgets(2));
    expect(harness.nodeRepository.nodes.last.isFavorite, isTrue);
  });

  testWidgets('empty favorites explain how to add one and reset in one tap',
      (tester) async {
    await pumpLibrary(tester);
    await startSearch(tester);
    await tester.tap(command(t.home.search.onlyFavorites));
    await settle(tester);
    expect(find.text(t.home.search.howToFavorite), findsOneWidget);
    await tester.tap(find.text(t.home.search.showAll));
    await settle(tester);
    expect(find.byType(NodeRow), findsNWidgets(2));
  });

  testWidgets('a hidden server is not reported as missing from the panel',
      (tester) async {
    await pumpLibrary(
      tester,
      nodes: [
        berlin.copyWith(latency: null, lastCheckedAt: CommyTestHarness.now),
      ],
      hideUnavailable: true,
    );
    expect(find.text(t.subscription.noServers), findsNothing);
    expect(find.text(t.home.search.hidden), findsOneWidget);
    expect(command(t.subscription.pingAll), findsOneWidget);
    expect(find.byType(NodeRow), findsNothing);
    await tester.tap(find.text(t.home.showHidden));
    await settle(tester);
    expect(find.byType(NodeRow), findsOneWidget);
  });

  testWidgets('a picker query stays independent of the home query',
      (tester) async {
    await pumpLibrary(tester);
    await startSearch(tester, 'Berlin');
    await tester.tap(find.byIcon(CommyIcons.chevronDown).first);
    await tester.pumpAndSettle();
    final picker = find.byType(NodePickerSheet);
    Finder inPicker(Finder child) =>
        find.descendant(of: picker, matching: child);
    await tester.enterText(inPicker(find.byType(SearchField)), 'Amsterdam');
    await settle(tester);
    expect(inPicker(find.text(berlin.name)), findsNothing);
    expect(inPicker(find.text(amsterdam.name)), findsOneWidget);
    await tester.tap(inPicker(find.text(amsterdam.name)));
    await tester.pumpAndSettle();
    expect(picker, findsNothing);
    expect(find.byType(NodeRow), findsOneWidget);
    expect(find.text(berlin.name), findsOneWidget);
  });

  testWidgets('desktop exposes one search and only builds visible rows',
      (tester) async {
    final nodes = List<ProxyNode>.generate(
      1000,
      (i) => berlin.copyWith(id: 'n-$i', name: 'Server $i'),
    );
    await pumpLibrary(tester, size: const Size(1440, 900), nodes: nodes);
    expect(find.byType(SearchField), findsOneWidget);
    expect(find.byIcon(CommyIcons.search), findsOneWidget);
    expect(find.byType(NodeRow).evaluate().length, inInclusiveRange(1, 25));
    expect(find.text('Server 999'), findsNothing);
    await tester.enterText(find.byType(SearchField), '999');
    await settle(tester);
    expect(find.text('Server 999'), findsOneWidget);
    expect(find.byType(NodeRow), findsOneWidget);
  });

  testWidgets('search and bookmarks fit at 200 percent on a narrow phone',
      (tester) async {
    await pumpLibrary(
      tester,
      size: const Size(320, 920),
      scale: 2,
      nodes: [
        berlin.copyWith(isFavorite: true),
        amsterdam.copyWith(name: 'A very long multi-line server name'),
      ],
    );
    await startSearch(tester, 'DE');
    await tester.tap(command(t.home.search.onlyFavorites));
    await settle(tester);
    expect(find.byType(NodeRow), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('phone search stays on one line when there is room',
      (tester) async {
    await pumpLibrary(tester, size: const Size(390, 844));
    await startSearch(tester);
    final field = tester.getCenter(find.byType(SearchField));
    final button = tester.getCenter(command(t.home.search.onlyFavorites));
    expect(field.dy, button.dy);
    expect(button.dx, greaterThan(field.dx));
  });

  testWidgets('the search field clears the results in short two-pane mode',
      (tester) async {
    // Android 16 with a 200% font and landscape keyboard leaves 126dp.
    final keyboard = ValueNotifier<double>(0);
    addTearDown(keyboard.dispose);
    await pumpLibrary(
      tester,
      size: const Size(914, 411),
      scale: 2,
      keyboard: keyboard,
    );
    final search = find.byType(SearchField);
    EditableText field() =>
        tester.widget<EditableText>(find.byType(EditableText));
    await tester.enterText(search, 'Berlin');
    final focus = field().focusNode;
    keyboard.value = 285;
    await settle(tester);
    expect(field().focusNode, same(focus));
    expect(focus.hasFocus, isTrue);
    expect(field().controller.text, 'Berlin');
    expect(command(t.home.search.onlyFavorites), findsNothing);
    expect(find.text(berlin.name).hitTestable(), findsOneWidget);
    expect(find.text(testSubscription().name), findsNothing);
    final list = find.byType(ListView);
    final resultsTop = tester.getTopLeft(list).dy;
    expect(tester.getBottomLeft(search).dy, lessThanOrEqualTo(resultsTop));
    final clear = command(t.a11y.clearField);
    expect(tester.getBottomLeft(clear).dy, lessThanOrEqualTo(resultsTop));
    expect(
      tester.getSize(list).height,
      greaterThanOrEqualTo(CommySizes.minTapTarget),
    );
    keyboard.value = 0;
    await settle(tester);
    expect(command(t.home.search.onlyFavorites), findsOneWidget);
    expect(find.text(testSubscription().name), findsOneWidget);
    expect(field().controller.text, 'Berlin');
    keyboard.value = 285;
    await settle(tester);
    await tester.tap(clear);
    await settle(tester);
    expect(field().controller.text, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a short search keeps the subscription warning visible',
      (tester) async {
    await pumpLibrary(
      tester,
      size: const Size(914, 411),
      scale: 2,
      keyboardHeight: 285,
      quota: const SubscriptionUserInfo(download: 99, total: 100),
    );
    await tester.enterText(find.byType(SearchField), 'Berlin');
    await settle(tester);
    expect(find.text(testSubscription().name).hitTestable(), findsOneWidget);
  });

  testWidgets('a landscape keyboard leaves results reachable', (tester) async {
    await pumpLibrary(
      tester,
      size: const Size(560, 320),
      scale: 2,
      keyboardHeight: 155,
    );
    await startSearch(tester, 'Berlin');
    expect(tester.takeException(), isNull);
    expect(find.text(t.home.auto), findsNothing);
    final list = find.byType(ListView);
    expect(tester.getSize(list).height, greaterThan(0));
    await tester.scrollUntilVisible(
      find.text(berlin.name),
      CommySizes.minTapTarget / 2,
      scrollable:
          find.descendant(of: list, matching: find.byType(Scrollable)).first,
    );
    await settle(tester);
    expect(find.text(berlin.name).hitTestable(), findsOneWidget);
  });
}
