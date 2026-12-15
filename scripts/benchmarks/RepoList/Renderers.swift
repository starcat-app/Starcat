// PERF-02 列表渲染对照。三组读取相同的行、分页序列与选择，不启动业务 ViewModel。
import AppKit
import SwiftUI

enum Renderer: String {
    case swift = "S", hosted = "A", native = "B", production = "P", lightweight = "L"
    var usesList: Bool { self == .swift || self == .lightweight }
}

/// 只在查询切换时改变身份，分页时保留前缀，避免把整页替换算进滚动成本。
@MainActor @Observable final class LabModel {
    let renderer: Renderer
    let dependencies = AppDependencies()
    let positions = RepoCardScrollPositions()
    let all: [RepoCardViewData]
    let filtered: [RepoCardViewData]
    var isFiltered = false
    var loaded = ListPaginationPolicy.repoCardInitialCount
    var selected: Int64?
    var update = 0
    var query: String { isFiltered ? "Swift" : "All" }
    var source: [RepoCardViewData] { isFiltered ? filtered : all }
    var hasMore: Bool { loaded < source.count }
    var appends = 0

    init(renderer: Renderer, all: [RepoCardViewData]) {
        self.renderer = renderer
        self.all = all
        filtered = all.filter { $0.language == "Swift" }
    }

    func toggle() {
        selected = nil
        isFiltered.toggle()
        loaded = min(source.count, max(
            ListPaginationPolicy.repoCardInitialCount,
            positions.visibleLimit(for: query, scope: 0)
        ))
    }

    func append() {
        guard hasMore else { return }
        loaded = min(source.count, loaded + ListPaginationPolicy.repoCardAppendCount(afterLoadedCount: loaded))
        appends += 1
    }

    /// 更新同一批可见行的数值，避免将图片下载或数据库开销混入对照。
    func row(_ index: Int) -> RepoCardViewData {
        let card = source[index]
        guard update != 0 else { return card }
        return card.withStarsCount(card.starsCount + update)
    }
}

/// S 复用卡片、滚动探针和分页修饰器，省去依赖账号的菜单与预拉服务。
struct ReferenceList: View {
    let model: LabModel
    @Namespace private var selection

    private struct Entry: Identifiable {
        let index: Int
        let id: Int64
    }

    /// 选择和徽章只在实际的行内容读取。把这些读取放到 ForEach 闭包会连带整棵列表求值。
    private struct Row: View {
        let model: LabModel
        let entry: Entry
        let space: Namespace.ID

        var body: some View {
            UnifiedRepoRow(card: model.row(entry.index), isSelected: model.selected == entry.id, selectionNamespace: space)
        }
    }

