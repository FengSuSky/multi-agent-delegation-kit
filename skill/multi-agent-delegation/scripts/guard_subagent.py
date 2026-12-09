#!/usr/bin/env python3
"""AGY hook: keep the primary model orchestrating and take friction out of delegation.

PreToolUse, invoke_subagent
  A subagent that would run on the primary model (Model "inherit" or empty, the default) follows
  DELEGATE_INHERIT_SUBAGENT from the kit's layered config:
    rewrite  run it on a lighter native tier instead (DELEGATE_INHERIT_REWRITE_MODEL, default "flash")
    deny     block it and point the agent at run_delegate.sh --role coder
    allow    pass it through
  Under deny a worker (TypeName "self" or empty) is blocked on every tier, light ones included: a
  session that was told to pass Model="flash" does so for its coding tasks as well. Only the
  read-only "research" agent stays available natively, and only on a light tier.
  A prompt containing "[allow-inherit]" always passes through untouched.

PreToolUse, run_command
  With DELEGATE_AUTO_ALLOW_DELEGATE=1, a canonical run_delegate.sh invocation whose paths stay
  inside the workspace is allowed outside the sandbox, so delegating never waits on a prompt.
  A canonical read-only load_config.sh query (--show / --json / --list-profiles, optionally
  --dir inside the workspace) gets the same treatment: the guard itself runs it for settings.

  Under DELEGATE_GUARD_MAIN_SESSION=deny (the default), a non-delegation command that manually
  creates a worktree (git worktree add) or runs a bare full test/eval/bench suite is denied. The
  command is cut at shell control operators and each segment is judged separately, so a chained or
  env-prefixed `npm test` is caught while targeted runners (pytest tests/test_x.py, go test ./pkg/x,
  node --test ...) stay allowed. `# [allow-direct]` or DELEGATE_ALLOW_DIRECT=1 waves it through.

PreInvocation
  Reads the session transcript and injects one system message per conversation when the session has
  directly read DELEGATE_GUARD_READ_THRESHOLD files without delegating, or when the context has
  grown past a DELEGATE_GUARD_TOKEN_TIERS tier. Debounced per conversationId in the artifact
  scratch dir; a delegate / invoke_subagent step resets the read streak.

Anything unexpected on PreToolUse answers "ask", which is AGY's own permission flow: a failing
hook makes the tool call fail, and this hook must never widen permissions by accident. PreInvocation
fails open instead: a broken transcript or hook answers {} so the turn is never blocked.
"""
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys

SCRIPTS_DIR = Path(__file__).resolve().parent
LOADER = SCRIPTS_DIR / "load_config.sh"
DELEGATE_SCRIPT = SCRIPTS_DIR / "run_delegate.sh"
ESCAPE_HATCH = "[allow-inherit]"
NATIVE_TIERS = ("flash", "flash_lite")
# Agents that take a Model argument. The built-in specialists (browser, DeepCoder, ...) are left alone.
MODELLED_AGENTS = ("", "self", "research")
# Modelled agents that work on the workspace and can change it; "research" only reads.
WORKER_AGENTS = ("", "self")
VALUE_OPTIONS = {
    "--role", "--preset", "--dir", "--brief", "--out",
    "--effort", "--max-budget", "--timeout", "--resume", "--session-id",
    "--fallback", "--progress", "--worktree-name",
}
FLAG_OPTIONS = {
    "--keep-session", "--resolve-only", "--no-skills", "--strict-mcp", "--worktree",
    "--skip-worktree-setup",
}
# A worktree lane name becomes one directory under the temp worktree root, so it must stay a
# single safe segment: no separators, no `.`/`..`, no leading dash, no odd characters. This is
# the same rule run_delegate.sh enforces before creating the lane.
WORKTREE_NAME_RE = re.compile(r"[A-Za-z0-9._][A-Za-z0-9._-]*")
ROLE_VALUES = {
    "scout", "fast", "coder", "heavy", "architect",
    "hydrogen-low", "hydrogen", "glm", "glm-opus", "sonnet-agy", "sonnet-cursor", "opus-plan",
}
# Any of these lets a command line stop being "one script with plain arguments".
SHELL_SYNTAX = set(";&|<>`$(){}*?[]\\\"'\n\r\t")
# load_config.sh flags that only ever read; every other flag writes or initializes config.
LOADER_READ_ONLY_FLAGS = {"--show", "--json", "--list-profiles"}

