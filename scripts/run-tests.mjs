#!/usr/bin/env node
// Discovers tests, checks they are all classified in tests/manifest.json and runs
// the selected classes. No fixed counts: the number of tests is whatever exists.
//
//   node scripts/run-tests.mjs [--class unit,integration] [--list]
//
// Strict mode (CI=true or DEVKIT_TEST_STRICT=1): an unmet provisionable requirement
// (pwsh, symlink) is a failure instead of an explicit skip.
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { has, strict } from '../tests/support/capabilities.mjs';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const manifest = JSON.parse(fs.readFileSync(path.join(root, 'tests/manifest.json'), 'utf8'));
const classes = Object.keys(manifest.classes);

export function discover() {
  const found = fs.readdirSync(path.join(root, 'tests')).filter(f => /\.test\.(mjs|ps1)$/.test(f)).map(f => `tests/${f}`).sort();
  const listed = Object.keys(manifest.files).sort();
  const problems = [
    ...found.filter(f => !listed.includes(f)).map(f => `unclassified test: ${f}`),
    ...listed.filter(f => !found.includes(f)).map(f => `manifest entry without a file: ${f}`),
    ...listed.filter(f => !classes.includes(manifest.files[f].class)).map(f => `unknown class for ${f}`),
  ];
  return { files: found, problems };
}

function main(args) {
  let selected = classes;
  let list = false;
  while (args.length) {
    const flag = args.shift();
    if (flag === '--list') list = true;
    else if (flag === '--class') selected = (args.shift() ?? '').split(',').filter(Boolean);
    else throw new Error(`Unsupported option: ${flag}`);
  }
  const unknown = selected.filter(c => !classes.includes(c));
  if (!selected.length || unknown.length) throw new Error(`Unknown class: ${unknown.join(', ') || '(none given)'}`);
  const { files, problems } = discover();
  if (problems.length) throw new Error(problems.join('\n'));

  const chosen = files.filter(f => selected.includes(manifest.files[f].class));
  if (list) {
    for (const f of chosen) console.log(`${manifest.files[f].class}\t${f}\t${(manifest.files[f].requires ?? []).join(',')}`);
    return 0;
  }
  let failed = false;
  const skipped = [];
  const runnable = [];
  for (const f of chosen) {
    const missing = (manifest.files[f].requires ?? []).filter(r => !has(r));
    // Platform-only requirements (linux) skip everywhere; provisionable ones fail in strict mode.
    const provisionable = missing.filter(r => r !== 'linux');
    if (missing.length && !(strict && provisionable.length)) { skipped.push(`${f} (requires ${missing.join(', ')})`); continue; }
    runnable.push(f);
  }
  const nodeFiles = runnable.filter(f => (manifest.files[f].runner ?? 'node') === 'node');
  if (nodeFiles.length) {
    const r = spawnSync(process.execPath, ['--test', ...nodeFiles], { cwd: root, stdio: 'inherit' });
    if (r.status !== 0) failed = true;
  }
  for (const f of runnable.filter(f => manifest.files[f].runner === 'pwsh')) {
    const r = spawnSync('pwsh', ['-NoLogo', '-NoProfile', '-File', f], { cwd: root, stdio: 'inherit' });
    if (r.status !== 0) failed = true;
  }
  for (const s of skipped) console.log(`SKIPPED ${s}`);
  console.log(`classes: ${selected.join(', ')}; files run: ${runnable.length}; files skipped: ${skipped.length}; strict: ${strict}`);
  return failed ? 1 : 0;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try { process.exitCode = main(process.argv.slice(2)); } catch (e) { console.error(`run-tests: ${e.message}`); process.exitCode = 2; }
}
