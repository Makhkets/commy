import 'package:commy/src/state/backup_controller.dart';
import 'package:commy/src/state/library_providers.dart';
import 'package:commy/src/state/tunnel_controller.dart';
import 'package:commy_core/commy_core.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/commy_test_app.dart';

/// What a restore does around the use case: take the tunnel down first, and
/// read the selection again afterwards. Neither shows in the use case tests.
void main() {
  const oldServer = ProxyNode(
    id: 'old-server',
    name: 'Old',
    protocol: Protocol.trojan,
    host: 'old.example.com',
    port: 443,
    params: <String, Object?>{'password': 'old-secret'},
  );
  const newServer = ProxyNode(
    id: 'new-server',
    name: 'New',
    protocol: Protocol.trojan,
    host: 'new.example.com',
    port: 443,
    params: <String, Object?>{'password': 'new-secret'},
  );
  final snapshot = BackupSnapshot(
    createdAt: DateTime.utc(2026, 9, 29),
    appVersion: 'test',
    platform: 'android',
    nodes: const <ProxyNode>[newServer],
    selectedNodeId: newServer.id,
  );

  CommyTestHarness? harness;
  ProviderContainer? container;

  Future<(CommyTestHarness, ProviderContainer)> start({
    TunnelStatus? status,
    FakeCoreClient? core,
  }) async {
    final host = CommyTestHarness(
      nodes: const <ProxyNode>[oldServer],
      customCore: core,
    );
    await host.settingsRepository.writeSelectedNodeId(oldServer.id);
    final scope = ProviderContainer(overrides: host.overrides(status: status))
      ..listen(coreStatusProvider, (_, __) {})
      ..listen(selectedNodeIdProvider, (_, __) {});
    await scope.read(coreStatusProvider.future);
    await scope.read(selectedNodeIdProvider.future);
    harness = host;
    container = scope;
    return (host, scope);
  }

  tearDown(() async {
    container?.dispose();
    await harness?.dispose();
    container = null;
    harness = null;
  });

  test('a running tunnel is taken down before anything is replaced', () async {
    final (host, scope) = await start();
    await scope.read(tunnelControllerProvider.notifier).connect();
    await host.core.status.firstWhere((s) => s is TunnelConnected);
    expect(scope.read(tunnelControllerProvider).lastConfig, isNotNull);

    final result =
        await scope.read(backupControllerProvider.notifier).restore(snapshot);

    expect(result.isOk, isTrue);
    expect(host.core.stopCalls, 1);
    expect(host.core.currentStatus, isA<TunnelIdle>());
    expect(scope.read(tunnelControllerProvider).lastConfig, isNull);
    expect(host.nodeRepository.nodes, const <ProxyNode>[newServer]);
  });

  test('a refused stop leaves the current library and selection alone',
      () async {
    final (host, scope) = await start();
    await scope.read(tunnelControllerProvider.notifier).connect();
    await host.core.status.firstWhere((s) => s is TunnelConnected);
    host.core.failOn(FakeCoreStep.stop, const HelperUnavailableFailure());

    final backup = scope.read(backupControllerProvider.notifier);
    final result = await backup.restore(snapshot);

    expect(
      result.failureOrNull,
      const BackupFailure(BackupProblem.tunnelActive),
    );
    expect(host.core.isRunning, isTrue);
    expect(scope.read(backupControllerProvider), isFalse);
    expect(host.nodeRepository.nodes, const <ProxyNode>[oldServer]);
    expect(host.settingsRepository.selectedNodeId, oldServer.id);
    expect(scope.read(selectedNodeIdProvider).value, oldServer.id);
    expect(scope.read(tunnelControllerProvider).lastConfig, isNotNull);
    host.core.clearFailures();
    expect((await backup.restore(snapshot)).isOk, isTrue);
    expect(host.nodeRepository.nodes, const <ProxyNode>[newServer]);
  });

  test('a system shortcut cannot start the old tunnel during replacement',
      () async {
    final (host, scope) = await start(
      core: FakeCoreClient(
        startDelay: Duration.zero,
        stopDelay: const Duration(milliseconds: 150),
      ),
    );
    final tunnel = scope.read(tunnelControllerProvider.notifier);
    await tunnel.connect();
    await host.core.status.firstWhere((s) => s is TunnelConnected);
    final stopping = host.core.status.firstWhere((s) => s is TunnelStopping);
    final restoring =
        scope.read(backupControllerProvider.notifier).restore(snapshot);
    await stopping;
    await pumpEventQueue();
    expect(host.nodeRepository.nodes, const <ProxyNode>[oldServer]);
    await tunnel.connect();
    expect(host.core.startCalls, 1);
    expect((await restoring).isOk, isTrue);
    expect(host.core.currentStatus, isA<TunnelIdle>());
    expect(host.nodeRepository.nodes, const <ProxyNode>[newServer]);
    expect(await scope.read(selectedNodeIdProvider.future), newServer.id);
    await tunnel.connect();
    expect(host.core.startCalls, 2);
    expect(host.core.lastConfig!.encode(), contains(newServer.host));
  });

  test('a stop without an idle event cannot authorize replacement', () async {
    final (_, scope) = await start(status: const TunnelStatus.stopping());
    final tunnel = scope.read(tunnelControllerProvider.notifier);
    var replaced = false;
    final result = await tunnel.replaceWhileStopped(
      () async => replaced = true,
      timeout: const Duration(milliseconds: 20),
    );
    expect(result, isNull);
    expect(replaced, isFalse);
    expect(scope.read(selectedNodeIdProvider).value, oldServer.id);
  });

  test('a blocking interface is idle and stays in place', () async {
    final (host, scope) = await start(
      status: const TunnelStatus.idle(isBlocking: true),
    );
    final result =
        await scope.read(backupControllerProvider.notifier).restore(snapshot);
    expect(result.isOk, isTrue);
    expect(host.core.stopCalls, 0);
    expect(scope.read(coreStatusProvider).value!.isBlocking, isTrue);
  });

  test('an idle tunnel is left alone', () async {
    final (host, scope) = await start(status: const TunnelStatus.idle());

    await scope.read(backupControllerProvider.notifier).restore(snapshot);

    expect(host.core.stopCalls, 0);
  });

  test('the selection is read again: the screen shows the restored server',
      () async {
    final (_, scope) = await start(status: const TunnelStatus.idle());
    expect(scope.read(selectedNodeIdProvider).value, oldServer.id);

    await scope.read(backupControllerProvider.notifier).restore(snapshot);

    expect(await scope.read(selectedNodeIdProvider.future), newServer.id);
  });

  test('one flow at a time', () {
    final scope = ProviderContainer();
    addTearDown(scope.dispose);
    final controller = scope.read(backupControllerProvider.notifier);

    expect(controller.beginFlow(), isTrue);
    expect(controller.beginFlow(), isFalse);
    controller.endFlow();
    expect(controller.beginFlow(), isTrue);
  });

  test('the file name carries the day and nothing about the user', () {
    expect(
      BackupController.fileNameFor(DateTime(2026, 9, 5)),
      'commy-2026-09-05.commybackup',
    );
  });
}
