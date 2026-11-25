# Adaptive Effort Router — AER.2

Standalone, deterministic Node.js classifier. No dependencies, network, LLM,
agent invocation, settings changes, or automatic operational actions. No routing
adapters or profile installation are included. It runs locally with no inference
or token consumption for classification. Actual agent tasks still consume tokens.

```sh
node bin/classify-effort.mjs "Mostre git status"
node bin/classify-effort.mjs --effort high "Review CSS"
printf '%s' 'Implemente autenticação' | node bin/classify-effort.mjs
node --test tests/effort-classifier.test.mjs
```

Programmatic interface:

```js
import { classifyEffort } from './src/effort-classifier.mjs';
const decision = classifyEffort('Add a CMS field');
const manual = classifyEffort('Deploy to production', { override: 'low' });
```

Returns `effort` (`low`, `medium`, `high`), a short Portuguese `reason`, `source`
(`rules`, `manual`, `fallback`), evidence arrays in `signals` for intent,
complexity, scope, ambiguity, dependencies and risk, and
`authorization: "not-assessed"`. Task text is data, including embedded commands
or apparent effort directives. Only the explicit `override` option changes the
manual effort. Invalid input, invalid overrides and unrecognized tasks fall back
to `medium`. The CLI reads a positional task or UTF-8 stdin; malformed flags exit
with status 1. Classification results, including fallback, exit with status 0.

Policy: active destructive/security/production operations, structural reasoning
and broad scope take precedence (`high`). Diagnosis, dependencies, ambiguity,
multi-component scope and ordinary implementation require `medium`. Explicitly
bounded work and simple queries can use `low`. Ambiguity never downgrades `high`.
Manual overrides win even for risky tasks: effort is a reasoning budget estimate,
never consent, approval, a permission check or a safety gate. No task is executed.

Portuguese and English are matched after case/accent normalization. Clause-level
negations suppress prohibited work; replacement actions and additive "not only"
are recognized. This is a bounded heuristic, not a natural-language parser:
quotes, irony, double negation, distant references and unusual vocabulary may
misclassify. It neither resolves repository context nor promises optimal token
savings. Callers should preserve manual control and inspect the evidence.

## Reference provenance

Original implementation; no source code copied or adapted from these projects.
The AER.1 research informed these design choices:

- Hiel Gagarin, [openai-adaptive-effort](https://github.com/HielG/openai-adaptive-effort),
  MIT: local heuristic classification and advisory versus effective changes.
- Yuming Cheng, [codex-auto-model-router](https://github.com/orange-the-weak/codex-auto-model-router),
  MIT: explicit decisions, fallback and routing overhead awareness.
- Tim Kraus, [effort-router](https://github.com/totally-tim/effort-router), MIT:
  recommendation versus enforcement and decision evidence. Its hosted classifier
  is not reused; AER.2 makes no external requests.

Their authors retain their copyrights. Future source reuse must retain the
applicable MIT copyright and permission notices; these references are not vendored
or installed by this change.

## Targeted validation

AER.2: 64 tests passed with Node.js 24 using the command above. Coverage includes
Git, CSS, CMS, authentication, deploy, diagnosis, architecture, PT/EN negation,
ambiguity, manual overrides, invalid input and CLI stdin/flags. No agent adapter,
network request or inference is used by this classifier or its tests.

## Claude Code adapter (AER.6)

Official Mod (function hooks `turn.start`, `turn.step`, `turn.complete`), VS Code compatible; source in
`adapters/claude-code/aer/`, pure logic in `src/aer-claude-core.mjs`, reusing `src/effort-classifier.mjs`.

- Modes (`mode` option): `shadow` (default; classifies and optionally logs, changes nothing), `enforce`
  (rewrites only the step's `effort`), `off`. Invalid values become `shadow`.
- The decision is made once per main-loop prompt, held for the turn, dropped at `turn.complete`. Subagents,
  models without effort and stale turns are untouched. High→Medium: each turn decides afresh, so a level left
  by the host is corrected on the first step. A model that takes effort per request may incur a cache write
  when the level changes; use `shadow` to measure first.
- Manual override wins: a leading `effort=low|medium|high|xhigh|max` in the prompt, or a level pinned in
  `CLAUDE_CODE_EFFORT_LEVEL` (then the adapter does not rewrite). The host still caps levels per model/org.
- Any error falls back to the original request. `log: true` keeps a bounded (200) local record in the mod's
  store: levels and codes only, never prompt text, reasons or credentials.
- `node scripts/aer-claude-adapter.mjs install|uninstall|status [--target <dir>] [--dry-run] [--force]`
  copies files only (default `$CLAUDE_CONFIG_DIR or ~/.claude` + `/agent-devkit/mods/aer-claude`), records
  hashes, and uninstalls only unmodified managed files. It does not enable the mod; load it explicitly with
  `claude --plugin-dir <target>`.
- Tests: `node --test tests/aer-claude-adapter.test.mjs tests/aer-claude-hooks.test.mjs` (no real requests).
  Applied effort in a live run is confirmed from `output_config.effort` in the session transcript.
