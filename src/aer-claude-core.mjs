// AER Claude Code adapter core: pure, deterministic, no I/O. Reuses the local classifier (958953d).
import { classifyEffort } from './effort-classifier.mjs';

export const MODES = ['off', 'shadow', 'enforce'];
export const LEVELS = ['low', 'medium', 'high']; // classifier output; the host may support more
const HOST_LEVELS = ['low', 'medium', 'high', 'xhigh', 'max'];
const OVERRIDE = /^\s*effort=(low|medium|high|xhigh|max)\b/i;

// Unknown or invalid modes never enforce: the safe default is shadow.
export function parseMode(value) {
  const mode = typeof value === 'string' ? value.trim().toLowerCase() : '';
  return MODES.includes(mode) ? mode : 'shadow';
}

// Manual override: leading "effort=<level>" in the prompt, or a level pinned by the
// user in CLAUDE_CODE_EFFORT_LEVEL. Either wins; the task text is otherwise data.
export function decideTurn({ text, mode, envLevel } = {}) {
  const resolved = parseMode(mode);
  const base = { mode: resolved, authorization: 'not-assessed' };
  if (resolved === 'off') return { ...base, status: 'off', source: 'off', effort: null };
  try {
    if (typeof text !== 'string') throw new Error('invalid-text');
    const match = OVERRIDE.exec(text);
    const pinned = typeof envLevel === 'string' && HOST_LEVELS.includes(envLevel.trim().toLowerCase()) ? envLevel.trim().toLowerCase() : null;
    if (match) return { ...base, status: 'ok', source: 'prompt-override', effort: match[1].toLowerCase() };
    if (pinned) return { ...base, status: 'ok', source: 'user-pinned', effort: pinned, pinned: true };
    const c = classifyEffort(text);
    if (!LEVELS.includes(c.effort)) throw new Error('invalid-classification');
    return { ...base, status: 'ok', source: c.source, effort: c.effort };
  } catch {
    return { ...base, status: 'fallback', source: 'fallback', effort: null };
  }
}

// What to do for ONE model step. `hostEffort` is the step's current effort (undefined for
// a model that takes none); `supported` optionally lists the levels the model accepts.
// Returns { action, effort?, reason }; `effort` is present only when the step must change.
export function planStep({ decision, hostEffort, supported } = {}) {
  const skip = reason => ({ action: 'skip', reason });
  if (!decision || decision.mode === 'off' || decision.status === 'off') return skip('off');
  if (decision.status !== 'ok' || !HOST_LEVELS.includes(decision.effort)) return skip('no-valid-decision');
  if (hostEffort === undefined) return skip('model-without-effort');
  if (typeof hostEffort !== 'string' && typeof hostEffort !== 'number') return skip('invalid-host-effort');
  if (Array.isArray(supported) && !supported.includes(decision.effort)) return skip('level-unsupported');
  if (decision.pinned) return skip('user-pinned');
  if (hostEffort === decision.effort) return skip('already-applied');
  if (decision.mode === 'shadow') return { action: 'shadow', reason: 'recommendation-only' };
  return { action: 'apply', effort: decision.effort, reason: 'enforce' };
}

// Log record: codes and levels only. Never prompt text, reasons, paths or credentials.
export function logRecord({ turnId, index, decision, hostEffort, plan }) {
  return {
    turn: String(turnId ?? '').slice(0, 8), step: index ?? null, mode: decision?.mode ?? null,
    source: decision?.source ?? null, recommended: decision?.effort ?? null,
    host: typeof hostEffort === 'string' ? hostEffort : null, action: plan?.action ?? null, why: plan?.reason ?? null,
  };
}
