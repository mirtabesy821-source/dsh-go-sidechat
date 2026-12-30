// Verifies:
// 1. Live folding of thinking + tool calls into one collapsed 「思考中」 row,
//    keeping pending approvals and streaming final answers outside.
// 2. Left-edge TurnNavigator rail, popover, and jump-to-turn on ChatRowList.
// 3. External agent local pin / archive / restore persistence.

import 'package:dsh_app/state/adaptive_layout_state.dart';
import 'package:dsh_app/state/agent_backend_state.dart';
import 'package:dsh_app/state/agent_session_prefs.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/ui/chat/chat_list.dart' show ChatRowList;
import 'package:dsh_app/ui/chat/chat_rows.dart';
import 'package:dsh_app/ui/chat/chat_screen.dart';
import 'package:dsh_app/ui/chat/widgets/turn_navigator.dart' show activeTurnKeyFor, turnVisibilitiesFor;
import 'package:dsh_app/ui/chat/widgets/turn_process.dart';
import 'package:dsh_app/ui/fx/orbs/thinking_orb.dart';
import 'package:dsh_app/ui/shell/home_shell.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/adaptive/support.dart' show freezeClocks, homeOverrides, thawClocks, useWindow;
import 'support/harness.dart';
import 'support/sample_chat.dart';

class _FixedActiveBackend extends AgentBackendChoiceController {
  _FixedActiveBackend(this.backend);

  final String? backend;

  @override
  String? build() => backend;
}

class _FixedHost extends ActiveHostController {
  @override
  HostRef build() => HostRef.local;
}

