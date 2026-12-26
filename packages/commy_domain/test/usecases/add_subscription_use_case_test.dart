import 'package:commy_domain/commy_domain.dart';
import 'package:test/test.dart';

import '../support/subscription_fakes.dart';

/// A panel routinely lists one server in several of its groups — "Streaming",
/// "Games", "All" — and every entry is the same endpoint under a different
/// name. A node's identity leaves the display name out on purpose, so those
/// entries arrive under one id and the store holds one row for them.
///
/// That collapse is correct. What is not is telling the user the subscription
/// brought in two servers: the import panel is shown once and there is no
/// history to correct the number afterwards.
void main() {
  group('AddSubscriptionUseCase', () {
    test('reports the servers the store gained, not the entries listed',
        () async {
      final nodes = RecordingNodeRepository();
      final useCase = _useCase(
        parser: StubLinkParser(
          ParseOutcome(
            nodes: <ProxyNode>[
              buildNode(id: 'same', name: 'Frankfurt 07'),
              buildNode(id: 'same', name: 'Games · Frankfurt 07', sortIndex: 1),
            ],
          ),
        ),
        nodes: nodes,
      );

      final result = await useCase(url: _url);

      expect(result.valueOrNull?.importedCount, 1);
      expect(nodes.stored, hasLength(1));
      // The store is handed one row too: the second would only overwrite the
      // row the first one made.
      expect(nodes.replaceCalls.single, hasLength(1));
    });

    test('the entry that survives is the one a write would have left',
        () async {
      final nodes = RecordingNodeRepository();
      final useCase = _useCase(
        parser: StubLinkParser(
          ParseOutcome(
            nodes: <ProxyNode>[
              buildNode(id: 'same', name: 'Frankfurt 07'),
              buildNode(id: 'same', name: 'Games · Frankfurt 07', sortIndex: 1),
            ],
          ),
        ),
        nodes: nodes,
      );

      await useCase(url: _url);

      expect(nodes.stored.single.name, 'Games · Frankfurt 07');
    });

    test('a panel with no repeats reports every server it listed', () async {
      final nodes = RecordingNodeRepository();
      final useCase = _useCase(
        parser: StubLinkParser(
          ParseOutcome(
            nodes: <ProxyNode>[
              buildNode(id: 'de', name: 'Frankfurt 07'),
              buildNode(id: 'nl', name: 'Amsterdam 03', sortIndex: 1),
              buildNode(id: 'pl', name: 'Warsaw 10', sortIndex: 2),
            ],
          ),
        ),
        nodes: nodes,
      );

      final result = await useCase(url: _url);

      expect(result.valueOrNull?.importedCount, 3);
      expect(
        result.valueOrNull?.outcome.nodes.map((node) => node.name),
        <String>['Frankfurt 07', 'Amsterdam 03', 'Warsaw 10'],
      );
    });

    test('every stored node belongs to the new subscription', () async {
      final nodes = RecordingNodeRepository();
      final useCase = _useCase(
        parser: StubLinkParser(
          ParseOutcome(
            nodes: <ProxyNode>[
              buildNode(id: 'same', name: 'Frankfurt 07'),
              buildNode(id: 'same', name: 'Games · Frankfurt 07', sortIndex: 1),
            ],
          ),
        ),
        nodes: nodes,
      );

      final result = await useCase(url: _url);

      expect(nodes.stored.single.subscriptionId, 'sub-new');
      expect(
        result.valueOrNull?.outcome.nodes.single.subscriptionId,
        'sub-new',
      );
    });

    test('collapsing repeats leaves the skipped entries alone', () async {
      const skipped = ImportFailure(
        rawLine: 'ss://truncated-line',
        reason: 'not a link',
      );
      final nodes = RecordingNodeRepository();
      final useCase = _useCase(
        parser: StubLinkParser(
          ParseOutcome(
            nodes: <ProxyNode>[
              buildNode(id: 'same', name: 'Frankfurt 07'),
              buildNode(id: 'same', name: 'Games · Frankfurt 07', sortIndex: 1),
            ],
            failures: const <ImportFailure>[skipped],
          ),
        ),
        nodes: nodes,
      );

      final result = await useCase(url: _url);

      expect(result.valueOrNull?.skippedCount, 1);
      expect(result.valueOrNull?.outcome.failures, <ImportFailure>[skipped]);
    });

    group('a URL the user already has', () {
      test('updates the card they have instead of making a second one',
          () async {
        // Node ids come from the server, so the same server under a new
        // subscription id takes its row with it: a second card would fill up
        // and the first would quietly empty.
        final subscriptions = FakeSubscriptionRepository()
          ..seed(
            Subscription(
              id: 'sub-old',
              name: 'My panel',
              url: Uri.parse('https://panel.example.com/sub/token?f=v2ray'),
              lastUpdatedAt: DateTime.utc(2026, 8),
            ),
          );
        final nodes = RecordingNodeRepository();
        final useCase = _useCase(
          parser: StubLinkParser(
            ParseOutcome(
              nodes: <ProxyNode>[buildNode(id: 'de', name: 'Frankfurt 07')],
            ),
          ),
          nodes: nodes,
          subscriptions: subscriptions,
        );

        // The same account, written the way a share sheet would: a trailing
        // slash, the parameters swapped, a fragment left on the end.
        final result = await useCase(
          url: Uri.parse('https://panel.example.com/sub/token/?f=v2ray#main'),
        );

        expect(result.valueOrNull?.updatedExisting, isTrue);
        expect(subscriptions.stored, hasLength(1));
        expect(subscriptions.stored.single.id, 'sub-old');
        expect(nodes.stored.single.subscriptionId, 'sub-old');
      });

      test('keeps the name the user gave that card', () async {
        final subscriptions = FakeSubscriptionRepository()
          ..seed(
            Subscription(
              id: 'sub-old',
              name: 'Work',
              url: _url,
              lastUpdatedAt: DateTime.utc(2026, 8),
            ),
          );
        final useCase = _useCase(
          parser: StubLinkParser(
            ParseOutcome(
              nodes: <ProxyNode>[buildNode(id: 'de', name: 'Frankfurt 07')],
            ),
          ),
          nodes: RecordingNodeRepository(),
          subscriptions: subscriptions,
        );

        await useCase(url: _url);

        expect(subscriptions.stored.single.name, 'Work');
      });

      test('is fetched with the User-Agent that card was given', () async {
        // Its refresh sends the override; the add sent the default, and a
        // panel that answers by client replaced the servers with the answer
        // meant for another one.
        final subscriptions = FakeSubscriptionRepository()
          ..seed(
            Subscription(
              id: 'sub-old',
              name: 'Work',
              url: _url,
              lastUpdatedAt: DateTime.utc(2026, 8),
              userAgentOverride: 'Happ/3.9.0',
            ),
          );
        final fetcher = StubSubscriptionFetcher();
        final useCase = _useCase(
          parser: StubLinkParser(
            ParseOutcome(
              nodes: <ProxyNode>[buildNode(id: 'de', name: 'Frankfurt 07')],
            ),
          ),
          nodes: RecordingNodeRepository(),
          subscriptions: subscriptions,
          fetcher: fetcher,
        );

        await useCase(url: _url);

        expect(fetcher.userAgents, <String?>['Happ/3.9.0']);
        expect(subscriptions.stored.single.userAgentOverride, 'Happ/3.9.0');
      });

      test('a new card is fetched with the default one', () async {
        final fetcher = StubSubscriptionFetcher();
        final useCase = _useCase(
          parser: StubLinkParser(
            ParseOutcome(
              nodes: <ProxyNode>[buildNode(id: 'de', name: 'Frankfurt 07')],
            ),
          ),
          nodes: RecordingNodeRepository(),
          fetcher: fetcher,
        );

        await useCase(url: _url);

        expect(fetcher.userAgents, <String?>[null]);
      });

      test('a second account on the same panel is still its own card',
          () async {
        final subscriptions = FakeSubscriptionRepository()
          ..seed(
            Subscription(
              id: 'sub-old',
              name: 'Alice',
              url: Uri.parse('https://alice@panel.example.com/sub/t'),
              lastUpdatedAt: DateTime.utc(2026, 8),
            ),
          );
        final useCase = _useCase(
          parser: StubLinkParser(
            ParseOutcome(
              nodes: <ProxyNode>[buildNode(id: 'de', name: 'Frankfurt 07')],
            ),
          ),
          nodes: RecordingNodeRepository(),
          subscriptions: subscriptions,
        );

        final result = await useCase(
          url: Uri.parse('https://bob@panel.example.com/sub/t'),
        );

        expect(result.valueOrNull?.updatedExisting, isFalse);
        expect(subscriptions.stored, hasLength(2));
      });

      test('the interval the user picked is applied, not silently dropped',
          () async {
        // The defect this closes: `applyTo` keeps the stored interval, and the
        // caller only wrote the picked one when the stored one was null — so
        // on a second add the switch beside it worked and it did not.
        final subscriptions = FakeSubscriptionRepository()
          ..seed(
            Subscription(
              id: 'sub-old',
              name: 'My panel',
              url: _url,
              updateIntervalHours: 24,
              lastUpdatedAt: DateTime.utc(2026, 8),
            ),
          );
        final useCase = _useCase(
          parser: StubLinkParser(
            ParseOutcome(
              nodes: <ProxyNode>[buildNode(id: 'de', name: 'Frankfurt 07')],
            ),
          ),
          nodes: RecordingNodeRepository(),
          subscriptions: subscriptions,
        );

        await useCase(url: _url, intervalHours: 6, autoUpdate: true);

        expect(subscriptions.stored.single.updateIntervalHours, 6);
        expect(subscriptions.stored.single.autoUpdate, isTrue);
      });

      test('the panel still wins when it declares one in this response',
          () async {
        final subscriptions = FakeSubscriptionRepository();
        final useCase = _useCase(
          parser: StubLinkParser(
            ParseOutcome(
              nodes: <ProxyNode>[buildNode(id: 'de', name: 'Frankfurt 07')],
            ),
          ),
          nodes: RecordingNodeRepository(),
          subscriptions: subscriptions,
          fetcher: StubSubscriptionFetcher(
            const SubscriptionPayload(
              body: 'vless://...',
              updateIntervalHours: 12,
            ),
          ),
        );

        await useCase(url: _url, intervalHours: 6);

        expect(subscriptions.stored.single.updateIntervalHours, 12);
      });

      test('re-adding cannot replace a URL changed during the fetch', () async {
        final before = Subscription(id: 'sub-old', name: 'Work', url: _url);
        final moved = before.copyWith(url: Uri.parse('https://new.example/s'));
        final subscriptions = FakeSubscriptionRepository()..seed(before);
        final nodes = RecordingNodeRepository();
        final useCase = AddSubscriptionUseCase(
          fetcher: MeanwhileFetcher(() => subscriptions.upsert(moved)),
          parser: StubLinkParser(
            ParseOutcome(nodes: [buildNode(id: 'old', name: 'Old')]),
          ),
          subscriptions: subscriptions,
          nodes: nodes,
          ids: FixedIdGenerator('sub-new'),
        );

        final result = await useCase(url: _url);
        expect(result.failureOrNull, isA<SubscriptionMalformedFailure>());
        expect(subscriptions.stored.single, moved);
        expect(nodes.stored, isEmpty);
      });

      test('a card deleted while the panel was answering stays deleted',
          () async {
        // The sheet can be dismissed mid-download and the card deleted from
        // its menu. The upsert creates as happily as it updates, so the add
        // has to look again before it writes.
        final subscriptions = FakeSubscriptionRepository()
          ..seed(Subscription(id: 'sub-old', name: 'Work', url: _url));
        final nodes = RecordingNodeRepository();
        final useCase = AddSubscriptionUseCase(
          fetcher: MeanwhileFetcher(() => subscriptions.deleteById('sub-old')),
          parser: StubLinkParser(
            ParseOutcome(
              nodes: <ProxyNode>[buildNode(id: 'de', name: 'Frankfurt 07')],
            ),
          ),
          subscriptions: subscriptions,
          nodes: nodes,
          ids: FixedIdGenerator('sub-new'),
        );

        final result = await useCase(url: _url);

        expect(result.failureOrNull, isA<SubscriptionMalformedFailure>());
        expect(subscriptions.stored, isEmpty);
        expect(nodes.stored, isEmpty);
      });

      test('a collapse made while the panel was answering survives', () async {
        final subscriptions = FakeSubscriptionRepository()
          ..seed(Subscription(id: 'sub-old', name: 'Work', url: _url));
        final useCase = AddSubscriptionUseCase(
          fetcher: MeanwhileFetcher(
            () => subscriptions.setCollapsed(id: 'sub-old', isCollapsed: true),
          ),
          parser: StubLinkParser(
            ParseOutcome(
              nodes: <ProxyNode>[buildNode(id: 'de', name: 'Frankfurt 07')],
            ),
          ),
          subscriptions: subscriptions,
          nodes: RecordingNodeRepository(),
          ids: FixedIdGenerator('sub-new'),
        );

        await useCase(url: _url);

        expect(subscriptions.stored.single.isCollapsed, isTrue);
        expect(subscriptions.stored.single.name, 'Work');
      });
    });

    group('a panel that answers with a notice', () {
      ProxyNode notice() => buildNode(id: 'stub', name: 'App not supported')
          .copyWith(host: '0.0.0.0', port: 1);

      test('reports no servers, and says what the panel said', () async {
        // "Imported 1 server" for an entry addressed at nowhere is the
        // report that sent the owner looking for a server that was never
        // there.
        final useCase = _useCase(
          parser: StubLinkParser(ParseOutcome(nodes: <ProxyNode>[notice()])),
          nodes: RecordingNodeRepository(),
        );

        final result = await useCase(url: _url);

        expect(result.valueOrNull?.importedCount, 0);
        expect(
          result.valueOrNull?.panelNotices,
          <String>['App not supported'],
        );
      });

      test('keeps the row, so the card can show it later', () async {
        // Reported as not-a-server, stored all the same: the subscription
        // card reads it back after a restart, when the import sheet is long
        // gone.
        final nodes = RecordingNodeRepository();
        final useCase = _useCase(
          parser: StubLinkParser(ParseOutcome(nodes: <ProxyNode>[notice()])),
          nodes: nodes,
        );

        await useCase(url: _url);

        expect(nodes.stored.single.host, '0.0.0.0');
      });
    });

    test('a stored URL the keystore lost stops the add rather than guessing',
        () async {
      // The placeholder a row falls back to could be this very subscription.
      // Guessing "new" would re-parent its servers onto a second card, and
      // the user would find the one they had gone empty.
      final subscriptions = FakeSubscriptionRepository()
        ..seed(
          Subscription(
            id: 'sub-old',
            name: 'My panel',
            url: Uri.parse('https://panel.example.com/redacted'),
            lastUpdatedAt: DateTime.utc(2026, 8),
          ),
        );
      final nodes = RecordingNodeRepository();
      final useCase = _useCase(
        parser: StubLinkParser(
          ParseOutcome(
            nodes: <ProxyNode>[buildNode(id: 'de', name: 'Frankfurt 07')],
          ),
        ),
        nodes: nodes,
        subscriptions: subscriptions,
      );

      final result = await useCase(url: _url);

      expect(result.failureOrNull, isA<StorageFailure>());
      expect(subscriptions.stored, hasLength(1));
      expect(nodes.stored, isEmpty);
    });

    group('the name of a new card', () {
      ParseOutcome one() => ParseOutcome(
            nodes: <ProxyNode>[buildNode(id: 'de', name: 'Frankfurt 07')],
          );

      test("a link's hint gives way to the panel's own title", () async {
        // Remnawave's stock page writes name=Remnawave into its Clash and
        // v2rayNG buttons; ranked as the user's own name it replaced the
        // panel's real title on every card added that way.
        final subscriptions = FakeSubscriptionRepository();
        final useCase = _useCase(
          parser: StubLinkParser(one()),
          nodes: RecordingNodeRepository(),
          subscriptions: subscriptions,
          fetcher: StubSubscriptionFetcher(
            const SubscriptionPayload(body: 'x', profileTitle: 'AXM VPN'),
          ),
        );

        await useCase(url: _url, nameHint: 'Remnawave');

        expect(subscriptions.stored.single.name, 'AXM VPN');
      });

      test('with no title, the hint beats the bare host', () async {
        final subscriptions = FakeSubscriptionRepository();
        final useCase = _useCase(
          parser: StubLinkParser(one()),
          nodes: RecordingNodeRepository(),
          subscriptions: subscriptions,
        );

        await useCase(url: _url, nameHint: '  Home panel ');

        expect(subscriptions.stored.single.name, 'Home panel');
      });

      test("the user's own name still wins over both", () async {
        final subscriptions = FakeSubscriptionRepository();
        final useCase = _useCase(
          parser: StubLinkParser(one()),
          nodes: RecordingNodeRepository(),
          subscriptions: subscriptions,
          fetcher: StubSubscriptionFetcher(
            const SubscriptionPayload(body: 'x', profileTitle: 'AXM VPN'),
          ),
        );

        await useCase(url: _url, name: 'Mine', nameHint: 'Remnawave');

        expect(subscriptions.stored.single.name, 'Mine');
      });

      test('a hint never renames a card that is already there', () async {
        final subscriptions = FakeSubscriptionRepository();
        final first = _useCase(
          parser: StubLinkParser(one()),
          nodes: RecordingNodeRepository(),
          subscriptions: subscriptions,
        );
        await first(url: _url, name: 'Kept');

        await first(url: _url, nameHint: 'Remnawave');

        expect(subscriptions.stored.single.name, 'Kept');
      });
    });

    test('a write the store refused is not reported as an import', () async {
      final nodes = RecordingNodeRepository()
        ..failure = const StorageFailure('database is locked');
      final useCase = _useCase(
        parser: StubLinkParser(
          ParseOutcome(
            nodes: <ProxyNode>[buildNode(id: 'de', name: 'Frankfurt 07')],
          ),
        ),
        nodes: nodes,
      );

      final result = await useCase(url: _url);

      expect(result.failureOrNull, isA<StorageFailure>());
      expect(result.valueOrNull, isNull);
    });
  });
}

final Uri _url = Uri.parse('https://panel.example.com/sub/token?f=v2ray');

AddSubscriptionUseCase _useCase({
  required StubLinkParser parser,
  required RecordingNodeRepository nodes,
  FakeSubscriptionRepository? subscriptions,
  StubSubscriptionFetcher? fetcher,
}) {
  return AddSubscriptionUseCase(
    fetcher: fetcher ?? StubSubscriptionFetcher(),
    parser: parser,
    subscriptions: subscriptions ?? FakeSubscriptionRepository(),
    nodes: nodes,
    ids: FixedIdGenerator('sub-new'),
  );
}
