import 'dart:convert';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/di/infrastructure_providers.dart';
import 'package:commy/src/i18n/translations_locale.dart';
import 'package:commy/src/screens/diagnostics/config_screen.dart';
import 'package:commy/src/screens/diagnostics/config_viewer.dart';
import 'package:commy/src/screens/diagnostics/connections_screen.dart';
import 'package:commy/src/screens/diagnostics/logs_screen.dart';
import 'package:commy/src/screens/diagnostics/stats_screen.dart';
import 'package:commy/src/state/app_visibility.dart';
import 'package:commy/src/state/import_controller.dart';
import 'package:commy/src/state/library_providers.dart';
import 'package:commy/src/state/settings_controller.dart';
import 'package:commy/src/state/tunnel_controller.dart';
import 'package:commy/src/widgets/toast_messenger.dart';
import 'package:commy_core/commy_core.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/commy_test_app.dart';

/// The four diagnostics tabs with nothing to show.
///
/// docs/05-ux-flows.md: an empty state is an icon, an explanation and an
/// action — "no data" alone is not one. These tests pin the action, because
/// the action is the half that used to be missing on every one of them.
void main() {
  late CommyTestHarness harness;
  final t = Translations();

  setUp(() => harness = CommyTestHarness());
  tearDown(() => harness.dispose());

  EmptyState emptyState(WidgetTester tester) =>
      tester.widget<EmptyState>(find.byType(EmptyState));

  Future<void> pump(
    WidgetTester tester,
    Widget screen, {
    TunnelStatus status = const TunnelStatus.idle(),
    List<Override> extra = const <Override>[],
  }) async {
    await tester.pumpWidget(harness.wrap(screen, status: status, extra: extra));
    await settle(tester);
  }

  /// Lets a toast's own timer run out, so no pending timer fails the test.
  Future<void> expireToast(WidgetTester tester) async {
    await tester.pump(ToastMessenger.duration);
    await tester.pumpAndSettle();
  }

  Future<void> tapCopy(WidgetTester tester) async {
    await tester.tap(
      find.byWidgetPredicate(
        (widget) => widget is CommyIconButton && widget.icon == CommyIcons.copy,
      ),
    );
    await settle(tester);
  }

  Toast toast(WidgetTester tester) =>
      tester.widget<Toast>(find.byType(Toast).first);

  /// The fake core only snapshots connections while it runs; pinning the
  /// stream is how a test gets an empty list rather than a skeleton.
  Override noConnections() => connectionsProvider.overrideWith(
        (ref) => Stream<List<ConnectionInfo>>.value(const <ConnectionInfo>[]),
      );

  group('logs', () {
    Future<void> fillLog(int count) async {
      for (var index = 0; index < count; index++) {
        await harness.logRepository.append(
          LogLine(
            level: LogLevel.info,
            message: 'line $index',
            at: CommyTestHarness.now.add(Duration(seconds: index)),
          ),
        );
      }
    }

    void tallScreen(WidgetTester tester) {
      tester.view
        ..physicalSize = const Size(420, 800)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    testWidgets('clearing the log ends the pause', (tester) async {
      tallScreen(tester);
      await fillLog(80);
      await pump(tester, const LogsScreen());
      await tester.drag(find.byType(ListView).last, const Offset(0, 600));
      await settle(tester);

      await tester.tap(
        find.byWidgetPredicate(
          (widget) =>
              widget is CommyIconButton && widget.icon == CommyIcons.delete,
        ),
      );
      await settle(tester);

      expect(find.byType(LogLineView), findsNothing);
      expect(find.byType(EmptyState), findsOneWidget);
    });

    testWidgets('with animations off, "latest" jumps straight there',
        (tester) async {
      tallScreen(tester);
      await fillLog(80);
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      final dispatcher = tester.platformDispatcher;
      addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
      await pump(tester, const LogsScreen());
      await tester.drag(find.byType(ListView).last, const Offset(0, 600));
      await settle(tester);

      await tester.tap(find.text(t.diagnostics.toLatest(count: 0)));
      await settle(tester);

      expect(tester.takeException(), isNull);
      expect(find.textContaining('line 79'), findsOneWidget);
      expect(find.text(t.diagnostics.toLatest(count: 0)), findsNothing);
    });

    // A busy core moved every line under the reader's finger. Scrolled up,
    // the list holds still; the button counts what came in and goes back.
    testWidgets('reading pauses the list, and the button brings it back',
        (tester) async {
      tester.view
        ..physicalSize = const Size(420, 800)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Future<void> write(int index) => harness.logRepository.append(
            LogLine(
              level: LogLevel.info,
              message: 'line $index',
              at: CommyTestHarness.now.add(Duration(seconds: index)),
            ),
          );
      for (var index = 0; index < 80; index++) {
        await write(index);
      }
      await pump(tester, const LogsScreen());
      expect(find.text(t.diagnostics.toLatest(count: 0)), findsNothing);

      // Up, away from the newest line.
      await tester.drag(find.byType(ListView).last, const Offset(0, 600));
      await settle(tester);
      expect(find.text(t.diagnostics.toLatest(count: 0)), findsOneWidget);
      List<String> onScreen() => <String>[
            for (final element in find.byType(LogLineView).evaluate())
              (element.widget as LogLineView).line.message,
          ];
      final before = onScreen();

      await write(80);
      await write(81);
      await settle(tester);
      expect(find.text(t.diagnostics.toLatest(count: 2)), findsOneWidget);
      expect(find.textContaining('line 81'), findsNothing);
      // The same lines, not the same count of lines shifted by two.
      expect(onScreen(), before);

      await tapCopy(tester);
      expect(harness.clipboard.text, contains('line 79'));
      expect(harness.clipboard.text, isNot(contains('line 80')));
      await expireToast(tester);

      await tester.tap(find.text(t.diagnostics.toLatest(count: 2)));
      await tester.pumpAndSettle();
      expect(find.textContaining('line 81'), findsOneWidget);
      final toLatest = t.diagnostics.toLatest(count: 0);
      expect(find.text(toLatest), findsNothing);
    });

    testWidgets('with nothing written, the way out is the connect button',
        (tester) async {
      await pump(tester, const LogsScreen());

      final empty = emptyState(tester);
      expect(empty.actionLabel, t.diagnostics.goConnect);
      expect(empty.onAction, isNotNull);
    });

    testWidgets('a filter that matches nothing is undone on this screen',
        (tester) async {
      await harness.logRepository.append(
        LogLine(
          level: LogLevel.info,
          message: 'inbound/tun: started',
          at: CommyTestHarness.now,
        ),
      );
      await pump(tester, const LogsScreen());
      expect(find.byType(EmptyState), findsNothing);

      await tester.enterText(find.byType(TextField), 'no such line');
      await settle(tester);

      final empty = emptyState(tester);
      expect(empty.actionLabel, t.diagnostics.resetFilters);
      expect(find.text(t.diagnostics.logsFiltered), findsOneWidget);

      await tester.tap(find.text(t.diagnostics.resetFilters));
      await settle(tester);

      expect(find.byType(EmptyState), findsNothing);
    });

    testWidgets('copying an empty log says so instead of claiming success',
        (tester) async {
      // The export of an empty ring buffer is an empty string, not a
      // failure, so the button used to write "" to the clipboard and report
      // "скопировано" — the user walks off believing they have the log.
      await pump(tester, const LogsScreen());

      await tapCopy(tester);

      expect(toast(tester).message, t.diagnostics.logsEmpty);
      expect(toast(tester).tone, CommyTone.neutral);
      expect(harness.clipboard.text, isNull, reason: 'nothing to copy');
      await expireToast(tester);
    });

    testWidgets(
        'copy respects level, tag and text filters even with no matches',
        (tester) async {
      await harness.logRepository.appendAll([
        LogLine(
          level: LogLevel.warn,
          message: 'connection failed',
          tag: 'Outbound',
          at: CommyTestHarness.now,
        ),
        LogLine(
          level: LogLevel.info,
          message: 'a harmless outbound line',
          at: CommyTestHarness.now,
        ),
        LogLine(
          level: LogLevel.error,
          message: 'another error',
          at: CommyTestHarness.now,
        ),
      ]);
      await pump(tester, const LogsScreen());
      await tester.tap(find.text('WARN'));
      await tester.enterText(find.byType(SearchField), 'outBOUND');
      await settle(tester);
      await tapCopy(tester);
      final previous = harness.clipboard.text;
      expect(previous, contains('connection failed'));
      expect(previous, isNot(contains('harmless')));
      expect(previous, isNot(contains('another error')));
      await expireToast(tester);

      await tester.enterText(find.byType(SearchField), 'nonexistent');
      await settle(tester);
      await tapCopy(tester);
      expect(toast(tester).message, t.diagnostics.logsFiltered);
      expect(harness.clipboard.text, previous);
      await expireToast(tester);
    });

    testWidgets('a compact window keeps search and export usable',
        (tester) async {
      tester.view
        ..physicalSize = const Size(540, 320)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await fillLog(80);
      await pump(tester, const LogsScreen());
      await tester.enterText(find.byType(SearchField), 'line 6');
      tester.view.viewInsets = const FakeViewPadding(bottom: 160);
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.byType(SearchField), findsOneWidget);
      expect(find.byIcon(CommyIcons.externalLink), findsOneWidget);
      tester.view.resetViewInsets();
      await settle(tester);
      await tester.tap(find.byIcon(CommyIcons.externalLink));
      await settle(tester);
      expect(find.text(t.diagnostics.exportWarning.title), findsOneWidget);
      expect(
        find.textContaining(t.diagnostics.selectionWarning),
        findsOneWidget,
      );
    });

    testWidgets('save writes a UTF-8 snapshot of matching redacted lines only',
        (tester) async {
      tallScreen(tester);
      await harness.logRepository.appendAll([
        LogLine(
          level: LogLevel.warn,
          message: 'Повтор 11111111-2222-3333-4444-555555555555',
          at: CommyTestHarness.now,
        ),
        LogLine(
          level: LogLevel.info,
          message: 'private',
          at: CommyTestHarness.now,
        ),
      ]);
      await pump(tester, const LogsScreen());
      await tester.enterText(find.byType(SearchField), 'повтор');
      await settle(tester);
      await tester.tap(find.text(t.diagnostics.export));
      await tester.pumpAndSettle();
      await harness.logRepository.append(
        LogLine(
          level: LogLevel.warn,
          message: 'Повтор позже',
          at: CommyTestHarness.now,
        ),
      );
      await tester.tap(find.text(t.diagnostics.exportWarning.confirm));
      await settle(tester);
      final saved = harness.backupFiles.saved;
      expect(saved.keys, ['commy-logs.txt']);
      final text = utf8.decode(saved.values.single);
      expect(text, contains('Повтор'));
      expect(text, isNot(contains('11111111-2222-3333-4444-555555555555')));
      expect(text, isNot(contains('private')));
      expect(text, isNot(contains('позже')));
      expect(toast(tester).message, t.diagnostics.logsSaved);
      await expireToast(tester);
    });

    testWidgets('cancelling the confirmation or system picker writes nothing',
        (tester) async {
      tallScreen(tester);
      await fillLog(3);
      await pump(tester, const LogsScreen());
      await tester.tap(find.text(t.diagnostics.export));
      await tester.pumpAndSettle();
      expect(find.text(t.diagnostics.exportWarning.share), findsOneWidget);
      await tester.tap(find.text(t.diagnostics.exportWarning.cancel));
      await tester.pumpAndSettle();
      expect(harness.backupFiles.saved, isEmpty);
      harness.backupFiles.saveAccepted = false;
      await tester.tap(find.text(t.diagnostics.export));
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.diagnostics.exportWarning.confirm));
      await tester.pumpAndSettle();
      expect(harness.backupFiles.saved, isEmpty);
      expect(find.byType(Toast), findsNothing);
    });

    testWidgets('a clipboard that refuses is not reported as a success',
        (tester) async {
      // `write` returns a `Result` that this screen used to drop on the
      // floor, so a channel failure and a copy looked identical.
      await harness.logRepository.append(
        LogLine(
          level: LogLevel.info,
          message: 'inbound/tun: started',
          at: CommyTestHarness.now,
        ),
      );
      // A nested scope, not `extra`: Riverpod refuses the same provider
      // overridden twice in one container, and the harness pins the
      // clipboard already.
      await pump(
        tester,
        ProviderScope(
          overrides: <Override>[
            clipboardProvider.overrideWith((ref) => _DeadClipboard()),
          ],
          child: const LogsScreen(),
        ),
      );

      await tapCopy(tester);

      expect(toast(tester).tone, CommyTone.error);
      expect(toast(tester).message, isNot(t.diagnostics.copied));
      expect(toast(tester).message.trim(), isNotEmpty);
      await expireToast(tester);
    });

    testWidgets('a copy that works reports it through the shared toast',
        (tester) async {
      await harness.logRepository.append(
        LogLine(
          level: LogLevel.info,
          message: 'inbound/tun: started',
          at: CommyTestHarness.now,
        ),
      );
      await pump(tester, const LogsScreen());

      await tapCopy(tester);

      expect(toast(tester).message, t.diagnostics.copied);
      expect(harness.clipboard.text, contains('inbound/tun: started'));
      await expireToast(tester);
    });
  });

  group('connections', () {
    testWidgets('with the tunnel down, the way out is the connect button',
        (tester) async {
      await pump(
        tester,
        const ConnectionsScreen(),
        extra: <Override>[noConnections()],
      );

      final empty = emptyState(tester);
      expect(empty.actionLabel, t.diagnostics.goConnect);
      expect(empty.onAction, isNotNull);
    });

    testWidgets('with the tunnel up, the action asks the core again',
        (tester) async {
      await pump(
        tester,
        const ConnectionsScreen(),
        status: TunnelStatus.connected(since: CommyTestHarness.now),
        extra: <Override>[noConnections()],
      );

      expect(emptyState(tester).actionLabel, t.diagnostics.refresh);

      await tester.tap(find.text(t.diagnostics.refresh));
      await settle(tester);

      // Still nothing to show, and still a way out — not a skeleton.
      expect(emptyState(tester).actionLabel, t.diagnostics.refresh);
    });
  });

  testWidgets('config: nothing built yet points at the connect button',
      (tester) async {
    await pump(tester, const ConfigScreen());

    final empty = emptyState(tester);
    expect(empty.actionLabel, t.diagnostics.goConnect);
    expect(empty.onAction, isNotNull);
  });

  /// Imports a link and connects through it, whatever the core makes of it.
  ///
  /// The listener is not optional. Nothing on this screen watches the node
  /// list, and a provider nobody listens to is disposed between reads, so the
  /// preview the controller builds after a connect came back null without it.
  Future<ProviderContainer> connectOnce(WidgetTester tester) async {
    const link = 'vless://11111111-2222-3333-4444-555555555555'
        '@nl-03.example.net:443?security=reality&type=tcp'
        '&pbk=xJ7bV3nQmR0cTfKzL2sYd8HqPwE1oUiA5gN6vB4rC9k'
        '&sid=ab12cd34#Amsterdam%2003';
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ConfigScreen)),
      listen: false,
    );
    final subscription = container.listen(nodesProvider, (_, __) {});
    addTearDown(subscription.close);
    final nodeId = await container
        .read(importControllerProvider.notifier)
        .importText(link);
    await settle(tester);
    await container
        .read(tunnelControllerProvider.notifier)
        .connect(nodeId: nodeId);
    await settle(tester);
    return container;
  }

  /// Gets a real document onto the config tab: import a link, connect.
  Future<ProviderContainer> buildConfig(WidgetTester tester) async {
    final container = await connectOnce(tester);
    expect(find.byType(SelectableText), findsOneWidget);
    return container;
  }

  /// Stops the tunnel the config was built from.
  ///
  /// The fake core ticks traffic every 50ms while it is up, and a widget test
  /// that ends with that timer alive fails on the pending timer rather than
  /// on its own assertions.
  Future<void> stopTunnel(WidgetTester tester, ProviderContainer c) async {
    await c.read(tunnelControllerProvider.notifier).disconnect();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
  }

  /// What the core says when it will not take a document. The UUID stands
  /// for any credential a complaint may quote, and must not reach the screen.
  const refusal = ConfigInvalidFailure(
    'outbounds[0]: uuid 11111111-2222-3333-4444-555555555555 is not allowed',
  );

  ErrorBanner banner(WidgetTester tester) =>
      tester.widget<ErrorBanner>(find.byType(ErrorBanner));

  // "Show the config" on a refused connect lands on this tab, which read the
  // last document that worked and nothing else. After a first connect it
  // said nothing had been built and pointed at the connect that had just
  // failed.
  testWidgets('config: a connect the core refused shows what it refused',
      (tester) async {
    await pump(tester, const ConfigScreen());
    harness.core.failOn(FakeCoreStep.start, refusal);

    final container = await connectOnce(tester);

    final state = container.read(tunnelControllerProvider);
    expect(state.failure, refusal);
    expect(state.configRefused, isTrue);
    expect(state.lastConfig, isNull, reason: 'nothing was accepted');
    expect(state.rejectedConfig, isNotNull);
    expect(find.byType(SelectableText), findsOneWidget);
    expect(banner(tester).title, t.diagnostics.configRefused);
    expect(banner(tester).message, contains('outbounds[0]'));
    expect(
      banner(tester).message,
      isNot(contains('11111111-2222-3333-4444-555555555555')),
    );
    expect(find.text(t.diagnostics.configEmpty), findsNothing);
  });

  // After a refused reload the tunnel runs on, on the previous document. The
  // tab showed that one as if it were the answer to "show the config".
  testWidgets('config: a reload the core refused shows the refused document',
      (tester) async {
    // The status the fake core reports, not a pinned one: a reload only runs
    // on a tunnel that is up.
    await tester.pumpWidget(harness.wrap(const ConfigScreen()));
    await settle(tester);
    final status = ProviderScope.containerOf(
      tester.element(find.byType(ConfigScreen)),
      listen: false,
    ).listen(coreStatusProvider, (_, __) {});
    addTearDown(status.close);
    final container = await buildConfig(tester);
    await tester.pump(const Duration(milliseconds: 100));
    final running = container.read(tunnelControllerProvider).lastConfig;
    harness.core.failOn(FakeCoreStep.reload, refusal);
    // A different document from the one running, so the test can tell
    // which of the two the tab shows.
    await container
        .read(settingsControllerProvider.notifier)
        .setLogLevel(LogLevel.debug);
    await settle(tester);

    final reloaded =
        await container.read(tunnelControllerProvider.notifier).reload();
    await settle(tester);

    expect(reloaded, isFalse);
    final state = container.read(tunnelControllerProvider);
    expect(state.lastConfig, same(running), reason: 'still the one running');
    expect(state.rejectedConfig, isNotNull);
    expect(state.rejectedConfig, isNot(running));
    expect(banner(tester).title, t.diagnostics.configRefused);

    harness.core.clearFailures();
    await stopTunnel(tester, container);
  });

  // ConfigInvalidFailure is also how the Clash API answers a switch to an
  // outbound it does not know, and its way out leads here all the same. The
  // tunnel is up on the document below and nothing refused it: a banner
  // saying no configuration could be built was a headline about something
  // that never happened.
  testWidgets('config: a switch the core turned away is not a refusal',
      (tester) async {
    await tester.pumpWidget(harness.wrap(const ConfigScreen()));
    await settle(tester);
    final status = ProviderScope.containerOf(
      tester.element(find.byType(ConfigScreen)),
      listen: false,
    ).listen(coreStatusProvider, (_, __) {});
    addTearDown(status.close);
    final container = await buildConfig(tester);
    await tester.pump(const Duration(milliseconds: 100));
    final running = container.read(tunnelControllerProvider).lastConfig;
    final node = container.read(nodesProvider).requireValue.single;
    const turnedAway = ConfigInvalidFailure('No such outbound or group');
    harness.core.failOn(FakeCoreStep.select, turnedAway);

    await container.read(tunnelControllerProvider.notifier).selectNode(node);
    await settle(tester);

    final state = container.read(tunnelControllerProvider);
    expect(state.failure, turnedAway);
    expect(state.configRefused, isFalse);
    expect(state.lastConfig, same(running));
    expect(find.byType(ErrorBanner), findsNothing);
    expect(find.byType(SelectableText), findsOneWidget);

    harness.core.clearFailures();
    await stopTunnel(tester, container);
  });

  // The other failure of that type with the tunnel up: a check whose probe
  // URL is not one. What runs is the document on the tab, and it is shown
  // as it was before the check, with no word about a build.
  testWidgets('config: a check with no probe URL leaves the running config',
      (tester) async {
    await pump(
      tester,
      const ConfigScreen(),
      extra: <Override>[
        tunnelControllerProvider.overrideWith(
          () => _PinnedTunnel(
            const TunnelActionState(
              failure: ConfigInvalidFailure(
                'Latency probe URL is not configured',
              ),
              lastConfig: CoreConfig(<String, Object?>{
                'log': <String, Object?>{'level': 'info'},
              }),
            ),
          ),
        ),
      ],
    );

    expect(find.byType(ErrorBanner), findsNothing);
    expect(find.byType(EmptyState), findsNothing);
    expect(find.byType(SelectableText), findsOneWidget);
  });

  testWidgets('config: a document the builder refused says why',
      (tester) async {
    await pump(
      tester,
      const ConfigScreen(),
      extra: <Override>[
        tunnelControllerProvider.overrideWith(
          () => _PinnedTunnel(
            const TunnelActionState(
              failure: ConfigInvalidFailure(
                'REALITY public key must be 32 bytes',
              ),
              configRefused: true,
            ),
          ),
        ),
      ],
    );

    final empty = emptyState(tester);
    expect(empty.title, t.diagnostics.configNotBuilt);
    expect(empty.message, 'REALITY public key must be 32 bytes');
    expect(empty.actionLabel, t.error.openLogs);
    expect(empty.onAction, isNotNull);
  });

  Finder icon(IconData glyph) => find.byWidgetPredicate(
        (widget) => widget is CommyIconButton && widget.icon == glyph,
      );

  testWidgets('config search jumps both ways and treats punctuation literally',
      (tester) async {
    tester.view
      ..physicalSize = const Size(390, 650)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final document = [
      'needle[0] first',
      ...List.filled(90, 'a normal line'),
      '${'wide ' * 60}Needle[0] second',
    ].join('\n');
    await pump(tester, ConfigViewer(text: document, onCopy: () {}));
    await tester.tap(icon(CommyIcons.search));
    await settle(tester);
    await tester.enterText(
      find.descendant(
        of: find.byType(SearchField),
        matching: find.byType(EditableText),
      ),
      'needle[0]',
    );
    await settle(tester);
    expect(
      find.text(t.diagnostics.matchPosition(current: 1, total: 2)),
      findsOneWidget,
    );
    await tester.tap(icon(CommyIcons.chevronUp));
    await settle(tester);
    expect(
      find.text(t.diagnostics.matchPosition(current: 2, total: 2)),
      findsOneWidget,
    );
    final moved = tester
        .stateList<ScrollableState>(find.byType(Scrollable))
        .where((scroll) => scroll.position.pixels > 0);
    expect(
      moved.map((scroll) => scroll.position.axis),
      containsAll(Axis.values),
    );
    await tester.tap(icon(CommyIcons.chevronDown));
    await settle(tester);
    expect(
      find.text(t.diagnostics.matchPosition(current: 1, total: 2)),
      findsOneWidget,
    );
    await tester.tap(icon(CommyIcons.chevronLeft));
    await settle(tester);
    expect(find.byType(SearchField), findsNothing);
    expect(find.byType(SelectableText), findsOneWidget);
  });

  testWidgets(
      'large config lays out only nearby lines and reveals distant hits',
      (tester) async {
    tester.view
      ..physicalSize = const Size(390, 650)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final document = [
      'needle[0] first',
      ...List.filled(10000, 'a normal line'),
      '${'wide 世界 ' * 60}Needle[0] second',
    ].join('\n');
    String? copied;
    await pump(
      tester,
      ConfigViewer(text: document, onCopy: () => copied = document),
    );

    Finder line(String value) => find.textContaining(value, findRichText: true);
    expect(line('first'), findsOneWidget);
    expect(line('second'), findsNothing);
    expect(line('a normal line').evaluate().length, inInclusiveRange(1, 100));
    await tester.tap(icon(CommyIcons.search));
    await settle(tester);
    await tester.enterText(
      find.descendant(
        of: find.byType(SearchField),
        matching: find.byType(EditableText),
      ),
      'needle[0]',
    );
    await settle(tester);

    void checkHit(String name, String query) {
      final hit = line(name);
      expect(hit, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(hit);
      final start = paragraph.text.toPlainText().indexOf(query);
      expect(start, isNonNegative);
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: start + query.length),
      );
      expect(boxes, isNotEmpty);
      final bounds = tester.getRect(find.byType(ListView));
      final center = paragraph.localToGlobal(boxes.first.toRect().center);
      expect(bounds.contains(center), isTrue);
      expect(center.dx, inInclusiveRange(0, 390));
    }

    checkHit('first', 'needle[0]');
    await tester.tap(icon(CommyIcons.chevronDown));
    await settle(tester);
    expect(
      find.text(t.diagnostics.matchPosition(current: 2, total: 2)),
      findsOneWidget,
    );
    checkHit('second', 'Needle[0]');
    expect(line('first'), findsNothing);
    await tester.tap(icon(CommyIcons.chevronUp));
    await settle(tester);
    checkHit('first', 'needle[0]');
    expect(line('second'), findsNothing);
    await tapCopy(tester);
    expect(copied, document);
  });

  testWidgets('large config copies selected lines with their original breaks',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map<Object?, Object?>)['text'] as String?;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final document = [
      'alpha',
      'bravo',
      'charlie',
      ...List.filled(2000, 'not selected'),
    ].join('\n');
    await pump(tester, ConfigViewer(text: document, onCopy: () {}));
    Rect bounds(String name) =>
        tester.getRect(find.textContaining(name, findRichText: true));
    final from = bounds('alpha').centerLeft + const Offset(1, 0);
    final to = bounds('charlie').center;
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.down(from);
    await tester.pump();
    await mouse.moveTo(to);
    await tester.pump();
    await mouse.up();
    await settle(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
    expect(copied, startsWith('alpha\nbravo\ncharlie'));
    expect(copied, isNot(contains('not selected')));

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
    expect(copied?.length, document.length);
    expect(copied, document);
  });

  testWidgets('config search never indexes the raw credentials',
      (tester) async {
    await pump(tester, const ConfigScreen());
    final container = await buildConfig(tester);
    await tester.tap(icon(CommyIcons.search));
    await settle(tester);
    final input = find.descendant(
      of: find.byType(SearchField),
      matching: find.byType(EditableText),
    );
    await tester.enterText(input, '11111111-2222-3333-4444-555555555555');
    await settle(tester);
    expect(find.text(t.diagnostics.logsFiltered), findsOneWidget);
    await tester.enterText(input, 'outbounds');
    await settle(tester);
    expect(find.text(t.diagnostics.logsFiltered), findsNothing);
    await tapCopy(tester);
    expect(harness.clipboard.text, contains('[redacted]'));
    expect(harness.clipboard.text, contains('outbounds'));
    await expireToast(tester);
    await stopTunnel(tester, container);
  });

  testWidgets('config: copying says it happened, and copies the redacted text',
      (tester) async {
    // The write was fire-and-forget with no message of any kind: the only
    // button on the tab looked exactly as broken when it worked as when it
    // failed. The second half of the assertion is rule R3 — what reaches the
    // clipboard is the redacted document, not the one with the UUID in it.
    await pump(tester, const ConfigScreen());
    final container = await buildConfig(tester);

    await tapCopy(tester);

    expect(toast(tester).message, t.diagnostics.copied);
    expect(harness.clipboard.text, contains('outbounds'));
    expect(
      harness.clipboard.text,
      isNot(contains('11111111-2222-3333-4444-555555555555')),
      reason: 'a copied config must not carry the credential',
    );
    await expireToast(tester);
    await stopTunnel(tester, container);
  });

  testWidgets('config: private addresses stay out of copies until revealed',
      (tester) async {
    await pump(tester, const ConfigScreen());
    final container = await buildConfig(tester);
    const host = 'nl-03.example.net';
    const id = '11111111-2222-3333-4444-555555555555';
    String displayed() =>
        tester.widget<SelectableText>(find.byType(SelectableText)).data!;
    expect(displayed(), isNot(contains(host)));
    expect(displayed(), contains(Redact.serverPlaceholder));
    await tapCopy(tester);
    expect(harness.clipboard.text, displayed());
    await expireToast(tester);

    await tester.tap(icon(CommyIcons.show));
    await settle(tester);
    expect(displayed(), contains(host));
    expect(displayed(), isNot(contains(id)));
    await tapCopy(tester);
    expect(harness.clipboard.text, displayed());
    await expireToast(tester);

    await tester.tap(icon(CommyIcons.hide));
    await settle(tester);
    expect(displayed(), isNot(contains(host)));
    await tester.tap(icon(CommyIcons.search));
    await settle(tester);
    await tester.enterText(
      find.descendant(
        of: find.byType(SearchField),
        matching: find.byType(EditableText),
      ),
      host,
    );
    await settle(tester);
    expect(find.text(t.diagnostics.logsFiltered), findsOneWidget);
    await tapCopy(tester);
    expect(harness.clipboard.text, isNot(contains(host)));
    await expireToast(tester);
    await stopTunnel(tester, container);
  });

  testWidgets('config: backgrounding conceals a revealed address and query',
      (tester) async {
    await pump(tester, const ConfigScreen());
    final container = await buildConfig(tester);
    await tester.tap(icon(CommyIcons.show));
    await settle(tester);
    await tester.tap(icon(CommyIcons.search));
    await settle(tester);
    await tester.enterText(
      find.descendant(
        of: find.byType(SearchField),
        matching: find.byType(EditableText),
      ),
      'nl-03.example.net',
    );
    await settle(tester);
    container.read(appVisibleProvider.notifier).hide();
    await settle(tester);
    container.read(appVisibleProvider.notifier).show();
    await settle(tester);
    expect(icon(CommyIcons.show), findsOneWidget);
    expect(find.byType(SearchField), findsNothing);
    await tapCopy(tester);
    expect(harness.clipboard.text, isNot(contains('nl-03.example.net')));
    await expireToast(tester);
    await stopTunnel(tester, container);
  });

  testWidgets('config: the address in a refusal follows its document',
      (tester) async {
    await pump(tester, const ConfigScreen());
    const host = 'nl-03.example.net';
    harness.core.failOn(
      FakeCoreStep.start,
      const ConfigInvalidFailure('outbounds[0]: unknown server $host'),
    );
    final container = await connectOnce(tester);
    expect(banner(tester).message, isNot(contains(host)));
    expect(banner(tester).message, contains('outbounds[0]'));
    await tester.tap(icon(CommyIcons.show));
    await settle(tester);
    expect(banner(tester).message, contains(host));
    harness.core.clearFailures();
    await stopTunnel(tester, container);
  });

  testWidgets('config: a clipboard that refuses is reported, not swallowed',
      (tester) async {
    await pump(
      tester,
      ProviderScope(
        overrides: <Override>[
          clipboardProvider.overrideWith((ref) => _DeadClipboard()),
        ],
        child: const ConfigScreen(),
      ),
    );
    final container = await buildConfig(tester);

    await tapCopy(tester);

    expect(toast(tester).tone, CommyTone.error);
    expect(toast(tester).message, isNot(t.diagnostics.copied));
    await expireToast(tester);
    await stopTunnel(tester, container);
  });

  testWidgets('stats: no samples yet points at the connect button',
      (tester) async {
    await pump(tester, const StatsScreen());

    final empty = emptyState(tester);
    expect(empty.actionLabel, t.diagnostics.goConnect);
    expect(empty.onAction, isNotNull);
  });

  testWidgets('stats: a recorded day is shown without a live tunnel',
      (tester) async {
    final now = CommyTestHarness.now;
    final withDays = CommyTestHarness(
      trafficDays: <TrafficDay>[
        TrafficDay(
          day: DateTime(now.year, now.month, now.day),
          scope: TrafficDay.allScope,
          upBytes: 1024,
          downBytes: 4096,
        ),
      ],
    );
    addTearDown(withDays.dispose);

    await tester.pumpWidget(
      withDays.wrap(const StatsScreen(), status: const TunnelStatus.idle()),
    );
    await settle(tester);

    expect(find.byType(EmptyState), findsNothing);
    // Section labels are drawn in capitals.
    expect(find.text(t.diagnostics.statsDays), findsOneWidget);
    expect(
      find.text(CommyByteFormat.bytes(5120, locale: t.flutterLocale)),
      findsOneWidget,
    );
    // The live sections have nothing to say with the tunnel down.
    expect(find.text(t.diagnostics.statsWindow), findsNothing);
  });
}

/// A clipboard the platform channel refuses to write to.
class _DeadClipboard implements ClipboardPort {
  @override
  Future<Result<String?, CommyFailure>> read() async =>
      const Ok<String?, CommyFailure>(null);

  @override
  Future<Result<void, CommyFailure>> write(String value) async =>
      const Err<void, CommyFailure>(
        StorageFailure('clipboard channel unavailable'),
      );
}

/// A tunnel controller frozen at [_state], so the tab can be drawn for a
/// failure no fake core produces.
class _PinnedTunnel extends TunnelController {
  _PinnedTunnel(this._state);

  final TunnelActionState _state;

  @override
  TunnelActionState build() => _state;
}
