import Foundation
import Testing
@testable import Raft

// §19.1: Home rows' menu, swipes and the Pinned section.

private let homeChannelsJSON = #"[{"id":"c1","name":"general","type":"channel","joined":true,"lastMessageAt":"2026-11-01T10:00:00Z"},{"id":"c2","name":"design","type":"channel","joined":true,"lastMessageAt":"2026-11-03T10:00:00Z"},{"id":"c3","name":"all","type":"channel","joined":true}]"#
private let homeDMsJSON = #"[{"id":"d1","type":"dm","peerType":"agent","peerId":"a1","peerName":"Nova","lastMessageAt":"2026-11-02T10:00:00Z"},{"id":"d2","type":"dm","peerType":"user","peerId":"u-2","peerName":"Maya","lastMessageAt":"2026-11-04T10:00:00Z"},{"id":"d3","type":"dm","peerType":"user","peerId":"u-1","peerName":"Me"}]"#

@MainActor
private func homeWorkspace(_ core: TestCore, readOnly: Bool = false, unread: String = #"{"channels":{"c1":{"unreadCount":2,"hasMention":false}},"threadUnread":{}}"#) async -> Workspace {
    core.server.on("GET channels", .json(200, homeChannelsJSON))
    core.server.on("GET channels/dm", .json(200, homeDMsJSON))
    core.server.on("GET channels/unread", .json(200, unread))
    let workspace = Workspace(serverId: "srv-1", currentUserId: "u-1", api: core.api, preferences: .inMemory(readOnly: readOnly), realtime: FakeRealtime())
    await workspace.channelList.load()
    return workspace
}

private func order(_ json: String) -> SidebarOrder {
    try! RaftJSON.decode(SidebarOrder.self, from: Data(json.utf8))
}

private func ref(_ kind: String, _ id: String) -> SidebarOrder.PinnedRef { .init(kind: kind, id: id) }

// MARK: Decoding

