//
//  SemanticIndexBuilder.swift
//  Starcat
//
//  后台慢速预拉 + 全量重建服务（详见 `docs/3-设计/详细设计/26-向量搜索改进.md` § 3.1 / 4.2）。
//
//  模块职责：
//  - 给 Settings UI 的"开始预拉 / 暂停 / 全量重建"按钮提供后端实现；
//  - 顺序处理指定范围内的 repo 列表（默认 starred + 知识库并集）：
//      ① 按需懒补全 README Markdown（`ReadmeAPI.refreshMarkdownIfNeeded`）
//      ② 调用 `SemanticSearchService.refreshIndexIfChanged` 走 diff 判定后重建向量
//  - 严格限速：GitHub README 拉取 ≤ 4500 次/h（设计文档：留 500 buffer 给同步流程）；
//  - 暴露 `@Observable` 进度 / 状态字段，UI 可直接 binding；
//  - 暂停 / 恢复：基于 Task.cancel + 内部 paused 标志的协作式停止。
//
//  关键约束：
//  - **README 串行 + Embedding 批量**：README 拉取受 GitHub rate limit 约束，仍逐个 repo
//    补 Markdown；Embedding 不受这个限速约束，按小批量提交给 `SemanticSearchService`，
//    让 provider 的 batch endpoint 与本地 snapshot 准备都能摊薄开销。
//  - **限速实现**：只有 `refreshMarkdownIfNeeded` 返回 `.updated`（这次真的打了 GitHub）
//    才 sleep `intervalMillis` 毫秒（默认 800ms ≈ 4500/h）。本地已有 Markdown、无 HTML
//    行而跳过、404 / 失败都不睡，避免 2000 仓缓存命中还空转半小时。
//    用 Task.sleep 而非外部计时器，让 cancel 立即生效。
//  - **错误隔离**：单个 repo 失败 → 累加 `failureCount`，继续下一个，不打断整体进度。
//  - **MainActor**：与 SemanticSearchService 一致，避免跨 actor 跳转。
//

import Foundation

/// 预拉 / 全量重建任务的运行状态（UI 用）。
///
/// 状态切换规则：
/// - 初始 / 完全重置后 → `.idle`
/// - 用户点开始 / 全量重建 → `.running`
/// - 用户点暂停 → `.paused`（保留 `processed` / `total`，可由 resume 续跑）
/// - 执行完成且**至少有一条实际重建** → `.completed(processed, total)`
/// - 执行完成且**所有条目都被 diff 跳过**（无任何 embedding API 调用）→
///   `.alreadyUpToDate(total)`，UI 渲染为绿色 ✓ 徽章 + "已是最新（共 N 个仓库）"
///   友好提示。引入这个独立状态而不是复用 `.completed` 的目的，是让 UI 能
///   精确区分"全部跳过"和"实际重建过"两种语义——之前两种都显示"已完成 N / N"
///   灰色小字，用户点了开始预拉后看到 UI 短暂切换却没有明确成功反馈，体感像
///   "闪烁了一下"（dong4j 2026-06-13 反馈）。
/// - 执行中抛错 → `.failed(message)`
enum SemanticIndexBuilderStatus: Equatable, Sendable {
    case idle
    case running
    case paused
    case completed(processed: Int, total: Int)
    /// 全部条目都被 diff 阈值跳过，没有任何实际 embedding API 调用。
    /// UI 渲染为绿色 checkmark.circle.fill + "已是最新（共 N 个仓库）"。
    case alreadyUpToDate(total: Int)
    case failed(message: String)
}

/// 最近一次预拉 / 全量重建的落盘快照。
///
/// `SemanticIndexBuilder.status` 只活在进程里，关设置页或重启后会回到 `.idle`，
/// 设置页必须靠这份记录回答「上次拉取是什么时候、结果如何」。
struct SemanticIndexPrefetchLastRun: Codable, Equatable, Sendable {
    enum Outcome: String, Codable, Sendable {
        case completed
        case alreadyUpToDate
        case failed
    }

    var finishedAt: Date
    var processed: Int
    var total: Int
    var failures: Int
    var outcome: Outcome
    var failureMessage: String?
}

