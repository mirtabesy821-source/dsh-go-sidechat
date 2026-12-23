// Formulas in replies, drawn by gpt_markdown's own maths engine
// (val_latex_flutter) with chat typography, and a quiet fallback.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:val_latex_flutter/val_latex_flutter.dart';

import '../../theme/theme.dart';

/// How much larger a formula is set than the text around it.
///
/// Latin Modern's x-height is about 0.43 em against 0.53 for the sans the
/// chat uses, so at the same nominal size a formula reads a size smaller
/// than its sentence. KaTeX solves the same mismatch with 1.21 em; 1.2 puts
/// `x` in `$x$` level with the x of the words beside it.
const mathScale = 1.2;

/// Formulas in [MarkdownBody]: the gpt_markdown builders and the views they
/// return. Static, so the builders are the same function on every build
/// (gpt_markdown compares configuration by identity).
abstract final class MarkdownMath {
  /// `$…$` / `\(…\)`: text style (small fractions, limits beside the
  /// operator), on the baseline of the sentence, at its size and colour.
  static InlineSpan inline(InlineLatexBuildDetails details) =>
      details.asWidgetSpan(MathFormula(tex: details.tex, style: details.style));

  /// `$$…$$` / `\[…\]`: display style, centred in the column; wider than the
  /// column, it starts at the left edge and scrolls sideways.
  static Widget block(BlockLatexBuildDetails details) =>
      MathFormula(tex: details.tex, style: details.style, display: true);
}

/// One formula, or — when it does not parse — its source, muted.
class MathFormula extends StatelessWidget {
  const MathFormula({super.key, required this.tex, required this.style, this.display = false});

  final String tex;

  /// The text around it (size, colour, weight).
  final TextStyle style;
  final bool display;

  @override
  Widget build(BuildContext context) {
    final fontSize = style.fontSize ?? 16;
    final color = style.color ?? Theme.of(context).colorScheme.onSurface;
    // A formula in a heading is set bold, like the words around it.
    final bold = (style.fontWeight?.value ?? 400) >= 600;
    Widget math = SelectionContainer.disabled(
      child: Math.tex(
        bold ? '\\boldsymbol{$tex}' : tex,
        displayMode: display,
        // Never Math's own full-width block: its width test is a LayoutBuilder,
        // which cannot answer the intrinsic sizes a table cell asks for.
        block: false,
        wrap: false,
        overflow: MathOverflow.visible,
        textStyle: TextStyle(fontSize: fontSize * mathScale, color: color),
        // A closed formula is complete: an unfinished group is an error here,
        // shown as source rather than half-drawn.
        parseOptions: const ParseOptions(strict: Strict.ignore, streaming: false),
        onError: (context, _) => MathSource(source: tex, style: style, display: display),
      ),
    );
    final selectedText = display ? '\$\$$tex\$\$' : '\$$tex\$';
    if (display) {
      // Centred when it fits; wider than the column, the scroll view takes
      // the column's width and the formula starts at its left edge. Wrapping
      // the full-width Center in _MathSelectable makes long-pressing or
      // dragging across block formulas hit cleanly across the whole row.
      math = _BottomBaseline(
        child: _MathSelectable(
          selectedText: selectedText,
          child: Center(
            child: SingleChildScrollView(scrollDirection: Axis.horizontal, child: math),
          ),
        ),
      );
      // Same breathing room above and below as a paragraph line gives its
      // text, so a block formula sits in the rhythm of the prose.
      math = Padding(
        padding: EdgeInsets.symmetric(vertical: fontSize * 0.25),
        child: math,
      );
      return math;
    }
    return _MathSelectable(selectedText: selectedText, child: math);
  }
}

/// A formula's TeX source in a muted monospace: what a formula that does not
/// parse shows, and what a display formula shows while it is still
/// streaming in.
class MathSource extends StatelessWidget {
  const MathSource({super.key, required this.source, required this.style, this.display = true, this.trailing});

  final String source;
  final TextStyle style;
  final bool display;

  /// After the source (the streaming cursor while the formula arrives).
  final InlineSpan? trailing;

  @override
  Widget build(BuildContext context) {
    final muted = DshColors.of(context).textTertiary;
    final mono = AppType.mono(size: (style.fontSize ?? 16) * 0.875, color: muted, height: display ? 1.55 : 1.3);
    final text = Text.rich(
      TextSpan(text: source.trim(), children: [?trailing]),
      style: mono,
    );
    if (!display) return text;
    // Wrapped, not scrolled: the point is to read what has arrived.
    return Padding(
      padding: EdgeInsets.symmetric(vertical: (style.fontSize ?? 16) * 0.25),
      child: text,
    );
  }
}

