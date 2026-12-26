import 'dart:async';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/screens/settings/rule_sets_screen.dart';
import 'package:commy/src/screens/settings/service_address_sheet.dart';
import 'package:commy/src/state/library_providers.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/commy_test_app.dart';

/// Queue item #13, exception E-2.
///
/// The assertions that matter are about *when a request happens*: opening the
/// screen must not make one, pressing Download must, and clearing the source
/// must take the ability away. Everything else here is presentation.
void main() {
  final t = Translations();

  RoutingRule rule(String matcher) => RoutingRule(
        id: matcher,
        matcher: matcher,
        action: RuleAction.direct,
      );

  late CommyTestHarness harness;

  Future<void> pumpScreen(
    WidgetTester tester, {
    List<RoutingRule> rules = const <RoutingRule>[],
    List<RuleSet> onDisk = const <RuleSet>[],
    String? source,
    double width = 420,
    double scale = 1,
    List<Override> extra = const <Override>[],
  }) async {
    final size = Size(width, 2000 * scale);
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    harness = CommyTestHarness(
      settings: source == null
          ? AppSettings.defaults
          : AppSettings.defaults.copyWith(ruleSetSource: source),
    );
    await harness.routingRepository.write(
      RoutingPolicy.defaults.copyWith(mode: RoutingMode.rules, rules: rules),
    );
    for (final set in onDisk) {
      await harness.ruleSetRepository.download(
        tag: set.tag,
        from: Uri.parse('https://seeded.example/${set.tag}'),
      );
    }
    harness.ruleSetRepository.requests.clear();

    addTearDown(harness.dispose);
    await tester.pumpWidget(
      harness.wrap(
        MediaQuery(
          data:
              MediaQueryData(size: size, textScaler: TextScaler.linear(scale)),
          child: const RuleSetsScreen(),
        ),
        extra: extra,
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('opening the screen asks nobody for anything', (tester) async {
    await pumpScreen(tester, rules: <RoutingRule>[rule('geosite:ru')]);

    // The whole of E-2: the request happens on a press and at no other time.
    expect(harness.ruleSetRepository.requests, isEmpty);
  });

  testWidgets('the address that will be asked is shown before it is',
      (tester) async {
    await pumpScreen(tester, rules: <RoutingRule>[rule('geosite:ru')]);

    expect(find.text(AppSettings.defaultRuleSetSource), findsOneWidget);
    expect(find.text(t.ruleSets.intro), findsOneWidget);
  });

  testWidgets('it offers the tags the rules name, not a catalogue',
      (tester) async {
    await pumpScreen(
      tester,
      rules: <RoutingRule>[
        rule('geosite:ru'),
        rule('geoip:ru'),
        // Needs no file: `geoip:private` is the one value the matcher turns
        // into `ip_is_private` rather than a downloadable set.
        rule('geoip:private'),
        rule('domain:example.com'),
      ],
    );

    expect(find.text('geosite-ru'), findsOneWidget);
    expect(find.text('geoip-ru'), findsOneWidget);
    expect(find.text('geoip-private'), findsNothing);
    expect(find.text(t.ruleSets.missing), findsNWidgets(2));
  });

  testWidgets('rules that need no list say so', (tester) async {
    await pumpScreen(
      tester,
      rules: <RoutingRule>[rule('domain:example.com')],
    );

    expect(find.text(t.ruleSets.noneNeeded), findsOneWidget);
    expect(find.text(t.ruleSets.noneNeededBody), findsOneWidget);
  });

  testWidgets('Download fetches from the configured source and says so',
      (tester) async {
    await pumpScreen(tester, rules: <RoutingRule>[rule('geosite:ru')]);

    await tester.tap(find.text(t.ruleSets.download));
    await tester.pumpAndSettle();

    expect(
      harness.ruleSetRepository.requests.single.toString(),
      AppSettings.defaults.ruleSetUrl('geosite-ru').toString(),
    );
    expect(harness.ruleSetRepository.sets.single.tag, 'geosite-ru');
    expect(find.text(t.ruleSets.downloaded(tag: 'geosite-ru')), findsOneWidget);
  });

  testWidgets('a set already here offers an update instead', (tester) async {
    await pumpScreen(
      tester,
      rules: <RoutingRule>[rule('geosite:ru')],
      onDisk: <RuleSet>[
        RuleSet(
          tag: 'geosite-ru',
          sizeBytes: 1024,
          updatedAt: CommyTestHarness.now,
        ),
      ],
    );

    expect(find.text(t.ruleSets.update), findsOneWidget);
    expect(find.text(t.ruleSets.download), findsNothing);
    expect(find.text(t.ruleSets.missing), findsNothing);
  });

  testWidgets('clearing the source takes the ability to ask away',
      (tester) async {
    await pumpScreen(
      tester,
      rules: <RoutingRule>[rule('geosite:ru')],
      source: '',
    );

    expect(find.text(t.ruleSets.sourceOff), findsOneWidget);
    final button = tester.widget<CommyButton>(
      find.widgetWithText(CommyButton, t.ruleSets.download),
    );
    // Disabled, not merely unused: a user who wants the request to be
    // impossible gets that, not a promise that we will not make it.
    expect(button.onPressed, isNull);
  });

  testWidgets('a failed download stores nothing and says nothing succeeded',
      (tester) async {
    await pumpScreen(tester, rules: <RoutingRule>[rule('geosite:ru')]);
    harness.ruleSetRepository.failure = SubscriptionUnreachableFailure(
      url: Uri.parse('https://mirror.example/geosite-ru.srs'),
      cause: 'the mirror did not answer',
    );

    await tester.tap(find.text(t.ruleSets.download));
    await tester.pumpAndSettle();

    expect(harness.ruleSetRepository.sets, isEmpty);
    expect(find.text(t.ruleSets.downloaded(tag: 'geosite-ru')), findsNothing);
  });

  testWidgets('a set nothing references is listed apart, with a way out',
      (tester) async {
    await pumpScreen(
      tester,
      rules: <RoutingRule>[rule('geosite:ru')],
      onDisk: <RuleSet>[
        RuleSet(
          tag: 'geosite-netflix',
          sizeBytes: 2048,
          updatedAt: CommyTestHarness.now,
        ),
      ],
    );

    expect(find.text('geosite-netflix'), findsOneWidget);
    expect(find.textContaining(t.ruleSets.unused), findsOneWidget);
  });

  testWidgets('deleting asks first, and keeps the rule that named it',
      (tester) async {
    await pumpScreen(
      tester,
      rules: <RoutingRule>[rule('geosite:ru')],
      onDisk: <RuleSet>[
        RuleSet(
          tag: 'geosite-ru',
          sizeBytes: 1024,
          updatedAt: CommyTestHarness.now,
        ),
      ],
    );

    await tester.tap(find.byIcon(CommyIcons.delete).first);
    await tester.pumpAndSettle();
    expect(find.text(t.ruleSets.deleteConfirm.title), findsOneWidget);
    expect(
      find.text(t.ruleSets.deleteConfirm.body(tag: 'geosite-ru')),
      findsOneWidget,
    );

    await tester.tap(find.text(t.ruleSets.deleteConfirm.confirm));
    await tester.pumpAndSettle();

    expect(harness.ruleSetRepository.sets, isEmpty);
    // The rule stays: deleting a file is not deleting what the user wrote.
    expect(harness.routingRepository.policy.rules, hasLength(1));
    expect(find.text(t.ruleSets.missing), findsOneWidget);
  });

  RuleSet stored(String tag) => RuleSet(
        tag: tag,
        sizeBytes: 1024,
        updatedAt: CommyTestHarness.now,
      );

  testWidgets('a failed directory read offers a retry without downloading',
      (tester) async {
    var failed = true;
    await pumpScreen(
      tester,
      rules: [rule('geoip:ru')],
      extra: [
        ruleSetsProvider.overrideWith(
          (ref) => failed
              ? Stream<List<RuleSet>>.error(StateError('Cannot list files'))
              : Stream.value([stored('geoip-ru')]),
        ),
      ],
    );
    expect(find.text(t.ruleSets.loadFailed), findsOneWidget);
    expect(find.text(t.ruleSets.download), findsNothing);
    failed = false;
    await tester.tap(find.text(t.common.retry));
    await tester.pumpAndSettle();
    expect(find.text(t.ruleSets.update), findsOneWidget);
    expect(harness.ruleSetRepository.requests, isEmpty);
  });

  testWidgets('each action is announced with its own tag exactly once',
      (tester) async {
    await pumpScreen(
      tester,
      rules: [rule('geoip:ru'), rule('geosite:ru')],
      onDisk: [stored('geoip-ru'), stored('geosite-extra')],
    );
    expect(
      find.text(t.ruleSets.progress(have: 1, need: 2)),
      findsOneWidget,
    );
    void check(String action, String tag) => expect(
          find.bySemanticsLabel(t.ruleSets.tagAction(action: action, tag: tag)),
          findsOneWidget,
        );
    check(t.ruleSets.update, 'geoip-ru');
    check(t.ruleSets.download, 'geosite-ru');
    check(t.ruleSets.deleteConfirm.confirm, 'geoip-ru');
    check(t.ruleSets.deleteConfirm.confirm, 'geosite-extra');
    expect(find.bySemanticsLabel(t.ruleSets.update), findsNothing);
  });

  testWidgets('long names wrap above all controls at 200 percent',
      (tester) async {
    const tag = 'geosite-category-ads-all';
    await pumpScreen(
      tester,
      width: 320,
      scale: 2,
      rules: [rule('geosite:category-ads-all')],
      onDisk: [stored(tag)],
    );
    expect(tester.takeException(), isNull);
    expect(
      tester.getTopLeft(find.text(t.ruleSets.update)).dy,
      greaterThan(tester.getBottomLeft(find.text(tag)).dy),
    );
  });

  testWidgets('another list cannot be removed while checking an update',
      (tester) async {
    await pumpScreen(
      tester,
      rules: [rule('geoip:ru')],
      onDisk: [stored('geosite-extra')],
    );
    final gate = Completer<void>();
    harness.ruleSetRepository.pendingDownload = gate.future;
    await tester.tap(find.text(t.ruleSets.download));
    await tester.pump();
    expect(find.byType(CommySpinner), findsOneWidget);
    final delete = find.widgetWithIcon(CommyIconButton, CommyIcons.delete);
    expect(tester.widget<CommyIconButton>(delete).onPressed, isNull);
    gate.complete();
    await tester.pumpAndSettle();
    expect(harness.ruleSetRepository.sets, hasLength(2));
  });

  for (final existing in [false, true]) {
    testWidgets('a corrupt file explains the outcome, existing = $existing',
        (tester) async {
      const tag = 'geoip-ru';
      await pumpScreen(
        tester,
        rules: [rule('geoip:ru')],
        onDisk: [if (existing) stored(tag)],
      );
      harness.ruleSetRepository.failure = const ConfigInvalidFailure('Bad SRS');
      await tester.tap(
        find.text(existing ? t.ruleSets.update : t.ruleSets.download),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(
          existing
              ? t.ruleSets.keptFile(tag: tag)
              : t.ruleSets.invalidFile(tag: tag),
        ),
        findsOneWidget,
      );
      expect(harness.ruleSetRepository.sets, hasLength(existing ? 1 : 0));
    });
  }

  testWidgets('credentials in the mirror address are rejected before saving',
      (tester) async {
    await pumpScreen(tester, rules: [rule('geoip:ru')]);
    await tester.tap(find.text(t.ruleSets.sourceLabel));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(EditableText),
      'https://user:pass@mirror.example/{tag}.srs',
    );
    await tester.tap(find.text(t.common.save));
    await tester.pumpAndSettle();
    expect(find.text(t.ruleSets.sourceInvalid), findsOneWidget);
    final stored = await harness.settingsRepository.read();
    expect(stored.valueOrNull?.ruleSetSource, AppSettings.defaultRuleSetSource);
    expect(harness.ruleSetRepository.requests, isEmpty);
  });

  testWidgets('a cleared source can be restored without any request',
      (tester) async {
    await pumpScreen(tester, rules: [rule('geoip:ru')]);
    await tester.tap(find.text(t.ruleSets.sourceLabel));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel(t.a11y.clearField));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.common.save));
    await tester.pumpAndSettle();
    expect(find.text(t.ruleSets.sourceOff), findsOneWidget);
    expect(find.text(t.ruleSets.autoUpdate), findsNothing);

    await tester.tap(find.text(t.ruleSets.sourceLabel));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.settings.silence.endpointReset));
    await tester.pumpAndSettle();
    final before = await harness.settingsRepository.read();
    expect(before.valueOrNull?.ruleSetSource, isEmpty);
    await tester.tap(find.text(t.common.save));
    await tester.pumpAndSettle();
    final after = await harness.settingsRepository.read();
    expect(after.valueOrNull?.ruleSetSource, AppSettings.defaultRuleSetSource);
    expect(after.valueOrNull?.isRuleSetAutoUpdateEnabled, isFalse);
    expect(harness.ruleSetRepository.requests, isEmpty);
  });

  testWidgets('a failed source save keeps the entered template for retry',
      (tester) async {
    final host = CommyTestHarness();
    addTearDown(host.dispose);
    const draft = 'https://mirror.example/public/{tag}.srs';
    await tester.pumpWidget(
      host.wrap(
        Scaffold(
          body: ServiceAddressSheet.ruleSets(
            current: 'https://user:pass@bad.example/{tag}.srs',
            onSave: (_) async => false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final field = find.byType(EditableText);
    expect(tester.widget<EditableText>(field).controller.text, isEmpty);
    await tester.enterText(field, draft);
    await tester.tap(find.text(t.common.save));
    await tester.pumpAndSettle();
    expect(find.text(t.settings.silence.endpointSaveFailed), findsOneWidget);
    expect(tester.widget<EditableText>(field).controller.text, draft);
  });

  group('automatic updates (E-2, E-3)', () {
    testWidgets(
        'are off until the user picks an interval, and picking one '
        'stores it', (tester) async {
      await pumpScreen(tester, rules: <RoutingRule>[rule('geosite:ru')]);

      expect(find.text(t.ruleSets.autoUpdate), findsOneWidget);
      expect(
        find.text(RuleSetsScreen.intervalLabel(t, 0)),
        findsOneWidget,
      );

      await tester.tap(find.text(t.ruleSets.autoUpdate));
      await tester.pumpAndSettle();
      expect(find.text(t.ruleSets.autoUpdateBody), findsOneWidget);
      await tester.tap(find.text(RuleSetsScreen.intervalLabel(t, 7)));
      await tester.pumpAndSettle();

      final stored = (await harness.settingsRepository.read()).valueOrNull!;
      expect(stored.ruleSetUpdateDays, 7);
      expect(find.text(RuleSetsScreen.intervalLabel(t, 7)), findsOneWidget);
      // Choosing a schedule is not a download.
      expect(harness.ruleSetRepository.requests, isEmpty);
    });

    testWidgets('have no row without a source to fetch from', (tester) async {
      await pumpScreen(
        tester,
        rules: <RoutingRule>[rule('geosite:ru')],
        source: '',
      );

      expect(find.text(t.ruleSets.autoUpdate), findsNothing);
    });
  });
}
