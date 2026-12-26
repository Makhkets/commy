import 'dart:math' as math;

import 'package:commy_ui/commy_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// Selectable, already redacted configuration with an optional search result.
class ConfigDocument extends StatefulWidget {
  /// Creates the document pane.
  const ConfigDocument({required this.text, required this.match, super.key});

  /// The same text used for search and the whole-document copy action.
  final String text;

  /// Active match, in UTF-16 offsets in [text].
  final TextSelection? match;

  @override
  State<ConfigDocument> createState() => _ConfigDocumentState();
}

class _ConfigDocumentState extends State<ConfigDocument> {
  // A single paragraph keeps native selection handles on small documents.
  // Shaping a whole subscription that way can cost hundreds of MiB.
  static const int _lazyThreshold = 16 * 1024;
  late final _selection = _DocumentSelection(widget.text);
  final _vertical = ScrollController();
  final _horizontal = ScrollController();
  final GlobalKey _paragraph = GlobalKey();
  _LineIndex? _index;
  (TextSelection, Size, TextScaler)? _target;

  @override
  void didUpdateWidget(ConfigDocument oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text != oldWidget.text) {
      _selection.updateDocument(widget.text);
      _index = null;
      _target = null;
    }
  }

  @override
  void dispose() {
    _selection.dispose();
    _horizontal.dispose();
    _vertical.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: _layout);

  Widget _layout(BuildContext context, BoxConstraints constraints) {
    final padding = context.spacing.s3;
    final style = context.typography.monoSmall
        .copyWith(color: context.colors.textSecondary);
    final scaler = MediaQuery.textScalerOf(context);
    final match = widget.match;
    final next = match == null ? null : (match, constraints.biggest, scaler);
    final reveal = next != _target && next != null;
    _target = next;

    if (widget.text.length < _lazyThreshold) {
      if (reveal) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _target != next) return;
          final render = _paragraph.currentContext?.findRenderObject();
          if (render is! RenderParagraph || !render.hasSize) return;
          final boxes = render.getBoxesForSelection(next.$1);
          if (boxes.isEmpty) return;
          final hit = boxes.first.toRect();
          _center(_vertical, hit.top, hit.bottom, padding);
          _center(_horizontal, hit.left, hit.right, padding);
        });
      }
      return SingleChildScrollView(
        controller: _vertical,
        padding: EdgeInsets.all(padding),
        child: SingleChildScrollView(
          controller: _horizontal,
          scrollDirection: Axis.horizontal,
          child: match == null
              ? SelectableText(widget.text, style: style)
              : SelectionArea(
                  child: Builder(
                    builder: (context) => _rich(
                      context,
                      widget.text,
                      style,
                      match,
                      key: _paragraph,
                    ),
                  ),
                ),
        ),
      );
    }

    final index = _index ??= _LineIndex(widget.text);
    final metrics = _measure('M', style, scaler);
    final height = metrics.height;
    final width = metrics.width * index.columns;
    metrics.dispose();

    if (reveal) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _target != next) return;
        final row = index.lineAt(next.$1.start);
        _center(_vertical, row * height, (row + 1) * height);
        final local = index.matchIn(row, next.$1);
        if (local == null) return;
        // Only shape the actual line containing the hit. Its prefix may
        // include emoji and fallback fonts with varying glyph advances.
        final line = _measure(index.line(row), style, scaler);
        final boxes = line.getBoxesForSelection(local);
        line.dispose();
        if (boxes.isEmpty) return;
        final hit = boxes.first.toRect();
        _center(_horizontal, hit.left, hit.right);
      });
    }

    final inset = EdgeInsets.all(padding);
    final viewport = inset.deflateSize(constraints.biggest);
    return Padding(
      padding: inset,
      child: SelectionArea(
        child: SelectionContainer(
          delegate: _selection,
          child: SingleChildScrollView(
            controller: _horizontal,
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: math.max(viewport.width, width),
              height: math.max(viewport.height, 0),
              child: ListView.builder(
                padding: EdgeInsets.zero,
                controller: _vertical,
                itemCount: index.starts.length,
                itemExtent: height,
                itemBuilder: (context, row) => _rich(
                  context,
                  index.line(row),
                  style,
                  index.matchIn(row, match),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  TextPainter _measure(String text, TextStyle style, TextScaler scaler) =>
      TextPainter(
        text: TextSpan(text: text, style: style),
        textScaler: scaler,
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();

  Widget _rich(
    BuildContext context,
    String text,
    TextStyle style,
    TextSelection? active, {
    Key? key,
  }) {
    final colors = context.colors;
    return RichText(
      key: key,
      textDirection: TextDirection.ltr,
      softWrap: false,
      textScaler: MediaQuery.textScalerOf(context),
      selectionRegistrar: SelectionContainer.maybeOf(context),
      selectionColor: DefaultSelectionStyle.of(context).selectionColor,
      text: active == null
          ? TextSpan(style: style, text: text)
          : TextSpan(
              style: style,
              children: [
                TextSpan(text: active.textBefore(text)),
                TextSpan(
                  text: active.textInside(text),
                  style: TextStyle(
                    color: colors.accentOnSolid,
                    backgroundColor: colors.accentSolid,
                  ),
                ),
                TextSpan(text: active.textAfter(text)),
              ],
            ),
    );
  }

  void _center(
    ScrollController controller,
    double start,
    double end, [
    double padding = 0,
  ]) {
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
}

/// Flutter's default "Select all" only collects the rows currently mounted in
/// a lazy list. A selection made by dragging still belongs to the framework.
class _DocumentSelection extends StaticSelectionContainerDelegate {
  _DocumentSelection(this._text);

  String _text;
  bool _whole = false;

  void updateDocument(String value) {
    _whole = false;
    _text = value;
  }

  @override
  SelectionResult dispatchSelectionEvent(SelectionEvent event) {
    _whole = event is SelectAllSelectionEvent;
    return super.dispatchSelectionEvent(event);
  }

  @override
  SelectedContent? getSelectedContent() =>
      _whole ? SelectedContent(plainText: _text) : super.getSelectedContent();
}

/// One offset per line. Retain the LF when slicing to preserve line breaks
/// in copied selections. Formatted JSON uses LF and space indentation.
class _LineIndex {
  _LineIndex(this.text) {
    var length = 0;
    for (var i = 0; i < text.length; i++) {
      final code = text.codeUnitAt(i);
      if (code == 10) {
        starts.add(i + 1);
        columns = math.max(columns, length);
        length = 0;
      } else {
        // Reserve room for wide fallback glyphs in a monospace document.
        length += code < 128 ? 1 : 2;
      }
    }
    columns = math.max(columns, length);
  }

  final String text;
  final List<int> starts = [0];
  int columns = 0;

  int _end(int row) => row + 1 < starts.length ? starts[row + 1] : text.length;

  String line(int row) => text.substring(starts[row], _end(row));

  TextSelection? matchIn(int row, TextSelection? match) {
    if (match == null) return null;
    final start = starts[row];
    final end = _end(row);
    if (match.end <= start || match.start >= end) return null;
    return TextSelection(
      baseOffset: math.max(match.start, start) - start,
      extentOffset: math.min(match.end, end) - start,
    );
  }

  int lineAt(int offset) {
    var lo = 0;
    var hi = starts.length;
    while (lo + 1 < hi) {
      final mid = (lo + hi) ~/ 2;
      if (starts[mid] <= offset) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return lo;
  }
}
