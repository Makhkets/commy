import 'dart:async';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/i18n/translations_locale.dart';
import 'package:commy/src/screens/diagnostics/stats_screen.dart';
import 'package:commy/src/screens/diagnostics/traffic_week_card.dart';
import 'package:commy/src/state/traffic_history.dart';
import 'package:commy/src/state/tunnel_controller.dart';
import 'package:commy/src/widgets/async_section.dart';
import 'package:commy/src/widgets/failure_view.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/commy_fonts.dart';
import '../support/commy_test_app.dart';

void main() {
  setUpAll(loadCommyFonts);
  final t = Translations();
  final anchor = CommyTestHarness.now.toLocal();
  final today = DateTime(anchor.year, anchor.month, anchor.day);
  final yesterday = DateTime(anchor.year, anchor.month, anchor.day - 1);
  final earlier = DateTime(anchor.year, anchor.month, anchor.day - 2);
  const mib = 1024 * 1024;
  final days = [
    TrafficDay(day: today, scope: '', upBytes: mib, downBytes: 2 * mib),
    TrafficDay(day: earlier, scope: '', upBytes: 3 * mib, downBytes: 5 * mib),
  ];
  final transfer = TrafficSample(
    at: anchor,
    uplink: 128,
    downlink: mib,
    uplinkTotal: 7 * mib,
    downlinkTotal: 85 * mib,
  );

  String bytes(int amount) =>
      CommyByteFormat.bytes(amount * mib, locale: t.flutterLocale);

  Future<CommyTestHarness> pump(
    WidgetTester tester, {
    List<Override> extra = const [],
    Size size = const Size(390, 844),
    double scale = 1,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final harness = CommyTestHarness(trafficDays: days);
    addTearDown(harness.dispose);
    await tester.pumpWidget(
      harness.wrap(
        MediaQuery(
          data: MediaQueryData(
            size: size,
            textScaler: TextScaler.linear(scale),
            disableAnimations: true,
          ),
          child: const StatsScreen(),
        ),
        extra: extra,
      ),
    );
    await settle(tester);
    return harness;
  }

  testWidgets('a tap picks a date and another returns to the week',
      (tester) async {
    await pump(tester);
    expect(find.text(bytes(11)), findsOneWidget);
    final bar = find.byKey(ValueKey(today));
    expect(
      tester.getSize(bar).width,
      greaterThanOrEqualTo(CommySizes.minTapTarget),
    );
    await tester.tap(bar);
    await settle(tester);
    expect(find.text(bytes(3)), findsOneWidget);
    expect(find.text(bytes(1)), findsOneWidget);
    expect(find.text(bytes(2)), findsOneWidget);
    await tester.tap(bar);
    await settle(tester);
    expect(find.text(bytes(11)), findsOneWidget);
    await tester.tap(find.byKey(ValueKey(yesterday)));
    await settle(tester);
    expect(find.text(t.diagnostics.statsNoDay), findsOneWidget);
    expect(find.text(bytes(0)), findsNothing);
    await tester.tap(find.byTooltip(t.diagnostics.statsShowWeek));
    await settle(tester);
    expect(find.text(bytes(11)), findsOneWidget);
  });

  testWidgets('a missing weekly read is a loading or retry state',
      (tester) async {
    final daysStream = StreamController<List<TrafficDay>>();
    addTearDown(daysStream.close);
    await pump(
      tester,
      extra: [
        trafficDaysProvider.overrideWith((_) => daysStream.stream),
      ],
    );
    expect(find.byType(ListSkeleton), findsOneWidget);
    expect(find.text(t.diagnostics.statsEmpty), findsNothing);
    daysStream.addError(const StorageFailure('Unreadable'));
    await settle(tester);
    expect(find.byType(FailureView), findsOneWidget);
    expect(find.text(t.diagnostics.statsEmpty), findsNothing);
    daysStream.add(days);
    await settle(tester);
    expect(find.byType(TrafficWeekCard), findsOneWidget);
  });

  testWidgets('erasing history requires confirmation and leaves live data',
      (tester) async {
    final harness = await pump(
      tester,
      extra: [
        coreStatusProvider.overrideWith(
          (_) =>
              Stream.value(TunnelStatus.connected(since: anchor, nodeId: 'n')),
        ),
        trafficProvider.overrideWith((_) => Stream.value(transfer)),
      ],
    );
    final clear = find.byTooltip(t.diagnostics.statsHistoryClear);
    await tester.tap(clear);
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.common.cancel));
    await tester.pumpAndSettle();
    expect(harness.trafficHistory.days, isNotEmpty);
    await tester.tap(clear);
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.common.clear));
    await settle(tester);
    expect(harness.trafficHistory.days, isEmpty);
    expect(find.byType(TrafficWeekCard), findsNothing);
    expect(find.byType(TrafficChart), findsOneWidget);
    expect(find.text(bytes(85)), findsOneWidget);
  });

  testWidgets('the chart keeps touch targets at 200 percent on 320 dp',
      (tester) async {
    await pump(tester, size: const Size(320, 1200), scale: 2);
    final bar = find.byKey(ValueKey(today));
    expect(
      tester.getSize(bar).width,
      greaterThanOrEqualTo(CommySizes.minTapTarget),
    );
    await tester.tap(bar);
    await settle(tester);
    expect(find.text(bytes(3)), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a disconnect clears the live plot and ignores late samples',
      (tester) async {
    final status = StreamController<TunnelStatus>();
    final samples = StreamController<TrafficSample>();
    addTearDown(status.close);
    addTearDown(samples.close);
    await pump(
      tester,
      extra: [
        coreStatusProvider.overrideWith((_) => status.stream),
        trafficProvider.overrideWith((_) => samples.stream),
      ],
    );
    status.add(TunnelStatus.connected(since: anchor, nodeId: 'n'));
    samples.add(transfer);
    await settle(tester);
    expect(find.byType(TrafficChart), findsOneWidget);
    expect(find.text(t.diagnostics.statsWindow), findsOneWidget);
    samples.add(transfer.copyWith(at: anchor.add(const Duration(seconds: 70))));
    await settle(tester);
    expect(
      tester.widget<TrafficChart>(find.byType(TrafficChart)).samples,
      hasLength(1),
    );
    status.add(const TunnelStatus.idle());
    await settle(tester);
    samples.add(transfer);
    await settle(tester);
    expect(find.byType(TrafficChart), findsNothing);
    expect(find.byType(TrafficWeekCard), findsOneWidget);
    expect(find.text(t.diagnostics.statsWindow), findsNothing);
  });
}
