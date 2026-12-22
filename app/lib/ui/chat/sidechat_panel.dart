// A temporary, right-side follow-up chat about a selected passage. Its session
// is ephemeral: closing this route fences input on the host, cancels the turn
// and destroys the host-side session, then discards the local provider state.

import 'dart:async';
import 'dart:math' as math;

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../l10n/sidechat_l10n.dart';
import '../../state/chat_error_text.dart';
import '../../state/chat_state.dart';
import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import '../../state/models_state.dart';
import '../../state/sidechat_context.dart';
import '../../state/sidechat_host.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'model_sheet.dart';
import 'render/markdown_body.dart';
import 'widgets/message_selection.dart';

const _sideChatMaxWidth = 460.0;
const _sideChatWidthFraction = 0.92;
const _sideChatCloseTimeout = Duration(seconds: 4);

/// Opens a temporary right-side chat over the current screen, carrying the
/// selected passage and [sideChatContext] into its first prompt.
Future<void> openSideChat(
  BuildContext context, {
  required SideChatContext sideChatContext,
  ModelSelection? initialModel,
  String? cwd,
}) {
  return Navigator.of(context, rootNavigator: true).push<void>(
    PageRouteBuilder<void>(
      opaque: false,
      barrierDismissible: false,
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 240),
      reverseTransitionDuration: const Duration(milliseconds: 200),
      pageBuilder: (context, animation, secondaryAnimation) => _SideChatHost(
        sideChatContext: sideChatContext,
        initialModel: initialModel,
        cwd: cwd,
      ),
      transitionsBuilder: (context, animation, secondaryAnimation, child) {
        final slide = Tween<Offset>(begin: const Offset(1, 0), end: Offset.zero).animate(
          CurvedAnimation(parent: animation, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic),
        );
        return SlideTransition(position: slide, child: child);
      },
    ),
  );
}

class _SideChatHost extends ConsumerStatefulWidget {
  const _SideChatHost({required this.sideChatContext, this.initialModel, this.cwd});

  final SideChatContext sideChatContext;
  final ModelSelection? initialModel;
  final String? cwd;

  @override
  ConsumerState<_SideChatHost> createState() => _SideChatHostState();
}

class _SideChatHostState extends ConsumerState<_SideChatHost> {
  final _input = TextEditingController();
  final _focus = FocusNode();

  ProviderContainer? _container;
  DshClient? _client;
  HostRef? _openedHost;
  String? _tempId;
  ModelSelection? _model;

  bool _started = false;
  bool _closing = false;
  bool _checking = false;
  bool _creating = false;
  bool _sending = false;
  bool _stopping = false;
  bool _switchingModel = false;
  bool _contextExpanded = false;
  bool _firstPromptDelivered = false;
  String? _firstPrompt;
  String? _firstQuestion;
  String? _fatalError;
  String? _error;

  /// Host session ids already handed to the dispose call, so close + dispose
  /// cannot send two cleanups for the same temporary session.
  final _disposed = <String>{};

