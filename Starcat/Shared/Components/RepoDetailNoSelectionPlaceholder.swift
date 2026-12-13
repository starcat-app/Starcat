//
//  RepoDetailNoSelectionPlaceholder.swift
//  Starcat
//
//  详情区未选中条目时的共享占位视图。
//
//  仓库、时间线和 Gist 等详情列共用鱼群，各入口保留自己的选择提示。
//  列表空态、错误态和 Smart Collections 集合浏览态仍由各自页面处理。
//

import SwiftUI

/// 文字和鱼群共用空态的播放周期。只有出字或光标明灭时才更新提示，不随每帧重新排版。
struct RepoDetailNoSelectionPlaceholder: View {
    private let titleKey: LocalizedStringKey?
    private let messageKey: LocalizedStringKey
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.starcatReduceMotion) private var reduceMotion
    @Environment(\.starcatContinuousAnimationsPaused) private var paused
    @State private var windowVisible = false
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var resting = false
    @State private var glyphCount = 0
    @State private var typewriter = RepoDetailTypewriter.typing(0)

    init(titleKey: LocalizedStringKey? = nil, messageKey: LocalizedStringKey = "empty.selectFromList") {
        self.titleKey = titleKey
        self.messageKey = messageKey
    }

    var body: some View {
        let suppressMotion = reduceMotion || lowPower || paused
        let active = windowVisible && appearsActive && scenePhase == .active && !suppressMotion
        let staticPrompt = suppressMotion || resting || (windowVisible && !active)
        ZStack {
            RepoFishBackground(active: active, resting: $resting, onFrame: advancePrompt)
                .accessibilityHidden(true)
            RepoDetailPrompt(
                titleKey: titleKey, messageKey: messageKey,
                typewriter: staticPrompt ? .finished(cursor: false) : typewriter,
                glyphCount: $glyphCount
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { SidebarWindowVisibilityProbe(isVisible: $windowVisible) }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .onChange(of: suppressMotion, initial: true) { _, disabled in
            if disabled { typewriter = .finished(cursor: false) }
        }
        .onChange(of: active) { _, active in
            // 初次挂窗前的 inactive 不算播放过，实际离场时才结束未打完的文案。
            if !active { typewriter = .finished(cursor: false) }
            resting = false
        }
    }

    /// 鱼群时间只在播放时推进。已经显示过全文的提示在唤醒或调整窗口时不会重新打字。
    private func advancePrompt(at elapsed: TimeInterval) {
        guard glyphCount > 0 else { return }
        let next = RepoDetailTypewriter.frame(at: elapsed, glyphCount: glyphCount)
        guard next != typewriter, !typewriter.isFinished || next.isFinished else { return }
        typewriter = next
    }
}

/// 时间线先为说明占好位置，标题完成后仅改变说明透明度。
private struct RepoDetailPrompt: View {
    let titleKey: LocalizedStringKey?
    let messageKey: LocalizedStringKey
    let typewriter: RepoDetailTypewriter
    @Binding var glyphCount: Int
    @Environment(\.starcatInterfaceScale) private var scale
    @Environment(\.starcatReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 8) {
            Text(titleKey ?? messageKey)
                .font(scale.font(.bodyEmphasis))
                .foregroundStyle(titleKey == nil ? Color.secondary : Color.primary)
                .textRenderer(typewriter)
                .allowsHitTesting(false)
                .onPreferenceChange(Text.LayoutKey.self) { layouts in
                    // 取本地化和换行后的真实字形数量，避免用英文 key 的长度计算结束时间。
                    guard let layout = layouts.first?.layout else { return }
                    let count = layout.reduce(0) { count, line in
                        count + line.reduce(0) { $0 + $1.count }
                    }
                    if glyphCount != count { glyphCount = count }
                }
            if titleKey != nil {
                Text(messageKey)
                    .font(scale.font(.caption))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .allowsHitTesting(false)
                    .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                        if typewriter.isFinished, layouts.first?.layout.isTruncated == true {
                            Color.clear.contentShape(Rectangle()).help(Text(messageKey))
                        }
                    }
                    .frame(maxWidth: scale.scaled(400))
                    .opacity(typewriter.isFinished ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: typewriter.isFinished)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 24)
        .accessibilityElement(children: .combine)
    }
}

