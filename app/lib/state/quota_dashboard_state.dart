// Unified quota & remaining-usage state for the left-rail ring and the
// four-provider dashboard panel (DeepSeek, Codex, Antigravity, Kimi).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'agent_backend_state.dart'
    show activeAgentBackendProvider, agentBackendsConnectionProvider, agentBackendsProvider, agentChatProvider;
import 'balance_state.dart';
import 'chat_state.dart';
import 'connection_state.dart';
import 'models_state.dart';
import 'provider_keys.dart';
import 'providers_state.dart';
import 'sessions_state.dart';

/// Health band derived from remaining percentage (`0..100`).
enum QuotaTone { healthy, warning, danger }

QuotaTone quotaToneForRemaining(double remainingPercent) {
  if (remainingPercent < 15) return QuotaTone.danger;
  if (remainingPercent < 40) return QuotaTone.warning;
  return QuotaTone.healthy;
}

/// Normalized quota window used across Codex, Antigravity, and Kimi.
@immutable
class QuotaWindow {
  const QuotaWindow({
    required this.id,
    required this.label,
    required this.remainingPercent,
    this.resetAt,
    this.windowSeconds,
  });

  final String id;
  final String label;

  /// Remaining percentage (`0..100`). Primary display metric.
  final double remainingPercent;

  /// Used percentage (`0..100`). Secondary display metric.
  double get usedPercent => (100.0 - remainingPercent).clamp(0.0, 100.0);

  final DateTime? resetAt;
  final int? windowSeconds;

  QuotaTone get tone => quotaToneForRemaining(remainingPercent);
}

enum CodexQuotaSource { subscription, liveAgent, cli }

@immutable
class CodexQuotaState {
  const CodexQuotaState({
    required this.status,
    this.windows = const [],
    this.plan,
    this.source,
    this.reason,
  });

  final HostQuotaStatus status;
  final List<QuotaWindow> windows;
  final String? plan;
  final CodexQuotaSource? source;
  final String? reason;

  double? get lowestRemainingPercent {
    double? best;
    for (final w in windows) {
      if (best == null || w.remainingPercent < best) best = w.remainingPercent;
    }
    return best;
  }
}

@immutable
class QuotaDashboardState {
  const QuotaDashboardState({
    this.loading = false,
    this.checkedAt,
    this.codex = const CodexQuotaState(status: HostQuotaStatus.notSignedIn),
    this.antigravity = const AntigravityQuota(status: HostQuotaStatus.notInstalled),
    this.kimi = const KimiQuota(status: HostQuotaStatus.notConfigured),
    this.hostSupportsAgentQuota = true,
  });

  final bool loading;
  final DateTime? checkedAt;
  final CodexQuotaState codex;
  final AntigravityQuota antigravity;
  final KimiQuota kimi;

  /// False when connected to an older remote host that does not expose `op: 'quota'`.
  final bool hostSupportsAgentQuota;

  QuotaDashboardState copyWith({
    bool? loading,
    DateTime? checkedAt,
    CodexQuotaState? codex,
    AntigravityQuota? antigravity,
    KimiQuota? kimi,
    bool? hostSupportsAgentQuota,
  }) => QuotaDashboardState(
    loading: loading ?? this.loading,
    checkedAt: checkedAt ?? this.checkedAt,
    codex: codex ?? this.codex,
    antigravity: antigravity ?? this.antigravity,
    kimi: kimi ?? this.kimi,
    hostSupportsAgentQuota: hostSupportsAgentQuota ?? this.hostSupportsAgentQuota,
  );
}

/// Injectable fetcher for unit & widget tests (avoids real sockets).
typedef HostQuotaFetcher = Future<HostQuotaSnapshot?> Function(HostConnection connection, {bool force});
typedef CodexQuotaFetcher = Future<SubscriptionUsage?> Function(HostConnection connection);
typedef KimiDirectFetcher = Future<KimiQuota?> Function(String url, String key, {required bool membership, String currency});

Future<HostQuotaSnapshot?> _defaultFetchHostQuota(HostConnection connection, {bool force = false}) async {
  if (!connection.client.canReachAgentBackends) return null;
  final channel = connection.client.openAgentChannel();
  try {
    return await channel.quota(force: force).timeout(const Duration(seconds: 12));
  } on DshRemoteException catch (error) {
    if (error.code == 'agent-backends/unknown-op' || error.code == 'agent-backends/unsupported') {
      return null;
    }
    rethrow;
  } finally {
    unawaited(channel.dispose());
  }
}

