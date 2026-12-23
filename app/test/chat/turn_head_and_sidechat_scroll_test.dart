// Regression tests for:
// 1. Main chat (ChatList) and external agent chat (ChatRowList) keeping a
//    newly sent prompt parked at the top of the viewport while a long AI reply
//    streams in, instead of pushing the prompt and start of the reply off-screen.
// 2. SideChatSidebarView keeping scrolled history rock-solid while an AI reply
//    streams and finalizes (no jumping to message #1), and parking newly sent
//    prompts at the top of the sidechat viewport.

import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/state/sidechat_context.dart';
import 'package:dsh_app/state/sidechat_store.dart';
import 'package:dsh_app/ui/chat/chat_list.dart';
import 'package:dsh_app/ui/chat/chat_rows.dart';
import 'package:dsh_app/ui/session/sidechat_sidebar_view.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';

UserChatItem _user(int seq, String text, {String? requestId}) => UserChatItem(
  seq: seq,
  time: DateTime.utc(2026),
  text: text,
  images: const [],
  files: const [],
  requestId: requestId,
);

AssistantChatItem _reply(int seq, String text, {bool streaming = false}) => AssistantChatItem(
  id: 'a$seq',
  seq: streaming ? null : seq,
  time: DateTime.utc(2026),
  text: text,
  reasoning: '',
  streaming: streaming,
);

ScrollPosition _chatPosition(WidgetTester tester) =>
    tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!.position;

bool _jumpVisible(WidgetTester tester) =>
    tester
        .widget<AnimatedOpacity>(
          find.ancestor(of: find.byIcon(AppIcons.scrollToBottom), matching: find.byType(AnimatedOpacity)).first,
        )
        .opacity ==
    1;

class _ControllableSideChat extends SideChatController {
  _ControllableSideChat(super.mainSessionId, this._initial);

  final SideChatSessionState _initial;
  int _nextMsg = 100;

  @override
  SideChatSessionState build() => _initial;

  void emit(SideChatSessionState next) => state = next;

  @override
  Future<bool> sendMessage(String rawText) async {
    final active = state.activeThread;
    if (active == null) return false;
    final now = DateTime(2026, 12, 23, 9, 0);
    final updated = active.copyWith(
      messages: [
        ...active.messages,
        SideChatMessage(id: 'u_${_nextMsg++}', role: SideChatRole.user, text: rawText, createdAt: now),
      ],
      updatedAt: now,
    );
    state = state.copyWith(
      threads: [updated],
      sending: true,
      busyThreadId: updated.id,
      streamingText: '',
    );
    return true;
  }
}

