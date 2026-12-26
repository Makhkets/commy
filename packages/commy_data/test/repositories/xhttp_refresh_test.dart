import 'dart:convert';

import 'package:commy_data/commy_data.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fixtures.dart';
import '../support/test_stack.dart';

const _owner = 'sub-1';
const _delay = Duration(milliseconds: 53);

ProxyNode _route(
  String name, {
  String? download,
  String? owner = _owner,
  bool legacy = false,
}) {
  final node = ProxyNode(
    id: 'temporary',
    name: name,
    protocol: Protocol.vless,
    host: 'cdn.example',
    port: 443,
    subscriptionId: owner,
    params: {
      'uuid': 'test-credential',
      'type': 'xhttp',
      'path': '/stream',
      'mode': 'packet-up',
      'security': 'tls',
      if (download != null)
        'extra': jsonEncode({
          'headers': {'X-Key': 'private-header'},
          'downloadSettings': {
            'address': download,
            'network': 'xhttp',
            'port': 443,
            'security': 'tls',
          },
        }),
    },
  );
  final identity = NodeIdentity.of(node);
  return node.copyWith(id: legacy ? identity.legacyId! : identity.id);
}

void main() {
  late TestStack stack;
  late DriftNodeRepository repository;
  setUp(() async {
    stack = TestStack.create();
    repository = stack.nodes;
    await stack.subscriptions.upsert(Fixtures.subscription());
  });
  tearDown(() => stack.dispose());

  const origin = 'down.example';
  final normal = _route('Normal');
  final split = _route('Split', download: origin);
  final another = _route('Other', download: 'second.example');
  final old = _route('Old', legacy: true, download: origin);

  Future<void> seed(ProxyNode node) async {
    expect((await repository.upsertAll([node])).isOk, isTrue);
    await repository.setFavorite(id: node.id, isFavorite: true);
    await repository.updateLatency(
      id: node.id,
      latency: _delay,
      checkedAt: DateTime.utc(2026, 12),
    );
  }

  test('the previous route retains the selection, bookmark and latency',
      () async {
    await seed(old);
    for (final order in [
      [normal, another, split],
      [split, normal, another],
      [another, split, normal],
    ]) {
      final result = await repository.replaceForSubscription(
        subscriptionId: _owner,
        nodes: order,
      );
      expect(result.isOk, isTrue);
      final all = (await repository.findBySubscription(_owner)).valueOrNull!;
      expect(all.map((n) => n.name), order.map((n) => n.name));
      expect(all.map((n) => n.id).toSet(), {normal.id, old.id, another.id});
      final selected = (await repository.findById(old.id)).valueOrNull!;
      expect(selected.name, split.name);
      expect(selected.params, split.params);
      expect(selected.latency, _delay);
      expect(all.where((n) => n.isFavorite).single.id, old.id);
      expect(all.where((n) => n.latency != null).single.id, old.id);
    }
    final rows = await stack.database.select(stack.database.nodeRows).get();
    for (final row in rows) {
      expect(row.publicParamsJson, isNot(contains('private-header')));
      expect(row.publicParamsJson, isNot(contains(origin)));
      expect(row.publicParamsJson, isNot(contains('test-credential')));
    }
  });

  test('a pasted route is updated in place without losing its sibling',
      () async {
    final existing = _route('Pasted', legacy: true, owner: null);
    final pasted = _route('Renamed', owner: null);
    final separate = _route('Separate', download: origin, owner: null);
    await seed(existing);
    for (final order in [
      [separate, pasted],
      [pasted, separate],
    ]) {
      expect((await repository.upsertAll(order)).isOk, isTrue);
      final all = (await repository.getAll()).valueOrNull!;
      expect(all.map((n) => n.id).toSet(), {existing.id, separate.id});
      final marked = all.singleWhere((n) => n.isFavorite);
      expect(marked.id, existing.id);
      expect(marked.name, pasted.name);
      expect(marked.params, pasted.params);
    }
  });

  test('an old subscription copy does not claim another owner’s row', () async {
    final manual = _route('Manual', owner: null, legacy: true);
    await seed(manual);
    expect((await repository.upsertAll([old])).isOk, isTrue);
    final owned = DriftNodeRepository.ownedId(old.id, _owner);
    await repository.setFavorite(id: owned, isFavorite: true);
    await repository.replaceForSubscription(
      subscriptionId: _owner,
      nodes: [normal, split],
    );
    final selected = (await repository.findById(owned)).valueOrNull!;
    expect(selected.isFavorite, isTrue);
    expect(selected.params, split.params);
    final untouched = (await repository.findById(manual.id)).valueOrNull!;
    expect(untouched.name, manual.name);
    expect(untouched.subscriptionId, isNull);
    expect(untouched.params, manual.params);
    expect((await repository.getAll()).valueOrNull, hasLength(3));
  });

  test('unreadable credentials leave the old row and vault untouched',
      () async {
    await seed(old);
    final blocked = InMemorySecureStore(
      initial: stack.store.snapshot,
      failOnRead: true,
    );
    final unavailable = DriftNodeRepository(
      database: stack.database,
      secrets: SecretVault(store: blocked),
    );
    final result = await unavailable.replaceForSubscription(
      subscriptionId: _owner,
      nodes: [normal, split],
    );
    expect(result.failureOrNull, isA<StorageFailure>());
    expect(blocked.snapshot, stack.store.snapshot);
    final all = (await repository.getAll()).valueOrNull!;
    expect(all.single.id, old.id);
    expect(all.single.name, old.name);
    expect(all.single.params, old.params);
    expect(all.single.isFavorite, isTrue);
  });
}
