import 'dart:async';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/state/service_endpoint.dart';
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

  /// Determines the allowed URL schemes, explanation and default address.
  final ServiceEndpoint service;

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
    text: widget.service.parse(widget.current)?.toString() ?? '',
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
    if (widget.service.parse(_value.text) == null) {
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
    final ip = widget.service == ServiceEndpoint.ip;
    final defaultUrl = ip
        ? SettingsController.defaultIpCheckUrl
        : AppSettings.defaultLatencyProbeUrl;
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
            labelText: ip ? labels.endpointLabel : labels.probeLabel,
            helperText: ip ? labels.endpointHelp : labels.probeHelp,
            hintText: defaultUrl,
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
              _Problem.invalid =>
                ip ? labels.endpointInvalid : labels.probeInvalid,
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
