import 'package:commy_ui/src/components/commy_inline_action.dart';
import 'package:commy_ui/src/components/commy_tone.dart';
import 'package:commy_ui/src/theme/context_extensions.dart';
import 'package:commy_ui/src/tokens/sizes.dart';
import 'package:flutter/material.dart';

/// A transient confirmation.
///
/// Deliberately a plain widget rather than a controller: how long a toast
/// stays and where it is anchored is the application's business, and this
/// package must not own an overlay. Screens push it through their own
/// `Overlay` or `ScaffoldMessenger`.
class Toast extends StatelessWidget {
  /// Creates a toast.
  const Toast({
    required this.message,
    this.tone = CommyTone.neutral,
    this.icon,
    this.actionLabel,
    this.onAction,
    super.key,
  });

  /// Text of the toast. Already translated.
  final String message;

  /// Meaning the toast carries.
  final CommyTone tone;

  /// Optional leading Lucide icon.
  final IconData? icon;

  /// Label of an optional action, typically "undo". Already translated.
  final String? actionLabel;

  /// Called when the action is taken.
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final spacing = context.spacing;
    final type = context.typography;
    final accent = tone.foreground(colors);

    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (icon != null) ...<Widget>[
          Icon(icon, size: CommySizes.iconControl, color: accent),
          SizedBox(width: spacing.s3),
        ],
        Flexible(
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: spacing.s3),
            child: Text(
              message,
              style: type.body.copyWith(color: colors.textPrimary),
            ),
          ),
        ),
      ],
    );
    // Relax the tight constraints from the host so the cap still works
    // on tablets. Both of the outer app bar controls remain tappable.
    return Align(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: CommySizes.toastMaxWidth),
        child: SizedBox(
          width: double.infinity,
          child: Container(
            // It floats, so it casts the menu-level shadow in light; in
            // dark, where shadows do not read, the edge takes its place
            // (docs/04-design-system.md §5).
            decoration: BoxDecoration(
              color: colors.bgRaised,
              borderRadius: context.radii.blockAll,
              border: context.elevation.level3.isEmpty
                  ? Border.all(color: colors.borderDefault)
                  : null,
              boxShadow: context.elevation.level3,
            ),
            // No vertical padding on the toast itself: the message carries
            // it, so that the action beside it can take the toast's whole
            // height as its tap target. A one-line toast is 48 tall instead
            // of 46, and the action is 48 instead of the 22 of its word.
            padding: EdgeInsets.symmetric(horizontal: spacing.s4),
            child: actionLabel == null
                ? content
                : OverflowBar(
                    spacing: spacing.s4,
                    alignment: MainAxisAlignment.start,
                    overflowAlignment: OverflowBarAlignment.end,
                    children: <Widget>[
                      content,
                      CommyInlineAction(
                        label: actionLabel!,
                        onPressed: onAction,
                        color: accent,
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}
