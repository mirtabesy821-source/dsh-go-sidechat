// Quota dashboard: a theme-colored ring in the left rail shows the most
// constrained remaining quota; tapping it opens the full four-provider panel
// over the chat (DeepSeek, Codex, Antigravity, Kimi).

import 'dart:async';
import 'dart:math' as math;

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../feel/feel.dart';
import '../../../l10n/l10n.dart';
import '../../../state/agent_backends_scan_state.dart' show agentBackendsConnectionProvider;
import '../../../state/balance_state.dart';
import '../../../state/connection_state.dart' show activeConnectionProvider, HostConnection;
import '../../../state/quota_dashboard_state.dart';
import '../../../state/settings_state.dart';
import '../../shell/page_frame.dart' show GlassIconButton;
import '../../theme/app_icons.dart';
import '../../theme/theme.dart';
import '../balance_widgets.dart' show formatMoney, openTopUp;
import '../chat_header.dart' show ChatHeader;
import '../usage_sheet.dart' show UsageBar;

String _fmtPct(double value) {
  final clamped = value.clamp(0.0, 100.0);
  if (clamped > 0 && clamped < 1) return '<1%';
  return '${clamped.round()}%';
}

String _fmtMoneyShort(String symbol, double amount) {
  if (amount.abs() >= 100) return '$symbol${amount.toStringAsFixed(0)}';
  return '$symbol${amount.toStringAsFixed(1)}';
}

String _fmtMoneyCompact(String symbol, double amount) {
  final abs = amount.abs();
  if (abs >= 1000) {
    final thousands = amount / 1000;
    final digits = abs >= 10000 || (thousands - thousands.roundToDouble()).abs() < 0.05 ? 0 : 1;
    return '$symbol${thousands.toStringAsFixed(digits)}k';
  }
  if (abs >= 100) return '$symbol${amount.toStringAsFixed(0)}';
  return '$symbol${amount.toStringAsFixed(1)}';
}

String _fmtMoneyExact(String symbol, double amount) => '$symbol${amount.toStringAsFixed(2)}';

/// Compact countdown to [resetAt], e.g. `4天9小时` / `3小时12分` / `25分钟`.
String formatResetCountdown(L10n l10n, DateTime resetAt, {DateTime? now}) {
  final diff = resetAt.difference(now ?? DateTime.now());
  if (diff <= Duration.zero) return l10n.quotaResetIn('<1m');
  final zh = l10n.localeName.startsWith('zh');
  final days = diff.inDays;
  final hours = diff.inHours % 24;
  final mins = diff.inMinutes % 60;
  final String span;
  if (days > 0) {
    span = zh ? (hours > 0 ? '$days天$hours小时' : '$days天') : (hours > 0 ? '${days}d ${hours}h' : '${days}d');
  } else if (hours > 0) {
    span = zh ? (mins > 0 ? '$hours小时$mins分' : '$hours小时') : (mins > 0 ? '${hours}h ${mins}m' : '${hours}h');
  } else {
    final m = math.max(1, mins);
    span = zh ? '$m分钟' : '${m}m';
  }
  return l10n.quotaResetIn(span);
}

Color _toneColor(BuildContext context, QuotaTone tone) {
  final dsh = DshColors.of(context);
  return switch (tone) {
    QuotaTone.danger => dsh.danger,
    QuotaTone.warning => dsh.warning,
    QuotaTone.healthy => Theme.of(context).colorScheme.primary,
  };
}

/// The full quota panel, mounted over the chat and opened from the rail ring.
/// Hidden in Pure Mode so Pure Mode preserves its minimal chrome.
class QuotaIsland extends ConsumerStatefulWidget {
  const QuotaIsland({super.key});

  @override
  ConsumerState<QuotaIsland> createState() => _QuotaIslandState();
}

class _QuotaIslandState extends ConsumerState<QuotaIsland> {
  @override
  void initState() {
    super.initState();
    ref.listenManual<DshClient?>(
      activeConnectionProvider.select((value) => value.value?.client),
      (previous, next) {
        if (next != null && !identical(previous, next)) _refreshAfterReconnect();
      },
    );
    ref.listenManual<HostConnection?>(agentBackendsConnectionProvider, (previous, next) {
      if (next != null && !identical(previous, next)) _refreshAfterReconnect();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(ref.read(quotaDashboardProvider.notifier).refresh());
    });
  }

