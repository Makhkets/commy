import 'package:commy_domain/commy_domain.dart';
import 'package:test/test.dart';

void main() {
  const before = SubscriptionRecovery(id: 'project', key: 'test-key', seq: 2);
  final learnt = before.copyWith(seq: 3, name: 'Updated');

  test('a concurrent switch edit is retained with the new release', () {
    final current = before.copyWith(enabled: false);
    final merged = SubscriptionRecovery.afterFetch(
      before: before,
      learnt: learnt,
      current: current,
    );
    expect(merged, learnt.copyWith(enabled: false));
  });

  test('a late response cannot undo a decline, move or removed state', () {
    for (final current in [
      before.copyWith(declinedSeq: 4),
      before.copyWith(seq: 4, key: 'updated-key'),
      null,
    ]) {
      expect(
        SubscriptionRecovery.afterFetch(
          before: before,
          learnt: learnt,
          current: current,
        ),
        current,
      );
    }
  });
}
