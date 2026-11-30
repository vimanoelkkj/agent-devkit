import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { git, sha } from '../scripts/migration-guards.mjs';
import { fileMeta } from '../scripts/migrate-2db.mjs';
export function makeSeeds(base) {
  const source = process.env.DEVKIT_TEST_SOURCE ?? fileURLToPath(new URL('..', import.meta.url));
  const consumerSource = process.env.DEVKIT_TEST_CONSUMER_SOURCE ?? source;
  const empty = path.join(base, 'empty-template'); fs.mkdirSync(empty);
  const roots = [path.join(base, 'seed-devkit'), path.join(base, 'seed-consumer')];
  for (const [i, root] of roots.entries()) {
    git(base, 'clone', '--no-hardlinks', `--template=${empty}`, i ? consumerSource : source, root);
    git(root, 'checkout', '-B', 'main');
    fs.mkdirSync(path.join(root, '.git/info'), { recursive: true });
    fs.writeFileSync(path.join(root, '.git/info/exclude'), '.agents/\n.claude/\nagent-devkit.json\nagent-devkit.lock\n');
  }
  if (!process.env.DEVKIT_TEST_SOURCE) {
    const devkit = roots[0];
    const replaceExact = (rel, pairs) => {
      const file = path.join(devkit, rel);
      let text = fs.readFileSync(file, 'utf8');
      for (const [from, to] of pairs) {
        if (!text.includes(from)) throw new Error(`Seed fixture mismatch in ${rel}: ${from}`);
        text = text.replace(from, to);
      }
      fs.writeFileSync(file, text);
    };
    const choppProfile = JSON.parse(fs.readFileSync(path.join(devkit, 'profiles/chopp-delivery/profile.json'), 'utf8'));
    choppProfile.instructions = [];
    choppProfile.targets = { skills: ['.agents/skills'] };
    fs.writeFileSync(
      path.join(devkit, 'profiles/chopp-delivery/profile.json'),
      JSON.stringify(choppProfile, null, 2).replace(
        '"targets": {\n    "skills": [\n      ".agents/skills"\n    ]\n  }',
        '"targets": { "skills": [".agents/skills"] }'
      ) + '\n'
    );
    replaceExact('tests/devkit-linux.test.mjs', [
      [
        "  assert.equal(sync(f.options).written, 11);\n  assert.equal(verify(f.options).verified, true);\n  assert.equal(fs.existsSync(path.join(f.projectDir, '.claude/hooks')), false);\n  assert.deepEqual(p.instructions, ['AGENTS.md', 'AI_RULES.md', 'CLAUDE.md']);\n  for (const item of ['AGENTS.md', 'AI_RULES.md', 'CLAUDE.md']) {\n    assert.equal(fs.existsSync(path.join(f.projectDir, item)), true);\n  }",
        "  assert.equal(sync(f.options).written, 4);\n  assert.equal(verify(f.options).verified, true);\n  assert.equal(fs.existsSync(path.join(f.projectDir, '.claude')), false);"
      ],
      ['assert.equal(plan(f.options).state.length, 11);', 'assert.equal(plan(f.options).state.length, 4);'],
    ]);
    const resFile = path.join(devkit, 'tests/devkit-linux-resources.test.mjs');
    let resText = fs.readFileSync(resFile, 'utf8');
    const tailMarker = "\nfor (const engine of ['Node', 'PowerShell']) {";
    const tailIdx = resText.indexOf(tailMarker);
    if (tailIdx === -1) throw new Error('Seed fixture mismatch in tests/devkit-linux-resources.test.mjs');
    resText = resText.slice(0, tailIdx) + '\n';
    const legacySnippet = "  delete profile.discovery; // This disposable fixture intentionally has no Git origin.\n  profile.instructions = []; // Reproduce the legacy composition without instructions\n  profile.targets.skills = ['.agents/skills']; // Freeze the legacy composition exercised here.";
    if (!resText.includes(legacySnippet)) throw new Error('Seed fixture mismatch in legacy chopp test');
    resText = resText.replace(legacySnippet, '  delete profile.discovery; // This disposable fixture intentionally has no Git origin.');
    fs.writeFileSync(resFile, resText);
    git(devkit, 'add', 'profiles/chopp-delivery/profile.json', 'tests/devkit-linux.test.mjs', 'tests/devkit-linux-resources.test.mjs');
    git(devkit, '-c', 'user.name=fixture', '-c', 'user.email=fixture@local', 'commit', '-m', 'fixture: pre-2D-B baseline');
  }
  if (!process.env.DEVKIT_TEST_CONSUMER_SOURCE) {
    fs.writeFileSync(path.join(roots[1], 'package.json'), '{\n  "name": "chopp-delivery",\n  "private": true\n}\n');
    git(roots[1], 'add', 'package.json');
    git(roots[1], '-c', 'user.name=fixture', '-c', 'user.email=fixture@local', 'commit', '-m', 'fixture: consumer marker');
  }
  git(roots[1], 'remote', 'set-url', 'origin', 'https://github.com/vimanoelkkj/chopp-delivery.git');
  return roots;
}
export function migrationFixture(base, seeds) {
  const dir = fs.mkdtempSync(path.join(base, 'case-'));
  const [D, C] = ['devkit', 'consumer'].map((n, i) => {
    const p = path.join(dir, n); fs.cpSync(seeds[i], p, { recursive: true }); return p;
  });
  const profile = JSON.parse(fs.readFileSync(`${D}/profiles/chopp-delivery/profile.json`));
  const legacy = { lockfileVersion: '1.0.0', generatedAt: '2026-10-17T20:06:23.575Z', profile: 'chopp-delivery@1.0.0',
    skills: {}, ...Object.fromEntries(['hooks', 'instructions', 'rules', 'agents', 'configs', 'overlays'].map(n => [n, {}])) };
  const skills = [];
  for (const n of profile.skills) {
    const bytes = fs.readFileSync(`${D}/core/skills/${n}/SKILL.md`);
    legacy.skills[n] = { source: 'core', version: '1.0.0', files: { 'SKILL.md': { sha256: sha(bytes) } } };
    for (const target of ['.agents/skills', '.claude/skills']) {
      const f = `${C}/${target}/${n}/SKILL.md`; fs.mkdirSync(path.dirname(f), { recursive: true }); fs.writeFileSync(f, bytes); skills.push(f);
    }
  }
  const bytes = JSON.stringify(legacy, null, 2) + '\n'; fs.mkdirSync(`${D}/state/chopp-delivery`, { recursive: true });
  fs.writeFileSync(`${D}/state/chopp-delivery/agent-devkit.lock`, bytes); fs.writeFileSync(`${C}/agent-devkit.lock`, bytes);
  const { name, version, description, discovery, ...manifest } = profile;
  manifest.profile = 'chopp-delivery'; manifest.targets.skills = ['.agents/skills', '.claude/skills'];
  fs.writeFileSync(`${C}/agent-devkit.json`, JSON.stringify(manifest, null, 2));
  const files = [...skills, ...profile.skills.map(n => `${D}/core/skills/${n}/SKILL.md`), `${D}/profiles/chopp-delivery/profile.json`,
    `${D}/profiles/rp-doces/profile.json`, `${D}/state/chopp-delivery/agent-devkit.lock`, `${C}/agent-devkit.json`, `${C}/agent-devkit.lock`];
  const config = { mode: 'scratch', devkitRoot: D, projectDir: C,
    heads: Object.fromEntries([D, C].map(root => [root, git(root, 'rev-parse', 'HEAD').trim()])),
    branches: Object.fromEntries([D, C].map(root => [root, git(root, 'branch', '--show-current').trim()])),
    inventory: Object.fromEntries(files.map(f => [f, fileMeta(f)])) };
  const configFile = path.join(dir, 'config.json'); fs.writeFileSync(configFile, JSON.stringify(config, null, 2));
  return { dir, D, C, config, configFile, skills };
}
