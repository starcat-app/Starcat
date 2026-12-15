# Starcat 分支登记

> 登记 Starcat 主仓库中仍存在的分支。分支是否存在及 worktree 归属以 Git refs 和 `git worktree list` 为准。
>
> 分支操作遵循 [Git 分支与 Worktree 操作规范](docs/5-规范/Git-分支与Worktree规范.md)。最近核对日期为 2026-12-15。

## 登记说明

创建、切换或恢复长期分支时，在同一任务中登记或更新分支信息。分支合并、停放或 worktree 变化后，按实际情况更新仍存在分支的位置、状态和下一步。

确认本地和相关远端都已无该分支后，在同一任务中移除整条登记。盘点时发现已不存在的分支，也直接移除对应记录。

## 当前分支

| 分支 | 位置 | 用途 | 当前状态 | 下一步 |
|---|---|---|---|---|
| `main` | 本地及 `origin/main` | 稳定发布主线。 | `长期保留` | 按发布流程同步已验收的变更。 |
| `dev` | 本地 worktree `~/.codex/worktrees/repo-list-appkit/Starcat` 及 `origin/dev` | 日常开发与功能集成主线。 | `开发中` | 集成已验收功能，按发布流程同步 `main`。 |
| `feature/2.0.0` | 本地，Starcat 主仓原工作目录 | 自 `dev@80d43376dd` 启动，承载 [2.0.0 迭代](docs/4-工程进度/版本迭代/2.0.0-迭代计划.md)。 | `开发中` | 版本验收后合回 `dev`。 |
| `codex/markdown-typography` | 本地 worktree `~/.codex/worktrees/markdown-typography/Starcat` | 自 `feature/2.0.0@98db0b9f` 建立，统一 Markdown 排版并调整活动时间线中栏字号。 | `待审查` | 实机验收后合回 `feature/2.0.0`。 |
| `codex/repo-list-appkit` | 本地分支 | 从 `dev` 的 `9816301f` 建立，承载 [2.0.0 性能专项](docs/2-产品/需求讨论/v2.0.0-版本规划.md#6-性能专项)。PERF-09～17 以 `013e1ffc` 为对照基线。 | `已合并` | 本期代码已合入本地 `dev`；实机对照与半跳目标按[专项 Checklist](docs/4-工程进度/2.0.0-全客户端性能优化Checklist.md)继续验收。 |
| `codex/user-feedback` | 本地 worktree `~/.codex/worktrees/user-feedback/Starcat` | 讨论状态面板反馈入口、应用内反馈和开发者收件箱。 | `待审查` | 方案获准后实施，验收后合回 `dev`。 |
| `dong4j/v200-annual-report-pen` | 本地 worktree `~/orca/workspaces/Starcat/v200-annual-report-pen` | 2.0.0 年度报告原型专项。 | `待审查` | 按年度报告专项继续处理。 |
