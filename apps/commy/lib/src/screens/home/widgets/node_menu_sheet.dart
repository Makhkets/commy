import 'dart:async';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/di/use_case_providers.dart';
import 'package:commy/src/screens/diagnosis/diagnosis_sheet.dart';
import 'package:commy/src/state/measurement_controller.dart';
import 'package:commy/src/state/node_controller.dart';
import 'package:commy/src/widgets/node_descriptors.dart';
import 'package:commy/src/widgets/qr_sheet.dart';
import 'package:commy/src/widgets/settings_tile.dart';
import 'package:commy/src/widgets/toast_messenger.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The long-press menu of one server.
///
/// Measuring used to be the whole long-press gesture, which meant the two
/// other things a user does to a single server — take its link somewhere
/// else, and get rid of it — had nowhere to live. They live here.
class NodeMenuSheet extends ConsumerWidget {
  /// Creates the sheet body.
  const NodeMenuSheet({required this.node, super.key});

  /// The server the menu acts on.
  final ProxyNode node;

  /// Opens the menu as a bottom sheet, or a dialog on a wide window.
  static Future<void> show({
    required BuildContext context,
    required ProxyNode node,
  }) {
    return CommySheet.show<void>(
      context: context,
      builder: (context) => NodeMenuSheet(node: node),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Translations.of(context);
    final colors = context.colors;
    final spacing = context.spacing;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Padding(
          padding: EdgeInsets.symmetric(horizontal: spacing.s4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                NodeLabel.of(node).text,
                style: context.typography.title2.copyWith(
                  color: colors.textPrimary,
                ),
              ),
              SizedBox(height: spacing.s1),
              // Wraps here, unlike in the list: this is the one place the
              // whole line can always be read, at any text size.
              NodeTagLine(tags: NodeDescriptors.of(node), maxLines: null),
            ],
          ),
        ),
        SizedBox(height: spacing.s4),
        SettingsSection(
          children: <Widget>[
            SettingsTile(
              icon:
                  node.isFavorite ? CommyIcons.unfavorite : CommyIcons.favorite,
              title: node.isFavorite ? t.node.unfavorite : t.node.favorite,
              onTap: () => unawaited(_toggleFavorite(context, ref)),
            ),
            SettingsTile(
              icon: CommyIcons.diagnostics,
              title: t.node.measure,
              onTap: () {
                unawaited(
                  ref.read(measurementProvider.notifier).measureOne(node),
                );
                Navigator.of(context).pop();
              },
            ),
            SettingsTile(
              icon: CommyIcons.info,
              title: t.node.diagnose,
              onTap: () {
                final navigator = Navigator.of(context);
                if (navigator.canPop()) {
                  navigator.pop();
                }
                unawaited(DiagnosisSheet.show(navigator.context, node));
              },
            ),
            SettingsTile(
              icon: CommyIcons.copy,
              title: t.node.copyLink,
              onTap: () => unawaited(_copyLink(context, ref)),
            ),
            SettingsTile(
              icon: CommyIcons.qrCode,
              title: t.node.showQr,
              onTap: () => unawaited(_showQr(context, ref)),
            ),
            SettingsTile(
              icon: CommyIcons.delete,
              title: t.node.delete,
              tone: CommyTone.error,
              onTap: () => unawaited(_confirmDelete(context, ref)),
            ),
          ],
        ),
        SizedBox(height: spacing.s4),
      ],
    );
  }

  Future<void> _toggleFavorite(BuildContext context, WidgetRef ref) async {
    final t = Translations.of(context);
    final saved = await ref.read(nodeControllerProvider.notifier).setFavorite(
          node,
          isFavorite: !node.isFavorite,
        );
    if (!context.mounted) {
      return;
    }
    ToastMessenger.show(
      context,
      message: !saved
          ? t.node.favoriteFailed
          : node.isFavorite
              ? t.node.favoriteRemoved
              : t.node.favoriteAdded,
      tone: saved ? CommyTone.info : CommyTone.error,
      icon: saved ? CommyIcons.favorite : CommyIcons.warning,
    );
    if (saved && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop();
    }
  }

  /// Copies the share link and says which of the two things happened.
  ///
  /// Not every protocol has a link format. Closing the sheet with nothing on
  /// the clipboard and no word about it is the failure mode this avoids.
  Future<void> _copyLink(BuildContext context, WidgetRef ref) async {
    final t = Translations.of(context);
    final navigator = Navigator.of(context);
    final copied = await ref.read(nodeControllerProvider.notifier).copyLink(
          node,
        );
    if (!context.mounted) {
      return;
    }
    ToastMessenger.show(
      context,
      message: copied ? t.node.linkCopied : t.node.noLink,
      tone: copied ? CommyTone.info : CommyTone.error,
      icon: copied ? CommyIcons.copy : CommyIcons.warning,
    );
    if (navigator.canPop()) {
      navigator.pop();
    }
  }

  /// Shows the share link as a code another client can read.
  ///
  /// Same refusals as the copy button, and for the same reason: a protocol
  /// with no link format has nothing to encode, and a payload past what a
  /// camera can resolve would draw a square nobody can scan. Both are said out
  /// loud rather than shown as an empty sheet.
  Future<void> _showQr(BuildContext context, WidgetRef ref) async {
    final t = Translations.of(context);
    final navigator = Navigator.of(context);
    final built = ref.read(qrPayloadProvider).forNode(node);
    final payload = built.valueOrNull;
    if (payload == null) {
      // Which refusal it was is only known by asking the exporter again: the
      // two come back as the same failure type. A VLESS link that is merely
      // too long (an XHTTP `extra` does it) was told its protocol has no link
      // format — right after "Copy link" had copied that very link.
      final hasLink =
          ref.read(nodeLinkExporterProvider).toLink(node).valueOrNull != null;
      ToastMessenger.show(
        context,
        message: hasLink ? t.qr.tooLong : t.node.noLink,
        tone: CommyTone.error,
        icon: CommyIcons.warning,
      );
      if (navigator.canPop()) {
        navigator.pop();
      }
      return;
    }
    // The menu closes first: two stacked sheets on a phone leave the code
    // behind a scrim, which is exactly the thing that has to be readable.
    if (navigator.canPop()) {
      navigator.pop();
    }
    if (!context.mounted) {
      return;
    }
    await QrSheet.show(
      context: context,
      title: t.qr.nodeTitle,
      payload: payload,
      caption: t.qr.nodeCaption,
    );
  }

  /// Deleting takes a credential with it, so it asks first and says what goes.
  Future<void> _confirmDelete(BuildContext context, WidgetRef ref) async {
    final t = Translations.of(context);
    final controller = ref.read(nodeControllerProvider.notifier);
    final navigator = Navigator.of(context);
    final isLive = controller.isLive(node);
    final confirmed = await CommySheet.show<bool>(
      context: context,
      title: t.node.deleteConfirm.title,
      builder: (context) => _DeleteConfirmation(
        body: t.node.deleteConfirm.body,
        warning: isLive ? t.node.deleteConfirm.inUse : null,
        confirmLabel: t.node.deleteConfirm.confirm,
        cancelLabel: t.node.deleteConfirm.cancel,
      ),
    );
    if (confirmed ?? false) {
      await controller.delete(node);
    }
    if (navigator.canPop()) {
      navigator.pop();
    }
  }
}

