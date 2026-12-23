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
