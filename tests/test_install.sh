#!/usr/bin/env bash
# Behavior of the installer (install.sh) against a throwaway HOME.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

make_fake_home
INSTALL="${KIT_DIR}/install.sh"
HOOKS="${HOME}/.gemini/config/hooks.json"
INSTALLED_SKILL="${HOME}/.agents/skills/multi-agent-delegation"
AGY_SKILL_LINK="${HOME}/.gemini/config/skills/multi-agent-delegation"
DELEGATE_BIN="${HOME}/.local/bin/delegate"
AGENTS_PROMPT_DST="${HOME}/.gemini/AGENTS.md"
CLAUDE_PROMPT_DST="${HOME}/.claude/CLAUDE.md"
USER_CFG="${XDG_CONFIG_HOME}/multi-agent-delegation/config.env"
LOG="${FAKE_HOME}/install.log"

install_kit() { # <options...> -> exit status in INSTALL_RC
  local rc
  bash "$INSTALL" "$@" > "${LOG}" 2>&1
  rc=$?
  INSTALL_RC="$rc"
  return "$rc"
}

guard_entry() { # -> the installed guard hook entry, or nothing
  python3 -I -c 'import json, sys; print(json.dumps(json.load(open(sys.argv[1])).get("multi-agent-delegation-guard"), sort_keys=True))' "$HOOKS" 2>/dev/null
  return 0
}

hook_names() { # -> top-level hook names, one per line
  python3 -I -c 'import json, sys; print("\n".join(json.load(open(sys.argv[1]))))' "$HOOKS" 2>/dev/null
  return 0
}

echo "skill installation"
it "does not create the Antigravity global skill link on a dry run"
install_kit --skill-only --dry-run
assert_eq "exit status" "0" "$INSTALL_RC"
assert_eq "global skill link absent on dry run" "absent" "$([[ -e "$AGY_SKILL_LINK" || -L "$AGY_SKILL_LINK" ]] && echo present || echo absent)"
assert_eq "delegate short command absent on dry run" "absent" "$([[ -e "$DELEGATE_BIN" || -L "$DELEGATE_BIN" ]] && echo present || echo absent)"

it "installs the skill and links it for Antigravity global discovery without touching hooks unless asked"
install_kit --skill-only
assert_eq "exit status" "0" "$INSTALL_RC"
assert_file_exists "skill installed" "${INSTALLED_SKILL}/scripts/run_delegate.sh"
assert_file_exists "guard script installed" "${INSTALLED_SKILL}/scripts/guard_subagent.py"
assert_eq "global skill link is a symlink" "symlink" "$([[ -L "$AGY_SKILL_LINK" ]] && echo symlink || echo not_symlink)"
assert_eq "global skill link points to installed skill" "$INSTALLED_SKILL" "$(readlink "$AGY_SKILL_LINK")"
assert_file_exists "SKILL.md reachable via global link" "${AGY_SKILL_LINK}/SKILL.md"
assert_eq "hooks file" "absent" "$([[ -e "$HOOKS" ]] && echo present || echo absent)"

echo "delegate short command"
it "links the delegate short command to the installed script"
assert_eq "delegate short command is a symlink" "symlink" "$([[ -L "$DELEGATE_BIN" ]] && echo symlink || echo not_symlink)"
assert_eq "delegate short command target" "${INSTALLED_SKILL}/scripts/run_delegate.sh" "$(readlink "$DELEGATE_BIN")"

it "backs up an existing non-symlink delegate entry before linking"
rm -f "$DELEGATE_BIN" "${DELEGATE_BIN}".bak.*
printf '#!/usr/bin/env bash\necho old-delegate\n' > "$DELEGATE_BIN"
install_kit --skill-only
assert_eq "exit status" "0" "$INSTALL_RC"
assert_eq "delegate entry is now a symlink" "symlink" "$([[ -L "$DELEGATE_BIN" ]] && echo symlink || echo not_symlink)"
assert_eq "delegate entry target after backup" "${INSTALLED_SKILL}/scripts/run_delegate.sh" "$(readlink "$DELEGATE_BIN")"
delegate_backup="$(ls -t "${DELEGATE_BIN}".bak.* 2>/dev/null | head -n 1)"
assert_file_exists "previous delegate entry backed up" "$delegate_backup"
assert_contains "backup holds the previous content" "echo old-delegate" "$(cat "$delegate_backup")"

it "resolves a role through the delegate symlink"
resolved="${FAKE_HOME}/delegate-resolve.json"
"$DELEGATE_BIN" --role coder --resolve-only --dir "${FAKE_HOME}/work" > "$resolved" 2>"${FAKE_HOME}/delegate-resolve.err"
assert_eq "symlink invocation exit status" "0" "$?"
assert_eq "resolved target" "coder" "$(json_field target "$resolved")"
assert_eq "resolved harness" "claude" "$(json_field harness "$resolved")"

