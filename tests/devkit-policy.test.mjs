import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createHash } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { parsePolicyRef, resolvePolicy } from '../src/devkit-policy.mjs';
import { needs } from './support/capabilities.mjs';

const repository = path.resolve(import.meta.dirname, '..');
const sha = bytes => createHash('sha256').update(bytes).digest('hex');
// Synthetic text only: tests never contain or imitate the real universal policy.
const SYNTHETIC = 'SYNTHETIC TEST POLICY: not a real policy.\n';

function devkit(t, { name = 'devkit', definition, text } = {}) {
  const root = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'devkit-policy-')), name);
  t.after(() => fs.rmSync(path.dirname(root), { recursive: true, force: true }));
  const dir = path.join(root, 'core/policy/universal');
  fs.mkdirSync(dir, { recursive: true });
  fs.cpSync(path.join(repository, 'src/devkit-policy.mjs'), path.join(root, 'src/devkit-policy.mjs'), { recursive: true });
  fs.cpSync(path.join(repository, 'bin/agent-devkit.mjs'), path.join(root, 'bin/agent-devkit.mjs'));
  fs.cpSync(path.join(repository, 'src/devkit-engine.mjs'), path.join(root, 'src/devkit-engine.mjs'));
  const shipped = JSON.parse(fs.readFileSync(path.join(repository, 'core/policy/universal/policy.json'), 'utf8'));
  const body = definition ?? shipped;
  fs.writeFileSync(path.join(dir, 'policy.json'), JSON.stringify(body));
  if (text !== undefined) fs.writeFileSync(path.join(dir, 'POLICY.md'), text);
  return { root, dir };
}
const ratified = (overrides = {}) => ({ schema: 1, id: 'universal', status: 'ratified', version: '1.0.0', file: 'POLICY.md', sha256: sha(SYNTHETIC), note: 'synthetic', ...overrides });
const pending = (overrides = {}) => ({ schema: 1, id: 'universal', status: 'pending-owner', version: null, file: null, sha256: null, note: 'synthetic', ...overrides });

test('the shipped universal policy is pending-owner: unavailable, never substituted', () => {
  const result = resolvePolicy(repository, 'universal', { includeContent: true });
  assert.deepEqual(result, { ref: 'devkit:policy/universal', id: 'universal', status: 'pending-owner', available: false, version: null, sha256: null,
    reason: 'Policy content is not available: pending-owner. Do not substitute another policy.' });
  assert.equal(fs.existsSync(path.join(repository, 'core/policy/universal/POLICY.md')), false);
});

test('references: bare id and logical form, nothing path-like', () => {
  assert.deepEqual(parsePolicyRef('universal'), { id: 'universal', version: null });
  assert.deepEqual(parsePolicyRef('devkit:policy/universal@1.2.3'), { id: 'universal', version: '1.2.3' });
  for (const bad of ['', '../universal', 'a/b', 'C:/policy', '/etc/passwd', 'Universal', 'devkit:policy/universal@1', 'devkit:policy/universal@01.0.0', 'devkit:policy/../x', 'universal ', 5, null]) {
    assert.throws(() => parsePolicyRef(bad), /Invalid policy/, `accepted ${JSON.stringify(bad)}`);
  }
});

test('ratified policy resolves deterministically with its hash and optional content', t => {
  const { root } = devkit(t, { definition: ratified(), text: SYNTHETIC });
  const a = resolvePolicy(root, 'universal');
  assert.deepEqual(a, { ref: 'devkit:policy/universal@1.0.0', id: 'universal', status: 'ratified', available: true, version: '1.0.0', sha256: sha(SYNTHETIC) });
  assert.deepEqual(resolvePolicy(root, 'devkit:policy/universal@1.0.0'), a);
  assert.equal(resolvePolicy(root, 'universal', { includeContent: true }).content, SYNTHETIC);
  assert.throws(() => resolvePolicy(root, 'devkit:policy/universal@2.0.0'), /at version 1\.0\.0, not 2\.0\.0/);
});