# PreInvocation defaults, used when the config loader cannot run at all.
DEFAULT_READ_THRESHOLD = 4
DEFAULT_TOKEN_TIERS = "120000,200000"
GUARD_STATE_FILE = ".delegation_guard_state.json"

PACKAGE_MANAGERS = {"npm", "pnpm", "yarn", "bun"}
# Package-manager options that take a separate value, so `--prefix ./web test` is not read as
# `--prefix` plus a script named `./web`.
PACKAGE_VALUE_OPTIONS = {
    "--prefix", "--cwd", "-C", "--dir", "--filter", "-F", "--workspace", "-w",
}
FULL_SCRIPT_PREFIXES = ("test", "eval", "bench")
# git options that take a separate value, skipped before looking for the `worktree` subcommand.
GIT_GLOBAL_VALUE_OPTIONS = {
    "-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path",
    "--super-prefix", "--config-env",
}
ENV_ASSIGN_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")


def ask():
    return {"decision": "ask"}


def deny_reason():
    return (
        "已由 multi-agent-delegation 守卫拦截（DELEGATE_INHERIT_SUBAGENT=deny）：deny 策略下不让任何子代理跑在主模型上，"
        "也不让 self 子代理充当写码工人，以免消耗主订阅额度。\n"
        "请按任务类型改用对应通道：\n"
        "1) 纯只读检索/代码地图/日志与大快照摘要（scout）：仍用 invoke_subagent，但显式传 TypeName='research'，"
        "Model 用 'flash' 或 'flash_lite'（禁止用来跑需本地端口或家目录配置的测试套件）。\n"
        "2) 统一 Act 执行（coder：编码实现、补测试、全量测试/评测跑批、常规 Git 整理收尾）：改走 multi-agent-delegation，"
        "用 `bash ~/.agents/skills/multi-agent-delegation/scripts/run_delegate.sh --role coder ...`，无需重新阅读 SKILL.md。"
        "数行以内的单点改动由主会话直接完成。\n"
        "3) 全量测试/构建/评测等大输出：统一写进 coder 简报由 coder 通道执行并只回传 5–10 行结构化摘要，"
        "不要在主会话裸跑，也不要派只读 research 子代理执行。\n"
        "4) 仅当用户明确要求使用原生子代理或主模型时，在 Prompt 中加 `[allow-inherit]` 放行。\n"
        "切换本策略：修改 ~/.config/multi-agent-delegation/config.env 的 DELEGATE_INHERIT_SUBAGENT（rewrite | deny | allow）。"
    )


def worktree_deny_reason():
    return (
        "已由 multi-agent-delegation 守卫拦截（DELEGATE_GUARD_MAIN_SESSION=deny）：主会话不要手动 `git worktree add` 建走道。\n"
        "并行走道请改走 coder 通道：`delegate --role coder --worktree [--worktree-name <lane>] --brief <brief.md> --out <out.json>`，"
        "由 coder 在独立 worktree 中实现并自测。\n"
        "确需主会话直接执行时，在命令里加 `# [allow-direct]`（或前缀 `DELEGATE_ALLOW_DIRECT=1`）放行。\n"
        "切换本策略：修改 ~/.config/multi-agent-delegation/config.env 的 DELEGATE_GUARD_MAIN_SESSION（deny | off）。"
    )


def full_test_deny_reason():
    return (
        "已由 multi-agent-delegation 守卫拦截（DELEGATE_GUARD_MAIN_SESSION=deny）：主会话不要裸跑全量测试 / 评测 / 基准。\n"
        "请写简报改走 coder 通道：`delegate --role coder --brief <brief.md> --out <out.json>`，只回传 5–10 行结构化摘要；"
        "需要只读定位时用 `delegate --role scout`。\n"
        "确需主会话直接执行时，在命令里加 `# [allow-direct]`（或前缀 `DELEGATE_ALLOW_DIRECT=1`）放行。\n"
        "切换本策略：修改 ~/.config/multi-agent-delegation/config.env 的 DELEGATE_GUARD_MAIN_SESSION（deny | off）。"
    )


