import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Compare the source catalogues: slang's fallback makes a missing English
/// message look present when read through the generated getters.
void main() {
  test('both languages supply every message and named argument', () {
    final ru = _catalogue('ru');
    final en = _catalogue('en');
    final missing = <String>[];
    for (final key in {...ru.keys, ...en.keys}) {
      final left = ru[key];
      final right = en[key];
      if (left == null || right == null) {
        missing.add('${left == null ? 'ru' : 'en'}: $key');
      } else {
        expect(right, left, reason: 'Parameters of $key');
      }
    }
    expect(missing, isEmpty, reason: 'Missing source translations');
  });
}

final _parameter = RegExp(r'\$\{?([a-zA-Z_]\w*)');

// Each key maps to the arguments visible at its call site. Russian needs two
// additional plural forms. An explicit zero message must exist on both sides.
Map<String, Set<String>> _catalogue(String locale) {
  final file = File('assets/i18n/$locale.i18n.json');
  final catalog = <String, Set<String>>{};

  void visit(String path, Object? item) {
    if (item is String) {
      if (item.trim().isEmpty) fail('Empty message in $locale: $path');
      catalog[path] = {
        for (final match in _parameter.allMatches(item)) match[1]!,
      };
      return;
    }
    if (item is! Map<String, Object?>) {
      fail('Invalid message in $locale: $path');
    }
    final plural = path.contains('(plural');
    if (plural) {
      final required = {
        'one',
        'other',
        if (locale == 'ru') ...['few', 'many'],
      };
      final absent = required.difference(item.keys.toSet());
      if (absent.isNotEmpty) fail('$locale: missing $absent in $path');
    }
    for (final entry in item.entries) {
      final key = path.isEmpty ? entry.key : '$path.${entry.key}';
      visit(key, entry.value);
    }
    if (plural && locale == 'ru') {
      // Only Russian uses these forms. Check their call-site arguments
      // against the 'other' form before comparing the two catalogues.
      for (final form in ['few', 'many']) {
        final key = '$path.$form';
        expect(catalog.remove(key), catalog['$path.other'], reason: key);
      }
    }
  }

  visit('', jsonDecode(file.readAsStringSync()));
  return catalog;
}
