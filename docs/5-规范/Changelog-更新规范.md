# Starcat Changelog 更新规范

> 适用范围：所有会修改 Starcat 代码库真实文件的任务，以及正式发版流程。
> 核心原则：已有当前版本计划时日常维护 Checklist，收口时统一整理 Changelog；正式发版时才生成 HTML，Changelog 写入必须经过 dong4j 明确授权。

---

## 1. 询问时机

先按[版本迭代规范](版本迭代规范.md)定位当前版本计划。存在已确认且状态为“开发中 / 待发布”的当前计划时，获授权的本版任务完成后同批维护 Checklist，不再逐任务询问 Changelog；用户明确要求立即更新日志时按其指令执行。不能按最大版本号猜测当前计划，单纯创建 Skill/规范也不算启动版本。

没有上述当前版本计划时，完成任务后，只要实际修改了代码、文档、配置、脚本、测试、资源或其他真实文件，Agent 就必须主动询问 dong4j 是否同步更新 Changelog。

以下情况不需要询问：

- 仅讨论方案，没有修改文件。
- 仅进行只读排查、代码审查或状态检查，没有修改文件。
- 任务被阻塞或取消，最终没有产生文件改动。

询问应放在任务结果说明中，并明确本次改动是否适合写入当前待发布版本。例如：

> 本次已产生真实文件改动，是否将“优化 AI 分享创建流程”写入 `1.2.0-待发布` Changelog？

## 2. 授权边界

- 只有 dong4j 明确回复“更新日志”“记到 Changelog”“可以写”或同等意思后，才能修改 Changelog。
- 如果 dong4j 在任务开始时已经明确要求同步 Changelog，则该要求本身就是本次写入授权，无需完成后重复确认。
- “开干”“修改代码”“提交”只授权对应任务，不等同于授权修改 Changelog。
- 禁止因为任务完成、准备提交或准备发版而自行补写 Changelog。
- 初始化或维护版本 Checklist 的授权不等于 Changelog 写入授权；收口时可先展示草稿，已经明确授权统一写入的范围不重复申请许可。功能总览、打包、tag、push 和部署继续保留独立边界。

### 2.1 从版本 Checklist 整理日志

- 优先读取 `docs/4-工程进度/版本迭代/X.Y.Z-迭代计划.md`，以已验收且属于本次实际交付的条目为主要素材；排除未完成、延期、取消和内部常规维护内容。
- 对照参与仓库从实际上一发布基线到本次交付提交的完整变更补漏，不能只读主仓库或只按 commit 前缀过滤；未登记变更先核实交付与验收状态。零条新提交不代表 Checklist 中没有可整理内容。
- 同一新功能在本版的修复、优化归并回最终能力；条目 ID、任务链接和验证细节留在计划中，不进入面向用户的日志。
- 明确本次发布版本、渠道及汇总版本。1.9.x → 2.0.0 过渡期仍执行第 3.2 节，只是把日常逐任务写入改为版本收口时统一汇总。
- 整理完成不自动创建 tag，也不接着启动发布；使用项目 `starcat-update-changelog` Skill，发布需求另走现行发布 Skill / SOP。

## 3. 日常更新范围

