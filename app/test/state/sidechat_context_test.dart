// The context a temporary 「追问这段」 chat is opened with: selected formulas
// stay LaTeX, the paragraph/neighbour formula locate best-effort, the whole
// answer and its original prompt travel along, budgets cut the middle, and
// credentials never travel unmasked.

import 'package:dsh_app/state/sidechat_context.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

const _secret = 'sk-4c1f0e7b9a2d4e6f8a1b3c5d7e9fa3f9';

UserChatItem _user(int seq, String text) => UserChatItem(
  seq: seq,
  time: DateTime(2026, 1, 1),
  text: text,
  images: const [],
  files: const [],
);

AssistantChatItem _assistant(int seq, String text, {String id = 'a2', String? rowKey = 'm1.1', bool streaming = false}) =>
    AssistantChatItem(id: id, text: text, reasoning: '', seq: seq, rowKey: rowKey, streaming: streaming);

SideChatSelection _pick(String selected, String message, {SideChatRole role = SideChatRole.assistant, bool streaming = false}) =>
    SideChatSelection(
      selectedText: selected,
      messageText: message,
      messageId: 'a2',
      seq: 2,
      rowKey: 'm1.1',
      role: role,
      streaming: streaming,
    );

void main() {
  test('selected formulas keep their LaTeX delimiters as sent', () {
    const message = r'''
设归一化条件为

$$
\int_{-\infty}^{\infty} |\psi(x)|^2\,dx = 1
$$

其中 $\psi$ 为波函数。''';
    const selected = r'归一化条件为' '\n\n' r'$$\int_{-\infty}^{\infty} |\psi(x)|^2\,dx = 1$$' '\n\n' r'其中 $\psi$ 为波函数。';
    final ctx = assembleSideChatContext(selection: _pick(selected, message), items: const []);
    expect(ctx.selected, selected);
    expect(ctx.answer, message.trim());
    expect(ctx.answerTruncated, isFalse);
    expect(ctx.question, isNull);
  });

  test('locates the paragraph and adjacent formula, not a farther paragraph', () {
    const message = r'''
第一段讲定义。

归一化条件为

$$
\int_{-\infty}^{\infty} |\psi(x)|^2\,dx = 1
$$

于是概率总和为一。

最后一段是无关内容。''';
    const selected = r'归一化条件为' '\n\n' r'$$\int_{-\infty}^{\infty} |\psi(x)|^2\,dx = 1$$';
    final ctx = assembleSideChatContext(selection: _pick(selected, message), items: const []);
    expect(ctx.paragraphFellBack, isFalse);
    expect(ctx.paragraph, contains('归一化条件为'));
    expect(ctx.paragraph, contains(r'\int_{-\infty}^{\infty}'));
    expect(ctx.paragraph, contains('于是概率总和为一。'));
    expect(ctx.paragraph, isNot(contains('最后一段是无关内容。')));
  });

  test('formula delimiters written differently still locate the block', () {
    const message = r'''
归一化条件为

\[
\int |\psi|^2\,dx = 1
\]

结论。''';
    const selected = r'归一化条件为' '\n\n' r'$$\int |\psi|^2\,dx = 1$$';
    final ctx = assembleSideChatContext(selection: _pick(selected, message), items: const []);
    expect(ctx.paragraphFellBack, isFalse);
    expect(ctx.paragraph, contains('归一化条件为'));
    expect(ctx.paragraph, contains('归一化条件为'));
    expect(ctx.paragraph, contains(r'\int |\psi|^2\,dx = 1'));
  });

  test('a selection with a lost bold marker still finds its paragraph by prose', () {
    const message = '开头一段。\n\n**归一化条件为**下面的公式给出概率。\n\n' + r'$$\int |\psi|^2 = 1$$' + '\n\n结尾。';
    const selected = '归一化条件为下面的公式给出概率。';
    final ctx = assembleSideChatContext(selection: _pick(selected, message), items: const []);
    expect(ctx.paragraphFellBack, isFalse);
    expect(ctx.paragraph, contains('归一化条件为'));
  });

  test('an unlocatable selection falls back to the whole current answer', () {
    const message = '第一段原文。\n\n第二段原文。';
    const selected = '完全不在原文里的渲染差异';
    final ctx = assembleSideChatContext(selection: _pick(selected, message), items: const []);
    expect(ctx.paragraphFellBack, isTrue);
    expect(ctx.paragraph, message);
    final prompt = buildSideChatPrompt(ctx, '为什么？');
    expect(prompt, contains('已回退为整条当前回答'));
  });

  test('the nearest preceding user prompt is the corresponding question', () {
    final items = <ChatItem>[
      _user(1, '第一个问题'),
      _assistant(2, '第一个回答', id: 'a2', rowKey: 'm1.1'),
      _user(3, '目标提问'),
      _assistant(4, '目标回答', id: 'a4', rowKey: 'm2.1'),
    ];
    final selection = const SideChatSelection(
      selectedText: '目标回答',
      messageText: '目标回答',
      messageId: 'a4',
      seq: 4,
      rowKey: 'm2.1',
    );
    final ctx = assembleSideChatContext(selection: selection, items: items);
    expect(ctx.question, '目标提问');
    final prompt = buildSideChatPrompt(ctx, '请解释这一步');
    expect(prompt, contains('【对应原提问】'));
    expect(prompt, contains('目标提问'));
    expect(prompt, contains('【当前完整回答】'));
    expect(prompt, contains('目标回答'));
    expect(prompt, contains('用户的问题：'));
    expect(prompt, contains('请解释这一步'));
  });

  test('a later assistant step in the same turn still gets the turn prompt', () {
    final items = <ChatItem>[
      _user(1, '同一个问题'),
      _assistant(2, '步骤一', id: 'a2', rowKey: 'm1.1'),
      _assistant(3, '步骤二', id: 'a3', rowKey: 'm1.2'),
    ];
    final selection = const SideChatSelection(
      selectedText: '步骤二',
      messageText: '步骤二',
      messageId: 'a3',
      seq: 3,
      rowKey: 'm1.2',
    );
    expect(assembleSideChatContext(selection: selection, items: items).question, '同一个问题');
  });

  test('long answers keep head and tail, mark the omission, and keep the selection', () {
    final middle = List.generate(4000, (i) => '中$i').join();
    final message = '开头标记' + middle + '结尾标记';
    final ctx = assembleSideChatContext(selection: _pick('开头标记', message), items: const [], answerBudget: 200);
    expect(ctx.answerTruncated, isTrue);
    expect(ctx.answer, startsWith('开头标记'));
    expect(ctx.answer, endsWith('结尾标记'));
    expect(ctx.answer, contains('中间省略'));
    expect(ctx.answer, isNot(contains('中2000')));
    expect(ctx.selected, '开头标记');
    final prompt = buildSideChatPrompt(ctx, '问');
    expect(prompt, contains('当前回答超过预算'));
    expect(prompt, contains('完整选中片段见【选中的片段】'));
  });

  test('credentials are masked in every section, including the prompt', () {
    final message = '我的密钥是 $_secret，归一化条件为 x=1。';
    final ctx = assembleSideChatContext(selection: _pick('归一化条件为 x=1。', message), items: [_user(1, '问题里有 $_secret'), _assistant(2, message)]);
    expect(ctx.answer, isNot(contains(_secret)));
    expect(ctx.answer, contains('*'));
    expect(ctx.question, isNotNull);
    expect(ctx.question!, isNot(contains(_secret)));
    expect(ctx.selected, isNot(contains(_secret)));
    final prompt = buildSideChatPrompt(ctx, '请解释');
    expect(prompt, isNot(contains(_secret)));
  });

  test('a user message selection is its own question and has no assistant answer section content', () {
    const message = '请用归一化条件推导。';
    final ctx = assembleSideChatContext(
      selection: _pick('归一化条件', message, role: SideChatRole.user),
      items: const [],
    );
    expect(ctx.fromUser, isTrue);
    expect(ctx.question, message);
    expect(ctx.answer, isEmpty);
    expect(ctx.paragraphFellBack, isFalse);
    expect(ctx.paragraph, contains('归一化条件'));
    final prompt = buildSideChatPrompt(ctx, '这里为什么要归一化？');
    expect(prompt, contains('选中的是用户消息，不是助手回答'));
    expect(prompt, contains('【对应原提问】'));
    expect(prompt, contains(message));
  });

  test('a streaming snapshot is marked as partial', () {
    final ctx = assembleSideChatContext(selection: _pick('正在写的', '正在写的内容', streaming: true), items: const []);
    expect(ctx.streaming, isTrue);
    final prompt = buildSideChatPrompt(ctx, '继续');
    expect(prompt, contains('仍在生成'));
    expect(prompt, contains('可能不完整'));
  });
}