Future<SubscriptionUsage?> _defaultFetchCodexQuota(HostConnection connection) async {
  try {
    return await connection.client.subscriptionUsage(Subscription.chatgpt);
  } on DshRemoteException {
    return null;
  }
}

/// Parses a Kimi Code `/coding/v1/usages` or Moonshot `/v1/users/me/balance` response.
KimiQuota? parseDirectKimiResponse(
  int statusCode,
  String body, {
  required bool membership,
  String currency = 'CNY',
}) {
  if (statusCode == 401 || statusCode == 403) {
    return const KimiQuota(status: HostQuotaStatus.unavailable, reason: 'auth_error');
  }
  if (statusCode < 200 || statusCode >= 300) return null;
  final Object? decoded;
  try {
    decoded = jsonDecode(body);
  } catch (_) {
    return null;
  }
  if (decoded is! Map<String, Object?>) return null;
  if (!membership) {
    final data = decoded['data'];
    if (data is! Map<String, Object?>) return null;
    final available = (data['available_balance'] as num?)?.toDouble();
    if (available == null || !available.isFinite) return null;
    return KimiQuota(
      status: HostQuotaStatus.ok,
      kind: KimiQuotaKind.balance,
      currency: currency,
      available: available,
      cash: (data['cash_balance'] as num?)?.toDouble() ?? 0,
      voucher: (data['voucher_balance'] as num?)?.toDouble() ?? 0,
    );
  }
  final windows = <KimiQuotaWindow>[];
  final rawLimits = decoded['limits'];
  if (rawLimits is List) {
    for (final entry in rawLimits) {
      if (entry is! Map<String, Object?>) continue;
      final detail = entry['detail'] is Map<String, Object?> ? entry['detail']! as Map<String, Object?> : entry;
      final limit = _asNum(detail['limit']);
      final remaining = _asNum(detail['remaining']) ?? (_asNum(detail['used']) == null || limit == null ? null : limit - _asNum(detail['used'])!);
      if (limit == null || limit <= 0 || remaining == null) continue;
      final pct = ((remaining / limit) * 100).clamp(0.0, 100.0);
      final secs = _kimiWindowSeconds(entry['window']);
      final id = secs == 18000
          ? 'five_hour'
          : secs == 604800
          ? 'seven_day'
          : 'window_${secs ?? windows.length}';
      final reset = detail['resetTime'] ?? detail['reset_time'];
      windows.add(
        KimiQuotaWindow(
          id: id,
          remainingPercent: pct,
          usedPercent: (100.0 - pct).clamp(0.0, 100.0),
          windowSeconds: secs,
          resetAt: reset is String ? DateTime.tryParse(reset) : null,
        ),
      );
    }
  }
  final usage = decoded['usage'];
  if (usage is Map<String, Object?>) {
    final limit = _asNum(usage['limit']);
    final remaining = _asNum(usage['remaining']) ?? (_asNum(usage['used']) == null || limit == null ? null : limit - _asNum(usage['used'])!);
    if (limit != null && limit > 0 && remaining != null) {
      final pct = ((remaining / limit) * 100).clamp(0.0, 100.0);
      final reset = usage['resetTime'] ?? usage['reset_time'];
      windows.add(
        KimiQuotaWindow(
          id: 'pool',
          remainingPercent: pct,
          usedPercent: (100.0 - pct).clamp(0.0, 100.0),
          resetAt: reset is String ? DateTime.tryParse(reset) : null,
        ),
      );
    }
  }
  if (windows.isEmpty) return null;
  final rawLevel = ((decoded['user'] as Map?)?['membership'] as Map?)?['level'];
  final plan = switch (rawLevel) {
    'LEVEL_GO' => 'Go',
    'LEVEL_PLUS' => 'Plus',
    'LEVEL_PRO' => 'Pro',
    'LEVEL_ADVANCED' => 'Advanced',
    'LEVEL_MAX' => 'Max',
    'LEVEL_ULTRA' => 'Ultra',
    final String s when s.trim().isNotEmpty => s.trim().replaceFirst('LEVEL_', ''),
    _ => null,
  };
  return KimiQuota(status: HostQuotaStatus.ok, kind: KimiQuotaKind.membership, plan: plan, windows: windows);
}