/// 保留原生 Text 的完整布局与朗读内容，只绘制已输入的部分。光标不占字宽，也不参与换行。
enum RepoDetailTypewriter: TextRenderer, Equatable {
    case typing(Int)
    case finished(cursor: Bool)

    var isFinished: Bool {
        if case .finished = self { return true }
        return false
    }

    /// 打完后从亮光标开始，每半秒切换一次，使用同一时间基准避免累计误差。
    static func frame(at elapsed: TimeInterval, glyphCount: Int) -> Self {
        let duration = Double(glyphCount) * 0.08
        if elapsed < duration { return .typing(Int(elapsed / 0.08)) }
        return .finished(cursor: Int((elapsed - duration) / 0.5).isMultiple(of: 2))
    }

    var displayPadding: EdgeInsets { EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 5) }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        guard var bounds = layout.first?.typographicBounds.rect else { return }
        var edge = bounds.minX
        switch self {
        case .typing(var remaining):
            for line in layout {
                for run in line where remaining > 0 {
                    let visible = run.prefix(remaining)
                    context.draw(visible)
                    remaining -= visible.count
                    bounds = visible.typographicBounds.rect
                    edge = bounds.maxX
                }
            }
        case .finished(let cursor):
            for line in layout { context.draw(line) }
            guard cursor, let last = layout.last else { return }
            bounds = last.typographicBounds.rect
            edge = bounds.maxX
        }
        let caret = CGRect(x: edge + 1, y: bounds.minY + 1, width: 1.5, height: bounds.height - 2)
        context.fill(Path(caret), with: .color(.secondary))
    }
}

/// 每帧的场景变化留在画布内部，静态帧保留在原位，避免窗口切换时鱼群跳回开头。
private struct RepoFishBackground: View {
    let active: Bool
    @Binding var resting: Bool
    let onFrame: (TimeInterval) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var artwork: RepoFishArtwork?
    @State private var scene = RepoFishScene()
    @State private var pointer: CGPoint?
    @State private var lastInteraction = CACurrentMediaTime()

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let playing = active && !resting && artwork != nil
            Canvas { [artwork, scene] context, bounds in
                guard let artwork, bounds.width > 0, bounds.height > 0 else { return }
                scene.draw(in: context, size: bounds, artwork: artwork)
            }
            .background { RepoFishGrid() }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                guard active else { return }
                switch phase {
                case .active(let location):
                    pointer = location
                    lastInteraction = CACurrentMediaTime()
                    resting = false
                case .ended:
                    pointer = nil
                }
            }
            .task(id: playing ? size : .zero) {
                guard playing, size.width > 0, size.height > 0 else { return }
                lastInteraction = CACurrentMediaTime()
                await RepoFishScene.play(lastInteraction: { lastInteraction }) { step in
                    scene.advance(by: step, size: size, pointer: pointer)
                    onFrame(scene.elapsed)
                }
                // 只有自然空闲才进入休眠，取消的旧任务不能暂停刚恢复的画布。
                if !Task.isCancelled { resting = true }
            }
        }
        .clipped()
        .task(id: colorScheme) {
            let prepared = await RepoFishArtwork.load(dark: colorScheme == .dark)
            guard !Task.isCancelled else { return }
            artwork = prepared
        }
        .onChange(of: active) { _, _ in pointer = nil }
    }
}

/// 网格只随窗口尺寸变化，不和鱼身一起每帧重建。
private struct RepoFishGrid: View {
    var body: some View {
        Canvas { context, size in
            let unit = RepoFishScene.cellWidth(size)
            guard unit > 0 else { return }
            var grid = Path()
            for column in stride(from: unit, to: size.width, by: unit) {
                grid.move(to: CGPoint(x: column, y: 0))
                grid.addLine(to: CGPoint(x: column, y: size.height))
            }
            for row in stride(from: unit * 1.5, to: size.height, by: unit * 1.5) {
                grid.move(to: CGPoint(x: 0, y: row))
                grid.addLine(to: CGPoint(x: size.width, y: row))
            }
            context.stroke(grid, with: .color(.primary.opacity(0.045)), lineWidth: 0.5)
        }
    }
}
