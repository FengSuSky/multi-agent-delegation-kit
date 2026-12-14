#!/usr/bin/env bash
# Behavior of the layered config resolver (scripts/load_config.sh).
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

make_fake_home
LOADER="${SKILL_DIR}/scripts/load_config.sh"
USER_CFG="${XDG_CONFIG_HOME}/multi-agent-delegation/config.env"

exported() { # <key> -> exported assignment for the key
  bash "$LOADER" --export-env --dir "$FAKE_HOME" | grep "^$1="
}

it "strips an inline comment from a config value"
printf '%s\n' 'DELEGATE_DEFAULT_MAX_BUDGET=none  # no hard cap' > "$USER_CFG"
assert_eq "exported assignment" "DELEGATE_DEFAULT_MAX_BUDGET=none" "$(exported DELEGATE_DEFAULT_MAX_BUDGET)"

it "keeps a hash that is part of an unquoted value"
printf '%s\n' 'DELEGATE_SCRATCH_DIR=$HOME/work/a#b' > "$USER_CFG"
assert_contains "scratch dir keeps a#b" "work/a#b" "$(exported DELEGATE_SCRATCH_DIR)"

it "keeps a hash inside a quoted value and drops the comment after it"
printf '%s\n' 'DELEGATE_ROLE_SCOUT="agy:x #1"  # note' > "$USER_CFG"
assert_contains "role keeps the quoted hash" "agy:x #1" "$(exported DELEGATE_ROLE_SCOUT)"

it "keeps a quoted value that contains a spaced hash"
printf '%s\n' "DELEGATE_ROLE_FAST='claude:sonnet # primary' # note" > "$USER_CFG"
assert_contains "role keeps the single-quoted value" "claude:sonnet # primary" "$(exported DELEGATE_ROLE_FAST)"

it "still resolves a value without any comment"
printf '%s\n' 'DELEGATE_DEFAULT_MAX_BUDGET=1.50' > "$USER_CFG"
assert_eq "exported assignment" "DELEGATE_DEFAULT_MAX_BUDGET=1.50" "$(exported DELEGATE_DEFAULT_MAX_BUDGET)"

it "still resolves when the directory it runs from contains a module shadowing the standard library"
mkdir -p "$FAKE_HOME/untrusted"
printf 'raise ImportError("shadowed stdlib json")\n' > "$FAKE_HOME/untrusted/json.py"
out="$(cd "$FAKE_HOME/untrusted" && bash "$LOADER" --json --dir "$FAKE_HOME/untrusted")"
assert_contains "resolver still answers" '"DELEGATE_ROLE_CODER"' "$out"

it "exposes the preflight settings with their defaults"
out="$(bash "$LOADER" --json --dir "$FAKE_HOME")"
assert_contains "preflight timeout default" '"DELEGATE_PREFLIGHT_TIMEOUT": "5"' "$out"
assert_contains "proxy ensure command default" '"DELEGATE_PROXY_ENSURE_CMD": ""' "$out"

it "exposes the Claude Code startup trim settings with their defaults"
: > "$USER_CFG"
out="$(bash "$LOADER" --json --dir "$FAKE_HOME")"
assert_contains "no-skills default" '"DELEGATE_NO_SKILLS": "0"' "$out"
assert_contains "strict-mcp default" '"DELEGATE_STRICT_MCP": "0"' "$out"

it "reads the Claude Code startup trim settings from the user config"
printf '%s\n' 'DELEGATE_NO_SKILLS=1' 'DELEGATE_STRICT_MCP=1' > "$USER_CFG"
assert_eq "no-skills override" "DELEGATE_NO_SKILLS=1" "$(exported DELEGATE_NO_SKILLS)"
assert_eq "strict-mcp override" "DELEGATE_STRICT_MCP=1" "$(exported DELEGATE_STRICT_MCP)"

it "exposes empty per-role effort overrides by default"
: > "$USER_CFG"
out="$(bash "$LOADER" --json --dir "$FAKE_HOME")"
for role in SCOUT FAST CODER HEAVY ARCHITECT; do
  assert_contains "$role effort defaults to unset" "\"DELEGATE_ROLE_${role}_EFFORT\": \"\"" "$out"
done

it "reads per-role effort overrides from the user config"
printf '%s\n' 'DELEGATE_ROLE_SCOUT_EFFORT=low' 'DELEGATE_ROLE_CODER_EFFORT=xhigh' > "$USER_CFG"
assert_eq "scout effort override" "DELEGATE_ROLE_SCOUT_EFFORT=low" "$(exported DELEGATE_ROLE_SCOUT_EFFORT)"
assert_eq "coder effort override" "DELEGATE_ROLE_CODER_EFFORT=xhigh" "$(exported DELEGATE_ROLE_CODER_EFFORT)"

