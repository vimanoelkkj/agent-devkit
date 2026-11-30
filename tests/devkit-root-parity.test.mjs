// Cross-engine parity for portable DevKit checkout resolution.
// DEVKIT_TEST_PWSH may name another PowerShell executable (e.g. powershell.exe 5.1).
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync, spawnSync } from 'node:child_process';
import { resolveDevkitRoot } from '../src/devkit-engine.mjs';

const repository = path.resolve(import.meta.dirname, '..');
const shell = process.env.DEVKIT_TEST_PWSH || 'pwsh';
const module = path.join(repository, 'src/DevKit.Engine.psm1');
const nodeCli = path.join(repository, 'bin/agent-devkit.mjs');
const psCli = path.join(repository, 'bin/agent-devkit.ps1');

function makeCheckout(dir, { origin = 'https://github.com/vimanoelkkj/agent-devkit.git', gitInit = true, registry = { version: '1.0.0', registry: {} } } = {}) {
  for (const rel of ['bin', 'src', 'core/skills', 'core/policy/universal', 'profiles/demo', 'registry']) {
    fs.mkdirSync(path.join(dir, rel), { recursive: true });
  }
  for (const rel of ['bin/agent-devkit.mjs', 'bin/agent-devkit.ps1', 'src/devkit-engine.mjs', 'src/DevKit.Engine.psm1', 'src/devkit-policy.mjs', 'core/policy/universal/policy.json']) {
    fs.copyFileSync(path.join(repository, rel), path.join(dir, rel));
  }
  fs.writeFileSync(path.join(dir, 'registry/third-party.json'), typeof registry === 'string' ? registry : JSON.stringify(registry));
  fs.writeFileSync(path.join(dir, 'profiles/demo/profile.json'), JSON.stringify({ name: 'demo', version: '1.0.0', skills: [] }));
  if (gitInit) {
    execFileSync('git', ['init', '--quiet', dir]);
    if (origin !== null) execFileSync('git', ['-C', dir, 'config', '--local', 'remote.origin.url', origin]);
  }
  return fs.realpathSync.native ? fs.realpathSync.native(dir) : fs.realpathSync(dir);
}

function resolvePwsh({ explicitRoot, env = {}, homeDir }) {
  const script = `$ErrorActionPreference='Stop'; Import-Module $env:DK_MODULE -Force -DisableNameChecking;
    try {
      $envMap = @{}
      if ($env:DK_ENV_SET -eq '1') { $envMap['AGENT_DEVKIT_HOME'] = $env:DK_ENV_VAL }
      $p = @{ Env = $envMap }
      if ($env:DK_HAS_EXP -eq '1') { $p['ExplicitRoot'] = $env:DK_EXP }
      if ($env:DK_HAS_HOME -eq '1') { $p['HomeDir'] = $env:DK_HOME }
      $r = Resolve-DevKitRoot @p
      [Console]::OutputEncoding=[Text.Encoding]::UTF8; $r | ConvertTo-Json -Depth 3 -Compress
    } catch { [Console]::Error.WriteLine('ERR:' + $_.Exception.Message); exit 1 }`;
  return spawnSync(shell, ['-NoLogo', '-NoProfile', '-NonInteractive', '-Command', script], {
    encoding: 'utf8',
    env: {
      ...process.env,
      DK_MODULE: module,
      DK_HAS_EXP: explicitRoot !== undefined ? '1' : '0',
      DK_EXP: explicitRoot ?? '',
      DK_ENV_SET: Object.hasOwn(env, 'AGENT_DEVKIT_HOME') && env.AGENT_DEVKIT_HOME !== undefined ? '1' : '0',
      DK_ENV_VAL: env.AGENT_DEVKIT_HOME ?? '',
      DK_HAS_HOME: homeDir !== undefined ? '1' : '0',
      DK_HOME: homeDir ?? '',
    },
  });
}

function assertParity(opts) {
  let expected;
  try {
    expected = { ok: resolveDevkitRoot(opts) };
  } catch (e) {
    expected = { error: e.message };
  }
  const actual = resolvePwsh(opts);
  if (expected.error) {
    assert.equal(actual.status, 1, `PowerShell should fail: ${actual.stdout}`);
    assert.equal(actual.stderr.split(/\r?\n/).find(l => l.startsWith('ERR:')), `ERR:${expected.error}`);
  } else {
    assert.equal(actual.status, 0, actual.stderr);
    assert.deepEqual(JSON.parse(actual.stdout), expected.ok);
  }
}

test('Node and PowerShell agree on resolution order, canonical path, and error messages', t => {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'devkit-root-parity-'));
  t.after(() => fs.rmSync(base, { recursive: true, force: true }));
  const explicit = makeCheckout(path.join(base, 'explicit'));
  const envRoot = makeCheckout(path.join(base, 'env-kit'));
  const home = path.join(base, 'home');
  const devRoot = makeCheckout(path.join(home, 'dev/agent-devkit'));
  const projRoot = makeCheckout(path.join(home, 'Projetos/agent-devkit'));
  const foreign = makeCheckout(path.join(base, 'foreign'), { origin: 'https://github.com/evil/agent-devkit.git' });
  const noGit = makeCheckout(path.join(base, 'no-git'), { gitInit: false });
  const badReg = makeCheckout(path.join(base, 'bad-reg'), { registry: '{bad' });

  assertParity({ explicitRoot: explicit, env: { AGENT_DEVKIT_HOME: envRoot }, homeDir: home });
  assertParity({ env: { AGENT_DEVKIT_HOME: envRoot }, homeDir: home });
  assertParity({ env: {}, homeDir: home });

  fs.rmSync(devRoot, { recursive: true, force: true });
  assertParity({ env: {}, homeDir: home });

  fs.rmSync(projRoot, { recursive: true, force: true });
  assertParity({ env: {}, homeDir: home });

  for (const bad of ['', path.join(base, 'missing'), foreign, noGit, badReg]) {
    assertParity({ explicitRoot: bad, env: { AGENT_DEVKIT_HOME: envRoot }, homeDir: home });
    assertParity({ env: { AGENT_DEVKIT_HOME: bad }, homeDir: home });
  }
});

test('CLI devkit resolve parity between agent-devkit.mjs and agent-devkit.ps1', t => {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'devkit-root-cli-parity-'));
  t.after(() => fs.rmSync(base, { recursive: true, force: true }));
  const home = path.join(base, 'home');
  const devKit = makeCheckout(path.join(home, 'dev/agent-devkit'));
  const env = { ...process.env, HOME: home, USERPROFILE: home };
  delete env.AGENT_DEVKIT_HOME;

  const n = spawnSync(process.execPath, [nodeCli, 'devkit', 'resolve'], { encoding: 'utf8', env });
  const p = spawnSync(shell, ['-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', psCli, 'devkit', 'resolve'], { encoding: 'utf8', env });
  assert.equal(n.status, 0, n.stderr);
  assert.equal(p.status, 0, p.stderr);
  assert.deepEqual(JSON.parse(p.stdout), JSON.parse(n.stdout));
  assert.equal(JSON.parse(p.stdout).devkitRoot, devKit);
});
