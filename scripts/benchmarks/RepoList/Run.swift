// PERF-02 的单窗口驱动器。每个进程只跑一个版本，保留逐帧时间和请求位置供复核。
import AppKit
import SwiftUI
import os

/// 使用显示回调驱动等量工作，回调间隔只反映主线程调度。真实卡顿以 Instruments 为准。
@MainActor final class FrameClock: NSObject {
    private var waiter: CheckedContinuation<Double, Never>?
    private var link: CADisplayLink?

    func connect(_ window: NSWindow) {
        let display = window.displayLink(target: self, selector: #selector(tick))
        display.add(to: .main, forMode: .common)
        link = display
    }

    @objc private func tick() {
        let continuation = waiter
        waiter = nil
        continuation?.resume(returning: CACurrentMediaTime())
    }

    func next() async -> Double {
        await withCheckedContinuation { waiter = $0 }
    }

    func stop() { link?.invalidate() }
}

@MainActor private func findTable(in root: NSView) -> NSTableView? {
    if let table = root as? NSTableView { return table }
    for child in root.subviews {
        if let found = findTable(in: child) { return found }
    }
    return nil
}

/// 取当前驻留量而非把进程历史峰值冒充静置内存。
private func residentMiB() -> Double {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
    let status = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    return status == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : -1
}

private func cpuSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
        + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
}

/// 页尾触发走实际的分页门控。深页另作预装测量，避免 50,000 行的准备时间混在滚动里。
@main @MainActor final class Run: NSObject, NSApplicationDelegate {
    let clock = FrameClock()
    let tracer = OSSignposter(subsystem: "local.starcat.perf02", category: "List")
    let model: LabModel
    let mode: String
    private var window: NSWindow!
    private var table: NSTableView!
    private var results: [String: Any] = [:]
    private var peak = 0.0
    private var started = 0.0

