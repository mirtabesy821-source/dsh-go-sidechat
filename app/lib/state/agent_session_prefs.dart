// Local-only pin and archive preferences for external agent conversations
// (Antigravity, Codex, Claude Code, ACP, etc.), persisted per host and backend
// in SharedPreferences so users can tidy external agent lists on any host.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'agent_backend_state.dart';
import 'hosts_state.dart';

@immutable
class AgentSessionPrefs {
  const AgentSessionPrefs({this.pinned = const {}, this.archived = const {}, this.loaded = false});

  final Set<String> pinned;
  final Set<String> archived;
  final bool loaded;

  bool isPinned(String id) => pinned.contains(id);
  bool isArchived(String id) => archived.contains(id);

  AgentSessionPrefs copyWith({Set<String>? pinned, Set<String>? archived, bool? loaded}) => AgentSessionPrefs(
    pinned: pinned ?? this.pinned,
    archived: archived ?? this.archived,
    loaded: loaded ?? this.loaded,
  );
}

class AgentSessionPrefsController extends Notifier<AgentSessionPrefs> {
  static const _prefix = 'agent_session_prefs_v1';
  static final _memory = <String, AgentSessionPrefs>{};

  String? _scopeKey;

  @override
  AgentSessionPrefs build() {
    final host = ref.watch(activeHostProvider);
    final backend = ref.watch(activeAgentBackendProvider);
    if (backend == null) {
      _scopeKey = null;
      return const AgentSessionPrefs(loaded: true);
    }
    final key = _scopeKey = '$_prefix.${host.kind.name}.${host.id}.$backend';
    final cached = _memory[key];
    if (cached != null) return cached;
    unawaited(_load(key));
    return const AgentSessionPrefs();
  }

  Future<void> _load(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(key);
      if (!ref.mounted || _scopeKey != key) return;
      if (raw == null || raw.isEmpty) {
        final next = state.copyWith(loaded: true);
        _memory[key] = next;
        state = next;
        return;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        final next = state.copyWith(loaded: true);
        _memory[key] = next;
        state = next;
        return;
      }
      final loadedPinned = {
        for (final item in (decoded['pinned'] as List? ?? const []))
          if (item is String && item.isNotEmpty) item,
      };
      final loadedArchived = {
        for (final item in (decoded['archived'] as List? ?? const []))
          if (item is String && item.isNotEmpty) item,
      };
      // Merge any in-flight local edits made before disk load settled.
      final merged = AgentSessionPrefs(
        pinned: {...loadedPinned, ...state.pinned}..removeAll(state.archived),
        archived: {...loadedArchived, ...state.archived},
        loaded: true,
      );
      _memory[key] = merged;
      state = merged;
    } catch (_) {
      if (!ref.mounted || _scopeKey != key) return;
      state = state.copyWith(loaded: true);
    }
  }

  Future<void> _save(String key, AgentSessionPrefs next) async {
    _memory[key] = next;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        key,
        jsonEncode({
          'v': 1,
          'pinned': next.pinned.toList()..sort(),
          'archived': next.archived.toList()..sort(),
        }),
      );
    } catch (_) {
      // Keep in-memory state if preferences storage fails.
    }
  }

  Future<void> togglePin(String id) async {
    final key = _scopeKey;
    if (key == null || id.isEmpty) return;
    final pinned = {...state.pinned};
    if (!pinned.remove(id)) pinned.add(id);
    final next = state.copyWith(pinned: pinned, loaded: true);
    state = next;
    await _save(key, next);
  }

  Future<void> pinAll(Iterable<String> ids) async {
    final key = _scopeKey;
    if (key == null) return;
    final clean = ids.where((id) => id.isNotEmpty).toSet();
    if (clean.isEmpty) return;
    final next = state.copyWith(pinned: {...state.pinned, ...clean}, loaded: true);
    state = next;
    await _save(key, next);
  }

  Future<void> archive(Iterable<String> ids) async {
    final key = _scopeKey;
    if (key == null) return;
    final clean = ids.where((id) => id.isNotEmpty).toSet();
    if (clean.isEmpty) return;
    final next = state.copyWith(
      pinned: {...state.pinned}..removeAll(clean),
      archived: {...state.archived, ...clean},
      loaded: true,
    );
    state = next;
    await _save(key, next);
  }

  Future<void> unarchive(Iterable<String> ids) async {
    final key = _scopeKey;
    if (key == null) return;
    final clean = ids.where((id) => id.isNotEmpty).toSet();
    if (clean.isEmpty) return;
    final next = state.copyWith(
      archived: {...state.archived}..removeAll(clean),
      loaded: true,
    );
    state = next;
    await _save(key, next);
  }

  Future<void> unarchiveAll() async {
    final key = _scopeKey;
    if (key == null || state.archived.isEmpty) return;
    final next = state.copyWith(archived: const {}, loaded: true);
    state = next;
    await _save(key, next);
  }

  static void clearMemoryForTest() => _memory.clear();
}

final agentSessionPrefsProvider = NotifierProvider<AgentSessionPrefsController, AgentSessionPrefs>(
  AgentSessionPrefsController.new,
);

/// Multi-select state for the external agent drawer list (null = normal mode).
class AgentDrawerSelectionController extends Notifier<Set<String>?> {
  @override
  Set<String>? build() {
    ref.watch(activeHostProvider);
    ref.watch(activeAgentBackendProvider);
    return null;
  }

  void start(String id) => state = {id};

  void toggle(String id) {
    final current = state;
    if (current == null) return;
    final next = {...current};
    if (!next.remove(id)) next.add(id);
    state = next.isEmpty ? null : next;
  }

  void selectAll(Iterable<String> ids) {
    final set = ids.toSet();
    state = set.isEmpty ? null : set;
  }

  void end() {
    if (state != null) state = null;
  }
}

final agentDrawerSelectionProvider = NotifierProvider<AgentDrawerSelectionController, Set<String>?>(
  AgentDrawerSelectionController.new,
);
