/// The use-case layer of the composition root.
///
/// Nothing here holds state; every provider is a pure assembly of ports. A
/// screen watches a use case, calls it, and gets a `Result` back — the
/// `try/catch` boundary is already inside `commy_domain`.
library;

import 'package:commy/src/config/selector_config_generator.dart';
import 'package:commy/src/di/infrastructure_providers.dart';
import 'package:commy/src/di/repository_providers.dart';
import 'package:commy/src/state/core_status_provider.dart';
import 'package:commy/src/state/library_providers.dart';
import 'package:commy_config/commy_config.dart';
import 'package:commy_data/commy_data.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Turns app state into a complete sing-box configuration (step 5 of
/// docs/02-architecture.md).
///
/// It hands the builder every stored node, not just the chosen one, so that
/// the running core has a selector group to switch inside.
final configGeneratorProvider = Provider<ConfigGenerator>((ref) {
  return SelectorConfigGenerator(
    platform: ref.watch(configPlatformProvider),
    knownNodes: () => ref.read(nodesProvider).value ?? const <ProxyNode>[],
    // Both read, not watched: the generator is asked for a document at the
    // moment a tunnel starts or reloads, and it wants what is true then.
    ruleSetDirectory: () => ref.read(ruleSetDirectoryProvider).value,
    availableRuleSets: () => <String>{
      for (final set in ref.read(ruleSetsProvider).value ?? const <RuleSet>[])
        set.tag,
    },
    localProxyAuth: () => ref.read(localProxyAuthProvider).value,
    onWarnings: (warnings) {
      ref.read(configWarningsProvider.notifier).report(warnings);
      final logger = ref.read(appLoggerProvider);
      for (final warning in warnings) {
        logger.warn('$warning', tag: 'config');
      }
    },
    // Logged, so that "why is this server not in the running core" has an
    // answer on the diagnostics screen. The name and the reason; never the
    // node, which carries its credentials.
    onLeftOut: (nodes) {
      final logger = ref.read(appLoggerProvider);
      for (final node in nodes) {
        logger.warn('$node', tag: 'config');
      }
    },
  );
});

/// What the loopback proxy of the IP check asks for, from the keystore.
///
/// `null` while the keystore has not answered, and for good when it cannot:
/// the builder then leaves that proxy out rather than open it to every app.
final localProxyAuthProvider = FutureProvider<LocalProxyAuth?>((ref) async {
  final secret = (await ref.watch(secretVaultProvider).ensureLocalProxySecret())
      .valueOrNull;
  return secret == null ? null : LocalProxyAuth(password: secret);
});

/// What the last configuration build had to leave out.
///
/// Empty on a clean build. A rule naming a rule set that is not on disk is
/// dropped so the tunnel still comes up — which is the right call, and a
/// silent one until somebody shows this list.
final configWarningsProvider =
    NotifierProvider<ConfigWarnings, List<RoutingWarning>>(ConfigWarnings.new);

/// Holds the notes from the most recent build.
class ConfigWarnings extends Notifier<List<RoutingWarning>> {
  @override
  List<RoutingWarning> build() => const <RoutingWarning>[];

  /// Replaces the list with what the latest build produced.
  ///
  /// Compared before assigning: a build happens on every connect, and handing
  /// Riverpod a new-but-equal list would rebuild the routing screen each time.
  void report(List<RoutingWarning> warnings) {
    if (Structural.listEquals(state, warnings)) {
      return;
    }
    state = List<RoutingWarning>.unmodifiable(warnings);
  }
}

/// Turns pasted text into stored nodes.
final importLinksUseCaseProvider = Provider<ImportLinksUseCase>((ref) {
  return ImportLinksUseCase(
    parser: ref.watch(linkParserProvider),
    nodes: ref.watch(nodeRepositoryProvider),
  );
});

/// Asks a provider's meeting point for its latest recovery manifest —
/// exception E-4 (docs/adr/0019-subscription-domain-recovery.md). Its own
/// provider so that tests replace it and never open a socket.
final rendezvousFetcherProvider = Provider<RendezvousFetcher>((ref) {
  return HttpRendezvousFetcher(client: ref.watch(httpClientProvider));
});

/// Reads, checks and applies a provider's signed recovery manifests, for the
/// add and the refresh alike.
final recoveryEngineProvider = Provider<RecoveryEngine>((ref) {
  return RecoveryEngine(
    reader: const ManifestReader(verifier: Ed25519SignatureVerifier()),
    rendezvous: ref.watch(rendezvousFetcherProvider),
  );
});

/// Downloads a subscription and stores it with its nodes.
final addSubscriptionUseCaseProvider = Provider<AddSubscriptionUseCase>((ref) {
  return AddSubscriptionUseCase(
    fetcher: ref.watch(subscriptionFetcherProvider),
    parser: ref.watch(linkParserProvider),
    subscriptions: ref.watch(subscriptionRepositoryProvider),
    nodes: ref.watch(nodeRepositoryProvider),
    ids: ref.watch(idGeneratorProvider),
    recovery: ref.watch(recoveryEngineProvider),
  );
});

