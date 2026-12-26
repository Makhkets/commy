import 'package:commy_domain/src/core/json_map.dart';
import 'package:commy_domain/src/core/json_read.dart';
import 'package:commy_domain/src/entities/log_line.dart';
import 'package:commy_domain/src/entities/node_sort.dart';
import 'package:commy_domain/src/entities/ping_method.dart';
import 'package:commy_domain/src/entities/rule_set.dart';
import 'package:commy_domain/src/entities/service_endpoint.dart';

/// Theme preference. Deliberately not Flutter's `ThemeMode`: rule R5.
enum AppThemeMode {
  /// The default slate palette, independent of system brightness.
  slate,

  /// Follow the operating system.
  system,

  /// Always light.
  light,

  /// Always dark.
  dark,
}

/// The size of the interface's text, on top of the operating system's own
/// setting (docs/04-design-system.md §11). Three steps, as the design
/// protocol asks: some people want more on a screen, some want it larger,
/// and neither should have to change the whole phone for one app.
enum AppTextSize {
  /// A tenth smaller than the system's.
  small(0.9),

  /// As the system sets it.
  medium(1),

  /// Fifteen percent larger than the system's.
  large(1.15);

  const AppTextSize(this.factor);

  /// What the system's text scale is multiplied by.
  final double factor;
}

/// Which TUN stack the core uses.
enum TunStack {
  /// The operating system stack. Fastest, not available everywhere.
  system(wireName: 'system'),

  /// The userspace gVisor stack. Mandatory on iOS — see rule R7.
  gvisor(wireName: 'gvisor'),

  /// gVisor for TCP, system for UDP.
  mixed(wireName: 'mixed');

  const TunStack({required this.wireName});

  /// Value the sing-box core expects.
  final String wireName;
}

/// Everything the user can toggle that is not routing or DNS.
class AppSettings {
  /// Creates the settings.
  const AppSettings({
    this.themeMode = AppThemeMode.slate,
    this.textSize = AppTextSize.medium,
    this.reduceMotion = false,
    this.locale,
    this.autoConnect = false,
    this.autoSelect = false,
    this.startOnBoot = false,
    this.hideUnavailable = false,
    this.failover = false,
    this.sendDeviceId = true,
    this.nodeSort = NodeSort.panel,
    this.pingMethod = PingMethod.get,
    this.latencyProbeUrl = defaultLatencyProbeUrl,
    this.ipCheckUrl = '',
    this.ruleSetSource = defaultRuleSetSource,
    this.ruleSetUpdateDays = 0,
    this.logLevel = LogLevel.info,
    this.allowLan = false,
    this.mixedPort = defaultMixedPort,
    this.tunStack = TunStack.gvisor,
  });

  /// Restores the settings from the map produced by [toJson].
  factory AppSettings.fromJson(JsonMap json) {
    // Older backups that predate a preference have no key. A present but
    // unusable endpoint means checks must wait for the user to choose one.
    final probe = json.containsKey('latencyProbeUrl')
        ? ServiceEndpoint.latency.stored(json['latencyProbeUrl'])
        : defaultLatencyProbeUrl;
    final source = _ruleSetSourceOf(json);
    // A corrupt backup may fall back to a safe local port. It cannot grant
    // other devices access to a port the owner never selected.
    final port = json['mixedPort'];
    final validPort = port is int && isValidMixedPort(port);
    return AppSettings(
      themeMode: AppThemeMode.values.byName(
        JsonRead.stringOr(json, 'themeMode', orElse: 'slate'),
      ),
      // A size this build does not know — written by a newer one, or by
      // hand — is the system's size, not a failure to read the settings.
      textSize: AppTextSize.values
              .asNameMap()[JsonRead.stringOrNull(json, 'textSize')] ??
          AppTextSize.medium,
      reduceMotion: JsonRead.boolean(json, 'reduceMotion', orElse: false),
      locale: JsonRead.stringOrNull(json, 'locale'),
      autoConnect: JsonRead.boolean(json, 'autoConnect', orElse: false),
      autoSelect: probe.isNotEmpty &&
          JsonRead.boolean(json, 'autoSelect', orElse: false),
      startOnBoot: JsonRead.boolean(json, 'startOnBoot', orElse: false),
      hideUnavailable: JsonRead.boolean(
        json,
        'hideUnavailable',
        orElse: false,
      ),
      failover:
          probe.isNotEmpty && JsonRead.boolean(json, 'failover', orElse: false),
      sendDeviceId: JsonRead.boolean(json, 'sendDeviceId', orElse: true),
      nodeSort: NodeSort.values.byName(
        JsonRead.stringOr(json, 'nodeSort', orElse: 'panel'),
      ),
      pingMethod: PingMethod.fromName(
        JsonRead.stringOrNull(json, 'pingMethod'),
      ),
      latencyProbeUrl: probe,
      ipCheckUrl: ServiceEndpoint.ip.stored(json['ipCheckUrl']),
      ruleSetSource: source,
      ruleSetUpdateDays: source.isEmpty ? 0 : _updateDaysOf(json),
      logLevel: LogLevel.values.byName(
        JsonRead.stringOr(json, 'logLevel', orElse: 'info'),
      ),
      allowLan: validPort && JsonRead.boolean(json, 'allowLan', orElse: false),
      mixedPort: validPort ? port : defaultMixedPort,
      tunStack: TunStack.values.byName(
        JsonRead.stringOr(json, 'tunStack', orElse: 'gvisor'),
      ),
    );
  }

