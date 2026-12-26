import 'dart:convert';
import 'dart:io';

import 'package:commy_config/commy_config.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:test/test.dart';

const _realityNode = ProxyNode(
  id: 'reality-1',
  name: 'NL-03',
  protocol: Protocol.vless,
  host: 'nl-03.example.net',
  port: 443,
  params: <String, Object?>{
    'uuid': '3d1f6a30-0b1c-4a2b-9f7e-8c5d4e3b2a10',
    'flow': 'xtls-rprx-vision',
    'type': 'tcp',
    'security': 'reality',
    'sni': 'www.microsoft.com',
    'fp': 'chrome',
    'pbk': 'xJ7bV3nQmR0cTfKzL2sYd8HqPwE1oUiA5gN6vB4rC9k',
    'sid': 'a1b2c3d4',
    'spx': '/',
  },
);

const _hysteriaNode = ProxyNode(
  id: 'hy2-1',
  name: 'Fast',
  protocol: Protocol.hysteria2,
  host: '203.0.113.10',
  port: 8443,
  params: <String, Object?>{
    'password': 's3cret',
    'sni': 'example.com',
    'obfs': 'salamander',
    'obfs-password': 'obf',
    'upMbps': 100,
    'downMbps': 500,
    'allowInsecure': true,
  },
);

Map<String, Object?> _golden(String name) {
  final raw = File('test/golden/$name.json').readAsStringSync();
  return jsonDecode(raw) as Map<String, Object?>;
}

CoreConfig _build(SingBoxBuildRequest request) {
  final result = const SingBoxConfigBuilder().build(request);
  final failure = result.failureOrNull;
  expect(failure, isNull, reason: '$failure');
  return result.valueOrNull!.config;
}

