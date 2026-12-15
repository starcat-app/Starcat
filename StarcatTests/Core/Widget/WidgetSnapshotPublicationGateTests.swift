//
//  WidgetSnapshotPublicationGateTests.swift
//  StarcatTests
//
//  Widget 异步发布门禁测试：覆盖账号切换与并发发布的失效规则。
//

import Testing
@testable import Starcat

@MainActor
@Suite("WidgetSnapshotPublicationGate")
struct WidgetSnapshotPublicationGateTests {
    @Test("账号准备期间阻止旧库发起新的 Widget 快照，切换结束后允许新账号发布")
    func accountChangeBlocksReadyPublication() throws {
        let gate = WidgetSnapshotPublicationGate()
        let old = try #require(gate.beginReady(userID: 1))

        gate.beginAccountChange()
        #expect(gate.beginReady(userID: 1) == nil)
        #expect(!gate.permits(old, currentUserID: 1))

        gate.finishAccountChange()
        let current = try #require(gate.beginReady(userID: 2))
        #expect(gate.permits(current, currentUserID: 2))
    }


    @Test("empty 发布立即使旧账号 ticket 失效")
    func invalidatesTicketOnAccountBoundary() throws {
        let gate = WidgetSnapshotPublicationGate()
        let oldTicket = try #require(gate.beginReady(userID: 1))

        gate.invalidate()

        #expect(!gate.permits(oldTicket, currentUserID: 1))
    }

    @Test("同账号并发发布只有最后开始的一次可保存")
    func onlyLatestReadyPublicationWins() throws {
        let gate = WidgetSnapshotPublicationGate()
        let first = try #require(gate.beginReady(userID: 1))
        let second = try #require(gate.beginReady(userID: 1))

        #expect(!gate.permits(first, currentUserID: 1))
        #expect(gate.permits(second, currentUserID: 1))
    }

    @Test("revision 相同但当前用户不同仍拒绝保存")
    func rejectsMismatchedUser() throws {
        let gate = WidgetSnapshotPublicationGate()
        let ticket = try #require(gate.beginReady(userID: 1))

        #expect(!gate.permits(ticket, currentUserID: 2))
        #expect(!gate.permits(ticket, currentUserID: nil))
    }

    @Test("匿名数据库不会生成 ready ticket 且会推进 revision")
    func rejectsAnonymousReadyPublication() throws {
        let gate = WidgetSnapshotPublicationGate()
        let oldTicket = try #require(gate.beginReady(userID: 1))

        #expect(gate.beginReady(userID: nil) == nil)
        #expect(!gate.permits(oldTicket, currentUserID: 1))
    }
}
