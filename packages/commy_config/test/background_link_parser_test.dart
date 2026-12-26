import 'dart:convert';

import 'package:commy_config/commy_config.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:test/test.dart';

void main() {
  const single = 'trojan://demo@one.example.test:443#First';
  final parser = BackgroundLinkParser();

  test('a single link stays synchronous and can be shared again', () async {
    expect(parser.canParse(single), isTrue);
    final task = parser.parse(single);
    expect(task, isA<Result<ParseOutcome, CommyFailure>>());
    final outcome = (await task).valueOrNull!;
    expect(outcome.nodes.single.name, 'First');
    expect(parser.toLink(outcome.nodes.single).isOk, isTrue);
    expect(parser.canParse(''), isFalse);
  });

  test('the dispatch threshold uses code units without changing the result',
      () async {
    const limit = 32 * 1024;
    final short = parser.parse(single.padRight(limit - 1));
    expect(short, isNot(isA<Future<Object?>>()));
    final long = parser.parse(single.padRight(limit));
    expect(long, isA<Future<Result<ParseOutcome, CommyFailure>>>());
    expect((await long).valueOrNull, (await short).valueOrNull);
  });

  test('bulk base64 preserves every server and failure across the isolate',
      () async {
    final text = [
      single,
      'unsupported://bad',
      for (var i = 0; i < 1000; i++)
        'trojan://demo@n$i.example.test:443#Server$i',
    ].join('\n');
    final body = base64.encode(utf8.encode(text));
    final job = parser.parse(body);
    expect(job, isA<Future<Result<ParseOutcome, CommyFailure>>>());
    final result = (await job).valueOrNull!;
    expect(result, CommyLinkParser().parse(body).valueOrNull);
    expect(result.nodes, hasLength(1001));
    expect(result.nodes.last.name, 'Server999');
    expect(result.hasFailures, isTrue);
  });

  test('a malformed document returns a failure instead of throwing', () async {
    final result = await parser.parse('unknown ' * 5000);
    expect(result.failureOrNull, isA<SubscriptionMalformedFailure>());
  });
}
