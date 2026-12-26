import 'dart:async';

import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/di/infrastructure_providers.dart';
import 'package:commy/src/router/app_routes.dart';
import 'package:commy/src/router/app_sections.dart';
import 'package:commy/src/screens/diagnosis/diagnosis_sheet.dart';
import 'package:commy/src/screens/home/widgets/auto_row.dart';
import 'package:commy/src/screens/home/widgets/first_run_view.dart';
import 'package:commy/src/screens/home/widgets/hero_area.dart';
import 'package:commy/src/screens/home/widgets/list_card.dart';
import 'package:commy/src/screens/home/widgets/list_toolbar.dart';
import 'package:commy/src/screens/home/widgets/node_picker_sheet.dart';
import 'package:commy/src/screens/home/widgets/node_row.dart';
import 'package:commy/src/screens/home/widgets/node_search_empty.dart';
import 'package:commy/src/screens/home/widgets/subscription_section.dart';
import 'package:commy/src/screens/import/import_result_panel.dart';
import 'package:commy/src/screens/import/import_sheet.dart';
import 'package:commy/src/screens/import/paste_sheet.dart';
import 'package:commy/src/screens/import/qr_scan_sheet.dart';
import 'package:commy/src/state/import_controller.dart';
import 'package:commy/src/state/library_providers.dart';
import 'package:commy/src/state/settings_controller.dart';
import 'package:commy/src/state/system_intent_listener.dart';
import 'package:commy/src/state/tunnel_controller.dart';
import 'package:commy/src/widgets/async_section.dart';
import 'package:commy/src/widgets/failure_view.dart';
import 'package:commy_core/commy_core.dart';
import 'package:commy_domain/commy_domain.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

/// The one root screen.
///
/// Everything the user does day to day is here: the button, the chosen server,
/// and every server they own underneath it. There is no bottom bar and no
/// second "Servers" tab — the decision to connect and the list you pick from
/// are the same screen, which is the argument docs/05-ux-flows.md makes and
/// the reason the list gets the freed height.
///
/// On a phone that is one column. From the second breakpoint up it becomes
/// two: the servers and their subscription cards stay the body, and the
/// connection — the disc, the status, the chosen server — moves into the
/// detail pane beside them (docs/05-ux-flows.md: «Двухпанельная компоновка:
/// список слева, детали справа»). Nothing is dropped and nothing is added in
/// the move; the same widgets change places. See [_fitsDetailPane] for when
/// the split is offered at all.
///
/// All four mandatory states live here:
/// skeleton while the first read lands, the first-run panel when there is
/// nothing to connect to, a full failure view when the store itself is
/// broken, and the content below. Only the last of the four has two halves
/// to split — the other three own the whole width at every size.
class HomeScreen extends ConsumerStatefulWidget {
  /// Creates the screen.
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  bool _showSearch = false;
  bool _showingServers = false;

