import 'package:commy/src/di/repository_providers.dart';
import 'package:commy/src/state/settings_controller.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_repositories.dart';

void main() {
  late ProviderContainer container;
  late SettingsController controller;
  late _Store store;

  setUp(() {
    store = _Store();
    container = ProviderContainer(
      overrides: [settingsRepositoryProvider.overrideWithValue(store)],
    );
    controller = container.read(settingsControllerProvider.notifier);
    addTearDown(() async {
      container.dispose();
      await store.dispose();
    });
  });

  test('LAN sharing is granted with the selected port in one write', () async {
    expect(await controller.saveLanPort(8088, grantAccess: true), isTrue);
    expect(store.writes, 1);
    final current = (await store.read()).valueOrNull!;
    expect(current.allowLan, isTrue);
    expect(current.mixedPort, 8088);
    expect(await controller.saveLanPort(9191, grantAccess: false), isTrue);
    expect((await store.read()).valueOrNull!.mixedPort, 9191);
    expect(store.writes, 2);
  });

  test('a stale port editor cannot grant access after revocation', () async {
    await controller.saveLanPort(8088, grantAccess: true);
    final disabled = controller.disableLan();
    final stale = controller.saveLanPort(9191, grantAccess: false);
    await disabled;
    expect(await stale, isFalse);
    final current = (await store.read()).valueOrNull!;
    expect(current.allowLan, isFalse);
    expect(current.mixedPort, 8088);
    expect(store.writes, 2);
  });

  test('invalid or unwritten ports never enable LAN access', () async {
    expect(await controller.saveLanPort(65536, grantAccess: true), isFalse);
    expect(await controller.saveLanPort(0, grantAccess: true), isFalse);
    expect(store.writes, 0);
    store.rejectNextWrite = true;
    expect(await controller.saveLanPort(8088, grantAccess: true), isFalse);
    final current = (await store.read()).valueOrNull!;
    expect(current.allowLan, isFalse);
    expect(current.mixedPort, 4433);
  });

  test('concurrent changes are applied in order to the latest document',
      () async {
    await Future.wait([
      controller.setLocale('en'),
      controller.setAutoConnect(enabled: true),
      controller.setHideUnavailable(enabled: true),
      controller.setIpCheck(enabled: true),
      controller.setThemeMode(AppThemeMode.dark),
      controller.setNodeSort(NodeSort.latency),
      controller.setLocale('ru'),
    ]);
    final stored = (await store.read()).valueOrNull!;
    expect(stored.locale, 'ru');
    expect(stored.autoConnect, isTrue);
    expect(stored.hideUnavailable, isTrue);
    expect(stored.themeMode, AppThemeMode.dark);
    expect(stored.nodeSort, NodeSort.latency);
    expect(stored.ipCheckUrl, SettingsController.defaultIpCheckUrl);
    expect(stored.mixedPort, 4433);
    expect(container.read(settingsControllerProvider), isNull);
  });

  test('a failed read cannot silently reset unrelated settings', () async {
    store.rejectRead = true;
    await controller.setAutoConnect(enabled: true);
    expect(store.writes, 0);
    expect(container.read(settingsControllerProvider), isA<StorageFailure>());

    store.rejectRead = false;
    await controller.setHideUnavailable(enabled: true);
    expect(store.writes, 1);
    expect((await store.read()).valueOrNull?.mixedPort, 4433);
    expect(container.read(settingsControllerProvider), isNull);
  });

  test('a failed write does not break or pollute subsequent edits', () async {
    store.rejectNextWrite = true;
    final result = controller.setIpCheckUrl('https://exit.example/ip');
    final next = controller.setLocale('en');
    expect(await result, isFalse);
    await next;
    final stored = (await store.read()).valueOrNull!;
    expect(stored.ipCheckUrl, isEmpty);
    expect(stored.locale, 'en');
    expect(container.read(settingsControllerProvider), isNull);
  });

  test('reapplying the enabled switch preserves a custom service', () async {
    const url = 'https://exit.example:8443/api/v1/ip';
    expect(await controller.setIpCheckUrl(' $url '), isTrue);
    await controller.setIpCheck(enabled: true);
    expect((await store.read()).valueOrNull?.ipCheckUrl, url);
    await controller.setIpCheck(enabled: false);
    expect((await store.read()).valueOrNull?.ipCheckUrl, isEmpty);
  });

  test('a custom probe never changes the IP lookup or ping method', () async {
    const probe = 'http://203.0.113.10:8080/generate_204';
    const ip = 'https://ip.example/check';
    await Future.wait([
      controller.setIpCheckUrl(ip),
      controller.setLatencyProbeUrl(' $probe '),
      controller.setPingMethod(PingMethod.tcp),
    ]);
    final stored = (await store.read()).valueOrNull!;
    expect(stored.ipCheckUrl, ip);
    expect(stored.latencyProbeUrl, probe);
    expect(stored.pingMethod, PingMethod.tcp);
    expect(
      await controller.setLatencyProbeUrl(AppSettings.defaultLatencyProbeUrl),
      isTrue,
    );
    expect(
      (await store.read()).valueOrNull!.latencyProbeUrl,
      AppSettings.defaultLatencyProbeUrl,
    );
  });

  test('clearing a mirror cannot silently resume a previous schedule',
      () async {
    await controller.setRuleSetUpdateDays(7);
    await controller.setRuleSetSource('');
    await controller.setRuleSetSource('https://mirror.example/{tag}.srs');
    final settings = (await store.read()).valueOrNull!;
    expect(settings.isRuleSetSourceEnabled, isTrue);
    expect(settings.ruleSetUpdateDays, 0);
    expect(settings.isRuleSetAutoUpdateEnabled, isFalse);
  });

  test('an invalid source or interval cannot overwrite the current one',
      () async {
    await controller
        .setRuleSetSource('https://mirror.example/{tag}?key=secret');
    await controller.setRuleSetUpdateDays(4);
    final settings = (await store.read()).valueOrNull!;
    expect(settings.ruleSetSource, AppSettings.defaultRuleSetSource);
    expect(settings.ruleSetUpdateDays, 0);
  });

  test('public service addresses can be IPv4, IPv6 or named hosts', () {
    for (final input in [
      'https://exit.example',
      'https://203.0.113.1:8443/',
      'https://[2001:db8::1]/api/ip.json',
      ' https://ip.example/v1/ip ',
    ]) {
      for (final service in ServiceEndpoint.values) {
        expect(service.parse(input), isNotNull, reason: input);
      }
    }
  });

  test('malformed, secret or non-HTTPS links do not reach storage', () async {
    for (final input in [
      '',
      'http://probe.example/sub/abc',
      'http://[::1]:65536/',
      'http://user:pass@probe.example',
      'http://probe.example/generate_204?key=hidden',
      'vless://person@exit.example',
      'https:///ip',
      'https://-invalid.example',
      'https://exit..example/',
      'https://exit.example:0',
      'https://exit.example:65536/ip',
      'https://exit.example:/ip',
      'https://exit.example:wrong',
      'https://exit.example:99999999999999999999999999/ip',
      'https://exit.example/sub/personal',
      'https://exit.example/test path',
      'https://user:pass@exit.example/ip',
      'https://@exit.example/ip',
      'https://exit.example/ip?key=hidden',
      'https://exit.example/ip#secret',
      'https://exit.example/ip%3Fkey',
      'https://exit.example/sub/11111111-2222-3333-4444-555555555555',
    ]) {
      expect(await controller.setIpCheckUrl(input), isFalse, reason: input);
      expect(
        await controller.setLatencyProbeUrl(input),
        isFalse,
        reason: input,
      );
    }
    expect(await controller.setIpCheckUrl('http://exit.example/ip'), isFalse);
    expect(store.writes, 0);
  });
}

class _Store extends FakeSettingsRepository {
  _Store() : super(settings: const AppSettings(mixedPort: 4433));

  bool rejectRead = false;
  bool rejectNextWrite = false;
  int writes = 0;

  @override
  Future<Result<AppSettings, CommyFailure>> read() async {
    if (rejectRead) {
      return const Err(StorageFailure('Read failed'));
    }
    return super.read();
  }

  @override
  Future<Result<void, CommyFailure>> write(AppSettings settings) async {
    writes++;
    if (rejectNextWrite) {
      rejectNextWrite = false;
      return const Err(StorageFailure('Write failed'));
    }
    return super.write(settings);
  }
}
