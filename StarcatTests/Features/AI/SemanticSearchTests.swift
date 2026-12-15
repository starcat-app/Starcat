//
//  SemanticSearchTests.swift
//  StarcatTests
//
//  AI 语义搜索本地逻辑测试。
//
//  覆盖范围：
//  - Float32 embedding 与 SQLite BLOB 之间的无损编解码；
//  - cosine similarity 的排序基础。
//
//  不覆盖真实 AI 网络调用：BYOK provider 会随用户配置变化，单测只验证 Starcat 本地可控逻辑。
//

import Testing
import Foundation
@testable import Starcat

@Suite("Semantic Search")
struct SemanticSearchTests {

    @Test("RepoEmbedding: Float32 BLOB 编解码保持数值")
    func embeddingBlobRoundTrip() {
        let vector: [Float] = [0.1, -0.2, 0.3, 1.0]
        let data = RepoEmbedding.encode(vector)
        #expect(RepoEmbedding.decode(data) == vector)
    }

    @Test("cosine similarity: 同向最高，正交为 0")
    func cosineSimilarity() {
        let same = SemanticSearchService.cosineSimilarity([1, 0, 0], [1, 0, 0])
        let orthogonal = SemanticSearchService.cosineSimilarity([1, 0, 0], [0, 1, 0])
        let opposite = SemanticSearchService.cosineSimilarity([1, 0], [-1, 0])

        #expect(abs(same - 1.0) < 0.0001)
        #expect(abs(orthogonal - 0.0) < 0.0001)
        #expect(abs(opposite + 1.0) < 0.0001)
    }

    @Test("Accelerate 余弦内核与 Double 标量基准保持一致")
    func acceleratedCosineMatchesScalarReference() {
        let lhs = (0..<1_024).map { Float(sin(Double($0) * 0.13)) }
        let rhs = (0..<1_024).map { Float(cos(Double($0) * 0.07)) }
        let accelerated = CosineSimilarityQuery(lhs).similarity(to: rhs)
        let dot = zip(lhs, rhs).reduce(0.0) { $0 + Double($1.0) * Double($1.1) }
        let lhsNorm = sqrt(lhs.reduce(0.0) { $0 + Double($1) * Double($1) })
        let rhsNorm = sqrt(rhs.reduce(0.0) { $0 + Double($1) * Double($1) })

        #expect(abs(accelerated - dot / (lhsNorm * rhsNorm)) < 0.000_001)
        #expect(CosineSimilarityQuery([]).similarity(to: []).isNaN)
        #expect(CosineSimilarityQuery([1, 0]).similarity(to: [1]).isNaN)
        #expect(CosineSimilarityQuery([0, 0]).similarity(to: [1, 0]).isNaN)
    }

    // MARK: - 2026-06-14 A+B 改造：纯函数级单测

    @Test("normalizeDisplayScore: 经验区间 [0.30, 0.95] 线性映射到 [0, 1]")
    func normalizeDisplayScore() {
        let f = SemanticSearchService.normalizeDisplayScore
        #expect(abs(f(0.30) - 0.0) < 0.0001, "下界 0.30 → 0%")
        #expect(abs(f(0.95) - 1.0) < 0.0001, "上界 0.95 → 100%")
        // 中间点：(0.625 - 0.30) / (0.95 - 0.30) = 0.5
        #expect(abs(f(0.625) - 0.5) < 0.0001)
        // 用户截图 case：cosine 0.68 → (0.68 - 0.30) / 0.65 ≈ 0.585
        #expect(abs(f(0.68) - 0.5846) < 0.001)
        // 旧默认阈值 0.75 cosine → ~0.692 displayScore
        #expect(abs(f(0.75) - 0.6923) < 0.001)
    }

    @Test("normalizeDisplayScore: 超出区间应被 clamp 到 [0, 1]")
    func normalizeDisplayScoreClamp() {
        let f = SemanticSearchService.normalizeDisplayScore
        #expect(f(0.0) == 0.0)
        #expect(f(-0.5) == 0.0)
        #expect(f(1.0) == 1.0)
        #expect(f(2.0) == 1.0)
    }

    @Test("normalizeDisplayScore: NaN 输入返回 0")
    func normalizeDisplayScoreNaN() {
        #expect(SemanticSearchService.normalizeDisplayScore(.nan) == 0)
    }

    @Test("tier(forDisplayScore:) 4 档边界")
    func tierBoundaries() {
        let f = SemanticSearchService.tier(forDisplayScore:)
        #expect(f(1.0) == 4)
        #expect(f(0.85) == 4)
        #expect(f(0.84) == 3)
        #expect(f(0.65) == 3)
        #expect(f(0.64) == 2)
        #expect(f(0.45) == 2)
        #expect(f(0.44) == 1)
        #expect(f(0.0) == 1)
    }

    @Test("hasLiteralMatch: fullName 子串命中（owner 单独不在 description 里也算）")
    func literalMatchFullName() {
        let repo = makeRepo(fullName: "google/guava", description: "java helpers", topics: nil)
        #expect(SemanticSearchService.hasLiteralMatch(repo: repo, query: "google"))
        #expect(SemanticSearchService.hasLiteralMatch(repo: repo, query: "guava"))
        #expect(SemanticSearchService.hasLiteralMatch(repo: repo, query: "google/guava"))
    }

    @Test("hasLiteralMatch: description 命中")
    func literalMatchDescription() {
        let repo = makeRepo(
            fullName: "vendor/tool",
            description: "fewer tokens, fewer tool calls, 100% local",
            topics: nil
        )
        // 用户截图核心 case：query 完整出现在 description
        #expect(SemanticSearchService.hasLiteralMatch(repo: repo, query: "fewer tokens, fewer tool calls, 100% local"))
        #expect(SemanticSearchService.hasLiteralMatch(repo: repo, query: "100% local"))
    }

    @Test("hasLiteralMatch: topics JSON 字符串命中")
    func literalMatchTopics() {
        let repo = makeRepo(fullName: "u/r", description: "x", topics: "[\"ai\",\"local-llm\"]")
        #expect(SemanticSearchService.hasLiteralMatch(repo: repo, query: "local-llm"))
        // topics 是 JSON 字符串，里面的引号 / 中括号也能被子串匹配，符合"字面命中"语义
        #expect(SemanticSearchService.hasLiteralMatch(repo: repo, query: "ai"))
    }

    @Test("hasLiteralMatch: 大小写不敏感")
    func literalMatchCaseInsensitive() {
        let repo = makeRepo(fullName: "Google/Guava", description: "Java Helpers", topics: nil)
        #expect(SemanticSearchService.hasLiteralMatch(repo: repo, query: "google"))
        #expect(SemanticSearchService.hasLiteralMatch(repo: repo, query: "JAVA"))
    }

