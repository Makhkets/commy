/// The repository layer of the composition root.
///
/// Everything here is typed as a **domain port**, never as its Drift or HTTP
/// implementation. That is the seam a widget test overrides: a screen test
/// swaps `nodeRepositoryProvider` for an in-memory list and never opens
/// SQLite.
library;

import 'dart:io';

import 'package:commy/src/di/infrastructure_providers.dart';
import 'package:commy/src/state/library_providers.dart';
import 'package:commy_config/commy_config.dart';
import 'package:commy_data/commy_data.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Servers and their groups.
final nodeRepositoryProvider = Provider<NodeRepository>((ref) {
  return DriftNodeRepository(
    database: ref.watch(databaseProvider),
    secrets: ref.watch(secretVaultProvider),
  );
});

/// Subscriptions. Their URLs are secrets and live in the keystore (rule R2).
final subscriptionRepositoryProvider = Provider<SubscriptionRepository>((ref) {
  return DriftSubscriptionRepository(
    database: ref.watch(databaseProvider),
    secrets: ref.watch(secretVaultProvider),
  );
});

/// Subscriptions, groups and servers replaced as one, for a restore.
final libraryStoreProvider = Provider<LibraryStore>((ref) {
  return DriftLibraryStore(
    database: ref.watch(databaseProvider),
    secrets: ref.watch(secretVaultProvider),
  );
});

/// Application settings, including the selected node id.
final settingsRepositoryProvider = Provider<SettingsRepository>((ref) {
  return DriftSettingsRepository(database: ref.watch(databaseProvider));
});

/// Routing policy and DNS.
final routingRepositoryProvider = Provider<RoutingRepository>((ref) {
  return DriftRoutingRepository(database: ref.watch(databaseProvider));
});

/// The geoip and geosite files on disk. Exception E-2.
final ruleSetRepositoryProvider = Provider<RuleSetRepository>((ref) {
  final repository = FileRuleSetRepository(
    client: ref.watch(httpClientProvider),
    checkRuleSet: ref.watch(coreClientProvider).checkRuleSet,
  );
  ref.onDispose(repository.dispose);
  return repository;
});

/// The in-memory log ring the diagnostics screen reads.
///
/// It is deliberately not persisted: a log that survives a reinstall is a log
/// that outlives the user's intent to keep it.
///
/// An export or a copy replaces the addresses of the user's own servers with
/// `[server]` (docs/09-security-privacy.md, «Что вырезается всегда»): a log
/// pasted into a public chat must not hand anyone the address to block. The
/// redactor only does that when it is told what those addresses are, and it
/// was never told — every dial line went out with the real IP or domain in
/// it. The list is read, not watched, and read at export time: the servers
/// that exist then are the ones to hide. Notices are left out on purpose;
/// `0.0.0.0` is nobody's server.
final logRepositoryProvider = Provider<LogRepository>((ref) {
  final repository = RingBufferLogRepository(
    redactor: LogRedactor(
      serverHosts: () => <String>[
        for (final node in ref.read(nodesProvider).value ?? const <ProxyNode>[])
          node.host,
      ],
    ),
  );
  ref.onDispose(repository.dispose);
  return repository;
});

/// Fetches subscription bodies over HTTP. Only user-entered hosts (rule R1).
///
/// The fetcher reads the headers and hands the body on as it came: the add
/// and refresh use cases read it into servers themselves. It used to go
/// through `SubscriptionResponseParser.parse`, which reads the body too —
/// every add and every refresh parsed the whole document twice on the UI
/// isolate and threw the first result away.
final subscriptionFetcherProvider = Provider<SubscriptionFetcher>((ref) {
  return HttpSubscriptionFetcher(
    client: ref.watch(httpClientProvider),
    payloadMapper: (body, headers) =>
        SubscriptionHeaders.from(headers).toPayload(body),
    identity: ref.watch(deviceIdentityProvider),
  );
});

/// Who this installation says it is to a subscription host (`x-hwid`).
///
/// Queue #21, the owner's decision of 2026-09-18. The identifier lives in the
/// encrypted store and the switch in the settings; both are read on every
/// fetch, so turning it off or resetting it takes effect on the next refresh.
///
/// The version of the OS and the model of the device come from the platform
/// channel rather than from `dart:io`, which reports a kernel build string for
/// the first and nothing at all for the second. Asked once, lazily, and only
/// if the switch is on — see `SystemSettings.deviceInfo`.
final deviceIdentityProvider = Provider<DeviceIdentity>((ref) {
  final system = ref.watch(systemSettingsProvider);
  return StoredDeviceIdentity(
    store: ref.watch(secureStoreProvider),
    settings: ref.watch(settingsRepositoryProvider),
    ids: ref.watch(idGeneratorProvider),
    platformName: _platformName(),
    describeDevice: system.deviceInfo,
  );
});

/// The platform's name, spelled the way panels list devices.
String _platformName() {
  if (Platform.isAndroid) {
    return 'Android';
  }
  if (Platform.isIOS) {
    return 'iOS';
  }
  if (Platform.isWindows) {
    return 'Windows';
  }
  if (Platform.isMacOS) {
    return 'macOS';
  }
  return 'Linux';
}

/// Daily traffic totals: two numbers a day, nothing per connection.
final trafficHistoryRepositoryProvider =
    Provider<TrafficHistoryRepository>((ref) {
  return DriftTrafficHistoryStore(database: ref.watch(databaseProvider));
});

// Not wired here: `DriftImportFailureStore`. It exists in commy_data and
// works, but the import sheet already holds this run's skipped lines in
// memory and no screen asks for older ones. It goes in when one does.
