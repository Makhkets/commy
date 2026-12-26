import 'dart:async';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/state/settings_controller.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';

/// Confirms guest access before opening a listener beyond loopback.
class LanAccessSheet extends StatefulWidget {
  /// Creates the editor with the last saved port.
  const LanAccessSheet({
    required this.port,
    required this.grantAccess,
    required this.canShare,
    required this.onSave,
    super.key,
  });

  /// The current local listener port.
  final int port;

  /// Whether this action also enables access from other devices.
  final bool grantAccess;

  /// Checks local permission and conflicts before changing any setting.
  final Future<bool> Function(int port) canShare;

  /// Saves the port and returns false to keep the draft open on failure.
  final Future<bool> Function(int port) onSave;

  /// Shows the grant or port editor without changing the listener.
  static Future<void> show(
    BuildContext context,
    AppSettings settings,
    SettingsController controller,
  ) {
    final labels = Translations.of(context).settings.connection;
    final grant = !settings.allowLan;
    return CommySheet.show<void>(
      context: context,
      title: grant ? labels.allowLan : labels.lanEdit,
      builder: (_) => LanAccessSheet(
        port: settings.mixedPort,
        grantAccess: grant,
        canShare: controller.canSharePort,
        onSave: (port) => controller.saveLanPort(port, grantAccess: grant),
      ),
    );
  }

  @override
  State<LanAccessSheet> createState() => _LanAccessSheetState();
}

enum _Problem { invalid, unavailable, storage }

class _LanAccessSheetState extends State<LanAccessSheet> {
  late final _value = TextEditingController(text: widget.port.toString());
  _Problem? _problem;
  bool _saving = false;

  @override
  void dispose() {
    _value.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_saving) return;
    final input = _value.text.trim();
    final port = RegExp(r'^[0-9]{1,5}$').hasMatch(input)
        ? int.tryParse(input, radix: 10)
        : null;
    if (port == null || !AppSettings.isValidMixedPort(port)) {
      setState(() => _problem = _Problem.invalid);
      return;
    }
    setState(() {
      _saving = true;
      _problem = null;
    });
    final available = await widget.canShare(port);
    if (!mounted || ModalRoute.of(context)?.isActive == false) return;
    if (!available) {
      setState(() {
        _saving = false;
        _problem = _Problem.unavailable;
      });
      return;
    }
    final saved = await widget.onSave(port);
    if (!mounted) return;
    if (saved) {
      Navigator.of(context).pop();
    } else {
      setState(() {
        _saving = false;
        _problem = _Problem.storage;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final labels = t.settings.connection;
    final spacing = context.spacing;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: spacing.s5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            labels.lanExplain,
            style: context.typography.body.copyWith(
              color: context.colors.textSecondary,
            ),
          ),
          SizedBox(height: spacing.s4),
          CommyTextField(
            controller: _value,
            enabled: !_saving,
            labelText: labels.lanPort,
            helperText: labels.lanHint,
            errorText: switch (_problem) {
              _Problem.invalid => labels.lanInvalid,
              _Problem.unavailable => labels.lanUnavailable,
              _Problem.storage => labels.lanSaveFailed,
              null => null,
            },
            isMonospace: true,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            onChanged: (_) {
              if (_problem != null) setState(() => _problem = null);
            },
          ),
          SizedBox(height: spacing.s4),
          CommyButton(
            label: widget.grantAccess ? labels.lanGrant : t.common.save,
            isLoading: _saving,
            onPressed: () => unawaited(_submit()),
          ),
          SizedBox(height: spacing.s1),
          CommyButton(
            label: t.common.cancel,
            variant: CommyButtonVariant.ghost,
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
          ),
          SizedBox(height: spacing.s3),
        ],
      ),
    );
  }
}
