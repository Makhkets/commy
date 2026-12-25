import 'package:commy_data/commy_data.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fixtures.dart';

LogLine line(String message, {int second = 0}) => LogLine(
      level: LogLevel.info,
      message: message,
      at: DateTime.utc(2026, 8, 4, 12, 0, second),
      tag: 'core',
    );

/// Counts the lines put through the live view's redaction.
class _CountingRedactor extends LogRedactor {
  int viewCalls = 0;

  @override
  LogLine redactLine(LogLine line, {required bool forExport}) {
    if (!forExport) {
      viewCalls++;
    }
    return super.redactLine(line, forExport: forExport);
  }
}

void main() {
  group('RingBufferLogRepository', () {
    test('read returns lines with credentials already removed', () async {
      final repository = RingBufferLogRepository();
      await repository.append(line('uuid=${Fixtures.uuid}'));

      final result = await repository.read();
      final lines = result.valueOrNull!;

      expect(lines, hasLength(1));
      expect(lines.single.message, isNot(contains(Fixtures.uuid)));
      await repository.dispose();
    });

    test('redacts each line once, however often the view is sent', () async {
      // The owner's report: "Check" on a connected tunnel froze the whole
      // interface. Every appended line used to redact the full buffer again,
      // so a burst of core lines into a full buffer cost millions of regular
      // expression runs on the UI isolate.
      final redactor = _CountingRedactor();
      final repository = RingBufferLogRepository(redactor: redactor);
      final subscription = repository.watch().listen((_) {});
      await Future<void>.delayed(Duration.zero);

      for (var i = 0; i < 300; i++) {
        await repository.append(line('outbound connection $i'));
      }
      await Future<void>.delayed(Duration.zero);
      await repository.read();

      expect(redactor.viewCalls, 300);
      await subscription.cancel();
      await repository.dispose();
    });

    test('the view keeps pace with the buffer as it drops lines', () async {
      final repository = RingBufferLogRepository(capacity: 2);
      await repository.appendAll(
        <LogLine>[line('uuid=${Fixtures.uuid}'), line('b'), line('c')],
      );

      final messages =
          (await repository.read()).valueOrNull!.map((entry) => entry.message);
      expect(messages, <String>['b', 'c']);
      final raw = (await repository.export(redact: false)).valueOrNull!;
      expect(raw, isNot(contains(Fixtures.uuid)));
      await repository.dispose();
    });

    test('drops the oldest line once the capacity is reached', () async {
      final repository = RingBufferLogRepository(capacity: 3);
      for (var i = 0; i < 5; i++) {
        await repository.append(line('line $i', second: i));
      }

      final lines = (await repository.read()).valueOrNull!;
      final messages = lines.map((entry) => entry.message).toList();

      expect(messages, equals(<String>['line 2', 'line 3', 'line 4']));
      await repository.dispose();
    });

    test('read honours a limit by keeping the newest lines', () async {
      final repository = RingBufferLogRepository();
      for (var i = 0; i < 5; i++) {
        await repository.append(line('line $i', second: i));
      }

      final lines = (await repository.read(limit: 2)).valueOrNull!;
      final messages = lines.map((entry) => entry.message).toList();

      expect(messages, equals(<String>['line 3', 'line 4']));
      await repository.dispose();
    });

    test('watch emits the current buffer immediately', () async {
      final repository = RingBufferLogRepository();
      await repository.append(line('first'));

      final snapshot = await repository.watch().first;

      expect(snapshot, hasLength(1));
      expect(snapshot.single.message, equals('first'));
      await repository.dispose();
    });

    test('watch emits again on every append', () async {
      final repository = RingBufferLogRepository();
      final seen = <int>[];
      final subscription =
          repository.watch().listen((lines) => seen.add(lines.length));
      await Future<void>.delayed(Duration.zero);

      await repository.append(line('a'));
      await Future<void>.delayed(Duration.zero);
      await repository.append(line('b'));
      await Future<void>.delayed(Duration.zero);

      expect(seen, containsAllInOrder(<int>[0, 1, 2]));
      await subscription.cancel();
      await repository.dispose();
    });

    test('a paused watcher queues nothing and gets the view back on resume',
        () async {
      // Riverpod pauses the log screen's subscription when the user leaves
      // the screen. Every line written after that used to queue a copy of the
      // whole view behind the pause, for as long as the app ran.
      final repository = RingBufferLogRepository();
      final seen = <int>[];
      final subscription =
          repository.watch().listen((lines) => seen.add(lines.length));
      await Future<void>.delayed(Duration.zero);

      subscription.pause();
      for (var i = 0; i < 100; i++) {
        await repository.append(line('outbound connection $i'));
      }
      await Future<void>.delayed(Duration.zero);
      subscription.resume();
      await Future<void>.delayed(Duration.zero);

      expect(seen, <int>[0, 100]);

      // And it follows again once it is back.
      await repository.append(line('after'));
      await Future<void>.delayed(Duration.zero);
      expect(seen, <int>[0, 100, 101]);
      await subscription.cancel();
      await repository.dispose();
    });

    test('a pause with nothing written sends nothing on resume', () async {
      // A consumer that pauses once per event — `asyncMap` does — used to get
      // its own resume back as a fresh view and spin on it, thousands of
      // views a second with not one line written.
      final repository = RingBufferLogRepository();
      await repository.append(line('only'));
      final seen = <int>[];
      final subscription = repository.watch().asyncMap((lines) async {
        await Future<void>.delayed(Duration.zero);
        return lines.length;
      }).listen(seen.add);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(seen, <int>[1]);

      await repository.append(line('second'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(seen, <int>[1, 2]);
      await subscription.cancel();
      await repository.dispose();
    });

    test('appendAll keeps the order and notifies listeners once', () async {
      final repository = RingBufferLogRepository();
      final seen = <int>[];
      final subscription =
          repository.watch().listen((lines) => seen.add(lines.length));
      await Future<void>.delayed(Duration.zero);

      await repository.appendAll(
        <LogLine>[line('a'), line('b', second: 1), line('c', second: 2)],
      );
      await Future<void>.delayed(Duration.zero);

      // One snapshot for the burst, not one per line: a replayed backlog of
      // a few hundred lines must not cost the log view a few hundred repaints.
      expect(seen, equals(<int>[0, 3]));
      final messages =
          (await repository.read()).valueOrNull!.map((entry) => entry.message);
      expect(messages, equals(<String>['a', 'b', 'c']));
      await subscription.cancel();
      await repository.dispose();
    });

    test('appendAll trims to the capacity, keeping the newest', () async {
      final repository = RingBufferLogRepository(capacity: 2);
      await repository.appendAll(
        <LogLine>[for (var i = 0; i < 5; i++) line('line $i', second: i)],
      );

      final lines = (await repository.read()).valueOrNull!;
      final messages = lines.map((entry) => entry.message).toList();

      expect(messages, equals(<String>['line 3', 'line 4']));
      await repository.dispose();
    });

    test('clear empties the buffer', () async {
      final repository = RingBufferLogRepository();
      await repository.append(line('a'));
      await repository.clear();

      expect((await repository.read()).valueOrNull, isEmpty);
      await repository.dispose();
    });

    test('a selected snapshot hides secrets in tags and excludes new lines',
        () async {
      final repository = RingBufferLogRepository(
        redactor: LogRedactor(serverHosts: () => ['edge.example.com']),
      );
      addTearDown(repository.dispose);
      await repository.append(
        line('connecting to edge.example.com').copyWith(
          tag: 'vless://${Fixtures.uuid}@edge.example.com:443',
        ),
      );
      final snapshot = await repository.watch().first;
      expect(snapshot.single.tag, isNot(contains(Fixtures.uuid)));
      await repository.append(line('later and unrelated'));

      final text = (await repository.exportSelection(snapshot)).valueOrNull!;
      expect(text, contains('connecting to [server]'));
      expect(text, isNot(contains(Fixtures.uuid)));
      expect(text, isNot(contains('edge.example.com')));
      expect(text, isNot(contains('later and unrelated')));
      expect((await repository.exportSelection([])).valueOrNull, isEmpty);
    });

    test('a redacted export hides both credentials and servers', () async {
      final repository = RingBufferLogRepository(
        redactor: LogRedactor(
          serverHosts: () => <String>['de1.vpn.example.com'],
        ),
      );
      await repository.append(
        line('dial vless://${Fixtures.uuid}@de1.vpn.example.com:443'),
      );

      final text = (await repository.export(redact: true)).valueOrNull!;

      expect(text, isNot(contains(Fixtures.uuid)));
      expect(text, isNot(contains('de1.vpn.example.com')));
      expect(text, contains(Redact.serverPlaceholder));
      await repository.dispose();
    });

    test('an export asks for the server list once, not once a line', () async {
      var asked = 0;
      final repository = RingBufferLogRepository(
        redactor: LogRedactor(
          serverHosts: () {
            asked++;
            return <String>['de1.vpn.example.com'];
          },
        ),
      );
      for (var second = 0; second < 5; second++) {
        await repository.append(
          line('dial tcp de1.vpn.example.com:443', second: second),
        );
      }

      final text = (await repository.export(redact: true)).valueOrNull!;

      expect(asked, 1);
      expect(text, isNot(contains('de1.vpn.example.com')));
      await repository.dispose();
    });

    test('an unredacted export returns the raw buffer', () async {
      final repository = RingBufferLogRepository();
      await repository.append(line('uuid=${Fixtures.uuid}'));

      final text = (await repository.export(redact: false)).valueOrNull!;

      expect(text, contains(Fixtures.uuid));
      await repository.dispose();
    });

    test('an export carries the level, the time and the tag', () async {
      final repository = RingBufferLogRepository();
      await repository.append(line('hello'));

      final text = (await repository.export(redact: true)).valueOrNull!;

      expect(text, contains('INFO'));
      expect(text, contains('[core]'));
      expect(text, contains('2026-08-04T12:00:00.000Z'));
      await repository.dispose();
    });
  });
}