double? _asNum(Object? v) => switch (v) {
  final num n when n.isFinite => n.toDouble(),
  final String s => double.tryParse(s),
  _ => null,
};

int? _kimiWindowSeconds(Object? w) {
  if (w is! Map<String, Object?>) return null;
  final d = _asNum(w['duration']);
  if (d == null || d <= 0) return null;
  final unit = (w['timeUnit'] ?? '').toString().toUpperCase();
  if (unit.contains('SECOND')) return d.round();
  if (unit.contains('MINUTE')) return (d * 60).round();
  if (unit.contains('HOUR')) return (d * 3600).round();
  if (unit.contains('DAY')) return (d * 86400).round();
  return null;
}

Future<KimiQuota?> _defaultFetchKimiDirect(
  String url,
  String key, {
  required bool membership,
  String currency = 'CNY',
}) async {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 8)
    ..idleTimeout = const Duration(seconds: 2);
  try {
    final request = await client.getUrl(Uri.parse(url));
    request.headers
      ..set(HttpHeaders.authorizationHeader, 'Bearer $key')
      ..set(HttpHeaders.acceptHeader, 'application/json');
    final response = await request.close().timeout(const Duration(seconds: 10));
    final body = await response.transform(utf8.decoder).join().timeout(const Duration(seconds: 10));
    return parseDirectKimiResponse(response.statusCode, body, membership: membership, currency: currency);
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

final hostQuotaFetcherProvider = Provider<HostQuotaFetcher>((ref) => _defaultFetchHostQuota);
final codexQuotaFetcherProvider = Provider<CodexQuotaFetcher>((ref) => _defaultFetchCodexQuota);
final kimiDirectFetcherProvider = Provider<KimiDirectFetcher>((ref) => _defaultFetchKimiDirect);

/// Maps a [SubscriptionUsage] for Codex into normalized remaining-percent windows.
CodexQuotaState codexStateFromSubscription(SubscriptionUsage? usage) {
  if (usage == null) return const CodexQuotaState(status: HostQuotaStatus.notSignedIn);
  switch (usage.status) {
    case SubscriptionUsageStatus.notSignedIn:
      return const CodexQuotaState(status: HostQuotaStatus.notSignedIn);
    case SubscriptionUsageStatus.unsupported:
      return const CodexQuotaState(status: HostQuotaStatus.unavailable, reason: 'unsupported');
    case SubscriptionUsageStatus.unavailable:
      return CodexQuotaState(status: HostQuotaStatus.unavailable, reason: usage.reason);
    case SubscriptionUsageStatus.ok:
      return CodexQuotaState(
        status: HostQuotaStatus.ok,
        plan: usage.plan,
        source: CodexQuotaSource.subscription,
        windows: [
          for (final w in usage.windows)
            QuotaWindow(
              id: w.id,
              label: w.id,
              remainingPercent: (100.0 - w.usedPercent).clamp(0.0, 100.0),
              resetAt: w.resetAt,
              windowSeconds: w.windowSeconds,
            ),
        ],
      );
  }
}

/// Maps live Codex agent [AgentRateWindow] snapshots into remaining-percent windows.
CodexQuotaState codexStateFromLiveAgent(List<AgentRateWindow> limits) {
  if (limits.isEmpty) return const CodexQuotaState(status: HostQuotaStatus.notSignedIn);
  return CodexQuotaState(
    status: HostQuotaStatus.ok,
    source: CodexQuotaSource.liveAgent,
    windows: [
      for (final w in limits)
        QuotaWindow(
          id: w.name,
          label: w.name,
          remainingPercent: (100.0 - w.utilization * 100.0).clamp(0.0, 100.0),
          resetAt: w.resetsAt,
        ),
    ],
  );
}

/// Maps the host's Codex CLI quota into normalized remaining-percent windows.
CodexQuotaState codexStateFromHostCli(HostCodexQuota quota) {
  if (quota.status != HostQuotaStatus.ok || quota.windows.isEmpty) {
    return CodexQuotaState(status: quota.status, plan: quota.plan, reason: quota.reason);
  }
  return CodexQuotaState(
    status: HostQuotaStatus.ok,
    plan: quota.plan,
    source: CodexQuotaSource.cli,
    windows: [
      for (final w in quota.windows)
        QuotaWindow(
          id: w.id,
          label: w.id,
          remainingPercent: w.remainingPercent,
          resetAt: w.resetAt,
          windowSeconds: w.windowSeconds,
        ),
    ],
  );
}

class QuotaDashboardController extends Notifier<QuotaDashboardState> {
  static const _throttle = Duration(minutes: 2);
  Future<void>? _inFlight;
  int _generation = 0;

  @override
  QuotaDashboardState build() {
    ref.watch(activeConnectionProvider);
    ref.watch(agentBackendsConnectionProvider);
    _generation++;
    _inFlight = null;
    // Live Codex agent rate limits are surfaced immediately whenever available.
    final liveLimits = ref.watch(
      agentChatProvider.select((v) => v.backendId == 'codex' ? v.transcript.rateLimits : const <AgentRateWindow>[]),
    );
    if (liveLimits.isNotEmpty) {
      return QuotaDashboardState(codex: codexStateFromLiveAgent(liveLimits));
    }
    return const QuotaDashboardState();
  }

  /// Refreshes DeepSeek, Codex, Antigravity, and Kimi quotas.
  /// Throttled to [_throttle] unless [force] is true.
  Future<void> refresh({bool force = false}) async {
    if (_inFlight != null && !force) return _inFlight;
    final checked = state.checkedAt;
    if (!force && checked != null && DateTime.now().difference(checked) < _throttle) return;
    final gen = _generation;
    state = state.copyWith(loading: true);

    final run = _fetchAll(gen, force: force);
    _inFlight = run;
    try {
      await run;
    } finally {
      if (identical(_inFlight, run)) _inFlight = null;
    }
  }

  Future<void> _fetchAll(int gen, {required bool force}) async {
    // DeepSeek balance refreshes through its own provider (deduplicated & throttled).
    unawaited(ref.read(balanceProvider.notifier).refresh());

    final activeConn = ref.read(activeConnectionProvider).value;
    final agentConn = ref.read(agentBackendsConnectionProvider);
    final fetchHost = ref.read(hostQuotaFetcherProvider);
    final fetchCodex = ref.read(codexQuotaFetcherProvider);

    HostQuotaSnapshot? hostSnap;
    var hostSupports = true;
    SubscriptionUsage? codexSub;

    await Future.wait([
      if (agentConn != null)
        fetchHost(agentConn, force: force).then((snap) {
          hostSnap = snap;
          if (snap == null) hostSupports = false;
        }).catchError((_) {}),
      if (activeConn != null)
        fetchCodex(activeConn).then((usage) {
          codexSub = usage;
        }).catchError((_) {}),
    ]);

    if (gen != _generation) return;

    // Fallback for Kimi if host didn't return Kimi data and local custom providers hold a Kimi key.
    var kimi = hostSnap?.kimi ?? const KimiQuota(status: HostQuotaStatus.notConfigured);
    if (kimi.status != HostQuotaStatus.ok) {
      final direct = await _tryLocalKimiFallback();
      if (gen != _generation) return;
      if (direct != null && direct.status == HostQuotaStatus.ok) {
        kimi = direct;
      }
    }

    // Prefer live Codex agent limits if subscription quota wasn't signed in.
    final liveLimits = ref.read(
      agentChatProvider.select((v) => v.backendId == 'codex' ? v.transcript.rateLimits : const <AgentRateWindow>[]),
    );
    var codex = codexStateFromSubscription(codexSub);
    if (codex.status != HostQuotaStatus.ok && liveLimits.isNotEmpty) {
      codex = codexStateFromLiveAgent(liveLimits);
    }
    // The Codex agent runs on the CLI's own login, so its quota is the one
    // that describes the account actually used, when read successfully.
    final cliCodex = hostSnap?.codex;
    if (cliCodex != null && cliCodex.status == HostQuotaStatus.ok && cliCodex.windows.isNotEmpty) {
      codex = codexStateFromHostCli(cliCodex);
    }

    state = state.copyWith(
      loading: false,
      checkedAt: DateTime.now(),
      codex: codex,
      antigravity: hostSnap?.antigravity ?? const AntigravityQuota(status: HostQuotaStatus.unavailable, reason: 'unsupported'),
      kimi: kimi,
      hostSupportsAgentQuota: hostSupports,
    );
  }

  Future<KimiQuota?> _tryLocalKimiFallback() async {
    try {
      final snapshot = ref.read(customProvidersProvider).value;
      if (snapshot == null || !snapshot.local) return null;
      final vault = await ref.read(providerKeyVaultProvider).readAll();
      final fetchKimi = ref.read(kimiDirectFetcherProvider);
      for (final p in snapshot.providers) {
        final lower = '${p.baseUrl} ${p.id} ${p.displayName}'.toLowerCase();
        final isKimiCode = lower.contains('kimi.com/coding') || lower.contains('kimi.ai/coding') || lower.contains('kimi-coding');
        final isMoonshot = lower.contains('moonshot.cn') || lower.contains('moonshot.ai') || lower.contains('moonshot');
        if (!isKimiCode && !isMoonshot) continue;
        final key = vault[p.keyRef]?.trim() ?? vault[p.id]?.trim();
        if (key == null || key.isEmpty) continue;
        if (isKimiCode) {
          final url = lower.contains('kimi.ai')
              ? 'https://api.kimi.ai/coding/v1/usages'
              : 'https://api.kimi.com/coding/v1/usages';
          final result = await fetchKimi(url, key, membership: true);
          if (result != null && result.status == HostQuotaStatus.ok) return result;
        } else {
          final isAi = lower.contains('moonshot.ai');
          final url = isAi
              ? 'https://api.moonshot.ai/v1/users/me/balance'
              : 'https://api.moonshot.cn/v1/users/me/balance';
          final result = await fetchKimi(url, key, membership: false, currency: isAi ? 'USD' : 'CNY');
          if (result != null && result.status == HostQuotaStatus.ok) return result;
        }
      }
    } catch (_) {}
    return null;
  }
}

final quotaDashboardProvider = NotifierProvider<QuotaDashboardController, QuotaDashboardState>(
  QuotaDashboardController.new,
);

/// Whether the detailed quota panel is open. The rail ring toggles it and
/// [QuotaIsland] renders the panel above the chat while it is true.
class QuotaPanelOpenController extends Notifier<bool> {
  @override
  bool build() => false;

  void open() => state = true;

  void close() => state = false;
}

final quotaPanelOpenProvider = NotifierProvider<QuotaPanelOpenController, bool>(QuotaPanelOpenController.new);

/// Which provider the compact quota ring represents for the active chat.
enum QuotaRingTarget { deepseek, codex, antigravity, kimi, none }

/// Maps the active agent backend (or DSH's model route) to a quota target.
QuotaRingTarget quotaRingTargetFor({required String? backendId, String? backendLabel, String? modelProvider}) {
  if (backendId == 'codex') return QuotaRingTarget.codex;
  if (backendId == 'acp:agy') return QuotaRingTarget.antigravity;
  if (backendId != null) {
    final id = backendId.toLowerCase();
    final label = (backendLabel ?? '').toLowerCase();
    if (id.contains('kimi') || label.contains('kimi')) return QuotaRingTarget.kimi;
    return QuotaRingTarget.none;
  }
  return (modelProvider ?? '').toLowerCase().startsWith('deepseek')
      ? QuotaRingTarget.deepseek
      : QuotaRingTarget.none;
}

final quotaRingTargetProvider = Provider<QuotaRingTarget>((ref) {
  final backendId = ref.watch(activeAgentBackendProvider);
  if (backendId != null) {
    String? label;
    if (backendId != 'codex' && backendId != 'acp:agy') {
      final backends = ref.watch(agentBackendsProvider).value?.backends ?? const <AgentBackendInfo>[];
      for (final backend in backends) {
        if (backend.id == backendId) {
          label = backend.label;
          break;
        }
      }
    }
    return quotaRingTargetFor(backendId: backendId, backendLabel: label);
  }
  final sessionId = ref.watch(currentSessionProvider);
  final catalogDefault = ref.watch(currentModelCatalogProvider)?.defaultSelection;
  final selection = sessionId == null
      ? (ref.watch(pendingModelProvider) ?? catalogDefault)
      : (ref.watch(chatProvider(sessionId).select((s) => s.model)) ?? catalogDefault);
  return quotaRingTargetFor(backendId: null, modelProvider: selection?.provider);
});
