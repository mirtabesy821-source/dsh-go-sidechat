// Host-side quota queries for the Dynamic Island dashboard:
//   - Antigravity (`agy usage --json`)
//   - Kimi (Kimi Code `/coding/v1/usages` & Moonshot `/v1/users/me/balance`)
//
// Keys never leave the host; every failure degrades cleanly to a structured
// status object so one unreachable provider never blocks the rest.
import { execFile } from 'node:child_process';
import { readFileSync, renameSync, statSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';

const AGY_TIMEOUT_MS = 10_000;
const HTTP_TIMEOUT_MS = 8_000;
const CACHE_TTL_MS = 20_000;
const KIMI_CODE_OAUTH_HOST = 'https://auth.kimi.com';
const KIMI_CODE_OAUTH_CLIENT_ID = '17e5f671-d194-4dfb-9706-5516cb48c098';
const CODEX_USAGE_URL = 'https://chatgpt.com/backend-api/wham/usage';
const CLI_REFRESH_SKEW_MS = 60_000;

const MEMBERSHIP_LABELS = {
  LEVEL_GO: 'Go',
  LEVEL_PLUS: 'Plus',
  LEVEL_PRO: 'Pro',
  LEVEL_ADVANCED: 'Advanced',
  LEVEL_MAX: 'Max',
  LEVEL_ULTRA: 'Ultra',
};

const clampPercent = value => Math.max(0, Math.min(100, Number(value)));

function parseIso(raw) {
  if (typeof raw !== 'string' || !raw.trim()) return undefined;
  const t = Date.parse(raw);
  return Number.isFinite(t) ? new Date(t).toISOString() : undefined;
}

/** Parses `agy usage --json` stdout into normalized Antigravity quota groups. */
export function parseAgyUsageOutput(raw) {
  const text = String(raw ?? '').trim();
  if (!text) return { status: 'unavailable', reason: 'empty' };
  let parsed;
  try {
    parsed = JSON.parse(text);
  } catch {
    // Some CLI invocations print a prefix line before the JSON object.
    const start = text.indexOf('{');
    const end = text.lastIndexOf('}');
    if (start < 0 || end <= start) return { status: 'unavailable', reason: 'invalid_json' };
    try {
      parsed = JSON.parse(text.slice(start, end + 1));
    } catch {
      return { status: 'unavailable', reason: 'invalid_json' };
    }
  }
  const status = String(parsed?.status ?? '').toUpperCase();
  if (status && status !== 'SUCCESS') {
    const lower = String(parsed?.response ?? parsed?.error ?? '').toLowerCase();
    const reason = lower.includes('login') || lower.includes('auth') || lower.includes('sign in')
      ? 'not_signed_in'
      : 'unavailable';
    return { status: reason === 'not_signed_in' ? 'not_signed_in' : 'unavailable', reason };
  }
  const rawGroups = parsed?.command?.data?.groups;
  if (Array.isArray(rawGroups) && rawGroups.length > 0) {
    const groups = [];
    for (const g of rawGroups) {
      const name = typeof g?.name === 'string' && g.name.trim() ? g.name.trim() : '';
      const rawBuckets = Array.isArray(g?.buckets) ? g.buckets : [];
      const buckets = [];
      for (const b of rawBuckets) {
        const frac = Number(b?.remaining_fraction);
        if (!Number.isFinite(frac)) continue;
        const remainingPercent = clampPercent(frac * 100);
        const usedPercent = clampPercent(100 - remainingPercent);
        const resetAt = parseIso(b?.reset_time);
        buckets.push({
          id: typeof b?.id === 'string' && b.id ? b.id : `${name}:${b?.window ?? buckets.length}`,
          name: typeof b?.name === 'string' && b.name ? b.name : String(b?.window ?? ''),
          window: typeof b?.window === 'string' && b.window ? b.window : 'unknown',
          remainingPercent,
          usedPercent,
          ...(resetAt ? { resetAt } : {}),
        });
      }
      if (name && buckets.length > 0) groups.push({ name, buckets });
    }
    if (groups.length > 0) return { status: 'ok', groups };
  }
  // Fallback: parse TSV response lines (`Group\tLabel\t98%\t2026-...Z`).
  if (typeof parsed?.response === 'string' && parsed.response.trim()) {
    const byGroup = new Map();
    for (const line of parsed.response.split('\n')) {
      const cols = line.split('\t').map(s => s.trim());
      if (cols.length < 3) continue;
      const pctMatch = /^(\d+(?:\.\d+)?)%$/.exec(cols[2]);
      if (!pctMatch) continue;
      const remainingPercent = clampPercent(Number(pctMatch[1]));
      const usedPercent = clampPercent(100 - remainingPercent);
      const label = cols[1];
      const window = /five|5\s*h/i.test(label) ? '5h' : /week|7\s*d/i.test(label) ? 'weekly' : 'unknown';
      const resetAt = parseIso(cols[3]);
      if (!byGroup.has(cols[0])) byGroup.set(cols[0], []);
      byGroup.get(cols[0]).push({
        id: `${cols[0]}:${window}`,
        name: label,
        window,
        remainingPercent,
        usedPercent,
        ...(resetAt ? { resetAt } : {}),
      });
    }
    const groups = [...byGroup.entries()].map(([name, buckets]) => ({ name, buckets }));
    if (groups.length > 0) return { status: 'ok', groups };
  }
  return { status: 'unavailable', reason: 'no_data' };
}

function windowSecondsOf(windowObj) {
  const duration = Number(windowObj?.duration);
  if (!Number.isFinite(duration) || duration <= 0) return undefined;
  const unit = String(windowObj?.timeUnit ?? '').toUpperCase();
  if (unit.includes('SECOND')) return Math.round(duration);
  if (unit.includes('MINUTE')) return Math.round(duration * 60);
  if (unit.includes('HOUR')) return Math.round(duration * 3600);
  if (unit.includes('DAY')) return Math.round(duration * 86400);
  return undefined;
}

/** Parses Kimi Code `/coding/v1/usages` JSON into normalized remaining-percent windows. */
export function parseKimiCodeUsage(json) {
  if (!json || typeof json !== 'object') return null;
  const windows = [];
  const rawLimits = Array.isArray(json.limits) ? json.limits : [];
  for (const item of rawLimits) {
    const detail = item?.detail ?? item;
    const limit = Number(detail?.limit);
    const remainingRaw = detail?.remaining !== undefined
      ? Number(detail.remaining)
      : (detail?.used !== undefined ? limit - Number(detail.used) : NaN);
    if (!Number.isFinite(limit) || limit <= 0 || !Number.isFinite(remainingRaw)) continue;
    const remainingPercent = clampPercent((remainingRaw / limit) * 100);
    const usedPercent = clampPercent(100 - remainingPercent);
    const windowSeconds = windowSecondsOf(item?.window);
    const id = windowSeconds === 18000 ? 'five_hour'
      : windowSeconds === 604800 ? 'seven_day'
      : `window_${windowSeconds ?? windows.length}`;
    const resetAt = parseIso(detail?.resetTime ?? detail?.reset_time);
    windows.push({
      id,
      remainingPercent,
      usedPercent,
      ...(windowSeconds ? { windowSeconds } : {}),
      ...(resetAt ? { resetAt } : {}),
    });
  }
  if (json.usage && typeof json.usage === 'object') {
    const limit = Number(json.usage.limit);
    const remainingRaw = json.usage.remaining !== undefined
      ? Number(json.usage.remaining)
      : (json.usage.used !== undefined ? limit - Number(json.usage.used) : NaN);
    if (Number.isFinite(limit) && limit > 0 && Number.isFinite(remainingRaw)) {
      const remainingPercent = clampPercent((remainingRaw / limit) * 100);
      const usedPercent = clampPercent(100 - remainingPercent);
      const resetAt = parseIso(json.usage.resetTime ?? json.usage.reset_time);
      windows.push({
        id: 'pool',
        remainingPercent,
        usedPercent,
        ...(resetAt ? { resetAt } : {}),
      });
    }
  }
  if (windows.length === 0) return null;
  const rawLevel = json.user?.membership?.level;
  const plan = typeof rawLevel === 'string' && rawLevel.trim()
    ? (MEMBERSHIP_LABELS[rawLevel.trim()] ?? rawLevel.trim().replace(/^LEVEL_/, ''))
    : undefined;
  return {
    status: 'ok',
    kind: 'membership',
    ...(plan ? { plan } : {}),
    windows,
  };
}

/** Parses Moonshot `/v1/users/me/balance` JSON into normalized balance info. */
export function parseMoonshotBalance(json, currency = 'CNY') {
  const data = json?.data;
  if (!data || typeof data !== 'object') return null;
  const available = Number(data.available_balance);
  if (!Number.isFinite(available)) return null;
  const cash = Number(data.cash_balance);
  const voucher = Number(data.voucher_balance);
  return {
    status: 'ok',
    kind: 'balance',
    currency,
    available,
    cash: Number.isFinite(cash) ? cash : 0,
    voucher: Number.isFinite(voucher) ? voucher : 0,
  };
}

/** Classifies a Kimi / Moonshot URL into the exact official quota endpoint. */
export function kimiEndpointFor(baseUrl, piProvider = '') {
  const raw = String(baseUrl ?? '').trim();
  const lower = raw.toLowerCase();
  const provider = String(piProvider ?? '').toLowerCase();
  if (lower.includes('api.kimi.com/coding') || lower.includes('kimi.com/coding') || provider === 'kimi-coding') {
    const isAi = lower.includes('api.kimi.ai');
    return { kind: 'membership', url: isAi ? 'https://api.kimi.ai/coding/v1/usages' : 'https://api.kimi.com/coding/v1/usages' };
  }
  if (lower.includes('api.kimi.ai/coding') || lower.includes('kimi.ai/coding')) {
    return { kind: 'membership', url: 'https://api.kimi.ai/coding/v1/usages' };
  }
  if (lower.includes('api.moonshot.ai') || provider === 'moonshotai') {
    return { kind: 'balance', url: 'https://api.moonshot.ai/v1/users/me/balance', currency: 'USD' };
  }
  if (lower.includes('api.moonshot.cn') || provider === 'moonshotai-cn') {
    return { kind: 'balance', url: 'https://api.moonshot.cn/v1/users/me/balance', currency: 'CNY' };
  }
  return null;
}

function jwtClaims(token) {
  const part = typeof token === 'string' ? token.split('.')[1] : undefined;
  if (!part) return undefined;
  try {
    return JSON.parse(Buffer.from(part, 'base64url').toString('utf8'));
  } catch {
    return undefined;
  }
}

function kimiCodeHome(env) {
  return env.KIMI_CODE_HOME?.trim() || join(homedir(), '.kimi-code');
}

/** The Kimi Code CLI's own usage URL, from the managed provider's base_url. */
function kimiCodeUsageUrl(home) {
  try {
    const text = readFileSync(join(home, 'config.toml'), 'utf8');
    const section = /\[providers\."managed:kimi-code"\]([\s\S]*?)(?=\n\[|$)/.exec(text)?.[1] ?? '';
    const base = /^\s*base_url\s*=\s*"([^"]+)"/m.exec(section)?.[1];
    if (base) return `${base.replace(/\/+$/, '')}/usages`;
  } catch {}
  return 'https://api.kimi.com/coding/v1/usages';
}

