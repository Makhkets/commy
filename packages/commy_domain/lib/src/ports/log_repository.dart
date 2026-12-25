import 'package:commy_domain/src/core/failure.dart';
import 'package:commy_domain/src/core/result.dart';
import 'package:commy_domain/src/entities/log_line.dart';

/// The ring buffer of log lines and the way out of it.
///
/// Rule R3: lines are stored raw and redacted on the way out. The live view
/// inside the app may show more than an export does, and an unredacted export
/// requires an explicit confirmation that spells out what will be in it.
abstract interface class LogRepository {
  /// The buffer, refreshed as lines arrive.
  Stream<List<LogLine>> watch();

  /// The last [limit] lines, once. `null` means the whole buffer.
  Future<Result<List<LogLine>, CommyFailure>> read({int? limit});

  /// Appends one line.
  Future<Result<void, CommyFailure>> append(LogLine line);

  /// Appends several lines, in order, and notifies listeners once.
  ///
  /// For bursts and backlogs. One notification for the whole batch instead of
  /// one per line is the difference between a log view that scrolls and one
  /// that repaints once for every line of a startup.
  Future<Result<void, CommyFailure>> appendAll(Iterable<LogLine> lines);

  /// Empties the buffer.
  Future<Result<void, CommyFailure>> clear();

  /// Renders the exact lines the reader selected, with export redaction.
  ///
  /// The snapshot can outlive a filter change, a paused feed or an export
  /// confirmation. New arrivals must never slip into that selection.
  Future<Result<String, CommyFailure>> exportSelection(
    Iterable<LogLine> selection,
  );

  /// Renders the buffer as text for copying or attaching to an issue.
  ///
  /// [redact] must default to `true` at every call site. Passing `false` is
  /// only legitimate right after the user confirmed a dialog that listed what
  /// the raw log contains.
  Future<Result<String, CommyFailure>> export({required bool redact});
}
