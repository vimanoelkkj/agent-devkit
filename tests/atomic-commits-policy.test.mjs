import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { sync, verify } from '../src/devkit-engine.mjs';

const root = path.resolve(import.meta.dirname, '..');

function assertAtomicCommitPolicy(content, label) {
  assert.match(content, /## Atomic Commits & CI Recovery/, `${label}: missing heading`);
  const patterns = [
    [/at[oô]mic/i, 'atomic commits'],
    [/sem[aâ]ntic/i, 'semantic commits'],
    [/gate/i, 'local gates before push'],
    [/commit respons[aá]vel|commit exato|responsible commit/i, 'identify responsible commit'],
    [/amend.*fixup|fixup.*autosquash/is, 'amend or fixup/autosquash'],
    [/emenda desnecess[aá]rios|unnecessary follow-up/i, 'avoid unnecessary fixup commits'],
    [/semanticamente independentes|semantically independent/i, 'preserve independent changes'],
    [/enfraquecimento de testes|weaken tests/i, 'forbid weakening tests'],
    [/infraestrutura|infrastructure/i, 'transient infrastructure handling'],
    [/force-with-lease/i, 'restricted force-with-lease'],
    [/main.*(protegidas|protected)/is, 'forbid rewriting main/protected/releases'],
    [/SHA definitivo|final published SHA/i, 'confirm green CI on final SHA'],
  ];
  for (const [rx, desc] of patterns) {
    assert.match(content, rx, `${label}: missing clause (${desc})`);
  }
}

function initGitConsumer(t, originUrl, prefix) {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), prefix));
  t.after(() => fs.rmSync(tmp, { recursive: true, force: true }));
  const devkitRoot = path.join(tmp, 'devkit');
  const projectDir = path.join(tmp, 'project');
  fs.cpSync(path.join(root, 'core'), path.join(devkitRoot, 'core'), { recursive: true });
  fs.cpSync(path.join(root, 'profiles'), path.join(devkitRoot, 'profiles'), { recursive: true });
  fs.mkdirSync(projectDir);
  execFileSync('git', ['init', '--quiet', projectDir]);
  execFileSync('git', ['-C', projectDir, 'config', 'remote.origin.url', originUrl]);
  fs.writeFileSync(path.join(projectDir, 'package.json'), '{}');
  return { devkitRoot, projectDir };
}

test('core AI_RULES.md defines Atomic Commits & CI Recovery and propagates via core fallback', t => {
  const corePolicyPath = path.join(root, 'core/instructions/AI_RULES.md');
  const corePolicy = fs.readFileSync(corePolicyPath, 'utf8');
  assertAtomicCommitPolicy(corePolicy, 'core/instructions/AI_RULES.md');

  const { devkitRoot, projectDir } = initGitConsumer(
    t,
    'https://github.com/vimanoelkkj/example-app.git',
    'policy-core-'
  );
  fs.mkdirSync(path.join(devkitRoot, 'profiles/generic-core'), { recursive: true });
  fs.writeFileSync(
    path.join(devkitRoot, 'profiles/generic-core/profile.json'),
    JSON.stringify({
      name: 'generic-core',
      version: '1.0.0',
      skills: ['minimal-diff'],
      instructions: ['AI_RULES.md'],
      targets: { skills: ['.agents/skills', '.claude/skills'] },
    })
  );

  const res = sync({ devkitRoot, projectDir, profile: 'generic-core' });
  assert.equal(res.blocked, false);
  assert.equal(verify({ devkitRoot, projectDir, profile: 'generic-core' }).verified, true);
  assert.equal(
    fs.readFileSync(path.join(projectDir, 'AI_RULES.md'), 'utf8'),
    corePolicy
  );
  const lock = JSON.parse(fs.readFileSync(res.lockPath, 'utf8'));
  assert.equal(lock.instructions['AI_RULES.md'].source, 'core');
});

test('chopp-delivery profile propagates Atomic Commits & CI Recovery into generated AI_RULES.md', t => {
  const { devkitRoot, projectDir } = initGitConsumer(
    t,
    'https://github.com/vimanoelkkj/chopp-delivery.git',
    'policy-chopp-'
  );
  const opts = { devkitRoot, projectDir, profile: 'chopp-delivery', stateScope: 'checkout' };
  const res = sync(opts);
  assert.equal(res.blocked, false);
  assert.equal(verify(opts).verified, true);

  const generated = fs.readFileSync(path.join(projectDir, 'AI_RULES.md'), 'utf8');
  assertAtomicCommitPolicy(generated, 'chopp-delivery AI_RULES.md');
  assert.match(fs.readFileSync(path.join(projectDir, 'AGENTS.md'), 'utf8'), /AI_RULES\.md/);
  assert.match(fs.readFileSync(path.join(projectDir, 'CLAUDE.md'), 'utf8'), /@AI_RULES\.md/);
});

test('rp-doces profile propagates Atomic Commits & CI Recovery into AGENTS.md and CLAUDE.md while preserving harness markers', () => {
  for (const file of ['AGENTS.md', 'CLAUDE.md']) {
    const content = fs.readFileSync(path.join(root, 'profiles/rp-doces/instructions', file), 'utf8');
    assertAtomicCommitPolicy(content, `rp-doces ${file}`);
  }
  const claude = fs.readFileSync(path.join(root, 'profiles/rp-doces/instructions/CLAUDE.md'), 'utf8');
  assert.match(claude, /<!-- aia-harness:behavioral/);
  assert.match(claude, /<!-- aia-harness:fixed/);
});
