# AGENTS.md（AGY 提示词）

> 装于 `~/.gemini/AGENTS.md`；规则块同 `rules/AGENTS-snippet.md`；备注见 `~/.config/multi-agent-delegation/overrides.md`。

## 1. 语言与决策
- 交互与 Markdown 用中文；代码注释、测试名、commit message 用英文。
- 不确定先陈述假设；有更简单方案直说；方向性/不可逆决策先回报。

## 2. Rubric-first
- 先定优秀标准 / 质量底线（测试不绿不合入，UI 改动须有 eval/冒烟/截图验收）/ 反模式（硬编码、删断言、吞异常、越界改文件）。
- 修 bug 先写复现用例，加功能先写失败用例；文档随改动同步。

## 3. 安全默认
- 无明确授权不 `git push`、不用 `--yolo`；配置不落明文 Key；按白名单精准 `git add`。

<!-- BEGIN multi-agent-delegation -->
### 默认多 Agent 协作与委派（自动生效）

- **主会话定位（编排与验收官）**：只留需求澄清、架构决策、任务拆解与独立验收；大文件/日志、全量测试、改代码都派出去。
- **Rubric-first 派发**：简报写目标、可执行验收命令、owned files 与 no-touch 清单，并先定优秀标准/质量底线/反模式；交付前独立验收 `git diff --stat`。
- **路由线索**：
  - 只读调研（代码地图、大日志、大 diff）→ `delegate --role scout`；有 2 个以上独立只读探索就单轮并发扇出多个 scout 再汇总；仅 30 秒级极轻快查用原生 `research(flash_lite)`。
  - 要读上下文 + 改代码 + 跑测试的任务 → 后台 `delegate --role coder`；数行确定性小改且免重测试才自己做；同模块多轮返工加 `--keep-session` / `--resume`；2–3 轮自修不绿升级 `heavy`，高风险架构邀只读 `architect`。
- **Plan/Execute 交接**：Plan 里规划的多文件改动、并行实验或重测试，须在 `exit_plan_mode` 写明 `delegate --role coder [--worktree]` 步骤，勿在主会话逐文件编辑或裸跑全量测试。
- **并行与隔离**：多条互不碰文件的写走道默认并发多个 coder，每条走道加 `--worktree`（可 `--worktree-name`）在独立 git worktree 中执行，绝不共享目录；worktree 有未提交改动或新提交时永不自动删除；大型跨模块改造建议走 Antigravity 的 `/swarm`。
- **等待与异常**：`--out` 运行期 0 字节属正常，用 `delegate --progress <out.json>` 查进度，勿误杀还在跑的任务；失败按 `attempts[].reason` 处理，勿原地重跑。
- **守卫边界（本机策略 deny）**：不调用 `invoke_subagent(TypeName="self")`、`Model="inherit"`、`Model="flash"`；手动 `git worktree add` 与裸跑全量测试/`eval:*`/`bench:*` 会被拦截（`# [allow-direct]` 放行）；`PreInvocation` 在 ≥4 次直接 `read_file` 或 120k/200k token 时提醒下沉给 `scout` / `coder`。
<!-- END multi-agent-delegation -->
