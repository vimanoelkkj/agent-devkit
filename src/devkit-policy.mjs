// Versioned shared policies under core/policy/<id>/. Resolution is by logical
// reference (devkit:policy/<id>[@<semver>]), never by an absolute path, and is
// deterministic: same files, same result. Nothing here fetches, executes or writes.
//
// Contract (policy.json, schema 1) — exactly these keys:
//   schema: 1, id, status: "pending-owner" | "ratified", version, file, sha256, note
// pending-owner: version/file/sha256 are null; no policy text exists and none is synthesized.
// ratified: version is semver, file is "POLICY.md", sha256 is that file's SHA-256.
import fs from 'node:fs';
import path from 'node:path';
import { createHash } from 'node:crypto';

const ID = /^[a-z][a-z0-9-]{0,63}$/;
const SEMVER = /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/;
const REF = /^devkit:policy\/([a-z][a-z0-9-]{0,63})(?:@(\d+\.\d+\.\d+))?$/;
const KEYS = ['file', 'id', 'note', 'schema', 'sha256', 'status', 'version'];
const POLICY_FILE = 'POLICY.md';

function fail(message) { throw new Error(message); }

export function parsePolicyRef(ref) {
  if (typeof ref !== 'string') fail('Invalid policy reference: must be a string');
  const bare = ID.exec(ref);
  const full = REF.exec(ref);
  if (!bare && !full) fail(`Invalid policy reference: ${ref}`);
  const [id, version] = bare ? [ref, null] : [full[1], full[2] ?? null];
  if (version !== null && !SEMVER.test(version)) fail(`Invalid policy version: ${version}`);
  return { id, version };
}

// Regular files and directories only: a link could redirect resolution outside the DevKit.
function regular(file, kind) {
  let s;
  try { s = fs.lstatSync(file); } catch { fail(`Policy file not found: ${path.basename(file)}`); }
  if (s.isSymbolicLink()) fail(`Symlink not allowed in policy: ${path.basename(file)}`);
  if (kind === 'directory' ? !s.isDirectory() : !s.isFile()) fail(`Unexpected policy entry type: ${path.basename(file)}`);
}

function readDefinition(devkitRoot, id) {
  const dir = path.join(devkitRoot, 'core', 'policy', id);
  regular(dir, 'directory');
  const definitionFile = path.join(dir, 'policy.json');
  regular(definitionFile, 'file');
  let definition;
  try { definition = JSON.parse(fs.readFileSync(definitionFile, 'utf8')); } catch { fail(`Invalid policy.json for ${id}`); }
  if (definition === null || typeof definition !== 'object' || Array.isArray(definition)) fail(`Invalid policy.json for ${id}`);
  if (JSON.stringify(Object.keys(definition).sort()) !== JSON.stringify(KEYS)) fail(`policy.json for ${id} must have exactly: ${KEYS.join(', ')}`);
  if (definition.schema !== 1) fail(`Unsupported policy schema for ${id}`);
  if (definition.id !== id) fail(`policy.json id mismatch for ${id}`);
  if (typeof definition.note !== 'string') fail(`policy.json note must be a string for ${id}`);
  if (definition.status === 'pending-owner') {
    if (definition.version !== null || definition.file !== null || definition.sha256 !== null) fail(`pending-owner policy ${id} must not declare version, file or sha256`);
  } else if (definition.status === 'ratified') {
    if (!SEMVER.test(definition.version ?? '')) fail(`ratified policy ${id} needs a semver version`);
    if (definition.file !== POLICY_FILE) fail(`ratified policy ${id} must use ${POLICY_FILE}`);
    if (!/^[a-f0-9]{64}$/.test(definition.sha256 ?? '')) fail(`ratified policy ${id} needs a SHA-256`);
  } else fail(`Unsupported policy status for ${id}`);
  return { dir, definition };
}

// Returns a plain object with a fixed key order. `available: false` is not an error:
// the caller must report the limitation instead of inventing the policy.
export function resolvePolicy(devkitRoot, ref, { includeContent = false } = {}) {
  const { id, version: requested } = parsePolicyRef(ref);
  const { dir, definition } = readDefinition(devkitRoot, id);
  if (definition.status === 'pending-owner') {
    return { ref: `devkit:policy/${id}`, id, status: 'pending-owner', available: false, version: null, sha256: null,
      reason: 'Policy content is not available: pending-owner. Do not substitute another policy.' };
  }
  if (requested !== null && requested !== definition.version) fail(`Policy ${id} is at version ${definition.version}, not ${requested}`);
  const file = path.join(dir, POLICY_FILE);
  regular(file, 'file');
  const bytes = fs.readFileSync(file);
  if (createHash('sha256').update(bytes).digest('hex') !== definition.sha256) fail(`Policy integrity check failed for ${id}`);
  const result = { ref: `devkit:policy/${id}@${definition.version}`, id, status: 'ratified', available: true,
    version: definition.version, sha256: definition.sha256 };
  if (includeContent) result.content = bytes.toString('utf8');
  return result;
}
