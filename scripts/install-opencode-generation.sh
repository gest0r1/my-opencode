#!/usr/bin/env bash
set -Eeuo pipefail

REPO="${OPENCODE_CONFIG_REPO:-gest0r1/my-opencode}"
REF="${OPENCODE_CONFIG_REF:-main}"
OPENCODE_BIN="$HOME/.opencode/bin/opencode"
OPENCODE_INSTALL_VERSION="${OPENCODE_INSTALL_VERSION:-2.6.4}"

CONFIG_HOME="$HOME/.config/opencode"
CONFIG_PARENT="$HOME/.config"
SKILLS_HOME="$HOME/.agents/skills"
SKILLS_PARENT="$HOME/.agents"
ENV_FILE="$HOME/.config/opencode.env"
STATE_ROOT="${XDG_STATE_HOME:-$HOME/.local/state}/my-opencode"
PHASE="${OPENCODE_UNIFIED_PHASE:-}"
CUTOVER="${OPENCODE_UNIFIED_CUTOVER:-}"
if [[ -n "$PHASE" ]]; then
  [[ "$PHASE" == prepare || "$PHASE" == activate ]] && [[ "$CUTOVER" =~ ^[a-f0-9]{32}$ ]] || exit 2
fi
CUTOVER_DIR="$STATE_ROOT/openchamber-stage-$CUTOVER"
PREPARED_CONFIG="$CONFIG_PARENT/.opencode-unified-$CUTOVER"
PREPARED_SKILLS="$SKILLS_PARENT/.skills-unified-$CUTOVER"

BUN_INSTALL="${BUN_INSTALL:-$HOME/.bun}"
export BUN_INSTALL
export PATH="$HOME/.opencode/bin:$BUN_INSTALL/bin:$PATH"

for cmd in gh curl tar mktemp mv cp node grep; do
  command -v "$cmd" >/dev/null 2>&1 || {
    echo "Ошибка: требуется команда '$cmd'." >&2
    exit 1
  }
done

if [[ "$PHASE" != activate ]] && ! gh auth status >/dev/null 2>&1; then
  echo "Ошибка: GitHub CLI не авторизован. Выполни: gh auth login" >&2
  exit 1
fi

ensure_bun() {
  if command -v bun >/dev/null 2>&1; then
    return 0
  fi
  echo "Устанавливаю Bun для зависимостей локальных OpenCode V2 plugins..."
  curl -fsSL https://bun.sh/install | bash
  export BUN_INSTALL="${BUN_INSTALL:-$HOME/.bun}"
  export PATH="$BUN_INSTALL/bin:$PATH"
  command -v bun >/dev/null 2>&1 || {
    echo "Ошибка: Bun не установлен." >&2
    exit 1
  }
}

TMP_DIR="$(mktemp -d)"
STAGE_CONFIG=''
STAGE_SKILLS=''
BINARY_BACKUP="$TMP_DIR/opencode.previous"
HAD_BINARY=0
BINARY_UPDATE_ATTEMPTED=0
INSTALL_TRANSACTION_COMMITTED=0

if [[ -x "$OPENCODE_BIN" ]]; then
  cp -p "$OPENCODE_BIN" "$BINARY_BACKUP"
  HAD_BINARY=1
fi

rollback_binary() {
  (( BINARY_UPDATE_ATTEMPTED == 1 )) || return 0
  (( INSTALL_TRANSACTION_COMMITTED == 0 )) || return 0

  if (( HAD_BINARY == 1 )) && [[ -f "$BINARY_BACKUP" ]]; then
    mkdir -p "$(dirname "$OPENCODE_BIN")"
    local tmp="${OPENCODE_BIN}.rollback.${BASHPID}"
    cp -p "$BINARY_BACKUP" "$tmp"
    mv -f "$tmp" "$OPENCODE_BIN"
    echo "OpenCode binary rollback: restored previous executable." >&2
  else
    rm -f -- "$OPENCODE_BIN"
    echo "OpenCode binary rollback: removed incomplete new executable." >&2
  fi
}

cleanup() {
  local status=$?
  if (( status != 0 )); then
    rollback_binary || true
  fi
  [[ -z "$STAGE_CONFIG" || ! -e "$STAGE_CONFIG" ]] || rm -rf -- "$STAGE_CONFIG"
  [[ -z "$STAGE_SKILLS" || ! -e "$STAGE_SKILLS" ]] || rm -rf -- "$STAGE_SKILLS"
  rm -rf -- "$TMP_DIR"
  return "$status"
}
trap cleanup EXIT

