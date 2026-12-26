import 'dart:async';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/screens/home/widgets/auto_row.dart';
import 'package:commy/src/screens/home/widgets/list_toolbar.dart';
import 'package:commy/src/screens/home/widgets/node_row.dart';
import 'package:commy/src/screens/home/widgets/node_search_empty.dart';
import 'package:commy/src/state/library_providers.dart';
import 'package:commy/src/state/tunnel_controller.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Starts in the active subscription. The user can expand the scope
/// and search without changing the filters or the fold state on Home.
/// A pick uses the same server switch as a tap in the library.
class NodePickerSheet extends ConsumerStatefulWidget {
  /// Creates the sheet body.
  const NodePickerSheet({
    this.everyServer = false,
    this.connectOnPick = false,
    super.key,
  });

  /// Whether to list every server rather than those of the chosen server's
  /// own subscription. The failure banner asks for it: when a panel is down
  /// all of its servers fail together, and the way out is another panel's.
  final bool everyServer;

  /// Whether a pick also connects. The failure banner asks for it too: a
  /// server picked as the way out of a failed connect is a server to connect
  /// to, and a pick that only moved the selection left the old failure on
  /// screen with nothing happening.
  final bool connectOnPick;

  /// Opens the picker as a bottom sheet, or a dialog on a wide window.
  static Future<void> show(
    BuildContext context, {
    bool everyServer = false,
    bool connectOnPick = false,
  }) {
    return CommySheet.show<void>(
      context: context,
      builder: (context) => NodePickerSheet(
        everyServer: everyServer,
        connectOnPick: connectOnPick,
      ),
    );
  }

  /// Whether there is anything to pick between.
  ///
  /// The same condition the home list uses for its Auto row and toolbar: one
  /// server is not a choice, and a chevron over it would open a list of the
  /// row the chip already names.
  static bool isOffered(List<ProxyNode> nodes) => nodes.length > 1;

  @override
  ConsumerState<NodePickerSheet> createState() => _NodePickerSheetState();
}

class _NodePickerSheetState extends ConsumerState<NodePickerSheet> {
  String _query = '';
  bool _favoritesOnly = false;
  bool _includeHidden = false;
  bool _allSubscriptions = false;

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final colors = context.colors;
    final spacing = context.spacing;
    final all = ref.watch(nodesProvider).value ?? const <ProxyNode>[];
    final selected = ref.watch(selectedNodeProvider);
    final anchor = widget.everyServer || _allSubscriptions ? null : selected;
    final activeId = ref.watch(activeNodeIdProvider);
    final settings = ref.watch(settingsProvider).value;

    final scoped = anchor == null
        ? all
        : <ProxyNode>[
            for (final node in all)
              if (node.subscriptionId == anchor.subscriptionId) node,
          ];
    final offered = NodePickerSheet.isOffered(all);
    final filter = NodeFilter(
      hideUnavailable: !_includeHidden && (settings?.hideUnavailable ?? false),
      sort: settings?.nodeSort ?? NodeSort.panel,
    ).search(
      offered ? _query : '',
      favoritesOnly: offered && _favoritesOnly,
    );
    final subscriptions =
        ref.watch(subscriptionsProvider).value ?? const <Subscription>[];
    final names = <String?, String>{
      null: t.home.manualGroup,
      for (final sub in subscriptions) sub.id: sub.name,
    };
    // Keep ownership visible after filtering down to a single match. Two
    // providers may use exactly the same server names and protocols.
    final mixed = anchor == null &&
        scoped.isNotEmpty &&
        scoped
            .any((node) => node.subscriptionId != scoped.first.subscriptionId);
    final shown = filter.apply(scoped, subscriptionNames: names);
    final hidden = filter.hiddenUnavailable(scoped);
    final auto = offered &&
        !filter.isSearching &&
        (settings?.isLatencyProbeEnabled ?? false);
    final canWiden = !widget.everyServer &&
        selected != null &&
        all.any((n) => n.subscriptionId != selected.subscriptionId);

    void close() => Navigator.of(context).pop();

    /// Closes the sheet and, from the failure banner, connects to [nodeId]
    /// — or to whatever Auto picks when it is `null`.
    VoidCallback chosen({String? nodeId}) {
      if (!widget.connectOnPick) {
        return close;
      }
      final tunnel = ref.read(tunnelControllerProvider.notifier);
      return () {
        close();
        unawaited(tunnel.connect(nodeId: nodeId));
      };
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Padding(
          padding: EdgeInsets.symmetric(horizontal: spacing.s5),
          child: Semantics(
            header: true,
            child: Text(
              anchor == null
                  ? t.home.selectNode
                  : names[anchor.subscriptionId] ?? t.home.selectNode,
              style: context.typography.title2.copyWith(
                color: colors.textPrimary,
              ),
            ),
          ),
        ),
        SizedBox(height: spacing.s3),
        if (offered) ...[
          ListToolbar(
            query: _query,
            favoritesOnly: _favoritesOnly,
            onQueryChanged: (value) => setState(() => _query = value),
            onToggleFavorites: () =>
                setState(() => _favoritesOnly = !_favoritesOnly),
          ),
          SizedBox(height: spacing.s2),
        ],
        if (canWiden)
          Padding(
            padding: EdgeInsets.symmetric(horizontal: spacing.s5),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: CommyChip(
                label: t.home.search.otherGroups,
                isSelected: _allSubscriptions,
                onTap: () =>
                    setState(() => _allSubscriptions = !_allSubscriptions),
              ),
            ),
          ),
        if (shown.isEmpty && filter.isSearching)
          NodeSearchEmpty(
            favoritesOnly: _favoritesOnly,
            hasFavorites: scoped.any((node) => node.isFavorite),
            onClear: () => setState(() {
              _query = '';
              _favoritesOnly = false;
            }),
          ),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: (MediaQuery.sizeOf(context).height -
                        MediaQuery.viewInsetsOf(context).bottom)
                    .clamp(0, double.infinity) *
                _maxHeightShare,
          ),
          child: ListView.builder(
            key: ValueKey((_query, _favoritesOnly, _allSubscriptions)),
            primary: false,
            shrinkWrap: true,
            padding: EdgeInsets.symmetric(horizontal: spacing.s2),
            itemCount: shown.length + (auto ? 1 : 0),
            itemBuilder: (_, index) {
              if (auto && index == 0) {
                return AutoRow(onChosen: chosen());
              }
              final node = shown[auto ? index - 1 : index];
              return NodeRow(
                node: node,
                groupName: mixed ? names[node.subscriptionId] : null,
                isActive: node.id == activeId,
                onChosen: chosen(nodeId: node.id),
              );
            },
          ),
        ),
        if (hidden > 0)
          CommyButton(
            label: '${t.home.hiddenCount(count: hidden)}, ${t.home.showHidden}',
            variant: CommyButtonVariant.ghost,
            onPressed: () => setState(() => _includeHidden = true),
          ),
      ],
    );
  }

  /// How much of the window the list may take before it scrolls.
  ///
  /// A share of the window rather than a spacing token: it is a proportion,
  /// and it has to leave the scrim — the way out — visible above the sheet.
  static const double _maxHeightShare = 0.6;
}
