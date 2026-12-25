import 'package:commy/gen/strings.g.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';

/// Always offers a way back to the full list, including after the last
/// bookmark was removed while looking only at favorites.
class NodeSearchEmpty extends StatelessWidget {
  /// Creates the result.
  const NodeSearchEmpty({
    required this.favoritesOnly,
    required this.hasFavorites,
    required this.onClear,
    super.key,
  });

  /// Whether a bookmark is required for a match.
  final bool favoritesOnly;

  /// Whether any servers in scope are bookmarked.
  final bool hasFavorites;

  /// Clears the query and the favorites filter.
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context).home.search;
    final empty = favoritesOnly && !hasFavorites;
    return EmptyState(
      icon: favoritesOnly ? CommyIcons.favorite : CommyIcons.search,
      title: empty ? t.noFavorites : t.nothing,
      message: empty
          ? t.howToFavorite
          : favoritesOnly
              ? t.noFavoriteMatch
              : t.nothingBody,
      actionLabel: favoritesOnly ? t.showAll : t.clear,
      onAction: onClear,
    );
  }
}
