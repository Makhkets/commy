import 'dart:async';
import 'dart:io';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/i18n/failure_text.dart';
import 'package:commy/src/router/app_router.dart';
import 'package:commy/src/router/app_routes.dart';
import 'package:commy/src/state/auto_refresh_notice.dart';
import 'package:commy/src/state/measurement_controller.dart';
import 'package:commy/src/state/measurement_report.dart';
import 'package:commy/src/state/tunnel_controller.dart';
import 'package:commy/src/widgets/async_section.dart';
import 'package:commy/src/widgets/failure_view.dart';
import 'package:commy/src/widgets/notice_host.dart';
import 'package:commy/src/widgets/settings_tile.dart';
import 'package:commy/src/widgets/toast_messenger.dart';
import 'package:commy_core/commy_core.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../support/commy_test_app.dart';

/// The five widgets every screen leans on and nothing tested.
///
/// They are shared, so a regression in any of them is a regression in a dozen
/// screens at once, and each of them owns a promise docs/05-ux-flows.md makes:
///
/// * `FailureView` is the only place the shape that document asks for — a
///   cause in plain language, an action, and a way to the logs — is spelled
///   out, and `FailureText` is the only place a failure turns into words. A
///   variant that fell out of that mapping would ship as a blank screen with
///   a button on it, or as a button that goes somewhere else.
/// * `AsyncSection` owns three of the four mandatory states, including the
///   rule that a refresh keeps the content instead of flashing a skeleton.
/// * `SettingsTile` without a handler has to look inert — a row that drew a
///   chevron and swallowed the tap was a real bug — and `SettingsSection`
///   draws the seams between rows that every settings screen is made of.
/// * `ToastMessenger` and `NoticeHost` are what turned a pile of results
///   written to state and read by nobody into something the user sees.
void main() {
  final t = Translations();

  late CommyTestHarness harness;

  setUp(() => harness = CommyTestHarness());
  tearDown(() => harness.dispose());

  Future<void> pumpScreen(
    WidgetTester tester,
    Widget child, {
    List<Override> extra = const <Override>[],
  }) async {
    await tester.pumpWidget(harness.wrap(child, extra: extra));
    await settle(tester);
  }

  /// Lets the snack bar's own three-second timer run out.
  ///
  /// Without it the toast is still up when the tree is torn down, and the
  /// pending timer fails the test rather than the widget.
  Future<void> expireToast(WidgetTester tester) async {
    await tester.pump(ToastMessenger.duration);
    await tester.pumpAndSettle();
  }

  group('FailureView', () {
    final failures = <({
      String code,
      CommyFailure failure,
      String message,
      String actionLabel,
      FailureAction action,
      bool hasLogLink,
    })>[
      (
        code: 'subscription_unreachable',
        failure: CommyFailure.subscriptionUnreachable(
          url: Uri.parse('https://panel.example.net/sub/token'),
          cause: 'connection refused',
        ),
        message: t.error.subscriptionUnreachable.message,
        actionLabel: t.error.subscriptionUnreachable.action,
        action: FailureAction.retry,
        hasLogLink: true,
      ),
      (
        code: 'subscription_malformed',
        failure: const CommyFailure.subscriptionMalformed('not base64'),
        message: t.error.subscriptionMalformed.message,
        actionLabel: t.error.subscriptionMalformed.action,
        action: FailureAction.openLogs,
        hasLogLink: false,
      ),
      (
        code: 'unsupported_protocol',
        failure: const CommyFailure.unsupportedProtocol('sstp'),
        message: t.error.unsupportedProtocol.message(scheme: 'sstp'),
        actionLabel: t.error.unsupportedProtocol.action,
        action: FailureAction.openLogs,
        hasLogLink: false,
      ),
      (
        code: 'config_invalid',
        failure: const CommyFailure.configInvalid('no outbound'),
        message: t.error.configInvalid.message,
        actionLabel: t.error.configInvalid.action,
        action: FailureAction.openConfig,
        hasLogLink: true,
      ),
      (
        code: 'permission_denied',
        failure: const CommyFailure.permissionDenied(),
        message: t.error.permissionDenied.message,
        actionLabel: t.error.permissionDenied.action,
        action: FailureAction.retry,
        hasLogLink: true,
      ),
      (
        code: 'helper_unavailable',
        failure: const CommyFailure.helperUnavailable(),
        message: t.error.helperUnavailable.message,
        actionLabel: t.error.helperUnavailable.action,
        action: FailureAction.retry,
        hasLogLink: true,
      ),
      (
        code: 'core_crashed',
        failure: const CommyFailure.coreCrashed('panic: nil map'),
        message: t.error.coreCrashed.message,
        actionLabel: t.error.coreCrashed.action,
        action: FailureAction.openLogs,
        hasLogLink: false,
      ),
      (
        code: 'storage',
        failure: const CommyFailure.storage('disk full'),
        message: t.error.storage.message,
        actionLabel: t.error.storage.action,
        action: FailureAction.retry,
        hasLogLink: true,
      ),
      (
        code: 'unknown',
        failure: const CommyFailure.unknown('boom', StackTrace.empty),
        message: t.error.unknown.message,
        actionLabel: t.error.unknown.action,
        action: FailureAction.openLogs,
        hasLogLink: false,
      ),
    ];

    for (final entry in failures) {
      testWidgets('${entry.code} gets a cause, an action and the logs',
          (tester) async {
        await pumpScreen(tester, FailureView(failure: entry.failure));

        // The failure's own stable code is what the translation is keyed to;
        // asserting it here ties the row of this table to the variant.
        expect(entry.failure.code, entry.code);

        final empty = tester.widget<EmptyState>(find.byType(EmptyState));
        expect(empty.title, t.error.title);
        // Read off the widget rather than through `find.text`: the unknown
        // failure's sentence is the same string as the headline, and a
        // finder would happily pass on the headline alone.
        expect(empty.message, entry.message);
        expect(empty.message?.trim(), isNotEmpty);

        final buttons =
            tester.widgetList<CommyButton>(find.byType(CommyButton)).toList();
        expect(buttons.first.label, entry.actionLabel);
        expect(buttons.first.label.trim(), isNotEmpty);
        // Two buttons when the primary action retries or opens the config,
        // one when it already lands in the logs — the same screen twice is
        // noise, the logs missing entirely is an unfinished error.
        expect(buttons, hasLength(entry.hasLogLink ? 2 : 1));
        if (entry.hasLogLink) {
          expect(buttons.last.label, t.error.openLogs);
          expect(buttons.last.variant, CommyButtonVariant.ghost);
        }
      });
    }

    testWidgets('a file that could not be read says so, and offers a re-pick',
        (tester) async {
      // The pick worked and the read threw, which the import path wraps in an
      // `unknown` failure. Rendered as "something went wrong" it sent the one
      // user who could have fixed it on the spot to the log tab; the sentence
      // for it had been sitting in both locales, used nowhere.
      await pumpScreen(
        tester,
        const FailureView(
          failure: CommyFailure.unknown(
            FileSystemException('no such file'),
            StackTrace.empty,
          ),
        ),
      );

      final empty = tester.widget<EmptyState>(find.byType(EmptyState));
      expect(empty.message, t.import.file.unreadable);
      expect(
        tester
            .widgetList<CommyButton>(find.byType(CommyButton))
            .map((button) => button.label),
        <String>[t.common.retry, t.error.openLogs],
      );
    });

    test('the unreadable-file sentence is a sentence in both languages',
        () async {
      // Same guard as the table's own both-languages loop: a key that only
      // exists in `ru` renders as an empty banner in `en`.
      const failure = CommyFailure.unknown(
        FileSystemException('no such file'),
        StackTrace.empty,
      );
      for (final locale in AppLocale.values) {
        final strings = await locale.build();
        final text = FailureText.of(failure, strings);
        expect(
          text.message.trim(),
          isNotEmpty,
          reason: 'unreadable file has no sentence in ${locale.languageCode}',
        );
        expect(
          text.message,
          isNot(strings.error.unknown.message),
          reason: 'unreadable file fell back to the generic sentence',
        );
        expect(text.actionLabel.trim(), isNotEmpty);
      }
    });

    testWidgets('the primary action retries in place when it has no route',
        (tester) async {
      var retries = 0;
      await pumpScreen(
        tester,
        FailureView(
          failure: const CommyFailure.permissionDenied(),
          onRetry: () => retries++,
        ),
      );

      await tester.tap(find.text(t.error.permissionDenied.action));
      await settle(tester);

      expect(retries, 1);
    });

    testWidgets('a primary action with a route goes there instead of retrying',
        (tester) async {
      // `configInvalid` is the one failure whose button lands on the
      // generated config rather than on the logs. An `_act` that lost the
      // route branch would quietly call `onRetry` here — rebuilding the same
      // broken configuration — and every other test in this group would
      // still pass.
      var retries = 0;
      await pumpScreen(
        tester,
        FailureView(
          failure: const CommyFailure.configInvalid('no outbound'),
          onRetry: () => retries++,
        ),
      );

      await tester.tap(find.text(t.error.configInvalid.action));
      await settle(tester);

      expect(retries, 0);
      // The harness stands no router up, so the attempt is what is visible.
      expect(
        tester.takeException(),
        isA<FlutterError>().having(
          (error) => error.message,
          'message',
          contains('GoRouter'),
        ),
        reason: '${AppRoutes.diagnosticsConfig} has to be handed over',
      );
    });

    test('every failure says something in both languages', () async {
      // A missing key renders as an empty string rather than as a crash, so
      // the only thing standing between a forgotten translation and a blank
      // error screen is this loop. `build` rather than `buildSync`: the
      // English bundle is a deferred library, exactly as the app loads it.
      for (final locale in AppLocale.values) {
        final strings = await locale.build();
        for (final entry in failures) {
          final text = FailureText.of(entry.failure, strings);
          expect(
            text.message.trim(),
            isNotEmpty,
            reason: '${entry.code} has no message in ${locale.languageCode}',
          );
          expect(
            text.actionLabel.trim(),
            isNotEmpty,
            reason: '${entry.code} has no action in ${locale.languageCode}',
          );
        }
      }
    });

    test('every failure points its button at the right place', () {
      // The button count above separates "opens the logs" from the other
      // two, and nothing else does: a mapping that turned the VPN permission
      // prompt into a jump to the config tab would keep the same label, the
      // same sentence and the same two buttons, and simply stop asking for
      // the permission.
      for (final entry in failures) {
        expect(
          FailureText.of(entry.failure, t).action,
          entry.action,
          reason: '${entry.code} sends its button somewhere else',
        );
      }
    });

    test('the routes an error action offers are real tabs', () {
      // A button that navigates to a path the router does not serve leaves
      // the user exactly where they were, which is worse than no button.
      expect(FailureAction.retry.route, isNull);
      expect(FailureAction.openLogs.route, AppRoutes.diagnosticsLogs);
      expect(FailureAction.openConfig.route, AppRoutes.diagnosticsConfig);
      expect(
        <String?>[
          FailureAction.openLogs.route,
          FailureAction.openConfig.route,
        ],
        everyElement(isIn(AppRoutes.diagnosticsTabs)),
      );
    });
  });

  group('FailureBanner', () {
    testWidgets('keeps the cause, the action and the way to the logs',
        (tester) async {
      var retries = 0;
      await pumpScreen(
        tester,
        FailureBanner(
          failure: const CommyFailure.helperUnavailable(),
          onRetry: () => retries++,
        ),
      );

      final banner = tester.widget<ErrorBanner>(find.byType(ErrorBanner));
      expect(banner.message, t.error.helperUnavailable.message);
      expect(banner.actionLabel, t.error.helperUnavailable.action);
      // The banner sits over content that is still usable, so the quiet link
      // to the logs is the only route out of it.
      expect(find.text(t.error.openLogs), findsOneWidget);

      await tester.tap(find.text(t.error.helperUnavailable.action));
      await settle(tester);

      expect(retries, 1);
    });

    testWidgets('can be dismissed only when someone is listening',
        (tester) async {
      await pumpScreen(
        tester,
        const FailureBanner(failure: CommyFailure.permissionDenied()),
      );
      expect(find.byIcon(CommyIcons.close), findsNothing);

      var dismissals = 0;
      await pumpScreen(
        tester,
        FailureBanner(
          failure: const CommyFailure.permissionDenied(),
          onDismiss: () => dismissals++,
        ),
      );

      await tester.tap(find.byIcon(CommyIcons.close));
      await settle(tester);

      expect(dismissals, 1);
    });

    testWidgets('an action that is already a route does not offer the logs',
        (tester) async {
      // `_act` is a second copy of the same three lines the full-screen view
      // has, so it can rot on its own. A crashed core is the case where the
      // action is the log route: one button, and it has to navigate rather
      // than retry a core that just died.
      var retries = 0;
      await pumpScreen(
        tester,
        FailureBanner(
          failure: const CommyFailure.coreCrashed('panic: nil map'),
          onRetry: () => retries++,
        ),
      );

      // The ghost link is the only `CommyButton` this banner ever adds, so
      // its absence is the assertion — the primary action here is worded
      // "open the logs" itself, and a second one saying the same words is
      // exactly what `needsLogRoute` exists to prevent.
      expect(find.byType(CommyButton), findsNothing);
      expect(find.text(t.error.coreCrashed.action), findsOneWidget);

      await tester.tap(find.text(t.error.coreCrashed.action));
      await settle(tester);

      expect(retries, 0);
      expect(
        tester.takeException(),
        isA<FlutterError>().having(
          (error) => error.message,
          'message',
          contains('GoRouter'),
        ),
        reason: '${AppRoutes.diagnosticsLogs} has to be handed over',
      );
    });
  });

  group('AsyncSection', () {
    Widget section(
      AsyncValue<String> value, {
      VoidCallback? onRetry,
    }) {
      return AsyncSection<String>(
        value: value,
        skeleton: const Text(_skeletonMarker),
        onRetry: onRetry,
        builder: (context, data) => Text(data),
      );
    }

    testWidgets('shows the shape of the answer while it loads', (tester) async {
      await pumpScreen(tester, section(const AsyncLoading<String>()));

      expect(find.text(_skeletonMarker), findsOneWidget);
      expect(find.text(_contentMarker), findsNothing);
    });

    testWidgets('shows the content once there is some', (tester) async {
      await pumpScreen(
        tester,
        section(const AsyncData<String>(_contentMarker)),
      );

      expect(find.text(_contentMarker), findsOneWidget);
      expect(find.text(_skeletonMarker), findsNothing);
    });

    testWidgets('a refresh keeps the content instead of flashing a skeleton',
        (tester) async {
      // Through a real provider rather than a hand-built `AsyncValue`: the
      // refreshing state is Riverpod's to produce, and the point is that this
      // section reads it the way Riverpod hands it over.
      final answers = <Completer<String>>[];
      final source = FutureProvider<String>((ref) {
        final answer = Completer<String>();
        answers.add(answer);
        return answer.future;
      });
      late WidgetRef sectionRef;

      await pumpScreen(
        tester,
        Consumer(
          builder: (context, ref, child) {
            sectionRef = ref;
            return section(ref.watch(source));
          },
        ),
      );
      expect(find.text(_skeletonMarker), findsOneWidget);

      answers.single.complete(_contentMarker);
      await settle(tester);
      expect(find.text(_contentMarker), findsOneWidget);

      sectionRef.invalidate(source);
      await settle(tester);

      // Every one of these sections sits on a stream that re-emits: a
      // skeleton on each refresh would make the connections tab strobe.
      expect(find.text(_contentMarker), findsOneWidget);
      expect(find.text(_skeletonMarker), findsNothing);

      answers.last.complete(_contentMarker);
      await settle(tester);
    });

    testWidgets('an error keeps the typed failure rather than flattening it',
        (tester) async {
      // The core throws `CoreClientException`, Riverpod hands the section
      // whatever was thrown, and only `failureOf` knows how to get the
      // classified failure back out. Without it every failure on every
      // screen would read as the catch-all "something went wrong".
      await pumpScreen(
        tester,
        section(
          const AsyncError<String>(
            CoreClientException(CommyFailure.permissionDenied()),
            StackTrace.empty,
          ),
        ),
      );

      final empty = tester.widget<EmptyState>(find.byType(EmptyState));
      expect(empty.message, t.error.permissionDenied.message);
      expect(find.text(_skeletonMarker), findsNothing);
    });

    testWidgets('the error state retries what produced it', (tester) async {
      var retries = 0;
      await pumpScreen(
        tester,
        section(
          const AsyncError<String>(
            CoreClientException(CommyFailure.helperUnavailable()),
            StackTrace.empty,
          ),
          onRetry: () => retries++,
        ),
      );

      await tester.tap(find.text(t.error.helperUnavailable.action));
      await settle(tester);

      expect(retries, 1);
    });

    testWidgets('the list skeleton clips instead of overflowing',
        (tester) async {
      // A placeholder that throws a layout error on a short screen is worse
      // than the blank it stands in for.
      await pumpScreen(
        tester,
        const Align(
          alignment: Alignment.topCenter,
          child: SizedBox(height: 60, child: ListSkeleton(rows: 12)),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.byType(CommySkeleton), findsWidgets);
    });
  });

  group('SettingsTile', () {
    testWidgets('a row with no handler is inert and draws no chevron',
        (tester) async {
      await pumpScreen(
        tester,
        const SettingsTile(title: _tileTitle, subtitle: '1.4.0'),
      );

      // The chevron is the promise that something happens; an inert row that
      // draws one is a row the user taps and taps.
      expect(find.byIcon(CommyIcons.chevronRight), findsNothing);
      expect(find.byType(InkWell), findsNothing);

      await tester.tap(find.text(_tileTitle));
      await settle(tester);

      expect(tester.takeException(), isNull);
    });

    testWidgets('a row with a handler draws the chevron and fires it',
        (tester) async {
      var taps = 0;
      await pumpScreen(
        tester,
        SettingsTile(title: _tileTitle, value: '7', onTap: () => taps++),
      );

      expect(find.byIcon(CommyIcons.chevronRight), findsOneWidget);
      expect(find.text('7'), findsOneWidget);

      await tester.tap(find.text(_tileTitle));
      await settle(tester);

      expect(taps, 1);
    });

    testWidgets('the first action owns only its row in a settings section',
        (tester) async {
      final handle = tester.ensureSemantics();
      await pumpScreen(
        tester,
        Semantics(
          container: true,
          child: SettingsSection(
            children: [
              SettingsTile(title: _tileTitle, onTap: () {}),
              SettingsTile(
                title: _secondTileTitle,
                selected: true,
                onTap: () {},
              ),
            ],
          ),
        ),
      );
      final first = tester.getSemantics(find.text(_tileTitle));
      expect(
        first.rect.height,
        tester.getSize(find.byType(SettingsTile).first).height,
      );
      expect(first, isSemantics(label: _tileTitle, isButton: true));
      expect(find.bySemanticsLabel(_secondTileTitle), findsOneWidget);
      handle.dispose();
    });

    testWidgets('a switch row toggles once from its text, track or keyboard',
        (tester) async {
      final values = <bool>[];
      await pumpScreen(
        tester,
        SettingsTile(
          title: _tileTitle,
          subtitle: _secondTileTitle,
          trailing: CommySwitch(
            value: false,
            semanticLabel: _tileTitle,
            onChanged: values.add,
          ),
        ),
      );
      for (final target in [
        find.text(_tileTitle),
        find.text(_secondTileTitle),
        find.byType(CommySwitch),
      ]) {
        final before = values.length;
        await tester.tap(target);
        await settle(tester);
        expect(values, List.filled(before + 1, true));
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await settle(tester);
      expect(values, List.filled(4, true));
    });

    testWidgets('each switch is one named action bounded by its own row',
        (tester) async {
      final values = <bool>[];
      await pumpScreen(
        tester,
        SettingsSection(
          children: [
            SettingsTile(
              title: _tileTitle,
              subtitle: _secondTileTitle,
              trailing: CommySwitch(
                value: true,
                semanticLabel: _tileTitle,
                onChanged: values.add,
              ),
            ),
            const SettingsTile(
              title: _thirdTileTitle,
              trailing: CommySwitch(
                value: false,
                semanticLabel: _thirdTileTitle,
                onChanged: null,
              ),
            ),
          ],
        ),
      );
      final enabled = tester.getSemantics(find.text(_tileTitle));
      const label = '$_tileTitle\n$_secondTileTitle';
      expect(
        enabled,
        isSemantics(
          label: label,
          isButton: false,
          hasToggledState: true,
          isToggled: true,
          isEnabled: true,
          hasTapAction: true,
        ),
      );
      expect(
        enabled.rect.size,
        tester.getSize(find.byType(SettingsTile).first),
      );
      tester.semantics.tap(find.semantics.byLabel(label));
      await settle(tester);
      expect(values, [false]);
      expect(
        tester.getSemantics(find.text(_thirdTileTitle)),
        isSemantics(
          label: _thirdTileTitle,
          isEnabled: false,
          hasEnabledState: true,
          hasToggledState: true,
          isToggled: false,
          hasTapAction: false,
        ),
      );
      await tester.tap(find.text(_thirdTileTitle));
      await settle(tester);
      expect(values, [false]);
    });

    testWidgets('a separate navigation action stays distinct from a switch',
        (tester) async {
      var opened = 0;
      final values = <bool>[];
      await pumpScreen(
        tester,
        SettingsTile(
          title: _tileTitle,
          trailing: CommySwitch(
            value: true,
            semanticLabel: _secondTileTitle,
            onChanged: values.add,
          ),
          onTap: () => opened++,
        ),
      );
      expect(
        tester.getSemantics(find.text(_tileTitle)),
        isSemantics(label: _tileTitle, isButton: true, hasToggledState: false),
      );
      expect(
        tester.getSemantics(find.byType(CommySwitch)),
        isSemantics(label: _secondTileTitle, isToggled: true, isButton: false),
      );
      await tester.tap(find.text(_tileTitle));
      expect(opened, 1);
      expect(values, isEmpty);
      await tester.tap(find.byType(CommySwitch));
      await settle(tester);
      expect(opened, 1);
      expect(values, [false]);
    });

    testWidgets('a row that ends in a control keeps the chevron off',
        (tester) async {
      await pumpScreen(
        tester,
        SettingsTile(
          title: _tileTitle,
          trailing: CommySwitch(value: true, onChanged: (_) {}),
          onTap: () {},
        ),
      );

      // Two trailing things at once is what the designs never do: the switch
      // is the control, and a chevron beside it points nowhere.
      expect(find.byType(CommySwitch), findsOneWidget);
      expect(find.byIcon(CommyIcons.chevronRight), findsNothing);
    });

    testWidgets('a choice row is one keyboard stop, not the row and its radio',
        (tester) async {
      var chosen = _tileTitle;
      Widget choice(String title) => SettingsTile(
            title: title,
            selected: chosen == title,
            trailing: CommyRadio<String>(
              value: title,
              groupValue: chosen,
              onChanged: (value) => chosen = value,
            ),
            onTap: () => chosen = title,
          );
      await pumpScreen(
        tester,
        Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[choice(_tileTitle), choice(_secondTileTitle)],
        ),
      );

      String? focusedRow() => FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<SettingsTile>()
          ?.title;

      // The radio took focus of its own, and under the row's excluded
      // semantics it was a stop with no name: Tab went row, radio, row,
      // radio, and a D-pad on the per-app list took two presses an app.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await settle(tester);
      expect(focusedRow(), _tileTitle);

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await settle(tester);
      expect(focusedRow(), _secondTileTitle);

      // The one stop still chooses.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(chosen, _secondTileTitle);
    });
  });

  group('SettingsSection', () {
    testWidgets('names the group as written and rules only between the rows',
        (tester) async {
      await pumpScreen(
        tester,
        const Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            SectionLabel(_groupLabel),
            SettingsSection(
              children: <Widget>[
                SettingsTile(title: _tileTitle),
                SettingsTile(title: _secondTileTitle),
                SettingsTile(title: _thirdTileTitle),
              ],
            ),
          ],
        ),
      );

      // Sentence case, as the caller wrote it: the capitals the headings
      // used to be shouted in are one of the marks of a templated interface
      // (docs/04-design-system.md §13).
      expect(find.text(_groupLabel), findsOneWidget);
      expect(find.text(_groupLabel.toUpperCase()), findsNothing);
      // One rule between each pair and none at either end: a seam under the
      // last row is what makes a card look unfinished.
      expect(find.byType(CommyDivider), findsNWidgets(2));
    });
  });

  group('ToastMessenger', () {
    testWidgets('a result posted from a screen reaches the user',
        (tester) async {
      await pumpScreen(
        tester,
        AdaptiveScaffold(
          body: Builder(
            builder: (context) => CommyButton(
              label: _tileTitle,
              onPressed: () => ToastMessenger.show(
                context,
                message: t.diagnostics.copied,
                tone: CommyTone.connected,
                icon: CommyIcons.success,
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text(_tileTitle));
      await tester.pumpAndSettle();

      final toast = tester.widget<Toast>(find.byType(Toast));
      expect(toast.message, t.diagnostics.copied);
      expect(toast.tone, CommyTone.connected);
      expect(toast.icon, CommyIcons.success);

      await expireToast(tester);
    });

    testWidgets('a second result replaces the first instead of queueing',
        (tester) async {
      late BuildContext hostContext;
      await pumpScreen(
        tester,
        AdaptiveScaffold(
          body: Builder(
            builder: (context) {
              hostContext = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      void show(String message) => ToastMessenger.show(
            hostContext,
            message: message,
            tone: CommyTone.info,
            icon: CommyIcons.info,
          );

      show(t.diagnostics.copied);
      await tester.pumpAndSettle();
      show(t.common.done);
      await tester.pumpAndSettle();

      // Queued, the second result would wait three seconds behind the first
      // and land after the user had moved on.
      expect(find.byType(Toast), findsOneWidget);
      expect(
        tester.widget<Toast>(find.byType(Toast)).message,
        t.common.done,
      );

      await expireToast(tester);
    });

    testWidgets('a widget with no messenger above it is not a crash',
        (tester) async {
      // Deliberately outside the harness: the documented contract is that a
      // bare widget tree may call this and must survive it.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Builder(
            builder: (context) {
              ToastMessenger.show(
                context,
                message: t.diagnostics.copied,
                tone: CommyTone.info,
                icon: CommyIcons.info,
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await settle(tester);

      expect(tester.takeException(), isNull);
      expect(find.byType(Toast), findsNothing);
    });
  });

  group('NoticeHost', () {
    late _NoticeStub tunnel;
    late _MeasurementStub measurement;
    late AutoRefreshNotices autoRefresh;

    Future<void> pumpHost(
      WidgetTester tester, {
      List<Override> extra = const <Override>[],
    }) async {
      await tester.pumpWidget(
        harness.wrap(
          NoticeHost(
            child: AdaptiveScaffold(
              body: Consumer(
                builder: (context, ref, child) {
                  tunnel = ref.read(tunnelControllerProvider.notifier)
                      as _NoticeStub;
                  measurement = ref.read(measurementProvider.notifier)
                      as _MeasurementStub;
                  autoRefresh = ref.read(autoRefreshNoticeProvider.notifier);
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
          extra: <Override>[
            tunnelControllerProvider.overrideWith(_NoticeStub.new),
            measurementProvider.overrideWith(_MeasurementStub.new),
            ...extra,
          ],
        ),
      );
      await settle(tester);
    }

    /// The one toast on screen: what it says, and that it says it at the top.
    ///
    /// Measured on the toast's own surface — the decorated box, not the
    /// full-width `Align` around it — against the height of the window, so a
    /// toast that slid back to the bottom fails here even with the right
    /// words in it. Its top edge is what is pinned: the test font draws every
    /// glyph a full em wide, so a long sentence wraps to more lines here than
    /// it does on a phone, and only the bottom edge moves with that.
    Toast expectToastAtTop(WidgetTester tester, String message) {
      expect(find.byType(Toast), findsOneWidget);
      expect(
        find.descendant(of: find.byType(Toast), matching: find.text(message)),
        findsOneWidget,
      );
      final surface = tester.getRect(
        find
            .descendant(
              of: find.byType(Toast),
              matching: find.byType(Container),
            )
            .first,
      );
      final window = tester.view.physicalSize / tester.view.devicePixelRatio;
      expect(surface.top, greaterThanOrEqualTo(0));
      expect(surface.top, lessThan(window.height / 8));
      expect(surface.bottom, lessThan(window.height / 2));
      return tester.widget<Toast>(find.byType(Toast));
    }

    final notices = <({
      String name,
      TunnelNotice notice,
      String message,
      CommyTone tone,
      IconData icon,
    })>[
      (
        name: 'a passed check',
        notice: const TunnelNotice(
          TunnelNoticeKind.checkPassed,
          milliseconds: 48,
        ),
        message: t.home.checkOk(ms: 48),
        tone: CommyTone.connected,
        icon: CommyIcons.success,
      ),
      (
        name: 'a passed check that also found the exit address',
        notice: const TunnelNotice(
          TunnelNoticeKind.checkPassed,
          milliseconds: 48,
          name: '203.0.113.7',
        ),
        message: t.home.checkOkWithIp(ms: 48, ip: '203.0.113.7'),
        tone: CommyTone.connected,
        icon: CommyIcons.success,
      ),
      (
        name: 'a failed check',
        notice: const TunnelNotice(TunnelNoticeKind.checkFailed),
        message: t.home.checkFailed,
        tone: CommyTone.error,
        icon: CommyIcons.warning,
      ),
      (
        name: 'a check whose address lookup went unanswered',
        notice: const TunnelNotice(
          TunnelNoticeKind.ipCheckFailed,
          milliseconds: 48,
        ),
        message: t.home.ipCheckFailed(ms: 48),
        tone: CommyTone.error,
        icon: CommyIcons.warning,
      ),
      (
        name: 'a switch to another server',
        notice: const TunnelNotice(
          TunnelNoticeKind.switched,
          name: 'Amsterdam 03',
        ),
        message: t.home.switched(name: 'Amsterdam 03'),
        tone: CommyTone.info,
        icon: CommyIcons.proxy,
      ),
      (
        name: 'a switch back to Auto',
        notice: const TunnelNotice(TunnelNoticeKind.switchedToAuto),
        message: t.home.switchedToAuto,
        tone: CommyTone.info,
        icon: CommyIcons.proxy,
      ),
      (
        name: 'a configuration applied to the running core',
        notice: const TunnelNotice(TunnelNoticeKind.reloaded),
        message: t.home.settingsApplied,
        tone: CommyTone.info,
        icon: CommyIcons.refresh,
      ),
    ];

    for (final entry in notices) {
      testWidgets('${entry.name} reaches the user in words', (tester) async {
        await pumpHost(tester);

        tunnel.post(entry.notice);
        await tester.pumpAndSettle();

        final toast = tester.widget<Toast>(find.byType(Toast));
        expect(toast.message, entry.message);
        expect(toast.tone, entry.tone);
        // Tone alone does not separate a switch from a reload: both are
        // `info`, and the glyph is what says which of the two just happened.
        expect(toast.icon, entry.icon);

        await expireToast(tester);
      });
    }

    testWidgets('a notice is shown once and then dropped', (tester) async {
      await pumpHost(tester);

      tunnel.post(const TunnelNotice(TunnelNoticeKind.reloaded));
      await tester.pumpAndSettle();
      expect(find.byType(Toast), findsOneWidget);
      await expireToast(tester);

      // Cleared by the host, so the next unrelated rebuild does not put the
      // same sentence back on screen.
      expect(tunnel.state.notice, isNull);

      tunnel.state = tunnel.state.copyWith(isBusy: true);
      await tester.pumpAndSettle();

      expect(find.byType(Toast), findsNothing);
    });

    testWidgets('a latency run that failed says so', (tester) async {
      // A run of probes has no screen of its own to fail on: the progress row
      // is gone by the time the last one comes back.
      await pumpHost(tester);

      measurement.post(const CommyFailure.configInvalid('no probe url'));
      await tester.pumpAndSettle();

      final toast = tester.widget<Toast>(find.byType(Toast));
      expect(toast.message, t.error.configInvalid.message);
      expect(toast.tone, CommyTone.error);
      expect(toast.icon, CommyIcons.warning);
      // Cleared, or the next unrelated rebuild says it again.
      expect(measurement.state.failure, isNull);

      await expireToast(tester);
    });

    // The owner, 2026-09-24: a ping the user asked for has to answer. The run
    // used to end with its progress row simply disappearing.
    group('a finished measurement', () {
      final finland = testNode(id: 'fi-1', name: 'Finland', countryCode: 'FI');

      testWidgets('a run says who answered, the best and the skipped at once',
          (tester) async {
        await pumpHost(tester);

        measurement.finish(
          MeasurementReport(
            measured: 17,
            reachable: 15,
            node: finland,
            latency: const Duration(milliseconds: 90),
            skipped: 2,
          ),
        );
        await tester.pumpAndSettle();

        final toast = expectToastAtTop(
          tester,
          'Отвечают 15 из 17; лучший — Finland, 90\u00a0мс; 2 UDP пропущены',
        );
        expect(toast.tone, CommyTone.connected);
        expect(toast.icon, CommyIcons.success);
        // The skipped servers ride along in the same sentence; the long form
        // that explains what would measure them is for a run that measured
        // nothing, and a second toast would have overwritten the first.
        expect(find.textContaining('выберите GET'), findsNothing);

        await expireToast(tester);
        measurement.progress(1, 17);
        await tester.pumpAndSettle();
        expect(find.byType(Toast), findsNothing);
      });

      final silentRuns = <int, String>{
        17: 'Ни один из 17 серверов не ответил',
        21: 'Ни один из 21 сервера не ответил',
      };
      for (final MapEntry(key: count, value: message) in silentRuns.entries) {
        testWidgets('a run of $count nobody answered says so, as an error',
            (tester) async {
          await pumpHost(tester);

          measurement.finish(MeasurementReport(measured: count, reachable: 0));
          await tester.pumpAndSettle();

          final toast = expectToastAtTop(tester, message);
          expect(toast.tone, CommyTone.error);
          expect(toast.icon, CommyIcons.offline);

          await expireToast(tester);
        });
      }

      testWidgets('one server that answered is named, with its time',
          (tester) async {
        await pumpHost(tester);

        measurement.finish(
          MeasurementReport.of(<(ProxyNode, Duration?)>[
            (finland, const Duration(milliseconds: 124)),
          ]),
        );
        await tester.pumpAndSettle();

        final toast = expectToastAtTop(tester, 'Finland — 124\u00a0мс');
        expect(toast.tone, CommyTone.connected);

        await expireToast(tester);
      });

      testWidgets('one server that did not answer is named as silent',
          (tester) async {
        await pumpHost(tester);

        measurement.finish(
          MeasurementReport.of(<(ProxyNode, Duration?)>[(finland, null)]),
        );
        await tester.pumpAndSettle();

        final toast = expectToastAtTop(tester, 'Finland не отвечает');
        expect(toast.tone, CommyTone.error);
        expect(toast.icon, CommyIcons.offline);

        await expireToast(tester);
      });

      testWidgets('a failure is said when nothing answered', (tester) async {
        // Every server failed the same way — the probe URL is missing — and
        // "nobody answered" would send the user to check the servers.
        await pumpHost(tester);

        measurement.finish(
          const MeasurementReport(measured: 17, reachable: 0),
          failure: const CommyFailure.configInvalid('no probe url'),
        );
        await tester.pumpAndSettle();

        final toast = expectToastAtTop(tester, t.error.configInvalid.message);
        expect(toast.tone, CommyTone.error);
        expect(find.textContaining('Ни один'), findsNothing);

        // And the numbers do not come back once the failure is gone.
        await expireToast(tester);
        measurement.progress(1, 17);
        await tester.pumpAndSettle();
        expect(find.byType(Toast), findsNothing);
      });

      testWidgets(
          'one server that could not be measured does not hide the '
          'rest of the run', (tester) async {
        // A panel's mKCP node: no probe can be built for it, and it failed
        // every run of that subscription. It is counted with the servers
        // that did not answer, and what the others found is still said.
        await pumpHost(tester);

        measurement.finish(
          MeasurementReport(
            measured: 17,
            reachable: 15,
            node: finland,
            latency: const Duration(milliseconds: 90),
          ),
          failure: const CommyFailure.configInvalid('transport kcp'),
        );
        await tester.pumpAndSettle();

        final toast = expectToastAtTop(
          tester,
          'Отвечают 15 из 17; лучший — Finland, 90\u00a0мс',
        );
        expect(toast.tone, CommyTone.connected);
        expect(find.text(t.error.configInvalid.message), findsNothing);

        // Said once: the failure does not follow when the report is gone.
        await expireToast(tester);
        measurement.progress(1, 17);
        await tester.pumpAndSettle();
        expect(find.byType(Toast), findsNothing);
      });

      testWidgets('a report is said once, and the next run is said again',
          (tester) async {
        await pumpHost(tester);
        final report = MeasurementReport.of(<(ProxyNode, Duration?)>[
          (finland, const Duration(milliseconds: 124)),
        ]);

        measurement.finish(report);
        await tester.pumpAndSettle();
        expectToastAtTop(tester, 'Finland — 124\u00a0мс');
        await expireToast(tester);

        // The same server pinged again with the same result, straight after:
        // a second answer, not nothing — which it only is because the first
        // report was taken down once shown. Left in place, the second would
        // be no change of state at all.
        measurement.finish(report);
        await tester.pumpAndSettle();
        expectToastAtTop(tester, 'Finland — 124\u00a0мс');
        await expireToast(tester);

        // An unrelated change of state does not put it back on screen.
        measurement.progress(1, 3);
        await tester.pumpAndSettle();
        expect(find.byType(Toast), findsNothing);
      });
    });

    // A refresh nobody pressed for: the only way the user learns the list
    // under them changed, or that the panel stopped answering.
    group('an automatic subscription refresh', () {
      final counted = <int, String>{
        1: '1 узел',
        3: '3 узла',
        17: '17 узлов',
        21: '21 узел',
      };
      for (final MapEntry(key: count, value: nodes) in counted.entries) {
        testWidgets('that worked names the subscription and $nodes',
            (tester) async {
          await pumpHost(tester);

          autoRefresh.refreshed(name: 'Мой сервер', count: count);
          await tester.pumpAndSettle();

          final toast = expectToastAtTop(
            tester,
            'Подписка «Мой сервер» обновлена: $nodes',
          );
          expect(toast.tone, CommyTone.connected);
          expect(toast.icon, CommyIcons.refresh);
          expect(toast.actionLabel, isNull);

          await expireToast(tester);
        });
      }

      testWidgets(
          'that failed names the subscription, and the action opens '
          'the logs', (tester) async {
        final router = GoRouter(
          routes: <RouteBase>[
            GoRoute(
              path: AppRoutes.home,
              builder: (context, state) => const SizedBox.shrink(),
            ),
            GoRoute(
              path: AppRoutes.diagnosticsLogs,
              builder: (context, state) => const SizedBox.shrink(),
            ),
          ],
        );
        addTearDown(router.dispose);
        await pumpHost(
          tester,
          extra: <Override>[routerProvider.overrideWithValue(router)],
        );
        final failure = SubscriptionUnreachableFailure(
          url: Uri.parse('https://panel.example.net/sub/secret-token'),
          cause: 'the panel did not answer',
        );

        autoRefresh.failed(name: 'Мой сервер', failure: failure);
        await tester.pumpAndSettle();

        // A headline, not the reason: the reason of a panel's 403 ran to
        // eleven lines over the app bar on a 360 dp phone.
        final toast = expectToastAtTop(
          tester,
          'Подписка «Мой сервер» не обновилась',
        );
        expect(
          find.textContaining(FailureText.of(failure, t).message),
          findsNothing,
        );
        expect(toast.tone, CommyTone.error);
        expect(toast.icon, CommyIcons.warning);
        // The URL carries the access token (rule R3): the subscription is
        // named, never addressed.
        expect(find.textContaining('secret-token'), findsNothing);
        expect(find.textContaining('panel.example.net'), findsNothing);

        await tester.tap(find.text(t.diagnostics.logs));
        await tester.pumpAndSettle();

        expect(
          router.routeInformationProvider.value.uri.path,
          AppRoutes.diagnosticsLogs,
        );
        expect(find.byType(Toast), findsNothing);
      });

      testWidgets('is said once, and the next refresh is said again',
          (tester) async {
        await pumpHost(tester);

        autoRefresh.refreshed(name: 'Мой сервер', count: 3);
        await tester.pumpAndSettle();
        expectToastAtTop(tester, 'Подписка «Мой сервер» обновлена: 3 узла');
        await expireToast(tester);

        // Something else changes; the refresh is not announced a second time.
        tunnel.state = tunnel.state.copyWith(isBusy: true);
        await tester.pumpAndSettle();
        expect(find.byType(Toast), findsNothing);

        // The next sweep with the same outcome is news of its own.
        autoRefresh.refreshed(name: 'Мой сервер', count: 3);
        await tester.pumpAndSettle();
        expectToastAtTop(tester, 'Подписка «Мой сервер» обновлена: 3 узла');

        await expireToast(tester);
      });
    });
  });
}

/// Stands in for a skeleton, so the state can be told apart from the content.
const String _skeletonMarker = 'skeleton';

/// Stands in for the content an `AsyncSection` builds.
const String _contentMarker = 'content';

/// A row title, short enough to tap by its text.
const String _tileTitle = 'Version';

/// A second row, so a section has a seam to draw.
const String _secondTileTitle = 'Core';

/// A third row, so "one rule per row" and "one rule between rows" differ.
const String _thirdTileTitle = 'Licences';

/// A group heading, given the way every screen gives one: in sentence case.
const String _groupLabel = 'Connection';

/// A tunnel controller a test can write a notice to.
///
/// The real one only ever produces notices at the end of a long flow — a
/// connect, a switch, a probe — and this widget's job is what happens after
/// that, for all seven of them.
class _NoticeStub extends TunnelController {
  /// Writes [notice] the way a finished action would.
  void post(TunnelNotice notice) => state = state.copyWith(notice: notice);
}

/// A measurement controller a test can fail, finish or advance on demand.
class _MeasurementStub extends MeasurementController {
  /// Writes [failure] the way a finished run would.
  void post(CommyFailure failure) => state = MeasurementState(failure: failure);

  /// Writes the end of a run the way `measureAll` does: its [report], the
  /// servers it skipped, and the [failure] it hit, if any.
  void finish(MeasurementReport report, {CommyFailure? failure}) =>
      state = MeasurementState(
        failure: failure,
        skipped: report.skipped,
        report: report,
      );

  /// Writes a step of a run in progress — a change of state with nothing in
  /// it to announce.
  void progress(int done, int total) =>
      state = MeasurementState(scopeId: 'sub-1', done: done, total: total);
}
