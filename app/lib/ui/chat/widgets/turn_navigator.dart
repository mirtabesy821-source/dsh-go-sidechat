// Left-edge conversation turn navigator: shows a slim vertical tick rail on the
// left side of a chat; tapping opens a floating glass outline of every user
// prompt in the conversation and jumps straight to the selected turn.

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable, immutable;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;

import '../../../feel/feel.dart';
import '../../../l10n/l10n.dart';
import '../../../state/composer_quote.dart' show splitQuote;
import '../../shell/adaptive/adaptive_scaffold.dart' show AdaptiveChrome, RailCenterController, RailCenterSlot;
import '../../theme/app_icons.dart';
import '../../theme/theme.dart';
import '../chat_rows.dart';

@immutable
class TurnNavEntry {
  const TurnNavEntry({required this.rowKey, required this.index, required this.text});

  final String rowKey;

  /// 1-based turn index in the conversation.
  final int index;

  /// Single-line preview of the user's prompt.
  final String text;
}

/// Extracts every user prompt row in chronological order for [TurnNavigator].
List<TurnNavEntry> extractTurnNavEntries(List<ChatRow> rows) {
  final out = <TurnNavEntry>[];
  for (final row in rows) {
    final String? raw = switch (row) {
      UserRow(:final item) => item.text,
      PendingRow(:final prompt) when !prompt.isBackgroundTask => prompt.text,
      _ => null,
    };
    if (raw == null) continue;
    final idx = out.length + 1;
    out.add(TurnNavEntry(rowKey: row.key, index: idx, text: _previewOf(raw, idx)));
  }
  return out;
}

String _previewOf(String raw, int index) {
  final (:quote, :body) = splitQuote(raw);
  final primary = body.trim().isNotEmpty ? body : (quote ?? raw);
  final single = primary.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (single.isEmpty) return '#$index';
  return single;
}

bool _isTurnNavRow(ChatRow row) =>
    row is UserRow || (row is PendingRow && !row.prompt.isBackgroundTask);

String? _ownerTurnKeyAt(List<ChatRow> rows, int startIndex) {
  for (var i = math.min(startIndex, rows.length - 1); i >= 0; i--) {
    if (_isTurnNavRow(rows[i])) return rows[i].key;
  }
  for (var i = math.max(0, startIndex + 1); i < rows.length; i++) {
    if (_isTurnNavRow(rows[i])) return rows[i].key;
  }
  return null;
}

/// Resolves which turn entry is currently active in the viewport.
///
/// - When the list is at the bottom ([atBottom]), the latest turn is active
///   even if its user prompt sits near the composer below a long prior reply.
/// - Otherwise, skips off-screen `cacheExtent` rows above the top bar by
///   picking the first laid-out row whose [bottom] crosses the reading anchor
///   (`topInset + 48`) and returning that row's owning turn.
String? activeTurnKeyFor({
  required List<ChatRow> rows,
  required List<({int index, double top, double bottom})> laidOut,
  required double topInset,
  bool atBottom = false,
}) {
  if (rows.isEmpty) return null;
  if (atBottom) {
    for (var i = rows.length - 1; i >= 0; i--) {
      if (_isTurnNavRow(rows[i])) return rows[i].key;
    }
    return null;
  }
  if (laidOut.isEmpty) return null;
  final sorted = List.of(laidOut)..sort((a, b) => a.index.compareTo(b.index));
  final readingAnchor = topInset + 48;
  final anchor = sorted.where((item) => item.bottom > readingAnchor).firstOrNull ?? sorted.last;
  return _ownerTurnKeyAt(rows, anchor.index);
}

/// Computes each visible turn's share (`0.0..1.0`) of the reading viewport
/// `[topInset, viewportHeight - bottomInset]`.
///
/// Rows completely outside the visible band (including Flutter's `cacheExtent`)
/// contribute `0`, so off-screen turns stay omitted from the returned map.
Map<String, double> turnVisibilitiesFor({
  required List<ChatRow> rows,
  required List<({int index, double top, double bottom})> laidOut,
  required double topInset,
  required double viewportHeight,
  double bottomInset = 0,
}) {
  if (rows.isEmpty || laidOut.isEmpty || viewportHeight <= 0) return const {};
  final visibleTop = topInset;
  final visibleBottom = math.max(visibleTop + 1.0, viewportHeight - bottomInset);
  final visibleSpan = visibleBottom - visibleTop;
  final pixelsByTurn = <String, double>{};
  for (final item in laidOut) {
    final overlap = math.min(item.bottom, visibleBottom) - math.max(item.top, visibleTop);
    if (overlap <= 0) continue;
    final owner = _ownerTurnKeyAt(rows, item.index);
    if (owner == null) continue;
    pixelsByTurn[owner] = (pixelsByTurn[owner] ?? 0) + overlap;
  }
  if (pixelsByTurn.isEmpty) return const {};
  return {
    for (final entry in pixelsByTurn.entries) entry.key: (entry.value / visibleSpan).clamp(0.0, 1.0),
  };
}