  /// The engine (or its agent backends) came back: the controller cleared its
  /// snapshot with the old connection, so fetch again instead of waiting for
  /// a manual refresh.
  void _refreshAfterReconnect() {
    Future.microtask(() {
      if (!mounted) return;
      unawaited(ref.read(quotaDashboardProvider.notifier).refresh(force: true));
    });
  }

  void _close() {
    if (!ref.read(quotaPanelOpenProvider)) return;
    Feel.tick();
    ref.read(quotaPanelOpenProvider.notifier).close();
  }

  void _refresh() {
    Feel.tick();
    unawaited(ref.read(quotaDashboardProvider.notifier).refresh(force: true));
  }

  @override
  Widget build(BuildContext context) {
    final pureMode = ref.watch(settingsProvider.select((s) => s.pureMode));
    final open = ref.watch(quotaPanelOpenProvider);
    if (pureMode || !open) return const SizedBox.shrink();

    final balance = ref.watch(balanceProvider);
    final quota = ref.watch(quotaDashboardProvider);
    final safeTop = MediaQuery.paddingOf(context).top;
    final barHeight = ChatHeader.barHeightOf(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final top = safeTop + barHeight + 2;
        final maxPanelW = math.min(420.0, math.max(260.0, constraints.maxWidth - 24));
        final maxPanelH = math.min(580.0, math.max(240.0, constraints.maxHeight - top - 24));

        return Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                key: const ValueKey('quota-island-scrim'),
                behavior: HitTestBehavior.opaque,
                onTap: _close,
                child: const ColoredBox(color: Colors.transparent),
              ),
            ),
            Positioned(
              top: top,
              left: 0,
              right: 0,
              child: Align(
                alignment: Alignment.topCenter,
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0.94, end: 1.0),
                  duration: AppMotion.of(context, AppMotion.emphasized),
                  curve: Curves.easeOutCubic,
                  builder: (context, scale, child) => Transform.scale(
                    scale: scale,
                    alignment: Alignment.topCenter,
                    child: child,
                  ),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: maxPanelW, maxHeight: maxPanelH),
                    child: _ExpandedIsland(
                      balance: balance,
                      quota: quota,
                      onRefresh: _refresh,
                      onClose: _close,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _IslandChip {
  const _IslandChip(this.label, this.tone);

  final String label;
  final QuotaTone tone;
}

List<_IslandChip> _buildIslandChips(BalanceState balance, QuotaDashboardState quota) {
  final chips = <_IslandChip>[];

  final ds = balance.balance;
  if (ds != null) {
    final tone = !ds.available
        ? QuotaTone.danger
        : balance.isLow
        ? QuotaTone.warning
        : QuotaTone.healthy;
    chips.add(_IslandChip('DS ${_fmtMoneyShort(ds.symbol, ds.total)}', tone));
  }

  if (quota.codex.status == HostQuotaStatus.ok) {
    final pct = quota.codex.lowestRemainingPercent;
    if (pct != null) {
      chips.add(_IslandChip('Codex ${_fmtPct(pct)}', quotaToneForRemaining(pct)));
    }
  }

  if (quota.antigravity.status == HostQuotaStatus.ok) {
    final pct = quota.antigravity.lowestRemainingPercent;
    if (pct != null) {
      chips.add(_IslandChip('AGY ${_fmtPct(pct)}', quotaToneForRemaining(pct)));
    }
  }

  if (quota.kimi.status == HostQuotaStatus.ok) {
    if (quota.kimi.kind == KimiQuotaKind.membership) {
      final pct = quota.kimi.lowestRemainingPercent;
      if (pct != null) {
        chips.add(_IslandChip('Kimi ${_fmtPct(pct)}', quotaToneForRemaining(pct)));
      }
    } else if (quota.kimi.kind == KimiQuotaKind.balance && quota.kimi.available != null) {
      final avail = quota.kimi.available!;
      final tone = avail <= 0
          ? QuotaTone.danger
          : avail < 5
          ? QuotaTone.warning
          : QuotaTone.healthy;
      chips.add(_IslandChip('Kimi ${_fmtMoneyShort(quota.kimi.currencySymbol, avail)}', tone));
    }
  }
  return chips;
}

/// Theme-colored ring in the left rail: the lowest remaining percentage across
/// quota providers, opening the full panel on tap.
class QuotaRailRing extends ConsumerWidget {
  const QuotaRailRing({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pureMode = ref.watch(settingsProvider.select((s) => s.pureMode));
    if (pureMode) return const SizedBox.shrink();

    final target = ref.watch(quotaRingTargetProvider);
    final balance = ref.watch(balanceProvider);
    final quota = ref.watch(quotaDashboardProvider);
    final metric = _ringMetricFor(target, balance, quota);
    final scheme = Theme.of(context).colorScheme;
    final ringColor = metric.fraction == null ? scheme.primary : _toneColor(context, metric.tone);
    final trackColor = scheme.outlineVariant.withValues(alpha: 0.35);
    final chips = _buildIslandChips(balance, quota);
    final l10n = context.l10n;
    final tooltip = chips.isEmpty
        ? l10n.quotaIslandTitle
        : '${l10n.quotaIslandTitle}\n${chips.map((chip) => chip.label).join('\n')}';

    return GlassIconButton(
      key: const ValueKey('quota-rail-ring'),
      icon: AppIcons.chart,
      tooltip: tooltip,
      onPressed: () {
        final open = ref.read(quotaPanelOpenProvider);
        if (open) {
          ref.read(quotaPanelOpenProvider.notifier).close();
          return;
        }
        Feel.tick();
        unawaited(ref.read(quotaDashboardProvider.notifier).refresh());
        ref.read(quotaPanelOpenProvider.notifier).open();
      },
      glyph: SizedBox.square(
        dimension: 34,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Positioned.fill(
              child: CustomPaint(
                painter: _QuotaRingPainter(
                  fraction: metric.fraction,
                  color: ringColor,
                  trackColor: trackColor,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(5),
              child: metric.text != null
                  ? FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        metric.text!,
                        maxLines: 1,
                        style: AppType.tabular(
                          TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, height: 1, color: scheme.onSurface),
                        ),
                      ),
                    )
                  : Icon(AppIcons.chart, size: 14, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuotaRingMetric {
  const _QuotaRingMetric({this.fraction, this.text, this.tone = QuotaTone.healthy});

  final double? fraction;
  final String? text;
  final QuotaTone tone;
}

_QuotaRingMetric _ringMetricFor(QuotaRingTarget target, BalanceState balance, QuotaDashboardState quota) {
  switch (target) {
    case QuotaRingTarget.deepseek:
      final ds = balance.balance;
      if (ds == null) return const _QuotaRingMetric();
      final tone = !ds.available
          ? QuotaTone.danger
          : balance.isLow
          ? QuotaTone.warning
          : QuotaTone.healthy;
      return _QuotaRingMetric(fraction: 1, text: _fmtMoneyCompact(ds.symbol, ds.total), tone: tone);
    case QuotaRingTarget.codex:
      final pct = quota.codex.status == HostQuotaStatus.ok ? quota.codex.lowestRemainingPercent : null;
      if (pct == null) return const _QuotaRingMetric();
      return _QuotaRingMetric(fraction: pct / 100, text: _fmtPct(pct), tone: quotaToneForRemaining(pct));
    case QuotaRingTarget.antigravity:
      final pct = quota.antigravity.status == HostQuotaStatus.ok
          ? quota.antigravity.lowestRemainingPercent
          : null;
      if (pct == null) return const _QuotaRingMetric();
      return _QuotaRingMetric(fraction: pct / 100, text: _fmtPct(pct), tone: quotaToneForRemaining(pct));
    case QuotaRingTarget.kimi:
      if (quota.kimi.status != HostQuotaStatus.ok) return const _QuotaRingMetric();
      if (quota.kimi.kind == KimiQuotaKind.membership) {
        final pct = quota.kimi.lowestRemainingPercent;
        if (pct == null) return const _QuotaRingMetric();
        return _QuotaRingMetric(fraction: pct / 100, text: _fmtPct(pct), tone: quotaToneForRemaining(pct));
      }
      if (quota.kimi.kind == KimiQuotaKind.balance && quota.kimi.available != null) {
        final available = quota.kimi.available!;
        final tone = available <= 0
            ? QuotaTone.danger
            : available < 5
            ? QuotaTone.warning
            : QuotaTone.healthy;
        return _QuotaRingMetric(
          fraction: 1,
          text: _fmtMoneyCompact(quota.kimi.currencySymbol, available),
          tone: tone,
        );
      }
      return const _QuotaRingMetric();
    case QuotaRingTarget.none:
      return const _QuotaRingMetric();
  }
}

class _QuotaRingPainter extends CustomPainter {
  const _QuotaRingPainter({required this.fraction, required this.color, required this.trackColor});

  final double? fraction;
  final Color color;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 3.0;
    final center = size.center(Offset.zero);
    final radius = (size.shortestSide - stroke) / 2;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(center, radius, paint..color = trackColor);
    final value = fraction?.clamp(0.0, 1.0) ?? 0.0;
    if (value <= 0) return;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi / 2,
      math.pi * 2 * value,
      false,
      paint..color = color,
    );
  }

  @override
  bool shouldRepaint(covariant _QuotaRingPainter oldDelegate) =>
      oldDelegate.fraction != fraction || oldDelegate.color != color || oldDelegate.trackColor != trackColor;
}

class _ExpandedIsland extends StatelessWidget {
  const _ExpandedIsland({
    required this.balance,
    required this.quota,
    required this.onRefresh,
    required this.onClose,
  });

  final BalanceState balance;
  final QuotaDashboardState quota;
  final VoidCallback onRefresh;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dsh = DshColors.of(context);
    final surfaces = DshSurfaces.of(context);
    final dark = theme.brightness == Brightness.dark;
    final panelColor = surfaces.sheet.fallbackFill.withValues(alpha: 1.0);
    final borderColor = dark
        ? Colors.white.withValues(alpha: 0.12)
        : scheme.outlineVariant.withValues(alpha: 0.55);

    return DecoratedBox(
      key: const ValueKey('quota-island-panel'),
      decoration: BoxDecoration(
        color: panelColor,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: borderColor, width: 0.8),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.44 : 0.14),
            blurRadius: 32,
            offset: const Offset(0, 12),
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.24 : 0.05),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Top drag-handle pill visual cue + header actions
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Center(
                  child: Container(
                    width: 34,
                    height: 3.5,
                    decoration: BoxDecoration(
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.25),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 8, 6),
                child: Row(
                  children: [
                    Text(
                      l10n.quotaIslandTitle,
                      style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                    ),
                    if (quota.loading) ...[
                      const SizedBox(width: 8),
                      SizedBox.square(
                        dimension: 12,
                        child: CircularProgressIndicator(strokeWidth: 1.8, color: scheme.primary),
                      ),
                    ],
                    const Spacer(),
                    IconButton(
                      key: const ValueKey('quota-island-refresh'),
                      tooltip: l10n.activityQuotaRefresh,
                      visualDensity: VisualDensity.compact,
                      onPressed: quota.loading ? null : onRefresh,
                      icon: Icon(AppIcons.refresh, size: 17, color: dsh.textTertiary),
                    ),
                    IconButton(
                      key: const ValueKey('quota-island-close'),
                      tooltip: l10n.commonClose,
                      visualDensity: VisualDensity.compact,
                      onPressed: onClose,
                      icon: Icon(AppIcons.close, size: 17, color: dsh.textTertiary),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, thickness: 0.5, color: scheme.outlineVariant.withValues(alpha: 0.5)),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _DeepSeekCard(balance: balance),
                      const SizedBox(height: 8),
                      _CodexCard(codex: quota.codex),
                      const SizedBox(height: 8),
                      _AntigravityCard(antigravity: quota.antigravity, hostSupported: quota.hostSupportsAgentQuota),
                      const SizedBox(height: 8),
                      _KimiCard(kimi: quota.kimi, hostSupported: quota.hostSupportsAgentQuota),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ProviderCardFrame extends StatelessWidget {
  const _ProviderCardFrame({
    super.key,
    required this.name,
    this.badge,
    this.trailing,
    required this.child,
  });

  final String name;
  final String? badge;
  final Widget? trailing;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 11, 14, 12),
      decoration: BoxDecoration(
        color: dark ? scheme.surfaceContainerHigh.withValues(alpha: 1.0) : const Color(0xFFFFFFFF),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: dark
              ? Colors.white.withValues(alpha: 0.08)
              : scheme.outlineVariant.withValues(alpha: 0.4),
          width: 0.6,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Text(name, style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600)),
              if (badge != null && badge!.isNotEmpty) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    badge!,
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontSize: 10.5,
                      color: scheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
              const Spacer(),
              ?trailing,
            ],
          ),
          const SizedBox(height: 8),
          child,
        ],
      ),
    );
  }
}

class _MutedStatus extends StatelessWidget {
  const _MutedStatus(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary),
  );
}

class _RemainingWindowRow extends StatelessWidget {
  const _RemainingWindowRow({
    required this.label,
    required this.remainingPercent,
    this.resetAt,
  });

