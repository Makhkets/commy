import 'package:commy/gen/strings.g.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';

/// Download first, upload second, in the same order as the home dashboard.
class TransferPair extends StatelessWidget {
  /// Creates a pair of formatted values and their units.
  const TransferPair({
    required this.down,
    required this.up,
    this.speed = false,
    super.key,
  });

  /// Formatted download.
  final String down;

  /// Formatted upload.
  final String up;

  /// Whether these are rates rather than byte totals.
  final bool speed;

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final type = context.typography;
    final colors = context.colors;
    final spacing = context.spacing;
    final style = type.title3.copyWith(
      color: colors.textPrimary,
      fontFeatures: CommyTypography.tabular,
    );

    Widget metric(IconData icon, String label, String value) {
      return MergeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(
                  icon,
                  color: colors.textSecondary,
                  size: CommySizes.iconInline,
                ),
                SizedBox(width: spacing.s1),
                Flexible(
                  child: Text(
                    label,
                    style: type.caption.copyWith(color: colors.textSecondary),
                  ),
                ),
              ],
            ),
            SizedBox(height: spacing.s1),
            Text(value, style: style),
          ],
        ),
      );
    }

    final left = metric(
      CommyIcons.arrowDown,
      speed ? t.metrics.down : t.diagnostics.statsDown,
      down,
    );
    final right = metric(
      CommyIcons.arrowUp,
      speed ? t.metrics.up : t.diagnostics.statsUp,
      up,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final scaler = MediaQuery.textScalerOf(context);
        final width = (constraints.maxWidth - spacing.s2) / 2;
        bool fits(String value) =>
            TextPainter.computeWidth(
              text: TextSpan(text: value, style: style),
              textDirection: Directionality.of(context),
              textScaler: scaler,
              maxLines: 1,
            ) <=
            width;
        if (!fits(down) || !fits(up)) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [left, SizedBox(height: spacing.s3), right],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: left),
            SizedBox(width: spacing.s2),
            Expanded(child: right),
          ],
        );
      },
    );
  }
}