class _DeleteConfirmation extends StatelessWidget {
  const _DeleteConfirmation({
    required this.body,
    required this.confirmLabel,
    required this.cancelLabel,
    this.warning,
  });

  final String body;
  final String? warning;
  final String confirmLabel;
  final String cancelLabel;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final spacing = context.spacing;
    final inUse = warning;

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: spacing.s4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            body,
            style: context.typography.body.copyWith(
              color: colors.textSecondary,
            ),
          ),
          if (inUse != null) ...<Widget>[
            SizedBox(height: spacing.s3),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(
                  CommyIcons.warning,
                  size: CommySizes.iconControl,
                  color: colors.statusError,
                ),
                SizedBox(width: spacing.s2),
                Expanded(
                  child: Text(
                    inUse,
                    style: context.typography.caption.copyWith(
                      color: colors.statusError,
                    ),
                  ),
                ),
              ],
            ),
          ],
          SizedBox(height: spacing.s5),
          CommyButton(
            label: confirmLabel,
            variant: CommyButtonVariant.danger,
            icon: CommyIcons.delete,
            onPressed: () => Navigator.of(context).pop(true),
          ),
          SizedBox(height: spacing.s2),
          CommyButton(
            label: cancelLabel,
            variant: CommyButtonVariant.ghost,
            onPressed: () => Navigator.of(context).pop(false),
          ),
          SizedBox(height: spacing.s4),
        ],
      ),
    );
  }
}
