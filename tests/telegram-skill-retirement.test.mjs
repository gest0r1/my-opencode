import { test } from 'node:test';
import assert from 'node:assert/strict';
import { preserve } from '../scripts/preserve-local-config.mjs';
import { access, mkdtemp, mkdir, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const repoRoot = fileURLToPath(new URL('../', import.meta.url));

test('retired telegram-send is absent from the installed source', async () => {
  await assert.rejects(
    access(join(repoRoot, 'config/opencode/skills/telegram-send/SKILL.md')),
    { code: 'ENOENT' },
  );
});

test('generation keeps existing Telegram and independent skills in both roots', async () => {
  const root = await mkdtemp(join(tmpdir(), 'telegram-skill-'));
  const [config, skills, staged, stagedSkills] = ['config', 'skills', 'new config', 'new skills'].map(p => join(root, p));
  try {
    await mkdir(staged);
    await mkdir(stagedSkills);
    await writeFile(join(staged, 'opencode.json'), '{}');
    for (const dir of [join(config, 'skills'), skills]) {
      for (const name of ['telegram-send', 'my-custom']) {
        await mkdir(join(dir, name), { recursive: true });
        await writeFile(join(dir, name, 'SKILL.md'), 'fixture');
      }
    }
    preserve(config, staged, skills, stagedSkills);
    for (const dir of [join(staged, 'skills'), stagedSkills]) {
      for (const name of ['telegram-send', 'my-custom']) {
        assert.equal(await readFile(join(dir, name, 'SKILL.md'), 'utf8'), 'fixture');
      }
    }
  } finally { await rm(root, { recursive: true, force: true }); }
});
