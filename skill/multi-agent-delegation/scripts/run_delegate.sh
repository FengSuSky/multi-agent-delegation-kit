#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: run_delegate.sh (--role <role> | --preset <preset>) --brief <file> --out <out.json> [options]

Universal Roles (recommended, vendor-agnostic, customizable via config.env / profiles):
  scout          Read-only code map, log/report root-cause & large diff summary (no stateful/networked tests)
  fast           Small chores, unit tests, small-to-medium deterministic edits
  coder          Unified Act channel: multi-file implementation, full test/eval runs, routine git wrap-up
  heavy          Escalation after 2-3 failed self-fix loops
  architect      High-risk architecture & trade-offs (read-only plan mode)

Legacy Presets (backward compatible):
  hydrogen-low   AGY gemini-4-hydrogen-low
  hydrogen       AGY gemini-4-hydrogen-medium
  glm            Claude Code sonnet (e.g. Zhipu GLM-5.3-Flash)
  glm-opus       Claude Code opus (e.g. Zhipu GLM-5.4)
  sonnet-agy     AGY claude-sonnet-5-5-medium
  sonnet-cursor  Cursor claude-sonnet-5-5-medium
  opus-plan      AGY claude-opus-5-5-medium --mode plan

Options:
  --dir <path>           Target working directory (default: .; pass it only for a worktree or a
                         run in another directory)
  --worktree             Run the delegated agent in a fresh detached git worktree of --dir, created
                         from HEAD under ${TMPDIR:-/tmp}/delegate-worktrees/<repo_basename>/<name>.
                         After creation the project setup hook (.agents/delegation/worktree-setup.sh,
                         else .cursor/worktrees.json) runs in that checkout.
                         The worktree is never auto-deleted while it holds uncommitted changes or
                         new commits; clean it up by hand with `git worktree remove <path>`
  --worktree-name <name> Name of the --worktree lane (default: an auto-generated one)
  --skip-worktree-setup  Do not run the project worktree setup hook after --worktree creates the
                         checkout; DELEGATE_SKIP_WORKTREE_SETUP=1 does the same
  --test-cmd <cmd>       Test command prefixes the delegated harness may run, comma-separated
                         (default: from config or python3)
  --effort <level>       Reasoning effort for Claude Code (--effort) and Codex CLI
                         (model_reasoning_effort): low|medium|high|xhigh|max (default:
                         DELEGATE_ROLE_<ROLE>_EFFORT, else DELEGATE_DEFAULT_EFFORT or high)
  --max-budget <usd>     Claude Code max budget in USD; 'none' or '0' disables the cap (default: from config or 1.00)
  --timeout <dur>        AGY print timeout (default: from config or 300s)
  --resume <session_id>  Resume an existing session/conversation ID to reuse context & cache
  --keep-session         Keep the harness session on disk (Claude Code / Codex) so follow-up turns
                         can use --resume
  --session-id <uuid>    Pre-allocated Claude Code session ID; keeps the session on disk so a run
                         that timed out can be continued with --resume <uuid> (ignored with --resume)
  --fallback <targets>   Channels to try next on error/quota/disabled, comma-separated in order
                         (default: from config or fast; 'none' to disable)
  --no-dispatch-protocol  Do not inject the non-interactive dispatch protocol into Claude Code,
                         Cursor, or Codex (no clarifying questions, safest assumption, final line
                         STATUS: done|partial|blocked); DELEGATE_DISPATCH_PROTOCOL=0 does the same
  --no-skills            Claude Code loads no skills or commands (--disable-slash-commands);
                         DELEGATE_NO_SKILLS=1 in config.env does the same
  --strict-mcp           Claude Code connects only the MCP servers of --mcp-config (--strict-mcp-config);
                         DELEGATE_STRICT_MCP=1 in config.env does the same
  --show-config          Print effective merged config (project > user > defaults) for --dir (default: .) and exit
  --resolve-only         Resolve target (--role/--preset) to harness/model/endpoint as JSON without executing
  --progress <out.json>  Report whether the run behind <out.json> is still alive and how far it has got, then exit
  -h, --help             Show this help

Configuration layering (high -> low priority):
  1. CLI flags
  2. Project config: <project_root>/.agents/delegation/config.env
  3. User config:    ~/.config/multi-agent-delegation/config.env
  4. Built-in defaults
EOF
}