  /// Probe used by the latency test. Always goes *through* the proxy.
  static const String defaultLatencyProbeUrl =
      'http://cp.cloudflare.com/generate_204';

  /// Where the geoip and geosite rule sets are downloaded from.
  ///
  /// A template, not a URL: [ruleSetTagToken] is replaced with the tag being
  /// fetched. Exception E-2 requires the source to be the user's to change,
  /// their own mirror included, so this is a default rather than a constant —
  /// and nothing is ever fetched from it except on an explicit button press.
  ///
  /// [ruleSetKindToken] picks the repository: SagerNet publishes the geosite
  /// lists in `sing-geosite` and the geoip lists in `sing-geoip`, and a
  /// template that named one of them answered every `geoip:` rule with 404.
  static const String defaultRuleSetSource =
      'https://raw.githubusercontent.com/SagerNet/sing-{kind}/rule-set/'
      '{tag}.srs';

  /// The default before [ruleSetKindToken] existed, which could only ever
  /// serve geosite. A stored copy of it is read as [defaultRuleSetSource]:
  /// nobody chose it over the default, it was the default.
  static const String legacyRuleSetSource =
      'https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/'
      '{tag}.srs';

  /// The placeholder [ruleSetSource] substitutes the rule set tag into.
  static const String ruleSetTagToken = '{tag}';

  /// The placeholder [ruleSetSource] substitutes the kind of list into:
  /// `geoip` or `geosite`, the part of the tag before the first dash.
  static const String ruleSetKindToken = '{kind}';

  static String _ruleSetSourceOf(JsonMap json) {
    if (!json.containsKey('ruleSetSource')) return defaultRuleSetSource;
    final stored = json['ruleSetSource'];
    if (stored == legacyRuleSetSource) return defaultRuleSetSource;
    if (stored is! String ||
        !AppSettings(ruleSetSource: stored).isRuleSetSourceEnabled) {
      return '';
    }
    return stored.trim();
  }

  /// What [ruleSetUpdateDays] may be: off, daily, weekly, monthly.
  static const List<int> ruleSetUpdateChoices = <int>[0, 1, 7, 30];

  /// A stored interval, or off when it is not one of the choices — a value
  /// nobody offered is not a schedule anybody chose.
  static int _updateDaysOf(JsonMap json) {
    final days = JsonRead.integerOr(json, 'ruleSetUpdateDays', orElse: 0);
    return ruleSetUpdateChoices.contains(days) ? days : 0;
  }

  /// Local mixed (SOCKS + HTTP) inbound port.
  static const int defaultMixedPort = 2080;

  /// A specific TCP port, never an automatically allocated listener.
  static bool isValidMixedPort(int port) => port >= 1 && port <= 65535;

  /// The out-of-the-box settings.
  static const AppSettings defaults = AppSettings();

  /// Light, dark or follow the system.
  final AppThemeMode themeMode;

  /// The text size on top of the system's.
  final AppTextSize textSize;

  /// Whether the app keeps still: no springs, no travelling highlight, no
  /// press scale — only colour changes. On top of the system's own setting,
  /// which is honoured either way.
  final bool reduceMotion;

