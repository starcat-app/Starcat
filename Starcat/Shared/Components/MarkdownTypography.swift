//
//  MarkdownTypography.swift
//  Starcat
//
//  Markdown 字号与版式的单一来源。WebKit、MarkdownUI 和原生编辑器共享同一尺寸，
//  并按各自引擎的行高、段距语义应用。
//

import AppKit
import MarkdownUI
import SwiftUI

/// 保留现有阅读偏移键及用户已保存的设置。正文基准只缩放一次。
enum MarkdownTypography {
    /// README 和每日热点长文使用 standard。日常阅读、会话和内容编辑使用 compact。
    enum BodyBaseline: Int {
        case standard = 16
        case compact = 14
    }

    static let inlineCodeRatio: CGFloat = 0.85
    static let codeBlockRatio: CGFloat = 1

    /// 行高是总高度与字号之比。其余间距以当下的正文为一个单位。
    enum Layout {
        static let bodyLineHeight: CGFloat = 1.62
        static let headingLineHeight: CGFloat = 1.25
        static let codeLineHeight: CGFloat = 1.45
        static let blockSpacing: CGFloat = 1
        static let listItemSpacing: CGFloat = 0.4
        static let headingTop: CGFloat = 1.5
        static let headingBottom: CGFloat = 0.75
        static let tableCellVertical: CGFloat = 0.45
        static let tableCellHorizontal: CGFloat = 0.8
        static let quotePadding: CGFloat = 0.75
        static let codePaddingVertical: CGFloat = 0.75
        static let codePaddingHorizontal: CGFloat = 1
    }

    enum Heading: String, CaseIterable {
        case h1, h2, h3, h4, h5, h6

        var ratio: CGFloat {
            switch self {
            case .h1: 1.8
            case .h2: 1.45
            case .h3: 1.2
            case .h4: 1
            case .h5: 0.9
            case .h6: 0.85
            }
        }
    }

    /// 先钳制旧偏好，再缩放一次；WebView、原生 Markdown 与流式 Text 尾部共用。
    @MainActor
    static func bodyFontSize(
        scale: InterfaceScale,
        adjustment: Int = 0,
        baseline: BodyBaseline = .compact
    ) -> CGFloat {
        let adjustment = AppSettings.clampedReadmeFontSizeAdjustment(adjustment)
        return scale.scaled(CGFloat(baseline.rawValue + adjustment))
    }

    /// 原生编辑器与自绘占位提示共用阅读尺寸，避免系统默认正文退回 13pt。
    @MainActor
    static func nativeFont(
        scale: InterfaceScale,
        adjustment: Int = 0,
        baseline: BodyBaseline = .compact,
        design: Font.Design = .default
    ) -> NSFont {
        let size = bodyFontSize(scale: scale, adjustment: adjustment, baseline: baseline)
        return design == .monospaced
            ? .monospacedSystemFont(ofSize: size, weight: .regular)
            : .systemFont(ofSize: size)
    }

    /// CSS 的 line-height 包含字形行框。SwiftUI 的 lineSpacing 只补两行间的差额。
    static func extraLineSpacing(for font: NSFont, lineHeight: CGFloat = Layout.bodyLineHeight) -> CGFloat {
        let naturalHeight = font.ascender - font.descender + font.leading
        return max(font.pointSize * lineHeight - naturalHeight, 0)
    }

    /// TextKit 用最小行高覆盖自然折行和用户输入的换行，同时给较高的回退字形留出空间。
    static func paragraphStyle(fontSize: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = bodyLineHeight(fontSize: fontSize)
        return style
    }

    static func bodyLineHeight(fontSize: CGFloat) -> CGFloat {
        fontSize * Layout.bodyLineHeight
    }

    /// 独立 Markdown 实例之间没有主题块边距。流式快照与表格复制区需要显式用同一段距。
    @MainActor
    static func blockSpacing(scale: InterfaceScale, adjustment: Int = 0) -> CGFloat {
        bodyFontSize(scale: scale, adjustment: adjustment) * Layout.blockSpacing
    }

    /// 只更新属性，不回填草稿或重置选区。默认段落、已有文本和后续输入共用同一行高。
    @MainActor
    @discardableResult
    static func applyEditorFont(_ font: NSFont, to textView: NSTextView, usesReadingLayout: Bool = true) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        let fontChanged = textView.font != font
        if fontChanged {
            textView.font = font
        }
        textView.typingAttributes[.font] = font

        let paragraph = usesReadingLayout ? paragraphStyle(fontSize: font.pointSize) : nil
        let paragraphChanged = textView.defaultParagraphStyle != paragraph
        if paragraphChanged {
            textView.defaultParagraphStyle = paragraph
        }
        if usesReadingLayout || paragraphChanged {
            textView.typingAttributes[.paragraphStyle] = paragraph
        }

