import 'package:commy/src/di/use_case_providers.dart';
import 'package:commy/src/state/core_status_provider.dart';
import 'package:commy/src/state/library_providers.dart';
import 'package:commy_config/commy_config.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/commy_test_app.dart';

void main() {
  const endpoint = 'https://ip.example/status';
  const active = AppSettings(ipCheckUrl: endpoint, mixedPort: 7443);
  const credentials = LocalProxyAuth(password: 'synthetic');

  Future<ProviderContainer> scope(
    AppSettings settings, {
    LocalProxyAuth? authentication = credentials,
    TunnelStatus? status,
  }) async {
    final harness = CommyTestHarness(settings: settings);
    final container = ProviderContainer(
      overrides: harness.overrides(
        status: status ??
            TunnelStatus.connected(
              since: CommyTestHarness.now,
              listener: (port: settings.mixedPort, shared: settings.allowLan),
            ),
        extra: [
          localProxyAuthProvider.overrideWith((ref) async => authentication),
        ],
      ),
    );
    addTearDown(() async {
      container.dispose();
      await harness.dispose();
    });
    final core = container.listen(coreStatusProvider, (_, __) {});
    addTearDown(core.close);
    await container.read(coreStatusProvider.future);
    final settingsListener = container.listen(settingsProvider, (_, __) {});
    final authListener = container.listen(localProxyAuthProvider, (_, __) {});
    addTearDown(settingsListener.close);
    addTearDown(authListener.close);
    await container.read(settingsProvider.future);
    await container.read(localProxyAuthProvider.future);
    return container;
  }

  test('the private check uses only the configured loopback listener',
      () async {
    final proxy = (await scope(active)).read(ipCheckProxyProvider);
    expect(proxy?.host, '127.0.0.1');
    expect(proxy?.port, active.mixedPort);
    expect(proxy?.username, credentials.username);
    expect(proxy?.password, credentials.password);
    expect(proxy.toString(), isNot(contains(credentials.password)));
  });

  test('a stale, mismatched or absent listener cannot receive credentials',
      () async {
    for (final status in [
      const TunnelStatus.idle(),
      TunnelStatus.connected(since: CommyTestHarness.now),
      TunnelStatus.connected(
        since: CommyTestHarness.now,
        listener: (port: 2080, shared: false),
      ),
      TunnelStatus.connected(
        since: CommyTestHarness.now,
        listener: (port: 7443, shared: true),
      ),
    ]) {
      final container = await scope(active, status: status);
      expect(container.read(ipCheckProxyProvider), isNull);
    }
  });

  test('an unavailable keystore prevents a private lookup', () async {
    final container = await scope(active, authentication: null);
    expect(container.read(ipCheckProxyProvider), isNull);
    final result = await container.read(checkIpUseCaseProvider)();
    expect(result.failureOrNull, isA<ConfigInvalidFailure>());
  });

  test('unconfigured checks, bad URLs and invalid ports have no target',
      () async {
    for (final settings in [
      AppSettings.defaults,
      active.copyWith(ipCheckUrl: 'http://exit.example/ip'),
      active.copyWith(mixedPort: -2),
      active.copyWith(mixedPort: 70000),
    ]) {
      expect((await scope(settings)).read(ipCheckProxyProvider), isNull);
    }
  });

  test('the shared listener never receives private proxy credentials',
      () async {
    final scopeWithLan = await scope(active.copyWith(allowLan: true));
    final proxy = scopeWithLan.read(ipCheckProxyProvider);
    expect(proxy?.host, '127.0.0.1');
    expect(proxy?.port, active.mixedPort);
    expect(proxy?.username, isNull);
    expect(proxy?.password, isNull);
  });
}
