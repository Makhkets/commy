import 'package:commy_domain/commy_domain.dart';
import 'package:test/test.dart';

void main() {
  group('Local proxy port', () {
    test('valid ports and sharing survive a round trip', () {
      for (final port in [1, 2080, 8088, 65535]) {
        final settings = AppSettings(allowLan: true, mixedPort: port);
        expect(AppSettings.fromJson(settings.toJson()), settings);
      }
    });

    test('a corrupt or missing port cannot expose the fallback port', () {
      for (final value in <Object?>[null, -1, 0, 65536, '2080', 2.5]) {
        final settings = AppSettings.fromJson(<String, Object?>{
          'allowLan': true,
          if (value != null) 'mixedPort': value,
        });
        expect(settings.allowLan, isFalse, reason: 'port = $value');
        expect(settings.mixedPort, AppSettings.defaultMixedPort);
      }
    });

    test('invalid in-memory ports are never exported as shared', () {
      final json = const AppSettings(allowLan: true, mixedPort: 0).toJson();
      expect(json['allowLan'], isFalse);
      expect(json['mixedPort'], AppSettings.defaultMixedPort);
    });
  });

  group('AppSettings.nodeSort', () {
    test('defaults to panel order, also for settings stored before it existed',
        () {
      expect(AppSettings.defaults.nodeSort, NodeSort.panel);
      expect(
        AppSettings.fromJson(<String, Object?>{'themeMode': 'dark'}).nodeSort,
        NodeSort.panel,
      );
    });

    test('round-trips through JSON', () {
      const settings = AppSettings(nodeSort: NodeSort.latency);

      final restored = AppSettings.fromJson(settings.toJson());

      expect(restored.nodeSort, NodeSort.latency);
      expect(restored, settings);
    });

    test('copyWith changes only the order', () {
      const settings = AppSettings(hideUnavailable: true);

      final changed = settings.copyWith(nodeSort: NodeSort.name);

      expect(changed.nodeSort, NodeSort.name);
      expect(changed.hideUnavailable, isTrue);
      expect(changed, isNot(settings));
      expect(changed.copyWith(nodeSort: NodeSort.panel), settings);
    });
  });

  group('AppSettings.pingMethod', () {
    test('defaults to GET, also for settings stored before it existed', () {
      expect(AppSettings.defaults.pingMethod, PingMethod.get);
      expect(
        AppSettings.fromJson(<String, Object?>{'themeMode': 'dark'}).pingMethod,
        PingMethod.get,
      );
    });

    test('a method this build does not know reads as GET', () {
      expect(
        AppSettings.fromJson(<String, Object?>{'pingMethod': 'udp'}).pingMethod,
        PingMethod.get,
      );
    });

    test('round-trips through JSON', () {
      const settings = AppSettings(pingMethod: PingMethod.icmp);

      final restored = AppSettings.fromJson(settings.toJson());

      expect(restored.pingMethod, PingMethod.icmp);
      expect(restored, settings);
      expect(settings.copyWith(pingMethod: PingMethod.tcp), isNot(settings));
    });
  });

  group('AppSettings.ruleSetUpdateDays', () {
    test('off by default, also for settings stored before it existed', () {
      expect(AppSettings.defaults.ruleSetUpdateDays, 0);
      expect(AppSettings.defaults.isRuleSetAutoUpdateEnabled, isFalse);
      expect(
        AppSettings.fromJson(const <String, Object?>{}).ruleSetUpdateDays,
        0,
      );
    });

    test('round-trips through JSON', () {
      const weekly = AppSettings(ruleSetUpdateDays: 7);

      expect(AppSettings.fromJson(weekly.toJson()), weekly);
    });

    test('an interval nobody offered reads as off', () {
      expect(
        AppSettings.fromJson(const <String, Object?>{'ruleSetUpdateDays': 3})
            .ruleSetUpdateDays,
        0,
      );
    });

    test('no source means no refresh, whatever the interval', () {
      const noSource = AppSettings(ruleSetUpdateDays: 7, ruleSetSource: ' ');

      expect(noSource.isRuleSetAutoUpdateEnabled, isFalse);
    });
  });

  group('AppSettings.ruleSetUrl', () {
    test('only a single file name can fill a rule set template', () {
      const current =
          AppSettings(ruleSetSource: 'https://mirror.example/{tag}.srs');
      for (final tag in [
        '',
        '.',
        'folder/name',
        'a?file',
        'a#b',
        'a b',
        'a%2fb',
        'a' * 250,
      ]) {
        expect(current.ruleSetUrl(tag), isNull, reason: tag);
      }
      for (final tag in [
        'geoip-ru',
        'regional.v2',
        'set@cn',
        'local_personal',
        'テスト',
      ]) {
        final url = current.ruleSetUrl(tag);
        expect(url?.pathSegments.single, '$tag.srs');
      }
    });

    test('an invalid source does not become a destination', () {
      for (final raw in const [
        'relative/{tag}',
        'file:///local/{tag}',
        'https://@',
        'https://user:pass@mirror.example/{tag}',
        'https://mirror.example:65536/{tag}',
        'http://mirror.example:9999999999999999999999/{tag}',
      ]) {
        expect(AppSettings(ruleSetSource: raw).ruleSetUrl('geoip-ru'), isNull);
      }
    });

    test('each kind of list comes from the repository that publishes it', () {
      const settings = AppSettings.defaults;

      expect(
        settings.ruleSetUrl('geosite-category-ads-all').toString(),
        'https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/'
        'geosite-category-ads-all.srs',
      );
      expect(
        settings.ruleSetUrl('geoip-ru').toString(),
        'https://raw.githubusercontent.com/SagerNet/sing-geoip/rule-set/'
        'geoip-ru.srs',
      );
    });

    test('the old default, stored before it could serve geoip, is replaced',
        () {
      final stored = AppSettings.fromJson(<String, Object?>{
        'ruleSetSource': AppSettings.legacyRuleSetSource,
      });

      expect(stored.ruleSetSource, AppSettings.defaultRuleSetSource);
      expect(
        stored.ruleSetUrl('geoip-ru').toString(),
        contains('/SagerNet/sing-geoip/'),
      );
    });

    test('a mirror the user typed is theirs, tokens and all', () {
      const mirror = 'https://mirror.example/{kind}/{tag}.srs';
      final stored = AppSettings.fromJson(<String, Object?>{
        'ruleSetSource': mirror,
      });

      expect(stored.ruleSetSource, mirror);
      expect(
        stored.ruleSetUrl('geoip-ru').toString(),
        'https://mirror.example/geoip/geoip-ru.srs',
      );
      expect(
        const AppSettings(ruleSetSource: 'https://m.example/{tag}.srs')
            .ruleSetUrl('geoip-ru')
            .toString(),
        'https://m.example/geoip-ru.srs',
      );
    });
  });

  group('AppSettings accessibility', () {
    test('defaults to the system size and motion, also for old settings', () {
      final old = AppSettings.fromJson(<String, Object?>{'themeMode': 'dark'});
      expect(old.textSize, AppTextSize.medium);
      expect(old.reduceMotion, isFalse);
      expect(AppSettings.defaults.textSize.factor, 1);
    });

    test('round-trips through JSON', () {
      const settings = AppSettings(
        textSize: AppTextSize.large,
        reduceMotion: true,
      );

      final restored = AppSettings.fromJson(settings.toJson());

      expect(restored.textSize, AppTextSize.large);
      expect(restored.reduceMotion, isTrue);
      expect(restored, settings);
    });

    test('a size this build does not know reads as the system size', () {
      final settings = AppSettings.fromJson(
        <String, Object?>{'textSize': 'huge', 'reduceMotion': true},
      );
      expect(settings.textSize, AppTextSize.medium);
      expect(settings.reduceMotion, isTrue);
    });

    test('the three sizes are a step apart, smaller to larger', () {
      expect(AppTextSize.small.factor, lessThan(AppTextSize.medium.factor));
      expect(AppTextSize.large.factor, greaterThan(AppTextSize.medium.factor));
    });
  });
}
