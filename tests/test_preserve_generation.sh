#!/usr/bin/env bash
# Real generation transaction in a disposable HOME with local GitHub transport.
set -Eeuo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME="$tmp/home" XDG_STATE_HOME="$tmp/state" XDG_CONFIG_HOME="$tmp/home/.config" XDG_DATA_HOME="$tmp/data"
export OPENCODE_SKIP_BINARY_INSTALL=1 BUN_INSTALL="$tmp/bun" PATH="$tmp/bin:$PATH"
export OPENCODE_RESOLVED_CONFIG_SHA="$(git rev-parse HEAD)" SOURCE_REPO="$PWD"
config="$HOME/.config/opencode"
profile="$HOME/.config/openchamber"
skills="$HOME/.agents/skills"
mkdir -p "$tmp/bin" "$HOME/.opencode/bin"
[[ ! -w /usr/local/bin ]] || { echo 'Run as an unprivileged user'; exit 2; }
cat > "$tmp/bin/gh" <<'GH'
#!/bin/bash
case "$*" in
  'auth status') exit 0 ;;
  *'/tarball/'*) git -C "$SOURCE_REPO" archive --format=tar.gz --prefix=src/ "${2##*/}" ;;
  *) exit 91 ;;
esac
GH
printf '#!/bin/sh\necho 2.6.4\n' > "$HOME/.opencode/bin/opencode"
chmod +x "$tmp/bin/gh" "$HOME/.opencode/bin/opencode"
generation() { bash scripts/install-opencode-generation.sh >> "$tmp/log" 2>&1; }
trap 'tail -40 "$tmp/log"' ERR
if [[ -n "${PREVIOUS_SHA:-}" ]]; then
  git show "$PREVIOUS_SHA:scripts/install-opencode-generation.sh" > "$tmp/old.sh"
  OPENCODE_RESOLVED_CONFIG_SHA="$PREVIOUS_SHA" bash "$tmp/old.sh" > "$tmp/log" 2>&1
else
  generation
fi
if grep -q bitrix24 "$config/opencode.json"; then exit 1; fi
mkdir -p "$config"/{secrets,skills/bitrix24,plugins/opencode-web-reboot} "$skills/telegram-send" "$profile"/{secrets,extensions/server-browser}
printf 'TEST_SECRET_VALUE' > "$config/secrets/bitrix24-mcp.token"
chmod 600 "$config/secrets/bitrix24-mcp.token"
printf 'TEST_SECRET_VALUE' > "$profile/secrets/external.token"
printf 'OPENAI_API_KEY=TEST_SECRET_VALUE\nYONOTE_API_KEY=TEST_SECRET_VALUE\n' > "$HOME/.config/opencode.env"
printf '{"projects":["private"],"telegram":"TEST_SECRET_VALUE"}' > "$profile/settings.json"
printf '{"chromePath":"/custom/chrome"}' > "$profile/extensions/server-browser/config.json"
printf '{"paths":["private"],"capabilityGrants":{"private":["read"]}}' > "$profile/extensions.json"
for file in skills/bitrix24/SKILL.md plugins/opencode-web-reboot/index.js commands/Personal.md tools/user.ts agents/User.md; do
  echo 'local' > "$config/$file"
done
printf '%s\n' '---' 'name: User' 'mode: subagent' '---' 'personal' > "$config/agents/User.md"
echo 'personal' > "$skills/telegram-send/SKILL.md"
echo '{ // custom
  "mcp":{"servers":{"localOnly":{"type":"local","command":["true"]}}}, "plugins":["jsonc-plugin"],}' > "$config/opencode.jsonc"
node - "$config/opencode.json" <<'NODE'
const fs = require('node:fs'), file = process.argv[2], c = JSON.parse(fs.readFileSync(file));
c.mcp.servers.bitrix24 = {type:'remote', url:'https://private.invalid/mcp',headers:{Authorization:'{file:./secrets/bitrix24-mcp.token}'}};
c.mcp.servers.memory.disabled = true;
delete c.mcp.servers.exa;
c.providers.private = {settings:{apiKey:'TEST_SECRET_VALUE'}};
c.plugins = ['./plugins/opencode-web-reboot'];
fs.writeFileSync(file, JSON.stringify(c));
NODE
sha256sum "$config"/{secrets/bitrix24-mcp.token,skills/bitrix24/SKILL.md,plugins/opencode-web-reboot/index.js,commands/Personal.md,tools/user.ts,agents/User.md,opencode.jsonc} \
    "$skills/telegram-send/SKILL.md" "$HOME/.config/opencode.env" "$profile"/{extensions.json,settings.json,extensions/server-browser/config.json,secrets/external.token} > "$tmp/expected"
export OPENCODE_UNIFIED_CUTOVER=12345678123456781234567812345678
for run in 1 2; do
  OPENCODE_UNIFIED_PHASE=prepare generation
  OPENCODE_UNIFIED_PHASE=activate generation
  sha256sum --check "$tmp/expected"
  [[ $(stat -c %a "$config/secrets/bitrix24-mcp.token") == 600 ]]
  node - "$config/opencode.json" <<'NODE'
const c = require(process.argv[2]), assert = require('node:assert/strict');
assert.equal(c.mcp.servers.bitrix24.headers.Authorization, '{file:./secrets/bitrix24-mcp.token}');
assert.equal(c.mcp.servers.memory.disabled, true);
assert.equal(c.mcp.servers.exa, undefined);
assert.deepEqual(c.plugins, ['./plugins/opencode-web-reboot']);
assert.ok(c.providers.private);
NODE
done
OPENCODE_UNIFIED_PHASE=prepare generation
echo 'latest' > "$config/commands/Personal.md"
if OPENCODE_UNIFIED_PHASE=activate generation; then exit 1; fi
grep -qx latest "$config/commands/Personal.md"
grep -q 'DISTRIBUTION REPORT' "$tmp/log"
grep -q 'CONFLICT' "$tmp/log"
if grep -Eq 'TEST_SECRET_VALUE|private.invalid' "$tmp/log"; then exit 1; fi
echo 'PASS: fresh install, two activations, private files, MCP, plugins, profile, concurrent edit and redaction'
