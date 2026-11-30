// Cross-engine parity for policy resolution: the PowerShell engine must return exactly
// what src/devkit-policy.mjs returns, and fail with the same message on the same input.
// DEVKIT_TEST_PWSH may name another PowerShell executable (e.g. powershell.exe 5.1).
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createHash } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { resolvePolicy } from '../src/devkit-policy.mjs';

const repository = path.resolve(import.meta.dirname, '..');
const shell = process.env.DEVKIT_TEST_PWSH || 'pwsh';
const module = path.join(repository, 'src/DevKit.Engine.psm1');
const SYNTHETIC = 'SYNTHETIC TEST POLICY: não é uma política real.\n';
const sha = text => createHash('sha256').update(text).digest('hex');

function root(t, definition, text) {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'devkit-parity-'));
  t.after(() => fs.rmSync(base, { recursive: true, force: true }));
  const dir = path.join(base, 'kit com espaços', 'core/policy/universal');
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, 'policy.json'), JSON.stringify(definition));
  if (text !== undefined) fs.writeFileSync(path.join(dir, 'POLICY.md'), text);
  return path.join(base, 'kit com espaços');
}

function powershell(devkitRoot, ref, content) {
  const script = `$ErrorActionPreference='Stop'; Import-Module $env:DK_MODULE -Force -DisableNameChecking;
    try { $r = Resolve-DevKitPolicy -Ref $env:DK_REF -DevKitRoot $env:DK_ROOT -IncludeContent:($env:DK_CONTENT -eq '1');
      [Console]::OutputEncoding=[Text.Encoding]::UTF8; $r | ConvertTo-Json -Depth 3 -Compress }
    catch { [Console]::Error.WriteLine('ERR:' + $_.Exception.Message); exit 1 }`;
  return spawnSync(shell, ['-NoLogo', '-NoProfile', '-NonInteractive', '-Command', script], {
    encoding: 'utf8', env: { ...process.env, DK_MODULE: module, DK_REF: ref, DK_ROOT: devkitRoot, DK_CONTENT: content ? '1' : '0' } });
}

function node(devkitRoot, ref, content) {
  try { return { ok: resolvePolicy(devkitRoot, ref, { includeContent: content }) }; } catch (e) { return { error: e.message }; }
}

function assertParity(devkitRoot, ref, content = false) {
  const expected = node(devkitRoot, ref, content);
  const actual = powershell(devkitRoot, ref, content);
  if (expected.error) {
    assert.equal(actual.status, 1, `${ref}: PowerShell should fail (${actual.stdout})`);
    assert.equal(actual.stderr.split(/\r?\n/).find(l => l.startsWith('ERR:')), `ERR:${expected.error}`, ref);
  } else {
    assert.equal(actual.status, 0, actual.stderr);
    assert.deepEqual(JSON.parse(actual.stdout), expected.ok, ref);
  }
}

const ratified = (text, over = {}) => ({ schema: 1, id: 'universal', status: 'ratified', version: '1.0.0', file: 'POLICY.md', sha256: sha(text), note: 'x', ...over });
const pending = { schema: 1, id: 'universal', status: 'pending-owner', version: null, file: null, sha256: null, note: 'x' };

test('shipped pending-owner policy: both engines agree', () => {
  assertParity(repository, 'universal');
  assertParity(repository, 'devkit:policy/universal@1.0.0');
});

test('ratified synthetic policy: both engines agree, with and without content', t => {
  const kit = root(t, ratified(SYNTHETIC), SYNTHETIC);
  assertParity(kit, 'universal');
  assertParity(kit, 'devkit:policy/universal@1.0.0', true);
});

test('invalid input and violations fail with the same message in both engines', t => {
  const kit = root(t, ratified(SYNTHETIC), SYNTHETIC);
  for (const ref of ['../x', 'Universal', 'devkit:policy/universal@1', 'devkit:policy/universal@2.0.0', 'missing']) assertParity(kit, ref);
  assertParity(root(t, ratified(SYNTHETIC), SYNTHETIC + 'x'), 'universal');
  assertParity(root(t, { ...pending, extra: 1 }), 'universal');
  assertParity(root(t, { ...pending, version: '1.0.0' }), 'universal');
  assertParity(root(t, ratified(SYNTHETIC, { status: 'draft' }), SYNTHETIC), 'universal');
  assertParity(root(t, ratified(SYNTHETIC, { version: '1.0' }), SYNTHETIC), 'universal');
});
