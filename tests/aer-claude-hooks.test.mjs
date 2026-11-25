// Hook wiring against a fake engine (no real requests). Runs the INSTALLED mod copy.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { install } from '../scripts/aer-claude-adapter.mjs';

const dir = path.join(mkdtempSync(path.join(os.tmpdir(), 'aer-hooks-')), 'mod');
install(dir);
const { register } = await import(pathToFileURL(path.join(dir, 'hooks/register.ts')).href);

function engine(options, { env = undefined, failStore = false } = {}) {
  const hooks = {}; const store = new Map();
  register((name, hook) => { hooks[name] = hook; }, options);
  const $ = { env: { get: async () => env }, store: { get: async k => { if (failStore) throw new Error('x'); return store.get(k); }, set: async (k, v) => { store.set(k, v); } } };
  const passthrough = (_, e) => e;
  return {
    store,
    start: (text, turnId = 't1', extra = {}) => hooks['turn.start']($, { text, turnId, ...extra }, async e => e),
    async step(turnId, effort, index = 0, extra = {}) {
      let seen; const next = async function* (e) { seen = e; };
      for await (const _ of hooks['turn.step']($, { turnId, index, model: 'm', messageCount: 1, effort, ...extra }, next));
      return seen.effort;
    },
    complete: turnId => hooks['turn.complete']($, { turnId }, async e => e),
  };
}
const HIGH = 'Refatore o módulo de autenticação em todo o repositório e remova a dependência antiga';
const MED = 'Atualize a mensagem do botão de salvar';

test('shadow (default) leaves every step untouched', async () => {
  const e = engine({});
  await e.start(HIGH);
  assert.equal(await e.step('t1', 'medium'), 'medium');
});

test('enforce: High then Medium across turns, decision held through the turn', async () => {
  const e = engine({ mode: 'enforce' });
  await e.start(HIGH, 't1');
  assert.equal(await e.step('t1', 'medium', 0), 'high');
  assert.equal(await e.step('t1', 'medium', 1), 'high');
  await e.complete('t1');
  await e.start(MED, 't2');
  assert.equal(await e.step('t2', 'high', 0), 'medium'); // sticky high from the host is corrected
  assert.equal(await e.step('t2', 'medium', 1), 'medium');
});

test('off, subagents, models without effort and stale turns are untouched', async () => {
  const off = engine({ mode: 'off' });
  await off.start(HIGH);
  assert.equal(await off.step('t1', 'medium'), 'medium');
  const e = engine({ mode: 'enforce' });
  await e.start(HIGH, 't1');
  assert.equal(await e.step('t1', undefined), undefined);
  assert.equal(await e.step('t1', 'medium', 0, { agentId: 'sub' }), 'medium');
  assert.equal(await e.step('other', 'medium'), 'medium');
  await e.complete('t1');
  assert.equal(await e.step('t1', 'medium'), 'medium');
});

test('manual overrides: prompt prefix and CLAUDE_CODE_EFFORT_LEVEL', async () => {
  const e = engine({ mode: 'enforce' });
  await e.start('effort=low ' + HIGH);
  assert.equal(await e.step('t1', 'medium'), 'low');
  const pinned = engine({ mode: 'enforce' }, { env: 'xhigh' });
  await pinned.start(HIGH);
  assert.equal(await pinned.step('t1', 'medium'), 'medium');
});

test('failures fall back to the original request', async () => {
  const bad = engine({ mode: 'enforce' }, { env: undefined });
  await bad.start(undefined);
  assert.equal(await bad.step('t1', 'medium'), 'medium');
  const logging = engine({ mode: 'enforce', log: true }, { failStore: true });
  await logging.start(HIGH);
  assert.equal(await logging.step('t1', 'medium'), 'medium'); // log failure never changes the request
});

test('local log is opt-in, bounded and content-free', async () => {
  const off = engine({ mode: 'enforce' }); await off.start(HIGH); await off.step('t1', 'medium');
  assert.equal(off.store.size, 0);
  const on = engine({ mode: 'enforce', log: true });
  await on.start('senha=SEGREDO ' + HIGH);
  for (let i = 0; i < 205; i++) await on.step('t1', 'medium', i);
  const log = on.store.get('aer-log');
  assert.equal(log.length, 200);
  assert.ok(!/SEGREDO|senha/.test(JSON.stringify(log)));
});

test('cleanup', () => rmSync(path.dirname(dir), { recursive: true, force: true }));
