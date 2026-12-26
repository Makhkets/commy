import 'dart:async';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/screens/diagnostics/connection_sheet.dart';
import 'package:commy/src/screens/diagnostics/connections_screen.dart';
import 'package:commy/src/state/tunnel_controller.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/commy_fonts.dart';
import '../support/commy_test_app.dart';
import '../support/connection_fixtures.dart';

void main() {
  setUpAll(loadCommyFonts);
  final t = Translations();
  final labels = t.diagnostics;
  final entries = connectionFixtures();
  final live = TunnelStatus.connected(since: CommyTestHarness.now, nodeId: 'n');

  Future<void> pump(
    WidgetTester tester, {
    Size size = const Size(390, 1050),
    double scale = 1,
    List<ProxyNode> nodes = const [],
    Stream<List<ConnectionInfo>>? samples,
    Stream<TunnelStatus>? status,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final harness = CommyTestHarness(nodes: nodes);
    addTearDown(harness.dispose);
    await tester.pumpWidget(
      harness.wrap(
        MediaQuery(
          data: MediaQueryData(
            size: size,
            textScaler: TextScaler.linear(scale),
            disableAnimations: true,
          ),
          child: const ConnectionsScreen(),
        ),
        extra: [
          connectionsProvider.overrideWith(
            (_) => samples ?? Stream.value(entries),
          ),
          coreStatusProvider.overrideWith((_) => status ?? Stream.value(live)),
        ],
      ),
    );
    await settle(tester);
  }

  testWidgets('a known route is searchable by name and retains its exact tag',
      (tester) async {
    final sample = entries.first.copyWith(outbound: 'node-local-7');
    await pump(
      tester,
      nodes: [testNode(id: 'local-7', name: 'Utrecht 7')],
      samples: Stream.value([sample, entries.last]),
    );
    await tester.enterText(find.byType(SearchField), 'utrecht UDP');
    await settle(tester);
    final row = tester.widget<ConnectionRow>(find.byType(ConnectionRow));
    expect(row.connection.outbound, 'Utrecht 7');
    await tester.tap(find.text(sample.host));
    await tester.pumpAndSettle();
    expect(find.text('Utrecht 7\nnode-local-7'), findsOneWidget);
    expect(sample.outbound, 'node-local-7');
  });

  testWidgets('search combines address, transport, outbound and rule',
      (tester) async {
    await pump(tester);
    final field = find.byType(SearchField);
    await tester.enterText(field, '  UDP  proxy MEDIA  .ORG ');
    await settle(tester);
    expect(find.byType(ConnectionRow), findsOneWidget);
    expect(find.text(entries.first.host), findsOneWidget);
    expect(
      find.text(labels.connectionMatches(shown: 1, total: entries.length)),
      findsOneWidget,
    );
    await tester.enterText(field, entries.first.id);
    await settle(tester);
    expect(find.text(labels.connectionNoMatch), findsOneWidget);
    await tester.tap(find.text(labels.connectionReset));
    await settle(tester);
    expect(find.byType(ConnectionRow), findsNWidgets(entries.length));
  });

  testWidgets('ordering is stable and leaves core snapshots unchanged',
      (tester) async {
    await pump(tester);
    final first = entries.first;
    for (final (label, host) in [
      (labels.orderBytes, 'files.example.net'),
      (labels.orderTime, '192.0.2.12'),
      (labels.orderAddress, '192.0.2.12'),
      (labels.orderCurrent, first.host),
    ]) {
      await tester.tap(find.byType(CommyChip));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      final row =
          tester.widget<ConnectionRow>(find.byType(ConnectionRow).first);
      expect(row.connection.host, host);
      expect(entries.first, first);
    }
  });

  testWidgets('the detail snapshot survives a disappearing connection',
      (tester) async {
    final snapshots = StreamController<List<ConnectionInfo>>();
    addTearDown(snapshots.close);
    await pump(tester, samples: snapshots.stream);
    final current = entries.first.copyWith(
      rule: 'domain_suffix=example.org && network=udp && port=443',
    );
    snapshots.add([current]);
    await settle(tester);
    await tester.tap(find.text(current.host));
    await tester.pumpAndSettle();
    snapshots.add([]);
    await settle(tester);
    final sheet = find.byType(ConnectionSheet);
    expect(sheet, findsOneWidget);
    expect(
      find.descendant(of: sheet, matching: find.text(current.rule)),
      findsOneWidget,
    );
    expect(find.textContaining(current.id), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(find.text(current.host), findsNothing);
  });

  testWidgets('the last snapshot is discarded as soon as the tunnel stops',
      (tester) async {
    final status = StreamController<TunnelStatus>();
    addTearDown(status.close);
    await pump(tester, status: status.stream);
    status.add(live);
    await tester.pumpAndSettle();
    expect(find.text(entries.first.host), findsOneWidget);
    status.add(const TunnelStatus.idle());
    await settle(tester);
    expect(find.byType(ConnectionRow), findsNothing);
    expect(find.text(labels.goConnect), findsOneWidget);
  });

  testWidgets('long rules and large volumes fit narrow accessibility layouts',
      (tester) async {
    await pump(
      tester,
      size: const Size(320, 1200),
      scale: 2,
      samples: Stream.value([
        entries.first.copyWith(
          host: 'longest-host-in-a-connection.example.org',
          downloadTotal: 928374928374,
          uploadTotal: 928371298372,
          rule: 'domain_suffix=example.org && network=udp && port=443',
        ),
      ]),
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.byType(ConnectionRow));
    await tester.pumpAndSettle();
    expect(find.byType(ConnectionSheet), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
