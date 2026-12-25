import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

void main() {
  test('HostQuotaSnapshot parses Antigravity groups and Kimi membership/balance', () {
    final snap = HostQuotaSnapshot.fromJson({
      'checkedAt': '2026-12-25T01:00:00.000Z',
      'antigravity': {
        'status': 'ok',
        'groups': [
          {
            'name': 'Gemini Models',
            'buckets': [
              {
                'id': 'gemini-5h',
                'name': 'Five Hour Limit Remaining',
                'window': '5h',
                'remainingPercent': 94.0,
                'usedPercent': 6.0,
                'resetAt': '2026-12-25T05:48:39.000Z',
              },
              {
                'id': 'gemini-weekly',
                'name': 'Weekly Limit Remaining',
                'window': 'weekly',
                'remainingPercent': 98.5,
                'usedPercent': 1.5,
              },
            ],
          },
        ],
      },
      'kimi': {
        'status': 'ok',
        'kind': 'membership',
        'plan': 'Pro',
        'windows': [
          {'id': 'five_hour', 'remainingPercent': 88.0, 'usedPercent': 12.0, 'windowSeconds': 18000},
          {'id': 'pool', 'remainingPercent': 75.0, 'usedPercent': 25.0},
        ],
      },
    });

    expect(snap.antigravity.status, HostQuotaStatus.ok);
    expect(snap.antigravity.lowestRemainingPercent, 94.0);
    expect(snap.antigravity.groups.single.buckets.first.resetAt, DateTime.utc(2026, 12, 25, 5, 48, 39));
    expect(snap.kimi.status, HostQuotaStatus.ok);
    expect(snap.kimi.kind, KimiQuotaKind.membership);
    expect(snap.kimi.plan, 'Pro');
    expect(snap.kimi.lowestRemainingPercent, 75.0);

    final bal = KimiQuota.fromJson({
      'status': 'ok',
      'kind': 'balance',
      'currency': 'CNY',
      'available': 49.58,
      'cash': 3.0,
      'voucher': 46.58,
    });
    expect(bal.status, HostQuotaStatus.ok);
    expect(bal.kind, KimiQuotaKind.balance);
    expect(bal.currencySymbol, '¥');
    expect(bal.available, 49.58);
  });
}