async function refreshKimiCodeCredential({ file, record, env, fetchImpl, now }) {
  if (typeof record.refresh_token !== 'string' || !record.refresh_token) return undefined;
  const host = (env.KIMI_CODE_OAUTH_HOST?.trim() || env.KIMI_OAUTH_HOST?.trim() || KIMI_CODE_OAUTH_HOST)
    .replace(/\/+$/, '');
  let status;
  let json;
  try {
    const response = await fetchImpl(`${host}/api/oauth/token`, {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded', accept: 'application/json' },
      body: new URLSearchParams({
        client_id: KIMI_CODE_OAUTH_CLIENT_ID,
        grant_type: 'refresh_token',
        refresh_token: record.refresh_token,
      }).toString(),
    });
    status = response.status;
    const text = await response.text();
    try { json = JSON.parse(text); } catch {}
  } catch {
    return undefined;
  }
  if (status !== 200 || !json || typeof json.access_token !== 'string' || !json.access_token) return undefined;
  const expiresIn = Number(json.expires_in);
  if (!Number.isFinite(expiresIn) || expiresIn <= 0) return undefined;
  const next = {
    ...record,
    access_token: json.access_token,
    refresh_token: typeof json.refresh_token === 'string' && json.refresh_token ? json.refresh_token : record.refresh_token,
    expires_at: Math.floor(now() / 1000) + expiresIn,
    scope: typeof json.scope === 'string' ? json.scope : record.scope,
    token_type: typeof json.token_type === 'string' ? json.token_type : 'Bearer',
    expires_in: expiresIn,
  };
  delete next.revoked_reason_code;
  try {
    const mode = statSync(file).mode & 0o777;
    const tmp = `${file}.${process.pid}.${Date.now()}.tmp`;
    writeFileSync(tmp, JSON.stringify(next), { mode: mode || 0o600 });
    renameSync(tmp, file);
  } catch {
    // A read-only home still leaves a usable token for this query.
  }
  return next;
}

