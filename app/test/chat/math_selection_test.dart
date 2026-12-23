// Regression tests for selecting across formulas and surrounding text:
// - Inline scripts/fractions ($x^2$, \frac{a}{b}) must not trap selection edges.
// - Wrapped BidiText paragraphs (inline code + inline math) must sort in
//   reading order instead of inverting wrapped fragments ahead of the formula.
// - Centred display formulas ($$…$$) must select cleanly across the whole row
//   and never misdirect long-presses on paragraphs below them.

import 'package:dsh_app/ui/chat/render/markdown_body.dart';
import 'package:dsh_app/ui/chat/render/markdown_math.dart';
import 'package:dsh_app/ui/chat/widgets/message_selection.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';

Widget _selectableReply(String text, {required ValueChanged<String> onAsk, double width = 340}) => testApp(
  Scaffold(
    body: SingleChildScrollView(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: SizedBox(
          width: width,
          child: MessageSelection(
            text: text,
            onAsk: onAsk,
            child: MarkdownBody(text: text, selectable: false),
          ),
        ),
      ),
    ),
  ),
);

/// Simulates a mouse drag selection from [from] to [to] and taps 「追问这段」
/// so the selected plain text is captured through [MessageSelection.onAsk].
Future<String?> _dragAndReadSelection(WidgetTester tester, Offset from, Offset to) async {
  final gesture = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
  await tester.pump();
  for (var step = 1; step <= 8; step++) {
    await gesture.moveTo(Offset.lerp(from, to, step / 8)!);
    await tester.pump();
  }
  await gesture.up();
  await tester.pumpAndSettle();

  return _readRegionText(tester);
}

String _readRegionText(WidgetTester tester) {
  final container = tester.widget<SelectionContainer>(
    find.descendant(of: find.byType(MessageSelection), matching: find.byType(SelectionContainer)).first,
  );
  return container.delegate!.getSelectedContent()?.plainText ?? '';
}

Future<void> _clearSelection(WidgetTester tester) async {
  tester.state<SelectableRegionState>(find.byType(SelectableRegion)).clearSelection();
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadTestFonts);

  testWidgets('dragging horizontally across inline superscript and fraction selects text + formula together', (
    tester,
  ) async {
    const reply = r'Before $x^2$ middle $\frac{a}{b}$ after';
    await tester.pumpWidget(_selectableReply(reply, onAsk: (_) {}, width: 420));
    await tester.pumpAndSettle();

    final bodyRect = tester.getRect(find.byType(MarkdownBody));
    final formulas = tester.widgetList<MathFormula>(find.byType(MathFormula)).toList();
    expect(formulas, hasLength(2));

    // Drag along the baseline (lower half of the line, below the superscript '2'
    // and fraction numerator 'a') from left to right.
    final y = bodyRect.top + bodyRect.height * 0.65;
    final forward = await _dragAndReadSelection(
      tester,
      Offset(bodyRect.left + 4, y),
      Offset(bodyRect.right - 4, y),
    );
    expect(forward, contains('Before'));
    expect(forward, contains(r'$x^2$'));
    expect(forward, contains('middle'));
    expect(forward, contains(r'$\frac{a}{b}$'));
    expect(forward, contains('after'));

    await _clearSelection(tester);

    // Drag backwards from right to left across both formulas at the same height.
    final backward = await _dragAndReadSelection(
      tester,
      Offset(bodyRect.right - 4, y),
      Offset(bodyRect.left + 4, y),
    );
    expect(backward, contains('Before'));
    expect(backward, contains(r'$x^2$'));
    expect(backward, contains('middle'));
    expect(backward, contains(r'$\frac{a}{b}$'));
    expect(backward, contains('after'));
  });

  testWidgets('wrapped paragraph with inline code and inline formula preserves reading order', (tester) async {
    // Inline code forces gpt_markdown to render via BidiText (no inner
    // _SelectableTextContainer); wrapping forces the trailing fragment onto
    // line 2 whose union rect encloses both the leading fragment and formula.
    const reply =
        r'Call `compute()` on $x^2 + y_1$ and verify that the wrapped continuation line stays in order after it.';
    await tester.pumpWidget(_selectableReply(reply, onAsk: (_) {}, width: 260));
    await tester.pumpAndSettle();

    final bodyRect = tester.getRect(find.byType(MarkdownBody));
    expect(bodyRect.height, greaterThan(45), reason: 'paragraph must wrap onto multiple lines');

    // Drag from line 1 left edge down to the bottom-right of the wrapped paragraph.
    final forward = await _dragAndReadSelection(
      tester,
      Offset(bodyRect.left + 4, bodyRect.top + 10),
      Offset(bodyRect.right - 4, bodyRect.bottom - 8),
    );
    expect(forward, contains('compute()'));
    expect(forward, contains(r'$x^2 + y_1$'));
    expect(forward, contains('wrapped continuation line'));
    expect(forward!.indexOf('compute()'), lessThan(forward.indexOf(r'$x^2 + y_1$')));
    expect(forward.indexOf(r'$x^2 + y_1$'), lessThan(forward.indexOf('wrapped continuation line')));

    await _clearSelection(tester);

    // Drag backwards from the bottom line up to line 1.
    final backward = await _dragAndReadSelection(
      tester,
      Offset(bodyRect.right - 4, bodyRect.bottom - 8),
      Offset(bodyRect.left + 4, bodyRect.top + 10),
    );
    expect(backward, contains('compute()'));
    expect(backward, contains(r'$x^2 + y_1$'));
    expect(backward, contains('wrapped continuation line'));
  });

  testWidgets('centred display formula selects across paragraphs and handles off-centre long-press', (tester) async {
    const reply = 'First paragraph above.\n\n\$\$E = mc^2\$\$\n\nSecond paragraph below.';
    await tester.pumpWidget(_selectableReply(reply, onAsk: (_) {}, width: 340));
    await tester.pumpAndSettle();

    final bodyRect = tester.getRect(find.byType(MarkdownBody));
    final formulaRect = tester.getRect(find.byType(MathFormula));

    // Long-pressing in the left empty margin of the centred display formula
    // selects the block formula cleanly.
    await tester.longPressAt(Offset(formulaRect.left + 6, formulaRect.center.dy));
    await tester.pumpAndSettle();
    expect(_readRegionText(tester), r'$$E = mc^2$$');

    await _clearSelection(tester);

    // Long-pressing on the paragraph below and to the left of the centred
    // formula selects the word below instead of jumping above the formula.
    await tester.longPressAt(Offset(bodyRect.left + 12, bodyRect.bottom - 10));
    await tester.pumpAndSettle();
    final belowWord = _readRegionText(tester);
    expect(belowWord, contains('Second'));
    expect(belowWord, isNot(contains('First')));

    await _clearSelection(tester);

    // Dragging from the top paragraph through the block formula to the bottom
    // paragraph selects all three in order.
    final full = await _dragAndReadSelection(
      tester,
      Offset(bodyRect.left + 4, bodyRect.top + 8),
      Offset(bodyRect.right - 4, bodyRect.bottom - 8),
    );
    expect(full, contains('First paragraph above.'));
    expect(full, contains(r'$$E = mc^2$$'));
    expect(full, contains('Second paragraph below.'));
    expect(full!.indexOf('First'), lessThan(full.indexOf(r'$$E = mc^2$$')));
    expect(full.indexOf(r'$$E = mc^2$$'), lessThan(full.indexOf('Second')));
  });
}