/// 当前 embedding 模型在候选仓（Star + 知识库）里的向量覆盖率。
///
/// 这是库存，不是一次刷新任务的 `processed/total`。Search Center 底栏空闲态用它。
struct SemanticIndexCoverage: Equatable, Sendable {
    let indexed: Int
    let total: Int
}

/// Search Center 底栏向量 chip 的展示阶段。
///
/// `hidden`：覆盖率还没查过，避免先闪「未就绪」再跳到 1807/2037。
enum SemanticIndexFooterPhase: Equatable, Sendable {
    case hidden
    case refreshing(processed: Int, total: Int)
    case coverage(indexed: Int, total: Int)
    case notReady

    static func resolve(
        isIndexing: Bool,
        progress: (processed: Int, total: Int)?,
        coverage: SemanticIndexCoverage?
    ) -> SemanticIndexFooterPhase {
        if isIndexing, let progress {
            return .refreshing(processed: progress.processed, total: progress.total)
        }
        guard let coverage else { return .hidden }
        if coverage.indexed <= 0 {
            return .notReady
        }
        return .coverage(indexed: coverage.indexed, total: coverage.total)
    }

    var isRefreshing: Bool {
        if case .refreshing = self { return true }
        return false
    }
}

/// 语义索引候选范围。
///
/// `all` 是后台预拉的默认值：Starred 和知识库都属于用户主动维护的长期上下文。
/// 后续搜索 UI / MCP 暴露范围参数时也复用这三个语义，避免各入口各自发明一套命名。
enum SemanticIndexScope: String, CaseIterable, Sendable {
    /// 只索引当前 GitHub 已 star 的 repo。
    case starred
    /// 只索引 Starcat 私有知识库 repo，包含未 star 但已入库的 repo。
    case knowledge
    /// 索引 starred 与知识库并集，按 repo id 去重。
    case all

    static func mergeStarredAndKnowledge(starred: [Repo], knowledge: [Repo]) -> [Repo] {
        var seenIDs = Set<Int64>()
        var merged: [Repo] = []
        merged.reserveCapacity(starred.count + knowledge.count)

        for repo in starred + knowledge where seenIDs.insert(repo.id).inserted {
            merged.append(repo)
        }
        return merged
    }

    static func selectCandidates(scope: SemanticIndexScope, starred: [Repo], knowledge: [Repo]) -> [Repo] {
        switch scope {
        case .starred:
            return starred.filter { $0.accessState == .accessible }
        case .knowledge:
            return knowledge.filter { $0.accessState == .accessible }
        case .all:
            return mergeStarredAndKnowledge(starred: starred, knowledge: knowledge)
                .filter { $0.accessState == .accessible }
        }
    }
}

@MainActor
@Observable
final class SemanticIndexBuilder {

    // MARK: - 可观察状态（UI binding 用）

    /// 当前运行状态。idle → running ⇄ paused → completed / failed。
    private(set) var status: SemanticIndexBuilderStatus = .idle

    /// 已处理的 repo 数（含成功与失败）。
    private(set) var processed: Int = 0

    /// 计划处理的总 repo 数（开始任务时一次性确定）。
    private(set) var total: Int = 0

    /// 失败的 repo 数（单条失败不打断流程，但累加到这里供 UI 显示）。
    private(set) var failures: Int = 0

    /// 被 diff 阈值跳过、没有实际调 embedding API 的 repo 数（2026-06-13 dong4j
    /// 反馈"开始预拉闪烁"改造）。
    ///
    /// 用途：完成时如果 `skipped == total && failures == 0`，说明本次预拉**没干活儿**，
    /// 把状态设为 `.alreadyUpToDate(total)` 而非 `.completed(processed, total)`，
    /// UI 渲染为绿色 ✓ 友好提示而不是灰色"已完成 N / N"。
    ///
    /// 与 `processed` 的关系：`processed` 是"遍历完成的 repo 数"（含跳过 + 重建 + 失败），
    /// `skipped` 仅计"diff 判定不需要重建"那一类。`processed - skipped - failures` =
    /// 实际重建数。
    private(set) var skipped: Int = 0

    // MARK: - 依赖

    private let repoRepository: any RepoRepositoryProtocol
    private let readmeAPI: ReadmeAPI
    private let semanticSearchService: SemanticSearchService
    private let settings: AppSettings
    private let scope: SemanticIndexScope