  @override
  void initState() {
    super.initState();
    // Android can deliver the launch intent before the first home frame.
    // Once mounted, the listeners below consume later events immediately.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _offerImport(ref.read(pendingImportProvider));
      _openShortcut(ref.read(pendingShortcutProvider));
    });
  }

  void _offerImport(String? payload) {
    if (payload == null || payload.isEmpty) return;
    ref.read(pendingImportProvider.notifier).take();
    ref.read(importControllerProvider.notifier).reset();
    unawaited(PasteSheet.show(context, initialText: payload));
  }

  void _openShortcut(SystemIntentKind? kind) {
    if (kind == null) return;
    ref.read(pendingShortcutProvider.notifier).take();
    switch (kind) {
      case SystemIntentKind.servers:
        unawaited(_openServers());
      case SystemIntentKind.scan:
        ref.read(importControllerProvider.notifier).reset();
        unawaited(QrScanSheet.show(context));
      case SystemIntentKind.paste:
        // Android makes the clipboard available once the app is in front.
        ref.read(importControllerProvider.notifier).reset();
        unawaited(_pasteFromClipboard(context, ref));
      case SystemIntentKind.link ||
            SystemIntentKind.text ||
            SystemIntentKind.file ||
            SystemIntentKind.connect:
        break;
    }
  }

  Future<void> _openServers() async {
    if (_showingServers) return;
    _showingServers = true;
    try {
      // The activity can be new while the VPN still runs. Let the encrypted
      // store load first. The home screen already handles read errors.
      final nodes = await ref.read(nodesProvider.future).onError<Object>(
            (_, __) => const <ProxyNode>[],
          );
      if (!mounted || nodes.isEmpty) return;
      await NodePickerSheet.show(context, everyServer: true);
    } finally {
      _showingServers = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final nodes = ref.watch(nodesProvider);
    final subscriptions = ref.watch(subscriptionsProvider);

    ref
      ..listen<String?>(
        pendingImportProvider,
        (_, next) => _offerImport(next),
      )
      ..listen<SystemIntentKind?>(
        pendingShortcutProvider,
        (_, next) => _openShortcut(next),
      );

    // One decision, handed to both slots: either the connection is a pane of
    // its own and the body is nothing but the list, or the two are the single
    // column they have always been. Deciding it here rather than in each of
    // them is what keeps the hero from being drawn twice — or nowhere.
    final apart = _fitsDetailPane(context) && _hasServers(nodes, subscriptions);

    final canSearch = (nodes.value?.length ?? 0) > 1;
    final searching = canSearch && !apart && _showSearch;
    // The scaffold consumes the keyboard inset before building its body.
    final insets = MediaQuery.viewInsetsOf(context);
    final keyboard = insets.bottom > 0;
    final available = MediaQuery.sizeOf(context).height -
        MediaQuery.paddingOf(context).vertical -
        insets.vertical;
    // Leave the field and the results an uninterrupted tap target each.
    // The IME on a rotated phone can leave less than three rows in total.
    final shortSearch = keyboard &&
        canSearch &&
        (searching || apart) &&
        available < CommySizes.appBarHeight + CommySizes.minTapTarget * 3;
    ref.listen<AsyncValue<List<ProxyNode>>>(nodesProvider, (_, next) {
      if (_showSearch && next.hasValue && next.requireValue.length < 2) {
        setState(() => _showSearch = false);
      }
    });

    return PopScope(
      canPop: !searching,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && searching) {
          setState(() => _showSearch = false);
        }
      },
      child: AdaptiveScaffold(
        destinations: AppSection.destinationsFor(t),
        selectedIndex: AppSection.home.index,
        onDestinationSelected: (index) => AppSection.select(context, index),
        appBar: shortSearch
            ? null
            : CommyAppBar(
                title: t.app.wordmark,
                leading: <Widget>[
                  // Wider screens have settings in the navigation rail.
                  if (context.layoutSize.isCompact)
                    CommyIconButton(
                      icon: CommyIcons.settings,
                      semanticLabel: t.a11y.settings,
                      tooltip: t.settings.title,
                      onPressed: () => context.go(AppRoutes.settings),
                    ),
                ],
                actions: <Widget>[
                  if (canSearch && !apart)
                    CommyIconButton(
                      icon: searching ? CommyIcons.close : CommyIcons.search,
                      semanticLabel:
                          searching ? t.home.search.close : t.common.search,
                      tooltip:
                          searching ? t.home.search.close : t.common.search,
                      onPressed: () =>
                          setState(() => _showSearch = !_showSearch),
                    ),
                  CommyIconButton(
                    icon: CommyIcons.add,
                    semanticLabel: t.a11y.addServer,
                    tooltip: t.import.title,
                    onPressed: () => _openImport(context, ref),
                  ),
                ],
              ),
        detail: apart ? const _ConnectionPane() : null,
        body: AsyncSection<List<ProxyNode>>(
          value: nodes,
          skeleton: const _HomeSkeleton(),
          onRetry: () => ref.invalidate(nodesProvider),
          // Use the screen's context to report an import. Its first-run
          // child disappears as soon as the first server lands.
          builder: (_, all) {
            return AsyncSection<List<Subscription>>(
              value: subscriptions,
              skeleton: const _HomeSkeleton(),
              onRetry: () => ref.invalidate(subscriptionsProvider),
              builder: (_, subs) {
                if (all.isEmpty && subs.isEmpty) {
                  return FirstRunView(
                    onImportFile: () => unawaited(_importFile(context)),
                    onPasteAndConnect: (text) =>
                        unawaited(_pasteAndConnect(context, text)),
                  );
                }
                return _HomeContent(
                  subscriptions: subs,
                  nodes: all,
                  hasConnectionPane: apart,
                  keyboard: keyboard,
                  shortSearch: shortSearch,
                  showSearch: searching || apart,
                  onChosen: searching
                      ? () => setState(() => _showSearch = false)
                      : null,
                );
              },
            );
          },
        ),
      ),
    );
  }

  /// Opens the import sheet with nothing left over from the last import.
  ///
  /// The reset looks redundant now that `ImportSheet.present` clears the
  /// controller when a sheet's route ends, and for every import that finished
  /// inside its sheet it is. It is kept for the two that do not. An import
  /// still running when the sheet is dismissed — a subscription download is
  /// seconds long — writes its result *after* that clear; and one started
  /// from the first-run view finishes with nowhere to report to if this screen
  /// is gone by then. Both leave a result on the controller with no route left
  /// to carry it, and this is the entry point that would open on it.
  void _openImport(BuildContext context, WidgetRef ref) {
    ref.read(importControllerProvider.notifier).reset();
    ref.invalidate(clipboardPreviewProvider);
    unawaited(ImportSheet.show(context));
  }

  /// Picks a config file for the first-run view and reports what it imported.
  Future<void> _importFile(BuildContext context) async {
    final container = ProviderScope.containerOf(context, listen: false);
    await container.read(importControllerProvider.notifier).importFile();
    if (!context.mounted) {
      // The user left this screen while the picker was open. There is nothing
      // here to report into; [_openImport] drops what was left behind.
      return;
    }
    await _report(
      context,
      container,
      title: Translations.of(context).import.file.title,
    );
  }

  /// The clipboard offer: import what is in the buffer, then connect to it.
  ///
  /// The sixty-second path from docs/00-vision.md compressed into one tap,
  /// which is why a success is not interrupted by a panel: the screen behind
  /// the tap is already turning into the server list and the tunnel is coming
  /// up on it, and that is the report. The outcome is dropped rather than left
  /// on the shared controller for the next sheet to open on.
  Future<void> _pasteAndConnect(BuildContext context, String text) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final importer = container.read(importControllerProvider.notifier);
    final nodeId = await importer.importText(text);
    if (nodeId == null) {
      if (context.mounted) {
        await _report(
          context,
          container,
          title: Translations.of(context).import.title,
        );
      }
      return;
    }
    importer.reset();
    await container.read(tunnelControllerProvider.notifier).connect(
          nodeId: nodeId,
        );
  }

  /// Shows what an import started outside a sheet did.
  ///
  /// The first-run view has no modal of its own, so an import it starts lands
  /// on the shared controller with nothing rendering it: the parse fails and
  /// the screen says nothing at all, and the next sheet opened — a
  /// subscription, say — opens on that stale failure. Presenting the panel the
  /// four sheets already use gives the result the two things it was missing:
  /// something that draws it (count and skipped lines for a success; cause,
  /// action and the route to the logs for a failure) and a route that owns it,
  /// since `ImportSheet.present` clears the controller however the sheet ends.
  Future<void> _report(
    BuildContext context,
    ProviderContainer container, {
    required String title,
  }) {
    final state = container.read(importControllerProvider);
    if (state.outcome == null && state.failure == null) {
      // Nothing was asked for — the file picker was dismissed — so there is
      // nothing to say, and a modal here would be one the user never opened.
      return Future<void>.value();
    }
    return ImportSheet.present(
      context,
      title: title,
      builder: (_) => const ImportResultPanel(),
    );
  }
}

