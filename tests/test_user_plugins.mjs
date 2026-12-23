import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { mergeConfig, parseConfig } from '../scripts/merge-user-plugins.mjs';
import { preserve, previousRevision } from '../scripts/preserve-local-config.mjs';
const merge = (old, user, incoming) => mergeConfig(old, user, incoming, key => { throw Error('Conflict ' + key); });

test('V1 tuples, versions, options, existing excluded names and removed distribution plugins survive', () => {
  const old = {plugins:['managed@1', 'retired@1']};
  const user = {plugin:[['user', { x: 1 }]], plugins:[...old.plugins, './plugins/opencode-web-reboot']};
  const next = {plugins:['managed@2']};
  const output = merge(old, user, next);
  assert.deepEqual(output.plugins, [{package:'user', options:{x:1}}, 'managed@2', 'retired@1', './plugins/opencode-web-reboot']);
  assert.deepEqual(merge(next, output, next), output);
  assert.deepEqual(merge(old, {plugins:[]}, old).plugins, []);
  assert.throws(() => merge(old, {plugins:['managed@3']}, next), /plugins/);
  assert.throws(() => merge(old, {plugins:['managed@3','managed@4']}, next), /Duplicate/);
});

test('JSONC keeps URLs and quoted comment text', () => {
  assert.deepEqual(parseConfig('{ // comment\n "plugins": ["https://host/plugin", "/*literal*/",],}'), { plugins: ['https://host/plugin', '/*literal*/'] });
});

test('global model selection and deliberate unpinning survive default updates', () => {
  const old = {model:'repo/default'}, next = {model:'repo/new'};
  for (const model of ['my/provider#high', {providerID:'custom',model:'user'}, old.model]) {
    assert.deepEqual(merge(old, {model}, next).model, model);
  }
  assert.equal(Object.hasOwn(merge(old, {}, next), 'model'), false);
  assert.deepEqual(merge(undefined, undefined, next), next);
  assert.throws(() => merge(old, {model:3}, next), /model/);
});

test('merge unrelated keys, preserve removals, never transfer local headers to changed destinations', () => {
  const old = {mcp:{servers:{one:{url:'old'}, two:{disabled:false}}}, compaction:{buffer:2}, permissions:['deny']};
  const user = structuredClone(old);
  user.mcp.servers.one.headers = {Authorization:'private'};
  delete user.mcp.servers.two;
  user.compaction.auto = false;
  const next = structuredClone(old);
  next.compaction.buffer = 3;
  next.mcp.servers.extra = {disabled:true};
  const c = merge(old, user, next);
  assert.deepEqual(c.compaction, {auto:false, buffer:3});
  assert.deepEqual(c.mcp.servers, {...user.mcp.servers, extra:{disabled:true}});
  assert.deepEqual(merge(old, old, {mcp:{servers:{}}}).mcp, old.mcp);
  next.mcp.servers.one.url = 'different';
  assert.throws(() => merge(old, user, next), /mcp/);
  assert.throws(() => merge(old, {...old,permissions:[]}, {...old,permissions:['allow']}), /permissions/);
});

test('tree merge uses pristine bytes, keeps preferences and private modes, refuses conflicts and links', t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'preserve-'));
  t.after(() => fs.rmSync(root, {recursive:true,force:true}));
  const [base,user,next,skills,output] = ['base','user','next','skills','output'].map(p=>path.join(root,p));
  const write = (dir, file, value) => {
    fs.mkdirSync(path.dirname(path.join(dir,file)),{recursive:true});
    fs.writeFileSync(path.join(dir,file),value);
  };
  const read = file => fs.readFileSync(path.join(next,file),'utf8');
  const run = () => preserve(user,next,skills,output,base);
  const agent = '---\nname: Dev\nmodel: default\n---\nold';
  for (const dir of [base,user,next]) {
    write(dir,'opencode.json','{}');
    write(dir,'tools/managed.ts','old');
    write(dir,'agents/Dev.md',agent);
  }
  write(base,'plugins/previous.js','old');
  write(user,'plugins/previous.js','old');
  write(user,'agents/Dev.md',agent.replace('default','custom'));
  write(next,'agents/Dev.md',agent.replace('old','new'));
  write(next,'tools/managed.ts','new');
  write(user,'secrets/token','private');
  fs.chmodSync(path.join(user,'secrets/token'),0o600);
  run();
  assert.equal(read('agents/Dev.md'),agent.replace('default','custom').replace('old','new'));
  assert.equal(read('tools/managed.ts'),'new');
  assert.equal(read('plugins/previous.js'),'old');
  assert.equal(fs.statSync(path.join(next,'secrets/token')).mode & 0o777, 0o600);
  write(user,'tools/managed.ts','local');
  assert.throws(run,/conflicts/);
  write(user,'opencode.json','{bad');
  assert.throws(run);
  assert.equal(fs.readFileSync(path.join(user,'tools/managed.ts'),'utf8'),'local');
  fs.symlinkSync('/missing',path.join(user,'plugins/link'));
  assert.throws(run,/Unsupported/);
  write(user,'.runtime-source.json','{"source_revision":"other"}');
  assert.throws(()=>previousRevision(user,'our/repo'),/Unknown/);
});

test('credentials never follow a plugin version change and token files are never replaced', t => {
  const pkg = (version, options = {}) => ({plugins:[{package:'@owner/plugin@' + version, options}]});
  assert.throws(() => merge(pkg(1), pkg(1,{token:'private'}), pkg(2)), /plugins/);
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'credentials-'));
  t.after(() => fs.rmSync(root,{recursive:true,force:true}));
  const [base,user,next] = ['base','user','next'].map(p=>path.join(root,p));
  for (const dir of [base,user,next]) {
    fs.mkdirSync(path.join(dir,'secrets'), {recursive:true});
    fs.writeFileSync(path.join(dir,'opencode.json'),'{}');
    fs.writeFileSync(path.join(dir,'secrets/local'),dir === next ? 'new' : 'original');
  }
  assert.throws(() => preserve(user,next,path.join(root,'skills'),path.join(root,'new-skills'),base),/conflicts/);
  assert.equal(fs.readFileSync(path.join(user,'secrets/local'),'utf8'),'original');
});
