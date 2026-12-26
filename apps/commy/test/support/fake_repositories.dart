/// In-memory stand-ins for the four repositories the screens read.
///
/// They exist so a widget test can render the home screen without opening
/// SQLite or touching a keystore. They are deliberately thin: every method
/// either does the obvious thing or returns a failure the test asked for, and
/// none of them models storage behaviour the real repositories have.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:commy/src/platform/backup_files.dart';
import 'package:commy_domain/commy_domain.dart';

/// A node store backed by a list.
class FakeNodeRepository implements NodeRepository {
  /// Creates the store, optionally pre-filled.
  FakeNodeRepository([List<ProxyNode> initial = const <ProxyNode>[]]) {
    _nodes.addAll(initial);
  }

  final List<ProxyNode> _nodes = <ProxyNode>[];
  final List<NodeGroup> _groups = <NodeGroup>[];
  final StreamController<List<ProxyNode>> _nodeChanges =
      StreamController<List<ProxyNode>>.broadcast();
  final StreamController<List<NodeGroup>> _groupChanges =
      StreamController<List<NodeGroup>>.broadcast();

  /// Set to make every write fail, for the error-state tests.
  CommyFailure? failure;

  /// Everything currently stored.
  List<ProxyNode> get nodes => List<ProxyNode>.unmodifiable(_nodes);

  /// Every group currently stored.
  List<NodeGroup> get groups => List<NodeGroup>.unmodifiable(_groups);

  /// Releases the broadcast controllers.
  Future<void> dispose() async {
    await _nodeChanges.close();
    await _groupChanges.close();
  }

  @override
  Stream<List<ProxyNode>> watchAll() => _replay(_nodeChanges, () => nodes);

  @override
  Stream<List<NodeGroup>> watchGroups() => _replay(
        _groupChanges,
        () => List<NodeGroup>.unmodifiable(_groups),
      );

  @override
  Future<Result<List<ProxyNode>, CommyFailure>> getAll() async =>
      _wrap(() => nodes);

  @override
  Future<Result<ProxyNode?, CommyFailure>> findById(String id) async {
    return _wrap(() {
      for (final node in _nodes) {
        if (node.id == id) {
          return node;
        }
      }
      return null;
    });
  }

  @override
  Future<Result<List<ProxyNode>, CommyFailure>> findBySubscription(
    String subscriptionId,
  ) async {
    return _wrap(
      () => <ProxyNode>[
        for (final node in _nodes)
          if (node.subscriptionId == subscriptionId) node,
      ],
    );
  }

  @override
  Future<Result<void, CommyFailure>> upsertAll(List<ProxyNode> nodes) async {
    return _wrapVoid(() {
      for (final node in nodes) {
        _nodes
          ..removeWhere((existing) => existing.id == node.id)
          ..add(node);
      }
      _publishNodes();
    });
  }

  @override
  Future<Result<void, CommyFailure>> deleteById(String id) async {
    return _wrapVoid(() {
      _nodes.removeWhere((node) => node.id == id);
      _publishNodes();
    });
  }

  @override
  Future<Result<void, CommyFailure>> deleteBySubscription(
    String subscriptionId,
  ) async {
    return _wrapVoid(() {
      _nodes.removeWhere((node) => node.subscriptionId == subscriptionId);
      _publishNodes();
    });
  }

  @override
  Future<Result<void, CommyFailure>> replaceForSubscription({
    required String subscriptionId,
    required List<ProxyNode> nodes,
  }) async {
    return _wrapVoid(() {
      _nodes
        ..removeWhere((node) => node.subscriptionId == subscriptionId)
        ..addAll(nodes);
      _publishNodes();
    });
  }

  @override
  Future<Result<void, CommyFailure>> setFavorite({
    required String id,
    required bool isFavorite,
  }) async {
    return _wrapVoid(() {
      final index = _nodes.indexWhere((node) => node.id == id);
      if (index >= 0) {
        _nodes[index] = _nodes[index].copyWith(isFavorite: isFavorite);
        _publishNodes();
      }
    });
  }

  @override
  Future<Result<void, CommyFailure>> updateLatency({
    required String id,
    required Duration? latency,
    required DateTime checkedAt,
  }) async {
    return _wrapVoid(() {
      for (var index = 0; index < _nodes.length; index++) {
        if (_nodes[index].id == id) {
          _nodes[index] = _nodes[index].copyWith(
            latency: latency,
            lastCheckedAt: checkedAt,
          );
        }
      }
      _publishNodes();
    });
  }

