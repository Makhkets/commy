import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/i18n/translations_locale.dart';
import 'package:commy/src/screens/diagnostics/transfer_pair.dart';
import 'package:commy/src/widgets/settings_tile.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';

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

  /// Opens a read-only sheet. No query or destination is persisted.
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
        ],
      ),
    );
  }
}
