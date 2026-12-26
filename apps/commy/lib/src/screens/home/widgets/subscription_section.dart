import 'dart:async';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/i18n/failure_text.dart';
import 'package:commy/src/i18n/relative_time.dart';
import 'package:commy/src/i18n/translations_locale.dart';
import 'package:commy/src/router/app_routes.dart';
import 'package:commy/src/screens/home/widgets/domain_change_row.dart';
import 'package:commy/src/screens/home/widgets/measure_progress_row.dart';
import 'package:commy/src/screens/home/widgets/node_row.dart';
import 'package:commy/src/screens/home/widgets/panel_notice_row.dart';
import 'package:commy/src/screens/home/widgets/subscription_menu_sheet.dart';
import 'package:commy/src/state/library_providers.dart';
import 'package:commy/src/state/measurement_controller.dart';
import 'package:commy/src/state/settings_controller.dart';
import 'package:commy/src/state/subscription_controller.dart';
import 'package:commy/src/state/tunnel_controller.dart';
import 'package:commy/src/widgets/external_link.dart';
import 'package:commy/src/widgets/toast_messenger.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

/// One subscription and its servers, as a single card.
///
/// docs/05-ux-flows.md is explicit that these are not two blocks: the header
/// sits on `bg/overlay` and the rows on `bg/surface`, and the step in the
/// background is what makes the grouping obvious without a border. Splitting
/// them into separate cards is what made it unclear which server belonged to
/// which panel.
class SubscriptionSection extends ConsumerWidget {
  /// Creates the card.
  const SubscriptionSection({
    required this.subscription,
    required this.nodes,
    this.hasFollowingRows = false,
    this.filtering = false,
    this.allNodes,
    super.key,
  });

  /// The subscription to draw.
  final Subscription subscription;

  /// Its servers, already filtered by the caller.
  final List<ProxyNode> nodes;

  /// Rows are siblings in the same list, so even a large subscription only
  /// builds the visible ones. This controls the header's bottom edge.
  final bool hasFollowingRows;

  /// A search temporarily unfolds matching cards without persisting it.
  final bool filtering;

  /// The complete subscription, including hidden servers that can recover
  /// on the next measurement.
  final List<ProxyNode>? allNodes;