        // 原生控件回填 .string 后可能重建文字属性。比较首段即可判断纯文本存储是否需要重设。
        var storageChanged = false
        if let storage = textView.textStorage, storage.length > 0,
           paragraphChanged || (usesReadingLayout && (storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle) != paragraph) {
            let range = NSRange(location: 0, length: storage.length)
            if let paragraph {
                storage.addAttribute(.paragraphStyle, value: paragraph, range: range)
            } else {
                storage.removeAttribute(.paragraphStyle, range: range)
            }
            storageChanged = true
        }

        let changed = fontChanged || paragraphChanged || storageChanged
        if changed {
            textView.needsDisplay = true
        }
        return changed
    }

    /// 自绘提示与第一行输入共用 TextKit 的原点、行宽和段落样式。
    @MainActor
    static func drawEditorPlaceholder(_ placeholder: String, in textView: NSTextView) {
        guard textView.string.isEmpty, !textView.hasMarkedText(), !placeholder.isEmpty,
              let font = textView.font, let container = textView.textContainer else { return }
        let padding = container.lineFragmentPadding
        let origin = textView.textContainerOrigin
        (placeholder as NSString).draw(
            with: NSRect(
                x: origin.x + padding, y: origin.y,
                width: max(0, container.containerSize.width - 2 * padding),
                height: max(0, textView.bounds.height - origin.y)
            ),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [
                .font: font,
                .foregroundColor: NSColor.placeholderTextColor,
                .paragraphStyle: textView.defaultParagraphStyle ?? NSParagraphStyle.default
            ]
        )
    }

    /// 专用主题复用块布局。颜色和交互可以按所在界面追加。
    @MainActor
    static func theme(
        scale: InterfaceScale,
        adjustment: Int = 0,
        baseline: BodyBaseline = .compact,
        foreground: Color = .primary,
        inlineCodeBackground: Color? = nil
    ) -> Theme {
        let bodySize = bodyFontSize(scale: scale, adjustment: adjustment, baseline: baseline)
        let lineSpacing = extraLineSpacing(for: .systemFont(ofSize: bodySize))
        return Theme.basic
            .text {
                ForegroundColor(foreground)
                BackgroundColor(nil)
                FontSize(bodySize)
            }
            .code {
                FontFamilyVariant(.monospaced)
                FontSize(.em(inlineCodeRatio))
                BackgroundColor(inlineCodeBackground)
            }
            .heading1 { heading($0, level: .h1, bodySize: bodySize) }
            .heading2 { heading($0, level: .h2, bodySize: bodySize) }
            .heading3 { heading($0, level: .h3, bodySize: bodySize) }
            .heading4 { heading($0, level: .h4, bodySize: bodySize) }
            .heading5 { heading($0, level: .h5, bodySize: bodySize) }
            .heading6 { heading($0, level: .h6, bodySize: bodySize) }
            .paragraph { configuration in
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(lineSpacing)
                    .markdownMargin(bottom: .em(Layout.blockSpacing))
            }
            .list { configuration in
                configuration.label
                    .markdownMargin(top: .em(Layout.listItemSpacing), bottom: .em(Layout.blockSpacing))
            }
            .listItem { configuration in
                configuration.label
                    .markdownMargin(top: .em(Layout.listItemSpacing))
            }
            .blockquote { configuration in
                configuration.label
                    .markdownTextStyle { FontStyle(.italic) }
                    .relativePadding(length: .em(Layout.quotePadding))
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(Color.secondary.opacity(0.3))
                            .relativeFrame(width: .em(0.2))
                    }
                    .markdownMargin(bottom: .em(Layout.blockSpacing))
            }
            .codeBlock { configuration in
                ScrollView(.horizontal) {
                    codeBlockLabel(configuration, bodySize: bodySize)
                }
                .markdownMargin(bottom: .em(Layout.blockSpacing))
            }
            .table { configuration in
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .markdownMargin(bottom: .em(Layout.blockSpacing))
            }
            .tableCell { configuration in
                configuration.label
                    .markdownTextStyle {
                        if configuration.row == 0 {
                            FontWeight(.semibold)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(lineSpacing)
                    .relativePadding(.horizontal, length: .em(Layout.tableCellHorizontal))
                    .relativePadding(.vertical, length: .em(Layout.tableCellVertical))
            }
    }

    /// 含复制与语言标签的代码容器也从这里取得正文行距与内边距。
    @MainActor
    static func codeBlockLabel(_ configuration: CodeBlockConfiguration, bodySize: CGFloat) -> some View {
        let font = NSFont.monospacedSystemFont(ofSize: bodySize * codeBlockRatio, weight: .regular)
        return configuration.label
            .fixedSize(horizontal: false, vertical: true)
            .lineSpacing(extraLineSpacing(for: font, lineHeight: Layout.codeLineHeight))
            .relativePadding(.horizontal, length: .em(Layout.codePaddingHorizontal))
            .relativePadding(.vertical, length: .em(Layout.codePaddingVertical))
            .markdownTextStyle {
                FontFamilyVariant(.monospaced)
                FontSize(.em(codeBlockRatio))
                BackgroundColor(nil)
            }
    }

    @MainActor
    private static func heading(_ configuration: BlockConfiguration, level: Heading, bodySize: CGFloat) -> some View {
        let font = NSFont.systemFont(ofSize: bodySize * level.ratio, weight: .semibold)
        return configuration.label
            .lineSpacing(extraLineSpacing(for: font, lineHeight: Layout.headingLineHeight))
            .markdownMargin(top: .rem(Layout.headingTop), bottom: .rem(Layout.headingBottom))
            .markdownTextStyle {
                FontWeight(.semibold)
                FontSize(.em(level.ratio))
            }
    }

    /// 两种 Web 文档共用流内排版。各自只提供文档壳、颜色、表格滚动与媒体样式。
    static func webBlockStyles(in root: String) -> String {
        let headings = Heading.allCases.map {
            "\(root) \($0.rawValue) { font-size: \($0.ratio)em; }"
        }.joined(separator: "\n")
        return """
        \(root) :is(h1, h2, h3, h4, h5, h6) {
            margin-block: \(Layout.headingTop)rem \(Layout.headingBottom)rem;
            font-weight: 600;
            line-height: \(Layout.headingLineHeight);
        }
        \(headings)
        \(root) :is(p, ul, ol, blockquote, table, pre),
        \(root) :is(.table, .highlight) {
            margin-block: 0 \(Layout.blockSpacing)em;
        }
        \(root) :is(ul, ol) { padding-inline-start: 2em; }
        \(root) li + li { margin-block-start: \(Layout.listItemSpacing)em; }
        \(root) li > :is(ul, ol) { margin-block-start: \(Layout.listItemSpacing)em; }
        \(root) :is(li, blockquote) > :last-child,
        \(root) :is(.table, .highlight) > :is(table, pre) { margin-block-end: 0; }
        \(root) :is(code, tt) { font-size: \(inlineCodeRatio * 100)%; }
        \(root) pre {
            line-height: \(Layout.codeLineHeight);
            padding: \(Layout.codePaddingVertical)em \(Layout.codePaddingHorizontal)em;
        }
        \(root) pre code { font-size: \(codeBlockRatio * 100)%; }
        \(root) blockquote { margin-inline: 0; padding: \(Layout.quotePadding)em; }
        \(root) :is(th, td) { padding: \(Layout.tableCellVertical)em \(Layout.tableCellHorizontal)em; }
        """
    }
}

