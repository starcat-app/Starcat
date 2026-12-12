//
//  StorageCacheUsageOverviewTests.swift
//  StarcatTests
//
//  使用合成字节数验证数据与存储总览，避免读写真实账号的缓存与会话。
//

import Foundation
import Testing
@testable import Starcat

/// 图表的四类占比、折叠明细定位和清理反馈必须来自同一份统计。
@Suite("数据与存储 · 用量点阵")
struct StorageCacheUsageOverviewTests {
    private let sample = StorageCacheUsageOverviewSnapshot(bytes: [
        .archive: 288, .readme: 48, .image: 120, .translation: 24,
        .wiki: 96, .ragIndex: 180, .aiContext: 60, .codeFlow: 144
    ])

    @Test("首帧不闪出完整用量，点阵从左向右点亮，减少动态时直接显示结果")
    func initialScan() {
        let width: CGFloat = 380
        var scan = StorageUsageScan.waiting
        let first = scan.edge(width: width, phase: 1, animated: true)
        #expect(first < 0)
        scan.revealIfNeeded()
        #expect(scan == .initial)
        #expect(scan.edge(width: width, phase: 0, animated: true) == first)
        #expect(scan.remainingOpacity == 0)
        #expect(scan.edge(width: width, phase: 0.5, animated: true) == width / 2)
        #expect(scan.edge(width: width, phase: 1, animated: true) > width)
        #expect(StorageUsageScan.waiting.edge(width: width, phase: 0, animated: false) > width)
    }

    @Test("手动刷新保留未扫过的旧分段，滚回卡片不重播入场")
    func manualScan() {
        let refresh = StorageUsageScan.refresh(UUID())
        var scan = refresh
        #expect(scan.remainingOpacity > 0 && scan.remainingOpacity < 1)
        scan.revealIfNeeded()
        #expect(scan == refresh)
    }

    @Test("全部十五项各计一次，草稿和会话仍定位至独立的用户内容组")
    func groupingAndDisclosure() {
        let entries = StorageAction.allCases.filter { $0 != .all }
        let snapshot = StorageCacheUsageOverviewSnapshot(bytes: Dictionary(uniqueKeysWithValues: entries.map { ($0, 1) }))
        #expect(snapshot.totalBytes == 15)
        #expect(snapshot.segments.map(\.bytes) == [4, 5, 4, 2])
        #expect(snapshot.largest() == .readme)
        #expect(entries.allSatisfy { $0.section != nil })
        #expect(StorageAction.issueCommentDraft.group == .discovery)
        #expect(StorageAction.aiContext.group == .ai)
        #expect(StorageAction.aiContext.section == .generated)
        #expect(StorageAction.ragIndex.section == .index)
        #expect(StorageAction.archive.section == .content)
        #expect(entries.filter { $0.section == .history } == [.issueCommentDraft, .chatHistory, .ragHistory])
        #expect(StorageAction.all.section == nil)
    }

    @Test("ZIP 清理时其他分类先保持宽度，复位后按新总量铺满")
    func shrinkThenRebalance() throws {
        var bytes = sample.bytes
        bytes[.archive] = 0
        let after = StorageCacheUsageOverviewSnapshot(bytes: bytes)
        let reduction = try #require(StorageUsageReduction(action: .archive, before: sample, after: after))
        #expect(sample.largest() == .archive)
        #expect(sample.largest(in: .ai) == .ragIndex)
        #expect(after.largest() == .ragIndex)
        #expect(after.totalBytes == 672)
        #expect(reduction.removedBytes == 288)
        let start = StorageUsageBarLayout(snapshot: after, reduction: reduction, progress: 0)
        let middle = StorageUsageBarLayout(snapshot: after, reduction: reduction, progress: 0.5)
        let end = StorageUsageBarLayout(snapshot: after, reduction: reduction, progress: 1)
        #expect(start.fractions == [0.5, 0.1, 0.25, 0.15])
        #expect(middle.fractions == [0.2, 0.1, 0.25, 0.15])
        #expect(middle.dispersion > 0)
        #expect(abs(end.fractions.reduce(0, +) - 1) < 0.0001)
        #expect(end.fractions.first == 192.0 / 672.0)
        #expect(end.dispersion == 0)
    }

    @Test("清空所有项目后分段归零，保留图例，不提供无效定位")
    func emptyState() throws {
        let empty = StorageCacheUsageOverviewSnapshot(bytes: [:])
        let reduction = try #require(StorageUsageReduction(action: .all, before: sample, after: empty))
        #expect(empty.largest() == nil)
        #expect(empty.largest(in: .discovery) == nil)
        for progress in [0.5, 0.75, 1] {
            let layout = StorageUsageBarLayout(snapshot: empty, reduction: reduction, progress: progress)
            #expect(layout.fractions == [0, 0, 0, 0])
        }
    }

    @Test("无减少、其他项目减少及后续刷新都不会误播清理结果")
    func noFalseFeedback() throws {
        let smaller = StorageCacheUsageOverviewSnapshot(bytes: [.archive: 288])
        #expect(StorageUsageReduction(action: .all, before: sample, after: sample) == nil)
        #expect(StorageUsageReduction(action: .archive, before: sample, after: smaller) == nil)
        let reduction = try #require(StorageUsageReduction(action: .all, before: sample, after: smaller))
        let updated = StorageUsageBarLayout(snapshot: sample, reduction: reduction, progress: 0.3)
        #expect(updated.dispersion == 0)
        #expect(updated.fractions == [0.5, 0.1, 0.25, 0.15])
    }

    @Test("极小用量不挤占其他分类，整个过渡期间宽度不超过容器")
    func tinySegmentAndBounds() throws {
        let after = StorageCacheUsageOverviewSnapshot(bytes: [.image: 1, .codeFlow: 144])
        let reduction = try #require(StorageUsageReduction(action: .all, before: sample, after: after))
        for step in 0...100 {
            let layout = StorageUsageBarLayout(snapshot: after, reduction: reduction, progress: Double(step) / 100)
            #expect(layout.fractions.allSatisfy { $0.isFinite && $0 >= 0 })
            #expect(layout.fractions.reduce(0, +) <= 1.000001)
        }
        let settled = StorageUsageBarLayout(snapshot: after, reduction: nil, progress: 1)
        #expect(settled.fractions == [1.0 / 145, 0, 0, 144.0 / 145])
    }
}
