import 'package:commy_domain/src/core/structural.dart';
import 'package:commy_domain/src/entities/import_failure.dart';
import 'package:commy_domain/src/entities/proxy_node.dart';

/// What came out of parsing user input: the nodes, and what went wrong.
///
/// A parse never fails as a whole because part of the input was junk. Real
/// subscriptions contain duplicates and broken entries, and half a list must
/// not sink the import (docs/06-data-model.md, "Правила парсера").
class ParseOutcome {
  /// Creates an outcome.
  const ParseOutcome({
    this.nodes = const <ProxyNode>[],
    this.failures = const <ImportFailure>[],
    this.hasXrayBalancers = false,
  });

  /// Collects a batch in one pass, preserving the order of each list.
  ///
  /// A panel may send thousands of separate JSON documents. Repeatedly
  /// merging a growing prefix would copy every previous server each time.
  factory ParseOutcome.combine(Iterable<ParseOutcome> parts) {
    final nodes = <ProxyNode>[];
    final failures = <ImportFailure>[];
    var hasXrayBalancers = false;
    for (final part in parts) {
      nodes.addAll(part.nodes);
      failures.addAll(part.failures);
      hasXrayBalancers = hasXrayBalancers || part.hasXrayBalancers;
    }
    return ParseOutcome(
      nodes: nodes,
      failures: failures,
      hasXrayBalancers: hasXrayBalancers,
    );
  }

  /// An outcome with nothing in it.
  static const ParseOutcome empty = ParseOutcome();

  /// Everything that parsed.
  final List<ProxyNode> nodes;

  /// Everything that did not, with a reason attached.
  final List<ImportFailure> failures;

  /// Xray routing groups whose members were imported as individual servers.
  /// This is a notice for the import report, never a skipped server.
  final bool hasXrayBalancers;

  /// Whether anything at all was imported.
  bool get hasNodes => nodes.isNotEmpty;

  /// Whether anything was skipped.
  bool get hasFailures => failures.isNotEmpty;

  /// Merges two outcomes, keeping the order of both.
  ParseOutcome merge(ParseOutcome other) => ParseOutcome.combine([this, other]);

  /// Returns a copy with the given fields replaced.
  ParseOutcome copyWith({
    List<ProxyNode>? nodes,
    List<ImportFailure>? failures,
    bool? hasXrayBalancers,
  }) {
    return ParseOutcome(
      nodes: nodes ?? this.nodes,
      failures: failures ?? this.failures,
      hasXrayBalancers: hasXrayBalancers ?? this.hasXrayBalancers,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ParseOutcome &&
          other.hasXrayBalancers == hasXrayBalancers &&
          Structural.listEquals(other.nodes, nodes) &&
          Structural.listEquals(other.failures, failures);

  @override
  int get hashCode => Object.hash(
        Structural.listHash(nodes),
        Structural.listHash(failures),
        hasXrayBalancers,
      );

  @override
  String toString() =>
      'ParseOutcome(${nodes.length} nodes, ${failures.length} failures)';
}
