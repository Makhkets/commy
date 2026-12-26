import 'dart:convert';

import 'package:commy_config/commy_config.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:test/test.dart';

const _vless = ProxyNode(
  id: 'n1',
  name: 'NL-03',
  protocol: Protocol.vless,
  host: 'nl.example.com',
  port: 443,
  params: <String, Object?>{
    'uuid': 'the-uuid',
    'security': 'reality',
    'sni': 'www.microsoft.com',
    'pbk': 'PUBKEY',
    'sid': 'ab12',
    'type': 'tcp',
  },
);

const _wireguardWithoutKeys = ProxyNode(
  id: 'n2',
  name: 'WG',
  protocol: Protocol.wireguard,
  host: 'wg.example.com',
  port: 51820,
);

void main() {
  final exporter = NodeLinkExporter();

  group('NodeLinkExporter', () {
    test('renders a node as a link that parses back', () {
      final link = exporter.toLink(_vless).valueOrNull!;
      final again = CommyLinkParser().parse(link).valueOrNull!;

      expect(link, startsWith('vless://'));
      expect(again.nodes.single.host, _vless.host);
      expect(again.nodes.single.param(ParamKeys.publicKey), 'PUBKEY');
    });

    test('reports a node it cannot render', () {
      final result = exporter.toLink(_wireguardWithoutKeys);

      expect(result.failureOrNull, isA<ConfigInvalidFailure>());
    });

    test('exports the good nodes and explains the rest', () {
      final outcome = exporter.toLinks(
        <ProxyNode>[_vless, _wireguardWithoutKeys],
      );

      expect(outcome.links, hasLength(1));
      expect(outcome.failures, hasLength(1));
      expect(outcome.document.split('\n'), hasLength(1));
      expect(outcome.hasFailures, isTrue);
    });
  });

  group('QrPayload', () {
    test('a single node becomes its share link', () {
      final payload = QrPayload().forNode(_vless).valueOrNull;

      expect(payload, startsWith('vless://'));
    });

    test('several nodes become a base64 wrapped list', () {
      final payload = QrPayload().forNodes(<ProxyNode>[_vless]).valueOrNull!;
      final decoded = LenientBase64.decodeToString(payload);

      expect(decoded, startsWith('vless://'));
    });

    test('refuses a payload too large to scan', () {
      final many = <ProxyNode>[
        for (var index = 0; index < 200; index++)
          _vless.copyWith(id: 'n$index', name: 'Node $index'),
      ];

      expect(QrPayload().forNodes(many).failureOrNull, isNotNull);
    });

    test('refuses a list where nothing can be rendered', () {
      final result = QrPayload().forNodes(
        <ProxyNode>[_wireguardWithoutKeys],
      );

      expect(result.failureOrNull, isA<ConfigInvalidFailure>());
    });

    test('a subscription becomes its own URL', () {
      final payload = QrPayload()
          .forSubscription(
            Subscription(
              id: 's1',
              name: 'Panel',
              url: Uri.parse('https://panel.example.com/sub/token'),
            ),
          )
          .valueOrNull;

      expect(payload, 'https://panel.example.com/sub/token');
    });
  });

  group('ConfigRedactor', () {
    const config = CoreConfig(<String, Object?>{
      'outbounds': <Map<String, Object?>>[
        <String, Object?>{
          'type': 'vless',
          'tag': 'proxy',
          'server': 'nl.example.com',
          'server_port': 443,
          'uuid': 'the-uuid',
          'tls': <String, Object?>{
            'enabled': true,
            'reality': <String, Object?>{
              'enabled': true,
              'public_key': 'PUBKEY',
              'short_id': 'ab12',
            },
          },
        },
      ],
      'experimental': <String, Object?>{
        'clash_api': <String, Object?>{
          'external_controller': '127.0.0.1:9090',
          'secret': 'the-secret',
        },
      },
    });

    test('a snapshot keeps no mutable aliases or credentials', () {
      final hosts = <String>['gateway.example'];
      final parameters = <String, Object?>{
        'headers': <String, Object?>{'Host': hosts},
        'url': 'https://login:pw@service.example:9443/test?session=hidden',
        'password': 'secret-value',
      };
      final raw = CoreConfig(parameters);
      final snapshot = ConfigRedactor.snapshot(raw);
      expect(raw.encode(), contains('secret-value'));
      expect(raw.encode(), contains('login:pw'));
      hosts[0] = 'other.example';
      parameters['password'] = 'another-value';
      expect(snapshot.encode(), contains('gateway.example'));
      expect(snapshot.encode(), contains('https://service.example:9443'));
      expect(snapshot.encode(), isNot(contains('other.example')));
      expect(snapshot.encode(), isNot(contains('secret-value')));
      expect(snapshot.encode(), isNot(contains('another-value')));
      expect(snapshot.encode(), isNot(contains('login:pw')));
      expect(snapshot.encode(), isNot(contains('hidden')));
      expect(ConfigRedactor.snapshot(snapshot).document, snapshot.document);
      expect(jsonDecode(ConfigRedactor.export(snapshot)), snapshot.document);
    });

    test('an invalid probe is redacted without throwing', () {
      for (final url in ['https://[secret', '//secret', 'file:///secret']) {
        final data = CoreConfig(<String, Object?>{'url': url});
        final snapshot = ConfigRedactor.snapshot(data);
        expect(snapshot.document['url'], Redact.placeholder);
      }
    });

    test('covers every credential spelling accepted by a node', () {
      for (final key in ProxyNode.secretParamKeys) {
        final sample = CoreConfig(<String, Object?>{
          key.toUpperCase(): 'credential',
        });
        expect(
          ConfigRedactor.export(sample),
          isNot(contains('credential')),
          reason: key,
        );
      }
    });

    test('keeps queries and URL paths out of diagnostics', () {
      const probe = CoreConfig(<String, Object?>{
        'url': 'https://probe.test/secret-path#secret-fragment',
        'transport': <String, Object?>{'path': '/stream?key=secret-query'},
        'download': <String, Object?>{'path': '/mirror#secret-fragment'},
        'dns': <String, Object?>{'path': '/dns-query'},
      });
      final text = ConfigRedactor.export(probe);
      expect(text, isNot(contains('secret-')));
      expect(text, contains('https://probe.test'));
      expect(text, contains('/stream'));
      expect(text, contains('/dns-query'));
      expect(probe.encode(), contains('secret-query'));
    });

    test('server masking covers TLS names, headers and the probe host', () {
      const sample = CoreConfig(<String, Object?>{
        'server': 'gateway.example',
        'url': 'https://probe.example/check',
        'tls': <String, Object?>{'server_name': 'sni.example'},
        'transport': <String, Object?>{
          'host': <String>['transport.example'],
          'headers': <String, Object?>{'Host': 'cdn.example'},
        },
      });
      expect(
        ConfigRedactor.serverAddresses(sample),
        unorderedEquals([
          'gateway.example',
          'probe.example',
          'sni.example',
          'transport.example',
          'cdn.example',
        ]),
      );
      expect(ConfigRedactor.export(sample), contains('sni.example'));
      expect(
        ConfigRedactor.export(sample, hideServers: true),
        isNot(contains('.example')),
      );
    });

    test('masks server references in rules but preserves unrelated matches',
        () {
      const sample = CoreConfig(<String, Object?>{
        'outbounds': <Object?>[
          <String, Object?>{'server': '192.0.2.9'},
          <String, Object?>{'server': '2001:0db8:0:0:0:0:0:1'},
          <String, Object?>{'server': 'Gateway.example'},
        ],
        'route': <String, Object?>{
          'rules': <Object?>[
            <String, Object?>{
              'ip_cidr': <String>[
                '192.0.2.9/32',
                '2001:db8::1/128',
                '192.0.2.91/32',
              ],
            },
            <String, Object?>{
              'domain': <String>['gateway.example.', 'other.example'],
              'domain_suffix': 'GATEWAY.example',
            },
          ],
        },
      });
      final text = ConfigRedactor.export(sample, hideServers: true);
      expect(text, isNot(contains('192.0.2.9/32')));
      expect(text, isNot(contains('2001:db8::1')));
      expect(text.toLowerCase(), isNot(contains('gateway.example')));
      expect(text, contains('192.0.2.91/32'));
      expect(text, contains('other.example'));
      expect(
        ConfigRedactor.export(sample),
        contains('192.0.2.9/32'),
      );
    });

    test('blanks every credential by default', () {
      final exported = ConfigRedactor.export(config);

      expect(exported, isNot(contains('the-uuid')));
      expect(exported, isNot(contains('ab12')));
      expect(exported, isNot(contains('the-secret')));
      expect(exported, contains(Redact.placeholder));
    });

    test('keeps what makes a log useful', () {
      final exported = ConfigRedactor.export(config);

      expect(exported, contains('nl.example.com'));
      expect(exported, contains('PUBKEY'));
      expect(exported, contains('"type": "vless"'));
    });

    test('hides the server address when asked', () {
      final exported = ConfigRedactor.export(config, hideServers: true);

      expect(exported, isNot(contains('nl.example.com')));
      expect(exported, contains(Redact.serverPlaceholder));
    });

    test('can be asked for the raw document', () {
      final exported = ConfigRedactor.export(config, redact: false);

      expect(exported, contains('the-uuid'));
      expect(jsonDecode(exported), config.document);
    });

    test('reaches into an XHTTP download route', () {
      const split = CoreConfig(<String, Object?>{
        'outbounds': <Map<String, Object?>>[
          <String, Object?>{
            'type': 'vless',
            'tag': 'proxy',
            'server': 'up.example.com',
            'transport': <String, Object?>{
              'type': 'xhttp',
              'download': <String, Object?>{
                'server': 'cdn.example.com',
                'server_port': 443,
                'headers': <String, Object?>{'X-Token': 'cdn-secret'},
                'tls': <String, Object?>{
                  'enabled': true,
                  'reality': <String, Object?>{
                    'enabled': true,
                    'public_key': 'PUBKEY',
                    'short_id': 'cd34',
                  },
                },
              },
            },
          },
        ],
      });

      final exported = ConfigRedactor.export(split, hideServers: true);

      expect(exported, isNot(contains('cdn.example.com')));
      expect(exported, isNot(contains('cdn-secret')));
      expect(exported, isNot(contains('cd34')));
    });

    test('blanks request headers, where a CDN token goes', () {
      // An XHTTP link can carry any header the operator made up, and there is
      // no list of secret header names to match — so the list is of the two
      // that are worth more to a bug report than they cost.
      const withHeaders = CoreConfig(<String, Object?>{
        'outbounds': <Map<String, Object?>>[
          <String, Object?>{
            'type': 'vless',
            'tag': 'proxy',
            'transport': <String, Object?>{
              'type': 'xhttp',
              'path': '/xh',
              'headers': <String, Object?>{
                'Host': 'front.example.com',
                'User-Agent': 'chrome',
                'Authorization': 'Bearer cdn-token',
                'X-Api-Key': 'made-up-secret',
                'Cookie': <String>['session=abc'],
              },
            },
          },
        ],
      });
      final exported = ConfigRedactor.export(withHeaders);
      final headers = ((((jsonDecode(exported)
                  as Map<String, Object?>)['outbounds']! as List<Object?>)
              .single! as Map<String, Object?>)['transport']!
          as Map<String, Object?>)['headers']! as Map<String, Object?>;

      expect(exported, isNot(contains('cdn-token')));
      expect(exported, isNot(contains('made-up-secret')));
      expect(exported, isNot(contains('session=abc')));
      expect(headers['Host'], 'front.example.com');
      expect(headers['User-Agent'], 'chrome');
      // The names stay: which headers a server wants is what the report is for.
      expect(headers.keys, containsAll(<String>['Authorization', 'X-Api-Key']));
    });

    test('leaves the shape of the document alone', () {
      final exported =
          jsonDecode(ConfigRedactor.export(config)) as Map<String, Object?>;
      final outbounds = exported['outbounds']! as List<Object?>;

      expect(outbounds, hasLength(1));
      expect(
        (outbounds.single! as Map<String, Object?>)['server_port'],
        443,
      );
    });
  });
}
