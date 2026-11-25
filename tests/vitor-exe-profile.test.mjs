import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { createHash } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { sync, verify, plan } from '../src/devkit-engine.mjs';
const root = path.resolve(import.meta.dirname, '..');
const profileRoot = path.join(root, 'profiles/vitor-exe');
const hash = b => createHash('sha256').update(b).digest('hex');
const put = (p, b) => { fs.mkdirSync(path.dirname(p), { recursive: true }); fs.writeFileSync(p, b); };
function tree(p) {
 const out = {};
 const walk = d => { for (const n of fs.readdirSync(d).sort()) { const f = path.join(d,n), s = fs.lstatSync(f), k = path.relative(p,f); out[k] = s.isSymbolicLink() ? fs.readlinkSync(f) : s.isDirectory() ? 'dir' : hash(fs.readFileSync(f)); if(s.isDirectory()) walk(f); } }; walk(p); return out;
}
function fixture(t) {
 const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'vitor-profile-'));
 t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
 const devkitRoot = path.join(dir,'devkit'), projectDir = path.join(dir,'project');
 fs.cpSync(profileRoot,path.join(devkitRoot,'profiles/vitor-exe'),{recursive:true}); fs.mkdirSync(projectDir);
 execFileSync('git',['init','--quiet',projectDir]); execFileSync('git',['-C',projectDir,'config','remote.origin.url','https://github.com/vimanoelkkj/vitor.exe.git']); put(path.join(projectDir,'package.json'),'{}');
 return {dir,devkitRoot,projectDir,profile:'vitor-exe',stateScope:'checkout'};
}
test('profile resources match immutable provenance and retain Vitor policy and forwarding', () => {
 const pins=JSON.parse(fs.readFileSync(path.join(profileRoot,'provenance.json')));
 assert.equal(pins.devkitSourceCommit,'94d6b857287bfdc1d8bec1f958fa6c61b585df46');
 for(const [file,h] of Object.entries(pins.files)) assert.equal(hash(fs.readFileSync(path.join(profileRoot,file))),h);
 const rules=fs.readFileSync(path.join(profileRoot,'instructions/AI_RULES.md'),'utf8');
 for(const term of ['Graphify','AI_RULES.md','Hero','graphify-out/','exclus\u00f5es']) assert.ok(rules.toLowerCase().includes(term.toLowerCase()), term);
 assert.match(fs.readFileSync(path.join(profileRoot,'instructions/CLAUDE.md'),'utf8'),/@AI_RULES.md/);
 const p=JSON.parse(fs.readFileSync(path.join(profileRoot,'profile.json'))); assert.equal(p.version,'1.0.0'); assert.deepEqual(p.hooks,[]); assert.deepEqual(p.configs,[]); assert.deepEqual(p.thirdPartySkills,[]);
});
test('fixture installation is intact, physically copied, idempotent and preserves exclusions/production markers', t => {
 const f=fixture(t);
 const keep={'.gitignore':'node_modules/\ngraphify-out/\n.taste-skill/\n','.claude/settings.json':'{"custom":true}','graphify-out/.graphify_excludes':'private/**','graphify-out/graph.json':'{"nodes":[]}','.taste-skill/release-preparation/evidence.json':'{"approved":true}','packages/studio-production/production.config.json':'{"pin":"approved"}','backups/retained.bin':'retain'};
 for(const [p,b] of Object.entries(keep)) put(path.join(f.projectDir,p),b);
 const first=sync(f);assert.equal(first.blocked,false);assert.equal(verify(f).verified,true);
 const snapshot=tree(f.dir), lock=fs.readFileSync(first.lockPath);const second=sync(f);assert.equal(second.written,0);assert.deepEqual(tree(f.dir),snapshot);assert.deepEqual(fs.readFileSync(second.lockPath),lock);
 for(const [p,b] of Object.entries(keep)) assert.equal(fs.readFileSync(path.join(f.projectDir,p),'utf8'),b);
 const l=JSON.parse(lock);for(const [name,item] of Object.entries(l.skills)) {assert.equal(item.version,'1.0.0');assert.equal(item.source,'profile:vitor-exe');for(const [file,v] of Object.entries(item.files))for(const target of ['.agents/skills','.claude/skills'])assert.equal(hash(fs.readFileSync(path.join(f.projectDir,target,name,file))),v.sha256);}
});
for(const file of ['AGENTS.md','AI_RULES.md','CLAUDE.md']) test(`existing unmanaged ${file} blocks without any overwrite`,t=>{
 const f=fixture(t);put(path.join(f.projectDir,file),'owner existing instructions');const before=tree(f.dir);assert.equal(sync(f).blocked,true);assert.deepEqual(tree(f.dir),before);
});
test('local managed instruction changes and integrity drift are detected and never overwritten',t=>{
 const f=fixture(t);sync(f);put(path.join(f.projectDir,'AI_RULES.md'),'owner change');assert.equal(verify(f).verified,false);const before=tree(f.dir);assert.equal(sync(f).blocked,true);assert.deepEqual(tree(f.dir),before);
});
test('checkout locks are independent and wrong repository is refused',t=>{
 const a=fixture(t),b=fixture(t);const x=sync(a),y=sync(b);assert.notEqual(x.lockPath,y.lockPath);const before=fs.readFileSync(x.lockPath);sync(b);assert.deepEqual(fs.readFileSync(x.lockPath),before);
 execFileSync('git',['-C',b.projectDir,'config','remote.origin.url','https://github.com/vimanoelkkj/chopp-delivery.git']);assert.throws(()=>plan(b),/origin/);
});
test('existing Graphify junction is preserved through a safe refusal',t=>{
 const f=fixture(t),external=path.join(f.dir,'external-graphify');put(path.join(external,'SKILL.md'),'existing Graphify');fs.mkdirSync(path.join(f.projectDir,'.agents/skills'),{recursive:true});fs.symlinkSync(external,path.join(f.projectDir,'.agents/skills/graphify'),process.platform==='win32'?'junction':'dir');const before=tree(f.dir);assert.throws(()=>sync(f),/Symlink/);assert.deepEqual(tree(f.dir),before);
});