  final String label;
  final double remainingPercent;
  final DateTime? resetAt;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final dsh = DshColors.of(context);
    final clamped = remainingPercent.clamp(0.0, 100.0);
    final used = (100.0 - clamped).clamp(0.0, 100.0);
    final tone = quotaToneForRemaining(clamped);
    final barColor = _toneColor(context, tone);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              l10n.quotaRemaining(_fmtPct(clamped)),
              style: AppType.tabular(
                theme.textTheme.labelMedium!.copyWith(
                  color: tone == QuotaTone.healthy ? theme.colorScheme.onSurface : barColor,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              l10n.quotaUsedShort(_fmtPct(used)),
              style: AppType.tabular(
                theme.textTheme.labelSmall!.copyWith(color: dsh.textTertiary, fontSize: 11),
              ),
            ),
          ],
        ),
        const SizedBox(height: 5),
        UsageBar(fraction: clamped / 100.0, color: barColor),
        if (resetAt case final reset?) ...[
          const SizedBox(height: 3),
          Text(
            formatResetCountdown(l10n, reset),
            style: theme.textTheme.labelSmall?.copyWith(color: dsh.textTertiary, fontSize: 11),
          ),
        ],
      ],
    );
  }
}

class _DeepSeekCard extends StatelessWidget {
  const _DeepSeekCard({required this.balance});

