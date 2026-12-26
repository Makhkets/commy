import 'dart:async';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/di/infrastructure_providers.dart';
import 'package:commy/src/i18n/relative_time.dart';
import 'package:commy/src/i18n/translations_locale.dart';
import 'package:commy/src/router/app_routes.dart';
import 'package:commy/src/router/app_sections.dart';
import 'package:commy/src/state/library_providers.dart';
import 'package:commy/src/state/rule_set_controller.dart';
import 'package:commy/src/state/settings_controller.dart';
import 'package:commy/src/state/tunnel_controller.dart';
import 'package:commy/src/widgets/settings_tile.dart';
import 'package:commy/src/widgets/toast_messenger.dart';
import 'package:commy_config/commy_config.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

/// Lists referenced by this profile and any unused files still on disk.
///
/// Opening the screen performs no requests. The user can opt into a separate
/// refresh schedule for previously downloaded lists, or remove the source
/// to disable both manual and scheduled downloads.
class RuleSetsScreen extends ConsumerWidget {
  /// Creates the screen.
  const RuleSetsScreen({super.key});

  /// "Weekly", "Off" — how [days] reads as a schedule, capitalised as a value.
  static String intervalLabel(Translations t, int days) {
    final text = intervalPhrase(t, days);
    return text.isEmpty ? text : text[0].toUpperCase() + text.substring(1);
  }

