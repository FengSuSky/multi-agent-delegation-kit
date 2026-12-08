#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: install.sh [options]

Install or upgrade the portable multi-agent-delegation skill while preserving user-level configuration.

Options:
  --skill-only          Install/upgrade ~/.agents/skills/multi-agent-delegation and init user config if missing (default)
  --with-rules          Also idempotently inject delegation rules into ~/.gemini/AGENTS.md and ~/.claude/CLAUDE.md
  --with-prompts        Also install the full prompt templates from prompts/ into ~/.gemini/AGENTS.md and ~/.claude/CLAUDE.md (backs up existing files)
  --with-hooks          Also install the AGY PreToolUse guard hook into ~/.gemini/config/hooks.json (backs up, keeps other hooks)
  --profile <name>      Initialize user config from a built-in profile (agy-cursor-zhipu | agy-neon-claude | claude-cursor-auto | claude-deepseek-glm | tri-neon-deepseek-cursor | agy-only)
  --init-project <dir>  Also scaffold <dir>/.agents/delegation/{config.env,overrides.md} if missing
  --dry-run             Preview all actions without modifying any files
  -h, --help            Show this help
EOF
}

WITH_RULES="0"
WITH_PROMPTS="0"
WITH_HOOKS="0"
DRY_RUN="0"
PROFILE_NAME=""
INIT_PROJECT_DIR=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --skill-only) WITH_RULES="0"; shift 1 ;;
    --with-rules) WITH_RULES="1"; shift 1 ;;
    --with-prompts) WITH_PROMPTS="1"; shift 1 ;;
    --with-hooks) WITH_HOOKS="1"; shift 1 ;;
    --profile) PROFILE_NAME="$2"; shift 2 ;;
    --init-project) INIT_PROJECT_DIR="$2"; shift 2 ;;
    --dry-run) DRY_RUN="1"; shift 1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILL_SRC="${KIT_DIR}/skill/multi-agent-delegation"
SKILL_DST="${HOME}/.agents/skills/multi-agent-delegation"
AGY_SKILL_LINK="${HOME}/.gemini/config/skills/multi-agent-delegation"
DELEGATE_BIN_DIR="${HOME}/.local/bin"
DELEGATE_BIN="${DELEGATE_BIN_DIR}/delegate"
USER_CFG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/multi-agent-delegation"
AGENTS_RULE_DST="${HOME}/.gemini/AGENTS.md"
CLAUDE_RULE_DST="${HOME}/.claude/CLAUDE.md"
AGY_HOOKS_DST="${HOME}/.gemini/config/hooks.json"

