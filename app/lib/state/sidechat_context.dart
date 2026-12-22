// The text a temporary 「追问这段」 chat is opened with, assembled from the
// main conversation without touching its composer or prompt.

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/foundation.dart' show immutable;

import '../diagnostics/secret_mask.dart' show maskSecrets;
import '../ui/chat/render/math_syntax.dart' show normalizeMath;

/// Longest full answer sent, in characters after masking. A longer answer keeps
/// its head and tail and says how much was omitted in the middle.
const int sideChatAnswerBudget = 24000;

/// Longest located paragraph / neighbouring-formula window.
const int sideChatParagraphBudget = 8000;

/// Which message the passage was selected from.
enum SideChatRole { assistant, user }

/// What a selection toolbar hands over: the selected text plus enough of its
/// message to find the surrounding paragraph and the original question.
@immutable
class SideChatSelection {
  const SideChatSelection({
    required this.selectedText,
    required this.messageText,
    required this.messageId,
    this.seq,
    this.rowKey,
    this.role = SideChatRole.assistant,
    this.streaming = false,
  });

  /// The selected rendered text; formulas carry TeX delimiters when
  /// delimited copy format is in use.
  final String selectedText;

  /// The message's original Markdown/plain text (not rendered text).
  final String messageText;

  /// The message's stable id while the selection was made.
  final String messageId;
  final int? seq;

  /// `m<turn>.<step>` for an assistant item when known.
  final String? rowKey;
  final SideChatRole role;

  /// The assistant message was still streaming when selected.
  final bool streaming;
}

/// The context sent with the first prompt of a temporary side chat. Every
/// string has already passed through maskSecrets.
@immutable
class SideChatContext {
  const SideChatContext({
    required this.selected,
    required this.paragraph,
    required this.answer,
    required this.question,
    required this.answerTruncated,
    required this.paragraphFellBack,
    required this.streaming,
    required this.fromUser,
  });

  final String selected;

  /// The located paragraph and its neighbouring blocks; when location failed
  /// this is the whole current answer (or the selected user message).
  final String paragraph;

  /// The whole current assistant answer, raw Markdown/LaTeX, within budget.
  /// Empty when the selection came from a user message.
  final String answer;
  final String? question;
  final bool answerTruncated;
  final bool paragraphFellBack;
  final bool streaming;
  final bool fromUser;

  Map<String, Object?> toJson() => {
    'selected': selected,
    'paragraph': paragraph,
    'answer': answer,
    if (question != null) 'question': question,
    'answerTruncated': answerTruncated,
    'paragraphFellBack': paragraphFellBack,
    'streaming': streaming,
    'fromUser': fromUser,
  };

  factory SideChatContext.fromJson(Map<String, Object?> json) => SideChatContext(
    selected: json['selected'] as String? ?? '',
    paragraph: json['paragraph'] as String? ?? '',
    answer: json['answer'] as String? ?? '',
    question: json['question'] as String?,
    answerTruncated: json['answerTruncated'] as bool? ?? false,
    paragraphFellBack: json['paragraphFellBack'] as bool? ?? false,
    streaming: json['streaming'] as bool? ?? false,
    fromUser: json['fromUser'] as bool? ?? false,
  );
}

/// The nearest user prompt before [selection]'s assistant message, in the
/// transcript's turn order. Assistant messages within one turn all resolve to
/// that turn's prompt.
String? originalQuestionFor(List<ChatItem> items, SideChatSelection selection) {
  final index = items.indexWhere((item) {
    if (item is! AssistantChatItem) return false;
    if (item.id == selection.messageId) return true;
    if (selection.rowKey != null && item.rowKey == selection.rowKey) return true;
    return selection.seq != null && item.seq == selection.seq;
  });
  if (index >= 0) {
    for (var i = index - 1; i >= 0; i--) {
      final item = items[i];
      if (item is UserChatItem) return item.text;
    }
  } else if (selection.seq case final seq?) {
    for (var i = items.length - 1; i >= 0; i--) {
      final item = items[i];
      if (item is UserChatItem && item.seq < seq) return item.text;
    }
  }
  return null;
}