ARCHIVE="$TMP_DIR/repo.tar.gz"
SRC="$TMP_DIR/src"
if [[ "$PHASE" == activate ]]; then
  CONFIG_SHA="${OPENCODE_RESOLVED_CONFIG_SHA:?Exact prepared config SHA is required}"
  [[ -f "$CUTOVER_DIR/prepared" && "$(cat "$CUTOVER_DIR/prepared")" == "$CONFIG_SHA $OPENCODE_INSTALL_VERSION" ]]
  SRC="$CUTOVER_DIR/source"
  STAGE_CONFIG="$PREPARED_CONFIG"
  STAGE_SKILLS="$PREPARED_SKILLS"
  [[ -d "$STAGE_CONFIG" && -d "$STAGE_SKILLS" ]]
  node "$SRC/scripts/installed-provenance.mjs" verify "$STAGE_CONFIG"
  helper="$SRC/scripts/preserve-local-config.mjs"
  inputs="$(cat "$CUTOVER_DIR/inputs")"
  candidate="$(node "$helper" fingerprint "$STAGE_CONFIG" "$STAGE_SKILLS")"
  [[ "$candidate" == "$(cat "$CUTOVER_DIR/candidate")" ]] || { echo '[CONFLICT] Staged files changed' >&2; exit 1; }
else
mkdir -p "$SRC" "$CONFIG_PARENT" "$SKILLS_PARENT" "$STATE_ROOT"

echo "Скачиваю конфигурацию $REPO@$REF..."
CONFIG_SHA="${OPENCODE_RESOLVED_CONFIG_SHA:-$(gh api "repos/$REPO/commits/$REF" --jq .sha)}"
gh api "repos/$REPO/tarball/$CONFIG_SHA" > "$ARCHIVE"
tar -xzf "$ARCHIVE" -C "$SRC" --strip-components=1

[[ -f "$SRC/config/opencode/opencode.json" ]] || {
  echo "Ошибка: config/opencode/opencode.json отсутствует в $REPO@$REF" >&2
  exit 1
}
[[ -d "$SRC/config/opencode/agent" ]] || {
  echo "Ошибка: config/opencode/agent отсутствует в $REPO@$REF" >&2
  exit 1
}


# ---- Build complete candidate trees outside active lookup paths ------------

STAGE_CONFIG="$(mktemp -d "$CONFIG_PARENT/.opencode-stage.XXXXXXXX")"
STAGE_SKILLS="$(mktemp -d "$SKILLS_PARENT/.skills-stage.XXXXXXXX")"

# Materialize both repository trees with the same trusted installer. Never
# execute scripts from the historical archive or use installed bytes as base.
build_tree() {
  local dist=$1 config=$2 skills=$3 entry
  mkdir -p "$config/agents" "$config/commands" "$config/tools" "$skills"
  shopt -s dotglob nullglob
  for entry in "$dist/config/opencode/"*; do
    case "$(basename "$entry")" in
      agent|command|tool|node_modules|.runtime-source.json) continue ;;
    esac
    cp -a "$entry" "$config/"
  done
  shopt -u dotglob nullglob
  if [[ -d "$dist/config/opencode/command" ]]; then
    cp -a "$dist/config/opencode/command/." "$config/commands/"
  fi
  if [[ -d "$dist/config/opencode/tool" ]]; then
    find "$dist/config/opencode/tool" -maxdepth 1 -type f \( -name '*.ts' -o -name '*.js' \) -print0 |
      while IFS= read -r -d '' tool_file; do cp -a "$tool_file" "$config/tools/"; done
  fi
  bash "$SRC/scripts/install-opencode-agents.sh" "$dist/config/opencode/agent" "$config/agents"
  node "$SRC/scripts/materialize-opencode-trusted-paths.mjs" "$config/agents" "$HOME"
  cp -a "$dist/config/agents/skills/." "$skills/"
}

helper="$SRC/scripts/preserve-local-config.mjs"
inputs="$(node "$helper" fingerprint "$CONFIG_HOME" "$SKILLS_HOME")"
previous="$(node "$helper" revision "$CONFIG_HOME" "$REPO")"
base=''
old_skills=''
if [[ -n "$previous" ]]; then
  base="$TMP_DIR/base"
  old_skills="$TMP_DIR/base-skills"
  old_source="$SRC"
  if [[ "$previous" != "$CONFIG_SHA" ]]; then
    old_source="$TMP_DIR/previous"
    mkdir "$old_source"
    gh api "repos/$REPO/tarball/$previous" | tar -xz -C "$old_source" --strip-components=1
  fi
  build_tree "$old_source" "$base" "$old_skills"