  /// "weekly", "off" — the same, to go inside a sentence.
  static String intervalPhrase(Translations t, int days) => switch (days) {
        1 => t.ruleSets.everyDay,
        7 => t.ruleSets.everyWeek,
        30 => t.ruleSets.everyMonth,
        _ => t.ruleSets.autoUpdateOff,
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Translations.of(context);
    final colors = context.colors;
    final spacing = context.spacing;
    final controller = ref.read(ruleSetControllerProvider.notifier);
    final action = ref.watch(ruleSetControllerProvider);
    final preferences = ref.watch(settingsProvider);
    final routing = ref.watch(routingPolicyProvider);
    final files = ref.watch(ruleSetsProvider);
    final settings = preferences.asData?.value;
    final policy = routing.asData?.value;
    final stored = files.asData?.value;

    Widget scaffold(Widget body) => AdaptiveScaffold(
          destinations: AppSection.destinationsFor(t),
          selectedIndex: AppSection.routing.index,
          onDestinationSelected: (index) => AppSection.select(context, index),
          appBar: CommyAppBar.section(
            title: t.ruleSets.title,
            backSemanticLabel: t.a11y.back,
            onBack: () => context.go(AppRoutes.routing),
          ),
          body: body,
        );

    if (preferences.hasError || routing.hasError || files.hasError) {
      return scaffold(
        ListView(
          padding: EdgeInsets.all(spacing.s4),
          children: <Widget>[
            EmptyState(
              icon: CommyIcons.warning,
              title: t.ruleSets.loadFailed,
              message: t.ruleSets.loadRetryHint,
              actionLabel: t.common.retry,
              onAction: () {
                ref
                  ..invalidate(settingsProvider)
                  ..invalidate(routingPolicyProvider)
                  ..invalidate(ruleSetsProvider);
              },
            ),
          ],
        ),
      );
    }
    if (settings == null || policy == null || stored == null) {
      return scaffold(
        Center(child: CommySpinner(semanticLabel: t.common.loading)),
      );
    }
    final onDisk = <String, RuleSet>{for (final set in stored) set.tag: set};
    final now = ref.watch(clockProvider).value ?? DateTime.now();

    final needed = RouteSectionBuilder.requiredRuleSets(
      routing: policy,
      platform: ref.watch(configPlatformProvider),
    );
    final spare = <String>[
      for (final tag in onDisk.keys)
        if (!needed.contains(tag)) tag,
    ]..sort();

    return scaffold(
      ListView(
        padding: EdgeInsets.only(bottom: spacing.s10),
        children: <Widget>[
          Padding(
            padding: EdgeInsets.all(spacing.s4),
            child: Text(
              t.ruleSets.intro,
              style: context.typography.body.copyWith(
                color: colors.textSecondary,
              ),
            ),
          ),
          SectionLabel(t.ruleSets.source),
          SettingsSection(
            children: <Widget>[
              SettingsTile(
                icon: CommyIcons.globe,
                title: t.ruleSets.sourceLabel,
                subtitle: settings.isRuleSetSourceEnabled
                    ? settings.ruleSetSource
                    : t.ruleSets.sourceOff,
                isMonospaceSubtitle: settings.isRuleSetSourceEnabled,
                onTap: () => unawaited(_editSource(context, ref, settings)),
              ),
              // Exceptions E-2 and E-3 allow a refresh on an interval the
              // user sets; this is where it is set, next to the address it
              // goes to. Gone with the source: no source, nothing to refresh.
              if (settings.isRuleSetSourceEnabled)
                SettingsTile(
                  icon: CommyIcons.clock,
                  title: t.ruleSets.autoUpdate,
                  subtitle: t.ruleSets.autoUpdateHint,
                  value: RuleSetsScreen.intervalLabel(
                    t,
                    settings.ruleSetUpdateDays,
                  ),
                  onTap: () => unawaited(_editInterval(context, ref, settings)),
                ),
            ],
          ),
          SectionLabel(
            needed.isEmpty
                ? t.ruleSets.needed
                : t.ruleSets.progress(
                    have: needed.where(onDisk.containsKey).length,
                    need: needed.length,
                  ),
          ),
          if (needed.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(horizontal: spacing.s4),
              child: EmptyState(
                icon: CommyIcons.routing,
                title: t.ruleSets.noneNeeded,
                message: t.ruleSets.noneNeededBody,
                actionLabel: t.routing.title,
                onAction: () => context.go(AppRoutes.routing),
              ),
            )
          else
            SettingsSection(
              children: <Widget>[
                for (final tag in needed)
                  _RuleSetTile(
                    tag: tag,
                    stored: onDisk[tag],
                    now: now,
                    isDownloading: action.downloadingTag == tag,
                    isDeleting: action.deletingTag == tag,
                    canDelete: !action.isBusy,
                    canDownload:
                        settings.ruleSetUrl(tag) != null && !action.isBusy,
                    onDownload: () => unawaited(
                      _download(
                        context,
                        ref,
                        tag,
                        source: settings.ruleSetSource,
                        hadFile: onDisk.containsKey(tag),
                      ),
                    ),
                    onDelete: onDisk.containsKey(tag)
                        ? () => unawaited(
                              _confirmDelete(context, controller, tag),
                            )
                        : null,
                  ),
              ],
            ),
          if (spare.isNotEmpty) ...<Widget>[
            SectionLabel(t.ruleSets.onDisk),
            SettingsSection(
              children: <Widget>[
                for (final tag in spare)
                  _RuleSetTile(
                    tag: tag,
                    stored: onDisk[tag],
                    now: now,
                    isDownloading: action.downloadingTag == tag,
                    isDeleting: action.deletingTag == tag,
                    canDelete: !action.isBusy,
                    canDownload: false,
                    isUnused: true,
                    onDelete: () =>
                        unawaited(_confirmDelete(context, controller, tag)),
                  ),
              ],
            ),
          ],
          SizedBox(height: spacing.s6),
        ],
      ),
    );
  }

  /// Downloads one set and says which of the two things happened.
  Future<void> _download(
    BuildContext context,
    WidgetRef ref,
    String tag, {
    required String source,
    required bool hadFile,
  }) async {
    final t = Translations.of(context);
    final ok = await ref
        .read(ruleSetControllerProvider.notifier)
        .download(tag, expectedSource: source);
    if (!context.mounted) {
      return;
    }
    if (!ok) {
      // Network failures share the subscription error type. Give the
      // mirror its own message and link to the already redacted log.
      final failure = ref.read(ruleSetControllerProvider).failure;
      if (failure == null) {
        // Refused before it started: no template, or one already running.
        return;
      }
      ToastMessenger.show(
        context,
        message: switch (failure) {
          ConfigInvalidFailure() when hadFile => t.ruleSets.keptFile(tag: tag),
          ConfigInvalidFailure() => t.ruleSets.invalidFile(tag: tag),
          _ => t.ruleSets.downloadFailed(tag: tag),
        },
        tone: CommyTone.error,
        icon: CommyIcons.warning,
        actionLabel: t.error.openLogs,
        onAction: () => context.go(AppRoutes.diagnosticsLogs),
      );
      return;
    }
    ToastMessenger.show(
      context,
      message: t.ruleSets.downloaded(tag: tag),
      tone: CommyTone.connected,
      icon: CommyIcons.success,
    );
  }

