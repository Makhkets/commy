import 'package:commy_data/src/database/commy_database.dart';
import 'package:commy_data/src/mappers/node_group_mapper.dart';
import 'package:commy_data/src/mappers/node_mapper.dart';
import 'package:commy_data/src/secure/secret_vault.dart';
import 'package:commy_data/src/util/share_latest.dart';
import 'package:commy_data/src/util/storage_guard.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:drift/drift.dart';

/// Nodes and manual groups, split across the database and the keystore.
///
/// Callers see whole `ProxyNode`s. Underneath, every write tears the credential
/// parameters out of `params` and sends them to `SecretVault`, and every read
/// puts them back (rule R2). Two ordering rules keep that split honest:
///
/// * on write, secrets go first — a row that exists without its credentials is
///   a node that silently cannot connect, while an orphaned keystore entry is
///   harmless and gets overwritten;
/// * on delete, secrets go first for the same reason in reverse: the row is the
///   index, and losing the index while keeping the secret leaks nothing but
///   leaves litter.
class DriftNodeRepository implements NodeRepository {
  /// Creates the repository.
  DriftNodeRepository({
    required CommyDatabase database,
    required SecretVault secrets,
  })  : _db = database,
        _secrets = secrets;

  final CommyDatabase _db;
  final SecretVault _secrets;

  /// The hydrated list, one keystore read per change however many watch it.
  ///
  /// The app watches it twice — the servers and the rows that are panel
  /// notices — and each watcher used to hydrate on its own.
  late final Stream<List<ProxyNode>> _all =
      shareLatest(() => _orderedNodes().watch().asyncMap(_hydrateAll));

  // ── Nodes ─────────────────────────────────────────────────────────────────

  @override
  Stream<List<ProxyNode>> watchAll() => _all;

  @override
  Future<Result<List<ProxyNode>, CommyFailure>> getAll() {
    return StorageGuard.run(() async {
      final rows = await _orderedNodes().get();
      return _hydrateAll(rows);
    });
  }

  @override
  Future<Result<ProxyNode?, CommyFailure>> findById(String id) {
    return StorageGuard.run(() async {
      final row = await (_db.select(_db.nodeRows)
            ..where((table) => table.id.equals(id)))
          .getSingleOrNull();
      if (row == null) {
        return null;
      }
      final secrets = await _secrets.readNodeParams(id);
      return NodeMapper.toDomain(
        row,
        secretParams: secrets.valueOrNull ?? const <String, Object?>{},
      );
    });
  }

  @override
  Future<Result<List<ProxyNode>, CommyFailure>> findBySubscription(
    String subscriptionId,
  ) {
    return StorageGuard.run(() async {
      final query = _db.select(_db.nodeRows)
        ..where((table) => table.subscriptionId.equals(subscriptionId))
        ..orderBy(<OrderClauseGenerator<$NodeRowsTable>>[
          (table) => OrderingTerm(expression: table.sortIndex),
        ]);
      return _hydrateAll(await query.get());
    });
  }

  /// Writes [nodes], each under its own owner.
  ///
  /// A node whose id another owner already holds — a server pasted by hand
  /// that a subscription lists too — is stored beside that row under an id
  /// of its own rather than taking the row over. See [ownedId].
  @override
  Future<Result<void, CommyFailure>> upsertAll(List<ProxyNode> nodes) {
    return StorageGuard.runVoid(() async {
      final legacyIds = _legacyIds(nodes);
      final rows = await _rowsById(<String>{
        for (final node in nodes) ...<String>[
          node.id,
          ownedId(node.id, node.subscriptionId),
          if (legacyIds[node.id] case final id?) ...[
            id,
            ownedId(id, node.subscriptionId),
          ],
        ],
      });
      final matched = await _matchLegacyRoutes(nodes, rows, legacyIds);
      final owned = <ProxyNode>[
        for (final node in matched) _underOwnId(node, rows),
      ];
      for (final node in owned) {
        await _writeSecrets(node);
      }
      await _db.batch((batch) {
        batch.insertAllOnConflictUpdate(
          _db.nodeRows,
          owned.map(_importRow),
        );
      });
    });
  }

