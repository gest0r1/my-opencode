import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { execFileSync } from 'node:child_process';
import { parseConfig } from './merge-user-plugins.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
const read = name => fs.readFileSync(path.join(root, name), 'utf8');
const version = JSON.parse(read('config/opencode/package.json')).dependencies['@opencode/plugin'];
if (!/^2\.\d+\.\d+$/.test(version)) throw Error('OpenCode plugin must use an exact v2 pin');
for (const file of ['install.sh', 'scripts/install-opencode-generation.sh', 'scripts/install-openchamber-v2-core.sh']) {
  const found = read(file).match(/OPENCODE_(?:INSTALL_)?VERSION="\$\{OPENCODE_INSTALL_VERSION:-(2\.\d+\.\d+)\}"/);
  if (found?.[1] !== version) throw Error(`${file}: OpenCode default differs from ${version}`);
}
const coordinator = 'scripts/install-openchamber-unified.sh';
if (!read('install-openchamber.sh').includes(`${coordinator}?ref=$CONFIG_SHA`))
  throw Error('Unified OpenChamber coordinator not pinned to the config SHA');
const coordinatorSource = read(coordinator);
const openchamber = coordinatorSource.match(/^EXPECTED_OPENCHAMBER_VERSION=(\d+\.\d+\.\d+)$/m)?.[1];
if (!openchamber) throw Error(`${coordinator}: OpenChamber pin missing`);
if (coordinatorSource.match(/^EXPECTED_OPENCODE_VERSION=(2\.\d+\.\d+)$/m)?.[1] !== version)
  throw Error(`${coordinator}: OpenCode pin differs from ${version}`);
if (read('scripts/install-openchamber-root.sh').match(/OPENCHAMBER_EXPECTED_VERSION="\$\{OPENCHAMBER_EXPECTED_VERSION:-(\d+\.\d+\.\d+)\}"/)?.[1] !== openchamber)
  throw Error('Legacy cutover and unified OpenChamber pins differ');
// The one-off SeVami v0.6.7 RUN exception must stay retired in every release.
for (const name of ['legacy-live-preflight-v067.mjs', 'legacy-live-preflight-v067.test.mjs']) {
  if (fs.existsSync(path.join(root, 'config/opencode/skills/task-management/scripts', name))) {
    throw Error('TEMPORARY_COMPAT_REMOVAL_REQUIRED: legacy v0.6.7 preflight bypass is not allowed');
  }
}
if (/isLegacySevami067Run|TEMPORARY_COMPAT_SEVAMI_067/.test(read('config/opencode/skills/task-management/scripts/gate-runner-cli.ts'))) {
  throw Error('TEMPORARY_COMPAT_REMOVAL_REQUIRED: gate runner still references retired legacy preflight bypass');
}

if (read('scripts/install-openchamber-v2-core.sh').match(/EXPECTED_OPENCHAMBER_VERSION="\$\{OPENCHAMBER_EXPECTED_VERSION:-(\d+\.\d+\.\d+)\}"/)?.[1] !== openchamber) {
  throw Error(`scripts/install-openchamber-v2-core.sh: OpenChamber default differs from ${openchamber}`);
}
const readme = read('README.md');
for (const [label, pinned] of [['OpenCode', version], ['OpenChamber', openchamber]]) {
  const stale = [...readme.matchAll(new RegExp(`${label}(?: RU)?:? \`?(\\d+\\.\\d+\\.\\d+)`, 'g'))].filter(match => match[1] !== pinned);
  if (stale.length) throw Error(`README.md: ${label} ${stale[0][1]} differs from ${pinned}`);
}
const lock = parseConfig(read('config/opencode/bun.lock'));
if (lock.workspaces[''].dependencies['@opencode/plugin'] !== version) throw Error('Plugin lock workspace differs from manifest');
for (const name of ['ai', 'plugin', 'client', 'protocol', 'schema', 'util']) {
  if (lock.packages[`@opencode/${name}`]?.[0] !== `@opencode/${name}@${version}`) throw Error(`Locked @opencode/${name} differs from ${version}`);
}
if (process.argv[2] === '--openchamber') {
  if (!process.argv[3]) throw Error('--openchamber requires the other checkout path');
  for (const file of ['package.json', 'packages/web/package.json', 'packages/electron/package.json']) {
    const actual = JSON.parse(fs.readFileSync(path.resolve(process.argv[3], file), 'utf8')).version;
    if (actual !== openchamber) throw Error(`OpenChamber ${file}: ${actual} differs from ${openchamber}`);
  }
  execFileSync(process.execPath, [path.resolve(process.argv[3], 'scripts/check-opencode-pins.mjs'), '--expected', version], { stdio: 'inherit', timeout: 10000 });
} else if (process.argv.length > 2) throw Error('Usage: node scripts/check-opencode-pins.mjs [--openchamber PATH]');
console.log(`PASS: distribution OpenCode pins ${version}, OpenChamber ${openchamber}`);
