import 'json.dart';

/// One Antigravity quota window (`5h` or `weekly`) inside a model group.
class AntigravityQuotaBucket {
  const AntigravityQuotaBucket({
    required this.id,
    required this.name,
    required this.window,
    required this.remainingPercent,
    required this.usedPercent,
    this.resetAt,
  });

  factory AntigravityQuotaBucket.fromJson(Object? raw) {
    final json = asMapOrEmpty(raw);
    final remaining = ((json['remainingPercent'] as num?)?.toDouble() ?? 0).clamp(0.0, 100.0);
    final used = ((json['usedPercent'] as num?)?.toDouble() ?? (100.0 - remaining)).clamp(0.0, 100.0);
    final resetStr = asString(json['resetAt']);
    return AntigravityQuotaBucket(
      id: asString(json['id']) ?? '',
      name: asString(json['name']) ?? '',
      window: asString(json['window']) ?? 'unknown',
      remainingPercent: remaining,
      usedPercent: used,
      resetAt: resetStr == null ? null : DateTime.tryParse(resetStr),
    );
  }

  final String id;
  final String name;

  /// `'5h'`, `'weekly'`, or `'unknown'`.
  final String window;
  final double remainingPercent;
  final double usedPercent;
  final DateTime? resetAt;
}

/// A model group reported by `agy usage --json` (e.g. `Gemini Models`, `Claude and GPT models`).
class AntigravityQuotaGroup {
  const AntigravityQuotaGroup({required this.name, required this.buckets});

  factory AntigravityQuotaGroup.fromJson(Object? raw) {
    final json = asMapOrEmpty(raw);
    return AntigravityQuotaGroup(
      name: asString(json['name']) ?? '',
      buckets: asListOrEmpty(json['buckets']).map(AntigravityQuotaBucket.fromJson).toList(growable: false),
    );
  }

  final String name;
  final List<AntigravityQuotaBucket> buckets;
}

enum HostQuotaStatus { ok, notInstalled, notConfigured, notSignedIn, unavailable }

HostQuotaStatus _parseQuotaStatus(String? raw) => switch (raw) {
  'ok' => HostQuotaStatus.ok,
  'not_installed' => HostQuotaStatus.notInstalled,
  'not_configured' => HostQuotaStatus.notConfigured,
  'not_signed_in' => HostQuotaStatus.notSignedIn,
  _ => HostQuotaStatus.unavailable,
};

/// Antigravity quota read on the host via `agy usage --json`.
class AntigravityQuota {
  const AntigravityQuota({required this.status, this.groups = const [], this.reason});

  factory AntigravityQuota.fromJson(Object? raw) {
    final json = asMapOrEmpty(raw);
    return AntigravityQuota(
      status: _parseQuotaStatus(asString(json['status'])),
      groups: asListOrEmpty(json['groups']).map(AntigravityQuotaGroup.fromJson).toList(growable: false),
      reason: asString(json['reason']),
    );
  }

  final HostQuotaStatus status;
  final List<AntigravityQuotaGroup> groups;
  final String? reason;

  /// Lowest remaining percentage across all reported windows, for summary display.
  double? get lowestRemainingPercent {
    double? best;
    for (final g in groups) {
      for (final b in g.buckets) {
        if (best == null || b.remainingPercent < best) best = b.remainingPercent;
      }
    }
    return best;
  }
}

/// One Kimi Code rolling or pool quota window.
class KimiQuotaWindow {
  const KimiQuotaWindow({
    required this.id,
    required this.remainingPercent,
    required this.usedPercent,
    this.windowSeconds,
    this.resetAt,
  });

  factory KimiQuotaWindow.fromJson(Object? raw) {
    final json = asMapOrEmpty(raw);
    final remaining = ((json['remainingPercent'] as num?)?.toDouble() ?? 0).clamp(0.0, 100.0);
    final used = ((json['usedPercent'] as num?)?.toDouble() ?? (100.0 - remaining)).clamp(0.0, 100.0);
    final resetStr = asString(json['resetAt']);
    return KimiQuotaWindow(
      id: asString(json['id']) ?? '',
      remainingPercent: remaining,
      usedPercent: used,
      windowSeconds: asInt(json['windowSeconds']),
      resetAt: resetStr == null ? null : DateTime.tryParse(resetStr),
    );
  }

  /// `'five_hour'`, `'seven_day'`, `'pool'`, etc.
  final String id;
  final double remainingPercent;
  final double usedPercent;
  final int? windowSeconds;
  final DateTime? resetAt;
}

enum KimiQuotaKind { membership, balance }