struct HomeRowDecodingTests {
    @Test func sidebarOrderReadsHiddenDms() {
        let value = order(#"{"pinned":[{"kind":"channel","id":"c1"},{"kind":"agent","id":"a1"}],"hiddenDmIds":["d2"]}"#)
        #expect(value.pinned == [ref("channel", "c1"), ref("agent", "a1")])
        #expect(value.hiddenDmIds == ["d2"])
        #expect(order(#"{"pinnedOrder":["c1"]}"#).hiddenDmIds.isEmpty)
    }

    @Test func pinnedRefEncodesKindAndId() throws {
        let data = try RaftJSON.encode(ref("human", "u-2"))
        #expect(JSONValue.parse(data) == JSONValue.parse(Data(#"{"id":"u-2","kind":"human"}"#.utf8)))
    }

    @Test func markUnreadResultDecodes() throws {
        let full = try RaftJSON.decode(MarkUnreadResult.self, from: Data(#"{"ok":true,"unreadCount":0,"maxReadSeq":"41","readStateVersion":9,"markedUnread":true,"outcome":"marked"}"#.utf8))
        #expect(full.unreadCount == 0)
        #expect(full.maxReadSeq == 41)
        #expect(full.readStateVersion == 9)
        #expect(full.markedUnread == true)
        #expect(!full.changedNothing)
        let nothing = try RaftJSON.decode(MarkUnreadResult.self, from: Data(#"{"ok":true,"outcome":"nothing"}"#.utf8))
        #expect(nothing.changedNothing)
    }
}

// MARK: Sections

@MainActor
struct HomeSectionsTests {
    @Test func pinnedFollowServerOrderAndLeaveTheOtherSections() async {
        let core = TestCore(session: sampleSession())
        let workspace = await homeWorkspace(core)
        let list = workspace.channelList
        let sections = HomeSections.make(
            channelRows: list.channelRows,
            directMessageRows: list.directMessageRows,
            directMessages: list.directMessages,
            pinnedRefs: [ref("human", "u-2"), ref("channel", "c1"), ref("channel", "gone")],
            hiddenDmIds: [],
            unreadIds: ["c1"]
        )
        #expect(sections.pinned.map(\.id) == ["d2", "c1"])
        // A pinned row with unread stays in Pinned, not in the Unread band.
        #expect(sections.unread.isEmpty)
        #expect(!sections.channels.map(\.id).contains("c1"))
        #expect(!sections.directMessages.map(\.id).contains("d2"))
        #expect(sections.channels.map(\.id) == ["c2", "c3"])
    }

    @Test func legacyPinsResolveChannelsDmIdsAndPeers() async {
        let core = TestCore(session: sampleSession())
        let workspace = await homeWorkspace(core)
        let list = workspace.channelList
        let rows = HomeSections.pinnedRows(
            [ref("legacy", "c2"), ref("legacy", "d2"), ref("legacy", "a1"), ref("legacy", "c2")],
            channelRows: list.channelRows,
            directMessageRows: list.directMessageRows,
            directMessages: list.directMessages
        )
        #expect(rows.map(\.id) == ["c2", "d2", "d1"])
    }

    @Test func closedDmsStayOutUntilUnread() async {
        let core = TestCore(session: sampleSession())
        let workspace = await homeWorkspace(core, unread: #"{"channels":{"d1":{"unreadCount":1,"hasMention":false}},"threadUnread":{}}"#)
        let list = workspace.channelList
        let sections = HomeSections.make(
            channelRows: list.channelRows,
            directMessageRows: list.directMessageRows,
            directMessages: list.directMessages,
            pinnedRefs: [],
            hiddenDmIds: ["d1", "d2"],
            unreadIds: []
        )
        #expect(sections.directMessages.map(\.id) == ["d1", "d3"])
    }

    @Test func togglingPinsWritesTypedRefs() async {
        let core = TestCore(session: sampleSession())
        let workspace = await homeWorkspace(core)
        let list = workspace.channelList
        let maya = list.row(id: "d2")!
        let general = list.row(id: "c1")!
        let pinned = HomeSections.toggledPins([ref("legacy", "c2")], row: maya, pin: true, channelRows: list.channelRows, directMessageRows: list.directMessageRows, directMessages: list.directMessages)
        #expect(pinned == [ref("channel", "c2"), ref("human", "u-2")])
        let unpinned = HomeSections.toggledPins([ref("channel", "c1"), ref("agent", "a1")], row: general, pin: false, channelRows: list.channelRows, directMessageRows: list.directMessageRows, directMessages: list.directMessages)
        #expect(unpinned == [ref("agent", "a1")])
    }
}

// MARK: Menu items

@MainActor
struct HomeRowMenuTests {
    @Test func channelMenuHidesLeaveForAll() async {
        let core = TestCore(session: sampleSession())
        let workspace = await homeWorkspace(core)
        let list = workspace.channelList
        let general = HomeRowActions.make(row: list.row(id: "c1")!, isPinned: false, channel: list.channel(id: "c1"))
        #expect(general.markRead && !general.markUnread)
        #expect(general.pin && !general.unpin)
        #expect(general.mute && general.channelInfo && general.leave && !general.close)
        let all = HomeRowActions.make(row: list.row(id: "c3")!, isPinned: true, channel: list.channel(id: "c3"))
        #expect(!all.leave)
        #expect(all.markUnread && all.unpin)
    }

    @Test func dmMenuClosesAndSelfDmHasNoMute() async {
        let core = TestCore(session: sampleSession())
        let workspace = await homeWorkspace(core)
        let list = workspace.channelList
        let maya = HomeRowActions.make(row: list.row(id: "d2")!, isPinned: false, channel: nil)
        #expect(maya.close && maya.mute && !maya.leave && !maya.channelInfo)
        let me = HomeRowActions.make(row: list.row(id: "d3")!, isPinned: false, channel: nil)
        #expect(!me.mute && !me.unmute)
    }
}

// MARK: Actions

private actor SentWrites {
    private(set) var names: [String] = []

    func add(_ name: String) -> Int {
        names.append(name)
        return names.count
    }
}

@MainActor
struct HomeRowWriteTests {
    @Test func markUnreadShowsADotWithoutANumber() async throws {
        let core = TestCore(session: sampleSession())
        core.server.on("POST channels/c2/unread", .json(200, #"{"ok":true,"unreadCount":0,"markedUnread":true,"outcome":"marked"}"#))
        let workspace = await homeWorkspace(core)
        try await workspace.setHomeRowRead("c2", read: false)
        let row = try #require(workspace.channelList.row(id: "c2"))
        #expect(row.markedUnread)
        #expect(row.unreadCount == 0)
        #expect(row.hasUnread)
        // Read again clears the dot.
        core.server.on("POST channels/c2/read-all", .json(200, #"{"ok":true}"#))
        try await workspace.setHomeRowRead("c2", read: true)
        #expect(workspace.channelList.row(id: "c2")?.markedUnread == false)
    }

    @Test func markUnreadNothingChangesNothing() async throws {
        let core = TestCore(session: sampleSession())
        core.server.on("POST channels/c2/unread", .json(200, #"{"ok":true,"outcome":"nothing"}"#))
        let workspace = await homeWorkspace(core)
        try await workspace.setHomeRowRead("c2", read: false)
        #expect(workspace.channelList.row(id: "c2")?.hasUnread == false)
    }

    @Test func readFailureRestoresTheCount() async {
        let core = TestCore(session: sampleSession())
        core.server.on("POST channels/c1/read-all", .json(500, "{}"))
        let workspace = await homeWorkspace(core)
        await #expect(throws: (any Error).self) { try await workspace.setHomeRowRead("c1", read: true) }
        #expect(workspace.channelList.row(id: "c1")?.unreadCount == 2)
    }

    /// The count that came in while the write was failing is newer than the one held before it.
    @Test func aFailedReadKeepsNewerStateAndAsksTheServer() async {
        let core = TestCore(session: sampleSession())
        core.server.on("POST channels/c1/read-all", .json(500, "{}"))
        let workspace = await homeWorkspace(core)
        core.server.latency = 0.1
        let write = Task { try await workspace.setHomeRowRead("c1", read: true) }
        #expect(await eventually { core.server.count("POST channels/c1/read-all") == 1 })
        #expect(workspace.channelList.row(id: "c1")?.unreadCount == 0)
        workspace.channelList.applyReadState(readUpdate(#"{"scopeId":"c1","readStateVersion":50,"unreadCount":7}"#))
        await #expect(throws: (any Error).self) { try await write.value }
        #expect(workspace.channelList.row(id: "c1")?.unreadCount == 7)
        #expect(workspace.channelList.unreadRefresh.isPending)
        workspace.channelList.unreadRefresh.cancel()
    }

    @Test func markUnreadWaitsForTheReadBeforeIt() async throws {
        let core = TestCore(session: sampleSession())
        core.server.on("POST channels/c2/read-all", .json(500, "{}"))
        core.server.on("POST channels/c2/unread", .json(200, #"{"ok":true,"unreadCount":0,"markedUnread":true,"outcome":"marked"}"#))
        let workspace = await homeWorkspace(core)
        core.server.latency = 0.1
        let read = Task { try await workspace.setHomeRowRead("c2", read: true) }
        #expect(await eventually { core.server.count("POST channels/c2/read-all") == 1 })
        let unread = Task { try await workspace.setHomeRowRead("c2", read: false) }
        try await Task.sleep(for: .milliseconds(20))
        #expect(core.server.count("POST channels/c2/unread") == 0)
        // The read failed, but it was replaced: no error, no rollback.
        try await read.value
        try await unread.value
        #expect(core.server.count("POST channels/c2/unread") == 1)
        #expect(workspace.channelList.row(id: "c2")?.markedUnread == true)
        workspace.channelList.unreadRefresh.cancel()
    }

    @Test func aWaitingWriteIsDroppedWhenTheOppositeIsAsked() async throws {
        let queue = ReadWriteQueue()
        let sent = SentWrites()
        let first = queue.ask("c1", read: true)
        let second = queue.ask("c1", read: false)
        let third = queue.ask("c1", read: true)
        // Another conversation is on its own.
        let other = queue.ask("c2", read: false)
        let firstSent: Int? = try await queue.run(first) { await sent.add("first") }
        let secondSent: Int? = try await queue.run(second) { await sent.add("second") }
        let thirdSent: Int? = try await queue.run(third) { await sent.add("third") }
        let otherSent: Int? = try await queue.run(other) { await sent.add("other") }
        #expect(firstSent == nil)
        #expect(secondSent == nil)
        #expect(thirdSent == 1)
        #expect(otherSent == 2)
        #expect(await sent.names == ["third", "other"])
    }

    /// "Mark all read" has not reached c2 yet when it is marked unread: it stays unread.
    @Test func markAllReadDoesNotUndoALaterMarkUnread() async throws {
        let core = TestCore(session: sampleSession())
        let ids = (0..<Workspace.markReadsInFlight).map { "x\($0)" }
        for id in ids { core.server.on("POST channels/\(id)/read-all", .json(200, "{}")) }
        core.server.on("POST channels/c2/read-all", .json(200, "{}"))
        core.server.on("POST channels/c2/unread", .json(200, #"{"ok":true,"unreadCount":0,"markedUnread":true,"outcome":"marked"}"#))
        let workspace = await homeWorkspace(core)
        core.server.latency = 0.1
        let all = Task { try await workspace.markRead(channelIds: ids + ["c2"]) }
        #expect(await eventually { core.server.count("POST channels/x0/read-all") == 1 })
        try await workspace.setHomeRowRead("c2", read: false)
        try await all.value
        #expect(core.server.count("POST channels/c2/read-all") == 0)
        #expect(workspace.channelList.row(id: "c2")?.markedUnread == true)
    }

    @Test func pinWritesTheWholeListAndRollsBack() async throws {
        let core = TestCore(session: sampleSession())
        core.server.on("PATCH servers/srv-1/sidebar-order", replies: [
            .json(200, #"{"ok":true}"#),
            .json(500, "{}"),
        ])
        let workspace = await homeWorkspace(core)
        let maya = try #require(workspace.channelList.row(id: "d2"))
        try await workspace.setHomeRowPinned(maya, pinned: true)
        #expect(core.server.requests("PATCH servers/srv-1/sidebar-order").first?.json == JSONValue.parse(Data(#"{"pinned":[{"kind":"human","id":"u-2"}]}"#.utf8)))
        #expect(workspace.homeExtras.pinned == [ref("human", "u-2")])
        await #expect(throws: (any Error).self) { try await workspace.setHomeRowPinned(maya, pinned: false) }
        #expect(workspace.homeExtras.pinned == [ref("human", "u-2")])
    }

    @Test func closeHidesTheDmAndOwnMessageReopensIt() async throws {
        let core = TestCore(session: sampleSession())
        core.server.on("PATCH servers/srv-1/sidebar-order", .json(200, #"{"ok":true}"#))
        let workspace = await homeWorkspace(core)
        try await workspace.closeDirectMessage("d2")
        #expect(core.server.requests("PATCH servers/srv-1/sidebar-order").first?.json == JSONValue.parse(Data(#"{"hiddenDmIds":["d2"]}"#.utf8)))
        #expect(workspace.homeExtras.hiddenDmIds == ["d2"])
        workspace.homeExtras.noteDirectMessageReopened("d2")
        #expect(workspace.homeExtras.hiddenDmIds.isEmpty)
    }

    /// Launch: the pins are there with the cached list, before the server answers.
    @Test func pinsAndClosedDmsAreKeptForTheNextLaunch() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("raft-order-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = HomeListCache(directory: dir)
        let core = TestCore(session: sampleSession())
        core.server.on("GET servers/srv-1/sidebar-order", .json(200, #"{"pinned":[{"kind":"channel","id":"c2"}],"hiddenDmIds":["d1"]}"#))
        core.server.on("PATCH servers/srv-1/sidebar-order", .json(200, #"{"ok":true}"#))
        func launch(account: String = "acct") -> HomeExtrasStore {
            HomeExtrasStore(api: core.api, serverId: "srv-1", preferences: .inMemory(readOnly: false), accountId: account, cache: cache)
        }
        let first = launch()
        #expect(first.pinned.isEmpty)
        await first.load()

        let second = launch()
        #expect(second.pinned == [ref("channel", "c2")])
        #expect(second.hiddenDmIds == ["d1"])
        #expect(launch(account: "other").pinned.isEmpty)

        // The whole Home as opened: the cached list and its pins, nothing asked of the server yet.
        let general = try RaftJSON.decode(Channel.self, from: Data(#"{"id":"c1","name":"general","type":"public"}"#.utf8))
        let now = try RaftJSON.decode(Channel.self, from: Data(#"{"id":"c2","name":"now","type":"public"}"#.utf8))
        cache.save(HomeListSnapshot(channels: [general, now], directMessages: []), accountId: "acct", serverId: "srv-1")
        let opened = Workspace(serverId: "srv-1", currentUserId: "u-1", accountId: "acct", api: core.api, preferences: .inMemory(readOnly: false), realtime: FakeRealtime(), homeListCache: cache)
        #expect(opened.channelList.phase == .loaded)
        #expect(HomeSections.pinnedRows(
            opened.homeExtras.pinned,
            channelRows: opened.channelList.channelRows,
            directMessageRows: opened.channelList.directMessageRows,
            directMessages: opened.channelList.directMessages
        ).map(\.id) == ["c2"])

        try await second.setPinned([])
        #expect(launch().pinned.isEmpty)
        #expect(launch().hiddenDmIds == ["d1"])
        cache.clear(accountId: "acct")
        #expect(launch().hiddenDmIds.isEmpty)
    }

    /// Unpinning a row while the launch request is out: its older answer doesn't pin it again.
    @Test func anOlderOrderDoesNotUndoAnUnpin() async throws {
        let core = TestCore(session: sampleSession())
        core.server.on("GET servers/srv-1/sidebar-order", .json(200, #"{"pinned":[{"kind":"channel","id":"c2"}]}"#))
        core.server.on("PATCH servers/srv-1/sidebar-order", .json(200, #"{"ok":true}"#))
        let extras = HomeExtrasStore(api: core.api, serverId: "srv-1", preferences: .inMemory(readOnly: false))
        await extras.load()
        #expect(extras.pinned == [ref("channel", "c2")])
        core.server.latency = 0.2
        let load = Task { await extras.load() }
        #expect(await eventually { core.server.count("GET servers/srv-1/sidebar-order") == 2 })
        try await extras.setPinned([])
        await load.value
        #expect(extras.pinned.isEmpty)
    }

    @Test func dmMuteIsOptimisticAndRolledBack() async throws {
        let core = TestCore(session: sampleSession())
        core.server.on("PATCH channels/d2/notification-settings", replies: [
            .json(200, #"{"activityMuted":true}"#),
            .json(500, "{}"),
        ])
        let workspace = await homeWorkspace(core)
        try await workspace.setHomeRowMuted("d2", muted: true)
        #expect(workspace.channelList.row(id: "d2")?.isMuted == true)
        await #expect(throws: (any Error).self) { try await workspace.setHomeRowMuted("d2", muted: false) }
        #expect(workspace.channelList.row(id: "d2")?.isMuted == true)
    }

    @Test func readOnlyRefusesRowWrites() async throws {
        let core = TestCore(session: sampleSession())
        let workspace = await homeWorkspace(core, readOnly: true)
        let maya = try #require(workspace.channelList.row(id: "d2"))
        await #expect(throws: StoreError.readOnly) { try await workspace.setHomeRowRead("c1", read: true) }
        await #expect(throws: StoreError.readOnly) { try await workspace.setHomeRowPinned(maya, pinned: true) }
        await #expect(throws: StoreError.readOnly) { try await workspace.closeDirectMessage("d2") }
        #expect(core.server.count("PATCH servers/srv-1/sidebar-order") == 0)
    }

    @Test func readStateMarkedUnreadWithoutCountIsADot() async {
        let core = TestCore(session: sampleSession())
        let workspace = await homeWorkspace(core)
        workspace.channelList.applyReadState(readUpdate(#"{"scopeId":"c2","readStateVersion":50,"markedUnread":true}"#))
        #expect(workspace.channelList.row(id: "c2")?.markedUnread == true)
        #expect(workspace.channelList.row(id: "c2")?.unreadCount == 0)
    }
}