/** Reads the Kimi Code CLI's OAuth grant, refreshing it shortly before expiry. */
async function kimiCodeCliTarget({ env = process.env, fetchImpl = fetch, now = Date.now } = {}) {
  const home = kimiCodeHome(env);
  const file = join(home, 'credentials', 'kimi-code.json');
  let record;
  try {
    record = JSON.parse(readFileSync(file, 'utf8'));
  } catch {
    return undefined;
  }
  if (!record || typeof record !== 'object' || Array.isArray(record)
      || typeof record.access_token !== 'string' || !record.access_token) return undefined;
  const expiresAt = Number(record.expires_at);
  if ((!Number.isFinite(expiresAt) || expiresAt * 1000 <= now() + CLI_REFRESH_SKEW_MS)
      && typeof record.refresh_token === 'string' && record.refresh_token) {
    const refreshed = await refreshKimiCodeCredential({ file, record, env, fetchImpl, now });
    if (refreshed) record = refreshed;
  }
  const key = String(record.access_token).trim();
  if (!key) return undefined;
  return { kind: 'membership', url: kimiCodeUsageUrl(home), key };
}

/** Normalizes the ChatGPT usage payload used by the Codex CLI into quota windows. */
export function parseCodexUsage(json) {
  const limit = json?.rate_limit;
  const windows = [];
  const add = (fallbackId, window) => {
    if (!window || typeof window !== 'object') return;
    const used = Number(window.used_percent);
    if (!Number.isFinite(used)) return;
    const seconds = Number(window.limit_window_seconds);
    const windowSeconds = Number.isFinite(seconds) && seconds > 0 ? Math.round(seconds) : undefined;
    const resetRaw = Number(window.reset_at);
    const resetAt = Number.isFinite(resetRaw) && resetRaw > 0 ? new Date(resetRaw * 1000).toISOString() : undefined;
    const id = windowSeconds === 18000 ? 'five_hour' : windowSeconds === 604800 ? 'seven_day' : fallbackId;
    windows.push({
      id,
      remainingPercent: clampPercent(100 - used),
      usedPercent: clampPercent(used),
      ...(windowSeconds ? { windowSeconds } : {}),
      ...(resetAt ? { resetAt } : {}),
    });
  };
  add('primary', limit?.primary_window);
  add('secondary', limit?.secondary_window);
  if (windows.length === 0) return { status: 'unavailable', reason: 'invalid_response' };
  const plan = typeof json?.plan_type === 'string' && json.plan_type.trim() ? json.plan_type.trim() : undefined;
  return { status: 'ok', ...(plan ? { plan } : {}), windows };
}