获得授权后，日常任务只同步修改以下 4 份 Markdown（2026-11 起随 `starcat-site` 同仓维护，见 [Starcat#202](https://github.com/starcat-app/Starcat/issues/202)；主仓库根 CHANGELOG 仅剩指针说明）：

- App Store 英文：`supports/starcat-site/appstore/CHANGELOG.md`
- App Store 中文：`supports/starcat-site/appstore/CHANGELOG-ZH.md`
- Direct 英文：`supports/starcat-site/direct/CHANGELOG.md`
- Direct 中文：`supports/starcat-site/direct/CHANGELOG-ZH.md`

主仓库根目录的 `CHANGELOG.md` / `CHANGELOG-ZH.md` 只是指针文件，不承载条目，日常任务不得写入。

日常更新必须遵守以下约束：

- 写入当前待发布版本，例如 `## 1.2.0-待发布`，不得提前把它标记为正式发布版本。
- 中英文内容语义保持一致；App Store 与 Direct 的公共功能保持同步，渠道专属内容只写入对应渠道。
- 只记录对用户有意义的结果，不记录实现过程、测试命令、文件数量或 Agent 工作说明。
- 不修改 `supports/starcat-site/direct/changelog*.html` 与 `supports/starcat-site/appstore/changelog*.html`。
- 不运行 `direct/` 或 `appstore/` 的 `generate-changelog.py`，也不部署官网更新日志页。

### 3.1 与 App 内「更新说明」窗口的关系

- Help → 更新说明（What's New）读取 App bundle 内的 `CHANGELOG.md` / `CHANGELOG-ZH.md`；`project.yml` 先写入实际 App 版本，再通过 `scripts/release_changelog.py` 筛选对应渠道的源稿，主仓库根的指针文件严禁进入 bundle。
- 发布资源必须以当前版本为上限，只含目标版本和更早的已发布历史，不得整份复制工作稿。目标版本缺失、重复或为空时阻断 Release；Debug 在当前渠道没有该版本时，只显示更早的已发布历史。
- 官网生成脚本读取同目录源文件：`appstore/generate-changelog.py` 与 `direct/generate-changelog.py`。
- 四份 Markdown 的结构与条目写法，优先照顾 App 内扫读；官网 HTML 由同一 Markdown 生成，不另维护第二套文案。

### 3.2 1.9.x → 2.0.0 过渡期：双渠道写法（临时规则）

> 生效：2026-11-04。Direct 的 1.9.x 是通往 2.0.0 的过渡验证版本；后续预发布统一称 Beta 版，使用 `X.Y.Z-beta.N`，历史 `v1.9.2-dev.1` 保留。App Store 自 1.9.0 后直接随 2.0.0 发布。过渡期内日常获授权写入、或版本收口时的统一写入，在 3.1 基础上追加以下规则：

- 新条目一律写入两渠道各自的 `## 2.0.0-待发布` 区段；Direct 侧 1.9.1、1.9.2 及后续 Beta 区段记录过的用户可见变化，也必须聚合进两渠道 2.0.0，不得只留在 Beta 区段。
- 准备 Beta 发布时，经授权提取 Direct `## X.Y.Z-待发布` 目标节；构建前生成固定的中英文发布说明，标题为 `X.Y.Z Beta N`。未来的 `2.0.0-待发布` 等区段继续留在工作稿中，不进入当前发布资源，也不在正文中写内部准备状态。
- Beta 也属于发布。GitHub prerelease、Beta 更新源与官网双语更新日志全部核验成功后，去掉源目标版本标题的“待发布”；未来版本的标记保持原样。中断或失败时不提前改标记。
- 本次 Beta 的 App 资源、GitHub 正文和 Sparkle 说明共用 `dist/direct-development/downloads/release-notes-X.Y.Z-beta.N/` 快照；续跑只读该次快照，不从当前工作稿重建或改写历史 appcast 说明。
- 两渠道 2.0.0 区段保持同一大集，涵盖自 1.9.0 以来的全部用户可见变化；唯一允许的差异是渠道特有功能——仅 Direct 存在的能力（如 Sparkle 更新窗口、更新通道类设置）只写入 Direct 两份，写入 App Store 前须确认该功能在 App Store 构建中真实存在。
- 既有 1.9.1 与 1.9.2 区段保留已发布正文，`v1.9.2-dev.1` 对应的双语标题均为 `## 1.9.2`。它们与 2.0.0 的重复条目在正式发版时按第 5 节审计归并。
- 每次写入后对账：两渠道 2.0.0 条目数之差应恰好等于渠道特有条目数（当前为更新通道开关、更新说明可读性）。

当两个渠道的版本号都更新到 2.0.0 之后，删除本节。

## 4. 结构与条目写法（App 更新说明友好）

> 自本规范更新起，**新写入**的待发布条目必须遵守本节。
> 已发布历史版本（如 `1.1.0`、`1.0.0`）不必回溯改写；

### 4.1 版本与分区结构

保持 Keep a Changelog 风格，层级固定：

```markdown
## 1.2.0

可选：一两句版本引导（放在第一个 ### 之前）。

### 新增

- 短标题：用户能懂的说明。

### 优化

- …

### 修复

- …
```

英文分区标题与中文固定对应（勿自造变体，App 靠标题映射图标）：

| 中文 | 英文 | 用途 |
|------|------|------|
| `### 新增` | `### New` | 新能力 |
| `### 优化` | `### Improvements` | 体验 / 性能改进 |
| `### 修复` | `### Fixes` | 缺陷修复 |
| `### 亮点` | `### Highlights` | 仅大版本开篇摘要等少数场景 |

不要使用 `### 其他改进`、`### Changed`、`### Bug Fixes` 等未在上表的标题。

### 4.2 条目模板（强制）

每条一行：

```markdown
- 短标题：一句说明，不写实现细节、文件名或测试过程。
- Short title: One-sentence user-facing detail.
```

分隔符约定（强制）：

| 语言 | 分隔符 | 说明 |
|------|--------|------|
| 中文 | `：`（全角冒号） | 标题与说明之间无额外空格，如 `短标题：说明` |
| 英文 | `: `（半角冒号 + 空格） | 必须带尾随空格；不要写成 `title:detail` |

App 解析器仍兼容历史 ` — ` / ` – `，**新写入与整理待发布条目时一律用冒号**，不要再写 em dash。

约束：

1. **短标题在前**：中文约 4–16 字；英文为简短名词短语（一般 ≤ 6 个词）。
2. **用上表冒号分开短标题与说明**，不要依赖第一个逗号来拆标题——逗号拆分不稳定，App 窗口扫读会变差。
3. **说明大约一两行**：一条只写一件用户可感知的事；细节过多就拆成两条或删掉非用户信息。
4. **禁止在 bullet 再写分类动词**：不要以「新增 / 优化 / 修复 / 支持」或 `Added` / `Improved` / `Fixed` / `Changed` 开头——`###` 分区已经表达类别。
   - ❌ `- 新增 Manage 仓库置顶，支持 Pin…`
   - ✅ `- Manage 仓库置顶：支持 Pin / Unpin，按最近置顶优先，卡片显示置顶标识。`
5. **中英文语义对齐**，但语序可按语言习惯调整；两侧都要用「短标题 + 冒号 + 说明」结构。
6. **同版本新增功能只写最终能力**：该功能在首次发布前的修复、优化和性能调整合并回“新增”条目，不再拆到“优化”或“修复”中重复记录。已经随上一版本交付的功能，在后续版本修复问题时仍归“修复”。
7. **条目之间不留空行**：同一 `###` 分区内的 `- ` 条目必须连续排列，禁止在两条之间插入空行；空行只用于分隔分区标题与相邻内容、以及不同分区，保证 App 更新说明和官网列表紧凑成组。

### 4.3 示例

中文：

```markdown
### 新增

- Manage 仓库置顶：支持 Pin / Unpin，按最近置顶优先排列，卡片左上角显示置顶标识。
- 仓库分享链接：点击后在 Starcat 中打开并定位到对应仓库。

### 优化

- 添加标签弹出层：彩色图标行与选中态更清晰，背景与主窗口一致。

### 修复

- 知识库入口：修复偶发无响应、最小化无法恢复，以及索引未就绪时误进空库引导的问题。
```

英文：

```markdown
### New

- Repository pinning in Manage: Pin / Unpin, most-recently-pinned ordering, and a card-corner indicator.
- Repository share links: Open Starcat and locate the shared repository.

### Improvements

- Add-tag popover: Clearer colored-icon rows and selection, with a solid window-matched background.

### Fixes

- Knowledge Base entry: Fixes occasional no-response, minimized-window restore, and opening empty-library setup before index status finishes loading.
```

### 4.4 写入前自检

授权改 Changelog 时，写完每条后快速核对：

- [ ] 落在正确的 `###` 分区，标题词表未跑偏
- [ ] 无句首「新增/优化/修复/Added/…」
- [ ] 中文用 `：`、英文用 `: ` 分开短标题与说明（不用 em dash）
- [ ] 同一分区内条目连续排列，条目之间没有空行
- [ ] appstore 与 direct 两渠道中英文语义一致（公共功能四份同步，渠道专属只入对应渠道）
- [ ] 打开 App Help → 更新说明，确认最新版卡片扫读正常（有授权改文案时）

## 5. 发布处理

只有 dong4j 明确要求发布或更新发布页面时，才执行以下工作；Beta 发布同样需要处理发布资源和目标版本状态：

1. 根据实际发布范围审计 4 份 Markdown，补漏、去重并复核中英文表述。
2. 发布资源去掉目标版本的“待发布”标签，并排除未来版本及其他待发布区段。Beta 构建前固定快照，成功后才登记源目标节；正式版继续要求源目标节已完成发布准备。
3. Direct Beta 发布包含官网双语日志收尾：使用 `direct/generate-changelog.py --source-root dist/direct-development/downloads/release-notes-X.Y.Z-beta.N/` 读取当次快照，定向部署 `changelog.html` 与 `changelog-zh.html`；不以当前工作稿生成页面。
4. 官网只展示对应渠道已经发布的版本，Beta 目标标题保留 `X.Y.Z Beta N`；未来版本与待发布区段不公开。Beta 日志更新不改变官网默认稳定版下载、正式 feed 或 App Store 页面。
5. 获授权的发布任务包含上述日志部署；日常文案修改不授权部署。上线后回读两种语言正文，核对目标版本并与本地生成结果逐字节比较，不能只检查 HTTP 200。

## 6. 验证要求

- Direct 固定快照前，`release_changelog.py` 按 `appcast.xml` 和 `appcast-development.xml` 核对早于目标版本的双语正文。官网生成器在写入前逐页核对已有版本号，同一版本可更新 Beta 序号。遇到历史缺失时先核对对应版本的发布记录，保留原始快照。
- 使用 `rg` 检查 4 份 Markdown 的目标版本标题和条目是否同步。
- 日常任务确认两份 HTML 没有被修改；正式发版时确认两份 HTML 已由生成脚本同步更新。
- 分别在主仓库和 `supports/starcat-site` 独立仓库执行 `git diff --check`。
- 保留工作区中与当前任务无关的改动，不得顺手整理或覆盖。
- 新条目符合第 4 节结构与模板（短标题 + 中文 `：` / 英文 `: `，无句首分类动词）。
- 目标版本分区内条目之间没有空行，可抽查 `rg -U -n '^- [^\n]*\n\n- '` 是否还有命中。
