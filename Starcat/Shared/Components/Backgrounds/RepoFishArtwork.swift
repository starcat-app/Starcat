//
//  RepoFishArtwork.swift
//  Starcat
//
//  未选中仓库时的字符鱼群。只在首次需要时栅格化，游动中不创建文字视图或重新排字。
//

import CoreGraphics
import CoreText
import Foundation

/// 预先栅格化带透明度的字符图。每个窗口只持有当前主题的帧，切换外观后释放旧缓存。
struct RepoFishArtwork: Sendable {
    @MainActor private static var latest: (dark: Bool, task: Task<RepoFishArtwork, Never>)?

    /// 主线程只交接同一主题的任务。排字和着色不依赖窗口，交给后台一次完成。
    /// 离开的页面只取消自己的展示，不取消其他详情列也在等待的预绘。
    @MainActor
    static func load(dark: Bool) async -> RepoFishArtwork {
        if let latest, latest.dark == dark { return await latest.task.value }
        let task = Task.detached(priority: .utility) { RepoFishArtwork(dark: dark) }
        latest = (dark, task)
        return await task.value
    }

    enum Species: CaseIterable {
        case shark, hammerhead, koi
    }

    /// 摆尾周期保持不变，增加采样可减小相邻两帧之间的尾鳍位移。
    private static let posesPerCycle = 32
    let frames: [Species: [CGImage]]

    private init(dark: Bool) {
        let printer = CharacterGrid(dark: dark)
        frames = Dictionary(uniqueKeysWithValues: Species.allCases.map { species in
            let cycle = (0..<Self.posesPerCycle).compactMap { index in
                printer.fish(species, phase: Double(index) * 2 * .pi / Double(Self.posesPerCycle))
            }
            return (species, cycle)
        })
    }
}

/// 每个 8 × 12 像素的小格用深浅不同的反白字符组成。一次备好字形，循环只画轮廓。
private struct CharacterGrid {
    private let font = CTFontCreateWithName("Menlo-Bold" as CFString, 10, nil)
    private let characters = Array(".:otXS%8@#".utf16)
    private let glyphs: [CGGlyph]
    private let ink: CGColor
    private let blue: CGColor
    private let gold: CGColor

    init(dark: Bool) {
        ink = CGColor(gray: dark ? 0.88 : 0.10, alpha: 1)
        blue = dark
            ? CGColor(red: 0.44, green: 0.72, blue: 1, alpha: 1)
            : CGColor(red: 0.10, green: 0.32, blue: 0.64, alpha: 1)
        gold = dark
            ? CGColor(red: 1, green: 0.78, blue: 0.39, alpha: 1)
            : CGColor(red: 0.65, green: 0.37, blue: 0.09, alpha: 1)
        var buffer = [CGGlyph](repeating: 0, count: characters.count)
        CTFontGetGlyphsForCharacters(font, characters, &buffer, characters.count)
        glyphs = buffer
    }

    /// 在鱼的局部坐标中计算身体轮廓，回到屏幕网格落字，向左和向上游的鱼也能正读。
    func fish(_ species: RepoFishArtwork.Species, phase: Double) -> CGImage? {
        let vertical = species == .koi
        let columns = vertical ? 19 : 36
        let rows = vertical ? 24 : 16
        return image(columns: columns, rows: rows, accent: species == .shark ? blue : gold) { column, row in
            let horizontal = Double(column) + 0.5 - Double(columns) / 2
            let height = (Double(rows) / 2 - Double(row) - 0.5) * 1.5
            let forward = vertical ? height : (species == .shark ? horizontal : -horizontal)
            let progress = (18 - forward) / 36
            guard (0...1).contains(progress) else { return 0 }

            // 摆动从头部向尾部传播，后段振幅递增；胸鳍位置靠前，尾鳍在尾柄之后分叉。
            let sway = sin(phase - progress * 5.6) * (0.45 + progress * progress * 5)
            let distance = abs((vertical ? horizontal : height) - sway)
            let body = 5.3 * sqrt(max(0, sin(.pi * pow(progress, 0.82)))) * (1 - progress)
            var width = max(0.9, body)
            if species == .hammerhead, progress < 0.13 {
                width = progress < 0.08 ? 7.8 : 2.3
            }
            // 胸鳍向后掠，内缘与鱼身之间留出缺口，避免从上方看像一整块菱形。
            let span = vertical ? 6.6 : 10.6
            if progress > 0.28, progress < 0.5, distance > (progress - 0.39) * span / 0.11 {
                width = max(width, 3.6 + (span - 3.6) * (progress - 0.28) / 0.22)
            }
            if progress > 0.64, progress < 0.71 {
                width += (progress - 0.64) * 23
            }
            if progress > 0.81 {
                let fork = (progress - 0.81) / 0.19
                width = 1.2 + fork * 5.5
                if distance < fork * fork * 5.7 { return 0 }
            }
            guard distance < width + 0.5 else { return 0 }
            let grain = Double((column * 17 + row * 31 + row * column) % 11 - 5) / 28
            return min(1, max(0.1, 0.94 - distance / width * 0.62 + grain - progress * 0.17))
        }
    }

    /// 按整数像素排版并直接写入透明度，避免每帧旋转裁剪蒙版。
    private func image(columns: Int, rows: Int, accent: CGColor, tone: (Int, Int) -> Double) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: columns * 8, height: rows * 12, bitsPerComponent: 8, bytesPerRow: columns * 32,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setBlendMode(.copy)
        for row in 0..<rows {
            for column in 0..<columns {
                let value = tone(column, row)
                guard value > 0 else { continue }
                let origin = CGPoint(x: column * 8, y: (rows - row - 1) * 12)
                let highlight = (row * 7 + column * 13) % 23 == 0
                context.setFillColor(highlight ? accent : ink)
                if value > 0.3 {
                    context.setAlpha(value)
                    context.fill(CGRect(origin: origin, size: CGSize(width: 7, height: 11)))
                }
                context.setAlpha(value <= 0.3 ? 0.55 : (value > 0.68 ? 0.04 : 0.94))
                var glyph = glyphs[Int(value * Double(glyphs.count - 1))]
                var point = CGPoint(x: origin.x + 1, y: origin.y + 2)
                CTFontDrawGlyphs(font, &glyph, &point, 1, context)
            }
        }
        return context.makeImage()
    }
}
