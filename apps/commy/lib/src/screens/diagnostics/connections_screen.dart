import 'dart:async';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/router/app_routes.dart';
import 'package:commy/src/screens/diagnostics/connection_sheet.dart';
import 'package:commy/src/screens/diagnostics/diagnostics_shell.dart';
import 'package:commy/src/state/library_providers.dart';
import 'package:commy/src/state/tunnel_controller.dart';
import 'package:commy/src/widgets/async_section.dart';
import 'package:commy/src/widgets/settings_tile.dart';
import 'package:commy_config/commy_config.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

/// Open connections. Never show an earlier session's destinations after
/// the tunnel goes down, even when the final empty snapshot never arrives.
class ConnectionsScreen extends ConsumerWidget {
  /// Creates the screen.
  const ConnectionsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Translations.of(context);
    // A rejected reload can put an error on Home while the previous
    // configuration is still active. The core owns this snapshot.
    final active = switch (ref.watch(coreStatusProvider).value) {
      TunnelConnected() || TunnelChecking() => true,
      _ => false,
    };

    Widget empty() => EmptyState(
          icon: CommyIcons.offline,
          title: t.diagnostics.connectionsEmpty,
          message: t.diagnostics.connectionsEmptyBody,
          actionLabel: active ? t.diagnostics.refresh : t.diagnostics.goConnect,
          onAction: active
              ? () => ref.invalidate(connectionsProvider)
              : () => context.go(AppRoutes.home),
        );

    return DiagnosticsShell(
      route: AppRoutes.diagnosticsConnections,
      child: active
          ? AsyncSection<List<ConnectionInfo>>(
              value: ref.watch(connectionsProvider),
              skeleton: const ListSkeleton(rows: 6),
              onRetry: () => ref.invalidate(connectionsProvider),
              builder: (_, all) =>
                  _ConnectionList(connections: all, empty: empty),
            )
          : empty(),
    );
  }
}

// Re-index only when the library changes, not on every traffic tick.
final Provider<Map<String, String>> _serverNames =
    Provider.autoDispose<Map<String, String>>((ref) {
  final nodes = ref.watch(nodesProvider).value ?? const <ProxyNode>[];
  return {
    for (final node in nodes)
      SingBoxTags.forNode(node): NodeLabel.of(node).text,
  };
});

enum _Order {
  current,
  newest,
  volume,
  host;

  String label(Translations t) => switch (this) {
        current => t.diagnostics.orderCurrent,
        newest => t.diagnostics.orderTime,
        volume => t.diagnostics.orderBytes,
        host => t.diagnostics.orderAddress,
      };

  int compare(ConnectionInfo left, ConnectionInfo right) {
    final order = switch (this) {
      current => 0,
      newest => right.start.compareTo(left.start),
      volume => right.totalBytes.compareTo(left.totalBytes),
      host => left.host.toLowerCase().compareTo(right.host.toLowerCase()),
    };
    return order == 0 ? left.id.compareTo(right.id) : order;
  }
}

class _ConnectionList extends ConsumerStatefulWidget {
  const _ConnectionList({required this.connections, required this.empty});

  final List<ConnectionInfo> connections;
  final Widget Function() empty;

  @override
  ConsumerState<_ConnectionList> createState() => _ConnectionListState();
}

class _ConnectionListState extends ConsumerState<_ConnectionList> {
  final _field = TextEditingController();
  static final _spaces = RegExp(r'\s+');
  String _query = '';
  _Order _order = _Order.current;
  late bool _hadData = widget.connections.isNotEmpty;

  @override
  void didUpdateWidget(_ConnectionList oldWidget) {
    super.didUpdateWidget(oldWidget);
    _hadData |= widget.connections.isNotEmpty;
  }

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  void _edit(String value) {
    setState(() => _query = value.trim().toLowerCase());
  }

  void _clear() {
    _field.clear();
    _edit('');
  }

