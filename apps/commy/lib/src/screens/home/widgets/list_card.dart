import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';

/// One surface on the home screen. A long card is split into siblings in
/// the outer ListView so off-screen rows have no layout or paint cost.
class ListCard extends StatelessWidget {
  /// One self-contained block, or the top of a group.
  const ListCard({
    required this.child,
    this.endsGroup = true,
    super.key,
  })  : startsGroup = true,
        insetOnly = false;

  /// The subscription header draws its own surface.
  const ListCard.inset({required this.child, super.key})
      : startsGroup = true,
        endsGroup = true,
        insetOnly = true;

  /// A row, normally continuing the surface of an earlier header.
  const ListCard.row({
    required this.child,
    required this.endsGroup,
    this.startsGroup = false,
    super.key,
  }) : insetOnly = false;

  /// Content of this part of the list.
  final Widget child;

  /// Whether this piece owns the top corners.
  final bool startsGroup;

  /// Whether this piece owns the bottom corners.
  final bool endsGroup;

  /// Whether the child supplies its own surface.
  final bool insetOnly;

  @override
  Widget build(BuildContext context) {
    final spacing = context.spacing;
    final corner = context.radii.cardAll.topLeft;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: spacing.s5),
      child: insetOnly
          ? child
          : Container(
              clipBehavior:
                  startsGroup || endsGroup ? Clip.antiAlias : Clip.none,
              decoration: BoxDecoration(
                color: context.colors.bgSurface,
                borderRadius: BorderRadius.vertical(
                  top: startsGroup ? corner : Radius.zero,
                  bottom: endsGroup ? corner : Radius.zero,
                ),
              ),
              padding: EdgeInsets.only(
                bottom: !startsGroup && endsGroup ? spacing.s1 : spacing.s0,
              ),
              child: child,
            ),
    );
  }
}
