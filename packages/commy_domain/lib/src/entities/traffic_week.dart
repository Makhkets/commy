import 'package:commy_domain/src/entities/traffic_day.dart';

/// Seven local calendar days ending today. Missing samples stay distinct
/// from a recorded zero. Totals never double-count a per-server breakdown.
final class TrafficWeek {
  /// Builds the oldest-to-newest series from all-server daily totals.
  factory TrafficWeek.ending(DateTime today, Iterable<TrafficDay> history) {
    final local = today.toLocal();
    final byDate = {
      for (final item in history)
        if (item.scope == TrafficDay.allScope) item.day: item,
    };
    final days = <({DateTime date, TrafficDay? traffic})>[];
    var up = 0;
    var down = 0;
    var peak = 0;
    for (var ago = length - 1; ago >= 0; ago--) {
      // A local calendar day can be shorter or longer than 24 hours.
      final date = DateTime(local.year, local.month, local.day - ago);
      final item = byDate[date];
      days.add((date: date, traffic: item));
      if (item != null) {
        up += item.upBytes;
        down += item.downBytes;
        if (item.totalBytes > peak) {
          peak = item.totalBytes;
        }
      }
    }
    return TrafficWeek._(List.unmodifiable(days), up, down, peak);
  }

  const TrafficWeek._(
    this.days,
    this.upBytes,
    this.downBytes,
    this.peakBytes,
  );

  /// Includes the current local day.
  static const int length = 7;

  /// A calendar slot exists even if the device recorded nothing that day.
  final List<({DateTime date, TrafficDay? traffic})> days;

  /// Bytes sent in the period.
  final int upBytes;

  /// Bytes received in the period.
  final int downBytes;

  /// Largest combined daily transfer, for a common chart scale.
  final int peakBytes;

  /// Sent and received together.
  int get totalBytes => upBytes + downBytes;

  /// Whether any day has a record, including a recorded zero.
  bool get hasData => days.any((slot) => slot.traffic != null);
}
