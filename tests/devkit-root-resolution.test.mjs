import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createHash } from 'node:crypto';
import { execFileSync, spawnSync } from 'node:child_process';
import { resolveDevkitRoot, validateDevkitCheckout } from '../src/devkit-engine.mjs';
import { needs } from './support/capabilities.mjs';

const repository = path.resolve(import.meta.dirname, '..');
const cli = path.join(repository, 'bin/agent-devkit.mjs');
const sha = bytes => createHash('sha256').update(bytes).digest('hex');

function makeCheckout(dir, {
  origin = 'https://github.com/vimanoelkkj/agent-devkit.git',
  gitInit = true,
  policy = null,
  policyText = null,
  registry = { version: '1.0.0', registry: {} },
} = {}) {
  for (const rel of ['bin', 'src', 'core/skills', 'core/policy/universal', 'profiles/demo', 'registry']) {
    fs.mkdirSync(path.join(dir, rel), { recursive: true });
  }
  fs.copyFileSync(path.join(repository, 'bin/agent-devkit.mjs'), path.join(dir, 'bin/agent-devkit.mjs'));
  fs.copyFileSync(path.join(repository, 'bin/agent-devkit.ps1'), path.join(dir, 'bin/agent-devkit.ps1'));
  fs.copyFileSync(path.join(repository, 'src/devkit-engine.mjs'), path.join(dir, 'src/devkit-engine.mjs'));
  fs.copyFileSync(path.join(repository, 'src/DevKit.Engine.psm1'), path.join(dir, 'src/DevKit.Engine.psm1'));
  fs.copyFileSync(path.join(repository, 'src/devkit-policy.mjs'), path.join(dir, 'src/devkit-policy.mjs'));
  const shippedPolicy = fs.readFileSync(path.join(repository, 'core/policy/universal/policy.json'), 'utf8');
  fs.writeFileSync(path.join(dir, 'core/policy/universal/policy.json'), policy ? JSON.stringify(policy) : shippedPolicy);
  if (policyText !== null) fs.writeFileSync(path.join(dir, 'core/policy/universal/POLICY.md'), policyText);
  fs.writeFileSync(path.join(dir, 'registry/third-party.json'), typeof registry === 'string' ? registry : JSON.stringify(registry));
  fs.writeFileSync(path.join(dir, 'profiles/demo/profile.json'), JSON.stringify({ name: 'demo', version: '1.0.0', skills: [] }));
  fs.writeFileSync(path.join(dir, 'core/skills/.gitkeep'), '');
  if (gitInit) {
    execFileSync('git', ['init', '--quiet', dir]);
    if (origin !== null) execFileSync('git', ['-C', dir, 'config', '--local', 'remote.origin.url', origin]);
  }
  return fs.realpathSync.native ? fs.realpathSync.native(dir) : fs.realpathSync(dir);
}

test('resolves DevKit checkout in strict precedence: explicit > AGENT_DEVKIT_HOME > $HOME/dev > $HOME/Projetos', t => {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'devkit-root-order-'));
  t.after(() => fs.rmSync(base, { recursive: true, force: true }));
  const explicit = makeCheckout(path.join(base, 'explicit'));
  const envRoot = makeCheckout(path.join(base, 'env-kit'));
  const home = path.join(base, 'home');
  const devRoot = makeCheckout(path.join(home, 'dev/agent-devkit'));
  const projRoot = makeCheckout(path.join(home, 'Projetos/agent-devkit'));

  assert.deepEqual(resolveDevkitRoot({
    explicitRoot: explicit,
    env: { AGENT_DEVKIT_HOME: envRoot, HOME: home },
    homeDir: home,
  }), { devkitRoot: explicit, source: 'explicit', repository: 'vimanoelkkj/agent-devkit' });

  assert.deepEqual(resolveDevkitRoot({
    env: { AGENT_DEVKIT_HOME: envRoot, HOME: home },
    homeDir: home,
  }), { devkitRoot: envRoot, source: 'env', repository: 'vimanoelkkj/agent-devkit' });

  assert.deepEqual(resolveDevkitRoot({ env: {}, homeDir: home }), {
    devkitRoot: devRoot, source: 'home:dev', repository: 'vimanoelkkj/agent-devkit',
  });

  fs.rmSync(devRoot, { recursive: true, force: true });
  assert.deepEqual(resolveDevkitRoot({ env: {}, homeDir: home }), {
    devkitRoot: projRoot, source: 'home:Projetos', repository: 'vimanoelkkj/agent-devkit',
  });

  fs.rmSync(projRoot, { recursive: true, force: true });
  assert.throws(
    () => resolveDevkitRoot({ env: {}, homeDir: home }),
    /Agent DevKit checkout not found \(checked AGENT_DEVKIT_HOME, \$HOME\/dev\/agent-devkit, \$HOME\/Projetos\/agent-devkit\)/
  );
});

