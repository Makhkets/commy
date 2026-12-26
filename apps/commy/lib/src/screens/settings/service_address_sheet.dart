import 'dart:async';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/state/settings_controller.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';

/// Edits a public service address without issuing a test request.
class ServiceAddressSheet extends StatefulWidget {
  /// Creates the editor.
  const ServiceAddressSheet({
    required this.current,
    required this.onSave,
    this.service = ServiceEndpoint.ip,
    super.key,
  });

  /// Edits a mirror template. Saving an empty template disables downloads.
  const ServiceAddressSheet.ruleSets({
    required this.current,
    required this.onSave,
    super.key,
  }) : service = null;

  /// A service URL, or null for a rule set template.
  final ServiceEndpoint? service;

  /// Last configured address. A legacy private URL is never echoed here.
  final String current;

  /// Stores the checked address, or returns false to keep the draft open.
  final Future<bool> Function(String url) onSave;

  /// Shows the editor without opening any URL.
  static Future<void> show(
    BuildContext context,
    String current,
    SettingsController controller, {
    ServiceEndpoint service = ServiceEndpoint.ip,
  }) =>
      CommySheet.show<void>(
        context: context,
        title: switch (service) {
          ServiceEndpoint.ip =>
            Translations.of(context).settings.silence.editIpCheck,
          ServiceEndpoint.latency =>
            Translations.of(context).settings.silence.probeHost,
        },
        builder: (_) => ServiceAddressSheet(
          service: service,
          current: current,
          onSave: switch (service) {
            ServiceEndpoint.ip => controller.setIpCheckUrl,
            ServiceEndpoint.latency => controller.setLatencyProbeUrl,
          },
        ),
      );

  @override
  State<ServiceAddressSheet> createState() => _ServiceAddressSheetState();
}

enum _Problem { invalid, storage }

class _ServiceAddressSheetState extends State<ServiceAddressSheet> {
  late final _value = TextEditingController(
    text: _validated(widget.current) ?? '',
  );
  _Problem? _problem;
  bool _saving = false;

  @override
  void dispose() {
    _value.dispose();
    super.dispose();
  }

  String? _validated(String input) {
    final service = widget.service;
    if (service != null) return service.parse(input)?.toString();
    final source = input.trim();
    if (source.isEmpty) return '';
    return AppSettings(ruleSetSource: source).isRuleSetSourceEnabled
        ? source
        : null;
  }

  Future<void> _submit() async {
    if (_saving) {
      return;
    }
    final address = _validated(_value.text);
    if (address == null) {
      setState(() => _problem = _Problem.invalid);
      return;
    }
    setState(() {
      _saving = true;
      _problem = null;
    });
    final saved = await widget.onSave(address);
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
    final (label, help, defaultUrl, invalid) = switch (widget.service) {
      ServiceEndpoint.ip => (
          labels.endpointLabel,
          labels.endpointHelp,
          SettingsController.defaultIpCheckUrl,
          labels.endpointInvalid,
        ),
      ServiceEndpoint.latency => (
          labels.probeLabel,
          labels.probeHelp,
          AppSettings.defaultLatencyProbeUrl,
          labels.probeInvalid,
        ),
      null => (
          t.ruleSets.sourceLabel,
          t.ruleSets.sourceHelp(
            token: AppSettings.ruleSetTagToken,
            kind: AppSettings.ruleSetKindToken,
          ),
          AppSettings.defaultRuleSetSource,
          t.ruleSets.sourceInvalid,
        ),
    };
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
            labelText: label,
            helperText: help,
            hintText:
                widget.service == null ? t.ruleSets.sourceOff : defaultUrl,
            suffix: ValueListenableBuilder<TextEditingValue>(
              valueListenable: _value,
              builder: (context, value, _) => value.text.isEmpty || _saving
                  ? const SizedBox.shrink()
                  : CommyIconButton(
                      icon: CommyIcons.close,
                      semanticLabel: t.a11y.clearField,
                      onPressed: () {
                        _value.clear();
                        setState(() => _problem = null);
                      },
                    ),
            ),
            errorText: switch (_problem) {
              _Problem.invalid => invalid,
              _Problem.storage => labels.endpointSaveFailed,
              null => null,
            },
            isMonospace: true,
            minLines: 1,
            maxLines: 4,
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
                    _value.value = TextEditingValue(
                      text: defaultUrl,
                      selection:
                          TextSelection.collapsed(offset: defaultUrl.length),
                    );
                    setState(() => _problem = null);
                  },
          ),
          SizedBox(height: spacing.s3),
        ],
      ),
    );
  }
}