fi
build_tree "$SRC" "$STAGE_CONFIG" "$STAGE_SKILLS"

# Never pass the installer GitHub credentials into user-controlled package or plugin code.
unset GH_TOKEN GITHUB_TOKEN
echo '=== DISTRIBUTION REPORT ==='
if [[ "${OPENCHAMBER_REF:-}" =~ ^[a-f0-9]{40}$ && "${EXPECTED_OPENCHAMBER_VERSION:-}" =~ ^[0-9.]+$ ]]; then
  echo "OpenChamber RU $EXPECTED_OPENCHAMBER_VERSION app=$OPENCHAMBER_REF"
fi
[[ "$OPENCODE_INSTALL_VERSION" =~ ^[0-9.]+$ && "$CONFIG_SHA" =~ ^[a-f0-9]{40}$ ]] || exit 2
echo "OpenCode $OPENCODE_INSTALL_VERSION previous=${previous:-unknown} candidate=$CONFIG_SHA"
if ! node "$helper" merge "$CONFIG_HOME" "$STAGE_CONFIG" "$SKILLS_HOME" "$STAGE_SKILLS" "$base" "$old_skills"; then
  echo '=== END DISTRIBUTION REPORT (BLOCKED) ==='
  exit 1
fi
echo '=== END DISTRIBUTION REPORT (STAGED) ==='

# V2 local plugins resolve external dependencies from the config directory.
# Install them before commit so an unavailable/incompatible dependency cannot
# corrupt the active configuration.
ensure_bun
bash "$SRC/scripts/install-opencode-dependencies.sh" "$STAGE_CONFIG" "$STATE_ROOT"

# Validate config and local V2 plugin entrypoints before touching active paths.
node - "$STAGE_CONFIG/opencode.json" <<'NODE'
const fs = require("node:fs");
const file = process.argv[2];
const config = JSON.parse(fs.readFileSync(file, "utf8"));
if ("agent" in config || "agents" in config) throw new Error("Agent definitions must live only in agents/*.md");
if ("plugin" in config) throw new Error("V1 key 'plugin' is not allowed in OpenCode V2 config");
if (config.plugins != null && !Array.isArray(config.plugins)) throw new Error("'plugins' must be an array");
if (config.instructions != null && (!Array.isArray(config.instructions) || config.instructions.length > 0)) {
  throw new Error("OpenCode V2 does not load config.instructions; use global AGENTS.md");
}
NODE

# Validate the exact V2 files loaded by pipeline-runtime before committing the generation.
# A missing command/agent must fail staging, not silently weaken runtime reload checks.
for required_runtime_file in \
  plugins/pipeline-runtime.ts \
  plugins/runtime-version-files.mjs \
  skills/task-management/scripts/pipeline-dispatch.ts \
  commands/pipeline-run.md \
  skills/task-management/run-worker-rules.md \
  agents/OpenStageOrchestrator.md; do
  [[ -f "$STAGE_CONFIG/$required_runtime_file" ]] || {
    echo "Ошибка: required V2 runtime file missing: $required_runtime_file" >&2
    exit 1
  }
done

(
  cd "$STAGE_CONFIG"
  bun -e '
    const mod = await import("./plugins/pipeline-runtime.ts");
    if (!mod.default || typeof mod.default.id !== "string" || typeof mod.default.setup !== "function") {
      throw new Error("pipeline-runtime.ts is not a valid OpenCode V2 Plugin.define export");
    }
  '
)

(
  cd "$STAGE_CONFIG"
  bun -e '
    const mod = await import("./plugins/github-handoff.ts");
    if (!mod.default || typeof mod.default.setup !== "function") {
      throw new Error("github-handoff.ts is not a native V2 plugin");
    }
  '
)

# Write provenance from the staged bytes and the exact downloaded GitHub commit.
# This replaces the stale source-side .runtime-source.json before the atomic swap.
node "$SRC/scripts/installed-provenance.mjs" write \
  "$STAGE_CONFIG" "$REPO" "$CONFIG_SHA" "$OPENCODE_INSTALL_VERSION"
node "$SRC/scripts/installed-provenance.mjs" verify "$STAGE_CONFIG"

