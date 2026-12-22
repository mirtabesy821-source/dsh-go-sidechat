import 'dart:async';
import 'dart:io';

import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/sidechat_context.dart';
import 'package:dsh_app/state/sidechat_store.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _SlowStore extends SideChatStore {
  _SlowStore(this.gate, {required super.rootDir});

  final Completer<void> gate;

  @override
  Future<List<SideChatThread>> load(String mainSessionId) async {
    await gate.future;
    return super.load(mainSessionId);
  }
}

SideChatContext _ctx(String selected) => SideChatContext(
  selected: selected,
  paragraph: 'p: $selected',
  answer: 'a: $selected',
  question: 'q',
  answerTruncated: false,
  paragraphFellBack: false,
  streaming: false,
  fromUser: false,
);

void main() {
  group('SideChatStore persistence', () {
    late Directory tempDir;
    late SideChatStore store;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('sidechat_store_test_');
      store = SideChatStore(rootDir: () async => tempDir);
    });

    tearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    SideChatThread makeThread({
      required String id,
      required String mainSessionId,
      required String selected,
      required List<SideChatMessage> messages,
      required DateTime updatedAt,
    }) {
      return SideChatThread(
        id: id,
        mainSessionId: mainSessionId,
        context: _ctx(selected),
        messages: messages,
        createdAt: updatedAt,
        updatedAt: updatedAt,
        model: const ModelSelection(provider: 'deepseek', model: 'deepseek-chat', reasoningEffort: 'high'),
        cwd: '/tmp/work',
      );
    }

    test('saves, reloads, sorts by updatedAt desc, and isolates per main session', () async {
      final t1 = DateTime(2026, 12, 22, 10, 0);
      final t2 = DateTime(2026, 12, 22, 10, 5);
      final first = makeThread(
        id: 'sc_1',
        mainSessionId: 'main/a:1',
        selected: r'$S_y = \pm \hbar/2$',
        updatedAt: t1,
        messages: [
          SideChatMessage(id: 'm1', role: SideChatRole.user, text: '为什么有两个本征值？', createdAt: t1),
          SideChatMessage(id: 'a1', role: SideChatRole.assistant, text: '因为是二维自旋空间。', createdAt: t1),
        ],
      );
      final second = makeThread(
        id: 'sc_2',
        mainSessionId: 'main/a:1',
        selected: '归一化的条件',
        updatedAt: t2,
        messages: [
          SideChatMessage(id: 'm2', role: SideChatRole.user, text: '怎么归一化？', createdAt: t2),
        ],
      );

      await store.save('main/a:1', [first, second]);
      await store.save('main/b:2', const []);

      final loadedA = await store.load('main/a:1');
      final loadedB = await store.load('main/b:2');

      expect(loadedA.map((t) => t.id), ['sc_2', 'sc_1']);
      expect(loadedA[1].context.selected, r'$S_y = \pm \hbar/2$');
      expect(loadedA[1].messages.length, 2);
      expect(loadedA[1].messages[1].text, '因为是二维自旋空间。');
      expect(loadedA[1].model?.provider, 'deepseek');
      expect(loadedA[1].model?.model, 'deepseek-chat');
      expect(loadedA[1].model?.reasoningEffort, 'high');
      expect(loadedB, isEmpty);
    });

    test('persists deletion of a single thread', () async {
      final now = DateTime(2026, 12, 22, 12, 0);
      final t1 = makeThread(id: 'sc_1', mainSessionId: 'main', selected: 'one', updatedAt: now, messages: const []);
      final t2 = makeThread(id: 'sc_2', mainSessionId: 'main', selected: 'two', updatedAt: now, messages: const []);
      await store.save('main', [t1, t2]);
      await store.save('main', [t2]);

      final loaded = await store.load('main');
      expect(loaded.map((t) => t.id), ['sc_2']);
    });

    test('persists fallbackHostSessionId and hidden fallback session IDs', () async {
      final now = DateTime(2026, 12, 22, 12, 0);
      final thread = makeThread(
        id: 'sc_fb',
        mainSessionId: 'main',
        selected: 'formula',
        updatedAt: now,
        messages: const [],
      ).copyWith(fallbackHostSessionId: 'remote-sess-42');
      await store.save('main', [thread]);

      final reloaded = await store.load('main');
      expect(reloaded.single.fallbackHostSessionId, 'remote-sess-42');

      final container = ProviderContainer(
        overrides: [sideChatStoreProvider.overrideWithValue(store)],
      );
      addTearDown(container.dispose);

      await container.read(sideChatHiddenSessionsProvider.notifier).hide('remote-sess-42');
      expect(container.read(sideChatHiddenSessionsProvider), contains('remote-sess-42'));
      expect(await store.loadHiddenSessions(), contains('remote-sess-42'));
    });
  });

  group('SideChatController guards', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('sidechat_ctrl_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    test('blocks concurrent sendMessage calls before initial disk load finishes', () async {
      final gate = Completer<void>();
      final container = ProviderContainer(
        overrides: [
          sideChatStoreProvider.overrideWithValue(_SlowStore(gate, rootDir: () async => tempDir)),
          activeConnectionProvider.overrideWithValue(const AsyncData(null)),
        ],
      );
      addTearDown(container.dispose);

      final sub = container.listen(sideChatProvider('main-1'), (_, _) {});
      addTearDown(sub.close);

      final ctrl = container.read(sideChatProvider('main-1').notifier);
      ctrl.openDraft(_ctx('passage'));

      final first = ctrl.sendMessage('hello');
      // Synchronous re-entry while _loadFuture is still pending must be rejected.
      expect(ctrl.canAcceptSend, isFalse);
      final second = await ctrl.sendMessage('hello again');
      expect(second, isFalse);

      gate.complete();
      expect(await first, isTrue);

      final state = container.read(sideChatProvider('main-1'));
      expect(state.threads.length, 1);
      expect(state.threads.single.messages.map((m) => m.text), ['hello']);
    });

    test('deleteThread removes only the target thread from state and disk', () async {
      final store = SideChatStore(rootDir: () async => tempDir);
      final now = DateTime(2026, 12, 22, 12, 0);
      await store.save('main-2', [
        SideChatThread(
          id: 't1',
          mainSessionId: 'main-2',
          context: _ctx('first'),
          messages: const [],
          createdAt: now,
          updatedAt: now,
        ),
        SideChatThread(
          id: 't2',
          mainSessionId: 'main-2',
          context: _ctx('second'),
          messages: const [],
          createdAt: now,
          updatedAt: now,
        ),
      ]);

      final container = ProviderContainer(
        overrides: [
          sideChatStoreProvider.overrideWithValue(store),
          activeConnectionProvider.overrideWithValue(const AsyncData(null)),
        ],
      );
      addTearDown(container.dispose);

      final sub = container.listen(sideChatProvider('main-2'), (_, _) {});
      addTearDown(sub.close);

      final ctrl = container.read(sideChatProvider('main-2').notifier);
      ctrl.selectThread('t1');
      await ctrl.deleteThread('t1');

      final state = container.read(sideChatProvider('main-2'));
      expect(state.activeThreadId, isNull);
      expect(state.threads.map((t) => t.id), ['t2']);
      expect((await store.load('main-2')).map((t) => t.id), ['t2']);
    });
  });

  test('buildSideChatResumePrompt includes prior conversation and new question', () {
    final prompt = buildSideChatResumePrompt(
      _ctx(r'$c_+ = \langle y+ | \psi \rangle$'),
      const [
        (role: SideChatRole.user, text: '第一步怎么来？'),
        (role: SideChatRole.assistant, text: '左乘本征左矢。'),
      ],
      '那归一化呢？',
    );
    expect(prompt, contains('【选中的片段】'));
    expect(prompt, contains('【之前的追问记录】'));
    expect(prompt, contains('第一步怎么来？'));
    expect(prompt, contains('左乘本征左矢。'));
    expect(prompt, contains('用户的新问题：'));
    expect(prompt, contains('那归一化呢？'));
  });
}
