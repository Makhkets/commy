import 'package:commy/gen/strings.g.dart';
import 'package:commy/src/router/app_routes.dart';
import 'package:commy/src/screens/diagnostics/diagnostics_shell.dart';
import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

/// Displays and searches the already-redacted document. No raw fields or
/// credentials reach the search index, selection tools or clipboard action.
class ConfigViewer extends StatefulWidget {
  /// Creates the viewer for [text].
  const ConfigViewer({
    required this.text,
    required this.onCopy,
    this.hideServers = true,
    this.onToggleAddresses,
    this.refusal,
    super.key,
  });

  /// The formatted, redacted document.
  final String text;

  /// Copies the whole document regardless of the current selection.
  final VoidCallback onCopy;

  /// Whether this document has had server addresses removed as well.
  final bool hideServers;

  /// Switches the displayed document and its copy action together.
  final VoidCallback? onToggleAddresses;

  /// A build or validation failure, if any.
  final Widget? refusal;

  @override
  State<ConfigViewer> createState() => _ConfigViewerState();
}

class _ConfigViewerState extends State<ConfigViewer> {
  final _query = TextEditingController();
  final _vertical = ScrollController();
  final _horizontal = ScrollController();
  final GlobalKey _paragraph = GlobalKey();
  final _focus = FocusNode();
  bool _searching = false;
  List<TextSelection> _matches = const [];
  int _current = 0;