[[ -f "$STAGE_CONFIG/AGENTS.md" ]] || {
  echo "Ошибка: global AGENTS.md missing from staged OpenCode V2 config." >&2
  exit 1
}
grep -Fq '# Shell Non-Interactive Strategy (Global)' "$STAGE_CONFIG/AGENTS.md" || {
  echo "Ошибка: managed shell strategy missing from global AGENTS.md." >&2
  exit 1
}
[[ ! -e "$STAGE_CONFIG/plugins/shell-strategy" ]] || {
  echo "Ошибка: shell-strategy must not live under plugins/ in V2." >&2
  exit 1
}
fi

if [[ "$PHASE" == prepare ]]; then
  (umask 077; mkdir "$CUTOVER_DIR")
  mkdir -p "$CUTOVER_DIR/source/config" "$CUTOVER_DIR/source/scripts"
  cp "$SRC/config/opencode.env.example" "$CUTOVER_DIR/source/config/"
  cp "$SRC/scripts/"{installed-provenance,preserve-local-config,merge-user-plugins,preserve-agent-colors}.mjs "$CUTOVER_DIR/source/scripts/"
  printf '%s\n' "$inputs" > "$CUTOVER_DIR/inputs"
  node "$helper" fingerprint "$STAGE_CONFIG" "$STAGE_SKILLS" > "$CUTOVER_DIR/candidate"
  if [[ "${OPENCODE_SKIP_BINARY_INSTALL:-0}" != 1 ]]; then
    mkdir "$CUTOVER_DIR/binary-home"
    curl -fsSL https://opencode.ai/v2/install | HOME="$CUTOVER_DIR/binary-home" bash -s -- --version "$OPENCODE_INSTALL_VERSION"
    prepared_binary="$CUTOVER_DIR/binary-home/.opencode/bin/opencode"
    [[ -x "$prepared_binary" && "$("$prepared_binary" --version | sed -E 's/^opencode[[:space:]]+v?//')" == "$OPENCODE_INSTALL_VERSION" ]]
  fi
  mv -T -- "$STAGE_CONFIG" "$PREPARED_CONFIG"
  STAGE_CONFIG=''
  mv -T -- "$STAGE_SKILLS" "$PREPARED_SKILLS"
  STAGE_SKILLS=''
  printf '%s\n' "$CONFIG_SHA $OPENCODE_INSTALL_VERSION" > "$CUTOVER_DIR/prepared"
  exit 0
fi

check_inputs() {
  local current
  current="$(node "$helper" fingerprint "$CONFIG_HOME" "$SKILLS_HOME")"
  [[ "$inputs" == "$current" ]] || { echo '[CONFLICT] Local files changed during staging. Retry the update.' >&2; exit 1; }
}
check_inputs
if [[ -z "$PHASE" && ( -d "$CONFIG_HOME" || -d "$SKILLS_HOME" ) ]]; then
  backup="$(mktemp -d "$STATE_ROOT/opencode-backup.XXXXXXXX")"
  (
    cd "$HOME"
    for item in .config/opencode .agents/skills .config/opencode.env .opencode/bin/opencode; do
      if [[ -e "$item" || -L "$item" ]]; then cp -a --parents -- "$item" "$backup"; fi
    done
    touch "$backup/complete"
  )
  echo "Backup: $backup"
fi

# ---- Binary phase: only after config/plugin validation --------------------

if [[ "$PHASE" == activate ]]; then
  prepared_binary="$CUTOVER_DIR/binary-home/.opencode/bin/opencode"
  if [[ -x "$prepared_binary" ]]; then
    BINARY_UPDATE_ATTEMPTED=1
    mkdir -p "$(dirname "$OPENCODE_BIN")"
    install -m 755 "$prepared_binary" "$OPENCODE_BIN.prepared-$CUTOVER"
    mv -Tf "$OPENCODE_BIN.prepared-$CUTOVER" "$OPENCODE_BIN"
  fi
elif [[ "${OPENCODE_SKIP_BINARY_INSTALL:-0}" == "1" ]]; then
  echo "Пропускаю обновление бинарника OpenCode (config-only mode)."
else
  BINARY_UPDATE_ATTEMPTED=1
  echo "Устанавливаю/обновляю OpenCode до $OPENCODE_INSTALL_VERSION официальным установщиком..."
  curl -fsSL https://opencode.ai/v2/install | bash -s -- --version "$OPENCODE_INSTALL_VERSION"
fi

if [[ ! -x "$OPENCODE_BIN" ]]; then
  echo "Ошибка: OpenCode не найден после binary phase: $OPENCODE_BIN" >&2
  exit 1
fi

