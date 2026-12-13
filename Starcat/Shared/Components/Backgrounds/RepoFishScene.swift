//
//  RepoFishScene.swift
//  Starcat
//
//  详情空态的游动轨迹和绘制。时间只由可见页面推进，恢复时不会追赶后台错过的帧。
//

import SwiftUI

/// 每个窗口独立维护鱼的位置和避让距离，预绘的字符纹理在窗口间共享。
struct RepoFishScene {
    private(set) var elapsed: TimeInterval = 0
    private var school: [Fish] = [
        Fish(species: .shark, start: 0.33, lane: 0.23, period: 27, scale: 0.95),
        Fish(species: .hammerhead, start: 0.31, lane: 0.76, period: 32, scale: 0.85),
        Fish(species: .koi, start: 0.30, lane: 0.14, period: 24, scale: 0.64),
        Fish(species: .koi, start: 0.57, lane: 0.87, period: 21, scale: 0.79)
    ]

    /// 高频只维持在入场和交互阶段，空闲半分钟后连计时任务一起结束。
    static func frameInterval(idle: TimeInterval) -> TimeInterval? {
        guard idle < 30 else { return nil }
        return idle < 10 ? 1.0 / 60 : 1.0 / 30
    }

    /// 直接在空态的视图任务中跑整群鱼，不另起计时器。离场取消会唤醒休眠并结束循环。
    /// 按目标时间排帧，扣除计算和调度耗时；错过一整帧时重设基准，避免连续补帧。
    @MainActor
    static func play(lastInteraction: () -> TimeInterval, advance: (TimeInterval) -> Void) async {
        var previous = CACurrentMediaTime()
        var deadline = previous
        while !Task.isCancelled {
            let now = CACurrentMediaTime()
            guard let interval = frameInterval(idle: now - lastInteraction()) else { return }
            advance(now - previous)
            previous = now
            deadline += interval
            let finished = CACurrentMediaTime()
            if deadline <= finished { deadline = finished + interval }
            do {
                try await Task.sleep(for: .seconds(deadline - finished))
            } catch {
                return
            }
        }
    }

    /// 用时间差而非帧数控制速度。暂时阻塞或窗口拖动结束时，限制单步位移以免突然跳跃。
    mutating func advance(by interval: TimeInterval, size: CGSize, pointer: CGPoint?) {
        let step = min(0.15, max(0, interval))
        elapsed += step
        let response = 1 - exp(-step * 5)
        for index in school.indices {
            var target = CGSize.zero
            if let pointer {
                let origin = school[index].pose(at: elapsed, size: size).center
                let horizontal = origin.x - pointer.x
                let vertical = origin.y - pointer.y
                let distance = hypot(horizontal, vertical)
                let radius = min(140, min(size.width, size.height) * 0.3)
                let gain = max(0, radius - distance) * 0.42 / max(8, distance)
                target = CGSize(width: horizontal * gain, height: vertical * gain)
            }
            let previous = school[index].offset
            school[index].offset = CGSize(
                width: previous.width + (target.width - previous.width) * response,
                height: previous.height + (target.height - previous.height) * response
            )
        }
    }

    /// 以画布左上为原点。鱼群沿边缘游动，中央保留原生提示文字的阅读区。
    func draw(in context: GraphicsContext, size: CGSize, artwork: RepoFishArtwork) {
        let unit = Self.cellWidth(size)
        var current = Path()
        // 一小群断续的短划线带出水流方向，不为每一粒建立视图或独立时钟。
        for index in 0..<96 {
            let group = Double(index / 12)
            let phase = Double(index) * 2.39996
            let drift = (1 + group * 0.618 + elapsed / 56 + sin(phase) * 0.072).truncatingRemainder(dividingBy: 1)
            let band = (index / 12).isMultiple(of: 2) ? 0.26 : 0.74
            let level = band + sin(group + drift * 9) * 0.095 + cos(phase * 1.7) * 0.036
            current.addRect(CGRect(x: drift * size.width, y: level * size.height, width: unit * 0.43, height: 0.8))
        }
        context.fill(current, with: .color(.primary.opacity(0.23)))

        for fish in school {
            guard let frames = artwork.frames[fish.species], !frames.isEmpty else { continue }
            let phase = elapsed / (1.6 * fish.scale) + fish.start
            let frame = frames[Int(phase * Double(frames.count)) % frames.count]
            let pose = fish.pose(at: elapsed, size: size)
            let center = CGPoint(x: pose.center.x + fish.offset.width, y: pose.center.y + fish.offset.height)
            stamp(frame, in: context, center: center, angle: pose.angle,
                  scale: unit * fish.scale / 8, opacity: 0.78 * fish.scale)
        }
    }

    /// 一条鱼只贴一次图，局部变换只作用于本次绘制，不改变后续鱼的位置。
    private func stamp(_ image: CGImage, in context: GraphicsContext, center: CGPoint, angle: Double,
                       scale: Double, opacity: Double) {
        var local = context
        local.translateBy(x: center.x, y: center.y)
        local.rotate(by: .radians(angle))
        local.opacity = opacity
        local.draw(Image(decorative: image, scale: 1 / scale).interpolation(.low), at: .zero)
    }

    static func cellWidth(_ size: CGSize) -> CGFloat {
        min(8, size.width / 114, size.height / 70)
    }

    /// 两条横向航线和两条纵向航线交错。整条鱼游出边界后才从另一侧入场。
    private struct Fish {
        let species: RepoFishArtwork.Species
        let start: Double
        let lane: Double
        let period: Double
        let scale: Double
        var offset = CGSize.zero

        func pose(at time: TimeInterval, size: CGSize) -> (center: CGPoint, angle: Double) {
            let vertical = species == .koi
            let axis = vertical ? size.height : size.width
            let breadth = vertical ? size.width : size.height
            let margin = RepoFishScene.cellWidth(size) * 22 * scale
            let progress = (start + time / period).truncatingRemainder(dividingBy: 1)
            let forward = progress * (axis + margin * 2) - margin
            let wave = progress * 2 * .pi + lane * 8
            let amplitude = min(breadth * 0.065, axis * 0.08)
            let across = lane * breadth + sin(wave) * amplitude
            let tilt = atan2(cos(wave) * 2 * .pi * amplitude, axis + margin * 2)
            switch species {
            case .shark: return (CGPoint(x: forward, y: across), tilt)
            case .hammerhead: return (CGPoint(x: axis - forward, y: across), -tilt)
            case .koi: return (CGPoint(x: across, y: axis - forward), tilt)
            }
        }
    }
}