  @override
  Future<Result<void, CommyFailure>> reorder(List<String> orderedIds) async {
    return _wrapVoid(_publishNodes);
  }

  @override
  Future<Result<void, CommyFailure>> upsertGroup(NodeGroup group) async {
    return _wrapVoid(() {
      _groups
        ..removeWhere((existing) => existing.id == group.id)
        ..add(group);
      _groupChanges.add(List<NodeGroup>.unmodifiable(_groups));
    });
  }

  @override
  Future<Result<void, CommyFailure>> deleteGroup(String id) async {
    return _wrapVoid(() {
      _groups.removeWhere((group) => group.id == id);
      _groupChanges.add(List<NodeGroup>.unmodifiable(_groups));
    });
  }

  void _publishNodes() => _nodeChanges.add(nodes);

  Result<T, CommyFailure> _wrap<T>(T Function() read) {
    final error = failure;
    return error == null
        ? Ok<T, CommyFailure>(read())
        : Err<T, CommyFailure>(error);
  }

  Result<void, CommyFailure> _wrapVoid(void Function() write) {
    final error = failure;
    if (error != null) {
      return Err<void, CommyFailure>(error);
    }
    write();
    return const Ok<void, CommyFailure>(null);
  }
}

/// A subscription store backed by a list.
class FakeSubscriptionRepository implements SubscriptionRepository {
  /// Creates the store, optionally pre-filled.
  FakeSubscriptionRepository([
    List<Subscription> initial = const <Subscription>[],
  ]) {
    _items.addAll(initial);
  }

  final List<Subscription> _items = <Subscription>[];
  final StreamController<List<Subscription>> _changes =
      StreamController<List<Subscription>>.broadcast();

  /// Everything currently stored.
  List<Subscription> get items => List<Subscription>.unmodifiable(_items);

  /// Releases the broadcast controller.
  Future<void> dispose() => _changes.close();

  @override
  Stream<List<Subscription>> watchAll() => _replay(_changes, () => items);

  @override
  Future<Result<List<Subscription>, CommyFailure>> getAll() async =>
      Ok<List<Subscription>, CommyFailure>(items);

  @override
  Future<Result<Subscription?, CommyFailure>> findById(String id) async {
    for (final item in _items) {
      if (item.id == id) {
        return Ok<Subscription?, CommyFailure>(item);
      }
    }
    return const Ok<Subscription?, CommyFailure>(null);
  }

  @override
  Future<Result<Subscription?, CommyFailure>> updateExisting(
    String id,
    Subscription? Function(Subscription current) change,
  ) async {
    final current = _items.where((item) => item.id == id).firstOrNull;
    final next = current == null ? null : change(current);
    if (current != null && next != null && next != current) {
      _items[_items.indexOf(current)] = next;
      _changes.add(items);
    }
    return Ok<Subscription?, CommyFailure>(next);
  }

  @override
  Future<Result<void, CommyFailure>> upsert(Subscription subscription) async {
    _items
      ..removeWhere((existing) => existing.id == subscription.id)
      ..add(subscription);
    _changes.add(items);
    return const Ok<void, CommyFailure>(null);
  }

  @override
  Future<Result<void, CommyFailure>> deleteById(String id) async {
    _items.removeWhere((item) => item.id == id);
    _changes.add(items);
    return const Ok<void, CommyFailure>(null);
  }

  @override
  Future<Result<void, CommyFailure>> setCollapsed({
    required String id,
    required bool isCollapsed,
  }) async {
    for (var index = 0; index < _items.length; index++) {
      if (_items[index].id == id) {
        _items[index] = _items[index].copyWith(isCollapsed: isCollapsed);
      }
    }
    _changes.add(items);
    return const Ok<void, CommyFailure>(null);
  }

  @override
  Future<Result<void, CommyFailure>> reorder(List<String> orderedIds) async {
    _changes.add(items);
    return const Ok<void, CommyFailure>(null);
  }
}

/// Settings kept in a field.
class FakeSettingsRepository implements SettingsRepository {
  /// Creates the store.
  FakeSettingsRepository({AppSettings settings = AppSettings.defaults})
      : _settings = settings;