    var body: some View {
        let entries = model.source.prefix(model.loaded).enumerated().map { Entry(index: $0.offset, id: $0.element.id) }
        let ids = entries.map(\.id)
        let list = List {
            ForEach(entries) { entry in
                let button = Button {
                    model.selected = entry.id
                } label: {
                    Row(model: model, entry: entry, space: selection)
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                LabRowWrapper(content: button, id: entry.id, index: entry.index, lightweight: model.renderer == .lightweight)
            }
        }
        ScrollViewReader { _ in
            if model.renderer == .lightweight {
                list
            } else {
                list.repoCardListViewport(query: model.query, ids: ids)
                    .automaticListPagination(
                        visibleItemCount: entries.count, loadedItemCount: entries.count, hasMore: model.hasMore,
                        isLoading: false, identity: model.query
                    ) {
                        let current = model.query
                        await Task.yield()
                        if model.query == current, model.loaded == entries.count { model.append() }
                    }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .alternatingRowBackgrounds()
        .environment(model.dependencies)
        .environment(\.repoCardScrollPositions, model.positions)
    }
}

/// L 仅作归因。保持固定单行结构和同一卡片，移除视口恢复与逐行分页，不具备交付能力。
private struct LabRowWrapper<Content: View>: View {
    let content: Content
    let id: Int64
    let index: Int
    let lightweight: Bool
    var body: some View {
        if lightweight {
            content.listRowReveal(index: index, snapshotID: 0)
        } else {
            content.repoCardListRow(id: id, index: index)
        }
    }
}

/// P 使用正式客户端的容器和卡片。交互模式提供独立的菜单、分类回访与多选观察点。
struct ProductionList: View {
    let model: LabModel
    let isInteractive: Bool
    @State private var multiple = false
    @State private var checked: Set<Int64> = []
    @State private var reduceMotion = false
    @State private var menuTarget: Int64?

    var body: some View {
        let rows = Array(model.source.prefix(model.loaded))
        VStack(spacing: 0) {
            if isInteractive {
                HStack {
                    Button("Switch category") { model.toggle() }
                    Toggle("Multiple", isOn: $multiple).toggleStyle(.checkbox)
                    Toggle("Reduce Motion", isOn: $reduceMotion).toggleStyle(.checkbox)
                    Spacer()
                    Text("Selected \(model.selected ?? 0) · Menu \(menuTarget ?? 0) · \(checked.count)")
                }
                .font(.caption)
                .padding(8)
            }
            RepoCardTable(
                rows: rows, id: \.id, query: model.query, rowsRevision: 0,
                selectedID: multiple ? nil : model.selected,
                selectionAccent: { RepoRowSelectionStyle.accent(for: $0.language) }
            ) { card in
                if multiple {
                    if !checked.insert(card.id).inserted { checked.remove(card.id) }
                } else {
                    model.selected = card.id
                }
            } content: { card, index in
                let row = UnifiedRepoRow(
                    card: model.row(index), isSelected: multiple ? checked.contains(card.id) : model.selected == card.id
                ).equatable()
                if isInteractive {
                    row.contextMenu { Button("Record target") { menuTarget = card.id } }
                } else {
                    row
                }
            }
            .automaticListPagination(
                visibleItemCount: rows.count, loadedItemCount: rows.count, hasMore: model.hasMore,
                isLoading: false, identity: model.query
            ) {
                let current = model.query
                await Task.yield()
                if model.query == current, model.loaded == rows.count { model.append() }
            }
        }
        .environment(model.dependencies)
        .environment(\.repoCardScrollPositions, model.positions)
        .environment(\.labReduceMotion, reduceMotion)
    }
}

/// A 和 B 的同一表格入口。保持相同的可见行回调、复用、选择和分页判断。
struct CandidateList: NSViewRepresentable {
    let model: LabModel

    func makeCoordinator() -> Coordinator { Coordinator(model) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = context.coordinator.table
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.refresh(query: model.query, count: model.loaded, selection: model.selected, update: model.update)
    }

    /// 行高缓存只包含正文长度档位，窗口变化后按新宽度重新计算。
    @MainActor final class Coordinator: NSObject, NSTableViewDelegate, NSTableViewDataSource {
        let table = NSTableView()
        let model: LabModel
        let gate = RepoCardPaginationGate()
        private let cellID = NSUserInterfaceItemIdentifier("candidate")
        private var count = 0
        private var query = ""
        private var selection: Int64?
        private var update = 0
        private var revealed: Set<Int> = []
        private let highlight = CALayer()

        init(_ model: LabModel) {
            self.model = model
            super.init()
            let column = NSTableColumn(identifier: cellID)
            column.resizingMask = .autoresizingMask
            table.addTableColumn(column)
            table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
            table.headerView = nil
            table.style = .plain
            table.backgroundColor = .clear
            table.usesAlternatingRowBackgroundColors = true
            table.selectionHighlightStyle = .none
            table.intercellSpacing = .zero
            table.delegate = self
            table.dataSource = self
            table.target = self
            table.action = #selector(selectRow)
            table.wantsLayer = true
            highlight.cornerRadius = 10
            highlight.borderWidth = 1
            highlight.zPosition = 10
            table.layer?.addSublayer(highlight)
            NotificationCenter.default.addObserver(
                self, selector: #selector(resized), name: NSTableView.columnDidResizeNotification, object: table
            )
        }

        @objc private func resized() {
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<count))
        }

        @objc private func selectRow() {
            if table.clickedRow >= 0 && table.clickedRow < count { model.selected = model.source[table.clickedRow].id }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { count }

        func refresh(query next: String, count nextCount: Int, selection nextSelection: Int64?, update revision: Int) {
            let previous = count
            count = nextCount
            if query != next || count < previous {
                query = next
                revealed.removeAll()
                table.reloadData()
                table.scrollRowToVisible(0)
            } else if count > previous {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    table.insertRows(at: IndexSet(integersIn: previous..<count), withAnimation: [])
                }
            }
            if update != revision {
                update = revision
                let visible = table.rows(in: table.visibleRect)
                for index in visible.location..<NSMaxRange(visible) {
                    if let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? CandidateCell {
                        cell.bind(model.row(index), model: model)
                    }
                }
            }
            if selection != nextSelection {
                moveHighlight(nextSelection)
                selection = nextSelection
            }
        }

        /// 共享图层在可见行间移动，文本不参与弹簧动画。
        private func moveHighlight(_ next: Int64?) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            guard let next else { highlight.isHidden = true; return }
            let index = model.isFiltered ? Int(next - 1) / Fixture.languages.count : Int(next - 1)
            guard (0..<count).contains(index) else { return }
            let start = highlight.presentation()?.position ?? highlight.position
            let accent = NSColor(LanguageColor.color(for: model.source[index].language ?? ""))
            highlight.backgroundColor = accent.withAlphaComponent(0.18).cgColor
            highlight.borderColor = accent.withAlphaComponent(0.42).cgColor
            highlight.isHidden = false
            highlight.frame = table.rect(ofRow: index).insetBy(dx: 16, dy: 3)
            if selection != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let spring = CASpringAnimation(keyPath: "position")
                spring.fromValue = NSValue(point: start)
                spring.toValue = NSValue(point: highlight.position)
                spring.stiffness = 342
                spring.damping = 30.3
                spring.duration = spring.settlingDuration
                highlight.add(spring, forKey: "selection")
            }
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            let text = model.source[row].description
            guard let text else { return 66 }
            let width = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width
            return width > max(1, tableView.bounds.width - 109) ? 100 : 85
        }

        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row index: Int) -> NSView? {
            let cell = (tableView.makeView(withIdentifier: cellID, owner: self) as? CandidateCell) ?? CandidateCell()
            cell.identifier = cellID
            cell.bind(model.row(index), model: model)
            if ListRowRevealMetrics.shouldAnimate(index: index), revealed.insert(index).inserted,
               !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                cell.reveal(index: index)
            }
            let page = RepoCardPaginationPage(
                identity: query, visibleItemCount: count, loadedItemCount: count, hasMore: model.hasMore
            )
            gate.update(page, isLoading: false)
            if gate.claim(page, appearingIndex: index) {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.model.query == page.identity, self.model.loaded == page.loadedItemCount else { return }
                    self.model.append()
                }
            }
            return cell
        }
    }
}
