import Foundation
import Testing
@testable import Raft

/// The task page loads its discussion from the oldest message (§15.5, XIN 5911): the first page
/// is `after: 0`, newer pages follow, and the store is detached from the live tail until the last.
@MainActor
struct OldestFirstTests {
    /// A server holding messages 1...count of c1, paged as the live one: `after` oldest first,
    /// `before` the newest before it, neither the newest.
    private func serve(_ core: TestCore, count: Int64) {
        core.server.on("GET messages/channel/c1") { request, _ in
            let limit = Int64(request.query["limit"] ?? "50") ?? 50
            let all = Array(1...count)
            let seqs: [Int64]
            if let after = request.query["after"].flatMap({ Int64($0) }) {
                seqs = Array(all.filter { $0 > after }.prefix(Int(limit)))
            } else if let before = request.query["before"].flatMap({ Int64($0) }) {
                seqs = Array(all.filter { $0 < before }.suffix(Int(limit)))
            } else {
                seqs = Array(all.suffix(Int(limit)))
            }
            return .json(200, pageJSON(seqs.map { messageJSON(id: "m\($0)", seq: $0) }))
        }
    }

    @Test func taskPageLoadsTheOldestPageFirst() async {
        let core = TestCore(session: sampleSession())
        serve(core, count: 120)
        let store = conversationStore(core)
        await store.start(from: .oldest)
        #expect(store.messages.first?.seq == 1)
        #expect(store.messages.last?.seq == 50)
        #expect(!store.hasOlder)
        #expect(store.hasNewer)
        #expect(store.isDetached)
        #expect(core.server.requests("GET messages/channel/c1").first?.query["after"] == "0")
    }

    @Test func channelsStillLoadTheNewestPage() async {
        let core = TestCore(session: sampleSession())
        serve(core, count: 120)
        let store = conversationStore(core)
        await store.start()
        #expect(store.messages.first?.seq == 71)
        #expect(store.messages.last?.seq == 120)
        #expect(store.hasOlder)
        #expect(!store.hasNewer)
        #expect(!store.isDetached)
        #expect(core.server.requests("GET messages/channel/c1").first?.query["after"] == nil)
    }

    @Test func newerPagesFollowUntilTheLiveTail() async {
        let core = TestCore(session: sampleSession())
        serve(core, count: 120)
        let store = conversationStore(core)
        await store.start(from: .oldest)
        await store.loadNewer()
        #expect(store.messages.map(\.seq) == Array(1...100).map { Optional($0) })
        #expect(store.hasNewer)
        #expect(store.isDetached)
        await store.loadNewer()
        #expect(store.messages.count == 120)
        #expect(store.messages.last?.seq == 120)
        #expect(!store.hasNewer)
        #expect(!store.isDetached)
        #expect(!store.hasOlder)
        // Attached again: a live message goes on the end.
        store.receive(makeMessage(messageJSON(id: "m121", seq: 121)))
        #expect(store.messages.last?.id == "m121")
    }

    @Test func liveMessagesWaitForTheNewerPagesWhileDetached() async {
        let core = TestCore(session: sampleSession())
        serve(core, count: 120)
        let store = conversationStore(core)
        await store.start(from: .oldest)
        store.receive(makeMessage(messageJSON(id: "m200", seq: 200)))
        #expect(store.messages.count == 50)
        #expect(store.messages.last?.seq == 50)
    }

    @Test func aShortDiscussionIsAttachedAtOnce() async {
        let core = TestCore(session: sampleSession())
        serve(core, count: 6)
        let store = conversationStore(core)
        await store.start(from: .oldest)
        #expect(store.messages.count == 6)
        #expect(!store.hasNewer)
        #expect(!store.isDetached)
        store.receive(makeMessage(messageJSON(id: "m7", seq: 7)))
        #expect(store.messages.last?.id == "m7")
    }

    @Test func jumpToLatestLoadsTheNewestPage() async {
        let core = TestCore(session: sampleSession())
        serve(core, count: 120)
        let store = conversationStore(core)
        await store.start(from: .oldest)
        await store.jumpToLatest()
        #expect(store.messages.first?.seq == 71)
        #expect(store.messages.last?.seq == 120)
        #expect(!store.hasNewer)
        #expect(!store.isDetached)
        #expect(store.hasOlder)
    }

    @Test func aSendWhileNewerPagesAreMissingEndsOnTheNewestPage() async {
        let core = TestCore(session: sampleSession())
        serve(core, count: 120)
        core.server.on("POST v2/messages") { request, _ in
            let randomId = request.json?["randomId"]?.stringValue ?? ""
            return .json(201, #"{"message":\#(messageJSON(id: "m121", seq: 121, senderId: "u-1", content: "hello", randomId: randomId))}"#)
        }
        let store = conversationStore(core)
        await store.start(from: .oldest)
        await store.send("hello")
        #expect(store.pending.isEmpty)
        #expect(!store.hasNewer)
        #expect(!store.isDetached)
        // The sent message on the newest page, in place of its pending row.
        #expect(store.messages.last?.id == "m121")
        #expect(store.messages.first?.seq == 71)
    }

    @Test func aHeldLaterWindowIsRewoundForTheTaskPage() async {
        let core = TestCore(session: sampleSession())
        serve(core, count: 120)
        let store = conversationStore(core)
        // Opened elsewhere first (the newest page).
        await store.start()
        #expect(store.hasOlder)
        store.rewindToOldest()
        #expect(store.phase == .idle)
        #expect(store.messages.isEmpty)
        await store.start(from: .oldest)
        #expect(store.messages.first?.seq == 1)
        #expect(store.hasNewer)
    }

    @Test func aHeldStoreFromTheFirstMessageIsKept() async {
        let core = TestCore(session: sampleSession())
        serve(core, count: 6)
        let store = conversationStore(core)
        await store.start(from: .oldest)
        store.rewindToOldest()
        #expect(store.phase == .loaded)
        await store.start(from: .oldest)
        #expect(store.messages.count == 6)
        #expect(core.server.count("GET messages/channel/c1") == 1)
    }

    @Test func loadNewerDoesNothingForAChannel() async {
        let core = TestCore(session: sampleSession())
        serve(core, count: 120)
        let store = conversationStore(core)
        await store.start()
        await store.loadNewer()
        #expect(core.server.count("GET messages/channel/c1") == 1)
        #expect(store.messages.count == 50)
    }
}
