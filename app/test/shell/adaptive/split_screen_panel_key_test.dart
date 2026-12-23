// Verifies that the chat header's sidebar button (DetailPanelKey) remains
// visible in split-screen (medium and compact) windows whenever a conversation
// is open, stays hidden on the new-chat screen, and opens straight to 侧边聊天.

import 'package:dsh_app/state/adaptive_layout_state.dart';
import 'package:dsh_app/ui/session/session_detail_page.dart';
import 'package:dsh_app/ui/session/sidechat_sidebar_view.dart';
import 'package:dsh_app/ui/shell/adaptive/detail_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../chat/support/harness.dart';
import 'support.dart';

Future<void> _pumpSplitHome(WidgetTester tester, Size size, {String? session = 's1'}) async {
  useWindow(tester, size);
  mockClipboard(tester);
  await tester.pumpWidget(homeApp(prefs: const LayoutPrefs(loaded: true), session: session));
  await pumpFrames(tester, 2);
  await tester.pump(const Duration(milliseconds: 600));
}

void main() {
  setUpAll(loadTestFonts);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    freezeClocks();
  });
  tearDown(thawClocks);

  testWidgets('medium split-screen (60% tablet) keeps sidebar key and opens sidechat sheet', (tester) async {
    await _pumpSplitHome(tester, const Size(720, 800));
    final key = find.byKey(const ValueKey('chat-panel-key'));
    expect(key, findsOneWidget);

    await tester.tap(key);
    await pumpFrames(tester, 8);

    expect(find.byType(DetailSheetScope), findsOneWidget);
    expect(find.byType(SessionDetailPage), findsOneWidget);
    expect(find.byType(SideChatSidebarView), findsOneWidget);
  });

  testWidgets('compact split-screen (50% tablet) keeps sidebar key and opens sidechat page', (tester) async {
    await _pumpSplitHome(tester, const Size(540, 800));
    final key = find.byKey(const ValueKey('chat-panel-key'));
    expect(key, findsOneWidget);

    await tester.tap(key);
    await pumpFrames(tester, 8);

    expect(find.byType(SessionDetailPage), findsOneWidget);
    expect(find.byType(SideChatSidebarView), findsOneWidget);
  });

  testWidgets('new-chat screen in split-screen hides sidebar key', (tester) async {
    await _pumpSplitHome(tester, const Size(720, 800), session: null);
    expect(find.byKey(const ValueKey('chat-panel-key')), findsNothing);
  });
}
