import { isDeepStrictEqual as same } from 'node:util';

// Preserve strings while stripping JSONC comments and trailing commas.
export function parseConfig(text) {
  let result = '', quoted = false, escaped = false;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (quoted) { result += c; if (escaped) escaped = false; else if (c === '\\') escaped = true; else if (c === '"') quoted = false; continue; }
    if (c === '"') { quoted = true; result += c; continue; }
    if (c === '/' && text[i + 1] === '/') { while (i < text.length && text[i] !== '\n') i++; result += '\n'; continue; }
    if (c === '/' && text[i + 1] === '*') { const end = text.indexOf('*/', i + 2); if (end < 0) throw Error('Unterminated JSONC comment'); i = end + 1; result += ' '; continue; }
    if (c === ',') { let j = i + 1; while (/\s/.test(text[j] ?? '') && j < text.length) j++; if (text[j] === ']' || text[j] === '}') continue; }
    result += c;
  }
  // A second string-aware pass handles commas followed by comments.
  let clean = ''; quoted = false; escaped = false;
  for (let i = 0; i < result.length; i++) {
    const c = result[i];
    if (quoted) { clean += c; if (escaped) escaped = false; else if (c === '\\') escaped = true; else if (c === '"') quoted = false; continue; }
    if (c === '"') quoted = true;
    if (c === ',') { let j = i + 1; while (j < result.length && /\s/.test(result[j])) j++; if (result[j] === ']' || result[j] === '}') continue; }
    clean += c;
  }
  const value = JSON.parse(clean);
  if (!value || typeof value !== 'object' || Array.isArray(value)) throw Error('Config must be an object');
  return value;
}
function normalize(entry) {
  if (typeof entry === 'string' && entry.trim()) return entry;
  if (Array.isArray(entry) && typeof entry[0] === 'string' && entry.length <= 2) return { package: entry[0], ...(entry[1] === undefined ? {} : { options: entry[1] }) };
  if (entry && typeof entry === 'object' && typeof entry.package === 'string' && entry.package.trim()) return entry;
  throw Error('Invalid plugin entry');
}
function spec(entry) { return typeof entry === 'string' ? entry : entry.package; }
function identity(entry) {
  const name = spec(entry);
  return /^(?:@[^/]+\/)?[\w.-]+@[^/@]+$/.test(name) ? name.slice(0, name.lastIndexOf('@')) : name;
}

function pluginMap(config) {
  const entries = new Map();
  for (const key of ['plugin', 'plugins']) {
    if (config[key] !== undefined && !Array.isArray(config[key])) throw Error('Invalid plugin list');
    for (const value of config[key] ?? []) {
      const entry = normalize(value);
      const id = identity(entry);
      if (entries.has(id) && !same(entries.get(id), entry)) throw Error('Duplicate plugin conflict');
      entries.set(id, entry);
    }
  }
  return entries;
}

const object = value => value !== null && typeof value === 'object' && !Array.isArray(value);
const own = (value, key) => value && Object.hasOwn(value, key) ? value[key] : undefined;

// A server/provider is one trust boundary. Never combine one side's credentials
// with the other side's URL. Arrays (including permission order) are atomic.
function choose(base, user, next, keys) {
  const [section, group] = keys;
  if (same(user, next) || same(base, next)) return user;
  if (next === undefined && (section === 'mcp' || section === 'plugins')) return user;
  const container = section === 'mcp' && (keys.length === 1 || (keys.length === 2 && group === 'servers'));
  if (!container && same(user, base)) return next;
  if (object(user) && object(next) && (base === undefined || object(base))) {
    if (section === 'plugins' || (section === 'mcp' && !container) || (section === 'providers' && keys.length >= 2)) {
      throw Error('Endpoint conflict');
    }
    const result = [];
    for (const key of new Set([...Object.keys(user), ...Object.keys(next)])) {
      const merged = choose(own(base, key), own(user, key), own(next, key), [...keys, key]);
      if (merged !== undefined) result.push([key, merged]);
    }
    return Object.fromEntries(result);
  }
  if (same(user, base)) return next;
  throw Error('Setting conflict');
}

export function mergeConfig(base, user, next, conflict) {
  if (!user) return next;
  const result = new Map();
  const old = base ?? {};
  for (const key of new Set([...Object.keys(user), ...Object.keys(next)])) {
    if (key === 'plugin' || key === 'plugins') continue;
    try {
      // An absent global model means inherit, even if the package adds a pin.
      const value = key === 'model' ? user.model
        : choose(own(old, key), own(user, key), own(next, key), [key]);
      if (key === 'model') {
        if (value == null) continue;
        if (!(typeof value === 'string' && value.trim()) &&
            !(object(value) && typeof value.providerID === 'string' && typeof value.model === 'string')) {
          throw Error('Invalid model');
        }
      }
      if (value !== undefined) result.set(key, value);
    } catch { conflict(key); }
  }
  const [previous, local, incoming] = [old, user, next].map(pluginMap);
  const plugins = [];
  for (const id of new Set([...local.keys(), ...incoming.keys()])) {
    try {
      const entry = choose(previous.get(id), local.get(id), incoming.get(id), ['plugins']);
      if (entry !== undefined) plugins.push(entry);
    } catch { conflict('plugins'); }
  }
  result.set('plugins', plugins);
  return Object.fromEntries(result);
}