  final BalanceState balance;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dsh = DshColors.of(context);
    final b = balance.balance;

    return _ProviderCardFrame(
      key: const ValueKey('quota-card-deepseek'),
      name: 'DeepSeek',
      trailing: b == null
          ? null
          : InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => unawaited(openTopUp(context)),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      l10n.viewBalanceTopUp,
                      style: theme.textTheme.labelSmall?.copyWith(color: scheme.primary, fontWeight: FontWeight.w500),
                    ),
                    const SizedBox(width: 2),
                    Icon(AppIcons.openLink, size: 12, color: scheme.primary),
                  ],
                ),
              ),
            ),
      child: b == null
          ? _MutedStatus(
              balance.status == BalanceStatus.invalidKey ? l10n.viewBalanceInvalidKey : l10n.quotaNotConfigured,
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  formatMoney(b),
                  style: AppType.tabular(
                    theme.textTheme.titleLarge!.copyWith(
                      fontWeight: FontWeight.w600,
                      color: !b.available
                          ? dsh.danger
                          : balance.isLow
                          ? dsh.warning
                          : scheme.onSurface,
                    ),
                  ),
                ),
                if (b.toppedUp != null || (b.granted ?? 0) > 0) ...[
                  const SizedBox(height: 2),
                  Text(
                    [
                      if (b.toppedUp case final paid?) l10n.viewBalancePaid(formatMoney(b, paid)),
                      if (b.granted case final granted? when granted > 0)
                        l10n.viewBalanceGranted(formatMoney(b, granted)),
                    ].join(' · '),
                    style: theme.textTheme.labelSmall?.copyWith(color: dsh.textTertiary),
                  ),
                ],
              ],
            ),
    );
  }
}

