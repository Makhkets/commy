import 'dart:async';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/di/infrastructure_providers.dart';
import 'package:commy/src/i18n/failure_text.dart';
import 'package:commy/src/router/app_routes.dart';
import 'package:commy/src/screens/diagnostics/config_viewer.dart';
import 'package:commy/src/screens/diagnostics/diagnostics_shell.dart';
import 'package:commy/src/state/app_visibility.dart';
import 'package:commy/src/state/tunnel_controller.dart';
import 'package:commy/src/widgets/toast_messenger.dart';
import 'package:commy_config/commy_config.dart';
import 'package:commy_data/commy_data.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

/// The generated sing-box configuration, read only.
///
/// This is transparency as a feature, not a debug leftover: the user is
/// entitled to see exactly what was handed to the core. It goes through
/// `ConfigRedactor` first — the document holds a UUID and a password, and a
/// screen you can screenshot is not a place for either (rule R2, rule R3).
///
/// It is also where "show the config" on a refused connect leads, so a
/// refusal outranks the last document that worked: the tab shows what was
/// refused and why, or — when the builder refused and there never was a
/// document — the reason alone.
class ConfigScreen extends ConsumerStatefulWidget {
  /// Creates the screen.
  const ConfigScreen({super.key});

  @override
  ConsumerState<ConfigScreen> createState() => _ConfigScreenState();
}

class _ConfigScreenState extends ConsumerState<ConfigScreen> {
  bool _hideServers = true;

  void _conceal() {
    if (!_hideServers) setState(() => _hideServers = true);
  }

  @override
  Widget build(BuildContext context) {
    ref
      ..listen(appVisibleProvider, (_, visible) {
        if (!visible) _conceal();
      })
      ..listen(
        tunnelControllerProvider.select(
          (state) => (state.lastConfig, state.rejectedConfig),
        ),
        (_, __) => _conceal(),
      );
    final t = Translations.of(context);
    final tunnel = ref.watch(tunnelControllerProvider);
    // A refusal only when a connect or reload said so. The same failure type
    // comes back from a switch the core did not recognise and from a probe
    // URL that is not one; the tunnel is up on the last document that worked
    // then, and that is what this tab owes the user, without a headline about
    // a build that never failed.
    final refusal = switch (tunnel.failure) {
      final ConfigInvalidFailure failure when tunnel.configRefused => failure,
      _ => null,
    };
    final rejected = refusal == null ? null : tunnel.rejectedConfig;
    final config = rejected ?? tunnel.lastConfig;

    if (config == null) {
      return DiagnosticsShell(
        route: AppRoutes.diagnosticsConfig,
        // The connect-first empty state after a refused connect sent the user
        // back to the very button that had just failed. What the builder
        // objected to is the one thing this tab can still say.
        child: refusal == null
            ? EmptyState(
                icon: CommyIcons.document,
                title: t.diagnostics.configEmpty,
                message: t.diagnostics.configEmptyBody,
                actionLabel: t.diagnostics.goConnect,
                onAction: () => context.go(AppRoutes.home),
              )
            : EmptyState(
                icon: CommyIcons.warning,
                title: t.diagnostics.configNotBuilt,
                message: _reason(refusal, t),
                actionLabel: t.error.openLogs,
                onAction: () => context.go(AppRoutes.diagnosticsLogs),
              ),
      );
    }

    final text = ConfigRedactor.export(config, hideServers: _hideServers);

    return ConfigViewer(
      text: text,
      hideServers: _hideServers,
      onToggleAddresses: () => setState(() => _hideServers = !_hideServers),
      onCopy: () => unawaited(_copy(text)),
      // A refused reload may leave the last accepted document running.
      refusal: refusal == null
          ? null
          : ErrorBanner(
              title: rejected == null
                  ? t.diagnostics.configNotBuilt
                  : t.diagnostics.configRefused,
              message: _reason(
                refusal,
                t,
                hidden: _hideServers ? config : null,
              ),
            ),
    );
  }

  /// What was wrong with the document, in the words of whoever refused it.
  ///
  /// Redacted like a log line: a core's complaint can quote the field it
  /// choked on, and that field can be the credential (rule R3).
  static String _reason(
    ConfigInvalidFailure failure,
    Translations t, {
    CoreConfig? hidden,
  }) {
    final source = failure.detail;
    final String detail;
    if (hidden == null) {
      detail = const LogRedactor().redact(source).trim();
    } else {
      // Only include hosts that occur in this error. A large subscription
      // can contribute thousands of addresses to the selector.
      final lower = source.toLowerCase();
      final redactor = LogRedactor(
        serverHosts: () => ConfigRedactor.serverAddresses(hidden)
            .where((host) => lower.contains(host.toLowerCase())),
      );
      detail = redactor.redactForExport(source).trim();
    }
    return detail.isEmpty ? FailureText.of(failure, t).message : detail;
  }

  /// Copies the redacted document and says whether it landed.
  ///
  /// The write used to be fire-and-forget with no message at all, so the one
  /// button on this screen looked equally broken whether it had worked or
  /// not. Same toast as the log tab next door, for the same reason.
  Future<void> _copy(String text) async {
    final t = Translations.of(context);
    final result = await ref.read(clipboardProvider).write(text);
    if (!mounted) {
      return;
    }
    final failure = result.failureOrNull;
    ToastMessenger.show(
      context,
      message: failure == null
          ? t.diagnostics.copied
          : FailureText.of(failure, t).message,
      tone: failure == null ? CommyTone.info : CommyTone.error,
      icon: failure == null ? CommyIcons.copy : CommyIcons.warning,
    );
  }
}
