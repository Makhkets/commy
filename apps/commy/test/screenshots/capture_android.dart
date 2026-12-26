/// Renders the Android listing from real screens, in both languages. Run
/// deliberately with `fvm flutter test test/screenshots/capture_android.dart`.
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/screens/diagnostics/connections_screen.dart';
import 'package:commy/src/screens/diagnostics/stats_screen.dart';
import 'package:commy/src/screens/home/home_screen.dart';
import 'package:commy/src/screens/settings/routing_screen.dart';
import 'package:commy/src/screens/settings/settings_screen.dart';
import 'package:commy/src/state/tunnel_controller.dart';
import 'package:commy_config/commy_config.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/commy_fonts.dart';
import '../support/commy_test_app.dart';
import '../support/connection_fixtures.dart';

const _store = '../../fastlane/metadata/android';
const _frame = ValueKey<String>('android-listing');
const _frameForBanner = Size(432, 768);
const _phone = Size(450, 800);
const _banner = Size(1024, 500);
const _density = 2.4;
const int _mib = 1024 * 1024;

enum _Shot { home, favorites, routing, connections, stats, settings, banner }

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCommyFonts();
    await LocaleSettings.setLocale(AppLocale.en);
    await LocaleSettings.setLocale(AppLocale.ru);
  });
  tearDown(() => LocaleSettings.setLocaleSync(AppLocale.ru));

  for (final (locale, directory) in [
    (AppLocale.ru, 'ru-RU'),
    (AppLocale.en, 'en-US'),
  ]) {
    final images = '$_store/$directory/images';
    for (final shot in _Shot.values) {
      testWidgets('$directory / ${shot.name}', (tester) async {
        LocaleSettings.setLocaleSync(locale);
        final banner = shot == _Shot.banner;
        final density = banner ? 1.0 : _density;
        final size = banner ? _banner : _phone;
        tester.view
          ..physicalSize = size * density
          ..devicePixelRatio = density;
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(tester.view.reset);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );

        final nodes =
            shot == _Shot.home ? _library().take(3).toList() : _library();
        final now = CommyTestHarness.now;
        final harness = CommyTestHarness(
          nodes: nodes,
          subscriptions: [_subscription(locale)],
          settings: AppSettings(locale: locale.languageCode),
          trafficDays: _week(),
        );
        addTearDown(harness.dispose);
        await harness.settingsRepository.writeSelectedNodeId(nodes.first.id);
        await harness.routingRepository.write(_policy);
        final theme = switch (shot) {
          _Shot.routing || _Shot.settings => CommyTheme.light,
          _Shot.favorites || _Shot.stats => CommyTheme.dark,
          _ => CommyTheme.slate,
        };
        final child = switch (shot) {
          _Shot.home || _Shot.favorites => const HomeScreen(),
          _Shot.routing => const RoutingScreen(),
          _Shot.connections => const ConnectionsScreen(),
          _Shot.stats => const StatsScreen(),
          _Shot.settings => const SettingsScreen(),
          _Shot.banner => const _Banner(),
        };
        await tester.pumpWidget(
          RepaintBoundary(
            key: _frame,
            child: harness.wrap(
              child,
              theme: theme,
              status: TunnelStatus.connected(
                since: now.subtract(const Duration(minutes: 42)),
                nodeId: nodes.first.id,
              ),
              extra: _streams(nodes.first),
            ),
          ),
        );
        await settle(tester);
        if (shot == _Shot.favorites) {
          await tester.tap(find.byIcon(CommyIcons.search));
          await settle(tester);
          await tester.tap(find.byIcon(CommyIcons.favorite).first);
          FocusManager.instance.primaryFocus?.unfocus();
          await settle(tester);
        }
        await tester.pump(const Duration(seconds: 1));
        expect(tester.takeException(), isNull);
        final name =
            banner ? 'featureGraphic' : 'phoneScreenshots/${shot.index + 1}';
        await _write(tester, '$images/$name.png', density);
        if (banner) {
          File('../../assets/branding/icon-512.png')
              .copySync('$images/icon.png');
        }
      });
    }
  }
}

Future<void> _write(WidgetTester tester, String path, double density) async {
  final layer = tester.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  final bytes = await tester.runAsync(() async {
    final image = await layer.toImage(pixelRatio: density);
    try {
      final result = await image.toByteData(format: ui.ImageByteFormat.png);
      return result?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  });
  if (bytes == null) {
    fail('Could not render $path');
  }
  final file = File(path);
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes);
  if (path.endsWith('featureGraphic.png')) {
    // The feature graphic must be a true-colour PNG without an alpha channel.
    final conversion = Process.runSync('magick', [
      path,
      '-alpha',
      'off',
      '-strip',
      '-define',
      'png:exclude-chunk=date,time',
      'PNG24:$path',
    ]);
    expect(conversion.exitCode, 0, reason: conversion.stderr.toString());
  }
}

