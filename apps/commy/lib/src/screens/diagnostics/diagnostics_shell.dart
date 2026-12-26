import 'dart:async';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/router/app_routes.dart';
import 'package:commy/src/router/app_sections.dart';
import 'package:commy/src/widgets/settings_tile.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

/// The frame the four diagnostics tabs share.
///
/// The tabs are routes rather than a `TabBarView` so that an error banner
/// anywhere in the app can send the user to exactly one of them — "открыть
/// логи" has to land on the logs, not on whichever tab happened to be last.
class DiagnosticsShell extends StatelessWidget {
  /// Creates the frame.
  const DiagnosticsShell({
    required this.route,
    required this.child,
    this.actions = const <Widget>[],
    this.onBack,
    super.key,
  });

  /// Which tab is showing.
  final String route;

  /// The tab body.
  final Widget child;

  /// Controls for the app bar, at most two.
  final List<Widget> actions;

  /// Overrides navigation while a tab is in a transient mode such as Find.
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final spacing = context.spacing;

    return AdaptiveScaffold(
      destinations: AppSection.destinationsFor(t),
      selectedIndex: AppSection.diagnostics.index,
      onDestinationSelected: (index) => AppSection.select(context, index),
      appBar: CommyAppBar.section(
        title: t.diagnostics.title,
        backSemanticLabel: t.a11y.back,
        onBack: onBack ?? () => context.go(AppRoutes.settings),
        actions: actions,
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          const tap = CommySizes.minTapTarget;
          final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
          final short = constraints.maxHeight < tap * 6;
          final vertical = short ? spacing.s1 : spacing.s4;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (constraints.maxHeight >= tap * 3 && !(short && keyboard))
                Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: spacing.s4,
                    vertical: vertical,
                  ),
                  child: _Tabs(route: route),
                ),
              Expanded(child: child),
            ],
          );
        },
      ),
    );
  }
}

class _Tabs extends StatelessWidget {
  const _Tabs({required this.route});

  final String route;

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context).diagnostics;
    final labels = {
      AppRoutes.diagnosticsLogs: t.logs,
      AppRoutes.diagnosticsConnections: t.connections,
      AppRoutes.diagnosticsConfig: t.config,
      AppRoutes.diagnosticsStats: t.stats,
    };

    void select(String next) {
      if (next != route) context.go(next);
    }

    return SegmentedControl<String>(
      value: route,
      segments: [
        for (final tab in labels.entries)
          SegmentedControlItem<String>(value: tab.key, label: tab.value),
      ],
      onChanged: select,
      overflowBuilder: (context) => CommyButton(
        label: labels[route]!,
        variant: CommyButtonVariant.secondary,
        icon: CommyIcons.chevronDown,
        onPressed: () => unawaited(_choose(context, labels)),
      ),
    );
  }

  Future<void> _choose(BuildContext context, Map<String, String> labels) async {
    final next = await CommySheet.show<String>(
      context: context,
      title: Translations.of(context).diagnostics.title,
      builder: (context) => Padding(
        padding: EdgeInsets.only(bottom: context.spacing.s4),
        child: SettingsSection(
          children: [
            for (final tab in labels.entries)
              SettingsTile(
                title: tab.value,
                selected: tab.key == route,
                trailing: CommyRadio<String>(
                  value: tab.key,
                  groupValue: route,
                  onChanged: (_) => Navigator.of(context).pop(tab.key),
                ),
                onTap: () => Navigator.of(context).pop(tab.key),
              ),
          ],
        ),
      ),
    );
    if (context.mounted && next != null && next != route) context.go(next);
  }
}
