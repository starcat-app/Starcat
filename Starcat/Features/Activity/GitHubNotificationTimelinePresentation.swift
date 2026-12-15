//
//  GitHubNotificationTimelinePresentation.swift
//  Starcat
//
//  时间线每页的展示准备与日期分组。分页可复用已有分组，SwiftUI 只按需挂载行。
//

import Foundation
import Observation

/// 展示数据跨执行器传递。行、日期分组和搜索共用同一份解析结果。
final class GitHubNotificationTimelineDisplay: Identifiable, Sendable {
    let source: GitHubInboxTimelineRow
    let date: Date?
    let group: GitHubNotificationDayGroup
    let stamp: String
    let actorLogin: String
    let headline: String
    let chip: GitHubNotificationChip
    let fullName: String
    let repositoryAvatarURL: String?
    let snippet: String?
    let subjectType: String
    let subjectNumber: Int?
    let language: String?

    var id: String { source.id }
    var unread: Bool { source.unread }

    /// Formatter 只在一次准备任务中复用，避免逐行创建，也不在执行器之间共享可变 formatter。
    @concurrent
    static func prepare(
        _ rows: [GitHubInboxTimelineRow],
        locale: Locale,
        userLogin: String?,
        now: Date = .now,
        calendar: Calendar = .current
    ) async -> [GitHubNotificationTimelineDisplay] {
        guard !rows.isEmpty, !Task.isCancelled else { return [] }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let integral = ISO8601DateFormatter()
        integral.formatOptions = [.withInternetDateTime]
        let clock = GitHubNotificationMapper.timelineClockFormatter(locale: locale, timeZone: calendar.timeZone)

        var result: [GitHubNotificationTimelineDisplay] = []
        result.reserveCapacity(rows.count)
        for row in rows {
            guard !Task.isCancelled else { return [] }
            let raw = row.occurredAt
            let date = fractional.date(from: raw) ?? integral.date(from: raw)
            result.append(.init(
                source: row,
                date: date,
                group: GitHubNotificationMapper.dayGroup(for: date ?? now, now: now, calendar: calendar),
                stamp: date.map { clock.string(from: $0) } ?? "--:--",
                locale: locale,
                userLogin: userLogin
            ))
        }
        return result
    }

    private init(
        source: GitHubInboxTimelineRow,
        date: Date?,
        group: GitHubNotificationDayGroup,
        stamp: String,
        locale: Locale,
        userLogin: String?
    ) {
        self.source = source
        self.date = date
        self.group = group
        self.stamp = stamp
        repositoryAvatarURL = source.repositoryAvatarURL
        language = source.language

        switch source {
        case .notification(let record, _):
            let actor = GitHubNotificationMapper.eventActor(for: record)
            actorLogin = actor ?? record.actorLogin ?? ""
            headline = GitHubNotificationMapper.eventHeadline(for: record, actor: actor, locale: locale)
            chip = GitHubNotificationMapper.subjectChip(for: record)
            fullName = record.repositoryFullName
            snippet = GitHubNotificationMapper.listSnippet(record.excerpt)
            subjectType = record.subjectType
            subjectNumber = record.subjectNumber
        case .activity(let item):
            actorLogin = userLogin ?? item.ownerLogin ?? ""
            headline = GitHubNotificationMapper.userRepoActivityHeadline(kind: item.record.kind, locale: locale)
            chip = GitHubNotificationMapper.userRepoActivityChip(kind: item.record.kind)
            fullName = item.record.fullName
            snippet = item.snippet
            subjectType = ""
            subjectNumber = nil
        }
    }

    func matches(_ query: String) -> Bool {
        QuickSearchTextMatcher.matches(query, candidates: [actorLogin, headline, fullName, snippet, subjectType, language])
    }
}

/// 分组索引与事件 ID 独立于滚动视图的重建。常规续页只向命中的组追加条目。
@MainActor @Observable
final class GitHubNotificationTimelinePresentation {
    struct Row: Identifiable {
        let indexInSection: Int
        let display: GitHubNotificationTimelineDisplay

        var id: String { display.id }
    }

    struct Section: Identifiable {
        let id: GitHubNotificationDayGroup
        let firstRowIndex: Int
        let rows: [Row]
    }

    @ObservationIgnored private var rowsByID: [String: GitHubNotificationTimelineDisplay] = [:]
    private var groups: [GitHubNotificationDayGroup: [Row]] = [:]
    private var searchGroups: [GitHubNotificationDayGroup: [Row]] = [:]
    private var libraryStates: [Int64: LibraryState] = [:]
    private(set) var query = ""

    var loadedCount: Int { groups.values.reduce(0) { $0 + $1.count } }
    var visibleCount: Int { visibleGroups.values.reduce(0) { $0 + $1.count } }

    private var visibleGroups: [GitHubNotificationDayGroup: [Row]] {
        query.isEmpty ? groups : searchGroups
    }

    var sections: [Section] {
        let snapshot = visibleGroups
        var firstRowIndex = 0
        return GitHubNotificationDayGroup.allCases.compactMap { group in
            guard let rows = snapshot[group] else { return nil }
            let section = Section(id: group, firstRowIndex: firstRowIndex, rows: rows)
            firstRowIndex += rows.count
            return section
        }
    }

    func row(id: String) -> GitHubInboxTimelineRow? {
        rowsByID[id]?.source
    }

    /// 刷新时重建组内顺序，搜索词仍用于新快照的快速匹配。
    @discardableResult
    func replace(with page: [GitHubNotificationTimelineDisplay]) -> [GitHubInboxTimelineRow] {
        rowsByID.removeAll(keepingCapacity: true)
        groups.removeAll()
        searchGroups.removeAll()
        libraryStates.removeAll()
        return append(page)
    }

    /// 复用已加载 ID 索引去重。搜索已开启时也只匹配新页，旧组的相对顺序保持稳定。
    @discardableResult
    func append(_ page: [GitHubNotificationTimelineDisplay]) -> [GitHubInboxTimelineRow] {
        var appended: [GitHubInboxTimelineRow] = []
        let query = self.query
        for display in page where rowsByID[display.id] == nil {
            rowsByID[display.id] = display
            Self.append(display, to: &groups)
            if !query.isEmpty, display.matches(query) {
                Self.append(display, to: &searchGroups)
            }
            appended.append(display.source)
        }
        return appended
    }

    private static func append(
        _ display: GitHubNotificationTimelineDisplay,
        to groups: inout [GitHubNotificationDayGroup: [Row]]
    ) {
        let index = groups[display.group, default: []].count
        groups[display.group, default: []].append(Row(indexInSection: index, display: display))
    }

    /// 明确提交搜索词时才遍历已准备的字段。普通排序、选中和滚动读取已有分组。
    func setQuery(_ raw: String) {
        let query = QuickSearchTextMatcher.normalized(raw)
        guard self.query != query else { return }
        self.query = query
        var matches: [GitHubNotificationDayGroup: [Row]] = [:]
        if !query.isEmpty {
            for rows in groups.values {
                for row in rows where row.display.matches(query) {
                    Self.append(row.display, to: &matches)
                }
            }
        }
        searchGroups = matches
    }

    /// 入库变化只让相同仓库的账本徽章读到新状态，避免重排已浏览的时间线。
    func updateLibraryState(repoID: Int64, state: LibraryState) {
        libraryStates[repoID] = state
    }

    func libraryState(for row: GitHubInboxTimelineRow) -> LibraryState? {
        guard case .activity(let item) = row else { return nil }
        return libraryStates[item.record.repoId] ?? item.libraryState
    }
}
