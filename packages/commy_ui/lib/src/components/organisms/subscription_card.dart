import 'package:commy_ui/src/components/atoms/commy_divider.dart';
import 'package:commy_ui/src/components/atoms/commy_icon_button.dart';
import 'package:commy_ui/src/components/atoms/commy_spinner.dart';
import 'package:commy_ui/src/components/commy_focusable.dart';
import 'package:commy_ui/src/components/commy_icons.dart';
import 'package:commy_ui/src/components/commy_tone.dart';
import 'package:commy_ui/src/components/molecules/quota_bar.dart';
import 'package:commy_ui/src/theme/context_extensions.dart';
import 'package:commy_ui/src/tokens/sizes.dart';
import 'package:commy_ui/src/tokens/typography.dart';
import 'package:flutter/material.dart';

/// How healthy a subscription is, as the leading glyph of the card shows it.
///
/// The glyph changes shape with the state, not only colour: a subscription in
/// trouble has to be recognisable without seeing the hue.
enum SubscriptionHealth {
  /// Fetched fine; quota and expiry are comfortable.
  ok,

  /// Nearly out of quota, or close to expiring.
  warning,

  /// The last refresh failed, or the subscription has run out.
  error;

  /// Meaning this state carries. A healthy subscription is neutral: green on
  /// the main screen belongs to the route alone, and a card that is merely
  /// fine has nothing to say in colour.
  CommyTone get tone => switch (this) {
        SubscriptionHealth.ok => CommyTone.neutral,
        SubscriptionHealth.warning => CommyTone.connecting,
        SubscriptionHealth.error => CommyTone.error,
      };

  /// Lucide glyph for this state.
  IconData get icon => switch (this) {
        SubscriptionHealth.ok => CommyIcons.proxy,
        SubscriptionHealth.warning => CommyIcons.warning,
        SubscriptionHealth.error => CommyIcons.error,
      };
}

/// One link the panel advertises: its own web page, a support contact.
///
/// Links live in the footer of [SubscriptionCard] rather than inline with the
/// announcement, so that they stay in one place no matter how much the admin
/// wrote about themselves.
@immutable
class SubscriptionCardLink {
  /// Creates a footer link.
  const SubscriptionCardLink({
    required this.label,
    required this.icon,
    required this.onPressed,
  });

  /// Text of the link. Already translated.
  final String label;

  /// Lucide glyph shown before the label.
  final IconData icon;

  /// What happens on tap. Opening an external page is the app's decision, not
  /// this package's — rule R1 lives above the design system.
  final VoidCallback onPressed;
}

/// A subscription and its nodes, as one card.
///
/// This is the single most important structural decision on the main screen
/// (docs/05-ux-flows.md, scenario 4): one card holds the subscription and
/// its servers, the header above a hairline and the rows below it. Split
/// into a card per node and the list reads as unrelated blocks — nobody can
/// tell which server belongs to which subscription. The card is `surface` on
/// the canvas with the `card` corner and nothing else: no border, no shadow
/// (docs/04-design-system.md §5).
///
/// The header carries **exactly three** actions: refresh, ping every node,
/// and an overflow menu. The first two are pressed often, so they are
/// outside; everything rare — collapse, rename, copy link, update interval,
/// delete — belongs in the menu.
class SubscriptionCard extends StatelessWidget {
  /// Creates a subscription card.
  const SubscriptionCard({
    required this.name,
    required this.refreshLabel,
    required this.pingAllLabel,
    required this.moreLabel,
    this.subtitle,
    this.countLabel,
    this.onCollapse,
    this.collapseLabel,
    this.health = SubscriptionHealth.ok,
    this.healthSemanticLabel,
    this.quotaRatio,
    this.isUnlimited = false,
    this.quotaLabel,
    this.expiryLabel,
    this.quotaSemanticLabel,
    this.announcement,
    this.links = const <SubscriptionCardLink>[],
    this.status = const <Widget>[],
    this.nodes = const <Widget>[],
    this.hasFollowingRows = false,
    this.isCollapsed = false,
    this.isRefreshing = false,
    this.onRefresh,
    this.onPingAll,
    this.onMore,
    super.key,
  });

  /// Name of the subscription, as the user or the panel calls it.
  final String name;

  /// Announced and shown for the refresh action. Already translated.
  final String refreshLabel;

  /// Announced and shown for the "measure every node" action.
  final String pingAllLabel;

  /// Announced and shown for the overflow menu.
  final String moreLabel;

  /// Second line of the header: when it was last fetched and how often it
  /// refreshes itself, for example `2 ч назад · авто 1 ч`. Already composed
  /// and translated by the caller — this package owns no strings.
  final String? subtitle;

  /// Number of servers reported by the app.
  final String? countLabel;

  /// Optional direct collapse action; errors remain visible when folded.
  final VoidCallback? onCollapse;

