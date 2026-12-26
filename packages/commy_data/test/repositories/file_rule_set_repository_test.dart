import 'dart:async';
import 'dart:io';

import 'package:commy_data/commy_data.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../support/stub_http_adapter.dart';

/// Exception E-2, on a real directory and a stubbed socket.
///
/// The file is the record here — the core reads these by path, out of process
/// — so every assertion checks the directory rather than a returned object.
void main() {
  final source = Uri.parse('https://mirror.example/geosite-ru.srs');

  /// Only the signature is parsed here. The platform supplies the parser.
  List<int> ruleSetBytes([int length = 512]) => [
        ...'SRS'.codeUnits,
        4,
        ...List<int>.generate(length - 4, (index) => index % 256),
      ];

  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('commy-rule-sets');
  });

  tearDown(() {
    if (root.existsSync()) {
      root.deleteSync(recursive: true);
    }
  });

  FileRuleSetRepository repositoryOn(
    StubHttpAdapter adapter, {
    Future<bool> Function(String)? check,
  }) {
    final repository = FileRuleSetRepository(
      client: CommyHttpClient(directClient: Dio()..httpClientAdapter = adapter),
      checkRuleSet: check ?? (_) async => true,
      directoryOverride: root,
    );
    addTearDown(repository.dispose);
    return repository;
  }

  File fileFor(String tag) => File(
        p.join(root.path, FileRuleSetRepository.directoryName, '$tag.srs'),
      );

  test('the directory is created and is the one the config will name',
      () async {
    final repository = repositoryOn(StubHttpAdapter.bytes(ruleSetBytes()));

    final directory = await repository.directory();

    expect(directory.valueOrNull, isNotNull);
    expect(Directory(directory.valueOrNull!).existsSync(), isTrue);
    expect(
      p.basename(directory.valueOrNull!),
      FileRuleSetRepository.directoryName,
    );
  });

  test('a download writes the file and reports it', () async {
    final adapter = StubHttpAdapter.bytes(ruleSetBytes());
    final repository = repositoryOn(adapter);

    final result = await repository.download(tag: 'geosite-ru', from: source);

    expect(adapter.requests.single.uri, source);
    expect(fileFor('geosite-ru').existsSync(), isTrue);
    expect(fileFor('geosite-ru').lengthSync(), 512);
    expect(result.valueOrNull?.tag, 'geosite-ru');
    expect(result.valueOrNull?.sizeBytes, 512);
  });

  test('the live copy remains until the staged file has been accepted',
      () async {
    final validating = Completer<void>();
    final decision = Completer<bool>();
    final previous = fileFor('geosite-ru');
    previous.parent.createSync(recursive: true);
    final oldBytes = ruleSetBytes(64);
    previous.writeAsBytesSync(oldBytes);
    final staged = File('${previous.path}.part');
    final adapter = StubHttpAdapter.bytes(ruleSetBytes());
    final repo = repositoryOn(
      adapter,
      check: (tag) async {
        validating.complete();
        expect(tag, 'geosite-ru');
        return decision.future;
      },
    );
    final first = repo.download(tag: 'geosite-ru', from: source);
    await validating.future;
    expect(staged.readAsBytesSync(), ruleSetBytes());
    expect(previous.readAsBytesSync(), oldBytes);
    expect((await repo.list()).valueOrNull!.single.sizeBytes, 64);
    expect((await repo.delete('geosite-ru')).isOk, isFalse);
    expect(
      (await repo.download(tag: 'geosite-ru', from: source)).isOk,
      isFalse,
    );
    expect(adapter.requests, hasLength(1));
    decision.complete(true);
    expect((await first).valueOrNull?.sizeBytes, 512);
    expect(previous.readAsBytesSync(), ruleSetBytes());
    expect(staged.existsSync(), isFalse);
  });

  test('a rejected or interrupted check cleans up and retains the old file',
      () async {
    final previous = fileFor('geosite-ru');
    previous.parent.createSync(recursive: true);
    final oldBytes = ruleSetBytes(64);
    previous.writeAsBytesSync(oldBytes);
    final staged = File('${previous.path}.part');
    var checks = 0;
    final repo = repositoryOn(
      StubHttpAdapter.bytes(ruleSetBytes()),
      check: (_) async {
        checks++;
        if (checks == 2) throw StateError('interrupted');
        return false;
      },
    );
    for (var attempt = 0; attempt < 2; attempt++) {
      final result = await repo.download(tag: 'geosite-ru', from: source);
      expect(result.isOk, isFalse);
      expect(previous.readAsBytesSync(), oldBytes);
      expect(staged.existsSync(), isFalse);
    }
    expect(checks, 2);
  });

  test('nothing is left half written when the transfer dies', () async {
    final repository = repositoryOn(
      StubHttpAdapter.failing(DioExceptionType.connectionError),
    );

    final result = await repository.download(tag: 'geosite-ru', from: source);

    expect(result.isOk, isFalse);
    expect(fileFor('geosite-ru').existsSync(), isFalse);
    // Not even the scratch file: a `.part` left behind would be picked up by
    // nothing and cleaned up by nobody.
    expect(File('${fileFor('geosite-ru').path}.part').existsSync(), isFalse);
  });

  test('a full size HTML response cannot replace a working file', () async {
    final adapter =
        StubHttpAdapter.bytes('<html>${'x' * 4096}</html>'.codeUnits);
    final repo = repositoryOn(adapter);
    final previous = fileFor('geosite-ru');
    previous.parent.createSync(recursive: true);
    final valid = ruleSetBytes();
    previous.writeAsBytesSync(valid);
    final result = await repo.download(tag: 'geosite-ru', from: source);
    expect(result.failureOrNull, isA<ConfigInvalidFailure>());
    expect(previous.readAsBytesSync(), valid);
    expect(previous.parent.listSync(), hasLength(1));
  });

  test('invalid list names never start a request or a file operation',
      () async {
    final adapter = StubHttpAdapter.bytes(ruleSetBytes());
    final repo = repositoryOn(adapter);
    for (final name in ['a/name', 'a?b', '.', 'a' * 250]) {
      expect(
        (await repo.download(tag: name, from: source)).isOk,
        isFalse,
      );
      expect((await repo.delete(name)).isOk, isFalse);
    }
    expect(adapter.requests, isEmpty);
    expect(root.listSync(), isEmpty);
  });

  test('an error page served with a 200 is refused, not stored', () async {
    // A mirror answering "not found" as a body is the realistic failure, and
    // writing it under a .srs name produces a core that will not start.
    final repository = repositoryOn(StubHttpAdapter.bytes(<int>[1, 2, 3]));

    final result = await repository.download(tag: 'geosite-ru', from: source);

    expect(result.failureOrNull, isA<ConfigInvalidFailure>());
    expect(fileFor('geosite-ru').existsSync(), isFalse);
  });

  test('listing reads size and age off the file system', () async {
    final repository = repositoryOn(StubHttpAdapter.bytes(ruleSetBytes(64)));
    await repository.download(tag: 'geoip-private', from: source);

    final sets = await repository.list();

    expect(sets.valueOrNull, hasLength(1));
    expect(sets.valueOrNull!.single.tag, 'geoip-private');
    expect(sets.valueOrNull!.single.sizeBytes, 64);
    expect(
      sets.valueOrNull!.single.updatedAt.isAfter(
        DateTime.now().subtract(const Duration(minutes: 1)),
      ),
      isTrue,
    );
  });

  test('anything that is not a .srs is not a rule set', () async {
    final repository = repositoryOn(StubHttpAdapter.bytes(ruleSetBytes()));
    await repository.directory();
    File(p.join(root.path, FileRuleSetRepository.directoryName, 'notes.txt'))
        .writeAsStringSync('hello');

    expect((await repository.list()).valueOrNull, isEmpty);
  });

  test('deleting removes the file and is quiet about one that is gone',
      () async {
    final repository = repositoryOn(StubHttpAdapter.bytes(ruleSetBytes()));
    await repository.download(tag: 'geosite-ru', from: source);

    expect((await repository.delete('geosite-ru')).isOk, isTrue);
    expect(fileFor('geosite-ru').existsSync(), isFalse);
    expect((await repository.delete('geosite-ru')).isOk, isTrue);
  });

  test('an unreadable directory reports a failure and can recover', () async {
    final repository = repositoryOn(StubHttpAdapter.bytes(ruleSetBytes()));
    final blocker = File(p.join(root.path, FileRuleSetRepository.directoryName))
      ..createSync();
    final snapshots = <Result<List<RuleSet>, CommyFailure>>[];
    final subscription = repository.watch().listen(snapshots.add);
    addTearDown(subscription.cancel);
    await pumpEventQueue();
    expect(snapshots.single.failureOrNull, isA<StorageFailure>());

    blocker.deleteSync();
    await repository.download(tag: 'geosite-ru', from: source);
    await pumpEventQueue();
    expect(snapshots.last.valueOrNull?.single.tag, 'geosite-ru');
  });

  test('the stream replays what is on disk and follows every write', () async {
    final repository = repositoryOn(StubHttpAdapter.bytes(ruleSetBytes()));
    final seen = <List<RuleSet>>[];
    final subscription = repository.watch().listen(
          (snapshot) => seen.add(snapshot.valueOrNull!),
        );
    addTearDown(subscription.cancel);
    await pumpEventQueue();

    await repository.download(tag: 'geosite-ru', from: source);
    await pumpEventQueue();

    expect(seen.first, isEmpty);
    expect(seen.last.single.tag, 'geosite-ru');
  });
}