  @override
  void initState() {
    super.initState();
    _model = widget.initialModel;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_start());
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _container = ProviderScope.containerOf(context, listen: false);
  }

  @override
  void dispose() {
    final tempId = _tempId;
    final client = _client;
    final container = _container;
    if (tempId != null && client != null) unawaited(_disposeQuietly(client, tempId));
    if (tempId != null && container != null) {
      // Let the route's listeners unmount before invalidating the autoDispose
      // family element. Invalidating while this panel still watches would
      // rebuild ChatController and take its 60 s keepAlive again.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        container.invalidate(chatProvider(tempId));
      });
    }
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _disposeQuietly(DshClient client, String tempId) async {
    if (!_disposed.add(tempId)) return;
    try {
      await SideChatHost.disposeEphemeral(client, tempId).timeout(_sideChatCloseTimeout);
    } catch (_) {
      // The connection may already be gone; local disposal below still runs.
    }
  }

  Future<void> _start() async {
    if (_started) return;
    _started = true;
    final conn = ref.read(activeConnectionProvider).value;
    final client = conn != null && conn.hasDsh ? conn.client : null;
    if (client == null) {
      _fail(appL10n.sideChatUnavailable);
      return;
    }
    _client = client;
    _openedHost = ref.read(activeHostProvider);
    setState(() => _checking = true);
    try {
      final supported = await SideChatHost.supportsEphemeralSessions(client);
      if (!mounted || _closing) return;
      if (!supported) {
        _fail(appL10n.sideChatHostUnsupported);
        return;
      }
      setState(() {
        _checking = false;
        _creating = true;
      });
      final created = await SideChatHost.createEphemeral(client, cwd: widget.cwd);
      final tempId = created.sessionId;
      if (tempId.isEmpty) {
        _fail(appL10n.sideChatStartFailed);
        return;
      }
      if (!mounted || _closing || !identical(_client, client)) {
        unawaited(_disposeQuietly(client, tempId));
        return;
      }
      _tempId = tempId;
      setState(() {});
      // Let this build subscribe to chatProvider(tempId) before model
      // selection: a lone read of an autoDispose provider in an async gap can
      // be disposed at the end of the frame before the first watch.
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || _closing || _tempId != tempId) return;

      var model = widget.initialModel ?? ref.read(currentModelCatalogProvider)?.defaultSelection;
      if (model == null) {
        try {
          model = (await ref.read(modelCatalogProvider.future))?.defaultSelection;
        } catch (_) {
          // No authoritative catalog: keep the host's own default model.
        }
      }
      if (!mounted || _closing || _tempId != tempId) return;
      if (model != null) {
        final ok = await ref.read(chatProvider(tempId).notifier).setModel(model);
        if (!mounted || _closing || _tempId != tempId) return;
        if (ok) {
          _model = ref.read(chatProvider(tempId)).model ?? model;
        } else {
          _error = ref.read(chatProvider(tempId)).error ?? appL10n.stateChatModelSwitchFailed;
        }
      }
      if (!mounted || _closing) return;
      setState(() {
        _creating = false;
        _model ??= ref.read(chatProvider(tempId)).model;
      });
    } catch (e) {
      if (!mounted) return;
      final message = chatErrorText(e, action: appL10n.sideChatStartFailed);
      setState(() {
        _checking = false;
        _creating = false;
        if (_tempId == null) {
          _fatalError = message;
        } else {
          _error = message;
        }
      });
    }
  }

  void _fail(String message) {
    if (!mounted) return;
    setState(() {
      _checking = false;
      _creating = false;
      _fatalError = message;
    });
  }

  Future<void> _pickModel(ModelSelection selection) async {
    final tempId = _tempId;
    if (tempId == null || _closing || _switchingModel) return;
    setState(() {
      _error = null;
      _switchingModel = true;
    });
    try {
      final chat = ref.read(chatProvider(tempId).notifier);
      chat.dismissError();
      final ok = await chat.setModel(selection);
      if (!mounted) return;
      if (ok) {
        setState(() => _model = ref.read(chatProvider(tempId)).model ?? selection);
      } else {
        final failure = ref.read(chatProvider(tempId)).error;
        if (failure != null) setState(() => _error = failure);
      }
    } catch (e) {
      if (mounted) setState(() => _error = chatErrorText(e, action: appL10n.stateChatModelSwitchFailed));
    } finally {
      if (mounted) setState(() => _switchingModel = false);
    }
  }

  Future<void> _send() async {
    final client = _client;
    final tempId = _tempId;
    if (_closing || _sending || _creating || _fatalError != null || client == null || tempId == null) return;
    final typed = _input.text.trim();
    if (typed.isEmpty) return;

    final isFirst = !_firstPromptDelivered;
    final prompt = isFirst ? buildSideChatPrompt(widget.sideChatContext, typed) : typed;
    if (isFirst) {
      // Set before the RPC so a user echo racing the prompt response already
      // maps to the typed question, never to the context bundle.
      _firstPrompt = prompt;
      _firstQuestion = typed;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      final chat = ref.read(chatProvider(tempId).notifier);
      chat.dismissError();
      final ready = await chat.waitForSync(
        isCurrent: () => mounted && !_closing && _tempId == tempId && identical(_client, client),
      );
      if (!mounted || _closing || _tempId != tempId) return;
      if (!ready) {
        final state = ref.read(chatProvider(tempId));
        setState(() => _error = state.error ?? state.notice ?? appL10n.sideChatNotReady);
        return;
      }
      if (ref.read(chatProvider(tempId)).running) {
        setState(() => _error = appL10n.sideChatNotReady);
        return;
      }
      await client.prompt(tempId, prompt, mode: PromptMode.queue);
      if (!mounted) return;
      if (isFirst) _firstPromptDelivered = true;
      _input.clear();
    } catch (e) {
      if (mounted) setState(() => _error = chatErrorText(e, action: appL10n.sideChatSendFailed));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _stop() async {
    final client = _client;
    final tempId = _tempId;
    if (client == null || tempId == null || _closing || _stopping) return;
    setState(() {
      _stopping = true;
      _error = null;
    });
    try {
      await client.cancel(tempId);
    } catch (e) {
      if (mounted) setState(() => _error = chatErrorText(e, action: appL10n.stateChatStopFailed));
    } finally {
      if (mounted) setState(() => _stopping = false);
    }
  }

  Future<void> _close() async {
    if (_closing) return;
    setState(() => _closing = true);
    _focus.unfocus();
    final tempId = _tempId;
    final client = _client;
    if (tempId != null && client != null) await _disposeQuietly(client, tempId);
    if (!mounted) return;
    // Let PopScope rebuild with canPop true before the programmatic pop.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final tempId = _tempId;
    final chat = tempId == null ? null : ref.watch(chatProvider(tempId));
    ref.listen<HostRef>(activeHostProvider, (previous, next) {
      if (_client != null && _openedHost != next) unawaited(_close());
    });
    ref.listen<AsyncValue<HostConnection?>>(activeConnectionProvider, (previous, next) {
      if (_client == null) return;
      final conn = next.value;
      if (conn == null || !conn.hasDsh || !identical(conn.client, _client)) unawaited(_close());
    });

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final size = MediaQuery.sizeOf(context);
    final width = math.min(size.width * _sideChatWidthFraction, _sideChatMaxWidth);
    final scrim = DshSurfaces.of(context).scrim;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;

    return PopScope(
      canPop: _closing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_close());
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _closing ? null : () => unawaited(_close()),
              child: ColoredBox(color: scrim.withValues(alpha: scrim.a * 0.55)),
            ),
          ),
          Positioned(
            top: 0,
            bottom: 0,
            right: 0,
            width: width,
            child: Padding(
              padding: EdgeInsets.only(bottom: keyboard),
              child: GlassSurface(
                tier: GlassTier.sheet,
                blur: false,
                borderRadius: const BorderRadius.horizontal(left: Radius.circular(AppShape.xl)),
                child: Material(
                  type: MaterialType.transparency,
                  child: SafeArea(
                    left: false,
                    bottom: true,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _header(context, l10n, scheme, chat),
                        if (_contextExpanded || widget.sideChatContext.selected.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                            child: _ContextCard(
                              text: widget.sideChatContext.selected,
                              expanded: _contextExpanded,
                              onToggle: () => setState(() => _contextExpanded = !_contextExpanded),
                            ),
                          ),
                        if (_closing)
                          const LinearProgressIndicator(minHeight: 2)
                        else if (_switchingModel || _creating)
                          const LinearProgressIndicator(minHeight: 2),
                        Expanded(child: _body(context, l10n, scheme, chat)),
                        _footer(context, l10n, scheme, chat),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _header(BuildContext context, L10n l10n, ColorScheme scheme, ChatState? chat) {
    final model = _model ?? chat?.model ?? widget.initialModel;
    final canPick = _tempId != null && !_closing && !_creating && _fatalError == null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 6, 8),
      child: Row(
        children: [
          Icon(AppIcons.askAi, size: 20, color: scheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(l10n.sideChatAsk, style: Theme.of(context).textTheme.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
                Text(
                  l10n.sideChatTemporary,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(color: DshColors.of(context).textTertiary),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          if (canPick)
            ModelChip(selection: model, onSelected: _pickModel)
          else if (model != null)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Text(
                modelShortName(model, ref.read(currentModelCatalogProvider)),
                style: Theme.of(context).textTheme.labelMedium?.copyWith(color: DshColors.of(context).textTertiary),
              ),
            ),
          IconButton(
            tooltip: l10n.commonClose,
            onPressed: _closing ? null : () => unawaited(_close()),
            icon: const Icon(AppIcons.close, size: 20),
          ),
        ],
      ),
    );
  }

  Widget _body(BuildContext context, L10n l10n, ColorScheme scheme, ChatState? chat) {
    if (_fatalError != null && _tempId == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(AppIcons.warning, size: 28, color: DshColors.of(context).warning),
              const SizedBox(height: 10),
              Text(
                _fatalError!,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      );
    }
    if (chat == null || (_creating && _tempId != null)) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(height: 12),
              Text(
                l10n.sideChatStarting,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary),
              ),
            ],
          ),
        ),
      );
    }

    final rows = <Widget>[];
    var firstUser = true;
    for (final item in chat.items) {
      if (item is UserChatItem) {
        final isFirst = firstUser;
        firstUser = false;
        var text = item.text;
        if (isFirst && _firstPrompt != null && _firstQuestion != null) {
          if (text.trim() == _firstPrompt!.trim() || text.contains('【选中的片段】')) {
            text = _firstQuestion!;
          }
        }
        rows.add(_SideUserLine(text: text, contextAttached: isFirst && _firstPrompt != null && text == _firstQuestion));
      } else if (item is AssistantChatItem) {
        if (item.text.trim().isEmpty) continue;
        rows.add(_SideAssistantLine(item: item));
      }
    }
    if (chat.running || _sending) rows.add(_SideThinkingLine(label: l10n.sideChatThinking));

    final banner = _fatalError ?? _error ?? chat.error ?? chat.syncError ?? chat.notice;
    final empty = rows.isEmpty && !chat.running;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (banner != null) _ErrorBanner(text: banner),
        if (_closing)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Text(
              l10n.sideChatClosing,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(color: DshColors.of(context).textTertiary),
            ),
          ),
        Expanded(
          child: empty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      l10n.sideChatEmptyHint,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary, height: 1.5),
                    ),
                  ),
                )
              : ListView.builder(
                  reverse: true,
                  padding: const EdgeInsets.fromLTRB(14, 6, 14, 16),
                  itemCount: rows.length,
                  itemBuilder: (context, index) => Padding(
                    padding: EdgeInsets.only(top: index == rows.length - 1 ? 0 : 12),
                    child: rows[rows.length - 1 - index],
                  ),
                ),
        ),
      ],
    );
  }

  Widget _footer(BuildContext context, L10n l10n, ColorScheme scheme, ChatState? chat) {
    final canInput = _tempId != null && !_creating && !_checking && !_closing && _fatalError == null;
    final running = chat?.running ?? false;
    final canSend = canInput && !_sending && !running && _input.text.trim().isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: TextField(
              controller: _input,
              focusNode: _focus,
              enabled: canInput,
              minLines: 1,
              maxLines: 5,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              onChanged: (_) => setState(() {}),
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(height: 1.45),
              decoration: InputDecoration(
                hintText: l10n.sideChatInputHint,
                isDense: true,
                filled: true,
                fillColor: scheme.onSurface.withValues(alpha: 0.06),
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(18), borderSide: BorderSide.none),
              ),
            ),
          ),
          const SizedBox(width: 8),
          if (running || _stopping)
            IconButton.filled(
              tooltip: l10n.commonStop,
              onPressed: _stopping || _closing ? null : () => unawaited(_stop()),
              icon: _stopping
                  ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(AppIcons.stopGenerating, size: 20),
            )
          else
            IconButton.filled(
              tooltip: l10n.commonSend,
              onPressed: canSend ? () => unawaited(_send()) : null,
              icon: _sending
                  ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(AppIcons.send, size: 20),
            ),
        ],
      ),
    );
  }
}