/// Points a subscription at a new address, keeping the card.
final changeSubscriptionUrlUseCaseProvider =
    Provider<ChangeSubscriptionUrlUseCase>((ref) {
  return ChangeSubscriptionUrlUseCase(
    subscriptions: ref.watch(subscriptionRepositoryProvider),
  );
});

/// Accepts or turns down a provider's signed change of address.
final resolveDomainChangeUseCaseProvider =
    Provider<ResolveDomainChangeUseCase>((ref) {
  return ResolveDomainChangeUseCase(
    subscriptions: ref.watch(subscriptionRepositoryProvider),
  );
});

/// Refreshes an existing subscription in place.
final updateSubscriptionUseCaseProvider =
    Provider<UpdateSubscriptionUseCase>((ref) {
  return UpdateSubscriptionUseCase(
    fetcher: ref.watch(subscriptionFetcherProvider),
    parser: ref.watch(linkParserProvider),
    subscriptions: ref.watch(subscriptionRepositoryProvider),
    nodes: ref.watch(nodeRepositoryProvider),
    recovery: ref.watch(recoveryEngineProvider),
  );
});

/// Builds a configuration and starts the tunnel.
final connectUseCaseProvider = Provider<ConnectUseCase>((ref) {
  final platform = ref.watch(configPlatformProvider);
  return ConnectUseCase(
    core: ref.watch(coreClientProvider),
    nodes: ref.watch(nodeRepositoryProvider),
    settings: ref.watch(settingsRepositoryProvider),
    routing: ref.watch(routingRepositoryProvider),
    generator: ref.watch(configGeneratorProvider),
    // Rule R7 and docs/adr/0005: the Clash API is a desktop-only debug
    // surface. Asking for it on a phone would spend the tunnel extension's
    // memory budget on an HTTP server nobody can reach.
    includeClashApi: platform.allowsClashApi,
  );
});

/// Applies a changed routing policy, DNS or settings to a running core.
///
/// Through `CoreClient.reload`, which keeps the TUN device. The alternative,
/// stop-then-start, is a disconnect the user did not ask for, and a window
/// with no tunnel at all (rule R6).
final reloadUseCaseProvider = Provider<ReloadUseCase>((ref) {
  final platform = ref.watch(configPlatformProvider);
  return ReloadUseCase(
    core: ref.watch(coreClientProvider),
    builder: BuildConfigUseCase(
      nodes: ref.watch(nodeRepositoryProvider),
      settings: ref.watch(settingsRepositoryProvider),
      routing: ref.watch(routingRepositoryProvider),
      generator: ref.watch(configGeneratorProvider),
      includeClashApi: platform.allowsClashApi,
    ),
  );
});

/// Stops the tunnel.
final disconnectUseCaseProvider = Provider<DisconnectUseCase>((ref) {
  return DisconnectUseCase(core: ref.watch(coreClientProvider));
});

/// Gathers the user's setup and seals it under their password (G10).
final exportBackupUseCaseProvider = Provider<ExportBackupUseCase>((ref) {
  return ExportBackupUseCase(
    library: ref.watch(libraryStoreProvider),
    settings: ref.watch(settingsRepositoryProvider),
    routing: ref.watch(routingRepositoryProvider),
    ruleSets: ref.watch(ruleSetRepositoryProvider),
    cipher: ref.watch(backupCipherProvider),
    appVersion: ref.watch(appInfoProvider).version,
    platform: ref.watch(configPlatformProvider).name,
  );
});

/// Opens a backup and reads what it holds, changing nothing.
final readBackupUseCaseProvider = Provider<ReadBackupUseCase>((ref) {
  return ReadBackupUseCase(cipher: ref.watch(backupCipherProvider));
});

/// Replaces what the phone has with what a backup holds.
final restoreBackupUseCaseProvider = Provider<RestoreBackupUseCase>((ref) {
  return RestoreBackupUseCase(
    library: ref.watch(libraryStoreProvider),
    settings: ref.watch(settingsRepositoryProvider),
    routing: ref.watch(routingRepositoryProvider),
    ruleSets: ref.watch(ruleSetRepositoryProvider),
    platform: ref.watch(configPlatformProvider).name,
    requiredRuleSets: (routing) => RouteSectionBuilder.requiredRuleSets(
      routing: routing,
      platform: ref.read(configPlatformProvider),
    ),
  );
});

/// Ends one flow without changing the route or disconnecting the tunnel.
final closeConnectionUseCaseProvider = Provider<CloseConnectionUseCase>((ref) {
  return CloseConnectionUseCase(core: ref.watch(coreClientProvider));
});

/// Switches the outbound inside a running core.
///
/// Deliberately not stop-then-start: restarting drops every open connection,
/// and docs/05-ux-flows.md calls that out as the wrong behaviour.
final switchNodeUseCaseProvider = Provider<SwitchNodeUseCase>((ref) {
  return SwitchNodeUseCase(
    core: ref.watch(coreClientProvider),
    settings: ref.watch(settingsRepositoryProvider),
  );
});