  // Before routes were distinguished, the last XHTTP variant in a panel
  // owned the sole row for its socket. Only that route can reuse its local
  // id. Matching a default route first would move the selection and bookmark.
  static Map<String, String> _legacyIds(Iterable<ProxyNode> nodes) {
    final ids = <String, String>{};
    for (final node in nodes) {
      if (node.param('type') != 'xhttp') continue;
      final identity = NodeIdentity.of(node);
      if (identity.id == node.id && identity.legacyId != null) {
        ids[node.id] = identity.legacyId!;
      }
    }
    return ids;
  }

  /// Matches the previous release's ids before the regular owner and
  /// endpoint logic runs. No new column or copy of the private route.
  Future<List<ProxyNode>> _matchLegacyRoutes(
    List<ProxyNode> nodes,
    Map<String, NodeRow> rows,
    Map<String, String> legacyIds, {
    String? subscriptionId,
  }) async {
    if (legacyIds.isEmpty || rows.isEmpty) return nodes;
    final directIds = nodes.map((node) => node.id).toSet();
    final candidates = <String, NodeRow>{};
    for (final node in nodes) {
      final legacyId = legacyIds[node.id];
      if (legacyId == null) continue;
      final owner = subscriptionId ?? node.subscriptionId;
      NodeRow? owned(String id) {
        final row = rows[id];
        return row != null && row.subscriptionId == owner ? row : null;
      }

      if (owned(node.id) != null || owned(ownedId(node.id, owner)) != null) {
        continue;
      }
      final previous = owned(legacyId) ?? owned(ownedId(legacyId, owner));
      if (previous != null && !directIds.contains(previous.id)) {
        candidates[node.id] = previous;
      }
    }
    if (candidates.isEmpty) return nodes;

    // A read error must not turn a split route into an ordinary one. Resolve
    // all candidates before writing any secrets or changing the database.
    final secrets = await _secrets.readAllNodeParams();
    _rethrowFailure(secrets);
    final byId = secrets.valueOrNull!;
    final matches = <String, String>{};
    for (final row in candidates.values.toSet()) {
      final stored = NodeMapper.toDomain(
        row,
        secretParams: byId[row.id] ?? const <String, Object?>{},
      );
      final current = NodeIdentity.of(stored).id;
      if (candidates[current]?.id == row.id) matches[current] = row.id;
    }
    return [
      for (final node in nodes)
        if (matches[node.id] case final id?) node.copyWith(id: id) else node,
    ];
  }

  /// [node] under the id its owner stores it by.
  ///
  /// Its own id when that row is free or already this owner's; otherwise the
  /// [ownedId] — which is also where a copy stored beside another owner's
  /// row the last time is found again.
  ProxyNode _underOwnId(ProxyNode node, Map<String, NodeRow> rows) {
    final owner = node.subscriptionId;
    final plain = rows[node.id];
    if (plain == null && rows[ownedId(node.id, owner)] == null) {
      return node;
    }
    if (plain != null && plain.subscriptionId == owner) {
      return node;
    }
    return node.copyWith(id: ownedId(node.id, owner));
  }

  @override
  Future<Result<void, CommyFailure>> deleteById(String id) {
    return StorageGuard.runVoid(() async {
      // Secret first: aborting here leaves the node intact, which is a state
      // the user can retry from. The other order leaves a credential nobody
      // owns any more.
      await _deleteSecrets(<String>[id]);
      await (_db.delete(_db.nodeRows)..where((table) => table.id.equals(id)))
          .go();
    });
  }

  @override
  Future<Result<void, CommyFailure>> deleteBySubscription(
    String subscriptionId,
  ) {
    return StorageGuard.runVoid(() async {
      final ids = await _idsWhereSubscription(subscriptionId);
      await _deleteSecrets(ids);
      await (_db.delete(_db.nodeRows)
            ..where((table) => table.subscriptionId.equals(subscriptionId)))
          .go();
    });
  }