  /// A short keyboard search can defer the title of a single source, but
  /// never a move, a panel message, an expiry warning or the stop action.
  static bool canDeferHeader(WidgetRef ref, Subscription subscription) {
    final id = subscription.id;
    final notices = ref.watch(
      panelNoticesProvider.select((all) => all[id]?.isNotEmpty ?? false),
    );
    final measuring = ref.watch(
      measurementProvider.select((state) => state.scopeId == id),
    );
    final health = ref.watch(
      clockProvider.select(
        (clock) =>
            _healthOf(subscription.userInfo, clock.value ?? DateTime.now()),
      ),
    );
    return subscription.recovery?.pending == null &&
        !notices &&
        !measuring &&
        health == SubscriptionHealth.ok;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Translations.of(context);
    final stored = allNodes ?? nodes;
    final count = stored.length;
    final busy = ref.watch(subscriptionControllerProvider);
    final measuring = ref.watch(measurementProvider.select((s) => s.scopeId));
    final isMeasuringThis = measuring == subscription.id;
    final info = subscription.userInfo;
    final notices =
        ref.watch(panelNoticesProvider)[subscription.id] ?? const <String>[];
    final deviceIdOff =
        ref.watch(settingsProvider).value?.sendDeviceId == false;
    final move = subscription.recovery?.pending;
    final answering = busy.refreshingId != null;
    // The clock ticks every second. Only rebuild when a label changes.
    final timed = ref.watch(
      clockProvider.select((clock) {
        final now = clock.value ?? DateTime.now();
        return (
          subtitle: _subtitle(t, now),
          health: _healthOf(info, now),
          expiry: _expiryLabel(t, info, now),
        );
      }),
    );

    return SubscriptionCard(
      name: subscription.name,
      countLabel: filtering ? null : t.subscription.nodes(count: count),
      collapseLabel: filtering
          ? null
          : subscription.isCollapsed
              ? t.subscription.menu.expand
              : t.subscription.menu.collapse,
      onCollapse: filtering
          ? null
          : () => unawaited(
                ref.read(subscriptionControllerProvider.notifier).setCollapsed(
                      id: subscription.id,
                      isCollapsed: !subscription.isCollapsed,
                    ),
              ),
      subtitle: filtering ? null : timed.subtitle,
      refreshLabel: t.subscription.refresh,
      pingAllLabel: t.subscription.pingAll,
      moreLabel: t.subscription.more,
      health: timed.health,
      // The state, not the name of the glyph. One word for all three read
      // "subscription health" over an amber warning exactly as over a green
      // tick, and a quota at 95% is otherwise only a pair of numbers to do
      // the sum on.
      healthSemanticLabel: switch (timed.health) {
        SubscriptionHealth.ok => t.a11y.subscriptionOk,
        SubscriptionHealth.warning => t.a11y.subscriptionRunningOut,
        SubscriptionHealth.error => t.a11y.subscriptionExpired,
      },
      quotaRatio: filtering ? null : info?.ratio,
      // Only when the panel spoke: no userinfo at all is not "unlimited".
      isUnlimited: info != null && !info.hasQuota,
      quotaLabel: filtering ? null : _quotaLabel(t, info),
      expiryLabel: filtering ? null : timed.expiry,
      quotaSemanticLabel: _quotaSemantics(t, info),
      announcement: filtering ? null : subscription.announcement,
      isRefreshing: busy.refreshingId == subscription.id,
      isCollapsed: !filtering && subscription.isCollapsed,
      links: filtering ? const [] : _links(context, t),
      onRefresh: filtering ? null : () => unawaited(_refresh(context, ref, t)),
      // No servers, no button. A panel that answered with nothing — refused,
      // or empty — left a card whose "measure all" was enabled and did
      // nothing at all when pressed: no probe, no progress row, no message.
      // Disabling it instead of hiding it would have been worse: a disabled
      // icon is `textDisabled`, which in the light theme is 2:1 against the
      // card and reads as a smudge rather than as a control.
      onPingAll: filtering || stored.isEmpty || measuring != null
          ? null
          : () => unawaited(
                ref.read(measurementProvider.notifier).measureAll(
                      stored,
                      scopeId: subscription.id,
                    ),
              ),
      onMore: () => unawaited(
        SubscriptionMenuSheet.show(
          context: context,
          subscription: subscription,
        ),
      ),
      // Not among the servers: a collapsed card folds those away, and these
      // rows are what the user has to see — a run of "measure all" with its
      // only Cancel, and the panel's refusal with its one-tap fix.
      status: <Widget>[
        // First of all: the one question the recovery protocol never answers
        // for the user (ADR-0019), and the reason the servers below may be
        // the old address's.
        if (move != null)
          DomainChangeRow(
            subscription: subscription,
            change: move,
            onAccept: answering
                ? null
                : () => unawaited(_answerMove(context, ref, t, accept: true)),
            onDecline: answering
                ? null
                : () => unawaited(_answerMove(context, ref, t, accept: false)),
          ),
        // Above the servers, because when it is there they are usually not:
        // a panel that answers with a notice answers with nothing else.
        if (notices.isNotEmpty)
          PanelNoticeRow(
            messages: notices,
            onSendDeviceId: deviceIdOff
                ? () => unawaited(_sendDeviceIdAndRefresh(context, ref, t))
                : null,
          ),
        // And when it answered with neither servers nor a word about it, the
        // card used to be a name and a blank: no rows, no explanation, and a
        // person left to wonder whether the app lost their servers. One
        // quiet line, and deliberately a factual one — a panel may be empty
        // for an hour of maintenance, so "no servers yet" is all that is
        // actually known. The way out is the refresh two icons up.
        if (count == 0 && notices.isEmpty) const _NoServersRow(),
        if (isMeasuringThis) const MeasureProgressRow(),
      ],
      hasFollowingRows: hasFollowingRows,
      // Embedded cards have no outer list to supply the rows.
      nodes: [
        if (!hasFollowingRows && !subscription.isCollapsed)
          for (final node in nodes)
            NodeRow(
              node: node,
              isActive: node.id == ref.watch(activeNodeIdProvider),
            ),
      ],
    );
  }