/// A display formula's baseline is its bottom edge. Said explicitly because
/// a block formula inside a table cell is measured "dry" (without layout),
/// and the scroll view inside cannot report a dry baseline of its own.
class _BottomBaseline extends SingleChildRenderObjectWidget {
  const _BottomBaseline({required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderBottomBaseline();
}

class _RenderBottomBaseline extends RenderProxyBox {
  @override
  double? computeDryBaseline(BoxConstraints constraints, TextBaseline baseline) => getDryLayout(constraints).height;

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) => size.height;
}

/// Atomic [Selectable] wrapper for a rendered formula.
///
/// Replaces `val_latex_flutter`'s per-sub-unit selection, whose boundary check
/// traps drags inside formulas with scripts/fractions and misreports off-box
/// directions on centred display blocks.
class _MathSelectable extends StatelessWidget {
  const _MathSelectable({required this.selectedText, required this.child});

  final String selectedText;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final registrar = SelectionContainer.maybeOf(context);
    if (registrar == null) return child;
    final style = DefaultSelectionStyle.of(context);
    return MouseRegion(
      cursor: style.mouseCursor ?? SystemMouseCursors.text,
      child: _MathSelectableRenderWidget(
        registrar: registrar,
        selectedText: selectedText,
        selectionColor: style.selectionColor ?? DefaultSelectionStyle.defaultColor,
        child: child,
      ),
    );
  }
}

class _MathSelectableRenderWidget extends SingleChildRenderObjectWidget {
  const _MathSelectableRenderWidget({
    required this.registrar,
    required this.selectedText,
    required this.selectionColor,
    required super.child,
  });

  final SelectionRegistrar registrar;
  final String selectedText;
  final Color selectionColor;

  @override
  _RenderMathSelectable createRenderObject(BuildContext context) =>
      _RenderMathSelectable(registrar, selectedText, selectionColor);

  @override
  void updateRenderObject(BuildContext context, _RenderMathSelectable renderObject) {
    renderObject
      ..selectedText = selectedText
      ..selectionColor = selectionColor
      ..registrar = registrar;
  }
}

class _RenderMathSelectable extends RenderProxyBox with Selectable, SelectionRegistrant {
  _RenderMathSelectable(SelectionRegistrar registrar, this._selectedText, this._selectionColor) {
    this.registrar = registrar;
    _geometry.addListener(markNeedsPaint);
  }

  static const _noSelection = SelectionGeometry(status: SelectionStatus.none, hasContent: true);

  final _geometry = ValueNotifier<SelectionGeometry>(_noSelection);

  String _selectedText;
  set selectedText(String value) => _selectedText = value;

  Color _selectionColor;
  set selectionColor(Color value) {
    if (_selectionColor == value) return;
    _selectionColor = value;
    markNeedsPaint();
  }

  /// Continuous positions in `[0, 1]`: `0` = before formula, `1` = after
  /// formula, `(0, 1)` = inside formula. Any distinct pair selects the whole
  /// formula; equal values collapse cleanly without leaving stale highlights.
  double? _start;
  double? _end;

  LayerLink? _startHandle;
  LayerLink? _endHandle;

  @override
  bool get alwaysNeedsCompositing => _startHandle != null || _endHandle != null;

  @override
  void addListener(VoidCallback listener) => _geometry.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => _geometry.removeListener(listener);

  @override
  SelectionGeometry get value => _geometry.value;

  @override
  List<Rect> get boundingBoxes => [Offset.zero & size];

  @override
  int get contentLength => 1;

  @override
  void performLayout() {
    super.performLayout();
    _updateGeometry();
  }

  void _updateGeometry() {
    if (!hasSize) return;
    final start = _start;
    final end = _end;
    if (start == null || end == null) {
      _geometry.value = _noSelection;
      return;
    }
    final lineHeight = size.height;
    if (start == end) {
      final point = Offset(start >= 1.0 ? size.width : 0.0, lineHeight);
      final selectionPoint = SelectionPoint(
        localPosition: point,
        lineHeight: lineHeight,
        handleType: TextSelectionHandleType.collapsed,
      );
      _geometry.value = SelectionGeometry(
        status: SelectionStatus.collapsed,
        hasContent: true,
        startSelectionPoint: selectionPoint,
        endSelectionPoint: selectionPoint,
      );
      return;
    }
    final reversed = start > end;
    final leftPoint = SelectionPoint(
      localPosition: Offset(0, lineHeight),
      lineHeight: lineHeight,
      handleType: TextSelectionHandleType.left,
    );
    final rightPoint = SelectionPoint(
      localPosition: Offset(size.width, lineHeight),
      lineHeight: lineHeight,
      handleType: TextSelectionHandleType.right,
    );
    _geometry.value = SelectionGeometry(
      status: SelectionStatus.uncollapsed,
      hasContent: true,
      startSelectionPoint: reversed ? rightPoint : leftPoint,
      endSelectionPoint: reversed ? leftPoint : rightPoint,
      selectionRects: [Offset.zero & size],
    );
  }

