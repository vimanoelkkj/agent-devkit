// Cross-engine parity for lockfile 1.0.0 vs profile versioning separation.
// DEVKIT_TEST_PWSH may name another PowerShell executable (e.g. powershell.exe 5.1).
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync, spawnSync } from 'node:child_process';
import { sync, verify } from '../src/devkit-engine.mjs';

const repository = path.resolve(import.meta.dirname, '..');
const shell = process.env.DEVKIT_TEST_PWSH || 'pwsh';
const module = path.join(repository, 'src/DevKit.Engine.psm1');

function fixture(t) {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'devkit-ver-parity-'));
  t.after(() => fs.rmSync(base, { recursive: true, force: true }));
  const devkitRoot = path.join(base, 'devkit');
  const projectDir = path.join(base, 'project');
  fs.mkdirSync(path.join(devkitRoot, 'profiles/demo/instructions'), { recursive: true });
  fs.mkdirSync(projectDir);
  execFileSync('git', ['init', '--quiet', projectDir]);
  execFileSync('git', ['-C', projectDir, 'config', 'remote.origin.url', 'https://github.com/vimanoelkkj/demo-app.git']);
  fs.writeFileSync(path.join(projectDir, 'package.json'), '{}');
  const profile = version => fs.writeFileSync(path.join(devkitRoot, 'profiles/demo/profile.json'), JSON.stringify({
    name: 'demo', version, skills: [], thirdPartySkills: [], hooks: [], instructions: ['AGENTS.md'],
    rules: [], agents: [], configs: [], overlays: [],
    discovery: { githubRepository: 'vimanoelkkj/demo-app', homeDirectories: ['dev'], markers: ['package.json'] }
  }));
  const instruction = text => fs.writeFileSync(path.join(devkitRoot, 'profiles/demo/instructions/AGENTS.md'), text);
  const lockFile = path.join(devkitRoot, 'state/demo/agent-devkit.lock');
  return { devkitRoot, projectDir, profile, instruction, lockFile };
}

function runPwsh(action, f) {
  const script = `$ErrorActionPreference='Stop'; Import-Module $env:DK_MODULE -Force -DisableNameChecking;
    try {
      if ($env:DK_ACTION -eq 'sync') { $r = Invoke-DevKitSync -ProjectDir $env:DK_PROJ -Profile 'demo' -DevKitRoot $env:DK_ROOT -NoGitExclude }
      else { $r = Invoke-DevKitVerify -ProjectDir $env:DK_PROJ -Profile 'demo' -DevKitRoot $env:DK_ROOT }
      [Console]::OutputEncoding=[Text.Encoding]::UTF8; $r | ConvertTo-Json -Depth 4 -Compress
    } catch { [Console]::Error.WriteLine('ERR:' + $_.Exception.Message); exit 1 }`;
  return spawnSync(shell, ['-NoLogo', '-NoProfile', '-NonInteractive', '-Command', script], {
    encoding: 'utf8',
    env: { ...process.env, DK_MODULE: module, DK_ACTION: action, DK_PROJ: f.projectDir, DK_ROOT: f.devkitRoot }
  });
}

test('PowerShell engine preserves lockfile 1.0.0 and lock bytes across profile version bumps', t => {
  const f = fixture(t);
  f.profile('1.0.0');
  f.instruction('v1\n');
  const first = runPwsh('sync', f);
  assert.equal(first.status, 0, first.stderr);
  const lock1 = JSON.parse(fs.readFileSync(f.lockFile, 'utf8'));
  assert.equal(lock1.lockfileVersion, '1.0.0');
  assert.equal(lock1.profile, 'demo@1.0.0');

  const before = fs.readFileSync(f.lockFile);
  f.profile('2.0.0');
  const noop = runPwsh('sync', f);
  assert.equal(noop.status, 0, noop.stderr);
  assert.deepEqual(fs.readFileSync(f.lockFile), before);
  assert.equal(verify({ devkitRoot: f.devkitRoot, projectDir: f.projectDir, profile: 'demo' }).verified, true);

  // Backwards-compatible existing lock with profile semver token is accepted by both engines.
  const compatBytes = Buffer.from(`${JSON.stringify({ ...lock1, profile: 'demo@2.0.0' }, null, 2)}\n`);
  fs.writeFileSync(f.lockFile, compatBytes);
  assert.equal(JSON.parse(runPwsh('verify', f).stdout).Verified, true);
  assert.equal(runPwsh('sync', f).status, 0);
  assert.deepEqual(fs.readFileSync(f.lockFile), compatBytes);
  assert.equal(verify({ devkitRoot: f.devkitRoot, projectDir: f.projectDir, profile: 'demo' }).verified, true);

  // Content change under profile 2.1.0 updates under schema 1.0.0, accepted by Node.
  f.profile('2.1.0');
  f.instruction('v2\n');
  const updated = runPwsh('sync', f);
  assert.equal(updated.status, 0, updated.stderr);
  const lock2 = JSON.parse(fs.readFileSync(f.lockFile, 'utf8'));
  assert.equal(lock2.lockfileVersion, '1.0.0');
  assert.equal(lock2.profile, 'demo@1.0.0');
  assert.equal(verify({ devkitRoot: f.devkitRoot, projectDir: f.projectDir, profile: 'demo' }).verified, true);
});

test('PowerShell and Node reject incompatible lockfile versions and mismatched profiles identically', t => {
  const f = fixture(t);
  f.profile('1.0.0');
  f.instruction('v1\n');
  sync({ devkitRoot: f.devkitRoot, projectDir: f.projectDir, profile: 'demo' });
  const baseLock = JSON.parse(fs.readFileSync(f.lockFile, 'utf8'));
  for (const bad of [
    { ...baseLock, lockfileVersion: '2.0.0' },
    { ...baseLock, profile: 'other@1.0.0' },
    { ...baseLock, profile: 'demo@bad' },
  ]) {
    fs.writeFileSync(f.lockFile, JSON.stringify(bad));
    assert.throws(() => verify({ devkitRoot: f.devkitRoot, projectDir: f.projectDir, profile: 'demo' }), /Incompatible lockfile/);
    const pw = runPwsh('verify', f);
    assert.equal(pw.status, 1);
    assert.equal(pw.stderr.split(/\r?\n/).find(l => l.startsWith('ERR:')), 'ERR:Incompatible lockfile');
  }
});
