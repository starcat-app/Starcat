// iCloud 用户数据同步的本机身份、同意与区域账本。
// 不读取系统账号，也不发起云请求；由调用方提供已核实的账号与当前用户库。

import CryptoKit
import Foundation
import GRDB

/// iCloud 私有库隔离 Apple 用户；本机账本还必须带上 GitHub ID 与容器。
/// 不保存 CloudKit 返回的原始用户标识，也不把指纹作为业务字段上传。
struct ICloudSyncScope: Equatable, Sendable {
    let githubUserID: Int64
    let iCloudUserKey: String

    fileprivate init(githubUserID: Int64, localKey: String) {
        self.githubUserID = githubUserID
        iCloudUserKey = localKey
    }

    init?(githubUserID: Int64?, container: String, iCloudRecordName: String) {
        guard let githubUserID, githubUserID > 0, !container.isEmpty, !iCloudRecordName.isEmpty else { return nil }
        self.githubUserID = githubUserID
        iCloudUserKey = SHA256.hash(data: Data("\(container.utf8.count):\(container)\(iCloudRecordName)".utf8))
            .map { String(format: "%02x", $0) }.joined()
    }
}

/// 两区共用同步开关，各自保留读写进度。
enum ICloudSyncZone: String, Sendable {
    case userData = "user-data"
    case searchHistory = "search-history"
}

/// 仅用于本机设置。关联名称不进入 CLI/MCP，未到达的父标签也不能当作仓库权限错误。
struct ICloudSyncWait: Equatable, Sendable, Identifiable {
    let id: String
    let kind: String
    let repoID: Int64?
    let repoName: String?
    let needsAccess: Bool
}

/// 存储操作接受当前事务的 `Database`。切库后不能从新 writer 继续使用旧请求的账本。
enum ICloudSyncLocalLedger {
    static func activeScope(githubUserID: Int64, in db: Database) throws -> ICloudSyncScope? {
        try String.fetchOne(db, sql: "SELECT icloud_user_key FROM icloud_local_business_scope WHERE github_user_id = ?",
                            arguments: [githubUserID]).map { .init(githubUserID: githubUserID, localKey: $0) }
    }

    /// 当前组合的脱敏摘要。两区均成功过才有整轮同步时间。
    static func status(githubUserID: Int64, phase: ICloudSyncStatus.Phase, canSync: Bool, in db: Database) throws -> ICloudSyncStatus {
        guard let scope = try activeScope(githubUserID: githubUserID, in: db) else {
            return .init(phase: phase == .idle ? .disabled : phase)
        }
        let enabled = try isEnabled(for: scope, in: db)
        var effective = phase
        if [.idle, .disabled, .partial, .pending].contains(phase) {
            effective = !enabled ? .disabled : (canSync ? .idle : .requiresPro)
        }
        let parameters: StatementArguments = [githubUserID, scope.iCloudUserKey]
        // 同一个键可能同时有待传行和待应用行或冲突。三种状态互斥，不能重复计算。
        let uploads = try Int.fetchOne(db, sql: """
            SELECT COUNT(*) FROM icloud_sync_dirty d
            WHERE github_user_id = ? AND icloud_user_key = ? AND waiting_for_access = 0
              AND NOT EXISTS (
                SELECT 1 FROM icloud_sync_received r
                WHERE r.github_user_id = d.github_user_id AND r.icloud_user_key = d.icloud_user_key
                  AND r.zone = CASE d.kind WHEN 'search-history' THEN 'search-history' ELSE 'user-data' END
                  AND r.record_name = d.kind || ':' || d.business_key
                  AND (r.pending_apply = 1 OR r.conflict_local_value IS NOT NULL)
              )
            """, arguments: parameters) ?? 0
        let conflicts = try Int.fetchOne(db, sql: """
            SELECT COUNT(conflict_local_value) FROM icloud_sync_received
            WHERE github_user_id = ? AND icloud_user_key = ?
            """, arguments: parameters) ?? 0
        let waiting = try waits(for: scope, in: db)
        let times = try Row.fetchOne(db, sql: """
            SELECT CASE WHEN COUNT(last_success_at) = 2 THEN MIN(last_success_at) END AS success,
                   MAX(COALESCE(last_transfer_at, last_success_at)) AS transfer
            FROM icloud_sync_zones
            WHERE github_user_id = ? AND icloud_user_key = ?
            """, arguments: parameters)
        if effective == .idle {
            if !waiting.isEmpty || conflicts > 0 { effective = .partial }
            else if uploads > 0 { effective = .pending }
        }
        return .init(phase: effective, enabled: enabled,
                     pendingCount: uploads + waiting.count + conflicts, conflictCount: conflicts,
                     lastSuccess: times?["success"], lastTransfer: times?["transfer"], waiting: waiting)
    }