/** Queries the ChatGPT subscription quota with the Codex CLI's own grant. */
async function queryCodexCli({ env = process.env, fetchImpl = fetch, now = Date.now } = {}) {
  let auth;
  try {
    const home = env.CODEX_HOME?.trim() || join(homedir(), '.codex');
    auth = JSON.parse(readFileSync(join(home, 'auth.json'), 'utf8'));
  } catch {
    return { status: 'not_signed_in' };
  }
  const tokens = auth?.tokens;
  const token = tokens?.access_token;
  if (typeof token !== 'string' || !token) return { status: 'not_signed_in' };
  const claims = jwtClaims(token);
  if (typeof claims?.exp === 'number' && claims.exp * 1000 <= now()) {
    return { status: 'not_signed_in', reason: 'expired' };
  }
  const accountId = (typeof tokens.account_id === 'string' && tokens.account_id)
    || claims?.['https://api.openai.com/auth']?.chatgpt_account_id;
  if (typeof accountId !== 'string' || !accountId) return { status: 'unavailable', reason: 'invalid_response' };
  let response;
  try {
    response = await fetchJson(CODEX_USAGE_URL, token, fetchImpl, {
      'ChatGPT-Account-Id': accountId,
      'User-Agent': 'codex_cli',
    });
  } catch {
    return { status: 'unavailable', reason: 'network' };
  }
  if (response.status === 401 || response.status === 403) return { status: 'not_signed_in' };
  if (response.status === 429) return { status: 'unavailable', reason: 'rate_limited' };
  if (response.status < 200 || response.status >= 300 || !response.json) {
    return { status: 'unavailable', reason: 'failed' };
  }
  return parseCodexUsage(response.json);
}

