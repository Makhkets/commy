import 'dart:async';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/di/infrastructure_providers.dart';
import 'package:commy/src/router/app_routes.dart';
import 'package:commy/src/router/app_sections.dart';
import 'package:commy/src/screens/home/widgets/node_row.dart';
import 'package:commy/src/screens/settings/backup_section.dart';
import 'package:commy/src/screens/settings/lan_access_sheet.dart';
import 'package:commy/src/screens/settings/rule_sets_screen.dart';
import 'package:commy/src/screens/settings/service_address_sheet.dart';
import 'package:commy/src/state/library_providers.dart';
import 'package:commy/src/state/settings_controller.dart';
import 'package:commy/src/widgets/async_section.dart';
import 'package:commy/src/widgets/confirm_sheet.dart';
import 'package:commy/src/widgets/settings_tile.dart';
import 'package:commy/src/widgets/toast_messenger.dart';
import 'package:commy_config/commy_config.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

/// The settings index. Searching reuses each row's live value and action.
class SettingsScreen extends ConsumerStatefulWidget {
  /// Creates the screen.
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final _query = TextEditingController();
  bool _searching = false;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _toggleSearch() {
    _query.clear();
    setState(() => _searching = !_searching);
  }

  void _clearSearch() {
    _query.clear();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final settings = ref.watch(settingsProvider);
    final routing = ref.watch(routingPolicyProvider).value;

    final label = _searching ? t.settings.closeSearch : t.settings.find;
    final spacing = context.spacing;
    final body = AsyncSection<AppSettings>(
      value: settings,
      skeleton: const ListSkeleton(rows: 6, hasHeader: true),
      onRetry: () => ref.invalidate(settingsProvider),
      builder: (context, value) => _Body(
        settings: value,
        routing: routing,
        query: _query.text,
        onClear: _clearSearch,
      ),
    );
    return PopScope(
      canPop: !_searching,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _searching) {
          _toggleSearch();
        }
      },
      child: AdaptiveScaffold(
        destinations: AppSection.destinationsFor(t),
        selectedIndex: AppSection.settings.index,
        onDestinationSelected: (index) => AppSection.select(context, index),
        appBar: CommyAppBar.section(
          title: t.settings.title,
          backSemanticLabel: t.a11y.back,
          onBack: _searching ? _toggleSearch : () => context.go(AppRoutes.home),
          actions: [
            CommyIconButton(
              icon: _searching ? CommyIcons.close : CommyIcons.search,
              semanticLabel: label,
              tooltip: label,
              onPressed: _toggleSearch,
            ),
          ],
        ),
        body: _searching
            ? Column(
                children: [
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      spacing.s4,
                      spacing.s2,
                      spacing.s4,
                      spacing.s1,
                    ),
                    child: SearchField(
                      controller: _query,
                      autofocus: true,
                      hintText: t.settings.find,
                      clearSemanticLabel: t.a11y.clearField,
                      onClear: _clearSearch,
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  Expanded(child: body),
                ],
              )
            : body,
      ),
    );
  }
}

class _Body extends ConsumerWidget {
  const _Body({
    required this.settings,
    required this.routing,
    required this.query,
    required this.onClear,
  });

  static final _spaces = RegExp(r'\s+');

  final String query;
  final VoidCallback onClear;

  final AppSettings settings;
  final RoutingPolicy? routing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Translations.of(context);
    final spacing = context.spacing;
    final controller = ref.read(settingsControllerProvider.notifier);

    final normalized = query.trim().toLowerCase();
    final terms =
        normalized.isEmpty ? const <String>[] : normalized.split(_spaces);
    final searching = terms.isNotEmpty;

    List<Widget> group(
      String label,
      List<SettingsTile> entries, {
      bool icons = false,
    }) {
      bool matches(SettingsTile tile) {
        final words = [
          label,
          tile.title,
          if (tile.subtitle case final String subtitle) subtitle,
          if (tile.value case final String value) value,
        ].join(' ').toLowerCase();
        return terms.every(words.contains);
      }

      final tiles = searching ? entries.where(matches).toList() : entries;
      if (tiles.isEmpty) {
        return const [];
      }
      return [
        SectionLabel(label),
        SettingsSection(showsIcons: icons, children: tiles),
      ];
    }