/// 在 body 内读取 Observable 偏好，保证已打开窗口与冻结的 Markdown 块仍响应字号变化。
private struct StarcatMarkdownStyle: ViewModifier {
    let baseline: MarkdownTypography.BodyBaseline
    @Environment(\.starcatInterfaceScale) private var scale
    @Environment(AppSettings.self) private var settings: AppSettings?

    func body(content: Content) -> some View {
        content.markdownTheme(MarkdownTypography.theme(
            scale: scale, adjustment: settings?.readmeFontSizeAdjustment ?? 0, baseline: baseline
        ))
    }
}

/// 流式尾部保持纯 Text，避免重新解析；其字号必须与冻结块及完成态相同。
private struct StarcatMarkdownBodyFont: ViewModifier {
    let baseline: MarkdownTypography.BodyBaseline
    var weight: Font.Weight? = nil
    var design: Font.Design = .default
    @Environment(\.starcatInterfaceScale) private var scale
    @Environment(AppSettings.self) private var settings: AppSettings?

    func body(content: Content) -> some View {
        let font = MarkdownTypography.nativeFont(
            scale: scale, adjustment: settings?.readmeFontSizeAdjustment ?? 0, baseline: baseline, design: design
        )
        content
            .font(.system(size: font.pointSize, weight: weight, design: design))
            .lineSpacing(MarkdownTypography.extraLineSpacing(for: font))
    }
}

extension View {
    /// 普通 MarkdownUI 阅读入口统一调用；专用主题直接从 MarkdownTypography.theme 派生。
    func starcatMarkdownStyle(baseline: MarkdownTypography.BodyBaseline = .compact) -> some View {
        modifier(StarcatMarkdownStyle(baseline: baseline))
    }

    /// 用于阅读尾部、内容输入及其占位提示；工具栏与辅助信息仍采用界面 token。
    func starcatMarkdownBodyFont(
        baseline: MarkdownTypography.BodyBaseline = .compact,
        weight: Font.Weight? = nil,
        design: Font.Design = .default
    ) -> some View {
        modifier(StarcatMarkdownBodyFont(baseline: baseline, weight: weight, design: design))
    }
}
