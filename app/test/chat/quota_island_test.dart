// Verifies the top-center Dynamic Island quota dashboard:
// 1. Direct Kimi Code membership and Moonshot balance parsing.
// 2. Unified QuotaDashboardController aggregation across DeepSeek, Codex,
//    Antigravity, and Kimi.
// 3. Top-center Dynamic Island pill rendering, in-place expansion with
//    remaining-percent primary display, manual refresh, scrim dismiss, and
//    Pure Mode hiding.

import 'package:dsh_app/state/balance_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/quota_dashboard_state.dart';
import 'package:dsh_app/state/settings_state.dart';
import 'package:dsh_app/ui/chat/widgets/quota_island.dart';
import 'package:dsh_app/ui/shell/adaptive/adaptive_layout.dart';
import 'package:dsh_app/ui/shell/adaptive/adaptive_scaffold.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../shell/adaptive/support.dart' show useWindow;
import 'support/harness.dart';

class _FixedBalance extends BalanceController {
  _FixedBalance(this.initial);

  final BalanceState initial;

  @override
  BalanceState build() => initial;

  @override
  Future<void> refresh({bool force = false}) async {}
}

class _FixedSettings extends TestSettings {
  _FixedSettings({bool pureMode = false})
    : super(AppSettings(loaded: true, apiKey: testKey, pureMode: pureMode));
}

