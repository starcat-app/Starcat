// PERF-02 独立目标的输入。所有行只用合成文字和进程内头像，不加载用户内容。
import AppKit
import SwiftUI

/// 用只读的长度样本循环构造相同的卡片，不让各组承担不同的请求或解码开销。
enum Fixture {
    static let languages = ["Swift", "Go", "Kotlin", "Rust", "Python", "TypeScript"]
    static let sentence = String(repeating: "A local workspace for reviewing changes and organizing project notes. ", count: 4)

    static func cards(count: Int, profile: String) throws -> [RepoCardViewData] {
        let lengths = try String(contentsOfFile: profile, encoding: .utf8).split(separator: "\n").map {
            Int($0) ?? 0
        }
        precondition(!lengths.isEmpty)
        return (0..<count).map { index in
            let length = min(lengths[index % lengths.count], 180)
            let owner = "team-\(index % 64)"
            let name = "workspace-\(index + 1)"
            return RepoCardViewData(
                ghRepoId: Int64(index + 1), fullName: "\(owner)/\(name)", owner: owner, repo: name,
                avatarURL: URL(string: "fixture://avatar/\(index % 64)"),
                description: length > 0 ? String(sentence.prefix(length)) : nil,
                language: languages[index % languages.count], starsCount: 125 + index * 13 % 28000,
                forksCount: 5 + index * 7 % 540, isArchived: false, isFork: false,
                isPrivate: false, isStarred: true, isInLibrary: false, badge: nil,
                weeklySources: [], weeklySourceLabel: nil, inlineMetadata: nil, footerMetadata: nil,
                readStatus: index.isMultiple(of: 3) ? .unread : .read, openSSFScore: nil, healthBadge: nil
            )
        }
    }

    /// 相同的预解码头像供三个渲染器使用，滚动阶段不访问磁盘或网络。
    @MainActor static let images = (0..<64).map { index in
        NSImage(size: NSSize(width: 40, height: 40), flipped: false) { rect in
            NSColor(calibratedHue: CGFloat(index * 17 % 64) / 64, saturation: 0.55, brightness: 0.82, alpha: 1).setFill()
            NSBezierPath(ovalIn: rect).fill()
            let label = String(index) as NSString
            let style: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 14), .foregroundColor: NSColor.white]
            let size = label.size(withAttributes: style)
            label.draw(at: CGPoint(x: 20 - size.width / 2, y: 20 - size.height / 2), withAttributes: style)
            return true
        }
    }
}

/// 隔离业务单例。未启用的周刊、评分等信号固定为空，禁止发起后台工作。
@MainActor @Observable final class AppDependencies {
    let starredRegistry = StarredRegistry()
}
struct StarredRegistry {
    func displayedStarsCount(base: Int, ghRepoId: Int64) -> Int { base }
}
struct RemoteAvatar: View {
    let urlString: String
    let size: CGFloat
    var body: some View {
        Image(nsImage: Fixture.images[Int(urlString.split(separator: "/").last ?? "0") ?? 0])
            .resizable().frame(width: size, height: size)
    }
}
enum LibraryState { case inLibrary }
enum RepoStatus { case read, unread, using }
enum LinuxDoBadgeSource { case verifiedMembership }
struct LinuxDoSourceBadge: View {
    let repoID: Int64
    let source: LinuxDoBadgeSource
    var body: some View { EmptyView() }
}
struct XProjectsRow: Equatable { let authorHandle: String }
struct XProjectsMark: View {
    let pointSize: CGFloat
    var body: some View { EmptyView() }
}
struct SemanticSearchHit: Equatable {
    let displayScore: Double
    let reason: String
}
struct ActivityCategory: Hashable, Sendable {
    var iconSource: BusinessIcon.Source { .system("star") }
    var iconColor: Color { .secondary }
}
struct WeeklySource: Hashable, Sendable {
    var presentation: Self { self }
    var assetName: String? { nil }
    var displayName: String { "" }
    var systemImage: String { "star" }
}
struct OpenSSFScoreBadgeData: Hashable, Sendable {
    let score: Double
    var formattedScore: String { String(score) }
}
struct RepoHealthBadgeData: Hashable, Sendable {}
struct RepoHealthBadge: View {
    let data: RepoHealthBadgeData
    var body: some View { EmptyView() }
}
extension String {
    static func l10n(_ key: String) -> String { key }
}
enum GettingStartedAnchorID { case selectRepo }
extension View {
    func gettingStartedAnchor(_ id: GettingStartedAnchorID) -> some View { self }
}
extension Color {
    static func fromHex6(_ value: UInt32) -> Color {
        Color(red: Double(value >> 16) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
    }
}
extension EnvironmentValues {
    @Entry var labReduceMotion = false
    var starcatReduceMotion: Bool { labReduceMotion || accessibilityReduceMotion }
}