  @override
  SelectionResult dispatchSelectionEvent(SelectionEvent event) {
    final result = switch (event) {
      SelectionEdgeUpdateEvent() => _handleEdgeUpdate(event),
      ClearSelectionEvent() => _handleClear(),
      SelectAllSelectionEvent() => _handleSelectAll(),
      SelectWordSelectionEvent() => _handleSelectWord(),
      SelectParagraphSelectionEvent() => _handleSelectParagraph(event),
      GranularlyExtendSelectionEvent() => _handleGranularExtend(event),
      DirectionallyExtendSelectionEvent() => _handleDirectionalExtend(event),
      _ => SelectionResult.none,
    };
    _updateGeometry();
    return result;
  }

  SelectionResult _handleEdgeUpdate(SelectionEdgeUpdateEvent event) {
    final rect = Offset.zero & size;
    final local = globalToLocal(event.globalPosition);
    final result = SelectionUtils.getResultBasedOnRect(rect, local);
    final double pos = switch (result) {
      SelectionResult.previous => 0.0,
      SelectionResult.next => 1.0,
      _ => rect.width > 0 ? (local.dx / rect.width).clamp(0.01, 0.99) : 0.5,
    };
    if (event.type == SelectionEventType.startEdgeUpdate) {
      _start = pos;
      _end ??= pos;
    } else {
      _end = pos;
      _start ??= pos;
    }
    return result;
  }

  SelectionResult _handleClear() {
    _start = null;
    _end = null;
    return SelectionResult.none;
  }

  SelectionResult _handleSelectAll() {
    _start = 0.0;
    _end = 1.0;
    return SelectionResult.none;
  }

  SelectionResult _handleSelectWord() {
    if (size.isEmpty) return SelectionResult.none;
    _start = 0.0;
    _end = 1.0;
    return SelectionResult.end;
  }

  SelectionResult _handleSelectParagraph(SelectParagraphSelectionEvent event) {
    if (size.isEmpty) return SelectionResult.none;
    _start = 0.0;
    _end = 1.0;
    return event.absorb ? SelectionResult.next : SelectionResult.end;
  }

  SelectionResult _handleGranularExtend(GranularlyExtendSelectionEvent event) {
    if (_start == null || _end == null) {
      _start = _end = event.forward ? 0.0 : 1.0;
    }
    final target = event.forward ? 1.0 : 0.0;
    final current = event.isEnd ? _end! : _start!;
    if (current == target) {
      return event.forward ? SelectionResult.next : SelectionResult.previous;
    }
    if (event.isEnd) {
      _end = target;
    } else {
      _start = target;
    }
    return SelectionResult.end;
  }

  SelectionResult _handleDirectionalExtend(DirectionallyExtendSelectionEvent event) {
    final forward =
        event.direction == SelectionExtendDirection.forward || event.direction == SelectionExtendDirection.nextLine;
    if (_start == null || _end == null) {
      _start = _end = forward ? 0.0 : 1.0;
    }
    final target = forward ? 1.0 : 0.0;
    final current = event.isEnd ? _end! : _start!;
    final isLine =
        event.direction == SelectionExtendDirection.previousLine ||
        event.direction == SelectionExtendDirection.nextLine;
    if (event.isEnd) {
      _end = target;
    } else {
      _start = target;
    }
    if (isLine && current == target) {
      return forward ? SelectionResult.next : SelectionResult.previous;
    }
    return SelectionResult.end;
  }

  @override
  SelectedContent? getSelectedContent() {
    final start = _start;
    final end = _end;
    if (start == null || end == null || start == end) return null;
    return SelectedContent(plainText: _selectedText);
  }

  @override
  SelectedContentRange? getSelection() {
    final start = _start;
    final end = _end;
    if (start == null || end == null) return null;
    if (start == end) {
      final offset = start >= 1.0 ? 1 : 0;
      return SelectedContentRange(startOffset: offset, endOffset: offset);
    }
    return start < end
        ? const SelectedContentRange(startOffset: 0, endOffset: 1)
        : const SelectedContentRange(startOffset: 1, endOffset: 0);
  }

  @override
  void pushHandleLayers(LayerLink? startHandle, LayerLink? endHandle) {
    if (_startHandle == startHandle && _endHandle == endHandle) return;
    _startHandle = startHandle;
    _endHandle = endHandle;
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_geometry.value.status == SelectionStatus.uncollapsed) {
      context.canvas.drawRect(
        (Offset.zero & size).shift(offset),
        Paint()
          ..style = PaintingStyle.fill
          ..color = _selectionColor,
      );
    }
    super.paint(context, offset);
    final start = _geometry.value.startSelectionPoint;
    final end = _geometry.value.endSelectionPoint;
    if (_startHandle != null && start != null) {
      context.pushLayer(
        LeaderLayer(link: _startHandle!, offset: offset + start.localPosition),
        (_, _) {},
        Offset.zero,
      );
    }
    if (_endHandle != null && end != null) {
      context.pushLayer(
        LeaderLayer(link: _endHandle!, offset: offset + end.localPosition),
        (_, _) {},
        Offset.zero,
      );
    }
  }

  @override
  void dispose() {
    registrar = null;
    _startHandle = null;
    _endHandle = null;
    _geometry.dispose();
    super.dispose();
  }
}
