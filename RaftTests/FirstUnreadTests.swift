import Foundation
import Testing
@testable import Raft

/// Batch 2 §3: the unread pill, the line before the first unread message, the count below.
@MainActor
struct FirstUnreadTests {
    /// A channel of `total` messages from someone else, paged as the server does.
    private func serve(_ core: TestCore, total: Int64) {
        core.server.on("GET messages/channel/c1") { request, _ in
            let limit = Int(request.query["limit"] ?? "50") ?? 50
            var seqs = Array(1...total)
            if let before = request.query["before"].flatMap(Int64.init) {
                seqs = Array(seqs.filter { $0 < before }.suffix(limit))
            } else if let after = request.query["after"].flatMap(Int64.init) {
                seqs = Array(seqs.filter { $0 > after }.prefix(limit))
            } else {
                seqs = Array(seqs.suffix(limit))
            }
            return .json(200, pageJSON(seqs.map { messageJSON(id: "m\($0)", seq: $0) }))
        }
    }

    private func unread(_ count: Int, after seq: Int64) -> FirstUnread {
        FirstUnread(entry: UnreadEntry(count: count, lastReadSeq: seq))
    }

    @Test func theLineIsFoundOnlyOnceItsMessageIsKnown() async {
        let core = TestCore(session: sampleSession())
        serve(core, total: 60)
        let store = conversationStore(core)
        store.pageSize = 20
        await store.loadLatest()
        // Read up to 50: the first unread is on the page.
        #expect(unread(10, after: 50).resolve(store) == "m51")
        // Read up to 30: the page starts at 41, later than the first unread.
        #expect(unread(30, after: 30).resolve(store) == nil)
    }

    @Test func thePillGoesOnceTheLineWasSeen() async {
        let core = TestCore(session: sampleSession())
        serve(core, total: 60)
        let store = conversationStore(core)
        store.pageSize = 20
        await store.loadLatest()
        let visit = unread(15, after: 45)
        #expect(!visit.showsPill)
        visit.shown(lastSeq: 60, line: false, store: store)
        #expect(visit.showsPill)
        visit.shown(lastSeq: 52, line: true, store: store)
        #expect(!visit.showsPill)
        #expect(visit.below == 8)
        // Read on to the end, then back up: nothing is unread below.
        visit.shown(lastSeq: 60, line: false, store: store)
        visit.shown(lastSeq: 50, line: false, store: store)
        #expect(visit.below == 0)
        #expect(!visit.showsPill)
    }

    @Test func noPillWhenTheLineIsOnScreenAtOnceOrNothingIsUnread() async {
        let core = TestCore(session: sampleSession())
        serve(core, total: 5)
        let store = conversationStore(core)
        await store.loadLatest()
        let visit = unread(2, after: 3)
        visit.shown(lastSeq: 5, line: true, store: store)
        #expect(!visit.showsPill)
        let read = FirstUnread(entry: nil)
        read.shown(lastSeq: 5, line: false, store: store)
        #expect(!read.showsPill)
        #expect(read.resolve(store) == nil)
    }

    @Test func anOlderFirstUnreadIsLoadedWithItsSurroundingsAndTheRestFollows() async {
        let core = TestCore(session: sampleSession())
        serve(core, total: 200)
        let store = conversationStore(core)
        store.pageSize = 50
        await store.loadLatest()
        let visit = unread(150, after: 50)
        visit.shown(lastSeq: 200, line: false, store: store)
        var replaced = 0
        let loaded = await store.loadFirstUnread(after: 50, newestAtEntry: visit.newestAtEntry) { replaced += 1 }
        #expect(loaded)
        #expect(replaced == 1)
        #expect(visit.resolve(store) == "m51")
        #expect(store.messages.first?.id == "m31")
        #expect(store.newestSeq == 100)
        #expect(store.isDetached && store.hasNewer && store.hasOlder)
        visit.shown(lastSeq: 60, line: true, store: store)
        #expect(visit.below == 140)
        // A message that comes in meanwhile is counted and moves nothing.
        store.receive(makeMessage(messageJSON(id: "m201", seq: 201)))
        visit.recount(store)
        #expect(store.newestSeq == 100)
        #expect(visit.below == 141)
        // Scrolled down: the newer pages join, up to the live tail.
        await store.loadNewer()
        await store.loadNewer()
        #expect(store.newestSeq == 200)
        await store.loadNewer()
        #expect(!store.isDetached && !store.hasNewer)
    }

    @Test func aWindowLeftInTheHistoryIsNotWhatTheNextVisitOpensOn() async {
        let core = TestCore(session: sampleSession())
        serve(core, total: 200)
        let store = conversationStore(core)
        store.pageSize = 50
        await store.loadLatest()
        _ = await store.loadFirstUnread(after: 50, newestAtEntry: 200) {}
        store.receive(makeMessage(messageJSON(id: "m201", seq: 201)))
        #expect(store.isDetached && store.missedWhileDetached == 1)
        store.beginVisit(keepsWindow: true)
        #expect(store.isDetached && store.missedWhileDetached == 0)
        store.beginVisit(keepsWindow: false)
        await store.start()
        #expect(!store.isDetached && !store.hasNewer)
        #expect(store.newestSeq == 200)
        #expect(store.missedWhileDetached == 0)
        // On the newest messages already: nothing to drop.
        store.beginVisit(keepsWindow: false)
        #expect(store.newestSeq == 200)
    }

    @Test func aFirstUnreadPageThatMeetsWhatIsHeldJoinsIt() async {
        let core = TestCore(session: sampleSession())
        serve(core, total: 100)
        let store = conversationStore(core)
        store.pageSize = 40
        await store.loadLatest()
        #expect(store.oldestSeq == 61)
        let loaded = await store.loadFirstUnread(after: 45, newestAtEntry: 100) {}
        #expect(loaded)
        #expect(!store.isDetached)
        #expect(store.newestSeq == 100)
        #expect(store.messages.count == 75)
        #expect(store.hasOlder)
    }

    @Test func onlyOthersMessagesCount() {
        let messages = [
            makeMessage(messageJSON(id: "a", seq: 1)),
            makeMessage(messageJSON(id: "b", seq: 2, senderId: "u-1")),
            makeMessage(messageJSON(id: "c", seq: 3, senderType: "system")),
            makeMessage(messageJSON(id: "d", seq: 4, senderType: "agent")),
            makeMessage(messageJSON(id: "e", seq: 5, extra: #","deletedAt":"2026-11-01T10:00:00Z""#)),
        ]
        #expect(FirstUnread.count(messages, after: 0, currentUserId: "u-1") == 2)
        #expect(FirstUnread.count(messages, after: 1, currentUserId: "u-1") == 1)
        #expect(FirstUnread.firstUnread(in: messages, after: 1, hasOlder: false, currentUserId: "u-1") == "d")
    }

    @Test func markingEverythingReadTakesThePillAway() async {
        let core = TestCore(session: sampleSession())
        serve(core, total: 60)
        let store = conversationStore(core)
        await store.loadLatest()
        let visit = unread(40, after: 20)
        visit.shown(lastSeq: 60, line: false, store: store)
        visit.markedAllRead(store)
        #expect(!visit.showsPill)
        #expect(visit.below == 0)
    }
}