  /// Refreshes the panel, and says how it went — either way, including "not
  /// now" when another subscription is refreshing.
  ///
  /// The call used to be fired and forgotten: the spinner stopped, the card
  /// kept its old "2 hours ago", and a panel that refused — expired, revoked,
  /// over its device limit, all of them a 403 — looked exactly like a panel
  /// that had nothing new. The refresh button is pressed more often than
  /// anything else on this screen, so it is the worst place to stay quiet.
  ///
  /// The sentence comes from [FailureText] here, unlike on the rule sets
  /// screen: this really is a subscription, so "the subscription server is
  /// not answering" — or, for a status, "the panel refused: HTTP 403" — is
  /// the truth rather than a borrowed line.
  Future<void> _refresh(
    BuildContext context,
    WidgetRef ref,
    Translations t,
  ) =>
      refreshAndReport(context, subscription);

  /// Refreshes [subscription] and says how it went, success included — the
  /// card's refresh button and the subscription menu (after the link was
  /// changed) both answer the same way.
  ///
  /// Reads the providers through [context] rather than a widget's ref: the
  /// menu calls this after closing itself, from the navigator's context.
  static Future<void> refreshAndReport(
    BuildContext context,
    Subscription subscription,
  ) async {
    final t = Translations.of(context);
    final ref = ProviderScope.containerOf(context, listen: false);
    final ok = await ref
        .read(subscriptionControllerProvider.notifier)
        .refresh(subscription.id);
    if (!context.mounted) {
      return;
    }
    if (ok) {
      // Success says so too. The card's "just now" was the only sign, and
      // it is the line nobody reads — the owner kept pressing refresh to see
      // whether anything had happened.
      final done = ref.read(subscriptionControllerProvider);
      final hasNotice = done.servedByMirror || done.hasXrayBalancers;
      final summary = done.servedByMirror
          ? t.subscription.recovery.viaMirror
          : t.subscription.refreshed(count: done.importedCount ?? 0);
      ToastMessenger.show(
        context,
        message: [
          summary,
          if (done.hasXrayBalancers) t.import.result.xrayBalancers,
        ].join('\n'),
        tone: hasNotice ? CommyTone.info : CommyTone.connected,
        icon: hasNotice ? CommyIcons.info : CommyIcons.success,
      );
      return;
    }
    final busy = ref.read(subscriptionControllerProvider);
    final failure = busy.failure;
    if (failure == null) {
      // Declined because another refresh is already running. Nothing broke,
      // but nothing happened either, and saying nothing made the tap look
      // lost: at a cold start the scheduler walks every due subscription in
      // turn, and on a slow link a tap on another card in that window just
      // vanished — no spinner, no toast, no refresh. The card that is itself
      // refreshing already spins, so only a tap on a different one is news.
      if (busy.refreshingId != subscription.id) {
        ToastMessenger.show(
          context,
          message: t.subscription.refreshBusy,
          tone: CommyTone.info,
          icon: CommyIcons.info,
        );
      }
      return;
    }
    ToastMessenger.show(
      context,
      message: FailureText.of(failure, t).message,
      tone: CommyTone.error,
      icon: CommyIcons.warning,
      actionLabel: t.error.openLogs,
      onAction: () => context.go(AppRoutes.diagnosticsLogs),
    );
  }

  /// Answers the provider's signed move, and says what was done.
  Future<void> _answerMove(
    BuildContext context,
    WidgetRef ref,
    Translations t, {
    required bool accept,
  }) async {
    final answered = await ref
        .read(subscriptionControllerProvider.notifier)
        .resolveDomainChange(subscription, accept: accept);
    if (!context.mounted) return;
    if (answered == null) {
      ToastMessenger.show(
        context,
        message: t.subscription.recovery.answerFailed,
        tone: CommyTone.error,
        icon: CommyIcons.warning,
      );
      return;
    }
    ToastMessenger.show(
      context,
      message: accept
          ? t.subscription.recovery.moved(host: answered.url.host)
          : t.subscription.recovery.declined,
      tone: accept ? CommyTone.connected : CommyTone.info,
      icon: accept ? CommyIcons.success : CommyIcons.info,
    );
  }