    final network = _networkRows(context, ref, settings);
    final sections = <Widget>[
      ...group(
        t.settings.sections,
        [
          SettingsTile(
            icon: CommyIcons.routing,
            title: t.settings.routing,
            subtitle: _routingSubtitle(t),
            onTap: () => context.go(AppRoutes.routing),
          ),
          SettingsTile(
            icon: CommyIcons.diagnostics,
            title: t.settings.diagnostics,
            subtitle: t.settings.diagnosticsSubtitle,
            onTap: () => context.go(AppRoutes.diagnosticsLogs),
          ),
          SettingsTile(
            icon: CommyIcons.settings,
            title: t.settings.appearance,
            subtitle: t.settings.appearanceSubtitle,
            onTap: () => context.go(AppRoutes.appearance),
          ),
          SettingsTile(
            icon: CommyIcons.info,
            title: t.settings.about,
            subtitle: t.settings.aboutSubtitle,
            onTap: () => context.go(AppRoutes.about),
          ),
        ],
        icons: true,
      ),
      if (searching) ...[
        ...group(
          t.settings.routing,
          [
            SettingsTile(
              icon: CommyIcons.routing,
              title: t.routing.dns,
              onTap: () => context.go(AppRoutes.dns),
            ),
            SettingsTile(
              icon: CommyIcons.server,
              title: t.routing.apps,
              onTap: () => context.go(AppRoutes.apps),
            ),
            SettingsTile(
              icon: CommyIcons.globe,
              title: t.routing.ruleSets,
              onTap: () => context.go(AppRoutes.ruleSets),
            ),
          ],
          icons: true,
        ),
        ...group(
          t.settings.diagnostics,
          [
            for (final (name, route) in [
              (t.diagnostics.logs, AppRoutes.diagnosticsLogs),
              (t.diagnostics.connections, AppRoutes.diagnosticsConnections),
              (t.diagnostics.configTitle, AppRoutes.diagnosticsConfig),
              (t.diagnostics.stats, AppRoutes.diagnosticsStats),
            ])
              SettingsTile(
                title: name,
                onTap: () => context.go(route),
              ),
          ],
        ),
        ...group(t.settings.silence.title, network),
      ] else ...[
        SizedBox(height: spacing.s5),
        _SilencePanel(rows: network),
      ],
      // Right under the list of what leaves the device, because it is one
      // more thing that does — to a host the user entered, so not an
      // exception to rule R1, but an identifier all the same, and an
      // identifier sent without a word here would make the panel above a
      // half-truth.
      ...group(
        t.settings.identity.title,
        [
          SettingsTile(
            icon: CommyIcons.server,
            title: t.settings.identity.send,
            subtitle: t.settings.identity.sendHint,
            trailing: CommySwitch(
              value: settings.sendDeviceId,
              semanticLabel: t.settings.identity.send,
              onChanged: (value) => unawaited(
                controller.setSendDeviceId(enabled: value),
              ),
            ),
          ),
          SettingsTile(
            icon: CommyIcons.refresh,
            title: t.settings.identity.reset,
            subtitle: t.settings.identity.resetHint,
            onTap: () => unawaited(_resetDeviceId(context, controller)),
          ),
        ],
      ),
      ...group(
        t.settings.connection.title,
        [
          SettingsTile(
            icon: CommyIcons.power,
            title: t.settings.connection.autoConnect,
            subtitle: t.settings.connection.autoConnectHint,
            trailing: CommySwitch(
              value: settings.autoConnect,
              semanticLabel: t.settings.connection.autoConnect,
              onChanged: (value) => unawaited(
                controller.setAutoConnect(enabled: value),
              ),
            ),
          ),
          SettingsTile(
            icon: CommyIcons.clock,
            title: t.settings.connection.startOnBoot,
            subtitle: t.settings.connection.startOnBootHint,
            trailing: CommySwitch(
              value: settings.startOnBoot,
              semanticLabel: t.settings.connection.startOnBoot,
              onChanged: (value) => unawaited(
                controller.setStartOnBoot(enabled: value),
              ),
            ),
          ),
          // Not a switch. Blocking traffic when the tunnel dies is a promise
          // this process cannot keep — a killed process blocks nothing — so
          // the row names the mechanism that can keep it, says it belongs to
          // the system, and opens it.
          SettingsTile(
            icon: CommyIcons.block,
            title: t.settings.connection.killSwitch,
            subtitle: t.settings.connection.killSwitchHint,
            onTap: () => unawaited(_openVpnSettings(context, ref)),
          ),
          SettingsTile(
            icon: CommyIcons.offline,
            title: t.settings.connection.hideUnavailable,
            subtitle: t.settings.connection.hideUnavailableHint,
            trailing: CommySwitch(
              value: settings.hideUnavailable,
              semanticLabel: t.settings.connection.hideUnavailable,
              onChanged: (value) => unawaited(
                controller.setHideUnavailable(enabled: value),
              ),
            ),
          ),
          SettingsTile(
            icon: CommyIcons.refresh,
            title: t.settings.connection.failover,
            subtitle: t.settings.connection.failoverHint,
            trailing: CommySwitch(
              value: settings.failover,
              semanticLabel: t.settings.connection.failover,
              onChanged: (value) => unawaited(
                controller.setFailover(enabled: value),
              ),
            ),
          ),
          SettingsTile(
            icon: CommyIcons.globe,
            title: t.settings.connection.allowLan,
            subtitle: settings.allowLan
                ? t.settings.connection.lanActive(port: settings.mixedPort)
                : t.settings.connection.allowLanHint,
            trailing: CommySwitch(
              value: settings.allowLan,
              semanticLabel: t.settings.connection.allowLan,
              onChanged: (value) => unawaited(
                value
                    ? LanAccessSheet.show(context, settings, controller)
                    : controller.disableLan(),
              ),
            ),
          ),
          if (settings.allowLan)
            SettingsTile(
              icon: CommyIcons.settings,
              title: t.settings.connection.lanPort,
              value: settings.mixedPort.toString(),
              onTap: () => unawaited(
                LanAccessSheet.show(context, settings, controller),
              ),
            ),
        ],
      ),
      // How the servers in the list are timed. Three rows and a radio, as
      // on the appearance screen: a choice of one, with the reason for each
      // written under it, because the three answer different questions.
      ...group(
        t.settings.ping.title,
        [
          SettingsTile(
            title: t.settings.silence.probeHost,
            subtitle: _hostText(t, settings.latencyProbeUrl),
            isMonospaceSubtitle: true,
            onTap: () => unawaited(
              ServiceAddressSheet.show(
                context,
                settings.latencyProbeUrl,
                controller,
                service: ServiceEndpoint.latency,
              ),
            ),
          ),
          for (final method in PingMethod.values)
            SettingsTile(
              title: _pingLabel(t, method),
              subtitle: _pingHint(t, method),
              selected: settings.pingMethod == method,
              trailing: CommyRadio<PingMethod>(
                value: method,
                groupValue: settings.pingMethod,
                onChanged: (value) =>
                    unawaited(controller.setPingMethod(value)),
              ),
              onTap: () => unawaited(controller.setPingMethod(method)),
            ),
        ],
      ),
      // Next to Reset on purpose: restoring replaces as much as a reset
      // does, and saving is what makes either of them safe to try.
      ...group(t.settings.backup.title, BackupSection.tilesFor(context, ref)),
      // Last, and each behind a question: the two rows on this screen
      // that undo more than they do.
      ...group(
        t.settings.reset.title,
        [
          SettingsTile(
            icon: CommyIcons.routing,
            title: t.settings.reset.network,
            subtitle: t.settings.reset.networkHint,
            onTap: () => unawaited(_resetNetwork(context, controller)),
          ),
          SettingsTile(
            icon: CommyIcons.refresh,
            title: t.settings.reset.app,
            subtitle: t.settings.reset.appHint,
            onTap: () => unawaited(_resetApp(context, controller)),
          ),
        ],
      ),
    ];
    return ListView(
      key: ValueKey(normalized),
      padding: EdgeInsets.only(bottom: spacing.s10),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        if (sections.isEmpty)
          EmptyState(
            icon: CommyIcons.search,
            title: t.settings.noMatches,
            message: t.settings.searchHelp,
            actionLabel: t.settings.clearSearch,
            onAction: onClear,
          )
        else
          ...sections,
        SizedBox(height: spacing.s6),
      ],
    );
  }

  /// Opens the system VPN settings, or explains that this build has none.
  ///
  /// Desktop and the occasional Android image have no such screen. Saying so
  /// is better than a row that swallows the tap.
  Future<void> _openVpnSettings(BuildContext context, WidgetRef ref) async {
    final t = Translations.of(context);
    final opened = await ref.read(systemSettingsProvider).openVpnSettings();
    if (opened || !context.mounted) {
      return;
    }
    ToastMessenger.show(
      context,
      message: t.settings.connection.killSwitchUnavailable,
      tone: CommyTone.info,
      icon: CommyIcons.info,
    );
  }

  String _pingLabel(Translations t, PingMethod method) => switch (method) {
        PingMethod.get => t.settings.ping.get,
        PingMethod.tcp => t.settings.ping.tcp,
        PingMethod.icmp => t.settings.ping.icmp,
      };

  String _pingHint(Translations t, PingMethod method) => switch (method) {
        PingMethod.get => t.settings.ping.getHint,
        PingMethod.tcp => t.settings.ping.tcpHint,
        PingMethod.icmp => t.settings.ping.icmpHint,
      };

  String _routingSubtitle(Translations t) {
    final policy = routing;
    if (policy == null) {
      return t.settings.routingSubtitle;
    }
    // "По правилам", not the segment's "Правила": next to the count, the
    // segment's word read "Правила · Правила: 3".
    final mode = switch (policy.mode) {
      RoutingMode.global => t.routing.mode.global,
      RoutingMode.rules => t.settings.routingModeRules,
      RoutingMode.direct => t.routing.mode.direct,
    };
    return t.settings.routingValue(mode: mode, count: policy.rules.length);
  }
}