  /// BCP-47 language tag, or `null` to follow the system.
  final String? locale;

  // There is deliberately no `killSwitch` here.
  //
  // It used to exist, was written by a switch on the settings screen, and was
  // read by nothing: no builder put it in the configuration and no Kotlin
  // consulted it. That made it worse than a missing feature — it was a claim
  // about traffic being blocked, in the one part of the app whose job is to
  // be exact about what happens to traffic (docs/09-security-privacy.md).
  //
  // The guarantee itself belongs to the operating system. Android enforces
  // "Always-on VPN" + "Block connections without VPN" in the framework, so it
  // survives the app being killed, which is precisely the case an in-process
  // kill switch cannot cover. The settings screen now names that and offers to
  // open it. Old stored settings may still carry the key; `fromJson` ignores
  // what it does not read.

  /// Whether the app connects to the last used node on launch.
  final bool autoConnect;

  /// Whether the core picks the node instead of the user.
  ///
  /// Auto is a **group**, not a node: the core measures every member against
  /// [latencyProbeUrl] and keeps traffic on the quickest one
  /// (docs/05-ux-flows.md, scenario 4). It lives here rather than next to the
  /// selected node id because the two are different answers to the same
  /// question — the id says which server leads the list, this says whether the
  /// core is allowed to overrule it — and because the configuration builder
  /// reads the settings, not the selection.
  ///
  /// A group of one is not a choice, so the builder ignores this while there
  /// is a single stored node. The setting survives that: import a second
  /// server and Auto is on again, which is what the user asked for.
  final bool autoSelect;

  /// What happens when the device starts.
  ///
  /// On Android it is a reminder, not a start: a notification after the
  /// restart that connects when tapped. The tunnel cannot come up before the
  /// app does, because the generated core config is a secret that only the
  /// Dart side holds (rule R2). On a desktop it is the app starting with the
  /// operating system.
  final bool startOnBoot;

  /// Whether nodes that timed out are hidden from the list.
  ///
  /// Off by default: a timeout does not mean the server is gone, and hiding it
  /// silently is worse than showing it as unreachable.
  final bool hideUnavailable;

  /// Whether a server that stops answering is swapped for the fastest one
  /// that still does, without the user doing anything.
  ///
  /// For someone who picked a server by hand and wants it kept — until it
  /// dies. The Auto group does this all the time; this does it only when the
  /// chosen one fails, and says so. Off by default: moving someone's traffic
  /// to another server is a choice they make.
  final bool failover;

  /// Whether subscription requests carry the installation's identifier
  /// (HWID) and the name of the platform.
  ///
  /// On by default, which is the owner's decision of 2026-09-18 and what
  /// Happ and INCY do: a panel that limits devices answers a client without
  /// an identifier with a placeholder instead of servers, and a user who
  /// imported a subscription and got "App not supported" has no way to guess
  /// why. See `DeviceIdentity` for what the identifier is and is not.
  final bool sendDeviceId;

  /// How the servers inside each list are ordered.
  final NodeSort nodeSort;

  /// How servers are timed. See [PingMethod].
  final PingMethod pingMethod;

  /// URL the latency test requests through the proxy.
  ///
  /// Empty disables the test. The request only ever goes through the user's
  /// server — through the tunnel, or through a probe instance of the core
  /// when [pingMethod] is [PingMethod.get] and no tunnel is up — so it is not
  /// a rule R1 exception: the device talks to the host the user entered, and
  /// that host fetches the page.
  final String latencyProbeUrl;

  /// URL the external IP check requests. Empty by default, and it stays empty
  /// until the user fills it in.
  ///
  /// This is exception E-1 to rule R1: it fires only on an explicit button
  /// press, it goes through the tunnel, and its answer is not stored.
  final String ipCheckUrl;

  /// Template the geoip and geosite sets are downloaded from.
  ///
  /// This is exception E-2: it fires only on an explicit button press, the
  /// source is the user's to change, and the answer is cached on disk so
  /// nothing has a reason to fetch it again. See [defaultRuleSetSource].
  final String ruleSetSource;