it "lets the project config override a user-level role effort"
printf '%s\n' 'DELEGATE_ROLE_CODER_EFFORT=low' > "$USER_CFG"
mkdir -p "$FAKE_HOME/.agents/delegation"
printf '%s\n' 'DELEGATE_ROLE_CODER_EFFORT=max' > "$FAKE_HOME/.agents/delegation/config.env"
assert_eq "project role effort wins" "DELEGATE_ROLE_CODER_EFFORT=max" "$(exported DELEGATE_ROLE_CODER_EFFORT)"
rm -rf "$FAKE_HOME/.agents"

it "shows the effective role effort override with its source in the human-readable config"
printf '%s\n' 'DELEGATE_ROLE_SCOUT_EFFORT=low' > "$USER_CFG"
out="$(bash "$LOADER" --show --dir "$FAKE_HOME")"
assert_contains "show names the scout effort and source" "effort=low [user]" "$out"

it "exposes DELEGATE_CURSOR_SANDBOX with empty default and lists agy-cursor-deepseek profile"
: > "$USER_CFG"
out="$(bash "$LOADER" --json --dir "$FAKE_HOME")"
assert_contains "cursor sandbox defaults to empty" '"DELEGATE_CURSOR_SANDBOX": ""' "$out"
profiles="$(bash "$LOADER" --list-profiles)"
assert_contains "agy-cursor-deepseek profile is listed" "agy-cursor-deepseek" "$profiles"

it "reads DELEGATE_CURSOR_SANDBOX from user config"
printf '%s\n' 'DELEGATE_CURSOR_SANDBOX=enabled' > "$USER_CFG"
assert_eq "cursor sandbox override" "DELEGATE_CURSOR_SANDBOX=enabled" "$(exported DELEGATE_CURSOR_SANDBOX)"

it "exposes the Cursor auto-review and worktree setup switches with their defaults"
: > "$USER_CFG"
out="$(bash "$LOADER" --json --dir "$FAKE_HOME")"
assert_contains "cursor auto-review defaults to off" '"DELEGATE_CURSOR_AUTO_REVIEW": "0"' "$out"
assert_contains "worktree setup defaults to on" '"DELEGATE_SKIP_WORKTREE_SETUP": "0"' "$out"

it "shows the Cursor auto-review and worktree setup switches in the human-readable config"
: > "$USER_CFG"
out="$(bash "$LOADER" --show --dir "$FAKE_HOME")"
assert_contains "show lists cursor auto-review" "DELEGATE_CURSOR_AUTO_REVIEW='0'" "$out"
assert_contains "show lists worktree setup" "DELEGATE_SKIP_WORKTREE_SETUP='0'" "$out"

it "reads the Cursor auto-review and worktree setup switches from user config"
printf '%s\n' 'DELEGATE_CURSOR_AUTO_REVIEW=1' 'DELEGATE_SKIP_WORKTREE_SETUP=1' > "$USER_CFG"
assert_eq "cursor auto-review override" "DELEGATE_CURSOR_AUTO_REVIEW=1" "$(exported DELEGATE_CURSOR_AUTO_REVIEW)"
assert_eq "worktree setup override" "DELEGATE_SKIP_WORKTREE_SETUP=1" "$(exported DELEGATE_SKIP_WORKTREE_SETUP)"

it "lists and resolves the agy-cursor-deepseek profile"
profiles="$(bash "$LOADER" --list-profiles)"
assert_contains "agy-cursor-deepseek profile is listed" "agy-cursor-deepseek" "$profiles"
cp "${SKILL_DIR}/profiles/agy-cursor-deepseek.env" "$USER_CFG"
out="$(bash "$LOADER" --json --dir "$FAKE_HOME")"
assert_contains "scout runs on Cursor auto" '"DELEGATE_ROLE_SCOUT": "cursor:auto"' "$out"
assert_contains "fast runs on Claude Code" '"DELEGATE_ROLE_FAST": "claude:sonnet"' "$out"
assert_contains "coder runs on Claude Code" '"DELEGATE_ROLE_CODER": "claude:sonnet"' "$out"
assert_contains "heavy runs on Cursor auto" '"DELEGATE_ROLE_HEAVY": "cursor:auto"' "$out"
assert_contains "architect runs on Cursor auto" '"DELEGATE_ROLE_ARCHITECT": "cursor:auto"' "$out"
assert_contains "fast effort is medium" '"DELEGATE_ROLE_FAST_EFFORT": "medium"' "$out"
assert_contains "fallback is the symmetric chain" '"DELEGATE_DEFAULT_FALLBACK": "heavy,fast"' "$out"
assert_contains "the profile leaves Cursor auto-review off" '"DELEGATE_CURSOR_AUTO_REVIEW": "0"' "$out"