    /// 单条真正打到 GitHub 的 README 拉取之间的限速间隔（毫秒）。
    /// 默认 800ms ≈ 4500 req/h，留 500 给同步流程；本地命中不走这个间隔。
    private let intervalMillis: Int

    /// Embedding 重建批大小。
    ///
    /// 与 `SemanticSearchService` 默认 batchSize 保持一致：32 足以显著减少逐仓库请求开销，
    /// 又不会把单次 prompt payload 做得过大，适合 OpenAI-compatible provider。
    private let embeddingChunkSize = 32

    private var runningTask: Task<Void, Never>?
    private var isChangingAccount = false
    private var completedRepoIDs: Set<Int64> = []
    private var forceIndexing = false

    init(
        repoRepository: any RepoRepositoryProtocol,
        readmeAPI: ReadmeAPI,
        semanticSearchService: SemanticSearchService,
        settings: AppSettings,
        scope: SemanticIndexScope = .all,
        intervalMillis: Int = 800
    ) {
        self.repoRepository = repoRepository
        self.readmeAPI = readmeAPI
        self.semanticSearchService = semanticSearchService
        self.settings = settings
        self.scope = scope
        self.intervalMillis = intervalMillis
    }

    // MARK: - Public 操作

    /// 启动预拉（按 diff 判定，已索引且 diff 未超阈值的 repo 会被跳过）。
    /// 已在运行 → 直接 no-op；已暂停 → 走 `resume` 行为。
    func start() {
        if case .running = status {
            return
        }
        if case .paused = status {
            resume()
            return
        }
        run(force: false, restarting: true)
    }

    /// 暂停（合作式）：保留 `processed` / `total`，可由 `resume` 续跑。
    func pause() {
        guard case .running = status else { return }
        runningTask?.cancel()
        status = .paused
    }

    /// 暂停中止正在准备的批次，恢复从已完成的仓库 ID 往后继续。
    func resume() {
        guard case .paused = status else { return }
        run(force: forceIndexing, restarting: false)
    }

    /// 全量重建：忽略 diff 阈值，当前语义索引范围内所有 repo 都重新调一次 embedding API。
    ///
    /// 调用方应已通过 Settings UI 弹出"危险操作"确认对话框（API 配额成本高）。
    /// 与 `start` 共用 task；如果有在跑的 task 会先 cancel。
    func rebuildAll() {
        runningTask?.cancel()
        run(force: true, restarting: true)
    }

    /// 完全取消并重置状态（设置页关闭 / 用户登出时调用）。
    func cancel() {
        runningTask?.cancel()
        resetProgress()
        status = .idle
    }

    func prepareForAccountChange() async {
        isChangingAccount = true
        let running = runningTask
        cancel()
        await running?.value
        runningTask = nil
    }

    func finishAccountChange() {
        isChangingAccount = false
    }

    // MARK: - Private

    private func resetProgress() {
        processed = 0
        failures = 0
        skipped = 0
        total = 0
        completedRepoIDs.removeAll()
    }

    /// 同一轮 SwiftUI 回调可能多次 start，立即占位，等被取消的旧作业真实退出才启动替代任务。
    private func run(force: Bool, restarting: Bool) {
        guard !isChangingAccount else { return }
        if restarting { resetProgress() }
        forceIndexing = force
        status = .running
        let previousTask = runningTask
        runningTask = Task { @MainActor [weak self] in
            await previousTask?.value
            guard !Task.isCancelled, let self else { return }
            let diagnostic = DiagnosticOperation(category: "semantic-index", name: "rebuild")
            await DiagnosticContext.$current.withValue(diagnostic) {
                await self.execute(force: force, diagnostic: diagnostic)
            }
            diagnostic.finish(Task.isCancelled ? .cancelled : .succeeded)
        }
    }

