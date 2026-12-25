import 'package:commy_domain/commy_domain.dart';

import 'commy_test_app.dart';

/// Reserved hostnames and synthetic counters, shared by screenshots and tests.
List<ConnectionInfo> connectionFixtures() {
  final now = CommyTestHarness.now;
  const mib = 1024 * 1024;
  return [
    for (final (host, type, rule, outbound, sent, received, age) in [
      (
        'video.example.org',
        'udp',
        'geosite:media',
        'proxy',
        41922,
        32 * mib,
        132
      ),
      (
        'cdn.example.org',
        'tcp',
        'suffix:example.org',
        'proxy',
        8441,
        67511,
        92
      ),
      ('192.0.2.12', 'tcp', 'ip:192.0.2.0/24', 'direct', 122, 4012, 33),
      (
        'files.example.net',
        'tcp',
        'geosite:work',
        'proxy',
        80 * mib,
        mib,
        1440
      ),
      ('news.example.com', 'tcp', '', 'direct', 11891, mib, 100),
      (
        'chat.example.net',
        'udp',
        'domain:chat.example.net',
        'proxy',
        9044,
        mib,
        612
      ),
    ])
      ConnectionInfo(
        id: 'connection-$host',
        host: host,
        rule: rule,
        outbound: outbound,
        uploadTotal: sent,
        downloadTotal: received,
        start: now.subtract(Duration(seconds: age)),
        network: type,
      ),
  ];
}
