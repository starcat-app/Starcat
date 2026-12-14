# 仓库列表改造与验收 Checklist

> [2.0.0 · PERF-02](../v2.0.0-版本规划.md#repo-list-performance) · [性能基线与对照方法](00-性能基线与对照方法.md) · [技术与实施方案](01-技术与实施方案.md)
>
> 当前为规划阶段。先看第 1 节的报告和第 2 节的改动范围，再按第 3 节逐项对照。只有实际完成且附有证据的项目才能勾选。未选用的方案、未批准的入口标记为不实施，保留原因。

## 1. 正式改造前

- [ ] **P01 冻结基线。** 在独立 worktree 记录分支、提交、配置、三组构建标识及数据校验值。核对分页规范与星标实际行为的差异。保留能复跑的现版 S。
- [ ] **P02 对齐样本。** 获准后只制作「星标 → 全部仓库」的 A 混合和 B 原生对照样本。按 V01 至 V10 记录差异，确认没有减少卡片内容、动画、分页或交互来换取速度。
- [ ] **P03 实测。** 在同机同配置下按 [P1 至 P4](00-性能基线与对照方法.md) 跑三组，分开记录 2,000、10,000、50,000 行的浅页与深页。保留原始统计和可重放步骤。
- [ ] **P04 交付性能分析报告。** 第一页列出现版与纯 AppKit 的快滚卡顿、首屏、点选、CPU 和内存差值。再列混合方案的增量收益、体验差异、未覆盖项、建议选型和拟改文件。附报告链接与基线提交。
- [ ] **P05 决定是否改。** 记录 dong4j 对选型和入口的结论。若保留 S，停止迁移并写明原因。实验完成不能代替正式实施授权。

## 2. 会改哪些地方

基于 `e572e497`，`UnifiedRepoRow` 有 15 处直接调用，其中 10 处也使用 `repoCardListViewport`。**首轮只在 R01 的「全部仓库」路径进行对照。** 以下列出影响范围，其他入口保持现状。未经选择的入口只做相关回归。

| 编号 | 页面及文件，均位于 `Starcat/Features/` | 计划与特有验收点 |
|---|---|---|
| R01 | 星标 `Home/RepoListView.swift` | **首个候选。** 只换「全部仓库」的列表和卡片承载。检查单选、多选、置顶、右键菜单和详情。标签、语言、知识库等共用路径不得意外切换 |
| R02 | 趋势 `Trending/TrendingView.swift` | 后续候选。切换周期、语言，核对排序和增长徽章 |
| R03 | 探索 `Explore/ExploreView.swift` | 后续候选。切换发现、热门和新发布，核对筛选和分页身份 |
| R04 | 周刊 `Activity/WeeklyContentView.swift` | 后续候选。切换期号，核对项目顺序和期号徽章 |
| R05 | Awesome `Explore/AwesomeView.swift` | 后续候选。切换来源，核对行身份和跳转目标 |
| R06 | Linux.do `Explore/LinuxDoView.swift` | 后续候选。核对来源标记、原帖入口和回访位置 |
| R07 | X 项目 `Explore/XProjectsView.swift` | 后续候选。切换筛选时核对来源证据、选择和去重 |
| R08 | 活动 `Activity/ActivityView.swift` | 后续候选。混排中的非仓库行维持原有布局与操作，相同仓库的不同事件不能合并 |
| R09 | 取消 Star 历史 `Activity/UndoStarContentView.swift` | 后续候选。核对历史记录和操作目标，只用测试数据验证写操作 |
| R10 | 推荐历史 `Recommendations/RecommendationHistoryListView.swift` | 后续候选。核对历史批次、选择和返回位置 |
| R11 | 搜索 `Search/SearchCenterView.swift` | 仅回归。检查混排、来源图标与跳转，单独评估后再安排 |
| R12 | 相似推荐 `Recommendations/RepoRecommendationPopover.swift` | 仅回归。分数、加载更多与打开目标保持一致 |
| R13 | 每日热点 `DailyRadar/DailyRadarRelatedProjectRow.swift` | 仅回归。检查占位、加载失败与相关仓库跳转 |
| R14 | 个人知识画像 `Insights/InsightsKnowledgeProfileView.swift` | 仅回归。核对仓库下钻列表与卡片可点击状态 |
| R15 | 知识库 `RAG/UI/KnowledgeRAGWorkspaceWindowController.swift` | 仅回归。核对卡片状态和选择操作，不改会话与阅读器 |

### 首个入口获准后的提交顺序

- [ ] **I01 接入容器。** 只在 `Home/RepoListView.swift` 选择获准路径。新增的 AppKit 表格适配、可见行事件与复用逻辑放入 `Shared/Components/`。核对 R01 的排序、筛选、选择和菜单。
- [ ] **I02 接入行与交互。** A 复用 `UnifiedRepoRow`，B 实现等价原生行。按 `RepoRowSurface` 和 `ListRowRevealModifier` 复现悬停、选中、入场和减少动态效果。其余入口继续复用原组件。
- [ ] **I03 接入滚动与分页。** 对接 `RepoCardListViewport`、`AutomaticListPagination` 和既有页面信号。只在需要时调整共享接口。核对快速滑底、去重、补页、回访、重试及过期结果。
- [ ] **I04 验收与回退。** 完成下列手工用例及第 4 节验证，复测相对 S 的差异。记录每批提交和撤回方式。验收通过再逐项决定 R02 至 R10，禁止一键替换全部调用点。

## 3. dong4j 手工验收步骤

准备相同的测试库、窗口尺寸和中栏宽度。由实验交付方提供可辨认的 S、A、B 构建及启动方法。先在 S 执行同一步骤，再对照候选。人工验收不要求操作真实账号的写入功能。Agent 操作窗口、截图或回放手势须另获 GUI 授权。

| 用例 | 如何操作 | 通过条件 |
|---|---|---|
| V01 首次进入 | 进入「星标 → 全部仓库」，观察首屏，再滚动离开并返回 | 无缓存时骨架平稳交接，有缓存时直接展示。最多前 15 行依次入场，滚动回收和补徽章不反复播放 |
| V02 静态外观 | 找一条两行描述、带多个徽章的仓库。并排对照宽栏、窄栏、明暗主题和大字号 | 头像、字号、间距、圆角、语言色、描边、置顶和徽章与 S 一致。截断顺序一致，滚动条不遮挡内容 |
| V03 悬停和滚动 | 从一张卡片移到另一张，鼠标停在中栏并快速滚动，停下再移动 | 整行响应，滚动中不残留旧高亮，停止后恢复。右键菜单和悬停预取对应当前仓库 |
| V04 跨行选择 | 单选相邻行、跨几行点选，再在动画结束前反向点击，重复 5 次 | 背景与描边连续滑动，正文和头像不跟着飞。无额外系统蓝底，不闪回，最后选中项正确 |
| V05 多选和键盘 | 进入多选，勾选两行，滚出再返回，打开菜单后取消，退出多选。使用现有键盘导航与快捷键 | 勾选、计数和菜单对象一致，行复用不串选。退出后原详情仍在，键盘焦点与 S 一致 |
| V06 深分页 | 连续快速滚过多页，接近尾部立刻反向，再向下滚。观察停下时的头像与徽章 | 无缺行、重复、整列跳动或强制回顶，无需回滚触发下一页。头像与徽章最终属于正确仓库 |
| V07 恢复与定位 | 让顶部第一张卡片只露出一半，切到语言分类再返回。随后从搜索中心定位一个未在当前视口的仓库 | 回访恢复相同行和裁切偏移，入场不重播。搜索定位优先，临时置顶不重复，普通点选后按原规则清除 |
| V08 详情联动 | 连续点 A → B → C，再做 A → B → A。覆盖已缓存和加载较慢的 README | 选中反馈及时，标题、顶部渐变和正文交接与 S 一致。旧内容完整退场，仅当前文档就绪后入场，迟到结果不覆盖当前选择 |
| V09 刷新和异常 | 在测试数据中触发刷新、分页失败、重试、空筛选，加载中切换分类再返回 | 已有内容和位置保留，失败可重试，不死循环。空态正确，旧请求不污染新分类。无法模拟的项标待测 |
| V10 辅助功能 | 开启减少动态效果后重做 V01、V04、V08。用 VoiceOver 浏览选中行、状态和菜单 | 无跨行位移和骨架扫光，保留静态高亮和必要淡化。名称、选中状态、操作和焦点顺序与 S 一致 |

每项记录构建、用例号、操作位置、实际表现及通过／失败／待测。失败时附与 S 的差异和最短复现步骤。样本不含某项功能时，报告标明无法比较的范围。

## 4. 工程验证与收尾

- [ ] **E01 自动化。** 获准实施后，在 `StarcatTests/Shared/Components/` 和 `StarcatTests/Features/Home/` 补覆盖增量更新、行复用、选择回写、滚动恢复及快速切换的回归测试。关闭 Xcode IDE 后用项目入口执行，新增套件加入同一轮。

```bash
rtk make test TEST_ARGS="-only-testing:StarcatTests/ListPaginationPolicyTests -only-testing:StarcatTests/HomeViewModelPaginationTests -only-testing:StarcatTests/ListInteractionSuppressionControllerTests -only-testing:StarcatTests/RepoCardViewDataTests -only-testing:StarcatTests/MultiSelectionStoreTests -only-testing:StarcatTests/ReadmeHandoffTests"
rtk make build-direct
rtk make build-appstore
rtk git diff --check
```

- [ ] **E02 双渠道回归。** Direct 与 App Store 构建分别记录结果，在实际窗口对照 V01 至 V10。测试通过、构建通过、性能通过、人工验收分别登记。
- [ ] **E03 收尾。** 复测 P1 至 P4，确认收益仍在。移除只为实验存在的分支逻辑，核对仍在使用的共享入口。记录保留、推广或撤回的决定，获准后才合回 `dev`。
