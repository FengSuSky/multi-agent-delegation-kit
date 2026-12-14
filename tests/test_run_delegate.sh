#!/usr/bin/env bash
# End-to-end behavior of the delegation script (scripts/run_delegate.sh) against stub CLIs.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

make_fake_home
DELEGATE="${SKILL_DIR}/scripts/run_delegate.sh"
WORK="${FAKE_HOME}/work/repo"
LOGS="${FAKE_HOME}/logs"
BRIEF="${WORK}/brief.md"
OUT="${WORK}/out.json"
SERVER_PID=""
ENSURE_PID=""

mkdir -p "$WORK" "$LOGS"
printf '## 目标\ndo the thing\n' > "$BRIEF"
cp "${KIT_DIR}/tests/stubs/claude" "${KIT_DIR}/tests/stubs/agy" "${KIT_DIR}/tests/stubs/agent" "${KIT_DIR}/tests/stubs/codex" "${FAKE_HOME}/bin/"
cp "${KIT_DIR}/tests/stubs/ensure_proxy.py" "${FAKE_HOME}/ensure_proxy.py"
chmod +x "${FAKE_HOME}/bin/claude" "${FAKE_HOME}/bin/agy" "${FAKE_HOME}/bin/agent" "${FAKE_HOME}/bin/codex"
export STUB_LOG_DIR="${LOGS}"

cleanup() {
  [[ -n "${SERVER_PID}" ]] && kill "${SERVER_PID}" 2>/dev/null
  [[ -n "${ENSURE_PID}" ]] && kill "${ENSURE_PID}" 2>/dev/null
  return 0
}
trap cleanup EXIT