/** Reads DSH engine settings.json on the host to discover configured Kimi routes. */
function readDshSettingsKimiTargets({ readToken, env = process.env } = {}) {
  const dshHome = env.DSH_HOME?.trim() || join(homedir(), '.dsh');
  let parsed;
  try {
    parsed = JSON.parse(readFileSync(join(dshHome, 'settings.json'), 'utf8'));
  } catch {
    return [];
  }
  const providers = parsed?.providers;
  if (!providers || typeof providers !== 'object') return [];
  const out = [];
  for (const [route, cfg] of Object.entries(providers)) {
    if (!cfg || typeof cfg !== 'object') continue;
    const baseUrl = String(cfg.baseUrl ?? cfg.base_url ?? '');
    const match = kimiEndpointFor(baseUrl, route);
    if (!match) continue;
    const keyRef = cfg.apiKeyEnv ?? cfg.api_key_env;
    const key = (typeof keyRef === 'string' && keyRef ? (readToken?.(keyRef) ?? env[keyRef]) : undefined)
      ?? (typeof cfg.apiKey === 'string' ? cfg.apiKey : undefined);
    if (typeof key === 'string' && key.trim()) {
      out.push({ ...match, key: key.trim() });
    }
  }
  return out;
}

function defaultExecFile(file, args, options) {
  return new Promise((resolve, reject) => {
    execFile(file, args, { ...options, maxBuffer: 2 * 1024 * 1024, windowsHide: true }, (error, stdout, stderr) => {
      if (error && !stdout) reject(error);
      else resolve({ stdout: String(stdout ?? ''), stderr: String(stderr ?? ''), exitCode: error?.code ?? 0 });
    });
  });
}

async function fetchJson(url, key, fetchImpl = fetch, extraHeaders = {}) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), HTTP_TIMEOUT_MS);
  try {
    const res = await fetchImpl(url, {
      method: 'GET',
      headers: {
        Authorization: `Bearer ${key}`,
        Accept: 'application/json',
        'User-Agent': 'dsh-go-sidechat',
        ...extraHeaders,
      },
      signal: controller.signal,
    });
    const text = await res.text();
    let json = null;
    try { json = JSON.parse(text); } catch {}
    return { status: res.status, json };
  } finally {
    clearTimeout(timer);
  }
}