void main() {
  setUpAll(loadTestFonts);

  group('parseDirectKimiResponse', () {
    test('parses Kimi Code membership windows', () {
      final parsed = parseDirectKimiResponse(
        200,
        '{"user":{"membership":{"level":"LEVEL_PRO"}},"usage":{"limit":"100","remaining":"80","resetTime":"2026-12-31T00:00:00Z"},"limits":[{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"100","used":"15","remaining":"85","resetTime":"2026-12-25T06:00:00Z"}}]}',
        membership: true,
      );
      expect(parsed, isNotNull);
      expect(parsed!.status, HostQuotaStatus.ok);
      expect(parsed.kind, KimiQuotaKind.membership);
      expect(parsed.plan, 'Pro');
      expect(parsed.windows.length, 2);
      expect(parsed.windows.first.id, 'five_hour');
      expect(parsed.windows.first.remainingPercent, 85);
      expect(parsed.windows.first.usedPercent, 15);
    });

    test('parses Moonshot open-platform balance', () {
      final parsed = parseDirectKimiResponse(
        200,
        '{"code":0,"data":{"available_balance":49.58,"cash_balance":3.0,"voucher_balance":46.58}}',
        membership: false,
        currency: 'CNY',
      );
      expect(parsed, isNotNull);
      expect(parsed!.status, HostQuotaStatus.ok);
      expect(parsed.kind, KimiQuotaKind.balance);
      expect(parsed.currencySymbol, '¥');
      expect(parsed.available, closeTo(49.58, 0.001));
    });
  });

  test('codexStateFromHostCli maps remaining windows and plan', () {
    final state = codexStateFromHostCli(
      const HostCodexQuota(
        status: HostQuotaStatus.ok,
        plan: 'plus',
        windows: [
          HostQuotaWindow(
            id: 'five_hour',
            remainingPercent: 78,
            usedPercent: 22,
            windowSeconds: 18000,
          ),
          HostQuotaWindow(id: 'seven_day', remainingPercent: 90, usedPercent: 10, windowSeconds: 604800),
        ],
      ),
    );
    expect(state.status, HostQuotaStatus.ok);
    expect(state.plan, 'plus');
    expect(state.source, CodexQuotaSource.cli);
    expect(state.windows.length, 2);
    expect(state.windows.first.remainingPercent, 78);
    expect(state.windows.first.windowSeconds, 18000);
  });

  group('QuotaIsland widget', () {
    testWidgets('shows top-center Dynamic Island with 4 providers, expands and refreshes', (tester) async {
      useWindow(tester, const Size(1024, 800));
      var hostCalls = 0;

      final hostSnap = HostQuotaSnapshot(
        checkedAt: DateTime(2026, 12, 25, 8, 0),
        antigravity: AntigravityQuota(
          status: HostQuotaStatus.ok,
          groups: [
            AntigravityQuotaGroup(
              name: 'Gemini Models',
              buckets: [
                AntigravityQuotaBucket(
                  id: 'gemini-5h',
                  name: 'Five Hour Limit Remaining',
                  window: '5h',
                  remainingPercent: 94,
                  usedPercent: 6,
                  resetAt: DateTime.now().add(const Duration(hours: 4, minutes: 20)),
                ),
                AntigravityQuotaBucket(
                  id: 'gemini-weekly',
                  name: 'Weekly Limit Remaining',
                  window: 'weekly',
                  remainingPercent: 98,
                  usedPercent: 2,
                ),
              ],
            ),
          ],
        ),
        kimi: const KimiQuota(
          status: HostQuotaStatus.ok,
          kind: KimiQuotaKind.membership,
          plan: 'Pro',
          windows: [
            KimiQuotaWindow(id: 'five_hour', remainingPercent: 88, usedPercent: 12, windowSeconds: 18000),
            KimiQuotaWindow(id: 'pool', remainingPercent: 72, usedPercent: 28),
          ],
        ),
      );

      final codexSub = SubscriptionUsage(
        status: SubscriptionUsageStatus.ok,
        plan: 'Plus',
        windows: [
          SubscriptionUsageWindow(
            id: 'five_hour',
            usedPercent: 22,
            windowSeconds: 18000,
            resetAt: DateTime.now().add(const Duration(hours: 3)),
          ),
          const SubscriptionUsageWindow(id: 'seven_day', usedPercent: 10, windowSeconds: 604800),
        ],
      );

      await tester.pumpWidget(
        testApp(
          const Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                SizedBox.expand(),
                Positioned.fill(child: QuotaIsland()),
              ],
            ),
          ),
          overrides: [
            settingsProvider.overrideWith(() => _FixedSettings(pureMode: false)),
            activeConnectionProvider.overrideWithValue(AsyncData<HostConnection?>(fakeConnection)),
            balanceProvider.overrideWith(
              () => _FixedBalance(
                const BalanceState(
                  status: BalanceStatus.ok,
                  balance: DeepSeekBalance(available: true, currency: 'CNY', total: 42.8, granted: 10, toppedUp: 32.8),
                ),
              ),
            ),
            hostQuotaFetcherProvider.overrideWithValue((conn, {force = false}) async {
              hostCalls++;
              return hostSnap;
            }),
            codexQuotaFetcherProvider.overrideWithValue((conn) async => codexSub),
          ],
        ),
      );
      await pumpFrames(tester, 6);

      final pill = find.byKey(const ValueKey('quota-island-pill'));
      expect(pill, findsOneWidget);
      final pillRect = tester.getRect(pill);
      // Centered horizontally on the 1024-wide chat column and positioned
      // cleanly below ChatHeader (barHeight = 56) so it never overlaps
      // the title pill, ModelChip, or action buttons.
      expect(pillRect.center.dx, closeTo(512, 8));
      expect(pillRect.top, greaterThanOrEqualTo(80));
      expect(pillRect.top, lessThan(100));
      expect(find.text('DS ¥42.8'), findsOneWidget);
      expect(find.text('Codex 78%'), findsOneWidget);
      expect(find.text('AGY 94%'), findsOneWidget);
      expect(find.text('Kimi 72%'), findsOneWidget);

      // Tap island to expand in place.
      await tester.tap(pill);
      await pumpFrames(tester, 8);

      // Dismiss scrim must stay fully transparent (no full-screen dimming).
      final scrimBox = tester.widget<ColoredBox>(
        find.descendant(of: find.byKey(const ValueKey('quota-island-scrim')), matching: find.byType(ColoredBox)),
      );
      expect(scrimBox.color.a, equals(0));

      // Expanded panel must be fully opaque (no semi-transparent bleed-through).
      final panelBox = tester.widget<DecoratedBox>(find.byKey(const ValueKey('quota-island-panel')));
      final panelDecoration = panelBox.decoration as BoxDecoration;
      expect(panelDecoration.color, isNotNull);
      expect(panelDecoration.color!.a, equals(1.0));

      expect(find.byKey(const ValueKey('quota-card-deepseek')), findsOneWidget);
      expect(find.byKey(const ValueKey('quota-card-codex')), findsOneWidget);
      expect(find.byKey(const ValueKey('quota-card-antigravity')), findsOneWidget);
      expect(find.byKey(const ValueKey('quota-card-kimi')), findsOneWidget);

      // Primary remaining % + secondary used % displayed cleanly.
      expect(find.text('剩余 94%'), findsOneWidget);
      expect(find.text('已用 6%'), findsOneWidget);
      expect(find.text('剩余 78%'), findsOneWidget);
      expect(find.text('已用 22%'), findsOneWidget);
      expect(find.text('剩余 88%'), findsOneWidget);
      expect(find.text('¥42.80'), findsOneWidget);

      final callsBefore = hostCalls;
      await tester.tap(find.byKey(const ValueKey('quota-island-refresh')));
      await pumpFrames(tester, 6);
      expect(hostCalls, greaterThan(callsBefore));

      // Tapping close collapses back to the Dynamic Island pill.
      await tester.tap(find.byKey(const ValueKey('quota-island-close')));
      await pumpFrames(tester, 6);
      expect(find.byKey(const ValueKey('quota-island-panel')), findsNothing);
      expect(find.byKey(const ValueKey('quota-island-pill')), findsOneWidget);
    });

    testWidgets('hides Dynamic Island in Pure Mode', (tester) async {
      useWindow(tester, const Size(1024, 800));
      await tester.pumpWidget(
        testApp(
          const Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                SizedBox.expand(),
                Positioned.fill(child: QuotaIsland()),
              ],
            ),
          ),
          overrides: [
            settingsProvider.overrideWith(() => _FixedSettings(pureMode: true)),
          ],
        ),
      );
      await pumpFrames(tester, 4);
      expect(find.byKey(const ValueKey('quota-island-pill')), findsNothing);
    });

    testWidgets('stays centered inside the chat column below ChatHeader when panels are open', (tester) async {
      useWindow(tester, const Size(1200, 800));
      const layout = AdaptiveLayout(
        windowClass: WindowClass.expanded,
        window: Size(1200, 800),
        padding: EdgeInsets.zero,
        left: LeftPane.rail,
        panelWidth: 360,
        panelAvailable: true,
        panelShown: true,
        sidebarFits: false,
      );
      await tester.pumpWidget(
        testApp(
          AdaptiveChrome(
            layout: layout,
            child: Scaffold(
              body: Stack(
                fit: StackFit.expand,
                children: [
                  Positioned(
                    left: layout.chatRect.left,
                    top: 0,
                    bottom: 0,
                    width: layout.chatRect.width,
                    child: const QuotaIsland(),
                  ),
                ],
              ),
            ),
          ),
          overrides: [
            settingsProvider.overrideWith(() => _FixedSettings(pureMode: false)),
            activeConnectionProvider.overrideWithValue(AsyncData<HostConnection?>(fakeConnection)),
            balanceProvider.overrideWith(() => _FixedBalance(const BalanceState())),
            hostQuotaFetcherProvider.overrideWithValue((conn, {force = false}) async => null),
            codexQuotaFetcherProvider.overrideWithValue((conn) async => null),
          ],
        ),
      );
      await pumpFrames(tester, 6);
      final pill = find.byKey(const ValueKey('quota-island-pill'));
      expect(pill, findsOneWidget);
      final rect = tester.getRect(pill);
      expect(rect.center.dx, closeTo(layout.chatRect.center.dx, 8));
      expect(rect.left, greaterThanOrEqualTo(layout.chatRect.left));
      expect(rect.right, lessThanOrEqualTo(layout.chatRect.right));
      expect(rect.top, greaterThanOrEqualTo(56));
    });
  });
}