class _CodexCard extends StatelessWidget {
  const _CodexCard({required this.codex});

  final CodexQuotaState codex;

  String _labelOf(L10n l10n, QuotaWindow w) {
    if (w.windowSeconds == 18000 || w.id == 'five_hour') return l10n.quotaWindowFiveHour;
    if (w.windowSeconds == 604800 || w.id == 'seven_day') return l10n.quotaWindowWeekly;
    return switch (w.id) {
      'primary' => l10n.activityQuotaPrimary,
      'secondary' => l10n.activityQuotaSecondary,
      _ => w.label,
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return _ProviderCardFrame(
      key: const ValueKey('quota-card-codex'),
      name: 'Codex',
      badge: codex.plan,
      child: codex.status != HostQuotaStatus.ok || codex.windows.isEmpty
          ? _MutedStatus(switch (codex.status) {
              HostQuotaStatus.notSignedIn => l10n.quotaNotSignedIn,
              _ => l10n.quotaUnavailable,
            })
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < codex.windows.length; i++) ...[
                  if (i > 0) const SizedBox(height: 10),
                  _RemainingWindowRow(
                    label: _labelOf(l10n, codex.windows[i]),
                    remainingPercent: codex.windows[i].remainingPercent,
                    resetAt: codex.windows[i].resetAt,
                  ),
                ],
              ],
            ),
    );
  }
}

