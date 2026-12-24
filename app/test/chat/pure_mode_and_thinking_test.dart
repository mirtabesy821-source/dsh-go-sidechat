// Verifies Pure Mode header/empty-state stripping, toggle entry points
// (header button, drawer button, long-press model chip, persisted setting),
// and default-collapsed thinking chain behavior.

import 'dart:async';

import 'package:dsh_app/performance/performance_state.dart';
import 'package:dsh_app/state/adaptive_layout_state.dart';
import 'package:dsh_app/state/provider_keys.dart';
import 'package:dsh_app/state/settings_state.dart';
import 'package:dsh_app/ui/chat/chat_screen.dart';
import 'package:dsh_app/ui/chat/empty_state.dart';
import 'package:dsh_app/ui/chat/model_sheet.dart' show ModelChip;
import 'package:dsh_app/ui/chat/render/markdown_body.dart';
import 'package:dsh_app/ui/chat/widgets/thinking_pill.dart';
import 'package:dsh_app/ui/shell/home_shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/adaptive/support.dart';
import 'support/harness.dart';

class _MutableSettings extends TestSettings {
  _MutableSettings({required bool pureMode})
    : super(AppSettings(loaded: true, apiKey: testKey, pureMode: pureMode));

  @override
  Future<void> setPureMode(bool value) async {
    state = state.copyWith(pureMode: value);
  }
}

class _MemoryVault implements ProviderKeyVault {
  final _data = <String, String>{};

  @override
  Future<Map<String, String>> readAll() async => Map.of(_data);

  @override
  Future<void> write(String id, String key) async => _data[id] = key;

  @override
  Future<void> delete(String id) async => _data.remove(id);
}

class _StubPerfChannel extends PerformanceChannel {
  @override
  Future<PerformanceSnapshot> snapshot() async => const PerformanceSnapshot(loaded: true);
}

Future<void> _pumpHome(
  WidgetTester tester, {
  Size size = const Size(400, 800),
  String? session = 's1',
  bool pureMode = false,
}) async {
  SharedPreferences.setMockInitialValues({});
  useWindow(tester, size);
  mockClipboard(tester);
  await tester.pumpWidget(
    testApp(
      HomeShell(chatBuilder: (openDrawer) => ChatScreen(onOpenDrawer: openDrawer, backdrop: false)),
      overrides: homeOverrides(
        session: session,
        prefs: const LayoutPrefs(loaded: true, panelOpen: false),
        settings: () => _MutableSettings(pureMode: pureMode),
      ),
    ),
  );
  await pumpFrames(tester, 4);
  await tester.pump(const Duration(milliseconds: 600));
}

void main() {
  setUpAll(loadTestFonts);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    freezeClocks();
  });
  tearDown(thawClocks);

  testWidgets('ThinkingPill defaults to collapsed while thinking and expands on tap', (tester) async {
    await tester.pumpWidget(
      testApp(
        const Scaffold(
          body: ThinkingPill(reasoning: '第一步分析\n第二步推导', active: true, streaming: true),
        ),
      ),
    );
    await pumpFrames(tester, 4);
    expect(find.text('思考中'), findsOneWidget);
    expect(find.byType(ThinkingTicker), findsNothing);
    expect(find.byType(MarkdownBody), findsNothing);
    expect(find.textContaining('第一步分析'), findsNothing);

    await tester.tap(find.text('思考中'));
    await pumpFrames(tester, 6);
    expect(find.byType(MarkdownBody), findsOneWidget);
    expect(find.textContaining('第一步分析'), findsOneWidget);

    await tester.tap(find.text('思考中'));
    await pumpFrames(tester, 6);
    expect(find.byType(MarkdownBody), findsNothing);
  });

  testWidgets('Pure Mode on phone keeps only model switch, new chat, and sidechat sidebar key', (tester) async {
    await _pumpHome(tester, size: const Size(400, 800), session: 's1', pureMode: false);

    expect(find.byKey(const ValueKey('chat-menu')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-title-pill')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-pure-mode')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-new-chat')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-panel-key')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('chat-pure-mode')));
    await pumpFrames(tester, 8);

    // Pure mode: only ModelChip, new chat, and sidechat sidebar button remain.
    expect(find.byType(ModelChip), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-new-chat')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-panel-key')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-menu')), findsNothing);
    expect(find.byKey(const ValueKey('chat-title-pill')), findsNothing);
    expect(find.byKey(const ValueKey('chat-call')), findsNothing);
    expect(find.byKey(const ValueKey('chat-pure-mode')), findsNothing);

    // Long-pressing the model chip exits Pure Mode cleanly.
    await tester.longPress(find.byType(ModelChip));
    await pumpFrames(tester, 8);

    expect(find.byKey(const ValueKey('chat-menu')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-title-pill')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-pure-mode')), findsOneWidget);
  });

  testWidgets('Pure Mode hides empty-state suggestions and tips on new chat', (tester) async {
    await _pumpHome(tester, size: const Size(400, 800), session: null, pureMode: true);

    expect(find.byType(ModelChip), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-menu')), findsNothing);
    expect(find.byKey(const ValueKey('chat-title-pill')), findsNothing);
    final empty = tester.widget<ChatEmptyState>(find.byType(ChatEmptyState));
    expect(empty.suggestions, isEmpty);
    expect(empty.tips, isEmpty);
    expect(empty.options, isNull);
    expect(empty.workspace, isNull);
  });

  testWidgets('Pure Mode on wide tablet hides left rail and keeps pure header buttons', (tester) async {
    await _pumpHome(tester, size: const Size(1024, 800), session: 's1', pureMode: true);

    expect(find.byKey(const ValueKey('rail-menu')), findsNothing);
    expect(find.byKey(const ValueKey('persistent-sidebar')), findsNothing);
    expect(find.byType(ModelChip), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-new-chat')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-panel-key')), findsOneWidget);
  });

  testWidgets('drawer Pure Mode key toggles Pure Mode on and off', (tester) async {
    await _pumpHome(tester, size: const Size(400, 800), session: 's1', pureMode: true);

    expect(find.byKey(const ValueKey('chat-menu')), findsNothing);
    // Swipe right from the left edge to pull open the sessions drawer while in Pure Mode.
    await tester.dragFrom(const Offset(1, 300), const Offset(320, 0));
    await pumpFrames(tester, 12);

    final drawerToggle = find.byKey(const ValueKey('drawer-pure-mode'));
    expect(drawerToggle, findsOneWidget);
    await tester.tap(drawerToggle);
    await pumpFrames(tester, 12);

    expect(find.byKey(const ValueKey('chat-menu')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-title-pill')), findsOneWidget);
  });

  test('SettingsController persists pureMode to SharedPreferences', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({'pure_mode': true});
    final container = ProviderContainer(
      overrides: [
        performanceChannelProvider.overrideWithValue(_StubPerfChannel()),
        providerKeyVaultProvider.overrideWithValue(_MemoryVault()),
      ],
    );
    addTearDown(container.dispose);

    final loaded = Completer<AppSettings>();
    final sub = container.listen(settingsProvider, (_, next) {
      if (next.loaded && !loaded.isCompleted) loaded.complete(next);
    }, fireImmediately: true);
    addTearDown(sub.close);

    final initial = await loaded.future.timeout(const Duration(seconds: 2));
    expect(initial.pureMode, isTrue);

    await container.read(settingsProvider.notifier).setPureMode(false);
    expect(container.read(settingsProvider).pureMode, isFalse);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('pure_mode'), isFalse);
  });
}
