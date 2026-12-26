import 'package:commy_data/src/database/commy_database.dart';
import 'package:commy_data/src/mappers/subscription_mapper.dart';
import 'package:commy_data/src/secure/secret_vault.dart';
import 'package:commy_data/src/util/storage_guard.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:drift/drift.dart';

/// Subscriptions, with their URLs kept in the keystore.
///
/// `Subscription.url` is the single most valuable secret in the app: it holds
/// the access token, and whoever has it has every server the user owns. It
/// never becomes a column (rule R2). What the row keeps is the *redacted* form
/// — scheme, host, port — which is precisely what `Subscription.redacted()`
/// produces and what the UI shows anyway.
///
/// Deleting a subscription also deletes its nodes: the row cascade takes the
/// rows, and this repository takes their credentials, because the keystore has
/// no foreign keys.
class DriftSubscriptionRepository implements SubscriptionRepository {
  /// Creates the repository.
  DriftSubscriptionRepository({
    required CommyDatabase database,
    required SecretVault secrets,
  })  : _db = database,
        _secrets = secrets;

  final CommyDatabase _db;
  final SecretVault _secrets;

  @override
  Stream<List<Subscription>> watchAll() {
    return _ordered().watch().asyncMap(_hydrateAll);
  }

  @override
  Future<Result<List<Subscription>, CommyFailure>> getAll() {
    return StorageGuard.run(() async => _hydrateAll(await _ordered().get()));
  }

  @override
  Future<Result<Subscription?, CommyFailure>> findById(String id) =>
      StorageGuard.run(() async {
        await _legacyPagesMoved;
        return _find(id);
      });

  Future<Subscription?> _find(String id) async {
    final row = await (_db.select(_db.subscriptionRows)
          ..where((table) => table.id.equals(id)))
        .getSingleOrNull();
    if (row == null) return null;
    final secrets = (await _secrets.readAllSubscriptionSecrets()).valueOrNull;
    return SubscriptionMapper.toDomain(
      row,
      url: secrets?.urls[id],
      page: secrets?.pages[id],
    );
  }

  @override
  Future<Result<Subscription?, CommyFailure>> updateExisting(
    String id,
    Subscription? Function(Subscription current) change,
  ) {
    return StorageGuard.run(() async {
      // The one-time migration also uses the database. Start and finish it
      // before taking the write lock, even when two callers arrive together.
      await _legacyPagesMoved;
      return _db.transaction(() async {
        final current = await _find(id);
        if (current == null) return null;
        final next = change(current);
        if (next == null || next == current) return next;
        if (next.id != id) {
          throw StateError('A subscription edit cannot change its id');
        }
        await _write(next, previous: current);
        return next;
      });
    });
  }

  @override
  Future<Result<void, CommyFailure>> upsert(Subscription subscription) =>
      StorageGuard.runVoid(() => _db.transaction(() => _write(subscription)));

  Future<void> _write(
    Subscription subscription, {
    Subscription? previous,
  }) async {
    // A redacted placeholder comes from a missing or unreadable keystore.
    // Local edits can still succeed without ever replacing the real URL,
    // the profile page, or the legacy page awaiting migration.
    final known = !SubscriptionIdentity.isUnknown(subscription.url);
    final pageChanged = previous == null ||
        previous.profileWebPageUrl != subscription.profileWebPageUrl;
    if (known && subscription.url != previous?.url) {
      _rethrowFailure(
        await _secrets.writeSubscriptionUrl(
          subscription.id,
          subscription.url,
        ),
      );
    }
    if (known && pageChanged) {
      _rethrowFailure(
        await _secrets.writeSubscriptionPage(
          subscription.id,
          subscription.profileWebPageUrl,
        ),
      );
    }
    var row = SubscriptionMapper.toCompanion(subscription);
    if (!known || !pageChanged) {
      row = row.copyWith(profileWebPageUrl: const Value.absent());
    }
    if (previous == null) {
      await _db.into(_db.subscriptionRows).insertOnConflictUpdate(row);
    } else {
      await (_db.update(_db.subscriptionRows)
            ..where((table) => table.id.equals(subscription.id)))
          .write(row);
    }
  }