/// Assembles the context from [selection] and the main conversation's [items].
/// Pure: the same inputs give the same [SideChatContext].
SideChatContext assembleSideChatContext({
  required SideChatSelection selection,
  required List<ChatItem> items,
  int answerBudget = sideChatAnswerBudget,
  int paragraphBudget = sideChatParagraphBudget,
}) {
  final fromUser = selection.role == SideChatRole.user;
  final rawMessage = selection.messageText;
  final rawQuestion = fromUser ? rawMessage : originalQuestionFor(items, selection);
  final maskedAnswer = fromUser ? '' : maskSecrets(rawMessage).trim();

  final answerClip = _clipMiddle(maskedAnswer, answerBudget);
  final located = locateSideChatParagraph(
    message: rawMessage,
    selected: selection.selectedText,
    budget: paragraphBudget,
  );
  final String paragraph;
  final bool paragraphFellBack;
  if (located == null) {
    paragraphFellBack = true;
    paragraph = fromUser ? _clipMiddle(maskSecrets(rawMessage).trim(), paragraphBudget).text : answerClip.text;
  } else {
    paragraphFellBack = false;
    paragraph = located;
  }

  return SideChatContext(
    selected: maskSecrets(selection.selectedText.trim()),
    paragraph: paragraph,
    answer: answerClip.text,
    question: rawQuestion == null || rawQuestion.trim().isEmpty ? null : maskSecrets(rawQuestion).trim(),
    answerTruncated: answerClip.truncated,
    paragraphFellBack: paragraphFellBack,
    streaming: !fromUser && selection.streaming,
    fromUser: fromUser,
  );
}

/// The first prompt sent to the temporary session: tagged sections and the
/// user's own question. Follow-up prompts are sent as typed.
String buildSideChatPrompt(SideChatContext context, String question) {
  final out = StringBuffer()
    ..writeln('这是用户的临时追问，只针对选中的片段解释，必要时引用给出的上下文。')
    ..writeln('这是纯解释对话，不要调用任何工具或修改文件，只根据给出的上下文回答。')
    ..writeln()
    ..writeln('【选中的片段】')
    ..writeln(context.selected)
    ..writeln()
    ..writeln('【所在段落/相邻公式】');
  if (context.paragraphFellBack) {
    out.writeln(context.fromUser ? '（未能可靠定位选区，已回退为整条用户消息。）' : '（未能可靠定位选区所在段落，已回退为整条当前回答。）');
  }
  out
    ..writeln(context.paragraph)
    ..writeln()
    ..writeln('【当前完整回答】');
  if (context.fromUser) {
    out.writeln('（选中的是用户消息，不是助手回答。）');
  } else {
    if (context.streaming) {
      out.writeln('（主对话中的这条回答仍在生成；以下为发起追问时的已生成部分，可能不完整。）');
    }
    if (context.answerTruncated) {
      out.writeln('（当前回答超过预算，已保留开头和结尾；标注为省略的部分未包含在下面。完整选中片段见【选中的片段】。）');
    }
    out.writeln(context.answer);
  }
  out
    ..writeln()
    ..writeln('【对应原提问】')
    ..writeln(context.question ?? '（未找到对应的原提问。）')
    ..writeln()
    ..writeln('用户的问题：')
    ..writeln(question.trim());
  return out.toString().trimRight();
}

/// Builds the prompt used when continuing a restored sidechat thread whose
/// previous host-side ephemeral session is no longer alive.
String buildSideChatResumePrompt(
  SideChatContext context,
  List<({SideChatRole role, String text})> history,
  String question,
) {
  if (history.isEmpty) return buildSideChatPrompt(context, question);
  final out = StringBuffer()
    ..writeln(buildSideChatPrompt(context, '').replaceFirst(RegExp(r'\n用户的问题：\s*$'), ''))
    ..writeln()
    ..writeln('【之前的追问记录】');
  for (final turn in history) {
    final speaker = turn.role == SideChatRole.user ? '用户' : '助手';
    out
      ..writeln('$speaker：')
      ..writeln(turn.text.trim())
      ..writeln();
  }
  out
    ..writeln('用户的新问题：')
    ..writeln(question.trim());
  return out.toString().trimRight();
}

/// The paragraph around [selected] in [message] and the blocks immediately
/// beside it, or null when the selection cannot be located reliably. All
/// search is best-effort: visible text has lost Markdown markers and formula
/// delimiters may have been rewritten by the renderer.
String? locateSideChatParagraph({
  required String message,
  required String selected,
  int budget = sideChatParagraphBudget,
}) {
  final needle = _searchText(selected);
  if (needle.isEmpty) return null;
  final blocks = _markdownBlocks(message);
  if (blocks.isEmpty) return null;

  final normalized = [for (final block in blocks) _searchText(block)];
  // A selection can span several blocks (a sentence and the display formula
  // under it). Collect every block the whole selection, or any of its prose
  // and formula candidates, matches; then take the smallest range covering
  // those hits and add one neighbouring block on each side.
  final hits = <int>{};
  for (var i = 0; i < normalized.length; i++) {
    if (normalized[i].contains(needle)) hits.add(i);
  }
  if (hits.isEmpty) {
    for (final candidate in _candidates(selected)) {
      for (var i = 0; i < normalized.length; i++) {
        if (normalized[i].contains(candidate)) hits.add(i);
      }
    }
  }
  if (hits.isEmpty) return null;

  var from = hits.reduce((a, b) => a < b ? a : b);
  var to = hits.reduce((a, b) => a > b ? a : b);
  if (from > 0) from -= 1;
  if (to + 1 < blocks.length) to += 1;
  final located = blocks.sublist(from, to + 1).join('\n\n');
  final masked = maskSecrets(located);
  if (masked.runes.length > budget) return null;
  return masked;
}

