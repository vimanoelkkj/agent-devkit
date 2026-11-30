// Evidence for the P2 decision: bumping a profile's `version` does not require a new
// lockfile schema. The engine writes `<profile>@1.0.0` as a schema token regardless of
// profile.json's version; content changes are detected by per-file SHA-256 instead.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { sync, verify } from '../src/devkit-engine.mjs';

function fixture(t) {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'devkit-profile-version-'));
  t.after(() => fs.rmSync(base, { recursive: true, force: true }));
  const devkitRoot = path.join(base, 'devkit');
  const projectDir = path.join(base, 'project');
  fs.mkdirSync(path.join(devkitRoot, 'profiles/demo/instructions'), { recursive: true });
  fs.mkdirSync(projectDir);
  execFileSync('git', ['init', '--quiet', projectDir]);
  execFileSync('git', ['-C', projectDir, 'config', 'remote.origin.url', 'https://github.com/vimanoelkkj/demo-app.git']);
  fs.writeFileSync(path.join(projectDir, 'package.json'), '{}');
  const profile = version => fs.writeFileSync(path.join(devkitRoot, 'profiles/demo/profile.json'), JSON.stringify({
    name: 'demo', version, skills: [], thirdPartySkills: [], hooks: [], instructions: ['AGENTS.md'], rules: [], agents: [], configs: [], overlays: [],
    discovery: { githubRepository: 'vimanoelkkj/demo-app', homeDirectories: ['dev'], markers: ['package.json'] } }));
  const instruction = text => fs.writeFileSync(path.join(devkitRoot, 'profiles/demo/instructions/AGENTS.md'), text);
  const options = { devkitRoot, projectDir, profile: 'demo' };
  const lock = () => JSON.parse(fs.readFileSync(path.join(devkitRoot, 'state/demo/agent-devkit.lock'), 'utf8'));
  return { profile, instruction, options, lock, projectDir };
}

test('a profile version bump with changed content syncs under the existing lock schema', t => {
  const f = fixture(t);
  f.profile('1.0.0');
  f.instruction('v1\n');
  assert.equal(sync(f.options).blocked, false);
  assert.equal(f.lock().profile, 'demo@1.0.0');
  assert.equal(f.lock().lockfileVersion, '1.0.0');

  f.profile('1.1.0');
  f.instruction('v2\n');
  const result = sync(f.options);
  assert.equal(result.blocked, false);
  assert.equal(result.written, 1, 'the instruction is rewritten; the lock is committed after it');
  assert.equal(fs.readFileSync(path.join(f.projectDir, 'AGENTS.md'), 'utf8'), 'v2\n');
  assert.equal(f.lock().instructions['AGENTS.md'].sha256, createHash('sha256').update('v2\n').digest('hex'));
  assert.equal(f.lock().profile, 'demo@1.0.0', 'schema token is independent of profile.json version');
  assert.equal(f.lock().lockfileVersion, '1.0.0');
  assert.equal(verify(f.options).verified, true);
});

test('a version bump alone changes nothing and the lock bytes are preserved', t => {
  const f = fixture(t);
  f.profile('1.0.0');
  f.instruction('v1\n');
  sync(f.options);
  const lockFile = path.join(f.options.devkitRoot, 'state/demo/agent-devkit.lock');
  const before = fs.readFileSync(lockFile);
  f.profile('2.0.0');
  assert.equal(sync(f.options).written, 0);
  assert.deepEqual(fs.readFileSync(lockFile), before);
});

test('existing locks with a semver profile token remain backwards-compatible and incompatible locks fail', t => {
  const f = fixture(t);
  f.profile('2.0.0');
  f.instruction('v1\n');
  sync(f.options);
  const lockFile = path.join(f.options.devkitRoot, 'state/demo/agent-devkit.lock');
  const lockObj = JSON.parse(fs.readFileSync(lockFile, 'utf8'));
  const compatBytes = Buffer.from(`${JSON.stringify({ ...lockObj, profile: 'demo@2.0.0' }, null, 2)}\n`);
  fs.writeFileSync(lockFile, compatBytes);
  assert.equal(verify(f.options).verified, true);
  assert.equal(sync(f.options).written, 0);
  assert.deepEqual(fs.readFileSync(lockFile), compatBytes);

  for (const bad of [
    { ...lockObj, lockfileVersion: '2.0.0' },
    { ...lockObj, profile: 'other@1.0.0' },
    { ...lockObj, profile: 'demo@v1' },
    { ...lockObj, profile: 'demo' },
  ]) {
    fs.writeFileSync(lockFile, JSON.stringify(bad));
    assert.throws(() => verify(f.options), /Incompatible lockfile/);
    assert.throws(() => sync(f.options), /Incompatible lockfile/);
  }
});
