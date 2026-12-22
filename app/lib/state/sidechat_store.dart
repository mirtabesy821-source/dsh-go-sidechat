// Persistent per-conversation sidechat records stored locally on disk so
// selection follow-ups stay attached to their main conversation across panel
// switches and app restarts, without appearing in the main session list.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../l10n/l10n.dart';
import 'chat_error_text.dart';
import 'chat_state.dart';
import 'connection_state.dart';
import 'models_state.dart';
import 'sidechat_context.dart';
import 'sidechat_host.dart';

/// Which top-level view the existing right-hand details sidebar displays.
enum DetailPanelView { details, sideChat }

class DetailPanelViewController extends Notifier<DetailPanelView> {
  @override
  DetailPanelView build() => DetailPanelView.details;

  void select(DetailPanelView view) {
    if (state != view) state = view;
  }
}

final detailPanelViewProvider = NotifierProvider<DetailPanelViewController, DetailPanelView>(
  DetailPanelViewController.new,
);

@immutable
class SideChatMessage {
  const SideChatMessage({
    required this.id,
    required this.role,
    required this.text,
    required this.createdAt,
    this.error,
  });

  final String id;
  final SideChatRole role;
  final String text;
  final DateTime createdAt;
  final String? error;

  Map<String, Object?> toJson() => {
    'id': id,
    'role': role.name,
    'text': text,
    'createdAt': createdAt.toUtc().toIso8601String(),
    if (error != null) 'error': error,
  };

  factory SideChatMessage.fromJson(Map<String, Object?> json) => SideChatMessage(
    id: json['id'] as String? ?? '',
    role: json['role'] == SideChatRole.user.name ? SideChatRole.user : SideChatRole.assistant,
    text: json['text'] as String? ?? '',
    createdAt: DateTime.tryParse(json['createdAt'] as String? ?? '')?.toLocal() ?? DateTime.now(),
    error: json['error'] as String?,
  );
}

@immutable
class SideChatThread {
  const SideChatThread({
    required this.id,
    required this.mainSessionId,
    required this.context,
    required this.messages,
    required this.createdAt,
    required this.updatedAt,
    this.model,
    this.cwd,
    this.fallbackHostSessionId,
  });

  final String id;
  final String mainSessionId;
  final SideChatContext context;
  final List<SideChatMessage> messages;
  final DateTime createdAt;
  final DateTime updatedAt;
  final ModelSelection? model;
  final String? cwd;

  /// Host session id created via standard `session/create` when talking to an
  /// unpatched host without `ephemeral` support, reused across restarts.
  final String? fallbackHostSessionId;

  String get title {
    for (final m in messages) {
      if (m.role == SideChatRole.user && m.text.trim().isNotEmpty) {
        return _singleLine(m.text, 60);
      }
    }
    return _singleLine(context.selected, 60);
  }

  SideChatThread copyWith({
    List<SideChatMessage>? messages,
    DateTime? updatedAt,
    ModelSelection? model,
    bool clearModel = false,
    String? fallbackHostSessionId,
    bool clearFallbackHostSessionId = false,
  }) => SideChatThread(
    id: id,
    mainSessionId: mainSessionId,
    context: context,
    messages: messages ?? this.messages,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    model: clearModel ? null : (model ?? this.model),
    cwd: cwd,
    fallbackHostSessionId: clearFallbackHostSessionId
        ? null
        : (fallbackHostSessionId ?? this.fallbackHostSessionId),
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'mainSessionId': mainSessionId,
    'context': context.toJson(),
    'messages': [for (final m in messages) m.toJson()],
    'createdAt': createdAt.toUtc().toIso8601String(),
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    if (model != null) 'model': model!.toJson(),
    if (cwd != null) 'cwd': cwd,
    if (fallbackHostSessionId != null) 'fallbackHostSessionId': fallbackHostSessionId,
  };