  /// How often rule sets already on disk are fetched again, in days; 0 is
  /// never, and never is the default.
  ///
  /// Exceptions E-2 and E-3 allow a refresh on an interval the user sets
  /// (docs/09). Only a file the user downloaded once is refreshed — a timer
  /// never fetches a rule set for the first time — and the request goes to
  /// the same configurable [ruleSetSource] as the button.
  final int ruleSetUpdateDays;

  /// Minimum severity kept in the log.
  final LogLevel logLevel;

  /// Whether the local inbound listens on the LAN instead of loopback.
  final bool allowLan;

  /// Port of the local mixed inbound.
  final int mixedPort;

  /// TUN stack the core uses.
  final TunStack tunStack;

  /// Validated target shared by manual, diagnostic and automatic checks.
  Uri? get latencyEndpoint => ServiceEndpoint.latency.parse(latencyProbeUrl);

  /// Whether the latency test has an approved destination.
  bool get isLatencyProbeEnabled => latencyEndpoint != null;

  /// The user-selected HTTPS address for manual IP checks.
  Uri? get ipCheckEndpoint => ServiceEndpoint.ip.parse(ipCheckUrl);

  /// Whether the external IP check is configured.
  bool get isIpCheckEnabled => ipCheckUrl.isNotEmpty;

  /// Whether rule sets can be downloaded at all.
  ///
  /// An empty source is a deliberate setting, not a broken one: a user who
  /// wants no such request available clears the field, and the button that
  /// would make it goes away with it.
  bool get isRuleSetSourceEnabled => ruleSetUrl('geoip-ru') != null;

  /// Whether rule sets on disk are refreshed on their own.
  bool get isRuleSetAutoUpdateEnabled =>
      ruleSetUpdateDays > 0 &&
      ruleSetUpdateChoices.contains(ruleSetUpdateDays) &&
      isRuleSetSourceEnabled;

  static final _mirrorAddress = RegExp(
    r'^https?://(?:[^:/?#@\s\\]+|\[[0-9a-f:.]+\])(?::[0-9]{1,5})?(?:[/?][^#\s\\]*)?$',
    caseSensitive: false,
  );

  // Templates live in ordinary settings. Public formatting parameters are
  // useful on mirrors. Signed links and subscription paths belong elsewhere.
  static final _privateMirrorKey = RegExp(
    '^(?:.*[-_])?(?:access[-_]?token|api[-_]?key|token|key|password|pass|'
    r'auth|authorization|signature|secret|credential|uuid)$',
    caseSensitive: false,
  );
  static final _subscriptionPath = RegExp(
    '^(?:sub|subscribe|subscription|token|key|'
    r'[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12})$',
    caseSensitive: false,
  );

  /// Resolves [tag] only when both the tag and the configured source are valid.
  Uri? ruleSetUrl(String tag) {
    final template = ruleSetSource.trim();
    if (template.isEmpty || !RuleSet.isValidTag(tag)) {
      return null;
    }
    final dash = tag.indexOf('-');
    final kind = dash < 0 ? tag : tag.substring(0, dash);
    final address = template
        .replaceAll(ruleSetTagToken, tag)
        .replaceAll(ruleSetKindToken, kind);
    // Reject malformed ports before accessing Uri.port, which may throw.
    if (!_mirrorAddress.hasMatch(address)) return null;
    final uri = Uri.tryParse(address);
    if (uri == null ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.port < 1 ||
        uri.port > 65535) {
      return null;
    }
    try {
      if (uri.queryParameters.keys.any(_privateMirrorKey.hasMatch) ||
          uri.pathSegments.any(
            (part) => part != tag && _subscriptionPath.hasMatch(part),
          )) {
        return null;
      }
    } on FormatException {
      return null;
    }
    return uri;
  }

