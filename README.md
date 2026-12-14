# Multi-Agent Delegation Kit（多 Agent 异构协作套件）

> 面向多订阅开发者的通用多 Agent 分层协作框架与可安装 Skill 套件：把不同 **模型（成本/推理能力）× Harness（工具链/自验闭环）** 映射到 **5 个通用角色**，用便宜快的组合干体力活、用强 Harness + 高性价比模型做主力、2–3 轮不绿自动熔断升级、渠道不可用自动降级。
>
> 路由不止写在规程里：**AGY 守卫 Hook** 用机制让主模型留在编排位置；委派脚本**先预检网络**、运行期间输出**进度心跳**（`--progress` 随时可查），失败时给出**结构化报告**并沿**多级回退链**重试。

---

## 一、角色分工与 3 套 Profile

| 角色 (`--role`) | 职责定位 | 典型选型 |
| :--- | :--- | :--- |
| `scout` | 纯只读分析：代码地图、大日志根因、大快照 diff、反迎合交叉审查（禁跑需本地端口/家目录配置的测试） | Cursor `auto`（`--mode ask`）/ DeepSeek-Chat / AGY Hydrogen-low |
| `fast` | 细微杂活、补单测、中小型确定性改动 | DeepSeek `effort=medium` / AGY Hydrogen |
| `coder` | 统一 Act 通道：多文件实现 + 自测、全量测试跑批、常规 Git 收尾 | Claude Code × 智谱 GLM / Kimi / DeepSeek |
| `heavy` | `coder` 连续 2–3 轮不绿时的熔断升级 | Cursor `auto` / Sonnet / GLM / Codex `gpt-6.3-astra` |
| `architect` | 高风险架构与跨模块权衡（只读 Plan） | Cursor `auto`（`--mode plan`）/ Opus / Neon / Codex `gpt-6.3-astra` |

- **`agy-codex-deepseek`**（Codex 攻坚）：AGY Neon 只做澄清、拆解与独立验收；Claude Code（DeepSeek / GLM）承担 `scout` / `fast` / `coder`；原生 Codex CLI `gpt-6.3-astra` 负责 `heavy`（熔断攻坚）与 `architect`（只读计划 + 异构 Review）。`DELEGATE_DEFAULT_FALLBACK=heavy,fast` 对称降级，Codex 默认跳过重型用户 MCP/插件。
- **`agy-cursor-deepseek`**（三方协同推荐）：AGY Neon 主会话只做需求澄清、拆解与独立验收；Claude Code（DeepSeek / GLM）承担 `fast`（`medium`）与 `coder`（`high`）；Cursor `auto` 承担 `scout` / `heavy` / `architect`。`DELEGATE_DEFAULT_FALLBACK=heavy,fast` 构成对称降级，Cursor 沙箱开启、自动审查关闭。
- **`agy-deepseek`**（极限省 Gemini 配额）：`scout` / `fast` / `coder` 全部交给 Claude Code + DeepSeek/GLM，仅 `heavy` / `architect` 回落 AGY Sonnet / Opus；守卫 `deny` 拦截原生 `self` / `inherit` / `flash`，并禁用 Cursor。

---

## 二、一键安装与升级

```bash
git clone https://github.com/FengSuSky/multi-agent-delegation-kit.git
cd multi-agent-delegation-kit

# 预览（不落盘）
bash ./install.sh --dry-run --profile agy-cursor-deepseek --with-prompts --with-hooks

# 三方协同：安装完整提示词 + AGY 守卫 Hook
bash ./install.sh --profile agy-cursor-deepseek --with-prompts --with-hooks

# Codex 攻坚：heavy/architect 交给原生 Codex CLI
bash ./install.sh --profile agy-codex-deepseek --with-prompts --with-hooks

# 极限省配额：只注入规则块 + 守卫 Hook
bash ./install.sh --profile agy-deepseek --with-rules --with-hooks
```

