// Persistent sidechat list and thread detail view embedded inside the existing
// 对话详情 right sidebar (and sheet/page on smaller windows).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/composer_quote.dart';
import '../../state/models_state.dart';
import '../../state/sidechat_context.dart';
import '../../state/sidechat_store.dart';
import '../chat/model_sheet.dart';
import '../chat/render/markdown_body.dart';
import '../chat/secret_mask.dart';
import '../chat/widgets/message_selection.dart';
import '../chat/widgets/quote_chip.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';

/// Shows either the saved sidechat list for [sessionId] or the active
/// thread/draft conversation where the user can read history and keep asking.
class SideChatSidebarView extends ConsumerWidget {
  const SideChatSidebarView({super.key, required this.sessionId});

  final String sessionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(sideChatProvider(sessionId));
    final controller = ref.read(sideChatProvider(sessionId).notifier);
    final active = state.activeThread;
    final draft = state.draft;

    if (active != null || draft != null) {
      return _SideChatThreadView(
        sessionId: sessionId,
        thread: active,
        draft: draft,
        state: state,
        controller: controller,
      );
    }

    return _SideChatListView(
      threads: state.threads,
      loaded: state.loaded,
      busyThreadId: state.busyThreadId,
      onOpen: (id) => controller.selectThread(id),
      onDelete: (thread) => _confirmDelete(context, controller, thread),
    );
  }

  Future<void> _confirmDelete(BuildContext context, SideChatController controller, SideChatThread thread) async {
    final l10n = context.l10n;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.sideChatDeleteTitle),
        content: Text(l10n.sideChatDeleteConfirm(thread.title)),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(l10n.commonCancel)),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.commonDelete),
          ),
        ],
      ),
    );
    if (ok == true) await controller.deleteThread(thread.id);
  }
}

class _SideChatListView extends StatelessWidget {
  const _SideChatListView({
    required this.threads,
    required this.loaded,
    required this.busyThreadId,
    required this.onOpen,
    required this.onDelete,
  });

  final List<SideChatThread> threads;
  final bool loaded;
  final String? busyThreadId;
  final ValueChanged<String> onOpen;
  final ValueChanged<SideChatThread> onDelete;

  @override
  Widget build(BuildContext context) {
    if (!loaded && threads.isEmpty) {
      return const Center(child: SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)));
    }
    final colors = DshColors.of(context);
    final theme = Theme.of(context);
    final l10n = context.l10n;
    if (threads.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(AppIcons.askAi, size: 28, color: colors.textTertiary),
              const SizedBox(height: 10),
              Text(
                l10n.sideChatListEmptyTitle,
                style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 6),
              Text(
                l10n.sideChatListEmptyHint,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary, height: 1.5),
              ),
            ],
          ),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 20),
      itemCount: threads.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final thread = threads[index];
        final isBusy = busyThreadId == thread.id;
        return Material(
          color: theme.colorScheme.onSurface.withValues(alpha: 0.045),
          borderRadius: BorderRadius.circular(AppShape.lg),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppShape.lg),
            onTap: () => onOpen(thread.id),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                thread.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall,
                              ),
                            ),
                            if (isBusy) ...[
                              const SizedBox(width: 6),
                              const SizedBox.square(
                                dimension: 12,
                                child: CircularProgressIndicator(strokeWidth: 1.8),
                              ),
                            ],
                          ],
                        ),
                        if (thread.context.selected.trim().isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            thread.context.selected.replaceAll(RegExp(r'\s+'), ' ').trim(),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant, height: 1.4),
                          ),
                        ],
                        const SizedBox(height: 6),
                        Text(
                          '${l10n.sideChatMessageCount(thread.messages.length)} · ${_formatTime(l10n, thread.updatedAt)}',
                          style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: l10n.commonDelete,
                    visualDensity: VisualDensity.compact,
                    onPressed: () => onDelete(thread),
                    icon: Icon(AppIcons.delete, size: 18, color: colors.textTertiary),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  static String _formatTime(L10n l10n, DateTime t) {
    final now = DateTime.now();
    final hh = t.hour.toString().padLeft(2, '0');
    final mm = t.minute.toString().padLeft(2, '0');
    final clock = '$hh:$mm';
    if (now.year == t.year && now.month == t.month && now.day == t.day) {
      return l10n.sideChatTodayAt(clock);
    }
    return l10n.sideChatDateAt(t.month, t.day, clock);
  }
}

class _SideChatThreadView extends ConsumerStatefulWidget {
  const _SideChatThreadView({
    required this.sessionId,
    required this.thread,
    required this.draft,
    required this.state,
    required this.controller,
  });

  final String sessionId;
  final SideChatThread? thread;
  final SideChatDraft? draft;
  final SideChatSessionState state;
  final SideChatController controller;

