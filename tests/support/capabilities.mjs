// Capability probes shared by the test runner and by individual tests.
//
// Two kinds of requirement exist:
//  - provisionable capabilities (`symlink`, `pwsh`): a machine can be set up to
//    provide them. Locally a missing one skips the dependent test with an explicit
//    reason; in strict mode (CI or DEVKIT_TEST_STRICT=1) the test runs and fails,
//    so CI can never go green by silently skipping.
//  - platform restrictions (`linux`): the test is meaningless elsewhere and is
//    skipped everywhere, strict or not.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';

export const strict = process.env.CI === 'true' || process.env.DEVKIT_TEST_STRICT === '1';

const probes = {
  symlink() {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'devkit-cap-'));
    try {
      fs.symlinkSync(dir, path.join(dir, 'link'), process.platform === 'win32' ? 'junction' : 'dir');
      fs.writeFileSync(path.join(dir, 'file'), '');
      fs.symlinkSync(path.join(dir, 'file'), path.join(dir, 'file-link'), 'file');
      return true;
    } catch { return false; } finally { fs.rmSync(dir, { recursive: true, force: true }); }
  },
  pwsh() {
    const r = spawnSync('pwsh', ['-NoLogo', '-NoProfile', '-Command', '$PSVersionTable.PSVersion.ToString()'], { stdio: 'ignore' });
    return r.status === 0;
  },
};
const platformOnly = { linux: () => process.platform === 'linux' };
const cache = new Map();

export function has(capability) {
  if (platformOnly[capability]) return platformOnly[capability]();
  if (!probes[capability]) throw new Error(`Unknown test capability: ${capability}`);
  if (!cache.has(capability)) cache.set(capability, probes[capability]());
  return cache.get(capability);
}

// Returns false (run the test) or a string reason (skip it), for node:test's `skip` option.
export function needs(...capabilities) {
  for (const capability of capabilities) {
    if (has(capability)) continue;
    if (platformOnly[capability] || !strict) return `requires ${capability}`;
  }
  return false;
}