/// The closed list of outgoing requests, with a switch on each.
List<SettingsTile> _networkRows(
  BuildContext context,
  WidgetRef ref,
  AppSettings settings,
) {
  final t = Translations.of(context);
  final routing = ref.watch(routingPolicyProvider).value;
  final controller = ref.read(settingsControllerProvider.notifier);
  // Ad blocking is a switch here and a file somewhere else: the core applies
  // the list, and until it is on disk the switch changes nothing. The row
  // says which of the two it is rather than reporting "on" and leaving the
  // user to learn it from a banner two screens away.
  // Exception E-4 exists only where a provider signs recovery manifests;
  // with none of those it has no host to name and no row (ADR-0019).
  final recovering = <SubscriptionRecovery>[
    for (final subscription
        in ref.watch(subscriptionsProvider).value ?? const <Subscription>[])
      if (subscription.recovery case final SubscriptionRecovery recovery)
        recovery,
  ];
  final onDisk = ref.watch(ruleSetsProvider).value ?? const <RuleSet>[];
  final blockListMissing = (routing?.blockAds ?? false) &&
      !onDisk.any((set) => set.tag == RouteSectionBuilder.adsRuleSetTag);
  final tags = {
    RouteSectionBuilder.adsRuleSetTag,
    for (final set in onDisk) set.tag,
    if (routing != null)
      ...RouteSectionBuilder.requiredRuleSets(
        routing: routing,
        platform: ref.watch(configPlatformProvider),
      ),
  };
  final enabled = recovering.where((source) => source.enabled);
  final mirrors = _hosts(enabled.expand((source) => source.mirrors));
  final points = _hosts(enabled.expand((source) => source.rendezvous));

  return <SettingsTile>[
    SettingsTile(
      icon: CommyIcons.globe,
      title: t.settings.silence.ipCheck,
      // The host, before anything is sent to it: docs/09 asks that
      // the user see where an exception's request goes before it
      // goes, and this row said when but not where.
      subtitle: '${_ipCheckHost(t, settings)}${NodeRow.separator}'
          '${t.settings.silence.ipCheckHint}',
      isMonospaceSubtitle: true,
      trailing: CommySwitch(
        value: settings.isIpCheckEnabled,
        semanticLabel: t.settings.silence.ipCheck,
        onChanged: (value) => unawaited(
          controller.setIpCheck(enabled: value),
        ),
      ),
    ),
    if (settings.isIpCheckEnabled)
      SettingsTile(
        icon: CommyIcons.settings,
        title: t.settings.silence.editIpCheck,
        subtitle: t.settings.silence.endpointHint,
        onTap: () => unawaited(
          ServiceAddressSheet.show(context, settings.ipCheckUrl, controller),
        ),
      ),
    SettingsTile(
      icon: CommyIcons.routing,
      title: t.settings.silence.ruleSets,
      subtitle: settings.isRuleSetAutoUpdateEnabled
          ? t.settings.silence.ruleSetsHintAuto(
              interval: RuleSetsScreen.intervalPhrase(
                t,
                settings.ruleSetUpdateDays,
              ),
            )
          : t.settings.silence.ruleSetsHint,
      trailing: CommySwitch(
        value: routing?.mode == RoutingMode.rules,
        semanticLabel: t.settings.silence.ruleSets,
        onChanged: (value) => unawaited(
          controller.setRuleSetsEnabled(enabled: value),
        ),
      ),
    ),
    SettingsTile(
      icon: CommyIcons.block,
      title: t.settings.silence.blockLists,
      subtitle: blockListMissing
          ? t.settings.silence.blockListsMissing
          : t.settings.silence.blockListsHint,
      trailing: CommySwitch(
        value: routing?.blockAds ?? false,
        semanticLabel: t.settings.silence.blockLists,
        onChanged: (value) => unawaited(
          controller.setBlockAds(enabled: value),
        ),
      ),
      onTap: blockListMissing ? () => context.go(AppRoutes.ruleSets) : null,
    ),
    SettingsTile(
      icon: CommyIcons.document,
      title: t.settings.silence.ruleSource,
      subtitle: _ruleSources(t, settings, tags),
      isMonospaceSubtitle: settings.isRuleSetSourceEnabled,
      onTap: () => context.go(AppRoutes.ruleSets),
    ),
    if (mirrors.isNotEmpty)
      SettingsTile(
        icon: CommyIcons.server,
        title: t.settings.silence.mirrors,
        subtitle: '$mirrors${NodeRow.separator}'
            '${t.settings.silence.mirrorsHint}',
      ),
    if (points.isNotEmpty || (recovering.isNotEmpty && mirrors.isEmpty))
      SettingsTile(
        icon: CommyIcons.lock,
        title: t.settings.silence.recovery,
        subtitle: points.isEmpty
            ? t.settings.silence.recoveryOff
            : '$points${NodeRow.separator}'
                '${t.settings.silence.recoveryHint}',
      ),
  ];
}