  @override
  Future<Result<void, CommyFailure>> replaceForSubscription({
    required String subscriptionId,
    required List<ProxyNode> nodes,
  }) {
    return StorageGuard.runVoid(() async {
      final existing = await (_db.select(_db.nodeRows)
            ..where((table) => table.subscriptionId.equals(subscriptionId)))
          .get();

      // A panel renames and reorders nodes freely, and ids made before they
      // were derived from the server's identity (or by hand) do not match
      // what the parser makes now. So a node keeps its own row first, and
      // failing that takes over a row on the same protocol + host + port —
      // which keeps the local id, and with it the measured latency and the
      // user's current selection.
      final rowById = <String, NodeRow>{
        for (final row in existing) row.id: row,
      };
      final byEndpoint = <String, List<NodeRow>>{};
      for (final row in existing) {
        (byEndpoint[NodeMapper.endpointKeyOfRow(row)] ??= <NodeRow>[]).add(row);
      }

      // Folded before anything is written: two companions sharing a primary
      // key fail the insert, and the user is told their subscription did not
      // update when nothing was wrong with it. Only survivors reach
      // `_writeSecrets`, so the keystore holds the credentials of the row that
      // was actually stored (R2).
      final folded = NodeDuplicates.folded(nodes);
      final unique = await _matchLegacyRoutes(
        folded,
        rowById,
        _legacyIds(folded),
        subscriptionId: subscriptionId,
      );

      // The ids other owners hold. A node's id is its server and nothing
      // else, so the server a user pasted by hand, or one a second
      // subscription of the same account lists too, arrives here under an id
      // that is already a row — and the insert below used to take that row
      // over: the hand-pasted server became this subscription's, went when
      // the subscription was deleted, and two subscriptions sharing servers
      // emptied each other on every refresh. Such a node is stored beside
      // the other row under [ownedId] instead.
      final heldElsewhere = <String>{
        for (final row in (await _rowsById(unique.map((n) => n.id))).values)
          if (row.subscriptionId != subscriptionId) row.id,
      };

      // One endpoint can carry several servers — host:443 with a WebSocket
      // path each is an ordinary panel layout. Matching on the endpoint alone
      // handed one of them another's id whenever the panel reordered them or
      // put a new one in front; two rows with one key collapsed into one, and
      // the other server's credentials were deleted. A row whose id an
      // incoming node still owns — plain, or as this subscription's own
      // copy — is that node's, and nobody else's.
      final incomingIds = <String>{
        for (final node in unique) ...<String>[
          node.id,
          ownedId(node.id, subscriptionId),
        ],
      };
      final reusedIds = <String>{};
      final incoming = <ProxyNode>[];
      for (var index = 0; index < unique.length; index++) {
        final node = unique[index];
        final own = <NodeRow?>[
          rowById[node.id],
          rowById[ownedId(node.id, subscriptionId)],
        ]
            .where((row) => row != null && !reusedIds.contains(row.id))
            .firstOrNull;
        final previous = own ??
            (byEndpoint[NodeMapper.endpointKeyOf(node)] ?? const <NodeRow>[])
                .where(
                  (row) =>
                      !reusedIds.contains(row.id) &&
                      !incomingIds.contains(row.id),
                )
                .firstOrNull;
        final carried = previous == null
            ? (heldElsewhere.contains(node.id)
                ? node.copyWith(id: ownedId(node.id, subscriptionId))
                : node)
            : node.copyWith(id: previous.id);
        if (previous != null) {
          reusedIds.add(previous.id);
        }
        // Positions are handed out after the fold, so a repeat leaves no gap
        // in the order the user scrolls through.
        incoming.add(
          carried.copyWith(subscriptionId: subscriptionId, sortIndex: index),
        );
      }

      final writtenIds = incoming.map((node) => node.id).toSet();
      final droppedIds = existing
          .map((row) => row.id)
          // `writtenIds` on top of `reusedIds`: the keystore is cleaned after
          // the commit, so an id that is about to be stored must never be on
          // that list, whatever the endpoint match concluded (R2).
          .where((id) => !reusedIds.contains(id) && !writtenIds.contains(id))
          .toList();

      // Secure storage is not transactional, so it is updated around the
      // transaction rather than inside it: new credentials first, obsolete
      // ones after the rows they belonged to are gone.
      for (final node in incoming) {
        await _writeSecrets(node);
      }
      // Keep surviving rows in place. A bookmark or a measurement can
      // change while the keystore writes above are in flight. Updating only
      // panel-owned fields leaves that newer local state intact. Drift runs
      // the entire batch in one transaction, including all removals.
      await _db.batch((batch) {
        for (final id in droppedIds) {
          batch.deleteWhere<$NodeRowsTable, NodeRow>(
            _db.nodeRows,
            (table) =>
                table.subscriptionId.equals(subscriptionId) &
                table.id.equals(id),
          );
        }
        batch.insertAllOnConflictUpdate(
          _db.nodeRows,
          incoming.map(
            (node) => _importRow(
              node,
              keepMeasurement: reusedIds.contains(node.id),
            ),
          ),
        );
      });
      // Deliberately not fatal. The refresh has already committed; failing it
      // now would tell the user their subscription did not update when it did.
      // What is left behind is an unreachable blob in the keystore, which is
      // litter rather than a leak, and it is overwritten if the node returns.
      await _secrets.deleteNodeParamsAll(droppedIds);
    });
  }