  @override
  Future<Result<void, CommyFailure>> deleteById(String id) {
    return StorageGuard.runVoid(
      () => _db.transaction(() async {
        final nodeIds = await _nodeIdsOf(id);
        _rethrowFailure(await _secrets.deleteNodeParamsAll(nodeIds));
        _rethrowFailure(await _secrets.deleteSubscriptionUrl(id));
        await (_db.delete(_db.subscriptionRows)
              ..where((table) => table.id.equals(id)))
            .go();
      }),
    );
  }

  @override
  Future<Result<void, CommyFailure>> setCollapsed({
    required String id,
    required bool isCollapsed,
  }) {
    return StorageGuard.runVoid(() async {
      await (_db.update(_db.subscriptionRows)
            ..where((table) => table.id.equals(id)))
          .write(
        SubscriptionRowsCompanion(isCollapsed: Value<bool>(isCollapsed)),
      );
    });
  }

  @override
  Future<Result<void, CommyFailure>> reorder(List<String> orderedIds) {
    return StorageGuard.runVoid(() async {
      await _db.batch((batch) {
        for (var index = 0; index < orderedIds.length; index++) {
          batch.update(
            _db.subscriptionRows,
            SubscriptionRowsCompanion(sortIndex: Value<int>(index)),
            where: (table) => table.id.equals(orderedIds[index]),
          );
        }
      });
    });
  }

  SimpleSelectStatement<$SubscriptionRowsTable, SubscriptionRow> _ordered() {
    return _db.select(_db.subscriptionRows)
      ..orderBy(<OrderClauseGenerator<$SubscriptionRowsTable>>[
        (table) => OrderingTerm(expression: table.sortIndex),
        (table) => OrderingTerm(expression: table.name),
      ]);
  }

  Future<List<Subscription>> _hydrateAll(List<SubscriptionRow> rows) async {
    if (rows.isEmpty) {
      return const <Subscription>[];
    }
    await _legacyPagesMoved;
    final secrets = (await _secrets.readAllSubscriptionSecrets()).valueOrNull;
    return rows
        .map(
          (row) => SubscriptionMapper.toDomain(
            row,
            url: secrets?.urls[row.id],
            page: secrets?.pages[row.id],
          ),
        )
        .toList();
  }

  /// Moves profile pages written by earlier builds out of the open database.
  ///
  /// They used to be a column, and on Marzban-family panels the page is the
  /// subscription URL itself — the token in plain SQLite (rule R2). Once per
  /// repository, before the first read; a row whose page could not be put in
  /// the keystore keeps it where it was, rather than losing it.
  late final Future<void> _legacyPagesMoved = _moveLegacyPages();

  Future<void> _moveLegacyPages() async {
    try {
      final rows = await (_db.select(_db.subscriptionRows)
            ..where((table) => table.profileWebPageUrl.isNotNull()))
          .get();
      for (final row in rows) {
        final page = Uri.tryParse(row.profileWebPageUrl ?? '');
        if (page != null &&
            (await _secrets.writeSubscriptionPage(row.id, page)).isErr) {
          continue;
        }
        await (_db.update(_db.subscriptionRows)
              ..where((table) => table.id.equals(row.id)))
            .write(
          const SubscriptionRowsCompanion(
            profileWebPageUrl: Value<String?>(null),
          ),
        );
      }
    } on Object {
      // Left for the next start. The column still answers in the meantime.
    }
  }

  Future<List<String>> _nodeIdsOf(String subscriptionId) async {
    final rows = await (_db.select(_db.nodeRows)
          ..where((table) => table.subscriptionId.equals(subscriptionId)))
        .get();
    return rows.map((row) => row.id).toList();
  }

  static void _rethrowFailure(Result<void, CommyFailure> result) {
    final failure = result.failureOrNull;
    if (failure == null) {
      return;
    }
    if (failure is StorageFailure) {
      // The cause is re-thrown as-is so the StorageGuard around this call
      // rebuilds an identical StorageFailure instead of a second-hand one.
      // It came from the platform channel and is not ours to reclassify.
      // ignore: only_throw_errors
      throw failure.cause;
    }
    throw StateError('secure storage failed: ${failure.code}');
  }
}