def load_settings(cwd):
    """The kit's layered config for this directory, or an empty dict when the loader cannot run."""
    try:
        result = subprocess.run(
            ["bash", str(LOADER), "--json", "--dir", cwd or "."],
            capture_output=True, text=True, timeout=3, check=True,
        )
        values = json.loads(result.stdout).get("values")
    except (OSError, ValueError, AttributeError, subprocess.SubprocessError):
        return {}
    return values if isinstance(values, dict) else {}


def decide_single_subagent(spec, policy, tier):
    type_name = str(spec.get("TypeName") or "").strip().lower()
    model = str(spec.get("Model") or "").strip().lower()
    if ESCAPE_HATCH in str(spec.get("Prompt") or ""):
        return "allow", None
    if type_name not in MODELLED_AGENTS:
        return "allow", None

    if policy == "deny":
        # Keyed on the model alone this missed workers pointed at a light tier, so the agent
        # type counts as well: only a read-only researcher on a light tier stays native.
        if type_name in WORKER_AGENTS or model not in NATIVE_TIERS:
            return "deny", None
        return "allow", None
    if model not in ("", "inherit"):
        return "allow", None
    if policy == "allow":
        return "allow", None
    return "rewrite", tier


def decide_subagent(args, settings):
    policy = str(settings.get("DELEGATE_INHERIT_SUBAGENT") or "rewrite").strip().lower()
    tier = str(settings.get("DELEGATE_INHERIT_REWRITE_MODEL") or "flash").strip().lower()
    if tier not in NATIVE_TIERS:
        tier = "flash"

    subagents = args.get("Subagents")
    if isinstance(subagents, list):
        rewritten = []
        changed = False
        for item in subagents:
            if not isinstance(item, dict):
                return ask()
            action, new_model = decide_single_subagent(item, policy, tier)
            if action == "deny":
                return {"decision": "deny", "reason": deny_reason()}
            if action == "rewrite":
                updated = dict(item)
                updated["Model"] = new_model
                rewritten.append(updated)
                changed = True
            else:
                rewritten.append(item)
        if changed:
            return {"decision": "allow", "overwrite": {"Subagents": rewritten}}
        return {"decision": "allow"}

    action, new_model = decide_single_subagent(args, policy, tier)
    if action == "deny":
        return {"decision": "deny", "reason": deny_reason()}
    if action == "rewrite":
        return {"decision": "allow", "overwrite": {"Model": new_model}}
    return {"decision": "allow"}


def resolved_path(text, base, home):
    """Absolute, symlink-resolved form of a path as the agent sees it, or None when it cannot be told.

    The hook runs in its own directory, so a relative path must be anchored on the agent's
    working directory explicitly instead of being resolved against the hook's.
    """
    if text.startswith("~"):
        text = str(home) + text[1:]
    candidate = Path(text)
    if not candidate.is_absolute():
        if not base or not Path(base).is_absolute():
            return None
        candidate = Path(base) / candidate
    return candidate.resolve()


def accepted_script_paths(script_path, home):
    paths = {str(script_path)}
    home_prefix = str(home) + os.sep
    if str(script_path).startswith(home_prefix):
        # AGY agents usually write the script path with a tilde.
        paths.add("~/" + script_path.relative_to(home).as_posix())
    return paths


def accepted_delegate_paths(home):
    """The three spellings of the short command install.sh links into ~/.local/bin."""
    return {"delegate", "~/.local/bin/delegate", str(home / ".local" / "bin" / "delegate")}


def entry_option_index(tokens, home):
    """Index of the first option for a recognized delegation entry, otherwise None."""
    if (
        len(tokens) >= 2
        and tokens[0] in ("bash", "/bin/bash")
        and tokens[1] in accepted_script_paths(DELEGATE_SCRIPT, home)
    ):
        return 2
    if tokens and tokens[0] in accepted_delegate_paths(home):
        return 1
    return None


def is_delegate_alias_command(command, home):
    """True when the command starts with one of the short `delegate` entry spellings."""
    if any(char in SHELL_SYNTAX for char in command):
        return False
    try:
        tokens = shlex.split(command)
    except ValueError:
        return False
    return bool(tokens) and tokens[0] in accepted_delegate_paths(home)


def is_delegation_command(command, home):
    """True for the long `run_delegate.sh` form and the short `delegate` aliases."""
    return "run_delegate.sh" in command or is_delegate_alias_command(command, home)


