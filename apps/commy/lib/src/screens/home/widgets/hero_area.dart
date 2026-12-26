import 'dart:async';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/screens/home/widgets/node_picker_sheet.dart';
import 'package:commy/src/state/access_check.dart';
import 'package:commy/src/state/library_providers.dart';
import 'package:commy/src/state/tunnel_controller.dart';
import 'package:commy/src/widgets/node_descriptors.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Everything above the server list: the answer, the dial and the route.
///
/// docs/04-design-system.md §8 and §9. The screen opens with the answer to
/// the question it exists for — "Connected", "Not connected" — centred above
/// three readouts: download, session time and upload while the tunnel is up;
/// a traffic destination hint while it is not. The large connection dial is
/// the primary action, on the same axis as the clock. Below
/// it, the compact route keeps the server picker and access check beside
/// what they act on. A device failure restores the route's first stop.
///
/// The picker opens at every width; it loses its chevron only when there is
/// nothing to pick between.
class HeroArea extends ConsumerWidget {
  /// Creates the area.
  const HeroArea({this.searching = false, super.key});

  /// During a phone search keep the chosen server in reach, above the results.
  final bool searching;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Translations.of(context);
    final spacing = context.spacing;
    final colors = context.colors;
    final type = context.typography;
    final status = ref.watch(tunnelStatusProvider);
    final action = ref.watch(tunnelControllerProvider);
    final access = ref.watch(accessCheckProvider);
    final connectState = ConnectState.of(status);
    // A refused update is folded into an error even when the previous
    // session still owns the VPN. The next tap stops that session.
    final reported = ref.watch(coreStatusProvider).value ?? status;
    final stillUp = status is TunnelError &&
        (reported is TunnelConnected || reported is TunnelChecking);
    // On Auto the stop names the server the group landed on, and says that
    // the group chose it: "Auto" alone would leave the question this stop
    // exists to answer — through what? — unanswered.
    final isAuto = ref.watch(autoSelectedProvider);
    final node = isAuto
        ? ref.watch(autoNodeProvider)
        : ref.watch(manualRouteNodeProvider);
    // The flag a panel typed into the name goes into the flag slot, exactly
    // as in the list below.
    final label = node == null ? null : NodeLabel.of(node);
    final nodes = ref.watch(nodesProvider).value ?? const <ProxyNode>[];
    final hasChoice = NodePickerSheet.isOffered(nodes);
    final traffic = ref.watch(trafficProvider).value;
    final now = ref.watch(clockProvider).value ?? DateTime.now();
    final isChecking = status is TunnelChecking || action.isChecking;
    final checkFailed = access != null && !access.passed;

    final serverName = node == null
        ? (isAuto ? t.home.auto : t.home.noNodeSelected)
        : isAuto
            ? t.route.pickedByAuto(name: label!.text)
            : label!.text;
    final tags = <NodeTag>[
      if (isAuto)
        NodeTag(node == null ? t.route.autoWaiting : t.route.autoPicked),
      if (!isAuto && node != null) ...NodeDescriptors.of(node),
    ];
    final flag = node == null
        ? (isAuto
            ? const CountryFlag(countryCode: CountryFlag.europeanUnion)
            : null)
        : CountryFlag(
            countryCode: label!.countryCode,
            semanticLabel: label.countryCode == null
                ? null
                : t.a11y.flag(country: label.countryCode!),
          );

    final String? internetStatus;
    final CommyTone internetTone;
    if (isChecking) {
      internetStatus = t.route.checking;
      internetTone = CommyTone.neutral;
    } else if (connectState == ConnectState.connected && access != null) {
      internetStatus = access.passed
          ? t.route.online(ms: access.milliseconds ?? 0)
          : t.route.noAnswer;
      internetTone = access.passed ? CommyTone.connected : CommyTone.connecting;
    } else {
      internetStatus = null;
      internetTone = CommyTone.neutral;
    }

    final failure = switch (status) {
      TunnelError(:final failure) => failure,
      _ => null,
    };
    final breakAt = failure != null
        ? _breakOf(failure)
        : checkFailed && connectState == ConnectState.connected
            ? RouteBreak.internet
            : null;

