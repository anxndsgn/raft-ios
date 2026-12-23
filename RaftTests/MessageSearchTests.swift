import Foundation
import Testing
@testable import Raft

@MainActor
private func searchStore(_ core: TestCore, offline: Bool = false) -> MessageSearchStore {
    MessageSearchStore(api: core.api, recent: RecentSearches(serverId: "s", userId: "u", defaults: nil), isOffline: { offline })
}

@MainActor
private func settle(_ store: MessageSearchStore) async {
    #expect(await eventually { await MainActor.run { store.phase != .loading && !store.isLoadingMore } })
}

@MainActor
struct MessageSearchFailureTests {
    private func failure(_ reply: FakeServer.Reply, offline: Bool = false) async -> MessageSearchStore.Phase {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/search", reply)
        let store = searchStore(core, offline: offline)
        store.searchAgain("hello")
        await settle(store)
        return store.phase
    }

    @Test func aTimeoutIsNotANetworkProblem() async {
        #expect(await failure(.transportFailure(.timedOut)) == .failed(.timeout))
        #expect(await failure(.json(503, #"{"code":"SEARCH_TIMEOUT"}"#)) == .failed(.timeout))
        #expect(await failure(.json(422, #"{"code":"SEARCH_TIMEOUT"}"#)) == .failed(.timeout))
        #expect(await failure(.json(504, "<html>")) == .failed(.timeout))
    }

    @Test func onlyADeviceWithoutAConnectionIsOffline() async {
        #expect(await failure(.transportFailure(.notConnectedToInternet)) == .failed(.offline))
        #expect(await failure(.json(200, "{}"), offline: true) == .failed(.offline))
        #expect(await failure(.transportFailure(.cannotConnectToHost)) == .failed(.other))
        #expect(await failure(.json(500, "{}")) == .failed(.other))
    }
}

/// A search the server stops at its scan budget (`incomplete`, `nextCursor`).
@MainActor
struct MessageSearchIncompleteTests {
    private nonisolated static func page(_ ids: [String] = [], cursor: String? = nil) -> FakeServer.Reply {
        let rows = ids.map { #"{"id":"\#($0)","channelId":"c1","content":"hello"}"# }.joined(separator: ",")
        let more = cursor.map { #","incomplete":true,"nextCursor":"\#($0)""# } ?? ""
        return .json(200, #"{"results":[\#(rows)],"hasMore":false\#(more)}"#)
    }

    private func searched(_ replies: [FakeServer.Reply]) async -> (MessageSearchStore, TestCore) {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/search", replies: replies)
        let store = searchStore(core)
        store.searchAgain("hello")
        await settle(store)
        return (store, core)
    }

    @Test func goesOnFromTheCursorUntilSomethingMatches() async {
        let (store, core) = await searched([Self.page(cursor: "k1"), Self.page(cursor: "k2"), Self.page(["m1"])])
        #expect(store.phase == .loaded)
        #expect(store.results.map(\.id) == ["m1"])
        #expect(!store.needsContinue)
        #expect(core.server.requests("GET messages/search").map { $0.query["cursor"] } == [nil, "k1", "k2"])
    }

    @Test func noMatchOnlyOnceTheSearchIsFinished() async {
        let (store, _) = await searched([Self.page(cursor: "k1"), Self.page()])
        #expect(store.phase == .loaded)
        #expect(store.results.isEmpty)
        #expect(!store.needsContinue)
    }

    @Test func stopsAfterFiveAndKeepsSearchingWhenAsked() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/search") { _, index in
            index < 7 ? Self.page(cursor: "k\(index)") : Self.page(["m1"])
        }
        let store = searchStore(core)
        store.searchAgain("hello")
        await settle(store)
        #expect(core.server.count("GET messages/search") == MessageSearchStore.pagesAtOnce)
        #expect(store.results.isEmpty)
        #expect(store.needsContinue)
        store.keepSearching()
        await settle(store)
        #expect(store.results.map(\.id) == ["m1"])
        #expect(core.server.requests("GET messages/search")[5].query["cursor"] == "k4")
    }

    @Test func moreResultsAlsoStopAfterFiveEmptyAnswers() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/search") { _, index in
            index == 0 ? Self.page(["m1"], cursor: "k0") : Self.page(cursor: "k\(index)")
        }
        let store = searchStore(core)
        store.searchAgain("hello")
        await settle(store)
        store.loadMore()
        await settle(store)
        #expect(core.server.count("GET messages/search") == 1 + MessageSearchStore.pagesAtOnce)
        #expect(store.needsContinue)
        // Scrolling does not go on by itself.
        store.loadMore()
        #expect(!store.isLoadingMore)
    }

    @Test func aFailurePartWayIsRetriedFromThere() async {
        let (store, core) = await searched([Self.page(cursor: "k1"), .json(503, #"{"code":"SEARCH_TIMEOUT"}"#), Self.page(["m2"])])
        #expect(store.phase == .failed(.timeout))
        store.retry()
        await settle(store)
        #expect(store.results.map(\.id) == ["m2"])
        #expect(core.server.requests("GET messages/search").map { $0.query["cursor"] } == [nil, "k1", "k1"])
    }

    @Test func aRefusedCursorIsNotSentAgain() async {
        let (store, core) = await searched([Self.page(cursor: "k1"), .json(400, #"{"code":"search_cursor_invalid"}"#), Self.page(["m2"])])
        #expect(store.phase == .failed(.other))
        store.retry()
        await settle(store)
        #expect(store.phase == .loaded)
        #expect(store.results.map(\.id) == ["m2"])
        #expect(core.server.requests("GET messages/search").map { $0.query["cursor"] } == [nil, "k1", nil])
    }
}