test('accepts SSH origins and linked Git worktree checkouts', t => {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'devkit-root-wt-'));
  t.after(() => fs.rmSync(base, { recursive: true, force: true }));
  const sshCheckout = makeCheckout(path.join(base, 'ssh-kit'), { origin: 'git@github.com:vimanoelkkj/agent-devkit.git' });
  assert.equal(validateDevkitCheckout(sshCheckout), sshCheckout);

  const mainRepo = makeCheckout(path.join(base, 'main-kit'), { origin: 'ssh://git@github.com/vimanoelkkj/agent-devkit.git' });
  execFileSync('git', ['-C', mainRepo, 'add', '.']);
  execFileSync('git', ['-C', mainRepo, '-c', 'user.name=t', '-c', 'user.email=t@t', 'commit', '-q', '-m', 'init']);
  const wt = path.join(base, 'wt-kit');
  execFileSync('git', ['-C', mainRepo, 'worktree', 'add', '-q', '-b', 'wt', wt]);
  const realWt = fs.realpathSync.native ? fs.realpathSync.native(wt) : fs.realpathSync(wt);
  assert.equal(validateDevkitCheckout(wt), realWt);
});

test('does not fall back silently when explicit root or AGENT_DEVKIT_HOME or existing candidate is invalid', t => {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'devkit-root-nofb-'));
  t.after(() => fs.rmSync(base, { recursive: true, force: true }));
  const home = path.join(base, 'home');
  const validEnv = makeCheckout(path.join(base, 'valid-env'));
  const validDev = makeCheckout(path.join(home, 'dev/agent-devkit'));
  const validProj = makeCheckout(path.join(home, 'Projetos/agent-devkit'));
  const badOrigin = makeCheckout(path.join(base, 'foreign'), { origin: 'https://github.com/evil/agent-devkit.git' });
  const noGit = makeCheckout(path.join(base, 'no-git'), { gitInit: false });
  const badRegistry = makeCheckout(path.join(base, 'bad-reg'), { registry: '{broken' });
  const badPolicy = makeCheckout(path.join(base, 'bad-pol'), {
    policy: { schema: 1, id: 'universal', status: 'ratified', version: '1.0.0', file: 'POLICY.md', sha256: sha('real'), note: 'x' },
    policyText: 'tampered',
  });

  // Invalid explicit root never falls back to valid AGENT_DEVKIT_HOME or $HOME/dev.
  for (const explicitRoot of ['', '   ', path.join(base, 'missing'), badOrigin, noGit, badRegistry, badPolicy, path.join(validEnv, 'src')]) {
    assert.throws(() => resolveDevkitRoot({
      explicitRoot,
      env: { AGENT_DEVKIT_HOME: validEnv, HOME: home },
      homeDir: home,
    }));
  }

  // Invalid AGENT_DEVKIT_HOME never falls back to valid $HOME/dev or $HOME/Projetos.
  for (const envRoot of ['', '   ', path.join(base, 'missing'), badOrigin, noGit, badRegistry, badPolicy]) {
    assert.throws(() => resolveDevkitRoot({
      env: { AGENT_DEVKIT_HOME: envRoot, HOME: home },
      homeDir: home,
    }));
  }

  // Existing invalid $HOME/dev/agent-devkit fails closed instead of falling back to $HOME/Projetos.
  fs.writeFileSync(path.join(validDev, 'registry/third-party.json'), '{"notRegistry":true}');
  assert.throws(() => resolveDevkitRoot({ env: {}, homeDir: home }), /Invalid DevKit registry/);
  assert.equal(validateDevkitCheckout(validProj), validProj);
});

