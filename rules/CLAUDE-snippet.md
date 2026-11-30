### 模型分工与委派（角色路由）
- **主会话零噪音**：主会话只管决策、追踪与验收；禁止裸跑全量测试及超大快照文件 `git diff`，大输出测试与常规 Git 收尾交由 `coder`，主会话仅收 5–10 行摘要。
- **角色路由**：`scout`（纯只读分析，不跑本地服务测试）、`fast`（1–2 文件确定性小活）、`coder`（多文件实现 + 自测闭环、全量测试/评测、常规 Git 收尾，走 `run_delegate.sh --role coder`）、`heavy`（`coder` 2–3 轮不绿时升级）、`architect`（高风险架构只读 Plan 拍板）；遵循异构交叉 Review。
- **安全红线**：无授权禁止 `--yolo` / `-f` / `--dangerously-skip-permissions`；`config.env` 禁写明文 API Key；无用户明确指令禁止 `git push`，严禁 `--force` / `git reset --hard` / `git add -A` / `git add .`。
- **等待与复核**：运行期输出 0 字节属正常，勿误杀仍在 `running` 的任务；验收查 `git diff --stat`、确认测试未被篡改并核对失败报告 `attempts[].reason`。
- **按需加载 Skill**：简报模板、工作区/worktree、`DELEGATE_DEFAULT_TEST_CMD`、`--progress`/`--resume` 与完整流程按需读取 `~/.agents/skills/multi-agent-delegation/SKILL.md`。
