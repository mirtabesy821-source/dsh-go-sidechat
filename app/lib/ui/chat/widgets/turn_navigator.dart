// Left-edge conversation turn navigator: shows a slim vertical tick rail on the
// left side of a chat; tapping opens a floating glass outline of every user
// prompt in the conversation and jumps straight to the selected turn.

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable, immutable;
import 'package:flutter/material.dart';

import '../../../feel/feel.dart';
import '../../../l10n/l10n.dart';
import '../../../state/composer_quote.dart' show splitQuote;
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

/// Resolves which turn entry is currently active at the top of the viewport.
String? activeTurnKeyFor({
  required List<ChatRow> rows,
  required List<({int index, double top})> laidOut,
  required double topInset,
}) {
  if (rows.isEmpty || laidOut.isEmpty) return null;
  laidOut.sort((a, b) => a.index.compareTo(b.index));
  // Prefer the latest user row whose top is at or above the header band.
  String? best;
  for (final item in laidOut) {
    if (item.top > topInset + 64) break;
    final row = rows[item.index];
    if (row is UserRow || (row is PendingRow && !row.prompt.isBackgroundTask)) {
      best = row.key;
    }
  }
  if (best != null) return best;
  // Otherwise walk back from the topmost laid-out row to find its owning turn.
  for (var i = laidOut.first.index; i >= 0; i--) {
    final row = rows[i];
    if (row is UserRow || (row is PendingRow && !row.prompt.isBackgroundTask)) {
      return row.key;
    }
  }
  return null;
}

/// Left-edge slim tick bar + floating glass popover listing every user prompt
/// in the current conversation.
class TurnNavigator extends StatefulWidget {
  const TurnNavigator({
    super.key,
    required this.entries,
    required this.activeRowKey,
    required this.onJump,
    required this.topInset,
    required this.bottomInset,
  });

  final List<TurnNavEntry> entries;
  final ValueListenable<String?> activeRowKey;
  final ValueChanged<String> onJump;
  final double topInset;
  final double bottomInset;

  @override
  State<TurnNavigator> createState() => _TurnNavigatorState();
}

class _TurnNavigatorState extends State<TurnNavigator> {
  bool _open = false;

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
  Widget build(BuildContext context) {
    final entries = widget.entries;
    if (entries.isEmpty) return const SizedBox.shrink();

    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dsh = DshColors.of(context);
    final top = widget.topInset + 12;
    final bottom = widget.bottomInset + 20;

    return ValueListenableBuilder<String?>(
      valueListenable: widget.activeRowKey,
      builder: (context, activeKey, _) {
        final effectiveActive = activeKey ?? entries.last.rowKey;
        if (!_open) {
          return Padding(
            padding: EdgeInsets.only(left: 2, top: top, bottom: bottom),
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
                      padding: const EdgeInsets.fromLTRB(3, 12, 10, 12),
                      child: _TickRail(
                        entries: entries,
                        activeRowKey: effectiveActive,
                        activeColor: scheme.primary,
                        idleColor: dsh.textTertiary.withValues(alpha: 0.45),
                        surfaceColor: scheme.surface.withValues(alpha: 0.45),
                      ),
                    ),
                  ),
                ),
              ),
            ),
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
    required this.activeColor,
    required this.idleColor,
    required this.surfaceColor,
  });

  final List<TurnNavEntry> entries;
  final String activeRowKey;
  final Color activeColor;
  final Color idleColor;
  final Color surfaceColor;

  static const _maxTicks = 16;

  @override
  Widget build(BuildContext context) {
    final total = entries.length;
    final activeIdx = entries.indexWhere((e) => e.rowKey == activeRowKey);
    final tickCount = math.min(total, _maxTicks);
    final activeTick = activeIdx < 0
        ? tickCount - 1
        : total <= _maxTicks
        ? activeIdx
        : ((activeIdx * (tickCount - 1)) / math.max(1, total - 1)).round();

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 7),
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < tickCount; i++) ...[
            if (i > 0) const SizedBox(height: 5),
            AnimatedContainer(
              duration: AppMotion.of(context, AppMotion.quick),
              width: i == activeTick ? 11 : 6,
              height: 2.5,
              decoration: BoxDecoration(
                color: i == activeTick ? activeColor : idleColor,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
