//
//  DailyRecommendationWebView.swift
//  Starcat
//
//  将本地每日发现页面嵌入透明覆盖层。原生发送完整展示快照，网页回传受限操作，
//  不复用 README 导航，也不让网页加载外部文档或持久化另一份业务状态。
//

import AppKit
import SwiftUI
import WebKit

/// WebKit 生命周期独立于推荐 Store；更新内容不能重新加载页面或丢失当前阅读位置。
struct DailyRecommendationWebView: NSViewRepresentable {
    let snapshot: DailyRecommendationWebSnapshot
    let onAction: (DailyRecommendationWebAction) -> Bool
    let onStarWave: (StarWave?) -> Void
    let onFailure: () -> Void

    /// WebView 只提供当前卡片在视口中的位置。点阵和折射复用原生组件，纹理不回传网页。
    struct StarWave {
        let layout: Layout
        let image: NSImage?
        let playbackChanged: (Bool) -> Void

        struct Layout {
            let card: CGRect
            let visible: CGRect
            let source: CGRect
            let cornerRadius: CGFloat

            /// 保留完整卡片坐标系。窄窗口滚动后仅取可见部分，不能把波源移到裁剪边上。
            init?(body: [String: Any], bounds: CGRect) {
                func rect(_ key: String) -> CGRect? {
                    guard let values = body[key] as? [Double], values.count == 4, values.allSatisfy(\.isFinite),
                          values[2] > 0, values[3] > 0 else { return nil }
                    return CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
                }
                guard let card = rect("card"), let button = rect("button"), let viewport = rect("viewport"),
                      let radius = body["radius"] as? Double, radius.isFinite, radius >= 0,
                      card.contains(button) else { return nil }
                let visible = card.intersection(viewport).intersection(bounds)
                guard !visible.isEmpty else { return nil }
                self.card = card
                self.visible = visible
                source = button.offsetBy(dx: -card.minX, dy: -card.minY)
                cornerRadius = radius
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(snapshot: snapshot, onAction: onAction, onStarWave: onStarWave, onFailure: onFailure)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(context.coordinator, name: "dailyDiscovery")
        let web = WKWebView(frame: .zero, configuration: configuration)
        // 与项目现有 WebView 一致：首次文档提交前也保持透明，让 AppKit 材质采样真实主窗。
        web.setValue(false, forKey: "drawsBackground")
        web.underPageBackgroundColor = .clear
        web.navigationDelegate = context.coordinator
        context.coordinator.web = web
        if let url = Bundle.main.url(forResource: "daily-discovery", withExtension: "html") {
            context.coordinator.initialURL = url
            web.loadFileURL(url, allowingReadAccessTo: url)
        } else {
            let coordinator = context.coordinator
            DispatchQueue.main.async { coordinator.onFailure() }
        }
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.snapshot = snapshot
        coordinator.onAction = onAction
        coordinator.onStarWave = onStarWave
        coordinator.onFailure = onFailure
        coordinator.flush()
    }

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.ready = false
        coordinator.sendTask?.cancel()
        coordinator.waveTask?.cancel()
        web.configuration.userContentController.removeScriptMessageHandler(forName: "dailyDiscovery")
        web.evaluateJavaScript("window.starcatDiscovery?.destroy()")
        web.stopLoading()
        web.navigationDelegate = nil
    }

    /// weak WebView 打断 userContentController → handler → WebView 的保留环。
    /// 完整快照串行发送；发送期间产生的新快照合并为最新值，避免旧数据越过新数据。
    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        weak var web: WKWebView?
        var snapshot: DailyRecommendationWebSnapshot
        var onAction: (DailyRecommendationWebAction) -> Bool
        var onStarWave: (StarWave?) -> Void
        var onFailure: () -> Void
        var initialURL: URL?
        var ready = false
        var sendTask: Task<Void, Never>?
        var waveTask: Task<Void, Never>?
        private var sentSnapshot: DailyRecommendationWebSnapshot?
        private var sending = false
        private var initialNavigationAllowed = false

        init(snapshot: DailyRecommendationWebSnapshot,
             onAction: @escaping (DailyRecommendationWebAction) -> Bool,
             onStarWave: @escaping (StarWave?) -> Void,
             onFailure: @escaping () -> Void) {
            self.snapshot = snapshot
            self.onAction = onAction
            self.onStarWave = onStarWave
            self.onFailure = onFailure
        }

        /// 只接受本页面主 frame 的消息；动作解析再次校验账户/批次身份与真实候选 ID。
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.webView === web, message.frameInfo.isMainFrame,
                  let body = message.body as? [String: Any] else { return }
            if body["type"] as? String == "ready" {
                guard !ready else { return }
                ready = true
                flush()
                return
            }
            guard ready else { return }
            if body["type"] as? String == "error" { onFailure(); return }
            // 成功后候选已被移除。波纹只核对原生回执，不再走要求候选仍在列表里的写操作入口。
            if body["type"] as? String == "starWave" {
                presentStarWave(body)
                return
            }
            if body["type"] as? String == "endStarWave" {
                waveTask?.cancel()
                onStarWave(nil)
                return
            }
            let action = DailyRecommendationWebAction(
                body: body, context: snapshot.context,
                allowedIDs: Set(snapshot.items.compactMap { Int64($0.id) })
            )
            guard let action, onAction(action) else {
                if body["type"] as? String == "star" { rejectStar(body) }
                return
            }
        }

