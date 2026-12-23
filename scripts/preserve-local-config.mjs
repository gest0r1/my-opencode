// Merge only into disposable staging directories. Never print parser messages,
// arbitrary names, paths, setting values or per-secret hashes in the report.
import fs from 'node:fs';
import path from 'node:path';
import { createHash } from 'node:crypto';
import { isDeepStrictEqual as same } from 'node:util';
import { pathToFileURL } from 'node:url';
import { mergeConfig, parseConfig } from './merge-user-plugins.mjs';
import { withPreferences } from './preserve-agent-colors.mjs';

const read = file => fs.readFileSync(file, 'utf8');
const digest = data => createHash('sha256').update(data).digest('hex');
const configFile = 'opencode.json';
const metadata = '.runtime-source.json';
const stat = file => fs.lstatSync(file, { throwIfNoEntry: false });
const safeGroups = new Set(['agents', 'commands', 'plugins', 'skills', 'tools', 'secrets',
  'mcp', 'permissions', 'model', 'providers', 'compaction', 'opencode.jsonc', 'AGENTS.md',
  'package.json', 'bun.lock', 'opencode.json', 'pipeline', 'extensions', 'profile', 'env']);

function inventory(root, skills) {
  const files = new Map();
  function visit(relative) {
    const file = path.join(root, relative);
    const info = stat(file);
    if (!info) return;
    if (info.isDirectory()) {
      // OpenCode --version creates an empty config root even before first activation.
      if (relative) files.set(relative, { mode: info.mode & 0o777, hash: 'dir' });
      for (const name of fs.readdirSync(file).sort()) {
        if (!skills && !relative && name === 'node_modules') continue;
        visit(path.join(relative, name));
      }
    } else if (relative && info.isFile()) {
      files.set(relative, { mode: info.mode & 0o777, hash: digest(fs.readFileSync(file)) });
    } else {
      throw Error('Unsupported file type');
    }
  }
  visit('');
  return files;
}

export function fingerprint(config, skills) {
  return digest(JSON.stringify([[...inventory(config, false)], [...inventory(skills, true)]]));
}

export function previousRevision(config, repo) {
  const file = path.join(config, metadata);
  if (!stat(file)) return '';
  const record = JSON.parse(read(file));
  if (record.schema_version !== 2 || record.source_repository !== repo ||
      record.provenance_status !== 'verified-source-revision' || !/^[a-f0-9]{40}$/.test(record.source_revision)) {
    throw Error('Unknown source');
  }
  return record.source_revision;
}

function report() {
  const lines = new Map();
  let conflicts = 0;
  function note(action, group) {
    if (action === 'CONFLICT') conflicts++;
    const label = safeGroups.has(group) ? group : 'other';
    const key = '[' + action + '] ' + label;
    lines.set(key, (lines.get(key) ?? 0) + 1);
  }
  return {
    note, conflict: key => note('CONFLICT', key),
    finish() {
      for (const [label, count] of lines) console.log(label + ' ' + count);
      if (conflicts) throw Error('Unresolved conflicts');
    },
  };
}

function mergeTree(active, staged, base, skills, log) {
  const local = inventory(active, skills);
  const incoming = inventory(staged, skills);
  const previous = base ? inventory(base, skills) : new Map();
  const directories = [];
  for (const name of new Set([...local.keys(), ...previous.keys(), ...incoming.keys()])) {
    if (!name || (!skills && [metadata, configFile].includes(name))) continue;
    const group = skills ? 'skills' : name.split('/')[0];
    const old = previous.get(name), current = local.get(name), next = incoming.get(name);
    const target = path.join(staged, name);
    const source = path.join(active, name);
    const entries = [old, current, next].filter(Boolean);
    if (entries.some(item => item.hash === 'dir')) {
      if (!skills && ['agent','command','tool'].includes(name)) { log.conflict('opencode.json'); continue; }
      if (entries.some(item => item.hash !== 'dir')) { log.conflict(group); continue; }
      if (current) {
        fs.mkdirSync(target, { recursive: true, mode: 0o700 });
        directories.push([target, current.mode]);
      }
      continue;
    }
    if (!current) {
      if (old && next) {
        if (old.hash !== next.hash) log.conflict(group);
        else { fs.unlinkSync(target); log.note('KEEP deletion', group); }
      } else if (next) log.note('ADD', group);
      continue;
    }
    if (!skills && (['agent', 'command', 'tool'].includes(group) ||
        (group === 'agents' && path.dirname(name) !== 'agents' && incoming.has('agents/' + path.basename(name))))) {
      log.conflict('agents');
      continue;
    }
    if (group === 'secrets' && next && next.hash !== current.hash) {
      log.conflict(group);
      continue;
    }
    if (!next) {
      // A component disappearing from the package is never an uninstall order.
      if (old?.hash === current.hash && !['plugins','skills','tools','commands','secrets'].includes(group)) {
        log.note('RETIRED', group);
        continue;
      }
    } else if (current.hash === next.hash) {
      fs.chmodSync(target, current.mode);
      continue;
    } else if (old && group === 'agents' && /^agents\/[^/]+\.md$/.test(name)) {
      const user = read(source);
      const before = read(path.join(base, name));
      const after = read(target);
      if (withPreferences(before, user) === user ||
          withPreferences(user, before) === before) {
        fs.writeFileSync(target, withPreferences(after, user));
        fs.chmodSync(target, current.mode);
        log.note('MERGE', group);
        continue;
      }
      if (before !== after) { log.conflict(group); continue; }
    } else if (old && current.hash === old.hash) {
      if (current.mode !== old.mode) fs.chmodSync(target, current.mode);
      log.note('UPDATE', group);
      continue;
    } else if (old?.hash !== next.hash) {
      log.conflict(group);
      continue;
    }
    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.copyFileSync(source, target);
    fs.chmodSync(target, current.mode);
    log.note('KEEP', group);
  }
  for (const [dir, mode] of directories.reverse()) fs.chmodSync(dir, mode);
}

