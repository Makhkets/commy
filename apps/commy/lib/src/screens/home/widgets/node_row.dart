import 'dart:async';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/screens/home/widgets/node_menu_sheet.dart';
import 'package:commy/src/state/tunnel_controller.dart';
import 'package:commy/src/widgets/node_descriptors.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// One server in the list.
///
/// Tapping it never disconnects. When the tunnel is up the controller swaps
/// the outbound inside the running core, which is the difference between
/// changing servers and losing every open connection.
///
/// A node that timed out is dimmed but stays in the list: a server that did
/// not answer one probe is not a server that is gone, and hiding it is a
/// separate, explicit setting (docs/05-ux-flows.md).
///
/// Long-pressing opens [NodeMenuSheet]. It used to measure the node directly,
/// which left copying its link and deleting it with nowhere to be; measuring
/// is now the first row of that menu.
class NodeRow extends ConsumerWidget {
  /// Creates the row.
  const NodeRow({
    required this.node,
    required this.isActive,
    this.groupName,
    this.onChosen,
    super.key,
  });

  /// What joins the parts of a subtitle written out as one string — the
  /// subscription's "2 h ago, auto every 1 h". A comma, not a middle dot:
  /// metadata is joined the way a sentence would join it
  /// (docs/04-design-system.md §12).
  static const String separator = ', ';

  /// The server.
  final ProxyNode node;

  /// Whether this is the chosen server.
  final bool isActive;

  /// The subscription or manual group when this row has no group header.
  final String? groupName;

  /// Called once a tap has chosen this server, after the switch is under way.
  ///
  /// The picker sheet closes itself with it. The list leaves it `null`: there
  /// the row stays where it is and the active bar moving is the whole answer.
  final VoidCallback? onChosen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Translations.of(context);
    // The flag a panel typed into the name is drawn in the flag slot, not
    // left in the text beside an empty one.
    final label = NodeLabel.of(node);
    final status = ref.watch(tunnelStatusProvider);
    return NodeTile(
      name: label.text,
      groupName: groupName,
      descriptors: NodeDescriptors.of(node),
      latency: node.latency,
      countryCode: label.countryCode,
      isActive: isActive,
      isLive: status is TunnelConnected || status is TunnelChecking,
      isReachable: node.latency != null || node.lastCheckedAt == null,
      offlineSemanticLabel: t.a11y.offline,
      favoriteLabel: node.isFavorite ? t.node.favoriteLabel : null,
      onTap: () {
        unawaited(
          ref.read(tunnelControllerProvider.notifier).selectNode(node),
        );
        onChosen?.call();
      },
      onLongPress: () => unawaited(
        NodeMenuSheet.show(context: context, node: node),
      ),
    );
  }
}
