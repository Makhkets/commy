import 'dart:convert';

import 'package:commy_config/commy_config.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:test/test.dart';

/// A REALITY public key the core can decode: 32 bytes, URL-safe base64.
const _realityKey = 'xJ7bV3nQmR0cTfKzL2sYd8HqPwE1oUiA5gN6vB4rC9k';

const _plainList = '''
vless://uuid@nl.example.com:443?security=tls&sni=nl.example.com#NL
trojan://pw@de.example.com:443#DE
hysteria2://pw@fi.example.com:8443#FI
''';

const _clashDocument = '''
port: 7890
mode: rule
proxies:
  - name: "NL Reality"
    type: vless
    server: nl.example.com
    port: 443
    uuid: the-uuid
    flow: xtls-rprx-vision
    tls: true
    servername: www.microsoft.com
    client-fingerprint: chrome
    reality-opts:
      public-key: PUBKEY
      short-id: ab12
    network: tcp
  - name: "DE WS"
    type: trojan
    server: de.example.com
    port: 443
    password: pw
    network: ws
    ws-opts: { path: /ray, headers: { Host: cdn.example.com } }
  - name: "broken"
    type: ssr
    server: old.example.com
    port: 443
proxy-groups:
  - name: PROXY
    type: select
    proxies: [ "NL Reality", "DE WS" ]
''';