    static func main() throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 5, let renderer = Renderer(rawValue: arguments[1]),
              let size = Int(arguments[2]), size >= 2000 else {
            print("StarcatListLab S|A|B|P|L count lengths.txt preview|verify|bench|trace|idle|fixed|regular|previewDeep|pixel|hot|layout")
            return
        }
        let app = NSApplication.shared
        let model = LabModel(renderer: renderer, all: try Fixture.cards(count: size, profile: arguments[3]))
        if ["fixed", "trace", "regular", "previewDeep", "idle", "hot", "layout"].contains(arguments[4]) { model.loaded = size }
        if arguments[4] == "previewSelected" { model.selected = model.source[1].id }
        let runner = Run(model: model, mode: arguments[4])
        app.setActivationPolicy(.accessory)
        app.delegate = runner
        withExtendedLifetime(runner) { app.run() }
    }

    init(model: LabModel, mode: String) {
        self.model = model
        self.mode = mode
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        for image in Fixture.images { _ = image.tiffRepresentation }
        started = CACurrentMediaTime()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 736),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Starcat PERF-02 · \(model.renderer.rawValue) · \(model.all.count)"
        window.isReleasedWhenClosed = false
        let content: AnyView
        if model.renderer.usesList {
            content = AnyView(ReferenceList(model: model))
        } else if model.renderer == .production {
            content = AnyView(ProductionList(model: model, isInteractive: mode.hasPrefix("preview")))
        } else {
            content = AnyView(CandidateList(model: model))
        }
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(NSSize(width: 440, height: 736))
        window.center()
        window.orderFrontRegardless()
        if usesDisplayClock { clock.connect(window) }
        Task { await self.run() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func sampleMemory() { peak = max(peak, residentMiB()) }

    /// 找到真实滚动容器和可见单元格后才登记首批就绪，避免将空宿主算作首屏。
    private func waitForTable() async -> Bool {
        for _ in 0..<120 {
            _ = await nextStep()
            if let root = window.contentView, let current = findTable(in: root),
               current.numberOfRows > 0, current.rows(in: current.visibleRect).length > 0 {
                table = current
                return true
            }
        }
        return false
    }

    private func run() async {
        guard await waitForTable() else {
            print("No visible table")
            exit(2)
        }
        results = [
            "renderer": model.renderer.rawValue, "count": model.all.count, "mode": mode,
            "ready_ms": (CACurrentMediaTime() - started) * 1000,
            "hz": window.screen?.maximumFramesPerSecond ?? 0, "scale": window.backingScaleFactor,
            "width": table.bounds.width, "table": NSStringFromClass(type(of: table)),
            "visible": table.rows(in: table.visibleRect).length,
            "heights": (0..<8).map { table.rect(ofRow: $0).height },
            "reduced": NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        ]
        if mode == "verify" {
            await verifyProductionLayout()
            writeJSON()
            NSApplication.shared.terminate(nil)
            return
        }
        if mode.hasPrefix("preview") {
            writeJSON()
            clock.stop()
            return
        }
        try? await Task.sleep(for: .milliseconds(850))
        sampleMemory()
        if mode == "pixel" || mode == "hot" || mode == "layout" {
            await pixelReplay()
            clock.stop()
            writeJSON()
            NSApplication.shared.terminate(nil)
            return
        }
        if mode == "bench" {
            var switches: [Double] = []
            for _ in 0..<10 {
                let start = await clock.next()
                model.toggle()
                guard await waitForTable() else { exit(3) }
                switches.append((CACurrentMediaTime() - start) * 1000)
                try? await Task.sleep(for: .milliseconds(210))
            }
            results["switch_ms"] = switches
            await selections(label: "top")
        }
        model.appends = 0
        let fixed = mode != "bench"
        if fixed, model.loaded > 2000 {
            move(to: model.loaded - 2000)
            try? await Task.sleep(for: .milliseconds(500))
        }
        if mode == "trace" || mode == "regular" || mode == "idle" {
            await steadyScroll()
            move(to: model.loaded - 2000)
            try? await Task.sleep(for: .milliseconds(400))
        }
        await scroll(label: fixed ? "fixed" : "paged", offset: fixed ? model.loaded - 2000 : 0)
        results["appends"] = model.appends
        results["loaded"] = model.loaded
        if !fixed, model.all.count > 2000 {
            model.loaded = model.all.count
            for _ in 0..<120 {
                _ = await clock.next()
                if table.numberOfRows == model.loaded { break }
            }
            guard table.numberOfRows == model.loaded else { exit(4) }
            move(to: model.loaded - 2000)
            try? await Task.sleep(for: .milliseconds(500))
            await scroll(label: "deep", offset: model.loaded - 2000)
        }
        await selections(label: "bottom")
        let changeCPU = cpuSeconds()
        var changes: [Double] = []
        for revision in 1...20 {
            let start = await clock.next()
            model.update = revision
            let end = await clock.next()
            changes.append((end - start) * 1000)
        }
        results["update_cpu"] = cpuSeconds() - changeCPU
        results["update_ms"] = changes
        sampleMemory()
        results["peak_sample_mib"] = peak
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        results["max_rss_mib"] = Double(usage.ru_maxrss) / 1_048_576
        results["onscreen"] = window.occlusionState.contains(.visible)
        clock.stop()
        if mode == "idle" {
            try? await Task.sleep(for: .seconds(1))
            let start = cpuSeconds()
            try? await Task.sleep(for: .seconds(30))
            results["idle_cpu"] = cpuSeconds() - start
            results["idle_mib"] = residentMiB()
        }
        writeJSON()
        NSApplication.shared.terminate(nil)
    }

    /// 直接核对测试窗口的原生组件。就绪等待用于 Auto Layout，同显示器帧率采样独立。
    private func verifyProductionLayout() async {
        guard model.renderer == .production, let scroll = table.enclosingScrollView else { return }
        func settle() async {
            for _ in 0..<5 {
                try? await Task.sleep(for: .milliseconds(25))
                window.contentView?.layoutSubtreeIfNeeded()
            }
        }
        await settle()
        let heights = (0..<8).map { table.rect(ofRow: $0).height }
        let initialCount = table.numberOfRows
        window.setContentSize(NSSize(width: 270, height: 736))
        await settle()
        let narrowHeights = (0..<8).map { table.rect(ofRow: $0).height }
        window.setContentSize(NSSize(width: 440, height: 736))
        await settle()
        move(to: initialCount - 1)
        await settle()
        let appended = model.loaded > initialCount && table.numberOfRows == model.loaded

        move(to: 32)
        await settle()
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: table.rect(ofRow: 32).minY + 17))
        scroll.reflectScrolledClipView(clip)
        await settle()
        let before = table.rect(ofRow: 32).minY - scroll.documentVisibleRect.minY
        model.toggle()
        await settle()
        let switched = table.numberOfRows == model.loaded && model.source.first?.language == "Swift"
        model.toggle()
        await settle()
        let after = table.rect(ofRow: 32).minY - scroll.documentVisibleRect.minY
        let restored = abs(before + 17) <= 1 && abs(before - after) <= 1

        let focused = 33
        table.selectRowIndexes(IndexSet(integer: focused), byExtendingSelection: false)
        if let key = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
        ) {
            table.keyDown(with: key)
        }
        await settle()
        let keyboardActivated = model.selected == model.source[focused].id
        let chrome = table.subviews.first { String(describing: type(of: $0)) == "RepoCardTableSelection" }
        let firstChromePosition = chrome?.frame.minY
        model.selected = model.source[focused + 1].id
        try? await Task.sleep(for: .milliseconds(40))
        let slides = chrome?.frame.minY != firstChromePosition && chrome?.layer?.animation(forKey: "position") != nil
        model.selected = model.source[focused].id
        try? await Task.sleep(for: .milliseconds(40))
        let redirects = chrome?.frame.minY == firstChromePosition && chrome?.layer?.animation(forKey: "position") != nil
        results["verified_heights"] = heights
        results["narrow_heights"] = narrowHeights
        results["offset_before"] = before
        results["offset_after"] = after
        results["checks"] = [
            "variableHeight": Set(heights).count > 1,
            "narrowColumnRemeasured": heights != narrowHeights,
            "viewportAppend": appended,
            "filterSwitch": switched,
            "restoredPartialRow": restored,
            "keyboardActivatesCurrentRow": keyboardActivated,
            "selectionSlides": slides,
            "selectionRedirects": redirects
        ]
    }

    /// 仅在实验进程内沿同一批行回放。实际滚轮与点选另用 CuaDriver 交叉检查。
    private func move(to index: Int) {
        guard index < table.numberOfRows, let scroll = table.enclosingScrollView else { return }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: table.rect(ofRow: index).minY))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// 锁屏时只回放布局、进程 CPU 和 RSS。定时器驱动的间隔不能用作显示器帧率或卡顿证据。
    private var usesDisplayClock: Bool { mode != "verify" && mode != "layout" && !mode.hasPrefix("preview") }

    private func nextStep() async -> Double {
        if usesDisplayClock { return await clock.next() }
        let delay: Duration = mode == "layout" ? .milliseconds(8) : .milliseconds(25)
        try? await Task.sleep(for: delay)
        window.contentView?.layoutSubtreeIfNeeded()
        return CACurrentMediaTime()
    }

    /// pixel 从 48 行开始，hot 和 layout 预装完整行。单独记录位移与遮挡以检验实际工作量。
    private func pixelReplay() async {
        guard let scroll = table.enclosingScrollView else { exit(6) }
        let clip = scroll.contentView
        let origin = clip.bounds.origin.y
        let initialCount = model.loaded
        let cpu = cpuSeconds()
        var times: [Double] = []
        var errors: [Double] = []
        var occluded = 0
        var last = await nextStep()
        let signpost = tracer.beginInterval("Pixel")
        for index in 1...230 {
            let distance = index <= 190 ? index : 380 - index
            let point = origin + CGFloat(distance * 240)
            clip.scroll(to: NSPoint(x: 0, y: point))
            scroll.reflectScrolledClipView(clip)
            let now = await nextStep()
            times.append((now - last) * 1000)
            last = now
            errors.append(abs(clip.bounds.origin.y - point))
            if !window.occlusionState.contains(.visible) { occluded += 1 }
        }
        _ = await nextStep()
        tracer.endInterval("Pixel", signpost)
        results["pixel_cpu"] = cpuSeconds() - cpu
        results["pixel_ms"] = times
        results["pixel_errors"] = errors
        results["pixel_last"] = clip.bounds.origin.y - origin
        results["occluded"] = occluded
        results["initial"] = initialCount
        results["appends"] = model.appends
        results["loaded"] = model.loaded
        results["onscreen"] = window.occlusionState.contains(.visible)
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        results["max_rss_mib"] = Double(usage.ru_maxrss) / 1_048_576
    }

    /// 只使用滚动视图的公开接口，以固定像素增量回放，不用表格逐行测高驱动日常负载。
    private func steadyScroll() async {
        guard let scroll = table.enclosingScrollView else { exit(6) }
        let clip = scroll.contentView
        let origin = clip.bounds.origin.y
        let cpu = cpuSeconds()
        var times: [Double] = []
        let initial = table.rows(in: table.visibleRect).location
        var last = await clock.next()
        let signpost = tracer.beginInterval("Steady")
        for index in 1...180 {
            let distance = index <= 135 ? index : 270 - index
            clip.scroll(to: NSPoint(x: 0, y: origin + CGFloat(distance * 40)))
            scroll.reflectScrolledClipView(clip)
            let now = await clock.next()
            times.append((now - last) * 1000)
            last = now
        }
        _ = await clock.next()
        tracer.endInterval("Steady", signpost)
        results["steady_cpu"] = cpuSeconds() - cpu
        results["steady_ms"] = times
        results["steady_rows"] = table.rows(in: table.visibleRect).location - initial
        results["steady_pixels"] = clip.bounds.origin.y - origin
        try? await Task.sleep(for: .milliseconds(250))
    }

    private func scroll(label: String, offset: Int) async {
        let slow = mode == "regular"
        let path = slow ? Array(1...190) + Array((150..<190).reversed())
            : Array(stride(from: 10, through: 1900, by: 10)) + Array(stride(from: 1890, through: 1500, by: -10))
        var intervals: [Double] = []
        var waits = 0
        var errors: [Int] = []
        var previous = await clock.next()
        let cpu = cpuSeconds()
        let signpost = tracer.beginInterval("Scroll")
        for step in path {
            let row = offset + step
            while row >= table.numberOfRows {
                waits += 1
                if waits > 240 { print("Paging stalled at \(row), loaded \(model.loaded)"); exit(5) }
                _ = await clock.next()
            }
            move(to: row)
            let now = await clock.next()
            intervals.append((now - previous) * 1000)
            previous = now
            let visible = table.rows(in: table.visibleRect)
            errors.append(abs(visible.location - row))
            if step.isMultiple(of: 100) { sampleMemory() }
        }
        // 末帧的绘制可能在最后一个回调后提交。让它完成，下一段选择不计入滚动区间。
        _ = await clock.next()
        tracer.endInterval("Scroll", signpost)
        results[label + "_cpu"] = cpuSeconds() - cpu
        results[label + "_ms"] = intervals
        results[label + "_waits"] = waits
        results[label + "_errors"] = errors
        results[label + "_last"] = table.rows(in: table.visibleRect).location
        try? await Task.sleep(for: .milliseconds(200))
    }

    /// 区分状态写入至本轮布局提交、至下一次显示回调。两者都不作为屏幕像素呈现时间。
    private func selections(label: String) async {
        let first = table.rows(in: table.visibleRect).location + 1
        var durations: [Double] = []
        var submit: [Double] = []
        let cpu = cpuSeconds()
        for step in 0..<20 {
            let start = await clock.next()
            model.selected = model.source[first + step % 3].id
            await Task.yield()
            window.contentView?.layoutSubtreeIfNeeded()
            submit.append((CACurrentMediaTime() - start) * 1000)
            let end = await clock.next()
            durations.append((end - start) * 1000)
            try? await Task.sleep(for: .milliseconds(45))
        }
        results[label + "_select_cpu"] = cpuSeconds() - cpu
        results[label + "_select_ms"] = durations
        results[label + "_submit_ms"] = submit
    }

    private func writeJSON() {
        let data = try! JSONSerialization.data(withJSONObject: results, options: [.sortedKeys])
        FileHandle.standardOutput.write(data + Data([10]))
    }
}
