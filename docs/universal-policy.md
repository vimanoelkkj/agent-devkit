# Universal policy (versioned, path-independent)

Shared policies live in `core/policy/<id>/`. They are referenced by a **logical reference**, never by an
absolute path, and resolved deterministically by both engines.

## Contract (`policy.json`, schema 1)

Exactly these keys: `schema`, `id`, `status`, `version`, `file`, `sha256`, `note`.

| status          | version | file        | sha256              | meaning                                           |
| --------------- | ------- | ----------- | ------------------- | ------------------------------------------------- |
| `pending-owner` | `null`  | `null`      | `null`              | The text is unavailable. Nothing is synthesized.  |
| `ratified`      | semver  | `POLICY.md` | SHA-256 of the file | Text present; verified on every resolution.       |

Reference forms: `universal` or `devkit:policy/universal[@<semver>]`. Anything path-like is rejected.
Symlinks anywhere in the policy directory are rejected; a ratified policy whose bytes do not match `sha256`
fails closed.

## Resolution

```
node bin/agent-devkit.mjs policy resolve devkit:policy/universal [--content]
pwsh bin/agent-devkit.ps1 policy resolve devkit:policy/universal [-IncludeContent]
```

Both print the same JSON (fixed key order in Node; the parity test compares the parsed objects and error
messages). Exit codes: `0` available, `3` valid but unavailable (`pending-owner`: report the limitation and do
not substitute another policy), `1` invalid input or integrity failure. The output never contains the DevKit
location, so it is identical on every machine.

No global CLI is required: the commands run from a checkout of the DevKit with Node 24+ (or PowerShell).

## Current state

`universal` is `pending-owner`. The original universal policy is unavailable and must be supplied by its
owner; to ratify it, add `POLICY.md`, set `status: "ratified"`, `version` and `file`, and the SHA-256 of the
file. The Atomic Commits & CI Recovery section in `core/instructions/AI_RULES.md` is a different document and
is not a substitute.

## Portable DevKit checkout resolution (P2)

Both engines resolve and validate the `agent-devkit` checkout in this exact precedence:

1. Explicit path (`--devkit-root <path>` / `-DevKitRoot <path>`).
2. `AGENT_DEVKIT_HOME` environment variable.
3. `$HOME/dev/agent-devkit`.
4. `$HOME/Projetos/agent-devkit`.

```
node bin/agent-devkit.mjs devkit resolve [--devkit-root <path>]
pwsh bin/agent-devkit.ps1 devkit resolve [-DevKitRoot <path>]
```

The resolved checkout must pass identity and integrity validation (non-symlink canonical directory, `.git` checkout root for `vimanoelkkj/agent-devkit`, required core files/directories, valid `registry/third-party.json`, and valid `core/policy/universal/policy.json`). Invalid explicit paths, invalid `AGENT_DEVKIT_HOME`, or invalid existing candidate directories fail closed without silent fallback.

Profile versioning (`profile.json` `version`) remains decoupled from the lockfile `1.0.0` schema (`lockfileVersion: "1.0.0"`), preserving backwards compatibility with existing locks (`<profile>@<semver>`) and unchanged lock bytes across profile version bumps.

## How agents will find it (P3+)

1. Consumer instructions cite `devkit:policy/universal` instead of a path.
2. An agent resolves the DevKit checkout using the P2 lookup order above (`devkit resolve` / `policy resolve`).
3. Later (P3+), `sync` may materialize the resolved text as a repo-relative, lock-hashed file in the consumer so that agents can read it without the DevKit present.
