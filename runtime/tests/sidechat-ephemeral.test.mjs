// Ephemeral sidechat Session contract on the pinned patched 0.3 engine.
// DSH_PREFIX=/private/patched/prefix node --test runtime/tests/sidechat-ephemeral.test.mjs
import assert from 'node:assert/strict';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import test from 'node:test';

if (!process.env.DSH_PREFIX) throw Error('Set DSH_PREFIX to a private patched candidate');
const base = join(resolve(process.env.DSH_PREFIX), 'node_modules/@deepseek-ai');
const load = name => import(pathToFileURL(join(base, name, 'lib/index.js')));
const { buildSessionHeader } = await load('dsh-session');
const { RemoteError } = await load('dsh-typert-protocol');
const { PersistedSessionDataService } = await load('dsh-session-data-persisted');
const { SessionCommandController } = await import(pathToFileURL(join(base,
  'dsh-api-session-controller/lib/types/commands.js')));
const skipped = { status: 'skipped', code: 'settings/fixed-default' };

function commandFixture(agent, { saveSelection, resolveCallConfig, agents } = {}) {
  const saves = [];
  const ctx = {
    llm: { resolveCallConfig: resolveCallConfig ?? (async value => value) },
    agentDefaultModel: {
      saveSelection: async value => {
        saves.push(value);
        return saveSelection ? saveSelection(value) : { status: 'saved' };
      },
    },
    logger: { warn() {}, error() {} },
    agents: { get: id => id === agent?.id ? agent : undefined },
  };
  const apiAgents = {
    serializeImageAdmission: (_agent, run) => run(),
    isEphemeralDiscarding: () => false,
    discardEphemeral: async () => ({ accepted: true }),
    ...agents,
  };
  const commands = new SessionCommandController(ctx, apiAgents, '/work');
  commands.resolveAgent = async () => agent;
  commands.requireModel = async () => {};
  return { commands, ctx, saves, apiAgents };
}

test('ephemeral header is in-memory metadata and creates no persistence handle', async () => {
  const header = buildSessionHeader('session-ephemeral-fixture', { cwd: '/work', ephemeral: true });
  assert.equal(header.ephemeral, true);
  assert.equal(buildSessionHeader('session-normal-fixture', { cwd: '/work' }).ephemeral, undefined);
  let creates = 0;
  const service = Object.create(PersistedSessionDataService.prototype);
  service.ctx = {
    get: name => name === 'sessionPersistence' ? {
      create: async () => { creates++; return { close: async () => {} }; },
    } : undefined,
  };
  const data = await service.createData(header, {});
  assert.equal(creates, 0);
  await data.flush();
  await data.close();
  const normal = await service.createData(buildSessionHeader('session-normal-fixture', { cwd: '/work' }), {});
  assert.equal(creates, 1);
  await normal.close();
});

test('ephemeral conflicts with workspace/session reuse before any lookup', async () => {
  const commands = new SessionCommandController({}, {}, '/work');
  await assert.rejects(commands.create({ ephemeral: true, workspaceId: '__probe__' }),
    error => error instanceof RemoteError && error.code === 'session/ephemeral-options-conflict');
  await assert.rejects(commands.create({ ephemeral: true, sessionId: 'session-reused' }),
    error => error instanceof RemoteError && error.code === 'session/ephemeral-options-conflict');
  // An older Host strips the unknown ephemeral field and reaches its normal workspace lookup.
  const old = new SessionCommandController({ workspaceRegistry: { get: () => undefined } }, {}, '/work');
  // (An older Host's codec strips `ephemeral` before its controller sees this request.)
  await assert.rejects(old.create({ workspaceId: '__probe__' }),
    error => error instanceof RemoteError && error.code === 'workspace/not-found');
});

test('selectModel installs an ephemeral Session selection without saving the default', async () => {
  const selected = [];
  const agent = { id: 'session-ephemeral-fixture', session: { header: { ephemeral: true } }, model: { select: value => selected.push(value) } };
  const f = commandFixture(agent);
  const result = await f.commands.selectModel({ sessionId: agent.id, provider: 'fixture', model: 'next', reasoningEffort: 'high' });
  assert.deepEqual(result, { selected: { provider: 'fixture', model: 'next', reasoningEffort: 'high' }, defaultSave: skipped });
  assert.equal(selected.length, 1);
  assert.equal(f.saves.length, 0);
  const normal = { id: 'session-normal-fixture', session: { header: {} }, model: { select: () => {} } };
  const n = commandFixture(normal);
  assert.deepEqual(await n.commands.selectModel({ sessionId: normal.id, provider: 'fixture', model: 'next' }),
    { selected: { provider: 'fixture', model: 'next' }, defaultSave: { status: 'saved' } });
  assert.equal(n.saves.length, 1);
});

test('dispose only releases an ephemeral Session; ordinary cancel and disposal are fenced', async () => {
  const calls = [];
  const ephemeral = {
    id: 'session-ephemeral-fixture',
    session: { header: { ephemeral: true } },
    cancel: (...args) => calls.push(['ephemeral.cancel', ...args]),
  };
  const f = commandFixture(ephemeral, {
    agents: {
      isEphemeralDiscarding: id => id === ephemeral.id,
      discardEphemeral: async (id, agent) => { calls.push(['discard', id, agent]); return { accepted: true }; },
    },
  });
  assert.deepEqual(await f.commands.cancel({ sessionId: ephemeral.id, dispose: true }), { accepted: true });
  assert.deepEqual(calls[0], ['discard', ephemeral.id, ephemeral]);
  // Idempotent after the Agent is gone, while the discard fence remains.
  f.ctx.agents.get = () => undefined;
  assert.deepEqual(f.commands.cancel({ sessionId: ephemeral.id, dispose: true }), { accepted: true });
  // A live ordinary Session refuses dispose without touching its turn.
  const normalCalls = [];
  const normal = { id: 'session-normal-fixture', session: { header: {} }, cancel: (...args) => normalCalls.push(args) };
  const n = commandFixture(normal);
  assert.throws(() => n.commands.cancel({ sessionId: normal.id, dispose: true }),
    error => error instanceof RemoteError && error.code === 'gateway/bad-request');
  assert.equal(normalCalls.length, 0);
  assert.deepEqual(n.commands.cancel({ sessionId: normal.id }), { accepted: true });
  assert.equal(normalCalls.length, 1);
  assert.deepEqual(normalCalls[0], [{ kind: 'user' }, { keepInbox: true }]);
});