/// Kimi quota: either Kimi Code membership windows (`/coding/v1/usages`)
/// or Moonshot Open Platform balance (`/v1/users/me/balance`).
class KimiQuota {
  const KimiQuota({
    required this.status,
    this.kind,
    this.plan,
    this.windows = const [],
    this.currency,
    this.available,
    this.cash,
    this.voucher,
    this.reason,
  });

  factory KimiQuota.fromJson(Object? raw) {
    final json = asMapOrEmpty(raw);
    final kind = switch (asString(json['kind'])) {
      'membership' => KimiQuotaKind.membership,
      'balance' => KimiQuotaKind.balance,
      _ => null,
    };
    return KimiQuota(
      status: _parseQuotaStatus(asString(json['status'])),
      kind: kind,
      plan: asString(json['plan']),
      windows: asListOrEmpty(json['windows']).map(KimiQuotaWindow.fromJson).toList(growable: false),
      currency: asString(json['currency']),
      available: (json['available'] as num?)?.toDouble(),
      cash: (json['cash'] as num?)?.toDouble(),
      voucher: (json['voucher'] as num?)?.toDouble(),
      reason: asString(json['reason']),
    );
  }

  final HostQuotaStatus status;
  final KimiQuotaKind? kind;
  final String? plan;
  final List<KimiQuotaWindow> windows;
  final String? currency;
  final double? available;
  final double? cash;
  final double? voucher;
  final String? reason;

  String get currencySymbol => switch (currency) {
    'USD' => r'$',
    'CNY' || null => '¥',
    final code => '$code ',
  };

  double? get lowestRemainingPercent {
    double? best;
    for (final w in windows) {
      if (best == null || w.remainingPercent < best) best = w.remainingPercent;
    }
    return best;
  }
}

/// One window reported by a host-side CLI quota source.
class HostQuotaWindow {
  const HostQuotaWindow({
    required this.id,
    required this.remainingPercent,
    required this.usedPercent,
    this.windowSeconds,
    this.resetAt,
  });

  factory HostQuotaWindow.fromJson(Object? raw) {
    final json = asMapOrEmpty(raw);
    final remaining = ((json['remainingPercent'] as num?)?.toDouble() ?? 0).clamp(0.0, 100.0);
    final used = ((json['usedPercent'] as num?)?.toDouble() ?? (100.0 - remaining)).clamp(0.0, 100.0);
    final resetStr = asString(json['resetAt']);
    return HostQuotaWindow(
      id: asString(json['id']) ?? '',
      remainingPercent: remaining,
      usedPercent: used,
      windowSeconds: asInt(json['windowSeconds']),
      resetAt: resetStr == null ? null : DateTime.tryParse(resetStr),
    );
  }

  final String id;
  final double remainingPercent;
  final double usedPercent;
  final int? windowSeconds;
  final DateTime? resetAt;
}

/// Codex ChatGPT subscription quota read from the Codex CLI's own login.
class HostCodexQuota {
  const HostCodexQuota({required this.status, this.plan, this.windows = const [], this.reason});

  factory HostCodexQuota.fromJson(Object? raw) {
    final json = asMapOrEmpty(raw);
    return HostCodexQuota(
      status: _parseQuotaStatus(asString(json['status'])),
      plan: asString(json['plan']),
      windows: asListOrEmpty(json['windows']).map(HostQuotaWindow.fromJson).toList(growable: false),
      reason: asString(json['reason']),
    );
  }

  final HostQuotaStatus status;
  final String? plan;
  final List<HostQuotaWindow> windows;
  final String? reason;
}

/// Host-side quota snapshot returned by the agent channel's `quota` op.
class HostQuotaSnapshot {
  const HostQuotaSnapshot({
    required this.checkedAt,
    required this.antigravity,
    required this.kimi,
    this.codex,
  });

  factory HostQuotaSnapshot.fromJson(Object? raw) {
    final json = asMapOrEmpty(raw);
    final checkedStr = asString(json['checkedAt']);
    return HostQuotaSnapshot(
      checkedAt: (checkedStr == null ? null : DateTime.tryParse(checkedStr)) ?? DateTime.now(),
      antigravity: AntigravityQuota.fromJson(json['antigravity']),
      kimi: KimiQuota.fromJson(json['kimi']),
      codex: json['codex'] == null ? null : HostCodexQuota.fromJson(json['codex']),
    );
  }

  final DateTime checkedAt;
  final AntigravityQuota antigravity;
  final KimiQuota kimi;

  /// Null on hosts that predate the Codex CLI quota source.
  final HostCodexQuota? codex;
}