  AppSettings _settings;
  String? _selectedNodeId;
  final StreamController<AppSettings> _changes =
      StreamController<AppSettings>.broadcast();

  /// The id last written by the connect or switch flow.
  String? get selectedNodeId => _selectedNodeId;

  /// Releases the broadcast controller.
  Future<void> dispose() => _changes.close();

  @override
  Stream<AppSettings> watch() => _replay(_changes, () => _settings);

  @override
  Future<Result<AppSettings, CommyFailure>> read() async =>
      Ok<AppSettings, CommyFailure>(_settings);

  @override
  Future<Result<void, CommyFailure>> write(AppSettings settings) async {
    _settings = settings;
    _changes.add(settings);
    return const Ok<void, CommyFailure>(null);
  }

  @override
  Future<Result<String?, CommyFailure>> readSelectedNodeId() async =>
      Ok<String?, CommyFailure>(_selectedNodeId);

  @override
  Future<Result<void, CommyFailure>> writeSelectedNodeId(
    String? nodeId,
  ) async {
    _selectedNodeId = nodeId;
    return const Ok<void, CommyFailure>(null);
  }
}

/// Routing policy and DNS kept in fields.
class FakeRoutingRepository implements RoutingRepository {
  /// Creates the store.
  FakeRoutingRepository({
    RoutingPolicy policy = RoutingPolicy.defaults,
    DnsSettings dns = DnsSettings.defaults,
  })  : _policy = policy,
        _dns = dns;

  RoutingPolicy _policy;
  DnsSettings _dns;
  RoutingProfiles _profiles = RoutingProfiles.empty;
  final StreamController<RoutingProfiles> _profileChanges =
      StreamController<RoutingProfiles>.broadcast();
  final StreamController<RoutingPolicy> _policyChanges =
      StreamController<RoutingPolicy>.broadcast();
  final StreamController<DnsSettings> _dnsChanges =
      StreamController<DnsSettings>.broadcast();

  /// The policy currently stored.
  RoutingPolicy get policy => _policy;

  /// The DNS settings currently stored.
  DnsSettings get dns => _dns;

  /// The routing profiles currently stored.
  RoutingProfiles get profiles => _profiles;

  /// Releases the broadcast controllers.
  Future<void> dispose() async {
    await _policyChanges.close();
    await _dnsChanges.close();
    await _profileChanges.close();
  }

  @override
  Stream<RoutingPolicy> watch() => _replay(_policyChanges, () => _policy);

  @override
  Future<Result<RoutingPolicy, CommyFailure>> read() async =>
      Ok<RoutingPolicy, CommyFailure>(_policy);

  @override
  Future<Result<void, CommyFailure>> write(RoutingPolicy policy) async {
    _policy = policy;
    _policyChanges.add(policy);
    return const Ok<void, CommyFailure>(null);
  }

  @override
  Stream<DnsSettings> watchDns() => _replay(_dnsChanges, () => _dns);

  @override
  Future<Result<DnsSettings, CommyFailure>> readDns() async =>
      Ok<DnsSettings, CommyFailure>(_dns);

  @override
  Future<Result<void, CommyFailure>> writeDns(DnsSettings settings) async {
    _dns = settings;
    _dnsChanges.add(settings);
    return const Ok<void, CommyFailure>(null);
  }

  @override
  Stream<RoutingProfiles> watchProfiles() =>
      _replay(_profileChanges, () => _profiles);

  @override
  Future<Result<RoutingProfiles, CommyFailure>> readProfiles() async =>
      Ok<RoutingProfiles, CommyFailure>(_profiles);

  @override
  Future<Result<void, CommyFailure>> writeProfiles(
    RoutingProfiles profiles, {
    RoutingPolicy? live,
  }) async {
    _profiles = profiles;
    _profileChanges.add(profiles);
    if (live != null) {
      _policy = live;
      _policyChanges.add(live);
    }
    return const Ok<void, CommyFailure>(null);
  }
}

/// A clipboard that holds whatever the test put in it.
class FakeClipboard implements ClipboardPort {
  /// Creates the clipboard with [text] already in it.
  FakeClipboard([this.text]);

  /// What a read returns.
  String? text;

  @override
  Future<Result<String?, CommyFailure>> read() async =>
      Ok<String?, CommyFailure>(text);