  /// Edits the address template, refusing one no request could be made from.
  Future<void> _editSource(
    BuildContext context,
    WidgetRef ref,
    AppSettings settings,
  ) async {
    final t = Translations.of(context);
    final edited = await CommySheet.show<String>(
      context: context,
      title: t.ruleSets.source,
      builder: (context) => _SourceSheet(current: settings.ruleSetSource),
    );
    if (edited == null || !context.mounted) {
      return;
    }
    await ref
        .read(settingsControllerProvider.notifier)
        .setRuleSetSource(edited);
  }

  Future<void> _editInterval(
    BuildContext context,
    WidgetRef ref,
    AppSettings settings,
  ) async {
    final t = Translations.of(context);
    final days = await CommySheet.show<int>(
      context: context,
      title: t.ruleSets.autoUpdateTitle,
      builder: (context) => _IntervalSheet(current: settings.ruleSetUpdateDays),
    );
    if (days == null || !context.mounted) {
      return;
    }
    await ref
        .read(settingsControllerProvider.notifier)
        .setRuleSetUpdateDays(days);
  }

  Future<void> _confirmDelete(
    BuildContext context,
    RuleSetController controller,
    String tag,
  ) async {
    final t = Translations.of(context);
    final confirmed = await CommySheet.show<bool>(
      context: context,
      title: t.ruleSets.deleteConfirm.title,
      builder: (context) => _DeleteConfirmation(
        body: t.ruleSets.deleteConfirm.body(tag: tag),
        confirmLabel: t.ruleSets.deleteConfirm.confirm,
        cancelLabel: t.ruleSets.deleteConfirm.cancel,
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final busy = controller.isBusy;
    final ok = await controller.delete(tag);
    if (!ok && context.mounted) {
      ToastMessenger.show(
        context,
        message: busy ? t.ruleSets.busy : t.ruleSets.deleteFailed(tag: tag),
        tone: CommyTone.error,
        icon: CommyIcons.warning,
      );
    }
  }
}

/// The four schedules, one tap each, with what they mean above them.
class _IntervalSheet extends StatelessWidget {
  const _IntervalSheet({required this.current});

  final int current;

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final spacing = context.spacing;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: spacing.s4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            t.ruleSets.autoUpdateBody,
            style: context.typography.body.copyWith(
              color: context.colors.textSecondary,
            ),
          ),
          SizedBox(height: spacing.s3),
          SettingsSection(
            children: <Widget>[
              for (final days in AppSettings.ruleSetUpdateChoices)
                SettingsTile(
                  title: RuleSetsScreen.intervalLabel(t, days),
                  selected: days == current,
                  trailing: CommyRadio<int>(
                    value: days,
                    groupValue: current,
                    onChanged: (value) => Navigator.of(context).pop(value),
                  ),
                  onTap: () => Navigator.of(context).pop(days),
                ),
            ],
          ),
          SizedBox(height: spacing.s4),
        ],
      ),
    );
  }
}

class _RuleSetTile extends StatelessWidget {
  const _RuleSetTile({
    required this.tag,
    required this.stored,
    required this.now,
    required this.isDownloading,
    required this.isDeleting,
    required this.canDownload,
    required this.canDelete,
    this.isUnused = false,
    this.onDownload,
    this.onDelete,
  });

  final String tag;
  final RuleSet? stored;
  final DateTime now;
  final bool isDownloading;
  final bool isDeleting;
  final bool canDownload;
  final bool canDelete;
  final bool isUnused;
  final VoidCallback? onDownload;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final spacing = context.spacing;
    final label = stored == null ? t.ruleSets.download : t.ruleSets.update;
    final actionLabel = t.ruleSets.tagAction(action: label, tag: tag);
    final deleteLabel = t.ruleSets.tagAction(
      action: t.ruleSets.deleteConfirm.confirm,
      tag: tag,
    );