it "exposes the Codex sandbox and user-config switches with their defaults"
: > "$USER_CFG"
out="$(bash "$LOADER" --json --dir "$FAKE_HOME")"
assert_contains "codex sandbox defaults to empty" '"DELEGATE_CODEX_SANDBOX": ""' "$out"
assert_contains "codex user config is loaded by default" '"DELEGATE_CODEX_IGNORE_USER_CONFIG": "0"' "$out"

it "reads the Codex switches from the user config"
printf '%s\n' 'DELEGATE_CODEX_SANDBOX=read-only' 'DELEGATE_CODEX_IGNORE_USER_CONFIG=1' > "$USER_CFG"
assert_eq "codex sandbox override" "DELEGATE_CODEX_SANDBOX=read-only" "$(exported DELEGATE_CODEX_SANDBOX)"
assert_eq "codex user-config switch override" "DELEGATE_CODEX_IGNORE_USER_CONFIG=1" "$(exported DELEGATE_CODEX_IGNORE_USER_CONFIG)"

it "shows the Codex switches in the human-readable config"
: > "$USER_CFG"
out="$(bash "$LOADER" --show --dir "$FAKE_HOME")"
assert_contains "show lists the codex sandbox" "DELEGATE_CODEX_SANDBOX=''" "$out"
assert_contains "show lists the codex user-config switch" "DELEGATE_CODEX_IGNORE_USER_CONFIG='0'" "$out"

it "lists and resolves the agy-codex-deepseek profile"
profiles="$(bash "$LOADER" --list-profiles)"
assert_contains "agy-codex-deepseek profile is listed" "agy-codex-deepseek" "$profiles"
cp "${SKILL_DIR}/profiles/agy-codex-deepseek.env" "$USER_CFG"
out="$(bash "$LOADER" --json --dir "$FAKE_HOME")"
assert_contains "scout runs on Claude Code" '"DELEGATE_ROLE_SCOUT": "claude:sonnet"' "$out"
assert_contains "fast runs on Claude Code" '"DELEGATE_ROLE_FAST": "claude:sonnet"' "$out"
assert_contains "coder runs on Claude Code" '"DELEGATE_ROLE_CODER": "claude:sonnet"' "$out"
assert_contains "heavy runs on Codex" '"DELEGATE_ROLE_HEAVY": "codex:gpt-6.3-astra"' "$out"
assert_contains "architect runs on Codex" '"DELEGATE_ROLE_ARCHITECT": "codex:gpt-6.3-astra"' "$out"
assert_contains "scout effort is low" '"DELEGATE_ROLE_SCOUT_EFFORT": "low"' "$out"
assert_contains "fast effort is medium" '"DELEGATE_ROLE_FAST_EFFORT": "medium"' "$out"
assert_contains "fallback is the symmetric chain" '"DELEGATE_DEFAULT_FALLBACK": "heavy,fast"' "$out"
assert_contains "the profile skips the heavy Codex user config" '"DELEGATE_CODEX_IGNORE_USER_CONFIG": "1"' "$out"

it "lists and resolves the agy-deepseek profile"
profiles="$(bash "$LOADER" --list-profiles)"
assert_contains "agy-deepseek profile is listed" "agy-deepseek" "$profiles"
cp "${SKILL_DIR}/profiles/agy-deepseek.env" "$USER_CFG"
out="$(bash "$LOADER" --json --dir "$FAKE_HOME")"
assert_contains "scout runs on Claude Code" '"DELEGATE_ROLE_SCOUT": "claude:sonnet"' "$out"
assert_contains "fast runs on Claude Code" '"DELEGATE_ROLE_FAST": "claude:sonnet"' "$out"
assert_contains "coder runs on Claude Code" '"DELEGATE_ROLE_CODER": "claude:sonnet"' "$out"
assert_contains "heavy falls back to AGY Sonnet" '"DELEGATE_ROLE_HEAVY": "agy:claude-sonnet-5-5-medium"' "$out"
assert_contains "architect falls back to AGY Opus" '"DELEGATE_ROLE_ARCHITECT": "agy:claude-opus-5-5-medium"' "$out"
assert_contains "Cursor is disabled" '"DELEGATE_DISABLED_HARNESSES": "cursor"' "$out"
assert_contains "guard denies inherit subagents" '"DELEGATE_INHERIT_SUBAGENT": "deny"' "$out"

finish