void main() {
  final reader = SubscriptionBodyReader();

  group('SubscriptionBodyReader format detection', () {
    test('reads a plain list of links', () {
      final outcome = reader.read(_plainList);

      expect(outcome.nodes, hasLength(3));
      expect(
        outcome.nodes.map((node) => node.name),
        <String>['NL', 'DE', 'FI'],
      );
      expect(outcome.failures, isEmpty);
    });

    test('reads the same list wrapped in standard base64', () {
      final outcome = reader.read(LenientBase64.encode(_plainList));

      expect(outcome.nodes, hasLength(3));
    });

    test('reads the same list wrapped in url-safe base64 without padding', () {
      final outcome = reader.read(LenientBase64.encodeUrlSafe(_plainList));

      expect(outcome.nodes, hasLength(3));
    });

    test('reads base64 broken across lines', () {
      final wrapped = LenientBase64.encode(_plainList)
          .replaceAllMapped(RegExp('.{60}'), (match) => '${match[0]}\n');
      final outcome = reader.read(wrapped);

      expect(outcome.nodes, hasLength(3));
    });

    test('unwraps base64 nested twice', () {
      final outcome = reader.read(
        LenientBase64.encode(LenientBase64.encode(_plainList)),
      );

      expect(outcome.nodes, hasLength(3));
    });

    test('reads a Clash document and explains the entry it dropped', () {
      final outcome = reader.read(_clashDocument);

      expect(outcome.nodes, hasLength(2));
      expect(outcome.nodes.first.name, 'NL Reality');
      expect(outcome.nodes.first.param(ParamKeys.publicKey), 'PUBKEY');
      expect(outcome.nodes.last.param(ParamKeys.path), '/ray');
      expect(outcome.failures, hasLength(1));
      expect(outcome.failures.single.reason, contains('ssr'));
      expect(outcome.failures.single.kind, ImportFailureKind.unsupported);
      expect(outcome.failures.single.subject, 'ssr');
    });

    test('reads a sing-box configuration through its outbounds', () {
      final document = jsonEncode(<String, Object?>{
        'outbounds': <Map<String, Object?>>[
          <String, Object?>{
            'type': 'vless',
            'tag': 'NL',
            'server': 'nl.example.com',
            'server_port': 443,
            'uuid': 'the-uuid',
          },
          <String, Object?>{'type': 'direct', 'tag': 'direct'},
          <String, Object?>{
            'type': 'selector',
            'tag': 'proxy',
            'outbounds': <String>['NL'],
          },
        ],
      });
      final outcome = reader.read(document);

      expect(outcome.nodes, hasLength(1));
      expect(outcome.nodes.single.name, 'NL');
    });

    test('reads WireGuard out of the endpoints of a sing-box 1.11 config', () {
      // A WARP profile: the server is an endpoint, the outbounds are plumbing.
      final wireguard = <String, Object?>{
        'type': 'wireguard',
        'tag': 'WARP',
        'address': <String>['172.16.0.2/32'],
        'private_key': 'PK',
        'peers': <Map<String, Object?>>[
          <String, Object?>{
            'address': 'engage.example.com',
            'port': 2408,
            'public_key': 'PEER',
          },
        ],
      };
      final warp = reader.read(
        jsonEncode(<String, Object?>{
          'endpoints': <Map<String, Object?>>[wireguard],
          'outbounds': <Map<String, Object?>>[
            <String, Object?>{'type': 'direct', 'tag': 'direct'},
          ],
        }),
      );

      expect(warp.failures, isEmpty);
      expect(warp.nodes, hasLength(1));
      expect(warp.nodes.single.protocol, Protocol.wireguard);
      expect(warp.nodes.single.name, 'WARP');

      final mixed = reader.read(
        jsonEncode(<String, Object?>{
          'endpoints': <Map<String, Object?>>[
            wireguard,
            <String, Object?>{'type': 'tailscale', 'tag': 'ts'},
          ],
          'outbounds': <Map<String, Object?>>[
            <String, Object?>{
              'type': 'vless',
              'tag': 'NL',
              'server': 'nl.example.com',
              'server_port': 443,
              'uuid': 'the-uuid',
            },
          ],
        }),
      );

      expect(mixed.failures, isEmpty);
      expect(
        mixed.nodes.map((node) => node.protocol),
        <Protocol>[Protocol.vless, Protocol.wireguard],
      );
    });

    test('reads a bare JSON array of node objects', () {
      final document = jsonEncode(<Map<String, Object?>>[
        <String, Object?>{
          'type': 'trojan',
          'tag': 'One',
          'server': 'a.example',
          'server_port': 443,
          'password': 'pw',
        },
      ]);
      final outcome = reader.read(document);

      expect(outcome.nodes, hasLength(1));
      expect(outcome.nodes.single.protocol, Protocol.trojan);
    });

    test('reads a JSON array that holds plain links', () {
      final outcome = reader.read(
        jsonEncode(<String>['vless://uuid@a.example:443#One']),
      );

      expect(outcome.nodes, hasLength(1));
      expect(outcome.nodes.single.name, 'One');
    });

    test('reads a Clash document rendered as JSON', () {
      final document = jsonEncode(<String, Object?>{
        'proxies': <Map<String, Object?>>[
          <String, Object?>{
            'name': 'SS',
            'type': 'ss',
            'server': 'ss.example.com',
            'port': 8388,
            'cipher': 'aes-256-gcm',
            'password': 'pw',
          },
        ],
      });
      final outcome = reader.read(document);

      expect(outcome.nodes.single.protocol, Protocol.shadowsocks);
    });
  });

  group('SubscriptionBodyReader with XHTTP servers', () {
    // What a Remnawave panel serves for a host whose inbound is XHTTP: a
    // base64 list, empty `host=` and `headerType=`, and an `extra` that mixes
    // what a client reads with what only the server does. Every one of these
    // was refused until the core learned the transport.
    const extra = '{"xmux":{"maxConcurrency":"16-32","hMaxRequestTimes":'
        '"600-900","hMaxReusableSecs":"1800-3000"},"headers":{},'
        '"noGRPCHeader":false,"xPaddingBytes":"100-1000",'
        '"scMaxEachPostBytes":1000000,"scMinPostsIntervalMs":30,'
        '"scStreamUpServerSecs":"20-80","noSSEHeader":false}';
    final realityOverXhttp =
        'vless://11111111-2222-3333-4444-555555555555@nl.example.com:443'
        '?security=reality&type=xhttp&headerType=&path=%2Fapi%2Fv2&host='
        '&mode=auto&extra=${Uri.encodeComponent(extra)}'
        '&sni=www.example.org&fp=chrome&pbk=$_realityKey&sid=ab12'
        '#%F0%9F%87%B3%F0%9F%87%B1%20NL%20XHTTP';
    const behindCdn =
        'vless://11111111-2222-3333-4444-555555555555@cdn.example.com:443'
        '?security=tls&type=xhttp&path=%2Fcdn&host=front.example.com'
        '&mode=packet-up&alpn=h2&sni=front.example.com&fp=chrome#CDN';
    const vision =
        'vless://11111111-2222-3333-4444-555555555555@de.example.com:443'
        '?security=reality&type=tcp&flow=xtls-rprx-vision&sni=www.example.org'
        '&fp=chrome&pbk=$_realityKey&sid=ab12#DE%20Vision';
    final list = <String>[realityOverXhttp, behindCdn, vision].join('\n');

    test('imports every entry of a base64 list, XHTTP ones included', () {
      final outcome =
          SubscriptionBodyReader().read(base64.encode(utf8.encode(list)));

      expect(outcome.failures, isEmpty);
      expect(outcome.nodes, hasLength(3));
      expect(
        outcome.nodes.map((node) => node.param(ParamKeys.transport)),
        <String>['xhttp', 'xhttp', 'tcp'],
      );
    });

    test('builds a document the core accepts out of all of them', () {
      final nodes = SubscriptionBodyReader().read(list).nodes;
      final result = const SingBoxConfigBuilder().build(
        SingBoxBuildRequest(
          nodes: nodes,
          selectedNodeId: nodes.first.id,
          routing: RoutingPolicy.defaults,
          dns: DnsSettings.defaults,
          settings: AppSettings.defaults,
          platform: ConfigPlatform.android,
        ),
      );
      final built = result.valueOrNull;

      expect(result.failureOrNull, isNull);
      expect(built!.leftOut, isEmpty);
      final outbounds = (built.config.document['outbounds']! as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(outbounds[0]['transport'], <String, Object?>{
        'type': 'xhttp',
        'path': '/api/v2',
        'x_padding_bytes': '100-1000',
        'sc_max_each_post_bytes': 1000000,
        'sc_min_posts_interval_ms': 30,
        'xmux': <String, Object?>{
          'max_concurrency': '16-32',
          'h_max_request_times': '600-900',
          'h_max_reusable_secs': '1800-3000',
        },
      });
      expect(outbounds[1]['transport'], <String, Object?>{
        'type': 'xhttp',
        'mode': 'packet-up',
        'host': 'front.example.com',
        'path': '/cdn',
      });
      expect(outbounds[2].containsKey('transport'), isFalse);
    });
  });

  group('SubscriptionBodyReader with Xray JSON subscriptions', () {
    // What Marzban's `v2ray-json`, Remnawave's XRAY_JSON and 3x-ui's JSON
    // subscription serve: an array of whole Xray configurations, one per
    // server, each tagging its server `proxy` and naming itself in remarks.
    Map<String, Object?> vless(String tag, String host) => <String, Object?>{
          'tag': tag,
          'protocol': 'vless',
          'settings': <String, Object?>{
            'vnext': <Map<String, Object?>>[
              <String, Object?>{
                'address': host,
                'port': 443,
                'users': <Map<String, Object?>>[
                  <String, Object?>{
                    'id': '11111111-2222-3333-4444-555555555555',
                    'flow': 'xtls-rprx-vision',
                    'encryption': 'none',
                  },
                ],
              },
            ],
          },
          'streamSettings': <String, Object?>{
            'network': 'tcp',
            'security': 'reality',
            'realitySettings': <String, Object?>{
              'publicKey': _realityKey,
              'shortId': 'ab12',
              'serverName': 'www.example.org',
              'fingerprint': 'chrome',
            },
          },
        };

    Map<String, Object?> config(
      String remarks,
      List<Map<String, Object?>> servers,
    ) =>
        <String, Object?>{
          'remarks': remarks,
          'log': <String, Object?>{'loglevel': 'warning'},
          'inbounds': <Map<String, Object?>>[
            <String, Object?>{
              'tag': 'socks',
              'port': 10808,
              'protocol': 'socks',
              'listen': '127.0.0.1',
            },
          ],
          'outbounds': <Map<String, Object?>>[
            ...servers,
            <String, Object?>{'tag': 'direct', 'protocol': 'freedom'},
            <String, Object?>{'tag': 'block', 'protocol': 'blackhole'},
          ],
          'routing': <String, Object?>{'domainStrategy': 'AsIs'},
        };

    test('a large document array keeps panel order and offsets for loose links',
        () {
      const count = 1000;
      final body = jsonEncode(<Object>[
        for (var i = 0; i < count; i++)
          config('Server $i', [vless('proxy', 'n$i.example.test')]),
        'trojan://pw@last.example.test:443#Footer',
      ]);
      final result = reader.read(body, subscriptionId: 'owner', startIndex: 7);
      expect(result.failures, isEmpty);
      expect(result.nodes, hasLength(count + 1));
      for (var i = 0; i < count; i++) {
        expect(result.nodes[i].name, 'Server $i');
        expect(result.nodes[i].sortIndex, 7 + i);
        expect(result.nodes[i].subscriptionId, 'owner');
      }
      expect(result.nodes.last.name, 'Footer');
      expect(result.nodes.last.sortIndex, count + 7);
    });

    test('flags Xray balancing once without counting a skipped server', () {
      final document = config('Pool', [
        vless('edge-1', 'west.example.test'),
        vless('edge-2', 'east.example.test'),
      ]);
      expect(reader.read(jsonEncode(document)).hasXrayBalancers, isFalse);
      final routing = <String, Object?>{'balancers': <Object>[]};
      document['routing'] = routing;
      expect(reader.read(jsonEncode(document)).hasXrayBalancers, isFalse);
      routing['balancers'] = [
        {
          'tag': 'pool',
          'selector': ['edge-'],
          'strategy': {'type': 'roundRobin'},
        },
      ];
      document['observatory'] = {'probeURL': 'https://ignored.example.test/'};
      final mixed = jsonEncode([
        document,
        config('Other', [vless('single', 'other.example.test')]),
      ]);
      final result = reader.read(base64.encode(utf8.encode(mixed)));
      expect(result.hasXrayBalancers, isTrue);
      expect(result.nodes, hasLength(3));
      expect(result.hasFailures, isFalse);
      for (final node in result.nodes) {
        expect(node.params.toString(), isNot(contains('ignored.example.test')));
      }
      document.remove('remarks');
      expect(reader.read(jsonEncode(document)).hasXrayBalancers, isTrue);
      document['outbounds'] = <Object>[];
      expect(reader.read(jsonEncode(document)).hasXrayBalancers, isFalse);
    });

    test('reads every configuration of the array, named by its remarks', () {
      final outcome = reader.read(
        jsonEncode(<Map<String, Object?>>[
          config('🇩🇪 DE', <Map<String, Object?>>[
            vless('proxy', 'de.example.com'),
          ]),
          config('🇳🇱 NL', <Map<String, Object?>>[
            vless('proxy', 'nl.example.com'),
          ]),
        ]),
        subscriptionId: 'sub',
        startIndex: 5,
      );

      expect(outcome.failures, isEmpty);
      expect(outcome.nodes.map((node) => node.name), <String>[
        '🇩🇪 DE',
        '🇳🇱 NL',
      ]);
      expect(outcome.nodes.map((node) => node.host), <String>[
        'de.example.com',
        'nl.example.com',
      ]);
      expect(outcome.nodes.map((node) => node.sortIndex), <int>[5, 6]);
      expect(outcome.nodes.first.subscriptionId, 'sub');
      expect(outcome.nodes.first.param(ParamKeys.security), 'reality');
    });

    test('names a single configuration by its remarks, not by "proxy"', () {
      final outcome = reader.read(
        jsonEncode(
          config('NL 1', <Map<String, Object?>>[
            vless('proxy', 'nl.example.com'),
          ]),
        ),
      );

      expect(outcome.nodes.single.name, 'NL 1');
    });

    test('keeps the servers of one configuration apart by their tags', () {
      final outcome = reader.read(
        jsonEncode(<Map<String, Object?>>[
          config('Balancer', <Map<String, Object?>>[
            vless('proxy-1', 'a.example.com'),
            vless('proxy-2', 'b.example.com'),
          ]),
        ]),
      );

      expect(outcome.nodes.map((node) => node.name), <String>[
        'Balancer proxy-1',
        'Balancer proxy-2',
      ]);
    });

    test('reads configurations, bare nodes and links side by side, in order',
        () {
      final outcome = reader.read(
        jsonEncode(<Object?>[
          config('Xray', <Map<String, Object?>>[
            vless('proxy', 'x.example.com'),
          ]),
          <String, Object?>{
            'type': 'trojan',
            'tag': 'Bare',
            'server': 't.example.com',
            'server_port': 443,
            'password': 'pw',
          },
          'vless://uuid@l.example.com:443#Link',
        ]),
      );

      expect(outcome.failures, isEmpty);
      expect(outcome.nodes.map((node) => node.name), <String>[
        'Xray',
        'Bare',
        'Link',
      ]);
      expect(outcome.nodes.map((node) => node.sortIndex), <int>[0, 1, 2]);
    });

    test('reports a configuration it cannot carry without losing the rest', () {
      final outcome = reader.read(
        jsonEncode(<Map<String, Object?>>[
          config('Good', <Map<String, Object?>>[
            vless('proxy', 'good.example.com'),
          ]),
          config('Bad', <Map<String, Object?>>[
            <String, Object?>{
              'tag': 'proxy',
              'protocol': 'vless',
              'settings': <String, Object?>{
                'vnext': <Map<String, Object?>>[
                  <String, Object?>{'address': 'bad.example.com', 'port': 443},
                ],
              },
              'streamSettings': <String, Object?>{'network': 'kcp'},
            },
          ]),
        ]),
      );

      expect(outcome.nodes.single.name, 'Good');
      expect(outcome.failures.single.reason, contains('kcp'));
      // Named after the server, not after the tag every template uses — and
      // renaming it keeps what the app words it from.
      expect(outcome.failures.single.rawLine, 'Bad');
      expect(outcome.failures.single.kind, ImportFailureKind.unsupported);
      expect(outcome.failures.single.subject, 'kcp');
    });
  });

  group('SubscriptionBodyReader edges', () {
    test('an empty body is a failure, not a crash', () {
      final outcome = reader.read('   ');

      expect(outcome.nodes, isEmpty);
      expect(outcome.failures.single.reason, 'The body is empty');
      expect(outcome.failures.single.kind, ImportFailureKind.emptyBody);
    });

    test('an unrecognisable body says so', () {
      final outcome = reader.read('the quick brown fox');

      expect(outcome.nodes, isEmpty);
      expect(outcome.failures, isNotEmpty);
    });

    test('a partly broken list still imports the good half', () {
      final outcome = reader.read(
        'vless://uuid@a.example:443#Good\n'
        'vless://@b.example:443#Bad\n',
      );

      expect(outcome.nodes, hasLength(1));
      expect(outcome.failures, hasLength(1));
    });

    test('stamps the subscription id and keeps the panel order', () {
      final outcome = reader.read(
        _plainList,
        subscriptionId: 'sub-9',
        startIndex: 10,
      );

      expect(
        outcome.nodes.every((node) => node.subscriptionId == 'sub-9'),
        isTrue,
      );
      expect(outcome.nodes.map((node) => node.sortIndex), <int>[10, 11, 12]);
    });

    test('canRead recognises every supported shape', () {
      expect(reader.canRead(_plainList), isTrue);
      expect(reader.canRead(LenientBase64.encode(_plainList)), isTrue);
      expect(reader.canRead(_clashDocument), isTrue);
      expect(reader.canRead('{"outbounds": []}'), isTrue);
      expect(reader.canRead('the quick brown fox'), isFalse);
      expect(reader.canRead(''), isFalse);
    });
  });
}