  @override
  ConsumerState<_SideChatThreadView> createState() => _SideChatThreadViewState();
}

class _SideChatThreadViewState extends ConsumerState<_SideChatThreadView> {
  final _input = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  final _listKey = GlobalKey();
  bool _contextExpanded = false;
  String? _quote;

  /// Key (`'m:<id>'`) of the newly sent user message whose top stays pinned at
  /// the top of the sidechat viewport while its reply grows; cleared on user
  /// scroll or switching threads.
  String? _followAnchorKey;
  bool _awaitingSentMessage = false;
  bool _pendingJumpToBottom = false;
  bool _scrollSyncScheduled = false;
  int _fingers = 0;
  Map<String, int> _rowIndex = const {};

  @override
  void initState() {
    super.initState();
    if (widget.thread != null && widget.thread!.messages.isNotEmpty) {
      _pendingJumpToBottom = true;
      _scheduleScrollSync();
    }
  }

  @override
  void didUpdateWidget(_SideChatThreadView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldThread = oldWidget.thread;
    final thread = widget.thread;
    final switched = oldThread?.id != thread?.id || (oldThread == null) != (thread == null);
    if (switched) {
      _quote = null;
      if (thread == null) {
        _followAnchorKey = null;
        _awaitingSentMessage = false;
        _pendingJumpToBottom = false;
      } else if (_awaitingSentMessage) {
        _awaitingSentMessage = false;
        _pendingJumpToBottom = false;
        final lastUser = _lastUserMessage(thread);
        _followAnchorKey = lastUser == null ? null : 'm:${lastUser.id}';
        if (_followAnchorKey != null) _scheduleScrollSync();
      } else {
        _followAnchorKey = null;
        _pendingJumpToBottom = thread.messages.isNotEmpty;
        if (_pendingJumpToBottom) _scheduleScrollSync();
      }
      return;
    }

    if (thread != null && _awaitingSentMessage) {
      final oldLastUser = oldThread == null ? null : _lastUserMessage(oldThread);
      final newLastUser = _lastUserMessage(thread);
      if (newLastUser != null && newLastUser.id != oldLastUser?.id) {
        _awaitingSentMessage = false;
        _followAnchorKey = 'm:${newLastUser.id}';
        _scheduleScrollSync();
        return;
      }
    }

    if (_followAnchorKey != null &&
        (oldWidget.state.streamingText != widget.state.streamingText ||
            oldWidget.state.sending != widget.state.sending ||
            oldWidget.state.checking != widget.state.checking ||
            oldThread?.messages.length != thread?.messages.length)) {
      _scheduleScrollSync();
    }
  }

  @override
  void dispose() {
    _input.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  static SideChatMessage? _lastUserMessage(SideChatThread thread) {
    for (var i = thread.messages.length - 1; i >= 0; i--) {
      if (thread.messages[i].role == SideChatRole.user) return thread.messages[i];
    }
    return null;
  }

  double? _anchorCap(String rowKey) {
    final index = _rowIndex[rowKey];
    if (index == null) return null;
    final sliver = _listKey.currentContext?.findRenderObject();
    if (sliver is! RenderSliverMultiBoxAdaptor) return null;
    RenderBox? child = sliver.firstChild;
    while (child != null) {
      final pd = child.parentData;
      if (pd is SliverMultiBoxAdaptorParentData && pd.index == index) {
        return pd.layoutOffset;
      }
      child = sliver.childAfter(child);
    }
    return null;
  }

  void _scheduleScrollSync() {
    if (_scrollSyncScheduled) return;
    _scrollSyncScheduled = true;
    var attempts = 0;
    void step(Duration _) {
      if (!mounted || !_scroll.hasClients) {
        _scrollSyncScheduled = false;
        return;
      }
      final p = _scroll.position;
      if (_fingers > 0 || p.isScrollingNotifier.value) {
        _scrollSyncScheduled = false;
        return;
      }
      if (_pendingJumpToBottom) {
        if ((p.maxScrollExtent - p.pixels).abs() > 0.5) {
          p.jumpTo(p.maxScrollExtent);
          attempts++;
          if (attempts < 3) {
            WidgetsBinding.instance.addPostFrameCallback(step);
            return;
          }
        }
        _pendingJumpToBottom = false;
        _scrollSyncScheduled = false;
        return;
      }
      final anchorKey = _followAnchorKey;
      if (anchorKey == null) {
        _scrollSyncScheduled = false;
        return;
      }
      final cap = _anchorCap(anchorKey);
      final target = cap == null ? p.maxScrollExtent : cap.clamp(p.minScrollExtent, p.maxScrollExtent);
      if ((p.pixels - target).abs() > 0.5) p.jumpTo(target);
      attempts++;
      final nextCap = _anchorCap(anchorKey);
      final needsRetry =
          nextCap == null || (nextCap.clamp(p.minScrollExtent, p.maxScrollExtent) - _scroll.position.pixels).abs() > 0.5;
      if (attempts < 3 && needsRetry) {
        WidgetsBinding.instance.addPostFrameCallback(step);
      } else {
        _scrollSyncScheduled = false;
      }
    }

    WidgetsBinding.instance.addPostFrameCallback(step);
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is UserScrollNotification && notification.direction != ScrollDirection.idle) {
      _followAnchorKey = null;
      _pendingJumpToBottom = false;
    }
    return false;
  }