async function queryAntigravity({ resolveAgy, execFileImpl = defaultExecFile }) {
  let resolved;
  try {
    resolved = resolveAgy?.();
  } catch (error) {
    if (error?.code === 'not-installed') return { status: 'not_installed' };
    return { status: 'unavailable', reason: 'not_installed' };
  }
  if (!resolved?.command?.length) return { status: 'not_installed' };
  const [file, ...prefixArgs] = resolved.command;
  try {
    const { stdout } = await execFileImpl(file, [...prefixArgs, 'usage', '--json'], {
      timeout: AGY_TIMEOUT_MS,
      env: resolved.env,
    });
    return parseAgyUsageOutput(stdout);
  } catch (error) {
    if (error?.code === 'ENOENT') return { status: 'not_installed' };
    if (error?.killed || error?.signal === 'SIGTERM') return { status: 'unavailable', reason: 'timeout' };
    return { status: 'unavailable', reason: 'failed' };
  }
}

async function queryKimi({ targets, fetchImpl = fetch }) {
  if (!targets || targets.length === 0) return { status: 'not_configured' };
  const seen = new Set();
  let lastError = 'unavailable';
  for (const target of targets) {
    const sig = `${target.kind}|${target.url}|${target.key.slice(0, 8)}:${target.key.length}`;
    if (seen.has(sig)) continue;
    seen.add(sig);
    try {
      const { status, json } = await fetchJson(target.url, target.key, fetchImpl);
      if (status === 401 || status === 403) {
        lastError = 'auth_error';
        continue;
      }
      if (status < 200 || status >= 300 || !json) {
        lastError = status === 429 ? 'rate_limited' : 'unavailable';
        continue;
      }
      const parsed = target.kind === 'membership'
        ? parseKimiCodeUsage(json)
        : parseMoonshotBalance(json, target.currency ?? 'CNY');
      if (parsed) return parsed;
    } catch {
      lastError = 'network';
    }
  }
  return { status: 'unavailable', reason: lastError };
}

/**
 * Queries Antigravity and Kimi quotas on this host with short in-flight / TTL
 * coalescing so repeated UI opens stay instant.
 */
export function createHostQuotaReader({
  resolveAgy,
  channelKimiTargets,
  readToken,
  env = process.env,
  fetchImpl = fetch,
  execFileImpl = defaultExecFile,
  now = Date.now,
}) {
  let cached = null;
  let inFlight = null;

  return async function readQuota({ force = false } = {}) {
    if (!force && cached && now() - cached.at < CACHE_TTL_MS) {
      return cached.value;
    }
    if (inFlight && !force) return inFlight;

    const run = (async () => {
      const kimiTargets = [
        ...(channelKimiTargets?.() ?? []),
        ...readDshSettingsKimiTargets({ readToken, env }),
        ...(env.KIMI_API_KEY?.trim() ? [
          { kind: 'membership', url: 'https://api.kimi.com/coding/v1/usages', key: env.KIMI_API_KEY.trim() },
          { kind: 'balance', url: 'https://api.moonshot.cn/v1/users/me/balance', currency: 'CNY', key: env.KIMI_API_KEY.trim() },
        ] : []),
        ...(env.MOONSHOT_API_KEY?.trim() ? [
          { kind: 'balance', url: 'https://api.moonshot.cn/v1/users/me/balance', currency: 'CNY', key: env.MOONSHOT_API_KEY.trim() },
        ] : []),
      ];
      if (kimiTargets.length === 0) {
        const cli = await kimiCodeCliTarget({ env, fetchImpl, now }).catch(() => undefined);
        if (cli) kimiTargets.push(cli);
      }

      const [antigravity, kimi, codex] = await Promise.all([
        queryAntigravity({ resolveAgy, execFileImpl }),
        queryKimi({ targets: kimiTargets, fetchImpl }),
        queryCodexCli({ env, fetchImpl, now }),
      ]);

      const value = {
        checkedAt: new Date(now()).toISOString(),
        antigravity,
        kimi,
        codex,
      };
      cached = { at: now(), value };
      return value;
    })();

    inFlight = run;
    try {
      return await run;
    } finally {
      if (inFlight === run) inFlight = null;
    }
  };
}
