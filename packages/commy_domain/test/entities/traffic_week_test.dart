import 'package:commy_domain/commy_domain.dart';
import 'package:test/test.dart';

void main() {
  TrafficDay row(DateTime day, int up, int down, {String scope = ''}) =>
      TrafficDay(day: day, upBytes: up, downBytes: down, scope: scope);

  test('a partial week crosses the new year and keeps calendar slots', () {
    final week = TrafficWeek.ending(DateTime(2026, 1, 3, 10), [
      row(DateTime(2026, 1, 3), 123, 452),
      row(DateTime(2025, 12, 28), 145, 0),
      row(DateTime(2026), 0, 0),
      row(DateTime(2025, 12, 27), 999, 999),
      row(DateTime(2026, 1, 4), 999, 999),
      row(DateTime(2026, 1, 3), 100, 200, scope: 'different-node'),
    ]);
    expect(week.days, hasLength(7));
    expect(week.days.first.date, DateTime(2025, 12, 28));
    expect(week.days.last.date, DateTime(2026, 1, 3));
    expect(week.days[3].traffic, isNull);
    expect(week.days[4].traffic?.totalBytes, 0);
    expect(week.upBytes, 268);
    expect(week.downBytes, 452);
    expect(week.totalBytes, 720);
    expect(week.peakBytes, 575);
    expect(week.hasData, isTrue);
    expect(week.days.clear, throwsUnsupportedError);
  });

  test('an empty week still includes leap day and has no invented data', () {
    final week = TrafficWeek.ending(DateTime(2024, 3, 2), []);
    expect(week.days[4].date, DateTime(2024, 2, 29));
    expect(week.hasData, isFalse);
    expect(week.totalBytes, 0);
    expect(week.peakBytes, 0);
  });

  test('a measured zero is not a missing day', () {
    final today = DateTime(2026, 9, 8);
    final week = TrafficWeek.ending(today, [row(today, 0, 0)]);
    expect(week.hasData, isTrue);
    expect(week.peakBytes, 0);
  });
}
