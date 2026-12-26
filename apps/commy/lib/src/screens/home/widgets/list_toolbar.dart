import 'dart:async';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/state/library_providers.dart';
import 'package:commy/src/state/settings_controller.dart';
import 'package:commy/src/widgets/settings_tile.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// A query local to the list or picker, and the shared sort preference.
class ListToolbar extends ConsumerStatefulWidget {
  /// Creates the search controls.
  const ListToolbar({
    required this.query,
    required this.onQueryChanged,
    required this.favoritesOnly,
    required this.onToggleFavorites,
    this.autofocus = false,
    this.singleLine = false,
    super.key,
  });

  /// The search term, including spaces still being typed.
  final String query;

  /// Edits the term.
  final ValueChanged<String> onQueryChanged;

  /// Whether only bookmarked servers are visible.
  final bool favoritesOnly;

  /// Toggles the bookmark filter without changing the query.
  final VoidCallback onToggleFavorites;

  /// True when the user explicitly opened search on a phone.
  final bool autofocus;

  /// Defer controls that need a second line until the keyboard is hidden.
  final bool singleLine;

  @override
  ConsumerState<ListToolbar> createState() => _ListToolbarState();
}

class _ListToolbarState extends ConsumerState<ListToolbar> {
  late final _search = TextEditingController(text: widget.query);

  @override
  void didUpdateWidget(ListToolbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_search.text != widget.query) {
      _search.text = widget.query;
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final spacing = context.spacing;
    final sort = ref.watch(nodeSortProvider);
    final search = SearchField(
      controller: _search,
      autofocus: widget.autofocus,
      hintText: t.common.search,
      clearSemanticLabel: t.a11y.clearField,
      onChanged: widget.onQueryChanged,
      onClear: () => widget.onQueryChanged(''),
    );
    final favoriteAction = widget.favoritesOnly
        ? t.home.search.showAll
        : t.home.search.onlyFavorites;
    final controls = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        CommyIconButton(
          icon: CommyIcons.favorite,
          semanticLabel: favoriteAction,
          tooltip: favoriteAction,
          isSelected: widget.favoritesOnly,
          solidSelection: true,
          onPressed: widget.onToggleFavorites,
        ),
        SizedBox(width: spacing.s2),
        Flexible(
          child: CommyChip(
            label: sortLabel(t, sort),
            icon: CommyIcons.arrowDown,
            isSelected: sort != NodeSort.panel,
            onTap: () => unawaited(SortSheet.show(context)),
          ),
        ),
      ],
    );
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: spacing.s5),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // Leave room for the search glyph, text and the clear button
          // even when a large system font widens the sort control.
          final style = context.typography.captionStrong;
          final scaler = MediaQuery.textScalerOf(context);
          final direction = Directionality.of(context);
          var sortWidth = 0.0;
          for (final option in NodeSort.values) {
            final width = TextPainter.computeWidth(
              text: TextSpan(text: sortLabel(t, option), style: style),
              textDirection: direction,
              textScaler: scaler,
              maxLines: 1,
            );
            if (width > sortWidth) {
              sortWidth = width;
            }
          }
          final minRow = CommySizes.minTapTarget * 4 +
              spacing.s2 * 2 +
              CommySizes.iconInline +
              spacing.s3 * 2 +
              spacing.s1 +
              sortWidth;
          if (constraints.maxWidth < minRow) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                search,
                if (!widget.singleLine) ...[
                  SizedBox(height: spacing.s1),
                  controls,
                ],
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: search),
              SizedBox(width: spacing.s2),
              controls,
            ],
          );
        },
      ),
    );
  }
}

/// The name of [sort] in the current language.
String sortLabel(Translations t, NodeSort sort) => switch (sort) {
      NodeSort.panel => t.home.sort.panel,
      NodeSort.latency => t.home.sort.latency,
      NodeSort.name => t.home.sort.name,
    };

/// Picks how the servers inside each list are ordered.
///
/// One tap chooses and closes: the choice is visible in the list the moment
/// the sheet is gone, which is more confirmation than a second button.
class SortSheet extends ConsumerWidget {
  /// Creates the sheet.
  const SortSheet({super.key});

  /// Opens the sheet.
  static Future<void> show(BuildContext context) {
    return CommySheet.show<void>(
      context: context,
      title: Translations.of(context).home.sort.title,
      builder: (context) => const SortSheet(),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Translations.of(context);
    final spacing = context.spacing;
    final current = ref.watch(nodeSortProvider);

    void choose(NodeSort sort) {
      unawaited(
        ref.read(settingsControllerProvider.notifier).setNodeSort(sort),
      );
      Navigator.of(context).pop();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        SettingsSection(
          children: <Widget>[
            // Radio rows, as every other one-of-several sheet draws them.
            // A tick on the chosen row left the other two with the chevron
            // of a row that opens a screen, and a screen reader heard three
            // buttons rather than one choice of three.
            for (final sort in NodeSort.values)
              SettingsTile(
                title: sortLabel(t, sort),
                selected: sort == current,
                trailing: CommyRadio<NodeSort>(
                  value: sort,
                  groupValue: current,
                  onChanged: (_) => choose(sort),
                ),
                onTap: () => choose(sort),
              ),
          ],
        ),
        SizedBox(height: spacing.s4),
      ],
    );
  }
}
