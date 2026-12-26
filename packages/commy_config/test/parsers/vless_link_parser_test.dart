import 'package:commy_config/commy_config.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:test/test.dart';

void main() {
  const parser = VlessLinkParser();

  group('VlessLinkParser.parse', () {
    test('reads a full Reality link', () {
      const uuid = '3d1f6a30-0b1c-4a2b-9f7e-8c5d4e3b2a10';
      final node = parser.parse(
        'vless://$uuid@nl-03.example.net:443'
        '?type=tcp&security=reality&pbk=PUBKEY&fp=chrome'
        '&sni=www.microsoft.com&sid=a1b2c3d4&spx=%2F'
        '&flow=xtls-rprx-vision#NL%20%2303',
      );

      expect(node.protocol, Protocol.vless);
      expect(node.host, 'nl-03.example.net');
      expect(node.port, 443);
      expect(node.name, 'NL #03');
      expect(node.param(ParamKeys.uuid), uuid);
      expect(node.param(ParamKeys.security), 'reality');
      expect(node.param(ParamKeys.transport), 'tcp');
      expect(node.param(ParamKeys.publicKey), 'PUBKEY');
      expect(node.param(ParamKeys.shortId), 'a1b2c3d4');
      expect(node.param(ParamKeys.spiderX), '/');
      expect(node.param(ParamKeys.fingerprint), 'chrome');
      expect(node.param(ParamKeys.flow), 'xtls-rprx-vision');
      expect(node.param(ParamKeys.sni), 'www.microsoft.com');
    });

    test('a public key implies Reality even when security says tls', () {
      final node = parser.parse(
        'vless://uuid@example.com:443?security=tls&pbk=KEY#x',
      );

      expect(node.param(ParamKeys.security), 'reality');
    });

    test('silence about security means plaintext for vless', () {
      final node = parser.parse('vless://uuid@example.com:80#x');

      expect(node.param(ParamKeys.security), 'none');
      expect(node.param(ParamKeys.transport), 'tcp');
    });

    test('reads a websocket link and its host header', () {
      final node = parser.parse(
        'vless://uuid@example.com:443?type=ws&security=tls'
        '&path=%2Fray%3Fed%3D2048&host=cdn.example.com#ws',
      );

      expect(node.param(ParamKeys.transport), 'ws');
      expect(node.param(ParamKeys.path), '/ray?ed=2048');
      expect(node.param(ParamKeys.host), 'cdn.example.com');
    });

    test('folds the grpc service name out of serviceName', () {
      final node = parser.parse(
        'vless://uuid@example.com:443?type=grpc&serviceName=grpcSvc'
        '&security=tls#grpc',
      );

      expect(node.param(ParamKeys.serviceName), 'grpcSvc');
      expect(node.param(ParamKeys.path), isNull);
    });

    test('keeps an IPv6 literal without its brackets', () {
      final node = parser.parse('vless://uuid@[2001:db8::1]:443#v6');

      expect(node.host, '2001:db8::1');
      expect(node.port, 443);
    });

    test('accepts an uppercase scheme and a padded port', () {
      final node = parser.parse('VLESS://uuid@example.com: 443 #pad');

      expect(node.protocol, Protocol.vless);
      expect(node.port, 443);
    });

    test('falls back to host:port when there is no fragment', () {
      final node = parser.parse('vless://uuid@example.com:443');

      expect(node.name, 'example.com');
    });

    test('takes the first non-empty value of a duplicated key', () {
      final node = parser.parse(
        'vless://uuid@example.com:443?sni=&sni=real.example#dup',
      );

      expect(node.param(ParamKeys.sni), 'real.example');
    });

    test('joins repeated alpn values', () {
      final node = parser.parse(
        'vless://uuid@example.com:443?security=tls&alpn=h2&alpn=http%2F1.1#a',
      );

      expect(node.param(ParamKeys.alpn), 'h2,http/1.1');
    });

    test('rejects a link with no user id', () {
      expect(
        () => parser.parse('vless://@example.com:443#x'),
        throwsA(isA<LinkFormatException>()),
      );
    });

    test('rejects a link with no port', () {
      expect(
        () => parser.parse('vless://uuid@example.com#x'),
        throwsA(isA<LinkFormatException>()),
      );
    });

    test('rejects a port outside the legal range', () {
      expect(
        () => parser.parse('vless://uuid@example.com:70000#x'),
        throwsA(isA<LinkFormatException>()),
      );
    });

    test('rejects a transport the core cannot carry', () {
      expect(
        () => parser.parse('vless://uuid@example.com:443?type=kcp#x'),
        throwsA(
          isA<LinkFormatException>().having(
            (error) => error.reason,
            'reason',
            contains('kcp'),
          ),
        ),
      );
    });

    test('reads a tcp http header without tls', () {
      final node = parser.parse(
        'vless://uuid@example.com:80?type=tcp&headerType=http'
        '&host=b.example&path=%2F#x',
      );

      expect(node.param(ParamKeys.transport), 'tcp');
      expect(node.param(ParamKeys.headerType), 'http');
      expect(node.param(ParamKeys.host), 'b.example');
    });

    test('rejects a tcp http header over tls or reality, by name', () {
      for (final security in <String>['security=tls', 'pbk=KEY&sni=a.ex']) {
        expect(
          () => parser.parse(
            'vless://uuid@example.com:443?type=tcp&headerType=http&$security#x',
          ),
          throwsA(
            isA<LinkFormatException>().having(
              (error) => error.reason,
              'reason',
              contains('HTTP header'),
            ),
          ),
          reason: security,
        );
      }
    });

    test('rejects a tcp header the core has no way to send', () {
      expect(
        () => parser.parse(
          'vless://uuid@example.com:443?type=tcp&headerType=srtp#x',
        ),
        throwsA(isA<LinkFormatException>()),
      );
    });

    test('rejects VLESS Encryption without naming its key', () {
      expect(
        () => parser.parse(
          'vless://uuid@a.example:443?security=tls'
          '&encryption=mlkem768x25519plus.native.0rtt.SECRETKEY#n',
        ),
        throwsA(
          isA<LinkFormatException>().having(
            (error) => error.reason,
            'reason',
            allOf(contains('mlkem768x25519plus'), isNot(contains('SECRET'))),
          ),
        ),
      );
    });

    test('a value that is a key and no scheme is not repeated at all', () {
      const key = 'QkFTRTY0S0VZTk9TQ0hFTUVfX19fX19fX19fX19fX19fX19fXw';
      expect(
        VlessLinkParser.encryptionRefusal('$key+/='),
        allOf(isNotNull, isNot(contains(key))),
      );
    });

    test('accepts encryption=none and a link that leaves it out', () {
      final none = parser.parse('vless://uuid@a.example:443?encryption=none#n');
      final missing = parser.parse('vless://uuid@a.example:443#n');

      expect(none.param(ParamKeys.encryption), 'none');
      expect(missing.param(ParamKeys.encryption), isNull);
    });

    test('rejects another protocol', () {
      expect(
        () => parser.parse('trojan://pass@example.com:443#x'),
        throwsA(isA<LinkFormatException>()),
      );
    });
  });

  group('VlessLinkParser xhttp', () {
    const base = 'vless://uuid@example.com:443?type=xhttp&security=tls'
        '&path=%2Fstream';

    test('form encoding keeps encoded plus signs in a download route', () {
      const route = '{"downloadSettings": {"address":"cdn.example", '
          '"network":"xhttp","security":"tls",'
          '"xhttpSettings":{"path":"/a+b"}}}';
      final node = parser.parse(
        '$base&extra=${Uri.encodeQueryComponent(route)}#A',
      );
      expect(node.param('extra'), route);
      expect(parser.parse(parser.toLink(node)).param('extra'), route);
    });

    test('a plus in an already valid JSON string stays literal', () {
      const extra = '{"headers":{"X-Key":"a+b"}}';
      final raw = Uri.encodeComponent(extra).replaceAll('%2B', '+');
      expect(parser.parse('$base&extra=$raw#A').param('extra'), extra);
    });

    test('keeps XHTTP modes and download routes on the same socket', () {
      const firstRoute = '{"downloadSettings":{"address":"one.example",'
          '"network":"xhttp","port":443,"security":"tls"}}';
      const secondRoute = '{"downloadSettings":{"address":"two.example",'
          '"network":"xhttp","port":443,"security":"tls"}}';
      final plain = parser.parse('$base&mode=auto#Normal');
      final packet = parser.parse('$base&mode=packet-up#Packets');
      final split = parser.parse(
        '$base&mode=packet-up&extra=${Uri.encodeQueryComponent(firstRoute)}#A',
      );
      final second = parser.parse(
        '$base&mode=packet-up&extra=${Uri.encodeQueryComponent(secondRoute)}#B',
      );
      final unique = NodeDuplicates.folded([
        plain,
        packet,
        split,
        second,
        parser.parse('$base#Rename'),
        parser.parse(parser.toLink(split)),
      ]);
      expect(unique.map((n) => n.name), ['Rename', 'Packets', 'A', 'B']);
      expect(unique.map((n) => n.id).toSet(), hasLength(4));
    });

    test('XHTTP identity ignores formatting, tuning and credential headers',
        () {
      const route = '{"downloadSettings":{"address":"cdn.example",'
          '"port":443,"network":"xhttp","security":"tls"}}';
      const reordered = '{"headers":{"X-Key":"rotated"},"downloadSettings": '
          '{"security":"tls", "network":"xhttp", '
          '"port":443, "address":"cdn.example"}}';
      final a =
          parser.parse('$base&extra=${Uri.encodeQueryComponent(route)}#A');
      final b = parser.parse(
        '$base&extra=${Uri.encodeQueryComponent(reordered)}#B',
      );
      expect(a.id, b.id);
      expect(NodeDuplicates.folded([a, b]).single.name, 'B');
      expect(a.id, matches(RegExp(r'^[a-f0-9]{16}$')));
    });

    test('reads the transport, its mode and its extra', () {
      final node = parser.parse(
        'vless://uuid@example.com:443?type=xhttp&security=reality&pbk=KEY'
        '&sni=s.example&mode=packet-up&host=cdn.example&path=%2Fxh%3Fa%3D1'
        '&extra=%7B%22xPaddingBytes%22%3A%22200-400%22%7D#x',
      );

      expect(node.param('type'), 'xhttp');
      expect(node.param('mode'), 'packet-up');
      expect(node.param('host'), 'cdn.example');
      expect(node.param('path'), '/xh?a=1');
      expect(node.param('extra'), '{"xPaddingBytes":"200-400"}');
    });

    test('reads splithttp as the same transport', () {
      final node =
          parser.parse('vless://uuid@example.com:443?type=splithttp#x');

      expect(node.param('type'), 'xhttp');
    });

    test('needs neither a mode nor an extra', () {
      final node = parser.parse('vless://uuid@example.com:443?type=xhttp#x');

      expect(node.param('mode'), isNull);
      expect(node.param('extra'), isNull);
    });

    test('rejects a mode that does not exist, by name', () {
      expect(
        () => parser.parse(
          'vless://uuid@example.com:443?type=xhttp&mode=stream-down#x',
        ),
        throwsA(
          isA<LinkFormatException>().having(
            (error) => error.reason,
            'reason',
            contains('stream-down'),
          ),
        ),
      );
    });

    test('drops an extra that is not JSON and keeps the server', () {
      final node = parser.parse(
        'vless://uuid@example.com:443?type=xhttp&path=%2Fp&extra=oops#x',
      );

      expect(node.param('extra'), isNull);
      expect(node.param('path'), '/p');
    });

    test('rejects an extra Xray itself would refuse, by the rule it breaks',
        () {
      expect(
        () => parser.parse(
          'vless://uuid@example.com:443?type=xhttp&mode=stream-up'
          '&extra=%7B%22uplinkDataPlacement%22%3A%22header%22%7D#x',
        ),
        throwsA(
          isA<LinkFormatException>().having(
            (error) => error.reason,
            'reason',
            contains('packet-up'),
          ),
        ),
      );
    });

    test('takes a Host header in the extra as the host', () {
      final node = parser.parse(
        'vless://uuid@example.com:443?type=xhttp'
        '&extra=%7B%22headers%22%3A%7B%22Host%22%3A%22front.example%22%7D%7D#x',
      );

      expect(node.param('host'), 'front.example');
    });

    test('keeps a stream-one server whose download route cannot apply', () {
      final extra = Uri.encodeQueryComponent(
        '{"downloadSettings":{"address":"d.example","port":443}}',
      );
      final node = parser.parse(
        'vless://uuid@example.com:443?type=xhttp&mode=stream-one'
        '&extra=$extra#x',
      );
      final transport =
          OutboundBuilder.build(node: node, tag: 't')['transport']!
              as Map<String, Object?>;

      expect(transport.containsKey('download'), isFalse);
    });

    test('refuses a download route Xray would refuse, by the rule it breaks',
        () {
      final extra = Uri.encodeQueryComponent(
        '{"downloadSettings":{"address":"d.example","network":"ws"}}',
      );
      expect(
        () => parser.parse(
          'vless://uuid@example.com:443?type=xhttp&extra=$extra#x',
        ),
        throwsA(
          isA<LinkFormatException>().having(
            (error) => error.reason,
            'reason',
            allOf(contains('downloadSettings'), contains('ws')),
          ),
        ),
      );
    });

    test('keeps a download route in the link exactly as it came', () {
      const route = '{"downloadSettings":{"address":"cdn.example","port":443,'
          '"network":"xhttp","security":"tls","sockopt":{"mark":255}}}';
      final node = parser.parse(
        'vless://uuid@example.com:443?type=xhttp&security=tls'
        '&extra=${Uri.encodeQueryComponent(route)}#x',
      );
      final again = parser.parse(parser.toLink(node));

      expect(node.param('extra'), route);
      expect(again.param('extra'), route);
    });

    test('exports mode and extra so the link survives a round trip', () {
      const link = 'vless://uuid@example.com:443?type=xhttp&security=tls'
          '&sni=s.example&path=%2Fxh&host=cdn.example&mode=stream-up'
          '&extra=%7B%22noGRPCHeader%22%3Atrue%2C%22xmux%22%3A%7B'
          '%22maxConcurrency%22%3A%2216-32%22%7D%7D#Node';
      final node = parser.parse(link);
      final again = parser.parse(parser.toLink(node));

      expect(again.params, node.params);
      expect(again.id, node.id);
    });
  });

  group('VlessLinkParser.toLink', () {
    test('round trips a Reality node', () {
      const link = 'vless://uuid@example.com:443?type=tcp&security=reality'
          '&sni=a.example&fp=chrome&pbk=KEY&sid=ab12#Node';
      final node = parser.parse(link);
      final again = parser.parse(parser.toLink(node));

      expect(again.host, node.host);
      expect(again.port, node.port);
      expect(again.name, node.name);
      expect(again.params, node.params);
      expect(again.id, node.id);
    });

    test('brackets an IPv6 host on the way out', () {
      final node = parser.parse('vless://uuid@[2001:db8::1]:443#v6');

      expect(parser.toLink(node), contains('@[2001:db8::1]:443'));
    });

    test('refuses a node with no user id', () {
      const node = ProxyNode(
        id: 'x',
        name: 'x',
        protocol: Protocol.vless,
        host: 'example.com',
        port: 443,
      );

      expect(
        () => parser.toLink(node),
        throwsA(isA<LinkFormatException>()),
      );
    });
  });
}