  /// Translated description of the collapse action.
  final String? collapseLabel;

  /// State of the subscription, drawn as the leading glyph.
  final SubscriptionHealth health;

  /// Announced for that glyph. Without it the glyph is decoration.
  final String? healthSemanticLabel;

  /// Share of the quota already spent, in `0..1`, or `null` when the panel
  /// reported no quota at all. No bar is drawn in that case: inventing one is
  /// worse than showing nothing — unless the panel said the plan has no
  /// ceiling, see [isUnlimited].
  final double? quotaRatio;

  /// Whether the panel reported an unlimited plan. The bar is drawn full and
  /// calm (see `QuotaBar.isUnlimited`).
  final bool isUnlimited;

  /// Volume line under the bar, for example `1,12 ТБ из 2 ТБ`.
  final String? quotaLabel;

  /// Expiry line opposite it, for example `осталось 18 дней`.
  final String? expiryLabel;

  /// One sentence announced in place of the two labels and the bar.
  final String? quotaSemanticLabel;

  /// The free-text line the panel admin wrote for their own users.
  ///
  /// Rendered as-is, on one line, in monospace. Rewriting or truncating it is
  /// not our call: it is often where the support contact actually lives.
  final String? announcement;

  /// Links the panel advertises, shown as a footer panel behind a divider.
  final List<SubscriptionCardLink> links;

  /// Rows saying what the subscription is doing or what its panel said — a
  /// measurement in progress with its Cancel, the notice a panel sends in
  /// place of servers. Drawn between the header and [nodes], separated the
  /// same way, and drawn on a collapsed card too.
  ///
  /// They used to be the first of [nodes] and folded away with the servers:
  /// "measure all" on a collapsed card showed no progress and offered no way
  /// to stop it, and a panel's refusal with its one-tap fix was out of sight
  /// exactly when it was the only thing to see.
  final List<Widget> status;

  /// The node rows, normally `NodeTile`s.
  ///
  /// No hairline between them any more: each `NodeTile` is a rounded, inset
  /// row of its own, and the active one a plate (INCY's look, the owner's
  /// call). The block of them is padded by `space/1` top and bottom, which
  /// with the row's own inset puts the plate as far from the card's edge
  /// vertically as horizontally. One hairline still separates the block
  /// from [status] above it.
  final List<Widget> nodes;

  /// The parent list will render the server rows lazily below this header.
  /// Only the first two corners are rounded in this case.
  final bool hasFollowingRows;

  /// Whether the node rows are folded away. Collapsing lives in the overflow
  /// menu, so this widget only renders the result. [status] stays.
  final bool isCollapsed;

  /// Whether a refresh is running. The refresh button becomes a spinner in
  /// place, which keeps the three actions from shifting sideways.
  final bool isRefreshing;

  /// Refresh handler.
  final VoidCallback? onRefresh;

  /// "Measure every node in this subscription" handler.
  final VoidCallback? onPingAll;

