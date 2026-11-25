#!/usr/bin/env node
// Reversible install of the AER Claude Code mod. Copies files only: it never enables
// the mod, edits settings or touches global installations. Also writes the local marketplace
// manifest (aer-local) beside it. Activate separately: `claude plugin marketplace add <parent> --scope project`
// then `claude plugin install aer-claude@aer-local --scope project`. Uninstall removes only what the install recorded.
import { createHash } from 'node:crypto';
import { cpSync, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const MARKER = '.aer-install.json';
const FILES = [
  ['adapters/claude-code/aer/.claude-plugin/plugin.json', '.claude-plugin/plugin.json'],
  ['adapters/claude-code/aer/hooks/hooks.json', 'hooks/hooks.json'],
  ['adapters/claude-code/aer/hooks/register.ts', 'hooks/register.ts'],
  ['src/aer-claude-core.mjs', 'hooks/lib/aer-claude-core.mjs'],
  ['src/effort-classifier.mjs', 'hooks/lib/effort-classifier.mjs'],
];
// Marketplace manifest lives beside the plugin folder (its parent is the marketplace root).
const MARKETPLACE = ['adapters/claude-code/aer/marketplace/.claude-plugin/marketplace.json', '.claude-plugin/marketplace.json'];
const sha = file => createHash('sha256').update(readFileSync(file)).digest('hex');
const rel = (base, file) => path.relative(base, file).split(path.sep).join('/');

export function defaultTarget(env = process.env) {
  return path.join(env.CLAUDE_CONFIG_DIR || path.join(os.homedir(), '.claude'), 'agent-devkit', 'mods', 'aer-claude');
}

export function install(target, { dryRun = false } = {}) {
  if (existsSync(target) && !existsSync(path.join(target, MARKER))) throw new Error('target-exists-unmanaged');
  const plan = FILES.map(([from, to]) => ({ from: path.join(root, from), to: path.join(target, to) }));
  if (dryRun) return { target, files: plan.map(p => rel(target, p.to)), dryRun: true };
  if (existsSync(target)) rmSync(target, { recursive: true, force: true }); // managed (marker present): replace
  const hashes = {};
  for (const { from, to } of plan) {
    mkdirSync(path.dirname(to), { recursive: true });
    cpSync(from, to);
    hashes[rel(target, to)] = sha(to);
  }
  const mkFrom = path.join(root, MARKETPLACE[0]);
  const mkTo = path.join(path.dirname(target), MARKETPLACE[1]);
  mkdirSync(path.dirname(mkTo), { recursive: true });
  cpSync(mkFrom, mkTo);
  const marketplace = { path: mkTo, sha256: sha(mkTo) };
  writeFileSync(path.join(target, MARKER), JSON.stringify({ name: 'aer-claude', files: hashes, marketplace }, null, 2));
  return { target, files: Object.keys(hashes), marketplace: marketplace.path };
}

export function uninstall(target, { force = false } = {}) {
  if (!existsSync(target)) return { target, removed: false, reason: 'absent' };
  const markerPath = path.join(target, MARKER);
  if (!existsSync(markerPath)) throw new Error('not-managed');
  const { files, marketplace } = JSON.parse(readFileSync(markerPath, 'utf8'));
  const present = [];
  const walk = dir => readdirSync(dir, { withFileTypes: true }).forEach(entry => {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) walk(full); else present.push(rel(target, full));
  });
  walk(target);
  const foreign = present.filter(file => file !== MARKER && (!files[file] || sha(path.join(target, file)) !== files[file]));
  if (foreign.length && !force) throw new Error(`modified-or-foreign-files: ${foreign.join(', ')}`);
  rmSync(target, { recursive: true, force: true });
  // Remove the marketplace manifest only if it is still the one this install wrote.
  if (marketplace && existsSync(marketplace.path) && sha(marketplace.path) === marketplace.sha256) rmSync(marketplace.path);
  return { target, removed: true };
}

export function status(target) {
  return { target, installed: existsSync(path.join(target, MARKER)) };
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [cmd, ...rest] = process.argv.slice(2);
  const ti = rest.indexOf('--target');
  const target = path.resolve(ti >= 0 && rest[ti + 1] ? rest[ti + 1] : defaultTarget());
  const actions = {
    install: () => install(target, { dryRun: rest.includes('--dry-run') }),
    uninstall: () => uninstall(target, { force: rest.includes('--force') }),
    status: () => status(target),
  };
  try {
    if (!actions[cmd]) { console.error('uso: aer-claude-adapter.mjs install|uninstall|status [--target <dir>] [--dry-run] [--force]'); process.exit(1); }
    console.log(JSON.stringify(actions[cmd](), null, 2));
  } catch (error) { console.error(`erro: ${error.message}`); process.exit(1); }
}