  factory SideChatThread.fromJson(Map<String, Object?> json) {
    final rawContext = json['context'];
    final rawMessages = json['messages'];
    return SideChatThread(
      id: json['id'] as String? ?? '',
      mainSessionId: json['mainSessionId'] as String? ?? '',
      context: SideChatContext.fromJson(
        rawContext is Map ? rawContext.cast<String, Object?>() : const {},
      ),
      messages: rawMessages is List
          ? [
              for (final item in rawMessages)
                if (item is Map) SideChatMessage.fromJson(item.cast<String, Object?>()),
            ]
          : const [],
      createdAt: DateTime.tryParse(json['createdAt'] as String? ?? '')?.toLocal() ?? DateTime.now(),
      updatedAt: DateTime.tryParse(json['updatedAt'] as String? ?? '')?.toLocal() ?? DateTime.now(),
      model: ModelSelection.fromJson(json['model']),
      cwd: json['cwd'] as String?,
      fallbackHostSessionId: json['fallbackHostSessionId'] as String?,
    );
  }
}

@immutable
class SideChatDraft {
  const SideChatDraft({required this.context, this.model, this.cwd});

  final SideChatContext context;
  final ModelSelection? model;
  final String? cwd;

  SideChatDraft copyWith({ModelSelection? model}) =>
      SideChatDraft(context: context, model: model ?? this.model, cwd: cwd);
}

@immutable
class SideChatSessionState {
  const SideChatSessionState({
    this.loaded = false,
    this.threads = const [],
    this.activeThreadId,
    this.draft,
    this.busyThreadId,
    this.streamingText = '',
    this.sending = false,
    this.checking = false,
    this.stopping = false,
    this.error,
  });

  final bool loaded;
  final List<SideChatThread> threads;

  /// Null when showing the list (or a new [draft]); non-null when viewing a
  /// saved thread's full history and composer.
  final String? activeThreadId;

  /// Unsaved selection waiting for its first question.
  final SideChatDraft? draft;

  final String? busyThreadId;
  final String streamingText;
  final bool sending;
  final bool checking;
  final bool stopping;
  final String? error;

  SideChatThread? get activeThread {
    final id = activeThreadId;
    if (id == null) return null;
    for (final thread in threads) {
      if (thread.id == id) return thread;
    }
    return null;
  }

  SideChatSessionState copyWith({
    bool? loaded,
    List<SideChatThread>? threads,
    String? activeThreadId,
    bool clearActiveThread = false,
    SideChatDraft? draft,
    bool clearDraft = false,
    String? busyThreadId,
    bool clearBusyThread = false,
    String? streamingText,
    bool? sending,
    bool? checking,
    bool? stopping,
    String? error,
    bool clearError = false,
  }) => SideChatSessionState(
    loaded: loaded ?? this.loaded,
    threads: threads ?? this.threads,
    activeThreadId: clearActiveThread ? null : (activeThreadId ?? this.activeThreadId),
    draft: clearDraft ? null : (draft ?? this.draft),
    busyThreadId: clearBusyThread ? null : (busyThreadId ?? this.busyThreadId),
    streamingText: streamingText ?? this.streamingText,
    sending: sending ?? this.sending,
    checking: checking ?? this.checking,
    stopping: stopping ?? this.stopping,
    error: clearError ? null : (error ?? this.error),
  );
}

String _singleLine(String raw, int max) {
  final one = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (one.length <= max) return one;
  return '${one.substring(0, max)}…';
}

/// Atomic local JSON persistence keyed by `mainSessionId`.
class SideChatStore {
  SideChatStore({Future<Directory> Function()? rootDir}) : _rootDir = rootDir ?? _defaultRoot;

  final Future<Directory> Function() _rootDir;

  static Future<Directory> _defaultRoot() async {
    final support = await getApplicationSupportDirectory();
    return Directory('${support.path}/sidechat');
  }

  static String _fileNameFor(String mainSessionId) {
    final encoded = base64Url.encode(utf8.encode(mainSessionId)).replaceAll('=', '');
    return '$encoded.json';
  }