    @Test("hasLiteralMatch: 完全无关 query 应返回 false")
    func literalMatchMiss() {
        let repo = makeRepo(fullName: "google/guava", description: "java helpers", topics: nil)
        #expect(!SemanticSearchService.hasLiteralMatch(repo: repo, query: "kubernetes"))
    }

    @Test("hasLiteralMatch: snapshot body 含 README 标题时也能字面命中")
    func literalMatchIndexedBody() {
        let repo = makeRepo(
            fullName: "starcat-app/starcat",
            description: "Native GitHub Stars Manager",
            topics: nil
        )
        let snapshot = IndexedSnapshot(
            body: "Starcat — Native GitHub Stars Manager & AI Knowledge Base for macOS",
            metadata: IndexedSnapshot.Metadata(fullName: repo.fullName, description: repo.description)
        )
        #expect(
            SemanticSearchService.hasLiteralMatch(
                repo: repo,
                query: "AI Knowledge Base for macOS",
                snapshot: snapshot
            )
        )
        #expect(
            !SemanticSearchService.hasLiteralMatch(
                repo: repo,
                query: "AI Knowledge Base for macOS"
            )
        )
    }

    @Test("常量约束：literal boost floor / fts boost weight 在合理范围")
    func constantsAreSane() {
        // literal boost 必须 ≥ displayScore 高档阈值 (4 星 = 0.85)
        // 否则字面命中也不一定显示 4★，违背"字面命中应是高度相关"的产品意图
        #expect(SemanticSearchService.literalBoostFloor >= 0.85)
        #expect(SemanticSearchService.literalBoostFloor <= 1.0)
        // fts boost 必须 < 经验区间跨度，否则会让弱相关被一路推到顶档
        let span = SemanticSearchService.displayScoreHighAnchor - SemanticSearchService.displayScoreLowAnchor
        #expect(SemanticSearchService.ftsBoostWeight < span)
        #expect(SemanticSearchService.ftsBoostWeight > 0)
    }

    @Test("query 向量缓存：同一句同一模型命中，换模型不命中")
    func queryEmbeddingCacheHitsSameQueryAndModel() {
        var cache = QueryEmbeddingSessionCache(limit: 8)
        let key = QueryEmbeddingSessionCache.Key(query: "AI Knowledge Base", model: "text-embedding-3-small")
        cache.store([0.1, 0.2], for: key)
        #expect(cache.value(for: key) == [0.1, 0.2])
        #expect(cache.value(for: .init(query: "AI Knowledge Base", model: "other-model")) == nil)
        #expect(cache.value(for: .init(query: "other query", model: "text-embedding-3-small")) == nil)
    }

    @Test("query 向量缓存：超出上限淘汰最久未用的 key")
    func queryEmbeddingCacheEvictsLeastRecent() {
        var cache = QueryEmbeddingSessionCache(limit: 2)
        cache.store([1], for: .init(query: "a", model: "m"))
        cache.store([2], for: .init(query: "b", model: "m"))
        #expect(cache.value(for: .init(query: "a", model: "m")) == [1])
        cache.store([3], for: .init(query: "c", model: "m"))
        #expect(cache.value(for: .init(query: "a", model: "m")) == [1])
        #expect(cache.value(for: .init(query: "b", model: "m")) == nil)
        #expect(cache.value(for: .init(query: "c", model: "m")) == [3])
    }

    @Test("search 查询阶段不补建索引，缺索引与零命中区分")
    @MainActor func searchDoesNotRebuildIndexAndDistinguishesMissingFromZeroHit() async throws {
        let defaults = UserDefaults(suiteName: "semantic-search-query-decoupling")!
        defaults.removePersistentDomain(forName: "semantic-search-query-decoupling")
        let settings = AppSettings(defaults: defaults)
        let model = "test-embedding-model"
        let repository = RecordingEmbeddingRepository()
        let service = SemanticSearchService(
            embeddingRepository: repository,
            settings: settings,
            queryClientOverride: StubEmbeddingClient(queryVector: [1, 0]),
            queryModelOverride: model
        )
        let repo = makeRepo(fullName: "starcat-app/starcat", description: "GitHub Stars Manager", topics: nil)

        await #expect(throws: SemanticSearchError.noVectors) {
            _ = try await service.search(query: "star manager", candidates: [repo])
        }
        #expect(await repository.upsertCount == 0)

        await repository.store([
            RepoEmbedding(
                repoId: repo.id,
                model: model,
                vector: [1],
                snapshotPayload: Data("{}".utf8),
                updatedAt: "2026-11-12T00:00:00Z"
            )
        ])
        let hits = try await service.search(query: "star manager", candidates: [repo])
        #expect(hits.isEmpty)
        #expect(await repository.upsertCount == 0)
    }

    // MARK: - P1-3（2026-11-22 性能专项）：打分 / 排序 / 截断调度出主 actor 的对拍回归

    /// 可复现伪随机向量（LCG）。对拍期望依赖「每次运行生成完全相同的样本」，
    /// System RandomNumberGenerator 会让失败不可复现；固定种子保证确定性。
    private func seededVector(seed: UInt64, dimension: Int) -> [Float] {
        var state = seed
        var vector = [Float](repeating: 0, count: dimension)
        for index in 0..<dimension {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            // 取高 24 位归一到 [-1, 1)；分量不会全零，幅度分布贴近真实 embedding。
            let normalized = Double((state >> 40) & 0xFF_FFFF) / Double(0xFF_FFFF)
            vector[index] = Float(normalized * 2 - 1)
        }
        return vector
    }

    @Test("P1-3: 5k 候选（混缺向量/坏向量/字面命中/FTS 加权）与纯函数基准逐位对拍")
    @MainActor func searchFiveThousandCandidatesMatchesReferenceRanking() async throws {
        let suiteName = "semantic-search-rank-parity"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let settings = AppSettings(defaults: defaults)
        let model = "test-embedding-model"
        let dimension = 16
        let queryVector = seededVector(seed: 1, dimension: dimension)
        let repository = RecordingEmbeddingRepository()
        let service = SemanticSearchService(
            embeddingRepository: repository,
            settings: settings,
            queryClientOverride: StubEmbeddingClient(queryVector: queryVector),
            queryModelOverride: model
        )

        let candidateCount = 5_000
        var candidates: [Repo] = []
        var stored: [RepoEmbedding] = []
        candidates.reserveCapacity(candidateCount)
        stored.reserveCapacity(candidateCount)
        for index in 1...candidateCount {
            let id = Int64(index)
            // 约六分之一候选的 description 携带 query 词，覆盖字面命中 boost 路径。
            let description = index % 6 == 0 ? "a needle in the haystack \(index)" : "unrelated description \(index)"
            candidates.append(makeRepo(
                fullName: "owner/repo-\(index)",
                description: description,
                topics: nil,
                id: id
            ))
            // 三类坏行交错混入：缺行（%7）、维度不符（%13）、零向量 → cosine NaN（%17）。
            if index % 7 == 0 {
                continue // 缺向量：库里根本没有这条
            }
            if index % 13 == 0 {
                stored.append(RepoEmbedding(repoId: id, model: model, vector: seededVector(seed: UInt64(index), dimension: 3), snapshotPayload: Data("{}".utf8), updatedAt: "2026-01-01T00:00:00Z"))
            } else if index % 17 == 0 {
                stored.append(RepoEmbedding(repoId: id, model: model, vector: [Float](repeating: 0, count: dimension), snapshotPayload: Data("{}".utf8), updatedAt: "2026-01-01T00:00:00Z"))
            } else {
                stored.append(RepoEmbedding(repoId: id, model: model, vector: seededVector(seed: UInt64(index), dimension: dimension), snapshotPayload: Data("{}".utf8), updatedAt: "2026-01-01T00:00:00Z"))
            }
        }
        await repository.store(stored)
        let ftsHitIDs = Set((1...candidateCount).map(Int64.init).filter { $0 % 11 == 0 })
        let query = "needle"

        let hits = try await service.search(query: query, candidates: candidates, ftsHitIDs: ftsHitIDs, limit: 200)

        // 独立重算期望排名：经由 internal 纯函数原语（cosineSimilarity / hasLiteralMatch /
        // normalizeDisplayScore / tier / reason）逐位重放同一公式，不镜像任何实现代码。
        // snapshotPayload 固定 "{}"（解码失败 → snapshot == nil），与实现内字面两分支结果一致。
        var expected: [(hit: SemanticSearchHit, sortScore: Double)] = []
        expected.reserveCapacity(candidateCount)
        var storedById: [Int64: RepoEmbedding] = [:]
        for row in stored {
            storedById[row.repoId] = row
        }
        for repo in candidates {
            guard let row = storedById[repo.id] else { continue }
            let vector = row.vector
            guard !vector.isEmpty, vector.count == queryVector.count else { continue }
            let cosine = SemanticSearchService.cosineSimilarity(queryVector, vector)
            guard cosine.isFinite else { continue }
            let literalHit = SemanticSearchService.hasLiteralMatch(repo: repo, query: query)
            let effectiveScore = literalHit ? max(cosine, SemanticSearchService.literalBoostFloor) : cosine
            let sortScore = effectiveScore + (ftsHitIDs.contains(repo.id) ? SemanticSearchService.ftsBoostWeight : 0)
            let displayScore = SemanticSearchService.normalizeDisplayScore(effectiveScore)
            expected.append((
                SemanticSearchHit(
                    repo: repo,
                    score: cosine,
                    displayScore: displayScore,
                    tier: SemanticSearchService.tier(forDisplayScore: displayScore),
                    reason: SemanticSearchService.reason(
                        for: repo,
                        query: query,
                        displayScore: displayScore,
                        literalHit: literalHit,
                        ftsHit: ftsHitIDs.contains(repo.id)
                    )
                ),
                sortScore
            ))
        }
        let expectedHits = expected.sorted { $0.sortScore > $1.sortScore }.prefix(200).map(\.hit)

        // 排名、条数与整个 hit（含 score / displayScore / tier / reason）全等。
        #expect(hits.map(\.repo.id) == expectedHits.map(\.repo.id))
        #expect(hits.count == 200)
        #expect(hits == expectedHits)
    }

    @Test("P1-3: sortScore 并列时保持候选输入顺序，FTS 加权命中排最前")
    @MainActor func searchKeepsCandidateOrderWhenScoresTie() async throws {
        let suiteName = "semantic-search-rank-tie"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let settings = AppSettings(defaults: defaults)
        let model = "test-embedding-model"
        let repository = RecordingEmbeddingRepository()
        let service = SemanticSearchService(
            embeddingRepository: repository,
            settings: settings,
            queryClientOverride: StubEmbeddingClient(queryVector: seededVector(seed: 43, dimension: 8)),
            queryModelOverride: model
        )
        // 5 个候选共用同一向量 → cosine 全同；卡片字段不含 query、不在 ftsHitIDs → sortScore 完全并列。
        let repos = (1...5).map { index in
            makeRepo(fullName: "owner/common-\(index)", description: "unrelated description", topics: nil, id: Int64(index))
        }
        let sharedVector = seededVector(seed: 42, dimension: 8)
        await repository.store(repos.map { repo in
            RepoEmbedding(repoId: repo.id, model: model, vector: sharedVector, snapshotPayload: Data("{}".utf8), updatedAt: "2026-01-01T00:00:00Z")
        })

        let ties = try await service.search(query: "needle", candidates: repos, ftsHitIDs: [], limit: 10)
        #expect(ties.map(\.repo.id) == repos.map(\.id))

        // 稳定排序下 FTS 加权的 id=3 排最前，其余并列者保持输入顺序 1, 2, 4, 5。
        let boosted = try await service.search(query: "needle", candidates: repos, ftsHitIDs: [3], limit: 10)
        #expect(boosted.map(\.repo.id) == [3, 1, 2, 4, 5])
    }

    @Test("P1-3: 缺向量 / 空向量 / 维度不符 / 零向量候选被跳过")
    @MainActor func searchSkipsInvalidEmbeddingRows() async throws {
        let suiteName = "semantic-search-rank-invalid"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let settings = AppSettings(defaults: defaults)
        let model = "test-embedding-model"
        let dimension = 8
        let repository = RecordingEmbeddingRepository()
        let service = SemanticSearchService(
            embeddingRepository: repository,
            settings: settings,
            queryClientOverride: StubEmbeddingClient(queryVector: seededVector(seed: 7, dimension: dimension)),
            queryModelOverride: model
        )
        // id 1 库里没有向量；id 2 空向量；id 3 维度不符；id 4 零向量（cosine NaN）；id 5 正常。
        let repos = (1...5).map { index in
            makeRepo(fullName: "owner/repo-\(index)", description: nil, topics: nil, id: Int64(index))
        }
        await repository.store([
            RepoEmbedding(repoId: 2, model: model, vector: [], snapshotPayload: Data("{}".utf8), updatedAt: "2026-01-01T00:00:00Z"),
            RepoEmbedding(repoId: 3, model: model, vector: seededVector(seed: 9, dimension: 3), snapshotPayload: Data("{}".utf8), updatedAt: "2026-01-01T00:00:00Z"),
            RepoEmbedding(repoId: 4, model: model, vector: [Float](repeating: 0, count: dimension), snapshotPayload: Data("{}".utf8), updatedAt: "2026-01-01T00:00:00Z"),
            RepoEmbedding(repoId: 5, model: model, vector: seededVector(seed: 8, dimension: dimension), snapshotPayload: Data("{}".utf8), updatedAt: "2026-01-01T00:00:00Z"),
        ])

        // id 4 即便有 FTS 加权也不能把无效向量捞回结果。
        let hits = try await service.search(query: "needle", candidates: repos, ftsHitIDs: [4], limit: 10)
        #expect(hits.map(\.repo.id) == [5])
    }

    @Test("P1-3: 已取消任务的搜索在打分阶段抛 CancellationError")
    @MainActor func searchThrowsCancellationWhenTaskAlreadyCancelled() async throws {
        let suiteName = "semantic-search-rank-cancel"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let settings = AppSettings(defaults: defaults)
        let model = "test-embedding-model"
        let repository = RecordingEmbeddingRepository()
        let service = SemanticSearchService(
            embeddingRepository: repository,
            settings: settings,
            queryClientOverride: StubEmbeddingClient(queryVector: seededVector(seed: 7, dimension: 8)),
            queryModelOverride: model
        )
        let repos = (1...3).map { index in
            makeRepo(fullName: "owner/repo-\(index)", description: nil, topics: nil, id: Int64(index))
        }
        await repository.store(repos.map { repo in
            RepoEmbedding(repoId: repo.id, model: model, vector: seededVector(seed: UInt64(repo.id), dimension: 8), snapshotPayload: Data("{}".utf8), updatedAt: "2026-01-01T00:00:00Z")
        })

        // 主 actor 测试内创建的 Task 继承主 actor；同步 cancel 保证 body 启动前已标记取消，
        // rankCandidates 的入口检查必须先于逐条打分触发 CancellationError。
        let task = Task { try await service.search(query: "needle", candidates: repos) }
        task.cancel()
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }

    // MARK: - P2-2（2026-11-22 性能专项）：单仓刷新摘要读取走限定 repo 查询

    @Test("单仓与批量索引都限定摘要查询范围")
    @MainActor func loadAISummaryLookupRoutesSingleRepoToScopedQuery() async throws {
        let suiteName = "semantic-search-summary-route"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let settings = AppSettings(defaults: defaults)
        let recordA = AISummaryRecord(
            repoId: 1,
            model: "chat-model",
            sourceHash: "hash-a",
            summaryJson: "{}",
            generatedAt: "2026-11-22T00:00:00Z"
        )
        let recordB = AISummaryRecord(
            repoId: 2,
            model: "chat-model",
            sourceHash: "hash-b",
            summaryJson: "{}",
            generatedAt: "2026-11-22T00:00:00Z"
        )
        let summaryRepo = RecordingAISummaryRepository(latestByRepoID: [1: recordA, 2: recordB])
        let service = SemanticSearchService(
            embeddingRepository: RecordingEmbeddingRepository(),
            settings: settings,
            summaryRepository: summaryRepo
        )
        let repoA = makeRepo(fullName: "owner/repo-a", description: nil, topics: nil, id: 1)
        let repoB = makeRepo(fullName: "owner/repo-b", description: nil, topics: nil, id: 2)

        // 单仓刷新（笔记保存 / 摘要生成后的 refreshIndexIfChanged）只应触发 WHERE repo_id = ? 查询。
        let single = await service.loadAISummaryLookup(repos: [repoA])
        let (latestCount, perRepoCount, lastQueriedID) = await summaryRepo.callCounts
        #expect(latestCount == 1)
        #expect(perRepoCount == 0)
        #expect(lastQueriedID == 1)
        #expect(single == [1: recordA])

        // 多仓走限定 ID 的批量查询。
        let batch = await service.loadAISummaryLookup(repos: [repoA, repoB])
        let (latestAfterBatch, perRepoAfterBatch, _) = await summaryRepo.callCounts
        #expect(latestAfterBatch == 1)
        #expect(perRepoAfterBatch == 0)
        #expect(await summaryRepo.batchRepoIDs == [[1, 2]])
        #expect(batch == [1: recordA, 2: recordB])
    }

    @Test("P2-2: 单仓无摘要时返回空字典且不触发全表查询")
    @MainActor func loadAISummaryLookupSingleRepoWithoutRecordReturnsEmpty() async throws {
        let suiteName = "semantic-search-summary-route-empty"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let settings = AppSettings(defaults: defaults)
        let summaryRepo = RecordingAISummaryRepository(latestByRepoID: [:])
        let service = SemanticSearchService(
            embeddingRepository: RecordingEmbeddingRepository(),
            settings: settings,
            summaryRepository: summaryRepo
        )
        let repo = makeRepo(fullName: "owner/repo-x", description: nil, topics: nil, id: 7)

        let lookup = await service.loadAISummaryLookup(repos: [repo])
        #expect(lookup.isEmpty)
        let (latestCount, perRepoCount, _) = await summaryRepo.callCounts
        #expect(latestCount == 1)
        #expect(perRepoCount == 0)
    }

    // MARK: - helpers

    private actor RecordingEmbeddingRepository: RepoEmbeddingRepositoryProtocol {
        private var embeddingsByRepoID: [Int64: RepoEmbedding] = [:]
        private(set) var upsertCount = 0

        func store(_ embeddings: [RepoEmbedding]) {
            for embedding in embeddings {
                embeddingsByRepoID[embedding.repoId] = embedding
            }
        }

        func fetchEmbeddings(model: String, repoIDs: [Int64]) async throws -> [RepoEmbedding] {
            return repoIDs.compactMap { embeddingsByRepoID[$0] }.filter { $0.model == model }
        }

        func fetchEmbeddingsByRepoID(model: String, repoIDs: [Int64]) async throws -> [Int64: RepoEmbedding] {
            let rows = try await fetchEmbeddings(model: model, repoIDs: repoIDs)
            return Dictionary(uniqueKeysWithValues: rows.map { ($0.repoId, $0) })
        }

        func countEmbeddings(model: String, repoIDs: [Int64]) async throws -> Int {
            try await fetchEmbeddings(model: model, repoIDs: repoIDs).count
        }

        func upsert(_ embeddings: [RepoEmbedding]) async throws {
            upsertCount += embeddings.count
        }
    }

    /// P2-2：记录 fetchLatest / fetchLatestPerRepo 调用次数与单查目标 repo，
    /// 验证单仓刷新路由到限定查询而不触发全表去重。
    private actor RecordingAISummaryRepository: AISummaryRepositoryProtocol {
        private let latestByRepoID: [Int64: AISummaryRecord]
        private(set) var fetchLatestCount = 0
        private(set) var fetchLatestPerRepoCount = 0
        private(set) var batchRepoIDs: [[Int64]] = []
        private(set) var lastQueriedRepoID: Int64?

        init(latestByRepoID: [Int64: AISummaryRecord] = [:]) {
            self.latestByRepoID = latestByRepoID
        }

        /// 一次 await 取回全部计数，测试断言保持读取一致性。
        var callCounts: (fetchLatest: Int, fetchLatestPerRepo: Int, lastQueriedRepoID: Int64?) {
            (fetchLatestCount, fetchLatestPerRepoCount, lastQueriedRepoID)
        }

        func find(repoId: Int64, model: String) async throws -> AISummaryRecord? {
            latestByRepoID[repoId]
        }

        func fetchLatest(repoId: Int64) async throws -> AISummaryRecord? {
            fetchLatestCount += 1
            lastQueriedRepoID = repoId
            return latestByRepoID[repoId]
        }

        func upsert(_ record: AISummaryRecord) async throws {}

        func fetchLatestPerRepo() async throws -> [Int64: AISummaryRecord] {
            fetchLatestPerRepoCount += 1
            return latestByRepoID
        }

        func fetchLatestPerRepo(repoIDs: [Int64]) async throws -> [Int64: AISummaryRecord] {
            batchRepoIDs.append(repoIDs)
            return latestByRepoID.filter { repoIDs.contains($0.key) }
        }

        func fetchRepoIDsWithSummary() async throws -> Set<Int64> {
            Set(latestByRepoID.keys)
        }
    }

    private struct StubEmbeddingClient: AIClientProtocol {
        let queryVector: [Float]

        func chat(request: AIChatRequest) async throws -> AIChatResponse {
            throw NSError(domain: "StubEmbeddingClient", code: 1)
        }

        func chatStream(request: AIChatRequest) -> AsyncThrowingStream<AIChatStreamEvent, Error> {
            AsyncThrowingStream { continuation in
                continuation.finish(throwing: NSError(domain: "StubEmbeddingClient", code: 2))
            }
        }

        func chat(systemPrompt: String, userPrompt: String, model: String?) async throws -> String {
            throw NSError(domain: "StubEmbeddingClient", code: 3)
        }

        func embedding(input: String, model: String?) async throws -> [Float] {
            queryVector
        }

        func embeddings(inputs: [String], model: String?) async throws -> [[Float]] {
            inputs.map { _ in queryVector }
        }

        func listModels() async throws -> [AIModelDescriptor] {
            []
        }

        func testConnection() async throws {}
    }

    /// id 默认 1 与既有用例行为不变；5k 对拍等批量场景需要 id 区分候选身份。
    private func makeRepo(fullName: String, description: String?, topics: String?, id: Int64 = 1) -> Repo {
        let parts = fullName.split(separator: "/", maxSplits: 1).map(String.init)
        let owner = parts.count == 2 ? parts[0] : ""
        let name = parts.count == 2 ? parts[1] : fullName
        return Repo(
            id: id,
            owner: owner,
            name: name,
            fullName: fullName,
            description: description,
            language: nil,
            starsCount: 0,
            forksCount: 0,
            watchersCount: 0,
            topics: topics,
            license: nil,
            homepage: nil,
            htmlUrl: "https://github.com/\(fullName)",
            cloneUrl: nil,
            sshUrl: nil,
            isPrivate: false,
            isFork: false,
            isArchived: false,
            isStarred: true,
            pushedAt: nil,
            createdAt: nil,
            updatedAt: nil,
            starredAt: nil,
            cachedAt: nil
        )
    }
}

