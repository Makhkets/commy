import 'package:commy/src/di/repository_providers.dart';
import 'package:commy/src/state/library_providers.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Downloading and deleting the geoip and geosite files. Exception E-2.
///
/// The whole of the exception is one method: `download`. It has two callers —
/// the button, and `RuleSetScheduler` once the user has chosen an interval
/// for it (E-2 and E-3 allow exactly that; off by default). Nothing here runs
/// on its own: a rule set that refreshed itself without that choice would
/// turn a sanctioned exception into traffic the user never asked for, which
/// is rule R1.
final ruleSetControllerProvider =
    NotifierProvider<RuleSetController, RuleSetActionState>(
  RuleSetController.new,
);

/// What the rule sets screen is doing.
@immutable
class RuleSetActionState {
  /// Creates the state.
  const RuleSetActionState({
    this.downloadingTag,
    this.deletingTag,
    this.failure,
  });

  /// Nothing in flight.
  static const RuleSetActionState idle = RuleSetActionState();

  /// The tag being downloaded right now, if any.
  final String? downloadingTag;

  /// A file being removed. A refresh cannot start until this finishes.
  final String? deletingTag;

  /// What the last action failed with.
  final CommyFailure? failure;

  /// Whether a file operation is running.
  bool get isBusy => downloadingTag != null || deletingTag != null;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RuleSetActionState &&
          other.downloadingTag == downloadingTag &&
          other.deletingTag == deletingTag &&
          other.failure == failure;

  @override
  int get hashCode => Object.hash(downloadingTag, deletingTag, failure);

  @override
  String toString() => 'RuleSetActionState(busy: $isBusy, failure: $failure)';
}

/// Actions on the rule set files.
class RuleSetController extends Notifier<RuleSetActionState> {
  @override
  RuleSetActionState build() => RuleSetActionState.idle;

  /// Whether a file operation is running when the user confirms a deletion.
  bool get isBusy => state.isBusy;

  /// Fetches [tag] from the configured source.
  ///
  /// Returns `false` when there was nothing to ask — no source configured, or
  /// a template that does not produce a URL — so the caller can tell "the
  /// user has switched this off" from "the mirror is down".
  /// [expectedSource] is the template the user actually saw or approved.
  Future<bool> download(String tag, {String? expectedSource}) async {
    if (state.isBusy) {
      return false;
    }
    final settings = ref.read(settingsProvider).asData?.value;
    final url = settings?.ruleSetUrl(tag);
    if (url == null ||
        (expectedSource != null && settings?.ruleSetSource != expectedSource)) {
      clear();
      return false;
    }

    state = RuleSetActionState(downloadingTag: tag);
    final result = await ref.read(ruleSetRepositoryProvider).download(
          tag: tag,
          from: url,
        );
    if (ref.mounted) {
      state = RuleSetActionState(failure: result.failureOrNull);
    }
    return result.isOk;
  }

  /// Removes [tag] from disk.
  ///
  /// The rules that named it stay where they are and start being dropped
  /// again, with the warning on the routing screen saying why. Deleting the
  /// file is not the same as deleting the rule, and conflating the two would
  /// lose something the user wrote.
  Future<bool> delete(String tag) async {
    if (state.isBusy) return false;
    state = RuleSetActionState(deletingTag: tag);
    final result = await ref.read(ruleSetRepositoryProvider).delete(tag);
    if (ref.mounted) {
      state = RuleSetActionState(failure: result.failureOrNull);
    }
    return result.isOk;
  }

  /// Clears the last failure once it has been shown.
  void clear() {
    if (!state.isBusy) state = RuleSetActionState.idle;
  }
}