/// Opens the paste sheet with what the clipboard holds, or empty when it
/// holds nothing the app may read — the sheet has its own paste button.
Future<void> _pasteFromClipboard(BuildContext context, WidgetRef ref) async {
  final read = await ref.read(clipboardProvider).read();
  if (!context.mounted) {
    return;
  }
  final text = read.valueOrNull?.trim() ?? '';
  await PasteSheet.show(context, initialText: text.isEmpty ? null : text);
}

/// Whether the shell will really put a detail pane beside the body here.
///
/// `MobileShell` ignores `detail` outright, and both wide shells drop it
/// rather than squeeze it when what is left beside the rail cannot hold two
/// columns of [CommySizes.detailPaneMinWidth] — "a 200 dp master list next to
/// a 360 dp detail is worse than one pane", as `TabletShell` puts it. Every
/// other screen answers a dropped pane by pushing its detail as a route. Home
/// cannot: its detail is the connect button, and handing that to a slot that
/// gets dropped would take the button off the screen entirely. So the same
/// question is asked here first, in the same tokens, and a window with no
/// room for two panes — 700 dp, once the rail has taken its share — keeps the
/// single column it has always had.
///
/// Both answers are pinned in `adaptive_layout_test.dart`, so a change to the
/// shell's own rule fails a test here instead of losing the disc quietly.
bool _fitsDetailPane(BuildContext context) {
  final layout = context.layoutSize;
  if (layout.isCompact) {
    return false;
  }
  final navigation =
      layout.isExpanded ? CommySizes.sidebarWidth : CommySizes.railWidth;
  final beside = MediaQuery.sizeOf(context).width -
      MediaQuery.paddingOf(context).horizontal -
      navigation -
      CommySizes.dividerThickness;
  return beside >= CommySizes.detailPaneMinWidth * 2;
}

