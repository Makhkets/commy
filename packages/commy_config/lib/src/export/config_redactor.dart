import 'dart:convert';

import 'package:commy_domain/commy_domain.dart';

/// Strips the credentials out of a generated configuration before it leaves
/// the device.
///
/// docs/06-data-model.md makes exporting the generated configuration a
/// supported way to debug, "**с редакцией кредов** по умолчанию". The document
/// holds every secret in the clear, and these files get pasted into GitHub
/// issues — so redaction is the default and the raw form takes an explicit
/// argument.
abstract final class ConfigRedactor {
  /// Node credentials with the extra fields introduced by the core.
  static const Set<String> secretKeys = <String>{
    ...ProxyNode.secretParamKeys,
    'plugin_opts',
    'username',
  };

  /// Addresses can also appear in TLS options and transport settings.
  static const Set<String> serverKeys = <String>{
    'address',
    'host',
    'server',
    'server_name',
    'sni',
  };

  static final _pathSuffix = RegExp('[?#]');

  /// The key request headers sit under, in every transport that has them.
  static const String headersKey = 'headers';

  /// Header names whose value is worth more to a bug report than it costs.
  ///
  /// Everything else under [headersKey] is blanked. A header is where a CDN
  /// access token goes — `Authorization`, `X-Api-Key`, a cookie, whatever the
  /// operator made up — and an XHTTP link can carry any of them. There is no
  /// list of secret header names to match against, so the list is of the
  /// harmless ones.
  static const Set<String> plainHeaders = <String>{'host', 'user-agent'};

  /// Takes a detached, redacted copy for diagnostics. Never submit the
  /// returned document to the core.
  static CoreConfig snapshot(CoreConfig config) =>
      CoreConfig(_redactMap(config.document, hidden: null));

  /// Addresses to remove from a core error shown alongside a private
  /// document. Read the document itself: the library may already have changed.
  static Set<String> serverAddresses(CoreConfig config) =>
      _addresses(config.document);

  static Set<String> _addresses(Object? document) {
    final found = <String>{};
    void collect(Object? value, {bool address = false}) {
      if (value is Map<String, Object?>) {
        for (final entry in value.entries) {
          final key = entry.key.toLowerCase();
          final field = entry.value;
          if (key == 'url' && field is String) {
            final host = Uri.tryParse(field)?.host;
            if (host != null && host.isNotEmpty) found.add(host);
          } else if (!secretKeys.contains(key)) {
            collect(field, address: serverKeys.contains(key));
          }
        }
      } else if (value is List<Object?>) {
        for (final item in value) {
          collect(item, address: address);
        }
      } else if (address && value is String && value.isNotEmpty) {
        found.add(value);
      }
    }

    collect(document);
    return found;
  }

  /// Renders [config] as pretty JSON with every credential blanked.
  ///
  /// [hideServers] additionally replaces server addresses, which is what an
  /// export attached to a public issue needs.
  static String export(
    CoreConfig config, {
    bool redact = true,
    bool hideServers = false,
  }) {
    final document = redact
        ? redactValue(config.document, hideServers: hideServers)
        : config.document;
    return const JsonEncoder.withIndent('  ').convert(document);
  }

  /// Walks [value], blanking anything credential-like.
  static Object? redactValue(Object? value, {bool hideServers = false}) {
    // All endpoints are collected once. A routing rule near the start of
    // the document may repeat a server defined much later.
    final hidden = hideServers ? _addresses(value).map(_hostKey).toSet() : null;
    return _redact(value, hidden: hidden);
  }

  static Object? _redact(Object? value, {required Set<String>? hidden}) {
    if (value is Map<String, Object?>) {
      return _redactMap(value, hidden: hidden);
    }
    if (value is List<Object?>) {
      return <Object?>[
        for (final item in value) _redact(item, hidden: hidden),
      ];
    }
    return value;
  }

  static Map<String, Object?> _redactMap(
    Map<String, Object?> document, {
    required Set<String>? hidden,
  }) =>
      <String, Object?>{
        for (final entry in document.entries)
          entry.key: _redactEntry(entry, hidden: hidden),
      };

  static Object? _redactEntry(
    MapEntry<String, Object?> entry, {
    required Set<String>? hidden,
  }) {
    final key = entry.key.toLowerCase();
    if (secretKeys.contains(key)) {
      return _blank(entry.value);
    }
    final value = entry.value;
    if (key == headersKey && value is Map<String, Object?>) {
      return <String, Object?>{
        for (final header in value.entries)
          header.key: _redactHeader(header, hidden: hidden),
      };
    }
    if (key == 'url' && value is String) {
      if (hidden != null) return Redact.serverPlaceholder;
      // A custom probe may have a token in the path, query or user info.
      final uri = Uri.tryParse(value);
      if (uri == null ||
          !uri.hasAuthority ||
          uri.host.isEmpty ||
          (uri.scheme != 'http' && uri.scheme != 'https')) {
        return Redact.placeholder;
      }
      return '${uri.origin}/${Redact.placeholder}';
    }
    if (key == 'path' && value is String) {
      // Transport and DoH paths can carry an arbitrary query string.
      final delimiter = value.indexOf(_pathSuffix);
      if (delimiter >= 0) {
        return '${value.substring(0, delimiter + 1)}${Redact.placeholder}';
      }
    }
    if (hidden != null) {
      if (serverKeys.contains(key)) return _replaceServer(value);
      if (_addressRules.contains(key)) return _redactRule(value, hidden);
    }
    return _redact(entry.value, hidden: hidden);
  }

  static Object? _redactHeader(
    MapEntry<String, Object?> header, {
    required Set<String>? hidden,
  }) {
    final name = header.key.toLowerCase();
    if (!plainHeaders.contains(name)) return _blank(header.value);
    if (hidden != null && name == 'host') return _replaceServer(header.value);
    return _redact(header.value, hidden: hidden);
  }

  static const _addressRules = <String>{
    'domain',
    'domain_suffix',
    'ip_cidr',
    'source_ip_cidr',
  };

  static Object? _redactRule(Object? value, Set<String> hidden) {
    if (value is List<Object?>) {
      return <Object?>[for (final item in value) _redactRule(item, hidden)];
    }
    if (value is! String) return _redact(value, hidden: hidden);
    // Generated bypasses repeat a server as an exact domain or a /32 or
    // /128 prefix. Keep unrelated user rules readable.
    final slash = value.indexOf('/');
    final host = slash < 0 ? value : value.substring(0, slash);
    if (!hidden.contains(_hostKey(host))) return value;
    return slash < 0
        ? Redact.serverPlaceholder
        : '${Redact.serverPlaceholder}${value.substring(slash)}';
  }

  static String _hostKey(String host) {
    var value = host.trim().toLowerCase();
    if (value.endsWith('.')) value = value.substring(0, value.length - 1);
    if (value.startsWith('.')) value = value.substring(1);
    if (!value.contains(':')) return value;
    if (value.startsWith('[') && value.endsWith(']')) {
      value = value.substring(1, value.length - 1);
    }
    try {
      return Uri.parseIPv6Address(value).join(':');
    } on FormatException {
      return value;
    }
  }

  static Object? _blank(Object? value) {
    if (value is List<Object?>) {
      return <Object?>[for (final _ in value) Redact.placeholder];
    }
    if (value == null) {
      return null;
    }
    return Redact.placeholder;
  }

  static Object? _replaceServer(Object? value) {
    if (value is List<Object?>) {
      return <Object?>[for (final _ in value) Redact.serverPlaceholder];
    }
    if (value == null) {
      return null;
    }
    return Redact.serverPlaceholder;
  }
}