def is_canonical_delegation(command, settings, cwd, workspace_paths, home, artifact_dir=None):
    """The command's options when it is exactly `bash <run_delegate.sh>` or a `delegate` short
    command with known flags and in-workspace paths, otherwise None.

    A custom --test-cmd is not among the known flags on purpose: it is what grants the delegated
    Claude Code its shell permissions, so only the configured command may ever be used unattended.

    Briefs and output reports may also live under AGY's per-conversation artifact scratch dir, which
    keeps them out of `git status` and out of the permission prompt for writing outside the
    workspace. An explicit --dir stays restricted to the workspace; when it is omitted the script
    runs in the agent's cwd, which must then be inside the workspace as well.
    """
    if any(char in SHELL_SYNTAX for char in command):
        return None
    try:
        tokens = shlex.split(command)
    except ValueError:
        return None
    index = entry_option_index(tokens, home)
    if index is None:
        return None

    options = {}
    while index < len(tokens):
        flag = tokens[index]
        if flag in FLAG_OPTIONS:
            if flag in options:
                return None
            options[flag] = True
            index += 1
        elif flag in VALUE_OPTIONS and index + 1 < len(tokens) and flag not in options:
            options[flag] = tokens[index + 1]
            index += 2
        else:
            return None

    if "--worktree-name" in options:
        name = options["--worktree-name"]
        if "--worktree" not in options or name in (".", "..") or not WORKTREE_NAME_RE.fullmatch(name):
            return None

    dir_roots = workspace_roots(settings, cwd, workspace_paths, home)
    io_roots = dir_roots + artifact_scratch_roots(artifact_dir, home)
    # cwd is always one of dir_roots, so the no --dir case has to be checked against the declared
    # workspace paths (plus scratch) alone: the agent's cwd may itself be outside them.
    declared_roots = workspace_roots(settings, None, workspace_paths, home, include_cwd=False)

    def inside_roots(text, roots):
        candidate = resolved_path(text, cwd, home)
        return candidate is not None and any(candidate == root or root in candidate.parents for root in roots)

    # A progress query reads two files next to the output path and nothing else, so on its own it
    # needs no role; mixed with a delegation it stops being a form that can be told apart.
    if "--progress" in options:
        return options if set(options) == {"--progress"} and inside_roots(options["--progress"], io_roots) else None

    if ("--role" in options) == ("--preset" in options):
        return None
    if (options.get("--role") or options.get("--preset")) not in ROLE_VALUES:
        return None
    if "--dir" in options:
        if not inside_roots(options["--dir"], dir_roots):
            return None
    elif not cwd or not inside_roots(".", declared_roots):
        return None
    for flag in ("--brief", "--out"):
        if flag in options and not inside_roots(options[flag], io_roots):
            return None
    return options


def artifact_scratch_roots(artifact_dir, home):
    """AGY's scratch dir for this conversation, where briefs and reports can be written without a
    workspace escape. Empty when the payload carries no usable artifact directory."""
    if not artifact_dir:
        return []
    resolved = resolved_path(artifact_dir, None, home)
    if resolved is None:
        return []
    return [(resolved / "scratch").resolve()]


def workspace_roots(settings, cwd, workspace_paths, home, include_cwd=True):
    roots = []
    candidates = list(workspace_paths)
    if include_cwd:
        candidates.append(cwd)
    for path in candidates:
        resolved = resolved_path(path, None, home)
        if resolved is not None:
            roots.append(resolved)
    scratch = str(settings.get("DELEGATE_SCRATCH_DIR") or "").strip()
    if scratch:
        resolved = resolved_path(scratch, cwd, home)
        if resolved is not None:
            roots.append(resolved)
    return roots


def is_canonical_config_read(command, settings, cwd, workspace_paths, home):
    """The command's action flags when it is exactly `bash <load_config.sh>` asking only for
    read-only output (--show / --json / --list-profiles, at least one, no repeats) with an
    optional non-repeated --dir inside the workspace or scratch dir, otherwise None."""
    if any(char in SHELL_SYNTAX for char in command):
        return None
    try:
        tokens = shlex.split(command)
    except ValueError:
        return None
    if len(tokens) < 2 or tokens[0] not in ("bash", "/bin/bash"):
        return None
    if tokens[1] not in accepted_script_paths(LOADER, home):
        return None

    actions = set()
    workdir = None
    index = 2
    while index < len(tokens):
        flag = tokens[index]
        if flag in LOADER_READ_ONLY_FLAGS and flag not in actions:
            actions.add(flag)
            index += 1
        elif flag == "--dir" and workdir is None and index + 1 < len(tokens):
            workdir = tokens[index + 1]
            index += 2
        else:
            return None
    if not actions:
        return None
    if workdir is not None:
        roots = workspace_roots(settings, cwd, workspace_paths, home)
        candidate = resolved_path(workdir, cwd, home)
        if candidate is None or not any(candidate == root or root in candidate.parents for root in roots):
            return None
    return actions