        /// WebKit 不能直接做 SwiftUI 的 layerEffect。只在成功后取一次旧卡，取图失败仍能在原卡上播放完整点阵。
        private func presentStarWave(_ body: [String: Any]) {
            guard let web, let feedback = snapshot.starFeedback, feedback.phase == .succeeded,
                  feedback.context == body["context"] as? String, feedback.id == body["id"] as? String,
                  feedback.requestID == body["requestID"] as? String else { return }
            guard !snapshot.reduceMotion, let layout = StarWave.Layout(body: body, bounds: web.bounds) else {
                updateStarWave(feedback, playing: false)
                return
            }
            waveTask?.cancel()
            let configuration = WKSnapshotConfiguration()
            configuration.rect = layout.visible
            waveTask = Task { @MainActor [weak self, weak web] in
                guard let web, !Task.isCancelled else { return }
                let image = try? await web.takeSnapshot(configuration: configuration)
                guard let self, !Task.isCancelled, ready, snapshot.starFeedback == feedback,
                      !snapshot.reduceMotion else { return }
                onStarWave(StarWave(layout: layout, image: image) { [weak self] playing in
                    self?.updateStarWave(feedback, playing: playing)
                })
            }
        }

        /// 由共享组件的实际播放状态驱动卡面交接，网页不用另起计时器估算波峰或结束时间。
        private func updateStarWave(_ feedback: DailyRecommendationWebSnapshot.StarFeedback, playing: Bool) {
            guard ready, snapshot.starFeedback == feedback else { return }
            web?.callAsyncJavaScript(
                "window.starcatDiscovery?.starWaveChanged(context, id, requestID, playing)",
                arguments: ["context": feedback.context, "id": feedback.id,
                            "requestID": feedback.requestID, "playing": playing],
                in: nil, in: .page
            ) { [weak self] result in
                if case .failure = result, let self, ready, snapshot.starFeedback == feedback { onFailure() }
            }
        }

        /// 桥接消息可能在同步筛掉候选后才到达。用原请求身份让网页解除该次点击的忙碌态。
        private func rejectStar(_ body: [String: Any]) {
            guard let web, let context = body["context"] as? String, let id = body["id"] as? String,
                  let requestID = body["requestID"] as? String else { return }
            Task { @MainActor [weak web] in
                _ = try? await web?.callAsyncJavaScript(
                    "window.starcatDiscovery?.rejectStar(context, id, requestID)",
                    arguments: ["context": context, "id": id, "requestID": requestID],
                    in: nil, contentWorld: .page
                )
            }
        }

        /// 卡背与原生页头使用同一渠道图标。只生成一次小尺寸 PNG，不放宽网页资源权限。
        static let cardBackIcon: String = {
            guard let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 96, pixelsHigh: 96, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ), let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { return "" }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            graphics.imageInterpolation = .high
            DockIconStyle.originalImage.draw(in: CGRect(x: 0, y: 0, width: 96, height: 96))
            NSGraphicsContext.restoreGraphicsState()
            guard let png = bitmap.representation(using: .png, properties: [:]) else { return "" }
            return "data:image/png;base64,\(png.base64EncodedString())"
        }()

        /// 通过结构化参数传值，仓库简介中的引号、HTML 或脚本片段都只是文本。
        func flush() {
            guard ready, !sending, snapshot != sentSnapshot, let web else { return }
            let next = snapshot
            sending = true
            sendTask = Task { @MainActor [weak self, weak web] in
                guard let self, let web else { return }
                do {
                    let data = try JSONEncoder().encode(next)
                    let payload = try JSONSerialization.jsonObject(with: data)
                    _ = try await web.callAsyncJavaScript(
                        "window.starcatDiscovery.update(payload, cardBackIcon)",
                        arguments: ["payload": payload, "cardBackIcon": sentSnapshot == nil ? Self.cardBackIcon : ""],
                        in: nil, contentWorld: .page
                    )
                    guard !Task.isCancelled, ready else { return }
                    sentSnapshot = next
                    sending = false
                    flush()
                } catch {
                    sending = false
                    if !Task.isCancelled, ready { onFailure() }
                }
            }
        }

        /// 只放行一次初始本地文档；详情由原生回调打开，不在卡片 WebView 中导航。
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            let allowed = !initialNavigationAllowed && navigationAction.targetFrame?.isMainFrame == true
                && navigationAction.request.url == initialURL
            if allowed { initialNavigationAllowed = true }
            decisionHandler(allowed ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            // 文档可能成功加载而脚本未初始化，必须提供重试入口，不能留下透明空页。
            Task { @MainActor [weak self, weak webView] in
                guard let self, let webView else { return }
                do {
                    let initialized = try await webView.evaluateJavaScript("Boolean(window.starcatDiscovery)")
                    if initialized as? Bool == true {
                        // 本地页面装载后接收左右键与 S；不依赖用户先点击 WebView。
                        if webView.window?.isKeyWindow == true { webView.window?.makeFirstResponder(webView) }
                    } else { onFailure() }
                } catch {
                    onFailure()
                }
            }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { onFailure() }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            onFailure()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            onFailure()
        }
    }
}
