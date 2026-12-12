//
//  StorageUsageDotBar.swift
//  Starcat
//
//  用量点阵只绘制已经采集的快照。扫描和消散均为一次性反馈，静止时不运行逐帧计时器。
//

import SwiftUI

/// 先保持旧比例尺，让缩短的部分可见，再按新总量填满整条。末尾空白只存在于两段动画之间。
struct StorageUsageBarLayout {
    let fractions: [Double]
    let dispersion: Double

    init(snapshot: StorageCacheUsageOverviewSnapshot, reduction: StorageUsageReduction?, progress: Double) {
        guard let reduction, reduction.after == snapshot, progress < 1 else {
            let total = Double(max(1, snapshot.totalBytes))
            fractions = snapshot.segments.map { Double($0.bytes) / total }
            dispersion = 0
            return
        }

        let shrink = Self.ease(progress / 0.5)
        let refill = Self.ease((progress - 0.56) / 0.44)
        let previousTotal = Double(reduction.before.totalBytes)
        let newTotal = Double(max(1, snapshot.totalBytes))
        fractions = zip(reduction.before.segments, snapshot.segments).map { old, new in
            let shrinking = Double(old.bytes) + Double(new.bytes - old.bytes) * shrink
            return (1 - refill) * shrinking / previousTotal + refill * Double(new.bytes) / newTotal
        }
        dispersion = min(1, progress / 0.68)
    }

    private static func ease(_ value: Double) -> Double {
        let clamped = min(1, max(0, value))
        return clamped * clamped * (3 - 2 * clamped)
    }
}

/// 首帧先遮住点阵，避免整条先亮再清空。只有手动重算才保留未扫过的旧分段。
enum StorageUsageScan: Equatable {
    case waiting
    case initial
    case refresh(UUID)

    /// 表单滚动时可能多次调用 onAppear，只有本次加载后的第一次挂载需要点亮。
    mutating func revealIfNeeded() {
        if self == .waiting { self = .initial }
    }

    var remainingOpacity: Double {
        if case .refresh = self { return 0.45 }
        return 0
    }

    /// 扫光两端移出边界，首尾都不留高光；清理动画始终独占整条点阵。
    func edge(width: CGFloat, phase: Double, animated: Bool) -> CGFloat {
        guard animated else { return width + 32 }
        return (width + 64) * (self == .waiting ? 0 : phase) - 32
    }
}