void main() {
  group('Local proxy port', () {
    for (final shared in [false, true]) {
      test('rejects invalid ports when listening (shared = $shared)', () {
        for (final port in [0, -1, 65536]) {
          final result = const SingBoxConfigBuilder().build(
            SingBoxBuildRequest(
              nodes: const [_realityNode],
              selectedNodeId: _realityNode.id,
              routing: RoutingPolicy.defaults,
              dns: DnsSettings.defaults,
              settings: AppSettings(
                mixedPort: port,
                allowLan: shared,
                ipCheckUrl: 'https://ip.example.test/',
              ),
              platform: ConfigPlatform.android,
              localProxyAuth: const LocalProxyAuth(password: 'test'),
            ),
          );
          expect(result.failureOrNull, isNotNull, reason: 'port = $port');
        }
      });
    }
  });

  group('SingBoxConfigBuilder golden', () {
    test('vless + reality on android matches the checked-in document', () {
      final config = _build(
        SingBoxBuildRequest.single(
          node: _realityNode,
          routing: RoutingPolicy.defaults,
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.android,
        ),
      );

      expect(config.document, _golden('vless_reality_android'));
    });

    test('hysteria2 + fakeip on windows matches the checked-in document', () {
      final config = _build(
        SingBoxBuildRequest.single(
          node: _hysteriaNode,
          routing: const RoutingPolicy(
            rules: <RoutingRule>[
              RoutingRule(
                id: 'r1',
                matcher: 'domain_suffix:ads.example',
                action: RuleAction.block,
              ),
              RoutingRule(
                id: 'r2',
                matcher: 'geoip:private',
                action: RuleAction.direct,
                sortIndex: 1,
              ),
              RoutingRule(
                id: 'r3',
                matcher: 'process_name:curl',
                action: RuleAction.direct,
                sortIndex: 2,
              ),
            ],
            bypassLan: false,
          ),
          dns: const DnsSettings(fakeIp: true),
          settings: const AppSettings(
            allowLan: true,
            logLevel: LogLevel.debug,
          ),
          platform: ConfigPlatform.windows,
          includeClashApi: true,
          clashApi: const ClashApiOptions(secret: 'testsecret'),
        ),
      );

      expect(config.document, _golden('hysteria2_fakeip_windows'));
    });

    test('the same input encodes byte for byte the same way twice', () {
      SingBoxBuildRequest request() => SingBoxBuildRequest.single(
            node: _realityNode,
            routing: RoutingPolicy.defaults,
            dns: DnsSettings.defaults,
            settings: AppSettings.defaults,
            platform: ConfigPlatform.android,
          );

      expect(_build(request()).encode(), _build(request()).encode());
    });
  });

  group('SingBoxConfigBuilder structure', () {
    test('always defines the selector group SwitchNodeUseCase points at', () {
      final config = _build(
        SingBoxBuildRequest.single(
          node: _realityNode,
          routing: RoutingPolicy.defaults,
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.android,
        ),
      );
      final outbounds = config.document['outbounds']! as List<Object?>;
      final selector = outbounds.firstWhere(
        (item) => (item! as Map<String, Object?>)['tag'] == 'proxy',
      )! as Map<String, Object?>;

      expect(SingBoxTags.proxyGroup, SwitchNodeUseCase.defaultGroupTag);
      expect(selector['type'], 'selector');
      expect(selector['default'], SingBoxTags.forNode(_realityNode));
    });

    test('puts wireguard in endpoints, not in outbounds', () {
      const node = ProxyNode(
        id: 'wg-1',
        name: 'WG',
        protocol: Protocol.wireguard,
        host: 'wg.example.com',
        port: 51820,
        params: <String, Object?>{
          'private_key': 'PK',
          'peerPublicKey': 'PEER',
          'localAddress': '10.0.0.2/32',
        },
      );
      final config = _build(
        SingBoxBuildRequest.single(
          node: node,
          routing: RoutingPolicy.defaults,
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.linux,
        ),
      );
      final endpoints = config.document['endpoints']! as List<Object?>;
      final endpoint = endpoints.single! as Map<String, Object?>;
      final outbounds = config.document['outbounds']! as List<Object?>;

      expect(endpoint['type'], 'wireguard');
      expect(endpoint['tag'], 'node-wg-1');
      expect(endpoint['address'], <String>['10.0.0.2/32']);
      expect(endpoint['peers']! as List<Object?>, hasLength(1));
      expect(
        outbounds.every(
          (item) => (item! as Map<String, Object?>)['type'] != 'wireguard',
        ),
        isTrue,
      );
    });

    test('never writes the removed inbound sniff field', () {
      final config = _build(
        SingBoxBuildRequest.single(
          node: _realityNode,
          routing: RoutingPolicy.defaults,
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.android,
        ),
      );
      final inbounds = config.document['inbounds']! as List<Object?>;
      final tun = inbounds.first! as Map<String, Object?>;
      final rules = (config.document['route']!
          as Map<String, Object?>)['rules']! as List<Object?>;

      expect(tun.containsKey('sniff'), isFalse);
      expect(tun.containsKey('inet4_address'), isFalse);
      expect(tun.containsKey('inet6_address'), isFalse);
      expect(
        (rules.first! as Map<String, Object?>)['action'],
        'sniff',
      );
    });

    test('always keeps our own package out of the tunnel on android', () {
      final config = _build(
        SingBoxBuildRequest.single(
          node: _realityNode,
          routing: const RoutingPolicy(
            perAppMode: PerAppMode.exclude,
            perAppPackages: <String>['com.example.other'],
          ),
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.android,
        ),
      );
      final inbounds = config.document['inbounds']! as List<Object?>;
      final tun = inbounds.first! as Map<String, Object?>;

      expect(
        tun['exclude_package'],
        <String>['dev.commy.app', 'com.example.other'],
      );
    });

    test('drops our own package from an include list', () {
      final config = _build(
        SingBoxBuildRequest.single(
          node: _realityNode,
          routing: const RoutingPolicy(
            perAppMode: PerAppMode.include,
            perAppPackages: <String>['dev.commy.app', 'com.example.browser'],
          ),
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.android,
        ),
      );
      final inbounds = config.document['inbounds']! as List<Object?>;
      final tun = inbounds.first! as Map<String, Object?>;

      expect(tun['include_package'], <String>['com.example.browser']);
    });

    test('pins the stack to gvisor on ios whatever the setting says', () {
      final config = _build(
        SingBoxBuildRequest.single(
          node: _realityNode,
          routing: RoutingPolicy.defaults,
          dns: DnsSettings.defaults,
          settings: const AppSettings(tunStack: TunStack.system),
          platform: ConfigPlatform.ios,
        ),
      );
      final inbounds = config.document['inbounds']! as List<Object?>;

      expect((inbounds.first! as Map<String, Object?>)['stack'], 'gvisor');
    });

    test('refuses to expose the clash api on mobile', () {
      final config = _build(
        SingBoxBuildRequest.single(
          node: _realityNode,
          routing: RoutingPolicy.defaults,
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.ios,
          includeClashApi: true,
          clashApi: const ClashApiOptions(secret: 'testsecret'),
        ),
      );
      final experimental =
          config.document['experimental']! as Map<String, Object?>;

      expect(experimental.containsKey('clash_api'), isFalse);
    });

    test('binds the clash api to loopback only', () {
      final config = _build(
        SingBoxBuildRequest.single(
          node: _realityNode,
          routing: RoutingPolicy.defaults,
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.macos,
          includeClashApi: true,
          clashApi: const ClashApiOptions(secret: 'testsecret', port: 19090),
        ),
      );
      final experimental =
          config.document['experimental']! as Map<String, Object?>;
      final api = experimental['clash_api']! as Map<String, Object?>;

      expect(api['external_controller'], '127.0.0.1:19090');
      expect(api['secret'], 'testsecret');
    });

    test('points final at direct when the mode is direct', () {
      final config = _build(
        SingBoxBuildRequest.single(
          node: _realityNode,
          routing: const RoutingPolicy(mode: RoutingMode.direct),
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.android,
        ),
      );
      final route = config.document['route']! as Map<String, Object?>;

      expect(route['final'], 'direct');
    });

    test('ignores the rule list in global mode', () {
      final config = _build(
        SingBoxBuildRequest.single(
          node: _realityNode,
          routing: const RoutingPolicy(
            mode: RoutingMode.global,
            rules: <RoutingRule>[
              RoutingRule(
                id: 'r1',
                matcher: 'domain_suffix:example.com',
                action: RuleAction.direct,
              ),
            ],
          ),
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.android,
        ),
      );
      final route = config.document['route']! as Map<String, Object?>;
      final rules = route['rules']! as List<Object?>;

      expect(route['final'], 'proxy');
      bool hasDomainRule(Object? item) =>
          (item! as Map<String, Object?>).containsKey('domain_suffix');

      expect(rules.any(hasDomainRule), isFalse);
    });

    test('adds a urltest group when auto is on and there is a choice', () {
      const second = ProxyNode(
        id: 'reality-2',
        name: 'NL-04',
        protocol: Protocol.vless,
        host: 'nl-04.example.net',
        port: 443,
        params: <String, Object?>{'uuid': 'u', 'security': 'none'},
      );
      final result = const SingBoxConfigBuilder().build(
        const SingBoxBuildRequest(
          nodes: <ProxyNode>[_realityNode, second],
          selectedNodeId: 'reality-1',
          routing: RoutingPolicy.defaults,
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.android,
          autoSelect: true,
        ),
      );
      final document = result.valueOrNull!.config.document;
      final outbounds = document['outbounds']! as List<Object?>;
      final tags = <Object?>[
        for (final item in outbounds) (item! as Map<String, Object?>)['tag'],
      ];
      final selector = outbounds.firstWhere(
        (item) => (item! as Map<String, Object?>)['tag'] == 'proxy',
      )! as Map<String, Object?>;

      expect(tags, contains('auto'));
      expect(selector['default'], 'auto');
      expect(
        selector['outbounds'],
        <String>['auto', 'node-reality-1', 'node-reality-2'],
      );
    });

    test('the chosen server leads the selector, the rest keep their order', () {
      ProxyNode node(String id) => ProxyNode(
            id: id,
            name: id,
            protocol: Protocol.vless,
            host: '$id.example.net',
            port: 443,
            params: const <String, Object?>{'uuid': 'u', 'security': 'none'},
          );
      final result = const SingBoxConfigBuilder().build(
        SingBoxBuildRequest(
          nodes: <ProxyNode>[node('a'), node('b'), node('c'), node('d')],
          selectedNodeId: 'c',
          routing: RoutingPolicy.defaults,
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.android,
        ),
      );
      final selector = (result.valueOrNull!.config.document['outbounds']!
              as List<Object?>)
          .cast<Map<String, Object?>>()
          .firstWhere((outbound) => outbound['tag'] == SingBoxTags.proxyGroup);

      // The core measures a group in this order, ten at a time, and "Check"
      // waits on the chosen server: last in a long list, its answer came
      // after the wait, and a working tunnel read as one with no way out.
      expect(
        selector['outbounds'],
        <String>['node-c', 'node-a', 'node-b', 'node-d'],
      );
      expect(selector['default'], 'node-c');
    });
  });

  group('the Auto group', () {
    test('a single node gets none, however loudly it is asked for', () {
      // A urltest group of one measures a server against itself and calls the
      // winner a choice. The app draws its own row off the same rule, so the
      // two can never disagree about whether the group is there.
      expect(
        SingBoxConfigBuilder.usesAutoGroup(
          autoSelect: true,
          nodeCount: 1,
          probe: AppSettings.defaults.latencyEndpoint,
        ),
        isFalse,
      );

      final result = const SingBoxConfigBuilder().build(
        const SingBoxBuildRequest(
          nodes: <ProxyNode>[_realityNode],
          selectedNodeId: 'reality-1',
          routing: RoutingPolicy.defaults,
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.android,
          autoSelect: true,
        ),
      );
      final outbounds =
          result.valueOrNull!.config.document['outbounds']! as List<Object?>;
      final selector = outbounds.firstWhere(
        (item) => (item! as Map<String, Object?>)['tag'] == 'proxy',
      )! as Map<String, Object?>;

      expect(
        <Object?>[
          for (final item in outbounds) (item! as Map<String, Object?>)['tag'],
        ],
        isNot(contains('auto')),
      );
      expect(selector['default'], 'node-reality-1');
    });

    test('the tag of a member reads back as the node it belongs to', () {
      // What the core answers with is a tag; what the screen shows is a
      // server. `nodeIdOf` is the only bridge between the two.
      expect(
        SingBoxTags.nodeIdOf(SingBoxTags.forNode(_realityNode)),
        'reality-1',
      );
      expect(SingBoxTags.nodeIdOf(SingBoxTags.autoGroup), isNull);
      expect(SingBoxTags.nodeIdOf(SingBoxTags.proxyGroup), isNull);
      expect(SingBoxTags.nodeIdOf('node-'), isNull);
    });
  });

  group('SingBoxConfigBuilder with a server it cannot express', () {
    // The app hands the builder every server it has stored, so that switching
    // does not mean reconnecting. Before this group existed, one malformed
    // entry anywhere in any subscription made `build` fail — and the user,
    // who had picked a perfectly good server, could connect to none at all.
    const noKey = ProxyNode(
      id: 'broken-reality',
      name: 'Broken',
      protocol: Protocol.vless,
      host: 'b.example',
      port: 443,
      params: <String, Object?>{
        'uuid': 'u',
        'security': 'reality',
        'sni': 's.example',
      },
    );
    const badPort = ProxyNode(
      id: 'bad-port',
      name: 'Port',
      protocol: Protocol.vless,
      host: 'c.example',
      port: 70000,
      params: <String, Object?>{'uuid': 'u'},
    );
    const notice = ProxyNode(
      id: 'notice',
      name: 'App not supported',
      protocol: Protocol.vless,
      host: '0.0.0.0',
      port: 1,
      params: <String, Object?>{'uuid': 'u'},
    );
    const badExtra = ProxyNode(
      id: 'bad-xhttp',
      name: 'Xhttp',
      protocol: Protocol.vless,
      host: 'd.example',
      port: 443,
      params: <String, Object?>{
        'uuid': 'u',
        'type': 'xhttp',
        'mode': 'stream-one',
        'extra': '{"uplinkHTTPMethod":"GET"}',
      },
    );

    SingBoxBuildRequest request(
      List<ProxyNode> nodes, {
      String selected = 'reality-1',
      bool autoSelect = false,
    }) =>
        SingBoxBuildRequest(
          nodes: nodes,
          selectedNodeId: selected,
          routing: RoutingPolicy.defaults,
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.android,
          autoSelect: autoSelect,
        );

    List<String> tagsOf(CoreConfig config) => <String>[
          for (final outbound in config.document['outbounds']! as List<Object?>)
            '${(outbound! as Map<String, Object?>)['tag']}',
        ];

    test('leaves it out, names it, and builds the rest', () {
      final result = const SingBoxConfigBuilder().build(
        request(<ProxyNode>[
          _realityNode,
          noKey,
          badPort,
          notice,
          badExtra,
          _hysteriaNode,
        ]),
      );
      final built = result.valueOrNull;

      expect(result.failureOrNull, isNull);
      expect(tagsOf(built!.config), <String>[
        SingBoxTags.forNode(_realityNode),
        SingBoxTags.forNode(_hysteriaNode),
        SingBoxTags.proxyGroup,
        SingBoxTags.direct,
      ]);
      // Not among the routing warnings: those are shown under a heading about
      // rules, on a screen about rules.
      expect(built.warnings, isEmpty);
      expect(
        built.leftOut.map((node) => node.nodeId),
        <String>['broken-reality', 'bad-port', 'notice', 'bad-xhttp'],
      );
      expect('${built.leftOut[0]}', allOf(contains('Broken'), contains('key')));
      expect('${built.leftOut[1]}', allOf(contains('Port'), contains('70000')));
      expect('${built.leftOut[2]}', contains('App not supported'));
      expect('${built.leftOut[3]}', allOf(contains('Xhttp'), contains('GET')));
    });

    test('does not offer the selector a member that was left out', () {
      final config = _build(request(<ProxyNode>[_realityNode, noKey]));
      final selector = (config.document['outbounds']! as List<Object?>)
          .cast<Map<String, Object?>>()
          .firstWhere((outbound) => outbound['tag'] == SingBoxTags.proxyGroup);

      expect(
        selector['outbounds'],
        <String>[SingBoxTags.forNode(_realityNode)],
      );
    });

    test('makes no Auto group out of the one server that is left', () {
      final config = _build(
        request(<ProxyNode>[_realityNode, noKey], autoSelect: true),
      );

      expect(tagsOf(config), isNot(contains(SingBoxTags.autoGroup)));
    });

    test('still refuses when it is the server the user asked for', () {
      // There the reason is the answer to "why does it not connect".
      final result = const SingBoxConfigBuilder().build(
        request(
          <ProxyNode>[_realityNode, noKey],
          selected: 'broken-reality',
        ),
      );
      final failure = result.failureOrNull;

      expect(failure, isA<ConfigInvalidFailure>());
      expect((failure! as ConfigInvalidFailure).detail, contains('public key'));
    });

    test('keeps the first of two servers that share an identifier', () {
      const twin = ProxyNode(
        id: 'reality-1',
        name: 'Twin',
        protocol: Protocol.vless,
        host: 'twin.example',
        port: 443,
        params: <String, Object?>{'uuid': 'u'},
      );
      final result = const SingBoxConfigBuilder().build(
        request(<ProxyNode>[_realityNode, twin]),
      );

      expect(result.failureOrNull, isNull);
      expect(result.valueOrNull!.leftOut.single.name, 'Twin');
    });
  });

  group('SingBoxConfigBuilder validation', () {
    test('refuses an empty node list', () {
      final result = const SingBoxConfigBuilder().build(
        const SingBoxBuildRequest(
          nodes: <ProxyNode>[],
          selectedNodeId: 'x',
          routing: RoutingPolicy.defaults,
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.android,
        ),
      );

      expect(result.failureOrNull, isA<ConfigInvalidFailure>());
    });

    test('refuses a selection that is not in the list', () {
      final result = const SingBoxConfigBuilder().build(
        const SingBoxBuildRequest(
          nodes: <ProxyNode>[_realityNode],
          selectedNodeId: 'somewhere-else',
          routing: RoutingPolicy.defaults,
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.android,
        ),
      );

      expect(result.failureOrNull, isA<ConfigInvalidFailure>());
    });

    test('refuses a node with an impossible port', () {
      const broken = ProxyNode(
        id: 'x',
        name: 'x',
        protocol: Protocol.vless,
        host: 'a.example',
        port: 70000,
        params: <String, Object?>{'uuid': 'u'},
      );
      final result = const SingBoxConfigBuilder().build(
        SingBoxBuildRequest.single(
          node: broken,
          routing: RoutingPolicy.defaults,
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.android,
        ),
      );

      expect(result.failureOrNull, isA<ConfigInvalidFailure>());
    });

    test('refuses a panel notice, however it got into the selection', () {
      // The app keeps these out of every list, so the user cannot pick one —
      // but a stored selection outlives the panel that changed its mind, and
      // `0.0.0.0` in an outbound is a tunnel that comes up and dials nowhere.
      const notice = ProxyNode(
        id: 'x',
        name: 'App not supported',
        protocol: Protocol.vless,
        host: '0.0.0.0',
        port: 1,
        params: <String, Object?>{'uuid': 'u'},
      );
      final result = const SingBoxConfigBuilder().build(
        SingBoxBuildRequest.single(
          node: notice,
          routing: RoutingPolicy.defaults,
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.android,
        ),
      );

      final failure = result.failureOrNull;
      expect(failure, isA<ConfigInvalidFailure>());
      // The message has to name the entry, because the user's question is
      // "which of my servers is this about".
      expect((failure! as ConfigInvalidFailure).detail, contains('App not'));
    });

    test('refuses a Reality node with no public key', () {
      const broken = ProxyNode(
        id: 'x',
        name: 'x',
        protocol: Protocol.vless,
        host: 'a.example',
        port: 443,
        params: <String, Object?>{
          'uuid': 'u',
          'security': 'reality',
          'sni': 's.example',
        },
      );
      final result = const SingBoxConfigBuilder().build(
        SingBoxBuildRequest.single(
          node: broken,
          routing: RoutingPolicy.defaults,
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.android,
        ),
      );

      expect(result.failureOrNull, isA<ConfigInvalidFailure>());
    });

    test('drops a geosite rule when the rule set is not on disk', () {
      final result = const SingBoxConfigBuilder().build(
        SingBoxBuildRequest.single(
          node: _realityNode,
          routing: const RoutingPolicy(
            rules: <RoutingRule>[
              RoutingRule(
                id: 'r1',
                matcher: 'geosite:ru',
                action: RuleAction.direct,
              ),
            ],
          ),
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.android,
        ),
      );
      final built = result.valueOrNull!;
      final route = built.config.document['route']! as Map<String, Object?>;

      expect(built.hasWarnings, isTrue);
      // A fact the app can word in the reader's language, not an English
      // sentence: the routing screen used to show this one verbatim.
      expect(built.warnings, <RoutingWarning>[
        const RoutingWarning(
          RoutingWarningKind.ruleSetsMissing,
          'geosite:ru',
          missing: <String>['geosite-ru'],
        ),
      ]);
      expect(route.containsKey('rule_set'), isFalse);
    });

    test('drops a rule the core could not read, and builds the rest', () {
      // The core parses every rule when it starts and refuses the whole
      // document over one it cannot: one typo stopped every server.
      final result = const SingBoxConfigBuilder().build(
        SingBoxBuildRequest.single(
          node: _realityNode,
          routing: const RoutingPolicy(
            rules: <RoutingRule>[
              RoutingRule(
                id: 'r1',
                matcher: 'regex:*.example.com',
                action: RuleAction.block,
              ),
              RoutingRule(
                id: 'r2',
                matcher: 'port_range:1000-2000',
                action: RuleAction.direct,
                sortIndex: 1,
              ),
            ],
          ),
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.android,
        ),
      );
      final built = result.valueOrNull!;
      final document = built.config.document;
      final route = document['route']! as Map<String, Object?>;
      final dns = document['dns']! as Map<String, Object?>;

      expect(built.warnings, <RoutingWarning>[
        const RoutingWarning(
          RoutingWarningKind.ruleNotApplicable,
          'regex:*.example.com',
        ),
      ]);
      expect((route['rules']! as List<Object?>).last, <String, Object?>{
        'port_range': <String>['1000:2000'],
        'outbound': 'direct',
      });
      expect(dns.containsKey('rules'), isFalse);
    });

    test('writes a local rule set when the file is on disk', () {
      final result = const SingBoxConfigBuilder().build(
        SingBoxBuildRequest.single(
          node: _realityNode,
          routing: const RoutingPolicy(
            rules: <RoutingRule>[
              RoutingRule(
                id: 'r1',
                matcher: 'geosite:ru',
                action: RuleAction.direct,
              ),
            ],
          ),
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.android,
          ruleSetDirectory: '/data/rulesets',
          availableRuleSets: const <String>{'geosite-ru'},
        ),
      );
      final built = result.valueOrNull!;
      final route = built.config.document['route']! as Map<String, Object?>;
      final ruleSets = route['rule_set']! as List<Object?>;

      expect(built.hasWarnings, isFalse);
      expect(
        ruleSets.single,
        <String, Object?>{
          'type': 'local',
          'tag': 'geosite-ru',
          'format': 'binary',
          'path': '/data/rulesets/geosite-ru.srs',
        },
      );
    });
  });

  group('ad blocking', () {
    const adsTag = 'geosite-category-ads-all';
    const reject = <String, Object?>{
      'rule_set': <String>[adsTag],
      'action': 'reject',
    };

    ConfigBuildResult build({Set<String> onDisk = const <String>{adsTag}}) {
      final result = const SingBoxConfigBuilder().build(
        SingBoxBuildRequest.single(
          node: _realityNode,
          routing: const RoutingPolicy(blockAds: true),
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.android,
          ruleSetDirectory: '/data/rulesets',
          availableRuleSets: onDisk,
        ),
      );
      expect(result.failureOrNull, isNull, reason: '${result.failureOrNull}');
      return result.valueOrNull!;
    }

    test('refuses the query and the connection from the one list', () {
      final built = build();
      final document = built.config.document;
      final dns = document['dns']! as Map<String, Object?>;
      final route = document['route']! as Map<String, Object?>;

      expect(built.hasWarnings, isFalse);
      expect((dns['rules']! as List<Object?>).first, reject);
      expect(route['rules'], contains(equals(reject)));
      expect(
        (route['rule_set']! as List<Object?>).single,
        <String, Object?>{
          'type': 'local',
          'tag': adsTag,
          'format': 'binary',
          'path': '/data/rulesets/$adsTag.srs',
        },
      );
    });

    test('says so once when the list is not on disk', () {
      final built = build(onDisk: const <String>{});
      final document = built.config.document;
      final route = document['route']! as Map<String, Object?>;

      expect(
        built.warnings.where(
          (warning) => warning.kind == RoutingWarningKind.adBlockListMissing,
        ),
        <RoutingWarning>[
          const RoutingWarning(RoutingWarningKind.adBlockListMissing, adsTag),
        ],
      );
      expect(
        (document['dns']! as Map<String, Object?>).containsKey('rules'),
        isFalse,
      );
      expect(route['rules'], isNot(contains(equals(reject))));
      expect(route.containsKey('rule_set'), isFalse);
    });

    test('asks the default source for a file it actually serves', () {
      // The switch is worth nothing if the list behind it cannot be
      // downloaded: the tag goes into the address template, and a tag the
      // mirror does not publish answers 404 forever.
      expect(
        AppSettings.defaults.ruleSetUrl(adsTag).toString(),
        'https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/'
        '$adsTag.srs',
      );
    });

    test('asks for a geoip list where SagerNet publishes geoip lists', () {
      // `sing-geosite` holds no geoip-*.srs: every `geoip:` rule used to be
      // a download that answered 404 and a rule that never applied.
      expect(
        AppSettings.defaults.ruleSetUrl('geoip-ru').toString(),
        'https://raw.githubusercontent.com/SagerNet/sing-geoip/rule-set/'
        'geoip-ru.srs',
      );
    });
  });

  group("the tunnel's own addresses", () {
    // The VPN's DNS server is 172.19.0.2, a private address. Android's DNS
    // over TLS probe to it on port 853 is not DNS the hijack sees, and the
    // LAN bypass dialled it on Wi-Fi: whatever answered there was handed
    // every app's queries, outside the tunnel.
    List<Object?> rulesOf(RoutingPolicy routing) {
      final config = _build(
        SingBoxBuildRequest.single(
          node: _realityNode,
          routing: routing,
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.android,
        ),
      );
      return (config.document['route']! as Map<String, Object?>)['rules']!
          as List<Object?>;
    }

    const refused = <String, Object?>{
      'ip_cidr': <String>['172.19.0.1/30', 'fdfe:dcba:9876::1/126'],
      'action': 'reject',
    };

    test('are refused after the DNS hijack and before the LAN bypass', () {
      final rules = rulesOf(RoutingPolicy.defaults);

      expect(rules.sublist(1, 5), <Object?>[
        <String, Object?>{'protocol': 'dns', 'action': 'hijack-dns'},
        <String, Object?>{
          'port': <int>[53],
          'action': 'hijack-dns',
        },
        refused,
        <String, Object?>{'ip_is_private': true, 'outbound': 'direct'},
      ]);
    });

    test('are refused whatever the LAN bypass and the mode', () {
      // Through the proxy the same address is the server's own network.
      for (final routing in <RoutingPolicy>[
        const RoutingPolicy(bypassLan: false),
        const RoutingPolicy(mode: RoutingMode.global),
        const RoutingPolicy(mode: RoutingMode.direct, bypassLan: false),
      ]) {
        expect(rulesOf(routing)[3], refused, reason: '$routing');
      }
    });

    test('are the prefixes the interface is given', () {
      final config = _build(
        SingBoxBuildRequest.single(
          node: _realityNode,
          routing: RoutingPolicy.defaults,
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.android,
        ),
      );
      final tun = (config.document['inbounds']! as List<Object?>).first!
          as Map<String, Object?>;

      expect(
        RouteSectionBuilder.ownAddressesReject['ip_cidr'],
        tun['address'],
      );
    });
  });

  group('FakeIP and rules that look at addresses', () {
    // A connection to a FakeIP address reaches the router as its name, with
    // no address. An `ip_cidr` or `geoip` rule matched nothing there:
    // `geoip:ru` -> Direct sent every such connection through the proxy.
    const resolve = <String, Object?>{
      'action': 'resolve',
      'server': 'dns-remote',
      'strategy': 'prefer_ipv4',
    };

    bool isResolve(Object? rule) =>
        rule is Map<String, Object?> && rule['action'] == 'resolve';

    RoutingRule rule(String matcher, RuleAction action, int index) =>
        RoutingRule(
          id: 'r$index',
          matcher: matcher,
          action: action,
          sortIndex: index,
        );

    List<Object?> rulesOf(
      List<RoutingRule> rules, {
      bool fakeIp = true,
      bool allowLan = false,
      DnsStrategy strategy = DnsStrategy.preferIpv4,
      Set<String> onDisk = const <String>{'geoip-ru'},
    }) {
      final config = _build(
        SingBoxBuildRequest.single(
          node: _realityNode,
          routing: RoutingPolicy(rules: rules),
          dns: DnsSettings(fakeIp: fakeIp, strategy: strategy),
          settings: AppSettings(allowLan: allowLan),
          platform: ConfigPlatform.android,
          ruleSetDirectory: '/data/rulesets',
          availableRuleSets: onDisk,
        ),
      );
      final route = config.document['route']! as Map<String, Object?>;
      return route['rules']! as List<Object?>;
    }

    test('resolves the name once, just ahead of the first of them', () {
      final rules = rulesOf(<RoutingRule>[
        rule('domain_suffix:example.org', RuleAction.proxy, 0),
        rule('geoip:ru', RuleAction.direct, 1),
        rule('ip_cidr:203.0.113.0/24', RuleAction.block, 2),
      ]);

      // A name rule ahead of it still decides without a lookup.
      expect(rules.sublist(rules.length - 4), <Object?>[
        <String, Object?>{
          'domain_suffix': <String>['example.org'],
          'outbound': 'proxy',
        },
        resolve,
        <String, Object?>{
          'rule_set': <String>['geoip-ru'],
          'outbound': 'direct',
        },
        <String, Object?>{
          'ip_cidr': <String>['203.0.113.0/24'],
          'action': 'reject',
        },
      ]);
    });

    test('resolves nothing without FakeIP, or with no such rule', () {
      final addressRules = <RoutingRule>[
        rule('geoip:ru', RuleAction.direct, 0),
        rule('ip_cidr:203.0.113.0/24', RuleAction.block, 1),
      ];
      final nameRules = <RoutingRule>[
        rule('domain_suffix:example.org', RuleAction.direct, 0),
        rule('geosite:ru', RuleAction.direct, 1),
        rule('port:443', RuleAction.proxy, 2),
      ];

      expect(rulesOf(addressRules, fakeIp: false).where(isResolve), isEmpty);
      expect(
        rulesOf(nameRules, onDisk: const <String>{'geosite-ru'})
            .where(isResolve),
        isEmpty,
      );
    });

    test('resolves for a device on the LAN, FakeIP or not', () {
      // An HTTP CONNECT or SOCKS client of the local proxy sends a name, not
      // an address: with FakeIP off, `geoip:ru` -> Direct sent a laptop's
      // ya.ru through the proxy, and `geoip:xx` -> Block blocked nothing.
      final rules = rulesOf(
        <RoutingRule>[
          rule('domain_suffix:example.org', RuleAction.proxy, 0),
          rule('geoip:ru', RuleAction.direct, 1),
        ],
        fakeIp: false,
        allowLan: true,
      );

      expect(rules.sublist(rules.length - 3), <Object?>[
        <String, Object?>{
          'domain_suffix': <String>['example.org'],
          'outbound': 'proxy',
        },
        resolve,
        <String, Object?>{
          'rule_set': <String>['geoip-ru'],
          'outbound': 'direct',
        },
      ]);
      expect(
        rulesOf(
          <RoutingRule>[rule('geoip:ru', RuleAction.direct, 0)],
          allowLan: true,
        ).where(isResolve),
        hasLength(1),
      );
    });

    test('resolves nothing for the private ranges, like the LAN bypass', () {
      // A private address is dialled as an address, which FakeIP leaves
      // alone; resolving every name for it would spend what FakeIP is for.
      final rules = rulesOf(<RoutingRule>[
        rule('geoip:private', RuleAction.direct, 0),
      ]);

      expect(rules.where(isResolve), isEmpty);
    });

    test('counts only a rule that is written, not one that was left out', () {
      final rules = rulesOf(
        <RoutingRule>[
          rule('geoip:ru', RuleAction.direct, 0),
          rule('domain_suffix:example.org', RuleAction.proxy, 1),
          rule('ip_cidr:203.0.113.0/24', RuleAction.block, 2),
        ],
        onDisk: const <String>{},
      );

      expect(rules.sublist(rules.length - 2), <Object?>[
        resolve,
        <String, Object?>{
          'ip_cidr': <String>['203.0.113.0/24'],
          'action': 'reject',
        },
      ]);
    });

    test('asks for the A record first, unless the user chose IPv6 only', () {
      // Past the lookup the core dials the proxy by the first address, and
      // VLESS, VMess and Trojan report success before the server has reached
      // it. With the user's "prefer IPv6" inherited, the AAAA address came
      // first and every dual-stack site failed on a server without IPv6.
      Object? strategyFor(DnsStrategy chosen) => rulesOf(
            <RoutingRule>[rule('geoip:ru', RuleAction.direct, 0)],
            strategy: chosen,
          ).where(isResolve).cast<Map<String, Object?>>().single['strategy'];

      expect(strategyFor(DnsStrategy.preferIpv6), 'prefer_ipv4');
      expect(strategyFor(DnsStrategy.preferIpv4), 'prefer_ipv4');
      expect(strategyFor(DnsStrategy.ipv4Only), 'prefer_ipv4');
      expect(strategyFor(DnsStrategy.ipv6Only), 'ipv6_only');
    });

    test('leaves the DNS section with the strategy the user chose', () {
      final config = _build(
        SingBoxBuildRequest.single(
          node: _realityNode,
          routing: RoutingPolicy(
            rules: <RoutingRule>[rule('geoip:ru', RuleAction.direct, 0)],
          ),
          dns: const DnsSettings(
            fakeIp: true,
            strategy: DnsStrategy.preferIpv6,
          ),
          settings: AppSettings.defaults,
          platform: ConfigPlatform.android,
          ruleSetDirectory: '/data/rulesets',
          availableRuleSets: const <String>{'geoip-ru'},
        ),
      );

      final dns = config.document['dns']! as Map<String, Object?>;
      expect(dns['strategy'], 'prefer_ipv6');
    });
  });
}
