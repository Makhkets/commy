import 'dart:async';
import 'dart:io';

import 'package:commy_data/src/http/commy_http_client.dart';
import 'package:commy_data/src/util/storage_guard.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

typedef _FileSnapshot = Result<List<RuleSet>, CommyFailure>;

/// Rule sets as files in a directory the core can read.
///
/// A directory, not a table. The core loads these itself, by path, out of
/// process — so the file **is** the record, and a database row alongside it
/// could only ever disagree with what is actually on disk. Size and age are
/// read off the file system for the same reason.
///
/// This is exception **E-2**, and the whole of it is [download]. Nothing else
/// here touches the network. The button and the opt-in scheduler share it.
class FileRuleSetRepository implements RuleSetRepository {
  /// Creates the repository.
  ///
  /// [checkRuleSet] asks the platform to parse the private staging file for
  /// a tag without changing the running tunnel.
  /// [directoryOverride] exists for tests, which hand in a temporary
  /// directory rather than asking the platform for one.
  FileRuleSetRepository({
    required CommyHttpClient client,
    required Future<bool> Function(String) checkRuleSet,
    Directory? directoryOverride,
  })  : _client = client,
        _checkRuleSet = checkRuleSet,
        _directoryOverride = directoryOverride;

  /// Directory name inside the application support directory.
  ///
  /// Support, not documents: on iOS documents is user-visible and backed up
  /// to iCloud, and the same reasoning that keeps the database out of there
  /// applies here (docs/00-vision.md).
  static const String directoryName = 'rule-sets';

  /// Extension the core expects. Matches `SingBoxTags.ruleSetFileName`.
  static const String extension = '.srs';

  /// Largest file we are willing to accept as a rule set.
  ///
  /// The full geosite set is a few megabytes; anything an order of magnitude
  /// past that is a mirror serving something else — an HTML error page, a
  /// redirect landing, a tarball — and writing it to disk under a `.srs` name
  /// would only produce a core that fails to start.
  static const int maxBytes = 32 * 1024 * 1024;

  /// Shortest thing that could plausibly be a compiled rule set.
  ///
  /// A "404 not found" body is about this long, and a mirror that answers 200
  /// with one is the failure this catches.
  static const int minBytes = 16;

  final CommyHttpClient _client;
  final Future<bool> Function(String) _checkRuleSet;
  final Set<String> _writing = <String>{};
  final Directory? _directoryOverride;
  final _changes = StreamController<_FileSnapshot>.broadcast();

  /// Releases the change stream.
  Future<void> dispose() => _changes.close();

  @override
  Stream<Result<List<RuleSet>, CommyFailure>> watch() {
    return Stream<_FileSnapshot>.multi((events) {
      // Listen before the first read so a completed download cannot be lost
      // between the initial snapshot and subscribing to later writes.
      var changed = false;
      final subscription = _changes.stream.listen(
        (next) {
          changed = true;
          events.addSync(next);
        },
        onDone: events.close,
      );
      events.onCancel = subscription.cancel;
      unawaited(
        list().then((initial) {
          if (!changed && !events.isClosed && events.hasListener) {
            events.add(initial);
          }
        }),
      );
    });
  }

  @override
  Future<Result<List<RuleSet>, CommyFailure>> list() {
    return StorageGuard.run(() async {
      final target = await _directory();
      if (!target.existsSync()) {
        return const <RuleSet>[];
      }
      final sets = <RuleSet>[
        for (final entity in target.listSync(followLinks: false))
          if (entity is File &&
              p.extension(entity.path) == extension &&
              RuleSet.isValidTag(p.basenameWithoutExtension(entity.path)))
            RuleSet(
              tag: p.basenameWithoutExtension(entity.path),
              sizeBytes: entity.lengthSync(),
              updatedAt: entity.lastModifiedSync(),
            ),
      ]..sort((a, b) => a.tag.compareTo(b.tag));
      return sets;
    });
  }

  @override
  Future<Result<String, CommyFailure>> directory() {
    return StorageGuard.run(() async => (await _directory()).path);
  }

  @override
  Future<Result<RuleSet, CommyFailure>> download({
    required String tag,
    required Uri from,
  }) async {
    if (!RuleSet.isValidTag(tag) || !_writing.add(tag)) {
      return const Err(CommyFailure.configInvalid('Invalid or busy rule set'));
    }
    try {
      final fetched = await _client.fetchBytes(from, throughTunnel: false);
      final bytes = fetched.valueOrNull;
      if (bytes == null) {
        return Err(
          fetched.failureOrNull ??
              const CommyFailure.configInvalid('No rule set data'),
        );
      }
      // A mirror can serve a full HTML page with status 200. Only stage
      // binary SRS files. The core will check the version and actual rules.
      if (bytes.length < minBytes ||
          bytes.length > maxBytes ||
          bytes[0] != 0x53 ||
          bytes[1] != 0x52 ||
          bytes[2] != 0x53) {
        return const Err(CommyFailure.configInvalid('Invalid rule set data'));
      }

      final written = await StorageGuard.run<RuleSet?>(() async {
        final target = await _directory();
        final file = File(p.join(target.path, '$tag$extension'));
        final partial = File('${file.path}.part');
        try {
          await partial.writeAsBytes(bytes, flush: true);
          if (!await _checkRuleSet(tag)) return null;
          // Rename beside the live file only after the parser accepted all
          // rules. A failed update must leave the working version untouched.
          await partial.rename(file.path);
          final stat = file.statSync();
          return RuleSet(
            tag: tag,
            sizeBytes: stat.size,
            updatedAt: stat.modified,
          );
        } finally {
          if (partial.existsSync()) await partial.delete();
        }
      });
      final set = written.valueOrNull;
      if (set == null) {
        return Err(
          written.failureOrNull ??
              const CommyFailure.configInvalid('Rule set rejected'),
        );
      }
      await _publish();
      return Ok(set);
    } finally {
      _writing.remove(tag);
    }
  }

  @override
  Future<Result<void, CommyFailure>> delete(String tag) async {
    if (!RuleSet.isValidTag(tag) || !_writing.add(tag)) {
      return const Err(CommyFailure.configInvalid('Invalid or busy rule set'));
    }
    try {
      final result = await StorageGuard.runVoid(() async {
        final target = await _directory();
        final file = File(p.join(target.path, '$tag$extension'));
        if (file.existsSync()) await file.delete();
      });
      if (result.isOk) await _publish();
      return result;
    } finally {
      _writing.remove(tag);
    }
  }

  Future<Directory> _directory() async {
    final root = _directoryOverride ?? await getApplicationSupportDirectory();
    final target = Directory(p.join(root.path, directoryName));
    if (!target.existsSync()) {
      target.createSync(recursive: true);
    }
    return target;
  }

  Future<void> _publish() async {
    if (_changes.isClosed) {
      return;
    }
    final snapshot = await list();
    if (!_changes.isClosed) _changes.add(snapshot);
  }
}
