/// Public service addresses may be saved in preferences. Never accept
/// credentials, fragments, tracking parameters or opaque access links.
enum ServiceEndpoint {
  /// The on-demand IP lookup accepts HTTPS only.
  ip,

  /// The connectivity test also supports the core's HTTP 204 probes.
  latency;

  /// The safe value for persisted settings. An invalid configured destination
  /// cannot silently opt a user into the default service.
  String stored(Object? input) =>
      input is String ? parse(input)?.toString() ?? '' : '';

  /// Validates an absolute public service URL without making a request.
  Uri? parse(String input) {
    final value = input.trim();
    // Uri normalizes a trailing colon away and its port getter can throw
    // for an arbitrarily large integer. Check the original authority first.
    if (!_address.hasMatch(value)) {
      return null;
    }
    final uri = Uri.tryParse(value);
    if (uri == null ||
        (uri.scheme != 'https' && !(this == latency && uri.scheme == 'http')) ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.port < 1 ||
        uri.port > 65535 ||
        uri.host.length > 253 ||
        !(uri.host.contains(':') ||
            uri.host.split('.').every(_hostPart.hasMatch)) ||
        uri.pathSegments.any(_privateSegment.hasMatch)) {
      return null;
    }
    return uri;
  }

  static final _address = RegExp(
    r'^https?://(?:[a-z0-9.-]+|\[[0-9a-f:.]+\])(?::[0-9]{1,5})?'
    r'(?:/[a-z0-9_.~-]*)*$',
    caseSensitive: false,
  );
  static final _hostPart = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
  static final _privateSegment = RegExp(
    r'^(?:sub|subscribe|subscription|token|key|[a-z0-9_-]{32,})$',
    caseSensitive: false,
  );
}
