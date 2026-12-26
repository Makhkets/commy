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
      CoreConfig(_redactMap(config.document, hideServers: false));

  /// Addresses to remove from a core error shown alongside a private
  /// document. Read the document itself: the library may already have changed.
  static Set<String> serverAddresses(CoreConfig config) {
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

    collect(config.document);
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
    if (value is Map<String, Object?>) {
      return _redactMap(value, hideServers: hideServers);
    }
    if (value is List<Object?>) {
      return <Object?>[
        for (final item in value) redactValue(item, hideServers: hideServers),
      ];
    }
    return value;
  }

  static Map<String, Object?> _redactMap(
    Map<String, Object?> document, {
    required bool hideServers,
  }) =>
      <String, Object?>{
        for (final entry in document.entries)
          entry.key: _redactEntry(entry, hideServers: hideServers),
      };

  static Object? _redactEntry(
    MapEntry<String, Object?> entry, {
    required bool hideServers,
  }) {
    final key = entry.key.toLowerCase();
    if (secretKeys.contains(key)) {
      return _blank(entry.value);
    }
    final value = entry.value;
    if (key == headersKey && value is Map<String, Object?>) {
      return <String, Object?>{
        for (final header in value.entries)
          header.key: _redactHeader(header, hideServers: hideServers),
      };
    }
    if (key == 'url' && value is String) {
      if (hideServers) return Redact.serverPlaceholder;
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
    if (hideServers && serverKeys.contains(key)) {
      return _replaceServer(entry.value);
    }
    return redactValue(entry.value, hideServers: hideServers);
  }

  static Object? _redactHeader(
    MapEntry<String, Object?> header, {
    required bool hideServers,
  }) {
    final name = header.key.toLowerCase();
    if (!plainHeaders.contains(name)) return _blank(header.value);
    if (hideServers && name == 'host') return _replaceServer(header.value);
    return redactValue(header.value, hideServers: hideServers);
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
