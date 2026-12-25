import 'dart:math' as math;

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/i18n/translations_locale.dart';
import 'package:commy/src/screens/diagnostics/transfer_pair.dart';
import 'package:commy/src/widgets/settings_tile.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';

/// A local selection by date, stable across new samples and midnight.
class TrafficWeekCard extends StatefulWidget {
  /// Creates the seven-day overview.
  const TrafficWeekCard({required this.week, super.key});

  /// Daily totals for all servers.
  final TrafficWeek week;

  @override
  State<TrafficWeekCard> createState() => _TrafficWeekCardState();
}

class _TrafficWeekCardState extends State<TrafficWeekCard> {
  DateTime? _date;

  @override
  void didUpdateWidget(TrafficWeekCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.week.days.any((slot) => slot.date == _date)) {
      _date = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final labels = t.diagnostics;
    final dates = MaterialLocalizations.of(context);
    final spacing = context.spacing;
    final type = context.typography;
    final colors = context.colors;
    final week = widget.week;
    final date = _date;
    final selected = week.days.where((slot) => slot.date == date).firstOrNull;
    final traffic = selected?.traffic;
    final missing = selected != null && traffic == null;
    final period = date == null
        ? labels.statsRange(
            from: dates.formatShortMonthDay(week.days.first.date),
            to: dates.formatShortMonthDay(week.days.last.date),
          )
        : dates.formatMediumDate(date);
    String bytes(int count) =>
        CommyByteFormat.bytes(count, locale: t.flutterLocale);

    return SettingsSection(
      children: [
        Padding(
          padding: EdgeInsets.all(spacing.s4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Semantics(
                      liveRegion: true,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            period,
                            style: type.caption.copyWith(
                              color: colors.textSecondary,
                            ),
                          ),
                          SizedBox(height: spacing.s1),
                          Text(
                            missing
                                ? labels.statsNoDay
                                : bytes(traffic?.totalBytes ?? week.totalBytes),
                            style: (missing ? type.bodyStrong : type.title1)
                                .copyWith(
                              color: colors.textPrimary,
                              fontFeatures: CommyTypography.tabular,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (date != null)
                    CommyIconButton(
                      icon: CommyIcons.close,
                      semanticLabel: labels.statsShowWeek,
                      tooltip: labels.statsShowWeek,
                      onPressed: () => setState(() => _date = null),
                    )
                  else
                    Expanded(
                      child: Text(
                        labels.statsWeek,
                        textAlign: TextAlign.end,
                        style: type.captionStrong.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ),
                ],
              ),
              SizedBox(height: spacing.s3),
              TransferPair(
                down: missing
                    ? t.common.dash
                    : bytes(traffic?.downBytes ?? week.downBytes),
                up: missing
                    ? t.common.dash
                    : bytes(traffic?.upBytes ?? week.upBytes),
              ),
            ],
          ),
        ),
        Padding(
          padding: EdgeInsets.symmetric(
            horizontal: spacing.s2,
            vertical: spacing.s3,
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              // Keep at least one full tap target per day, even when a
              // narrow viewport or a large font calls for scrolling.
              final scaled = MediaQuery.textScalerOf(context)
                  .scale(type.captionStrong.fontSize!);
              final minWidth = math.max(
                CommySizes.minTapTarget,
                scaled * 2 + spacing.s2,
              );
              return SingleChildScrollView(
                primary: false,
                scrollDirection: Axis.horizontal,
                reverse: true,
                child: SizedBox(
                  width: math.max(
                    constraints.maxWidth,
                    TrafficWeek.length * minWidth,
                  ),
                  child: Row(
                    children: [
                      for (final slot in week.days)
                        Expanded(
                          child: _DayBar(
                            key: ValueKey(slot.date),
                            date: slot.date,
                            traffic: slot.traffic,
                            peak: week.peakBytes,
                            selected: date == slot.date,
                            onTap: () => setState(() {
                              _date = date == slot.date ? null : slot.date;
                            }),
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _DayBar extends StatelessWidget {
  const _DayBar({
    required this.date,
    required this.traffic,
    required this.peak,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final DateTime date;
  final TrafficDay? traffic;
  final int peak;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final dates = MaterialLocalizations.of(context);
    final colors = context.colors;
    final spacing = context.spacing;
    final value = traffic;
    final amount = value?.totalBytes ?? 0;
    const height = CommySizes.chartHeight * 2;
    final extent = peak == 0 ? 0.0 : height * amount / peak;
    final tone = selected ? colors.accentSolid : colors.textSecondary;
    return Semantics(
      button: true,
      selected: selected,
      label: dates.formatFullDate(date),
      value: value == null
          ? t.diagnostics.statsNoDay
          : t.diagnostics.statsDayDetail(
              up: CommyByteFormat.bytes(value.upBytes, locale: t.flutterLocale),
              down: CommyByteFormat.bytes(
                value.downBytes,
                locale: t.flutterLocale,
              ),
            ),
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: selected ? colors.accentWash : colors.bgSurface,
        borderRadius: context.radii.controlAll,
        child: InkWell(
          onTap: onTap,
          borderRadius: context.radii.controlAll,
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: spacing.s2),
            child: Column(
              children: [
                SizedBox(
                  height: height,
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: Container(
                      width: CommySizes.iconControl,
                      height: amount == 0
                          ? CommySizes.dividerThickness
                          : math.max(spacing.s1, extent),
                      decoration: BoxDecoration(
                        color: amount == 0 ? colors.borderStrong : tone,
                        borderRadius: context.radii.xsAll,
                      ),
                    ),
                  ),
                ),
                SizedBox(height: spacing.s2),
                Text(
                  dates.formatDecimal(date.day),
                  style: context.typography.captionStrong.copyWith(
                    color: tone,
                    fontFeatures: CommyTypography.tabular,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
