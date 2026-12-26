import 'dart:async';
import 'dart:isolate';

import 'package:commy_config/src/commy_link_parser.dart';
import 'package:commy_domain/commy_domain.dart';

/// Runs bulk imports off the UI isolate, keeping single links synchronous.
final class BackgroundLinkParser implements LinkParser {
  final _local = CommyLinkParser();

  /// UTF-16 code units, available in constant time without encoding a copy.
  static const int _backgroundThreshold = 32 * 1024;

  @override
  FutureOr<Result<ParseOutcome, CommyFailure>> parse(String input) {
    if (input.length < _backgroundThreshold) {
      return _local.parse(input);
    }
    return _parseDocument(input);
  }

  // Capture only the input. Parsing must not depend on widgets, a store or
  // any state that belongs to the calling isolate.
  static Future<Result<ParseOutcome, CommyFailure>> _parseDocument(
    String input,
  ) async {
    try {
      return await Isolate.run(
        () => CommyLinkParser().parse(input),
        debugName: 'commy-import',
      );
    } on Object catch (error, stackTrace) {
      return Err(CommyFailure.fromCaught(error, stackTrace));
    }
  }

  @override
  bool canParse(String input) => _local.canParse(input);

  @override
  Result<String, CommyFailure> toLink(ProxyNode node) => _local.toLink(node);
}