@Suite("Repo AI Insight")
struct RepoAIInsightTests {

    @Test("AI Insight: 可从包裹在 markdown fence 中的 JSON 解码")
    func decodeFencedJSON() throws {
        let raw = """
        ```json
        {
          "oneLiner": "一个 Swift 网络库",
          "summary": "用于测试 JSON 解码。",
          "platforms": ["Swift"],
          "suitableFor": ["macOS App"],
          "strengths": ["轻量"],
          "risks": ["维护状态未知"],
          "minimalExample": null,
          "suggestedTags": [
            {"name": "Swift", "confidence": 0.9, "reason": "主要语言"}
          ],
          "model": "",
          "generatedAt": ""
        }
        ```
        """

        let insight = try RepoAIInsightService.decodeInsight(json: raw)
        #expect(insight.oneLiner == "一个 Swift 网络库")
        #expect(insight.suggestedTags.first?.name == "Swift")
    }

    @Test("AI Tags: 可解析 suggestedTags envelope")
    func decodeTagEnvelope() throws {
        let raw = """
        {
          "suggestedTags": [
            {"name": "local-ai", "confidence": 0.82, "reason": "本地模型相关", "engine": "jev"}
          ]
        }
        """

        let tags = try RepoAIInsightService.decodeTagSuggestions(json: raw)
        #expect(tags.count == 1)
        #expect(tags[0].name == "local-ai")
        #expect(tags[0].engine == .llm)
    }

