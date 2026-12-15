//
//  SmartCollectionDetailPanel.swift
//  Starcat
//
//  Smart Collections 右栏浏览面板。
//
//  设计约束：
//  - 中栏保持 Smart Collections 卡片总览；右栏承载具体集合的浏览视图。
//  - 卡片容器复用 `RepoRowSurface`，保证背景 / hover / selected 视觉与中栏 repo row 同源。
//  - 右栏直接消费 `HomeViewModel.items` 的当前分页快照；分页入口与 Manage 列表保持一致。
//  - 仓库卡片用 Masonry 瀑布流（`SmartCollectionMasonryLayout`），高度随内容伸缩。
//
//  - 右栏顶区与 Manage `manageFilterBar` 同构：`.navigationTitle` / `.navigationSubtitle` +
//    规则行 + Divider + ScrollView（卡片区），不靠黑色 safeArea 遮挡。
//  - 分页与 Health 共用卡片实际进入视口的信号，停滚后只批量查询仍可见的 Health。
//

import SwiftUI
import AppKit

/// 右栏卡片渲染模型。使用 Observation 引用类型，让 Health / 选中态只刷新命中卡片，
/// 避免值类型数组在单卡变化时复制并重新发布整套瀑布流。
@Observable
private final class SmartCollectionCardItem: Identifiable {
    var id: Int64 { repo.id }
    let repo: Repo
    /// topics JSON 只在快照创建时解析一次，避免卡片 body 重算时重复解码。
    let topics: [String]
    let pushedAt: Date?
    /// 在筛选结果中的原始索引；瀑布流分列后仍用它判断是否进入统一预取窗口。
    let paginationIndex: Int
    let status: RepoStatus
    let userTags: [Tag]
    var health: RepoHealthSnapshot?
    var isSelected: Bool
    /// 当前浏览的系统集合；用于「维护停滞」等集合专属的 stats 行标识。
    let collectionKind: SmartCollectionKind?

    init(
        repo: Repo,
        topics: [String],
        paginationIndex: Int,
        status: RepoStatus,
        userTags: [Tag],
        health: RepoHealthSnapshot?,
        isSelected: Bool,
        collectionKind: SmartCollectionKind?
    ) {
        self.repo = repo
        self.topics = topics
        self.pushedAt = repo.pushedAt.flatMap { ISO8601DateFormatter.shared.date(from: $0) }
        self.paginationIndex = paginationIndex
        self.status = status
        self.userTags = userTags
        self.health = health
        self.isSelected = isSelected
        self.collectionKind = collectionKind
    }
}

/// 可见变化由滚动驱动，只有预取边界变化才需要通知 SwiftUI 重新计算容器。
private final class SmartCollectionCardVisibility {
    var ids: Set<Int64> = []
}

struct SmartCollectionDetailPanel: View {
    @Environment(HomeViewModel.self) private var viewModel
    @Environment(AppDependencies.self) private var dependencies

    @State private var healthSnapshots: [Int64: RepoHealthSnapshot] = [:]
    /// 已尝试过加载（含 DB 无记录），防止同一张卡反复进入视口时查询 GRDB。
    @State private var healthResolvedRepoIDs: Set<Int64> = []
    @State private var visibility = SmartCollectionCardVisibility()
    @State private var isLoadingHealth = false
    @State private var isScrollActive = false
    @State private var isRuleExpanded = false
    /// ScrollView 可用宽度；用 background GeometryReader 读取，避免外层 GeometryReader 包裹整棵 scroll 树。
    @State private var contentWidth: CGFloat = 720
    @State private var masonryColumns: [[SmartCollectionCardItem]] = []
    /// 直接保存卡片引用，单卡状态更新无需复制或重新发布二维 columns 数组。
    @State private var masonryItemsByID: [Int64: SmartCollectionCardItem] = [:]
    @State private var masonryItemCount = 0
    @State private var masonryColumnCount = 0
    @State private var masonryItemsRevision: Int?
    @State private var paginationVisibleIndex = -1
    @State private var loadHealthTask: Task<Void, Never>?

    private static let healthLoadDebounce: Duration = .milliseconds(80)
    private static let cardSpacing: CGFloat = 12
    private static let minCardWidth: CGFloat = 280
    private static let masonryOuterPadding: CGFloat = 16
    /// 对应 `RepoRowSurface` 的左右 10pt content padding；选中态额外 inset 在卡片内部扣除。
    private static let cardContentHorizontalPadding: CGFloat = 20

    private var repos: [Repo] {
        viewModel.items
    }

    private var paginationIdentity: String {
        "smart-collection-\(String(describing: viewModel.selection))-\(viewModel.itemsRevision)"
    }

