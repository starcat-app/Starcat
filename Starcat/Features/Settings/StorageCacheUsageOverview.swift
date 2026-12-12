//
//  StorageCacheUsageOverview.swift
//  Starcat
//
//  设置 → 数据与存储。点阵按本页 15 个项目的字节数分配宽度。
//  草稿和会话也在统计范围内，总览只定位明细，清理仍需经过原有确认。
//

import SwiftUI

/// 与清理确认、明细行共用身份。图表按用途统计，表单按操作影响分组，两者不能互推。
enum StorageAction: String, CaseIterable, Identifiable {
    case readme, image, archive, translation, anySearch, wiki, issueTimeline, recommendation
    case aiContext, codeFlow, codebaseMemory, ragIndex, issueCommentDraft, chatHistory, ragHistory
    case all

    var id: String { rawValue }
    var titleKey: String { self == .all ? "settings.storage.clearAll" : "settings.storage.\(rawValue)" }

    var group: StorageCacheUsageGroup? {
        switch self {
        case .readme, .image, .archive, .translation: .content
        case .anySearch, .wiki, .issueTimeline, .issueCommentDraft, .recommendation: .discovery
        case .chatHistory, .ragIndex, .ragHistory, .aiContext: .ai
        case .codeFlow, .codebaseMemory: .code
        case .all: nil
        }
    }

    enum Section { case content, generated, index, history }

    var section: Section? {
        switch self {
        case .readme, .image, .archive, .translation, .anySearch, .wiki, .issueTimeline, .recommendation: .content
        case .aiContext, .codeFlow, .codebaseMemory: .generated
        case .ragIndex: .index
        case .issueCommentDraft, .chatHistory, .ragHistory: .history
        case .all: nil
        }
    }
}

/// Cache Usage 总览的合并大类。
enum StorageCacheUsageGroup: String, CaseIterable, Identifiable {
    case content
    case discovery
    case ai
    case code

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .content: return "settings.storage.cacheOverview.group.content"
        case .discovery: return "settings.storage.cacheOverview.group.discovery"
        case .ai: return "settings.storage.cacheOverview.group.ai"
        case .code: return "settings.storage.cacheOverview.group.code"
        }
    }

    /// 亮色主题色点 / 色段。
    private var lightHex: UInt32 {
        switch self {
        case .content: return 0x3B82F6   // 蓝：README / 图片 / 归档等
        case .discovery: return 0x64748B // 灰蓝：搜索 / Wiki / Issue
        case .ai: return 0x8B5CF6        // 紫：对话 / RAG / 推荐
        case .code: return 0xE8A87C      // 桃橙：CodeFlow / Codebase Memory
        }
    }

    /// 暗色主题略提亮，保持同色相。
    private var darkHex: UInt32 {
        switch self {
        case .content: return 0x60A5FA
        case .discovery: return 0x94A3B8
        case .ai: return 0xA78BFA
        case .code: return 0xF0B48A
        }
    }

    func color(for colorScheme: ColorScheme) -> Color {
        Color.fromHex6(colorScheme == .dark ? darkHex : lightHex)
    }
}

/// 单个大类的字节占用。
struct StorageCacheUsageSegment: Identifiable, Equatable {
    let group: StorageCacheUsageGroup
    let bytes: Int64

    var id: String { group.id }
}

/// 汇总和明细共用同一份采样。相同用量按表单顺序取首项，避免刷新后定位目标跳动。
struct StorageCacheUsageOverviewSnapshot: Equatable {
    let bytes: [StorageAction: Int64]
    let segments: [StorageCacheUsageSegment]
    let totalBytes: Int64

    init(bytes: [StorageAction: Int64]) {
        self.bytes = bytes
        segments = StorageCacheUsageGroup.allCases.map { group in
            let size = bytes.reduce(Int64.zero) { sum, item in
                item.key.group == group ? sum + item.value : sum
            }
            return StorageCacheUsageSegment(group: group, bytes: size)
        }
        totalBytes = segments.reduce(0) { $0 + $1.bytes }
    }

    func largest(in group: StorageCacheUsageGroup? = nil) -> StorageAction? {
        StorageAction.allCases.filter { item in
            item != .all && (group == nil || item.group == group) && bytes[item, default: 0] > 0
        }.max { bytes[$0, default: 0] < bytes[$1, default: 0] }
    }
}

/// 仅由已确认的清理产生。普通刷新、后台预拉和其他项目的变化不能冒充清理结果。
struct StorageUsageReduction: Equatable {
    let action: StorageAction
    let before: StorageCacheUsageOverviewSnapshot
    let after: StorageCacheUsageOverviewSnapshot