    @Test("AI Tags: snake_case、缺 reason、字符串数组也能解析")
    func decodeTagSuggestionsLenientShapes() throws {
        let snake = #"{"suggested_tags":[{"name":"Swift","confidence":"0.9"}]}"#
        let snakeTags = try RepoAIInsightService.decodeTagSuggestions(json: snake)
        #expect(snakeTags.count == 1)
        #expect(snakeTags[0].name == "Swift")
        #expect(snakeTags[0].confidence == 0.9)

        let names = #"["macOS","Swift"]"#
        let nameTags = try RepoAIInsightService.decodeTagSuggestions(json: names)
        #expect(nameTags.map(\.name) == ["macOS", "Swift"])
        #expect(nameTags.allSatisfy { $0.engine == .llm })
    }

    @Test("AI Tags: 批量建议按 repo_id 解码")
    func decodeBatchTagSuggestions() throws {
        let raw = #"{"results":[{"repo_id":1,"suggestedTags":[{"name":"Swift","confidence":0.96,"reason":"match"}]},{"repo_id":2,"suggestedTags":[]}]}"#
        let result = try RepoAIInsightService.decodeBatchTagSuggestions(
            json: raw,
            expectedRepoIDs: [1, 2]
        )
        #expect(result[1]?.first?.name == "Swift")
        #expect(result[1]?.first?.confidence == 0.96)
        #expect(result[1]?.first?.engine == .llm)
        #expect(result[2]?.isEmpty == true)
    }

