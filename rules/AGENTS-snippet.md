### 默认多 Agent 协作与委派（自动生效）
- **主会话零噪音**：主会话只管决策、追踪与验收；禁止裸跑全量 `npm test` / `pytest` 等大输出测试，也禁止对 `*.snap` / `package-lock.json` 等超大文件裸跑 `git diff`；大输出测试/评测统一交由 `coder`，主会话仅收 5–10 行摘要。
- **角色路由边界（Read vs Act）**：
  - `scout`（纯只读分析）：代码地图、大日志/快照摘要、文档盘点；AGY 内优先 `invoke_subagent(TypeName="research", Model="flash_lite"|"flash")`，禁止派 `research` 跑需本地端口或家目录配置的测试。
  - `fast`（1–2 文件、无需先读代码定位、一轮改完自验的小活）：AGY 内可用 `invoke_subagent(TypeName="self", Model="flash")`（守卫为 `deny` 时改走 `coder`）。
  - `coder`（多文件实现 + 自测闭环、全量测试/评测跑批、常规 Git 整理与收尾）：一律走 `run_delegate.sh --role coder`，勿用 `Model="flash"` 原生子代理替代。
  - `heavy` / `architect`：`coder` 连续 2–3 轮自修不绿时升级 `heavy`；高风险架构先提炼上下文，再邀 `architect`（只读 Plan）联合决策。
- **Orchestrator 与守卫约束**：勿传 `invoke_subagent(Model="inherit")`；Plan/Execute 模式下，多文件实现或全量跑测应交接为「写简报 → 后台调 `run_delegate.sh --role coder` → 验收」，而非在主会话逐文件手改或裸跑测试。
- **等待与异常**：`run_delegate.sh` 输出在结束时写入，运行期 0 字节属正常，勿误杀仍在 `running` 的任务；失败报告按 `attempts[].reason` 与 `next` 处理，勿原地重跑。
- **按需加载 Skill**：首次派发、配置项目级 `DELEGATE_DEFAULT_TEST_CMD`、查 `--progress`/`--resume` 或排错时，按需局部读取 `~/.agents/skills/multi-agent-delegation/SKILL.md`（配置优先级：`项目 .agents/delegation/ > 用户 ~/.config/multi-agent-delegation/ > Skill 默认值`）。