    private static func waits(for scope: ICloudSyncScope, in db: Database) throws -> [ICloudSyncWait] {
        // 只为暂缓项读仓库名称。同步期间每秒采样，不能为同一仓库的每条关联逐一查库。
        let rows = try Row.fetchAll(db, sql: """
            WITH held(kind, business_key) AS (
                SELECT kind, business_key FROM icloud_sync_dirty d
                WHERE github_user_id = ?1 AND icloud_user_key = ?2 AND waiting_for_access = 1
                  AND NOT EXISTS (SELECT 1 FROM icloud_sync_received r WHERE r.github_user_id = ?1 AND r.icloud_user_key = ?2
                      AND r.zone = 'user-data' AND r.record_name = d.kind || ':' || d.business_key AND r.conflict_local_value IS NOT NULL)
                UNION
                SELECT substr(record_name, 1, instr(record_name, ':') - 1), substr(record_name, instr(record_name, ':') + 1)
                FROM icloud_sync_received WHERE github_user_id = ?1 AND icloud_user_key = ?2 AND pending_apply = 1
            )
            SELECT h.kind, h.business_key, r.full_name, h.kind != 'repo-tag' OR t.id IS NOT NULL AS has_parent
            FROM held h
            LEFT JOIN repos r ON h.kind != 'tag' AND r.id = CAST(h.business_key AS INTEGER)
            LEFT JOIN tags t ON h.kind = 'repo-tag' AND t.id = substr(h.business_key, instr(h.business_key, ':') + 1)
            ORDER BY r.full_name, h.kind, h.business_key
            """, arguments: [scope.githubUserID, scope.iCloudUserKey])
        return try rows.map { row in
            let kind: String = row["kind"]
            let key: String = row["business_key"]
            let repoID = try ICloudSyncDomainStore.repositoryID(kind: kind, key: key)
            return .init(id: "\(kind):\(key)", kind: kind, repoID: repoID, repoName: row["full_name"],
                         needsAccess: repoID != nil && row["has_parent"])
        }
    }

    static func isEnabled(for scope: ICloudSyncScope, in db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: """
            SELECT is_enabled FROM icloud_sync_scopes
            WHERE github_user_id = ? AND icloud_user_key = ?
            """, arguments: [scope.githubUserID, scope.iCloudUserKey]) == true
    }

    /// 渠道导入使用新的客户端同意和游标；身份绑定只用于保全复制来的本地资料。
    static func resetImportedConsent(in db: Database) throws {
        guard try db.tableExists("icloud_sync_scopes") else { return }
        try db.execute(sql: """
            UPDATE icloud_sync_scopes SET is_enabled = 0;
            DELETE FROM icloud_sync_zones;
            DELETE FROM icloud_sync_dirty;
            """)
    }

    /// 仅在 App 的显式同意路径设置；默认读取不会隐式创建或授权任何组合。
    static func setEnabled(_ enabled: Bool, for scope: ICloudSyncScope, in db: Database) throws {
        try db.execute(sql: """
            INSERT INTO icloud_sync_scopes (github_user_id, icloud_user_key, is_enabled)
            VALUES (?, ?, ?)
            ON CONFLICT(github_user_id, icloud_user_key) DO UPDATE SET is_enabled = excluded.is_enabled
            """, arguments: [scope.githubUserID, scope.iCloudUserKey, enabled])
        if !enabled {
            // 暂停期间不采集历史待传项，恢复后用首次扫描拾取现存关键词。
            try db.execute(sql: """
                UPDATE icloud_sync_zones SET first_merge_completed = 0
                WHERE github_user_id = ? AND icloud_user_key = ? AND zone = 'search-history'
                """, arguments: [scope.githubUserID, scope.iCloudUserKey])
        }
    }
}
