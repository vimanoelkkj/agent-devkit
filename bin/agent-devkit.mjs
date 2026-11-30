#!/usr/bin/env node
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { profileShow, resolveDevkitRoot, sync, verify } from '../src/devkit-engine.mjs';
import { resolvePolicy } from '../src/devkit-policy.mjs';

function takeDevkitRootFlag(args) {
  const idx = args.indexOf('--devkit-root');
  if (idx === -1) return { explicitRoot: undefined, rest: args };
  if (args.lastIndexOf('--devkit-root') !== idx) throw new Error('Repeated option: --devkit-root');
  const value = args[idx + 1];
  if (value === undefined || value.startsWith('--')) throw new Error('Missing value: --devkit-root');
  const rest = [...args.slice(0, idx), ...args.slice(idx + 2)];
  return { explicitRoot: value, rest };
}

function selectDevkitRoot(explicitRoot, scriptRoot, forcePortable = false) {
  if (explicitRoot !== undefined) return resolveDevkitRoot({ explicitRoot }).devkitRoot;
  if (Object.hasOwn(process.env, 'AGENT_DEVKIT_HOME') && process.env.AGENT_DEVKIT_HOME !== undefined) {
    return resolveDevkitRoot().devkitRoot;
  }
  if (forcePortable) return resolveDevkitRoot().devkitRoot;
  return scriptRoot;
}

try {
  if (Number(process.versions.node.split('.')[0]) < 24) throw new Error('Node.js 24+ required');
  const args = process.argv.slice(2);
  const scriptRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
  const command = args.shift();
  if (command === 'devkit') {
    const sub = args.shift();
    if (sub !== 'resolve') throw new Error('Usage: devkit resolve [--devkit-root <path>]');
    const { explicitRoot, rest } = takeDevkitRootFlag(args);
    if (rest.length) throw new Error(`Unsupported option: ${rest[0]}`);
    console.log(JSON.stringify(resolveDevkitRoot({ explicitRoot }), null, 2));
  } else if (command === 'profile') {
    const { explicitRoot, rest } = takeDevkitRootFlag(args);
    if (rest.shift() !== 'show' || rest.length !== 1) throw new Error('Usage: profile show <name> [--devkit-root <path>]');
    const devkitRoot = selectDevkitRoot(explicitRoot, scriptRoot);
    console.log(JSON.stringify(profileShow(devkitRoot, rest[0]), null, 2));
  } else if (command === 'policy') {
    const usage = 'Usage: policy resolve <id|devkit:policy/id[@version]> [--content] [--devkit-root <path>]';
    const { explicitRoot, rest } = takeDevkitRootFlag(args);
    const tail = rest.slice(2);
    if (rest[0] !== 'resolve' || !rest[1] || tail.some(a => a !== '--content') || tail.length > 1) throw new Error(usage);
    const devkitRoot = selectDevkitRoot(explicitRoot, scriptRoot);
    const result = resolvePolicy(devkitRoot, rest[1], { includeContent: tail.length === 1 });
    console.log(JSON.stringify(result, null, 2));
    // Exit 3: valid contract but the policy text is unavailable (pending-owner); report, never substitute.
    process.exitCode = result.available ? 0 : 3;
  } else {
    if (!['sync', 'verify'].includes(command)) throw new Error('Supported commands: devkit resolve, profile show, policy resolve, sync [--dry-run], verify');
    const options = { projectDir: process.cwd() };
    const seen = new Set();
    let explicitRoot;
    while (args.length) {
      const flag = args.shift();
      if (seen.has(flag)) throw new Error(`Repeated option: ${flag}`);
      seen.add(flag);
      if (flag === '--dry-run' && command === 'sync') options.dryRun = true;
      else if (flag === '--devkit-root') {
        const value = args.shift();
        if (value === undefined || value.startsWith('--')) throw new Error('Missing value: --devkit-root');
        explicitRoot = value;
      } else {
        const keys = { '--project-dir': 'projectDir', '--profile': 'profile', '--manifest-file': 'manifestFile', '--state-scope': 'stateScope' };
        const key = Object.hasOwn(keys, flag) ? keys[flag] : undefined;
        if (!key) throw new Error(`Unsupported option: ${flag}`);
        const value = args.shift();
        if (!value || value.startsWith('--')) throw new Error(`Missing value: ${flag}`);
        options[key] = value;
      }
    }
    options.devkitRoot = selectDevkitRoot(explicitRoot, scriptRoot);
    const result = command === 'sync' ? sync(options) : verify(options);
    console.log(JSON.stringify({ command, dryRun: !!options.dryRun, lockPath: result.lockPath,
      written: result.written, verified: result.verified, blocked: result.blocked,
      lockPresent: result.oldLockBytes !== null,
      state: result.state.map(({ type, target, status, sha256, source }) => ({ type, target, status, sha256, source })) }, null, 2));
    process.exitCode = command === 'verify' ? (result.verified ? 0 : 1) : (result.blocked ? 2 : 0);
  }
} catch (error) {
  console.error(`agent-devkit: ${error.message}`);
  process.exitCode = 1;
}
