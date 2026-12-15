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
| `dev` | 本地及 `origin/dev` | 日常开发与功能集成主线。 | `开发中` | 集成已验收功能，按发布流程同步 `main`。 |
| `feature/2.0.0` | 本地，Starcat 主仓原工作目录 | 自 `dev@80d43376dd` 启动，承载 [2.0.0 迭代](docs/4-工程进度/版本迭代/2.0.0-迭代计划.md)。 | `开发中` | 验收后合回 `dev`。 |
| `codex/repo-list-appkit` | 本地 worktree `~/.codex/worktrees/repo-list-appkit/Starcat` | 从 `dev` 的 `9816301f` 建立，供 [PERF-02](docs/2-产品/需求讨论/v2.0.0-版本规划.md#repo-list-performance) 对比仓库列表的 SwiftUI、混合与 AppKit 实现。 | `待审查` | 先评审方案，获准后实测并提交报告。仅将确认改造且验收通过的内容合回 `dev`。 |
| `codex/user-feedback` | 本地 worktree `~/.codex/worktrees/user-feedback/Starcat` | 讨论状态面板反馈入口、应用内反馈和开发者收件箱。 | `待审查` | 方案获准后实施，验收后合回 `dev`。 |
