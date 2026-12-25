import 'dart:async';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/state/ip_check_endpoint.dart';
import 'package:commy/src/state/settings_controller.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';

/// Edits the service used by an explicit IP check. Saving does not probe it.
class IpCheckSheet extends StatefulWidget {
  /// Creates the editor.
  const IpCheckSheet({required this.current, required this.onSave, super.key});

  /// Last configured address. A legacy private URL is never echoed here.
  final String current;

  /// Stores the checked address, or returns false to keep the draft open.
  final Future<bool> Function(String url) onSave;

  /// Shows the editor without opening any URL.
  static Future<void> show(
    BuildContext context,
    String current,
    SettingsController controller,
  ) =>
      CommySheet.show<void>(
        context: context,
        title: Translations.of(context).settings.silence.editIpCheck,
        builder: (_) =>
            IpCheckSheet(current: current, onSave: controller.setIpCheckUrl),
      );

  @override
  State<IpCheckSheet> createState() => _IpCheckSheetState();
}

enum _Problem { invalid, storage }

class _IpCheckSheetState extends State<IpCheckSheet> {
  late final _value = TextEditingController(
    text: IpCheckEndpoint.parse(widget.current)?.toString() ?? '',
  );
  _Problem? _problem;
  bool _saving = false;

  @override
  void dispose() {
    _value.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_saving) {
      return;
    }
    if (IpCheckEndpoint.parse(_value.text) == null) {
      setState(() => _problem = _Problem.invalid);
      return;
    }
    setState(() {
      _saving = true;
      _problem = null;
    });
    final saved = await widget.onSave(_value.text);
    if (!mounted) {
      return;
    }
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
    final labels = t.settings.silence;
    final spacing = context.spacing;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: spacing.s5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          CommyTextField(
            controller: _value,
            autofocus: true,
            enabled: !_saving,
            labelText: labels.endpointLabel,
            helperText: labels.endpointHelp,
            hintText: SettingsController.defaultIpCheckUrl,
            errorText: switch (_problem) {
              _Problem.invalid => labels.endpointInvalid,
              _Problem.storage => labels.endpointSaveFailed,
              null => null,
            },
            isMonospace: true,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.done,
            onChanged: (_) {
              if (_problem != null) {
                setState(() => _problem = null);
              }
            },
            onSubmitted: (_) => unawaited(_submit()),
          ),
          SizedBox(height: spacing.s4),
          CommyButton(
            label: t.common.save,
            isLoading: _saving,
            onPressed: () => unawaited(_submit()),
          ),
          SizedBox(height: spacing.s1),
          CommyButton(
            label: labels.endpointReset,
            variant: CommyButtonVariant.ghost,
            onPressed: _saving
                ? null
                : () {
                    _value.text = SettingsController.defaultIpCheckUrl;
                    setState(() => _problem = null);
                  },
          ),
          SizedBox(height: spacing.s3),
        ],
      ),
    );
  }
}
