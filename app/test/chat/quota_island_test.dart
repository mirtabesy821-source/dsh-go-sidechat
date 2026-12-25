// Verifies the quota dashboard:
// 1. Direct Kimi Code membership and Moonshot balance parsing.
// 2. Unified QuotaDashboardController aggregation across DeepSeek, Codex,
//    Antigravity, and Kimi.
// 3. The rail ring following the active agent/model, panel refresh, scrim
//    dismiss, and Pure Mode hiding.

import 'package:dsh_app/state/agent_backend_state.dart';
import 'package:dsh_app/state/balance_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/models_state.dart';
import 'package:dsh_app/state/quota_dashboard_state.dart';
import 'package:dsh_app/state/settings_state.dart';
import 'package:dsh_app/ui/chat/widgets/quota_island.dart';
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

  test('quotaRingTargetFor follows the active agent and DSH model route', () {
    expect(quotaRingTargetFor(backendId: 'codex'), QuotaRingTarget.codex);
    expect(quotaRingTargetFor(backendId: 'acp:agy'), QuotaRingTarget.antigravity);
    expect(
      quotaRingTargetFor(backendId: 'acp:custom-632e6cf7', backendLabel: 'kimi'),
      QuotaRingTarget.kimi,
    );
    expect(quotaRingTargetFor(backendId: 'claude'), QuotaRingTarget.none);
    expect(quotaRingTargetFor(backendId: null, modelProvider: 'deepseek-account'), QuotaRingTarget.deepseek);
    expect(quotaRingTargetFor(backendId: null, modelProvider: 'deepseek-official'), QuotaRingTarget.deepseek);
    expect(quotaRingTargetFor(backendId: null, modelProvider: 'openai'), QuotaRingTarget.none);
  });

  group('Quota dashboard widgets', () {
    testWidgets('rail ring shows the DSH DeepSeek balance and opens the four-provider panel', (tester) async {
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
                Align(
                  alignment: Alignment.bottomLeft,
                  child: Padding(padding: EdgeInsets.all(24), child: QuotaRailRing()),
                ),
                Positioned.fill(child: QuotaIsland()),
              ],
            ),
          ),
          overrides: [
            settingsProvider.overrideWith(() => _FixedSettings(pureMode: false)),
            activeConnectionProvider.overrideWithValue(AsyncData<HostConnection?>(fakeConnection)),
            currentModelCatalogProvider.overrideWithValue(testCatalog),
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

      final ring = find.byKey(const ValueKey('quota-rail-ring'));
      expect(ring, findsOneWidget);
      expect(find.text('¥42.8'), findsOneWidget);
      expect(find.byKey(const ValueKey('quota-island-panel')), findsNothing);

      await tester.tap(ring);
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

      // Closing the panel leaves the rail ring in place.
      await tester.tap(find.byKey(const ValueKey('quota-island-close')));
      await pumpFrames(tester, 6);
      expect(find.byKey(const ValueKey('quota-island-panel')), findsNothing);
      expect(find.byKey(const ValueKey('quota-rail-ring')), findsOneWidget);
    });

    testWidgets('rail ring follows the active external agent', (tester) async {
      useWindow(tester, const Size(1024, 800));
      await tester.pumpWidget(
        testApp(
          const Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                Align(
                  alignment: Alignment.bottomLeft,
                  child: Padding(padding: EdgeInsets.all(24), child: QuotaRailRing()),
                ),
                Positioned.fill(child: QuotaIsland()),
              ],
            ),
          ),
          overrides: [
            settingsProvider.overrideWith(() => _FixedSettings(pureMode: false)),
            activeConnectionProvider.overrideWithValue(AsyncData<HostConnection?>(fakeConnection)),
            activeAgentBackendProvider.overrideWithValue('codex'),
            balanceProvider.overrideWith(() => _FixedBalance(const BalanceState())),
            hostQuotaFetcherProvider.overrideWithValue((conn, {force = false}) async => null),
            codexQuotaFetcherProvider.overrideWithValue(
              (conn) async => SubscriptionUsage(
                status: SubscriptionUsageStatus.ok,
                plan: 'Plus',
                windows: const [
                  SubscriptionUsageWindow(id: 'five_hour', usedPercent: 22, windowSeconds: 18000),
                ],
              ),
            ),
          ],
        ),
      );
      await pumpFrames(tester, 6);
      final ring = find.byKey(const ValueKey('quota-rail-ring'));
      expect(ring, findsOneWidget);
      expect(find.text('78%'), findsOneWidget);
    });

    testWidgets('hides the rail ring and panel in Pure Mode', (tester) async {
      useWindow(tester, const Size(1024, 800));
      await tester.pumpWidget(
        testApp(
          const Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                Align(alignment: Alignment.bottomLeft, child: QuotaRailRing()),
                Positioned.fill(child: QuotaIsland()),
              ],
            ),
          ),
          overrides: [
            settingsProvider.overrideWith(() => _FixedSettings(pureMode: true)),
            activeConnectionProvider.overrideWithValue(AsyncData<HostConnection?>(fakeConnection)),
            balanceProvider.overrideWith(() => _FixedBalance(const BalanceState())),
            hostQuotaFetcherProvider.overrideWithValue((conn, {force = false}) async => null),
            codexQuotaFetcherProvider.overrideWithValue((conn) async => null),
          ],
        ),
      );
      await pumpFrames(tester, 6);
      expect(find.byKey(const ValueKey('quota-rail-ring')), findsNothing);
      expect(find.byKey(const ValueKey('quota-island-panel')), findsNothing);
    });
  });
}
