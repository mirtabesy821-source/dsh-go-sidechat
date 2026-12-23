// Regression tests for quoting a selected snippet into the current
// conversation: main chat MessageSelection toolbar and SideChatSidebarView.

import 'package:dsh_app/state/sidechat_context.dart';
import 'package:dsh_app/state/sidechat_store.dart';
import 'package:dsh_app/ui/chat/render/markdown_body.dart';
import 'package:dsh_app/ui/chat/widgets/message_selection.dart';
import 'package:dsh_app/ui/chat/widgets/quote_chip.dart';
import 'package:dsh_app/ui/session/sidechat_sidebar_view.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';

class _FakeSideChatController extends SideChatController {
  _FakeSideChatController(super.mainSessionId, this._initial);

  final SideChatSessionState _initial;
  final sent = <String>[];

  @override
  SideChatSessionState build() => _initial;

  @override
  Future<bool> sendMessage(String rawText) async {
    sent.add(rawText);
    final active = state.activeThread;
    if (active != null) {
      final now = DateTime.now();
      final updated = active.copyWith(
        messages: [
          ...active.messages,
          SideChatMessage(id: 'u_${sent.length}', role: SideChatRole.user, text: rawText, createdAt: now),
        ],
        updatedAt: now,
      );
      state = state.copyWith(threads: [updated]);
    }
    return true;
  }
}

void main() {
  setUpAll(loadTestFonts);

  testWidgets('MessageSelection toolbar exposes Quote and passes selected snippet to onQuote', (tester) async {
    final quoted = <String>[];
    final asked = <String>[];
    const reply = 'alpha beta gamma';

    await tester.pumpWidget(
      testApp(
        Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(24),
            child: MessageSelection(
              text: reply,
              onQuote: quoted.add,
              onAsk: asked.add,
              onMore: () {},
              child: const MarkdownBody(text: reply, selectable: false),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.byType(MarkdownBody));
    await tester.pumpAndSettle();

    final quoteButton = find.widgetWithText(TextSelectionToolbarTextButton, '引用');
    final askButton = find.widgetWithText(TextSelectionToolbarTextButton, '追问这段');
    expect(quoteButton, findsOneWidget);
    expect(askButton, findsOneWidget);

    await tester.tap(quoteButton);
    await tester.pumpAndSettle();

    expect(quoted, ['beta']);
    expect(asked, isEmpty);
  });

  testWidgets('SideChatSidebarView quotes selected assistant snippet into sidechat composer and sends blockquote', (
    tester,
  ) async {
    final now = DateTime(2026, 12, 23, 8, 0);
    final thread = SideChatThread(
      id: 'sc_1',
      mainSessionId: 'main_1',
      context: const SideChatContext(
        selected: 'origin snippet',
        paragraph: 'origin snippet',
        answer: 'origin answer',
        question: 'origin question',
        answerTruncated: false,
        paragraphFellBack: false,
        streaming: false,
        fromUser: false,
      ),
      messages: [
        SideChatMessage(id: 'm1', role: SideChatRole.user, text: 'what is this?', createdAt: now),
        SideChatMessage(id: 'm2', role: SideChatRole.assistant, text: 'alpha beta gamma', createdAt: now),
      ],
      createdAt: now,
      updatedAt: now,
    );
    final fake = _FakeSideChatController(
      'main_1',
      SideChatSessionState(loaded: true, threads: [thread], activeThreadId: thread.id),
    );

    await tester.pumpWidget(
      testApp(
        const Scaffold(body: SizedBox(width: 380, child: SideChatSidebarView(sessionId: 'main_1'))),
        overrides: [sideChatProvider('main_1').overrideWith(() => fake)],
      ),
    );
    await tester.pumpAndSettle();

    // Long-press on the rendered text inside the assistant reply.
    final replyRect = tester.getRect(find.byType(MarkdownBody));
    await tester.longPressAt(Offset(replyRect.left + 64, replyRect.center.dy));
    await tester.pumpAndSettle();

    final quoteButton = find.widgetWithText(TextSelectionToolbarTextButton, '引用');
    expect(quoteButton, findsOneWidget);
    expect(find.widgetWithText(TextSelectionToolbarTextButton, '追问这段'), findsNothing);

    await tester.tap(quoteButton);
    await tester.pumpAndSettle();

    // QuoteChip appears above the sidechat composer with the selected word.
    expect(find.byType(QuoteChip), findsOneWidget);
    final quoted = tester.widget<QuoteChip>(find.byType(QuoteChip)).quote;
    expect(quoted, isNotEmpty);
    expect('alpha beta gamma', contains(quoted));

    // Type a follow-up question and send it to the sidechat thread.
    await tester.enterText(find.byType(TextField), 'explain this part');
    await tester.pump();
    await tester.tap(find.byIcon(AppIcons.send));
    await tester.pumpAndSettle();

    expect(fake.sent, ['> $quoted\n\nexplain this part']);
    expect(find.byType(QuoteChip), findsNothing);
    expect(find.byType(BubbleQuote), findsOneWidget);
    expect(find.text('explain this part'), findsOneWidget);
  });
}