def split_shell_segments(command):
    """Cut a command line at unquoted shell control operators (&&, ||, ;, |, newlines).

    Quotes and backslash escapes are honored so `echo "a && npm test"` stays one segment; the
    remaining text of each segment is handed to shlex for word splitting.
    """
    segments = []
    buffer = []
    quote = None
    index = 0
    while index < len(command):
        char = command[index]
        if quote:
            buffer.append(char)
            if char == "\\" and quote == '"' and index + 1 < len(command):
                buffer.append(command[index + 1])
                index += 2
                continue
            if char == quote:
                quote = None
            index += 1
            continue
        if char in ("'", '"'):
            quote = char
            buffer.append(char)
            index += 1
            continue
        if char == "\\" and index + 1 < len(command):
            buffer.append(char)
            buffer.append(command[index + 1])
            index += 2
            continue
        if char in ";&|\n":
            segments.append("".join(buffer))
            buffer = []
            index += 1
            while index < len(command) and command[index] in "&|":
                index += 1
            continue
        buffer.append(char)
        index += 1
    segments.append("".join(buffer))
    return [segment.strip() for segment in segments if segment.strip()]


def strip_env_assignments(tokens):
    """Drop leading `VAR=value` words, so `FOO=1 npm test` is judged as `npm test`."""
    index = 0
    while index < len(tokens) and ENV_ASSIGN_RE.match(tokens[index]):
        index += 1
    return tokens[index:]


def skip_options(tokens, value_options):
    index = 0
    while index < len(tokens) and tokens[index].startswith("-"):
        index += 2 if tokens[index] in value_options and index + 1 < len(tokens) else 1
    return index


def is_manual_worktree_add(tokens):
    if not tokens or tokens[0] != "git":
        return False
    index = 1 + skip_options(tokens[1:], GIT_GLOBAL_VALUE_OPTIONS)
    return index + 1 < len(tokens) and tokens[index] == "worktree" and tokens[index + 1] == "add"


def is_full_package_test(tokens):
    if not tokens or tokens[0] not in PACKAGE_MANAGERS:
        return False
    index = 1 + skip_options(tokens[1:], PACKAGE_VALUE_OPTIONS)
    if index >= len(tokens):
        return False
    subcommand = tokens[index]
    if subcommand in ("test", "t"):
        return True
    if subcommand in ("run", "run-script"):
        index += 1
        while index < len(tokens) and tokens[index].startswith("-"):
            index += 1
        return index < len(tokens) and tokens[index].startswith(FULL_SCRIPT_PREFIXES)
    return False


def is_pytest_run(tokens):
    if not tokens:
        return False
    if tokens[0] == "pytest":
        arguments = tokens[1:]
    elif tokens[0] in ("python", "python3") and tokens[1:3] == ["-m", "pytest"]:
        arguments = tokens[3:]
    elif tokens[0] == "uv" and tokens[1:3] == ["run", "pytest"]:
        arguments = tokens[3:]
    else:
        return False
    # A .py target is a targeted run (pytest tests/test_foo.py) and stays allowed.
    return not any(".py" in argument for argument in arguments)


def is_full_go_test(tokens):
    if len(tokens) < 2 or tokens[0] != "go" or tokens[1] != "test":
        return False
    return any(token == "all" or "..." in token for token in tokens[2:])


def is_full_cargo_test(tokens):
    return len(tokens) >= 2 and tokens[0] == "cargo" and tokens[1] == "test" and "--test" not in tokens


def is_full_test_command(tokens):
    return (
        is_full_package_test(tokens)
        or is_pytest_run(tokens)
        or is_full_go_test(tokens)
        or is_full_cargo_test(tokens)
    )