SideChatThread _longSideChatThread() {
  final now = DateTime(2026, 12, 23, 8, 0);
  return SideChatThread(
    id: 'sc_scroll',
    mainSessionId: 'main_1',
    context: const SideChatContext(
      selected: 'selected origin passage',
      paragraph: 'selected origin passage',
      answer: 'origin answer',
      question: 'origin question',
      answerTruncated: false,
      paragraphFellBack: false,
      streaming: false,
      fromUser: false,
    ),
    messages: [
      for (var i = 0; i < 14; i++) ...[
        SideChatMessage(id: 'u$i', role: SideChatRole.user, text: 'History question $i', createdAt: now),
        SideChatMessage(
          id: 'a$i',
          role: SideChatRole.assistant,
          text: 'History answer $i.\n\n${'Paragraph detail line $i. ' * 8}',
          createdAt: now,
        ),
      ],
    ],
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  setUpAll(loadTestFonts);

  for (final fluid in [false, true]) {
    final tier = fluid ? 'fluid' : 'standard';

    testWidgets('$tier main chat keeps newly sent prompt at top while long reply streams', (tester) async {
      usePhoneView(tester);
      final history = <ChatItem>[
        for (var i = 0; i < 16; i++) ...[
          _user(i * 2 + 1, 'Earlier question $i'),
          _reply(i * 2 + 2, 'Earlier answer $i. ${'Details. ' * 8}'),
        ],
      ];
      final harness = ChatHarness(session: 's1', states: {'s1': ChatState(loading: false, items: history)});
      await tester.pumpWidget(
        testApp(
          AppMotionScope(
            fluid: fluid,
            child: const Scaffold(body: ChatList(sessionId: 's1', topInset: 24, bottomInset: 6)),
          ),
          overrides: harness.overrides,
        ),
      );
      await pumpFrames(tester, 16);
      final chat = harness.controllers['s1']!;
      final expectedTop = tester.getTopLeft(find.byType(ChatList)).dy + 24 + AppSpace.sm;

      // User sends a new message.
      chat.emit(
        ChatState(
          loading: false,
          running: true,
          items: history,
          pending: [PendingPrompt(requestId: 'req-1', text: 'Explain this from the top', time: DateTime.utc(2026))],
        ),
      );
      await pumpFrames(tester, 16);

      // Prompt echoes and AI streams a long reply well beyond one viewport.
      final echoed = _user(100, 'Explain this from the top', requestId: 'req-1');
      for (final lines in [4, 14, 30, 55]) {
        chat.emit(
          ChatState(
            loading: false,
            running: true,
            items: [
              ...history,
              echoed,
              _reply(101, List.generate(lines, (i) => 'Reply paragraph $i with enough text to wrap.').join('\n\n'), streaming: true),
            ],
          ),
        );
        await pumpFrames(tester, 30);
      }

      final pos = _chatPosition(tester);
      final promptRow = find.byKey(const ValueKey<String>('preq-1'));
      expect(promptRow, findsOneWidget);
      expect(tester.getTopLeft(promptRow).dy, closeTo(expectedTop, 1.5));
      expect(pos.maxScrollExtent - pos.pixels, greaterThan(200));
      expect(_jumpVisible(tester), isTrue);

      // User drags down slightly to read more of the reply: list must NOT yank to bottom.
      final parkedPixels = pos.pixels;
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -120));
      await pumpFrames(tester, 20);
      expect(pos.pixels, greaterThan(parkedPixels + 40));
      expect(pos.pixels, lessThan(pos.maxScrollExtent - 80));

      // Tapping jump-to-bottom clears the turn-head cap and jumps all the way down.
      await tester.tap(find.byIcon(AppIcons.scrollToBottom));
      await pumpFrames(tester, 20);
      expect(pos.pixels, closeTo(pos.maxScrollExtent, 1.0));
    });
  }

  testWidgets('ChatRowList hands turn-head anchor from PendingRow to UserRow without requestId', (tester) async {
    usePhoneView(tester);
    final history = <ChatRow>[
      for (var i = 0; i < 12; i++) ...[
        UserRow(_user(i * 2 + 1, 'Agent Q$i')),
        AssistantRow(_reply(i * 2 + 2, 'Agent A$i. ${'Body text. ' * 8}')),
      ],
    ];
    final rowsNotifier = ValueNotifier<List<ChatRow>>(history);
    addTearDown(rowsNotifier.dispose);

    await tester.pumpWidget(
      testApp(
        Scaffold(
          body: ValueListenableBuilder<List<ChatRow>>(
            valueListenable: rowsNotifier,
            builder: (context, rows, _) => ChatRowList(
              rows: rows,
              topInset: 24,
              bottomInset: 6,
              buildRow: (row) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(switch (row) {
                  UserRow(:final item) => item.text,
                  PendingRow(:final prompt) => prompt.text,
                  AssistantRow(:final item) => item.text,
                  _ => row.key,
                }),
              ),
            ),
          ),
        ),
      ),
    );
    await pumpFrames(tester, 16);
    final expectedTop = tester.getTopLeft(find.byType(ChatRowList)).dy + 24 + AppSpace.sm;

    // 1. Optimistic PendingRow sent.
    rowsNotifier.value = [
      ...history,
      PendingRow(PendingPrompt(requestId: 'ext-1', text: 'Agent follow-up prompt', time: DateTime.utc(2026))),
    ];
    await pumpFrames(tester, 16);

    // 2. Replaced by UserRow with requestId == null (different key 'u100') + long streaming reply.
    final echoedUser = UserRow(_user(100, 'Agent follow-up prompt'));
    rowsNotifier.value = [
      ...history,
      echoedUser,
      AssistantRow(
        _reply(101, List.generate(50, (i) => 'External agent streaming line $i.').join('\n\n'), streaming: true),
      ),
    ];
    await pumpFrames(tester, 24);

    final pos = _chatPosition(tester);
    final promptRow = find.byKey(ValueKey<String>(echoedUser.key));
    expect(promptRow, findsOneWidget);
    expect(tester.getTopLeft(promptRow).dy, closeTo(expectedTop, 1.5));
    expect(pos.maxScrollExtent - pos.pixels, greaterThan(200));
  });

  testWidgets('SideChatSidebarView keeps scrolled history steady while streaming grows and finishes', (tester) async {
    final thread = _longSideChatThread();
    final fake = _ControllableSideChat(
      'main_1',
      SideChatSessionState(
        loaded: true,
        threads: [thread],
        activeThreadId: thread.id,
        sending: true,
        busyThreadId: thread.id,
        streamingText: 'Initial streaming token...',
      ),
    );

    await tester.pumpWidget(
      testApp(
        const Scaffold(body: SizedBox(width: 380, height: 520, child: SideChatSidebarView(sessionId: 'main_1'))),
        overrides: [sideChatProvider('main_1').overrideWith(() => fake)],
      ),
    );
    await pumpFrames(tester, 16);

    final scrollView = find.descendant(of: find.byType(SideChatSidebarView), matching: find.byType(CustomScrollView));
    final pos = tester.widget<CustomScrollView>(scrollView).controller!.position;
    expect(pos.maxScrollExtent, greaterThan(600));

    // User drags up into the middle of history while AI is answering.
    await tester.drag(scrollView, const Offset(0, 320));
    await pumpFrames(tester, 16);
    final readingPixels = pos.pixels;
    expect(readingPixels, greaterThan(150), reason: 'Should be mid-history, not at message #1');
    expect(readingPixels, lessThan(pos.maxScrollExtent - 150));

    // Streaming grows rapidly across many chunks.
    for (final chunks in [5, 15, 35, 60]) {
      fake.emit(
        fake.state.copyWith(
          streamingText: List.generate(chunks, (i) => 'Streaming paragraph $i with details.').join('\n\n'),
        ),
      );
      await pumpFrames(tester, 6);
      expect(pos.pixels, closeTo(readingPixels, 0.5), reason: 'Streaming chunk $chunks must not jump scroll offset');
    }

    // Streaming finishes: streaming + thinking rows replaced by saved assistant message.
    final finishedThread = thread.copyWith(
      messages: [
        ...thread.messages,
        SideChatMessage(
          id: 'a_done',
          role: SideChatRole.assistant,
          text: List.generate(60, (i) => 'Streaming paragraph $i with details.').join('\n\n'),
          createdAt: DateTime(2026, 12, 23, 8, 5),
        ),
      ],
    );
    fake.emit(
      SideChatSessionState(
        loaded: true,
        threads: [finishedThread],
        activeThreadId: finishedThread.id,
      ),
    );
    await pumpFrames(tester, 10);
    expect(pos.pixels, closeTo(readingPixels, 0.5), reason: 'Finishing reply must not jump scroll offset');
  });

  testWidgets('SideChatSidebarView keeps newly sent prompt at top while long reply streams', (tester) async {
    final thread = _longSideChatThread();
    final fake = _ControllableSideChat(
      'main_1',
      SideChatSessionState(loaded: true, threads: [thread], activeThreadId: thread.id),
    );

    await tester.pumpWidget(
      testApp(
        const Scaffold(body: SizedBox(width: 380, height: 520, child: SideChatSidebarView(sessionId: 'main_1'))),
        overrides: [sideChatProvider('main_1').overrideWith(() => fake)],
      ),
    );
    await pumpFrames(tester, 16);

    // Enter a follow-up and tap send.
    await tester.enterText(find.byType(TextField), 'Explain this step by step');
    await tester.pump();
    await tester.tap(find.byIcon(AppIcons.send));
    await pumpFrames(tester, 10);

    // Stream a long answer that exceeds the sidebar viewport height.
    for (final lines in [5, 20, 45]) {
      fake.emit(
        fake.state.copyWith(
          streamingText: List.generate(lines, (i) => 'Sidechat detailed line $i.').join('\n\n'),
        ),
      );
      await pumpFrames(tester, 8);
    }

    final scrollView = find.descendant(of: find.byType(SideChatSidebarView), matching: find.byType(CustomScrollView));
    final pos = tester.widget<CustomScrollView>(scrollView).controller!.position;
    final sentFinder = find.text('Explain this step by step');
    expect(sentFinder, findsOneWidget);
    final viewTop = tester.getTopLeft(scrollView).dy;
    final sentTop = tester.getTopLeft(sentFinder).dy;
    expect(sentTop, greaterThanOrEqualTo(viewTop));
    expect(sentTop, lessThan(viewTop + 48));
    expect(pos.maxScrollExtent - pos.pixels, greaterThan(200));
  });
}