installed_version="$("$OPENCODE_BIN" --version | sed -E 's/^opencode[[:space:]]+v?//')"
if [[ "$installed_version" != "$OPENCODE_INSTALL_VERSION" ]]; then
  echo "Ошибка версии OpenCode: expected=$OPENCODE_INSTALL_VERSION actual=$installed_version" >&2
  exit 1
fi
echo "OpenCode binary validated: $installed_version"

# ---- Atomic commit ---------------------------------------------------------

STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
CONFIG_BACKUP="$CONFIG_PARENT/.opencode-prev-$STAMP-${BASHPID}"
SKILLS_BACKUP="$SKILLS_PARENT/.skills-prev-$STAMP-${BASHPID}"
had_config=0
had_skills=0
config_committed=0
skills_committed=0

rollback_transaction() {
  set +e
  if (( skills_committed == 1 )); then
    rm -rf -- "$SKILLS_HOME"
    if (( had_skills == 1 )) && [[ -e "$SKILLS_BACKUP" ]]; then
      mv "$SKILLS_BACKUP" "$SKILLS_HOME"
    fi
  elif (( had_skills == 1 )) && [[ -e "$SKILLS_BACKUP" && ! -e "$SKILLS_HOME" ]]; then
    mv "$SKILLS_BACKUP" "$SKILLS_HOME"
  fi

  if (( config_committed == 1 )); then
    rm -rf -- "$CONFIG_HOME"
    if (( had_config == 1 )) && [[ -e "$CONFIG_BACKUP" ]]; then
      mv "$CONFIG_BACKUP" "$CONFIG_HOME"
    fi
  elif (( had_config == 1 )) && [[ -e "$CONFIG_BACKUP" && ! -e "$CONFIG_HOME" ]]; then
    mv "$CONFIG_BACKUP" "$CONFIG_HOME"
  fi
  set -e
}

check_inputs
if [[ "$PHASE" == activate && -f "$STATE_ROOT/openchamber-cutover-$CUTOVER/guarded" ]]; then
  touch "$STATE_ROOT/openchamber-cutover-$CUTOVER/swapping"
fi
if [[ -e "$CONFIG_HOME" ]]; then
  mv "$CONFIG_HOME" "$CONFIG_BACKUP"
  had_config=1
fi
if ! mv "$STAGE_CONFIG" "$CONFIG_HOME"; then
  rollback_transaction
  echo "Ошибка: atomic config commit failed; previous config restored." >&2
  exit 1
fi
STAGE_CONFIG=''
config_committed=1

if [[ -e "$SKILLS_HOME" ]]; then
  if ! mv "$SKILLS_HOME" "$SKILLS_BACKUP"; then rollback_transaction; exit 1; fi
  had_skills=1
fi
if ! mv "$STAGE_SKILLS" "$SKILLS_HOME"; then
  rollback_transaction
  echo "Ошибка: atomic skills commit failed; previous config/skills restored." >&2
  exit 1
fi
STAGE_SKILLS=''
skills_committed=1

# Binary + config + skills now form one validated generation. From this point
# onward a failure in optional env/launcher housekeeping must not roll the
# executable back to a generation that no longer matches the active config.
INSTALL_TRANSACTION_COMMITTED=1

# Commit is complete. Old active trees are no longer in any OpenCode lookup
# path; remove them instead of leaving duplicate config/plugin/agent locations.
rm -rf -- "$CONFIG_BACKUP" "$SKILLS_BACKUP"

# ---- Persistent env --------------------------------------------------------

if [[ ! -e "$ENV_FILE" && ! -L "$ENV_FILE" ]]; then
  ENV_NEW="$(mktemp "$CONFIG_PARENT/.opencode.env.XXXXXXXX")"
  cp "$SRC/config/opencode.env.example" "$ENV_NEW"
  echo "Создан $ENV_FILE — добавь необходимые MCP/интеграционные секреты."
  chmod 600 "$ENV_NEW"
  mv -f "$ENV_NEW" "$ENV_FILE"
else
  echo "$ENV_FILE уже существует — не перезаписываю."
fi

# ---- Shell env + managed launcher -----------------------------------------