/// Whether the content state is the one on screen.
///
/// Mirrors the conditions the body applies one level down, because the pane
/// beside the body is chosen one level up. A store that is still landing or
/// broken answers `false` — the skeleton and the failure view are the whole
/// screen, not one half of it — and so does a first run: nothing imported
/// means nothing to list *and* nothing to connect to, and a disc offered
/// beside the onboarding would be a button that cannot keep its promise.
bool _hasServers(
  AsyncValue<List<ProxyNode>> nodes,
  AsyncValue<List<Subscription>> subscriptions,
) {
  if (nodes.hasError || subscriptions.hasError || !subscriptions.hasValue) {
    return false;
  }
  final all = nodes.value;
  if (all == null) {
    return false;
  }
  return all.isNotEmpty || (subscriptions.value?.isNotEmpty ?? false);
}

/// The connection, as the pane on the other side of the seam.
///
/// The same hero the phone puts at the top of its list, with the banner that
/// explains a tunnel that failed kept next to the disc it turned red. The
/// pane is as tall as the window and the disc is the thing being looked at,
/// so the block sits in the middle of it rather than clinging to the top —
/// and it scrolls, because a short landscape window is exactly where a disc
/// pinned in place overflows.
class _ConnectionPane extends StatelessWidget {
  const _ConnectionPane();

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: const Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                HeroArea(),
                _TunnelFailureBanner(),
                _LanNotice(),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Keeps the open port visible when the user changes networks.
class _LanNotice extends ConsumerWidget {
  const _LanNotice();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final listener = ref.watch(
      coreStatusProvider.select((data) => data.value?.listener),
    );
    if (listener == null || !listener.shared) {
      return const SizedBox.shrink();
    }
    final t = Translations.of(context);
    final labels = t.settings.connection;
    final revoked = ref.watch(settingsProvider).value?.allowLan == false;
    final failed =
        revoked && ref.watch(tunnelControllerProvider).failure != null;
    final port = listener.port;
    final spacing = context.spacing;
    return Padding(
      padding: EdgeInsets.fromLTRB(spacing.s4, 0, spacing.s4, spacing.s3),
      child: ErrorBanner(
        tone: failed ? CommyTone.error : CommyTone.info,
        message: switch ((revoked, failed)) {
          (_, true) => labels.lanStopFailed(port: port),
          (true, _) => labels.lanClosing(port: port),
          _ => labels.lanNotice(port: port),
        },
        // Avoid turning a second tap on Stop sharing into a disconnect
        // while the first tap is waiting for the running config to change.
        actionLabel: switch ((revoked, failed)) {
          (_, true) => t.route.disconnect,
          (true, _) => null,
          _ => labels.lanStop,
        },
        onAction: () => unawaited(
          failed
              ? ref.read(tunnelControllerProvider.notifier).disconnect()
              : ref.read(settingsControllerProvider.notifier).disableLan(),
        ),
      ),
    );
  }
}

/// What the tunnel last failed with, or nothing at all.
///
/// The banner reads the *folded* status, not just this app's last action: a
/// core that died on its own has to explain itself too, and that arrives as a
/// `TunnelError` on the status stream with nothing local behind it.
///
/// It is a widget rather than a branch in the list because it is drawn in two
/// places now — under the disc in the connection pane, and between the Auto
/// row and the toolbar in the single column — and the fold from six statuses
/// to one failure, with the retry and the dismissal hanging off it, is worth
/// writing once.
class _TunnelFailureBanner extends ConsumerWidget {
  const _TunnelFailureBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final failure = switch (ref.watch(tunnelStatusProvider)) {
      TunnelError(:final failure) => failure,
      TunnelIdle() ||
      TunnelStarting() ||
      TunnelConnected() ||
      TunnelChecking() ||
      TunnelStopping() =>
        null,
    };
    if (failure == null) {
      return const SizedBox.shrink();
    }