  /// A repeated paste and a panel refresh have no say over a bookmark.
  /// Only a complete library restore writes every column from the backup.
  static NodeRowsCompanion _importRow(
    ProxyNode node, {
    bool keepMeasurement = false,
  }) =>
      NodeMapper.toCompanion(node).copyWith(
        isFavorite: const Value.absent(),
        latencyMicros: keepMeasurement ||
                (node.lastCheckedAt == null && node.latency == null)
            ? const Value.absent()
            : Value(node.latency?.inMicroseconds),
        lastCheckedAt: keepMeasurement || node.lastCheckedAt == null
            ? const Value.absent()
            : Value(node.lastCheckedAt),
      );

  @override
  Future<Result<void, CommyFailure>> setFavorite({
    required String id,
    required bool isFavorite,
  }) {
    return StorageGuard.runVoid(() async {
      final updated = await (_db.update(_db.nodeRows)
            ..where((table) => table.id.equals(id)))
          .write(NodeRowsCompanion(isFavorite: Value(isFavorite)));
      if (updated == 0) {
        throw StateError('The server no longer exists');
      }
    });
  }

  @override
  Future<Result<void, CommyFailure>> updateLatency({
    required String id,
    required Duration? latency,
    required DateTime checkedAt,
  }) {
    return StorageGuard.runVoid(() async {
      await (_db.update(_db.nodeRows)..where((table) => table.id.equals(id)))
          .write(
        NodeRowsCompanion(
          latencyMicros: Value<int?>(latency?.inMicroseconds),
          lastCheckedAt: Value<DateTime?>(checkedAt),
        ),
      );
    });
  }

  @override
  Future<Result<void, CommyFailure>> reorder(List<String> orderedIds) {
    return StorageGuard.runVoid(() async {
      await _db.batch((batch) {
        for (var index = 0; index < orderedIds.length; index++) {
          batch.update(
            _db.nodeRows,
            NodeRowsCompanion(sortIndex: Value<int>(index)),
            where: (table) => table.id.equals(orderedIds[index]),
          );
        }
      });
    });
  }

  // ── Manual groups ─────────────────────────────────────────────────────────

  @override
  Stream<List<NodeGroup>> watchGroups() {
    final query = _db.select(_db.nodeGroupRows)
      ..orderBy(<OrderClauseGenerator<$NodeGroupRowsTable>>[
        (table) => OrderingTerm(expression: table.sortIndex),
        (table) => OrderingTerm(expression: table.name),
      ]);
    return query.watch().map(
          (rows) => rows.map(NodeGroupMapper.toDomain).toList(),
        );
  }

  @override
  Future<Result<void, CommyFailure>> upsertGroup(NodeGroup group) {
    return StorageGuard.runVoid(() async {
      await _db
          .into(_db.nodeGroupRows)
          .insertOnConflictUpdate(NodeGroupMapper.toCompanion(group));
    });
  }