  @override
  Future<Result<void, CommyFailure>> write(String value) async {
    text = value;
    return const Ok<void, CommyFailure>(null);
  }
}

/// Rule set files kept in a map instead of on disk.
///
/// Records every download so a test can assert the thing exception E-2 is
/// really about: that a request happened when the user pressed the button,
/// and at no other time.
class FakeRuleSetRepository implements RuleSetRepository {
  /// Creates the store, optionally pre-filled.
  FakeRuleSetRepository([List<RuleSet> initial = const <RuleSet>[]]) {
    for (final set in initial) {
      _sets[set.tag] = set;
    }
  }

  /// Where a real one would put the files.
  static const String path = '/tmp/commy/rule-sets';

  final Map<String, RuleSet> _sets = <String, RuleSet>{};
  final StreamController<List<RuleSet>> _changes =
      StreamController<List<RuleSet>>.broadcast();

  /// Every URL a download was asked for, in order.
  final List<Uri> requests = <Uri>[];

  /// Set to make every download fail.
  CommyFailure? failure;

  /// Holds the request until a test changes settings or the active rules.
  Future<void>? pendingDownload;

  /// Everything currently stored.
  List<RuleSet> get sets => List<RuleSet>.unmodifiable(_sets.values);

  /// Releases the broadcast controller.
  Future<void> dispose() => _changes.close();

  @override
  Stream<Result<List<RuleSet>, CommyFailure>> watch() =>
      _replay(_changes, () => sets).map(Ok<List<RuleSet>, CommyFailure>.new);

  @override
  Future<Result<List<RuleSet>, CommyFailure>> list() async =>
      Ok<List<RuleSet>, CommyFailure>(sets);

  @override
  Future<Result<String, CommyFailure>> directory() async =>
      const Ok<String, CommyFailure>(path);

  @override
  Future<Result<RuleSet, CommyFailure>> download({
    required String tag,
    required Uri from,
  }) async {
    requests.add(from);
    final pending = pendingDownload;
    if (pending != null) await pending;
    final refused = failure;
    if (refused != null) {
      return Err<RuleSet, CommyFailure>(refused);
    }
    final set = RuleSet(
      tag: tag,
      sizeBytes: 1024,
      updatedAt: DateTime.utc(2026, 8, 4, 12),
    );
    _sets[tag] = set;
    _changes.add(sets);
    return Ok<RuleSet, CommyFailure>(set);
  }

  @override
  Future<Result<void, CommyFailure>> delete(String tag) async {
    _sets.remove(tag);
    _changes.add(sets);
    return const Ok<void, CommyFailure>(null);
  }
}

/// A subscription server that answers from a field.
///
/// Records every request so a test can assert that the scheduler asked once,
/// or not at all, without waiting on a real socket.
class FakeSubscriptionFetcher implements SubscriptionFetcher {
  /// Creates the fetcher.
  FakeSubscriptionFetcher({this.body = '', this.failure});

  /// What the next fetch returns as the document.
  String body;

  /// The `commy-manifest` header the next answer carries, if any.
  String? manifest;

  /// Set to make every fetch fail.
  CommyFailure? failure;

  /// Failures for particular addresses only; the rest answer with [body].
  final Map<Uri, CommyFailure> failuresFor = <Uri, CommyFailure>{};

  /// Set to hold every fetch until it completes, so a test can look at a
  /// screen while a download is still in the air.
  Completer<void>? gate;

  /// The URLs asked for, in order.
  final List<Uri> requests = <Uri>[];

  /// The User-Agent each request went with, in order; `null` is the app's
  /// own.
  final List<String?> userAgents = <String?>[];

  /// How many times a document was asked for.
  int get callCount => requests.length;

  @override
  Future<Result<SubscriptionPayload, CommyFailure>> fetch(
    Uri url, {
    required bool throughTunnel,
    String? userAgent,
  }) async {
    requests.add(url);
    userAgents.add(userAgent);
    await gate?.future;
    final refused = failure ?? failuresFor[url];
    if (refused != null) {
      return Err<SubscriptionPayload, CommyFailure>(refused);
    }
    return Ok<SubscriptionPayload, CommyFailure>(
      SubscriptionPayload(body: body, manifest: manifest),
    );
  }
}