    final t = Translations.of(context);
    final hasChoice = NodePickerSheet.isOffered(
      ref.watch(nodesProvider).value ?? const <ProxyNode>[],
    );
    final servers = ref.watch(nodesProvider).value ?? const <ProxyNode>[];
    // The server the connect went to: the chosen one or — with nothing
    // chosen yet — the first, which is what `connect` takes. On Auto it is
    // the group's pick, and with no pick known there is no one server to
    // check: the button is left out rather than pointed at a guess.
    final node = ref.watch(autoSelectedProvider)
        ? ref.watch(autoNodeProvider)
        : ref.watch(selectedNodeProvider) ??
            (servers.isEmpty ? null : servers.first);
    // A reload the core refused while the tunnel stays up is a settings
    // problem: another server would hide it, not fix it.
    final tunnelUp = switch (ref.watch(coreStatusProvider).value) {
      TunnelConnected() || TunnelChecking() => true,
      _ => false,
    };
    final serverMayBeAtFault = !tunnelUp && _serverMayBeAtFault(failure);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        FailureBanner(
          failure: failure,
          onRetry: () => unawaited(
            ref.read(tunnelControllerProvider.notifier).connect(),
          ),
          onDismiss: () =>
              ref.read(tunnelControllerProvider.notifier).clearFailure(),
          // docs/05, scenario 2 promised these and the banner had only
          // "Retry". Offered where the server can be the cause; a refused
          // VPN permission is not fixed by another server.
          extraActions: <Widget>[
            if (serverMayBeAtFault && hasChoice)
              CommyButton(
                label: t.error.changeServer,
                variant: CommyButtonVariant.ghost,
                isCompact: true,
                icon: CommyIcons.server,
                onPressed: () => unawaited(
                  NodePickerSheet.show(
                    context,
                    everyServer: true,
                    connectOnPick: true,
                  ),
                ),
              ),
            if (serverMayBeAtFault && _isRuntime(failure) && node != null)
              CommyButton(
                label: t.error.diagnose,
                variant: CommyButtonVariant.ghost,
                isCompact: true,
                icon: CommyIcons.diagnostics,
                onPressed: () => unawaited(DiagnosisSheet.show(context, node)),
              ),
          ],
        ),
        SizedBox(height: context.spacing.s4),
      ],
    );
  }

  /// Failures another server can fix: one the builder could not make a
  /// document for, a protocol this build cannot speak, a core that died
  /// under it, and the ones nobody classified.
  static bool _serverMayBeAtFault(CommyFailure failure) => switch (failure) {
        ConfigInvalidFailure() ||
        UnsupportedProtocolFailure() ||
        CoreCrashedFailure() ||
        UnknownFailure() =>
          true,
        _ => false,
      };

  /// Failures that happened on the wire rather than on paper: worth walking
  /// the path to the server (DNS, TCP, TLS, a request through it).
  static bool _isRuntime(CommyFailure failure) =>
      failure is CoreCrashedFailure || failure is UnknownFailure;
}

/// The search belongs to this screen. Leaving the library or losing the
/// last choice must never leave an invisible filter on the remaining row.
class _HomeContent extends ConsumerStatefulWidget {
  const _HomeContent({
    required this.subscriptions,
    required this.nodes,
    required this.hasConnectionPane,
    required this.keyboard,
    required this.shortSearch,
    required this.showSearch,
    required this.onChosen,
  });

  final List<Subscription> subscriptions;
  final List<ProxyNode> nodes;
  final bool hasConnectionPane;
  final bool keyboard;
  final bool shortSearch;
  final bool showSearch;
  final VoidCallback? onChosen;

  @override
  ConsumerState<_HomeContent> createState() => _HomeContentState();
}

class _HomeContentState extends ConsumerState<_HomeContent> {
  final _scroll = ScrollController();
  String _query = '';
  bool _favoritesOnly = false;