  /// Returns a copy with the given fields replaced.
  ///
  /// [locale] is the one nullable field; pass an empty string to clear it.
  AppSettings copyWith({
    AppThemeMode? themeMode,
    AppTextSize? textSize,
    bool? reduceMotion,
    String? locale,
    bool? autoConnect,
    bool? autoSelect,
    bool? startOnBoot,
    bool? hideUnavailable,
    bool? failover,
    bool? sendDeviceId,
    NodeSort? nodeSort,
    PingMethod? pingMethod,
    String? latencyProbeUrl,
    String? ipCheckUrl,
    String? ruleSetSource,
    int? ruleSetUpdateDays,
    LogLevel? logLevel,
    bool? allowLan,
    int? mixedPort,
    TunStack? tunStack,
  }) {
    final nextLocale = locale ?? this.locale;
    return AppSettings(
      themeMode: themeMode ?? this.themeMode,
      textSize: textSize ?? this.textSize,
      reduceMotion: reduceMotion ?? this.reduceMotion,
      locale: nextLocale != null && nextLocale.isEmpty ? null : nextLocale,
      autoConnect: autoConnect ?? this.autoConnect,
      autoSelect: autoSelect ?? this.autoSelect,
      startOnBoot: startOnBoot ?? this.startOnBoot,
      hideUnavailable: hideUnavailable ?? this.hideUnavailable,
      failover: failover ?? this.failover,
      sendDeviceId: sendDeviceId ?? this.sendDeviceId,
      nodeSort: nodeSort ?? this.nodeSort,
      pingMethod: pingMethod ?? this.pingMethod,
      latencyProbeUrl: latencyProbeUrl ?? this.latencyProbeUrl,
      ipCheckUrl: ipCheckUrl ?? this.ipCheckUrl,
      ruleSetSource: ruleSetSource ?? this.ruleSetSource,
      ruleSetUpdateDays: ruleSetUpdateDays ?? this.ruleSetUpdateDays,
      logLevel: logLevel ?? this.logLevel,
      allowLan: allowLan ?? this.allowLan,
      mixedPort: mixedPort ?? this.mixedPort,
      tunStack: tunStack ?? this.tunStack,
    );
  }

  /// Serialises the settings.
  JsonMap toJson() => <String, Object?>{
        'themeMode': themeMode.name,
        'textSize': textSize.name,
        'reduceMotion': reduceMotion,
        'locale': locale,
        'autoConnect': autoConnect,
        'autoSelect': autoSelect && isLatencyProbeEnabled,
        'startOnBoot': startOnBoot,
        'hideUnavailable': hideUnavailable,
        'failover': failover && isLatencyProbeEnabled,
        'sendDeviceId': sendDeviceId,
        'nodeSort': nodeSort.name,
        'pingMethod': pingMethod.name,
        'latencyProbeUrl': latencyEndpoint?.toString() ?? '',
        'ipCheckUrl': ipCheckEndpoint?.toString() ?? '',
        'ruleSetSource': isRuleSetSourceEnabled ? ruleSetSource.trim() : '',
        'ruleSetUpdateDays': isRuleSetAutoUpdateEnabled ? ruleSetUpdateDays : 0,
        'logLevel': logLevel.name,
        'allowLan': allowLan && isValidMixedPort(mixedPort),
        'mixedPort': isValidMixedPort(mixedPort) ? mixedPort : defaultMixedPort,
        'tunStack': tunStack.name,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AppSettings &&
          other.themeMode == themeMode &&
          other.textSize == textSize &&
          other.reduceMotion == reduceMotion &&
          other.locale == locale &&
          other.autoConnect == autoConnect &&
          other.autoSelect == autoSelect &&
          other.startOnBoot == startOnBoot &&
          other.hideUnavailable == hideUnavailable &&
          other.failover == failover &&
          other.sendDeviceId == sendDeviceId &&
          other.nodeSort == nodeSort &&
          other.pingMethod == pingMethod &&
          other.latencyProbeUrl == latencyProbeUrl &&
          other.ipCheckUrl == ipCheckUrl &&
          other.ruleSetSource == ruleSetSource &&
          other.ruleSetUpdateDays == ruleSetUpdateDays &&
          other.logLevel == logLevel &&
          other.allowLan == allowLan &&
          other.mixedPort == mixedPort &&
          other.tunStack == tunStack;

  @override
  int get hashCode => Object.hash(
        themeMode,
        textSize,
        reduceMotion,
        locale,
        autoConnect,
        autoSelect,
        startOnBoot,
        hideUnavailable,
        failover,
        sendDeviceId,
        nodeSort,
        pingMethod,
        latencyProbeUrl,
        ipCheckUrl,
        ruleSetSource,
        ruleSetUpdateDays,
        logLevel,
        allowLan,
        mixedPort,
        tunStack,
      );

  @override
  String toString() => 'AppSettings(${themeMode.name}, ${locale ?? 'system'}, '
      'tun: ${tunStack.name})';
}
