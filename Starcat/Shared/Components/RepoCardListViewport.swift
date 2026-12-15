import AppKit
import SwiftUI

/// 一个中栏会话最近访问的查询和展开范围，数据库作用域由调用方纳入 identity。
@MainActor
final class RepoCardScrollPositions {
    private var anchors: [String: RepoCardScrollAnchor] = [:]
    private var windows = RepoCardPageWindows<String>()
    private var order: [String] = []

    func anchor(for query: String) -> RepoCardScrollAnchor? { anchors[query] }
    func visibleLimit(for query: String, scope: UInt64) -> Int { windows["\(scope):\(query)"] }

    func rememberWindow(_ count: Int, for query: String) {
        windows.remember(count, for: query)
    }

    func reset() {
        anchors.removeAll()
        order.removeAll()
        windows = RepoCardPageWindows()
    }

    func save(_ anchor: RepoCardScrollAnchor, for query: String) {
        if order.last != query {
            order.removeAll { $0 == query }
            order.append(query)
        }
        anchors[query] = anchor
        if order.count > 24 { anchors[order.removeFirst()] = nil }
    }
}

/// 偏移以视口顶边为原点，负值表示卡片已滚过一部分。被移除时优先找同屏幸存行。
struct RepoCardScrollAnchor {
    struct Candidate {
        let id: AnyHashable
        let offset: CGFloat

        func correction(row: CGRect, viewport: CGRect, isFlipped: Bool) -> CGFloat {
            let delta = Self.offset(row: row, viewport: viewport, isFlipped: isFlipped) - offset
            return isFlipped ? delta : -delta
        }

        static func offset(row: CGRect, viewport: CGRect, isFlipped: Bool) -> CGFloat {
            isFlipped ? row.minY - viewport.minY : viewport.maxY - row.maxY
        }
    }

    let candidates: [Candidate]

    /// 追加只锁定旧可见行。缺失时放弃补偿，避免把用户拉回已离屏的位置。
    func appendCandidate(in ids: Set<AnyHashable>) -> Candidate? {
        candidates.first { ids.contains($0.id) }
    }

    func surviving(
        in ids: Set<AnyHashable>,
        previousOrder: [AnyHashable] = [],
        excluding removedTemporaryID: AnyHashable? = nil
    ) -> Candidate? {
        func survives(_ id: AnyHashable) -> Bool { id != removedTemporaryID && ids.contains(id) }
        if let visible = candidates.first(where: { survives($0.id) }) { return visible }
        guard let first = candidates.first, let index = previousOrder.firstIndex(of: first.id) else { return nil }
        for distance in 1..<previousOrder.count {
            let next = index + distance
            if next < previousOrder.count, survives(previousOrder[next]) {
                return Candidate(id: previousOrder[next], offset: 0)
            }
            let prior = index - distance
            if prior >= 0, survives(previousOrder[prior]) {
                return Candidate(id: previousOrder[prior], offset: 0)
            }
        }
        return nil
    }

    @MainActor
    static func constrainedRestorationOrigin(_ origin: CGPoint, in clip: NSClipView) -> CGPoint {
        clip.constrainBoundsRect(CGRect(origin: origin, size: clip.bounds.size)).origin
    }
}

extension EnvironmentValues {
    @Entry var repoCardScrollPositions: RepoCardScrollPositions? = nil
    @Entry var repoCardScrollScope: UInt64 = 0
}

/// 区分新查询、回访和追加。表格只在提交结构差异前读取旧几何，滚动时按同一查询记位置。
@MainActor
final class RepoCardViewport {
    struct Snapshot: Equatable {
        enum Update: Equatable {
            case unchanged, append(from: Int), replace
        }

        let query: String
        var ids: [AnyHashable]
        let temporaryLeadingID: AnyHashable?

        func update(from previous: Self?) -> Update {
            guard let previous, previous.query == query, previous.temporaryLeadingID == temporaryLeadingID else {
                return .replace
            }
            if previous.ids.count == ids.count, previous.ids == ids { return .unchanged }
            if !previous.ids.isEmpty, ids.count > previous.ids.count, ids.starts(with: previous.ids) {
                return .append(from: previous.ids.count)
            }
            return .replace
        }
    }

    enum Entrance: Equatable {
        case ready, restoring, restored
    }

    struct PendingScroll {
        let candidate: RepoCardScrollAnchor.Candidate
        let isAppendStabilization: Bool
    }

