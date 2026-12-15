//
//  JSONCacheFileUsage.swift
//  Starcat
//
//  JSON 磁盘缓存的用量索引。普通写入按文件更新，完整统计从后台读取元数据。
//

import Foundation

/// 所有者在同一执行器提交写入结果。扫描返回前如果有写入，保留已经更新的用量。
struct JSONCacheFileUsage: Sendable {
    private var sizes: [String: Int64] = [:]
    private(set) var totalBytes: Int64 = 0
    private(set) var revision: UInt64 = 0

    var itemCount: Int { sizes.count }

    /// 原子写入或实际删除成功之后记录一个文件。使用路径字符串统一枚举和写入得到的 URL。
    mutating func record(_ bytes: Int64?, at url: URL) {
        let path = url.path
        let previous = sizes[path] ?? 0
        sizes[path] = bytes
        totalBytes += (bytes ?? 0) - previous
        revision &+= 1
    }

    /// 完整统计只读取文件元数据，既不解析正文也不改变磁盘内容。
    static func scan(root: URL?, fileManager: FileManager) -> Self {
        var result = Self()
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let root, let files = fileManager.enumerator(at: root, includingPropertiesForKeys: keys) else {
            return result
        }
        for case let file as URL in files where file.pathExtension == "json" {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let size = values.fileSize else { continue }
            result.record(Int64(size), at: file)
        }
        return result
    }

    @concurrent nonisolated static func scanInBackground(root: URL?) async -> Self {
        scan(root: root, fileManager: FileManager())
    }

    mutating func replace(with scan: Self) {
        sizes = scan.sizes
        totalBytes = scan.totalBytes
        revision &+= 1
    }
}