echo "prompt templates"
it "does not write prompt files on a dry run"
install_kit --skill-only --with-prompts --dry-run
assert_eq "exit status" "0" "$INSTALL_RC"
assert_eq "AGENTS.md absent on dry run" "absent" "$([[ -e "$AGENTS_PROMPT_DST" ]] && echo present || echo absent)"
assert_eq "CLAUDE.md absent on dry run" "absent" "$([[ -e "$CLAUDE_PROMPT_DST" ]] && echo present || echo absent)"

it "installs the full prompt templates on first run"
install_kit --skill-only --with-prompts
assert_eq "exit status" "0" "$INSTALL_RC"
assert_file_exists "AGENTS.md installed" "$AGENTS_PROMPT_DST"
assert_file_exists "CLAUDE.md installed" "$CLAUDE_PROMPT_DST"
assert_contains "AGENTS.md carries the delegation block" "<!-- BEGIN multi-agent-delegation -->" "$(cat "$AGENTS_PROMPT_DST")"
assert_contains "CLAUDE.md defines the execution contract" "### 执行层契约" "$(cat "$CLAUDE_PROMPT_DST")"

it "backs up an existing prompt file before replacing it"
printf 'old agents prompt\n' > "$AGENTS_PROMPT_DST"
install_kit --skill-only --with-prompts
assert_eq "exit status" "0" "$INSTALL_RC"
prompt_backup="$(ls -t "${AGENTS_PROMPT_DST}".bak.* 2>/dev/null | head -n 1)"
assert_file_exists "previous prompt backed up" "$prompt_backup"
assert_eq "backup holds the previous content" "old agents prompt" "$(cat "$prompt_backup")"
assert_contains "prompt replaced with the template" "<!-- BEGIN multi-agent-delegation -->" "$(cat "$AGENTS_PROMPT_DST")"

it "keeps a single rule block when prompts and rules are installed together"
install_kit --skill-only --with-prompts --with-rules
assert_eq "exit status" "0" "$INSTALL_RC"
assert_eq "one begin marker" "1" "$(grep -c '<!-- BEGIN multi-agent-delegation -->' "$AGENTS_PROMPT_DST")"
assert_eq "one end marker" "1" "$(grep -c '<!-- END multi-agent-delegation -->' "$AGENTS_PROMPT_DST")"

echo "prompt and snippet sync"
it "keeps the AGENTS.md delegation block byte-identical to the injected snippet"
block="$(python3 -I -c '
import re, sys
content = open(sys.argv[1], encoding="utf-8").read()
match = re.search(r"<!-- BEGIN multi-agent-delegation -->\n(.*?)\n<!-- END multi-agent-delegation -->", content, re.S)
sys.stdout.write(match.group(1) if match else "")
' "${KIT_DIR}/prompts/AGENTS.md")"
assert_eq "block matches rules/AGENTS-snippet.md" "$(cat "${KIT_DIR}/rules/AGENTS-snippet.md")" "$block"

it "keeps the core prompt within its one-screen size budget"
size="$(wc -c < "${KIT_DIR}/prompts/AGENTS.md" | tr -d ' ')"
if [[ "$size" -lt 2900 ]]; then
  TEST_PASS=$((TEST_PASS + 1))
else
  _fail "AGENTS.md stays under the ~2.8KB one-screen budget" "$size bytes" "< 2900 bytes"
fi

echo "hook installation"
it "installs the guard hook for both guarded tools with --with-hooks"
install_kit --skill-only --with-hooks
assert_eq "exit status" "0" "$INSTALL_RC"
assert_contains "matcher covers subagents and commands" '"matcher": "invoke_subagent|run_command"' "$(guard_entry)"
assert_contains "runs the installed guard script" 'guard_subagent.py' "$(guard_entry)"

it "changes nothing when run a second time"
before="$(cat "$HOOKS")"
backups_before="$(ls "${HOOKS}".bak.* 2>/dev/null | wc -l | tr -d ' ')"
install_kit --skill-only --with-hooks
assert_eq "hooks file is byte-identical" "$before" "$(cat "$HOOKS")"
assert_eq "no extra backup" "$backups_before" "$(ls "${HOOKS}.bak."* 2>/dev/null | wc -l | tr -d ' ')"

it "upgrades a legacy guard entry and keeps unrelated hooks"
mkdir -p "$(dirname "$HOOKS")"
cat > "$HOOKS" <<'EOF'
{
  "my-own-hook": {
    "enabled": true,
    "PreToolUse": [
      {
        "matcher": "write_file",
        "hooks": [{"type": "command", "command": "echo hi"}]
      }
    ]
  },
  "multi-agent-delegation-guard": {
    "enabled": true,
    "PreToolUse": [
      {
        "matcher": "invoke_subagent",
        "hooks": [{"type": "command", "command": "python3 ~/.agents/skills/multi-agent-delegation/scripts/guard_subagent.py"}]
      }
    ]
  }
}
EOF
cp "$HOOKS" "${FAKE_HOME}/hooks.original.json"
install_kit --skill-only --with-hooks
assert_eq "exit status" "0" "$INSTALL_RC"
assert_contains "unrelated hook kept" "my-own-hook" "$(hook_names)"
assert_contains "legacy matcher upgraded" '"matcher": "invoke_subagent|run_command"' "$(guard_entry)"
assert_file_exists "previous hooks file backed up" "$(ls "${HOOKS}".bak.* 2>/dev/null | head -n 1)"
assert_eq "backup holds the previous content" "$(cat "${FAKE_HOME}/hooks.original.json")" "$(cat "$(ls -t "${HOOKS}".bak.* | head -n 1)")"