/// A stream that replays the current value to every new listener.
///
/// The real Drift streams do this, and a screen that only ever sees the
/// *next* write would sit on its skeleton forever.
/// Daily totals in memory. Remembers every sample it was handed.
class FakeTrafficHistoryRepository implements TrafficHistoryRepository {
  /// Creates the repository, seeded with [days].
  FakeTrafficHistoryRepository([List<TrafficDay> days = const <TrafficDay>[]]) {
    _days.addAll(days);
  }

  final List<TrafficDay> _days = <TrafficDay>[];
  final StreamController<List<TrafficDay>> _changes =
      StreamController<List<TrafficDay>>.broadcast();

  /// Every sample handed to [recordSample], in order.
  final List<TrafficSample> recorded = <TrafficSample>[];

  /// How many times the baseline was dropped.
  int resets = 0;

  /// How many times a batch was asked to be written.
  int flushes = 0;

  /// The stored days.
  List<TrafficDay> get days => List<TrafficDay>.unmodifiable(_days);

  /// Closes the change stream.
  Future<void> dispose() => _changes.close();

  @override
  Future<Result<void, CommyFailure>> recordSample(
    TrafficSample sample, {
    String scope = TrafficDay.allScope,
  }) async {
    recorded.add(sample);
    return const Ok<void, CommyFailure>(null);
  }

  @override
  void resetSession() => resets++;

  @override
  Future<Result<void, CommyFailure>> flush() async {
    flushes++;
    return const Ok<void, CommyFailure>(null);
  }

  @override
  Future<Result<List<TrafficDay>, CommyFailure>> readRange({
    required DateTime from,
    required DateTime to,
    String scope = TrafficDay.allScope,
  }) async =>
      Ok<List<TrafficDay>, CommyFailure>(_inRange(from, to, scope));

  @override
  Stream<List<TrafficDay>> watchRange({
    required DateTime from,
    required DateTime to,
    String scope = TrafficDay.allScope,
  }) =>
      _replay(_changes, () => _inRange(from, to, scope));

  @override
  Future<Result<void, CommyFailure>> clear() async {
    _days.clear();
    _changes.add(days);
    return const Ok<void, CommyFailure>(null);
  }

  List<TrafficDay> _inRange(DateTime from, DateTime to, String scope) {
    final start = DateTime(from.year, from.month, from.day);
    final end = DateTime(to.year, to.month, to.day);
    return <TrafficDay>[
      for (final day in _days)
        if (day.scope == scope &&
            !day.day.isBefore(start) &&
            !day.day.isAfter(end))
          day,
    ];
  }
}

Stream<T> _replay<T>(StreamController<T> controller, T Function() current) {
  return Stream<T>.multi((listener) {
    listener.add(current());
    final subscription = controller.stream.listen(
      listener.add,
      onError: listener.addError,
      onDone: listener.close,
    );
    listener.onCancel = subscription.cancel;
  });
}

/// A [LatencyProbe] that answers from a script and remembers who it was asked
/// about.
///
/// The real one opens a TCP connection or sends an echo. Nothing in a test
/// may.
class FakeLatencyProbe implements LatencyProbe {
  /// What every server answers with. `null` is "did not answer".
  Duration? answer = const Duration(milliseconds: 37);

  /// Every `host:port` the probe was asked to time, in order.
  final List<String> asked = <String>[];

  @override
  Future<Duration?> connectTime(
    String host,
    int port, {
    required Duration timeout,
  }) async {
    asked.add('$host:$port');
    return answer;
  }

  /// Every host an echo was sent to, in order.
  final List<String> echoed = <String>[];

  @override
  Future<Duration?> echoTime(String host, {required Duration timeout}) async {
    echoed.add(host);
    return answer;
  }
}

/// The system's file dialogs, answered from fields.
class FakeBackupFiles implements BackupFiles {
  /// What the next pick returns; null is "the user closed the dialog".
  Uint8List? toPick;

  /// Whether the next save goes through or is cancelled.
  bool saveAccepted = true;

  /// Every file saved, by name.
  final Map<String, Uint8List> saved = <String, Uint8List>{};

  @override
  Future<Result<bool, CommyFailure>> save({
    required String fileName,
    required Uint8List bytes,
    required String dialogTitle,
  }) async {
    if (saveAccepted) {
      saved[fileName] = bytes;
    }
    return Ok<bool, CommyFailure>(saveAccepted);
  }

