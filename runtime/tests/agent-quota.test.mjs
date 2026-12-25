import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import {
  createHostQuotaReader,
  kimiEndpointFor,
  parseAgyUsageOutput,
  parseCodexUsage,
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

test('parseCodexUsage normalizes the ChatGPT primary and secondary windows', () => {
  const parsed = parseCodexUsage({
    plan_type: 'plus',
    rate_limit: {
      primary_window: { used_percent: 22, limit_window_seconds: 18000, reset_at: 1798184641 },
      secondary_window: { used_percent: 10, limit_window_seconds: 604800, reset_at: 1798337796 },
    },
  });
  assert.equal(parsed.status, 'ok');
  assert.equal(parsed.plan, 'plus');
  assert.equal(parsed.windows.length, 2);
  assert.equal(parsed.windows[0].id, 'five_hour');
  assert.equal(parsed.windows[0].remainingPercent, 78);
  assert.equal(parsed.windows[0].usedPercent, 22);
  assert.equal(parsed.windows[0].resetAt, new Date(1798184641 * 1000).toISOString());
  assert.equal(parsed.windows[1].id, 'seven_day');
  assert.equal(parsed.windows[1].remainingPercent, 90);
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
    env: { CODEX_HOME: '/nonexistent-codex-home' },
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

test('createHostQuotaReader reads Codex CLI usage and refreshes an expired Kimi CLI grant', async () => {
  const root = mkdtempSync(join(tmpdir(), 'dsh-quota-'));
  const codexHome = join(root, 'codex');
  const kimiHome = join(root, 'kimi');
  mkdirSync(codexHome, { recursive: true });
  mkdirSync(join(kimiHome, 'credentials'), { recursive: true });
  const now = 1_800_000_000_000;
  const claims = {
    exp: Math.floor(now / 1000) + 3600,
    'https://api.openai.com/auth': { chatgpt_account_id: 'acct-test' },
  };
  const jwt = `e30.${Buffer.from(JSON.stringify(claims)).toString('base64url')}.sig`;
  writeFileSync(join(codexHome, 'auth.json'), JSON.stringify({
    auth_mode: 'chatgpt',
    tokens: { access_token: jwt, account_id: 'acct-test' },
  }));
  writeFileSync(join(kimiHome, 'credentials', 'kimi-code.json'), JSON.stringify({
    access_token: 'old-access',
    refresh_token: 'old-refresh',
    expires_at: Math.floor(now / 1000) - 60,
    scope: 'kimi-code',
    token_type: 'Bearer',
    expires_in: 3600,
  }));
  writeFileSync(join(kimiHome, 'config.toml'), [
    '[providers."managed:kimi-code"]',
    'base_url = "https://api.kimi.com/coding/v1"',
    '',
  ].join('\n'));

  const requests = [];
  const fetchImpl = async (url, init = {}) => {
    const target = String(url);
    requests.push({ url: target, init });
    if (target.endsWith('/api/oauth/token')) {
      return {
        status: 200,
        async text() {
          return JSON.stringify({
            access_token: 'new-access',
            refresh_token: 'new-refresh',
            expires_in: 3600,
            scope: 'kimi-code',
            token_type: 'Bearer',
          });
        },
      };
    }
    if (target.endsWith('/usages')) {
      return {
        status: 200,
        async text() {
          return JSON.stringify({
            limits: [{
              window: { duration: 300, timeUnit: 'TIME_UNIT_MINUTE' },
              detail: { limit: '100', used: '25', remaining: '75', resetTime: '2026-12-25T06:00:00Z' },
            }],
          });
        },
      };
    }
    if (target.includes('/backend-api/wham/usage')) {
      assert.equal(init.headers.Authorization, `Bearer ${jwt}`);
      assert.equal(init.headers['ChatGPT-Account-Id'], 'acct-test');
      return {
        status: 200,
        async text() {
          return JSON.stringify({
            plan_type: 'plus',
            rate_limit: {
              primary_window: { used_percent: 22, limit_window_seconds: 18000, reset_at: 1798184641 },
              secondary_window: { used_percent: 10, limit_window_seconds: 604800, reset_at: 1798337796 },
            },
          });
        },
      };
    }
    throw new Error(`unexpected request ${target}`);
  };

  try {
    const readQuota = createHostQuotaReader({
      resolveAgy: () => ({ command: [], env: {} }),
      channelKimiTargets: () => [],
      env: { CODEX_HOME: codexHome, KIMI_CODE_HOME: kimiHome },
      now: () => now,
      fetchImpl,
    });
    const snapshot = await readQuota();
    assert.equal(snapshot.codex.status, 'ok');
    assert.equal(snapshot.codex.plan, 'plus');
    assert.equal(snapshot.codex.windows[0].remainingPercent, 78);
    assert.equal(snapshot.kimi.status, 'ok');
    assert.equal(snapshot.kimi.windows[0].remainingPercent, 75);

    const stored = JSON.parse(readFileSync(join(kimiHome, 'credentials', 'kimi-code.json'), 'utf8'));
    assert.equal(stored.access_token, 'new-access');
    assert.equal(stored.refresh_token, 'new-refresh');
    const refreshRequest = requests.find(request => request.url.endsWith('/api/oauth/token'));
    assert.match(refreshRequest.init.body, /grant_type=refresh_token/);
    assert.match(refreshRequest.init.body, /client_id=17e5f671-d194-4dfb-9706-5516cb48c098/);
    const usageRequest = requests.find(request => request.url.endsWith('/usages'));
    assert.equal(usageRequest.init.headers.Authorization, 'Bearer new-access');
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});
