//
//  DailyRecommendationWebTests.swift
//  StarcatTests
//
//  检查网页与原生的展示边界，不创建窗口或执行 GUI 自动化。
//  覆盖跨批次点击、未推荐 ID、Int64 精度、缺失字段与打包后的页面资源。
//

import Foundation
import Testing
import WebKit
@testable import Starcat

@Suite("每日发现网页契约")
@MainActor
struct DailyRecommendationWebTests {
    @Test("当前候选可以触发原生操作", arguments: ["presented", "star", "details", "dismiss"])
    func acceptsCurrentItem(type: String) {
        let action = DailyRecommendationWebAction(
            body: ["type": type, "context": "account/batch", "id": "42", "requestID": "1"],
            context: "account/batch", allowedIDs: [42]
        )
        #expect(action != nil)
    }

    @Test("旧账号或旧批次操作被拒绝", arguments: ["presented", "wallPresented", "star", "details", "dismiss", "nextBatch", "autoShow"])
    func rejectsStaleContext(type: String) {
        let action = DailyRecommendationWebAction(
            body: ["type": type, "context": "old-account", "id": "42", "requestID": "1", "value": true],
            context: "new-account", allowedIDs: [42]
        )
        #expect(action == nil)
    }

    @Test("网页不能指定非候选仓库或不精确的数字 ID", arguments: [
        ["type": "star", "context": "c", "id": "999", "requestID": "1"],
        ["type": "star", "context": "c", "id": "42", "requestID": ""],
        ["type": "details", "context": "c", "id": "<script>"],
        ["type": "dismiss", "context": "c", "fullName": "other/repo"],
        ["type": "fetch", "context": "c", "id": "42"]
    ])
    func rejectsUntrustedItem(body: [String: String]) {
        #expect(DailyRecommendationWebAction(body: body, context: "c", allowedIDs: [42]) == nil)
    }

