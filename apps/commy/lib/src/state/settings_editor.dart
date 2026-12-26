import 'package:commy/src/di/repository_providers.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';

/// One queue per repository scope, shared by settings and server selection.
final ProviderFamily<SettingsEditor, SettingsRepository>
    settingsEditorProvider =
    Provider.family<SettingsEditor, SettingsRepository>(
  (ref, repository) => SettingsEditor(repository),
);

/// Serializes edits to a single settings document. Each caller presents
/// failures on its own screen. A failed read must never reset other fields.
class SettingsEditor {
  /// Edits [_repository] in the order the user made the changes.
  SettingsEditor(this._repository);

  /// Resolve the store in the caller's scope. A child scope may override
  /// only the store, while keeping the parent application and its services.
  static SettingsEditor of(Ref ref) {
    final repository = ref.read(settingsRepositoryProvider);
    return ref.read(settingsEditorProvider(repository));
  }

  final SettingsRepository _repository;
  Future<void> _tail = Future<void>.value();

  /// Returning the original object skips a redundant write. Only an explicit
  /// reset may replace an unreadable document. A native side effect follows
  /// its successful write before the next change gets a turn.
  Future<Result<void, CommyFailure>> update(
    AppSettings Function(AppSettings) edit, {
    bool reset = false,
    Future<void> Function(AppSettings)? onCommit,
  }) {
    final result = _tail.then<Result<void, CommyFailure>>((_) async {
      try {
        var current = AppSettings.defaults;
        if (!reset) {
          final stored = await _repository.read();
          if (stored.failureOrNull case final CommyFailure failure) {
            return Err(failure);
          }
          current = stored.valueOrNull!;
        }
        final next = edit(current);
        if (!reset && identical(next, current)) {
          return const Ok(null);
        }
        final write = await _repository.write(next);
        if (write.isOk && onCommit != null) {
          await onCommit(next);
        }
        return write;
      } on Object catch (error, stackTrace) {
        return Err(CommyFailure.fromCaught(error, stackTrace));
      }
    });
    _tail = result.then<void>((_) {});
    return result;
  }
}