test('rejects symlinks in DevKit root, parent directory, .git, and integrity files', { skip: needs('symlink') }, t => {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'devkit-root-sym-'));
  t.after(() => fs.rmSync(base, { recursive: true, force: true }));
  const realKit = makeCheckout(path.join(base, 'real'));
  const home = path.join(base, 'home');
  fs.mkdirSync(path.join(home, 'dev'), { recursive: true });
  makeCheckout(path.join(home, 'Projetos/agent-devkit'));
  const linkKit = path.join(home, 'dev/agent-devkit');
  fs.symlinkSync(realKit, linkKit, 'dir');

  assert.throws(() => resolveDevkitRoot({ explicitRoot: linkKit, homeDir: home }), /Symlink rejected/);
  assert.throws(() => resolveDevkitRoot({ env: {}, homeDir: home }), /Symlink rejected/);

  fs.rmSync(linkKit);
  const brokenKit = makeCheckout(path.join(base, 'broken-sym-file'));
  fs.rmSync(path.join(brokenKit, 'registry/third-party.json'));
  fs.symlinkSync(path.join(realKit, 'registry/third-party.json'), path.join(brokenKit, 'registry/third-party.json'));
  assert.throws(() => validateDevkitCheckout(brokenKit), /Symlink rejected/);
});

test('CLI devkit resolve and --devkit-root / AGENT_DEVKIT_HOME enforce strict validation without fallback', t => {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'devkit-root-cli-'));
  t.after(() => fs.rmSync(base, { recursive: true, force: true }));
  const home = path.join(base, 'home');
  const devKit = makeCheckout(path.join(home, 'dev/agent-devkit'));
  const envKit = makeCheckout(path.join(base, 'env-kit'));
  const run = (args, extraEnv = {}) => spawnSync(process.execPath, [cli, ...args], {
    encoding: 'utf8',
    env: { ...process.env, HOME: home, USERPROFILE: home, ...extraEnv },
  });

  const homeRes = run(['devkit', 'resolve']);
  assert.equal(homeRes.status, 0, homeRes.stderr);
  assert.deepEqual(JSON.parse(homeRes.stdout), { devkitRoot: devKit, source: 'home:dev', repository: 'vimanoelkkj/agent-devkit' });

  const envRes = run(['devkit', 'resolve'], { AGENT_DEVKIT_HOME: envKit });
  assert.equal(envRes.status, 0, envRes.stderr);
  assert.deepEqual(JSON.parse(envRes.stdout), { devkitRoot: envKit, source: 'env', repository: 'vimanoelkkj/agent-devkit' });

  const explicitRes = run(['devkit', 'resolve', '--devkit-root', devKit], { AGENT_DEVKIT_HOME: envKit });
  assert.equal(explicitRes.status, 0, explicitRes.stderr);
  assert.deepEqual(JSON.parse(explicitRes.stdout), { devkitRoot: devKit, source: 'explicit', repository: 'vimanoelkkj/agent-devkit' });

  const pol = run(['policy', 'resolve', 'universal', '--devkit-root', envKit]);
  assert.equal(pol.status, 3, pol.stderr);
  assert.equal(JSON.parse(pol.stdout).status, 'pending-owner');

  const badExplicit = run(['devkit', 'resolve', '--devkit-root', path.join(base, 'missing')], { AGENT_DEVKIT_HOME: envKit });
  assert.equal(badExplicit.status, 1);

  const emptyExplicit = run(['devkit', 'resolve', '--devkit-root', ''], { AGENT_DEVKIT_HOME: envKit });
  assert.equal(emptyExplicit.status, 1);

  const badEnv = run(['profile', 'show', 'demo'], { AGENT_DEVKIT_HOME: path.join(base, 'missing') });
  assert.equal(badEnv.status, 1);
});