class _ContextCard extends StatelessWidget {
  const _ContextCard({required this.text, required this.expanded, required this.onToggle});

  final String text;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final muted = DshColors.of(context).textTertiary;
    return Semantics(
      button: true,
      label: expanded ? l10n.sideChatCollapseContext : l10n.sideChatExpandContext,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onToggle,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          decoration: ShapeDecoration(
            color: scheme.onSurface.withValues(alpha: 0.05),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(AppIcons.quote, size: 15, color: muted),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      l10n.sideChatContextLabel,
                      style: theme.textTheme.labelSmall?.copyWith(color: muted, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      text,
                      maxLines: expanded ? null : 2,
                      overflow: expanded ? TextOverflow.visible : TextOverflow.ellipsis,
                      style: AppType.mono(size: 12, color: scheme.onSurfaceVariant, height: 1.45),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(expanded ? AppIcons.collapse : AppIcons.disclosure, size: 16, color: muted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final danger = DshColors.of(context).danger;
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 0, 14, 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: ShapeDecoration(
        color: danger.withValues(alpha: 0.1),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(AppIcons.warning, size: 16, color: danger),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(text, style: theme.textTheme.bodySmall?.copyWith(color: danger, height: 1.4)),
          ),
        ],
      ),
    );
  }
}

class _SideUserLine extends StatelessWidget {
  const _SideUserLine({required this.text, required this.contextAttached});