  @override
  Future<Result<Uint8List?, CommyFailure>> pick() async =>
      Ok<Uint8List?, CommyFailure>(toPick);
}

/// A cipher with the real one's shape and none of its cost: a magic, the
/// password, the plaintext. Widget tests run under a fake clock, where the
/// real cipher's isolates would never finish.
class FakeBackupCipher implements BackupCipher {
  static final List<int> _magic = utf8.encode('COMMYBAK');

  @override
  Future<Result<Uint8List, CommyFailure>> seal(
    Uint8List plain,
    String password,
  ) async =>
      Ok<Uint8List, CommyFailure>(sealed(plain, password));

  @override
  Future<Result<Uint8List, CommyFailure>> open(
    Uint8List sealed,
    String password,
  ) async {
    final problem = inspect(sealed);
    if (problem != null) {
      return Err<Uint8List, CommyFailure>(BackupFailure(problem));
    }
    final prefix = <int>[..._magic, ...utf8.encode('$password|')];
    if (sealed.length < prefix.length || !_startsWith(sealed, prefix)) {
      return const Err<Uint8List, CommyFailure>(
        BackupFailure(BackupProblem.wrongPassword),
      );
    }
    return Ok<Uint8List, CommyFailure>(
      Uint8List.fromList(sealed.sublist(prefix.length)),
    );
  }

  @override
  BackupProblem? inspect(Uint8List sealed) =>
      _startsWith(sealed, _magic) ? null : BackupProblem.notABackup;

  /// What this cipher makes of [plain] under [password].
  static Uint8List sealed(Uint8List plain, String password) =>
      Uint8List.fromList(
        <int>[..._magic, ...utf8.encode('$password|'), ...plain],
      );

  static bool _startsWith(Uint8List bytes, List<int> prefix) {
    if (bytes.length < prefix.length) {
      return false;
    }
    for (var i = 0; i < prefix.length; i++) {
      if (bytes[i] != prefix[i]) {
        return false;
      }
    }
    return true;
  }
}

/// A library store that replaces what the fake repositories hold.
class FakeLibraryStore implements LibraryStore {
  /// Creates the store over the harness's repositories.
  FakeLibraryStore(this.nodes, this.subscriptions);

  /// Servers.
  final FakeNodeRepository nodes;

  /// Subscriptions.
  final FakeSubscriptionRepository subscriptions;

  @override
  Future<
      Result<
          ({
            List<Subscription> subscriptions,
            List<NodeGroup> groups,
            List<ProxyNode> nodes,
          }),
          CommyFailure>> readLibrary() async {
    return Ok<
        ({
          List<Subscription> subscriptions,
          List<NodeGroup> groups,
          List<ProxyNode> nodes,
        }),
        CommyFailure>(
      (
        subscriptions: subscriptions.items,
        groups: nodes.groups,
        nodes: nodes.nodes,
      ),
    );
  }

  @override
  Future<Result<void, CommyFailure>> replaceLibrary({
    required List<Subscription> subscriptions,
    required List<NodeGroup> groups,
    required List<ProxyNode> nodes,
  }) async {
    for (final node in this.nodes.nodes) {
      await this.nodes.deleteById(node.id);
    }
    for (final subscription in this.subscriptions.items) {
      await this.subscriptions.deleteById(subscription.id);
    }
    for (final group in this.nodes.groups) {
      await this.nodes.deleteGroup(group.id);
    }
    for (final subscription in subscriptions) {
      await this.subscriptions.upsert(subscription);
    }
    for (final group in groups) {
      await this.nodes.upsertGroup(group);
    }
    return this.nodes.upsertAll(nodes);
  }
}

/// A provider's meeting points, answered from a map, never from a socket.
class FakeRendezvousFetcher implements RendezvousFetcher {
  /// What each point serves; a point not here fails.
  final Map<Uri, String> served = <Uri, String>{};

  /// The points asked, in order.
  final List<Uri> visits = <Uri>[];

  @override
  Future<Result<String, CommyFailure>> fetch(Uri url) async {
    visits.add(url);
    final body = served[url];
    return body == null
        ? Err<String, CommyFailure>(
            SubscriptionUnreachableFailure(url: url, cause: 'no answer'),
          )
        : Ok<String, CommyFailure>(body);
  }
}