  @override
  Future<Result<void, CommyFailure>> deleteGroup(String id) {
    return StorageGuard.runVoid(() async {
      // The row cascade takes the nodes; the keystore has no cascade, so their
      // credentials are removed by hand first.
      final ids = await _idsWhereGroup(id);
      await _deleteSecrets(ids);
      await (_db.delete(_db.nodeGroupRows)
            ..where((table) => table.id.equals(id)))
          .go();
    });
  }

  // ── Internals ─────────────────────────────────────────────────────────────

  /// The id [owner]'s copy of server [id] is stored under when another owner
  /// already holds [id]; `null` is the hand-made list.
  ///
  /// Derived, not random, so the next refresh or the next paste finds the
  /// same row again by id — and with it the measured latency and the user's
  /// selection. A row keeps the id it was given, so a copy that once had to
  /// step aside keeps its own id after the other one is gone.
  static String ownedId(String id, String? owner) =>
      '$id@${owner ?? manualOwner}';

  /// What [ownedId] calls the hand-made list, which has no subscription id.
  static const String manualOwner = 'manual';

  /// The stored rows among [ids], by id.
  Future<Map<String, NodeRow>> _rowsById(Iterable<String> ids) async {
    final wanted = ids.toSet();
    if (wanted.isEmpty) {
      return const <String, NodeRow>{};
    }
    final rows = await (_db.select(_db.nodeRows)
          ..where((table) => table.id.isIn(wanted)))
        .get();
    return <String, NodeRow>{for (final row in rows) row.id: row};
  }

  SimpleSelectStatement<$NodeRowsTable, NodeRow> _orderedNodes() {
    return _db.select(_db.nodeRows)
      ..orderBy(<OrderClauseGenerator<$NodeRowsTable>>[
        (table) => OrderingTerm(expression: table.sortIndex),
        (table) => OrderingTerm(expression: table.name),
      ]);
  }

  Future<List<ProxyNode>> _hydrateAll(List<NodeRow> rows) async {
    if (rows.isEmpty) {
      return const <ProxyNode>[];
    }
    // One keystore round trip for the whole list rather than one per node: on
    // Android every read crosses a platform channel and hits the Keystore.
    const noSecrets = <String, Map<String, Object?>>{};
    final secrets = await _secrets.readAllNodeParams();
    final byNodeId = secrets.valueOrNull ?? noSecrets;
    return rows
        .map(
          (row) => NodeMapper.toDomain(
            row,
            secretParams: byNodeId[row.id] ?? const <String, Object?>{},
          ),
        )
        .toList();
  }

  Future<void> _writeSecrets(ProxyNode node) async {
    _rethrowFailure(
      await _secrets.writeNodeParams(node.id, NodeMapper.secretsOf(node)),
    );
  }

  Future<void> _deleteSecrets(Iterable<String> nodeIds) async {
    _rethrowFailure(await _secrets.deleteNodeParamsAll(nodeIds));
  }

  /// Re-throws a keystore failure so the surrounding guard reports it.
  ///
  /// A node whose credentials did not make it into the keystore has not been
  /// saved, whatever the database says. Reporting success there would leave the
  /// user with a server entry that fails to connect for no visible reason —
  /// exactly the silent degradation docs/09-security-privacy.md forbids.
  static void _rethrowFailure(Result<void, CommyFailure> result) {
    final failure = result.failureOrNull;
    if (failure == null) {
      return;
    }
    if (failure is StorageFailure) {
      // Re-thrown as-is so the StorageGuard around the call rebuilds an
      // identical StorageFailure rather than a second-hand one. The cause came
      // from a platform channel and is not ours to reclassify.
      // ignore: only_throw_errors
      throw failure.cause;
    }
    throw StateError('secure storage failed: ${failure.code}');
  }

  Future<List<String>> _idsWhereSubscription(String subscriptionId) async {
    final rows = await (_db.select(_db.nodeRows)
          ..where((table) => table.subscriptionId.equals(subscriptionId)))
        .get();
    return rows.map((row) => row.id).toList();
  }

  Future<List<String>> _idsWhereGroup(String groupId) async {
    final rows = await (_db.select(_db.nodeRows)
          ..where((table) => table.groupId.equals(groupId)))
        .get();
    return rows.map((row) => row.id).toList();
  }
}