    return Semantics(
      container: true,
      explicitChildNodes: true,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: spacing.s4,
          vertical: spacing.s3,
        ),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: spacing.s3,
          runSpacing: spacing.s1,
          children: <Widget>[
            Semantics(
              container: true,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    tag,
                    style: context.typography.body.copyWith(
                      color: context.colors.textPrimary,
                    ),
                  ),
                  SizedBox(height: spacing.s05),
                  Text(
                    _subtitle(t),
                    style: context.typography.caption.copyWith(
                      color: context.colors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (isDownloading || isDeleting)
                  CommySpinner(
                    semanticLabel: isDeleting ? deleteLabel : actionLabel,
                  )
                else ...<Widget>[
                  if (onDownload != null)
                    Flexible(
                      child: CommyButton(
                        label: label,
                        semanticLabel: actionLabel,
                        variant: CommyButtonVariant.ghost,
                        isCompact: true,
                        onPressed: canDownload ? onDownload : null,
                      ),
                    ),
                  if (onDelete != null) ...<Widget>[
                    if (onDownload != null) SizedBox(width: spacing.s1),
                    CommyIconButton(
                      icon: CommyIcons.delete,
                      onPressed: canDelete ? onDelete : null,
                      semanticLabel: deleteLabel,
                      tooltip: deleteLabel,
                    ),
                  ],
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _subtitle(Translations t) {
    final file = stored;
    if (file == null) {
      return t.ruleSets.missing;
    }
    final line = t.ruleSets.size(
      size: CommyByteFormat.bytes(file.sizeBytes, locale: t.flutterLocale),
      age: RelativeTime.coarse(file.ageAt(now), t),
    );
    return isUnused ? '$line · ${t.ruleSets.unused}' : line;
  }
}

/// The address template, checked before it is stored.
class _SourceSheet extends StatefulWidget {
  const _SourceSheet({required this.current});

  final String current;

  @override
  State<_SourceSheet> createState() => _SourceSheetState();
}

class _SourceSheetState extends State<_SourceSheet> {
  late final TextEditingController _value = TextEditingController(
    text: widget.current,
  );
  bool _showError = false;

  @override
  void dispose() {
    _value.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final spacing = context.spacing;

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: spacing.s4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          CommyTextField(
            controller: _value,
            labelText: t.ruleSets.sourceLabel,
            helperText: t.ruleSets.sourceHelp(
              token: AppSettings.ruleSetTagToken,
              kind: AppSettings.ruleSetKindToken,
            ),
            errorText: _showError ? t.ruleSets.sourceInvalid : null,
            autofocus: true,
            isMonospace: true,
            keyboardType: TextInputType.url,
            onChanged: (_) {
              if (_showError) {
                setState(() => _showError = false);
              }
            },
          ),
          SizedBox(height: spacing.s5),
          CommyButton(label: t.common.save, onPressed: _submit),
          SizedBox(height: spacing.s4),
        ],
      ),
    );
  }

  /// An empty template is accepted and means "no downloads": rule R1 is
  /// better served by a user who can switch the exception off entirely than
  /// by one who has to trust that we never fire it.
  void _submit() {
    final value = _value.text.trim();
    if (value.isNotEmpty &&
        !AppSettings(ruleSetSource: value).isRuleSetSourceEnabled) {
      setState(() => _showError = true);
      return;
    }
    Navigator.of(context).pop(value);
  }
}

class _DeleteConfirmation extends StatelessWidget {
  const _DeleteConfirmation({
    required this.body,
    required this.confirmLabel,
    required this.cancelLabel,
  });

  final String body;
  final String confirmLabel;
  final String cancelLabel;

  @override
  Widget build(BuildContext context) {
    final spacing = context.spacing;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: spacing.s4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            body,
            style: context.typography.body.copyWith(
              color: context.colors.textSecondary,
            ),
          ),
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