- **短命令 `delegate` 与并发 `--worktree`**：`install.sh` 自动创建 `~/.local/bin/delegate` 软链，把长命令简写为 `delegate --role coder --brief <brief.md> --out <out.json>`（`--dir` 默认 `.`）。互不碰文件的并行任务各加 `--worktree`（可 `--worktree-name`），脚本从 `HEAD` 建立独立 git worktree，并在项目存在 `.agents/delegation/worktree-setup.sh` 或 `.cursor/worktrees.json` 时自动执行初始化；失败保留 worktree，可用 `--skip-worktree-setup` 跳过。
- **安全升级**：`git pull && bash ./install.sh --with-rules --with-hooks` 幂等升级，**绝不覆盖** `~/.config/multi-agent-delegation/{config.env,overrides.md}`；规则块以 `<!-- BEGIN/END multi-agent-delegation -->` 标记更新，改动前自动 `.bak.<ts>` 备份。
- **Cursor 白名单与实机避坑**：`cursor` 通道内置 `preflight_cursor`、`stream-json` 心跳与登录失效降级；个人账号下 `--auto-review` 常回退 Allowlist，推荐保持 `DELEGATE_CURSOR_AUTO_REVIEW=0`，用 `--sandbox enabled` + `~/.cursor/cli-config.json` 的 `permissions.allow`/`deny` 放行。示例与避坑见 [delegation-best-practices.md](skill/multi-agent-delegation/references/delegation-best-practices.md#cursor-agent-cli-agent)。
- **Codex 通道**：`codex` 通道内置 `preflight_codex`、`exec --json` 心跳与 `turn.failed` 降级；`scout` / `architect` 自动 `read-only`、其余 `workspace-write`（`DELEGATE_CODEX_SANDBOX` 只能在这两者间覆写），`--ephemeral` 默认不落会话、`--keep-session` / `--resume` 复用线程；`DELEGATE_CODEX_IGNORE_USER_CONFIG=1` 跳过重型 MCP/插件但保留登录态。

---

## 三、配置分层、常用命令与守卫 Hook

生效优先级（高 → 低）：命令行参数 > 项目级配置 > 用户级配置 > Skill 默认值。

| 层级 | 路径 | 用途 |
| :--- | :--- | :--- |
| 用户级 | `~/.config/multi-agent-delegation/config.env` | 5 角色绑定、按角色端点/`effort`、禁用 Harness、预算超时、Cursor/Codex 沙箱与启动裁剪 |
| 用户级 | `~/.config/multi-agent-delegation/overrides.md` | 自然语言偏好，与 `~/.gemini/AGENTS.md` / `~/.claude/CLAUDE.md` 联动 |
| 项目级 | `<repo>/.agents/delegation/config.env` | 覆盖测试/Git 白名单、预算上限或单角色模型 |
| 项目级 | `<repo>/.agents/delegation/overrides.md` | 当前项目的验收命令、禁改目录与升级策略 |
| 项目级 | `<repo>/.agents/delegation/worktree-setup.sh` | `--worktree` 创建后自动执行的环境初始化 |

```bash
kit=~/.agents/skills/multi-agent-delegation/scripts
bash $kit/load_config.sh --list-profiles            # 列出内置 Profile
bash $kit/load_config.sh --use-profile agy-deepseek --force   # 切换 Profile
bash $kit/load_config.sh --show --dir .             # 查看生效配置与来源
delegate --role scout --resolve-only                # 预览角色解析（harness/model/endpoint/effort）
delegate --progress .runtime/out.json               # 查看后台任务进度
```

| 守卫 Hook 配置 | 默认 | 作用 |
| :--- | :--- | :--- |
| `DELEGATE_INHERIT_SUBAGENT` | `rewrite` | `inherit` 子代理改写为轻量档 / `deny` 拦截 `self` / `allow` 放行 |
| `DELEGATE_INHERIT_REWRITE_MODEL` | `flash` | 被改写的原生子代理档位（`flash` / `flash_lite`） |
| `DELEGATE_AUTO_ALLOW_DELEGATE` | `0` | `1` 时规范 `delegate` 命令免权限弹窗并绕过沙箱 |

细节、安全边界与完整参数见 [SKILL.md](skill/multi-agent-delegation/SKILL.md) 与 [delegation-best-practices.md](skill/multi-agent-delegation/references/delegation-best-practices.md)。

---

## 四、目录结构

```text
multi-agent-delegation-kit/
├── install.sh                  # 幂等安装/升级（--profile / --with-hooks / --with-prompts）
├── scripts/sync_from_local.py  # 本机核心 MD 反哺套件的差异巡检与脱敏同步
├── tests/                      # bash + Python 测试（bash tests/run_tests.sh）
├── docs/architecture-and-benchmarks.md
├── rules/                      # 注入 AGENTS.md / CLAUDE.md 的轻量规则块
├── prompts/                    # AGY / Claude Code 完整核心提示词模板
└── skill/multi-agent-delegation/
    ├── SKILL.md
    ├── hooks.json              # AGY 守卫 Hook 模板
    ├── profiles/               # agy-codex-deepseek.env / agy-cursor-deepseek.env / agy-deepseek.env
    ├── templates/              # 用户级 / 项目级配置模板
    ├── references/delegation-best-practices.md
    └── scripts/                # load_config.sh / run_delegate.sh / guard_subagent.py
```

---

## 五、给 Agent 的自动安装步骤

1. **环境探测**：运行 `which agy claude agent codex || true`，告知用户本机就绪的 Harness，并按订阅推荐 `agy-codex-deepseek`、`agy-cursor-deepseek` 或 `agy-deepseek`。
2. **预览安装**：`bash "<kit_dir>/install.sh" --with-rules --with-hooks --profile <chosen> --dry-run`（无 AGY 时去掉 `--with-hooks`）。
3. **执行安装**：`bash "<kit_dir>/install.sh" --with-rules --with-hooks --profile <chosen>`（或 `--skill-only`）。
4. **安装验收**：运行 `load_config.sh --show` 与 `delegate --role coder --resolve-only` 确认路由正确；提示用户开启新会话生效，改动套件后先跑 `bash tests/run_tests.sh`。

---

## 六、可选生态：Gemini Desktop App

本套件面向 AGY / Claude Code / Cursor / Codex，可完全独立使用。若同时使用 **Gemini Mac Desktop App**，可搭配独立解耦的配套 MCP：

- [gemini-delegate-mcp](https://github.com/FengSuSky/gemini-delegate-mcp)：通过 `local_exec` 调用 Claude Code CLI，提供异步任务启动/轮询/取消、目录并发守卫与 Git worktree 隔离，按该项目 README 独立安装即可。