    @Test("AI Tags: 旧草稿缺少引擎字段仍可解码")
    func decodesLegacyTagSuggestionWithoutEngine() throws {
        let data = Data(#"{"name":"Swift","confidence":0.9,"reason":"legacy"}"#.utf8)
        let suggestion = try JSONDecoder().decode(AITagSuggestion.self, from: data)

        #expect(suggestion.name == "Swift")
        #expect(suggestion.engine == nil)
    }

    @Test("AI Tags: 批量建议漏回或重复 repo_id 时拒绝整批")
    func rejectsIncompleteBatchTagSuggestions() {
        let missing = #"{"results":[{"repo_id":1,"suggestedTags":[]}]}"#
        #expect(throws: RepoAIInsightError.invalidJSON) {
            try RepoAIInsightService.decodeBatchTagSuggestions(
                json: missing,
                expectedRepoIDs: [1, 2]
            )
        }

        let duplicate = #"{"results":[{"repo_id":1,"suggestedTags":[]},{"repo_id":1,"suggestedTags":[]}]}"#
        #expect(throws: RepoAIInsightError.invalidJSON) {
            try RepoAIInsightService.decodeBatchTagSuggestions(
                json: duplicate,
                expectedRepoIDs: [1]
            )
        }
    }

    @Test("GitHub Lists: 批量建议按 repo_id 解码")
    func decodeGitHubListBatchSuggestions() throws {
        let raw = #"{"results":[{"repo_id":1,"suggestions":[{"list_id":"swift","confidence":0.96,"reason":"match"}]},{"repo_id":2,"suggestions":[]}]}"#
        let result = try RepoAIInsightService.decodeGitHubListBatchSuggestions(
            json: raw,
            expectedRepoIDs: [1, 2]
        )
        #expect(result[1]?.first?.listId == "swift")
        #expect(result[1]?.first?.confidence == 0.96)
        #expect(result[2]?.isEmpty == true)
    }

    @Test("GitHub Lists: 批量建议漏回或重复 repo_id 时拒绝整批")
    func rejectsIncompleteGitHubListBatchSuggestions() {
        let missing = #"{"results":[{"repo_id":1,"suggestions":[]}]}"#
        #expect(throws: RepoAIInsightError.invalidJSON) {
            try RepoAIInsightService.decodeGitHubListBatchSuggestions(
                json: missing,
                expectedRepoIDs: [1, 2]
            )
        }

        let duplicate = #"{"results":[{"repo_id":1,"suggestions":[]},{"repo_id":1,"suggestions":[]}]}"#
        #expect(throws: RepoAIInsightError.invalidJSON) {
            try RepoAIInsightService.decodeGitHubListBatchSuggestions(
                json: duplicate,
                expectedRepoIDs: [1]
            )
        }
    }

    @Test("AI Tags: 本地策略优先复用标准拼写并限制新标签")
    func normalizesTagSuggestionsAgainstVocabulary() {
        let raw = [
            AITagSuggestion(
                name: "  open source ",
                confidence: 0.95,
                reason: "  开源项目  ",
                engine: .jev
            ),
            AITagSuggestion(name: "ai", confidence: 0.94, reason: "AI 相关"),
            AITagSuggestion(name: "SWIFT", confidence: 0.93, reason: "Swift 项目"),
            AITagSuggestion(name: "new-domain", confidence: 0.92, reason: "新领域"),
            AITagSuggestion(name: "another-new", confidence: 0.91, reason: "另一个新领域"),
            AITagSuggestion(name: "Open_Source", confidence: 0.90, reason: "重复形式"),
            AITagSuggestion(name: "invalid", confidence: 1.2, reason: "越界置信度")
        ]

        let normalized = AITagSuggestionPolicy.normalizedSuggestions(
            raw,
            vocabulary: ["Open-Source", "AI", "Swift"]
        )

        // 已有标签优先占据 3 个槽位；大小写 / 空白 / 连字符形式恢复为词表标准名称。
        #expect(normalized.map(\.name) == ["Open-Source", "AI", "Swift"])
        #expect(normalized[0].reason == "开源项目")
        #expect(normalized[0].engine == .jev)
    }

    @Test("AI Tags: 已有标签不足时至多保留一个新标签")
    func limitsNewTagSuggestions() {
        let normalized = AITagSuggestionPolicy.normalizedSuggestions(
            [
                AITagSuggestion(name: "AI", confidence: 0.95, reason: "已有"),
                AITagSuggestion(name: "new-domain", confidence: 0.94, reason: "首个新标签"),
                AITagSuggestion(name: "another-new", confidence: 0.93, reason: "第二个新标签")
            ],
            vocabulary: ["AI"]
        )

        #expect(normalized.map(\.name) == ["AI", "new-domain"])
    }

    @Test("AI Tags: 入选后按置信度从高到低展示")
    func sortsNormalizedSuggestionsByConfidenceDescending() {
        let normalized = AITagSuggestionPolicy.normalizedSuggestions(
            [
                AITagSuggestion(name: "AI", confidence: 0.70, reason: "已有但把握较低"),
                AITagSuggestion(name: "new-domain", confidence: 0.95, reason: "新标签但把握更高"),
                AITagSuggestion(name: "Swift", confidence: 0.88, reason: "已有")
            ],
            vocabulary: ["AI", "Swift"]
        )

        #expect(normalized.map(\.name) == ["new-domain", "Swift", "AI"])
        #expect(normalized.map(\.confidence) == [0.95, 0.88, 0.70])
    }

    @Test("AI Tags: 置信度相同保持原相对顺序")
    func keepsOriginalOrderWhenConfidenceTies() {
        let sorted = AITagSuggestionPolicy.sortedByConfidenceDescending([
            AITagSuggestion(name: "短视频", confidence: 0.90, reason: "a"),
            AITagSuggestion(name: "Python", confidence: 0.90, reason: "b"),
            AITagSuggestion(name: "AI视频生成", confidence: 0.95, reason: "c")
        ])

        #expect(sorted.map(\.name) == ["AI视频生成", "短视频", "Python"])
    }

    @Test("AI Tags: 全库词表不再固定截断到 Top 30")
    func tagHintsIncludeVocabularyBeyondThirty() async throws {
        let database = try InMemoryDatabaseManager()
        let tagRepository = GRDBTagRepository(database: database)
        let repoTagRepository = GRDBRepoTagRepository(database: database)
        try await database.insertRepoFixture(id: 1)

        try await tagRepository.create(.fixture(id: "repo-ai", name: "AI"))
        try await repoTagRepository.addTag(repoId: 1, tagId: "repo-ai")
        for index in 0..<40 {
            try await tagRepository.create(.fixture(
                id: "tag-\(index)",
                name: String(format: "tag-%02d", index)
            ))
        }
        // 与 repo 已有 AI 仅大小写不同，不能再次进入全库词表。
        try await tagRepository.create(.fixture(id: "lower-ai", name: "ai"))

        let hints = await RepoAIInsightService.makeTagHints(
            for: makeRepo(id: 1),
            repoTagRepository: repoTagRepository,
            tagRepository: tagRepository
        )

        #expect(hints.repoTags == ["AI"])
        #expect(hints.libraryTags.count == 40)
        #expect(!hints.libraryTags.contains("ai"))
        #expect(hints.libraryTags.contains("tag-39"))
    }

    @MainActor
    @Test("AI 输出语言跟随 Starcat Display Language")
    func outputLanguageFollowsDisplayLanguage() {
        let oldSelection = LocaleStore.shared.selection
        defer { LocaleStore.shared.selection = oldSelection }

        LocaleStore.shared.selection = .english
        #expect(RepoAIInsightService.outputLanguageDescriptor() == "English")

        LocaleStore.shared.selection = .simplifiedChinese
        #expect(RepoAIInsightService.outputLanguageDescriptor() == "Simplified Chinese")
    }

    @MainActor
    @Test("AI 摘要缓存 key 按输出语言隔离")
    func cacheModelKeyIncludesOutputLanguage() throws {
        let oldSelection = LocaleStore.shared.selection
        defer { LocaleStore.shared.selection = oldSelection }

        let suiteName = "test.starcat.ai-cache-language.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        let keychain = InMemoryKeychain()
        let database = try InMemoryDatabaseManager()
        let settings = AppSettings(defaults: defaults, keychain: keychain)
        let service = RepoAIInsightService(
            summaryRepository: GRDBAISummaryRepository(database: database),
            readmeRepository: ReadmeRepository(database: database),
            settings: settings,
            keychain: keychain
        )

        LocaleStore.shared.selection = .english
        let englishKey = service.cacheModelKey()

        LocaleStore.shared.selection = .simplifiedChinese
        let chineseKey = service.cacheModelKey()

        #expect(englishKey.contains("lang:English|"))
        #expect(chineseKey.contains("lang:Simplified Chinese|"))
        #expect(englishKey != chineseKey)
    }

    private func makeRepo(id: Int64) -> Repo {
        Repo(
            id: id,
            owner: "owner",
            name: "repo",
            fullName: "owner/repo",
            description: nil,
            language: nil,
            starsCount: 0,
            forksCount: 0,
            watchersCount: 0,
            topics: nil,
            license: nil,
            homepage: nil,
            htmlUrl: "https://github.com/owner/repo",
            cloneUrl: nil,
            sshUrl: nil,
            isPrivate: false,
            isFork: false,
            isArchived: false,
            isStarred: true,
            pushedAt: nil,
            createdAt: nil,
            updatedAt: nil,
            starredAt: nil,
            cachedAt: nil
        )
    }

    @MainActor
    @Test("AI 摘要切换语言时回退到最近缓存，并保持当前语言优先")
    func cachedInsightFallsBackAcrossLanguages() async throws {
        let oldSelection = LocaleStore.shared.selection
        defer { LocaleStore.shared.selection = oldSelection }

        let suiteName = "test.starcat.ai-cache-language-fallback.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        let keychain = InMemoryKeychain()
        let database = try InMemoryDatabaseManager()
        let summaryRepository = GRDBAISummaryRepository(database: database)
        let service = RepoAIInsightService(
            summaryRepository: summaryRepository,
            readmeRepository: ReadmeRepository(database: database),
            settings: AppSettings(defaults: defaults, keychain: keychain),
            keychain: keychain
        )
        let repo = Repo.makeMinimal(owner: "starcat", name: "language-cache")
        try await database.writer.write { db in
            var persistedRepo = repo
            try persistedRepo.insert(db)
        }

        LocaleStore.shared.selection = .simplifiedChinese
        let chineseKey = service.cacheModelKey()
        try await summaryRepository.upsert(AISummaryRecord(
            repoId: repo.id,
            model: chineseKey,
            sourceHash: "zh-source",
            summaryJson: #"{"oneLiner":"中文摘要","summary":"中文摘要正文","platforms":[],"suitableFor":[],"strengths":[],"risks":[],"suggestedTags":[],"model":"test","generatedAt":"2026-07-19T12:00:00Z"}"#,
            generatedAt: "2026-07-19T12:00:00Z"
        ))

        LocaleStore.shared.selection = .english
        let fallback = try await service.cachedInsightFast(for: repo)
        #expect(fallback?.oneLiner == "中文摘要")

        let englishKey = service.cacheModelKey()
        try await summaryRepository.upsert(AISummaryRecord(
            repoId: repo.id,
            model: englishKey,
            sourceHash: "en-source",
            summaryJson: #"{"oneLiner":"English summary","summary":"English body","platforms":[],"suitableFor":[],"strengths":[],"risks":[],"suggestedTags":[],"model":"test","generatedAt":"2026-07-19T11:00:00Z"}"#,
            generatedAt: "2026-07-19T11:00:00Z"
        ))

        let exactLanguageHit = try await service.cachedInsightFast(for: repo)
        #expect(exactLanguageHit?.oneLiner == "English summary")
    }
}

