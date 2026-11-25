import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
const root = path.resolve(import.meta.dirname, '..');
const read = p => JSON.parse(fs.readFileSync(path.join(root, p), 'utf8'));
test('R&P keeps its instruction, security, review and discovery composition when adding Graphify', () => {
  const p = read('profiles/rp-doces/profile.json');
  assert.deepEqual(p.instructions, ['CLAUDE.md', 'AGENTS.md']);
  assert.deepEqual(p.agents, ['money-path-reviewer.md']);
  assert.deepEqual(p.configs, ['settings.json']);
  assert.equal(p.discovery.githubRepository, 'vimanoelkkj/rp-doces-admin');
  for (const name of ['06-security.md', '07-subagent-dispatch.md', 'hooks-cwd-resolution.md', 'verification.md']) assert.ok(p.rules.includes(name));
  assert.ok(p.hooks.includes('guard-d1-remote.mjs'));
  assert.deepEqual(p.thirdPartySkills, ['frontend-design', 'graphify']);
});
test('Graphify remains immutable and data-only without broadening executable extensions', () => {
  const g = read('registry/third-party.json').registry.graphify;
  assert.equal(g.ref, '91f4d120b630ee35c79bf3c75ccd186870a808f9');
  assert.equal(g.policy, 'data-only');
  assert.ok(g.disallowedExtensions.includes('.py'));
  assert.ok(!g.allowedExtensions.includes('.py'));
});
test('Chopp forwarding remains scoped to its own shared policy', () => {
  const p = read('profiles/chopp-delivery/profile.json');
  assert.deepEqual(p.instructions, ['AGENTS.md', 'AI_RULES.md', 'CLAUDE.md']);
  for (const f of ['AGENTS.md', 'CLAUDE.md']) assert.match(fs.readFileSync(path.join(root, 'profiles/chopp-delivery/instructions', f), 'utf8'), /AI_RULES\.md/);
  assert.equal(p.discovery.githubRepository, 'vimanoelkkj/chopp-delivery');
});