  @override
  void didUpdateWidget(_HomeContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.showSearch || widget.nodes.length < 2) {
      _reset();
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _reset() {
    _query = '';
    _favoritesOnly = false;
  }

  void _changeFilter(VoidCallback change) {
    if (_scroll.hasClients) {
      _scroll.jumpTo(0);
    }
    setState(change);
  }

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final spacing = context.spacing;
    final nodes = widget.nodes;
    final subscriptions = widget.subscriptions;
    final hasChoice = nodes.length > 1;
    final search = hasChoice && widget.showSearch;
    final filter = ref.watch(nodeFilterProvider).search(
          _query,
          favoritesOnly: _favoritesOnly,
        );
    final activeId = ref.watch(activeNodeIdProvider);
    final byOwner = <String?, List<ProxyNode>>{};
    for (final node in nodes) {
      (byOwner[node.subscriptionId] ??= []).add(node);
    }
    final manual = filter.apply(
      byOwner[null] ?? const <ProxyNode>[],
      subscriptionName: t.home.manualGroup,
    );
    final hidden = filter.hiddenUnavailable(nodes);
    final showAuto = hasChoice &&
        !filter.isSearching &&
        (ref.watch(settingsProvider).value?.isLatencyProbeEnabled ?? false);
    final autoInside = subscriptions.length == 1 && byOwner[null] == null;
    final rows = <WidgetBuilder>[];
    final keyboard = widget.keyboard;
    // Keep the search results above the keyboard on a short phone. The
    // controls return as soon as the user finishes typing.
    if (!widget.hasConnectionPane && !(search && keyboard)) {
      rows
        ..add((_) => HeroArea(searching: search))
        ..add((_) => const _TunnelFailureBanner())
        ..add((_) => const _LanNotice());
    }
    if (showAuto && !autoInside) {
      rows
        ..add(
          (_) => ListCard(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: spacing.s1),
              child: const AutoRow(),
            ),
          ),
        )
        ..add((_) => SizedBox(height: spacing.s4));
    }

    // Only the visible rows build NodeTiles, resolve tags or listen to the
    // tunnel. In particular a 1,000-server subscription is not one Column.
    void addServers(List<ProxyNode> servers, {bool standalone = false}) {
      for (final node in servers) {
        rows.add(
          (_) => ListCard.row(
            key: ValueKey(node.id),
            startsGroup: standalone && identical(node, servers.first),
            endsGroup: identical(node, servers.last),
            child: NodeRow(
              node: node,
              isActive: node.id == activeId,
              onChosen: widget.onChosen ??
                  (keyboard ? FocusScope.of(context).unfocus : null),
            ),
          ),
        );
      }
    }

    // If only one source exists, a keyboard search can put the first
    // match immediately under the field without losing its provenance.
    final shortQuery = widget.shortSearch && _query.trim().isNotEmpty;
    var shown = manual.length;
    for (final subscription in subscriptions) {
      final all = byOwner[subscription.id] ?? const <ProxyNode>[];
      final own = filter.apply(all, subscriptionName: subscription.name);
      shown += own.length;
      if (filter.isSearching && own.isEmpty) {
        continue;
      }
      if (shortQuery &&
          autoInside &&
          SubscriptionSection.canDeferHeader(ref, subscription)) {
        addServers(own, standalone: true);
        continue;
      }
      final expanded = filter.isSearching || !subscription.isCollapsed;
      final includeAuto = showAuto && autoInside && expanded;
      rows.add(
        (_) => ListCard.inset(
          key: ValueKey(subscription.id),
          child: SubscriptionSection(
            subscription: subscription,
            nodes: own,
            allNodes: all,
            filtering: filter.isSearching,
            hasFollowingRows: includeAuto || (expanded && own.isNotEmpty),
          ),
        ),
      );
      if (includeAuto) {
        rows.add(
          (_) => ListCard.row(
            endsGroup: own.isEmpty,
            child: const AutoRow(),
          ),
        );
      }
      if (expanded) {
        addServers(own);
      }
      rows.add((_) => SizedBox(height: spacing.s4));
    }
    if (manual.isNotEmpty && shortQuery && subscriptions.isEmpty) {
      addServers(manual, standalone: true);
    } else if (manual.isNotEmpty) {
      rows.add(
        (_) => ListCard(
          endsGroup: false,
          child: Column(
            children: [
              GroupHeader(
                title: t.home.manualGroup,
                subtitle: t.home.manualGroupSubtitle,
              ),
              SizedBox(height: spacing.s1),
            ],
          ),
        ),
      );
      addServers(manual);
    }
    if (filter.isSearching && shown == 0) {
      rows.add(
        (_) => NodeSearchEmpty(
          favoritesOnly: _favoritesOnly,
          hasFavorites: nodes.any((node) => node.isFavorite),
          onClear: () => _changeFilter(_reset),
        ),
      );
    }
    if (hidden > 0) {
      rows.add(
        (_) => _HiddenFooter(count: hidden, allHidden: hidden == nodes.length),
      );
    }

    final list = ListView.builder(
      controller: _scroll,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: EdgeInsets.only(bottom: spacing.s10),
      itemCount: rows.length,
      itemBuilder: (context, index) => rows[index](context),
    );
    if (!search) {
      return list;
    }
    final toolbar = Padding(
      padding: EdgeInsets.only(
        top: keyboard ? 0 : spacing.s2,
        bottom: keyboard ? spacing.s1 : spacing.s3,
      ),
      child: ListToolbar(
        query: _query,
        autofocus: !widget.hasConnectionPane,
        singleLine: widget.shortSearch,
        favoritesOnly: _favoritesOnly,
        onQueryChanged: (value) => _changeFilter(() => _query = value),
        onToggleFavorites: () =>
            _changeFilter(() => _favoritesOnly = !_favoritesOnly),
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        // Keep a result reachable even in landscape with the IME open.
        final room = constraints.maxHeight - CommySizes.minTapTarget;
        final toolbarHeight =
            room < CommySizes.minTapTarget ? constraints.maxHeight / 2 : room;
        return Column(
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight:
                    widget.shortSearch ? constraints.maxHeight : toolbarHeight,
              ),
              child: SingleChildScrollView(primary: false, child: toolbar),
            ),
            Expanded(child: list),
          ],
        );
      },
    );
  }
}