List<ProxyNode> _library() {
  const members = [
    ('Amsterdam 03', 'NL', 48, Protocol.vless),
    ('Frankfurt 01', 'DE', 62, Protocol.trojan),
    ('Warsaw 10', 'PL', 74, Protocol.hysteria2),
    ('Helsinki 02', 'FI', 81, Protocol.vless),
    ('Stockholm 04', 'SE', 87, Protocol.shadowsocks),
    ('Paris 02', 'FR', 94, Protocol.tuic),
    ('London 01', 'GB', 112, Protocol.vless),
    ('Vienna 03', 'AT', 118, Protocol.vmess),
    ('Zurich 01', 'CH', 120, Protocol.vless),
    ('Milan 02', 'IT', 133, Protocol.vless),
    ('New York 02', 'US', 156, Protocol.trojan),
    ('Tokyo 01', 'JP', 189, Protocol.hysteria2),
  ];
  return [
    for (final (index, (name, code, ms, protocol)) in members.indexed)
      testNode(
        id: 'demo-$index',
        subscriptionId: 'demo',
        name: name,
        countryCode: code,
        latency: Duration(milliseconds: ms),
      ).copyWith(
        host: '${code.toLowerCase()}.example.net',
        protocol: protocol,
        params: protocol == Protocol.vless ? null : const {},
        isFavorite: index != 1 && index < 8,
      ),
  ];
}

Subscription _subscription(AppLocale locale) => Subscription(
      id: 'demo',
      name: locale == AppLocale.ru ? 'Мои серверы' : 'My servers',
      url: Uri.parse('https://panel.example.net/sub/demo'),
      lastUpdatedAt: CommyTestHarness.now.subtract(const Duration(hours: 2)),
      autoUpdate: true,
      updateIntervalHours: 12,
      userInfo: SubscriptionUserInfo(
        upload: 8 * 1024 * _mib,
        download: 54 * 1024 * _mib,
        total: 100 * 1024 * _mib,
        expire: CommyTestHarness.now.add(const Duration(days: 18)),
      ),
    );

const _policy = RoutingPolicy(
  rules: [
    RoutingRule(id: '1', matcher: 'geoip:private', action: RuleAction.direct),
    RoutingRule(
      id: '2',
      matcher: 'geosite:category-ads-all',
      action: RuleAction.block,
      sortIndex: 1,
    ),
    RoutingRule(
      id: '3',
      matcher: 'domain:office.example.net',
      action: RuleAction.proxy,
      sortIndex: 2,
    ),
  ],
);

List<TrafficDay> _week() {
  final now = CommyTestHarness.now;
  return [
    for (final (index, down)
        in [1440, 2912, 1024, 3720, 2413, 3120, 3300].indexed)
      TrafficDay(
        day: DateTime(now.year, now.month, now.day + index - 6),
        scope: TrafficDay.allScope,
        upBytes: down * _mib ~/ 8,
        downBytes: down * _mib,
      ),
  ];
}

List<Override> _streams(ProxyNode node) => [
      trafficProvider.overrideWith(
        (_) => Stream.fromIterable([
          for (var index = 0; index <= 60; index++)
            TrafficSample(
              at: CommyTestHarness.now.subtract(Duration(seconds: 60 - index)),
              uplink: 384 * 1024,
              downlink:
                  (index ~/ 8 % 4 + 1) * _mib + (index * 73 % 13) * _mib ~/ 20,
              uplinkTotal: 214 * _mib,
              downlinkTotal: 3072 * _mib,
            ),
        ]),
      ),
      connectionsProvider.overrideWith(
        (_) => Stream.value([
          for (final connection in connectionFixtures())
            if (connection.outbound == 'proxy')
              connection.copyWith(outbound: SingBoxTags.forNode(node))
            else
              connection,
        ]),
      ),
    ];

/// The feature graphic uses the same home widget at phone width. All text
/// and paint come from the locale and theme loaded for the listing.
class _Banner extends StatelessWidget {
  const _Banner();

  @override
  Widget build(BuildContext context) {
    final app = Translations.of(context).app;
    final colors = context.colors;
    final space = context.spacing;
    final type = context.typography;
    return Material(
      color: colors.bgCanvas,
      child: Stack(
        children: [
          Positioned(
            left: space.s20,
            top: 0,
            bottom: 0,
            width: _banner.width / 2 - space.s20 * 2,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(
                  width: _frameForBanner.width - space.s24,
                  child: FittedBox(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      app.wordmark,
                      style: type.displayXl.copyWith(color: colors.textPrimary),
                    ),
                  ),
                ),
                SizedBox(height: space.s5),
                Text(
                  app.tagline,
                  style: type.display.copyWith(color: colors.textSecondary),
                ),
              ],
            ),
          ),
          Positioned(
            right: space.s20,
            top: space.s16 + space.s2,
            width: _frameForBanner.width,
            height: _frameForBanner.height,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.borderStrong,
                borderRadius: context.radii.plateAll,
              ),
              child: Padding(
                padding: EdgeInsets.all(space.s05),
                child: ClipRRect(
                  borderRadius: context.radii.plateAll,
                  child: MediaQuery(
                    data:
                        MediaQuery.of(context).copyWith(size: _frameForBanner),
                    child: Theme(
                      data: CommyTheme.dark,
                      child: const HomeScreen(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