class _SilencePanel extends StatelessWidget {
  const _SilencePanel({required this.rows});

  final List<SettingsTile> rows;

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final colors = context.colors;
    final spacing = context.spacing;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Padding(
          padding: EdgeInsets.symmetric(horizontal: spacing.s4),
          // A plain card, not a green one: green says "connected" and
          // nothing else (docs/04-design-system.md §2). The promise is made
          // by the words; the shield is the hint.
          child: Container(
            decoration: BoxDecoration(
              color: colors.bgSurface,
              borderRadius: context.radii.cardAll,
            ),
            padding: EdgeInsets.all(spacing.s4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(
                      CommyIcons.proxy,
                      size: CommySizes.iconControl,
                      color: colors.textPrimary,
                    ),
                    SizedBox(width: spacing.s2),
                    // Flexible: at the largest system font the English title
                    // ran 40 pixels past the panel on a 360 dp phone.
                    Flexible(
                      child: Text(
                        t.settings.silence.title,
                        style: context.typography.title3.copyWith(
                          color: colors.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
                SizedBox(height: spacing.s2),
                Text(
                  t.settings.silence.body,
                  style: context.typography.caption.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
        SizedBox(height: spacing.s3),
        SettingsSection(children: rows),
        Padding(
          padding: EdgeInsets.fromLTRB(
            spacing.s4,
            spacing.s2,
            spacing.s4,
            0,
          ),
          child: Text(
            t.settings.silence.footer,
            style: context.typography.caption.copyWith(
              color: colors.textTertiary,
            ),
          ),
        ),
      ],
    );
  }
}

/// Keep paths, account names and query strings off a screen users may
/// share to explain their settings. A malformed URL must never fall back
/// to the original input.
String _hosts(Iterable<Uri> urls) {
  final hosts = <String>{
    for (final url in urls)
      if (url.host.isNotEmpty && !url.host.contains('%')) url.host,
  }.toList()
    ..sort();
  return hosts.join(', ');
}

String _hostText(Translations t, String input) {
  final url = Uri.tryParse(input.trim());
  final host = url == null ? '' : _hosts([url]);
  return host.isEmpty ? t.settings.silence.invalidSource : host;
}

String _ruleSources(Translations t, AppSettings settings, Set<String> tags) {
  if (!settings.isRuleSetSourceEnabled) {
    return t.settings.silence.noSource;
  }
  final hosts = _hosts(tags.map(settings.ruleSetUrl).whereType<Uri>());
  return hosts.isEmpty ? t.settings.silence.invalidSource : hosts;
}

/// Forgets the device identifier and says which of the two things happened.
///
/// A row that acts with no feedback reads as a row that did nothing, and this
/// one changes what a panel sees on the next refresh.
Future<void> _resetDeviceId(
  BuildContext context,
  SettingsController controller,
) async {
  final t = Translations.of(context);
  final done = await controller.resetDeviceId();
  if (!context.mounted) {
    return;
  }
  ToastMessenger.show(
    context,
    message:
        done ? t.settings.identity.resetDone : t.settings.identity.resetFailed,
    tone: done ? CommyTone.info : CommyTone.error,
    icon: done ? CommyIcons.refresh : CommyIcons.warning,
  );
}

/// Asks, then puts routing and DNS back as they were after install.
Future<void> _resetNetwork(
  BuildContext context,
  SettingsController controller,
) async {
  final t = Translations.of(context);
  final confirmed = await ConfirmSheet.show(
    context,
    title: t.settings.reset.networkConfirm.title,
    body: t.settings.reset.networkConfirm.body,
    confirmLabel: t.settings.reset.confirm,
    cancelLabel: t.settings.reset.cancel,
    icon: CommyIcons.routing,
  );
  if (!confirmed) {
    return;
  }
  final done = await controller.resetNetwork();
  if (!context.mounted) {
    return;
  }
  _saySo(
    context,
    done: done,
    message: done ? t.settings.reset.networkDone : t.settings.reset.failed,
  );
}

/// Asks, then puts the app's own settings back as they were after install.
Future<void> _resetApp(
  BuildContext context,
  SettingsController controller,
) async {
  final t = Translations.of(context);
  final confirmed = await ConfirmSheet.show(
    context,
    title: t.settings.reset.appConfirm.title,
    body: t.settings.reset.appConfirm.body,
    confirmLabel: t.settings.reset.confirm,
    cancelLabel: t.settings.reset.cancel,
    icon: CommyIcons.refresh,
  );
  if (!confirmed) {
    return;
  }
  final done = await controller.resetAppSettings();
  if (!context.mounted) {
    return;
  }
  // Read again: the language may just have changed back, and the toast is
  // the first thing said in it.
  final after = Translations.of(context);
  _saySo(
    context,
    done: done,
    message: done ? after.settings.reset.appDone : after.settings.reset.failed,
  );
}

void _saySo(
  BuildContext context, {
  required bool done,
  required String message,
}) {
  ToastMessenger.show(
    context,
    message: message,
    tone: done ? CommyTone.connected : CommyTone.error,
    icon: done ? CommyIcons.success : CommyIcons.warning,
  );
}

/// The host exception E-1 asks: the configured one, or the one switching it
/// on would configure.
String _ipCheckHost(Translations t, AppSettings settings) {
  final url = settings.isIpCheckEnabled
      ? settings.ipCheckUrl
      : SettingsController.defaultIpCheckUrl;
  return _hostText(t, url);
}