/// 每类一个 Canvas，悬停区域与实际分段共用宽度。极小分段不强行扩宽，仍能从图例聚焦。
struct StorageUsageDotBar: View {
    let snapshot: StorageCacheUsageOverviewSnapshot
    let reduction: StorageUsageReduction?
    let scan: StorageUsageScan
    let active: StorageCacheUsageGroup?
    @Binding var hovered: StorageCacheUsageGroup?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.starcatReduceMotion) private var reduceMotion

    var body: some View {
        let animateScan = !reduceMotion && snapshot.totalBytes > 0 && reduction == nil
        GeometryReader { geometry in
            // 动画闭包只捕获宽度值，GeometryProxy 留在当前布局回调中。
            let width = geometry.size.width
            KeyframeAnimator(initialValue: 1.0, trigger: reduceMotion ? nil : reduction) { progress in
                let layout = StorageUsageBarLayout(
                    snapshot: snapshot, reduction: reduction, progress: reduceMotion ? 1 : progress
                )
                HStack(spacing: 0) {
                    ForEach(snapshot.segments.indices, id: \.self) { index in
                        let segment = snapshot.segments[index]
                        let color = segment.group.color(for: colorScheme)
                        dots(color: color, index: index)
                            .frame(width: width * layout.fractions[index])
                            .opacity(active == nil || active == segment.group ? 1 : 0.32)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: active)
                            .contentShape(Rectangle())
                            .onHover { inside in
                                if inside { hovered = segment.group }
                                else if hovered == segment.group { hovered = nil }
                            }
                    }
                }
                .keyframeAnimator(initialValue: 1.0, trigger: scan) { bar, phase in
                    let edge = scan.edge(width: width, phase: phase, animated: animateScan)
                    // 只移动遮罩，色段比例、点阵纹理和悬停区域从第一帧起就保持最终尺寸。
                    bar.mask(alignment: .leading) {
                        Rectangle()
                            .frame(width: min(width, max(0, edge)))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.black.opacity(scan.remainingOpacity))
                    }
                    .overlay(alignment: .leading) {
                        if edge > -32 && edge < width + 32 {
                            LinearGradient(
                                colors: [.clear, .white.opacity(0.12), .white.opacity(0.65), .clear],
                                startPoint: .leading, endPoint: .trailing
                            )
                            .frame(width: 48)
                            .offset(x: edge - 32)
                            .allowsHitTesting(false)
                        }
                    }
                } keyframes: { _ in
                    MoveKeyframe(0)
                    CubicKeyframe(1, duration: animateScan ? 1.05 : 0)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(alignment: .leading) {
                    if let reduction, layout.dispersion > 0, layout.dispersion < 1 {
                        ForEach(snapshot.segments.indices, id: \.self) { index in
                            let segment = snapshot.segments[index]
                            if (reduction.action == .all || reduction.action.group == segment.group),
                               reduction.before.segments[index].bytes > segment.bytes {
                                let edge = layout.fractions[...index].reduce(0, +) * width
                                particles(color: segment.group.color(for: colorScheme), progress: layout.dispersion)
                                    .offset(x: edge - 10)
                            }
                        }
                    }
                }
            } keyframes: { _ in
                MoveKeyframe(0)
                LinearKeyframe(1, duration: reduction == nil || reduceMotion ? 0 : 0.92)
            }
        }
        .frame(height: 60)
        .background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
    }

    /// 按亮度合并路径，避免单独创建近千个 SwiftUI 视图。固定相位让悬停和刷新时的纹理保持稳定。
    private func dots(color: Color, index: Int) -> some View {
        let selected = active == snapshot.segments[index].group
        return Canvas { context, size in
            guard size.width > 0 else { return }
            let bounds = Path(CGRect(origin: .zero, size: size))
            context.fill(bounds, with: .color(color.opacity(selected ? 0.24 : 0.13)))
            let radii = [0.77, 1.03, 1.26, 1.51]
            let opacity = [0.24, 0.48, 0.75, 1.0]
            var layers = Array(repeating: Path(), count: radii.count)
            for column in 0..<Int((size.width / 5).rounded()) {
                let position = Double(column + index * 7)
                let wave = 5.2 + sin(position * 0.18 + Double(index)) * 2.85
                    + cos(position * 0.39 + Double(index) * 1.6) * 1.55
                for row in 0..<12 {
                    let seed = sin(Double(row + 17) * 59.73 + position * 31.8) * 23743.53
                    let noise = seed.truncatingRemainder(dividingBy: 1) * 0.44
                    let brightness = (abs(Double(row) - wave) - 2) * 0.16 + noise + (row == 0 || row == 11 ? 0.32 : 0.1)
                    let level = brightness < 0.02 ? 0 : brightness < 0.35 ? 1 : brightness < 0.69 ? 2 : 3
                    let radius = radii[level]
                    let left = Double(column * 5) + 2.5 - radius
                    let top = Double(row * 5) + 2.5 - radius
                    layers[level].addEllipse(in: CGRect(x: left, y: top, width: 2 * radius, height: 2 * radius))
                }
            }
            for level in layers.indices {
                context.fill(layers[level], with: .color(color.opacity(opacity[level])))
            }
            context.stroke(bounds, with: .color(color.opacity(selected ? 1 : 0.65)), lineWidth: selected ? 3 : 1.5)
        }
    }

    /// 粒子只从缩短的边缘散出；运动限制在图表上下的留白内，避免遮挡说明与图例。
    private func particles(color: Color, progress: Double) -> some View {
        Canvas { context, _ in
            for index in 0..<64 {
                let seed = Double(index) * 2.39996
                let phase = (progress * 2 + Double(index % 23) / 23).truncatingRemainder(dividingBy: 1)
                let left = 9 + sin(seed) * 4 + phase * (13 + 12 * cos(seed * 4))
                let top = 9 + Double(index * 17 % 58) + 8 * phase * sin(seed * 3)
                let diameter = 2.8 - phase * 1.8
                let particle = Path(ellipseIn: CGRect(x: left, y: top, width: diameter, height: diameter))
                context.opacity = (1 - phase) * min(1, (1 - progress) * 4)
                context.fill(particle, with: .color(index.isMultiple(of: 3) ? .primary : color))
            }
        }
        .frame(width: 40, height: 76)
        .allowsHitTesting(false)
    }
}