    /// Fill 兜底按纵向行数判断；宽屏多列下一页仍以底层卡片数量更新 `loadedItemCount`。
    private var visibleMasonryRowCount: Int {
        SmartCollectionMasonryDistribution.rowCount(
            itemCount: repos.count,
            columnCount: columnCount(for: contentWidth)
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            collectionFilterBar

            if isRuleExpanded {
                expandedRulesSection
            }

            Divider()

            ScrollView {
                collectionScrollContent
                    .padding(.horizontal, Self.masonryOuterPadding)
                    .padding(.top, 12)
                    .padding(.bottom, Self.masonryOuterPadding)
            }
            .detailScrollViewStyle()
            .onScrollPhaseChange { _, newPhase in
                updateScrollPhase(newPhase)
            }
        }
        // 与 Manage `RepoDetailScaffold` 同构：标题进 navigation chrome，避免 ScrollView 顶穿透明 toolbar。
        .navigationTitle(title)
        .navigationSubtitle(navigationSubtitleText)
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { contentWidth = proxy.size.width }
                    .onChange(of: proxy.size.width) { _, width in
                        contentWidth = width
                    }
            }
        }
        .onChange(of: viewModel.itemsRevision, initial: true) { _, revision in
            if revision != masonryItemsRevision { refreshMasonryLayout() }
        }
        // append 只处理新页；完整结果替换由 itemsRevision 负责重建。
        .onChange(of: viewModel.items.count) { oldCount, newCount in
            updateMasonryItems(oldCount: oldCount, newCount: newCount)
        }
        .onChange(of: contentWidth) { oldWidth, newWidth in
            updateMasonryWidth(oldWidth: oldWidth, newWidth: newWidth)
        }
        .onChange(of: viewModel.selectedRepoID) { oldID, newID in
            updateMasonrySelection(oldID: oldID, newID: newID)
        }
        .onChange(of: viewModel.selection) { _, _ in
            isRuleExpanded = false
        }
        .onDisappear {
            cancelHealthLoad()
            isScrollActive = false
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// Masonry 卡片区（仅在 ScrollView 内滚动；顶栏规则行固定于 ScrollView 外）。
    @ViewBuilder
    private var collectionScrollContent: some View {
        if viewModel.isLoading && repos.isEmpty {
            SmartCollectionCardSkeletonMasonry(
                columnCount: columnCount(for: contentWidth),
                spacing: Self.cardSpacing
            )
        } else if repos.isEmpty {
            EmptyStateView(
                systemImage: "line.3.horizontal.decrease.circle",
                title: "smartCollections.empty.collection",
                subtitle: "smartCollections.empty.collectionSubtitle",
                spacing: 12
            )
            .frame(maxWidth: .infinity, minHeight: 260)
        } else {
            let revision = masonryItemsRevision
            SmartCollectionMasonryStack(
                columns: masonryColumns,
                spacing: Self.cardSpacing
            ) { item in
                SmartCollectionRepoCard(
                    item: item,
                    chipAvailableWidth: chipAvailableWidth,
                    isScrollActive: isScrollActive,
                    onVisibilityChange: { setCardVisibility($0, id: item.id) }
                )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        viewModel.selectedRepoID = item.id
                    }
                    .onDisappear {
                        setCardVisibility(false, id: item.id)
                    }
            }
            .automaticListPagination(
                appearingIndex: paginationVisibleIndex,
                visibleItemCount: repos.count,
                loadedItemCount: repos.count,
                hasMore: viewModel.hasMore,
                isLoading: viewModel.isAutomaticPaginationLoading,
                identity: paginationIdentity
            ) {
                if revision == viewModel.itemsRevision { viewModel.loadMoreIfNeeded() }
            }
            // 数据库首屏不足可见窗口时主动补页；满屏与快速到底仍汇入同一 ViewModel 防重入入口。
            .automaticListPaginationFill(
                visibleItemCount: visibleMasonryRowCount,
                loadedItemCount: viewModel.items.count,
                hasMore: viewModel.hasMore,
                isLoading: viewModel.isAutomaticPaginationLoading,
                identity: paginationIdentity
            ) {
                if revision == viewModel.itemsRevision { viewModel.loadMoreIfNeeded() }
            }
        }
    }

    /// 与中栏 `manageFilterBar` 同高的规则行；标题 / 数量走 `.navigationTitle` / `.navigationSubtitle`。
    private var collectionFilterBar: some View {
        HStack(spacing: 10) {
            Button {
                withAnimation(.easeOut(duration: 0.18)) {
                    isRuleExpanded.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Text("smartCollections.panel.rules")
                        .font(.subheadline)
                    Image(systemName: isRuleExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                }
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()

            Spacer()

            if isLoadingHealth {
                ProgressView()
                    .controlSize(.mini)
            }

            if activeSystemCollectionKind == .library {
                Button {
                    KnowledgeRAGWorkspaceWindowController.show(
                        dependencies: dependencies,
                        homeViewModel: viewModel
                    )
                } label: {
                    Label("smartCollections.library.openRAG", systemImage: "text.book.closed")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, ManageListFilterBarMetrics.horizontalPadding)
        .padding(.top, ManageListFilterBarMetrics.topPadding)
        .padding(.bottom, ManageListFilterBarMetrics.bottomPadding)
    }

    private var expandedRulesSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(ruleLines, id: \.self) { line in
                Text(verbatim: line)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, ManageListFilterBarMetrics.horizontalPadding)
        .padding(.bottom, ManageListFilterBarMetrics.bottomPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private var navigationSubtitleText: String {
        String(format: String.l10n("list.repoCountFormat"), repos.count)
    }

    private var title: String {
        switch viewModel.selection {
        case .smartCollection(let kind):
            return SmartCollectionRule.defaultName(for: kind)
        case .userSmartCollection(let id):
            return viewModel.userSmartCollection(id: id)?.name ?? String.l10n("smartCollections.mine.fallback")
        default:
            return String.l10n("smartCollections.title")
        }
    }

    /// 用户自定义集合返回 nil；仅系统 Smart Collection 右栏卡片需要集合专属 UI。
    private var activeSystemCollectionKind: SmartCollectionKind? {
        if case .smartCollection(let kind) = viewModel.selection {
            return kind
        }
        return nil
    }

    private var ruleLines: [String] {
        switch viewModel.selection {
        case .smartCollection(let kind):
            var lines = [String.l10n("smartCollections.\(kind.rawValue).subtitle")]
            lines.append(contentsOf: SmartCollectionSystemRuleSummary.lines(for: kind))
            return lines
        case .userSmartCollection(let id):
            let context = viewModel.smartCollectionSummaryContext()
            guard let rule = viewModel.userSmartCollection(id: id)?.rule else {
                return [String.l10n("smartCollections.panel.rulesUnavailable")]
            }
            return SmartCollectionRuleSummary.lines(rule: rule, context: context)
        default:
            return [String.l10n("smartCollections.panel.rulesUnavailable")]
        }
    }

    private func columnCount(for width: CGFloat) -> Int {
        let available = max(width - Self.masonryOuterPadding * 2, Self.minCardWidth)
        return max(1, Int((available + Self.cardSpacing) / (Self.minCardWidth + Self.cardSpacing)))
    }

    /// 从 panel 的稳定宽度单向推导卡片内容宽度，避免 lazy cell 再用 GeometryReader 反向测量。
    private var chipAvailableWidth: CGFloat {
        let count = columnCount(for: contentWidth)
        let availableWidth = max(0, contentWidth - Self.masonryOuterPadding * 2)
        let totalSpacing = Self.cardSpacing * CGFloat(max(0, count - 1))
        let columnWidth = (availableWidth - totalSpacing) / CGFloat(count)
        return max(
            0,
            columnWidth - Self.cardContentHorizontalPadding
        )
    }

    /// 完整结果身份变化时重建卡片快照。分页 append、Health 和选中态走下方局部更新路径，
    /// 避免滚动越深时每次状态变化都重新扫描全部已加载卡片。
    private func refreshMasonryLayout() {
        if masonryItemsRevision != viewModel.itemsRevision {
            cancelHealthLoad()
            healthSnapshots = [:]
            healthResolvedRepoIDs = []
            masonryItemsRevision = viewModel.itemsRevision
        }
        guard !repos.isEmpty else {
            masonryColumns = []
            masonryItemsByID = [:]
            masonryItemCount = 0
            masonryColumnCount = columnCount(for: contentWidth)
            visibility.ids.removeAll()
            updateVisiblePaginationIndex()
            return
        }

        let tagsByRepoID = viewModel.smartCollectionCardTags(for: repos)
        let selectedID = viewModel.selectedRepoID
        let collectionKind = activeSystemCollectionKind
        let items = repos.enumerated().map { index, repo in
            makeCardItem(
                repo: repo,
                index: index,
                tags: tagsByRepoID[repo.id] ?? [],
                selectedID: selectedID,
                collectionKind: collectionKind
            )
        }
        let count = columnCount(for: contentWidth)
        let columns = SmartCollectionMasonryDistribution.distribute(
            items,
            columnCount: count
        )
        masonryColumns = columns
        masonryItemsByID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        masonryItemCount = items.count
        masonryColumnCount = count
        visibility.ids = visibility.ids.filter { masonryItemsByID[$0] != nil }
        updateVisiblePaginationIndex()
        scheduleHealthLoad()
    }

    /// 只为新增页创建卡片。结构代次和数量可能在同一帧改变，整批替换只提交一次。
    private func updateMasonryItems(oldCount: Int, newCount: Int) {
        if masonryItemsRevision == viewModel.itemsRevision, masonryItemCount == newCount { return }
        guard masonryItemsRevision == viewModel.itemsRevision,
              newCount > oldCount,
              oldCount == masonryItemCount,
              masonryColumnCount == columnCount(for: contentWidth),
              masonryColumns.count == masonryColumnCount else {
            refreshMasonryLayout()
            return
        }

        let newRepos = Array(repos.dropFirst(oldCount))
        guard !newRepos.isEmpty else { return }
        let tagsByRepoID = viewModel.smartCollectionCardTags(for: newRepos)
        let selectedID = viewModel.selectedRepoID
        let collectionKind = activeSystemCollectionKind
        let newItems = newRepos.enumerated().map { offset, repo in
            makeCardItem(
                repo: repo,
                index: oldCount + offset,
                tags: tagsByRepoID[repo.id] ?? [],
                selectedID: selectedID,
                collectionKind: collectionKind
            )
        }

        var columns = masonryColumns
        SmartCollectionMasonryDistribution.append(
            newItems,
            startingAt: oldCount,
            to: &columns
        )
        masonryColumns = columns
        for item in newItems {
            masonryItemsByID[item.id] = item
        }
        masonryItemCount = newCount
        updateVisiblePaginationIndex()
    }

    /// 连续 resize 时仅在列数真的变化后重新分列；同列数下只让卡片接收新的可用宽度。
    private func updateMasonryWidth(oldWidth: CGFloat, newWidth: CGFloat) {
        let oldCount = columnCount(for: oldWidth)
        let newCount = columnCount(for: newWidth)
        guard oldCount != newCount || masonryColumnCount != newCount else { return }

        guard masonryItemsRevision == viewModel.itemsRevision, masonryItemCount == repos.count else {
            refreshMasonryLayout()
            return
        }
        let items = repos.compactMap { masonryItemsByID[$0.id] }
        let columns = SmartCollectionMasonryDistribution.distribute(items, columnCount: newCount)
        masonryColumns = columns
        masonryColumnCount = newCount
    }

    /// 选中态只会影响旧选中卡片和新选中卡片，不能因为一次点击重建几百张卡片。
    private func updateMasonrySelection(oldID: Int64?, newID: Int64?) {
        if let oldID {
            masonryItemsByID[oldID]?.isSelected = false
        }
        if let newID {
            masonryItemsByID[newID]?.isSelected = true
        }
    }

    private func makeCardItem(
        repo: Repo,
        index: Int,
        tags: [Tag],
        selectedID: Int64?,
        collectionKind: SmartCollectionKind?
    ) -> SmartCollectionCardItem {
        SmartCollectionCardItem(
            repo: repo,
            topics: repo.topicsArray,
            paginationIndex: index,
            status: viewModel.readStatus(for: repo.id),
            userTags: tags,
            health: healthSnapshots[repo.id],
            isSelected: selectedID == repo.id,
            collectionKind: collectionKind
        )
    }

    private func cancelHealthLoad() {
        loadHealthTask?.cancel()
        loadHealthTask = nil
        isLoadingHealth = false
    }

    /// 每张卡只上报可见性，容器更新分页边界，避免每次追加让已挂载卡片各自比较分页身份。
    private func setCardVisibility(_ isVisible: Bool, id repoID: Int64) {
        if !isVisible {
            guard visibility.ids.remove(repoID) != nil else { return }
            updateVisiblePaginationIndex()
            return
        }
        guard masonryItemsByID[repoID] != nil, visibility.ids.insert(repoID).inserted else { return }
        updateVisiblePaginationIndex()
        scheduleHealthLoad()
    }

    private func updateVisiblePaginationIndex() {
        let lastVisible = visibility.ids.lazy.compactMap { self.masonryItemsByID[$0]?.paginationIndex }.max() ?? -1
        let index = ListPaginationPolicy.shouldPrefetch(
            appearingIndex: lastVisible, itemCount: repos.count, hasMore: true
        ) ? lastVisible : -1
        if paginationVisibleIndex != index { paginationVisibleIndex = index }
    }

    private func updateScrollPhase(_ phase: ScrollPhase) {
        let isActive = phase != .idle
        guard isActive != isScrollActive else { return }
        isScrollActive = isActive

        if isActive { cancelHealthLoad() } else { scheduleHealthLoad() }
    }

    /// 一个停滚窗口合并一次查询。开始读取时重新取视口，换集、换号与继续滚动取消旧窗口。
    private func scheduleHealthLoad() {
        guard !isScrollActive, loadHealthTask == nil,
              !visibility.ids.isSubset(of: healthResolvedRepoIDs),
              let revision = masonryItemsRevision else { return }
        loadHealthTask = Task { @MainActor in
            try? await Task.sleep(for: Self.healthLoadDebounce)
            guard !Task.isCancelled else { return }
            guard revision == viewModel.itemsRevision else {
                loadHealthTask = nil
                return
            }
            let missing = visibility.ids.subtracting(healthResolvedRepoIDs)
            guard !missing.isEmpty else {
                loadHealthTask = nil
                return
            }
            isLoadingHealth = true
            var didLoad = false
            defer {
                if !Task.isCancelled {
                    loadHealthTask = nil
                    isLoadingHealth = false
                    if didLoad { scheduleHealthLoad() }
                }
            }

            do {
                let loaded = try await dependencies.repoHealthRepository.snapshots(for: Array(missing))
                guard !Task.isCancelled, revision == viewModel.itemsRevision else { return }
                healthSnapshots.merge(loaded) { _, new in new }
                healthResolvedRepoIDs.formUnion(missing)
                applyHealthSnapshots(loaded)
                didLoad = true
            } catch {
                guard !Task.isCancelled else { return }
                AppLog.database.warning("Smart Collection detail health load failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Health 回填只修改命中的卡片快照。没有记录的 ID 仍进入 resolved 集合，避免反复查询。
    private func applyHealthSnapshots(_ loaded: [Int64: RepoHealthSnapshot]) {
        for (repoID, snapshot) in loaded {
            masonryItemsByID[repoID]?.health = snapshot
        }
    }
}

private struct SmartCollectionRepoCard: View {
    private static let sectionSpacing: CGFloat = 6
    private static let chipRowSpacing: CGFloat = 4
    private static let selectedLeadingInset: CGFloat = 5

    let item: SmartCollectionCardItem
    /// 由 panel 按列宽一次算出；卡片不得再用 GeometryReader 反向读取自身宽度。
    let chipAvailableWidth: CGFloat
    let isScrollActive: Bool
    let onVisibilityChange: (Bool) -> Void

    @Environment(AppDependencies.self) private var dependencies
    @Environment(HomeViewModel.self) private var viewModel
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    @State private var isAddingToLibrary = false
    @State private var isVisible = false

    private var forkTint: Color {
        StatSemanticColor.fork.resolved(colorScheme: colorScheme)
    }

    private var watchersTint: Color {
        StatSemanticColor.watchers.resolved(colorScheme: colorScheme)
    }

    /// Issues 沿用语义红，但略降饱和，列表胶囊不抢眼。
    private var issuesTint: Color {
        StatSemanticColor.issues.resolved(colorScheme: colorScheme)
    }

    private var repo: Repo { item.repo }
    private var topics: [String] { item.topics }
    private var status: RepoStatus { item.status }
    private var userTags: [Tag] { item.userTags }
    private var health: RepoHealthSnapshot? { item.health }
    private var isSelected: Bool { item.isSelected }
    private var collectionKind: SmartCollectionKind? { item.collectionKind }
    /// 选中态的额外 leading inset 属于单卡状态，放在卡片内部计算，避免 panel 观察所有卡片的选中态。
    private var resolvedChipAvailableWidth: CGFloat {
        max(0, chipAvailableWidth - (isSelected ? Self.selectedLeadingInset : 0))
    }

    private var accentColor: Color {
        if let language = repo.language, !language.isEmpty {
            return LanguageColor.color(for: language)
        }
        return .accentColor
    }

    var body: some View {
        RepoRowSurface(isSelected: isSelected, accentColor: accentColor) {
            VStack(alignment: .leading, spacing: Self.sectionSpacing) {
                header
                description
                topicAndTagArea
                statsRow
                footer
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
        // LazyVStack 会预建屏外卡片，只给真正进入视口且停稳的卡片补查。
        .onScrollVisibilityChange(threshold: 0.1) { visible in
            isVisible = visible
            onVisibilityChange(visible)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 9) {
            // 头像单独做 GitHub 跳转，避免与卡片选中手势嵌套 Button。
            Button {
                if let url = RepoExternalLinks.repo(repo) {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                RemoteAvatar(
                    urlString: repo.ownerAvatar ?? RepoAvatarURL.from(owner: repo.owner),
                    size: 32,
                    fallbackSymbol: "shippingbox.circle.fill"
                )
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .pressableHover()
            .help("repo.openOnGithub")

            VStack(alignment: .leading, spacing: 3) {
                Text(repo.fullName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 6) {
                    if let language = repo.language, !language.isEmpty {
                        LanguageBadge(language: language, style: .compact)
                    }
                    stateBadge
                }
            }

            Spacer(minLength: 6)

            if let healthBadge = health?.badgeData {
                RepoHealthBadge(data: healthBadge)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .frame(height: 36, alignment: .top)
        .clipped()
    }

    @ViewBuilder
    private var description: some View {
        if let description = repo.description, !description.isEmpty {
            Text(description)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text("smartCollections.panel.noDescription")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var topicAndTagArea: some View {
        let tagChips = userTags.prefix(3).map { tag in
            SmartCollectionInfoChip(
                text: tag.name,
                helpText: tag.name,
                icon: tag.icon ?? "tag",
                tint: Color(hex: tag.color ?? TagColorPalette.defaultHex) ?? .accentColor
            )
        }

        if !topics.isEmpty || !tagChips.isEmpty {
            VStack(alignment: .leading, spacing: Self.chipRowSpacing) {
                if !topics.isEmpty {
                    SmartCollectionMeasuredChipRow(
                        chips: topics.map { topic in
                            SmartCollectionInfoChip(
                                text: topic,
                                helpText: topic,
                                icon: "number",
                                tint: .secondary
                            )
                        },
                        availableWidth: resolvedChipAvailableWidth
                    )
                }
                if !tagChips.isEmpty {
                    SmartCollectionMeasuredChipRow(
                        chips: tagChips,
                        availableWidth: resolvedChipAvailableWidth
                    )
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
        }
    }

    /// 与 Manage `UnifiedRepoRow` chip 行对齐：Stars / Forks / Watchers / Issues 单行横排。
    private var statsRow: some View {
        HStack(spacing: 8) {
            StarsBadge(
                count: dependencies.starredRegistry.displayedStarsCount(
                    base: repo.starsCount,
                    ghRepoId: repo.id
                ),
                style: .full
            )
            MetaBadge(businessIcon: .forkCount, text: repo.forksCount.formattedShort, tint: forkTint)
            RepoSubscriberCountView(repo: repo, loadsIfMissing: isVisible && !isScrollActive) { count in
                MetaBadge(systemImage: "eye", text: count?.formattedShort ?? "-", tint: watchersTint)
            }
            MetaBadge(
                systemImage: "exclamationmark.circle",
                text: (repo.openIssuesCount ?? 0).formattedShort,
                tint: issuesTint
            )
            if let accessIndicator {
                MetaBadge(
                    systemImage: accessIndicator.systemImage,
                    text: accessIndicator.text,
                    tint: .red
                )
            }
            if let unmaintainedIndicator {
                MetaBadge(
                    systemImage: unmaintainedIndicator.systemImage,
                    text: unmaintainedIndicator.text,
                    tint: .red
                )
            }
            Spacer(minLength: 0)
            if collectionKind == .outsideLibraryStars {
                addToLibraryButton
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var accessIndicator: (systemImage: String, text: String)? {
        guard repo.accessState == .unavailable else { return nil }
        return ("exclamationmark.octagon", String.l10n("repo.access.unavailable"))
    }

    /// 未入库 Stars 专属操作：复用详情页 ❤️ 视觉；成功写入后刷新当前集合，让卡片从列表消失。
    private var addToLibraryButton: some View {
        LibraryToggleButton(isSaved: false, isWorking: isAddingToLibrary) {
            Task { await addToLibrary() }
        }
    }

    private func addToLibrary() async {
        guard !isAddingToLibrary else { return }
        guard dependencies.authSession.state.isAuthenticated else {
            dependencies.authSession.requestLoginSheet()
            return
        }
        guard repo.id > 0 else { return }

        isAddingToLibrary = true
        defer { isAddingToLibrary = false }

        do {
            _ = try await dependencies.repoRepository.upsertRepoMetadataForLibrary(repo: repo, syncedAt: Date())
            try await dependencies.repoNoteRepository.updateLibraryState(repoId: repo.id, state: .inLibrary)
            viewModel.applyLibraryStateChange(repoId: repo.id, state: .inLibrary)
            await viewModel.refreshSidebar()
            await viewModel.reloadItems(forceRefresh: true)
        } catch {
            AppLog.database.error("Smart Collection add to library failed repo=\(repo.fullName, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
        }
    }

    /// 「维护停滞」集合命中原因：归档走 archivebox + 已归档文案，久未更新走 clock + 集合标题。
    private var unmaintainedIndicator: (systemImage: String, text: String)? {
        guard collectionKind == .unmaintained else { return nil }
        if repo.isArchived {
            return ("archivebox", String.l10n("repo.archived"))
        }
        return ("clock.badge.exclamationmark", String.l10n("smartCollections.unmaintained.title"))
    }

    @ViewBuilder
    private var footer: some View {
        let pushedAtText = item.pushedAt.map { RelativeTimeText.pastEvent($0, locale: locale) }
        let showsHealth = health.map { $0.fetchStatus != .failed } == true
        if showsHealth
            || (repo.isArchived && collectionKind != .unmaintained)
            || repo.isFork
            || pushedAtText != nil {
            HStack(alignment: .center, spacing: 8) {
                if let health, health.fetchStatus != .failed {
                    healthDimensionStrip(health)
                } else if repo.isArchived, collectionKind != .unmaintained {
                    // 维护停滞：归档标识已上移到 stats 行红色徽章，footer 不再重复。
                    ArchivedBadge(iconOnly: true)
                } else if repo.isFork {
                    MetaBadge(
                        businessIcon: .forkedRepository,
                        text: "Fork",
                        tint: StatSemanticColor.forked.resolved(colorScheme: colorScheme)
                    )
                }

                Spacer(minLength: 8)

                if let pushedAt = pushedAtText {
                    Label(pushedAt, systemImage: "clock")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    @ViewBuilder
    private var stateBadge: some View {
        switch status {
        case .unread:
            Circle()
                .fill(Color.accentColor)
                .frame(width: 7, height: 7)
                .accessibilityLabel(Text("repo.status.unread"))
        case .using:
            // 与详情页 RepoNotesSection / 主窗口 RepoStatusChip 同源：checkmark.seal.fill
            MetaBadge(systemImage: "checkmark.seal.fill", text: String.l10n("repo.status.using"), tint: .accentColor)
        case .read:
            EmptyView()
        }
    }

    private func healthDimensionStrip(_ snapshot: RepoHealthSnapshot) -> some View {
        HStack(spacing: 4) {
            healthDot(snapshot.maintenanceScore, color: .blue)
            healthDot(snapshot.popularityScore, color: .green)
            healthDot(snapshot.qualityScore, color: .purple)
            healthDot(snapshot.securityScore, color: .orange)
        }
        .help("repoHealth.score.overall")
    }

    private func healthDot(_ score: Double, color: Color) -> some View {
        Capsule()
            .fill(color.opacity(max(0.22, min(score / 100, 1))))
            .frame(width: 18, height: 5)
    }
}

private struct SmartCollectionInfoChip: Identifiable {
    var id: String { "\(icon)|\(text)" }
    let text: String
    let helpText: String
    let icon: String
    let tint: Color
}

/// chip 行需要按真实像素宽度裁剪：字符数不能代表 chip 宽度，必须把字体、图标和 padding 一起算进去。
private struct SmartCollectionMeasuredChipRow: View {
    private static let rowHeight: CGFloat = 18
    private static let chipSpacing: CGFloat = 6
    private static let chipIconWidth: CGFloat = 8
    private static let chipTextSpacing: CGFloat = 3
    private static let chipHorizontalPadding: CGFloat = 14
    private static let overflowText = "..."
    /// topic/tag 文本在整个进程内高度复用。NSCache 用空间换主线程字符串测量时间，
    /// countLimit 防止长期运行时被无限制的远端 topic 文本撑大。
    private static let widthCache: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 4096
        return cache
    }()

    let chips: [SmartCollectionInfoChip]
    /// 由外层 panel 单向传入，避免每个 lazy cell 都参与宽度测量并形成布局反馈环。
    let availableWidth: CGFloat

    var body: some View {
        HStack(spacing: Self.chipSpacing) {
            ForEach(visibleChips) { chip in
                SmartCollectionCompactInfoChip(
                    icon: chip.icon,
                    text: chip.text,
                    helpText: chip.helpText,
                    tint: chip.tint
                )
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Self.rowHeight)
        .clipped()
    }

    /// 从左到右贪心填充 chip，并为未展示的剩余 chip 预留一个 `...` chip。
    private var visibleChips: [SmartCollectionInfoChip] {
        let decision = SmartCollectionChipLayoutPolicy.resolve(
            chipWidths: chips.map { Self.chipWidth(text: $0.text) },
            availableWidth: availableWidth,
            spacing: Self.chipSpacing,
            overflowWidth: Self.chipWidth(text: Self.overflowText)
        )
        var visible = Array(chips.prefix(decision.visibleChipCount))
        guard decision.showsOverflow else { return visible }

        let omittedText = chips
            .dropFirst(decision.visibleChipCount)
            .map(\.helpText)
            .joined(separator: ", ")
        visible.append(Self.overflowChip(helpText: omittedText))
        return visible
    }

    private static func overflowChip(helpText: String) -> SmartCollectionInfoChip {
        SmartCollectionInfoChip(text: overflowText, helpText: helpText, icon: "ellipsis", tint: .secondary)
    }

    private static func chipWidth(text: String) -> CGFloat {
        let key = text as NSString
        if let cached = widthCache.object(forKey: key) {
            return CGFloat(cached.doubleValue)
        }
        let font = NSFont.systemFont(ofSize: 11, weight: .medium)
        let textWidth = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        let width = chipIconWidth + chipTextSpacing + textWidth + chipHorizontalPadding
        widthCache.setObject(NSNumber(value: Double(width)), forKey: key)
        return width
    }
}

/// 右栏集合卡片专用 chip。列宽由 Masonry 约束，过长文案在胶囊内截断，行容器 `.clipped()` 防溢出。
private struct SmartCollectionCompactInfoChip: View {
    let icon: String
    let text: String
    let helpText: String
    let tint: Color

    var body: some View {
        HStack(spacing: 3) {
            TagIconView(identifier: icon, size: 8, weight: .medium, fallback: "tag")
                .frame(width: 8)
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(tint.opacity(0.12), in: Capsule())
        .fixedSize(horizontal: true, vertical: false)
        .clipped()
        .help(helpText)
    }
}

private struct SmartCollectionCardSkeletonMasonry: View {
    let columnCount: Int
    let spacing: CGFloat

    private struct SkeletonItem: Identifiable {
        let id: Int
        let variant: Int
    }

    var body: some View {
        SkeletonAnimatedPhase { phase in
            SmartCollectionMasonryStack(
                items: (0..<8).map { SkeletonItem(id: $0, variant: $0 % 3) },
                columnCount: columnCount,
                spacing: spacing
            ) { item in
                SmartCollectionCardSkeleton(
                    phase: phase,
                    phaseOffset: Double(item.id) * 0.08,
                    variant: item.variant
                )
            }
        }
    }
}

private struct SmartCollectionCardSkeleton: View {
    let phase: Double
    let phaseOffset: Double
    /// 0/1/2 三种骨架高度，瀑布流加载时视觉更接近真实参差卡片。
    let variant: Int

    @Environment(\.colorScheme) private var colorScheme

    private var palette: SkeletonPalette {
        SkeletonPalette.forColorScheme(colorScheme)
    }

    var body: some View {
        RepoRowSurface(isSelected: false, accentColor: .accentColor) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 9) {
                    SkeletonBlock(width: 32, height: 32, cornerRadius: 16, phase: phase, phaseOffset: phaseOffset, palette: palette)
                    VStack(alignment: .leading, spacing: 5) {
                        SkeletonBlock(width: 150, height: 13, phase: phase, phaseOffset: phaseOffset, palette: palette)
                        SkeletonBlock(width: 92, height: 10, phase: phase, phaseOffset: phaseOffset + 0.05, palette: palette)
                    }
                    Spacer()
                    SkeletonBlock(width: 54, height: 18, cornerRadius: 9, phase: phase, phaseOffset: phaseOffset + 0.1, palette: palette)
                }

                SkeletonBlock(maxWidth: .infinity, height: 11, phase: phase, phaseOffset: phaseOffset + 0.1, palette: palette)
                if variant >= 1 {
                    SkeletonBlock(maxWidth: .infinity, height: 11, phase: phase, phaseOffset: phaseOffset + 0.14, palette: palette)
                }
                if variant >= 2 {
                    SkeletonBlock(maxWidth: .infinity, height: 11, phase: phase, phaseOffset: phaseOffset + 0.16, palette: palette)
                }

                if variant != 1 {
                    HStack(spacing: 6) {
                        SkeletonBlock(width: 54, height: 18, cornerRadius: 9, phase: phase, phaseOffset: phaseOffset + 0.2, palette: palette)
                        SkeletonBlock(width: 48, height: 18, cornerRadius: 9, phase: phase, phaseOffset: phaseOffset + 0.22, palette: palette)
                    }
                }

                HStack(spacing: 6) {
                    SkeletonBlock(width: 54, height: 18, cornerRadius: 9, phase: phase, phaseOffset: phaseOffset + 0.28, palette: palette)
                    SkeletonBlock(width: 48, height: 18, cornerRadius: 9, phase: phase, phaseOffset: phaseOffset + 0.3, palette: palette)
                    SkeletonBlock(width: 42, height: 18, cornerRadius: 9, phase: phase, phaseOffset: phaseOffset + 0.32, palette: palette)
                }

                SkeletonBlock(width: 72, height: 5, cornerRadius: 3, phase: phase, phaseOffset: phaseOffset + 0.36, palette: palette)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
    }
}