  /// Overflow menu handler.
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final radii = context.radii;
    final spacing = context.spacing;
    final shown = isCollapsed ? const <Widget>[] : nodes;
    final continues = hasFollowingRows && !isCollapsed;

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: colors.bgSurface,
        borderRadius: continues
            ? BorderRadius.vertical(top: radii.cardAll.topLeft)
            : radii.cardAll,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _Header(
            name: name,
            subtitle: subtitle,
            countLabel: countLabel,
            onCollapse: onCollapse,
            collapseLabel: collapseLabel,
            isCollapsed: isCollapsed,
            health: health,
            healthSemanticLabel: healthSemanticLabel,
            quotaRatio: quotaRatio,
            isUnlimited: isUnlimited,
            quotaLabel: quotaLabel,
            expiryLabel: expiryLabel,
            quotaSemanticLabel: quotaSemanticLabel,
            announcement: announcement,
            links: links,
            refreshLabel: refreshLabel,
            pingAllLabel: pingAllLabel,
            moreLabel: moreLabel,
            isRefreshing: isRefreshing,
            onRefresh: onRefresh,
            onPingAll: onPingAll,
            onMore: onMore,
          ),
          for (var index = 0; index < status.length; index++) ...<Widget>[
            CommyDivider(indent: spacing.s4),
            status[index],
          ],
          if (continues) ...<Widget>[
            CommyDivider(indent: spacing.s4),
            SizedBox(height: spacing.s1),
          ] else if (shown.isNotEmpty) ...<Widget>[
            CommyDivider(indent: spacing.s4),
            Padding(
              padding: EdgeInsets.symmetric(vertical: spacing.s1),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: shown,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Everything above the servers: title, actions, quota, the admin's own line
/// and the footer of links.
class _Header extends StatelessWidget {
  const _Header({
    required this.name,
    required this.subtitle,
    required this.countLabel,
    required this.onCollapse,
    required this.collapseLabel,
    required this.isCollapsed,
    required this.health,
    required this.healthSemanticLabel,
    required this.quotaRatio,
    required this.isUnlimited,
    required this.quotaLabel,
    required this.expiryLabel,
    required this.quotaSemanticLabel,
    required this.announcement,
    required this.links,
    required this.refreshLabel,
    required this.pingAllLabel,
    required this.moreLabel,
    required this.isRefreshing,
    required this.onRefresh,
    required this.onPingAll,
    required this.onMore,
  });

  final String name;
  final String? subtitle;
  final String? countLabel;
  final VoidCallback? onCollapse;
  final String? collapseLabel;
  final bool isCollapsed;
  final SubscriptionHealth health;
  final String? healthSemanticLabel;
  final double? quotaRatio;
  final bool isUnlimited;
  final String? quotaLabel;
  final String? expiryLabel;
  final String? quotaSemanticLabel;
  final String? announcement;
  final List<SubscriptionCardLink> links;
  final String refreshLabel;
  final String pingAllLabel;
  final String moreLabel;
  final bool isRefreshing;
  final VoidCallback? onRefresh;
  final VoidCallback? onPingAll;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final spacing = context.spacing;
    final type = context.typography;
    final ratio = quotaRatio;
    final volume = quotaLabel;
    final expiry = expiryLabel;
    final note = announcement;
    final hasLabels = volume != null || expiry != null;

    return Material(
      type: MaterialType.transparency,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: EdgeInsetsDirectional.only(
              start: spacing.s4,
              top: spacing.s2,
              end: spacing.s1,
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final title = Row(
                  children: <Widget>[
                    Icon(
                      health.icon,
                      size: CommySizes.iconInline,
                      color: health.tone.foreground(colors),
                      semanticLabel: healthSemanticLabel,
                    ),
                    SizedBox(width: spacing.s2),
                    Expanded(
                      child: Semantics(
                        button: onCollapse != null,
                        label: collapseLabel,
                        expanded: !isCollapsed,
                        child: InkWell(
                          onTap: onCollapse,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minHeight: CommySizes.minTapTarget,
                            ),
                            child: Row(
                              children: <Widget>[
                                Expanded(
                                  child: Text(
                                    name,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: type.captionStrong
                                        .copyWith(color: colors.textPrimary),
                                  ),
                                ),
                                if (onCollapse != null)
                                  Icon(
                                    isCollapsed
                                        ? CommyIcons.chevronDown
                                        : CommyIcons.chevronUp,
                                    size: CommySizes.iconInline,
                                    color: colors.textSecondary,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
                final actions = <Widget>[
                  if (isRefreshing)
                    SizedBox(
                      width: CommySizes.iconButtonSize,
                      height: CommySizes.iconButtonSize,
                      child: Center(
                        child: CommySpinner(semanticLabel: refreshLabel),
                      ),
                    )
                  else if (onRefresh != null)
                    CommyIconButton(
                      icon: CommyIcons.refresh,
                      onPressed: onRefresh,
                      semanticLabel: refreshLabel,
                      tooltip: refreshLabel,
                    ),
                  if (onPingAll != null)
                    CommyIconButton(
                      icon: CommyIcons.diagnostics,
                      onPressed: onPingAll,
                      semanticLabel: pingAllLabel,
                      tooltip: pingAllLabel,
                    ),
                  if (onMore != null)
                    CommyIconButton(
                      icon: CommyIcons.more,
                      onPressed: onMore,
                      semanticLabel: moreLabel,
                      tooltip: moreLabel,
                    ),
                ];
                // Preserve both lines of the name on narrow screens. The
                // action buttons stay at their full touch size in either row.
                final labelWidth = MediaQuery.textScalerOf(context)
                        .scale(type.captionStrong.fontSize!) *
                    7;
                final room = constraints.maxWidth -
                    actions.length * CommySizes.iconButtonSize -
                    CommySizes.iconInline * 2 -
                    spacing.s2;
                if (actions.isNotEmpty && room < labelWidth) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [title, Wrap(children: actions)],
                  );
                }
                return Row(children: [Expanded(child: title), ...actions]);
              },
            ),
          ),
          if (ratio != null && !isUnlimited)
            Padding(
              padding: EdgeInsets.symmetric(horizontal: spacing.s4),
              child: QuotaBar(
                ratio: ratio,
                isUnlimited: isUnlimited,
                semanticLabel: quotaSemanticLabel,
              ),
            ),
          if (hasLabels)
            Padding(
              padding: EdgeInsetsDirectional.only(
                start: spacing.s4,
                top: spacing.s2,
                end: spacing.s4,
              ),
              child: Wrap(
                spacing: spacing.s2,
                runSpacing: spacing.s1,
                alignment: WrapAlignment.spaceBetween,
                children: <Widget>[
                  if (volume != null)
                    Text(
                      volume,
                      style: type.captionStrong.copyWith(
                        color: colors.textPrimary,
                        fontFeatures: CommyTypography.tabular,
                      ),
                    ),
                  if (expiry != null)
                    Text(
                      expiry,
                      style: type.caption.copyWith(color: colors.textSecondary),
                    ),
                ],
              ),
            ),
          // The gap that used to sit below the notice now sits inside it,
          // as the lower half of the tap target. Same pixels, 52pt to hit.
          if (note != null)
            _Announcement(note)
          else
            SizedBox(height: spacing.s3),
          if (links.isNotEmpty) ...<Widget>[
            CommyDivider(indent: spacing.s4),
            Row(
              children: <Widget>[
                for (final link in links)
                  Expanded(child: _ProviderLink(link: link)),
              ],
            ),
          ],
          if (subtitle != null || countLabel != null)
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: spacing.s4,
                vertical: spacing.s2,
              ),
              child: Wrap(
                spacing: spacing.s3,
                runSpacing: spacing.s1,
                alignment: WrapAlignment.spaceBetween,
                children: <Widget>[
                  if (subtitle != null)
                    Text(
                      subtitle!,
                      style:
                          type.footnote.copyWith(color: colors.textSecondary),
                    ),
                  if (countLabel != null)
                    Text(
                      countLabel!,
                      style:
                          type.footnote.copyWith(color: colors.textSecondary),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// One footer link. A full-width, 48 dp tap target — these are pressed with a
/// thumb, at the bottom of a card, often in a hurry.
class _ProviderLink extends StatelessWidget {
  const _ProviderLink({required this.link});

  final SubscriptionCardLink link;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final spacing = context.spacing;

    return Semantics(
      button: true,
      label: link.label,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: link.onPressed,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: CommySizes.minTapTarget,
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: spacing.s3,
                vertical: spacing.s2,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Icon(
                    link.icon,
                    size: CommySizes.iconInline,
                    color: colors.textSecondary,
                  ),
                  SizedBox(width: spacing.s2),
                  Flexible(
                    child: Text(
                      link.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.typography.captionStrong.copyWith(
                        color: colors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The panel's own message to its users, one line until asked for the rest.
///
/// It used to be one line, full stop: a 529-character notice about tonight's
/// maintenance arrived, was stored, and showed 45 characters of itself with
/// no way anywhere in the app to read the rest. This is the only channel the
/// person who runs the panel has, so the text has to be reachable — and it
/// cannot be reachable by pushing the server list off the screen, which is
/// why the default is still one line.
///
/// The state is local on purpose. Which notice a user has read is not worth a
/// column in the database, and reopening the screen on the short form is the
/// right default anyway.
class _Announcement extends StatefulWidget {
  const _Announcement(this.note);

  final String note;

  @override
  State<_Announcement> createState() => _AnnouncementState();
}

class _AnnouncementState extends State<_Announcement> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final spacing = context.spacing;

    void toggle() => setState(() => _expanded = !_expanded);

    return Semantics(
      button: true,
      expanded: _expanded,
      child: CommyFocusable(
        onActivate: toggle,
        builder: (context, {required isFocused}) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: toggle,
          // Drawn over the row, inside its bounds: the card clips anything
          // past them.
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: context.radii.xsAll,
              border: CommyFocusable.ring(colors, isFocused: isFocused),
            ),
            child: Padding(
              padding: EdgeInsetsDirectional.only(
                start: spacing.s4,
                top: spacing.s2,
                end: spacing.s4,
                bottom: spacing.s3,
              ),
              // No `minHeight` here, and not for want of the rule: two lines
              // of `caption` plus this padding clear the 48 dp floor on
              // their own, and a constraint on top of that only padded the
              // card with air.
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(
                    child: Text(
                      widget.note,
                      // Two lines collapsed, not one: it is the difference
                      // between "Уважаемые пользователи! 24 сент…" and a
                      // sentence a person can act on, and it costs one line
                      // of a card that is 250pt tall.
                      maxLines: _expanded ? null : 2,
                      overflow:
                          _expanded ? TextOverflow.clip : TextOverflow.ellipsis,
                      // Secondary: it is the one line the panel's admin gets
                      // to say anything — often where the support contact
                      // is. Inter, not the monospace it used to be: this is
                      // words, not code (docs/04-design-system.md §3).
                      style: context.typography.caption
                          .copyWith(color: colors.textSecondary),
                    ),
                  ),
                  SizedBox(width: spacing.s2),
                  Icon(
                    _expanded ? CommyIcons.chevronUp : CommyIcons.chevronDown,
                    size: CommySizes.iconInline,
                    color: colors.textTertiary,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
