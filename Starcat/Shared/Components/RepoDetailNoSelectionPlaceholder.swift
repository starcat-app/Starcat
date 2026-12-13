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

/// 提示始终由原生文字承担；装饰层的帧更新不参与文案布局、焦点或详情切换。
struct RepoDetailNoSelectionPlaceholder: View {
    private let titleKey: LocalizedStringKey?
    private let messageKey: LocalizedStringKey

    init(titleKey: LocalizedStringKey? = nil, messageKey: LocalizedStringKey = "empty.selectFromList") {
        self.titleKey = titleKey
        self.messageKey = messageKey
    }

    var body: some View {
        ZStack {
            RepoFishBackground()
                .accessibilityHidden(true)
            VStack(spacing: 8) {
                if let titleKey {
                    Text(titleKey)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.primary)
                }
                Text(messageKey)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: titleKey == nil ? .infinity : 320)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 24)
            .accessibilityElement(children: .combine)
            .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 只在当前窗口可见且活跃时播放。静态帧保留在原位，避免窗口切换时整片画布跳回开头。
private struct RepoFishBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.starcatReduceMotion) private var reduceMotion
    @Environment(\.starcatContinuousAnimationsPaused) private var paused
    @State private var windowVisible = false
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var artwork: RepoFishArtwork?
    @State private var scene = RepoFishScene()
    @State private var resting = false
    @State private var pointer: CGPoint?
    @State private var lastInteraction = CACurrentMediaTime()

    private var active: Bool {
        windowVisible && appearsActive && scenePhase == .active && !reduceMotion && !paused && !lowPower
    }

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
                }
                // 只有自然空闲才进入休眠，取消的旧任务不能暂停刚恢复的画布。
                if !Task.isCancelled { resting = true }
            }
        }
        .clipped()
        .background { SidebarWindowVisibilityProbe(isVisible: $windowVisible) }
        .task(id: colorScheme) {
            let prepared = await RepoFishArtwork.load(dark: colorScheme == .dark)
            guard !Task.isCancelled else { return }
            artwork = prepared
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .onChange(of: active) { _, _ in
            pointer = nil
            resting = false
        }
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