    @Test("数字 ID 不经 Double 转换，非法开关值不被当成确认")
    func rejectsInvalidPayloadTypes() {
        #expect(DailyRecommendationWebAction(
            body: ["type": "star", "context": "c", "id": 42, "requestID": "1"], context: "c", allowedIDs: [42]
        ) == nil)
        #expect(DailyRecommendationWebAction(
            body: ["type": "autoShow", "context": "c", "value": "false"], context: "c", allowedIDs: []
        ) == nil)
        #expect(DailyRecommendationWebAction(
            body: ["type": "autoShow", "context": "c", "value": false], context: "c", allowedIDs: []
        ) == .setAutoShow(false))
    }

    @Test("Int64 ID、原始描述和统计在序列化后完整保留")
    func preservesDataWithoutGeneratedClaims() throws {
        let id: Int64 = 9_007_199_254_740_993
        let description = #"<img src=x onerror="alert(1)"> "quoted" \ text"#
        let item = candidate(id: id, description: description)
        let payload = DailyRecommendationWebSnapshot.Item(item, revealed: true)
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
        #expect(object["id"] as? String == String(id))
        #expect(object["description"] as? String == description)
        #expect(object["stars"] as? Int == 123)
        #expect(object["forks"] as? Int == 7)
        #expect(object["coverImageURL"] == nil)
        #expect(object["coverImageDataURI"] == nil)
        #expect(object["score"] == nil)
        #expect(object["source"] == nil)
        #expect(object["signals"] == nil)
        #expect(object["summary"] == nil)
        #expect(DailyRecommendationWebAction(
            body: ["type": "star", "context": "c", "id": String(id), "requestID": "1"],
            context: "c", allowedIDs: [id]
        ) == .star(id, requestID: "1", context: "c"))
    }

    @Test("卡面只传已准备图片，不构造远端请求")
    func coverUsesOwnerAvatar() {
        let dataURI = "data:image/png;base64,cHJlcGFyZWQ="
        let original = DailyRecommendationWebSnapshot.Item(
            candidate(fullName: "qbittorrent/qBittorrent"), revealed: false, coverImageDataURI: dataURI
        )
        let refreshed = DailyRecommendationWebSnapshot.Item(
            candidate(fullName: "qbittorrent/qBittorrent"), revealed: true, explanation: "updated",
            coverImageDataURI: dataURI
        )
        let failed = DailyRecommendationWebSnapshot.Item(
            candidate(fullName: "qbittorrent/qBittorrent"), revealed: false
        )
        #expect(original.coverImageDataURI == dataURI)
        #expect(original.coverImageDataURI == refreshed.coverImageDataURI)
        #expect(failed.coverImageDataURI == nil)
    }

    @Test("缺失仓库路径时封面回退，不构造无效图片请求", arguments: ["", "owner", "/project", "owner/"])
    func missingCoverPath(fullName: String) {
        let item = DailyRecommendationWebSnapshot.Item(candidate(fullName: fullName), revealed: false)
        #expect(item.coverImageDataURI == nil)
        #expect(DailyRecommendationAvatarStore.imageURL(for: candidate(fullName: fullName)) == nil)
    }

    @Test("空简介与未知理由不补写个性化证据")
    func missingMetadata() {
        let item = DailyRecommendationWebSnapshot.Item(
            candidate(description: nil, reasons: ["unknown <script>"]), revealed: false
        )
        #expect(item.description.isEmpty)
        #expect(item.language == nil)
        #expect(item.reason == String.l10n("recommendations.daily.reason"))
        #expect(item.reasonDetail == String.l10n("recommendations.history.reasonUnavailable"))
        #expect(item.compactReason)
        #expect(!item.revealed)
    }

    @Test("已知理由提供固定机制解释，不透传未知字符串")
    func explainsKnownReason() {
        let item = DailyRecommendationWebSnapshot.Item(
            candidate(reasons: ["unknown", "time_decayed_costar"]), revealed: false
        )
        #expect(item.reason == String.l10n("recommendations.daily.reasonCoStar"))
        #expect(item.reasonDetail == String.l10n("recommendations.daily.reasonCoStarDetail"))
        #expect(item.reason != item.reasonDetail)
        #expect(!item.compactReason)
    }

    @Test("通用模型说明与未知理由不伪装成详细依据", arguments: [
        ["基于自研推荐模型"], ["unknown"]
    ])
    func generalReasonUsesCompactPresentation(reasons: [String]) {
        let item = DailyRecommendationWebSnapshot.Item(candidate(reasons: reasons), revealed: false)
        #expect(item.compactReason)
        #expect(!item.reasonDetail.isEmpty)
    }

    @Test("账号、数据库和新批次分别改变网页身份")
    func contextTracksAccountAndBatch() {
        var state = DailyRecommendationState()
        state.day = "2026-11-14"
        state.generatedAt = Date(timeIntervalSince1970: 100)
        let original = DailyRecommendationWebSnapshot.context(accountID: 1, revision: 1, state: state)
        #expect(original != DailyRecommendationWebSnapshot.context(accountID: 2, revision: 1, state: state))
        #expect(original != DailyRecommendationWebSnapshot.context(accountID: 1, revision: 2, state: state))
        state.generatedAt = Date(timeIntervalSince1970: 101)
        #expect(original != DailyRecommendationWebSnapshot.context(accountID: 1, revision: 1, state: state))
    }

    @Test("实际应用包包含透明本地页面，头像只读原生内嵌数据")
    func bundledRenderer() throws {
        let url = try #require(Bundle.main.url(forResource: "daily-discovery", withExtension: "html"))
        let html = try String(contentsOf: url, encoding: .utf8)
        #expect(html.contains("window.starcatDiscovery"))
        #expect(html.contains("border-radius: 20px"))
        #expect(html.contains("--sd-luster: .55"))
        #expect(html.contains("background: transparent"))
        #expect(html.contains("connect-src 'none'"))
        #expect(html.contains("img-src data:;"))
        #expect(html.contains("item?.coverImageDataURI"))
        #expect(!html.contains("coverImageURL"))
        #expect(!html.contains("opengraph.githubassets.com"))
        #expect(!html.contains("cover-monogram"))
        #expect(!html.contains("field(\"avatar\").textContent"))
        #expect(!html.contains("astral-sh"))
        #expect(!html.contains("window.openai"))
        #expect(!html.contains("localStorage"))
        #expect(!html.contains("fetch("))
    }

    @Test("换批只改变按钮文案，成功与失败后恢复操作且保留真实错误", arguments: [1.0, 1.3])
    func batchLoadingKeepsLayout(scale: Double) async throws {
        let renderer = try DailyDiscoveryRendererFixture()
        defer { renderer.close() }
        try await renderer.waitUntilReady()
        let items = [DailyRecommendationWebSnapshot.Item(candidate(), revealed: true)]
        try await renderer.update(rendererSnapshot(items: items, scale: scale))
        let originalLayout = try await renderer.layout()

        try await renderer.update(rendererSnapshot(items: items, loading: true, scale: scale))
        #expect(try await renderer.layout() == originalLayout)
        let preparing = try await renderer.webView.evaluateJavaScript("""
            (() => {
                const button = document.querySelector('[data-action="nextBatch"]');
                return button.disabled && button.getAttribute('aria-busy') === 'true'
                    && getComputedStyle(button.querySelector('[data-label="loading"]')).visibility === 'visible'
                    && button.querySelector('[data-label="loading"]').getAttribute('aria-hidden') === 'false'
                    && document.querySelector('.sd-status').hidden;
            })()
            """) as? Bool
        #expect(preparing == true)
        _ = try await renderer.webView.evaluateJavaScript(
            "document.querySelector('[data-action=\"nextBatch\"]').click(); true"
        )
        #expect(!renderer.messages.contains { $0["type"] as? String == "nextBatch" })

        try await renderer.update(rendererSnapshot(items: items, scale: scale))
        #expect(try await renderer.layout() == originalLayout)
        let ready = try await renderer.webView.evaluateJavaScript("""
            (() => {
                const button = document.querySelector('[data-action="nextBatch"]');
                return !button.disabled && button.getAttribute('aria-busy') === 'false'
                    && getComputedStyle(button.querySelector('[data-label="nextBatch"]')).visibility === 'visible';
            })()
            """) as? Bool
        #expect(ready == true)

        try await renderer.update(rendererSnapshot(items: items, message: "Retry this batch", scale: scale))
        let failed = try await renderer.webView.evaluateJavaScript("""
            !document.querySelector('.sd-status').hidden
                && document.querySelector('[data-field="message"]').textContent === 'Retry this batch'
                && !document.querySelector('.sd-status [data-action="retry"]').hidden
                && !document.querySelector('[data-action="nextBatch"]').disabled
            """) as? Bool
        #expect(failed == true)
        try await renderer.update(rendererSnapshot(items: [], loading: true, scale: scale))
        let emptyLoading = try await renderer.webView.evaluateJavaScript("""
            !document.querySelector('.sd-empty').hidden
                && !document.querySelector('.sd-empty .sd-spinner').hidden
                && document.querySelector('.sd-status').hidden
            """) as? Bool
        #expect(emptyLoading == true)
    }

    @Test("Details 图标在快照更新后保留，点击引用正在浏览的仓库")
    func detailsUsesCurrentCard() async throws {
        let renderer = try DailyDiscoveryRendererFixture()
        defer { renderer.close() }
        try await renderer.waitUntilReady()
        let first = candidate(id: 42, fullName: "first/project")
        let second = candidate(id: 43, fullName: "qbittorrent/qBittorrent")
        let snapshot = rendererSnapshot(items: [first, second].map { .init($0, revealed: true) })
        try await renderer.update(snapshot)
        _ = try await renderer.webView.evaluateJavaScript("document.querySelector('.sd-next').click(); true")
        try await renderer.update(snapshot)
        let hasIcon = try await renderer.webView.evaluateJavaScript("""
            document.querySelector('[data-action="details"] svg') !== null
                && document.querySelector('[data-action="details"] [data-label="details"]').textContent === 'Details'
            """) as? Bool
        #expect(hasIcon == true)
        _ = try await renderer.webView.evaluateJavaScript(
            "document.querySelector('[data-action=\"details\"]').click(); true"
        )
        for _ in 0..<100 {
            if renderer.messages.contains(where: { $0["type"] as? String == "details" }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let body = try #require(renderer.messages.last { $0["type"] as? String == "details" })
        #expect(DailyRecommendationWebAction(
            body: body, context: snapshot.context, allowedIDs: [first.repoID, second.repoID]
        ) == .details(second.repoID))
        #expect(second.githubURL?.absoluteString == "https://github.com/qbittorrent/qBittorrent")
    }

    @Test("卡片墙复用圆形缓存头像、简介与统计，保留聚焦反馈和右对齐完成按钮",
           arguments: [false, true], [1.0, 1.3])
    func wallPresentation(dark: Bool, scale: Double) async throws {
        let renderer = try DailyDiscoveryRendererFixture()
        defer { renderer.close() }
        try await renderer.waitUntilReady()
        let avatar = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        let items = [
            DailyRecommendationWebSnapshot.Item(
                candidate(description: "A short introduction", language: "Swift"), revealed: false, coverImageDataURI: avatar
            ),
            DailyRecommendationWebSnapshot.Item(candidate(id: 43, fullName: "another/project"), revealed: false),
            DailyRecommendationWebSnapshot.Item(
                candidate(id: 44, fullName: "broken/avatar"), revealed: false,
                coverImageDataURI: "data:image/png;base64,broken"
            )
        ]
        try await renderer.update(rendererSnapshot(items: items, scale: scale, dark: dark))
        _ = try await renderer.webView.evaluateJavaScript(
            "document.querySelector('[data-action=\"revealAll\"]').click(); true"
        )
        // 等待真实 data URI 解码与失败回退，避免仅检查节点就漏掉破图或占位尺寸变化。
        var avatarsSettled = false
        for _ in 0..<100 {
            avatarsSettled = try await renderer.webView.evaluateJavaScript("""
                document.querySelector('.sd-tile[data-select="42"] img')?.naturalWidth > 0
                    && document.querySelector('.sd-tile[data-select="44"] .sd-cover').dataset.state === 'failed'
                """) as? Bool == true
            if avatarsSettled { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(avatarsSettled)
        let presentation = try await renderer.webView.evaluateJavaScript("""
            (() => {
                const summary = document.querySelector('.sd-summary');
                const rows = [...summary.querySelectorAll('[data-select]')];
                const avatars = rows.map(row => row.querySelector('.sd-cover'));
                const first = rows[0].getBoundingClientRect();
                const last = rows.at(-1).getBoundingClientRect();
                const done = summary.querySelector('[data-action="close"]').getBoundingClientRect();
                return !summary.hidden && !summary.querySelector('h2')
                    && rows.length === 3
                    && rows[0].querySelector('.sd-mini-name').textContent === 'project'
                    && rows[0].querySelector('.sd-owner').textContent === 'owner'
                    && rows[0].querySelector('.sd-mini-description').textContent === 'A short introduction'
                    && rows[0].querySelector('.sd-language').textContent === 'Swift'
                    && rows[0].querySelector('[data-field="stars"]').textContent === '123'
                    && rows[1].querySelector('.sd-language').hidden
                    && avatars.every(avatar => {
                        const rect = avatar.getBoundingClientRect();
                        return Math.abs(rect.width - 36 * \(scale)) < .1
                            && Math.abs(rect.width - rect.height) < .1
                            && getComputedStyle(avatar).borderRadius === '50%';
                    })
                    && avatars[0].querySelector('img').src.startsWith('data:image/png;base64,')
                    && !avatars[1].querySelector('img') && avatars[2].dataset.state === 'failed'
                    && Math.abs(first.top - last.top) < 1 && first.right < last.left
                    && Math.abs(first.height - 166 * \(scale)) < 1
                    && Math.abs(last.right - done.right) < 1
                    && getComputedStyle(rows[0].querySelector('.sd-flip')).transitionDuration === '0s';
            })()
            """) as? Bool
        #expect(presentation == true)
        // 无窗口 WebView 不激活系统焦点伪类；分别验证 DOM 聚焦与真实样式表的状态级联。
        // 临时把悬停／焦点伪类映射为属性，只驱动 CSS 状态，不模拟桌面输入或改变产品样式。
        let feedback = try await renderer.webView.evaluateJavaScript("""
            (() => {
                const row = document.querySelector('.sd-summary [data-select="43"]');
                row.focus();
                if (document.activeElement !== row
                    || !CSS.supports('selector(:hover)') || !CSS.supports('selector(:focus-visible)')) return false;
                const rules = [...document.styleSheets].flatMap(sheet => [...sheet.cssRules])
                    .filter(rule => rule.selectorText?.includes('.sd-wall')
                        && rule.selectorText.includes(':hover') && rule.selectorText.includes(':focus-visible'));
                if (!rules.length) return false;
                rules.forEach(rule => {
                    rule.selectorText = rule.selectorText
                        .replaceAll(':hover', '[data-test-hover]').replaceAll(':focus-visible', '[data-test-focus]');
                });
                return [...document.querySelectorAll('.sd-summary [data-select]')].every(button => {
                    const surface = button.querySelector('.sd-mini');
                    const normal = getComputedStyle(surface).borderColor;
                    button.setAttribute('data-test-hover', '');
                    const hovered = getComputedStyle(surface).borderColor;
                    button.removeAttribute('data-test-hover');
                    button.setAttribute('data-test-focus', '');
                    const focused = getComputedStyle(surface).borderColor;
                    button.disabled = true;
                    const disabled = getComputedStyle(surface).borderColor;
                    button.disabled = false;
                    button.removeAttribute('data-test-focus');
                    return hovered !== normal && focused === hovered && disabled === normal;
                });
            })()
            """) as? Bool
        #expect(feedback == true)
        _ = try await renderer.webView.evaluateJavaScript(
            "document.querySelector('.sd-summary [data-select=\"43\"]').click(); true"
        )
        let selected = try await renderer.webView.evaluateJavaScript("""
            document.querySelector('.sd-summary').hidden
                && document.querySelector('[data-field="owner"]').textContent === 'another'
            """) as? Bool
        #expect(selected == true)
    }

    @Test("卡堆与卡墙复用本批头像，已读回执不重新测量，更新内容和切换账户不串卡")
    func reuseCardContent() async throws {
        let renderer = try DailyDiscoveryRendererFixture()
        defer { renderer.close() }
        try await renderer.waitUntilReady()
        let avatar = try #require(try await renderer.webView.evaluateJavaScript("""
            (() => {
                const canvas = document.createElement('canvas');
                const context = canvas.getContext('2d');
                context.fillStyle = '#f29838';
                context.fillRect(0, 0, canvas.width, canvas.height);
                window.reads = 0;
                window.measures = 0;
                const prototype = CanvasRenderingContext2D.prototype;
                const read = prototype.getImageData, measure = prototype.measureText;
                prototype.getImageData = function(...args) { reads++; return read.apply(this, args); };
                prototype.measureText = function(...args) { measures++; return measure.apply(this, args); };
                return canvas.toDataURL();
            })()
            """) as? String)
        let first = DailyRecommendationWebSnapshot.Item(candidate(), revealed: false, coverImageDataURI: avatar)
        let read = DailyRecommendationWebSnapshot.Item(candidate(), revealed: true, coverImageDataURI: avatar)
        try await renderer.update(rendererSnapshot(items: [first]))
        try await renderer.update(rendererSnapshot(items: [read]))
        let reused = try await renderer.webView.callAsyncJavaScript("""
            window.originalLayer = document.querySelector('.sd-main');
            const original = originalLayer.querySelector('img');
            await original.decode();
            document.querySelector('.sd-next').click();
            const tile = document.querySelector('.sd-tile');
            await tile.querySelector('img').decode();
            const halo = originalLayer.style.getPropertyValue('--sd-halo');
            tile.click();
            return originalLayer === document.querySelector('.sd-main')
                && original === originalLayer.querySelector('img')
                && tile.querySelector('.sd-cover').dataset.state === 'ready'
                && halo.startsWith('rgb(') && tile.style.getPropertyValue('--sd-halo') === halo
                && measures === 1 && reads === 1;
            """, arguments: [:], in: nil, contentWorld: .page) as? Bool
        #expect(reused == true)
        let changed = DailyRecommendationWebSnapshot.Item(
            candidate(fullName: "new/name", description: "Updated", language: "Swift"),
            revealed: true, explanation: "New reason"
        )
        try await renderer.update(rendererSnapshot(items: [changed]))
        let refreshed = try await renderer.webView.evaluateJavaScript("""
            originalLayer.querySelector('.sd-project-name').textContent === 'name'
                && originalLayer.querySelector('.sd-description').textContent === 'Updated'
                && originalLayer.querySelector('.sd-reason').textContent === 'New reason'
                && !originalLayer.querySelector('img') && !originalLayer.style.getPropertyValue('--sd-halo')
                && measures === 2
            """) as? Bool
        #expect(refreshed == true)
        try await renderer.update(rendererSnapshot(items: [first], context: "another-account"))
        let replaced = try await renderer.webView.evaluateJavaScript("""
            !originalLayer.isConnected && document.querySelector('.sd-main .sd-project-name').textContent === 'project'
            """) as? Bool
        #expect(replaced == true)
    }

    @Test("八张卡从主卡中心逐张翻开，缩放窗口自动换列，点击卡片从原位返回")
    func dealAndZoomWall() async throws {
        let renderer = try DailyDiscoveryRendererFixture()
        defer { renderer.close() }
        try await renderer.waitUntilReady()
        let items = (42...49).map { id in
            DailyRecommendationWebSnapshot.Item(candidate(id: Int64(id), fullName: "owner/project-\(id)"), revealed: false)
        }
        try await renderer.update(rendererSnapshot(items: items))
        try await renderer.controlFrames()
        let snapshot = rendererSnapshot(items: items, reduceMotion: false)
        try await renderer.update(snapshot)
        let unfolding = try await renderer.webView.evaluateJavaScript("""
            (() => {
                const stage = document.querySelector('.sd-stage');
                document.querySelector('[data-action="revealAll"]').click();
                advance(60);
                if (stage.hidden || !stage.classList.contains('sd-moving')) return false;
                advance(60);
                const wall = document.querySelector('.sd-wall');
                const tiles = [...wall.children];
                const middle = tile => { const rect = tile.getBoundingClientRect(); return rect.left + rect.width / 2; };
                if (tiles.length !== 8 || !wall.inert || Math.abs(middle(tiles[0]) - middle(tiles[7])) > 1) return false;
                window.firstTile = tiles[0];
                advance(210);
                const angle = tile => Math.acos(new DOMMatrix(getComputedStyle(tile.querySelector('.sd-flip')).transform).m11) * 180 / Math.PI;
                const fraction = (210 - 105) / 215;
                const expected = 180 * (1 - fraction ** 2 * (3 - 2 * fraction));
                if (Math.abs(angle(tiles[0]) - expected) > .1 || angle(tiles[7]) !== 180
                    || !tiles[0].style.filter.startsWith('blur') || !tiles[0].querySelector('.sd-back')) return false;
                advance(86);
                const sheen = getComputedStyle(tiles[0].querySelector('.sd-mini'), '::after');
                return sheen.animationName === 'sd-deal-sheen' && sheen.animationDuration === '0.168s'
                    && Math.abs(new DOMMatrix(sheen.transform).m41) < .1;
            })()
            """) as? Bool
        #expect(unfolding == true)
        // 原生标记“全部翻开”时会有额外的忙碌和保存回执，不能重新创建卡墙或重播入场。
        try await renderer.update(rendererSnapshot(items: items, busy: true, reduceMotion: false))
        try await renderer.update(snapshot)
        let problems = try await renderer.webView.evaluateJavaScript("""
            (() => {
                advance(470);
                const errors = [];
                const panel = document.querySelector('.sd-summary');
                const wall = panel.querySelector('.sd-wall');
                const tiles = [...wall.children];
                const columns = () => new Set(tiles.map(tile => tile.offsetLeft)).size;
                if (wall.inert || tiles[0] !== firstTile) errors.push('idle tile identity');
                if (columns() !== 4 || tiles[4].offsetTop <= tiles[0].offsetTop) {
                    errors.push(`desktop ${wall.clientWidth}px: ${getComputedStyle(wall).gridTemplateColumns}`);
                }
                panel.style.width = '450px';
                if (columns() !== 2) errors.push(`450px: ${columns()} columns`);
                panel.style.width = '285px';
                if (columns() !== 1) errors.push(`285px: ${columns()} columns`);
                const overflow = tiles.find(tile => tile.scrollWidth > tile.clientWidth + 1);
                if (overflow) {
                    const widths = [overflow, ...overflow.querySelectorAll('.sd-lift, .sd-flip, .sd-mini, .sd-back')];
                    errors.push(widths.map(element => `${element.className} ${element.scrollWidth}/${element.clientWidth}`).join(', '));
                }
                if (wall.scrollWidth > wall.clientWidth + 1) errors.push(`grid overflow ${wall.scrollWidth}/${wall.clientWidth}`);
                panel.style.removeProperty('width');
                const tile = tiles[6], from = tile.getBoundingClientRect();
                tile.dispatchEvent(new PointerEvent('pointermove', {bubbles:true, pointerType:'mouse',
                    clientX:from.left + 10, clientY:from.top + 5}));
                if (!(parseFloat(tile.style.getPropertyValue('--sd-ry')) < 0)) errors.push('pointer tilt');
                tile.click();
                const stage = document.querySelector('.sd-stage');
                const start = stage.getBoundingClientRect();
                if (!panel.inert) errors.push('wall still interactive');
                if (Math.abs(start.left - from.left) > 1 || Math.abs(start.width - from.width) > 1) {
                    errors.push(`zoom origin ${start.left}/${start.width} expected ${from.left}/${from.width}`);
                }
                advance(120);
                if (stage.getBoundingClientRect().width <= start.width || Number(tiles[0].style.opacity) >= 1) errors.push('zoom');
                advance(240);
                if (!panel.hidden || panel.inert || wall.childElementCount || stage.style.transform) errors.push('cleanup');
                if (stage.querySelector('.sd-main')?.dataset.id !== '48') errors.push('wrong project');
                document.querySelector('[data-action="revealAll"]').click();
                advance(120);
                advance(660);
                if (wall.children[0] !== firstTile || wall.children[6] !== tile) errors.push('tile rebuilt');
                if (tile.style.transform || tile.style.opacity || tile.style.zIndex || tile.style.getPropertyValue('--sd-ry')
                    || tile.style.getPropertyValue('--sd-flip-at') || wall.inert) errors.push('stale tile motion');
                return errors;
            })()
            """) as? [String]
        #expect(problems == [])
        #expect(renderer.messages.filter { $0["type"] as? String == "revealAll" }.count == 2)
    }

    @Test("最后一张进入卡墙，换批期间只显示扫光卡背，落稳后仅登记实际展示的新批次")
    func wallBatchLoading() async throws {
        let renderer = try DailyDiscoveryRendererFixture()
        defer { renderer.close() }
        try await renderer.waitUntilReady()
        let old = "7|1|today|111|model", fresh = "7|1|today|222|model"
        let original = [DailyRecommendationWebSnapshot.Item(candidate(), revealed: true)]
        let items = [candidate(id: 43), candidate(id: 44)].map { DailyRecommendationWebSnapshot.Item($0, revealed: false) }
        try await renderer.update(rendererSnapshot(items: original, context: old))
        try await renderer.controlFrames()
        _ = try await renderer.webView.evaluateJavaScript("""
            document.querySelector('.sd-next').click();
            document.querySelector('.sd-batch').click();
            true
            """)
        try await renderer.update(rendererSnapshot(items: original, loading: true, reduceMotion: false, context: old))
        try await renderer.update(rendererSnapshot(items: items, loading: true, reduceMotion: false, context: fresh))
        let loading = try await renderer.webView.evaluateJavaScript("""
            (() => {
                advance(2200);
                advance(20);
                const wall = document.querySelector('.sd-wall');
                const back = wall.querySelector('.sd-back');
                return !document.querySelector('.sd-summary').hidden && wall.getAttribute('aria-busy') === 'true'
                    && [...wall.children].every(tile => tile.disabled && tile.getAttribute('aria-hidden') === 'true')
                    && getComputedStyle(back, '::after').animationName === 'sd-wall-sweep'
                    && getComputedStyle(back, '::before').backgroundImage.includes('data:image/png;base64,');
            })()
            """) as? Bool
        #expect(loading == true)
        #expect(!renderer.messages.contains { $0["context"] as? String == fresh })
        try await renderer.update(rendererSnapshot(items: items, reduceMotion: false, context: fresh))
        let ready = try await renderer.webView.evaluateJavaScript("""
            (() => {
                const wall = document.querySelector('.sd-wall');
                advance(120);
                const angle = tile => Math.acos(new DOMMatrix(getComputedStyle(tile.querySelector('.sd-flip')).transform).m11);
                if (!wall.inert || angle(wall.children[0]) >= angle(wall.children[1])) return false;
                advance(300);
                advance(16);
                advance(16);
                return !wall.inert && wall.getAttribute('aria-busy') === 'false'
                    && [...wall.children].every(tile => !tile.disabled && !tile.style.transform)
                    && getComputedStyle(wall.querySelector('.sd-back'), '::after').animationName === 'none';
            })()
            """) as? Bool
        #expect(ready == true)
        for _ in 0..<100 {
            if renderer.messages.contains(where: { $0["context"] as? String == fresh }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let reported = renderer.messages.filter { $0["context"] as? String == fresh }
        #expect(reported.count == 1)
        #expect(DailyRecommendationWebAction(body: reported.first ?? [:], context: fresh, allowedIDs: [43, 44]) == .wallPresented)
        #expect(DailyRecommendationWebAction(body: reported.first ?? [:], context: fresh, allowedIDs: []) == nil)
    }

    @Test("翻页动画不置灰控件，内部拦截重复导航和项目操作，业务忙碌仍禁用",
           arguments: ["next", "previous"])
    func navigationKeepsControlsEnabled(direction: String) async throws {
        let renderer = try DailyDiscoveryRendererFixture()
        defer { renderer.close() }
        try await renderer.waitUntilReady()
        let items = [candidate(), candidate(id: 43, fullName: "next/project"), candidate(id: 44, fullName: "last/project")]
            .map { DailyRecommendationWebSnapshot.Item($0, revealed: false) }
        try await renderer.update(rendererSnapshot(items: items))
        if direction == "previous" {
            _ = try await renderer.webView.evaluateJavaScript(
                "document.querySelector('[data-select=\"44\"]').click(); true"
            )
        }
        try await renderer.update(rendererSnapshot(items: items, reduceMotion: false))
        try await renderer.controlFrames()
        // 在轨迹转折点两侧采样，确认原卡先越过边缘再入栈，而非在正中切换文字。
        _ = try await renderer.webView.evaluateJavaScript("""
            document.querySelector('.sd-bottom [data-action="\(direction)"]').click();
            advance(410 * .45);
            true
            """)
        let leaving = try await renderer.webView.evaluateJavaScript("""
            (() => {
                const actions = ['next', 'star', 'details', 'dismiss', 'nextBatch', 'revealAll'];
                const control = action => document.querySelector(action === 'next' ? '.sd-next' : `[data-action="${action}"]`);
                const enabled = actions.every(action => !control(action).disabled)
                    && [...document.querySelectorAll('.sd-progress-track button')].every(button => !button.disabled)
                    && !document.querySelector('[data-action="autoShow"]').disabled;
                actions.forEach(action => control(action).click());
                document.querySelector('.sd-bottom [data-action="previous"]').click();
                document.querySelector('[data-select="44"]').click();
                document.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight' }));
                document.querySelector('[data-action="autoShow"]').click();
                const main = document.querySelector('.sd-main');
                const incoming = document.querySelector('.sd-layer[data-id="43"]');
                const transform = new DOMMatrix(getComputedStyle(main).transform);
                const scale = Math.hypot(transform.a, transform.b);
                return enabled && document.querySelector('.sd-stage').classList.contains('sd-moving')
                    && transform.m41 * \(direction == "next" ? -1 : 1) > 350
                    && transform.b * \(direction == "next" ? -1 : 1) > .06
                    && scale > .48 && scale < .53 && main.style.filter.startsWith('blur')
                    && Number(main.style.zIndex) > Number(incoming.style.zIndex)
                    && document.querySelector('.sd-bottom [data-action="previous"]').disabled === \(direction == "next")
                    && document.querySelector('[data-field="owner"]').textContent === '\(direction == "next" ? "owner" : "last")'
                    && document.querySelector('[data-action="autoShow"]').checked;
            })()
            """) as? Bool
        #expect(leaving == true)
        let arriving = try await renderer.webView.evaluateJavaScript("""
            advance(410 * .02);
            Number(document.querySelector('.sd-main').style.zIndex) < Number(document.querySelector('[data-id="43"]').style.zIndex)
                && document.querySelector('.sd-current').dataset.select === '43'
                && !document.querySelector('.sd-bottom [data-action="previous"]').disabled
                && !document.querySelector('.sd-next').disabled
                && !document.querySelector('[data-action="star"]').disabled
            """) as? Bool
        #expect(arriving == true)
        #expect(!renderer.messages.contains { $0["type"] as? String == "presented" && $0["id"] as? String == "43" })
        let finished = try await renderer.webView.evaluateJavaScript("""
            advance(410 * .53);
            advance(16);
            advance(16);
            document.querySelector('.sd-page').getAttribute('aria-busy') === 'false'
                && document.querySelector('.sd-main [data-field="owner"]').textContent === 'next'
            """) as? Bool
        try #require(finished == true)
        _ = try await renderer.webView.evaluateJavaScript(
            "document.querySelector('[data-action=\"details\"]').click(); true"
        )
        for _ in 0..<100 {
            if renderer.messages.contains(where: { $0["type"] as? String == "details" }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let details = renderer.messages.filter { $0["type"] as? String == "details" }
        #expect(details.count == 1)
        #expect(details.first?["id"] as? String == "43")
        #expect(renderer.messages.filter { $0["type"] as? String == "presented" && $0["id"] as? String == "43" }.count == 1)
        #expect(!renderer.messages.contains {
            ["star", "dismiss", "nextBatch", "revealAll", "autoShow"].contains($0["type"] as? String ?? "")
        })
        try await renderer.update(rendererSnapshot(items: items, loading: true))
        let businessBusy = try await renderer.webView.evaluateJavaScript("""
            [...document.querySelectorAll('button[data-action]:not([data-action="close"]), .sd-progress-track button')]
                .every(button => button.disabled) && document.querySelector('[data-action="autoShow"]').disabled
            """) as? Bool
        #expect(businessBusy == true)
    }

    @Test("长标题和理由不挤压头像、统计与操作区，窄卡增加正文行数", arguments: [1.0, 1.3])
    func cardLayout(scale: Double) async throws {
        let renderer = try DailyDiscoveryRendererFixture()
        defer { renderer.close() }
        try await renderer.waitUntilReady()
        let longText = String(repeating: "Long 项目介绍与推荐理由 ", count: 25)
        let item = DailyRecommendationWebSnapshot.Item(
            candidate(fullName: "owner/" + String(repeating: "long-project-", count: 6), description: longText, language: "Swift"),
            revealed: false, explanation: longText, canRetryExplanation: true
        )
        #expect(item.languageColor == LanguageColor.color(for: "Swift").toHex())
        try await renderer.update(rendererSnapshot(items: [item], scale: scale, dark: scale > 1))
        let problems = try await renderer.webView.evaluateJavaScript("""
            (() => {
                const errors = [], scale = \(scale);
                const stage = document.querySelector('.sd-stage');
                const size = selector => stage.querySelector(selector).getBoundingClientRect();
                if (Math.abs(size('.sd-card').width - 680 * scale) > .1) errors.push('desktop width');
                for (const [width, height, diameter, lines] of [[680,360,64,2], [500,384,64,3], [355,416,50,4]]) {
                    stage.style.width = `${width * scale}px`;
                    const card = size('.sd-card'), cover = size('.sd-cover'), description = size('.sd-description');
                    const metrics = size('.sd-metrics'), reason = size('.sd-reason'), actions = size('.sd-actions');
                    const check = (valid, name) => { if (!valid) errors.push(`${width}: ${name}`); };
                    check(Math.abs(card.height - height * scale) < .1, 'height');
                    check(getComputedStyle(stage.querySelector('.sd-card')).backgroundImage.includes('radial-gradient'), 'halo');
                    check(Math.abs(parseFloat(getComputedStyle(stage.querySelector('h2')).fontSize) - 15 * scale) < .1, 'title floor');
                    check(Math.abs(cover.width - diameter * scale) < .1 && Math.abs(cover.width - cover.height) < .1
                        && getComputedStyle(stage.querySelector('.sd-cover')).borderRadius === '50%', 'avatar');
                    check(size('h2').right < cover.left && cover.bottom <= description.top, 'header');
                    check(Math.abs(description.height - lines * 24 * scale) < 1 && description.bottom <= metrics.top, 'description');
                    check(metrics.bottom < reason.top && reason.bottom <= actions.top, 'reason');
                    check(size('[data-action="details"]').right < size('.sd-dismiss').left
                        && actions.bottom < card.bottom && actions.right < card.right, 'actions');
                }
                return errors;
            })()
            """) as? [String]
        #expect(problems == [])
    }

    @Test("四层卡堆从未读位置开始，后排只可翻页，减少动态效果时直接交接")
    func realProjectLayers() async throws {
        let renderer = try DailyDiscoveryRendererFixture()
        defer { renderer.close() }
        try await renderer.waitUntilReady()
        let items = (41...46).map { id in
            DailyRecommendationWebSnapshot.Item(candidate(id: Int64(id), fullName: "owner/project-\(id)"), revealed: id < 43)
        }
        try await renderer.update(rendererSnapshot(items: items))
        let valid = try await renderer.webView.evaluateJavaScript("""
            (() => {
                const stage = document.querySelector('.sd-stage');
                const order = () => [...stage.children].sort((left, right) => right.style.zIndex - left.style.zIndex)
                    .map(layer => layer.dataset.id).join(',');
                if (order() !== '43,44,42,45' || stage.querySelectorAll('.sd-main').length !== 1) return false;
                const back = stage.querySelector('[data-id="42"]');
                if (!back.querySelector('.sd-tilt').inert || back.getAttribute('aria-hidden') !== 'true'
                    || back.querySelector('h2').textContent !== 'project-42') return false;
                back.querySelector('[data-action="star"]').click();
                back.click();
                if (order() !== '42,43,41,44' || back !== stage.querySelector('.sd-main')) return false;
                document.querySelector('.sd-progress-track [data-select="46"]').click();
                if (order() !== '46,45,44,43') return false;
                document.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowLeft' }));
                return stage.querySelector('.sd-main').dataset.id === '45' && !stage.classList.contains('sd-moving')
                    && document.querySelector('.sd-current').dataset.select === '45';
            })()
            """) as? Bool
        #expect(valid == true)
        #expect(!renderer.messages.contains { $0["type"] as? String == "star" })
        try await renderer.update(rendererSnapshot(items: [items[2]]))
        let single = try await renderer.webView.evaluateJavaScript("""
            document.querySelectorAll('.sd-layer').length === 1 && document.querySelector('.sd-next').classList.contains('sd-done')
            """) as? Bool
        #expect(single == true)
        try await renderer.update(rendererSnapshot(items: []))
        let empty = try await renderer.webView.evaluateJavaScript("""
            !document.querySelector('.sd-layer') && !document.querySelector('.sd-empty').hidden
                && document.querySelector('.sd-bottom').hidden
            """) as? Bool
        #expect(empty == true)
    }

    @Test("拖动沿同一条轨迹回弹、快速拨动与反向翻页，换账号中断旧手势")
    func dragNavigation() async throws {
        let renderer = try DailyDiscoveryRendererFixture()
        defer { renderer.close() }
        try await renderer.waitUntilReady()
        let items = [candidate(), candidate(id: 43), candidate(id: 44)].map {
            DailyRecommendationWebSnapshot.Item($0, revealed: false)
        }
        try await renderer.update(rendererSnapshot(items: items))
        try await renderer.update(rendererSnapshot(items: items, reduceMotion: false))
        try await renderer.controlFrames()
        let moves = try await renderer.webView.evaluateJavaScript("""
            (() => {
                const stage = document.querySelector('.sd-stage');
                const front = () => stage.querySelector('.sd-main');
                const offset = () => new DOMMatrix(getComputedStyle(front()).transform).m41;
                const point = (type, delta) => front().querySelector('.sd-card').dispatchEvent(
                    new PointerEvent(type, { bubbles: true, pointerId: 5, pointerType: 'mouse', clientX: 590 + delta }));
                const drag = (delta, duration, end = 'pointerup') => {
                    point('pointerdown', 0);
                    advance(duration);
                    point('pointermove', delta);
                    advance(1);
                    const last = offset();
                    point(end, delta);
                    const continuous = Math.abs(last - offset()) < .1 && Math.abs(last - delta) < .1;
                    advance(420);
                    return continuous;
                };
                point('pointerdown', 0);
                for (let move = 1; move <= 20; move++) point('pointermove', -move * 5);
                if (offset() !== 0) return false;
                advance(16);
                if (Math.abs(offset() + 100) > .1) return false;
                point('pointercancel', -100);
                advance(220);
                point('pointerdown', 0);
                point('pointermove', 50);
                advance(16);
                if (Math.abs(offset() - 9) > .1) return false;
                point('pointerup', 50);
                if (front().dataset.id !== '42' || offset() !== 0) return false;
                if (!drag(-50, 150) || front().dataset.id !== '42' || offset() !== 0) return false;
                // 一次刷新间隔内松手也要接上最后的位移，并保留快速拨动的速度判断。
                point('pointerdown', 0);
                advance(24);
                point('pointermove', -36);
                point('pointerup', -36);
                if (Math.abs(offset() + 36) > .1) return false;
                advance(420);
                if (front().dataset.id !== '43') return false;
                if (!drag(160, 250, 'pointercancel') || front().dataset.id !== '43') return false;
                if (!drag(120, 240) || front().dataset.id !== '42') return false;
                point('pointerdown', 0);
                point('pointermove', -110);
                return stage.classList.contains('sd-grabbing');
            })()
            """) as? Bool
        #expect(moves == true)
        try await renderer.update(rendererSnapshot(items: [items[2]], reduceMotion: false, context: "new-account"))
        let switched = try await renderer.webView.evaluateJavaScript("""
            advance(700);
            document.querySelector('.sd-main').dataset.id === '44'
                && !document.querySelector('.sd-grabbing, .sd-moving') && document.querySelectorAll('.sd-layer').length === 1
            """) as? Bool
        #expect(switched == true)
    }

    @Test("不感兴趣与换批等待原生结果，失败保留当前位置，成功先收拢再展开")
    func feedbackAndBatchTransitions() async throws {
        let renderer = try DailyDiscoveryRendererFixture()
        defer { renderer.close() }
        try await renderer.waitUntilReady()
        let first = DailyRecommendationWebSnapshot.Item(candidate(), revealed: false)
        let second = DailyRecommendationWebSnapshot.Item(candidate(id: 43), revealed: false)
        let context = "7|1|today|111|model"
        try await renderer.update(rendererSnapshot(items: [first, second], context: context))
        try await renderer.update(rendererSnapshot(items: [first, second], reduceMotion: false, context: context))
        try await renderer.controlFrames()
        _ = try await renderer.webView.evaluateJavaScript("document.querySelector('.sd-main .sd-dismiss').click(); true")
        try await renderer.update(rendererSnapshot(items: [first, second], busy: true, reduceMotion: false, context: context))
        let waiting = try await renderer.webView.evaluateJavaScript("""
            !document.querySelector('.sd-moving') && document.querySelector('.sd-main').dataset.id === '42'
            """) as? Bool
        #expect(waiting == true)
        try await renderer.update(rendererSnapshot(items: [second], reduceMotion: false, context: context))
        let dismissed = try await renderer.webView.evaluateJavaScript("""
            (() => {
                advance(210);
                const old = document.querySelector('.sd-main');
                if (new DOMMatrix(getComputedStyle(old).transform).m42 < 100 || old.dataset.id !== '42') return false;
                advance(125);
                document.querySelector('.sd-batch').click();
                return document.querySelector('.sd-main').dataset.id === '43';
            })()
            """) as? Bool
        #expect(dismissed == true)
        try await renderer.update(rendererSnapshot(items: [second], loading: true, reduceMotion: false, context: context))
        try await renderer.update(rendererSnapshot(items: [second], message: "Retry", reduceMotion: false, context: context))
        let retained = try await renderer.webView.evaluateJavaScript("""
            document.querySelector('.sd-batch').click();
            !document.querySelector('.sd-moving') && document.querySelector('.sd-main').dataset.id === '43'
                && !document.querySelector('.sd-status').hidden
            """) as? Bool
        #expect(retained == true)
        try await renderer.update(rendererSnapshot(items: [first], reduceMotion: false, context: "7|1|today|222|model"))
        let dealt = try await renderer.webView.evaluateJavaScript("""
            (() => {
                advance(85);
                const old = document.querySelector('.sd-main');
                if (old.dataset.id !== '43' || Math.abs(Number(old.style.opacity) - .5) > .01) return false;
                advance(85);
                const fresh = document.querySelector('.sd-main');
                if (fresh.dataset.id !== '42' || Number(fresh.style.opacity) !== 0) return false;
                advance(330);
                return !document.querySelector('.sd-moving') && Number(fresh.style.opacity) === 1;
            })()
            """) as? Bool
        #expect(dealt == true)
    }

    @Test("翻页中途替换批次后，旧帧不能标记新批次已读或覆盖新项目")
    func interruptedTurn() async throws {
        let renderer = try DailyDiscoveryRendererFixture()
        defer { renderer.close() }
        try await renderer.waitUntilReady()
        let items = [candidate(), candidate(id: 43), candidate(id: 44)].map {
            DailyRecommendationWebSnapshot.Item($0, revealed: false)
        }
        try await renderer.update(rendererSnapshot(items: items))
        try await renderer.update(rendererSnapshot(items: items, reduceMotion: false))
        try await renderer.controlFrames()
        _ = try await renderer.webView.evaluateJavaScript("""
            document.querySelector('.sd-next').click();
            advance(260);
            true
            """)
        try await renderer.update(rendererSnapshot(items: [items[2]], reduceMotion: false, context: "new-batch"))
        let settled = try await renderer.webView.evaluateJavaScript("""
            advance(500);
            advance(16);
            document.querySelector('.sd-main').dataset.id === '44' && document.querySelector('.sd-current').dataset.select === '44'
                && document.querySelectorAll('.sd-layer').length === 1 && !document.querySelector('.sd-moving')
            """) as? Bool
        #expect(settled == true)
        for _ in 0..<100 {
            if renderer.messages.contains(where: { $0["context"] as? String == "new-batch" }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let presented = renderer.messages.filter { $0["type"] as? String == "presented" }
        #expect(!presented.contains { $0["id"] as? String == "43" })
        #expect(presented.last?["context"] as? String == "new-batch")
        #expect(presented.last?["id"] as? String == "44")
    }

    @Test("Star 点击和 S 快捷键只提交一次，原生确认成功后才交接卡面")
    func starWaitsForNativeResult() async throws {
        let renderer = try DailyDiscoveryRendererFixture()
        defer { renderer.close() }
        try await renderer.waitUntilReady()
        let first = DailyRecommendationWebSnapshot.Item(candidate(), revealed: false)
        let next = DailyRecommendationWebSnapshot.Item(candidate(id: 43, fullName: "next/project"), revealed: false)
        let original = rendererSnapshot(items: [first, next])
        try await renderer.update(original)

        let pressed = try await renderer.webView.evaluateJavaScript("""
            (() => {
                const star = document.querySelector('[data-action="star"]');
                star.click();
                star.click();
                document.dispatchEvent(new KeyboardEvent('keydown', { key: 's' }));
                return star.disabled && star.getAttribute('aria-busy') === 'true'
                    && document.querySelector('[data-field="owner"]').textContent === 'owner';
            })()
            """) as? Bool
        #expect(pressed == true)
        let message = try await renderer.starMessage(at: 0)
        let request = try #require(message["requestID"] as? String)

        // 注册表观察可能先去掉仓库，旧卡应保留到这一次 Star 的真实回执。
        let pending = DailyRecommendationWebSnapshot.StarFeedback(
            context: original.context, id: first.id, requestID: request, phase: .pending
        )
        try await renderer.update(rendererSnapshot(items: [next], busy: true, starFeedback: pending))
        let waiting = try await renderer.webView.evaluateJavaScript("""
            document.querySelector('[data-field="owner"]').textContent === 'owner'
                && document.querySelector('[data-action="star"]').disabled
            """) as? Bool
        #expect(waiting == true)

        let succeeded = DailyRecommendationWebSnapshot.StarFeedback(
            context: original.context, id: first.id, requestID: request, phase: .succeeded
        )
        try await renderer.update(rendererSnapshot(items: [next], starFeedback: succeeded))
        let arrived = try await renderer.webView.evaluateJavaScript("""
            document.querySelector('[data-field="owner"]').textContent === 'next'
                && !document.querySelector('[data-action="star"]').disabled
            """) as? Bool
        #expect(arrived == true)
        #expect(!renderer.messages.contains { $0["type"] as? String == "starWave" })
        #expect(renderer.messages.filter { $0["type"] as? String == "star" }.count == 1)
    }

    @Test("Star 失败或被拒绝后可以重试，上一轮的回执不能解除新操作")
    func starFailureAllowsRetry() async throws {
        let renderer = try DailyDiscoveryRendererFixture()
        defer { renderer.close() }
        try await renderer.waitUntilReady()
        let item = DailyRecommendationWebSnapshot.Item(candidate(), revealed: false)
        let original = rendererSnapshot(items: [item])
        try await renderer.update(original)
        _ = try await renderer.webView.evaluateJavaScript("""
            document.dispatchEvent(new KeyboardEvent('keydown', { key: 's' }));
            true
            """)
        let firstMessage = try await renderer.starMessage(at: 0)
        let firstRequest = try #require(firstMessage["requestID"] as? String)
        let failed = DailyRecommendationWebSnapshot.StarFeedback(
            context: original.context, id: item.id, requestID: firstRequest, phase: .failed
        )
        try await renderer.update(rendererSnapshot(items: [item], starFeedback: failed))
        let retry = try await renderer.webView.evaluateJavaScript("""
            (() => {
                const star = document.querySelector('[data-action="star"]');
                const canRetry = !star.disabled && document.querySelector('[data-field="owner"]').textContent === 'owner';
                star.click();
                return canRetry && star.disabled;
            })()
            """) as? Bool
        #expect(retry == true)
        let secondMessage = try await renderer.starMessage(at: 1)
        let secondRequest = try #require(secondMessage["requestID"] as? String)
        #expect(secondRequest != firstRequest)

        let ignored = try await renderer.webView.callAsyncJavaScript("""
            window.starcatDiscovery.rejectStar(context, id, firstRequest);
            return document.querySelector('[data-action="star"]').disabled;
            """, arguments: ["context": original.context, "id": item.id, "firstRequest": firstRequest],
            in: nil, contentWorld: .page) as? Bool
        #expect(ignored == true)

        let rejected = try await renderer.webView.callAsyncJavaScript("""
            window.starcatDiscovery.rejectStar(context, id, secondRequest);
            return !document.querySelector('[data-action="star"]').disabled;
            """, arguments: ["context": original.context, "id": item.id, "secondRequest": secondRequest],
            in: nil, contentWorld: .page) as? Bool
        #expect(rejected == true)
    }

    @Test("Star 由真实按钮发出原生点阵，卡面交接和解锁分别跟随播放起止", arguments: [1.0, 1.3])
    func starSuccessTransition(scale: Double) async throws {
        let renderer = try DailyDiscoveryRendererFixture()
        defer { renderer.close() }
        try await renderer.waitUntilReady()
        let first = DailyRecommendationWebSnapshot.Item(candidate(), revealed: false)
        let next = DailyRecommendationWebSnapshot.Item(candidate(id: 43, fullName: "next/project"), revealed: false)
        try await renderer.update(rendererSnapshot(items: [first, next], scale: scale))
        try await renderer.controlFrames()
        let original = rendererSnapshot(items: [first, next], scale: scale, reduceMotion: false)
        try await renderer.update(original)
        let geometry = try await renderer.webView.callAsyncJavaScript("""
            const button = document.querySelector('.sd-main .sd-star');
            if (keyboard) document.dispatchEvent(new KeyboardEvent('keydown', { key: 's' }));
            else button.click();
            const card = button.closest('.sd-card').getBoundingClientRect(), source = button.getBoundingClientRect();
            return [card.width, card.height, source.left - card.left, source.top - card.top, source.width, source.height];
            """, arguments: ["keyboard": scale > 1], in: nil, contentWorld: .page) as? [Double]
        let message = try await renderer.starMessage(at: 0)
        let request = try #require(message["requestID"] as? String)
        let stale = DailyRecommendationWebSnapshot.StarFeedback(
            context: original.context, id: first.id, requestID: "old", phase: .succeeded
        )
        try await renderer.update(rendererSnapshot(items: [next], scale: scale, reduceMotion: false, starFeedback: stale))
        #expect(!renderer.messages.contains { $0["type"] as? String == "starWave" })
        let succeeded = DailyRecommendationWebSnapshot.StarFeedback(
            context: original.context, id: first.id, requestID: request, phase: .succeeded
        )
        let updated = rendererSnapshot(items: [next], scale: scale, reduceMotion: false, starFeedback: succeeded)
        // 接上生产桥接与离屏 WebKit 取图，只手动推进 SwiftUI 的播放起止信号。
        var wave: DailyRecommendationWebView.StarWave?
        let coordinator = DailyRecommendationWebView.Coordinator(
            snapshot: updated, onAction: { _ in true }, onStarWave: { wave = $0 }, onFailure: { Issue.record("WebView") }
        )
        coordinator.web = renderer.webView
        coordinator.ready = true
        renderer.coordinator = coordinator
        try await renderer.update(updated)
        for _ in 0..<100 where wave == nil { try await Task.sleep(for: .milliseconds(20)) }
        let presented = try #require(wave)
        let layout = presented.layout
        #expect(presented.image != nil)
        #expect(layout.cornerRadius == 20)
        #expect(layout.card == layout.visible)
        #expect(geometry == [layout.card.width, layout.card.height, layout.source.minX, layout.source.minY,
                             layout.source.width, layout.source.height].map { Double($0) })
        let held = try await renderer.webView.evaluateJavaScript("""
            advance(460);
            document.querySelector('.sd-main [data-field="owner"]').textContent === 'owner'
                && document.querySelector('.sd-main .sd-star').classList.contains('sd-starred')
            """) as? Bool
        #expect(held == true)
        presented.playbackChanged(true)
        let revealing = try await renderer.webView.evaluateJavaScript("""
            advance(1600);
            document.querySelector('.sd-main [data-field="owner"]').textContent === 'next'
                && document.querySelector('.sd-main .sd-star').disabled
            """) as? Bool
        #expect(revealing == true)
        #expect(!renderer.messages.contains { $0["type"] as? String == "presented" && $0["id"] as? String == next.id })
        presented.playbackChanged(false)
        let finished = try await renderer.webView.evaluateJavaScript("""
            document.querySelector('[data-field="owner"]').textContent === 'next'
                && !document.querySelector('[data-action="star"]').disabled
            """) as? Bool
        #expect(finished == true)
        #expect(renderer.messages.filter { $0["type"] as? String == "starWave" }.count == 1)
        #expect(wave == nil)
    }

    @Test("点阵期间切换批次、改变尺寸或减少动态效果会释放旧卡，最后一张也能正常收尾",
          arguments: ["context", "resize", "reduced", "last"])
    func starWaveHandoff(ending: String) async throws {
        let renderer = try DailyDiscoveryRendererFixture()
        defer { renderer.close() }
        try await renderer.waitUntilReady()
        let first = DailyRecommendationWebSnapshot.Item(candidate(), revealed: false)
        let next = DailyRecommendationWebSnapshot.Item(candidate(id: 43, fullName: "next/project"), revealed: false)
        let original = rendererSnapshot(items: [first])
        try await renderer.update(original)
        try await renderer.controlFrames()
        try await renderer.update(rendererSnapshot(items: [first], reduceMotion: false))
        _ = try await renderer.webView.evaluateJavaScript("document.querySelector('.sd-main .sd-star').click(); true")
        let message = try await renderer.starMessage(at: 0)
        let request = try #require(message["requestID"] as? String)
        let succeeded = DailyRecommendationWebSnapshot.StarFeedback(
            context: original.context, id: first.id, requestID: request, phase: .succeeded
        )
        try await renderer.update(rendererSnapshot(items: [], reduceMotion: false, starFeedback: succeeded))
        switch ending {
        case "context":
            try await renderer.update(rendererSnapshot(items: [next], context: "another-account"))
        case "resize":
            _ = try await renderer.webView.evaluateJavaScript("window.dispatchEvent(new Event('resize'))")
        case "reduced":
            try await renderer.update(rendererSnapshot(items: [], starFeedback: succeeded))
        default:
            break
        }
        // 已中断时这两次回调必须无效；正常完成时第一帧会移除最后一张卡及其按钮。
        let result = try await renderer.webView.callAsyncJavaScript("""
            window.starcatDiscovery.starWaveChanged(context, id, request, true);
            window.starcatDiscovery.starWaveChanged(context, id, request, false);
            return !document.querySelector('.sd-wave') && document.querySelector('.sd-page').ariaBusy === 'false'
                && (changed ? document.querySelector('.sd-main [data-field="owner"]')?.textContent === 'next'
                            : !document.querySelector('.sd-empty').hidden);
            """, arguments: ["context": original.context, "id": first.id, "request": request, "changed": ending == "context"],
            in: nil, contentWorld: .page) as? Bool
        #expect(result == true)
        #expect(renderer.messages.filter { $0["type"] as? String == "endStarWave" }.count == 1)
    }

    @Test("点阵按整卡计算波源，只截取滚动视口内的卡面")
    func starWaveClipping() throws {
        let layout = try #require(DailyRecommendationWebView.StarWave.Layout(
            body: ["card": [60.0, 20, 680, 360], "button": [92.0, 320, 92, 36],
                   "viewport": [0.0, 72, 800, 280], "radius": 20.0],
            bounds: CGRect(x: 0, y: 0, width: 800, height: 420)
        ))
        #expect(layout.visible == CGRect(x: 60, y: 72, width: 680, height: 280))
        #expect(layout.source == CGRect(x: 32, y: 300, width: 92, height: 36))
    }

    /// 固定长短两种按钮文案，验证状态切换时预留尺寸，而非依赖测试机器的语言设置。
    private func rendererSnapshot(
        items: [DailyRecommendationWebSnapshot.Item], loading: Bool = false, busy: Bool = false,
        message: String? = nil, scale: Double = 1, dark: Bool = false, reduceMotion: Bool = true,
        context: String = "test-account/current-batch",
        starFeedback: DailyRecommendationWebSnapshot.StarFeedback? = nil
    ) -> DailyRecommendationWebSnapshot {
        var labels = DailyRecommendationWebSnapshot.localizedLabels
        labels["nextBatch"] = "Another batch"
        labels["loading"] = "Preparing your cards..."
        labels["details"] = "Details"
        return DailyRecommendationWebSnapshot(
            context: context, items: items, labels: labels, date: "",
            locale: "en", dark: dark, reduceMotion: reduceMotion, scale: scale,
            loading: loading, busy: loading || busy, message: message, emptyMessage: "No cards",
            canRetry: true, canChangeBatch: true, canSetAutoShow: true, showsOnLaunch: true,
            starFeedback: starFeedback
        )
    }

    private func candidate(id: Int64 = 42, fullName: String = "owner/project",
                           description: String? = nil, language: String? = nil, reasons: [String] = []) -> RepoRecommendationItem {
        RepoRecommendationItem(
            repoID: id, fullName: fullName, description: description, language: language,
            stars: 123, forks: 7, archived: false, score: 0.9, source: "starcat_trained", reasons: reasons
        )
    }
}

/// 在不创建窗口、不操作桌面的 WebView 中运行随包网页，验证真实 DOM 和布局行为。
@MainActor
private final class DailyDiscoveryRendererFixture: NSObject, WKScriptMessageHandler {
    let webView: WKWebView
    var coordinator: DailyRecommendationWebView.Coordinator?
    private(set) var messages: [[String: Any]] = []

    init(bundle: Bundle = .main) throws {
        let url = try #require(bundle.url(forResource: "daily-discovery", withExtension: "html"))
        let html = try String(contentsOf: url, encoding: .utf8)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1200, height: 1000), configuration: configuration)
        super.init()
        configuration.userContentController.add(self, name: "dailyDiscovery")
        webView.loadHTMLString(html, baseURL: nil)
    }

    /// 只等待本地脚本握手，有界轮询避免页面异常时拖住整个测试进程。
    func waitUntilReady() async throws {
        for _ in 0..<200 {
            if messages.contains(where: { $0["type"] as? String == "ready" }) { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw NSError(domain: "DailyDiscoveryRenderer", code: 1)
    }

    func update(_ snapshot: DailyRecommendationWebSnapshot) async throws {
        let json = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        let icon = DailyRecommendationWebView.Coordinator.cardBackIcon
        _ = try await webView.evaluateJavaScript("window.starcatDiscovery.update(\(json), '\(icon)'); true")
    }

    /// 无窗口页面的系统帧率不可预测。固定单调时钟，按实际经过的毫秒数推进生产脚本的所有回调。
    func controlFrames() async throws {
        _ = try await webView.evaluateJavaScript("""
            (() => {
                Object.defineProperty(document, 'hidden', { value: false });
                let elapsed = 0, serial = 0;
                const pending = new Map(), started = new WeakMap();
                const wall = document.querySelector('.sd-wall');
                performance.now = () => elapsed;
                window.requestAnimationFrame = callback => { pending.set(++serial, callback); return serial; };
                window.cancelAnimationFrame = key => pending.delete(key);
                window.advance = milliseconds => {
                    // WebKit 的 CSS 动画独立于 requestAnimationFrame，用同一个测试时钟采样真实翻面和扫光。
                    if (wall.classList.contains('sd-dealing')) {
                        for (const animation of wall.getAnimations({ subtree: true })) {
                            if (!animation.animationName?.startsWith('sd-deal-')) continue;
                            if (!started.has(animation)) {
                                animation.pause();
                                started.set(animation, elapsed);
                            }
                            animation.currentTime = elapsed + milliseconds - started.get(animation);
                        }
                    }
                    elapsed += milliseconds;
                    const callbacks = [...pending.values()];
                    pending.clear();
                    callbacks.forEach(callback => callback(elapsed));
                };
            })()
            """)
    }

    func starMessage(at index: Int) async throws -> [String: Any] {
        for _ in 0..<100 {
            let sent = messages.filter { $0["type"] as? String == "star" }
            if sent.indices.contains(index) {
                return sent[index]
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw NSError(domain: "DailyDiscoveryRenderer", code: 2)
    }

    /// 直接比较卡面、导航、底栏和按钮的实际矩形，捕获新增状态行造成的位移。
    func layout() async throws -> [[Double]] {
        let result = try await webView.evaluateJavaScript("""
            ['.sd-card', '.sd-bottom', '.sd-preferences', '[data-action="nextBatch"]'].map(selector => {
                const rect = document.querySelector(selector).getBoundingClientRect();
                return [rect.x, rect.y, rect.width, rect.height];
            })
            """)
        return try #require(result as? [[Double]])
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if let body = message.body as? [String: Any] { messages.append(body) }
        coordinator?.userContentController(userContentController, didReceive: message)
    }

    /// 移除 handler 打破 WebKit 对 fixture 的强引用，每个用例独立释放页面。
    func close() {
        webView.stopLoading()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "dailyDiscovery")
    }
}