/// Says how many servers the "hide unavailable" setting took out of the list.
///
/// A filter that silently shrinks the list is how a user concludes their
/// import lost half the servers. The count is shown with the way to undo it,
/// on the screen where the absence is noticed rather than in settings.
class _HiddenFooter extends ConsumerWidget {
  const _HiddenFooter({required this.count, required this.allHidden});

  final bool allHidden;

  final int count;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Translations.of(context);
    final spacing = context.spacing;

    return Padding(
      padding: EdgeInsets.fromLTRB(spacing.s4, spacing.s4, spacing.s4, 0),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              allHidden
                  ? t.home.search.hidden
                  : t.home.hiddenCount(count: count),
              style: context.typography.caption.copyWith(
                color: context.colors.textTertiary,
              ),
            ),
          ),
          CommyButton(
            label: t.home.showHidden,
            variant: CommyButtonVariant.ghost,
            isCompact: true,
            onPressed: () => unawaited(
              ref
                  .read(settingsControllerProvider.notifier)
                  .setHideUnavailable(enabled: false),
            ),
          ),
        ],
      ),
    );
  }
}

/// The shape of the answer while the first read lands.
///
/// One column at every width, and no pane beside it: the screen does not know
/// yet whether there is anything to connect to, and a route drawn in a pane
/// that the first-run view is about to take away would be a promise made
/// before the store answered. The blocks sit where the answer, the route and
/// the button will be, so nothing jumps when they arrive.
class _HomeSkeleton extends StatelessWidget {
  const _HomeSkeleton();

  @override
  Widget build(BuildContext context) {
    final spacing = context.spacing;
    return SingleChildScrollView(
      physics: const NeverScrollableScrollPhysics(),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: spacing.s5),
        child: Column(
          children: <Widget>[
            SizedBox(height: spacing.s4),
            const CommySkeleton(width: double.infinity),
            SizedBox(height: spacing.s6),
            CommySkeleton(
              width: CommySizes.connectDiameter,
              height: CommySizes.connectDiameter,
              borderRadius: context.radii.pillAll,
            ),
            SizedBox(height: spacing.s6),
            const CommySkeleton(width: CommySizes.connectDiameter),
            SizedBox(height: spacing.s3),
            const CommySkeleton(width: CommySizes.connectDiameter / 2),
            SizedBox(height: spacing.s6),
            const ListSkeleton(hasHeader: true),
          ],
        ),
      ),
    );
  }
}
