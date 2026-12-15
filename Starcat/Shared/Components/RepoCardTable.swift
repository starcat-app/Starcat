import AppKit
import SwiftUI

/// 中栏的原生滚动与行复用。调用方继续提供卡片内容、稳定 ID、选择及业务动作。
struct RepoCardTable<Row, ID: Hashable & Sendable, Content: View>: View {
    let rows: [Row]
    let id: KeyPath<Row, ID>
    let query: String
    /// 提供时保证同 revision 内已有 ID 顺序不变。没有此契约的来源仍核对实际 ID。
    var rowsRevision: Int?
    var selectedID: ID?
    var temporaryLeadingID: ID?
    var scrollRequest: RepoCardTableScrollRequest<ID>?
    var scrollToTopRevision: Int?
    var spotlightID: ID?
    var animatesEntrance = true
    var pageIndex: (Row, Int) -> Int = { _, index in index }
    var isGroupRow: (Row) -> Bool = { _ in false }
    var canActivate: (Row) -> Bool = { _ in true }
    var selectionAccent: (Row) -> Color? = { _ in nil }
    var consumeScrollRequest: (RepoCardTableScrollRequest<ID>) -> Bool = { _ in true }
    var contextMenu: ((Row) -> AnyView)?
    let activate: (Row) -> Void
    @ViewBuilder let content: (Row, Int) -> Content

    @State private var presentation = RepoCardTablePresentation()

    var body: some View {
        RepoCardTableBridge(input: self, presentation: presentation)
            .overlay(alignment: .topLeading) {
                RepoCardTableSpotlight(presentation: presentation)
            }
    }
}

struct RepoCardTableScrollRequest<ID: Hashable & Sendable> {
    let id: ID
    let revision: UInt64
}

@MainActor @Observable
private final class RepoCardTablePresentation {
    var spotlight: CGRect?
}

/// 指引的 SwiftUI 锚点在宿主外生成，避免在滚动时因指引重建表格输入。
private struct RepoCardTableSpotlight: View {
    let presentation: RepoCardTablePresentation

