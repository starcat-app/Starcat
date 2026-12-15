//
//  AISummaryRepository.swift
//  Starcat
//
//  单仓 AI 智能化缓存 Repository。
//
//  模块职责：
//  - 读写 `ai_summaries` 表；
//  - 按 `(repo_id, model)` 保存最新 AI 分析结果；
//  - 由上层用 `source_hash` 判断缓存是否仍匹配当前 repo 上下文。
//
//  关键约束：
//  - 本仓库只保存 AI 输出 JSON，不解释 JSON 内容；
//  - 不负责标签落库，标签确认流由 AI Insight ViewModel 显式调用标签仓库。
//

import Foundation
import GRDB

protocol AISummaryRepositoryProtocol: Sendable {
    func find(repoId: Int64, model: String) async throws -> AISummaryRecord?
    /// 单 repo RAG 刷新不应为找一条摘要扫描并解码全库记录。
    func fetchLatest(repoId: Int64) async throws -> AISummaryRecord?
    func upsert(_ record: AISummaryRecord) async throws

    /// 批量返回每个 repo 最新生成的一条 AI 摘要记录。
    ///
    /// 同一 repo 可能因用户切换过 (provider+model) 组合而存在多条 (repo_id, model) 记录；
    /// 导出 / 分享场景下不希望强绑当前 `cacheModelKey()`，否则用户切换模型后旧摘要无法导出。
    /// 这里按 `generated_at` 倒序取每个 repo 第一条命中即返回（一次表扫，离线表通常 < 几千条，O(N) 可接受）。
    ///
    /// 返回 dict：repoId → 该 repo 最近一次生成的 `AISummaryRecord`。无摘要的 repo 不在 dict 中。
    func fetchLatestPerRepo() async throws -> [Int64: AISummaryRecord]

    /// 索引批次只读取候选仓库的最新摘要。
    func fetchLatestPerRepo(repoIDs: [Int64]) async throws -> [Int64: AISummaryRecord]

    /// 返回至少存在一条 AI 摘要的 repo ID 集合。
    /// 列表状态只需要存在性，不能为了一个图标把所有 `summary_json` 正文读入内存。
    func fetchRepoIDsWithSummary() async throws -> Set<Int64>
}

extension AISummaryRepositoryProtocol {
    func fetchLatestPerRepo(repoIDs: [Int64]) async throws -> [Int64: AISummaryRecord] {
        guard !repoIDs.isEmpty else { return [:] }
        let wanted = Set(repoIDs)
        return try await fetchLatestPerRepo().filter { wanted.contains($0.key) }
    }
}

struct GRDBAISummaryRepository: AISummaryRepositoryProtocol {

    private let database: any DatabaseManaging

    init(database: any DatabaseManaging) {
        self.database = database
    }

    func find(repoId: Int64, model: String) async throws -> AISummaryRecord? {
        try await database.writer.read { db in
            try AISummaryRecord.fetchOne(db, sql: """
                SELECT * FROM ai_summaries
                WHERE repo_id = ? AND model = ?
                """, arguments: [repoId, model])
        }
    }

    func fetchLatest(repoId: Int64) async throws -> AISummaryRecord? {
        try await database.writer.read { db in
            try AISummaryRecord.fetchOne(db, sql: """
                SELECT * FROM ai_summaries
                WHERE repo_id = ?
                ORDER BY generated_at DESC
                LIMIT 1
                """, arguments: [repoId])
        }
    }

    func upsert(_ record: AISummaryRecord) async throws {
        try await database.writer.write { db in
            var copy = record
            try copy.save(db)
        }
        NotificationCenter.default.post(
            name: .aiSummaryDidChange,
            object: nil,
            userInfo: ["repoId": record.repoId]
        )
    }

    /// 一次性查所有 repo 最新摘要——按 `generated_at DESC` 拉全表，遍历时按 repo_id 去重保留首条。
    /// 不在 SQL 里做 `MAX(generated_at) GROUP BY repo_id` 是因为 SQLite 老版本上 `SELECT *` 配
    /// `GROUP BY` 的字段是 undefined behavior（GROUP BY 行内非聚合字段取值不保证来自 MAX 行）。
    /// 用应用层去重虽然多读几行字符串，但语义更稳。
    func fetchLatestPerRepo() async throws -> [Int64: AISummaryRecord] {
        try await database.writer.read { db in
            let records = try AISummaryRecord.fetchAll(db, sql: """
                SELECT * FROM ai_summaries ORDER BY generated_at DESC
                """)
            var result: [Int64: AISummaryRecord] = [:]
            result.reserveCapacity(records.count)
            for record in records where result[record.repoId] == nil {
                result[record.repoId] = record
            }
            return result
        }
    }

    /// 每个请求 ID 走已有 repo_id 索引，SQLite 只把该仓最新的一条正文交给 Swift。
    /// 分块低于 SQLite 变量上限，所有分块共用同一读快照。
    func fetchLatestPerRepo(repoIDs: [Int64]) async throws -> [Int64: AISummaryRecord] {
        let wanted = Array(Set(repoIDs))
        guard !wanted.isEmpty else { return [:] }
        return try await database.writer.read { db in
            var result: [Int64: AISummaryRecord] = [:]
            let queryBatchSize = 500
            for start in stride(from: 0, to: wanted.count, by: queryBatchSize) {
                let batch = wanted[start..<min(start + queryBatchSize, wanted.count)]
                let values = Array(repeating: "(?)", count: batch.count).joined(separator: ",")
                let arguments = StatementArguments(batch)
                let records = try AISummaryRecord.fetchAll(db, sql: """
                    WITH requested(repo_id) AS (VALUES \(values))
                    SELECT summary.*
                    FROM requested
                    JOIN ai_summaries summary ON summary.rowid = (
                        SELECT latest.rowid FROM ai_summaries latest
                        WHERE latest.repo_id = requested.repo_id
                        ORDER BY latest.generated_at DESC
                        LIMIT 1
                    )
                    """, arguments: arguments)
                for record in records { result[record.repoId] = record }
            }
            return result
        }
    }

    func fetchRepoIDsWithSummary() async throws -> Set<Int64> {
        try await database.writer.read { db in
            Set(try Int64.fetchAll(db, sql: "SELECT DISTINCT repo_id FROM ai_summaries"))
        }
    }
}
