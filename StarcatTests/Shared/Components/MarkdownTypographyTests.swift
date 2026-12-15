//
//  MarkdownTypographyTests.swift
//  StarcatTests
//
//  验证四档字号、阅读微调，以及 TextKit 实际行高和草稿选区。
//

import AppKit
import Foundation
import Testing
@testable import Starcat

@Suite("Markdown 阅读排版")
@MainActor
struct MarkdownTypographyTests {
    @Test("输入字号变化同步正文与后续键入字体，保留草稿和选择", arguments: InterfaceScale.allCases)
    func editorFontPreservesDraft(scale: InterfaceScale) {
        let editor = NSTextView()
        editor.isRichText = false
        editor.string = "中文 draft\nSecond paragraph"
        editor.font = .systemFont(ofSize: 13)
        let selection = NSRange(location: 1, length: 2)
        editor.setSelectedRange(selection)
        let font = MarkdownTypography.nativeFont(scale: scale, adjustment: 2)

        #expect(MarkdownTypography.applyEditorFont(font, to: editor))
        #expect(editor.string == "中文 draft\nSecond paragraph")
        #expect(editor.selectedRange() == selection)
        #expect(abs((editor.font?.pointSize ?? 0) - 16 * scale.multiplier) < 0.01)
        #expect((editor.typingAttributes[.font] as? NSFont)?.pointSize == font.pointSize)
        #expect((editor.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize == font.pointSize)
        let typingParagraph = editor.typingAttributes[.paragraphStyle] as? NSParagraphStyle
        #expect(typingParagraph?.minimumLineHeight == font.pointSize * 1.62)
        #expect(editor.textStorage?.attribute(.paragraphStyle, at: 10, effectiveRange: nil) as? NSParagraphStyle == typingParagraph)
        #expect(!MarkdownTypography.applyEditorFont(font, to: editor))
    }

    @Test("原生编辑器自然折行和换行共用阅读行高，普通源码可切回自然行高")
    func editorLineHeight() throws {
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 150, height: 150))
        editor.isRichText = false
        editor.string = "第一行 text.\nSecond paragraph with a long sentence that wraps."
        let font = MarkdownTypography.nativeFont(scale: .standard, design: .monospaced)
        let layout = try #require(editor.layoutManager)
        let container = try #require(editor.textContainer)
        MarkdownTypography.applyEditorFont(font, to: editor)
        layout.ensureLayout(for: container)
        let readingHeight = layout.usedRect(for: container).height

        #expect(readingHeight >= 3 * font.pointSize * 1.62 - 1)
        #expect(MarkdownTypography.applyEditorFont(font, to: editor, usesReadingLayout: false))
        layout.ensureLayout(for: container)
        #expect(layout.usedRect(for: container).height < readingHeight)
    }

    @Test("四档倍率与阅读偏移共用同一公式", arguments: InterfaceScale.allCases)
    func readingSize(scale: InterfaceScale) {
        #expect(MarkdownTypography.bodyFontSize(scale: scale) == 14 * scale.multiplier)
        #expect(MarkdownTypography.bodyFontSize(scale: scale, adjustment: -99) == 12 * scale.multiplier)
        #expect(MarkdownTypography.bodyFontSize(scale: scale, adjustment: 99) == 18 * scale.multiplier)
        #expect(MarkdownTypography.bodyFontSize(scale: scale, baseline: .standard) == 16 * scale.multiplier)
        #expect(MarkdownTypography.bodyFontSize(scale: scale, adjustment: 2, baseline: .standard) == 18 * scale.multiplier)
        #expect(MarkdownTypography.blockSpacing(scale: scale, adjustment: 2) == 16 * scale.multiplier)
        let font = MarkdownTypography.nativeFont(scale: scale)
        let naturalHeight = font.ascender - font.descender + font.leading
        #expect(abs(naturalHeight + MarkdownTypography.extraLineSpacing(for: font) - font.pointSize * 1.62) < 0.01)
    }

    @Test("紧凑 Markdown 预览的 CSS 与原生正文同字号", arguments: InterfaceScale.allCases)
    func compactMarkdownPreviewSize(scale: InterfaceScale) {
        let html = ReadmeWebView.assembleDocument(
            fragment: "<p>Gist</p>", isDark: false, interfaceScale: scale,
            readmeFontSizeAdjustment: 1, resourcePolicy: .localTextOnly, bodyBaseline: .compact
        )
        let nativeSize = MarkdownTypography.bodyFontSize(scale: scale, adjustment: 1, baseline: .compact)
        let expectedCSS = String(format: "--readme-body-font-size: %.2fpx;", Double(nativeSize))
        #expect(html.contains(expectedCSS))
    }

    @Test("HTML 与原生标题和代码使用同一层级")
    func hierarchy() {
        #expect(MarkdownTypography.Heading.allCases.map(\.ratio) == [1.8, 1.45, 1.2, 1, 0.9, 0.85])
        #expect(MarkdownTypography.inlineCodeRatio == 0.85)
        #expect(MarkdownTypography.codeBlockRatio == 1)
    }

    @Test("本机 Skill 的共享阅读器继续禁止自动资源及命令链接")
    func localSkillResourcePolicy() throws {
        let html = ReadmeWebView.assembleDocument(
            fragment: "<img src='https://example.com/image.png'><iframe src='file:///tmp/a'></iframe>",
            isDark: false, resourcePolicy: .localTextOnly
        )
        #expect(html.contains("default-src 'none'; style-src 'unsafe-inline'; img-src 'none';"))
        #expect(html.contains("frame-src 'none';"))
        for value in ["file:///tmp/a", "data:text/html,a", "shortcuts://run-shortcut?name=a", "javascript:alert(1)"] {
            #expect(!ReadmeResourcePolicy.localTextOnly.allowsUserLink(try #require(URL(string: value))))
        }
        #expect(ReadmeResourcePolicy.localTextOnly.allowsUserLink(try #require(URL(string: "https://github.com/a/b"))))
        #expect(ReadmeResourcePolicy.localTextOnly.allowsUserLink(try #require(URL(string: "http://example.com"))))
        #expect(!html.contains("media-src https:;"))
    }
}
