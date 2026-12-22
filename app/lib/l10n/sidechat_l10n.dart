// Wording for the temporary side chat. The canonical strings live in
// parts/sidechat_*.arb; this extension keeps the branch analyzable before the
// generated L10n files are refreshed by tool/l10n_merge.py. Once generated,
// the instance getters shadow these declarations and this file can be removed.

import 'l10n.dart';

extension SideChatL10n on L10n {
  bool get _sideChatZh => AppLocale.current.languageCode == 'zh';

  String get sideChatAsk => _sideChatZh ? '追问这段' : 'Ask about this';

  String get sideChatTemporary => _sideChatZh ? '临时会话 · 关闭即丢弃' : 'Temporary chat · discarded on close';

  String get sideChatContextLabel => _sideChatZh ? '选区上下文' : 'Selection context';

  String get sideChatContextAttached => _sideChatZh ? '已附带选区上下文' : 'Selection context attached';

  String get sideChatInputHint => _sideChatZh ? '就选中的内容提问…' : 'Ask about the selected passage…';

  String get sideChatHostUnsupported =>
      _sideChatZh ? '当前主机版本不支持临时追问，请升级主机端的 DSH Go/引擎' : 'This host version does not support temporary follow-ups. Update DSH Go/engine on the host.';

  String get sideChatUnavailable => _sideChatZh ? '无法连接到主机，请稍后再试' : 'Not connected to a host. Try again shortly.';

  String get sideChatStartFailed => _sideChatZh ? '无法开始临时追问' : 'Could not start the temporary chat';

  String get sideChatSendFailed => _sideChatZh ? '发送失败' : 'Failed to send';

  String get sideChatNotReady => _sideChatZh ? '临时会话尚未就绪，请稍后再试' : 'The temporary chat is not ready yet. Try again shortly.';

  String get sideChatEmptyHint =>
      _sideChatZh ? '在下方输入问题，只有这段内容和附带的选区上下文会用于这次临时追问。' : 'Type below. Only this conversation and the attached selection context are used for this temporary follow-up.';

  String get sideChatClosing => _sideChatZh ? '正在关闭临时会话…' : 'Closing temporary chat…';

  String get sideChatExpandContext => _sideChatZh ? '展开选区上下文' : 'Expand selection context';

  String get sideChatCollapseContext => _sideChatZh ? '收起选区上下文' : 'Collapse selection context';

  String get sideChatStarting => _sideChatZh ? '正在准备临时会话…' : 'Preparing temporary chat…';

  String get sideChatThinking => _sideChatZh ? '正在回应…' : 'Responding…';
}
