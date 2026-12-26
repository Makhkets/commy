import 'dart:async';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/di/use_case_providers.dart';
import 'package:commy/src/i18n/translations_locale.dart';
import 'package:commy/src/screens/diagnostics/transfer_pair.dart';
import 'package:commy/src/state/tunnel_controller.dart';
import 'package:commy/src/widgets/confirm_sheet.dart';
import 'package:commy/src/widgets/settings_tile.dart';
import 'package:commy/src/widgets/toast_messenger.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// One snapshot, fixed when the row was tapped. The original socket may
/// close or its identifier may be reused while the user reads the rule.
class ConnectionSheet extends StatelessWidget {
  /// Creates the details of a single connection.
  const ConnectionSheet({
    required this.connection,
    required this.captured,
    this.serverName,
    super.key,
  });

  /// The row at the time of the tap.
  final ConnectionInfo connection;

  /// Human-readable server name at capture time, when the tag was known.
  final String? serverName;

  /// Used to label the snapshot, including the age on that row.
  final DateTime captured;

  /// Opens the captured details. No query or destination is persisted.
  static Future<void> show(
    BuildContext context,
    ConnectionInfo connection,
    DateTime captured, {
    String? serverName,
  }) {
    return CommySheet.show<void>(
      context: context,
      title: Translations.of(context).diagnostics.connectionTitle,
      builder: (_) => ConnectionSheet(
        connection: connection,
        captured: captured,
        serverName: serverName,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final labels = t.diagnostics;
    final spacing = context.spacing;
    final age = connection.ageAt(captured);
    final time = MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(captured.toLocal()),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    String field(String value) => value.isEmpty ? t.common.dash : value;
    return SelectionArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          SettingsSection(
            children: [
              SettingsTile(
                title: labels.connectionHost,
                subtitle: field(connection.host),
                isMonospaceSubtitle: true,
              ),
              SettingsTile(
                title: labels.connectionRule,
                subtitle:
                    connection.rule.isEmpty ? labels.noRule : connection.rule,
                isMonospaceSubtitle: true,
              ),
              SettingsTile(
                title: labels.connectionOutbound,
                subtitle: serverName == null
                    ? field(connection.outbound)
                    : '$serverName\n${connection.outbound}',
                isMonospaceSubtitle: true,
              ),
              SettingsTile(
                title: labels.connectionNetwork,
                value: field(connection.network).toUpperCase(),
              ),
              SettingsTile(
                title: labels.connectionAge,
                value: CommyDurationFormat.clock(
                  age.isNegative ? Duration.zero : age,
                ),
              ),
            ],
          ),
          SectionLabel(labels.connectionAt(time: time)),
          SettingsSection(
            children: [
              Padding(
                padding: EdgeInsets.all(spacing.s4),
                child: TransferPair(
                  down: CommyByteFormat.bytes(
                    connection.downloadTotal,
                    locale: t.flutterLocale,
                  ),
                  up: CommyByteFormat.bytes(
                    connection.uploadTotal,
                    locale: t.flutterLocale,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: spacing.s5),
          _EndConnection(connection),
          SizedBox(height: spacing.s5),
        ],
      ),
    );
  }
}

// The counters and route above stay frozen. Only the availability of the
// action follows the live stream, so a stale sheet can never target a peer.
class _EndConnection extends ConsumerStatefulWidget {
  const _EndConnection(this.connection);

  final ConnectionInfo connection;

  @override
  ConsumerState<_EndConnection> createState() => _EndConnectionState();
}

class _EndConnectionState extends ConsumerState<_EndConnection> {
  bool _confirming = false;
  bool _submitting = false;
  bool _requested = false;
  bool _ended = false;

  bool _active(AsyncValue<TunnelStatus> status) => switch (status.value) {
        TunnelConnected() || TunnelChecking() => true,
        _ => false,
      };

  bool _live(AsyncValue<List<ConnectionInfo>> value) =>
      value.asData?.value.any(
        (row) =>
            row.id == widget.connection.id &&
            row.start.isAtSameMomentAs(widget.connection.start),
      ) ??
      false;

  @override
  Widget build(BuildContext context) {
    final labels = Translations.of(context).diagnostics;
    final active = ref.watch(coreStatusProvider.select(_active));
    final available =
        active && !_ended && ref.watch(connectionsProvider.select(_live));
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: context.spacing.s4),
      child: !available || _requested
          ? Semantics(
              liveRegion: true,
              child: Text(
                available ? labels.connectionRequested : labels.connectionEnded,
                textAlign: TextAlign.center,
                style: context.typography.footnote.copyWith(
                  color: context.colors.textSecondary,
                ),
              ),
            )
          : CommyButton(
              label: labels.connectionEnd,
              variant: CommyButtonVariant.secondary,
              isFullWidth: true,
              isLoading: _submitting,
              onPressed: () => unawaited(_end()),
            ),
    );
  }

  Future<void> _end() async {
    if (_confirming || _submitting || _requested || _ended) return;
    _confirming = true;
    final t = Translations.of(context);
    final labels = t.diagnostics;
    final host = widget.connection.host;
    final confirmed = await ConfirmSheet.show(
      context,
      title: labels.connectionQuestion,
      body: labels.connectionWarning(host: host.isEmpty ? t.common.dash : host),
      confirmLabel: labels.connectionConfirm,
      cancelLabel: t.common.cancel,
      icon: CommyIcons.close,
    );
    _confirming = false;
    if (!mounted || !confirmed) return;
    if (!_active(ref.read(coreStatusProvider)) ||
        !_live(ref.read(connectionsProvider))) {
      setState(() => _ended = true);
      return;
    }
    setState(() => _submitting = true);
    final result =
        await ref.read(closeConnectionUseCaseProvider)(widget.connection);
    if (!mounted) return;
    setState(() {
      _submitting = false;
      _requested = result.valueOrNull == true;
      _ended = result.valueOrNull == false;
    });
    if (result.isErr) {
      ToastMessenger.show(
        context,
        message: labels.connectionFailed,
        tone: CommyTone.error,
        icon: CommyIcons.warning,
      );
    }
  }
}