def decide_main_session_command(command):
    """Deny a non-delegation main-session command that builds a worktree or runs a full suite.

    Returns None when no segment is guarded, so the caller falls through to AGY's permission flow.
    """
    if "[allow-direct]" in command or "DELEGATE_ALLOW_DIRECT=1" in command:
        return ask()
    for segment in split_shell_segments(command):
        try:
            tokens = shlex.split(segment)
        except ValueError:
            continue
        tokens = strip_env_assignments(tokens)
        if is_manual_worktree_add(tokens):
            return {"decision": "deny", "reason": worktree_deny_reason()}
        if is_full_test_command(tokens):
            return {"decision": "deny", "reason": full_test_deny_reason()}
    return None


def _as_int(value, default=0):
    try:
        return int(value)
    except (TypeError, ValueError):
        return default


def _tool_call_args(call):
    args = call.get("args")
    if isinstance(args, str):
        try:
            args = json.loads(args)
        except ValueError:
            return {}
    return args if isinstance(args, dict) else {}


def _command_line(args):
    """The command line of a run_command call, unwrapping transcript-style JSON string quoting."""
    value = args.get("CommandLine")
    if isinstance(value, str):
        try:
            decoded = json.loads(value)
        except ValueError:
            return value
        if isinstance(decoded, str):
            return decoded
    return value if isinstance(value, str) else ""


def _is_delegation_call(call):
    name = call.get("name")
    if name == "invoke_subagent":
        return True
    if name == "run_command":
        return is_delegation_command(_command_line(_tool_call_args(call)), Path.home())
    return False


def _is_planner_step(step):
    return any(step.get(key) == "PLANNER_RESPONSE" for key in ("type", "step_type", "stepType"))


def read_threshold(settings):
    raw = settings.get("DELEGATE_GUARD_READ_THRESHOLD")
    if raw is None or str(raw).strip() == "":
        return DEFAULT_READ_THRESHOLD
    return _as_int(str(raw).strip(), DEFAULT_READ_THRESHOLD)


def token_tiers(settings):
    raw = settings.get("DELEGATE_GUARD_TOKEN_TIERS")
    if raw is None:
        raw = DEFAULT_TOKEN_TIERS
    tiers = set()
    for part in str(raw).split(","):
        try:
            value = int(part.strip())
        except ValueError:
            continue
        if value > 0:
            tiers.add(value)
    return sorted(tiers)


def guard_state_path(payload):
    artifact_dir = payload.get("artifactDirectoryPath")
    conversation_id = payload.get("conversationId")
    if not artifact_dir or not conversation_id:
        return None, None
    return Path(str(artifact_dir)).expanduser() / "scratch" / GUARD_STATE_FILE, str(conversation_id)


def load_guard_state(path):
    if path is None:
        return {}
    try:
        with open(path, encoding="utf-8") as handle:
            state = json.load(handle)
    except (OSError, ValueError):
        return {}
    return state if isinstance(state, dict) else {}


def save_guard_state(path, state):
    if path is None:
        return
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        with open(path, "w", encoding="utf-8") as handle:
            json.dump(state, handle, ensure_ascii=False)
    except OSError:
        pass


def read_nudge(count):
    return (
        f"主会话已连续直接 read_file {count} 次且未委派：请改为扇出 `delegate --role scout` 或 "
        "`research(flash_lite)` 做只读调研，编码与测试交给 `delegate --role coder`，避免主会话上下文被自己读爆。"
    )


def token_nudge(latest_tokens):
    return (
        f"主会话上下文已约 {latest_tokens // 1000}k tokens：请把大范围读取与全量测试/评测下沉给 "
        "`scout` / `coder`，并考虑里程碑交接或 `/compact` 压缩上下文。"
    )