/// Returns true when two visibility snapshots agree within a 0.5% tolerance.
bool turnVisibilitiesEqual(Map<String, double> a, Map<String, double> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    final other = b[entry.key];
    if (other == null || (entry.value - other).abs() >= 0.005) return false;
  }
  return true;
}

/// Left-edge slim tick bar + floating glass popover listing every user prompt
/// in the current conversation.
class TurnNavigator extends StatefulWidget {
  const TurnNavigator({
    super.key,
    required this.entries,
    required this.activeRowKey,
    this.turnVisibility,
    required this.onJump,
    required this.topInset,
    required this.bottomInset,
  });

  final List<TurnNavEntry> entries;
  final ValueListenable<String?> activeRowKey;
  final ValueListenable<Map<String, double>>? turnVisibility;
  final ValueChanged<String> onJump;
  final double topInset;
  final double bottomInset;

  @override
  State<TurnNavigator> createState() => _TurnNavigatorState();
}

class _TurnNavigatorState extends State<TurnNavigator> {
  bool _open = false;
  RailCenterController? _dock;
  String? _lastDockSig;

  void _toggle() {
    Feel.tick();
    setState(() => _open = !_open);
  }

  void _close() {
    if (_open) setState(() => _open = false);
  }

  void _pick(String rowKey) {
    Feel.tick();
    setState(() => _open = false);
    widget.onJump(rowKey);
  }