    var removedBytes: Int64 { before.totalBytes - after.totalBytes }

    init?(action: StorageAction, before: StorageCacheUsageOverviewSnapshot, after: StorageCacheUsageOverviewSnapshot) {
        guard before.totalBytes > after.totalBytes,
              action == .all || before.bytes[action, default: 0] > after.bytes[action, default: 0] else { return nil }
        self.action = action
        self.before = before
        self.after = after
    }
}

/// 同一个分组既可从点阵悬停，也可从图例用键盘聚焦。底部入口始终定位全局最大项。
struct StorageCacheUsageOverviewCard: View {
    let snapshot: StorageCacheUsageOverviewSnapshot
    var reduction: StorageUsageReduction?
    var isLoading = false
    var isRefreshing = false
    var isClearing = false
    var disabled = false
    let refresh: () -> Void
    let reveal: (StorageAction) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Environment(\.starcatReduceMotion) private var reduceMotion
    @State private var hovered: StorageCacheUsageGroup?
    @FocusState private var focused: StorageCacheUsageGroup?
    @State private var scan: StorageUsageScan = .waiting

    private var active: StorageCacheUsageGroup? { isRefreshing || isClearing ? nil : hovered ?? focused }
    private var result: StorageUsageReduction? { reduction?.after == snapshot ? reduction : nil }
    private var canInteract: Bool { !disabled && !isLoading && !isRefreshing && !isClearing }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isLoading {
                SkeletonAnimatedPhase { phase in
                    let palette = SkeletonPalette.forColorScheme(colorScheme)
                    VStack(alignment: .leading, spacing: 10) {
                        SkeletonBlock(width: 140, height: 24, phase: phase, palette: palette)
                        SkeletonBlock(height: 20, phase: phase, palette: palette)
                        SkeletonBlock(height: 60, cornerRadius: 8, phase: phase, palette: palette)
                        SkeletonBlock(height: 46, phase: phase, palette: palette)
                        SkeletonBlock(height: 28, phase: phase, palette: palette)
                    }
                }
                .accessibilityLabel(Text("settings.storage.cacheOverview.calculating"))
            } else {
                header
                // 统计很快时骨架可能只存在一帧，等点阵挂载后再触发入场。
                StorageUsageDotBar(snapshot: snapshot, reduction: result, scan: scan, active: active, hovered: $hovered)
                    .onAppear { scan.revealIfNeeded() }
                legendGrid
                Divider()
                footer
            }
        }
        .padding(.vertical, 4)
        .onChange(of: isLoading) {
            if isLoading { scan = .waiting }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isLoading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("settings.storage.cacheOverview.localUsage"))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: byteText(snapshot.totalBytes))
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText(value: Double(snapshot.totalBytes)))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: snapshot.totalBytes)
                    .fixedSize()
                Text("settings.storage.cacheOverview.localUsage")
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Spacer(minLength: 0)
                ViewThatFits(in: .horizontal) {
                    Button("settings.storage.layout.refresh", action: startScan)
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .fixedSize()
                        .disabled(!canInteract)
                    SyncIconButton(
                        isRefreshing: isRefreshing, disabled: !canInteract, frameSize: 28,
                        tooltip: String.l10n("settings.storage.layout.refresh"), action: startScan
                    )
                }
            }
            HStack(spacing: 4) {
                if result != nil && active == nil {
                    Image(systemName: "checkmark").foregroundStyle(.green).accessibilityHidden(true)
                }
                let message = status
                ViewThatFits(in: .horizontal) {
                    Text(verbatim: message).lineLimit(2, reservesSpace: true).fixedSize()
                    if let active, let segment = snapshot.segments.first(where: { $0.group == active }),
                       let item = snapshot.largest(in: active) {
                        // 长译文把类别和最大项各放一行，字节数始终完整。
                        VStack(alignment: .leading, spacing: 0) {
                            Text(verbatim: "\(String.l10n(active.titleKey)) · \(percentage(segment))")
                            itemAndSize(item)
                        }
                    } else {
                        Text(verbatim: message).lineLimit(2, reservesSpace: true)
                    }
                }
                .help(message)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .contentTransition(.opacity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: active)
        }
    }

    private func startScan() {
        scan = .refresh(UUID())
        refresh()
    }

    private func itemAndSize(_ item: StorageAction) -> some View {
        HStack(spacing: 6) {
            Text(LocalizedStringKey(item.titleKey)).lineLimit(1).truncationMode(.middle)
            Text(verbatim: byteText(snapshot.bytes[item, default: 0])).monospacedDigit().fixedSize()
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let item = snapshot.largest() {
                Image(systemName: item == .archive ? "doc.zipper" : "internaldrive")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                let message = String(
                    format: String.l10n("settings.storage.cacheOverview.largestFormat"), locale: locale,
                    String.l10n(item.titleKey), byteText(snapshot.bytes[item, default: 0])
                )
                ViewThatFits(in: .horizontal) {
                    Text(verbatim: message).fixedSize()
                    itemAndSize(item)
                }
                .font(.caption)
                .help(message)
                Spacer(minLength: 0)
                Button("settings.storage.cacheOverview.details") { reveal(item) }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .fixedSize()
                    .disabled(!canInteract)
            } else {
                Text("settings.storage.cacheOverview.empty")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: 26)
    }

    private var status: String {
        if isRefreshing { return String.l10n("settings.storage.cacheOverview.calculating") }
        if isClearing { return String.l10n("settings.storage.clearing") }
        if let active, let segment = snapshot.segments.first(where: { $0.group == active }) {
            return summary(segment)
        }
        if let result {
            return String(
                format: String.l10n("settings.storage.cacheOverview.removedFormat"), locale: locale,
                String.l10n(result.action.titleKey), byteText(result.removedBytes)
            )
        }
        return String.l10n("settings.storage.cacheOverview.scope")
    }

    private func summary(_ segment: StorageCacheUsageSegment) -> String {
        let group = String.l10n(segment.group.titleKey)
        guard let item = snapshot.largest(in: segment.group), snapshot.totalBytes > 0 else {
            return "\(group) · \(byteText(0))"
        }
        return String(
            format: String.l10n("settings.storage.cacheOverview.focusFormat"), locale: locale,
            group, percentage(segment), String.l10n(item.titleKey), byteText(snapshot.bytes[item, default: 0])
        )
    }

    private func percentage(_ segment: StorageCacheUsageSegment) -> String {
        let ratio = Double(segment.bytes) / Double(max(1, snapshot.totalBytes))
        return ratio.formatted(.percent.precision(.fractionLength(0...1)).locale(locale))
    }

    private func byteText(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file, spellsOutZero: false).locale(locale))
    }

    /// 长译文或大字号挤不下两列时，保留原字号和完整的容量数字。
    private var legendGrid: some View {
        ViewThatFits(in: .horizontal) {
            Grid(horizontalSpacing: 16, verticalSpacing: 2) {
                ForEach(Array(stride(from: 0, to: snapshot.segments.count, by: 2)), id: \.self) { index in
                    GridRow {
                        ForEach(snapshot.segments[index...].prefix(2)) { segment in
                            legendRow(segment)
                        }
                    }
                }
            }
            VStack(spacing: 2) {
                ForEach(snapshot.segments) { segment in
                    legendRow(segment)
                }
            }
        }
    }

    private func legendRow(_ segment: StorageCacheUsageSegment) -> some View {
        let color = segment.group.color(for: colorScheme)
        let selected = active == segment.group
        return HStack(spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(LocalizedStringKey(segment.group.titleKey))
                .font(.caption)
                .fixedSize()
            Spacer(minLength: 4)
            Text(verbatim: byteText(segment.bytes))
                .font(.caption)
                .foregroundStyle(selected ? .primary : .secondary)
                .monospacedDigit()
                .fixedSize()
        }
        .padding(.horizontal, 6)
        .frame(minHeight: 24)
        .background(RoundedRectangle(cornerRadius: 5).fill(color.opacity(selected ? 0.15 : 0)))
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(color.opacity(selected ? 0.4 : 0)))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: selected)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hovered = segment.group }
            else if hovered == segment.group { hovered = nil }
        }
        .focusable()
        .focused($focused, equals: segment.group)
        .focusEffectDisabled()
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(verbatim: summary(segment)))
    }
}

#Preview("StorageCacheUsageOverviewCard") {
    Form {
        Section {
            StorageCacheUsageOverviewCard(
                snapshot: .init(bytes: [
                    .readme: 48_000_000, .image: 120_000_000, .archive: 288_000_000, .translation: 24_000_000,
                    .wiki: 96_000_000, .ragIndex: 180_000_000, .aiContext: 60_000_000, .codeFlow: 144_000_000
                ]),
                refresh: {}, reveal: { _ in }
            )
        }
    }
    .formStyle(.grouped)
    .frame(width: 560)
}