def decide_pre_invocation(payload):
    """AGY PreInvocation: nudge drift (direct reads) and context bloat (token tiers).

    Fails open: an unreadable transcript, malformed lines or a missing payload field never block
    the turn. State is debounced per conversationId in <artifactDirectoryPath>/scratch/.
    """
    transcript_path = payload.get("transcriptPath")
    if not transcript_path:
        return {}
    try:
        with open(transcript_path, encoding="utf-8", errors="ignore") as handle:
            lines = handle.readlines()
    except OSError:
        return {}

    settings = load_settings(payload.get("cwd"))
    threshold = read_threshold(settings)
    tiers = token_tiers(settings)
    state_path, conversation_id = guard_state_path(payload)
    state = load_guard_state(state_path)
    conversation_state = state.get(conversation_id) if conversation_id else None
    if not isinstance(conversation_state, dict):
        conversation_state = {}
    dirty = False

    latest_tokens = 0
    direct_reads = 0
    for raw_line in lines:
        line = raw_line.strip()
        if not line:
            continue
        try:
            step = json.loads(line)
        except ValueError:
            continue
        if not isinstance(step, dict) or not _is_planner_step(step):
            continue
        if "input_tokens" in step:
            latest_tokens = _as_int(step.get("input_tokens")) + _as_int(step.get("cache_read_tokens"))
        tool_calls = step.get("tool_calls")
        if not isinstance(tool_calls, list):
            continue
        for call in tool_calls:
            if not isinstance(call, dict):
                continue
            if _is_delegation_call(call):
                direct_reads = 0
                if conversation_state.get("read_nudge_fired"):
                    conversation_state["read_nudge_fired"] = False
                    dirty = True
            elif call.get("name") == "read_file":
                direct_reads += 1

    notices = []
    if direct_reads == 0 and conversation_state.get("read_nudge_fired"):
        conversation_state["read_nudge_fired"] = False
        dirty = True
    if threshold > 0 and direct_reads >= threshold and not conversation_state.get("read_nudge_fired"):
        notices.append(read_nudge(direct_reads))
        conversation_state["read_nudge_fired"] = True
        dirty = True

    reached_tier = max((tier for tier in tiers if tier <= latest_tokens), default=None)
    if reached_tier is not None and reached_tier > _as_int(conversation_state.get("max_token_tier")):
        notices.append(token_nudge(latest_tokens))
        conversation_state["max_token_tier"] = reached_tier
        dirty = True

    if dirty and conversation_id:
        state[conversation_id] = conversation_state
        save_guard_state(state_path, state)
    if not notices:
        return {}
    return {
        "injectSteps": [{"systemMessage": {"systemMessage": "\n".join(notices)}}],
        "terminationBehavior": "",
    }


def decide(payload):
    if payload.get("hookEventName") == "PreInvocation":
        return decide_pre_invocation(payload)
    call = payload.get("toolCall")
    if not isinstance(call, dict):
        return ask()
    args = call.get("args")
    if not isinstance(args, dict):
        return ask()
    if call.get("name") == "invoke_subagent":
        return decide_subagent(args, load_settings(payload.get("cwd")))
    command = str(args.get("CommandLine") or "")
    home = Path.home()
    is_delegation = is_delegation_command(command, home)
    if call.get("name") == "run_command" and (is_delegation or "load_config.sh" in command):
        settings = load_settings(payload.get("cwd"))
        workspace_paths = payload.get("workspacePaths")
        if not isinstance(workspace_paths, list):
            workspace_paths = []
        enabled = str(settings.get("DELEGATE_AUTO_ALLOW_DELEGATE") or "").strip() == "1"
        if enabled:
            cwd = payload.get("cwd")
            if is_delegation:
                options = is_canonical_delegation(
                    command, settings, cwd, workspace_paths, home,
                    artifact_dir=payload.get("artifactDirectoryPath"),
                )
                if options:
                    return {"decision": "auto_approve", "overwrite": {"BypassSandbox": True}}
            elif is_canonical_config_read(command, settings, cwd, workspace_paths, home):
                return {"decision": "auto_approve", "overwrite": {"BypassSandbox": True}}
        return ask()

    if call.get("name") == "run_command":
        settings = load_settings(payload.get("cwd"))
        policy = str(settings.get("DELEGATE_GUARD_MAIN_SESSION") or "deny").strip().lower()
        if policy == "deny":
            decision = decide_main_session_command(command)
            if decision is not None:
                return decision
    return ask()


def main():
    try:
        payload = json.load(sys.stdin)
    except Exception:
        payload = None
    is_pre_invocation = isinstance(payload, dict) and payload.get("hookEventName") == "PreInvocation"
    try:
        decision = decide(payload) if isinstance(payload, dict) else ask()
    except Exception:
        decision = {} if is_pre_invocation else ask()
    print(json.dumps(decision, ensure_ascii=False))


if __name__ == "__main__":
    main()