  @override
  void didUpdateWidget(TurnNavigator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.entries.isEmpty && _open) _open = false;
  }

  @override
  void dispose() {
    final dock = _dock;
    _dock = null;
    if (dock != null) {
      SchedulerBinding.instance.addPostFrameCallback((_) => dock.clearOwner(this));
    }
    super.dispose();
  }

  void _syncRailDock(RailCenterController? nextDock, {required bool dockInRail}) {
    final entries = widget.entries;
    final previous = _dock;
    if (previous != null && (!dockInRail || entries.isEmpty || previous != nextDock)) {
      _lastDockSig = null;
      SchedulerBinding.instance.addPostFrameCallback((_) => previous.clearOwner(this));
    }
    _dock = dockInRail && entries.isNotEmpty ? nextDock : null;
    if (_dock == null) return;
    final sig = '${entries.length}:${entries.first.rowKey}:${entries.last.rowKey}:$_open';
    if (_lastDockSig == sig && _dock!.value?.owner == this) return;
    _lastDockSig = sig;
    final target = _dock!;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _dock != target) return;
      target.setSlot(
        RailCenterSlot(
          owner: this,
          build: (railContext) => _buildDockedPill(railContext),
        ),
      );
    });
  }

  Widget _buildDockedPill(BuildContext railContext) {
    if (!mounted || widget.entries.isEmpty) return const SizedBox.shrink();
    final l10n = railContext.l10n;
    final scheme = Theme.of(railContext).colorScheme;
    final listenable = Listenable.merge([
      widget.activeRowKey,
      ?widget.turnVisibility,
    ]);
    return AnimatedBuilder(
      animation: listenable,
      builder: (context, _) {
        final entries = widget.entries;
        if (entries.isEmpty) return const SizedBox.shrink();
        final activeKey = widget.activeRowKey.value;
        final visibilities = widget.turnVisibility?.value ?? const <String, double>{};
        final effectiveActive = activeKey ?? entries.last.rowKey;
        return Semantics(
          button: true,
          label: l10n.turnNavTitle,
          onTap: _toggle,
          excludeSemantics: true,
          child: Tooltip(
            message: l10n.turnNavTitle,
            child: GestureDetector(
              key: const ValueKey('turn-nav-rail'),
              behavior: HitTestBehavior.opaque,
              onTap: _toggle,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
                child: _TickRail(
                  entries: entries,
                  activeRowKey: effectiveActive,
                  visibilities: visibilities,
                  wide: true,
                  activeColor: scheme.primary,
                  idleColor: scheme.onSurfaceVariant.withValues(alpha: 0.38),
                  iconColor: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final entries = widget.entries;
    final chrome = AdaptiveChrome.maybeOf(context);
    final dockInRail = chrome != null && chrome.showsRailCenterSlot && MediaQuery.sizeOf(context).height >= 440;
    _syncRailDock(chrome?.railCenter, dockInRail: dockInRail);
    if (entries.isEmpty) return const SizedBox.shrink();

    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dsh = DshColors.of(context);
    final top = widget.topInset + 12;
    final bottom = widget.bottomInset + 20;
    final listenable = Listenable.merge([
      widget.activeRowKey,
      ?widget.turnVisibility,
    ]);

    return AnimatedBuilder(
      animation: listenable,
      builder: (context, _) {
        final activeKey = widget.activeRowKey.value;
        final visibilities = widget.turnVisibility?.value ?? const <String, double>{};
        final effectiveActive = activeKey ?? entries.last.rowKey;
        if (!_open) {
          // When AdaptiveRail is on screen, the pill docks directly into its
          // empty vertical center so it stays flush on the far-left edge.
          if (dockInRail) return const SizedBox.shrink();
          return LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 600;
              return Padding(
                padding: EdgeInsets.only(left: wide ? 10 : 4, top: top, bottom: bottom),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Semantics(
                    button: true,
                    label: l10n.turnNavTitle,
                    onTap: _toggle,
                    excludeSemantics: true,
                    child: Tooltip(
                      message: l10n.turnNavTitle,
                      child: GestureDetector(
                        key: const ValueKey('turn-nav-rail'),
                        behavior: HitTestBehavior.opaque,
                        onTap: _toggle,
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(wide ? 2 : 0, 10, 10, 10),
                          child: _TickRail(
                            entries: entries,
                            activeRowKey: effectiveActive,
                            visibilities: visibilities,
                            wide: wide,
                            activeColor: scheme.primary,
                            idleColor: scheme.onSurfaceVariant.withValues(alpha: 0.38),
                            iconColor: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          );
        }

        return LayoutBuilder(
          builder: (context, constraints) {
            final availH = math.max(160.0, constraints.maxHeight - top - bottom);
            final maxPanelH = math.min(420.0, availH);
            final panelW = math.min(272.0, math.max(180.0, constraints.maxWidth - 28));
            return Stack(
              children: [
                Positioned.fill(
                  child: GestureDetector(
                    key: const ValueKey('turn-nav-scrim'),
                    behavior: HitTestBehavior.opaque,
                    onTap: _close,
                    child: const SizedBox.expand(),
                  ),
                ),
                Positioned(
                  left: 10,
                  top: top,
                  bottom: bottom,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: panelW, maxHeight: maxPanelH),
                      child: GlassSurface(
                        key: const ValueKey('turn-nav-panel'),
                        tier: GlassTier.card,
                        borderRadius: AppShape.radiusLg,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(14, 10, 6, 6),
                              child: Row(
                                children: [
                                  Text(l10n.turnNavTitle, style: theme.textTheme.titleSmall),
                                  const SizedBox(width: 6),
                                  Text(
                                    l10n.turnNavCount(entries.length),
                                    style: theme.textTheme.labelSmall?.copyWith(color: dsh.textTertiary),
                                  ),
                                  const Spacer(),
                                  IconButton(
                                    key: const ValueKey('turn-nav-close'),
                                    tooltip: l10n.commonClose,
                                    visualDensity: VisualDensity.compact,
                                    onPressed: _close,
                                    icon: Icon(AppIcons.close, size: 16, color: dsh.textTertiary),
                                  ),
                                ],
                              ),
                            ),
                            Divider(height: 1, thickness: 0.5, color: scheme.outlineVariant.withValues(alpha: 0.5)),
                            Flexible(
                              child: ListView.separated(
                                shrinkWrap: true,
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                                itemCount: entries.length,
                                separatorBuilder: (_, _) => const SizedBox(height: 2),
                                itemBuilder: (context, i) {
                                  final entry = entries[i];
                                  final isActive = entry.rowKey == effectiveActive;
                                  return Material(
                                    color: isActive
                                        ? scheme.primaryContainer.withValues(alpha: 0.55)
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(AppShape.md),
                                    child: InkWell(
                                      key: ValueKey('turn-nav-item-${entry.rowKey}'),
                                      borderRadius: BorderRadius.circular(AppShape.md),
                                      onTap: () => _pick(entry.rowKey),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                                        child: Row(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Container(
                                              constraints: const BoxConstraints(minWidth: 20),
                                              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                                              decoration: BoxDecoration(
                                                color: isActive
                                                    ? scheme.primary.withValues(alpha: 0.16)
                                                    : scheme.onSurface.withValues(alpha: 0.06),
                                                borderRadius: BorderRadius.circular(6),
                                              ),
                                              alignment: Alignment.center,
                                              child: Text(
                                                '${entry.index}',
                                                style: AppType.tabular(
                                                  theme.textTheme.labelSmall!.copyWith(
                                                    fontSize: 11,
                                                    color: isActive ? scheme.primary : dsh.textTertiary,
                                                    fontWeight: isActive ? FontWeight.w600 : FontWeight.w500,
                                                  ),
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text(
                                                entry.text,
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: theme.textTheme.bodySmall?.copyWith(
                                                  color: isActive ? scheme.onSurface : scheme.onSurfaceVariant,
                                                  fontWeight: isActive ? FontWeight.w500 : FontWeight.w400,
                                                  height: 1.35,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

class _TickRail extends StatelessWidget {
  const _TickRail({
    required this.entries,
    required this.activeRowKey,
    required this.visibilities,
    required this.wide,
    required this.activeColor,
    required this.idleColor,
    required this.iconColor,
  });

  final List<TurnNavEntry> entries;
  final String activeRowKey;
  final Map<String, double> visibilities;
  final bool wide;
  final Color activeColor;
  final Color idleColor;
  final Color iconColor;

  static const _maxTicks = 14;

  @override
  Widget build(BuildContext context) {
    final total = entries.length;
    final tickCount = math.min(total, _maxTicks);
    final ratios = List<double>.filled(tickCount, 0.0);

    var anyVisible = false;
    if (visibilities.isNotEmpty) {
      for (var i = 0; i < total; i++) {
        final r = visibilities[entries[i].rowKey] ?? 0.0;
        if (r <= 0.001) continue;
        anyVisible = true;
        final bucket = total <= _maxTicks
            ? i
            : ((i * (tickCount - 1)) / math.max(1, total - 1)).round();
        ratios[bucket] = (ratios[bucket] + r).clamp(0.0, 1.0);
      }
    }
    if (!anyVisible) {
      final activeIdx = entries.indexWhere((e) => e.rowKey == activeRowKey);
      final activeTick = activeIdx < 0
          ? tickCount - 1
          : total <= _maxTicks
          ? activeIdx
          : ((activeIdx * (tickCount - 1)) / math.max(1, total - 1)).round();
      ratios[activeTick] = 1.0;
    }

    final maxWidth = wide ? 24.0 : 18.0;
    final idleWidth = wide ? 10.0 : 8.0;
    final tickGap = wide ? 6.5 : 5.5;
    final minTint = activeColor.withValues(alpha: 0.30);

    return GlassSurface(
      tier: GlassTier.pill,
      borderRadius: BorderRadius.circular(wide ? 18 : 14),
      padding: EdgeInsets.symmetric(horizontal: wide ? 8 : 5, vertical: wide ? 10 : 8),
      child: ConstrainedBox(
        constraints: BoxConstraints(minWidth: maxWidth, minHeight: wide ? 34 : 30),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Icon(AppIcons.turnNav, size: wide ? 15 : 13, color: iconColor),
            SizedBox(height: wide ? 8 : 6),
            SizedBox(
              width: maxWidth,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < tickCount; i++) ...[
                    if (i > 0) SizedBox(height: tickGap),
                    Builder(
                      builder: (_) {
                        final r = ratios[i];
                        final visible = r > 0.001;
                        final width = visible ? idleWidth + (maxWidth - idleWidth) * r : idleWidth;
                        final height = visible ? 2.5 + 1.0 * r : 2.5;
                        final color = visible ? Color.lerp(minTint, activeColor, r)! : idleColor;
                        return SizedBox(
                          height: 3.5,
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Container(
                              key: ValueKey('turn-nav-tick-$i'),
                              width: width,
                              height: height,
                              decoration: BoxDecoration(
                                color: color,
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