it "leaves the hooks file alone on a dry run"
cp "${FAKE_HOME}/hooks.original.json" "$HOOKS"
install_kit --skill-only --with-hooks --dry-run
assert_eq "exit status" "0" "$INSTALL_RC"
assert_eq "hooks file unchanged" "$(cat "${FAKE_HOME}/hooks.original.json")" "$(cat "$HOOKS")"

it "refuses to rewrite a hooks file that is not valid JSON"
printf '{ not json\n' > "$HOOKS"
install_kit --skill-only --with-hooks
assert_eq "exit status" "1" "$INSTALL_RC"
assert_eq "broken file left as it was" "{ not json" "$(cat "$HOOKS")"
assert_contains "explains why" "hooks.json" "$(cat "$LOG")"

it "installs a hook that answers with the default policy"
rm -f "$HOOKS" "${HOOKS}".bak.*
install_kit --skill-only --with-hooks
payload='{"conversationId":"c","workspacePaths":["'"${FAKE_HOME}"'"],"cwd":"'"${FAKE_HOME}"'","hookEventName":"PreToolUse","toolCall":{"id":"call_1","name":"invoke_subagent","args":{"TypeName":"self","Model":"inherit","Workspace":"inherit","Prompt":"implement it"}}}'
decision="$(printf '%s' "$payload" | python3 -I "${INSTALLED_SKILL}/scripts/guard_subagent.py")"
assert_eq "decision of the installed hook" '{"decision": "allow", "overwrite": {"Model": "flash"}}' "$decision"

echo "profile initialization"
it "recognizes the agy-deepseek profile on a dry run"
rm -f "$USER_CFG"
install_kit --skill-only --profile agy-deepseek --dry-run
assert_eq "exit status" "0" "$INSTALL_RC"
assert_contains "dry run announces the profile" "from profile 'agy-deepseek'" "$(cat "$LOG")"

it "writes the agy-deepseek profile into user config on first install"
install_kit --skill-only --profile agy-deepseek
assert_eq "exit status" "0" "$INSTALL_RC"
assert_contains "scout runs on Claude Code" "DELEGATE_ROLE_SCOUT=claude:sonnet" "$(cat "$USER_CFG")"
assert_contains "coder runs on Claude Code" "DELEGATE_ROLE_CODER=claude:sonnet" "$(cat "$USER_CFG")"
assert_contains "architect stays on AGY Opus" "DELEGATE_ROLE_ARCHITECT=agy:claude-opus-5-5-medium" "$(cat "$USER_CFG")"
assert_contains "guard denies inherit subagents" "DELEGATE_INHERIT_SUBAGENT=deny" "$(cat "$USER_CFG")"
assert_contains "cursor is disabled" "DELEGATE_DISABLED_HARNESSES=cursor" "$(cat "$USER_CFG")"
test_cmd_line="$(grep '^DELEGATE_DEFAULT_TEST_CMD=' "$USER_CFG")"
assert_contains "local tests are whitelisted" "npm test" "$test_cmd_line"
assert_not_contains "push is never whitelisted" "git push" "$test_cmd_line"

it "recognizes the agy-codex-deepseek profile on a dry run"
rm -f "$USER_CFG"
install_kit --skill-only --profile agy-codex-deepseek --dry-run
assert_eq "exit status" "0" "$INSTALL_RC"
assert_contains "dry run announces the profile" "from profile 'agy-codex-deepseek'" "$(cat "$LOG")"

it "writes the agy-codex-deepseek profile into user config on first install"
install_kit --skill-only --profile agy-codex-deepseek
assert_eq "exit status" "0" "$INSTALL_RC"
assert_contains "scout runs on Claude Code" "DELEGATE_ROLE_SCOUT=claude:sonnet" "$(cat "$USER_CFG")"
assert_contains "coder runs on Claude Code" "DELEGATE_ROLE_CODER=claude:sonnet" "$(cat "$USER_CFG")"
assert_contains "heavy runs on Codex" "DELEGATE_ROLE_HEAVY=codex:gpt-6.3-astra" "$(cat "$USER_CFG")"
assert_contains "architect runs on Codex" "DELEGATE_ROLE_ARCHITECT=codex:gpt-6.3-astra" "$(cat "$USER_CFG")"
assert_contains "codex skips the heavy user config" "DELEGATE_CODEX_IGNORE_USER_CONFIG=1" "$(cat "$USER_CFG")"
assert_contains "guard denies inherit subagents" "DELEGATE_INHERIT_SUBAGENT=deny" "$(cat "$USER_CFG")"

finish
