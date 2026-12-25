import 'package:commy/src/di/repository_providers.dart';
import 'package:commy/src/state/ip_check_endpoint.dart';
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

  test('public service addresses can be IPv4, IPv6 or named hosts', () {
    for (final input in [
      'https://exit.example',
      'https://203.0.113.1:8443/',
      'https://[2001:db8::1]/api/ip.json',
      ' https://ip.example/v1/ip ',
    ]) {
      expect(IpCheckEndpoint.parse(input), isNotNull, reason: input);
    }
  });

  test('malformed, secret or non-HTTPS links do not reach storage', () async {
    for (final input in [
      '',
      'http://exit.example/ip',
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
    }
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