    private(set) var snapshot: Snapshot?
    private(set) var entrance: Entrance = .ready
    private(set) var pending: PendingScroll?
    private var activeIDs: Set<AnyHashable> = []
    private var positions: RepoCardScrollPositions?
    private var lastAnchor: RepoCardScrollAnchor?
    private var revealIDs: Set<AnyHashable> = []
    let interaction = ListInteractionSuppressionController()

    /// 追加保留正在等待的回访锚点。撤下临时置顶时，恢复普通行的位置。
    @discardableResult
    func update(
        _ next: Snapshot,
        positions: RepoCardScrollPositions?,
        prioritizesExplicitScroll: Bool,
        windowCount: Int,
        firstCardIDs: () -> [AnyHashable],
        visibleAnchor: () -> RepoCardScrollAnchor?
    ) -> Snapshot.Update {
        self.positions = positions
        let previous = snapshot
        let change = next.update(from: previous)
        switch change {
        case .unchanged, .append:
            let start = previous?.ids.count ?? 0
            return updateStablePrefix(
                tail: next.ids[start...], positions: positions, prioritizesExplicitScroll: prioritizesExplicitScroll,
                windowCount: windowCount, visibleAnchor: visibleAnchor
            )
        case .replace:
            break
        }

        if pending == nil, let anchor = visibleAnchor() { save(anchor) }
        let sameQuery = previous?.query == next.query
        let saved = sameQuery ? lastAnchor : positions?.anchor(for: next.query)
        let previouslyVisible = lastAnchor?.candidates.map(\.id) ?? []
        snapshot = next
        positions?.rememberWindow(windowCount, for: next.query)
        activeIDs = Set(next.ids)
        let removedPin = sameQuery && previous?.temporaryLeadingID != next.temporaryLeadingID
            ? previous?.temporaryLeadingID : nil
        let candidate = saved?.surviving(
            in: activeIDs, previousOrder: sameQuery ? previous?.ids ?? [] : [], excluding: removedPin
        )
        let first = next.ids.first.map { RepoCardScrollAnchor.Candidate(id: $0, offset: 0) }
        pending = (candidate ?? first).map { PendingScroll(candidate: $0, isAppendStabilization: false) }
        if !sameQuery {
            entrance = saved != nil && pending != nil ? .restoring : .ready
            revealIDs = saved == nil ? Set(firstCardIDs()).subtracting(previouslyVisible) : []
            lastAnchor = saved
        }
        if prioritizesExplicitScroll { explicitScroll() }
        return change
    }

    /// 调用方已确认查询、置顶和旧前缀身份。选择只传空尾部，分页只追加新 ID。
    func updateStablePrefix(
        tail: some Collection<AnyHashable>,
        positions: RepoCardScrollPositions?,
        prioritizesExplicitScroll: Bool,
        windowCount: Int,
        visibleAnchor: () -> RepoCardScrollAnchor?
    ) -> Snapshot.Update {
        self.positions = positions
        guard !tail.isEmpty, let start = snapshot?.ids.count, let query = snapshot?.query else {
            if prioritizesExplicitScroll { explicitScroll() }
            return .unchanged
        }
        if pending == nil, let anchor = visibleAnchor() { save(anchor) }
        if entrance != .restoring {
            pending = lastAnchor?.appendCandidate(in: activeIDs).map {
                PendingScroll(candidate: $0, isAppendStabilization: true)
            }
        }
        snapshot?.ids.append(contentsOf: tail)
        activeIDs.formUnion(tail)
        positions?.rememberWindow(windowCount, for: query)
        if prioritizesExplicitScroll { explicitScroll() }
        return .append(from: start)
    }

    func didPosition(query: String) {
        guard snapshot?.query == query else { return }
        pending = nil
        if entrance == .restoring { entrance = .restored }
    }

    func claimReveal(id: AnyHashable, query: String) -> Bool {
        guard snapshot?.query == query, !interaction.isSuppressed else { return false }
        return revealIDs.remove(id) != nil
    }

    func updateInteraction(isActive: Bool) {
        interaction.update(isActive: isActive)
        if isActive { revealIDs.removeAll() }
    }

    func explicitScroll() {
        pending = nil
        revealIDs.removeAll()
        if entrance == .restoring { entrance = .ready }
    }

    func save(_ anchor: RepoCardScrollAnchor) {
        guard let snapshot, !anchor.candidates.isEmpty else { return }
        lastAnchor = anchor
        positions?.save(anchor, for: snapshot.query)
    }
}
