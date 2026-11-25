#!/usr/bin/env node
import { readFileSync } from 'node:fs';
import { classifyEffort } from '../src/effort-classifier.mjs';

// Standalone classifier only: never starts an agent, executes task text or writes settings.
try {
  const args = process.argv.slice(2);
  let override;
  if (args[0] === '--effort') {
    args.shift();
    override = args.shift();
    if (!override) throw new Error('Missing --effort value (low, medium, high).');
  }
  if (args.some(arg => arg.startsWith('--'))) throw new Error('Usage: classify-effort.mjs [--effort low|medium|high] [task]; or pipe task on stdin.');
  const task = args.length ? args.join(' ') : process.stdin.isTTY ? '' : readFileSync(0, 'utf8');
  console.log(JSON.stringify(classifyEffort(task, { override }), null, 2));
} catch (error) {
  console.error(`classify-effort: ${error.message}`);
  process.exitCode = 1;
}