class _AntigravityCard extends StatelessWidget {
  const _AntigravityCard({required this.antigravity, required this.hostSupported});

  final AntigravityQuota antigravity;
  final bool hostSupported;

  String _bucketLabel(L10n l10n, AntigravityQuotaBucket b) => switch (b.window) {
    '5h' => l10n.quotaWindowFiveHour,
    'weekly' => l10n.quotaWindowWeekly,
    _ => b.name.isNotEmpty ? b.name : b.window,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return _ProviderCardFrame(
      key: const ValueKey('quota-card-antigravity'),
      name: 'Antigravity',
      child: !hostSupported && antigravity.status != HostQuotaStatus.ok
          ? _MutedStatus(l10n.quotaHostUnsupported)
          : antigravity.status != HostQuotaStatus.ok || antigravity.groups.isEmpty
          ? _MutedStatus(switch (antigravity.status) {
              HostQuotaStatus.notInstalled => l10n.quotaNotInstalled,
              HostQuotaStatus.notSignedIn => l10n.quotaNotSignedIn,
              _ => l10n.quotaUnavailable,
            })
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var g = 0; g < antigravity.groups.length; g++) ...[
                  if (g > 0) const SizedBox(height: 10),
                  Text(
                    antigravity.groups[g].name,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  for (var b = 0; b < antigravity.groups[g].buckets.length; b++) ...[
                    if (b > 0) const SizedBox(height: 8),
                    _RemainingWindowRow(
                      label: _bucketLabel(l10n, antigravity.groups[g].buckets[b]),
                      remainingPercent: antigravity.groups[g].buckets[b].remainingPercent,
                      resetAt: antigravity.groups[g].buckets[b].resetAt,
                    ),
                  ],
                ],
              ],
            ),
    );
  }
}

class _KimiCard extends StatelessWidget {
  const _KimiCard({required this.kimi, required this.hostSupported});

  final KimiQuota kimi;
  final bool hostSupported;

  String _windowLabel(L10n l10n, KimiQuotaWindow w) {
    if (w.windowSeconds == 18000 || w.id == 'five_hour') return l10n.quotaWindowFiveHour;
    if (w.windowSeconds == 604800 || w.id == 'seven_day') return l10n.quotaWindowWeekly;
    if (w.id == 'pool') return l10n.quotaWindowPool;
    return w.id;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final dsh = DshColors.of(context);

    Widget body;
    if (kimi.status == HostQuotaStatus.ok && kimi.kind == KimiQuotaKind.membership && kimi.windows.isNotEmpty) {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < kimi.windows.length; i++) ...[
            if (i > 0) const SizedBox(height: 10),
            _RemainingWindowRow(
              label: _windowLabel(l10n, kimi.windows[i]),
              remainingPercent: kimi.windows[i].remainingPercent,
              resetAt: kimi.windows[i].resetAt,
            ),
          ],
        ],
      );
    } else if (kimi.status == HostQuotaStatus.ok && kimi.kind == KimiQuotaKind.balance && kimi.available != null) {
      final sym = kimi.currencySymbol;
      final avail = kimi.available!;
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _fmtMoneyExact(sym, avail),
            style: AppType.tabular(
              theme.textTheme.titleLarge!.copyWith(
                fontWeight: FontWeight.w600,
                color: avail <= 0
                    ? dsh.danger
                    : avail < 5
                    ? dsh.warning
                    : theme.colorScheme.onSurface,
              ),
            ),
          ),
          if (kimi.cash != null && kimi.voucher != null) ...[
            const SizedBox(height: 2),
            Text(
              l10n.quotaKimiCashVoucher(_fmtMoneyExact(sym, kimi.cash!), _fmtMoneyExact(sym, kimi.voucher!)),
              style: theme.textTheme.labelSmall?.copyWith(color: dsh.textTertiary),
            ),
          ],
        ],
      );
    } else if (!hostSupported && kimi.status == HostQuotaStatus.notConfigured) {
      body = _MutedStatus(l10n.quotaNotConfigured);
    } else {
      body = _MutedStatus(switch (kimi.status) {
        HostQuotaStatus.notConfigured => l10n.quotaNotConfigured,
        HostQuotaStatus.notSignedIn => l10n.quotaNotSignedIn,
        _ => l10n.quotaUnavailable,
      });
    }

    return _ProviderCardFrame(
      key: const ValueKey('quota-card-kimi'),
      name: 'Kimi',
      badge: kimi.plan,
      child: body,
    );
  }
}
