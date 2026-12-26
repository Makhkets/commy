import 'package:commy_data/commy_data.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';

import '../support/fixtures.dart';
import '../support/test_stack.dart';

void main() {
  late TestStack stack;
  late DriftSubscriptionRepository repository;

  setUp(() {
    stack = TestStack.create();
    repository = stack.subscriptions;
  });
  tearDown(() async {
    await stack.dispose();
  });

  group('DriftSubscriptionRepository', () {
    test('concurrent menu and panel edits keep every change', () async {
      final card = Fixtures.subscription();
      await repository.upsert(card);
      // Deliberately use different repository instances over the same file.
      final results = await Future.wait([
        stack.subscriptions.updateExisting(
          card.id,
          (row) => row.copyWith(
            announcement: 'New quota',
            userInfo: const SubscriptionUserInfo(total: 100, download: 40),
          ),
        ),
        repository.updateExisting(card.id, (row) => row.copyWith(name: 'Work')),
        repository.updateExisting(
          card.id,
          (row) => row.copyWith(autoUpdate: false),
        ),
        for (var i = 0; i < 10; ++i)
          stack.subscriptions.updateExisting(
            card.id,
            (row) => row.copyWith(
              updateIntervalHours: row.updateIntervalHours! + 1,
            ),
          ),
      ]);
      expect(results.every((result) => result.isOk), isTrue);
      final stored = (await repository.findById(card.id)).valueOrNull!;
      expect(stored.name, 'Work');
      expect(stored.announcement, 'New quota');
      expect(stored.userInfo?.download, 40);
      expect(stored.updateIntervalHours, card.updateIntervalHours! + 10);
      expect(stored.autoUpdate, isFalse);
      expect(stored.url, card.url);
    });

    test('a stale edit never writes a different row or restores a deletion',
        () async {
      final card = Fixtures.subscription();
      await repository.upsert(card);
      final stale = await repository.updateExisting(card.id, (row) => null);
      expect(stale.isOk, isTrue);
      expect(stale.valueOrNull, isNull);
      final invalid = await repository.updateExisting(
        card.id,
        (row) => row.copyWith(id: 'another'),
      );
      expect(invalid.isErr, isTrue);
      expect((await repository.getAll()).valueOrNull, hasLength(1));
      await repository.deleteById(card.id);
      var called = false;
      final deleted = await repository.updateExisting(card.id, (row) {
        called = true;
        return row.copyWith(name: 'Stale');
      });
      expect(called, isFalse);
      expect(deleted.isOk, isTrue);
      expect(deleted.valueOrNull, isNull);
      expect((await repository.getAll()).valueOrNull, isEmpty);
    });

    test('menu edits avoid writing unchanged credentials and profile links',
        () async {
      final card = Fixtures.subscription().copyWith(
        profileWebPageUrl: Uri.parse('https://panel.example/private/profile'),
      );
      await repository.upsert(card);
      final readOnly = InMemorySecureStore(
        initial: stack.store.snapshot,
        failOnWrite: true,
      );
      final cards = DriftSubscriptionRepository(
        database: stack.database,
        secrets: SecretVault(store: readOnly),
      );
      final saved = await cards.updateExisting(
        card.id,
        (row) => row.copyWith(name: 'Work', isCollapsed: true),
      );
      expect(saved.isOk, isTrue);
      expect(saved.valueOrNull?.url, card.url);
      expect(saved.valueOrNull?.profileWebPageUrl, card.profileWebPageUrl);
      expect(saved.valueOrNull?.isCollapsed, isTrue);
      final rejected = await cards.updateExisting(
        card.id,
        (row) => row.copyWith(
          name: 'Stale',
          url: Uri.parse('https://new.example/private'),
        ),
      );
      expect(rejected.failureOrNull, isA<StorageFailure>());
      expect(readOnly.snapshot, stack.store.snapshot);
      final stored = (await repository.findById(card.id)).valueOrNull!;
      expect(stored.name, 'Work');
      expect(stored.url, card.url);
    });

    test('a saved subscription comes back with its URL', () async {
      final subscription = Fixtures.subscription();
      await repository.upsert(subscription);

      final loaded = (await repository.findById(subscription.id)).valueOrNull!;

      expect(loaded.url, equals(Fixtures.subscriptionUrl));
      expect(loaded.name, equals('Example panel'));
      expect(loaded.autoUpdate, isTrue);
      expect(loaded.updateIntervalHours, equals(12));
      expect(loaded.userInfo?.total, equals(107374182400));
      expect(loaded.userInfo?.expire, equals(DateTime.utc(2027)));
    });

    test('the URL lives in the keystore, not in the row', () async {
      final subscription = Fixtures.subscription();
      await repository.upsert(subscription);

      final key = SecretKeys.subscriptionUrl(subscription.id);

      expect(
        stack.store.snapshot[key],
        equals(Fixtures.subscriptionUrl.toString()),
      );
      expect(
        (await stack.dumpAllValues()).join('\n'),
        isNot(contains(Fixtures.subscriptionUrl.path)),
      );
    });

    test('the profile page lives in the keystore too: panels put the token in',
        () async {
      // Marzban sends `profile-web-page-url` as the address the subscription
      // was fetched from, token and all.
      final subscription = Fixtures.subscription().copyWith(
        profileWebPageUrl: Fixtures.subscriptionUrl,
      );
      await repository.upsert(subscription);

      expect(
        stack.store.snapshot[SecretKeys.subscriptionPage(subscription.id)],
        Fixtures.subscriptionUrl.toString(),
      );
      expect(
        (await stack.dumpAllValues()).join('\n'),
        isNot(contains(Fixtures.subscriptionUrl.path)),
      );
      final loaded = (await repository.findById(subscription.id)).valueOrNull!;
      expect(loaded.profileWebPageUrl, Fixtures.subscriptionUrl);
      final listed = await repository.watchAll().first;
      expect(listed.single.profileWebPageUrl, Fixtures.subscriptionUrl);
    });

    test('a page an earlier build wrote into the row is moved out of it',
        () async {
      await repository.upsert(Fixtures.subscription());
      // What an older build left: the page in its column.
      await (stack.database.update(stack.database.subscriptionRows)
            ..where((table) => table.id.equals('sub-1')))
          .write(
        SubscriptionRowsCompanion(
          profileWebPageUrl:
              Value<String?>(Fixtures.subscriptionUrl.toString()),
        ),
      );

      final loaded = await stack.subscriptions.watchAll().first;

      expect(loaded.single.profileWebPageUrl, Fixtures.subscriptionUrl);
      expect(
        stack.store.snapshot[SecretKeys.subscriptionPage('sub-1')],
        Fixtures.subscriptionUrl.toString(),
      );
      expect(
        (await stack.dumpAllValues()).join('\n'),
        isNot(contains(Fixtures.subscriptionUrl.path)),
      );
    });

    test('a page the panel stopped sending is removed, as is a deleted one',
        () async {
      final subscription = Fixtures.subscription().copyWith(
        profileWebPageUrl: Uri.parse('https://panel.example.net/u/abc'),
      );
      await repository.upsert(subscription);
      await repository.upsert(subscription.copyWith(profileWebPageUrl: null));

      expect(
        stack.store.snapshot.containsKey(SecretKeys.subscriptionPage('sub-1')),
        isFalse,
      );

      await repository.upsert(subscription);
      await repository.deleteById('sub-1');

      expect(
        stack.store.snapshot.keys.where((key) => key.contains('sub-1')),
        isEmpty,
      );
    });

    test('a lost secret degrades to the redacted URL, not to a crash',
        () async {
      final subscription = Fixtures.subscription();
      await repository.upsert(subscription);
      await stack.store.delete(SecretKeys.subscriptionUrl(subscription.id));

      final loaded = (await repository.findById(subscription.id)).valueOrNull!;

      expect(loaded.name, equals('Example panel'));
      expect(loaded.url, equals(Redact.uriValue(Fixtures.subscriptionUrl)));
      expect(loaded.url.toString(), isNot(contains('9f8e7d6c')));
    });

    test(
        'a subscription read while the keystore was down cannot overwrite '
        'its own URL', () async {
      // The list is built from objects hydrated with the redacted URL when
      // the keystore's read fails. A rename from the card's menu writes such
      // an object back whole; that must not replace the real URL with the
      // placeholder, nor erase the page, which that same read never saw.
      final page = Uri.parse('https://panel.example.com/u/9f8e7d6c5b4a');
      await repository.upsert(
        Fixtures.subscription().copyWith(profileWebPageUrl: page),
      );
      final seenWhileDown = Fixtures.subscription().copyWith(
        url: Redact.uriValue(Fixtures.subscriptionUrl),
        profileWebPageUrl: null,
      );
      expect(SubscriptionIdentity.isUnknown(seenWhileDown.url), isTrue);

      final result =
          await repository.upsert(seenWhileDown.copyWith(name: 'Work'));

      final loaded = (await repository.findById('sub-1')).valueOrNull!;
      expect(result.isOk, isTrue);
      expect(loaded.name, 'Work');
      expect(loaded.url, Fixtures.subscriptionUrl);
      expect(loaded.profileWebPageUrl, page);
    });

    test('watchAll emits in display order', () async {
      await repository.upsert(Fixtures.subscription(id: 'b', sortIndex: 1));
      await repository.upsert(Fixtures.subscription());
      await repository.upsert(Fixtures.subscription(id: 'a'));

      final emitted = await repository.watchAll().first;
      final ids = emitted.map((item) => item.id).toList();

      expect(ids.first, isNot(equals('b')));
      expect(ids.last, equals('b'));
    });

    test('setCollapsed folds the group', () async {
      final subscription = Fixtures.subscription();
      await repository.upsert(subscription);
      await repository.setCollapsed(id: subscription.id, isCollapsed: true);

      final loaded = (await repository.findById(subscription.id)).valueOrNull!;

      expect(loaded.isCollapsed, isTrue);
    });

    test('reorder rewrites the display order', () async {
      await repository.upsert(Fixtures.subscription(id: 'first'));
      await repository.upsert(Fixtures.subscription(id: 'second'));
      await repository.reorder(<String>['second', 'first']);

      final all = (await repository.getAll()).valueOrNull!;

      expect(all.first.id, equals('second'));
    });

    test('deleting removes the row, the URL and the node credentials',
        () async {
      final subscription = Fixtures.subscription();
      await repository.upsert(subscription);
      await stack.nodes.upsertAll(<ProxyNode>[
        Fixtures.vlessNode(subscriptionId: subscription.id),
      ]);

      await repository.deleteById(subscription.id);

      expect((await repository.getAll()).valueOrNull, isEmpty);
      expect((await stack.nodes.getAll()).valueOrNull, isEmpty);
      expect(
        stack.store.snapshot.keys.where(
          (key) => key.startsWith(SecretKeys.prefix),
        ),
        isEmpty,
      );
    });

    test('a keystore that refuses to write fails the save', () async {
      final broken = TestStack.create(
        store: InMemorySecureStore(failOnWrite: true),
      );
      addTearDown(broken.dispose);

      final result = await broken.subscriptions.upsert(Fixtures.subscription());

      expect(result.isErr, isTrue);
      expect((await broken.subscriptions.getAll()).valueOrNull, isEmpty);
    });
  });
}