    final answer = switch ((stillUp, action.configRefused)) {
      (true, true) => t.route.configUnchanged,
      _ when searching && status.isBlocking => t.route.blockedHint,
      _ => _answer(connectState, t),
    };
    final tunnelUp = connectState.isTunnelUp;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (!searching) ...[
          Padding(
            padding: EdgeInsets.fromLTRB(
              spacing.s4,
              spacing.s2,
              spacing.s4,
              spacing.s0,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (tunnelUp || stillUp)
                  MetricsStrip(
                    compact: true,
                    uplink: traffic?.uplink ?? 0,
                    downlink: traffic?.downlink ?? 0,
                    session: _sessionOf(stillUp ? reported : status, now),
                    isActive: true,
                    uplinkLabel: t.metrics.up,
                    sessionLabel: t.metrics.time,
                    downlinkLabel: t.metrics.down,
                    uplinkTotal: traffic?.uplinkTotal ?? 0,
                    downlinkTotal: traffic?.downlinkTotal ?? 0,
                    totalLabel: (value) => t.metrics.total(value: value),
                  )
                else if (status.isBlocking)
                  Semantics(
                    container: true,
                    liveRegion: true,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          CommyIcons.lock,
                          color: colors.statusInfo,
                          size: CommySizes.iconInline,
                        ),
                        SizedBox(width: spacing.s2),
                        Flexible(
                          child: Text(
                            t.route.blockedHint,
                            textAlign: TextAlign.center,
                            style: type.body.copyWith(color: colors.statusInfo),
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  Semantics(
                    container: true,
                    child: Text(
                      _hint(connectState, t, hasServers: nodes.isNotEmpty),
                      textAlign: TextAlign.center,
                      style: type.body.copyWith(color: colors.textSecondary),
                    ),
                  ),
              ],
            ),
          ),
          SizedBox(height: spacing.s4),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: spacing.s4),
            child: _MainAction(
              state: connectState,
              disconnectOnError: stillUp,
              onPressed: nodes.isNotEmpty ||
                      tunnelUp ||
                      stillUp ||
                      connectState.isTransitional
                  ? () => _toggle(ref)
                  : null,
            ),
          ),
          SizedBox(height: spacing.s4),
        ],
        Padding(
          padding: EdgeInsets.symmetric(horizontal: spacing.s4),
          child: ConnectionRoute(
            compact: true,
            stateLabel: answer,
            semanticLabel: t.route.summary(
              device: t.route.device,
              server: serverName,
              internet: internetStatus == null
                  ? t.route.internet
                  : '${t.route.internet}: $internetStatus',
              state: answer,
            ),
            state: connectState,
            deviceLabel: t.route.device,
            serverName: serverName,
            internetLabel: t.route.internet,
            flag: flag,
            tags: tags,
            latency: node?.latency,
            onServerTap: hasChoice
                ? () => unawaited(NodePickerSheet.show(context))
                : null,
            serverSemanticLabel: t.home.selectNode,
            internetStatus: internetStatus,
            internetTone: internetTone,
            checkLabel: t.route.check,
            onCheck: tunnelUp && !searching ? () => _check(ref) : null,
            isChecking: isChecking,
            breakAt: breakAt,
          ),
        ),
        SizedBox(height: spacing.s6),
      ],
    );
  }

  /// Where the route broke, by what broke it.
  ///
  /// The device: the VPN permission was refused, or the helper that owns the
  /// tunnel on a desktop is not there. Everything else that keeps a tunnel
  /// from coming up — a configuration, a protocol, the core — happened on the
  /// way to the server.
  static RouteBreak _breakOf(CommyFailure failure) => switch (failure) {
        PermissionDeniedFailure() ||
        HelperUnavailableFailure() =>
          RouteBreak.device,
        _ => RouteBreak.server,
      };

  void _toggle(WidgetRef ref) {
    // The one tap that matters most gets the lightest tick, on the same
    // frame the button sinks: cause and feel together (docs/04 §7).
    unawaited(HapticFeedback.lightImpact());
    unawaited(ref.read(tunnelControllerProvider.notifier).toggle());
  }

  void _check(WidgetRef ref) {
    // The button is the one place exception E-1 may fire from
    // (docs/09-security-privacy.md); the automatic probe after a connect
    // calls `check()` without the flag.
    unawaited(
      ref.read(tunnelControllerProvider.notifier).check(includeIp: true),
    );
  }

  /// How long the tunnel has been up, or zero when it is not.
  Duration _sessionOf(TunnelStatus status, DateTime now) => switch (status) {
        TunnelConnected(:final since) => now.difference(since),
        TunnelChecking(:final since) => now.difference(since),
        TunnelIdle() ||
        TunnelStarting() ||
        TunnelStopping() ||
        TunnelError() =>
          Duration.zero,
      };

  /// The answer: what the route says, in words.
  ///
  /// A tunnel being checked is already "Connected" — the route's last leg
  /// says the check is still running — so the heading does not flicker
  /// between two words the moment the probe comes back.
  static String _answer(ConnectState state, Translations t) => switch (state) {
        ConnectState.idle => t.route.idle,
        ConnectState.starting => t.route.starting,
        ConnectState.checking || ConnectState.connected => t.route.connected,
        ConnectState.stopping => t.route.stopping,
        ConnectState.error => t.route.error,
      };

  /// Offer the next action without assuming a route outside the app.
  /// A failure explains itself in the banner below the button.
  static String _hint(
    ConnectState state,
    Translations t, {
    required bool hasServers,
  }) =>
      switch (state) {
        ConnectState.idle ||
        ConnectState.error =>
          hasServers ? t.connect.hint : t.connect.noServers,
        ConnectState.starting => t.route.startingHint,
        ConnectState.stopping => t.route.stoppingHint,
        ConnectState.checking || ConnectState.connected => '',
      };
}

/// The one action of the screen: "Connect" or "Disconnect", in words.
///
/// The verb names the result (docs/04 §12). The ring and power symbol show
/// the state. Stopping takes no tap until the core has let go.
class _MainAction extends StatelessWidget {
  const _MainAction({
    required this.state,
    required this.disconnectOnError,
    required this.onPressed,
  });

  final bool disconnectOnError;

  final ConnectState state;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final label = switch (state) {
      ConnectState.error when disconnectOnError => t.route.disconnect,
      ConnectState.idle || ConnectState.error => t.route.connect,
      ConnectState.starting => t.route.cancel,
      ConnectState.checking || ConnectState.connected => t.route.disconnect,
      ConnectState.stopping => t.route.stopping,
    };
    return ConnectButton(
      state: state,
      label: label,
      showLabel: false,
      onPressed: onPressed,
    );
  }
}