@Suite("SemanticIndexProgressSink")
struct SemanticIndexProgressSinkTests {
    @Test("跳过的仓立刻计入完成，全部跳过时进度走到 N / N")
    func skippedReposAdvanceCompletedCount() {
        var reports: [(Int, Int)] = []
        let sink = SemanticIndexProgressSink(total: 4, minInterval: 0) { processed, total in
            reports.append((processed, total))
        }
        sink.start()
        sink.markSkipped()
        sink.markSkipped()
        sink.markSkipped()
        sink.markSkipped()
        sink.finish()

        #expect(reports.first?.0 == 0)
        #expect(reports.first?.1 == 4)
        #expect(reports.contains(where: { $0 == (1, 4) }))
        #expect(reports.last?.0 == 4)
        #expect(reports.last?.1 == 4)
    }

    @Test("embedding 批次加在已跳过数量之上")
    func embeddedCountAddsToSkipped() {
        var last = (processed: 0, total: 0)
        let sink = SemanticIndexProgressSink(total: 5, minInterval: 0) { processed, total in
            last = (processed, total)
        }
        sink.start()
        sink.markSkipped()
        sink.markSkipped()
        sink.markEmbedded(3)
        #expect(last.processed == 5)
        #expect(last.total == 5)
    }

    @Test("countEmbeddings 只统计当前模型与候选仓交集")
    func countEmbeddingsIntersectsModelAndCandidates() async throws {
        let db = try InMemoryDatabaseManager()
        let repository = GRDBRepoEmbeddingRepository(database: db)
        // repo_embeddings.repo_id 外键指向 repos.id，先插占位 repo 行再写向量。
        try await db.insertRepoFixture(id: 1)
        try await db.insertRepoFixture(id: 2)
        try await db.insertRepoFixture(id: 99)
        let current = RepoEmbedding(
            repoId: 1,
            model: "text-embedding-3-small",
            vector: [0.1, 0.2],
            snapshotPayload: Data("{}".utf8),
            updatedAt: "2026-01-01T00:00:00Z"
        )
        let otherModel = RepoEmbedding(
            repoId: 2,
            model: "other-model",
            vector: [0.3, 0.4],
            snapshotPayload: Data("{}".utf8),
            updatedAt: "2026-01-01T00:00:00Z"
        )
        let outsideCandidate = RepoEmbedding(
            repoId: 99,
            model: "text-embedding-3-small",
            vector: [0.5, 0.6],
            snapshotPayload: Data("{}".utf8),
            updatedAt: "2026-01-01T00:00:00Z"
        )
        try await repository.upsert([current, otherModel, outsideCandidate])

        let count = try await repository.countEmbeddings(
            model: "text-embedding-3-small",
            repoIDs: [1, 2]
        )
        #expect(count == 1)
        #expect(try await repository.countEmbeddings(model: "text-embedding-3-small", repoIDs: []) == 0)
    }