/// Measures one node, the way the "Ping" setting says, and stores the result.
final measureLatencyUseCaseProvider = Provider<MeasureLatencyUseCase>((ref) {
  return MeasureLatencyUseCase(
    core: ref.watch(coreClientProvider),
    probe: ref.watch(latencyProbeProvider),
    nodes: ref.watch(nodeRepositoryProvider),
    settings: ref.watch(settingsRepositoryProvider),
    routing: ref.watch(routingRepositoryProvider),
    generator: ref.watch(configGeneratorProvider),
  );
});

/// Name resolution and the TLS handshake of a diagnosis. Its own provider so
/// that tests replace it and never open a socket.
final networkDiagnosticsProvider = Provider<NetworkDiagnostics>(
  (ref) => const IoNetworkDiagnostics(),
);

/// "Why does it not connect?" — a server checked one layer at a time.
final diagnoseNodeUseCaseProvider = Provider<DiagnoseNodeUseCase>((ref) {
  return DiagnoseNodeUseCase(
    network: ref.watch(networkDiagnosticsProvider),
    probe: ref.watch(latencyProbeProvider),
    core: ref.watch(coreClientProvider),
    settings: ref.watch(settingsRepositoryProvider),
    routing: ref.watch(routingRepositoryProvider),
    generator: ref.watch(configGeneratorProvider),
  );
});

/// The `checking` step: a live tunnel is not the same as working internet.
final checkReachabilityUseCaseProvider =
    Provider<CheckReachabilityUseCase>((ref) {
  return CheckReachabilityUseCase(
    core: ref.watch(coreClientProvider),
    settings: ref.watch(settingsRepositoryProvider),
  );
});

/// Times a server directly: its TCP handshake, or an ICMP echo, which the
/// platform sends (`SystemSettings.ping`).
///
/// A provider of its own so a test can put a scripted probe in its place: the
/// real one opens a socket, and a widget test that dials out is rule R1 with a
/// different blast radius.
final latencyProbeProvider = Provider<LatencyProbe>((ref) {
  final system = ref.watch(systemSettingsProvider);
  return SocketLatencyProbe(echo: system.ping);
});

/// Only use the inbound that the configuration builder would create. A
/// shared LAN listener needs no credentials. A missing keystore secret must
/// never turn the private listener into an unauthenticated IP lookup.
final ipCheckProxyProvider = Provider<ProxyEndpoint?>((ref) {
  final (endpoint, port, shared) = ref.watch(
    settingsProvider.select((data) {
      final settings = data.asData?.value;
      return (
        settings?.ipCheckEndpoint,
        settings?.mixedPort,
        settings?.allowLan
      );
    }),
  );
  if (endpoint == null || port == null || !AppSettings.isValidMixedPort(port)) {
    return null;
  }
  // During a reload the stored port may point to a different application.
  // Never send a request or loopback credentials until the core confirms it.
  final listener = ref.watch(
    coreStatusProvider.select((data) => data.asData?.value.listener),
  );
  if (listener == null || listener.port != port || listener.shared != shared) {
    return null;
  }
  if (listener.shared) return ProxyEndpoint.loopback(port);
  final auth = ref.watch(localProxyAuthProvider).asData?.value;
  if (auth == null) return null;
  return ProxyEndpoint.loopback(
    port,
    username: auth.username,
    password: auth.password,
  );
});

/// Exception E-1, the external IP check — the data half.
///
/// Its own `CommyHttpClient`, aimed at the loopback inbound the config
/// builder opens for exactly this purpose: on Android the app's own package
/// is excluded from the TUN, and a plain socket would report the user's real
/// address with a straight face. The port follows the setting, so the client
/// is rebuilt when that changes; cheaper than a check that quietly reports
/// the wrong side of the tunnel.
final ipCheckProbeProvider = Provider<IpCheckProbe>((ref) {
  final info = ref.watch(appInfoProvider);
  final client = CommyHttpClient(
    userAgent: CommyUserAgent.honest(info.version),
    tunnelProxy: ref.watch(ipCheckProxyProvider),
  );
  ref.onDispose(client.close);
  return HttpIpCheckProbe(client: client);
});

/// Asks the configured E-1 endpoint, or answers nothing when there is none.
final checkIpUseCaseProvider = Provider<CheckIpUseCase>((ref) {
  return CheckIpUseCase(
    probe: ref.watch(ipCheckProbeProvider),
    settings: ref.watch(settingsRepositoryProvider),
  );
});

/// Turns a stored node back into a shareable link.
final nodeLinkExporterProvider = Provider<NodeLinkExporter>(
  (ref) => NodeLinkExporter(),
);

/// Turns a node or a subscription into the text a QR code carries.
///
/// Built over the same exporter as the copy button, so a code and a copied
/// link can never describe the same server differently.
final qrPayloadProvider = Provider<QrPayload>(
  (ref) => QrPayload(exporter: ref.watch(nodeLinkExporterProvider)),
);