  Future<List<SideChatThread>> load(String mainSessionId) async {
    try {
      final dir = await _rootDir();
      final file = File('${dir.path}/${_fileNameFor(mainSessionId)}');
      if (!await file.exists()) return const [];
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return const [];
      final raw = decoded['threads'];
      if (raw is! List) return const [];
      final list = [
        for (final entry in raw)
          if (entry is Map) SideChatThread.fromJson(entry.cast<String, Object?>()),
      ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      return list;
    } catch (_) {
      return const [];
    }
  }

  Future<void> save(String mainSessionId, List<SideChatThread> threads) async {
    try {
      final dir = await _rootDir();
      if (!await dir.exists()) await dir.create(recursive: true);
      final target = File('${dir.path}/${_fileNameFor(mainSessionId)}');
      final tmp = File('${target.path}.tmp');
      final payload = jsonEncode({
        'version': 1,
        'mainSessionId': mainSessionId,
        'threads': [for (final t in threads) t.toJson()],
      });
      await tmp.writeAsString(payload, flush: true);
      await tmp.rename(target.path);
    } catch (_) {
      // Keep in-memory state if storage is unavailable.
    }
  }

  Future<Set<String>> loadHiddenSessions() async {
    try {
      final dir = await _rootDir();
      final file = File('${dir.path}/_hidden_sessions.json');
      if (!await file.exists()) return const {};
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return const {};
      final raw = decoded['sessionIds'];
      if (raw is! List) return const {};
      return {for (final item in raw) if (item is String && item.isNotEmpty) item};
    } catch (_) {
      return const {};
    }
  }

  Future<void> saveHiddenSessions(Set<String> ids) async {
    try {
      final dir = await _rootDir();
      if (!await dir.exists()) await dir.create(recursive: true);
      final target = File('${dir.path}/_hidden_sessions.json');
      final tmp = File('${target.path}.tmp');
      final payload = jsonEncode({'version': 1, 'sessionIds': ids.toList()..sort()});
      await tmp.writeAsString(payload, flush: true);
      await tmp.rename(target.path);
    } catch (_) {
      // Keep in-memory state if storage is unavailable.
    }
  }
}

final sideChatStoreProvider = Provider<SideChatStore>((ref) => SideChatStore());

/// Host session IDs created via standard `session/create` fallback on hosts
/// without `ephemeral` support, hidden from the main conversation drawer and
/// non-attention notifications.
class SideChatHiddenSessionsController extends Notifier<Set<String>> {
  late final SideChatStore _store;

  @override
  Set<String> build() {
    _store = ref.read(sideChatStoreProvider);
    unawaited(_load());
    return const {};
  }

  Future<void> _load() async {
    final loaded = await _store.loadHiddenSessions();
    if (!ref.mounted || loaded.isEmpty) return;
    final merged = {...state, ...loaded};
    if (merged.length != state.length) state = merged;
  }

  Future<void> hide(String sessionId) async {
    if (sessionId.isEmpty) return;
    if (!state.contains(sessionId)) {
      state = {...state, sessionId};
    }
    await _store.saveHiddenSessions(state);
  }
}

final sideChatHiddenSessionsProvider = NotifierProvider<SideChatHiddenSessionsController, Set<String>>(
  SideChatHiddenSessionsController.new,
);

final sideChatProvider = NotifierProvider.family<SideChatController, SideChatSessionState, String>(
  SideChatController.new,
);

class _LiveHost {
  _LiveHost({
    required this.client,
    required this.hostSessionId,
    required this.ephemeral,
    this.hasPriorPrompt = false,
  });

  final DshClient client;
  final String hostSessionId;
  final bool ephemeral;
  bool hasPriorPrompt;
  ModelSelection? appliedModel;
}

class SideChatController extends Notifier<SideChatSessionState> {
  SideChatController(this.mainSessionId);

  final String mainSessionId;

  late final SideChatStore _store;
  late Future<void> _loadFuture;
  final _hosts = <String, _LiveHost>{};
  final _subs = <String, ProviderSubscription<ChatState>>{};
  bool _sendLocked = false;
  int _counter = 0;

  @override
  SideChatSessionState build() {
    _store = ref.read(sideChatStoreProvider);
    _loadFuture = _load();
    ref.listen<AsyncValue<HostConnection?>>(activeConnectionProvider, (prev, next) {
      final prevClient = prev?.value?.client;
      final nextClient = next.value?.client;
      if (!identical(prevClient, nextClient)) _onConnectionChanged(nextClient);
    });
    ref.onDispose(_cleanupAll);
    return const SideChatSessionState();
  }