  List<ConnectionInfo> _visible(Map<String, String> names) {
    final all = widget.connections;
    if (_query.isEmpty && _order == _Order.current) {
      return all;
    }
    final terms = _query.split(_spaces);
    bool matches(ConnectionInfo entry) {
      final fields = [
        entry.host,
        entry.network,
        entry.rule,
        entry.outbound,
        if (names[entry.outbound] case final name?) name,
      ].join(' ').toLowerCase();
      return terms.every(fields.contains);
    }

    final visible = _query.isEmpty ? all.toList() : all.where(matches).toList();
    if (_order != _Order.current) {
      visible.sort(_order.compare);
    }
    return visible;
  }

  Future<void> _selectOrder(BuildContext context) async {
    final t = Translations.of(context);
    final result = await CommySheet.show<_Order>(
      context: context,
      title: t.diagnostics.connectionOrder,
      builder: (context) => Padding(
        padding: EdgeInsets.only(bottom: context.spacing.s4),
        child: SettingsSection(
          children: [
            for (final order in _Order.values)
              SettingsTile(
                title: order.label(t),
                selected: order == _order,
                trailing: CommyRadio<_Order>(
                  value: order,
                  groupValue: _order,
                  onChanged: (_) => Navigator.of(context).pop(order),
                ),
                onTap: () => Navigator.of(context).pop(order),
              ),
          ],
        ),
      ),
    );
    if (result != null && mounted) {
      setState(() => _order = result);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_hadData) {
      return widget.empty();
    }
    final t = Translations.of(context);
    final labels = t.diagnostics;
    final spacing = context.spacing;
    final names = ref.watch(_serverNames);
    final rows = _visible(names);
    final count = _query.isEmpty
        ? labels.connectionCount(count: rows.length)
        : labels.connectionMatches(
            shown: rows.length,
            total: widget.connections.length,
          );
    final now = ref.watch(clockProvider).value ?? DateTime.now();
    return Column(
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: spacing.s4),
          child: SearchField(
            controller: _field,
            hintText: labels.findConnection,
            clearSemanticLabel: t.a11y.clearField,
            onChanged: _edit,
            onClear: _clear,
          ),
        ),
        Expanded(
          child: ListView.builder(
            key: ValueKey((_order, _query)),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: EdgeInsets.only(bottom: spacing.s10),
            itemCount: rows.isEmpty ? 2 : rows.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) {
                return Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: spacing.s4,
                    vertical: spacing.s2,
                  ),
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: spacing.s2,
                    children: [
                      Text(
                        count,
                        style: context.typography.captionStrong.copyWith(
                          color: context.colors.textSecondary,
                        ),
                      ),
                      CommyChip(
                        label: _order.label(t),
                        icon: CommyIcons.arrowDown,
                        isSelected: _order != _Order.current,
                        onTap: () => unawaited(_selectOrder(context)),
                      ),
                    ],
                  ),
                );
              }
              if (rows.isEmpty) {
                if (_query.isEmpty) {
                  return widget.empty();
                }
                return EmptyState(
                  icon: CommyIcons.search,
                  title: labels.connectionNoMatch,
                  message: labels.connectionNoMatchHint,
                  actionLabel: labels.connectionReset,
                  onAction: _clear,
                );
              }
              final entry = rows[index - 1];
              final age = entry.ageAt(now);
              final serverName = names[entry.outbound];
              return Column(
                key: ValueKey(entry.id),
                children: [
                  if (index > 1) const CommyDivider(),
                  ConnectionRow(
                    connection: entry.copyWith(
                      host: entry.host.isEmpty ? t.common.dash : entry.host,
                      rule: entry.rule.isEmpty ? labels.noRule : entry.rule,
                      outbound: entry.outbound.isEmpty
                          ? t.common.dash
                          : serverName ?? entry.outbound,
                    ),
                    age: age.isNegative ? Duration.zero : age,
                    onTap: () => unawaited(
                      ConnectionSheet.show(
                        context,
                        entry,
                        now,
                        serverName: serverName,
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}