    var body: some View {
        if let frame = presentation.spotlight {
            Color.clear
                .frame(width: frame.width, height: frame.height)
                .gettingStartedAnchor(.selectRepo)
                .offset(x: frame.minX, y: frame.minY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// NSHostingView 不继承外层 SwiftUI 树。每个已挂载卡片接收同一份列表环境和自己的稳定身份。
private struct RepoCardHostedRow<Content: View>: View {
    struct Identity: Hashable {
        let query: String
        let id: AnyHashable
    }

    let identity: Identity
    let environment: EnvironmentValues
    let viewport: RepoCardViewport
    let index: Int
    let animates: Bool
    let drawsSelection: Bool
    let isGroup: Bool
    let isActionable: Bool
    let activate: () -> Void
    let didMeasure: (CGFloat) -> Void
    let contextMenu: (() -> AnyView)?
    @ViewBuilder let content: () -> Content

    var body: some View {
        Group {
            if isGroup {
                content()
                    .accessibilityAddTraits(.isHeader)
            } else if let contextMenu {
                button.contextMenu(menuItems: contextMenu)
            } else {
                button
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: didMeasure)
        .repoCardRowReveal(index: index, query: identity.query, enabled: animates) {
            viewport.claimReveal(id: identity.id, query: identity.query)
        }
        .environment(\.starcatListInteractionSuppressed, viewport.interaction.isSuppressed)
        .environment(\.repoTableDrawsSelection, drawsSelection)
        .environment(\.self, environment)
        .id(identity)
    }

    private var button: some View {
        Button(action: activate, label: content)
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .disabled(!isActionable)
            .accessibilityAddTraits(drawsSelection ? .isSelected : [])
    }
}

private final class RepoCardTableCell<Content: View>: NSTableCellView {
    static var cardInsets: NSEdgeInsets { .init(top: 4, left: 16, bottom: 4, right: 16) }
    let host: NSHostingView<RepoCardHostedRow<Content>>

    init(root: RepoCardHostedRow<Content>) {
        host = NSHostingView(rootView: root)
        super.init(frame: .zero)
        identifier = .init("repo-card")
        host.sizingOptions = []
        host.clipsToBounds = true
        addSubview(host)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let insets = Self.cardInsets
        let contentFrame = bounds.insetBy(dx: insets.left, dy: insets.top)
        if host.frame != contentFrame { host.frame = contentFrame }
    }
}

/// 直接查询 AppKit 的可见行范围，避免每张卡片注册一个滚动观察者。
private struct RepoCardTableBridge<Row, ID: Hashable & Sendable, Content: View>: NSViewRepresentable {
    let input: RepoCardTable<Row, ID, Content>
    let presentation: RepoCardTablePresentation

    func makeCoordinator() -> Coordinator { Coordinator(table: RepoCardNativeTable()) }

    func makeNSView(context: Context) -> RepoCardNativeScrollView {
        let coordinator = context.coordinator
        let scroll = RepoCardNativeScrollView()
        scroll.documentView = coordinator.table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = .init(top: 8, left: 0, bottom: 8, right: 0)
        scroll.geometryChanged = { [weak coordinator] in coordinator?.scheduleLayout() }
        scroll.activityChanged = { [weak coordinator] active in
            coordinator?.viewport.updateInteraction(isActive: active)
        }
        scroll.observeGeometry(of: coordinator.table)
        coordinator.scroll = scroll
        return scroll
    }

    func updateNSView(_ scroll: RepoCardNativeScrollView, context: Context) {
        context.coordinator.update(input, environment: context.environment, presentation: presentation)
    }

    static func dismantleNSView(_ scroll: RepoCardNativeScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let table: RepoCardNativeTable
        let viewport = RepoCardViewport()
        weak var scroll: RepoCardNativeScrollView?
        private let selection = RepoCardTableSelection()
        private var input: RepoCardTable<Row, ID, Content>?
        private var environment = EnvironmentValues()
        private weak var presentation: RepoCardTablePresentation?
        private var indices: [AnyHashable: Int] = [:]
        private var heights: [AnyHashable: CGFloat] = [:]
        private var measuredHeights: [AnyHashable: CGFloat] = [:]
        private var layoutScheduled = false
        private var playsSelectionSpring = false
        private var lastTopRevision: Int?
        private var scrollToTop = false

        init(table: RepoCardNativeTable) {
            self.table = table
            super.init()
            let column = NSTableColumn(identifier: .init("card"))
            column.resizingMask = [.autoresizingMask]
            table.addTableColumn(column)
            table.style = .plain
            table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
            table.autoresizingMask = .width
            table.headerView = nil
            table.backgroundColor = .clear
            table.selectionHighlightStyle = .none
            table.allowsEmptySelection = true
            table.intercellSpacing = .zero
            table.rowHeight = 86
            table.delegate = self
            table.dataSource = self
            table.addSubview(selection, positioned: .below, relativeTo: nil)
            table.activateFocusedRow = { [weak self] index in self?.activate(index) }
        }

        /// 尾部追加只插新行。结构未变时只更新已实例化的托管视图。
        func update(
            _ next: RepoCardTable<Row, ID, Content>, environment: EnvironmentValues,
            presentation: RepoCardTablePresentation
        ) {
            let previous = input
            if lastTopRevision != nil, next.scrollToTopRevision != lastTopRevision {
                scrollToTop = true
            }
            lastTopRevision = next.scrollToTopRevision
            let query = "\(environment.repoCardScrollScope):\(next.query)"
            let sameQuery = viewport.snapshot?.query == query
            let update = updateIdentity(next, previous: previous, query: query, environment: environment)
            guard let ids = viewport.snapshot?.ids else { return }
            input = next
            self.environment = environment
            self.presentation = presentation
            scroll?.refresh = environment.refresh
            switch environment.layoutDirection {
            case .rightToLeft: table.userInterfaceLayoutDirection = .rightToLeft
            case .leftToRight: table.userInterfaceLayoutDirection = .leftToRight
            @unknown default: break
            }
            if viewport.entrance == .restoring { scroll?.alphaValue = 0 }

            switch update {
            case .replace:
                indices.removeAll(keepingCapacity: true)
                indexRows(ids, from: 0)
                measuredHeights.removeAll(keepingCapacity: true)
                if sameQuery {
                    heights = heights.filter { indices[$0.key] != nil }
                } else {
                    heights.removeAll(keepingCapacity: true)
                }
                selection.hide()
                table.reloadData()
            case .append(let start):
                indexRows(ids, from: start)
                table.insertRows(at: IndexSet(integersIn: start..<ids.count), withAnimation: [])
                updateMountedRows()
            case .unchanged:
                updateMountedRows()
            }
            if update == .replace || previous?.selectedID != next.selectedID {
                playsSelectionSpring = sameQuery && update != .replace && !environment.starcatReduceMotion
                if let id = next.selectedID, let row = indices[AnyHashable(id)] {
                    table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                } else {
                    table.deselectAll(nil)
                }
            }
            scheduleLayout()
        }

        private func updateIdentity(
            _ next: RepoCardTable<Row, ID, Content>,
            previous: RepoCardTable<Row, ID, Content>?,
            query: String,
            environment: EnvironmentValues
        ) -> RepoCardViewport.Snapshot.Update {
            let pin = next.temporaryLeadingID.map(AnyHashable.init)
            let positions = environment.repoCardScrollPositions
            let explicitScroll = next.scrollRequest != nil || scrollToTop
            let windowCount = environment.repoCardPaginationContext?.page.visibleItemCount ?? next.rows.count
            if let previous, previous.id == next.id,
               viewport.snapshot?.query == query, viewport.snapshot?.temporaryLeadingID == pin,
               let count = viewport.snapshot?.ids.count, count > 0, next.rows.count >= count,
               (next.rowsRevision != nil && next.rowsRevision == previous.rowsRevision ||
                    sharesRows(next.rows, with: previous.rows)) {
                let tail = next.rows.dropFirst(count).map { AnyHashable($0[keyPath: next.id]) }
                return viewport.updateStablePrefix(
                    tail: tail, positions: positions, prioritizesExplicitScroll: explicitScroll,
                    windowCount: windowCount, visibleAnchor: visibleAnchor
                )
            }

            let snapshot = RepoCardViewport.Snapshot(
                query: query, ids: next.rows.map { AnyHashable($0[keyPath: next.id]) }, temporaryLeadingID: pin
            )
            return viewport.update(
                snapshot, positions: positions, prioritizesExplicitScroll: explicitScroll, windowCount: windowCount
            ) {
                next.rows.indices.lazy.filter {
                    ListRowRevealMetrics.shouldAnimate(index: next.pageIndex(next.rows[$0], $0))
                }.prefix(ListRowRevealMetrics.animatedRowLimit).map { snapshot.ids[$0] }
            } visibleAnchor: {
                visibleAnchor()
            }
        }

        /// 两个 Array 同时借用相同的 COW 存储时无需重新提取 ID。地址只在借用期间比较。
        private func sharesRows(_ lhs: [Row], with rhs: [Row]) -> Bool {
            guard lhs.count == rhs.count else { return false }
            return lhs.withUnsafeBufferPointer { left in
                rhs.withUnsafeBufferPointer { right in left.baseAddress == right.baseAddress }
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { input?.rows.count ?? 0 }

        func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
            input.map { $0.isGroupRow($0.rows[row]) } ?? false
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            input.map { $0.canActivate($0.rows[row]) && !$0.isGroupRow($0.rows[row]) } ?? false
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard let ids = viewport.snapshot?.ids, ids.indices.contains(row) else { return tableView.rowHeight }
            return heights[ids[row]] ?? (self.tableView(tableView, isGroupRow: row) ? 28 : tableView.rowHeight)
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let identifier = NSUserInterfaceItemIdentifier("repo-card-row")
            let view = tableView.makeView(withIdentifier: identifier, owner: self) as? RepoCardNativeRow
                ?? RepoCardNativeRow(frame: .zero)
            view.identifier = identifier
            view.showsStripe = !row.isMultiple(of: 2) && !self.tableView(tableView, isGroupRow: row)
            return view
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let root = root(at: row) else { return nil }
            if let cell = tableView.makeView(withIdentifier: .init("repo-card"), owner: self) as? RepoCardTableCell<Content> {
                cell.host.rootView = root
                return cell
            }
            return RepoCardTableCell(root: root)
        }

        func detach() {
            if let anchor = visibleAnchor(), viewport.pending == nil { viewport.save(anchor) }
            viewport.interaction.cancel()
            input = nil
            scroll = nil
        }

        private func indexRows(_ ids: [AnyHashable], from start: Int) {
            for index in start..<ids.count { indices[ids[index]] = index }
        }

        private func root(at index: Int) -> RepoCardHostedRow<Content>? {
            guard let input, let snapshot = viewport.snapshot, input.rows.indices.contains(index) else { return nil }
            let row = input.rows[index]
            let id = row[keyPath: input.id]
            let stableID = AnyHashable(id)
            let query = snapshot.query
            let rowContent = input.content
            let menu = input.contextMenu.map { builder in { builder(row) } }
            return RepoCardHostedRow(
                identity: .init(query: query, id: stableID),
                environment: environment, viewport: viewport,
                index: input.pageIndex(row, index), animates: input.animatesEntrance,
                drawsSelection: input.selectedID == id, isGroup: input.isGroupRow(row), isActionable: input.canActivate(row),
                activate: { [weak self] in
                    guard let self, viewport.snapshot?.query == query, let current = indices[stableID] else { return }
                    activate(current)
                },
                didMeasure: { [weak self] height in self?.recordHeight(height, for: stableID, query: query) },
                contextMenu: menu
            ) {
                rowContent(row, index)
            }
        }

        /// SwiftUI 报告卡片在真实栏宽下的自然高度。测量只发生在已挂载的行，避免用估算高度截断两行描述。
        private func recordHeight(_ height: CGFloat, for id: AnyHashable, query: String) {
            guard height > 0, height.isFinite, viewport.snapshot?.query == query, indices[id] != nil else { return }
            let rowHeight = ceil(height) + 2 * RepoCardTableCell<Content>.cardInsets.top
            guard rowHeight != (measuredHeights[id] ?? heights[id]) else { return }
            measuredHeights[id] = rowHeight
            scheduleLayout()
        }

        private func applyMeasuredHeights() {
            guard !measuredHeights.isEmpty else { return }
            let candidate = viewport.pending == nil ? visibleAnchor()?.candidates.first : nil
            var changed = IndexSet()
            for (id, height) in measuredHeights {
                guard let index = indices[id], heights[id] != height else { continue }
                heights[id] = height
                changed.insert(index)
            }
            measuredHeights.removeAll(keepingCapacity: true)
            guard !changed.isEmpty else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                table.noteHeightOfRows(withIndexesChanged: changed)
            }
            if let candidate, let index = indices[candidate.id], let scroll {
                let delta = candidate.correction(
                    row: table.rect(ofRow: index), viewport: scroll.documentVisibleRect, isFlipped: true
                )
                if abs(delta) > 0.5 {
                    position(at: index, offset: candidate.offset, center: false, animated: false)
                }
            }
        }

        private func activate(_ index: Int) {
            guard let input, input.rows.indices.contains(index), tableView(table, shouldSelectRow: index) else { return }
            input.activate(input.rows[index])
        }

        private func updateMountedRows() {
            table.enumerateAvailableRowViews { _, index in
                guard let cell = self.table.view(atColumn: 0, row: index, makeIfNecessary: false) as? RepoCardTableCell<Content>,
                      let root = self.root(at: index) else { return }
                cell.host.rootView = root
            }
        }

        func scheduleLayout() {
            guard !layoutScheduled else { return }
            layoutScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                layoutScheduled = false
                synchronizeViewport()
            }
        }

        private func synchronizeViewport() {
            guard let scroll, scroll.window != nil, !scroll.contentView.bounds.isEmpty,
                  let input, let snapshot = viewport.snapshot else { return }
            applyMeasuredHeights()
            if let request = input.scrollRequest, let index = indices[AnyHashable(request.id)],
               input.consumeScrollRequest(request) {
                scrollToTop = false
                position(at: index, offset: 0, center: true, animated: !environment.starcatReduceMotion)
            } else if scrollToTop, !input.rows.isEmpty {
                scrollToTop = false
                position(at: 0, offset: 0, center: false, animated: !environment.starcatReduceMotion)
            } else if let pending = viewport.pending {
                if let index = indices[pending.candidate.id],
                   !pending.isAppendStabilization || visibleRows().contains(index) {
                    position(at: index, offset: pending.candidate.offset, center: false, animated: false)
                }
                viewport.didPosition(query: snapshot.query)
            }
            if scroll.alphaValue == 0 {
                let fades = viewport.entrance == .restored && !environment.starcatReduceMotion
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = fades ? 0.12 : 0
                    scroll.animator().alphaValue = 1
                }
            }
            let visible = visibleRows()
            if let anchor = visibleAnchor(in: visible) { viewport.save(anchor) }
            updateChrome(visible: visible, input: input)
            prefetch(visible: visible, input: input, scroll: scroll)
        }

        /// AppKit 先按估算高度定位到离屏行。目标挂载并量测后，再校正一次行内偏移。
        private func position(at index: Int, offset: CGFloat, center: Bool, animated: Bool) {
            guard let scroll else { return }
            let clip = scroll.contentView
            func target() -> CGPoint {
                let row = table.rect(ofRow: index)
                let topInset = index == 0 && offset == 0 ? scroll.contentInsets.top : 0
                let y = center ? row.midY - clip.bounds.height / 2 : row.minY - offset - topInset
                return RepoCardScrollAnchor.constrainedRestorationOrigin(CGPoint(x: clip.bounds.minX, y: y), in: clip)
            }
            scroll.layoutSubtreeIfNeeded()
            if animated {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.2
                    context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    clip.animator().setBoundsOrigin(target())
                }
            } else {
                for _ in 0..<2 {
                    let origin = target()
                    guard abs(origin.y - clip.bounds.minY) > 0.5 else { break }
                    clip.scroll(to: origin)
                    scroll.reflectScrolledClipView(clip)
                    table.layoutSubtreeIfNeeded()
                }
            }
        }

        private func visibleRows() -> Range<Int> {
            guard let scroll, table.numberOfRows > 0 else { return 0..<0 }
            let range = table.rows(in: scroll.documentVisibleRect)
            guard range.location != NSNotFound, range.length > 0 else { return 0..<0 }
            return range.location..<min(NSMaxRange(range), table.numberOfRows)
        }

        private func visibleAnchor() -> RepoCardScrollAnchor? {
            visibleAnchor(in: visibleRows())
        }

        private func visibleAnchor(in rows: Range<Int>) -> RepoCardScrollAnchor? {
            guard let scroll, scroll.window != nil, let snapshot = viewport.snapshot else { return nil }
            let bounds = scroll.documentVisibleRect
            let candidates = rows.compactMap { index -> RepoCardScrollAnchor.Candidate? in
                guard snapshot.ids.indices.contains(index), !tableView(table, isGroupRow: index) else { return nil }
                return .init(id: snapshot.ids[index], offset: RepoCardScrollAnchor.Candidate.offset(
                    row: table.rect(ofRow: index), viewport: bounds, isFlipped: true
                ))
            }
            return candidates.isEmpty ? nil : .init(candidates: candidates)
        }

        private func prefetch(visible: Range<Int>, input: RepoCardTable<Row, ID, Content>, scroll: NSScrollView) {
            guard let pagination = environment.repoCardPaginationContext, pagination.page.hasMore, !pagination.isLoading else { return }
            for index in visible.reversed() {
                let pageIndex = input.pageIndex(input.rows[index], index)
                guard pageIndex >= 0 else { continue }
                pagination.requestFromViewport(
                    appearingIndex: pageIndex, offset: scroll.documentVisibleRect.minY,
                    documentHeight: table.bounds.height, viewportHeight: scroll.documentVisibleRect.height
                )
                return
            }
        }

        private func cardFrame(at index: Int) -> CGRect {
            let insets = RepoCardTableCell<Content>.cardInsets
            return table.rect(ofRow: index).insetBy(dx: insets.left, dy: insets.top)
        }

        private func updateChrome(visible: Range<Int>, input: RepoCardTable<Row, ID, Content>) {
            if let id = input.selectedID, let index = indices[AnyHashable(id)], visible.contains(index) {
                let accent = input.selectionAccent(input.rows[index]).map(NSColor.init) ?? .controlAccentColor
                selection.show(
                    in: cardFrame(at: index), accent: accent, appearance: table.effectiveAppearance,
                    rightToLeft: environment.layoutDirection == .rightToLeft, animated: playsSelectionSpring
                )
            } else {
                selection.hide()
            }
            playsSelectionSpring = false
            var spotlight: CGRect?
            if let scroll, let id = input.spotlightID, let index = indices[AnyHashable(id)], visible.contains(index) {
                let row = cardFrame(at: index).intersection(scroll.documentVisibleRect)
                if !row.isEmpty {
                    spotlight = row.offsetBy(dx: -scroll.documentVisibleRect.minX, dy: -scroll.documentVisibleRect.minY)
                }
            }
            if presentation?.spotlight != spotlight { presentation?.spotlight = spotlight }
        }
    }
}

private final class RepoCardNativeTable: NSTableView {
    var activateFocusedRow: ((Int) -> Void)?

    // 文档高达数万点。底色由可见小行绘制，避免文档图层在滚动时栅格化整个表格。
    override func drawBackground(inClipRect clipRect: NSRect) {}

    override func keyDown(with event: NSEvent) {
        if selectedRow >= 0, event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
           ["\r", "\u{3}", " "].contains(event.charactersIgnoringModifiers) {
            activateFocusedRow?(selectedRow)
            return
        }
        super.keyDown(with: event)
    }
}

private final class RepoCardNativeRow: NSTableRowView {
    var showsStripe = false {
        didSet {
            if oldValue != showsStripe { needsDisplay = true }
        }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        guard showsStripe else { return }
        NSColor.labelColor.withAlphaComponent(0.05).setFill()
        let stripe = bounds.insetBy(dx: 10, dy: 1)
        NSBezierPath(roundedRect: stripe, xRadius: 8, yRadius: 8).fill()
    }
}

/// 一个观察点同时覆盖手势、惯性滚动、滚动条拖动和视口宽度变化。
private final class RepoCardNativeScrollView: NSScrollView {
    var geometryChanged: (() -> Void)?
    var activityChanged: ((Bool) -> Void)?
    var refresh: RefreshAction?
    private var pullDistance: CGFloat = 0
    private var refreshTask: Task<Void, Never>?
    private var inLiveScroll = false

    func observeGeometry(of table: NSTableView) {
        contentView.postsBoundsChangedNotifications = true
        table.postsFrameChangedNotifications = true
        let notifications = NotificationCenter.default
        notifications.addObserver(self, selector: #selector(geometryDidChange), name: NSView.boundsDidChangeNotification, object: contentView)
        notifications.addObserver(self, selector: #selector(geometryDidChange), name: NSView.frameDidChangeNotification, object: table)
        notifications.addObserver(self, selector: #selector(liveScrollStarted), name: NSScrollView.willStartLiveScrollNotification, object: self)
        notifications.addObserver(self, selector: #selector(liveScrollEnded), name: NSScrollView.didEndLiveScrollNotification, object: self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        geometryChanged?()
        if window == nil { refreshTask?.cancel() }
    }

    override func scrollWheel(with event: NSEvent) {
        activityChanged?(true)
        defer { if !inLiveScroll { activityChanged?(false) } }
        if event.phase == .began { pullDistance = 0 }
        if refresh != nil, event.hasPreciseScrollingDeltas, event.phase.intersection([.began, .changed]) != [],
           documentVisibleRect.minY <= 1 {
            pullDistance = max(0, pullDistance + event.scrollingDeltaY)
        }
        super.scrollWheel(with: event)
        if event.phase == .ended, pullDistance >= 60, let refresh, refreshTask == nil {
            refreshTask = Task { [weak self] in
                await refresh()
                self?.refreshTask = nil
            }
        }
    }

    @objc private func geometryDidChange() { geometryChanged?() }

    @objc private func liveScrollStarted() {
        inLiveScroll = true
        activityChanged?(true)
    }

    @objc private func liveScrollEnded() {
        inLiveScroll = false
        activityChanged?(false)
    }
}

/// 只有一个选择背景在文档坐标中滑动。快速改选从图层当前显示位置接续弹簧。
private final class RepoCardTableSelection: NSView {
    private let tint = CALayer()
    private let bar = CALayer()
    private var accent: NSColor?
    private var drawnAppearance: NSAppearance?
    private var rightToLeft = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = RepoRowSelectionStyle.cornerRadius
        layer?.cornerCurve = .continuous
        tint.cornerRadius = RepoRowSelectionStyle.cornerRadius
        tint.cornerCurve = .continuous
        tint.borderWidth = 1
        bar.cornerRadius = 2
        layer?.addSublayer(tint)
        layer?.addSublayer(bar)
        isHidden = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func hide() {
        guard !isHidden else { return }
        isHidden = true
        layer?.removeAllAnimations()
        tint.removeAllAnimations()
        bar.removeAllAnimations()
    }

    func show(in rect: CGRect, accent: NSColor, appearance: NSAppearance, rightToLeft: Bool, animated: Bool) {
        guard let layer else { return }
        guard isHidden || frame != rect || self.accent != accent || drawnAppearance != appearance
            || self.rightToLeft != rightToLeft else { return }
        let shouldAnimate = animated && !isHidden
        let layers = [layer, tint, bar]
        let previous = layers.map { ($0.presentation()?.position ?? $0.position, $0.presentation()?.bounds ?? $0.bounds) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = rect
        isHidden = false
        tint.frame = bounds
        let barWidth = RepoRowSelectionStyle.barWidth
        let inset = RepoRowSelectionStyle.barInset
        bar.frame = CGRect(x: rightToLeft ? bounds.maxX - barWidth : 0, y: inset,
                           width: barWidth, height: max(0, bounds.height - 2 * inset))
        appearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(RepoRowSelectionStyle.baseOpacity).cgColor
            tint.backgroundColor = accent.withAlphaComponent(RepoRowSelectionStyle.fillOpacity).cgColor
            tint.borderColor = accent.withAlphaComponent(RepoRowSelectionStyle.strokeOpacity).cgColor
            bar.backgroundColor = accent.cgColor
        }
        CATransaction.commit()
        self.accent = accent
        drawnAppearance = appearance
        self.rightToLeft = rightToLeft
        for (layer, origin) in zip(layers, previous) {
            layer.removeAllAnimations()
            guard shouldAnimate else { continue }
            spring(layer, key: "position", from: origin.0, to: layer.position)
            spring(layer, key: "bounds", from: origin.1, to: layer.bounds)
        }
    }

    private func spring<Value: Equatable>(_ layer: CALayer, key: String, from: Value, to: Value) {
        guard from != to else { return }
        let animation = CASpringAnimation(keyPath: key)
        let frequency = 2 * Double.pi / RepoRowSelectionStyle.response
        animation.stiffness = frequency * frequency
        animation.damping = 2 * RepoRowSelectionStyle.damping * frequency
        animation.fromValue = from
        animation.toValue = to
        animation.duration = animation.settlingDuration
        layer.add(animation, forKey: key)
    }
}