    @Test("P1-3: fetchEmbeddings 跨 500-ID 分块取回完整且容忍重复候选 ID")
    func fetchEmbeddingsChunksBeyondSQLiteVariableLimit() async throws {
        let db = try InMemoryDatabaseManager()
        let repository = GRDBRepoEmbeddingRepository(database: db)
        // 1200 个 ID > 单条 IN 的 SQLite 变量上限（默认 999），分块后必须完整取回。
        // repo_embeddings.repo_id 外键指向 repos.id，先插占位 repo 行再写向量。
        for id in 1...1200 {
            try await db.insertRepoFixture(id: Int64(id))
        }
        try await repository.upsert((1...1200).map { id in
            RepoEmbedding(
                repoId: Int64(id),
                model: "text-embedding-3-small",
                vector: [Float(id), 0.5],
                snapshotPayload: Data("{}".utf8),
                updatedAt: "2026-01-01T00:00:00Z"
            )
        })

        let ids = (1...1200).map(Int64.init)
        let fetched = try await repository.fetchEmbeddings(model: "text-embedding-3-small", repoIDs: ids)
        #expect(fetched.count == 1200)
        #expect(Set(fetched.map(\.repoId)) == Set(ids))

        // 真实调用可能传重复候选 ID；IN 查询语义下不得重复计数。
        let duplicated = try await repository.fetchEmbeddings(
            model: "text-embedding-3-small",
            repoIDs: ids + [1, 1, 1200]
        )
        #expect(duplicated.count == 1200)

        let byID = try await repository.fetchEmbeddingsByRepoID(model: "text-embedding-3-small", repoIDs: ids)
        #expect(byID.count == 1200)
        #expect(byID[1]?.vector == [1, 0.5])
        #expect(byID[1200]?.vector == [1200, 0.5])
    }