void main() {
  setUpAll(loadTestFonts);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AgentSessionPrefsController.clearMemoryForTest();
  });

  group('live turn folding (thinking + tools)', () {
    test('folds running thinking and tool calls into one live TurnProcessRow', () {
      final trace = TurnTrace(turn: 1, startSeq: 1, start: DateTime(2026), spans: const []);
      final rows = deriveRows(
        items: [
          user(1, '帮我查代码'),
          assistant(2, '', reasoning: '先读取文件', streaming: false),
          tool('c1', 'read_file', {'path': 'a.dart'}, result: 'ok'),
          tool('c2', 'bash', {'command': 'ls'}, status: ToolStatus.running),
        ],
        turns: [trace],
        running: true,
        foldTurns: true,
        foldLiveTurn: true,
      );

      expect(rows.map((r) => r.runtimeType), [UserRow, TurnProcessRow]);
      final process = rows[1] as TurnProcessRow;
      expect(process.live, isTrue);
      expect(process.active, isTrue);
      expect(process.toolCalls, 2);
      expect(process.rows, isNotEmpty);
    });

    test('keeps streaming final answer directly below collapsed live TurnProcessRow', () {
      final trace = TurnTrace(turn: 1, startSeq: 1, start: DateTime(2026), spans: const []);
      final rows = deriveRows(
        items: [
          user(1, '解释原因'),
          tool('c1', 'read_file', {'path': 'a.dart'}, result: 'ok'),
          assistant(3, '原因如下：', reasoning: '已经查到', streaming: true),
        ],
        turns: [trace],
        running: true,
        foldTurns: true,
        foldLiveTurn: true,
      );

      expect(rows.map((r) => r.runtimeType), [UserRow, TurnProcessRow, AssistantRow]);
      final process = rows[1] as TurnProcessRow;
      expect(process.live, isTrue);
      expect(process.active, isFalse);
      final answer = rows[2] as AssistantRow;
      expect(answer.item.text, '原因如下：');
      expect(answer.item.reasoning, isEmpty);
    });

    test('keeps pending approval tool row outside the live fold', () {
      final trace = TurnTrace(turn: 1, startSeq: 1, start: DateTime(2026), spans: const []);
      const approval = ApprovalRequest(eventId: 'ev1', sessionId: 's1', toolName: 'bash', callId: 'c2');
      final rows = deriveRows(
        items: [
          user(1, '清理目录'),
          tool('c1', 'read_file', {'path': 'a.dart'}, result: 'ok'),
          tool('c2', 'bash', {'command': 'rm -rf tmp'}, status: ToolStatus.running, pending: approval),
        ],
        turns: [trace],
        running: true,
        foldTurns: true,
        foldLiveTurn: true,
      );

      expect(rows.map((r) => r.runtimeType), [UserRow, TurnProcessRow, ToolCallRow]);
      expect((rows[2] as ToolCallRow).item.callId, 'c2');
    });

    test('splits pending approval out of a ToolGroupRow (>= 3 consecutive tools) during live fold', () {
      final trace = TurnTrace(turn: 1, startSeq: 1, start: DateTime(2026), spans: const []);
      const approval = ApprovalRequest(eventId: 'ev-group', sessionId: 's1', toolName: 'bash', callId: 'c4');
      final rows = deriveRows(
        items: [
          user(1, '了解 skydive 用法'),
          assistant(2, '', reasoning: '先查一下仓库和版本'),
          tool('c1', 'grep', {'pattern': 'skydive'}, result: 'ok'),
          tool('c2', 'read', {'file_path': 'README.md'}, result: 'ok'),
          tool('c3', 'web_fetch', {'url': 'https://example.com'}, result: 'ok'),
          tool('c4', 'bash', {'command': 'dsh --version'}, status: ToolStatus.running, pending: approval),
        ],
        turns: [trace],
        running: true,
        foldTurns: true,
        foldLiveTurn: true,
      );

      expect(rows.map((r) => r.runtimeType), [UserRow, TurnProcessRow, ToolCallRow]);
      final process = rows[1] as TurnProcessRow;
      expect(process.live, isTrue);
      expect(process.toolCalls, 3);
      expect((rows[2] as ToolCallRow).item.callId, 'c4');
      expect((rows[2] as ToolCallRow).item.pendingApproval?.eventId, 'ev-group');

      // Once auto-answered, the tool folds back into the live process cleanly.
      final autoRows = deriveRows(
        items: [
          user(1, '了解 skydive 用法'),
          assistant(2, '', reasoning: '先查一下仓库和版本'),
          tool('c1', 'grep', {'pattern': 'skydive'}, result: 'ok'),
          tool('c2', 'read', {'file_path': 'README.md'}, result: 'ok'),
          tool('c3', 'web_fetch', {'url': 'https://example.com'}, result: 'ok'),
          tool('c4', 'bash', {'command': 'dsh --version'}, status: ToolStatus.running, pending: approval),
        ],
        turns: [trace],
        running: true,
        autoAnswered: const {'ev-group'},
        foldTurns: true,
        foldLiveTurn: true,
      );
      expect(autoRows.map((r) => r.runtimeType), [UserRow, TurnProcessRow]);
      expect((autoRows[1] as TurnProcessRow).toolCalls, 4);
    });

    testWidgets('live TurnProcess renders collapsed 思考中 row and expands on tap', (tester) async {
      final trace = TurnTrace(turn: 1, startSeq: 1, start: DateTime(2026), spans: const []);
      final liveRow = TurnProcessRow(
        trace,
        [ToolCallRow(tool('c1', 'read_file', {'path': 'a.dart'}, result: 'ok'))],
        toolCalls: 1,
        messages: 0,
        live: true,
        active: true,
      );

      await tester.pumpWidget(
        testApp(
          Scaffold(
            body: TurnProcess(
              row: liveRow,
              buildRow: (r) => Text('child:${r.key}'),
              gapBefore: (_, _) => 4,
            ),
          ),
        ),
      );
      await pumpFrames(tester, 4);

      expect(find.text('思考中'), findsOneWidget);
      expect(find.byType(ThinkingOrb), findsOneWidget);
      expect(find.text('child:tc1'), findsNothing);

      await tester.tap(find.text('思考中'));
      await pumpFrames(tester, 6);
      expect(find.text('child:tc1'), findsOneWidget);

      await tester.tap(find.text('思考中'));
      await pumpFrames(tester, 6);
      expect(find.text('child:tc1'), findsNothing);
    });
  });

  group('left-edge TurnNavigator', () {
    test('activeTurnKeyFor selects latest turn at bottom even when prior reply fills screen', () {
      final rows = <ChatRow>[
        for (var i = 1; i <= 8; i++) ...[
          UserRow(user(i * 2 - 1, '7.$i')),
          if (i < 8) AssistantRow(assistant(i * 2, '第 $i 轮长回答')),
        ],
      ];
      // Turn 5 is lingering in cacheExtent above viewport, Turn 7's long answer
      // fills the top of the screen, and Turn 8 ("7.8") sits near the composer.
      final laidOut = <({int index, double top, double bottom})>[
        (index: 9, top: -640, bottom: -40), // Turn 5 assistant (off-screen cacheExtent)
        (index: 13, top: -40, bottom: 560), // Turn 7 assistant (visible)
        (index: 14, top: 580, bottom: 630), // Turn 8 user bubble at bottom
      ];

      // At the bottom of the chat -> must highlight Turn 8 (latest turn).
      expect(
        activeTurnKeyFor(rows: rows, laidOut: laidOut, topInset: 64, atBottom: true),
        rows[14].key,
      );

      // Scrolled up (not at bottom) -> must ignore Turn 5 in cacheExtent and
      // pick Turn 7 whose answer occupies the reading anchor (64 + 48 = 112).
      expect(
        activeTurnKeyFor(rows: rows, laidOut: laidOut, topInset: 64, atBottom: false),
        rows[12].key,
      );
    });

    test('activeTurnKeyFor skips tiny sliver of previous turn peeking under header', () {
      final rows = <ChatRow>[
        UserRow(user(1, '问题 1')),
        AssistantRow(assistant(2, '回答 1')),
        UserRow(user(3, '问题 2')),
        AssistantRow(assistant(4, '回答 2')),
      ];
      final laidOut = <({int index, double top, double bottom})>[
        (index: 1, top: -200, bottom: 80), // 16px peeking below topInset=64 (<= 64+48)
        (index: 2, top: 96, bottom: 144), // Turn 2 prompt right below
        (index: 3, top: 152, bottom: 520), // Turn 2 answer
      ];

      expect(
        activeTurnKeyFor(rows: rows, laidOut: laidOut, topInset: 64, atBottom: false),
        rows[2].key,
      );
    });

    test('turnVisibilitiesFor computes per-turn visible screen share and excludes off-screen rows', () {
      final rows = <ChatRow>[
        for (var i = 1; i <= 8; i++) ...[
          UserRow(user(i * 2 - 1, '7.$i')),
          if (i < 8) AssistantRow(assistant(i * 2, '第 $i 轮回答')),
        ],
      ];
      // Visible band: topInset=64 .. viewportHeight-bottomInset = 764-100 = 664 (span = 600).
      final laidOut = <({int index, double top, double bottom})>[
        (index: 9, top: -400, bottom: 20), // Turn 5 assistant: off-screen above topInset (64)
        (index: 13, top: -100, bottom: 544), // Turn 7 assistant: visible 64..544 = 480px (80%)
        (index: 14, top: 574, bottom: 664), // Turn 8 user bubble: visible 574..664 = 90px (15%)
      ];

      final vis = turnVisibilitiesFor(
        rows: rows,
        laidOut: laidOut,
        topInset: 64,
        viewportHeight: 764,
        bottomInset: 100,
      );

      expect(vis.containsKey(rows[8].key), isFalse); // Turn 5 off-screen
      expect(vis[rows[12].key], closeTo(0.80, 0.001)); // Turn 7 = 80%
      expect(vis[rows[14].key], closeTo(0.15, 0.001)); // Turn 8 = 15%
      expect(vis.length, 2);
    });

    testWidgets('renders rail on left edge, opens outline, and jumps to earlier turn', (tester) async {
      usePhoneView(tester);
      final rows = <ChatRow>[
        for (var i = 1; i <= 12; i++) ...[
          UserRow(user(i * 2 - 1, '第 $i 个问题：热力学公式怎么推导')),
          AssistantRow(assistant(i * 2, '第 $i 个回答\n${'内容一行\n' * 12}')),
        ],
      ];

      await tester.pumpWidget(
        testApp(
          Scaffold(
            body: ChatRowList(
              rows: rows,
              topInset: 48,
              bottomInset: 64,
              buildRow: (row) => switch (row) {
                UserRow(:final item) => SizedBox(height: 48, child: Text(item.text)),
                AssistantRow(:final item) => SizedBox(height: 220, child: Text(item.text)),
                _ => const SizedBox.shrink(),
              },
            ),
          ),
        ),
      );
      await pumpFrames(tester, 8);

      final rail = find.byKey(const ValueKey('turn-nav-rail'));
      expect(rail, findsOneWidget);
      final railRect = tester.getRect(rail);
      expect(railRect.left, lessThan(24));
      expect(railRect.width, greaterThanOrEqualTo(28));
      expect(railRect.height, greaterThanOrEqualTo(48));

      // Opened at the bottom of a 12-turn list: off-screen turn 1 keeps normal
      // width while visible bottom turns expand horizontally with deeper color.
      final firstTick = find.byKey(const ValueKey('turn-nav-tick-0'));
      final middleTick = find.byKey(const ValueKey('turn-nav-tick-5'));
      final lastTick = find.byKey(const ValueKey('turn-nav-tick-11'));
      expect(firstTick, findsOneWidget);
      expect(middleTick, findsOneWidget);
      expect(lastTick, findsOneWidget);
      final middleRectBefore = tester.getRect(middleTick);
      expect(tester.getSize(lastTick).width, greaterThan(tester.getSize(firstTick).width));
      final firstColorBottom = (tester.widget<Container>(firstTick).decoration! as BoxDecoration).color!;
      final lastColorBottom = (tester.widget<Container>(lastTick).decoration! as BoxDecoration).color!;
      expect(lastColorBottom, isNot(firstColorBottom));

      await tester.tap(rail);
      await pumpFrames(tester, 6);

      expect(find.byKey(const ValueKey('turn-nav-panel')), findsOneWidget);
      expect(find.text('12 轮'), findsOneWidget);

      final firstItem = find.byKey(const ValueKey('turn-nav-item-u1'));
      expect(firstItem, findsOneWidget);
      await tester.tap(firstItem);
      await pumpFrames(tester, 16);

      expect(find.byKey(const ValueKey('turn-nav-panel')), findsNothing);
      expect(find.text('第 1 个问题：热力学公式怎么推导'), findsOneWidget);
      // After jumping to turn 1, turn 1 is on screen (wider) and turn 12 is off-screen (idle width).
      expect(tester.getSize(firstTick).width, greaterThan(tester.getSize(lastTick).width));
      // Off-screen idle bars (e.g. tick 5) must stay completely stationary (zero horizontal/vertical jitter).
      final middleRectAfter = tester.getRect(middleTick);
      expect(middleRectAfter.left, closeTo(middleRectBefore.left, 0.01));
      expect(middleRectAfter.top, closeTo(middleRectBefore.top, 0.01));
    });

    testWidgets('docks flush on far-left AdaptiveRail edge on tablet when Pure Mode is off', (tester) async {
      freezeClocks();
      addTearDown(thawClocks);
      useWindow(tester, const Size(1024, 800));
      mockClipboard(tester);

      await tester.pumpWidget(
        testApp(
          HomeShell(chatBuilder: (openDrawer) => ChatScreen(onOpenDrawer: openDrawer, backdrop: false)),
          overrides: homeOverrides(
            session: 's1',
            prefs: const LayoutPrefs(loaded: true, sidebarOpen: false, panelOpen: false),
          ),
        ),
      );
      await pumpFrames(tester, 8);
      await tester.pump(const Duration(milliseconds: 600));

      expect(find.byKey(const ValueKey('rail-menu')), findsOneWidget);
      final navRail = find.byKey(const ValueKey('turn-nav-rail'));
      expect(navRail, findsOneWidget);
      final rect = tester.getRect(navRail);
      // Docked inside AdaptiveRail on the far-left edge (same column as rail-menu, not offset past 68dp).
      expect(rect.left, lessThan(24));
      expect(rect.right, lessThan(68));

      await tester.tap(navRail);
      await pumpFrames(tester, 6);
      expect(find.byKey(const ValueKey('turn-nav-panel')), findsOneWidget);
    });
  });

  group('external agent local pin and archive', () {
    test('AgentSessionPrefsController persists pin, archive, and restore', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final container = ProviderContainer(
        overrides: [
          activeHostProvider.overrideWith(_FixedHost.new),
          activeAgentBackendProvider.overrideWithValue('acp:agy'),
          agentBackendChoiceProvider.overrideWith(() => _FixedActiveBackend('acp:agy')),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(agentSessionPrefsProvider.notifier);
      await notifier.togglePin('s1');
      await notifier.archive(['s2', 's3']);

      var state = container.read(agentSessionPrefsProvider);
      expect(state.isPinned('s1'), isTrue);
      expect(state.isArchived('s2'), isTrue);
      expect(state.isArchived('s3'), isTrue);

      await notifier.unarchive(['s2']);
      state = container.read(agentSessionPrefsProvider);
      expect(state.isArchived('s2'), isFalse);
      expect(state.isArchived('s3'), isTrue);

      await notifier.unarchiveAll();
      expect(container.read(agentSessionPrefsProvider).archived, isEmpty);

      // Verify persistence survives memory cache clear.
      AgentSessionPrefsController.clearMemoryForTest();
      final container2 = ProviderContainer(
        overrides: [
          activeHostProvider.overrideWith(_FixedHost.new),
          activeAgentBackendProvider.overrideWithValue('acp:agy'),
          agentBackendChoiceProvider.overrideWith(() => _FixedActiveBackend('acp:agy')),
        ],
      );
      addTearDown(container2.dispose);
      container2.read(agentSessionPrefsProvider);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(container2.read(agentSessionPrefsProvider).isPinned('s1'), isTrue);
    });
  });
}