test('integrity, shape and status violations fail closed', t => {
  const cases = [
    ['tampered content', ratified(), SYNTHETIC + 'x', /integrity/],
    ['missing content file', ratified(), undefined, /not found/],
    ['wrong hash', ratified({ sha256: 'a'.repeat(64) }), SYNTHETIC, /integrity/],
    ['bad version', ratified({ version: '1.0' }), SYNTHETIC, /semver/],
    ['other file name', ratified({ file: '../POLICY.md' }), SYNTHETIC, /POLICY\.md/],
    ['unknown status', ratified({ status: 'draft' }), SYNTHETIC, /Unsupported policy status/],
    ['extra key', { ...pending(), extra: 1 }, undefined, /exactly/],
    ['missing key', (({ note, ...rest }) => rest)(pending()), undefined, /exactly/],
    ['pending with version', pending({ version: '1.0.0' }), undefined, /must not declare/],
    ['pending with hash', pending({ sha256: 'a'.repeat(64) }), undefined, /must not declare/],
    ['id mismatch', pending({ id: 'other' }), undefined, /id mismatch/],
    ['schema 2', pending({ schema: 2 }), undefined, /schema/],
  ];
  for (const [label, definition, text, pattern] of cases) {
    const { root } = devkit(t, { definition, text });
    assert.throws(() => resolvePolicy(root, 'universal'), pattern, label);
  }
  const { root, dir } = devkit(t, { definition: pending() });
  fs.writeFileSync(path.join(dir, 'policy.json'), '{ not json');
  assert.throws(() => resolvePolicy(root, 'universal'), /Invalid policy\.json/);
  assert.throws(() => resolvePolicy(root, 'missing'), /not found/);
});

test('a symlinked policy file is rejected', { skip: needs('symlink') }, t => {
  const { root, dir } = devkit(t, { definition: ratified(), text: SYNTHETIC });
  const outside = path.join(path.dirname(root), 'outside.md');
  fs.writeFileSync(outside, SYNTHETIC);
  fs.rmSync(path.join(dir, 'POLICY.md'));
  fs.symlinkSync(outside, path.join(dir, 'POLICY.md'));
  assert.throws(() => resolvePolicy(root, 'universal'), /Symlink/);
});

test('resolution is independent of cwd, user name, spaces and non-ASCII paths', t => {
  const expected = resolvePolicy(repository, 'universal');
  for (const name of ['agent-devkit', 'Kit com espaços', 'kit-ünï-çödé', 'a'.repeat(40)]) {
    const { root } = devkit(t, { name, definition: pending(), text: undefined });
    fs.writeFileSync(path.join(root, 'core/policy/universal/policy.json'), fs.readFileSync(path.join(repository, 'core/policy/universal/policy.json')));
    const elsewhere = fs.mkdtempSync(path.join(os.tmpdir(), 'devkit-cwd-'));
    t.after(() => fs.rmSync(elsewhere, { recursive: true, force: true }));
    const run = spawnSync(process.execPath, [path.join(root, 'bin/agent-devkit.mjs'), 'policy', 'resolve', 'devkit:policy/universal'], { cwd: elsewhere, encoding: 'utf8' });
    assert.equal(run.status, 3, run.stderr);
    assert.deepEqual(JSON.parse(run.stdout), expected);
    assert.equal(run.stdout.includes(root), false, 'output must not leak the DevKit location');
  }
});

test('CLI: exit 0 with content for ratified, 3 for pending-owner, 1 for invalid input', t => {
  const run = (root, ...args) => spawnSync(process.execPath, [path.join(root, 'bin/agent-devkit.mjs'), 'policy', ...args], { encoding: 'utf8' });
  const ok = devkit(t, { definition: ratified(), text: SYNTHETIC });
  const withContent = run(ok.root, 'resolve', 'universal', '--content');
  assert.equal(withContent.status, 0, withContent.stderr);
  assert.equal(JSON.parse(withContent.stdout).content, SYNTHETIC);
  assert.equal(JSON.parse(run(ok.root, 'resolve', 'universal').stdout).content, undefined);
  assert.equal(run(devkit(t, { definition: pending() }).root, 'resolve', 'universal').status, 3);
  for (const args of [[], ['resolve'], ['resolve', '../x'], ['resolve', 'universal', '--other'], ['show', 'universal']]) {
    assert.equal(run(ok.root, ...args).status, 1, args.join(' '));
  }
});