    @Test("P2-2: fetchLatest 的 SQL 限定 repo_id，结果与全表去重路径一致")
    func fetchLatestScopesToSingleRepoID() async throws {
        let db = try InMemoryDatabaseManager()
        let repository = GRDBAISummaryRepository(database: db)
        // ai_summaries.repo_id 外键指向 repos.id，先插占位 repo 行再写摘要。
        try await db.insertRepoFixture(id: 1)
        try await db.insertRepoFixture(id: 2)

        let oldForRepo1 = AISummaryRecord(
            repoId: 1, model: "chat-model", sourceHash: "old", summaryJson: "{}",
            generatedAt: "2026-01-01T00:00:00Z"
        )
        let latestForRepo1 = AISummaryRecord(
            repoId: 1, model: "chat-model-v2", sourceHash: "latest", summaryJson: "{}",
            generatedAt: "2026-02-01T00:00:00Z"
        )
        let repo2Latest = AISummaryRecord(
            repoId: 2, model: "chat-model", sourceHash: "repo2", summaryJson: "{}",
            generatedAt: "2026-03-01T00:00:00Z"
        )
        try await repository.upsert(oldForRepo1)
        try await repository.upsert(latestForRepo1)
        try await repository.upsert(repo2Latest)

        // 单仓查询只回 repo 1 按 generated_at 最新的那条；repo 2 更晚的记录不得干扰。
        let scoped = try await repository.fetchLatest(repoId: 1)
        #expect(scoped == latestForRepo1)

        // P2-2 路由等价前提：限定查询与全表去重在 repo 1 上取到同一条。
        let perRepo = try await repository.fetchLatestPerRepo()
        #expect(perRepo[1] == latestForRepo1)
        #expect(scoped == perRepo[1])
        let batch = try await repository.fetchLatestPerRepo(repoIDs: Array(3...1_300) + [1, 1])
        #expect(batch == [1: latestForRepo1])
    }

    @Test("底栏向量 chip：刷新中优先进度，空闲看覆盖率，0 条为未就绪")
    func semanticIndexFooterPhaseResolve() {
        #expect(
            SemanticIndexFooterPhase.resolve(
                isIndexing: false,
                progress: nil,
                coverage: nil
            ) == .hidden
        )
        #expect(
            SemanticIndexFooterPhase.resolve(
                isIndexing: true,
                progress: (processed: 30, total: 2037),
                coverage: SemanticIndexCoverage(indexed: 1807, total: 2037)
            ) == .refreshing(processed: 30, total: 2037)
        )
        #expect(
            SemanticIndexFooterPhase.resolve(
                isIndexing: false,
                progress: nil,
                coverage: SemanticIndexCoverage(indexed: 1807, total: 2037)
            ) == .coverage(indexed: 1807, total: 2037)
        )
        #expect(
            SemanticIndexFooterPhase.resolve(
                isIndexing: false,
                progress: nil,
                coverage: SemanticIndexCoverage(indexed: 0, total: 2037)
            ) == .notReady
        )
    }
}
