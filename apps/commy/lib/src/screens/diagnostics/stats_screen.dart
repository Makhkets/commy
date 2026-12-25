import 'dart:async';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/di/repository_providers.dart';
import 'package:commy/src/i18n/translations_locale.dart';
import 'package:commy/src/router/app_routes.dart';
import 'package:commy/src/screens/diagnostics/diagnostics_shell.dart';
import 'package:commy/src/screens/diagnostics/traffic_week_card.dart';
import 'package:commy/src/screens/diagnostics/transfer_pair.dart';
import 'package:commy/src/state/traffic_history.dart';
import 'package:commy/src/widgets/async_section.dart';
import 'package:commy/src/widgets/confirm_sheet.dart';
import 'package:commy/src/widgets/settings_tile.dart';
import 'package:commy/src/widgets/toast_messenger.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

/// Live throughput and local calendar totals have independent lifetimes.
/// A failure loading the archive must leave the live meters usable.
class StatsScreen extends ConsumerWidget {
  /// Creates the statistics tab.
  const StatsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Translations.of(context);
    final spacing = context.spacing;
    final live = ref.watch(
      trafficHistoryProvider.select((window) => window.samples.isNotEmpty),
    );
    final days = ref.watch(trafficDaysProvider);
    final today = ref.watch(trafficTodayProvider);
    final clear = t.diagnostics.statsHistoryClear;
    return DiagnosticsShell(
      route: AppRoutes.diagnosticsStats,
      actions: [
        if (days.value?.isNotEmpty ?? false)
          CommyIconButton(
            icon: CommyIcons.delete,
            semanticLabel: clear,
            tooltip: clear,
            onPressed: () => unawaited(_clear(context, ref)),
          ),
      ],
      child: ListView(
        padding: EdgeInsets.only(bottom: spacing.s10),
        children: [
          if (live) const _LiveTransfer(),
          AsyncSection<List<TrafficDay>>(
            value: days,
            skeleton: const ListSkeleton(rows: 2, hasHeader: true),
            onRetry: () => ref.invalidate(trafficDaysProvider),
            builder: (context, records) {
              final week = TrafficWeek.ending(today, records);
              if (!week.hasData) {
                if (live) {
                  return const SizedBox.shrink();
                }
                return EmptyState(
                  icon: CommyIcons.diagnostics,
                  title: t.diagnostics.statsEmpty,
                  message: t.diagnostics.statsEmptyBody,
                  actionLabel: t.diagnostics.goConnect,
                  onAction: () => context.go(AppRoutes.home),
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SectionLabel(t.diagnostics.statsDays),
                  TrafficWeekCard(week: week),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Future<void> _clear(BuildContext context, WidgetRef ref) async {
    final t = Translations.of(context);
    final confirmed = await ConfirmSheet.show(
      context,
      title: t.diagnostics.statsHistoryClear,
      body: t.diagnostics.statsHistoryQuestion,
      confirmLabel: t.common.clear,
      cancelLabel: t.common.cancel,
      icon: CommyIcons.delete,
    );
    if (!confirmed || !context.mounted) {
      return;
    }
    final result = await ref.read(trafficHistoryRepositoryProvider).clear();
    if (context.mounted) {
      ToastMessenger.show(
        context,
        message: result.isOk
            ? t.diagnostics.statsCleared
            : t.diagnostics.statsClearFailed,
        tone: result.isOk ? CommyTone.neutral : CommyTone.error,
        icon: result.isOk ? CommyIcons.success : CommyIcons.warning,
      );
    }
  }
}

class _LiveTransfer extends ConsumerWidget {
  const _LiveTransfer();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Translations.of(context);
    final spacing = context.spacing;
    final history = ref.watch(trafficHistoryProvider);
    final latest = history.samples.lastOrNull;
    if (latest == null) {
      return const SizedBox.shrink();
    }
    final peak = CommyByteFormat.rate(
      TrafficChart.peakRate(history.samples),
      locale: t.flutterLocale,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionLabel(t.diagnostics.statsWindow),
        SettingsSection(
          children: [
            Padding(
              padding: EdgeInsets.all(spacing.s4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TransferPair(
                    speed: true,
                    down: CommyByteFormat.rate(
                      latest.downlink,
                      locale: t.flutterLocale,
                    ),
                    up: CommyByteFormat.rate(
                      latest.uplink,
                      locale: t.flutterLocale,
                    ),
                  ),
                  SizedBox(height: spacing.s3),
                  TrafficChart(
                    samples: history.samples,
                    semanticLabel: t.diagnostics.statsChart(peak: peak),
                  ),
                  SizedBox(height: spacing.s1),
                  Text(
                    t.diagnostics.statsPeak(rate: peak),
                    textAlign: TextAlign.end,
                    style: context.typography.footnote.copyWith(
                      color: context.colors.textSecondary,
                      fontFeatures: CommyTypography.tabular,
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: EdgeInsets.all(spacing.s4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    t.diagnostics.statsTotal,
                    style: context.typography.captionStrong.copyWith(
                      color: context.colors.textSecondary,
                    ),
                  ),
                  SizedBox(height: spacing.s2),
                  TransferPair(
                    down: CommyByteFormat.bytes(
                      latest.downlinkTotal,
                      locale: t.flutterLocale,
                    ),
                    up: CommyByteFormat.bytes(
                      latest.uplinkTotal,
                      locale: t.flutterLocale,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}