if [[ -n "$PROFILE_NAME" && ! -f "${SKILL_SRC}/profiles/${PROFILE_NAME}.env" ]]; then
  echo "Error: unknown profile '${PROFILE_NAME}'. Available profiles:" >&2
  ls -1 "${SKILL_SRC}/profiles"/*.env | xargs -n1 basename | sed 's/\.env$//' | sed 's/^/  - /' >&2
  exit 1
fi

echo "==> Checking available agent CLIs on this machine:"
for bin in agy claude agent; do
  if command -v "$bin" >/dev/null 2>&1; then
    echo "  [OK]      $bin -> $(command -v "$bin")"
  else
    echo "  [MISSING] $bin (optional; configure your profile or DELEGATE_DISABLED_HARNESSES)"
  fi
done
echo ""

# 1. Install / Upgrade Skill
echo "==> Step 1: Install/Upgrade Skill -> ${SKILL_DST}"
if [[ "$DRY_RUN" == "1" ]]; then
  echo "  [DRY-RUN] mkdir -p \"${HOME}/.agents/skills\""
  echo "  [DRY-RUN] sync \"${SKILL_SRC}\" -> \"${SKILL_DST}\""
  echo "  [DRY-RUN] chmod +x \"${SKILL_DST}/scripts/run_delegate.sh\" \"${SKILL_DST}/scripts/load_config.sh\""
  echo "  [DRY-RUN] link \"${AGY_SKILL_LINK}\" -> \"${SKILL_DST}\""
  echo "  [DRY-RUN] mkdir -p \"${DELEGATE_BIN_DIR}\"; link \"${DELEGATE_BIN}\" -> \"${SKILL_DST}/scripts/run_delegate.sh\""
else
  mkdir -p "${HOME}/.agents/skills"
  rm -rf "${SKILL_DST}"
  cp -R "${SKILL_SRC}" "${SKILL_DST}"
  chmod +x "${SKILL_DST}/scripts/run_delegate.sh" "${SKILL_DST}/scripts/load_config.sh"
  bash -n "${SKILL_DST}/scripts/run_delegate.sh"
  bash -n "${SKILL_DST}/scripts/load_config.sh"
  mkdir -p "$(dirname "${AGY_SKILL_LINK}")"
  if [[ -e "${AGY_SKILL_LINK}" && ! -L "${AGY_SKILL_LINK}" ]]; then
    ts="$(date +%Y%m%d%H%M%S)"
    mv "${AGY_SKILL_LINK}" "${AGY_SKILL_LINK}.bak.${ts}"
    echo "  [BACKUP] ${AGY_SKILL_LINK}.bak.${ts}"
  fi
  ln -sfn "${SKILL_DST}" "${AGY_SKILL_LINK}"
  mkdir -p "${DELEGATE_BIN_DIR}"
  if [[ -e "${DELEGATE_BIN}" && ! -L "${DELEGATE_BIN}" ]]; then
    ts="$(date +%Y%m%d%H%M%S)"
    mv "${DELEGATE_BIN}" "${DELEGATE_BIN}.bak.${ts}"
    echo "  [BACKUP] ${DELEGATE_BIN}.bak.${ts}"
  fi
  ln -sfn "${SKILL_DST}/scripts/run_delegate.sh" "${DELEGATE_BIN}"
  echo "  [DONE] Skill installed, linked for Antigravity global discovery, and scripts syntax-verified."
  echo "  [DONE] Short command linked: ${DELEGATE_BIN}"
fi

# 2. Preserve or initialize user-level configuration (never overwrite!)
echo ""
echo "==> Step 2: Ensure user-level config -> ${USER_CFG_DIR} (preserved across upgrades)"
if [[ "$DRY_RUN" == "1" ]]; then
  if [[ -f "${USER_CFG_DIR}/config.env" ]]; then
    echo "  [DRY-RUN] KEEP existing ${USER_CFG_DIR}/config.env"
  elif [[ -n "$PROFILE_NAME" ]]; then
    echo "  [DRY-RUN] CREATE ${USER_CFG_DIR}/config.env from profile '${PROFILE_NAME}'"
  else
    echo "  [DRY-RUN] CREATE ${USER_CFG_DIR}/config.env from default template"
  fi
  if [[ -f "${USER_CFG_DIR}/overrides.md" ]]; then
    echo "  [DRY-RUN] KEEP existing ${USER_CFG_DIR}/overrides.md"
  else
    echo "  [DRY-RUN] CREATE ${USER_CFG_DIR}/overrides.md from template"
  fi
else
  if [[ -n "$PROFILE_NAME" ]]; then
    bash "${SKILL_DST}/scripts/load_config.sh" --use-profile "$PROFILE_NAME"
  else
    bash "${SKILL_DST}/scripts/load_config.sh" --init-user
  fi
fi

# 3. Optional project-level config initialization
if [[ -n "$INIT_PROJECT_DIR" ]]; then
  echo ""
  echo "==> Step 3: Ensure project-level config -> ${INIT_PROJECT_DIR}/.agents/delegation"
  if [[ "$DRY_RUN" == "1" ]]; then
    echo "  [DRY-RUN] init project config templates in ${INIT_PROJECT_DIR}/.agents/delegation (non-destructive)"
  else
    bash "${SKILL_DST}/scripts/load_config.sh" --init-project "$INIT_PROJECT_DIR"
  fi
fi

# 4. Optional full prompt templates. Installed before rule injection so --with-prompts --with-rules
#    keeps a single marker block instead of appending a duplicate.
install_prompt_file() {
  local src="$1"
  local dst="$2"
  if [[ "$DRY_RUN" == "1" ]]; then
    if [[ -f "$dst" ]]; then
      echo "  [DRY-RUN] BACKUP ${dst}.bak.<ts>; install ${src} -> ${dst}"
    else
      echo "  [DRY-RUN] CREATE ${dst} from ${src}"
    fi
    return 0
  fi
  mkdir -p "$(dirname "$dst")"
  if [[ -f "$dst" ]]; then
    local ts
    ts="$(date +%Y%m%d%H%M%S)"
    cp "$dst" "${dst}.bak.${ts}"
    echo "  [BACKUP] ${dst}.bak.${ts}"
  fi
  cp "$src" "$dst"
  echo "  [DONE]    ${dst}"
}

echo ""
if [[ "$WITH_PROMPTS" == "1" ]]; then
  echo "==> Step 4: Install full prompt templates (backs up existing files)"
  install_prompt_file "${KIT_DIR}/prompts/AGENTS.md" "$AGENTS_RULE_DST"
  install_prompt_file "${KIT_DIR}/prompts/CLAUDE.md" "$CLAUDE_RULE_DST"
else
  echo "==> Step 4: Skipped full prompt installation (run with --with-prompts to install prompts/ templates)"
fi

# 5. Optional idempotent rule injection (supports safe migration of legacy unmarked sections)
inject_block() {
  local target_file="$1"
  local snippet_file="$2"
  local begin_marker="<!-- BEGIN multi-agent-delegation -->"
  local end_marker="<!-- END multi-agent-delegation -->"

  if [[ "$DRY_RUN" != "1" ]]; then
    mkdir -p "$(dirname "$target_file")"
    if [[ -f "$target_file" ]]; then
      local ts
      ts="$(date +%Y%m%d%H%M%S)"
      cp "$target_file" "${target_file}.bak.${ts}"
      echo "  [BACKUP] ${target_file}.bak.${ts}"
    else
      touch "$target_file"
    fi
  fi

  python3 - "$target_file" "$snippet_file" "$begin_marker" "$end_marker" "$DRY_RUN" <<'PY'
import os, re, sys

target_path, snippet_path, begin_m, end_m, dry_run = sys.argv[1:6]
is_dry = dry_run == "1"
content = open(target_path, encoding="utf-8").read() if os.path.isfile(target_path) else ""
snippet = open(snippet_path, encoding="utf-8").read().strip()
block = f"{begin_m}\n{snippet}\n{end_m}\n"

marker_pat = re.compile(re.escape(begin_m) + r".*?" + re.escape(end_m) + r"\n?", re.S)
legacy_pat = re.compile(
    r"(?m)^###\s+(?:[0-9.]+\s+)?(?:默认多 Agent 协作与委派|模型分工与委派)[^\n]*\n(?:(?!^#{1,3}\s).*\n?)*"
)

if marker_pat.search(content):
    action = "UPDATE (marker block)"
    new_content = marker_pat.sub(block, content, count=1)
elif legacy_pat.search(content):
    action = "MIGRATE (replace legacy unmarked section in-place to avoid duplicates)"
    new_content = legacy_pat.sub(block, content, count=1)
else:
    action = "APPEND (new marker block)"
    sep = "" if (not content or content.endswith("\n\n")) else ("\n" if content.endswith("\n") else "\n\n")
    new_content = content + sep + block

if is_dry:
    print(f"  [DRY-RUN] {action} -> {target_path}")
else:
    with open(target_path, "w", encoding="utf-8") as f:
        f.write(new_content)
    print(f"  [DONE]    {action} -> {target_path}")
    if action.startswith("MIGRATE"):
        print("            Tip: move any personal quota/channel notes from the .bak file into ~/.config/multi-agent-delegation/overrides.md")
PY
}

echo ""
if [[ "$WITH_RULES" == "1" ]]; then
  echo "==> Step 5: Inject default delegation rules (idempotent)"
  inject_block "$AGENTS_RULE_DST" "${KIT_DIR}/rules/AGENTS-snippet.md"
  inject_block "$CLAUDE_RULE_DST" "${KIT_DIR}/rules/CLAUDE-snippet.md"
else
  echo "==> Step 5: Skipped global rule injection (run with --with-rules to enable auto-trigger by default)"
fi

# 6. Optional idempotent hook installation. The hook keeps its long-standing name so an entry that
#    was added by hand earlier is upgraded in place instead of duplicated.
echo ""
if [[ "$WITH_HOOKS" == "1" ]]; then
  echo "==> Step 6: Install AGY PreToolUse guard hook -> ${AGY_HOOKS_DST}"
  python3 -I - "${SKILL_SRC}/hooks.json" "${AGY_HOOKS_DST}" "${DRY_RUN}" <<'PY'
import json
import os
import shutil
import sys
import time

template_path, target_path, dry_run = sys.argv[1:4]
with open(template_path, encoding="utf-8") as f:
    desired = json.load(f)
name = next(iter(desired))

existing = {}
if os.path.isfile(target_path):
    try:
        with open(target_path, encoding="utf-8") as f:
            existing = json.load(f)
    except ValueError:
        sys.exit(f"Error: {target_path} is not valid JSON; fix or move it aside before installing the hook.")
    if not isinstance(existing, dict):
        sys.exit(f"Error: {target_path} must hold a JSON object of named hooks.")

if existing.get(name) == desired[name]:
    print(f"  [KEEP]    hook '{name}' in {target_path} is already up to date")
elif dry_run == "1":
    print(f"  [DRY-RUN] {'UPDATE' if name in existing else 'INSTALL'} hook '{name}' -> {target_path}")
else:
    if os.path.isfile(target_path):
        backup = f"{target_path}.bak.{time.strftime('%Y%m%d%H%M%S')}"
        shutil.copy2(target_path, backup)
        print(f"  [BACKUP]  {backup}")
    os.makedirs(os.path.dirname(target_path), exist_ok=True)
    existing[name] = desired[name]
    with open(target_path, "w", encoding="utf-8") as f:
        json.dump(existing, f, ensure_ascii=False, indent=2)
        f.write("\n")
    print(f"  [DONE]    {'UPDATE' if name in existing else 'INSTALL'} hook '{name}' -> {target_path}")
    print("            Its policy is read from the kit config: DELEGATE_INHERIT_SUBAGENT (rewrite | deny | allow),")
    print("            DELEGATE_INHERIT_REWRITE_MODEL and DELEGATE_AUTO_ALLOW_DELEGATE (0 | 1).")
PY
else
  echo "==> Step 6: Skipped AGY hook installation (run with --with-hooks to enforce routing by mechanism)"
fi

echo ""
echo "==> Done!"
echo "  - Short command:              delegate --role coder ... (ensure ${DELEGATE_BIN_DIR} is on PATH)"
echo "  - List subscription profiles: bash ${SKILL_DST}/scripts/load_config.sh --list-profiles"
echo "  - Switch profile anytime:     bash ${SKILL_DST}/scripts/load_config.sh --use-profile <name> --force"
echo "  - Inspect effective config:   bash ${SKILL_DST}/scripts/load_config.sh --show"
echo "  - Init project overrides:     bash ${SKILL_DST}/scripts/load_config.sh --init-project <project_dir>"