# Installed as ~/.local/bin/delegate, dirname alone would point at the link's directory.
SOURCE="${BASH_SOURCE[0]}"
while [ -L "$SOURCE" ]; do
  SOURCE_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
  SOURCE="$(readlink "$SOURCE")"
  [[ "$SOURCE" == /* ]] || SOURCE="${SOURCE_DIR}/${SOURCE}"
done
SCRIPT_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
LOAD_CONFIG="${SCRIPT_DIR}/load_config.sh"

ROLE=""
PRESET=""
WORKDIR=""
BRIEF_FILE=""
OUT_FILE=""
CLI_TEST_CMD=""
CLI_EFFORT=""
EFFORT=""
CLI_MAX_BUDGET=""
CLI_TIMEOUT=""
RESUME_ID=""
SESSION_ID=""
KEEP_SESSION="0"
CLI_DISPATCH_PROTOCOL=""
CLI_NO_SKILLS="0"
CLI_STRICT_MCP="0"
NO_SKILLS="0"
STRICT_MCP="0"
CLI_FALLBACK=""
SHOW_CONFIG="0"
RESOLVE_ONLY="0"
PROGRESS_OUT=""
WORKTREE="0"
WORKTREE_NAME=""
WORKTREE_NAME_SET="0"
CLI_SKIP_WORKTREE_SETUP="0"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --role) ROLE="$2"; shift 2 ;;
    --preset) PRESET="$2"; shift 2 ;;
    --dir) WORKDIR="$2"; shift 2 ;;
    --worktree) WORKTREE="1"; shift 1 ;;
    --worktree-name) WORKTREE_NAME="$2"; WORKTREE_NAME_SET="1"; shift 2 ;;
    --skip-worktree-setup) CLI_SKIP_WORKTREE_SETUP="1"; shift 1 ;;
    --brief) BRIEF_FILE="$2"; shift 2 ;;
    --out) OUT_FILE="$2"; shift 2 ;;
    --test-cmd) CLI_TEST_CMD="$2"; shift 2 ;;
    --effort) CLI_EFFORT="$2"; shift 2 ;;
    --max-budget) CLI_MAX_BUDGET="$2"; shift 2 ;;
    --timeout) CLI_TIMEOUT="$2"; shift 2 ;;
    --resume) RESUME_ID="$2"; KEEP_SESSION="1"; shift 2 ;;
    --keep-session) KEEP_SESSION="1"; shift 1 ;;
    --session-id) SESSION_ID="$2"; KEEP_SESSION="1"; shift 2 ;;
    --fallback) CLI_FALLBACK="$2"; shift 2 ;;
    --no-dispatch-protocol) CLI_DISPATCH_PROTOCOL="0"; shift 1 ;;
    --no-skills) CLI_NO_SKILLS="1"; shift 1 ;;
    --strict-mcp) CLI_STRICT_MCP="1"; shift 1 ;;
    --show-config) SHOW_CONFIG="1"; shift 1 ;;
    --resolve-only) RESOLVE_ONLY="1"; shift 1 ;;
    --progress) PROGRESS_OUT="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

# A delegated agent normally works in the directory the caller is already in; --dir is only for a
# worktree or a run somewhere else.
WORKDIR="${WORKDIR:-.}"

if [[ "$WORKTREE" != "1" && -n "$WORKTREE_NAME" ]]; then
  echo "Error: --worktree-name requires --worktree." >&2
  exit 2
fi
if [[ "$WORKTREE_NAME_SET" == "1" ]]; then
  if [[ "$WORKTREE_NAME" == "." || "$WORKTREE_NAME" == ".." || ! "$WORKTREE_NAME" =~ ^[A-Za-z0-9._][A-Za-z0-9._-]*$ ]]; then
    echo "Error: --worktree-name must be a single path segment, got: '$WORKTREE_NAME'." >&2
    exit 2
  fi
fi

if [[ "$SHOW_CONFIG" == "1" ]]; then
  exec bash "$LOAD_CONFIG" --show --dir "$WORKDIR"
fi

format_elapsed() { # <seconds> -> 45s | 3m05s | 1h02m03s
  local total="$1"
  if (( total < 60 )); then
    printf '%ss' "$total"
  elif (( total < 3600 )); then
    printf '%dm%02ds' "$((total / 60))" "$((total % 60))"
  else
    printf '%dh%02dm%02ds' "$((total / 3600))" "$((total % 3600 / 60))" "$((total % 60))"
  fi
}

progress_summary() { # <events path> -> "N tool calls, last: <tool> <target>", from Claude Code or Cursor stream-json
  python3 -I - "$1" <<'PY'
import json, sys

count, last = 0, ""


def show(text):
    print(text)
    raise SystemExit(0)


def pick_target(args):
    if not isinstance(args, dict):
        return ""
    return next((str(args[key]) for key in ("file_path", "command", "pattern", "path", "prompt") if args.get(key)), "")


try:
    handle = open(sys.argv[1], encoding="utf-8", errors="ignore")
except OSError:
    show("waiting for the first event")

with handle:
    for line in handle:
        try:
            event = json.loads(line)
        except ValueError:
            continue  # the last line is still being written
        if not isinstance(event, dict):
            continue
        ev_type = event.get("type")
        if ev_type == "assistant":
            content = (event.get("message") or {}).get("content")
            for block in content if isinstance(content, list) else []:
                if isinstance(block, dict) and block.get("type") == "tool_use":
                    count += 1
                    last = " ".join("{} {}".format(block.get("name"), pick_target(block.get("input"))).split())[:90]
        elif ev_type == "tool_call" and event.get("subtype") in (None, "started"):
            tc = event.get("tool_call")
            if isinstance(tc, dict) and tc:
                name, payload = next(iter(tc.items()))
                args = payload.get("args") if isinstance(payload, dict) else {}
                count += 1
                last = " ".join("{} {}".format(name, pick_target(args)).split())[:90]
        elif ev_type == "item.started":
            # Codex JSONL: reasoning/agent messages are not tool work; command and file items are.
            item = event.get("item")
            if isinstance(item, dict):
                item_type = item.get("type")
                if item_type and item_type not in ("agent_message", "reasoning", "error"):
                    target = pick_target(item)
                    if not target and isinstance(item.get("changes"), list) and item["changes"]:
                        first = item["changes"][0]
                        if isinstance(first, dict):
                            target = first.get("path") or ""
                    count += 1
                    last = " ".join("{} {}".format(item_type, target).split())[:90]
if not count:
    show("started, no tool calls yet")
show("{} tool call{}, last: {}".format(count, "" if count == 1 else "s", last))
PY
}

# The caller of a background command decides what happens to its stderr, so the heartbeat alone
# cannot be relied on. The same facts are kept on disk: <out>.pid while the run is alive and
# <out>.events.jsonl as the harness reports its tool calls.
show_progress() { # <out path> -> one line: whether the run is alive, for how long, and how far it has got
  local out_path="$1"
  local label="" pid="" started=""
  if [[ -f "${out_path}.pid" ]]; then
    IFS=$'\t' read -r label pid started < "${out_path}.pid"
  fi
  local state=""
  if [[ -n "$pid" ]]; then
    local elapsed=""
    [[ "$started" =~ ^[0-9]+$ ]] && elapsed=" for $(format_elapsed $(( $(date +%s) - started )))"
    if kill -0 "$pid" 2>/dev/null; then
      state="running (pid ${pid})${elapsed}"
    else
      state="started (pid ${pid}) but no longer running${elapsed}; wait for the script to write its report"
    fi
  elif [[ -s "$out_path" ]]; then
    state="not running; a result was written to ${out_path}"
  else
    state="not running; no result was written to ${out_path}"
  fi
  local progress="no event stream found"
  [[ ! -f "${out_path}.events.jsonl" ]] || progress="$(progress_summary "${out_path}.events.jsonl")"
  printf '[DELEGATE] %s%s; %s\n' "${label:+${label}: }" "$state" "$progress"
}

if [[ -n "$PROGRESS_OUT" ]]; then
  show_progress "$PROGRESS_OUT"
  exit 0
fi

TARGET="${ROLE:-$PRESET}"
if [[ -z "$TARGET" ]]; then
  echo "Error: either --role <role> or --preset <preset> is required." >&2
  usage >&2
  exit 2
fi

if [[ "$RESOLVE_ONLY" != "1" && ( -z "$BRIEF_FILE" || -z "$OUT_FILE" ) ]]; then
  echo "Error: --brief and --out are required." >&2
  usage >&2
  exit 2
fi

if [[ ! -d "$WORKDIR" ]]; then
  echo "Error: workdir does not exist: $WORKDIR" >&2
  exit 1
fi
ABS_WORKDIR="$(cd "$WORKDIR" && pwd)"

if [[ "$RESOLVE_ONLY" != "1" ]]; then
  if [[ ! -f "$BRIEF_FILE" ]]; then
    echo "Error: brief file does not exist: $BRIEF_FILE" >&2
    exit 1
  fi
  ABS_BRIEF="$(cd "$(dirname "$BRIEF_FILE")" && pwd)/$(basename "$BRIEF_FILE")"
  mkdir -p "$(dirname "$OUT_FILE")"
  ABS_OUT="$(cd "$(dirname "$OUT_FILE")" && pwd)/$(basename "$OUT_FILE")"
fi

# Load layered defaults (project > user > built-in) safely without executing arbitrary shell code
if [[ -f "$LOAD_CONFIG" ]]; then
  eval "$(bash "$LOAD_CONFIG" --export-env --dir "$ABS_WORKDIR")"
fi

TEST_CMD="${CLI_TEST_CMD:-${DELEGATE_DEFAULT_TEST_CMD:-python3}}"
TIMEOUT="${CLI_TIMEOUT:-${DELEGATE_DEFAULT_TIMEOUT:-300s}}"
PREFLIGHT_TIMEOUT="${DELEGATE_PREFLIGHT_TIMEOUT:-5}"
PROXY_ENSURE_CMD="${DELEGATE_PROXY_ENSURE_CMD:-}"
# Seconds between progress lines while a harness runs; 0 turns them off.
HEARTBEAT_INTERVAL="${DELEGATE_HEARTBEAT_INTERVAL:-30}"
[[ "$HEARTBEAT_INTERVAL" =~ ^[0-9]+$ ]] || HEARTBEAT_INTERVAL=30
FALLBACK="${CLI_FALLBACK:-${DELEGATE_DEFAULT_FALLBACK:-fast}}"
DISABLED_HARNESSES="${DELEGATE_DISABLED_HARNESSES:-}"
DISABLED_PRESETS="${DELEGATE_DISABLED_PRESETS:-}"

bool_enabled() { # <value> -> 0 when the value means "on"
  case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in
    1|true|yes|on) return 0 ;;
    *) return 1 ;;
  esac
}

# A flag on the command line always wins; otherwise config.env can turn a trim on for every run.
NO_SKILLS=0
if [[ "$CLI_NO_SKILLS" == "1" ]] || bool_enabled "${DELEGATE_NO_SKILLS:-0}"; then
  NO_SKILLS=1
fi
STRICT_MCP=0
if [[ "$CLI_STRICT_MCP" == "1" ]] || bool_enabled "${DELEGATE_STRICT_MCP:-0}"; then
  STRICT_MCP=1
fi
CURSOR_AUTO_REVIEW=0
if bool_enabled "${DELEGATE_CURSOR_AUTO_REVIEW:-0}"; then
  CURSOR_AUTO_REVIEW=1
fi
CODEX_IGNORE_USER_CONFIG=0
if bool_enabled "${DELEGATE_CODEX_IGNORE_USER_CONFIG:-0}"; then
  CODEX_IGNORE_USER_CONFIG=1
fi
# A flag on the command line wins; the config switch covers every run.
SKIP_WORKTREE_SETUP=0
if [[ "$CLI_SKIP_WORKTREE_SETUP" == "1" ]] || bool_enabled "${DELEGATE_SKIP_WORKTREE_SETUP:-0}"; then
  SKIP_WORKTREE_SETUP=1
fi

CURSOR_SANDBOX="${DELEGATE_CURSOR_SANDBOX:-}"
case "$CURSOR_SANDBOX" in
  ""|enabled|disabled) ;;
  *)
    echo "Error: invalid DELEGATE_CURSOR_SANDBOX='${CURSOR_SANDBOX}' (expected enabled, disabled, or empty)." >&2
    exit 2
    ;;
esac

# Empty means "pick by role" (read-only for scout/architect, workspace-write otherwise). An explicit
# override is still limited to the two safe sandboxes; danger-full-access is never an option here.
CODEX_SANDBOX="${DELEGATE_CODEX_SANDBOX:-}"
case "$CODEX_SANDBOX" in
  ""|read-only|workspace-write) ;;
  *)
    echo "Error: invalid DELEGATE_CODEX_SANDBOX='${CODEX_SANDBOX}' (expected read-only, workspace-write, or empty)." >&2
    exit 2
    ;;
esac

# load_config.sh drops every key outside its whitelist, so this switch arrives through the environment.
DISPATCH_PROTOCOL="${CLI_DISPATCH_PROTOCOL:-${DELEGATE_DISPATCH_PROTOCOL:-1}}"
case "$(printf '%s' "$DISPATCH_PROTOCOL" | tr '[:upper:]' '[:lower:]')" in
  0|false|no|off) DISPATCH_PROTOCOL="0" ;;
  *) DISPATCH_PROTOCOL="1" ;;
esac

# Nobody answers a question in print mode, so an unattended agent has to decide by itself and end
# with a line the orchestrator can check.
DISPATCH_PROMPT='Non-interactive dispatch protocol: an orchestrator started you unattended with -p and nobody will answer before you finish.
- Never ask a clarifying question and never wait for input. Take the safest reasonable assumption, state it in one line, and continue.
- If a tool call is denied or a command cannot run, do not retry it in a loop: complete every other part of the task and report exactly what was blocked.
- End your final message with exactly one status line: STATUS: done (every acceptance criterion met), STATUS: partial (some done; list what remains) or STATUS: blocked (nothing useful could be done; say why).'

MODEL_HYDROGEN_LOW="${DELEGATE_MODEL_HYDROGEN_LOW:-gemini-4-hydrogen-low}"
MODEL_HYDROGEN="${DELEGATE_MODEL_HYDROGEN:-gemini-4-hydrogen-medium}"
MODEL_GLM="${DELEGATE_MODEL_GLM:-sonnet}"
MODEL_GLM_OPUS="${DELEGATE_MODEL_GLM_OPUS:-opus}"
MODEL_SONNET_AGY="${DELEGATE_MODEL_SONNET_AGY:-claude-sonnet-5-5-medium}"
MODEL_SONNET_CURSOR="${DELEGATE_MODEL_SONNET_CURSOR:-claude-sonnet-5-5-medium}"
MODEL_OPUS_PLAN="${DELEGATE_MODEL_OPUS_PLAN:-claude-opus-5-5-medium}"

is_budget_positive() {
  local v="$1"
  # A bare regex match cannot compare magnitudes, so let awk do the numeric check.
  [[ "$v" =~ ^[0-9]+([.][0-9]+)?$ ]] && awk -v v="$v" 'BEGIN { exit !(v + 0 > 0) }'
}

# Claude Code only accepts a positive amount: `none` and `0` mean "no hard cap".
BUDGET_RAW="${CLI_MAX_BUDGET:-${DELEGATE_DEFAULT_MAX_BUDGET:-none}}"
MAX_BUDGET=""
if [[ -z "$BUDGET_RAW" || "$BUDGET_RAW" =~ ^[Nn]one$ || "$BUDGET_RAW" =~ ^0+([.]0+)?$ ]]; then
  :
elif is_budget_positive "$BUDGET_RAW"; then
  MAX_BUDGET="$BUDGET_RAW"
else
  echo "Error: invalid budget '${BUDGET_RAW}' for --max-budget / DELEGATE_DEFAULT_MAX_BUDGET (expected a positive number, 'none' or '0')." >&2
  exit 2
fi

in_csv() {
  local needle="$1"
  local haystack="$2"
  [[ -z "$haystack" ]] && return 1
  local IFS=','
  local item
  for item in $haystack; do
    item="${item#"${item%%[![:space:]]*}"}"
    item="${item%"${item##*[![:space:]]}"}"
    if [[ "$item" == "$needle" ]]; then
      return 0
    fi
  done
  return 1
}

trim_whitespace() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  printf '%s' "${s%"${s##*[![:space:]]}"}"
}

split_csv() { # <csv> -> SPLIT_ITEMS holding the trimmed, non-empty entries
  local item
  local raw=()
  SPLIT_ITEMS=()
  [[ -z "$1" ]] && return 0
  IFS=',' read -r -a raw <<< "$1"
  for item in "${raw[@]}"; do
    item="$(trim_whitespace "$item")"
    [[ -n "$item" ]] && SPLIT_ITEMS+=("$item")
  done
  return 0
}

VALID_EFFORTS="low,medium,high,xhigh,max"

# CLI --effort > DELEGATE_ROLE_<TARGET>_EFFORT > DELEGATE_DEFAULT_EFFORT > high. The config layers
# are already merged (project over user), so the first non-empty value wins; resolving per target
# keeps a fallback hop on the effort configured for the role it actually tries.
resolve_effort() { # <target> -> EFFORT
  local target="$1" upper var role_effort=""
  if [[ -n "$CLI_EFFORT" ]]; then
    EFFORT="$CLI_EFFORT"
  else
    case "$target" in
      scout|fast|coder|heavy|architect)
        upper="$(printf '%s' "$target" | tr '[:lower:]' '[:upper:]')"
        var="DELEGATE_ROLE_${upper}_EFFORT"
        role_effort="${!var:-}"
        ;;
    esac
    EFFORT="${role_effort:-${DELEGATE_DEFAULT_EFFORT:-high}}"
  fi
  if ! in_csv "$EFFORT" "$VALID_EFFORTS"; then
    echo "Error: invalid effort '${EFFORT}' for --effort / DELEGATE_ROLE_<ROLE>_EFFORT / DELEGATE_DEFAULT_EFFORT (expected low|medium|high|xhigh|max)." >&2
    exit 2
  fi
}

# Resolve a role or legacy preset into:
# RES_HARNESS, RES_MODEL, RES_MODE (default|plan), RES_BASE_URL, RES_API_KEY_ENV
resolve_target() {
  local t="$1"
  RES_HARNESS=""
  RES_MODEL=""
  RES_MODE="default"
  RES_BASE_URL=""
  RES_API_KEY_ENV=""

  case "$t" in
    scout|fast|coder|heavy|architect)
      local upper
      upper="$(printf '%s' "$t" | tr '[:lower:]' '[:upper:]')"
      local spec_var="DELEGATE_ROLE_${upper}"
      local url_var="DELEGATE_ROLE_${upper}_BASE_URL"
      local key_var="DELEGATE_ROLE_${upper}_API_KEY_ENV"
      local spec="${!spec_var:-}"
      if [[ "$spec" != *:* ]]; then
        echo "Error: invalid role binding ${spec_var}='${spec}' (expected '<harness>:<model>')." >&2
        return 2
      fi
      RES_HARNESS="${spec%%:*}"
      RES_MODEL="${spec#*:}"
      RES_BASE_URL="${!url_var:-}"
      RES_API_KEY_ENV="${!key_var:-}"
      if [[ "$t" == "architect" ]]; then
        RES_MODE="plan"
      elif [[ "$t" == "scout" ]]; then
        RES_MODE="ask"
      fi
      ;;
    hydrogen-low)
      RES_HARNESS="agy"; RES_MODEL="$MODEL_HYDROGEN_LOW"
      ;;
    hydrogen)
      RES_HARNESS="agy"; RES_MODEL="$MODEL_HYDROGEN"
      ;;
    glm)
      RES_HARNESS="claude"; RES_MODEL="$MODEL_GLM"
      ;;
    glm-opus)
      RES_HARNESS="claude"; RES_MODEL="$MODEL_GLM_OPUS"
      ;;
    sonnet-agy)
      RES_HARNESS="agy"; RES_MODEL="$MODEL_SONNET_AGY"
      ;;
    sonnet-cursor)
      RES_HARNESS="cursor"; RES_MODEL="$MODEL_SONNET_CURSOR"
      ;;
    opus-plan)
      RES_HARNESS="agy"; RES_MODEL="$MODEL_OPUS_PLAN"; RES_MODE="plan"
      ;;
    *)
      echo "Error: unknown role/preset '$t'" >&2
      usage >&2
      return 2
      ;;
  esac
}

is_target_disabled() {
  local t="$1"
  local h="$2"
  in_csv "$t" "$DISABLED_PRESETS" || in_csv "$h" "$DISABLED_HARNESSES"
}

resolve_target "$TARGET"

# Channels to try, in order: the primary target first, then each fallback of the chain.
CANDIDATES=("$TARGET")
if [[ "$FALLBACK" != "none" ]]; then
  split_csv "$FALLBACK"
  for item in ${SPLIT_ITEMS[@]+"${SPLIT_ITEMS[@]}"}; do
    [[ "$item" != "none" && "$item" != "$TARGET" ]] && CANDIDATES+=("$item")
  done
fi

# Drop disabled channels up front so a disabled primary never costs an attempt.
ROUTED_FROM=""
ORIG_HARNESS="$RES_HARNESS"
ENABLED=()
for candidate in "${CANDIDATES[@]}"; do
  resolve_target "$candidate" || exit 2
  is_target_disabled "$candidate" "$RES_HARNESS" && continue
  ENABLED+=("$candidate")
done
if [[ ${#ENABLED[@]} -eq 0 ]]; then
  echo "Error: target '${TARGET}' (harness=${ORIG_HARNESS}) is disabled and so is every fallback (${FALLBACK})." >&2
  exit 1
fi
if [[ "${ENABLED[0]}" != "$TARGET" ]]; then
  echo "[CONFIG] Target '${TARGET}' (harness=${ORIG_HARNESS}) is disabled; routing directly to '${ENABLED[0]}'." >&2
  ROUTED_FROM="$TARGET"
  TARGET="${ENABLED[0]}"
  RESUME_ID=""
  SESSION_ID=""
fi
resolve_target "$TARGET"

resolve_effort "$TARGET"

if [[ "$RESOLVE_ONLY" == "1" ]]; then
  python3 -I - "$TARGET" "$ROUTED_FROM" "$RES_HARNESS" "$RES_MODEL" "$RES_MODE" "$RES_BASE_URL" "$RES_API_KEY_ENV" "$FALLBACK" "$TEST_CMD" "$EFFORT" "$MAX_BUDGET" "$TIMEOUT" <<'PY'
import json, sys
keys = [
    "target", "routed_from", "harness", "model", "mode",
    "base_url", "api_key_env", "fallback", "test_cmd", "effort", "max_budget", "timeout",
]
print(json.dumps(dict(zip(keys, sys.argv[1:])), ensure_ascii=False, indent=2))
PY
  exit 0
fi

# Runs the project's own initialization inside a fresh --worktree checkout. Lookup order is
# .agents/delegation/worktree-setup.sh first, then Cursor's .cursor/worktrees.json. A failure is
# fatal on purpose: starting the agent on an unprepared tree wastes the run, and the worktree is
# kept (never deleted) so the broken setup can be inspected.
run_worktree_setup() { # <repo root> <worktree path> -> 0 on success, 1 on a setup failure
  local repo_root="$1"
  local worktree_path="$2"
  local setup_script="${repo_root}/.agents/delegation/worktree-setup.sh"
  local cursor_json="${repo_root}/.cursor/worktrees.json"

  if [[ -f "$setup_script" ]]; then
    echo "[DELEGATE] worktree setup: ${setup_script}" >&2
    if ! (
      cd "$worktree_path"
      export ROOT_WORKTREE_PATH="$repo_root"
      export DELEGATE_REPO_ROOT="$repo_root"
      export DELEGATE_WORKTREE_PATH="$worktree_path"
      bash "$setup_script"
    ); then
      echo "Error: worktree setup hook failed: ${setup_script}" >&2
      return 1
    fi
    return 0
  fi

  [[ -f "$cursor_json" ]] || return 0
  echo "[DELEGATE] worktree setup: ${cursor_json}" >&2
  local setup_commands
  setup_commands="$(python3 -I - "$cursor_json" <<'PY'
import json
import sys

path = sys.argv[1]
try:
    with open(path, encoding="utf-8") as handle:
        data = json.load(handle)
except (OSError, ValueError) as exc:
    print("Error: cannot parse %s: %s" % (path, exc), file=sys.stderr)
    sys.exit(1)
if not isinstance(data, dict):
    print("Error: %s must hold a JSON object." % path, file=sys.stderr)
    sys.exit(1)


def commands_for(value):
    if isinstance(value, str):
        return [value] if value.strip() else []
    if isinstance(value, list) and all(isinstance(item, str) for item in value):
        return [item for item in value if item.strip()]
    return None


selected = []
for key in ("setup-worktree-unix", "setup-worktree"):
    if key not in data:
        continue
    parsed = commands_for(data[key])
    if parsed is None:
        print(
            "Error: %s in %s must be a string or a list of strings." % (key, path),
            file=sys.stderr,
        )
        sys.exit(1)
    if parsed:
        selected = parsed
        break

for command in selected:
    print(command)
PY
)" || return 1

  local setup_command
  while IFS= read -r setup_command; do
    [[ -n "$setup_command" ]] || continue
    if ! (
      cd "$worktree_path"
      export ROOT_WORKTREE_PATH="$repo_root"
      export DELEGATE_REPO_ROOT="$repo_root"
      export DELEGATE_WORKTREE_PATH="$worktree_path"
      bash -c "$setup_command"
    ); then
      echo "Error: worktree setup command failed: ${setup_command}" >&2
      return 1
    fi
  done <<< "$setup_commands"
  return 0
}

# A parallel lane gets its own throwaway checkout so two agents never edit the same tree. The
# worktree is created detached from HEAD and deliberately never deleted by this script: removing
# one that still holds uncommitted changes or new commits would lose the agent's work.
EXEC_DIR="$ABS_WORKDIR"
WORKTREE_PATH=""
if [[ "$WORKTREE" == "1" ]]; then
  repo_root="$(git -C "$ABS_WORKDIR" rev-parse --show-toplevel 2>/dev/null)" || {
    echo "Error: --worktree requires --dir to be a git repository, but '$ABS_WORKDIR' is not one." >&2
    exit 1
  }
  if [[ -z "$WORKTREE_NAME" ]]; then
    WORKTREE_NAME="lane-$(date +%Y%m%d-%H%M%S)-$RANDOM"
  fi
  wt_root="${TMPDIR:-/tmp}"
  wt_root="${wt_root%/}"
  wt_base="${wt_root:-/tmp}/delegate-worktrees/$(basename "$repo_root")"
  WORKTREE_PATH="${wt_base}/${WORKTREE_NAME}"
  if [[ -e "$WORKTREE_PATH" ]]; then
    echo "Error: worktree path already exists: $WORKTREE_PATH (pick another --worktree-name)." >&2
    exit 1
  fi
  mkdir -p "$wt_base"
  if ! git -C "$repo_root" worktree add --detach "$WORKTREE_PATH" HEAD >/dev/null; then
    echo "Error: could not create a git worktree at $WORKTREE_PATH." >&2
    exit 1
  fi
  EXEC_DIR="$WORKTREE_PATH"
  echo "[DELEGATE] worktree: ${WORKTREE_PATH}" >&2
  if [[ "$SKIP_WORKTREE_SETUP" != "1" ]]; then
    if ! run_worktree_setup "$repo_root" "$WORKTREE_PATH"; then
      echo "Error: worktree setup failed; the agent was not started and ${WORKTREE_PATH} was kept for inspection." >&2
      exit 1
    fi
  fi
fi

# ---- Preflight: fail fast on a broken network path instead of letting a CLI retry for minutes ----
# Both spellings matter: an AGY session exports the upper-case pair, a shell profile often the lower-case one.
PROXY_VARS=(HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy)
PREFLIGHT_REASON=""
CLAUDE_DROP_PROXY=0

set_proxy_vars() { # -> NAME=value for every proxy variable that is set
  local v
  for v in "${PROXY_VARS[@]}"; do
    [[ -n "${!v:-}" ]] && printf '%s=%s\n' "$v" "${!v}"
  done
  return 0
}

tcp_listening() { # <host> <port> -> 0 when something accepts connections there
  (exec 3<>"/dev/tcp/$1/$2") >/dev/null 2>&1
}

loopback_proxy_address() { # <proxy url> -> host:port when the proxy is a tunnel or local proxy on this machine
  local url="$1"
  local p="${url#*://}"
  p="${p#*@}"
  p="${p%%/*}"
  case "${p%%:*}" in
    127.*|localhost|0.0.0.0) ;;
    *) return 0 ;;
  esac
  [[ "$p" == *:* ]] || p="${p}:80"
  printf '%s' "$p"
}

# Nothing can reach the network through a loopback port nobody listens on (a dropped SSH tunnel,
# a stopped local proxy). DELEGATE_PROXY_ENSURE_CMD may bring it back before giving up.
ensure_loopback_proxy() { # -> 0 when no loopback proxy is down, otherwise 1 with PREFLIGHT_REASON set
  local v address host port waited=0
  PREFLIGHT_REASON=""
  for v in "${PROXY_VARS[@]}"; do
    address="$(loopback_proxy_address "${!v:-}")"
    [[ -z "$address" ]] && continue
    host="${address%%:*}"
    port="${address##*:}"
    if ! tcp_listening "$host" "$port"; then
      if [[ -z "$PROXY_ENSURE_CMD" ]]; then
        PREFLIGHT_REASON="proxy ${address} (from ${v}) is not listening"
        return 1
      fi
      echo "[PREFLIGHT] proxy ${address} (from ${v}) is down; running DELEGATE_PROXY_ENSURE_CMD." >&2
      bash -c "${PROXY_ENSURE_CMD}" >/dev/null 2>&1 &
      until tcp_listening "$host" "$port"; do
        if [[ "$waited" -ge 80 ]]; then
          PREFLIGHT_REASON="proxy ${address} (from ${v}) is still down after DELEGATE_PROXY_ENSURE_CMD"
          return 1
        fi
        sleep 0.1
        waited=$((waited + 1))
      done
      echo "[PREFLIGHT] proxy ${address} is back up." >&2
    fi
  done
  return 0
}

endpoint_reachable() { # <url> -> 0 when the endpoint answered, 1 when it certainly did not, 2 when inconclusive
  local rc=0
  curl -s -o /dev/null -m "$PREFLIGHT_TIMEOUT" "$1" >/dev/null 2>&1 || rc=$?
  case "$rc" in
    0) return 0 ;;
    5|6|7|28) return 1 ;; # proxy unreachable, name resolution failed, connection refused, timed out
    *) return 2 ;;
  esac
}

# -> the endpoint Claude Code talks to, or nothing when it cannot be told without launching Claude Code
detect_claude_base_url() { # <role base url>
  local settings url
  [[ -n "$1" ]] && { printf '%s' "$1"; return 0; }
  [[ -n "${ANTHROPIC_BASE_URL:-}" ]] && { printf '%s' "$ANTHROPIC_BASE_URL"; return 0; }
  for settings in "${ABS_WORKDIR}/.claude/settings.json" "${HOME}/.claude/settings.json"; do
    [[ -f "$settings" ]] || continue
    url="$(python3 -I - "$settings" <<'PY'
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as handle:
        print(json.load(handle).get("env", {}).get("ANTHROPIC_BASE_URL") or "")
except (OSError, ValueError):
    pass
PY
)"
    if [[ -n "$url" ]]; then
      printf '%s' "$url"
      return 0
    fi
  done
  return 0
}

preflight_agy() { # -> 0 to start agy, otherwise 1 with PREFLIGHT_REASON set
  PREFLIGHT_REASON=""
  [[ "$PREFLIGHT_TIMEOUT" == "0" ]] && return 0
  ensure_loopback_proxy
}

preflight_cursor() { # -> 0 to start agent, otherwise 1 with PREFLIGHT_REASON set
  PREFLIGHT_REASON=""
  # A missing binary is fatal whatever the timeout: there is nothing to wait for.
  if ! command -v agent >/dev/null 2>&1; then
    PREFLIGHT_REASON="agent CLI not found in PATH"
    return 1
  fi
  [[ "$PREFLIGHT_TIMEOUT" == "0" ]] && return 0
  ensure_loopback_proxy
}

preflight_codex() { # -> 0 to start codex, otherwise 1 with PREFLIGHT_REASON set
  PREFLIGHT_REASON=""
  if ! command -v codex >/dev/null 2>&1; then
    PREFLIGHT_REASON="codex CLI not found in PATH"
    return 1
  fi
  [[ "$PREFLIGHT_TIMEOUT" == "0" ]] && return 0
  ensure_loopback_proxy
}

preflight_claude() { # <endpoint url> -> 0 to launch Claude Code, otherwise 1 with PREFLIGHT_REASON set
  local url="$1"
  local rc=0
  CLAUDE_DROP_PROXY=0
  PREFLIGHT_REASON=""
  [[ "$PREFLIGHT_TIMEOUT" == "0" ]] && return 0
  if ! command -v curl >/dev/null 2>&1; then
    echo "[PREFLIGHT] curl not found; skipping the endpoint check." >&2
    return 0
  fi
  if [[ -z "$url" ]]; then
    echo "[PREFLIGHT] Claude Code endpoint unknown; skipping the reachability check." >&2
    return 0
  fi
  # A down loopback proxy is not fatal here (Claude Code may connect directly), so its reason must
  # not survive to be mistaken for why a later launch failed.
  ensure_loopback_proxy || true
  PREFLIGHT_REASON=""
  endpoint_reachable "$url"
  rc=$?
  [[ "$rc" -eq 0 ]] && return 0
  if [[ "$rc" -eq 2 ]]; then
    echo "[PREFLIGHT] endpoint check inconclusive; proceeding anyway." >&2
    return 0
  fi
  # The caller's proxy settings (an AGY session routes every request through its own tunnel) may be
  # what is broken: try once more without them before giving up.
  if [[ -n "$(set_proxy_vars)" ]]; then
    rc=0
    (
      for v in "${PROXY_VARS[@]}"; do unset "$v"; done
      endpoint_reachable "$url"
    ) || rc=$?
    if [[ "$rc" -eq 0 ]]; then
      CLAUDE_DROP_PROXY=1
      echo "[PREFLIGHT] ${url} is unreachable through the inherited proxy settings; Claude Code will connect directly." >&2
      return 0
    fi
    PREFLIGHT_REASON="endpoint unreachable with and without the inherited proxy settings: ${url}"
  else
    PREFLIGHT_REASON="endpoint unreachable: ${url}"
  fi
  return 1
}

check_agy_dir() {
  if [[ "$EXEC_DIR" != "$HOME"* ]]; then
    echo "Error: AGY requires the working directory to be under \$HOME ($HOME), got: $EXEC_DIR" >&2
    exit 1
  fi
}

BRIEF_CONTENT="$(cat "$ABS_BRIEF")"

extract_result() { # <events path> -> last result event, else last error event, else the non-JSON tail
  python3 -I - "$1" <<'PY'
import json, sys

result = None
last_error = None
non_json = []
# Codex JSONL (`codex exec --json`) has no top-level result event; it reports a thread, items and
# a final turn. These are folded into the same result shape Claude Code and Cursor emit.
codex_seen = False
codex_turn_completed = False
codex_turn_error = ""
codex_last_message = ""
codex_final_answer = ""
codex_usage = None
thread_id = ""
try:
    with open(sys.argv[1], encoding="utf-8", errors="ignore") as handle:
        for line in handle:
            try:
                event = json.loads(line)
            except ValueError:
                if line.strip():
                    non_json.append(line.rstrip("\n"))
                continue
            if not isinstance(event, dict):
                continue
            ev_type = event.get("type")
            if ev_type == "result":
                result = event
            if ev_type == "error" or event.get("is_error") is True:
                last_error = event
            if ev_type == "thread.started":
                thread_id = event.get("thread_id") or ""
                codex_seen = True
            elif ev_type in ("turn.started", "turn.completed", "turn.failed", "item.started", "item.completed"):
                codex_seen = True
                if ev_type == "turn.completed":
                    codex_turn_completed = True
                    codex_usage = event.get("usage")
                elif ev_type == "turn.failed":
                    error = event.get("error")
                    codex_turn_error = (error.get("message") or "") if isinstance(error, dict) else ""
                elif ev_type == "item.completed":
                    item = event.get("item")
                    if isinstance(item, dict) and item.get("type") == "agent_message":
                        text = item.get("text") or ""
                        codex_last_message = text
                        if item.get("phase") == "final_answer":
                            codex_final_answer = text
            if ev_type == "error":
                # A top-level error is fatal. An `error` item nested under item.completed is only a
                # model-metadata warning and must not fail an otherwise completed turn.
                message = event.get("message") or str(event.get("error") or "")
                codex_turn_error = message or codex_turn_error
                last_error = event
except OSError:
    pass
if result is not None:
    json.dump(result, sys.stdout, ensure_ascii=False)
elif codex_seen and codex_turn_error and not codex_turn_completed:
    payload = {"type": "result", "subtype": "error", "is_error": True,
               "error": codex_turn_error, "result": codex_turn_error}
    if thread_id:
        payload["session_id"] = thread_id
    json.dump(payload, sys.stdout, ensure_ascii=False)
elif codex_seen and (codex_turn_completed or codex_final_answer or codex_last_message):
    payload = {"type": "result", "subtype": "success", "is_error": False,
               "result": codex_final_answer or codex_last_message}
    if thread_id:
        payload["session_id"] = thread_id
    if isinstance(codex_usage, dict):
        payload["usage"] = codex_usage
    json.dump(payload, sys.stdout, ensure_ascii=False)
elif last_error is not None:
    json.dump(last_error, sys.stdout, ensure_ascii=False)
elif non_json:
    sys.stdout.write("\n".join(non_json[-10:]))
PY
}

# The delegated agent edited the worktree, not the caller's checkout: record where its changes
# actually landed so the orchestrator can inspect and merge them.
add_worktree_metadata() { # <out path> <worktree path>
  python3 -I - "$1" "$2" <<'PY'
import json, sys

try:
    with open(sys.argv[1], encoding="utf-8") as handle:
        data = json.load(handle)
except (OSError, ValueError):
    sys.exit(0)
if not isinstance(data, dict) or "worktree_path" in data:
    sys.exit(0)
data["worktree_path"] = sys.argv[2]
with open(sys.argv[1], "w", encoding="utf-8") as handle:
    json.dump(data, handle, ensure_ascii=False, indent=2)
    handle.write("\n")
PY
}

# Runs a harness in the background and reports its progress on stderr while it works. The output
# file stays empty until the very end, and an orchestrator watching only that file has killed a
# coder that was still reading the codebase six minutes into a multi-file task.
run_with_progress() { # <label> <events path or empty> <stdin path> <stdout path> <stderr path> <pid path> <command> [args...]
  local label="$1"
  local events="${2:-}"
  local input="$3"
  local out="$4"
  local err="$5"
  local pid_path="$6"
  shift 6
  # The background job of a non-interactive shell gets /dev/null for stdin, so it is wired up here.
  "$@" < "$input" > "$out" 2> "$err" &
  local child=$!
  printf '%s\t%s\t%s\n' "$label" "$child" "$(date +%s)" > "$pid_path"
  # A cancelled run must stop here rather than walk on to the fallback chain.
  trap 'rm -f "${pid_path}"; kill "${child}" 2>/dev/null; exit 143' TERM INT
  local rc=0
  if (( HEARTBEAT_INTERVAL <= 0 )); then
    wait "${child}" || rc=$?
    rm -f "$pid_path"
    trap - TERM INT
    return "$rc"
  fi
  local started=$SECONDS due=$((SECONDS + HEARTBEAT_INTERVAL)) progress
  echo "[DELEGATE] ${label} started; its output file stays empty until the end, progress is reported here every ${HEARTBEAT_INTERVAL}s." >&2
  [[ -z "$events" ]] || echo "[DELEGATE] full event stream: ${events}" >&2
  # Poll often so a quick run is not held for a whole interval; report only when the interval is up.
  while kill -0 "${child}" 2>/dev/null; do
    sleep 0.2
    kill -0 "${child}" 2>/dev/null || break
    (( SECONDS >= due )) || continue
    progress="still running; this harness has no progress stream"
    [[ -z "$events" ]] || progress="$(progress_summary "$events")"
    echo "[DELEGATE] ${label} $(format_elapsed $((SECONDS - started))), ${progress}" >&2
    due=$((SECONDS + HEARTBEAT_INTERVAL))
  done
  wait "${child}" || rc=$?
  rm -f "$pid_path"
  trap - TERM INT
  return "$rc"
}

run_resolved() {
  local harness="$1"
  local model="$2"
  local mode="$3"
  local base_url="$4"
  local api_key_env="$5"
  local resume_id="$6"
  local out_path="$7"
  local err_log="$8"
  local name="$9"

  cd "$EXEC_DIR"

  case "$harness" in
    agy)
      check_agy_dir
      if ! preflight_agy; then
        echo "[PREFLIGHT] ${PREFLIGHT_REASON}; not starting agy." >&2
        return 1
      fi
      local args=(--model "$model" --output-format json --print-timeout "$TIMEOUT")
      local prompt="$BRIEF_CONTENT"
      if [[ "$mode" == "plan" ]]; then
        args+=(--mode plan)
        # Nobody is there to approve a tool call in print mode: one denied call costs the whole run.
        prompt="> **Headless run constraint**: this prompt runs unattended and no one can approve tool permissions; any tool call is auto-denied and the run yields nothing. Do not call any tools (no commands, no file reads or searches, no plan files). Answer in plain Markdown only, based on the material below.

${prompt}"
      fi
      [[ -n "$resume_id" ]] && args+=(--resume "$resume_id")
      run_with_progress "${name} (agy:${model})" "" /dev/null "$out_path" "$err_log" "${out_path}.pid" /usr/bin/time -p agy "${args[@]}" -p "$prompt"
      ;;
    claude)
      local perm_mode="acceptEdits"
      # Each comma-separated prefix gets its own rule: `npm test,npm run` covers both without
      # opening up every npm subcommand.
      split_csv "$TEST_CMD"
      local tool_rules=""
      local prefix
      for prefix in ${SPLIT_ITEMS[@]+"${SPLIT_ITEMS[@]}"}; do
        tool_rules+="${tool_rules:+,}Bash(${prefix}:*)"
      done
      if [[ -z "$tool_rules" ]]; then
        echo "Error: the test command is empty; set --test-cmd or DELEGATE_DEFAULT_TEST_CMD." >&2
        return 2
      fi
      local allowed_tools="Read,Edit,Write,${tool_rules}"
      if [[ "$mode" == "plan" ]]; then
        perm_mode="plan"
        allowed_tools="Read,Glob,Grep"
      fi
      local args=(
        -p --model "$model"
        --effort "$EFFORT"
        --exclude-dynamic-system-prompt-sections
        --permission-mode "$perm_mode"
        --permission-prompts none
        # `--output-format json` prints nothing until the very end, so the events are streamed to a
        # sidecar file instead and the result is extracted once Claude Code has exited.
        --output-format stream-json --verbose
      )
      [[ -n "$MAX_BUDGET" ]] && args+=(--max-budget-usd "$MAX_BUDGET")
      [[ "$KEEP_SESSION" == "0" ]] && args+=(--no-session-persistence)
      [[ -n "$resume_id" ]] && args+=(--resume "$resume_id")
      # A resumed session already carries its ID; a pre-allocated one only names a session that starts here.
      [[ -z "$resume_id" && -n "$SESSION_ID" ]] && args+=(--session-id "$SESSION_ID")
      [[ "$DISPATCH_PROTOCOL" == "1" ]] && args+=(--append-system-prompt "$DISPATCH_PROMPT")
      [[ "$NO_SKILLS" == "1" ]] && args+=(--disable-slash-commands)
      [[ "$STRICT_MCP" == "1" ]] && args+=(--strict-mcp-config)

      local env_prefix=()
      if [[ -n "$base_url" ]]; then
        env_prefix+=("ANTHROPIC_BASE_URL=${base_url}")
      fi
      if [[ -n "$api_key_env" ]]; then
        local token_val="${!api_key_env:-}"
        if [[ -z "$token_val" ]]; then
          echo "Error: role requires env var '${api_key_env}' to be set for Claude endpoint." >&2
          return 1
        fi
        env_prefix+=("ANTHROPIC_AUTH_TOKEN=${token_val}")
      fi

      if ! preflight_claude "$(detect_claude_base_url "$base_url")"; then
        echo "[PREFLIGHT] ${PREFLIGHT_REASON}; not launching Claude Code." >&2
        return 1
      fi

      local launch=(env)
      if [[ "$CLAUDE_DROP_PROXY" == "1" ]]; then
        local v
        for v in "${PROXY_VARS[@]}"; do launch+=(-u "$v"); done
      fi
      launch+=(${env_prefix[@]+"${env_prefix[@]}"})

      # The brief goes in on stdin so variadic --allowedTools never consumes the prompt argument
      local events_path="${out_path}.events.jsonl"
      rm -f "$events_path"
      run_with_progress "${name} (claude:${model})" "$events_path" "$ABS_BRIEF" "$events_path" "$err_log" "${out_path}.pid" \
        /usr/bin/time -p "${launch[@]}" claude "${args[@]}" --allowedTools "$allowed_tools"
      local rc=$?
      extract_result "$events_path" > "$out_path"
      return "$rc"
      ;;
    cursor)
      if ! preflight_cursor; then
        echo "[PREFLIGHT] ${PREFLIGHT_REASON}; not starting cursor." >&2
        return 1
      fi
      local args=(-p --trust --model "$model" --output-format stream-json)
      [[ "$mode" == "plan" ]] && args+=(--mode plan)
      [[ "$mode" == "ask" ]] && args+=(--mode ask)
      [[ -n "$CURSOR_SANDBOX" ]] && args+=(--sandbox "$CURSOR_SANDBOX")
      [[ "$CURSOR_AUTO_REVIEW" == "1" ]] && args+=(--auto-review)
      [[ -n "$resume_id" ]] && args+=(--resume "$resume_id")
      local prompt="$BRIEF_CONTENT"
      if [[ "$DISPATCH_PROTOCOL" == "1" ]]; then
        prompt="${DISPATCH_PROMPT}"$'\n\n'"${prompt}"
      fi
      local events_path="${out_path}.events.jsonl"
      rm -f "$events_path"
      # `--` keeps a brief that starts with `-` or `---` from being parsed as an option.
      run_with_progress "${name} (cursor:${model})" "$events_path" /dev/null "$events_path" "$err_log" "${out_path}.pid" \
        /usr/bin/time -p agent "${args[@]}" -- "$prompt"
      local rc=$?
      extract_result "$events_path" > "$out_path"
      return "$rc"
      ;;
    codex)
      if ! preflight_codex; then
        echo "[PREFLIGHT] ${PREFLIGHT_REASON}; not starting codex." >&2
        return 1
      fi
      local codex_sandbox="$CODEX_SANDBOX"
      if [[ -z "$codex_sandbox" ]]; then
        if [[ "$mode" == "plan" || "$mode" == "ask" ]]; then
          codex_sandbox="read-only"
        else
          codex_sandbox="workspace-write"
        fi
      fi
      # The prompt goes in on stdin because both forms end with `-`; the brief may start with `-`.
      local prompt_file="${out_path}.prompt.tmp"
      if [[ "$DISPATCH_PROTOCOL" == "1" ]]; then
        printf '%s\n\n%s\n' "$DISPATCH_PROMPT" "$BRIEF_CONTENT" > "$prompt_file"
      else
        printf '%s\n' "$BRIEF_CONTENT" > "$prompt_file"
      fi
      local events_path="${out_path}.events.jsonl"
      rm -f "$events_path"
      local args
      if [[ -n "$resume_id" ]]; then
        # `codex exec resume` rejects -C, -s and --ephemeral; the cd above sets the working root
        # and the sandbox travels through -c.
        args=(exec resume -m "$model" -c "sandbox_mode=\"${codex_sandbox}\"" -c "model_reasoning_effort=\"${EFFORT}\"" -c 'approval_policy="never"' --json --skip-git-repo-check)
        [[ "$CODEX_IGNORE_USER_CONFIG" == "1" ]] && args+=(--ignore-user-config)
        args+=("$resume_id" -)
      else
        args=(exec -m "$model" -s "$codex_sandbox" -c "model_reasoning_effort=\"${EFFORT}\"" -c 'approval_policy="never"' --json --skip-git-repo-check -C "$EXEC_DIR")
        [[ "$CODEX_IGNORE_USER_CONFIG" == "1" ]] && args+=(--ignore-user-config)
        [[ "$KEEP_SESSION" != "1" ]] && args+=(--ephemeral)
        args+=(-)
      fi
      run_with_progress "${name} (codex:${model})" "$events_path" "$prompt_file" "$events_path" "$err_log" "${out_path}.pid" /usr/bin/time -p codex "${args[@]}"
      local rc=$?
      rm -f "$prompt_file"
      extract_result "$events_path" > "$out_path"
      return "$rc"
      ;;
    *)
      echo "Error: unsupported harness '${harness}' (supported: agy, claude, cursor, codex)." >&2
      return 2
      ;;
  esac
}

# -> prints why a finished attempt failed and returns:
#    0 when the failure is a channel/model/quota/auth/network issue (eligible for fallback)
#    1 when the result is acceptable (no error)
#    2 when the failure is a permission/config/budget/non-channel issue (stop without fallback)
result_problem() { # <exit code> <out path> <stderr log>
  local rc="$1"
  local out_path="$2"
  local err_log="$3"
  local problem=""
  local checker_rc=0
  problem="$(python3 -I - "$rc" "$out_path" "$err_log" "${PREFLIGHT_REASON:-}" <<'PY'
import json, re, sys

rc, out_path, err_path, preflight = sys.argv[1:5]
quota_pat = re.compile(
    r"(quota|rate.?limit|insufficient|balance|credit|429|402|overloaded|exhausted|usage.?limit|billing|unauthorized)",
    re.I,
)
channel_err_pat = re.compile(
    r"(quota|rate.?limit|usage.?limit|insufficient|balance|credit|billing|exhausted|\b429\b|\b402\b|"
    r"已达到.*上限|限额|余额不足|配额|"
    r"unauthorized|invalid.?api.?key|authentication|\b401\b|\b403\b|"
    r"not logged in|login required|please log ?in|sign in required|must be logged in|"
    r"overloaded|service.?unavailable|bad.?gateway|gateway.?timeout|\b502\b|\b503\b|\b504\b|\b529\b|"
    r"invalid model|model is not recognized|model.*not (?:found|available|supported)|unknown model|"
    r"API Error:|connection refused|ECONNREFUSED|ECONNRESET|ETIMEDOUT|ENOTFOUND|network error|timed out|fetch failed)",
    re.I,
)
perm_pat = re.compile(r"(permission denied|requires? .*permission|approval required|not allowed)", re.I)
headless_pat = re.compile(r"no output produced|headless mode cannot prompt|auto-denied", re.I)
time_pat = re.compile(r"^(real|user|sys)\s.*$", re.M)
error_pat = re.compile(r"^(error|fatal|panic)\b", re.I)


def read(path):
    try:
        with open(path, encoding="utf-8", errors="ignore") as handle:
            return handle.read()
    except OSError:
        return ""


def squeeze(text, limit=300):
    return " ".join(text.split())[:limit]


def error_line(text):
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    # Warnings can come first; the reason is the last line that states an error.
    for line in reversed(lines):
        if error_pat.match(line) or "Error:" in line:
            return line
    return lines[-1] if lines else ""


problem = preflight
raw = read(out_path).strip()
try:
    data = json.loads(raw) if raw else None
except ValueError:
    data = None
if not isinstance(data, dict):
    data = None
if data:
    errs = data.get("errors")
    errs_text = "; ".join(str(x) for x in errs if x) if isinstance(errs, list) else str(errs or "")
    detail = " ".join(p for p in (errs_text, *(str(data.get(k, "")) for k in ("api_error", "error", "result", "response"))) if p)
    error_text = " ".join(p for p in (errs_text, *(str(data.get(k, "")) for k in ("api_error", "error", "terminal_reason"))) if p)
    result_text = " ".join(p for p in (errs_text, *(str(data.get(k, "")) for k in ("error", "result", "response", "subtype", "api_error_status"))) if p)
else:
    detail = error_text = result_text = ""
err_text = time_pat.sub("", read(err_path))

if not problem and int(rc) != 0:
    problem = "exit code {}: {}".format(
        rc, squeeze(detail) or squeeze(error_line(err_text)) or squeeze(error_line(raw))
    )
if not problem and data is None:
    if not raw:
        problem = "empty output"
    elif headless_pat.search(raw):
        problem = "agy headless mode auto-denied a tool permission and produced no output"
    else:
        problem = "non-JSON output: " + squeeze(raw)
if not problem and (bool(data.get("is_error")) or str(data.get("status", "")).upper() in {"ERROR", "FAILED"}):
    problem = "the harness reported an error: " + (squeeze(error_text) or squeeze(detail) or "is_error")
if not problem and quota_pat.search(result_text) and len(result_text) < 600:
    problem = "quota or API error: " + squeeze(result_text)
if not problem and quota_pat.search(err_text):
    problem = "quota or API error on stderr: " + squeeze(err_text[-300:])

if not problem:
    sys.exit(3)  # acceptable: distinct from 1 so a crash of this checker is never read as success

print(problem)
if preflight:
    sys.exit(0)  # preflight failure: channel unreachable, allow fallback

combined_text = " ".join(part for part in (detail, result_text, err_text, raw if data is None else "") if part)
is_non_fallback = (
    int(rc) == 2
    or (data is not None and bool(data.get("permission_denials")))
    or (data is not None and str(data.get("subtype", "")) in {"error_max_budget_usd", "error_max_turns"})
    or bool(headless_pat.search(combined_text))
    or bool(perm_pat.search(combined_text))
)
if is_non_fallback:
    sys.exit(4)  # permission/config/budget failure: stop without fallback

has_api_error_field = data is not None and (bool(data.get("api_error")) or bool(data.get("api_error_status")))
if has_api_error_field or channel_err_pat.search(combined_text):
    sys.exit(0)  # quota/model/auth/network failure: allow fallback

sys.exit(4)  # unclassified non-channel failure: stop without fallback
PY
)" || checker_rc=$?
  case "$checker_rc" in
    0)
      printf '%s' "$problem"
      return 0
      ;;
    3)
      return 1
      ;;
    4)
      printf '%s' "$problem"
      return 2
      ;;
    *)
      printf 'could not inspect the result (checker exit code %s)' "$checker_rc"
      return 2
      ;;
  esac
}

# The output file is the contract with the calling agent: when every channel fails it is still valid
# JSON, naming each attempt and what to do next instead of leaving the reason on stderr only.
# Attempts arrive as argv (the script itself already occupies stdin): target, harness, model, exit code, reason.
write_failure_report() { # <out path> <target> <guard policy> <worktree path or empty> <attempt field>...
  local out_path="$1"
  local target="$2"
  local policy="$3"
  local worktree_path="$4"
  shift 4
  python3 -I - "$out_path" "$target" "$policy" "$worktree_path" "$@" <<'PY'
import json, sys

out_path, target, policy, worktree_path, fields = sys.argv[1:5] + [sys.argv[5:]]
attempts = []
for offset in range(0, len(fields) - len(fields) % 5, 5):
    name, harness, model, exit_code, reason = fields[offset:offset + 5]
    attempts.append(
        {"target": name, "harness": harness, "model": model, "exit_code": int(exit_code), "reason": reason}
    )
# The guard hook refuses a native worker under "deny": advice to start one would only be denied.
if policy == "deny":
    next_step = "Run the task in the main session or report these reasons to the user."
else:
    next_step = (
        "Inside an AGY session fall back to its native subagent "
        '(invoke_subagent with Model="flash" and Workspace="share", same brief); otherwise run the '
        "task in the main session or report these reasons to the user."
    )
report = {
    "status": "failed",
    "target": target,
    "attempts": attempts,
    "next": "Every channel failed. " + next_step + " Fix the channel and rerun the same command to retry.",
}
if worktree_path:
    report["worktree_path"] = worktree_path
with open(out_path, "w", encoding="utf-8") as handle:
    json.dump(report, handle, ensure_ascii=False, indent=2)
    handle.write("\n")
PY
}

ERR_LOG="${ABS_OUT}.stderr"
# Each attempt is five tab-separated fields so the report writer receives them as plain arguments.
ATTEMPT_FIELDS=()
TRIED_CHANNELS=()
LAST_RC=0
SUCCEEDED=0
for candidate in "${ENABLED[@]}"; do
  resolve_target "$candidate"
  resolve_effort "$candidate"
  # A chain may name one channel twice (a role and its legacy preset): never pay for it twice.
  if printf '%s\n' ${TRIED_CHANNELS[@]+"${TRIED_CHANNELS[@]}"} | grep -q -x -- "${RES_HARNESS}:${RES_MODEL}"; then
    echo "[FALLBACK] Skipping '${candidate}': ${RES_HARNESS}:${RES_MODEL} was already tried." >&2
    continue
  fi
  [[ ${#TRIED_CHANNELS[@]} -gt 0 ]] && echo "[FALLBACK] Retrying with '${candidate}' (${RES_HARNESS}:${RES_MODEL})..." >&2
  TRIED_CHANNELS+=("${RES_HARNESS}:${RES_MODEL}")
  PREFLIGHT_REASON=""
  set +e
  run_resolved "$RES_HARNESS" "$RES_MODEL" "$RES_MODE" "$RES_BASE_URL" "$RES_API_KEY_ENV" "$RESUME_ID" "$ABS_OUT" "$ERR_LOG" "$candidate"
  LAST_RC=$?
  set -e
  # Only the primary target may resume an earlier session or claim a pre-allocated ID; a fallback starts fresh.
  RESUME_ID=""
  SESSION_ID=""
  cat "$ERR_LOG" >&2 || true

  # Exit status 1 means the result is acceptable; 0 means fallbackable error; 2 means non-fallback error.
  PROBLEM=""
  PROBLEM_RC=0
  PROBLEM="$(result_problem "$LAST_RC" "$ABS_OUT" "$ERR_LOG")" || PROBLEM_RC=$?
  if [[ "$PROBLEM_RC" -eq 1 ]]; then
    SUCCEEDED=1
    break
  fi
  note=""
  if cp "$ABS_OUT" "${ABS_OUT%.json}.failed-${candidate}.json" 2>/dev/null; then
    note="; saved its raw output to ${ABS_OUT%.json}.failed-${candidate}.json"
  fi
  ATTEMPT_FIELDS+=("$candidate" "$RES_HARNESS" "$RES_MODEL" "$LAST_RC" "$PROBLEM")
  if [[ "$PROBLEM_RC" -eq 2 ]]; then
    echo "[FALLBACK] Target '${candidate}' (${RES_HARNESS}:${RES_MODEL}) failed with a non-fallback error; stopping without fallback: ${PROBLEM}${note}" >&2
    break
  fi
  echo "[FALLBACK] Target '${candidate}' (${RES_HARNESS}:${RES_MODEL}) failed: ${PROBLEM}${note}" >&2
done

rm -f "$ERR_LOG"
if [[ "$SUCCEEDED" -eq 1 ]]; then
  [[ -z "$WORKTREE_PATH" ]] || add_worktree_metadata "$ABS_OUT" "$WORKTREE_PATH"
  exit 0
fi
write_failure_report "$ABS_OUT" "$TARGET" "${DELEGATE_INHERIT_SUBAGENT:-rewrite}" "$WORKTREE_PATH" ${ATTEMPT_FIELDS[@]+"${ATTEMPT_FIELDS[@]}"}
echo "[FALLBACK] Every channel failed; a report was written to ${ABS_OUT}." >&2
[[ "$LAST_RC" -ne 0 ]] || LAST_RC=1
exit "$LAST_RC"