  void _quoteSnippet(String passage) {
    final normalized = normalizeQuote(passage);
    if (normalized.isEmpty) return;
    setState(() => _quote = normalized);
    _focus.requestFocus();
  }

  void _send() {
    final typed = _input.text.trim();
    final quote = _quote;
    if ((typed.isEmpty && quote == null) || !widget.controller.canAcceptSend) return;
    final sent = quote == null ? typed : withQuote(quote, typed);
    _input.clear();
    _awaitingSentMessage = true;
    _pendingJumpToBottom = false;
    _followAnchorKey = null;
    setState(() => _quote = null);
    unawaited(widget.controller.sendMessage(sent));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = DshColors.of(context);
    final l10n = context.l10n;
    final thread = widget.thread;
    final draft = widget.draft;
    final ctx = thread?.context ?? draft?.context;
    final state = widget.state;
    final anyBusy = state.checking || state.sending;
    final isBusy = thread != null && state.busyThreadId == thread.id && anyBusy;
    final otherBusy = anyBusy && !isBusy;
    final model =
        thread?.model ?? draft?.model ?? ref.read(currentModelCatalogProvider)?.defaultSelection;

    final rows = <({String key, Widget child})>[
      if (thread != null)
        for (final msg in thread.messages)
          (
            key: 'm:${msg.id}',
            child: msg.role == SideChatRole.user
                ? _UserBubble(text: msg.text, onQuote: _quoteSnippet)
                : _AssistantBubble(text: msg.text, error: msg.error, onQuote: _quoteSnippet),
          ),
      if (isBusy && state.streamingText.isNotEmpty)
        (key: 'streaming', child: _AssistantBubble(text: state.streamingText, live: true)),
      if (isBusy)
        (key: 'thinking', child: _ThinkingRow(label: state.checking ? l10n.sideChatStarting : l10n.sideChatThinking)),
    ];
    _rowIndex = {for (var i = 0; i < rows.length; i++) rows[i].key: i};

    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: keyboard),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 2, 10, 6),
            child: Row(
              children: [
                IconButton(
                  tooltip: l10n.commonBack,
                  visualDensity: VisualDensity.compact,
                  onPressed: () => widget.controller.selectThread(null),
                  icon: const Icon(AppIcons.back, size: 18),
                ),
                Expanded(
                  child: Text(
                    thread?.title ?? l10n.sideChatAsk,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                if (model != null)
                  ModelChip(
                    selection: model,
                    onSelected: (next) => unawaited(widget.controller.setModel(next)),
                  ),
              ],
            ),
          ),
          if (ctx != null && ctx.selected.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
              child: _ContextQuoteCard(
                text: ctx.selected,
                expanded: _contextExpanded,
                onToggle: () => setState(() => _contextExpanded = !_contextExpanded),
              ),
            ),
          if (otherBusy)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
              child: Text(
                l10n.sideChatAnotherRunning,
                style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
              ),
            ),
          if (state.error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: scheme.errorContainer.withValues(alpha: 0.7),
                  borderRadius: BorderRadius.circular(AppShape.md),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        state.error!,
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.onErrorContainer),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: widget.controller.dismissError,
                      icon: Icon(AppIcons.close, size: 16, color: scheme.onErrorContainer),
                    ),
                  ],
                ),
              ),
            ),
          Expanded(
            child: rows.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        l10n.sideChatEmptyHint,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary, height: 1.5),
                      ),
                    ),
                  )
                // Forward list with stable keys: streaming growth at the bottom
                // only extends maxScrollExtent and never shifts scrolled history.
                : Listener(
                    onPointerDown: (_) => _fingers++,
                    onPointerUp: (_) {
                      if (_fingers > 0) _fingers--;
                    },
                    onPointerCancel: (_) {
                      if (_fingers > 0) _fingers--;
                    },
                    child: NotificationListener<ScrollNotification>(
                      onNotification: _onScrollNotification,
                      child: CustomScrollView(
                        controller: _scroll,
                        slivers: [
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(14, 6, 14, 16),
                            sliver: SliverList(
                              key: _listKey,
                              delegate: SliverChildBuilderDelegate(
                                (context, index) {
                                  final row = rows[index];
                                  return KeyedSubtree(
                                    key: ValueKey<String>(row.key),
                                    child: Padding(
                                      padding: EdgeInsets.only(top: index == 0 ? 0 : 12),
                                      child: row.child,
                                    ),
                                  );
                                },
                                childCount: rows.length,
                                findChildIndexCallback: (key) =>
                                    key is ValueKey<String> ? _rowIndex[key.value] : null,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
          ),
          if (_quote != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 2),
              child: Align(
                alignment: Alignment.centerLeft,
                child: QuoteChip(quote: _quote!, onRemove: () => setState(() => _quote = null)),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: TextField(
                    controller: _input,
                    focusNode: _focus,
                    minLines: 1,
                    maxLines: 5,
                    keyboardType: TextInputType.multiline,
                    textInputAction: TextInputAction.newline,
                    onChanged: (_) => setState(() {}),
                    style: theme.textTheme.bodyMedium?.copyWith(height: 1.45),
                    decoration: InputDecoration(
                      hintText: thread == null ? l10n.sideChatInputHint : l10n.sideChatFollowUpHint,
                      isDense: true,
                      filled: true,
                      fillColor: scheme.onSurface.withValues(alpha: 0.06),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(18),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                if (isBusy || state.stopping)
                  IconButton.filled(
                    tooltip: l10n.commonStop,
                    onPressed: state.stopping ? null : () => unawaited(widget.controller.stop()),
                    icon: state.stopping
                        ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(AppIcons.stopGenerating, size: 20),
                  )
                else
                  IconButton.filled(
                    tooltip: l10n.commonSend,
                    onPressed: !anyBusy && (_input.text.trim().isNotEmpty || _quote != null) ? _send : null,
                    icon: const Icon(AppIcons.send, size: 20),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ContextQuoteCard extends StatelessWidget {
  const _ContextQuoteCard({required this.text, required this.expanded, required this.onToggle});

  final String text;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return Material(
      color: theme.colorScheme.onSurface.withValues(alpha: 0.05),
      borderRadius: BorderRadius.circular(AppShape.md),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppShape.md),
        onTap: onToggle,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 2.5,
                height: expanded ? 48 : 28,
                margin: const EdgeInsets.only(right: 8, top: 2),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Expanded(
                child: Text(
                  text.trim(),
                  maxLines: expanded ? 10 : 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant, height: 1.4),
                ),
              ),
              Icon(
                expanded ? AppIcons.collapse : AppIcons.expand,
                size: 16,
                color: colors.textTertiary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _UserBubble extends StatelessWidget {
  const _UserBubble({required this.text, this.onQuote});

  final String text;
  final ValueChanged<String>? onQuote;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (:quote, :body) = splitQuote(text);
    final shownBody = quote == null ? text : body;
    return Align(
      alignment: Alignment.centerRight,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 320),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: theme.colorScheme.primary.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(AppShape.lg),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (quote != null)
              Padding(
                padding: EdgeInsets.only(bottom: shownBody.isEmpty ? 0 : 6),
                child: BubbleQuote(maskSecrets(quote, mark: '•')),
              ),
            if (shownBody.isNotEmpty)
              MessageSelection(
                text: shownBody,
                onQuote: onQuote,
                child: Text(shownBody, style: theme.textTheme.bodyMedium?.copyWith(height: 1.45)),
              ),
          ],
        ),
      ),
    );
  }
}

class _AssistantBubble extends StatelessWidget {
  const _AssistantBubble({required this.text, this.error, this.onQuote, this.live = false});

  final String text;
  final String? error;
  final ValueChanged<String>? onQuote;
  final bool live;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (text.trim().isNotEmpty)
          MessageSelection(
            text: text,
            onQuote: onQuote,
            live: live,
            // Selection belongs to MessageSelection above; keeping MarkdownBody
            // non-selectable prevents a nested SelectionArea from shadowing the
            // quote toolbar and first-line ordering delegate.
            child: MarkdownBody(text: text, streaming: live, selectable: false),
          ),
        if (error != null && error!.trim().isNotEmpty) ...[
          if (text.trim().isNotEmpty) const SizedBox(height: 6),
          Text(
            error!,
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
          ),
        ],
      ],
    );
  }
}

class _ThinkingRow extends StatelessWidget {
  const _ThinkingRow({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = DshColors.of(context);
    return Row(
      children: [
        const SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 1.8)),
        const SizedBox(width: 8),
        Text(label, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: colors.textTertiary)),
      ],
    );
  }
}