  /// Turns the device identifier back on and asks the panel again, which is
  /// the whole fix for "App not supported" from a panel that limits devices.
  Future<void> _sendDeviceIdAndRefresh(
    BuildContext context,
    WidgetRef ref,
    Translations t,
  ) async {
    await ref
        .read(settingsControllerProvider.notifier)
        .setSendDeviceId(enabled: true);
    if (!context.mounted) {
      return;
    }
    await _refresh(context, ref, t);
  }

  /// `2 ч назад · авто 1 ч`, or an honest "never" when it has not run.
  String _subtitle(Translations t, DateTime now) {
    final last = subscription.lastUpdatedAt;
    final parts = <String>[
      if (last == null)
        t.subscription.never
      else
        t.subscription.updatedAgo(
          time: RelativeTime.coarse(now.difference(last), t),
        ),
      if (subscription.autoUpdate)
        t.subscription.autoEvery(
          interval: RelativeTime.hours(subscription.updateInterval, t),
        ),
    ];
    return parts.join(NodeRow.separator);
  }

  String? _quotaLabel(Translations t, SubscriptionUserInfo? info) {
    if (info == null) {
      return null;
    }
    final used = info.usedBytes;
    final total = info.total;
    if (used == null) {
      return null;
    }
    if (total == null || total <= 0) {
      // No ceiling to draw a bar against, but the panel still said how much
      // went through, and that is the one number an unlimited plan has. The
      // bare word alone read as a stray caption under the card's header.
      return used > 0
          ? t.subscription.usedUnlimited(
              used: CommyByteFormat.bytes(used, locale: t.flutterLocale),
            )
          : t.subscription.unlimited;
    }
    return t.subscription.quota(
      used: CommyByteFormat.bytes(used, locale: t.flutterLocale),
      total: CommyByteFormat.bytes(total, locale: t.flutterLocale),
    );
  }

  String? _quotaSemantics(Translations t, SubscriptionUserInfo? info) {
    if (info == null) {
      return null;
    }
    final used = info.usedBytes;
    final total = info.total;
    if (used == null || total == null || total <= 0) {
      return null;
    }
    return t.a11y.quota(
      used: CommyByteFormat.bytes(used, locale: t.flutterLocale),
      total: CommyByteFormat.bytes(total, locale: t.flutterLocale),
    );
  }

  String? _expiryLabel(
    Translations t,
    SubscriptionUserInfo? info,
    DateTime now,
  ) {
    if (info == null || info.expire == null) {
      return null;
    }
    if (info.isExpiredAt(now)) {
      return t.subscription.expired;
    }
    final days = info.daysLeftAt(now) ?? 0;
    return t.subscription.daysLeft(count: t.subscription.days(count: days));
  }

  /// Tone of the card. Warns **before** the quota or the term runs out, which
  /// is the whole point of showing them.
  static SubscriptionHealth _healthOf(
    SubscriptionUserInfo? info,
    DateTime now,
  ) {
    if (info == null) {
      return SubscriptionHealth.ok;
    }
    if (info.isExpiredAt(now)) {
      return SubscriptionHealth.error;
    }
    if (info.isNearQuota || info.isExpiringAt(now)) {
      return SubscriptionHealth.warning;
    }
    return SubscriptionHealth.ok;
  }

  List<SubscriptionCardLink> _links(BuildContext context, Translations t) {
    final support = subscription.supportUrl;
    final site = subscription.profileWebPageUrl;
    return <SubscriptionCardLink>[
      if (support != null)
        SubscriptionCardLink(
          label: t.subscription.support,
          icon: CommyIcons.externalLink,
          onPressed: () => unawaited(openExternalLink(context, support)),
        ),
      if (site != null)
        SubscriptionCardLink(
          label: t.subscription.website,
          icon: CommyIcons.globe,
          onPressed: () => unawaited(openExternalLink(context, site)),
        ),
    ];
  }
}

/// The one line a subscription with nothing in it gets.
class _NoServersRow extends StatelessWidget {
  const _NoServersRow();

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final colors = context.colors;
    final spacing = context.spacing;

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: spacing.s4,
        vertical: spacing.s3,
      ),
      child: Row(
        children: <Widget>[
          Icon(
            CommyIcons.info,
            size: CommySizes.iconControl,
            color: colors.textTertiary,
          ),
          SizedBox(width: spacing.s3),
          Expanded(
            child: Text(
              t.subscription.noServers,
              style: context.typography.body.copyWith(
                color: colors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