    private func execute(force: Bool, diagnostic: DiagnosticOperation) async {
        // `status = .running` 已在 `run()` 同步设过；这里不再重复设置，
        // 避免抹掉 pause() 在 fetchAllStarred 期间设的 .paused（边界 case：
        // pause() 在 await 期间触发 → Task.isCancelled 命中 → catch 块或下方
        // 提前 return 路径，详见循环里两处 `Task.isCancelled` 兜底）。
        var requestedIDs: [Int64] = []
        var lastFailure: (any Error)?
        do {
            let repos = try await fetchRepos(scope: scope)
            try Task.checkCancellation()

            requestedIDs = repos.map(\.id)
            // 恢复时重新读取权限范围，从已提交的 ID 续跑。库中的插入或重排不会跳过未处理仓库。
            total = processed + repos.lazy.filter { !self.completedRepoIDs.contains($0.id) }.count
            for start in stride(from: 0, to: repos.count, by: embeddingChunkSize) {
                try Task.checkCancellation()
                let end = min(start + embeddingChunkSize, repos.count)
                let chunk = repos[start..<end].filter { !completedRepoIDs.contains($0.id) }
                guard !chunk.isEmpty else { continue }

                for repo in chunk {
                    try Task.checkCancellation()
                    let fetchedMarkdown = await refreshMarkdownForIndexing(repo)
                    // 限速只保护 GitHub：本地命中 / 跳过不能按仓 sleep。
                    if fetchedMarkdown, intervalMillis > 0 {
                        try await Task.sleep(for: .milliseconds(intervalMillis))
                    }
                }

                let outcome = try await rebuildIndexChunk(chunk, force: force)
                try Task.checkCancellation()
                // 批次落库或确认跳过之后才能推进断点；暂停期间未完成的批次会重查。
                completedRepoIDs.formUnion(chunk.map(\.id))
                processed += chunk.count
                failures += outcome.failures
                skipped += outcome.skipped
                if let error = outcome.error { lastFailure = error }
            }

            if Task.isCancelled {
                // 区分"用户主动暂停" vs "外部 cancel 重置"。pause() 已经设了 .paused 状态，
                // 这里不要覆盖。cancel() 已经设了 .idle，同理。
                return
            }

            // **2026-06-13 dong4j 反馈"开始预拉闪烁"改造**：
            // 完成时如果所有条目都被 diff 阈值跳过（含 0 starred 这种边界 case），
            // 切到 `.alreadyUpToDate(total)` 让 UI 渲染绿色 ✓ 友好提示，而不是
            // 灰色"已完成 N / N"小字（无明确成功反馈，用户体感像点了个寂寞）。
            //
            // 判定条件 `skipped == processed && failures == 0`：
            //   - `skipped == processed`：所有被遍历的 repo 都没真重建（force=true 路径下
            //     `didRebuild` 永远为 true，所以这条只会在 force=false 路径触发）；
            //   - `failures == 0`：失败案例归到 `.completed` 让用户看到原始进度文字，
            //     避免"全部失败"被误显示成"已是最新"；
            //   - 不卡 `total > 0`：0 starred 也算"已是最新"（理论上 idle 用户场景，
            //     UI 显示"已是最新（共 0 个仓库）"逻辑自洽）。
            //
            // 力量重建（rebuildAll → force=true）走 `.completed` 是符合预期的——
            // 用户明确点了"全量重建"按钮，应该看到"已完成 N / N"反馈而不是"已是最新"。
            if skipped == processed && failures == 0 {
                status = .alreadyUpToDate(total: total)
                persistLastRun(outcome: .alreadyUpToDate)
            } else {
                status = .completed(processed: processed, total: total)
                persistLastRun(outcome: .completed)
            }
            if let lastFailure, !requestedIDs.isEmpty {
                let existingCount = try? await semanticSearchService.indexedCount(repoIDs: requestedIDs)
                // 读取旧索引也失败时不能声称有效回退；配置和权益仍由错误映射排除。
                UserFacingError.map(lastFailure, operation: "semanticIndex.rebuild", service: "Starcat",
                    impact: existingCount == nil || existingCount == 0 ? .blocked : .none,
                    summary: .searchUnavailable)
                    .record(category: "semantic-index", operation: "rebuild",
                            fields: ["errorCount": .integer(failures)])
                diagnostic.finish(.partial, error: lastFailure)
            }
        } catch {
            guard !Task.isCancelled else { return }
            AppLog.ai.error("SemanticIndexBuilder failed: \(error.localizedDescription, privacy: .public)")
            status = .failed(message: error.localizedDescription)
            persistLastRun(outcome: .failed, failureMessage: error.localizedDescription)
            let existingCount = try? await semanticSearchService.indexedCount(repoIDs: requestedIDs)
            let friendly = UserFacingError.map(
                error,
                operation: "semanticIndex.rebuild",
                service: "Starcat",
                impact: requestedIDs.isEmpty || existingCount == nil || existingCount == 0 ? .blocked : .none,
                summary: .searchUnavailable
            )
            if friendly.shouldRecordDiagnostic {
                friendly.record(category: "semantic-index", operation: "rebuild")
            }
            diagnostic.finish(.failed, error: error)
        }
    }

