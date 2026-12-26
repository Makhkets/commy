import 'package:commy_domain/commy_domain.dart';
import 'package:test/test.dart';

void main() {
  const first = ProxyNode(
    id: 'one',
    name: 'Berlin',
    protocol: Protocol.vless,
    host: 'first.example.test',
    port: 443,
  );
  final last = first.copyWith(id: 'two', name: 'Paris');
  const failure = ImportFailure(rawLine: 'one', reason: 'Unsupported');

  test('combining a lazy batch consumes it once in source order', () {
    var passes = 0;
    Iterable<ParseOutcome> parts() sync* {
      passes++;
      yield const ParseOutcome(nodes: [first], failures: [failure]);
      yield ParseOutcome.empty;
      yield ParseOutcome(
        nodes: [last],
        failures: [failure.copyWith(rawLine: 'two')],
      );
    }

    final result = ParseOutcome.combine(parts());
    expect(passes, 1);
    expect(result.nodes, [first, last]);
    expect(result.failures.map((entry) => entry.rawLine), ['one', 'two']);
    expect(ParseOutcome.combine(const []), ParseOutcome.empty);
  });

  test('a routing notice survives a batch and a deduplicated copy', () {
    const source = ParseOutcome(nodes: [first], hasXrayBalancers: true);
    final batch = ParseOutcome.combine([
      ParseOutcome.empty,
      source,
      const ParseOutcome(nodes: [first]),
    ]);
    final distinct = batch.copyWith(nodes: [first]);
    expect(distinct, source);
    expect(distinct.hashCode, source.hashCode);
    expect(distinct.hasFailures, isFalse);
    expect(source.merge(ParseOutcome.empty).hasXrayBalancers, isTrue);
    expect(distinct.copyWith(hasXrayBalancers: false), isNot(source));
  });

  test('merging a pair leaves the input lists intact', () {
    final original = [first];
    final result = ParseOutcome(nodes: original).merge(
      ParseOutcome(nodes: [last]),
    );
    expect(result.nodes, [first, last]);
    expect(original, [first]);
    expect(result.copyWith(), result);
  });
}
