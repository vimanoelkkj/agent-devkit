import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, writeFileSync, existsSync, readFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { decideTurn, planStep, parseMode, logRecord } from '../src/aer-claude-core.mjs';
import { install, uninstall, status, defaultTarget } from '../scripts/aer-claude-adapter.mjs';

const enforce = text => decideTurn({ text, mode: 'enforce' });

test('mode parsing: shadow is the default and invalid values never enforce', () => {
  for (const v of [undefined, null, '', 'enforcex', 5, {}]) assert.equal(parseMode(v), 'shadow');
  assert.equal(parseMode(' Enforce '), 'enforce');
  assert.equal(parseMode('off'), 'off');
});

test('off: no classification and no change', () => {
  const d = decideTurn({ text: 'Apague o banco de producao', mode: 'off' });
  assert.equal(d.status, 'off');
  assert.equal(planStep({ decision: d, hostEffort: 'medium' }).action, 'skip');
});

test('shadow recommends but never changes the step', () => {
  const d = decideTurn({ text: 'Implemente autenticação com tokens JWT', mode: 'shadow' });
  assert.equal(d.effort, 'high');
  assert.deepEqual(planStep({ decision: d, hostEffort: 'medium' }), { action: 'shadow', reason: 'recommendation-only' });
  assert.equal(decideTurn({ text: 'Mostre git status' }).mode, 'shadow');
});

test('enforce applies the classifier level only where it differs', () => {
  const d = enforce('Implemente autenticação com tokens JWT');
  assert.deepEqual(planStep({ decision: d, hostEffort: 'medium' }), { action: 'apply', effort: 'high', reason: 'enforce' });
  assert.equal(planStep({ decision: d, hostEffort: 'high' }).reason, 'already-applied');
});

test('High -> Medium transition: the decision is per turn and never sticky', () => {
  const high = enforce('Refatore o módulo de autenticação em todo o repositório');
  const medium = enforce('Atualize a mensagem do botão de salvar');
  assert.equal(high.effort, 'high');
  assert.equal(medium.effort, 'medium');
  assert.equal(planStep({ decision: high, hostEffort: 'medium' }).effort, 'high');
  // the next turn's first step may still carry a high left over by the host
  assert.equal(planStep({ decision: medium, hostEffort: 'high' }).effort, 'medium');
  assert.equal(planStep({ decision: medium, hostEffort: 'medium' }).action, 'skip');
});

test('manual overrides win: prompt prefix, then user-pinned env level', () => {
  const d = decideTurn({ text: 'effort=low Apague o banco de dados de produção', mode: 'enforce' });
  assert.equal(d.source, 'prompt-override');
  assert.equal(d.effort, 'low');
  assert.equal(planStep({ decision: d, hostEffort: 'medium' }).effort, 'low');
  const pinned = decideTurn({ text: 'Apague o banco de dados de produção', mode: 'enforce', envLevel: 'xhigh' });
  assert.equal(pinned.source, 'user-pinned');
  assert.equal(planStep({ decision: pinned, hostEffort: 'medium' }).reason, 'user-pinned');
  assert.equal(decideTurn({ text: 'Mostre git status', mode: 'enforce', envLevel: 'auto' }).source, 'rules');
});

test('model support: no effort, unsupported level, invalid host value', () => {
  const d = enforce('Implemente autenticação com tokens JWT');
  assert.equal(planStep({ decision: d, hostEffort: undefined }).reason, 'model-without-effort');
  assert.equal(planStep({ decision: d, hostEffort: 'medium', supported: ['low', 'medium'] }).reason, 'level-unsupported');
  assert.equal(planStep({ decision: d, hostEffort: null }).reason, 'invalid-host-effort');
});

test('failures fall back to the original configuration', () => {
  for (const text of [undefined, null, 42, {}]) {
    const d = decideTurn({ text, mode: 'enforce' });
    assert.equal(d.status, 'fallback');
    assert.equal(planStep({ decision: d, hostEffort: 'medium' }).action, 'skip');
  }
  assert.equal(decideTurn().status, 'fallback');
  assert.equal(planStep().action, 'skip');
  assert.equal(planStep({ decision: { status: 'ok', mode: 'enforce', effort: 'ultra' }, hostEffort: 'medium' }).reason, 'no-valid-decision');
});

test('log records carry codes only, never prompt text', () => {
  const d = enforce('senha=SEGREDO123 Implemente autenticação');
  const json = JSON.stringify(logRecord({ turnId: 'abcdef1234567890', index: 0, decision: d, hostEffort: 'medium', plan: planStep({ decision: d, hostEffort: 'medium' }) }));
  assert.ok(!/SEGREDO|senha|autentica/.test(json));
});

test('install/uninstall are reversible, path-independent and refuse foreign data', () => {
  const dir = path.join(mkdtempSync(path.join(os.tmpdir(), 'aer-')), 'mod');
  assert.ok(defaultTarget({ CLAUDE_CONFIG_DIR: 'cfg' }).split(path.sep).join('/').startsWith('cfg/agent-devkit/mods/'));
  assert.equal(install(dir, { dryRun: true }).dryRun, true);
  assert.equal(existsSync(dir), false);
  install(dir);
  assert.ok(existsSync(path.join(dir, 'hooks/lib/effort-classifier.mjs')));
  const text = readFileSync(path.join(dir, 'hooks/register.ts'), 'utf8') + readFileSync(path.join(dir, '.claude-plugin/plugin.json'), 'utf8');
  assert.ok(!/Users|zzzzz|C:\\/.test(text));
  assert.equal(status(dir).installed, true);
  const mk = path.join(path.dirname(dir), '.claude-plugin/marketplace.json');
  const manifest = JSON.parse(readFileSync(mk, 'utf8'));
  assert.equal(manifest.name, 'aer-local');
  assert.equal(manifest.plugins[0].name, 'aer-claude');
  assert.equal(manifest.plugins[0].source, `./${path.basename(defaultTarget())}`); // resolves beside the default target
  writeFileSync(path.join(dir, 'mine.txt'), 'x');
  assert.throws(() => uninstall(dir), /modified-or-foreign/);
  assert.ok(existsSync(dir));
  assert.equal(uninstall(dir, { force: true }).removed, true);
  assert.equal(existsSync(dir), false);
  assert.equal(existsSync(mk), false);
  assert.equal(uninstall(dir).reason, 'absent');
  const other = mkdtempSync(path.join(os.tmpdir(), 'aer-'));
  assert.throws(() => uninstall(other), /not-managed/);
  assert.throws(() => install(other), /target-exists-unmanaged/);
});