ensure_shell_env_loader() {
  local rc_file="$1"
  local marker_begin="# >>> my-opencode env >>>"
  local tmp

  touch "$rc_file"
  if grep -Fq "$marker_begin" "$rc_file"; then
    return 0
  fi

  tmp="$(mktemp "${rc_file}.tmp.XXXXXXXX")"
  cat "$rc_file" > "$tmp"
  cat >> "$tmp" <<'EOF'

# >>> my-opencode env >>>
set -a
if [ -f "$HOME/.config/opencode.env" ]; then
  . "$HOME/.config/opencode.env"
fi
set +a
# <<< my-opencode env <<<
EOF
  chmod --reference="$rc_file" "$tmp" 2>/dev/null || chmod 600 "$tmp"
  mv -f "$tmp" "$rc_file"
  echo "Добавлена загрузка opencode.env: $rc_file"
}

ensure_shell_env_loader "$HOME/.bashrc"
ensure_shell_env_loader "$HOME/.profile"

if [[ "${OPENCODE_USER_LAUNCHER_ONLY:-0}" != 1 && -d /usr/local/bin && -w /usr/local/bin ]]; then
  LAUNCHER="/usr/local/bin/opencode"
else
  mkdir -p "$HOME/.local/bin"
  LAUNCHER="$HOME/.local/bin/opencode"
fi
if [[ -n "$LAUNCHER" ]]; then
  manage_launcher=0

  if [[ ! -e "$LAUNCHER" && ! -L "$LAUNCHER" ]]; then
    manage_launcher=1
  elif [[ -L "$LAUNCHER" ]]; then
    launcher_target="$(readlink -f "$LAUNCHER" 2>/dev/null || true)"
    [[ "$launcher_target" == "$OPENCODE_BIN" ]] && manage_launcher=1
  elif grep -q '^# managed-by: my-opencode$' "$LAUNCHER" 2>/dev/null; then
    manage_launcher=1
  fi

  if (( manage_launcher == 1 )); then
    LAUNCHER_TMP="$(mktemp "$(dirname "$LAUNCHER")/.opencode.XXXXXXXX")"
    cat > "$LAUNCHER_TMP" <<'EOF'
#!/usr/bin/env bash
# managed-by: my-opencode
set -a
if [[ -f "$HOME/.config/opencode.env" ]]; then
  # shellcheck disable=SC1090
  . "$HOME/.config/opencode.env"
fi
set +a
exec "$HOME/.opencode/bin/opencode" "$@"
EOF
    chmod 755 "$LAUNCHER_TMP"
    mv -f "$LAUNCHER_TMP" "$LAUNCHER"
    echo "Установлен launcher: $LAUNCHER (единый opencode.env)"
  else
    echo "Не изменяю существующий $LAUNCHER: он не управляется my-opencode." >&2
  fi
fi

# Final invariants: no active legacy plugin/agent paths and local V2 plugin
# dependencies are present in the committed tree.
[[ -f "$CONFIG_HOME/node_modules/@opencode/plugin/package.json" ]] || {
  echo "Ошибка: @opencode/plugin dependency missing after commit." >&2
  exit 1
}
[[ -x "$CONFIG_HOME/node_modules/.bin/tsx" ]] || {
  echo "Ошибка: pipeline tsx missing after commit." >&2
  exit 1
}
[[ ! -e "$CONFIG_HOME/plugins/shell-strategy" ]] || {
  echo "Ошибка: legacy shell-strategy plugin path still active." >&2
  exit 1
}
[[ ! -e "$CONFIG_HOME/agent" ]] || {
  echo "Ошибка: legacy singular agent path still active." >&2
  exit 1
}
[[ ! -e "$CONFIG_HOME/command" ]] || {
  echo "Ошибка: legacy singular command path still active." >&2
  exit 1
}
[[ -d "$CONFIG_HOME/commands" ]] || {
  echo "Ошибка: canonical commands path missing after commit." >&2
  exit 1
}
[[ ! -e "$CONFIG_HOME/tool" ]] || {
  echo "Ошибка: legacy singular tool path still active." >&2
  exit 1
}
[[ -d "$CONFIG_HOME/tools" ]] || {
  echo "Ошибка: canonical tools path missing after commit." >&2
  exit 1
}
[[ -f "$CONFIG_HOME/plugins/github-handoff.ts" ]] || {
  echo "Ошибка: github-handoff native V2 plugin missing after commit." >&2
  exit 1
}

# Retire receipts from the superseded config no-op policy.
rm -f -- "$STATE_ROOT/config-generation.json"

echo "Готово: OpenCode и конфигурация $REPO@$REF установлены атомарно."
echo "Проверка: $OPENCODE_BIN --version -> $("$OPENCODE_BIN" --version)"
if [[ "$PHASE" == activate ]]; then rm -rf -- "$CUTOVER_DIR"; fi