  final String text;
  final bool contextAttached;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final muted = DshColors.of(context).textTertiary;
    return Align(
      alignment: Alignment.centerRight,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (contextAttached)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(AppIcons.quote, size: 12, color: muted),
                  const SizedBox(width: 4),
                  Text(l10n.sideChatContextAttached, style: theme.textTheme.labelSmall?.copyWith(color: muted)),
                ],
              ),
            ),
          Container(
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.11),
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(16),
                topRight: Radius.circular(16),
                bottomLeft: Radius.circular(16),
                bottomRight: Radius.circular(4),
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: MessageSelection(
              text: text,
              child: Text(text, style: theme.textTheme.bodyMedium?.copyWith(height: 1.5)),
            ),
          ),
        ],
      ),
    );
  }
}

class _SideAssistantLine extends StatelessWidget {
  const _SideAssistantLine(this.item);

  final AssistantChatItem item;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: MessageSelection(
        text: item.text,
        live: item.streaming,
        child: MarkdownBody(
          text: item.text,
          streaming: item.streaming,
          selectable: false,
          replyTypography: true,
        ),
      ),
    );
  }
}

class _SideThinkingLine extends StatelessWidget {
  const _SideThinkingLine({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = DshColors.of(context).textTertiary;
    return Align(
      alignment: Alignment.centerLeft,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 1.8)),
          const SizedBox(width: 8),
          Text(label, style: theme.textTheme.bodySmall?.copyWith(color: muted)),
        ],
      ),
    );
  }
}