/// What Markdown looks like after the renderer stripped its markup and the
/// formula delimiters were normalised to the same form. Whitespace is removed
/// for comparison too: a display formula written across lines becomes the same
/// token as the newline-free copy the selection carries.
String _searchText(String input) {
  var text = normalizeMath(input);
  text = text.replaceAllMapped(RegExp(r'!?\[([^\]]*)\]\([^)]*\)'), (match) => match.group(1) ?? '');
  text = text.replaceAllMapped(
    RegExp(r'^[ \t]{0,3}(?:#{1,6}|>+|[-*+]|\d{1,9}[.)])[ \t]+', multiLine: true),
    (_) => '',
  );
  text = text.replaceAll('**', '').replaceAll('__', '').replaceAll('~~', '').replaceAll(String.fromCharCode(96), '');
  return text.replaceAll(RegExp(r'\s+'), '');
}

/// Whole selection first, then its prose runs and formulas, longest first: a
/// selection that lost a bold marker can still find its paragraph by a part
/// that survived verbatim.
List<String> _candidates(String selected) {
  final result = <String>[];
  final whole = _searchText(selected);
  if (whole.isNotEmpty) result.add(whole);
  const formula = r'\$\$[\s\S]*?\$\$|\$[^$\n]*?\$|\\\[[\s\S]*?\\\]|\\\([\s\S]*?\\\)';
  final pattern = RegExp(formula);
  for (final part in selected.split(pattern)) {
    final t = _searchText(part);
    if (t.runes.length >= 4) result.add(t);
  }
  for (final match in pattern.allMatches(selected)) {
    final t = _searchText(match.group(0)!);
    if (t.runes.length >= 6) result.add(t);
  }
  result.sort((a, b) => b.length.compareTo(a.length));
  final seen = <String>{};
  return [for (final value in result) if (seen.add(value)) value];
}

/// Markdown blocks with the blank lines and display-math boundaries kept:
/// fenced code, display math, and prose paragraphs.
List<String> _markdownBlocks(String source) {
  final lines = source.split('\n');
  final blocks = <String>[];
  final prose = <String>[];
  void flush() {
    if (prose.isEmpty) return;
    final text = prose.join('\n').trim();
    if (text.isNotEmpty) blocks.add(text);
    prose.clear();
  }

  var i = 0;
  while (i < lines.length) {
    final line = lines[i];
    final trimmed = line.trimLeft();
    final fence = _fenceAt(trimmed);
    if (fence != null) {
      flush();
      final buffer = <String>[line];
      i++;
      while (i < lines.length) {
        final current = lines[i];
        buffer.add(current);
        i++;
        final t = current.trimLeft();
        if (t.startsWith(fence[0] * fence.length)) break;
      }
      blocks.add(buffer.join('\n'));
      continue;
    }
    if (_isDisplayMathStart(trimmed)) {
      flush();
      final dollar = trimmed.startsWith('\$\$');
      final closer = dollar ? '\$\$' : r'\]';
      final buffer = <String>[line];
      final firstRest = trimmed.substring(2);
      i++;
      if (!firstRest.contains(closer)) {
        while (i < lines.length) {
          final current = lines[i];
          buffer.add(current);
          i++;
          if (current.contains(closer)) break;
        }
      }
      blocks.add(buffer.join('\n'));
      continue;
    }
    if (trimmed.isEmpty) {
      flush();
      i++;
      continue;
    }
    prose.add(line);
    i++;
  }
  flush();
  return blocks;
}

String? _fenceAt(String trimmed) {
  if (trimmed.isEmpty) return null;
  final rune = trimmed.codeUnitAt(0);
  if (rune != 0x7E && rune != 0x60) return null;
  var length = 0;
  while (length < trimmed.length && trimmed.codeUnitAt(length) == rune) {
    length++;
  }
  if (length < 3) return null;
  return String.fromCharCode(rune) * length;
}

bool _isDisplayMathStart(String trimmed) => trimmed.startsWith('\$\$') || trimmed.startsWith(r'\[');

({String text, bool truncated}) _clipMiddle(String text, int budget) {
  if (budget <= 0) return (text: '', truncated: text.isNotEmpty);
  final runes = text.runes.toList();
  if (runes.length <= budget) return (text: text, truncated: false);
  final head = budget * 2 ~/ 3;
  final tail = budget - head;
  final omitted = runes.length - head - tail;
  final clipped =
      '${String.fromCharCodes(runes.take(head))}\n…（中间省略 $omitted 字符）…\n${String.fromCharCodes(runes.skip(runes.length - tail))}';
  return (text: clipped, truncated: true);
}
