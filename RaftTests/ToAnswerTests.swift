import Foundation
import Testing
@testable import Raft

private let flagRoute = "POST feature-flags/evaluate"
private let listRoute = "GET actions/to-answer"

private func flag(_ on: Bool) -> FakeServer.Reply {
    .json(200, #"{"evaluations":[{"key":"to_answer_list","enabled":\#(on)}]}"#)
}

private let threadItem = #"{"messageId":"q-thread","kind":"question","conversation":{"id":"t1","type":"thread","name":"","parent":{"id":"c1","type":"channel","name":"general"},"parentMessageId":"m1"},"requester":{"type":"agent","id":"a1","name":"Luke"},"text":"Which one?","createdAt":"2026-11-03T10:00:00.000Z","expiresAt":null}"#
private let channelItem = #"{"messageId":"q-channel","kind":"question","conversation":{"id":"c2","type":"channel","name":"random","canonicalId":"joint-2"},"requester":{"type":"agent","id":"a1","name":"Luke"},"text":"Ship it?","createdAt":"2026-11-02T10:00:00.000Z"}"#
private let taskItemJSON = #"{"messageId":"q-task","kind":"confirm","conversation":{"id":"k1","type":"task","name":"","parent":{"id":"c1","type":"channel","name":"general"}},"text":null,"createdAt":"2026-11-01T10:00:00.000Z"}"#

private func list(_ items: [String], count: Int? = nil) -> FakeServer.Reply {
    .json(200, #"{"items":[\#(items.joined(separator: ","))],"count":\#(count ?? items.count)}"#)
}

private func inboxRow(_ json: String) throws -> InboxItem {
    try RaftJSON.decode(InboxItem.self, from: Data(json.utf8))
}

@MainActor
struct ToAnswerStoreTests {
    private func store(_ core: TestCore, on: Bool = true, _ replies: [FakeServer.Reply]) -> ToAnswerStore {
        core.server.on(flagRoute, flag(on))
        core.server.on(listRoute, replies: replies)
        return ToAnswerStore(api: core.api, serverId: "srv-1")
    }

    @Test func readsTheListWhereTheTeamHasIt() async {
        let core = TestCore(session: sampleSession())
        let store = store(core, [list([threadItem, channelItem, taskItemJSON])])
        await store.refresh()
        #expect(store.count == 3)
        #expect(store.waiting.map(\.messageId) == ["q-thread", "q-channel", "q-task"])
        #expect(core.server.requests(listRoute).first?.header("X-Server-Id") == "srv-1")
        #expect(core.server.requests(flagRoute).first?.json?["keys"]?.arrayValue?.compactMap(\.stringValue) == ["to_answer_list"])
    }

    @Test func offOrUnknownShowsNothing() async {
        let core = TestCore(session: sampleSession())
        let off = store(core, on: false, [list([threadItem])])
        await off.refresh()
        #expect(off.count == 0)
        #expect(core.server.count(listRoute) == 0)
        core.server.on(flagRoute, .json(500, "{}"))
        await off.refresh()
        #expect(!off.isEnabled)
        #expect(core.server.count(listRoute) == 0)
    }

    @Test func turnedOffClearsWhatWasShown() async {
        let core = TestCore(session: sampleSession())
        let store = store(core, [list([threadItem])])
        await store.refresh()
        store.setFiltering(true)
        core.server.on(flagRoute, flag(false))
        await store.refresh()
        #expect(store.count == 0)
        #expect(!store.isFiltering)
        #expect(store.index == .empty)
    }

    @Test func aFailedReadKeepsTheLastListAndA404DropsIt() async {
        let core = TestCore(session: sampleSession())
        let store = store(core, [list([threadItem]), .json(500, "{}")])
        await store.refresh()
        await store.load()
        #expect(store.count == 1)
        core.server.on(listRoute, .json(404, #"{"error":"Not found"}"#))
        await store.load()
        #expect(store.count == 0)
        #expect(!store.isEnabled)
    }

    @Test func anAnswerIsTakenOffOnce() async {
        let core = TestCore(session: sampleSession())
        // The server counts more than it lists.
        let store = store(core, [list([threadItem, channelItem], count: 5)])
        await store.refresh()
        store.hold("q-thread")
        #expect(store.count == 4)
        store.release("q-thread")
        #expect(store.count == 5)
        store.hold("q-thread")
        store.end("q-thread")
        store.handle(name: "to-answer:changed", payload: ["messageId": "q-thread", "change": "ended"])
        #expect(store.count == 4)
        #expect(store.waiting.map(\.messageId) == ["q-channel"])
        // Released after it ended (a late refusal): stays off.
        store.release("q-thread")
        #expect(store.count == 4)
    }

    @Test func aNewReadForgetsWhatEndedBeforeIt() async {
        let core = TestCore(session: sampleSession())
        let store = store(core, [list([threadItem, channelItem]), list([channelItem])])
        await store.refresh()
        store.end("q-thread")
        #expect(store.count == 1)
        await store.load()
        #expect(store.count == 1)
        #expect(store.waiting.map(\.messageId) == ["q-channel"])
    }

    @Test func aNewQuestionReadsAgain() async {
        let core = TestCore(session: sampleSession())
        let store = store(core, [list([channelItem]), list([threadItem, channelItem])])
        await store.refresh()
        store.refreshCoalescer.delay = .zero
        store.handle(name: "to-answer:changed", payload: ["messageId": "q-thread", "change": "opened"])
        #expect(await eventually { await store.count == 2 })
    }

    @Test func aRequestIsOverAtItsDeadlineAQuestionIsNot() async {
        let core = TestCore(session: sampleSession())
        let request = channelItem.replacingOccurrences(of: #""kind":"question""#, with: #""kind":"request","expiresAt":"2020-01-01T00:00:00.000Z""#)
        let question = threadItem.replacingOccurrences(of: #""expiresAt":null"#, with: #""expiresAt":"2020-01-01T00:00:00.000Z""#)
        let store = store(core, [list([question, request])])
        await store.refresh()
        #expect(store.waiting.map(\.messageId) == ["q-thread"])
        #expect(store.count == 1)
    }

    @Test func whereTheTagShows() async throws {
        let core = TestCore(session: sampleSession())
        let store = store(core, [list([threadItem, channelItem, taskItemJSON])])
        await store.refresh()
        let index = store.index
        #expect(index.waiting(inThreadOf: "m1", threadChannelId: nil))
        #expect(index.waiting(inThreadOf: "other", threadChannelId: "t1"))
        #expect(!index.waiting(inThreadOf: "other", threadChannelId: "t2"))
        #expect(index.waiting(inConversation: "joint-2"))
        #expect(index.waiting(in: TaskItem(id: "k", number: 1, channelId: "c1", title: "T", conversationChannelId: "k1")))
        #expect(!index.waiting(in: TaskItem(id: "k", number: 1, channelId: "c1", title: "T")))
        #expect(index.waiting(in: TaskItem(id: "k", number: 1, channelId: "c1", title: "T", messageId: "m1")))
        #expect(try index.waiting(in: inboxRow(#"{"kind":"channel","channelId":"c2"}"#)))
        #expect(try !index.waiting(in: inboxRow(#"{"kind":"channel","channelId":"c1"}"#)))
        // A notice about the conversation is not the conversation.
        #expect(try !index.waiting(in: inboxRow(#"{"kind":"notice","channelId":"c2"}"#)))
    }

    @Test func theFilterReachesEverythingItCounts() async throws {
        let core = TestCore(session: sampleSession())
        let store = store(core, [list([threadItem, channelItem, taskItemJSON])])
        await store.refresh()
        let rows = try [
            inboxRow(#"{"kind":"channel","channelId":"c1","lastMessageAt":"2026-11-04T10:00:00.000Z"}"#),
            inboxRow(#"{"kind":"channel","channelId":"c2","lastMessageAt":"2026-11-02T12:00:00.000Z"}"#),
        ]
        #expect(store.filtered(rows, addingMissing: false).map(\.id) == ["channel:c2"])
        let all = store.filtered(rows, addingMissing: true)
        #expect(all.map(\.id) == ["thread:t1", "channel:c2", "task:k1"])
        #expect(all.first?.parentMessageId == "m1")
        #expect(all.first?.preview == "Which one?")
        #expect(store.newestMessageId(in: rows[1]) == "q-channel")
        store.setFiltering(true)
        #expect(store.isFiltering)
        for id in ["q-thread", "q-channel", "q-task"] { store.end(id) }
        #expect(!store.isFiltering)
        store.setFiltering(true)
        #expect(!store.isFiltering)
    }
}