RUN_ENV=()
RUN_RC=0
run_delegate() { # <args...> -> exit status in RUN_RC (and as return value); extra env comes from RUN_ENV
  local rc
  # Never depend on the proxy the real shell happens to export.
  [[ ${#RUN_ENV[@]} -eq 0 ]] && only_proxy_env ""
  rm -f "${LOGS}"/claude.argv "${LOGS}"/claude.calls "${LOGS}"/claude.stdin "${LOGS}"/claude.proxyenv "${LOGS}"/agy.argv "${LOGS}"/agy.calls "${LOGS}"/agent.argv "${LOGS}"/agent.calls "${LOGS}"/codex.argv "${LOGS}"/codex.calls "${LOGS}"/codex.stdin "${OUT}" "${WORK}"/out.failed-*.json
  [[ -n "${KEEP_EVENTS:-}" ]] || rm -f "${OUT}.events.jsonl"
  rm -f "${OUT}.pid"
  env ${RUN_ENV[@]+"${RUN_ENV[@]}"} bash "$DELEGATE" --dir "$WORK" --brief "$BRIEF" --out "$OUT" "$@" > "${LOGS}/run.log" 2>&1
  rc=$?
  RUN_ENV=()
  RUN_RC="$rc"
  return "$rc"
}

run_log() { cat "${LOGS}/run.log" 2>/dev/null; }
claude_argv() { cat "${LOGS}/claude.argv" 2>/dev/null; }
agy_argv() { cat "${LOGS}/agy.argv" 2>/dev/null; }
agent_argv() { cat "${LOGS}/agent.argv" 2>/dev/null; }
codex_argv() { cat "${LOGS}/codex.argv" 2>/dev/null; }

budget_value_passed_to_claude() { # -> the value following --max-budget-usd, or empty when the flag is absent
  grep -A1 -x -- '--max-budget-usd' "${LOGS}/claude.argv" 2>/dev/null | tail -n 1
}

free_port() { # -> a TCP port nothing is listening on
  python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()'
}

# Take over the proxy environment completely: the real shell may export live proxies and a NO_PROXY
# covering 127.0.0.1, which would let curl sidestep the proxy a test wants to be dead.
only_proxy_env() { # <proxy url or empty>
  local upper="$1" lower
  lower="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  RUN_ENV=("HTTP_PROXY=${upper}" "HTTPS_PROXY=${upper}" "ALL_PROXY=" "http_proxy=${lower}" "https_proxy=${lower}" "all_proxy=" "NO_PROXY=" "no_proxy=")
}

proxy_vars_seen_by_claude() { # -> every proxy variable except NO_PROXY that reached the stub Claude Code
  grep -i -E '^(https?_proxy|all_proxy)=' "${LOGS}/claude.proxyenv" 2>/dev/null
  return 0
}

call_count() { # <claude|agy> -> how many times the stub CLI was launched
  [[ -e "${LOGS}/$1.calls" ]] || { printf '0'; return 0; }
  wc -l < "${LOGS}/$1.calls" | tr -d ' '
  return 0
}

report() { # <field or index>... -> that value of the run's failure report, or nothing when there is none
  python3 -I -c '
import json, sys
try:
    value = json.load(open(sys.argv[1]))
    for key in sys.argv[2:]:
        value = value[int(key)] if key.isdigit() else value[key]
except (OSError, ValueError, KeyError, IndexError, TypeError):
    sys.exit(0)
print(value if not isinstance(value, (list, dict)) else json.dumps(value, ensure_ascii=False))
' "$OUT" "$@" 2>/dev/null
  return 0
}

# A real local HTTP endpoint, standing in for the model API the stub Claude Code would talk to.
start_local_http_server() {
  python3 -I - "${LOGS}/server.port" <<'PY' &
import http.server
import socketserver
import sys

class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.end_headers()
        self.wfile.write(b"ok")

    def log_message(self, *args):
        pass

server = socketserver.TCPServer(("127.0.0.1", 0), Handler)
with open(sys.argv[1], "w") as port_file:
    port_file.write(str(server.server_address[1]))
server.serve_forever()
PY
  SERVER_PID=$!
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    [[ -s "${LOGS}/server.port" ]] && break
    sleep 0.2
  done
  LIVE_PORT="$(cat "${LOGS}/server.port")"
}

echo "budget flag"
it "omits --max-budget-usd when the budget is 'none'"
run_delegate --role coder --max-budget none
assert_eq "exit status" "0" "$RUN_RC"
assert_eq "budget flag passed to claude" "" "$(budget_value_passed_to_claude)"

it "omits --max-budget-usd when the budget is '0'"
run_delegate --role coder --max-budget 0
assert_eq "budget flag passed to claude" "" "$(budget_value_passed_to_claude)"

it "passes a numeric budget through to Claude Code"
run_delegate --role coder --max-budget 1.50
assert_eq "budget value passed to claude" "1.50" "$(budget_value_passed_to_claude)"

it "reads a numeric budget from the user config"
printf '%s\n' 'DELEGATE_DEFAULT_MAX_BUDGET=0.75' | write_user_config
run_delegate --role coder
assert_eq "budget value passed to claude" "0.75" "$(budget_value_passed_to_claude)"

it "treats a configured 'none  # comment' budget as no cap"
printf '%s\n' 'DELEGATE_DEFAULT_MAX_BUDGET=none  # no hard cap' | write_user_config
run_delegate --role coder
assert_eq "budget flag passed to claude" "" "$(budget_value_passed_to_claude)"

it "rejects a budget that is neither a positive number nor 'none'"
run_delegate --role coder --max-budget abc
assert_eq "exit status" "2" "$RUN_RC"
assert_contains "error names the setting" "DELEGATE_DEFAULT_MAX_BUDGET" "$(run_log)"
assert_eq "claude is never launched" "" "$(claude_argv)"

echo "preflight"
start_local_http_server
DEAD_PORT="$(free_port)"
printf '%s\n' "DELEGATE_ROLE_CODER_BASE_URL=http://127.0.0.1:${LIVE_PORT}" 'DELEGATE_PREFLIGHT_TIMEOUT=5' | write_user_config

it "runs Claude Code unchanged when the endpoint answers"
only_proxy_env ""
run_delegate --role coder
assert_eq "exit status" "0" "$RUN_RC"
assert_contains "claude is launched" "--model" "$(claude_argv)"
assert_not_contains "no preflight warning" "[PREFLIGHT]" "$(run_log)"

it "drops an inherited proxy that points at a dead local port and connects directly"
only_proxy_env "http://127.0.0.1:${DEAD_PORT}"
run_delegate --role coder
assert_eq "exit status" "0" "$RUN_RC"
assert_contains "claude is launched" "--model" "$(claude_argv)"
assert_eq "dead proxy no longer exported to claude" "" "$(proxy_vars_seen_by_claude)"
assert_contains "explains the fallback" "[PREFLIGHT]" "$(run_log)"

it "fails fast instead of launching Claude Code when the endpoint is unreachable with and without the proxy"
printf '%s\n' "DELEGATE_ROLE_CODER_BASE_URL=http://127.0.0.1:${DEAD_PORT}" 'DELEGATE_PREFLIGHT_TIMEOUT=2' | write_user_config
only_proxy_env "http://127.0.0.1:$(free_port)"
run_delegate --role coder
assert_eq "exit status" "1" "$RUN_RC"
assert_eq "claude is never launched" "" "$(claude_argv)"
assert_contains "reason mentions the unreachable endpoint" "unreachable" "$(run_log)"

it "reads the endpoint from Claude Code settings when the role has no base URL"
mkdir -p "${HOME}/.claude"
printf '{"env": {"ANTHROPIC_BASE_URL": "http://127.0.0.1:%s"}}\n' "${DEAD_PORT}" > "${HOME}/.claude/settings.json"
: > "${XDG_CONFIG_HOME}/multi-agent-delegation/config.env"
# An ANTHROPIC_BASE_URL inherited from the shell running the tests wins over settings.json; clear it so the file is the only source.
only_proxy_env ""
RUN_ENV+=("ANTHROPIC_BASE_URL=")
run_delegate --role coder --fallback none
assert_eq "exit status" "1" "$RUN_RC"
assert_eq "claude is never launched" "" "$(claude_argv)"

it "skips the reachability check when the preflight timeout is 0"
printf '%s\n' 'DELEGATE_PREFLIGHT_TIMEOUT=0' | write_user_config
only_proxy_env ""
run_delegate --role coder
assert_eq "exit status" "0" "$RUN_RC"
assert_contains "claude is launched" "--model" "$(claude_argv)"

it "refuses to start a nested agy run while an inherited loopback proxy is down"
rm -f "${HOME}/.claude/settings.json"
: > "${XDG_CONFIG_HOME}/multi-agent-delegation/config.env"
only_proxy_env "http://127.0.0.1:${DEAD_PORT}"
run_delegate --role fast
assert_eq "exit status" "1" "$RUN_RC"
assert_eq "agy is never launched" "" "$(agy_argv)"
assert_contains "reason names the dead proxy" "127.0.0.1:${DEAD_PORT}" "$(run_log)"

it "brings a down loopback proxy back with the configured ensure command before starting agy"
ENSURE_PORT="$(free_port)"
printf '%s\n' "DELEGATE_PROXY_ENSURE_CMD=python3 -I ${FAKE_HOME}/ensure_proxy.py ${ENSURE_PORT} ${LOGS}/ensure.pid" | write_user_config
only_proxy_env "http://127.0.0.1:${ENSURE_PORT}"
run_delegate --role fast
assert_eq "exit status" "0" "$RUN_RC"
assert_contains "agy is launched after the proxy is back" "--model" "$(agy_argv)"
assert_file_exists "ensure command ran" "${LOGS}/ensure.pid"
[[ -s "${LOGS}/ensure.pid" ]] && ENSURE_PID="$(cat "${LOGS}/ensure.pid")"

echo "fallback chain and failure report"
USER_CFG_FILE="${XDG_CONFIG_HOME}/multi-agent-delegation/config.env"

it "walks a comma-separated fallback chain until a channel succeeds"
: > "$USER_CFG_FILE"
export STUB_CLAUDE_MODE=error_json STUB_AGY_FAIL_CALLS=1
run_delegate --role coder --fallback fast,scout
unset STUB_CLAUDE_MODE STUB_AGY_FAIL_CALLS
assert_eq "exit status" "0" "$RUN_RC"
assert_contains "the output is the successful channel's own result" "done by agy" "$(cat "${OUT}")"
assert_contains "the last agy call uses the scout model" "gemini-4-hydrogen-low" "$(agy_argv)"
assert_contains "the second hop is reported" "Retrying with 'scout'" "$(run_log)"

it "writes a structured failure report when every channel fails"
: > "$USER_CFG_FILE"
export STUB_CLAUDE_MODE=error_json STUB_AGY_FAIL_CALLS=99
run_delegate --role coder --fallback fast
unset STUB_CLAUDE_MODE STUB_AGY_FAIL_CALLS
assert_eq "exit status" "1" "$RUN_RC"
assert_eq "report status" "failed" "$(report status)"
assert_eq "first attempt named" "coder" "$(report attempts 0 target)"
assert_contains "first attempt reason comes from the harness result" "Connection refused" "$(report attempts 0 reason)"
assert_eq "second attempt named" "fast" "$(report attempts 1 target)"
assert_contains "second attempt reason carries the exit code" "exit code 1" "$(report attempts 1 reason)"
assert_contains "report offers the native subagent the guard allows by default" "invoke_subagent" "$(report next)"
assert_file_exists "raw failed output kept for debugging" "${WORK}/out.failed-coder.json"

it "stops advising a native subagent once the guard refuses those"
printf '%s\n' "DELEGATE_INHERIT_SUBAGENT=deny" | write_user_config
export STUB_CLAUDE_MODE=error_json STUB_AGY_FAIL_CALLS=99
run_delegate --role coder --fallback fast
unset STUB_CLAUDE_MODE STUB_AGY_FAIL_CALLS
assert_eq "report status" "failed" "$(report status)"
assert_contains "report points at the main session instead" "main session" "$(report next)"
assert_not_contains "no advice the guard would refuse" "invoke_subagent" "$(report next)"

it "treats agy's headless no-output run as a failure"
: > "$USER_CFG_FILE"
export STUB_AGY_MODE=headless
run_delegate --role fast --fallback none
unset STUB_AGY_MODE
assert_eq "exit status" "1" "$RUN_RC"
assert_eq "report status" "failed" "$(report status)"
assert_contains "reason names the headless denial" "headless" "$(report attempts 0 reason)"

it "carries the preflight reason into the failure report"
printf '%s\n' "DELEGATE_ROLE_CODER_BASE_URL=http://127.0.0.1:${DEAD_PORT}" | write_user_config
run_delegate --role coder --fallback none
assert_eq "exit status" "1" "$RUN_RC"
assert_contains "reason names the unreachable endpoint" "unreachable" "$(report attempts 0 reason)"

it "does not launch the same harness and model twice in one chain"
: > "$USER_CFG_FILE"
export STUB_CLAUDE_MODE=error_json
# `glm` is the legacy preset for coder's channel, `coder` repeats the primary target by name.
run_delegate --role coder --fallback glm,coder,fast
unset STUB_CLAUDE_MODE
assert_eq "exit status" "0" "$RUN_RC"
assert_eq "claude launched once" "1" "$(call_count claude)"
assert_eq "agy launched once" "1" "$(call_count agy)"

it "routes a disabled primary target to the first enabled fallback"
printf '%s\n' 'DELEGATE_DISABLED_HARNESSES=claude' | write_user_config
run_delegate --role coder --fallback fast,scout
assert_eq "exit status" "0" "$RUN_RC"
assert_eq "claude is never launched" "0" "$(call_count claude)"
assert_contains "routing is explained" "routing directly to 'fast'" "$(run_log)"
assert_contains "the first enabled fallback is used" "gemini-4-hydrogen-medium" "$(agy_argv)"

it "fails up front when the primary target and every fallback are disabled"
printf '%s\n' 'DELEGATE_DISABLED_HARNESSES=claude,agy' | write_user_config
run_delegate --role coder --fallback fast
assert_eq "exit status" "1" "$RUN_RC"
assert_contains "error names the disabled target" "'coder'" "$(run_log)"
assert_eq "no CLI is launched" "0" "$(( $(call_count claude) + $(call_count agy) ))"
: > "$USER_CFG_FILE"

agy_prompt() { # -> the prompt argument of the last agy call (everything after -p)
  sed -n '/^-p$/,$p' "${LOGS}/agy.argv" 2>/dev/null | tail -n +2
  return 0
}

allowed_tools_passed_to_claude() { # -> the value following --allowedTools
  grep -A1 -x -- '--allowedTools' "${LOGS}/claude.argv" 2>/dev/null | tail -n 1
}

echo "test command prefixes"
it "grants each prefix of a comma-separated test command instead of one broad one"
: > "$USER_CFG_FILE"
run_delegate --role coder --test-cmd "npm test,npm run" --fallback none
assert_contains "claude gets one narrow rule per prefix" "Bash(npm test:*),Bash(npm run:*)" "$(claude_argv)"

it "passes the edit tools plus one rule per prefix, spaces included, as the whole --allowedTools value"
run_delegate --role coder --test-cmd "pytest,uv,git status" --fallback none
assert_eq "value passed to --allowedTools" "Read,Edit,Write,Bash(pytest:*),Bash(uv:*),Bash(git status:*)" "$(allowed_tools_passed_to_claude)"

it "still grants a single test command as before"
run_delegate --role coder --test-cmd pytest --fallback none
assert_contains "single prefix rule" "Bash(pytest:*)" "$(claude_argv)"

it "preserves a multi-prefix project test and local git whitelist from project config.env"
mkdir -p "${WORK}/.agents/delegation"
printf '%s\n' 'DELEGATE_DEFAULT_TEST_CMD=npm test,npm run,node --test,git status,git diff,git log,git add,git commit' > "${WORK}/.agents/delegation/config.env"
resolved_json="$(bash "$DELEGATE" --role coder --resolve-only --dir "$WORK")"
assert_contains "resolve-only keeps the full whitelist" '"test_cmd": "npm test,npm run,node --test,git status,git diff,git log,git add,git commit"' "$resolved_json"
run_delegate --role coder --fallback none
assert_contains "claude gets each test and local git prefix" "Bash(npm test:*),Bash(npm run:*),Bash(node --test:*),Bash(git status:*),Bash(git diff:*),Bash(git log:*),Bash(git add:*),Bash(git commit:*)" "$(claude_argv)"
rm -rf "${WORK}/.agents"

echo "headless plan mode"
it "tells a headless agy plan run not to call tools, because nobody can approve them"
: > "$USER_CFG_FILE"
run_delegate --preset opus-plan --fallback none
assert_eq "exit status" "0" "$RUN_RC"
assert_contains "the plan mode flag is passed" "--mode" "$(agy_argv)"
assert_contains "the constraint precedes the brief" "Do not call any tools" "$(agy_prompt)"

it "leaves a normal agy run's brief untouched"
run_delegate --role fast --fallback none
assert_eq "exit status" "0" "$RUN_RC"
assert_eq "prompt is exactly the brief" "## 目标" "$(agy_prompt | head -n 1)"

echo "hardening"
it "lets a module planted in the work directory neither break nor silence result checking"
: > "${XDG_CONFIG_HOME}/multi-agent-delegation/config.env"
printf 'raise ImportError("shadowed stdlib json")\n' > "${WORK}/json.py"
export STUB_CLAUDE_MODE=error_json
run_delegate --role coder
unset STUB_CLAUDE_MODE
assert_contains "a failed Claude Code result still triggers the fallback" "--model" "$(agy_argv)"
rm -f "${WORK}/json.py"

output_format_value_passed_to_claude() { # -> the value following --output-format
  grep -A1 -x -- '--output-format' "${LOGS}/claude.argv" 2>/dev/null | tail -n 1
}

echo "progress heartbeat"
EVENTS="${OUT}.events.jsonl"

it "streams Claude Code events to a sidecar file and still writes the result to the output file"
: > "$USER_CFG_FILE"
export KEEP_EVENTS=1
printf '%s\n' '{"type":"result","result":"stale"}' > "${EVENTS}"
run_delegate --role coder --fallback none
unset KEEP_EVENTS
assert_eq "exit status" "0" "$RUN_RC"
assert_eq "claude streams its events" "stream-json" "$(output_format_value_passed_to_claude)"
assert_contains "streaming needs the verbose flag in print mode" "--verbose" "$(claude_argv)"
assert_eq "the output file holds the result event" "done by claude" "$(json_field result "$OUT")"
assert_contains "the brief still reaches Claude Code on stdin" "do the thing" "$(cat "${LOGS}/claude.stdin")"
assert_contains "the event stream is kept beside the output" '"type":"assistant"' "$(cat "$EVENTS")"
assert_not_contains "events of an earlier run are not mixed in" "stale" "$(cat "$EVENTS")"
assert_contains "the start line says where progress will be reported" "[DELEGATE] coder (claude:sonnet) started" "$(run_log)"

it "reports the coder's progress on stderr while it works"
printf '%s\n' 'DELEGATE_HEARTBEAT_INTERVAL=1' | write_user_config
export STUB_CLAUDE_SLEEP=3
run_delegate --role coder --fallback none
unset STUB_CLAUDE_SLEEP
assert_eq "exit status" "0" "$RUN_RC"
assert_match "a heartbeat carries the elapsed time and the last tool call" '\[DELEGATE\] coder \(claude:sonnet\) [0-9]+s, 1 tool call, last: Read src/app\.py' "$(run_log)"
assert_contains "the run still ends with the streamed result" "done by claude" "$(json_field result "$OUT")"

it "falls back to the elapsed time alone for a harness without a progress stream"
printf '%s\n' 'DELEGATE_HEARTBEAT_INTERVAL=1' | write_user_config
export STUB_AGY_SLEEP=3
run_delegate --role fast --fallback none
unset STUB_AGY_SLEEP
assert_contains "the heartbeat still shows the run is alive" "[DELEGATE] fast (agy:gemini-4-hydrogen-medium) " "$(run_log)"
assert_contains "and says there is no finer progress" "no progress stream" "$(run_log)"

it "leads the failure reason with the error line, not the warnings printed before it"
: > "$USER_CFG_FILE"
export STUB_CLAUDE_MODE=warn_then_fail
run_delegate --role coder --fallback none
unset STUB_CLAUDE_MODE
assert_eq "report status" "failed" "$(report status)"
assert_contains "reason names the error" "exit code 1: Error: Input must be provided" "$(report attempts 0 reason)"

it "stays silent when heartbeats are turned off"
printf '%s\n' 'DELEGATE_HEARTBEAT_INTERVAL=0' | write_user_config
export STUB_CLAUDE_SLEEP=1.5
run_delegate --role coder --fallback none
unset STUB_CLAUDE_SLEEP
assert_eq "exit status" "0" "$RUN_RC"
assert_not_contains "no progress lines are printed" "[DELEGATE]" "$(run_log)"

it "answers a progress query for a run in flight, whatever the caller does with stderr"
: > "$USER_CFG_FILE"
: > "${LOGS}/claude.calls"
rm -f "${OUT}.pid"
export STUB_CLAUDE_SLEEP=3
only_proxy_env ""
env ${RUN_ENV[@]+"${RUN_ENV[@]}"} bash "$DELEGATE" --dir "$WORK" --brief "$BRIEF" --out "$OUT" --role coder --fallback none > /dev/null 2>&1 &
DELEGATE_PID=$!
sleep 1
QUERY="$(bash "$DELEGATE" --progress "$OUT" 2>&1)"
wait "${DELEGATE_PID}" || true
unset STUB_CLAUDE_SLEEP
assert_contains "the in-flight run is reported alive" "coder (claude:sonnet): running (pid " "${QUERY}"
assert_contains "with how far it has got" "1 tool call, last: Read src/app.py" "${QUERY}"
assert_eq "the query itself launches nothing" "1" "$(call_count claude)"
AFTER="$(bash "$DELEGATE" --progress "$OUT" 2>&1)"
assert_contains "nothing claims to be running once the run has finished" "not running; a result was written" "${AFTER}"

it "stops a cancelled run without walking on to the fallback chain"
: > "$USER_CFG_FILE"
: > "${LOGS}/claude.calls"
: > "${LOGS}/agy.calls"
rm -f "${OUT}.pid"
export STUB_CLAUDE_SLEEP=4
only_proxy_env ""
env ${RUN_ENV[@]+"${RUN_ENV[@]}"} bash "$DELEGATE" --dir "$WORK" --brief "$BRIEF" --out "$OUT" --role coder > /dev/null 2>&1 &
DELEGATE_PID=$!
sleep 1
kill -TERM "${DELEGATE_PID}"
wait "${DELEGATE_PID}" && CANCEL_RC=0 || CANCEL_RC=$?
unset STUB_CLAUDE_SLEEP
assert_eq "the cancelled script exits with the status of the signal" "143" "${CANCEL_RC}"
assert_eq "no fallback is started for a run the orchestrator cancelled" "0" "$(call_count agy)"
assert_eq "the pid file goes with it" "" "$(ls "${OUT}.pid" 2>/dev/null)"

echo "fallback error classification"
it "falls back to fast when the primary channel hits a quota or rate-limit error"
: > "$USER_CFG_FILE"
export STUB_CLAUDE_MODE=quota_429
run_delegate --role coder --fallback fast
unset STUB_CLAUDE_MODE
assert_eq "exit status" "0" "$RUN_RC"
assert_eq "agy fallback ran once" "1" "$(call_count agy)"
assert_contains "the output comes from the fallback channel" "done by agy" "$(cat "${OUT}")"

it "stops without fallback when a tool permission is denied"
: > "$USER_CFG_FILE"
export STUB_CLAUDE_MODE=permission_denied
run_delegate --role coder --fallback fast
unset STUB_CLAUDE_MODE
assert_eq "exit status" "1" "$RUN_RC"
assert_eq "agy fallback is never launched" "0" "$(call_count agy)"
assert_eq "report status" "failed" "$(report status)"
assert_contains "log explains why fallback stopped" "stopping without fallback" "$(run_log)"

it "stops without fallback when headless agy auto-denies a permission"
: > "$USER_CFG_FILE"
export STUB_AGY_MODE=headless
run_delegate --role fast --fallback scout
unset STUB_AGY_MODE
assert_eq "exit status" "1" "$RUN_RC"
assert_eq "agy was only called once without falling back to scout" "1" "$(call_count agy)"
assert_eq "report status" "failed" "$(report status)"
assert_contains "log explains why fallback stopped" "stopping without fallback" "$(run_log)"

it "stops without fallback on non-channel CLI errors"
: > "$USER_CFG_FILE"
export STUB_CLAUDE_MODE=warn_then_fail
run_delegate --role coder --fallback fast
unset STUB_CLAUDE_MODE
assert_eq "exit status" "1" "$RUN_RC"
assert_eq "agy fallback is never launched" "0" "$(call_count agy)"
assert_eq "report status" "failed" "$(report status)"
assert_contains "log explains why fallback stopped" "stopping without fallback" "$(run_log)"

it "stops without fallback when max budget is exceeded"
: > "$USER_CFG_FILE"
export STUB_CLAUDE_MODE=max_budget
run_delegate --role coder --fallback fast
unset STUB_CLAUDE_MODE
assert_eq "exit status" "1" "$RUN_RC"
assert_eq "agy fallback is never launched" "0" "$(call_count agy)"
assert_eq "report status" "failed" "$(report status)"
assert_contains "log explains why fallback stopped" "stopping without fallback" "$(run_log)"

it "names the error list of a budget-stop result instead of the model warning on stderr"
# The kit's stub has no mode for this shape of failure, so stand in for Claude Code and put the stub back.
cat > "${FAKE_HOME}/bin/claude" <<'SH'
#!/usr/bin/env bash
# A budget stop as the real CLI reports it: the cause sits in `errors`, stderr only carries a warning.
printf '%s\n' '{"type":"result","subtype":"error_max_budget_usd","is_error":true,"errors":["Reached maximum budget ($1)"]}'
echo '[claude-code:unrecognized_model] falling back to the default model' >&2
exit 1
SH
chmod +x "${FAKE_HOME}/bin/claude"
run_delegate --role coder --fallback fast
cp "${KIT_DIR}/tests/stubs/claude" "${FAKE_HOME}/bin/claude"
assert_eq "exit status" "1" "$RUN_RC"
assert_eq "agy fallback is never launched" "0" "$(call_count agy)"
assert_contains "reason comes from the result's errors" "Reached maximum budget (\$1)" "$(report attempts 0 reason)"
assert_not_contains "the stderr warning no longer stands in for the cause" "unrecognized_model" "$(report attempts 0 reason)"

echo "session id, dispatch protocol and startup trims"
flag_value_passed_to_claude() { # <flag> -> the argument following <flag> in the last claude call
  grep -A1 -x -- "$1" "${LOGS}/claude.argv" 2>/dev/null | tail -n 1
}
FIXED_UUID="3f2a9c1e-7b4d-4e8a-9c0f-1a2b3c4d5e6f"

it "passes a pre-allocated session id to Claude Code and keeps the session on disk"
: > "$USER_CFG_FILE"
run_delegate --role coder --fallback none --session-id "$FIXED_UUID"
assert_eq "exit status" "0" "$RUN_RC"
assert_eq "session id passed to claude" "$FIXED_UUID" "$(flag_value_passed_to_claude --session-id)"
assert_not_contains "the session stays on disk for a later --resume" "--no-session-persistence" "$(claude_argv)"

it "lets --resume win over a pre-allocated session id"
run_delegate --role coder --fallback none --session-id "$FIXED_UUID" --resume older-session
assert_eq "resume is passed" "older-session" "$(flag_value_passed_to_claude --resume)"
assert_not_contains "the resumed session already carries its ID" "--session-id" "$(claude_argv)"

it "starts a fallback channel on a fresh session instead of the pre-allocated id"
# `glm` is coder's own channel (claude:sonnet) and would be skipped; `glm-opus` is a different one.
export STUB_CLAUDE_FAIL_CALLS=1
run_delegate --role coder --fallback glm-opus --session-id "$FIXED_UUID"
unset STUB_CLAUDE_FAIL_CALLS
assert_eq "exit status" "0" "$RUN_RC"
assert_eq "claude launched twice" "2" "$(call_count claude)"
assert_contains "the primary call got the pre-allocated id" "--session-id ${FIXED_UUID}" "$(sed -n '1p' "${LOGS}/claude.calls")"
assert_not_contains "the fallback call claims no pre-allocated id" "--session-id" "$(claude_argv)"

it "appends the non-interactive dispatch protocol to Claude Code by default"
run_delegate --role coder --fallback none
assert_contains "the protocol rides on --append-system-prompt" "--append-system-prompt" "$(claude_argv)"
assert_contains "it says the run is unattended" "Non-interactive dispatch protocol" "$(claude_argv)"
assert_contains "it forbids clarifying questions" "Never ask a clarifying question" "$(claude_argv)"
assert_contains "it says to take the safest assumption" "safest reasonable assumption" "$(claude_argv)"
assert_contains "it says to finish the rest after a denied tool" "complete every other part of the task" "$(claude_argv)"
assert_contains "and to report the denial" "report exactly what was blocked" "$(claude_argv)"
assert_contains "done status" "STATUS: done" "$(claude_argv)"
assert_contains "partial status" "STATUS: partial" "$(claude_argv)"
assert_contains "blocked status" "STATUS: blocked" "$(claude_argv)"
assert_not_contains "the protocol stays out of the brief on stdin" "STATUS:" "$(cat "${LOGS}/claude.stdin")"

it "skips the dispatch protocol with --no-dispatch-protocol"
run_delegate --role coder --fallback none --no-dispatch-protocol
assert_not_contains "no system prompt is appended" "--append-system-prompt" "$(claude_argv)"

it "skips the dispatch protocol when DELEGATE_DISPATCH_PROTOCOL is 0 in the environment"
only_proxy_env ""
RUN_ENV+=("DELEGATE_DISPATCH_PROTOCOL=0")
run_delegate --role coder --fallback none
assert_not_contains "no system prompt is appended" "--append-system-prompt" "$(claude_argv)"

it "does not pass the Claude Code protocol to another harness"
run_delegate --role fast --fallback none
assert_not_contains "agy gets no appended system prompt" "--append-system-prompt" "$(agy_argv)"

it "passes --disable-slash-commands to Claude Code with --no-skills"
run_delegate --role coder --fallback none --no-skills
assert_contains "skills and commands stay unloaded" "--disable-slash-commands" "$(claude_argv)"

it "passes --strict-mcp-config to Claude Code with --strict-mcp"
run_delegate --role coder --fallback none --strict-mcp
assert_contains "only --mcp-config servers are connected" "--strict-mcp-config" "$(claude_argv)"

it "leaves both startup trims off unless asked"
: > "$USER_CFG_FILE"
run_delegate --role coder --fallback none
assert_not_contains "no --disable-slash-commands" "--disable-slash-commands" "$(claude_argv)"
assert_not_contains "no --strict-mcp-config" "--strict-mcp-config" "$(claude_argv)"

it "applies the configured startup trims without command-line flags"
printf '%s\n' 'DELEGATE_NO_SKILLS=1' 'DELEGATE_STRICT_MCP=1' | write_user_config
run_delegate --role coder --fallback none
assert_eq "exit status" "0" "$RUN_RC"
assert_contains "skills and commands stay unloaded" "--disable-slash-commands" "$(claude_argv)"
assert_contains "only --mcp-config servers are connected" "--strict-mcp-config" "$(claude_argv)"

echo "current directory default"
it "uses the current directory as the workdir when --dir is omitted"
: > "$USER_CFG_FILE"
mkdir -p "${WORK}/.agents/delegation"
printf '%s\n' 'DELEGATE_DEFAULT_TEST_CMD=currentdircheck' > "${WORK}/.agents/delegation/config.env"
only_proxy_env ""
rm -f "${LOGS}"/claude.argv "${LOGS}"/claude.calls "${LOGS}"/claude.stdin "${LOGS}"/claude.proxyenv "${LOGS}"/agy.argv "${LOGS}"/agy.calls "${OUT}" "${WORK}"/out.failed-*.json "${OUT}.events.jsonl" "${OUT}.pid"
RUN_RC=0
( cd "$WORK" && env ${RUN_ENV[@]+"${RUN_ENV[@]}"} bash "$DELEGATE" --role coder --brief "$BRIEF" --out "$OUT" --fallback none > "${LOGS}/run.log" 2>&1 ) || RUN_RC=$?
RUN_ENV=()
rm -rf "${WORK}/.agents"
assert_eq "exit status" "0" "$RUN_RC"
assert_contains "claude is launched" "--model" "$(claude_argv)"
assert_contains "the project config of the current directory is applied" "Bash(currentdircheck:*)" "$(claude_argv)"

echo "per-role effort"
effort_value_passed_to_claude() { flag_value_passed_to_claude --effort; }

it "passes a role-level effort override to Claude Code"
printf '%s\n' 'DELEGATE_ROLE_CODER_EFFORT=low' | write_user_config
run_delegate --role coder --fallback none
assert_eq "exit status" "0" "$RUN_RC"
assert_eq "claude gets the coder role effort" "low" "$(effort_value_passed_to_claude)"

it "lets --effort win over a role-level override"
printf '%s\n' 'DELEGATE_ROLE_CODER_EFFORT=low' | write_user_config
run_delegate --role coder --fallback none --effort medium
assert_eq "claude gets the command-line effort" "medium" "$(effort_value_passed_to_claude)"

it "falls back to DELEGATE_DEFAULT_EFFORT when the role has no override"
printf '%s\n' 'DELEGATE_DEFAULT_EFFORT=medium' | write_user_config
run_delegate --role coder --fallback none
assert_eq "claude gets the default effort" "medium" "$(effort_value_passed_to_claude)"

it "lets a project role effort override the user role effort"
printf '%s\n' 'DELEGATE_ROLE_CODER_EFFORT=low' | write_user_config
mkdir -p "${WORK}/.agents/delegation"
printf '%s\n' 'DELEGATE_ROLE_CODER_EFFORT=max' > "${WORK}/.agents/delegation/config.env"
run_delegate --role coder --fallback none
rm -rf "${WORK}/.agents"
assert_eq "claude gets the project role effort" "max" "$(effort_value_passed_to_claude)"

it "resolves the effort for the target role in --resolve-only"
printf '%s\n' 'DELEGATE_ROLE_HEAVY_EFFORT=xhigh' | write_user_config
resolved="$(bash "$DELEGATE" --role heavy --resolve-only --dir "$WORK")"
assert_contains "resolve-only reports the role effort" '"effort": "xhigh"' "$resolved"

it "re-resolves the effort for the role a fallback actually tries"
printf '%s\n' 'DELEGATE_ROLE_CODER_EFFORT=low' 'DELEGATE_DEFAULT_EFFORT=medium' | write_user_config
export STUB_AGY_FAIL_CALLS=1
run_delegate --role fast --fallback coder
unset STUB_AGY_FAIL_CALLS
assert_eq "exit status" "0" "$RUN_RC"
assert_contains "the fallback hop is reported" "Retrying with 'coder'" "$(run_log)"
assert_eq "claude gets the fallback role's effort" "low" "$(effort_value_passed_to_claude)"

it "shows role-level effort overrides through --show-config"
printf '%s\n' 'DELEGATE_ROLE_CODER_EFFORT=low' | write_user_config
shown="$(bash "$DELEGATE" --show-config --dir "$WORK")"
assert_contains "show-config prints the coder effort and source" "effort=low [user]" "$shown"

it "rejects an invalid role-level effort"
printf '%s\n' 'DELEGATE_ROLE_CODER_EFFORT=ultra' | write_user_config
run_delegate --role coder --fallback none
assert_eq "exit status" "2" "$RUN_RC"
assert_contains "the error names the effort settings" "invalid effort" "$(run_log)"
assert_eq "claude is never launched" "" "$(claude_argv)"

it "rejects an invalid command-line effort"
: > "$USER_CFG_FILE"
run_delegate --role coder --fallback none --effort turbo
assert_eq "exit status" "2" "$RUN_RC"
assert_contains "the error names the accepted values" "low|medium|high|xhigh|max" "$(run_log)"
assert_eq "claude is never launched" "" "$(claude_argv)"

echo "worktree isolation"
WT_BASE="${TMPDIR:-/tmp}"
WT_BASE="${WT_BASE%/}/delegate-worktrees/repo"
LANE_A="lane-a-$RANDOM"
LANE_DIRTY="lane-dirty-$RANDOM"
WT_A="${WT_BASE}/${LANE_A}"

it "fails fast when --worktree is set but --dir is not a git repository"
: > "$USER_CFG_FILE"
run_delegate --role coder --fallback none --worktree
assert_eq "exit status" "1" "$RUN_RC"
assert_contains "the error names the missing repository" "not one" "$(run_log)"
assert_eq "claude is never launched" "" "$(claude_argv)"

it "rejects --worktree-name without --worktree"
run_delegate --role coder --fallback none --worktree-name "$LANE_A"
assert_eq "exit status" "2" "$RUN_RC"
assert_contains "the error explains the requirement" "--worktree-name requires --worktree" "$(run_log)"
assert_eq "claude is never launched" "" "$(claude_argv)"

it "rejects a --worktree-name that is not a single path segment"
run_delegate --role coder --fallback none --worktree --worktree-name "a/b"
assert_eq "exit status" "2" "$RUN_RC"
assert_contains "the error names the offending name" "single path segment" "$(run_log)"
assert_eq "claude is never launched" "" "$(claude_argv)"

it "rejects directory references and unsafe characters in --worktree-name"
for name in "" "." ".." "../x" "-lane" "lane~x"; do
  run_delegate --role coder --fallback none --worktree --worktree-name "$name"
  assert_eq "exit status for '$name'" "2" "$RUN_RC"
  assert_eq "claude is never launched for '$name'" "" "$(claude_argv)"
done

git -C "$WORK" -c init.defaultBranch=main init -q
git -C "$WORK" add brief.md
git -C "$WORK" -c user.name=kit-test -c user.email=kit-test@example.com commit -q -m init

it "creates a named detached worktree from HEAD, logs it, and records worktree_path in the output"
run_delegate --role coder --fallback none --worktree --worktree-name "$LANE_A"
assert_eq "exit status" "0" "$RUN_RC"
assert_contains "the worktree path is logged" "[DELEGATE] worktree: ${WT_A}" "$(run_log)"
assert_eq "worktree_path lands in the output JSON" "$WT_A" "$(json_field worktree_path "$OUT")"
assert_file_exists "the worktree survives the run" "$WT_A"
assert_eq "the worktree is detached from any branch" "" "$(git -C "$WT_A" symbolic-ref --short -q HEAD)"
assert_eq "the worktree starts at the repo's HEAD" "$(git -C "$WORK" rev-parse HEAD)" "$(git -C "$WT_A" rev-parse HEAD)"

it "auto-generates a unique lane name when --worktree-name is omitted"
run_delegate --role coder --fallback none --worktree
assert_eq "exit status" "0" "$RUN_RC"
WT_AUTO="$(sed -n 's/^\[DELEGATE\] worktree: //p' "${LOGS}/run.log" | tail -n 1)"
assert_contains "the auto lane lives under the repo's lane directory" "${WT_BASE}/lane-" "$WT_AUTO"
assert_file_exists "the auto-named worktree survives the run" "$WT_AUTO"
assert_eq "worktree_path matches the logged path" "$WT_AUTO" "$(json_field worktree_path "$OUT")"

it "runs the agent inside the worktree and keeps it when it holds uncommitted changes"
# The kit stub records no cwd, so wrap it: this test-local shim notes $PWD, then hands over.
cat > "${FAKE_HOME}/bin/claude" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$PWD" > "\${STUB_LOG_DIR}/claude.pwd"
exec bash "${KIT_DIR}/tests/stubs/claude" "\$@"
SH
chmod +x "${FAKE_HOME}/bin/claude"
WT_DIRTY="${WT_BASE}/${LANE_DIRTY}"
: > "${LOGS}/claude.calls"
rm -f "${LOGS}/claude.pwd"
export STUB_CLAUDE_SLEEP=3
only_proxy_env ""
env ${RUN_ENV[@]+"${RUN_ENV[@]}"} bash "$DELEGATE" --dir "$WORK" --brief "$BRIEF" --out "$OUT" --role coder --fallback none --worktree --worktree-name "$LANE_DIRTY" > "${LOGS}/run.log" 2>&1 &
DELEGATE_PID=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do
  grep -q "worktree: " "${LOGS}/run.log" 2>/dev/null && break
  sleep 0.3
done
printf 'scratch\n' > "${WT_DIRTY}/untracked.txt"
printf 'dirty\n' >> "${WT_DIRTY}/brief.md"
wait "${DELEGATE_PID}" && RUN_RC=0 || RUN_RC=$?
unset STUB_CLAUDE_SLEEP
assert_eq "exit status" "0" "$RUN_RC"
assert_eq "the agent's cwd was the worktree" "$WT_DIRTY" "$(cat "${LOGS}/claude.pwd" 2>/dev/null)"
assert_file_exists "a dirty worktree survives the run" "$WT_DIRTY"
assert_contains "the untracked scratch file survives" "scratch" "$(cat "${WT_DIRTY}/untracked.txt")"
assert_contains "the tracked edit survives" "dirty" "$(cat "${WT_DIRTY}/brief.md")"
assert_eq "worktree_path is still in the output JSON" "$WT_DIRTY" "$(json_field worktree_path "$OUT")"
cp "${KIT_DIR}/tests/stubs/claude" "${FAKE_HOME}/bin/claude"

echo "worktree setup hooks"

it "runs the project worktree setup hook inside the new worktree with its environment"
LANE_SETUP="lane-setup-$RANDOM"
WT_SETUP="${WT_BASE}/${LANE_SETUP}"
SETUP_LOG="${LOGS}/worktree-setup.log"
mkdir -p "${WORK}/.agents/delegation"
cat > "${WORK}/.agents/delegation/worktree-setup.sh" <<SH
#!/usr/bin/env bash
{
  printf 'pwd=%s\n' "\$PWD"
  printf 'root=%s\n' "\${ROOT_WORKTREE_PATH:-}"
  printf 'repo=%s\n' "\${DELEGATE_REPO_ROOT:-}"
  printf 'wt=%s\n' "\${DELEGATE_WORKTREE_PATH:-}"
} > "${SETUP_LOG}"
SH
run_delegate --role coder --fallback none --worktree --worktree-name "$LANE_SETUP"
assert_eq "exit status" "0" "$RUN_RC"
assert_contains "the hook runs in the new worktree" "pwd=${WT_SETUP}" "$(cat "$SETUP_LOG" 2>/dev/null)"
assert_contains "ROOT_WORKTREE_PATH names the main checkout" "root=${WORK}" "$(cat "$SETUP_LOG" 2>/dev/null)"
assert_contains "DELEGATE_REPO_ROOT names the main checkout" "repo=${WORK}" "$(cat "$SETUP_LOG" 2>/dev/null)"
assert_contains "DELEGATE_WORKTREE_PATH names the lane" "wt=${WT_SETUP}" "$(cat "$SETUP_LOG" 2>/dev/null)"
assert_contains "the hook is announced" "[DELEGATE] worktree setup: ${WORK}/.agents/delegation/worktree-setup.sh" "$(run_log)"
rm -rf "${WORK}/.agents"
git -C "$WORK" worktree remove --force "$WT_SETUP" >/dev/null 2>&1 || true

it "runs .cursor/worktrees.json setup-worktree when no worktree-setup.sh exists"
LANE_CURSOR="lane-cursor-$RANDOM"
WT_CURSOR="${WT_BASE}/${LANE_CURSOR}"
mkdir -p "${WORK}/.cursor"
cat > "${WORK}/.cursor/worktrees.json" <<'JSON'
{"setup-worktree": "echo single > setup-single.txt"}
JSON
run_delegate --role coder --fallback none --worktree --worktree-name "$LANE_CURSOR"
assert_eq "exit status" "0" "$RUN_RC"
assert_eq "the setup command ran in the worktree" "single" "$(cat "${WT_CURSOR}/setup-single.txt" 2>/dev/null)"
assert_contains "the JSON hook is announced" "[DELEGATE] worktree setup: ${WORK}/.cursor/worktrees.json" "$(run_log)"
git -C "$WORK" worktree remove --force "$WT_CURSOR" >/dev/null 2>&1 || true

it "prefers setup-worktree-unix and runs a string list in order"
LANE_ORDER="lane-order-$RANDOM"
WT_ORDER="${WT_BASE}/${LANE_ORDER}"
mkdir -p "${WORK}/.cursor"
cat > "${WORK}/.cursor/worktrees.json" <<'JSON'
{
  "setup-worktree-unix": ["echo one > setup-order.txt", "echo two >> setup-order.txt"],
  "setup-worktree": "echo fallback > setup-fallback.txt"
}
JSON
run_delegate --role coder --fallback none --worktree --worktree-name "$LANE_ORDER"
assert_eq "exit status" "0" "$RUN_RC"
assert_eq "both list commands ran in order" $'one\ntwo' "$(cat "${WT_ORDER}/setup-order.txt" 2>/dev/null)"
assert_eq "the lower-priority setup-worktree did not run" "" "$(cat "${WT_ORDER}/setup-fallback.txt" 2>/dev/null)"
git -C "$WORK" worktree remove --force "$WT_ORDER" >/dev/null 2>&1 || true

it "fails clearly when .cursor/worktrees.json is invalid, keeping the worktree"
LANE_BADJSON="lane-badjson-$RANDOM"
WT_BADJSON="${WT_BASE}/${LANE_BADJSON}"
printf 'not json at all\n' > "${WORK}/.cursor/worktrees.json"
run_delegate --role coder --fallback none --worktree --worktree-name "$LANE_BADJSON"
assert_eq "exit status" "1" "$RUN_RC"
assert_eq "claude is never launched" "" "$(claude_argv)"
assert_contains "the error names the unparseable file" "cannot parse" "$(run_log)"
assert_file_exists "the worktree is kept for inspection" "$WT_BADJSON"
rm -rf "${WORK}/.cursor"
git -C "$WORK" worktree remove --force "$WT_BADJSON" >/dev/null 2>&1 || true

it "aborts before launching the agent when worktree setup fails, keeping the worktree"
LANE_FAIL="lane-fail-$RANDOM"
WT_FAIL="${WT_BASE}/${LANE_FAIL}"
mkdir -p "${WORK}/.agents/delegation"
cat > "${WORK}/.agents/delegation/worktree-setup.sh" <<'SH'
#!/usr/bin/env bash
exit 7
SH
run_delegate --role coder --fallback none --worktree --worktree-name "$LANE_FAIL"
assert_eq "exit status" "1" "$RUN_RC"
assert_eq "claude is never launched" "" "$(claude_argv)"
assert_contains "the error names the failed setup" "worktree setup failed" "$(run_log)"
assert_file_exists "the worktree is kept for inspection" "$WT_FAIL"
rm -rf "${WORK}/.agents"
git -C "$WORK" worktree remove --force "$WT_FAIL" >/dev/null 2>&1 || true

it "skips the worktree setup hook with --skip-worktree-setup"
LANE_SKIP="lane-skip-$RANDOM"
WT_SKIP="${WT_BASE}/${LANE_SKIP}"
mkdir -p "${WORK}/.agents/delegation"
cat > "${WORK}/.agents/delegation/worktree-setup.sh" <<'SH'
#!/usr/bin/env bash
echo ran > setup-ran.txt
SH
run_delegate --role coder --fallback none --worktree --worktree-name "$LANE_SKIP" --skip-worktree-setup
assert_eq "exit status" "0" "$RUN_RC"
assert_eq "the setup hook did not run" "" "$(cat "${WT_SKIP}/setup-ran.txt" 2>/dev/null)"
assert_not_contains "no setup is announced" "worktree setup" "$(run_log)"
git -C "$WORK" worktree remove --force "$WT_SKIP" >/dev/null 2>&1 || true

it "skips the worktree setup hook when DELEGATE_SKIP_WORKTREE_SETUP=1"
LANE_ENVSKIP="lane-envskip-$RANDOM"
WT_ENVSKIP="${WT_BASE}/${LANE_ENVSKIP}"
printf '%s\n' 'DELEGATE_SKIP_WORKTREE_SETUP=1' | write_user_config
run_delegate --role coder --fallback none --worktree --worktree-name "$LANE_ENVSKIP"
assert_eq "exit status" "0" "$RUN_RC"
assert_eq "the setup hook did not run" "" "$(cat "${WT_ENVSKIP}/setup-ran.txt" 2>/dev/null)"
assert_not_contains "no setup is announced" "worktree setup" "$(run_log)"
rm -rf "${WORK}/.agents"
: > "$USER_CFG_FILE"
git -C "$WORK" worktree remove --force "$WT_ENVSKIP" >/dev/null 2>&1 || true

git -C "$WORK" worktree remove --force "$WT_A" >/dev/null 2>&1 || true
git -C "$WORK" worktree remove --force "$WT_AUTO" >/dev/null 2>&1 || true
git -C "$WORK" worktree remove --force "$WT_DIRTY" >/dev/null 2>&1 || true

echo "cursor harness (auto, stream-json, ask/plan, sandbox, fallback)"

it "streams Cursor auto events to sidecar and extracts the final result"
printf '%s\n' 'DELEGATE_ROLE_FAST=cursor:auto' | write_user_config
run_delegate --role fast --fallback none
assert_eq "exit status" "0" "$RUN_RC"
assert_contains "agent uses auto model" "auto" "$(agent_argv)"
assert_contains "agent streams ndjson" "stream-json" "$(agent_argv)"
assert_eq "result extracted from stream" "done by cursor" "$(json_field result "$OUT")"
assert_eq "session id preserved" "cursor-sess-1" "$(json_field session_id "$OUT")"
assert_contains "event stream kept beside output" '"type":"tool_call"' "$(cat "${OUT}.events.jsonl")"

it "reports Cursor tool_call progress on stderr heartbeat"
printf '%s\n' 'DELEGATE_ROLE_FAST=cursor:auto' 'DELEGATE_HEARTBEAT_INTERVAL=1' | write_user_config
export STUB_AGENT_SLEEP=3
run_delegate --role fast --fallback none
unset STUB_AGENT_SLEEP
assert_eq "exit status" "0" "$RUN_RC"
assert_match "heartbeat parses Cursor tool_call" '\[DELEGATE\] fast \(cursor:auto\) [0-9]+s, 1 tool call, last: readToolCall src/app\.py' "$(run_log)"

it "passes --mode ask for scout and --mode plan for architect on cursor"
printf '%s\n' 'DELEGATE_ROLE_SCOUT=cursor:auto' 'DELEGATE_ROLE_ARCHITECT=cursor:auto' | write_user_config
run_delegate --role scout --fallback none
assert_eq "scout exit status" "0" "$RUN_RC"
assert_contains "scout passes --mode ask" "ask" "$(agent_argv)"
run_delegate --role architect --fallback none
assert_eq "architect exit status" "0" "$RUN_RC"
assert_contains "architect passes --mode plan" "plan" "$(agent_argv)"

it "passes --sandbox when DELEGATE_CURSOR_SANDBOX is configured and rejects invalid values"
printf '%s\n' 'DELEGATE_ROLE_FAST=cursor:auto' 'DELEGATE_CURSOR_SANDBOX=enabled' | write_user_config
run_delegate --role fast --fallback none
assert_eq "exit status" "0" "$RUN_RC"
assert_contains "sandbox flag passed" "--sandbox" "$(agent_argv)"
assert_contains "sandbox enabled" "enabled" "$(agent_argv)"
printf '%s\n' 'DELEGATE_ROLE_FAST=cursor:auto' 'DELEGATE_CURSOR_SANDBOX=strict' | write_user_config
run_delegate --role fast --fallback none
assert_eq "invalid sandbox rejected" "2" "$RUN_RC"
assert_eq "agent is never launched on invalid sandbox" "" "$(agent_argv)"

it "passes --auto-review to Cursor only when DELEGATE_CURSOR_AUTO_REVIEW is on"
printf '%s\n' 'DELEGATE_ROLE_FAST=cursor:auto' | write_user_config
run_delegate --role fast --fallback none
assert_eq "exit status" "0" "$RUN_RC"
assert_not_contains "auto-review stays off by default" "--auto-review" "$(agent_argv)"
printf '%s\n' 'DELEGATE_ROLE_FAST=cursor:auto' 'DELEGATE_CURSOR_AUTO_REVIEW=1' | write_user_config
run_delegate --role fast --fallback none
assert_eq "exit status with auto-review" "0" "$RUN_RC"
assert_contains "auto-review is passed through" "--auto-review" "$(agent_argv)"

it "falls back bidirectionally between Claude Code and Cursor auto on quota 429"
printf '%s\n' 'DELEGATE_ROLE_CODER=claude:sonnet' 'DELEGATE_ROLE_FAST=cursor:auto' 'DELEGATE_DEFAULT_FALLBACK=fast' | write_user_config
export STUB_CLAUDE_MODE=quota_429
run_delegate --role coder
unset STUB_CLAUDE_MODE
assert_eq "claude->cursor fallback exit" "0" "$RUN_RC"
assert_eq "cursor took over" "done by cursor" "$(json_field result "$OUT")"
export STUB_AGENT_MODE=quota_429
run_delegate --role fast --fallback coder
unset STUB_AGENT_MODE
assert_eq "cursor->claude fallback exit" "0" "$RUN_RC"
assert_eq "claude took over" "done by claude" "$(json_field result "$OUT")"

it "agy-cursor-deepseek profile: scout skips the same-channel heavy hop and falls back to claude fast with medium effort"
cp "${SKILL_DIR}/profiles/agy-cursor-deepseek.env" "$USER_CFG_FILE"
export STUB_AGENT_MODE=quota_429
run_delegate --role scout
unset STUB_AGENT_MODE
assert_eq "exit status" "0" "$RUN_RC"
assert_contains "claude took over" "done by claude" "$(json_field result "$OUT")"
assert_contains "the identical cursor:auto heavy hop is skipped" "Skipping 'heavy'" "$(run_log)"
assert_eq "fast's configured effort is used" "medium" "$(effort_value_passed_to_claude)"

it "agy-cursor-deepseek profile: coder falls back to Cursor auto heavy on quota 429"
cp "${SKILL_DIR}/profiles/agy-cursor-deepseek.env" "$USER_CFG_FILE"
export STUB_CLAUDE_MODE=quota_429
run_delegate --role coder
unset STUB_CLAUDE_MODE
assert_eq "exit status" "0" "$RUN_RC"
assert_contains "cursor heavy took over" "done by cursor" "$(json_field result "$OUT")"

it "rejects cursor immediately when the agent CLI is missing, even with preflight disabled"
# Hide every directory that provides an `agent` binary, but keep the claude/agy stubs reachable.
AGENTLESS_BIN="${FAKE_HOME}/bin-no-agent"
mkdir -p "$AGENTLESS_BIN"
ln -sf "${FAKE_HOME}/bin/claude" "${AGENTLESS_BIN}/claude"
ln -sf "${FAKE_HOME}/bin/agy" "${AGENTLESS_BIN}/agy"
AGENTLESS_PATH=""
IFS=':' read -r -a AGENTLESS_PARTS <<< "$PATH"
for AGENTLESS_PART in "${AGENTLESS_PARTS[@]}"; do
  [[ -x "${AGENTLESS_PART}/agent" ]] && continue
  AGENTLESS_PATH+="${AGENTLESS_PATH:+:}${AGENTLESS_PART}"
done
AGENTLESS_PATH="${AGENTLESS_BIN}:${AGENTLESS_PATH}"
printf '%s\n' 'DELEGATE_ROLE_FAST=cursor:auto' 'DELEGATE_PREFLIGHT_TIMEOUT=0' | write_user_config
only_proxy_env ""
RUN_ENV+=("PATH=${AGENTLESS_PATH}")
run_delegate --role fast --fallback coder
assert_eq "exit status" "0" "$RUN_RC"
assert_contains "claude fallback took over" "done by claude" "$(json_field result "$OUT")"
assert_eq "agent is never launched" "" "$(agent_argv)"
assert_contains "reason names the missing binary" "agent CLI not found in PATH" "$(run_log)"

it "refuses to start cursor when its loopback proxy is down, and recovers when the ensure command brings it back"
CURSOR_DEAD_PORT="$(free_port)"
CURSOR_ENSURE_PORT="$(free_port)"
printf '%s\n' 'DELEGATE_ROLE_FAST=cursor:auto' 'DELEGATE_PREFLIGHT_TIMEOUT=5' | write_user_config
only_proxy_env "http://127.0.0.1:${CURSOR_DEAD_PORT}"
run_delegate --role fast --fallback none
assert_eq "exit status" "1" "$RUN_RC"
assert_eq "agent is never launched" "" "$(agent_argv)"
assert_contains "reason names the dead proxy" "127.0.0.1:${CURSOR_DEAD_PORT}" "$(run_log)"
printf '%s\n' 'DELEGATE_ROLE_FAST=cursor:auto' 'DELEGATE_PREFLIGHT_TIMEOUT=5' \
  "DELEGATE_PROXY_ENSURE_CMD=python3 -I ${FAKE_HOME}/ensure_proxy.py ${CURSOR_ENSURE_PORT} ${LOGS}/cursor-ensure.pid" | write_user_config
[[ -n "${ENSURE_PID}" ]] && kill "${ENSURE_PID}" 2>/dev/null
only_proxy_env "http://127.0.0.1:${CURSOR_ENSURE_PORT}"
run_delegate --role fast --fallback none
assert_eq "exit status after proxy recovery" "0" "$RUN_RC"
assert_contains "agent starts after the proxy is back" "--model" "$(agent_argv)"
assert_file_exists "ensure command ran" "${LOGS}/cursor-ensure.pid"
[[ -s "${LOGS}/cursor-ensure.pid" ]] && ENSURE_PID="$(cat "${LOGS}/cursor-ensure.pid")"

it "injects the dispatch protocol into the Cursor prompt and keeps a dash-leading brief behind --"
DASH_BRIEF="${WORK}/dash-brief.md"
printf '%s\n' '---' '## 目标' 'leading dashes must stay a prompt' > "$DASH_BRIEF"
printf '%s\n' 'DELEGATE_ROLE_FAST=cursor:auto' | write_user_config
ORIG_BRIEF="$BRIEF"
BRIEF="$DASH_BRIEF"
run_delegate --role fast --fallback none
assert_eq "exit status" "0" "$RUN_RC"
assert_contains "the protocol leads the prompt" "-- Non-interactive dispatch protocol:" "$(cat "${LOGS}/agent.calls")"
assert_contains "the protocol forbids clarifying questions" "Never ask a clarifying question" "$(agent_argv)"
assert_contains "the dash-leading brief still reaches agent" "leading dashes must stay a prompt" "$(agent_argv)"
run_delegate --role fast --fallback none --no-dispatch-protocol
assert_eq "exit status without the protocol" "0" "$RUN_RC"
assert_not_contains "no protocol is injected" "Non-interactive dispatch protocol" "$(agent_argv)"
assert_contains "the dash brief sits behind -- as an argument" "-- ---" "$(cat "${LOGS}/agent.calls")"
only_proxy_env ""
RUN_ENV+=("DELEGATE_DISPATCH_PROTOCOL=0")
run_delegate --role fast --fallback none
assert_not_contains "the env switch also suppresses the protocol" "Non-interactive dispatch protocol" "$(agent_argv)"
assert_contains "the dash brief stays behind -- with the env switch" "-- ---" "$(cat "${LOGS}/agent.calls")"
BRIEF="$ORIG_BRIEF"

it "keeps the login failure reason and falls back to Claude Code when Cursor is not logged in"
printf '%s\n' 'DELEGATE_ROLE_FAST=cursor:auto' | write_user_config
export STUB_AGENT_MODE=stdout_error
run_delegate --role fast --fallback coder
assert_eq "fallback exit status" "0" "$RUN_RC"
assert_contains "claude took over" "done by claude" "$(json_field result "$OUT")"
assert_contains "the saved cursor output keeps the login reason" "Not logged in" "$(cat "${WORK}/out.failed-fast.json")"
assert_contains "the log records why it fell back" "Not logged in" "$(run_log)"
run_delegate --role fast --fallback none
assert_eq "no-fallback exit status" "1" "$RUN_RC"
assert_contains "the failure report keeps the login reason" "Not logged in" "$(report attempts 0 reason)"
unset STUB_AGENT_MODE

it "extracts a Cursor error event when no result event arrives and falls back to Claude Code"
printf '%s\n' 'DELEGATE_ROLE_FAST=cursor:auto' | write_user_config
export STUB_AGENT_MODE=error_event
run_delegate --role fast --fallback coder
assert_eq "fallback exit status" "0" "$RUN_RC"
assert_contains "claude took over" "done by claude" "$(json_field result "$OUT")"
assert_contains "the saved cursor output holds the error event" '"type": "error"' "$(cat "${WORK}/out.failed-fast.json")"
assert_contains "the saved event carries the API error" "503 service unavailable" "$(cat "${WORK}/out.failed-fast.json")"
run_delegate --role fast --fallback none
assert_eq "no-fallback exit status" "1" "$RUN_RC"
assert_contains "the report reason comes from the error event" "503 service unavailable" "$(report attempts 0 reason)"
unset STUB_AGENT_MODE

echo "codex harness (exec --json, sandboxes, effort, resume)"

codex_flag_value() { # <flag> -> the argument following <flag> in the last codex call
  grep -A1 -x -- "$1" "${LOGS}/codex.argv" 2>/dev/null | tail -n 1
}

it "runs codex and normalizes its JSONL into the result contract"
printf '%s\n' 'DELEGATE_ROLE_FAST=codex:gpt-6.3-astra' | write_user_config
run_delegate --role fast --fallback none
assert_eq "exit status" "0" "$RUN_RC"
assert_eq "model passed to codex" "gpt-6.3-astra" "$(codex_flag_value -m)"
assert_eq "workdir passed with -C" "$WORK" "$(codex_flag_value -C)"
assert_contains "streams JSONL" "--json" "$(codex_argv)"
assert_contains "runs outside a git checkout too" "--skip-git-repo-check" "$(codex_argv)"
assert_contains "default effort travels as config" 'model_reasoning_effort="high"' "$(codex_argv)"
assert_contains "no approval prompt in headless mode" 'approval_policy="never"' "$(codex_argv)"
assert_contains "a one-off run is ephemeral" "--ephemeral" "$(codex_argv)"
assert_eq "the final answer is the result" "done by codex" "$(json_field result "$OUT")"
assert_eq "the thread id becomes the session id" "codex-thread-1" "$(json_field session_id "$OUT")"
assert_contains "normalized as a success" '"is_error": false' "$(cat "$OUT")"
assert_contains "token usage is carried through" '"usage":' "$(cat "$OUT")"
assert_contains "events stay beside the output" '"type":"item.started"' "$(cat "${OUT}.events.jsonl")"
assert_contains "the brief reaches codex on stdin" "do the thing" "$(cat "${LOGS}/codex.stdin")"

it "reports item.started events as codex progress on the heartbeat"
printf '%s\n' 'DELEGATE_ROLE_FAST=codex:gpt-6.3-astra' 'DELEGATE_HEARTBEAT_INTERVAL=1' | write_user_config
export STUB_CODEX_SLEEP=3
run_delegate --role fast --fallback none
unset STUB_CODEX_SLEEP
assert_eq "exit status" "0" "$RUN_RC"
assert_match "the heartbeat parses codex item.started" '\[DELEGATE\] fast \(codex:gpt-6\.3-astra\) [0-9]+s, 1 tool call, last: command_execution ls -la' "$(run_log)"

it "picks a read-only sandbox for the read-only roles and workspace-write for the rest"
printf '%s\n' \
  'DELEGATE_ROLE_SCOUT=codex:gpt-6.3-astra' \
  'DELEGATE_ROLE_FAST=codex:gpt-6.3-astra' \
  'DELEGATE_ROLE_CODER=codex:gpt-6.3-astra' \
  'DELEGATE_ROLE_HEAVY=codex:gpt-6.3-astra' \
  'DELEGATE_ROLE_ARCHITECT=codex:gpt-6.3-astra' | write_user_config
for role in scout architect; do
  run_delegate --role "$role" --fallback none
  assert_eq "sandbox for $role" "read-only" "$(codex_flag_value -s)"
done
for role in fast coder heavy; do
  run_delegate --role "$role" --fallback none
  assert_eq "sandbox for $role" "workspace-write" "$(codex_flag_value -s)"
done

it "honors an explicit DELEGATE_CODEX_SANDBOX override and rejects unsafe values"
printf '%s\n' 'DELEGATE_ROLE_HEAVY=codex:gpt-6.3-astra' 'DELEGATE_CODEX_SANDBOX=read-only' | write_user_config
run_delegate --role heavy --fallback none
assert_eq "exit status with the override" "0" "$RUN_RC"
assert_eq "explicit sandbox wins" "read-only" "$(codex_flag_value -s)"
printf '%s\n' 'DELEGATE_ROLE_HEAVY=codex:gpt-6.3-astra' 'DELEGATE_CODEX_SANDBOX=danger-full-access' | write_user_config
run_delegate --role heavy --fallback none
assert_eq "danger-full-access is rejected" "2" "$RUN_RC"
assert_eq "codex is never launched" "" "$(codex_argv)"
assert_contains "the error names the setting" "invalid DELEGATE_CODEX_SANDBOX" "$(run_log)"

it "passes the role and command-line effort through model_reasoning_effort"
printf '%s\n' 'DELEGATE_ROLE_CODER=codex:gpt-6.3-astra' 'DELEGATE_ROLE_CODER_EFFORT=xhigh' | write_user_config
run_delegate --role coder --fallback none
assert_contains "the role effort reaches codex" 'model_reasoning_effort="xhigh"' "$(codex_argv)"
run_delegate --role coder --fallback none --effort medium
assert_contains "the command-line effort wins" 'model_reasoning_effort="medium"' "$(codex_argv)"

it "passes --ignore-user-config only when the switch is on"
printf '%s\n' 'DELEGATE_ROLE_FAST=codex:gpt-6.3-astra' | write_user_config
run_delegate --role fast --fallback none
assert_eq "no --ignore-user-config by default" "" "$(grep -x -- '--ignore-user-config' "${LOGS}/codex.argv" 2>/dev/null)"
printf '%s\n' 'DELEGATE_ROLE_FAST=codex:gpt-6.3-astra' 'DELEGATE_CODEX_IGNORE_USER_CONFIG=1' | write_user_config
run_delegate --role fast --fallback none
assert_contains "the switch skips the heavy user config" "--ignore-user-config" "$(codex_argv)"
printf '%s\n' 'DELEGATE_ROLE_FAST=codex:gpt-6.3-astra' 'DELEGATE_CODEX_IGNORE_USER_CONFIG=0' | write_user_config
run_delegate --role fast --fallback none
assert_eq "0 keeps the user config" "" "$(grep -x -- '--ignore-user-config' "${LOGS}/codex.argv" 2>/dev/null)"

it "keeps the session only with --keep-session and resumes without -C, -s or --ephemeral"
printf '%s\n' 'DELEGATE_ROLE_FAST=codex:gpt-6.3-astra' | write_user_config
run_delegate --role fast --fallback none --keep-session
assert_eq "exit status" "0" "$RUN_RC"
assert_eq "no --ephemeral when the session is kept" "" "$(grep -x -- '--ephemeral' "${LOGS}/codex.argv" 2>/dev/null)"
run_delegate --role fast --fallback none --resume codex-sess-9
assert_eq "resume exit status" "0" "$RUN_RC"
assert_eq "the exec subcommand is used" "exec" "$(sed -n '1p' "${LOGS}/codex.argv")"
assert_eq "then the resume verb" "resume" "$(sed -n '2p' "${LOGS}/codex.argv")"
assert_contains "the session id is passed" "codex-sess-9" "$(codex_argv)"
assert_contains "the sandbox travels through -c" 'sandbox_mode="workspace-write"' "$(codex_argv)"
assert_contains "the effort still travels through -c" 'model_reasoning_effort="high"' "$(codex_argv)"
assert_eq "resume rejects -s" "" "$(grep -x -- '-s' "${LOGS}/codex.argv" 2>/dev/null)"
assert_eq "resume rejects -C" "" "$(grep -x -- '-C' "${LOGS}/codex.argv" 2>/dev/null)"
assert_eq "resume rejects --ephemeral" "" "$(grep -x -- '--ephemeral' "${LOGS}/codex.argv" 2>/dev/null)"
assert_contains "the prompt still arrives on stdin" "do the thing" "$(cat "${LOGS}/codex.stdin")"

it "injects the dispatch protocol into the codex prompt by default and omits it on request"
printf '%s\n' 'DELEGATE_ROLE_FAST=codex:gpt-6.3-astra' | write_user_config
run_delegate --role fast --fallback none
assert_contains "the protocol leads the prompt" "Non-interactive dispatch protocol" "$(cat "${LOGS}/codex.stdin")"
run_delegate --role fast --fallback none --no-dispatch-protocol
assert_not_contains "no protocol with the flag" "Non-interactive dispatch protocol" "$(cat "${LOGS}/codex.stdin")"

it "rejects codex immediately when the binary is missing, even with preflight disabled"
CODEXLESS_BIN="${FAKE_HOME}/bin-no-codex"
mkdir -p "$CODEXLESS_BIN"
ln -sf "${FAKE_HOME}/bin/claude" "${CODEXLESS_BIN}/claude"
ln -sf "${FAKE_HOME}/bin/agy" "${CODEXLESS_BIN}/agy"
ln -sf "${FAKE_HOME}/bin/agent" "${CODEXLESS_BIN}/agent"
CODEXLESS_PATH=""
IFS=':' read -r -a CODEXLESS_PARTS <<< "$PATH"
for CODEXLESS_PART in "${CODEXLESS_PARTS[@]}"; do
  [[ -x "${CODEXLESS_PART}/codex" ]] && continue
  CODEXLESS_PATH+="${CODEXLESS_PATH:+:}${CODEXLESS_PART}"
done
CODEXLESS_PATH="${CODEXLESS_BIN}:${CODEXLESS_PATH}"
printf '%s\n' 'DELEGATE_ROLE_FAST=codex:gpt-6.3-astra' 'DELEGATE_PREFLIGHT_TIMEOUT=0' | write_user_config
only_proxy_env ""
RUN_ENV+=("PATH=${CODEXLESS_PATH}")
run_delegate --role fast --fallback coder
assert_eq "exit status" "0" "$RUN_RC"
assert_contains "claude fallback took over" "done by claude" "$(json_field result "$OUT")"
assert_eq "codex is never launched" "" "$(codex_argv)"
assert_contains "reason names the missing binary" "codex CLI not found in PATH" "$(run_log)"

it "refuses to start codex when its loopback proxy is down and falls back"
CODEX_DEAD_PORT="$(free_port)"
printf '%s\n' 'DELEGATE_ROLE_FAST=codex:gpt-6.3-astra' 'DELEGATE_PREFLIGHT_TIMEOUT=5' | write_user_config
only_proxy_env "http://127.0.0.1:${CODEX_DEAD_PORT}"
run_delegate --role fast --fallback coder
assert_eq "fallback exit status" "0" "$RUN_RC"
assert_contains "claude took over" "done by claude" "$(json_field result "$OUT")"
assert_eq "codex is never launched" "" "$(codex_argv)"
assert_contains "reason names the dead proxy" "127.0.0.1:${CODEX_DEAD_PORT}" "$(run_log)"

it "falls back to Claude Code on quota, auth and unsupported-model turn failures"
printf '%s\n' 'DELEGATE_ROLE_FAST=codex:gpt-6.3-astra' | write_user_config
for mode in quota_429 auth_error model_unsupported; do
  export STUB_CODEX_MODE="$mode"
  run_delegate --role fast --fallback coder
  unset STUB_CODEX_MODE
  assert_eq "exit status on $mode" "0" "$RUN_RC"
  assert_contains "claude took over on $mode" "done by claude" "$(json_field result "$OUT")"
done
export STUB_CODEX_MODE=quota_429
run_delegate --role fast --fallback none
unset STUB_CODEX_MODE
assert_eq "no-fallback exit status" "1" "$RUN_RC"
assert_contains "the report keeps the quota reason" "usage limit reached" "$(report attempts 0 reason)"

it "treats a nested error item as a warning when the turn completes"
printf '%s\n' 'DELEGATE_ROLE_FAST=codex:gpt-6.3-astra' | write_user_config
export STUB_CODEX_MODE=warning_then_ok
run_delegate --role fast --fallback none
unset STUB_CODEX_MODE
assert_eq "exit status" "0" "$RUN_RC"
assert_eq "the completed turn is a success" "done by codex" "$(json_field result "$OUT")"
assert_contains "normalized as a success" '"is_error": false' "$(cat "$OUT")"

it "extracts a top-level codex error event and falls back"
printf '%s\n' 'DELEGATE_ROLE_FAST=codex:gpt-6.3-astra' | write_user_config
export STUB_CODEX_MODE=error_event
run_delegate --role fast --fallback coder
unset STUB_CODEX_MODE
assert_eq "fallback exit status" "0" "$RUN_RC"
assert_contains "claude took over" "done by claude" "$(json_field result "$OUT")"
assert_contains "the saved codex output carries the error" "503 service unavailable" "$(cat "${WORK}/out.failed-fast.json")"

it "reports a non-JSON codex crash and stops without fallback"
printf '%s\n' 'DELEGATE_ROLE_FAST=codex:gpt-6.3-astra' | write_user_config
export STUB_CODEX_MODE=non_json
run_delegate --role fast --fallback coder
unset STUB_CODEX_MODE
assert_eq "exit status" "1" "$RUN_RC"
assert_eq "claude fallback is never launched" "0" "$(call_count claude)"
assert_contains "the report names the crash" "failed to parse codex config" "$(report attempts 0 reason)"

it "agy-codex-deepseek profile: architect skips the same-channel heavy hop and falls back to claude fast with medium effort"
cp "${SKILL_DIR}/profiles/agy-codex-deepseek.env" "$USER_CFG_FILE"
export STUB_CODEX_MODE=quota_429
run_delegate --role architect
unset STUB_CODEX_MODE
assert_eq "exit status" "0" "$RUN_RC"
assert_contains "claude took over" "done by claude" "$(json_field result "$OUT")"
assert_contains "the identical codex heavy hop is skipped" "Skipping 'heavy'" "$(run_log)"
assert_eq "fast's configured effort is used" "medium" "$(effort_value_passed_to_claude)"

it "agy-codex-deepseek profile: coder falls back to codex heavy on quota 429"
cp "${SKILL_DIR}/profiles/agy-codex-deepseek.env" "$USER_CFG_FILE"
export STUB_CLAUDE_MODE=quota_429
run_delegate --role coder
unset STUB_CLAUDE_MODE
assert_eq "exit status" "0" "$RUN_RC"
assert_contains "codex heavy took over" "done by codex" "$(json_field result "$OUT")"

it "runs codex inside --worktree and records worktree_path"
printf '%s\n' 'DELEGATE_ROLE_CODER=codex:gpt-6.3-astra' | write_user_config
LANE_CODEX="lane-codex-$RANDOM"
WT_CODEX="${WT_BASE}/${LANE_CODEX}"
run_delegate --role coder --fallback none --worktree --worktree-name "$LANE_CODEX"
assert_eq "exit status" "0" "$RUN_RC"
assert_eq "worktree_path lands in the output JSON" "$WT_CODEX" "$(json_field worktree_path "$OUT")"
assert_eq "codex runs with -C pointing at the worktree" "$WT_CODEX" "$(codex_flag_value -C)"
git -C "$WORK" worktree remove --force "$WT_CODEX" >/dev/null 2>&1 || true

finish