    /// 预拉结束立刻落盘，设置页下次打开才能读到时间和计数。暂停 / 取消不写。
    private func persistLastRun(outcome: SemanticIndexPrefetchLastRun.Outcome, failureMessage: String? = nil) {
        settings.semanticIndexLastPrefetch = SemanticIndexPrefetchLastRun(
            finishedAt: Date(),
            processed: processed,
            total: total,
            failures: failures,
            outcome: outcome,
            failureMessage: failureMessage
        )
    }

    private func fetchRepos(scope: SemanticIndexScope) async throws -> [Repo] {
        switch scope {
        case .starred:
            let starred = try await repoRepository.fetchAllStarred()
            return SemanticIndexScope.selectCandidates(scope: scope, starred: starred, knowledge: [])
        case .knowledge:
            let knowledge = try await repoRepository.fetchKnowledgeRepos()
            return SemanticIndexScope.selectCandidates(scope: scope, starred: [], knowledge: knowledge)
        case .all:
            let starred = try await repoRepository.fetchAllStarred()
            let knowledge = try await repoRepository.fetchKnowledgeRepos()
            return SemanticIndexScope.selectCandidates(scope: scope, starred: starred, knowledge: knowledge)
        }
    }

    /// 单仓库补全 README Markdown。
    ///
    /// Markdown 失败不计入 `failures`：snapshot 仍可走 HTML / metadata 兜底，embedding
    /// 是否需要重建由后续批量 `SemanticSearchService` 决定。
    /// - Returns: `true` 表示这次向 GitHub 拉取并落库了 Markdown，调用方才需要做 800ms 限速。
    @discardableResult
    private func refreshMarkdownForIndexing(_ repo: Repo) async -> Bool {
        let mdResult = await readmeAPI.refreshMarkdownIfNeeded(for: repo)
        switch mdResult {
        case .updated:
            return true
        case .failed(let error):
            AppLog.ai.warning("refreshMarkdownIfNeeded failed for \(repo.fullName, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        case .notModified, .notFound:
            return false
        }
    }

    /// 批量重建 / 按 diff 刷新 embedding。
    ///
    /// README 限速保护 GitHub，embedding 批次限制模型与数据库的在途资源。统计由完成批次统一发布。
    private func rebuildIndexChunk(
        _ repos: [Repo], force: Bool
    ) async throws -> (skipped: Int, failures: Int, error: (any Error)?) {
        // README 阶段可能刚核实仓库已经失联，提交 embedding 批次前重读最新状态。
        var accessible: [Repo] = []
        do {
            for repo in repos {
                try Task.checkCancellation()
                if let current = try await repoRepository.findById(repo.id), current.accessState == .accessible {
                    accessible.append(current)
                }
            }
        } catch {
            try Task.checkCancellation()
            return (0, repos.count, error)
        }
        try Task.checkCancellation()
        let inaccessibleCount = repos.count - accessible.count
        guard !accessible.isEmpty else { return (inaccessibleCount, 0, nil) }
        do {
            let rebuilt = try await semanticSearchService.refreshIndex(for: accessible, force: force)
            return (max(0, repos.count - rebuilt), 0, nil)
        } catch EntitlementGateError.requiresPro where !force {
            return (repos.count, 0, nil)
        } catch let error as AIEmbeddingError where !force && error.isConfigurationIssue {
            return (repos.count, 0, nil)
        } catch {
            try Task.checkCancellation()
            AppLog.ai.warning("Semantic index batch failed count=\(accessible.count, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return (inaccessibleCount, accessible.count, error)
        }
    }
}