  @override
  void didUpdateWidget(ConfigViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.hideServers && !oldWidget.hideServers && _searching) {
      // A search for a revealed hostname must not leave the address in the
      // search field once the document is private again.
      _focus.unfocus();
      _query.clear();
      _searching = false;
      _matches = const [];
      _current = 0;
    }
    if (widget.text != oldWidget.text) {
      _find(_query.text);
    }
  }

  @override
  void dispose() {
    _query.dispose();
    _focus.dispose();
    _horizontal.dispose();
    _vertical.dispose();
    super.dispose();
  }

  void _open() {
    setState(() => _searching = true);
    _focus.requestFocus();
  }

  void _close() {
    _focus.unfocus();
    _query.clear();
    setState(() {
      _searching = false;
      _matches = const [];
      _current = 0;
    });
  }

  void _find(String query) {
    _current = 0;
    if (query.isEmpty) {
      _matches = const [];
      return;
    }
    // Use literal matches in the original text. Lowercasing the document can
    // change its length and make subsequent offsets incorrect.
    final pattern =
        RegExp(RegExp.escape(query), caseSensitive: false, unicode: true);
    _matches = [
      for (final match in pattern.allMatches(widget.text))
        TextSelection(baseOffset: match.start, extentOffset: match.end),
    ];
    _reveal();
  }

  void _move(int step) {
    if (_matches.isEmpty) return;
    setState(() => _current = (_current + step) % _matches.length);
    _reveal();
  }

  // Use the painted selection to locate the hit in both axes. Unicode widths,
  // font scaling and long unwrapped lines all vary.
  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_searching || _matches.isEmpty) return;
      final render = _paragraph.currentContext?.findRenderObject();
      if (render is! RenderParagraph || !render.hasSize) return;
      final boxes = render.getBoxesForSelection(_matches[_current]);
      if (boxes.isEmpty) return;
      final hit = boxes.first.toRect();
      final padding = context.spacing.s3;
      _center(_vertical, hit.top, hit.bottom, padding);
      _center(_horizontal, hit.left, hit.right, padding);
    });
  }

  void _center(
    ScrollController controller,
    double start,
    double end,
    double padding,
  ) {
    if (!controller.hasClients) return;
    final position = controller.position;
    final extent = position.viewportDimension;
    if (start >= position.pixels &&
        end + 2 * padding <= position.pixels + extent) {
      return;
    }
    final target = end - start + 2 * padding > extent
        ? start
        : (start + end - extent) / 2 + padding;
    position.jumpTo(
      target.clamp(position.minScrollExtent, position.maxScrollExtent),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context).diagnostics;
    final find = _searching ? t.closeSearch : t.findInConfig;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): _open,
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true): _open,
        if (_searching) ...{
          const SingleActivator(LogicalKeyboardKey.escape): _close,
          const SingleActivator(LogicalKeyboardKey.f3): () => _move(1),
          const SingleActivator(LogicalKeyboardKey.f3, shift: true): () =>
              _move(-1),
        },
      },
      child: PopScope(
        canPop: !_searching,
        onPopInvokedWithResult: (popped, _) {
          if (!popped && _searching) _close();
        },
        child: DiagnosticsShell(
          route: AppRoutes.diagnosticsConfig,
          onBack: _searching ? _close : null,
          actions: [
            CommyIconButton(
              icon: _searching ? CommyIcons.close : CommyIcons.search,
              semanticLabel: find,
              tooltip: find,
              onPressed: _searching ? _close : _open,
            ),
            CommyIconButton(
              icon: CommyIcons.copy,
              semanticLabel: t.copy,
              tooltip: t.copy,
              onPressed: widget.onCopy,
            ),
          ],
          child: LayoutBuilder(builder: _layout),
        ),
      ),
    );
  }

  Widget _layout(BuildContext context, BoxConstraints constraints) {
    final spacing = context.spacing;
    final short = constraints.maxHeight < CommySizes.minTapTarget * 4;
    final gap = short ? spacing.s1 : spacing.s3;
    final reserve = short ? CommySizes.minTapTarget : constraints.maxHeight / 2;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: (constraints.maxHeight - reserve)
                .clamp(0, constraints.maxHeight),
          ),
          child: SingleChildScrollView(
            primary: false,
            padding: EdgeInsets.fromLTRB(spacing.s4, 0, spacing.s4, gap),
            child: _searching
                ? _finder(context)
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (widget.refusal case final refusal?) ...[
                        refusal,
                        SizedBox(height: gap),
                      ],
                      _privacy(context),
                    ],
                  ),
          ),
        ),
        Expanded(
          child: Container(
            margin: EdgeInsets.fromLTRB(
              spacing.s4,
              0,
              spacing.s4,
              short ? gap : spacing.s4,
            ),
            decoration: BoxDecoration(
              color: context.colors.bgSurface,
              borderRadius: context.radii.cardAll,
            ),
            clipBehavior: Clip.antiAlias,
            child: SingleChildScrollView(
              controller: _vertical,
              padding: EdgeInsets.all(spacing.s3),
              child: SingleChildScrollView(
                controller: _horizontal,
                scrollDirection: Axis.horizontal,
                child: _document(context),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _privacy(BuildContext context) {
    final labels = Translations.of(context).diagnostics;
    final hidden = widget.hideServers;
    final action =
        hidden ? labels.configShowAddresses : labels.configHideAddresses;
    return Row(
      children: [
        Expanded(
          child: Text(
            hidden ? labels.configRedacted : labels.configAddressesShown,
            style: context.typography.caption.copyWith(
              color: context.colors.textSecondary,
            ),
          ),
        ),
        if (widget.onToggleAddresses case final toggle?) ...[
          SizedBox(width: context.spacing.s2),
          CommyIconButton(
            icon: hidden ? CommyIcons.show : CommyIcons.hide,
            semanticLabel: action,
            tooltip: action,
            onPressed: toggle,
          ),
        ],
      ],
    );
  }

  Widget _finder(BuildContext context) {
    final t = Translations.of(context);
    final labels = t.diagnostics;
    final multiple = _matches.length > 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: SearchField(
                controller: _query,
                focusNode: _focus,
                hintText: t.common.search,
                clearSemanticLabel: t.a11y.clearField,
                onChanged: (value) => setState(() => _find(value)),
                onClear: () {
                  _query.clear();
                  setState(() => _find(''));
                },
              ),
            ),
            CommyIconButton(
              icon: CommyIcons.chevronUp,
              semanticLabel: labels.previousMatch,
              tooltip: labels.previousMatch,
              onPressed: multiple ? () => _move(-1) : null,
            ),
            CommyIconButton(
              icon: CommyIcons.chevronDown,
              semanticLabel: labels.nextMatch,
              tooltip: labels.nextMatch,
              onPressed: multiple ? () => _move(1) : null,
            ),
          ],
        ),
        if (_query.text.isNotEmpty) ...[
          SizedBox(height: context.spacing.s1),
          Semantics(
            liveRegion: true,
            child: Text(
              _matches.isEmpty
                  ? labels.logsFiltered
                  : labels.matchPosition(
                      current: _current + 1,
                      total: _matches.length,
                    ),
              style: context.typography.caption.copyWith(
                color: context.colors.textSecondary,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _document(BuildContext context) {
    final colors = context.colors;
    final style =
        context.typography.monoSmall.copyWith(color: colors.textSecondary);
    if (_matches.isEmpty) {
      return SelectableText(
        widget.text,
        key: ValueKey(widget.hideServers),
        style: style,
      );
    }
    final active = _matches[_current];
    return SelectionArea(
      child: Builder(
        builder: (context) => RichText(
          key: _paragraph,
          textScaler: MediaQuery.textScalerOf(context),
          selectionRegistrar: SelectionContainer.maybeOf(context),
          selectionColor: DefaultSelectionStyle.of(context).selectionColor,
          text: TextSpan(
            style: style,
            children: [
              TextSpan(text: active.textBefore(widget.text)),
              TextSpan(
                text: active.textInside(widget.text),
                style: TextStyle(
                  color: colors.accentOnSolid,
                  backgroundColor: colors.accentSolid,
                ),
              ),
              TextSpan(text: active.textAfter(widget.text)),
            ],
          ),
        ),
      ),
    );
  }
}