  void _onConnectionChanged(DshClient? nextClient) {
    final staleIds = [
      for (final entry in _hosts.entries)
        if (!identical(entry.value.client, nextClient)) entry.key,
    ];
    for (final id in staleIds) {
      _subs.remove(id)?.close();
      final live = _hosts.remove(id);
      if (live != null) unawaited(_disposeHostQuietly(live));
    }
    if (state.checking || state.sending || state.stopping) {
      final busy = state.busyThreadId;
      if (busy == null || staleIds.contains(busy) || nextClient == null) {
        state = state.copyWith(
          checking: false,
          sending: false,
          stopping: false,
          clearBusyThread: true,
          streamingText: '',
        );
      }
    }
  }

  Future<void> _load() async {
    final loaded = await _store.load(mainSessionId);
    if (!ref.mounted) return;
    // Merge if the user created a draft/thread before disk load finished.
    final seen = <String>{for (final t in state.threads) t.id};
    final merged = [
      ...state.threads,
      for (final t in loaded)
        if (seen.add(t.id)) t,
    ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    state = state.copyWith(loaded: true, threads: merged);
  }

  void _cleanupAll() {
    for (final sub in _subs.values) {
      sub.close();
    }
    _subs.clear();
    for (final live in _hosts.values) {
      unawaited(_disposeHostQuietly(live));
    }
    _hosts.clear();
  }

  Future<void> _disposeHostQuietly(_LiveHost live, {bool cancelStandard = false}) async {
    try {
      if (live.ephemeral) {
        await SideChatHost.disposeEphemeral(live.client, live.hostSessionId).timeout(const Duration(seconds: 4));
      } else if (cancelStandard) {
        await live.client.cancel(live.hostSessionId).timeout(const Duration(seconds: 4));
      }
    } catch (_) {
      // Best-effort cleanup when deleting a thread or shutting down.
    }
  }

  String _nextId(String prefix) {
    _counter += 1;
    return '${prefix}_${DateTime.now().microsecondsSinceEpoch}_$_counter';
  }

  void openDraft(SideChatContext context, {ModelSelection? initialModel, String? cwd}) {
    state = state.copyWith(
      clearActiveThread: true,
      draft: SideChatDraft(context: context, model: initialModel, cwd: cwd),
      clearError: true,
    );
  }

  void selectThread(String? threadId) {
    state = state.copyWith(
      activeThreadId: threadId,
      clearActiveThread: threadId == null,
      clearDraft: true,
      clearError: true,
    );
  }

  void dismissError() {
    if (state.error != null) state = state.copyWith(clearError: true);
  }

  Future<void> deleteThread(String threadId) async {
    await _loadFuture;
    if (!ref.mounted) return;
    _subs.remove(threadId)?.close();
    final wasBusy = state.busyThreadId == threadId;
    final live = _hosts.remove(threadId);
    if (live != null) {
      unawaited(_disposeHostQuietly(live, cancelStandard: wasBusy));
    }
    final nextThreads = [for (final t in state.threads) if (t.id != threadId) t];
    state = state.copyWith(
      threads: nextThreads,
      clearActiveThread: state.activeThreadId == threadId,
      clearBusyThread: wasBusy,
      streamingText: wasBusy ? '' : state.streamingText,
      checking: wasBusy ? false : state.checking,
      sending: wasBusy ? false : state.sending,
      stopping: wasBusy ? false : state.stopping,
      clearError: true,
    );
    await _store.save(mainSessionId, nextThreads);
  }

  Future<void> setModel(ModelSelection selection) async {
    final draft = state.draft;
    if (state.activeThreadId == null && draft != null) {
      state = state.copyWith(draft: draft.copyWith(model: selection), clearError: true);
      return;
    }
    final thread = state.activeThread;
    if (thread == null) return;
    final updated = thread.copyWith(model: selection);
    _replaceThread(updated);
    await _store.save(mainSessionId, state.threads);
    final live = _hosts[thread.id];
    if (live != null && live.appliedModel != selection) {
      // Keep the autoDispose ChatController alive across the async setModel call
      // if no streaming subscription is currently active for this thread.
      final tempSub = _subs.containsKey(thread.id) ? null : ref.listen<ChatState>(chatProvider(live.hostSessionId), (_, _) {});
      try {
        final ok = await ref.read(chatProvider(live.hostSessionId).notifier).setModel(selection);
        if (!ref.mounted) return;
        if (ok) {
          live.appliedModel = selection;
        } else {
          final failure = ref.read(chatProvider(live.hostSessionId)).error ?? appL10n.stateChatModelSwitchFailed;
          state = state.copyWith(error: failure);
        }
      } catch (e) {
        if (ref.mounted) {
          state = state.copyWith(error: chatErrorText(e, action: appL10n.stateChatModelSwitchFailed));
        }
      } finally {
        tempSub?.close();
      }
    }
  }

  void _replaceThread(SideChatThread updated) {
    final next = [
      updated,
      for (final t in state.threads)
        if (t.id != updated.id) t,
    ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    state = state.copyWith(threads: next);
  }

  /// True when a new message can be accepted synchronously right now.
  bool get canAcceptSend => !_sendLocked && !state.sending && !state.checking;

  /// Returns true if the message was accepted and queued for sending.
  Future<bool> sendMessage(String rawText) async {
    final typed = rawText.trim();
    if (typed.isEmpty || !canAcceptSend) return false;
    _sendLocked = true;
    try {
      await _loadFuture;
      if (!ref.mounted) return false;

      final now = DateTime.now();
      SideChatThread thread;
      final draft = state.draft;
      final isNew = state.activeThreadId == null && draft != null;
      if (isNew) {
        thread = SideChatThread(
          id: _nextId('sc'),
          mainSessionId: mainSessionId,
          context: draft.context,
          messages: [SideChatMessage(id: _nextId('m'), role: SideChatRole.user, text: typed, createdAt: now)],
          createdAt: now,
          updatedAt: now,
          model: draft.model,
          cwd: draft.cwd,
        );
        _replaceThread(thread);
        state = state.copyWith(activeThreadId: thread.id, clearDraft: true, clearError: true);
      } else {
        final current = state.activeThread;
        if (current == null) return false;
        thread = current.copyWith(
          messages: [
            ...current.messages,
            SideChatMessage(id: _nextId('m'), role: SideChatRole.user, text: typed, createdAt: now),
          ],
          updatedAt: now,
        );
        _replaceThread(thread);
        state = state.copyWith(clearError: true);
      }

      // Persist the user message immediately so it survives restarts even if the
      // request fails or is interrupted.
      await _store.save(mainSessionId, state.threads);
      if (!ref.mounted) return true;

      final conn = ref.read(activeConnectionProvider).value;
      final client = conn != null && conn.hasDsh ? conn.client : null;
      if (client == null) {
        state = state.copyWith(error: appL10n.sideChatUnavailable);
        return true;
      }

      state = state.copyWith(checking: true, busyThreadId: thread.id, streamingText: '');
      _LiveHost? live;
      try {
        live = await _ensureHost(client, thread);
        if (!ref.mounted || live == null) return true;

        var chat = ref.read(chatProvider(live.hostSessionId).notifier);
        chat.dismissError();
        var ready = await chat.waitForSync(isCurrent: () => ref.mounted && _hosts[thread.id] == live);
        if (!ref.mounted || _hosts[thread.id] != live) return true;

        // If a saved fallback session from an earlier app run is no longer
        // present on this host, transparently open a fresh fallback session
        // and send the full resume prompt.
        if (!ready && !live.ephemeral && live.hasPriorPrompt) {
          _subs.remove(thread.id)?.close();
          _hosts.remove(thread.id);
          thread = thread.copyWith(clearFallbackHostSessionId: true);
          _replaceThread(thread);
          await _store.save(mainSessionId, state.threads);
          if (!ref.mounted) return true;

          live = await _ensureHost(client, thread, forceFreshFallback: true);
          if (!ref.mounted || live == null) return true;
          chat = ref.read(chatProvider(live.hostSessionId).notifier);
          chat.dismissError();
          ready = await chat.waitForSync(isCurrent: () => ref.mounted && _hosts[thread.id] == live);
          if (!ref.mounted || _hosts[thread.id] != live) return true;
        }

        if (!ready) {
          final s = ref.read(chatProvider(live.hostSessionId));
          _subs.remove(thread.id)?.close();
          state = state.copyWith(
            checking: false,
            sending: false,
            clearBusyThread: true,
            error: s.error ?? s.notice ?? appL10n.sideChatNotReady,
          );
          return true;
        }

        // Compute prior messages excluding the user message we just appended.
        final prior = thread.messages.length > 1
            ? [
                for (final m in thread.messages.sublist(0, thread.messages.length - 1))
                  (role: m.role, text: m.text),
              ]
            : const <({SideChatRole role, String text})>[];

        final prompt = live.hasPriorPrompt
            ? typed
            : prior.isEmpty
            ? buildSideChatPrompt(thread.context, typed)
            : buildSideChatResumePrompt(thread.context, prior, typed);

        final beforeCount = ref.read(chatProvider(live.hostSessionId)).items.length;
        final beforeLastKey = ref.read(chatProvider(live.hostSessionId)).items.lastOrNull?.key;
        _watchTurn(thread.id, live.hostSessionId, beforeCount: beforeCount, beforeLastKey: beforeLastKey);

        state = state.copyWith(checking: false, sending: true);
        await client.prompt(live.hostSessionId, prompt, mode: PromptMode.queue);
        if (_hosts[thread.id] == live) live.hasPriorPrompt = true;
      } catch (e) {
        _subs.remove(thread.id)?.close();
        if (!ref.mounted) return true;
        state = state.copyWith(
          checking: false,
          sending: false,
          clearBusyThread: state.busyThreadId == thread.id,
          streamingText: '',
          error: chatErrorText(e, action: appL10n.sideChatSendFailed),
        );
      }
      return true;
    } finally {
      _sendLocked = false;
    }
  }

  Future<_LiveHost?> _ensureHost(
    DshClient client,
    SideChatThread thread, {
    bool forceFreshFallback = false,
  }) async {
    final existing = _hosts[thread.id];
    if (existing != null && identical(existing.client, client) && !forceFreshFallback) {
      // Re-attach a listener before waitForSync so an autoDispose ChatController
      // (disposed after 60s idle) cannot be collected during follow-up setup.
      _subs[thread.id] ??= ref.listen<ChatState>(chatProvider(existing.hostSessionId), (_, _) {});
      return existing;
    }
    if (existing != null) {
      _hosts.remove(thread.id);
      _subs.remove(thread.id)?.close();
      unawaited(_disposeHostQuietly(existing));
    }

    final supported = await SideChatHost.supportsEphemeralSessions(client);
    if (!ref.mounted) return null;

    String hostId;
    var hasPriorPrompt = false;
    if (supported) {
      final created = await SideChatHost.createEphemeral(client, cwd: thread.cwd);
      hostId = created.sessionId;
    } else {
      final savedFallback = !forceFreshFallback ? thread.fallbackHostSessionId : null;
      if (savedFallback != null && savedFallback.isNotEmpty) {
        hostId = savedFallback;
        hasPriorPrompt = thread.messages.length > 1;
        unawaited(ref.read(sideChatHiddenSessionsProvider.notifier).hide(hostId));
      } else {
        final created = await SideChatHost.createStandard(client, cwd: thread.cwd);
        hostId = created.sessionId;
        if (hostId.isNotEmpty) {
          // Hide synchronously before session/list emits so the fallback
          // session never flashes in the main conversation drawer.
          unawaited(ref.read(sideChatHiddenSessionsProvider.notifier).hide(hostId));
          final latest = state.threads.where((t) => t.id == thread.id).firstOrNull;
          if (latest != null) {
            _replaceThread(latest.copyWith(fallbackHostSessionId: hostId));
            await _store.save(mainSessionId, state.threads);
          }
        }
      }
    }

    if (!ref.mounted) return null;
    if (hostId.isEmpty) {
      state = state.copyWith(
        checking: false,
        sending: false,
        clearBusyThread: true,
        error: appL10n.sideChatStartFailed,
      );
      return null;
    }

    final live = _LiveHost(
      client: client,
      hostSessionId: hostId,
      ephemeral: supported,
      hasPriorPrompt: hasPriorPrompt,
    );
    _hosts[thread.id] = live;

    // Keep chatProvider alive across setModel, waitForSync, and prompt;
    // _watchTurn replaces this subscription with the streaming listener.
    _subs.remove(thread.id)?.close();
    _subs[thread.id] = ref.listen<ChatState>(chatProvider(hostId), (_, _) {});
    try {
      final model = thread.model ?? (supported ? ref.read(currentModelCatalogProvider)?.defaultSelection : null);
      if (model != null) {
        final ok = await ref.read(chatProvider(hostId).notifier).setModel(model);
        if (ok) live.appliedModel = model;
      }
    } catch (_) {
      // Keep the host's default model if selection fails here.
    }
    return live;
  }

  void _watchTurn(String threadId, String hostSessionId, {required int beforeCount, required String? beforeLastKey}) {
    _subs.remove(threadId)?.close();
    var seenRunning = false;
    var latestText = '';
    _subs[threadId] = ref.listen<ChatState>(chatProvider(hostSessionId), (_, next) {
      if (!ref.mounted) return;
      if (next.running) seenRunning = true;

      final assistantText = _extractNewAssistantText(next.items, beforeCount: beforeCount, beforeLastKey: beforeLastKey);
      if (assistantText.isNotEmpty) {
        latestText = assistantText;
        if (state.busyThreadId == threadId && state.streamingText != assistantText) {
          state = state.copyWith(streamingText: assistantText);
        }
      }

      final finished = !next.running && (seenRunning || assistantText.isNotEmpty || next.error != null);
      if (!finished) return;

      _subs.remove(threadId)?.close();
      unawaited(_commitAssistantMessage(threadId, latestText, error: next.error));
    });
  }

  String _extractNewAssistantText(List<ChatItem> items, {required int beforeCount, required String? beforeLastKey}) {
    final buf = <String>[];
    var start = items.length > beforeCount ? beforeCount : 0;
    if (beforeLastKey != null) {
      final idx = items.indexWhere((e) => e.key == beforeLastKey);
      if (idx >= 0) start = idx + 1;
    }
    for (var i = start; i < items.length; i++) {
      final item = items[i];
      if (item is AssistantChatItem && item.text.trim().isNotEmpty) {
        buf.add(item.text);
      }
    }
    return buf.join('\n\n').trim();
  }

  Future<void> _commitAssistantMessage(String threadId, String text, {String? error}) async {
    if (!ref.mounted) return;
    final current = state.threads.where((t) => t.id == threadId).firstOrNull;
    if (current != null && (text.isNotEmpty || error != null)) {
      final updated = current.copyWith(
        messages: [
          ...current.messages,
          SideChatMessage(
            id: _nextId('a'),
            role: SideChatRole.assistant,
            text: text,
            createdAt: DateTime.now(),
            error: error,
          ),
        ],
        updatedAt: DateTime.now(),
      );
      _replaceThread(updated);
      await _store.save(mainSessionId, state.threads);
    }
    if (!ref.mounted) return;
    state = state.copyWith(
      sending: false,
      stopping: false,
      clearBusyThread: state.busyThreadId == threadId,
      streamingText: '',
      error: error,
    );
  }

  Future<void> stop() async {
    final busyId = state.busyThreadId;
    if (busyId == null || state.stopping) return;
    final live = _hosts[busyId];
    if (live == null) return;
    state = state.copyWith(stopping: true, clearError: true);
    try {
      await live.client.cancel(live.hostSessionId);
    } catch (e) {
      if (ref.mounted) {
        state = state.copyWith(
          stopping: false,
          error: chatErrorText(e, action: appL10n.stateChatStopFailed),
        );
      }
    }
  }
}
