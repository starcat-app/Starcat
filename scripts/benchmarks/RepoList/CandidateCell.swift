// PERF-02 只测量样本包含的标题、描述、内存头像、语言、Stars、Forks 和未读状态。
import AppKit
import SwiftUI

/// A 将原卡片嵌入宿主。B 直接用 AppKit 绘制同一批内容，复用时停止旧行入场动画。
final class CandidateCell: NSTableCellView {
    private static let forkIcon: NSImage? = {
        let file = Bundle.main.bundleURL.appendingPathComponent("fork-count.svg")
        guard let vector = NSImage(contentsOf: file) else { return nil }
        return NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            vector.draw(in: rect)
            NSColor.systemBlue.setFill()
            rect.fill(using: .sourceAtop)
            return true
        }
    }()
    private var host: NSHostingView<AnyView>?
    private var card: RepoCardViewData?
    private var hover = false
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }

    override func prepareForReuse() {
        super.prepareForReuse()
        layer?.removeAnimation(forKey: "reveal")
        hover = false
    }

    func bind(_ item: RepoCardViewData, model: LabModel) {
        wantsLayer = true
        if model.renderer == .hosted {
            let root = AnyView(UnifiedRepoRow(card: item).environment(model.dependencies))
            if let host {
                host.rootView = root
            } else {
                let view = NSHostingView(rootView: root)
                view.sizingOptions = []
                addSubview(view)
                host = view
            }
            needsLayout = true
        } else {
            card = item
            needsDisplay = true
            setAccessibilityLabel(item.fullName)
        }
    }

    override func layout() {
        super.layout()
        host?.frame = bounds.insetBy(dx: 16, dy: 3)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard card != nil else { return }
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hover = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hover = false; needsDisplay = true }

    /// 对齐当前卡片的逐行延迟、位移和时长，避免候选组靠去掉入场来缩短首屏。
    func reveal(index: Int) {
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0
        opacity.toValue = 1
        let offset = CABasicAnimation(keyPath: "transform.translation.y")
        offset.fromValue = ListRowRevealMetrics.verticalOffset
        offset.toValue = 0
        let transition = CAAnimationGroup()
        transition.animations = [opacity, offset]
        transition.beginTime = CACurrentMediaTime() + ListRowRevealMetrics.staggerDelay(for: index)
        transition.duration = ListRowRevealMetrics.duration
        transition.fillMode = .backwards
        transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer?.add(transition, forKey: "reveal")
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let card else { return }
        let frame = bounds.insetBy(dx: 16, dy: 3)
        let language = card.language ?? ""
        let accent = NSColor(LanguageColor.color(for: language))
        let background = NSBezierPath(roundedRect: frame, xRadius: 10, yRadius: 10)
        accent.withAlphaComponent(hover ? 0.08 : 0.045).setFill()
        background.fill()
        accent.withAlphaComponent(hover ? 0.18 : 0.10).setStroke()
        background.stroke()
        let avatar = Fixture.images[Int(card.ghRepoId - 1) % 64]
        avatar.draw(in: NSRect(x: frame.minX + 15, y: frame.midY - 20, width: 40, height: 40),
                    from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        let origin = frame.minX + 67
        let width = max(1, frame.maxX - origin - 10)
        let top = frame.minY + 8
        (card.fullName as NSString).draw(in: NSRect(x: origin, y: top, width: width, height: 17),
            withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.labelColor])
        if let detail = card.description {
            (detail as NSString).draw(
                with: NSRect(x: origin, y: top + 21, width: width, height: max(15, frame.height - 55)),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]
            )
        }
        let baseline = frame.maxY - 28
        var left = origin
        func chip(_ text: String, color: NSColor, textColor: NSColor, icon: NSImage?) {
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: textColor]
            let size = (text as NSString).size(withAttributes: attributes)
            let chip = NSRect(x: left, y: baseline, width: ceil(size.width) + 29, height: 20)
            guard chip.maxX <= frame.maxX - 5 else { return }
            color.withAlphaComponent(0.12).setFill()
            NSBezierPath(roundedRect: chip, xRadius: 10, yRadius: 10).fill()
            color.setFill()
            if let icon {
                let imageRect = NSRect(x: left + 7, y: baseline + 4, width: 12, height: 12)
                icon.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            } else {
                NSBezierPath(ovalIn: NSRect(x: left + 7, y: baseline + 6, width: 8, height: 8)).fill()
            }
            (text as NSString).draw(at: NSPoint(x: left + 21, y: baseline + (20 - size.height) / 2), withAttributes: attributes)
            left = chip.maxX + 8
        }
        chip(language, color: accent, textColor: .labelColor, icon: nil)
        chip(card.starsCount.formattedShort, color: .labelColor, textColor: .secondaryLabelColor,
             icon: NSImage(systemSymbolName: "star.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [.systemYellow])))
        chip(card.forksCount.formattedShort, color: .systemBlue, textColor: .systemBlue, icon: Self.forkIcon)
        if card.readStatus == .unread {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: left + 3, y: baseline + 6, width: 7, height: 7)).fill()
        }
    }
}
