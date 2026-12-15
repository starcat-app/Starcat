# 仓库列表改造与验收 Checklist

> [2.0.0 · PERF-02](../v2.0.0-版本规划.md#repo-list-performance) · [性能基线与对照方法](00-性能基线与对照方法.md) · [技术与实施方案](01-技术与实施方案.md)
>
> dong4j 已确认混合方案。R01–R10 同批交付，R11–R15 检查共享卡片回归。实机记录与最终验收按下面的用例逐项填写。

## 1. 正式改造前

- [x] **P01 冻结基线。** 专项 worktree 基线 `7cb17d4a`，保留原版 S 及三组独立实验入口。
- [x] **P02 对齐实验负载。** S/A/B 的热态等距离快滚三组各滚 36,000 pt。样本范围与正式客户端的体验差异见 [报告](00-性能基线与对照方法.md)。
- [x] **P03 保存实测。** 记录 2,000、10,000、50,000 行结果、每轮 JSON 和 Instruments 轨迹，位置见 [报告](00-性能基线与对照方法.md)。
- [x] **P04 交付性能分析报告。** 快滚耗时、CPU、RSS 及普通滚动和分页对照的限制见 [实测结果](00-性能基线与对照方法.md#对照结果)。
- [x] **P05 选型与授权。** 2026-12-15 dong4j 确认 A 与 R01–R10 一次交付。

## 2. 会改哪些地方

全部迁移入口采用 [RepoCardTable](../../../../Starcat/Shared/Components/RepoCardTable.swift)。验收时检查各入口的现有数据、交互和详情语义。

| 编号 | 页面及文件，均位于 `Starcat/Features/` | 计划与特有验收点 |
|---|---|---|
| R01 | 星标 `Home/RepoListView.swift` | 全部仓库、标签、语言、Lists、知识库分类及其他共用卡片入口。检查单选、多选、置顶、右键、详情及首次使用指引 |
| R02 | 趋势 `Trending/TrendingView.swift` | 切换周期、语言，核对排序和增长徽章 |
| R03 | 探索 `Explore/ExploreView.swift` | 切换发现、热门和新发布，核对筛选和分页身份 |
| R04 | 周刊 `Activity/WeeklyContentView.swift` | 切换期号，核对项目顺序、徽章及打开原期号菜单 |
| R05 | Awesome `Explore/AwesomeView.swift` | 切换来源，核对章节标题、资源行和仓库行的身份及跳转目标 |
| R06 | Linux.do `Explore/LinuxDoView.swift` | 核对来源标记、原帖入口和回访位置 |
| R07 | X 项目 `Explore/XProjectsView.swift` | 切换筛选时核对来源证据、选择和去重 |
| R08 | 活动 `Activity/ActivityView.swift` | 核对混排中的非仓库行及同仓库的不同事件 |
| R09 | 取消 Star 历史 `Activity/UndoStarContentView.swift` | 核对历史记录和操作目标，使用测试数据验证写操作 |
| R10 | 推荐历史 `Recommendations/RecommendationHistoryListView.swift` | 核对历史批次、不可用记录、反馈菜单与返回位置 |
| R11 | 搜索 `Search/SearchCenterView.swift` | 仅回归。检查混排、来源图标与跳转，单独评估后再安排 |
| R12 | 相似推荐 `Recommendations/RepoRecommendationPopover.swift` | 仅回归。分数、加载更多与打开目标保持一致 |
| R13 | 每日热点 `DailyRadar/DailyRadarRelatedProjectRow.swift` | 仅回归。检查占位、加载失败与相关仓库跳转 |
| R14 | 个人知识画像 `Insights/InsightsKnowledgeProfileView.swift` | 仅回归。核对仓库下钻列表与卡片可点击状态 |
| R15 | 知识库 `RAG/UI/KnowledgeRAGWorkspaceWindowController.swift` | 仅回归。核对卡片状态和选择操作，不改会话与阅读器 |

### 同批实现项目

- [x] **I01 表格和全部入口。** R01–R10 已共用原生表格、稳定 ID、可变高度和托管行。R11–R15 回归按下方实机用例。
- [x] **I02 卡片和动效接线。** 复用 `UnifiedRepoRow`，实现独立的跨行选中图层，接通首屏入场、悬停、多选、键盘、菜单、辅助功能和减少动态效果。
- [x] **I03 分页与定位接线。** 接通原生可见范围、现有分页闸门和页面信号，实现半行回切、外部定位和临时置顶收尾。测试窗口的追加与回访已通过。
- [ ] **I04 统一验收与回退。** 按第 3、4 节交付构建与实机证据。回退范围见 [技术与实施方案](01-技术与实施方案.md)。

## 3. dong4j 手工验收步骤

准备同一份测试库、窗口尺寸和中栏宽度。以 `7cb17d4a` 的客户端为 S，专项 worktree 的同渠道 Debug 构建为 A。优先比较星标 R01，再对照 R02–R10 的特有步骤。真实修改 Star、推荐反馈或账号状态的操作使用测试数据。

| 用例 | 如何操作 | 通过条件 |
|---|---|---|
| V01 首次进入 | 进入「星标 → 全部仓库」，观察首屏，再滚动离开并返回 | 无缓存时骨架平稳交接，有缓存时直接展示。最多前 15 行依次入场，滚动回收和补徽章不反复播放 |
| V02 静态外观 | 找一条两行描述、带多个徽章的仓库。并排对照宽栏、窄栏、明暗主题和大字号 | 头像、字号、间距、圆角、语言色、描边、置顶和徽章与 S 一致。截断顺序一致，滚动条不遮挡内容 |
| V03 悬停和滚动 | 从一张卡片移到另一张，鼠标停在中栏并快速滚动，停下再移动 | 整行响应，滚动中不残留旧高亮，停止后恢复。右键菜单和悬停预取对应当前仓库 |
| V04 跨行选择 | 单选相邻行、跨几行点选，再在动画结束前反向点击，重复 5 次 | 背景、描边和左侧色条连续滑动，正文和头像保持原位。最后选中项正确 |
| V05 多选和键盘 | 进入多选，勾选两行，滚出再返回，打开菜单后取消，退出多选。使用现有键盘导航与快捷键 | 勾选、计数和菜单对象一致，行复用不串选。退出后原详情仍在，键盘焦点与 S 一致 |
| V06 深分页 | 连续快速滚过多页，接近尾部立刻反向，再向下滚。观察停下时的头像与徽章 | 无缺行、重复、整列跳动或强制回顶，无需回滚触发下一页。头像与徽章最终属于正确仓库 |
| V07 恢复与定位 | 让顶部第一张卡片只露出一半，切到语言分类再返回。随后从搜索中心定位一个未在当前视口的仓库 | 回访恢复相同行和裁切偏移，入场不重播。搜索定位优先，临时置顶不重复，普通点选后按原规则清除 |
| V08 详情联动 | 连续点 A → B → C，再做 A → B → A。覆盖已缓存和加载较慢的 README | 选中反馈及时，标题、顶部渐变和正文交接与 S 一致。旧内容完整退场，仅当前文档就绪后入场，迟到结果不覆盖当前选择 |
| V09 刷新和异常 | 在测试数据中触发刷新、分页失败、重试、空筛选，加载中切换分类再返回 | 已有内容和位置保留，失败可重试，不死循环。空态正确，旧请求不污染新分类。无法模拟的项标待测 |
| V10 辅助功能 | 开启减少动态效果后重做 V01、V04、V08。用 VoiceOver 浏览选中行、状态和菜单 | 无跨行位移和骨架扫光，保留静态高亮和必要淡化。名称、选中状态、操作和焦点顺序与 S 一致 |

每项记录构建、用例号、操作位置、实际表现及通过／失败／待测。失败时附与 S 的差异和最短复现步骤。样本不含某项功能时，报告标明无法比较的范围。

## 4. 工程验证与收尾

- [x] **E01 自动化。** 标准测试入口的 8 个套件、114 项全部通过，覆盖分页、快照结构、锚点、滚动交互、多选、README 衔接、Awesome 和推荐历史。

```bash
rtk make test TEST_ARGS="-only-testing:StarcatTests/ListPaginationPolicyTests -only-testing:StarcatTests/HomeViewModelPaginationTests -only-testing:StarcatTests/ListInteractionSuppressionControllerTests -only-testing:StarcatTests/RepoCardViewDataTests -only-testing:StarcatTests/MultiSelectionStoreTests -only-testing:StarcatTests/ReadmeHandoffTests -only-testing:StarcatTests/RecommendationHistoryListTests -only-testing:StarcatTests/AwesomeStoreTests"
rtk make build-direct
rtk make build-appstore
rtk git diff --check
```

- [ ] **E02 双渠道回归。** Direct 与 App Store 的 Debug 构建和产物校验已通过，实际窗口 V01–V10 待验收。构建位于 `build/DerivedData-NoSandbox/Build/Products/Debug/Starcat.app` 和 `build/DerivedData-Sandbox/Build/Products/Debug/Starcat.app`。
- [ ] **E03 正式客户端复测。** 按 P1 至 P4 记录同口径对照，独立窗口数据只作为选型证据。性能和交互满足要求后由 dong4j 验收。

### 2026-12-15 验证记录

- dong4j 体验 Direct Debug 构建 `202612150807` 后确认优化效果显著。逐入口交互、双渠道窗口检查和正式客户端量化对照仍按 E02、E03 记录。
- 隔离窗口使用正式 `RepoCardTable` 和 `UnifiedRepoRow`，已通过 8 项检查。宽窄栏行高可靠重算，滚动能追加，切换分类后恢复 `−17 pt` 的裁切偏移，回车命中当前行，跨行弹簧可反向。证据在 `build/repo-list-lab-production-acceptance/verify.json`。
- CuaDriver 已捕获单选、斑马纹和两行卡片的静态画面，见 `build/repo-list-lab-production-fixed/P-selected.png`。同一测试窗口完成 [5 轮等距离布局复测](00-性能基线与对照方法.md#正式宿主的隔离复测)，S/P 的 Time Profiler 轨迹保存在对应 `traces/` 下。
- 本轮的 `build-direct.log`、`build-appstore.log`、`tests.log` 位于 `build/repo-list-lab-production-fixed/`。
- CuaDriver 返回 `screen_locked`，实际鼠标手势和辅助功能操作无法送达测试窗口。真实账号下 R01–R15 逐入口、V01–V10 的交互及完整客户端 P1–P4 继续按清单验收。