function inspectProfile(dir, log) {
  for (const name of ['settings.json', 'environment.json', 'guest-auth.json', 'secrets', 'extensions']) {
    if (stat(path.join(dir, name))) log.note('KEEP', 'profile');
  }
  const file = path.join(dir, 'extensions.json');
  if (stat(file)?.isFile()) {
    const store = JSON.parse(read(file));
    console.log('[INVENTORY] OpenChamber granted=' + Object.keys(store?.capabilityGrants ?? {}).length +
      ' disabled=' + Object.keys(store?.disabledGuests ?? {}).length);
    console.log('[KEEP] OpenChamber extensions registered=' + (Array.isArray(store?.paths) ? store.paths.length : 'unknown'));
  }
}

export function preserve(active, staged, skills, stagedSkills, base, oldSkills) {
  const log = report();
  mergeTree(active, staged, base, false, log);
  mergeTree(skills, stagedSkills, oldSkills, true, log);
  const load = (dir, name = configFile) => {
    const file = dir && path.join(dir, name);
    return file && stat(file) ? parseConfig(read(file)) : undefined;
  };
  const old = load(base), user = load(active), next = load(staged);
  const overlay = load(active, 'opencode.jsonc'); // OpenCode loads this file separately, after JSON.
  if (!user && old) log.conflict(configFile);
  const merged = mergeConfig(old, user, next, log.conflict);
  if (!user && overlay) delete merged.model;
  for (const key of new Set([...Object.keys(next), ...Object.keys(merged)])) {
    if (!same(merged[key], next[key])) log.note('KEEP', key);
    else if (!same(old?.[key], next[key])) log.note('UPDATE', key);
  }
  for (const [scope, config] of [['global', merged], ['global-jsonc', overlay]]) {
    if (!config) continue;
    const servers = config.mcp?.servers ?? {};
    const count = Object.keys(servers).length;
    const plugins = Array.isArray(config.plugins) ? config.plugins.length : 0;
    console.log('[INVENTORY] ' + scope + ' MCP=' + count + ' plugins=' + plugins);
    for (const [index, [name, server]] of Object.entries(servers).entries()) {
      if (name === 'bitrix24' || same(server, next.mcp?.servers?.[name])) continue;
      const type = ['local', 'remote'].includes(server?.type) ? server.type : 'custom';
      console.log('[KEEP] MCP #' + (index + 1) + ' ' + scope + ' ' + type + (server?.disabled === true ? ' disabled' : ''));
    }
    if (Object.hasOwn(servers, 'bitrix24')) {
      console.log('[KEEP] MCP bitrix24 ' + scope + (servers.bitrix24?.disabled === true ? ' disabled' : ''));
    }
  }
  inspectProfile(path.join(path.dirname(active), 'openchamber'), log);
  if (stat(active + '.env')) log.note('KEEP', 'env');
  log.finish();
  const file = path.join(staged, configFile);
  fs.writeFileSync(file, JSON.stringify(merged, null, 2) + '\n');
  fs.chmodSync(file, 0o600);
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  const [action, ...args] = process.argv.slice(2);
  try {
    if (action === 'revision') console.log(previousRevision(...args));
    else if (action === 'fingerprint') console.log(fingerprint(...args));
    else if (action === 'merge') preserve(...args);
    else throw Error('Unknown operation');
  } catch {
    console.error('[CONFLICT] ' + action + ' failed. Check source, file types and configuration. No activation.');
    process.exitCode = 1;
  }
}
