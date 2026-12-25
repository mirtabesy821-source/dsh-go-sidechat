import assert from 'node:assert/strict';
import test from 'node:test';
import {
  createHostQuotaReader,
  kimiEndpointFor,
  parseAgyUsageOutput,
  parseKimiCodeUsage,
  parseMoonshotBalance,
} from '../bridge/dsh-go-bridge/lib/agents/quota.js';

test('parseAgyUsageOutput parses structured agy usage --json groups', () => {
  const sample = JSON.stringify({
    status: 'SUCCESS',
    command: {
      name: 'usage',
      data: {
        groups: [
          {
            name: 'Gemini Models',
            buckets: [
              { id: 'gemini-5h', name: 'Five Hour Limit Remaining', window: '5h', remaining_fraction: 0.94, reset_time: '2026-12-25T05:48:39Z' },
              { id: 'gemini-weekly', name: 'Weekly Limit Remaining', window: 'weekly', remaining_fraction: 0.985, reset_time: '2026-12-29T10:49:45Z' },
            ],
          },
          {
            name: 'Claude and GPT models',
            buckets: [
              { id: '3p-5h', name: 'Five Hour Limit Remaining', window: '5h', remaining_fraction: 1 },
              { id: '3p-weekly', name: 'Weekly Limit Remaining', window: 'weekly', remaining_fraction: 0.91, reset_time: '2026-12-30T02:45:47Z' },
            ],
          },
        ],
      },
    },
  });

  const parsed = parseAgyUsageOutput(sample);
  assert.equal(parsed.status, 'ok');
  assert.equal(parsed.groups.length, 2);
  assert.equal(parsed.groups[0].name, 'Gemini Models');
  assert.equal(parsed.groups[0].buckets[0].window, '5h');
  assert.equal(parsed.groups[0].buckets[0].remainingPercent, 94);
  assert.equal(parsed.groups[0].buckets[0].usedPercent, 6);
  assert.equal(parsed.groups[0].buckets[0].resetAt, '2026-12-25T05:48:39.000Z');
  assert.equal(parsed.groups[1].buckets[0].remainingPercent, 100);
});

test('parseKimiCodeUsage and parseMoonshotBalance parse both Kimi platforms', () => {
  const membership = parseKimiCodeUsage({
    user: { membership: { level: 'LEVEL_PRO' } },
    usage: { limit: '100', remaining: '75', resetTime: '2026-12-31T00:00:00Z' },
    limits: [
      {
        window: { duration: 300, timeUnit: 'TIME_UNIT_MINUTE' },
        detail: { limit: '100', used: '12', remaining: '88', resetTime: '2026-12-25T06:00:00Z' },
      },
    ],
  });
  assert.equal(membership.status, 'ok');
  assert.equal(membership.kind, 'membership');
  assert.equal(membership.plan, 'Pro');
  assert.equal(membership.windows.length, 2);
  assert.equal(membership.windows[0].id, 'five_hour');
  assert.equal(membership.windows[0].remainingPercent, 88);
  assert.equal(membership.windows[0].usedPercent, 12);
  assert.equal(membership.windows[1].id, 'pool');
  assert.equal(membership.windows[1].remainingPercent, 75);

  const balance = parseMoonshotBalance({
    code: 0,
    data: { available_balance: 49.58, voucher_balance: 46.58, cash_balance: 3.0 },
  }, 'CNY');
  assert.equal(balance.status, 'ok');
  assert.equal(balance.kind, 'balance');
  assert.equal(balance.currency, 'CNY');
  assert.equal(balance.available, 49.58);
  assert.equal(balance.cash, 3.0);
  assert.equal(balance.voucher, 46.58);
});

test('kimiEndpointFor distinguishes Kimi Code vs Moonshot CN/AI', () => {
  assert.deepEqual(kimiEndpointFor('https://api.kimi.com/coding/v1'), {
    kind: 'membership',
    url: 'https://api.kimi.com/coding/v1/usages',
  });
  assert.deepEqual(kimiEndpointFor('https://api.moonshot.cn/v1'), {
    kind: 'balance',
    url: 'https://api.moonshot.cn/v1/users/me/balance',
    currency: 'CNY',
  });
  assert.deepEqual(kimiEndpointFor('https://api.moonshot.ai/v1'), {
    kind: 'balance',
    url: 'https://api.moonshot.ai/v1/users/me/balance',
    currency: 'USD',
  });
});

test('createHostQuotaReader queries Antigravity and Kimi in parallel and caches briefly', async () => {
  let agyCalls = 0;
  let fetchCalls = 0;
  let clock = 1_700_000_000_000;
  const readQuota = createHostQuotaReader({
    resolveAgy: () => ({ command: ['/usr/bin/agy'], env: {} }),
    channelKimiTargets: () => [
      { kind: 'balance', url: 'https://api.moonshot.cn/v1/users/me/balance', currency: 'CNY', key: 'sk-test-kimi' },
    ],
    env: {},
    now: () => clock,
    execFileImpl: async () => {
      agyCalls++;
      return {
        stdout: JSON.stringify({
          status: 'SUCCESS',
          command: {
            name: 'usage',
            data: {
              groups: [
                { name: 'Gemini Models', buckets: [{ id: 'gemini-5h', name: '5h', window: '5h', remaining_fraction: 0.8 }] },
              ],
            },
          },
        }),
        stderr: '',
        exitCode: 0,
      };
    },
    fetchImpl: async () => {
      fetchCalls++;
      return {
        status: 200,
        async text() {
          return JSON.stringify({ code: 0, data: { available_balance: 32.5, cash_balance: 30, voucher_balance: 2.5 } });
        },
      };
    },
  });

  const first = await readQuota();
  assert.equal(first.antigravity.status, 'ok');
  assert.equal(first.antigravity.groups[0].buckets[0].remainingPercent, 80);
  assert.equal(first.kimi.status, 'ok');
  assert.equal(first.kimi.available, 32.5);
  assert.equal(agyCalls, 1);
  assert.equal(fetchCalls, 1);

  // Cached within TTL
  clock += 5_000;
  await readQuota();
  assert.equal(agyCalls, 1);
  assert.equal(fetchCalls, 1);

  // Force bypasses cache
  await readQuota({ force: true });
  assert.equal(agyCalls, 2);
  assert.equal(fetchCalls, 2);
});
