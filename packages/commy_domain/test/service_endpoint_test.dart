import 'package:commy_domain/commy_domain.dart';
import 'package:test/test.dart';

import 'support/backup_fakes.dart';

void main() {
  test('restoring unsafe endpoints disables them without resetting the rest',
      () {
    final restored = AppSettings.fromJson({
      'themeMode': 'light',
      'ipCheckUrl': 'http://exit.example/json',
      'latencyProbeUrl': 'https://probe.example/sub/private',
      'ruleSetSource': 'https://account:secret@mirror.example/{tag}.srs',
      'ruleSetUpdateDays': 7,
      'autoSelect': true,
      'failover': true,
    });
    expect(restored.themeMode, AppThemeMode.light);
    expect(restored.ipCheckUrl, isEmpty);
    expect(restored.latencyProbeUrl, isEmpty);
    expect(restored.ruleSetSource, isEmpty);
    expect(restored.autoSelect, isFalse);
    expect(restored.failover, isFalse);
    expect(restored.isRuleSetAutoUpdateEnabled, isFalse);
    expect(restored.ruleSetUpdateDays, 0);
    expect(restored.toJson().toString(), isNot(contains('secret')));
  });

  test('a wrong field type cannot restore a default provider by mistake', () {
    final settings = AppSettings.fromJson({
      'latencyProbeUrl': 3,
      'ipCheckUrl': false,
      'ruleSetSource': [],
      'ruleSetUpdateDays': 1,
    });
    expect(settings.isLatencyProbeEnabled, isFalse);
    expect(settings.isIpCheckEnabled, isFalse);
    expect(settings.isRuleSetAutoUpdateEnabled, isFalse);
    expect(
      AppSettings.fromJson({}).latencyProbeUrl,
      AppSettings.defaultLatencyProbeUrl,
    );
    expect(
      AppSettings.fromJson({}).ruleSetSource,
      AppSettings.defaultRuleSetSource,
    );
  });

  test('a valid custom IP server and a local test endpoint round trip', () {
    const settings = AppSettings(
      ipCheckUrl: 'https://ip.example:9443/json',
      latencyProbeUrl: 'http://203.0.113.10/generate_204',
      ruleSetSource: 'http://10.0.2.2:18555/{tag}.srs',
      autoSelect: true,
      failover: true,
    );
    expect(AppSettings.fromJson(settings.toJson()), settings);
  });

  test('private links cannot be written to plain settings', () {
    const settings = AppSettings(
      ipCheckUrl: 'https://exit.example/token/private',
      latencyProbeUrl: 'https://login:private@probe.example/',
      ruleSetSource: 'https://private@mirror.example/{tag}.srs',
    );
    expect(settings.toJson().toString(), isNot(contains('private')));
  });

  test('mirror templates can contain a public tag but never a credential', () {
    for (final template in [
      'https://mirror.example/api?key=private&list={tag}',
      'https://mirror.example/list?%74oken=private',
      'https://mirror.example/{tag}.srs?api_key=private',
      'https://mirror.example/{tag}?X-Amz-Signature=private',
      'https://mirror.example/sub/private',
      'https://mirror.example/00000000-0000-0000-0000-000000000000/{tag}.srs',
      'https://mirror.example/{tag}.srs?auth=private',
      'https://mirror.example/%FF/{tag}',
    ]) {
      final settings = AppSettings(ruleSetSource: template);
      expect(settings.ruleSetUrl('geoip-ru'), isNull, reason: template);
      expect(settings.toJson()['ruleSetSource'], isEmpty);
    }
    const public = AppSettings(
      ruleSetSource: 'https://mirror.example/list?kind={kind}&name={tag}',
    );
    expect(public.ruleSetUrl('geoip-ru')?.queryParameters['name'], 'geoip-ru');
    expect(AppSettings.fromJson(public.toJson()), public);
    final revision = 'ab' * 20;
    final pinned = AppSettings(
      ruleSetSource: 'https://mirror.example/project/$revision/{tag}.srs',
    );
    expect(AppSettings.fromJson(pinned.toJson()), pinned);
  });

  test('IP lookups validate the configured HTTPS service on every use',
      () async {
    final storage = MemorySettingsRepository();
    final probe = _IpProbe();
    final check = CheckIpUseCase(settings: storage, probe: probe);
    for (final url in [
      'http://exit.example/ip',
      'https://exit.example/path?secret=hidden',
      'ftp://ip.example/test',
      'https://exit.example:70000/',
      'https://a:b@exit.example/',
    ]) {
      storage.settings = AppSettings(ipCheckUrl: url);
      final result = await check();
      expect(result.failureOrNull, isA<ConfigInvalidFailure>(), reason: url);
    }
    storage.settings = AppSettings.defaults;
    expect((await check()).isOk, isTrue);
    expect(probe.destinations, isEmpty);
    const valid = 'https://exit.example/test';
    storage.settings = const AppSettings(ipCheckUrl: valid);
    expect((await check()).valueOrNull?.ip, '203.0.113.12');
    expect(probe.destinations, [Uri.parse(valid)]);
  });

  test('a bad latency address never reaches the running outbound', () async {
    final storage = MemorySettingsRepository();
    final core = _Core();
    final check = CheckReachabilityUseCase(core: core, settings: storage);
    for (final url in [
      'https://example.test?token=hidden',
      'https://example.test/sub/secret',
      'gopher://example.test',
    ]) {
      storage.settings = AppSettings(latencyProbeUrl: url);
      final result = await check(outboundTag: 'node-test');
      expect(result.failureOrNull, isA<ConfigInvalidFailure>());
    }
    expect(core.destinations, isEmpty);
    const valid = 'http://check.example/status';
    storage.settings = const AppSettings(latencyProbeUrl: valid);
    expect((await check(outboundTag: 'node-test')).valueOrNull, Duration.zero);
    expect(core.destinations, [Uri.parse(valid)]);
  });
}

class _IpProbe implements IpCheckProbe {
  final destinations = <Uri>[];

  @override
  Future<Result<IpCheckResult, CommyFailure>> probe(Uri endpoint) async {
    destinations.add(endpoint);
    return const Ok(IpCheckResult(ip: '203.0.113.12'));
  }
}

class _Core implements CoreClient {
  final destinations = <Uri>[];

  @override
  Future<Duration?> urlTest(String tag, Uri probe) async {
    destinations.add(probe);
    return Duration.zero;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}
