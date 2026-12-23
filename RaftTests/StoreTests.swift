import Foundation
import Testing
@testable import Raft

// MARK: Fixtures

func messageJSON(
    id: String,
    seq: Int64,
    channelId: String = "c1",
    senderId: String = "u-2",
    senderType: String = "user",
    content: String = "hi",
    randomId: String? = nil,
    mentions: String = "[]",
    extra: String = ""
) -> String {
    let random = randomId.map { #","randomId":"\#($0)""# } ?? ""
    return #"{"id":"\#(id)","seq":\#(seq),"channelId":"\#(channelId)","senderType":"\#(senderType)","senderId":"\#(senderId)","senderName":"S","content":"\#(content)","createdAt":"2026-11-0\#(min(9, max(1, seq % 10)))T10:00:00.000Z","mentions":\#(mentions)\#(random)\#(extra)}"#
}

func makeMessage(_ json: String) -> Message {
    try! RaftJSON.decode(Message.self, from: Data(json.utf8))
}

func pageJSON(_ messages: [String]) -> String {
    #"{"messages":[\#(messages.joined(separator: ","))],"historyLimited":false,"threadSummariesByParentMessageId":{}}"#
}

func readUpdate(_ json: String) -> ReadStateUpdate {
    try! RaftJSON.decode(ReadStateUpdate.self, from: Data(json.utf8))
}

let channelsJSON = #"[{"id":"c1","name":"general","type":"channel","joined":true,"lastMessageAt":"2026-11-01T10:00:00Z","readStateVersion":3,"maxReadSeq":10},{"id":"c2","name":"random","type":"channel","joined":true,"lastMessageAt":"2026-11-03T10:00:00Z"},{"id":"c3","name":"old","type":"channel","joined":true,"archivedAt":"2026-01-01T00:00:00Z"},{"id":"c4","name":"other","type":"channel","joined":false}]"#
let dmsJSON = #"[{"id":"d1","name":"dm-1","type":"dm","peerType":"agent","peerId":"a1","peerName":"Bot","lastMessageAt":"2026-11-02T10:00:00Z","lastMessagePreview":"yo"}]"#
let unreadJSON = #"{"channels":{"c1":{"unreadCount":2,"hasMention":true},"d1":{"unreadCount":1,"hasMention":false}},"threadUnread":{}}"#

@MainActor
func listStore(_ core: TestCore) -> ChannelListStore {
    ChannelListStore(api: core.api, serverId: "srv-1", currentUserId: "u-1")
}

@MainActor
func conversationStore(_ core: TestCore, readOnly: Bool = false, channelId: String = "c1") -> ConversationStore {
    ConversationStore(channelId: channelId, kind: .channel, title: "general", currentUserId: "u-1", api: core.api, preferences: .inMemory(readOnly: readOnly))
}

/// Records joins and leaves; delivers scripted events.
final class FakeRealtime: RealtimeSource, @unchecked Sendable {
    private let lock = NSLock()
    private var joined: [String] = []
    private var left: [String] = []
    private var checked = 0
    private var subscribedAgents: [[String]] = []
    private var unsubscribedAgents: [[String]] = []
    private var continuation: AsyncStream<RealtimeEvent>.Continuation?

    var joins: [String] { lock.withLock { joined } }
    var leaves: [String] { lock.withLock { left } }
    var checks: Int { lock.withLock { checked } }
    var agentSubscribes: [[String]] { lock.withLock { subscribedAgents } }
    var agentUnsubscribes: [[String]] { lock.withLock { unsubscribedAgents } }

    func joinChannel(_ channelId: String) async { lock.withLock { joined.append(channelId) } }
    func leaveChannel(_ channelId: String) async { lock.withLock { left.append(channelId) } }
    func subscribeAgentActivity(_ agentIds: [String]) async { lock.withLock { subscribedAgents.append(agentIds) } }
    func unsubscribeAgentActivity(_ agentIds: [String]) async { lock.withLock { unsubscribedAgents.append(agentIds) } }

    func events() async -> AsyncStream<RealtimeEvent> {
        let (stream, continuation) = AsyncStream<RealtimeEvent>.makeStream()
        lock.withLock { self.continuation = continuation }
        return stream
    }

    func statuses() async -> AsyncStream<RealtimeStatus> {
        AsyncStream { $0.yield(.connected(sid: "s")) }
    }

    func start() async {}
    func stop(reason: String) async {}
    func reconnectNow() async {}
    func checkConnection() async { lock.withLock { checked += 1 } }

    func push(_ event: RealtimeEvent) {
        _ = lock.withLock { continuation }?.yield(event)
    }
}

// MARK: Home list

@MainActor
struct ChannelListStoreTests {
    @Test func loadsAndOrdersMentionsThenUnreadThenRecent() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET channels", .json(200, channelsJSON))
        core.server.on("GET channels/dm", .json(200, dmsJSON))
        core.server.on("GET channels/unread", .json(200, unreadJSON))
        let store = listStore(core)
        await store.load()
        #expect(store.phase == .loaded)
        // Archived and unjoined channels are not listed.
        #expect(store.rows.map(\.id) == ["c1", "d1", "c2"])
        #expect(store.rows.map(\.priority) == [.mention, .unread, .quiet])
        #expect(store.mentionCount == 1)
        #expect(store.attentionCount == 2)
        #expect(store.row(id: "d1")?.title == "Bot")
    }

    @Test func aDMWithYourselfSaysSo() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET channels", .json(200, "[]"))
        core.server.on("GET channels/dm", .json(200, #"[{"id":"d1","name":"dm-1","type":"dm","peerType":"agent","peerId":"a1","peerName":"Bot"},{"id":"d2","name":"dm-2","type":"dm","peerType":"user","peerId":"u-1","peerName":"xin","peerDisplayName":"XIN"}]"#))
        core.server.on("GET channels/unread", .json(200, #"{"channels":{},"threadUnread":{}}"#))
        let store = listStore(core)
        await store.load()
        let suffix = L10n.t("member_label_you_suffix", "(you)")
        // The plain name stays the row's title (order, identifiers, initials).
        #expect(store.row(id: "d2")?.title == "XIN")
        #expect(store.row(id: "d2")?.isSelf == true)
        #expect(store.row(id: "d2")?.displayTitle.hasPrefix("XIN") == true)
        #expect(store.row(id: "d2")?.displayTitle.hasSuffix(suffix) == true)
        #expect(store.directMessages.last?.displayTitle(currentUserId: "u-1") == store.row(id: "d2")?.displayTitle)
        #expect(store.row(id: "d1")?.isSelf == false)
        #expect(store.row(id: "d1")?.displayTitle == "Bot")
    }

    @Test func unreadFailureKeepsListsAndMarksStale() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET channels", .json(200, channelsJSON))
        core.server.on("GET channels/dm", .json(200, dmsJSON))
        core.server.on("GET channels/unread", .json(500, "{}"))
        let store = listStore(core)
        await store.load()
        #expect(store.phase == .loaded)
        #expect(store.unreadIsStale)
    }

    @Test func listFailureIsShownWhenEmpty() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET channels", .json(500, "{}"))
        core.server.on("GET channels/dm", .json(200, dmsJSON))
        core.server.on("GET channels/unread", .json(200, unreadJSON))
        let store = listStore(core)
        await store.load()
        if case .failed = store.phase {} else { Issue.record("expected failed, got \(store.phase)") }
    }

    @Test func readStateIsVersionGated() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET channels", .json(200, channelsJSON))
        core.server.on("GET channels/dm", .json(200, dmsJSON))
        core.server.on("GET channels/unread", .json(200, unreadJSON))
        let store = listStore(core)
        await store.load()
        // c1 holds version 3: an older or equal version is stale.
        store.applyReadState(readUpdate(#"{"serverId":"srv-1","scopeId":"c1","maxReadSeq":20,"readStateVersion":3,"unreadCount":0}"#))
        #expect(store.row(id: "c1")?.unreadCount == 2)
        store.applyReadState(readUpdate(#"{"serverId":"srv-1","scopeId":"c1","maxReadSeq":20,"readStateVersion":4,"unreadCount":0}"#))
        #expect(store.row(id: "c1")?.unreadCount == 0)
        #expect(store.row(id: "c1")?.hasMention == false)
        #expect(store.row(id: "c1")?.maxReadSeq == 20)
        // Another server's event is ignored.
        store.applyReadState(readUpdate(#"{"serverId":"srv-2","scopeId":"c1","readStateVersion":9,"unreadCount":5}"#))
        #expect(store.row(id: "c1")?.unreadCount == 0)
    }

    /// Read part way on another device, the event without a count: not zero, the server is asked.
    @Test func aPartialReadElsewhereKeepsTheCountUntilTheServerAnswers() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET channels", .json(200, channelsJSON))
        core.server.on("GET channels/dm", .json(200, dmsJSON))
        core.server.on("GET channels/unread", replies: [
            .json(200, unreadJSON),
            .json(200, #"{"channels":{"c1":{"unreadCount":1,"hasMention":false,"readState":{"readStateVersion":4,"maxReadSeq":20}}},"threadUnread":{}}"#),
            // An answer computed before that read.
            .json(200, #"{"channels":{"c1":{"unreadCount":2,"hasMention":true,"readState":{"readStateVersion":3,"maxReadSeq":10}}},"threadUnread":{}}"#),
        ])
        let store = listStore(core)
        await store.load()
        store.applyReadState(readUpdate(#"{"serverId":"srv-1","scopeId":"c1","maxReadSeq":20,"readStateVersion":4}"#))
        #expect(store.row(id: "c1")?.unreadCount == 2)
        store.unreadRefresh.cancel()
        await store.refreshUnread()
        #expect(store.row(id: "c1")?.unreadCount == 1)
        #expect(store.row(id: "c1")?.hasMention == false)
        await store.refreshUnread()
        #expect(store.row(id: "c1")?.unreadCount == 1)
    }

    /// The summary after a read elsewhere fails, then is older than the read, then has it.
    @Test func anUnsettledReadElsewhereIsAskedForUntilTheSummaryHasIt() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET channels", .json(200, channelsJSON))
        core.server.on("GET channels/dm", .json(200, dmsJSON))
        let old = #"{"channels":{"c1":{"unreadCount":2,"hasMention":false,"readState":{"readStateVersion":3,"maxReadSeq":"10"}}},"threadUnread":{}}"#
        core.server.on("GET channels/unread", replies: [
            .json(200, old), .json(500, "{}"), .json(200, old),
            .json(200, #"{"channels":{"c1":{"unreadCount":1,"hasMention":false,"readState":{"readStateVersion":4,"maxReadSeq":"20"}}},"threadUnread":{}}"#),
        ])
        let store = listStore(core)
        store.awaitedReads.delays = [.milliseconds(10), .milliseconds(10), .milliseconds(10)]
        await store.load()
        store.applyReadState(readUpdate(#"{"serverId":"srv-1","scopeId":"c1","maxReadSeq":20,"readStateVersion":4}"#))
        store.unreadRefresh.cancel()
        await store.refreshUnread()
        #expect(await eventually { await MainActor.run { store.row(id: "c1")?.unreadCount == 1 } })
        #expect(store.awaitedReads.isEmpty)
        #expect(core.server.count("GET channels/unread") == 4)
    }

    /// The newest seq comes with the summary, before any live message.
    @Test func aReadPastTheSummarysNewestMessageClearsAtOnce() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET channels", .json(200, channelsJSON))
        core.server.on("GET channels/dm", .json(200, dmsJSON))
        core.server.on("GET channels/unread", .json(200, #"{"channels":{"c1":{"unreadCount":2,"hasMention":true,"readState":{"kind":"present","readStateVersion":3,"maxReadSeq":"10","latestActivity":{"messageId":"m","seq":"30"}}}},"threadUnread":{}}"#))
        let store = listStore(core)
        await store.load()
        store.applyReadState(readUpdate(#"{"serverId":"srv-1","scopeId":"c1","maxReadSeq":29,"readStateVersion":4}"#))
        #expect(store.row(id: "c1")?.unreadCount == 2)
        store.applyReadState(readUpdate(#"{"serverId":"srv-1","scopeId":"c1","maxReadSeq":30,"readStateVersion":5}"#))
        #expect(store.row(id: "c1")?.unreadCount == 0)
        #expect(store.row(id: "c1")?.hasMention == false)
        #expect(store.awaitedReads.isEmpty)
        store.unreadRefresh.cancel()
    }

    /// The write for seq 30 lands after message 31 came in: 31 stays unread.
    @Test func aLateReadDoesNotClearANewerMessage() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET channels", .json(200, channelsJSON))
        core.server.on("GET channels/dm", .json(200, dmsJSON))
        core.server.on("GET channels/unread", .json(200, #"{"channels":{},"threadUnread":{}}"#))
        let store = listStore(core)
        await store.load()
        store.noteMessage(makeMessage(messageJSON(id: "m1", seq: 30, channelId: "c1")), viewing: false)
        let asked = store.newestSeq("c1")
        store.noteMessage(makeMessage(messageJSON(id: "m2", seq: 31, channelId: "c1")), viewing: false)
        store.noteLocallyRead(channelId: "c1", seq: 30)
        #expect(store.row(id: "c1")?.unreadCount == 2)
        #expect(store.unreadRefresh.isPending)
        store.noteLocallyReadAll(channelId: "c1", newest: asked)
        #expect(store.row(id: "c1")?.unreadCount == 2)
        store.noteLocallyRead(channelId: "c1", seq: 31)
        #expect(store.row(id: "c1")?.unreadCount == 0)
        store.noteMessage(makeMessage(messageJSON(id: "m3", seq: 32, channelId: "c1")), viewing: false)
        store.noteLocallyReadAll(channelId: "c1", newest: store.newestSeq("c1"))
        #expect(store.row(id: "c1")?.unreadCount == 0)
        store.unreadRefresh.cancel()
    }

    @Test func aReadPastTheNewestMessageClearsAtOnceWithoutACount() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET channels", .json(200, channelsJSON))
        core.server.on("GET channels/dm", .json(200, dmsJSON))
        core.server.on("GET channels/unread", .json(200, unreadJSON))
        let store = listStore(core)
        await store.load()
        store.noteMessage(makeMessage(messageJSON(id: "m1", seq: 30, channelId: "c1")), viewing: false)
        store.applyReadState(readUpdate(#"{"serverId":"srv-1","scopeId":"c1","maxReadSeq":29,"readStateVersion":4}"#))
        #expect(store.row(id: "c1")?.unreadCount == 3)
        store.applyReadState(readUpdate(#"{"serverId":"srv-1","scopeId":"c1","maxReadSeq":30,"readStateVersion":5}"#))
        #expect(store.row(id: "c1")?.unreadCount == 0)
        store.unreadRefresh.cancel()
    }

    @Test func liveMessagesCountUnlessMineOrViewedOrAlreadyRead() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET channels", .json(200, channelsJSON))
        core.server.on("GET channels/dm", .json(200, dmsJSON))
        core.server.on("GET channels/unread", .json(200, #"{"channels":{},"threadUnread":{}}"#))
        let store = listStore(core)
        await store.load()
        store.noteMessage(makeMessage(messageJSON(id: "m1", seq: 30, channelId: "c2")), viewing: false)
        #expect(store.row(id: "c2")?.unreadCount == 1)
        store.noteMessage(makeMessage(messageJSON(id: "m2", seq: 31, channelId: "c2", senderId: "u-1")), viewing: false)
        #expect(store.row(id: "c2")?.unreadCount == 1)
        store.noteMessage(makeMessage(messageJSON(id: "m3", seq: 32, channelId: "c2")), viewing: true)
        #expect(store.row(id: "c2")?.unreadCount == 1)
        // c1 has read up to seq 10.
        store.noteMessage(makeMessage(messageJSON(id: "m4", seq: 9, channelId: "c1")), viewing: false)
        #expect(store.row(id: "c1")?.unreadCount == 0)
        let mention = #"[{"type":"user","id":"u-1","name":"Person"}]"#
        store.noteMessage(makeMessage(messageJSON(id: "m5", seq: 33, channelId: "c1", mentions: mention)), viewing: false)
        #expect(store.row(id: "c1")?.priority == .mention)
        #expect(store.rows.first?.id == "c1")
        // DM preview follows the newest message.
        store.noteMessage(makeMessage(messageJSON(id: "m6", seq: 34, channelId: "d1", content: "latest")), viewing: false)
        #expect(store.row(id: "d1")?.preview == "latest")
    }

    @Test func channelUpdateUpsertsFullRowsOfThisServer() async {
        let core = TestCore(session: sampleSession())
        let store = listStore(core)
        let raw = JSONValue.parse(Data(#"{"channel":{"id":"c9","name":"new","type":"channel","joined":true,"serverId":"srv-1"}}"#.utf8))!
        await store.applyChannelUpdate(channelId: "c9", raw: raw)
        #expect(store.row(id: "c9")?.title == "new")
        let foreign = JSONValue.parse(Data(#"{"channel":{"id":"c8","name":"x","type":"channel","joined":true,"serverId":"srv-2"}}"#.utf8))!
        await store.applyChannelUpdate(channelId: "c8", raw: foreign)
        #expect(store.row(id: "c8") == nil)
    }
}

// MARK: Conversation

@MainActor
struct ConversationStoreTests {
    @Test func loadsLatestThenOlderPages() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/channel/c1") { request, _ in
            if request.query["before"] == "3" { return .json(200, pageJSON([messageJSON(id: "m1", seq: 1), messageJSON(id: "m2", seq: 2)])) }
            return .json(200, pageJSON([messageJSON(id: "m4", seq: 4), messageJSON(id: "m3", seq: 3)]))
        }
        let store = conversationStore(core)
        store.pageSize = 2
        await store.start()
        #expect(store.messages.map(\.id) == ["m3", "m4"])
        #expect(store.hasOlder)
        await store.loadOlder()
        #expect(store.messages.map(\.id) == ["m1", "m2", "m3", "m4"])
        #expect(store.hasOlder)
    }

    @Test func liveMessagesAppendOnceAndUpdatesReplace() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/channel/c1", .json(200, pageJSON([messageJSON(id: "m1", seq: 1)])))
        let store = conversationStore(core)
        await store.start()
        store.receive(makeMessage(messageJSON(id: "m2", seq: 2)))
        store.receive(makeMessage(messageJSON(id: "m2", seq: 2)))
        store.receive(makeMessage(messageJSON(id: "x", seq: 3, channelId: "other")))
        #expect(store.messages.map(\.id) == ["m1", "m2"])
        store.applyUpdate(makeMessage(messageJSON(id: "m1", seq: 1, content: "", extra: #","deletedAt":"2026-11-02T00:00:00Z""#)))
        #expect(store.message(id: "m1")?.isDeleted == true)
    }

    @Test func optimisticSendIsReplacedByTheServerCopy() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/channel/c1", .json(200, pageJSON([messageJSON(id: "m1", seq: 1)])))
        core.server.on("POST v2/messages") { request, _ in
            let randomId = request.json?["randomId"]?.stringValue ?? ""
            return .json(201, #"{"message":\#(messageJSON(id: "m2", seq: 2, senderId: "u-1", content: "hello", randomId: randomId))}"#)
        }
        let store = conversationStore(core)
        await store.start()
        await store.send("  hello ")
        #expect(store.pending.isEmpty)
        #expect(store.messages.map(\.id) == ["m1", "m2"])
        let sent = core.server.requests("POST v2/messages").first?.json
        #expect(sent?["content"]?.stringValue == "hello")
        #expect(sent?["randomId"]?.stringValue?.hasPrefix("ios-") == true)
        // The socket echo of the same message does not duplicate it.
        store.receive(store.messages[1])
        #expect(store.messages.count == 2)
    }

    @Test func enqueuedRowShowsAtOnceAsSendingThenTurnsIntoTheServerCopy() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/channel/c1", .json(200, pageJSON([messageJSON(id: "m1", seq: 1)])))
        core.server.on("POST v2/messages") { request, _ in
            let randomId = request.json?["randomId"]?.stringValue ?? ""
            return .json(201, #"{"message":\#(messageJSON(id: "m2", seq: 2, senderId: "u-1", content: "hello", randomId: randomId))}"#)
        }
        let store = conversationStore(core)
        await store.start()
        // On the tap: the row is there, sending, before any request.
        let randomId = store.enqueue("hello") ?? ""
        #expect(!randomId.isEmpty)
        #expect(store.pending.map(\.randomId) == [randomId])
        #expect(store.pending.first?.state == .sending)
        #expect(core.server.count("POST v2/messages") == 0)
        await store.deliver(randomId, attachmentIds: [])
        #expect(store.pending.isEmpty)
        #expect(store.messages.map(\.id) == ["m1", "m2"])
        #expect(core.server.requests("POST v2/messages").first?.json?["randomId"]?.stringValue == randomId)
        // The socket copy of the same message does not add a second row.
        store.receive(makeMessage(messageJSON(id: "m2", seq: 2, senderId: "u-1", content: "hello", randomId: randomId)))
        #expect(store.messages.map(\.id) == ["m1", "m2"])
        #expect(store.pending.isEmpty)
    }

    @Test func socketCopyBeforeTheAnswerReplacesThePendingRowOnce() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/channel/c1", .json(200, pageJSON([])))
        let store = conversationStore(core)
        await store.start()
        let randomId = store.enqueue("hello") ?? ""
        store.receive(makeMessage(messageJSON(id: "m2", seq: 2, senderId: "u-1", content: "hello", randomId: randomId)))
        #expect(store.pending.isEmpty)
        #expect(store.messages.map(\.id) == ["m2"])
    }

    @Test func filesOnlySendWithNoUploadedFileStaysAsFailed() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/channel/c1", .json(200, pageJSON([])))
        let store = conversationStore(core)
        await store.start()
        let randomId = store.enqueue("", hasAttachments: true, attachmentNames: ["a.png"]) ?? ""
        #expect(store.pending.first?.attachmentNames == ["a.png"])
        await store.deliver(randomId, attachmentIds: [])
        #expect(store.pending.first?.state == .failed(ConversationStore.uploadFailedText))
        #expect(store.pending.first?.attachmentNames == ["a.png"])
        #expect(core.server.count("POST v2/messages") == 0)
    }

    /// The server refuses a blank `content` (`content_required`) even with files, so a files-only
    /// send carries the web client's "[N attachments]" body; text is sent as typed.
    @Test func filesOnlySendCarriesANonBlankContent() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/channel/c1", .json(200, pageJSON([])))
        core.server.on("POST v2/messages") { request, _ in
            let content = request.json?["content"]?.stringValue ?? ""
            guard !content.trimmingCharacters(in: .whitespaces).isEmpty else {
                return .json(400, #"{"error":"Message content is required","code":"content_required"}"#)
            }
            let randomId = request.json?["randomId"]?.stringValue ?? ""
            return .json(201, #"{"message":\#(messageJSON(id: "m2", seq: 2, senderId: "u-1", content: content, randomId: randomId))}"#)
        }
        let store = conversationStore(core)
        await store.start()
        let randomId = store.enqueue("", hasAttachments: true, attachmentNames: ["a.png", "b.png"]) ?? ""
        // The pending row itself shows no text.
        #expect(store.pending.first?.content == "")
        await store.deliver(randomId, attachmentIds: ["att-1", "att-2"])
        #expect(store.pending.isEmpty)
        let sent = core.server.requests("POST v2/messages").first?.json
        let content = sent?["content"]?.stringValue ?? ""
        #expect(content.hasPrefix("[2 "))
        #expect(sent?["attachmentIds"]?.arrayValue?.compactMap(\.stringValue) == ["att-1", "att-2"])
        #expect(ConversationStore.wireContent("hi", attachmentCount: 2) == "hi")
        #expect(ConversationStore.wireContent("", attachmentCount: 0) == "")
    }

    /// Rows hide the files-only body, ours or the web's, only when the message has that many files.
    @Test func attachmentsOnlyBodyIsRecognisedWithItsFiles() {
        #expect(ConversationStore.isAttachmentsOnlyBody(ConversationStore.wireContent("", attachmentCount: 2), attachmentCount: 2))
        #expect(ConversationStore.isAttachmentsOnlyBody("[1 attachment]", attachmentCount: 1))
        #expect(ConversationStore.isAttachmentsOnlyBody("[3 attachments]", attachmentCount: 3))
        #expect(ConversationStore.isAttachmentsOnlyBody("[2 个附件]", attachmentCount: 2))
        #expect(!ConversationStore.isAttachmentsOnlyBody("[1 attachment]", attachmentCount: 0))
        #expect(!ConversationStore.isAttachmentsOnlyBody("[2 attachments]", attachmentCount: 1))
        #expect(!ConversationStore.isAttachmentsOnlyBody("[1 attachment] see this", attachmentCount: 1))
        #expect(!ConversationStore.isAttachmentsOnlyBody("[two attachments]", attachmentCount: 2))
    }

    /// One-line previews show the files-only body without brackets, from the existing a11y keys.
    @Test func previewsReadTheFilesOnlyBodyWithoutBrackets() {
        #expect(PlainText.preview("[1 attachment]") == "1 attachment")
        #expect(PlainText.preview("[3 attachments]") == "3 attachments")
        #expect(PlainText.preview(" [2 个附件] ") == "2 attachments")
        #expect(PlainText.preview("[1 attachment] and more") == "[1 attachment] and more")
        #expect(PlainText.preview("hello") == "hello")
    }

    @Test func failedSendStaysPendingAndRetriesWithTheSameRandomId() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/channel/c1", .json(200, pageJSON([])))
        core.server.on("POST v2/messages", replies: [.json(500, #"{"error":"boom"}"#), .json(500, #"{"error":"boom"}"#)])
        let store = conversationStore(core)
        await store.start()
        await store.send("hello")
        #expect(store.pending.count == 1)
        guard let item = store.pending.first, case .failed = item.state else {
            Issue.record("expected a failed pending send")
            return
        }
        // A message:new carrying the randomId confirms it.
        store.receive(makeMessage(messageJSON(id: "m9", seq: 9, senderId: "u-1", content: "hello", randomId: item.randomId)))
        #expect(store.pending.isEmpty)
        #expect(store.messages.map(\.id) == ["m9"])
    }

    @Test func readOnlyBlocksSendReactionsAndReadReceipts() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/channel/c1", .json(200, pageJSON([messageJSON(id: "m1", seq: 1)])))
        let store = conversationStore(core, readOnly: true)
        await store.start()
        store.isVisible = true
        await store.send("hello")
        await store.toggleReaction("👍", on: "m1")
        await store.markReadIfNeeded()
        #expect(store.pending.isEmpty)
        #expect(store.errorMessage == StoreError.readOnly.errorDescription)
        #expect(core.server.count("POST v2/messages") == 0)
        #expect(core.server.count("POST messages/m1/reactions") == 0)
        #expect(core.server.count("POST channels/c1/read") == 0)
    }

    @Test func marksReadOnlyWhenVisible() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/channel/c1", .json(200, pageJSON([messageJSON(id: "m1", seq: 5)])))
        core.server.on("POST channels/c1/read", .json(200, "{}"))
        let store = conversationStore(core)
        var reads: [Int64] = []
        store.onRead = { _, seq in reads.append(seq) }
        await store.start()
        await store.markReadIfNeeded()
        #expect(core.server.count("POST channels/c1/read") == 0)
        store.isVisible = true
        await store.markReadIfNeeded()
        #expect(core.server.requests("POST channels/c1/read").first?.json?["seq"]?.int64Value == 5)
        #expect(reads == [5])
        store.markReadCoalescer.cancel()
    }

    /// A message that comes in while the receipt is on its way gets its own.
    @Test func aMessageDuringAReadReceiptIsReadAfterIt() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/channel/c1", .json(200, pageJSON([messageJSON(id: "m1", seq: 5)])))
        core.server.on("POST channels/c1/read", .json(200, "{}"))
        let store = conversationStore(core)
        store.markReadCoalescer.delay = .zero
        await store.start()
        core.server.latency = 0.1
        store.isVisible = true
        #expect(await eventually { core.server.count("POST channels/c1/read") == 1 })
        store.receive(makeMessage(messageJSON(id: "m2", seq: 6)))
        #expect(await eventually { await MainActor.run { store.lastReadSeq == 6 } })
        #expect(core.server.requests("POST channels/c1/read").map { $0.json?["seq"]?.int64Value } == [5, 6])
    }

    /// Marked unread (Home, Activity) while the receipt is on its way: it does not read as read.
    @Test func aReadReceiptOvertakenByMarkUnreadSaysNothing() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/channel/c1", .json(200, pageJSON([messageJSON(id: "m1", seq: 5)])))
        core.server.on("POST channels/c1/read", .json(200, "{}"))
        let store = conversationStore(core)
        store.markReadCoalescer.delay = .seconds(60)
        var reads: [Int64] = []
        store.onRead = { _, seq in reads.append(seq) }
        await store.start()
        store.isVisible = true
        core.server.latency = 0.1
        let receipt = Task { await store.markReadIfNeeded() }
        #expect(await eventually { core.server.count("POST channels/c1/read") == 1 })
        _ = store.readWrites.ask("c1", read: false)
        await receipt.value
        #expect(reads.isEmpty)
        await store.markReadIfNeeded()
        #expect(reads == [5])
        store.markReadCoalescer.cancel()
    }

    @Test func aFailedReadReceiptIsSentAgainABoundedNumberOfTimes() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/channel/c1", .json(200, pageJSON([messageJSON(id: "m1", seq: 5)])))
        core.server.on("POST channels/c1/read", replies: [.json(500, "{}"), .json(200, "{}"), .json(500, "{}")])
        let store = conversationStore(core)
        store.markReadCoalescer.delay = .zero
        store.markReadRetryDelays = [.milliseconds(10), .milliseconds(10)]
        await store.start()
        store.isVisible = true
        #expect(await eventually { await MainActor.run { store.lastReadSeq == 5 } })
        #expect(core.server.count("POST channels/c1/read") == 2)
        store.receive(makeMessage(messageJSON(id: "m2", seq: 6)))
        #expect(await eventually { core.server.count("POST channels/c1/read") == 5 })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(core.server.count("POST channels/c1/read") == 5)
        #expect(store.lastReadSeq == 5)
    }

    @Test func agentTypingLinesStartEndAndClearOnMessage() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/channel/c1", .json(200, pageJSON([])))
        let store = conversationStore(core)
        await store.start()
        store.applyTyping(AgentTyping(agentId: "a1", serverId: "srv-1", channelId: "c1", callId: "k1", isStart: true))
        store.applyTyping(AgentTyping(agentId: "a2", serverId: "srv-1", channelId: "c1", callId: "k2", isStart: true))
        // A thread line does not show in the channel.
        store.applyTyping(AgentTyping(agentId: "a3", serverId: "srv-1", channelId: "c1", parentMessageId: "p", callId: "k3", isStart: true))
        #expect(store.typingAgentIds == ["a1", "a2"])
        store.applyTyping(AgentTyping(agentId: "a2", serverId: "srv-1", channelId: "c1", callId: "k2", isStart: false))
        // An ended line stays a moment, for the reply to take its place (build 6 §6).
        #expect(store.typingAgentIds == ["a1", "a2"])
        let ended = Date()
        store.now = { ended.addingTimeInterval(ConversationStore.typingLinger + 0.1) }
        store.pruneTyping()
        #expect(store.typingAgentIds == ["a1"])
        store.receive(makeMessage(messageJSON(id: "m1", seq: 1, senderId: "a1", senderType: "agent")))
        #expect(store.typingAgentIds.isEmpty)
    }

    @Test func anExpiredTypingLineLingersForItsReply() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/channel/c1", .json(200, pageJSON([])))
        let store = conversationStore(core)
        await store.start()
        let started = Date()
        store.now = { started }
        store.applyTyping(AgentTyping(agentId: "a1", serverId: "srv-1", channelId: "c1", callId: "k1", isStart: true))
        // Its keep-alive ran out (no end): it stays a moment more.
        let expired = started.addingTimeInterval(AgentTyping.ttl + 0.1)
        store.now = { expired }
        store.pruneTyping()
        #expect(store.typingAgentIds == ["a1"])
        store.now = { expired.addingTimeInterval(ConversationStore.typingLinger + 0.1) }
        store.pruneTyping()
        #expect(store.typingAgentIds.isEmpty)
    }

    @Test func anEndedTypingLineGoesWithItsReply() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/channel/c1", .json(200, pageJSON([])))
        let store = conversationStore(core)
        await store.start()
        store.applyTyping(AgentTyping(agentId: "a1", serverId: "srv-1", channelId: "c1", callId: "k1", isStart: true))
        store.applyTyping(AgentTyping(agentId: "a1", serverId: "srv-1", channelId: "c1", callId: "k1", isStart: false))
        #expect(store.typingAgentIds == ["a1"])
        store.receive(makeMessage(messageJSON(id: "m1", seq: 1, senderId: "a1", senderType: "agent")))
        #expect(store.typingAgentIds.isEmpty)
        #expect(store.messages.map(\.id) == ["m1"])
    }

    @Test func streamedTextIsAppliedAtMostTenTimesASecond() async throws {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/channel/c1", .json(200, pageJSON([messageJSON(id: "m1", seq: 1, content: "a")])))
        let store = conversationStore(core)
        await store.start()
        store.applyUpdate(makeMessage(messageJSON(id: "m1", seq: 1, content: "ab")))
        #expect(store.message(id: "m1")?.content == "ab")
        store.applyUpdate(makeMessage(messageJSON(id: "m1", seq: 1, content: "abc")))
        store.applyUpdate(makeMessage(messageJSON(id: "m1", seq: 1, content: "abcd")))
        // Held for its turn; the latest copy wins.
        #expect(store.message(id: "m1")?.content == "ab")
        try await Task.sleep(for: .milliseconds(250))
        #expect(store.message(id: "m1")?.content == "abcd")
    }

    @Test func threadUpdatesCountRepliesUnderHeldParents() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/channel/c1", .json(200, pageJSON([messageJSON(id: "m1", seq: 1)])))
        let store = conversationStore(core)
        await store.start()
        let update = try! RaftJSON.decode(ThreadUpdate.self, from: Data(#"{"parentMessageId":"m1","threadChannelId":"t1","replyCount":3,"lastReplyAt":"2026-11-02T00:00:00Z","participantIds":["u-2"]}"#.utf8))
        store.applyThreadUpdate(update)
        #expect(store.threads["m1"]?.replyCount == 3)
        #expect(store.threads["m1"]?.threadChannelId == "t1")
    }
}

// MARK: Thread and Activity

@MainActor
struct ThreadAndActivityStoreTests {
    @Test func threadLoadsRepliesAndJoinsItsRoom() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/channel/t1", .json(200, pageJSON([messageJSON(id: "r1", seq: 7, channelId: "t1")])))
        let realtime = FakeRealtime()
        let workspace = Workspace(serverId: "srv-1", currentUserId: "u-1", api: core.api, preferences: .inMemory(readOnly: true), realtime: realtime)
        let parent = makeMessage(messageJSON(id: "p1", seq: 1))
        let store = workspace.thread(for: ThreadRef(parentChannelId: "c1", parentMessageId: "p1", threadChannelId: "t1", title: "general", parent: parent))
        await store.start()
        #expect(store.replies?.messages.map(\.id) == ["r1"])
        #expect(realtime.joins == ["t1"])
        await store.stop()
        #expect(realtime.leaves == ["t1"])
    }

    @Test func threadWithoutRepliesDoesNotCreateOneUntilSending() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET channels/c1/threads", .json(200, "{}"))
        let workspace = Workspace(serverId: "srv-1", currentUserId: "u-1", api: core.api, preferences: .inMemory(readOnly: true), realtime: FakeRealtime())
        let store = workspace.thread(for: ThreadRef(parentChannelId: "c1", parentMessageId: "p1", title: "general", parent: makeMessage(messageJSON(id: "p1", seq: 1))))
        await store.start()
        #expect(store.phase == .loaded)
        #expect(store.replies == nil)
        await store.sendReply("hi")
        #expect(core.server.count("POST channels/c1/threads") == 0)
        #expect(store.errorMessage == StoreError.readOnly.errorDescription)
    }

    /// The first reply creates the thread after the page was left (a long upload), or while it is open.
    @Test(arguments: [false, true])
    func aThreadCreatedByAFirstReplyIsVisibleOnlyWhileItsPageIs(staysOpen: Bool) async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET channels/c1/threads", .json(200, "{}"))
        core.server.on("POST channels/c1/threads", .json(201, #"{"threadChannelId":"t1","parentMessageId":"p1","created":true}"#))
        core.server.on("GET messages/channel/t1", .json(200, pageJSON([])))
        core.server.on("POST channels/t1/read", .json(200, "{}"))
        core.server.on("POST v2/messages") { request, _ in
            let randomId = request.json?["randomId"]?.stringValue ?? ""
            return .json(201, #"{"message":\#(messageJSON(id: "r1", seq: 1, channelId: "t1", senderId: "u-1", content: "hi", randomId: randomId))}"#)
        }
        let workspace = Workspace(serverId: "srv-1", currentUserId: "u-1", api: core.api, preferences: .inMemory(readOnly: false), realtime: FakeRealtime())
        let store = workspace.thread(for: ThreadRef(parentChannelId: "c1", parentMessageId: "p1", title: "general", parent: makeMessage(messageJSON(id: "p1", seq: 1))))
        store.isOnScreen = true
        await store.start()
        let randomId = store.enqueueReply("hi") ?? ""
        if !staysOpen { store.isOnScreen = false }
        await store.deliverReply(randomId, attachmentIds: [])
        #expect(store.replies?.messages.map(\.id) == ["r1"])
        #expect(store.replies?.isVisible == staysOpen)
        store.isOnScreen = false
        #expect(store.replies?.isVisible == false)
    }

    @Test func firstReplyShowsAtOnceThenCreatesTheThreadAndBecomesTheServerCopy() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET channels/c1/threads", .json(200, "{}"))
        core.server.on("POST channels/c1/threads", .json(201, #"{"threadChannelId":"t1","parentMessageId":"p1","created":true}"#))
        core.server.on("GET messages/channel/t1", .json(200, pageJSON([])))
        core.server.on("POST v2/messages") { request, _ in
            let randomId = request.json?["randomId"]?.stringValue ?? ""
            return .json(201, #"{"message":\#(messageJSON(id: "r1", seq: 1, channelId: "t1", senderId: "u-1", content: "hi", randomId: randomId))}"#)
        }
        let workspace = Workspace(serverId: "srv-1", currentUserId: "u-1", api: core.api, preferences: .inMemory(readOnly: false), realtime: FakeRealtime())
        let store = workspace.thread(for: ThreadRef(parentChannelId: "c1", parentMessageId: "p1", title: "general", parent: makeMessage(messageJSON(id: "p1", seq: 1))))
        await store.start()
        #expect(store.replies == nil)
        // On the tap: shown, sending, before the thread exists.
        let randomId = store.enqueueReply("hi") ?? ""
        #expect(!randomId.isEmpty)
        #expect(store.pendingBeforeThread.map(\.randomId) == [randomId])
        #expect(store.pendingBeforeThread.first?.state == .sending)
        #expect(core.server.count("POST channels/c1/threads") == 0)
        await store.deliverReply(randomId, attachmentIds: [])
        #expect(core.server.count("POST channels/c1/threads") == 1)
        #expect(store.pendingBeforeThread.isEmpty)
        #expect(store.replies?.pending.isEmpty == true)
        #expect(store.replies?.messages.map(\.id) == ["r1"])
        #expect(core.server.requests("POST v2/messages").first?.json?["randomId"]?.stringValue == randomId)
        #expect(store.isFollowing == true)
        // The socket copy does not add a second row.
        store.replies?.receive(makeMessage(messageJSON(id: "r1", seq: 1, channelId: "t1", senderId: "u-1", content: "hi", randomId: randomId)))
        #expect(store.replies?.messages.map(\.id) == ["r1"])
    }

    @Test func firstReplyWhoseThreadFailsTurnsFailedAndRetries() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET channels/c1/threads", .json(200, "{}"))
        core.server.on("POST channels/c1/threads", .json(500, #"{"error":"boom"}"#))
        core.server.on("GET messages/channel/t1", .json(200, pageJSON([])))
        core.server.on("POST v2/messages") { request, _ in
            let randomId = request.json?["randomId"]?.stringValue ?? ""
            return .json(201, #"{"message":\#(messageJSON(id: "r1", seq: 1, channelId: "t1", senderId: "u-1", content: "hi", randomId: randomId))}"#)
        }
        let workspace = Workspace(serverId: "srv-1", currentUserId: "u-1", api: core.api, preferences: .inMemory(readOnly: false), realtime: FakeRealtime())
        let store = workspace.thread(for: ThreadRef(parentChannelId: "c1", parentMessageId: "p1", title: "general", parent: makeMessage(messageJSON(id: "p1", seq: 1))))
        await store.start()
        await store.sendReply("hi")
        guard let item = store.pendingBeforeThread.first, case .failed = item.state else {
            Issue.record("expected a failed first reply")
            return
        }
        #expect(core.server.count("POST v2/messages") == 0)
        core.server.on("POST channels/c1/threads", .json(201, #"{"threadChannelId":"t1"}"#))
        await store.retryBeforeThread(item.randomId)
        #expect(store.pendingBeforeThread.isEmpty)
        #expect(store.replies?.messages.map(\.id) == ["r1"])
        #expect(core.server.requests("POST v2/messages").first?.json?["randomId"]?.stringValue == item.randomId)
    }

    @Test func taskStatusNoticeReadsAsAMovedTask() {
        let live = SystemNotice.parse(#"🚫 XIN moved #1 "@Betty 你看一下 raft 源码，支持给 agent 配置 skill 与 mcp 吗？" to Closed"#)
        #expect(live == .taskStatus(mover: "XIN", task: "@Betty 你看一下 raft 源码，支持给 agent 配置 skill 与 mcp 吗？", status: "Closed"))
        #expect(live.title == "XIN moved a task to Closed")
        #expect(live.moverFormat == "%1$@ moved a task to Closed")
        #expect(live.preview == "@Betty 你看一下 raft 源码，支持给 agent 配置 skill 与 mcp 吗？")
        #expect(!live.title.contains("🚫") && !live.preview.contains("🚫"))

        // Nobody named: the second form, never an empty name.
        let anonymous = SystemNotice.parse(#"✅ moved #12 "Ship it" to Done."#)
        #expect(anonymous == .taskStatus(mover: nil, task: "Ship it", status: "Done"))
        #expect(anonymous.title == "A task was moved to Done")
        let symbolsOnly = SystemNotice.parse(#"🚫 ✅ moved #3 "x" to Closed"#)
        #expect(symbolsOnly.mover == nil)

        // Quotes inside the title, curly quotes, multi-word names and statuses.
        let quoted = SystemNotice.parse(#"🔄 Ruby Chen moved #7 “Fix "login" bug” to In Progress"#)
        #expect(quoted == .taskStatus(mover: "Ruby Chen", task: #"Fix "login" bug"#, status: "In Progress"))
        #expect(quoted.title == "Ruby Chen moved a task to In progress")

        // A status the app does not know is shown as the server wrote it.
        #expect(SystemNotice.statusName("Blocked by vendor") == "Blocked by vendor")
        #expect(SystemNotice.statusName("in_review") == "In review")
    }

    @Test func otherSystemNoticesFallBackToUpdate() {
        // A server-cut preview (no closing quote and status) does not match.
        let cut = SystemNotice.parse(#"🚫 XIN moved #1 "@Betty 你看一下 raft 源…"#)
        #expect(cut == .other(preview: #"XIN moved #1 "@Betty 你看一下 raft 源…"#))
        #expect(cut.title == "Update")
        #expect(cut.mover == nil)
        let joined = SystemNotice.parse("Ruby joined #general")
        #expect(joined.title == "Update")
        #expect(joined.preview == "Ruby joined #general")
        #expect(SystemNotice.parse(nil).title == "Update")
    }

    @Test func systemNoticesAreFromSystemNotSomeone() throws {
        // A task row's status notice: a "user" sender whose id is "system", no name.
        let task = try RaftJSON.decode(InboxItem.self, from: Data(#"{"kind":"task","threadChannelId":"t2","parentMessageId":"p2","parentChannelId":"c1","parentChannelName":"general","latestActivitySenderId":"system","latestActivitySenderType":"user","latestActivityPreview":"moved #1","unreadCount":0}"#.utf8))
        #expect(ActivityRow.isSystemSender(task))
        #expect(ActivityRow.senderName(task) == L10n.t("ios_activity_system_sender", "System"))
        let unnamed = try RaftJSON.decode(InboxItem.self, from: Data(#"{"kind":"thread","threadChannelId":"t3","parentMessageId":"p3","parentChannelId":"c1","latestActivitySenderId":"u-9","latestActivitySenderType":"user","unreadCount":0}"#.utf8))
        #expect(!ActivityRow.isSystemSender(unnamed))
        #expect(ActivityRow.senderName(unnamed) == L10n.t("ios_activity_someone", "Someone"))
    }

    @Test func taskRowsOpenTheirConversation() async throws {
        // The live shape of a task status row (xin's team, 2026-11-20).
        let json = #"{"items":[{"kind":"task","threadChannelId":"tc1","parentMessageId":null,"parentChannelId":"c1","parentChannelName":"raft-customized","parentChannelType":"channel","parentMessagePreview":"Fix the login","latestActivityPreview":"🚫 XIN moved #1 \"Fix the login\" to Closed","latestActivitySenderType":"user","latestActivitySenderId":"system","latestActivitySenderName":null,"latestActivityMessageId":"n1","latestActivitySeq":"22656055","unreadCount":0,"hasMention":false,"taskId":"k1","taskNumber":1,"taskTitle":"Fix the login","taskStatus":"closed"},{"kind":"task","parentChannelId":"c1","id":"k2","unreadCount":0}],"hasMore":false}"#
        let core = TestCore(session: sampleSession())
        core.server.on("GET channels/inbox", .json(200, json))
        let store = ActivityStore(api: core.api, currentUserId: "u-1")
        await store.load()
        let task = try #require(store.items.first)
        #expect(task.taskNumber == 1 && task.taskTitle == "Fix the login" && task.taskStatus == "closed")
        // The task page by channel and number (§15.8-4).
        #expect(store.route(for: task) == .task(TaskRef(channelId: "c1", number: 1, conversationChannelId: "tc1", channelName: "raft-customized")))
        // No conversation to open: not tappable.
        #expect(store.route(for: store.items[1]) == nil)
    }

    @Test func activityLinesDoNotRepeat() {
        #expect(ActivityRow.repeats("Fix the login", "Fix  the\nlogin"))
        #expect(ActivityRow.repeats("@Betty 你看一下 raft 源…", "@Betty 你看一下 raft 源码，支持吗？"))
        #expect(ActivityRow.repeats("a long question", "a long..."))
        #expect(!ActivityRow.repeats("hi", "hi there"))
        #expect(!ActivityRow.repeats("Fix the login", "Done, merged"))
        #expect(!ActivityRow.repeats("", ""))
    }

    @Test func inboxRowsDecodeAndRoute() async throws {
        let json = #"{"items":[{"kind":"channel","channelId":"c1","channelName":"general","channelType":"channel","lastMessageId":"m5","unreadCount":2,"hasMention":true,"firstMentionMessageId":"m3","readStateVersion":2},{"kind":"thread","threadChannelId":"t1","parentMessageId":"p1","parentChannelId":"c1","parentChannelName":"general","latestActivityPreview":"reply","latestActivityMessageId":"r9","unreadCount":1,"hasMention":false},{"kind":"app","id":"obj-1","unreadCount":0}],"hasMore":false,"totalUnreadCount":3}"#
        let core = TestCore(session: sampleSession())
        core.server.on("GET channels/inbox", .json(200, json))
        let store = ActivityStore(api: core.api, currentUserId: "u-1")
        await store.load()
        #expect(store.items.map(\.id) == ["channel:c1", "thread:t1", "app:obj-1"])
        #expect(store.unreadRowCount == 2)
        #expect(store.route(for: store.items[0]) == .conversation(ConversationRef(channelId: "c1", title: "general", kind: .channel, focusMessageId: "m3")))
        #expect(store.route(for: store.items[1]) == .thread(ThreadRef(parentChannelId: "c1", parentMessageId: "p1", threadChannelId: "t1", title: "general", focusMessageId: "r9")))
        #expect(store.route(for: store.items[2]) == nil)
        store.applyReadState(readUpdate(#"{"scopeId":"c1","readStateVersion":2,"unreadCount":0}"#))
        #expect(store.items[0].unreadCount == 2)
        // No count: it may have been read only part way.
        store.applyReadState(readUpdate(#"{"scopeId":"c1","readStateVersion":99}"#))
        #expect(store.items[0].unreadCount == 2)
        store.applyReadState(readUpdate(#"{"scopeId":"c1","readStateVersion":100,"unreadCount":1}"#))
        #expect(store.items[0].unreadCount == 1)
        store.applyReadState(readUpdate(#"{"scopeId":"t1","readStateVersion":1,"unreadCount":0}"#))
        #expect(store.items[1].unreadCount == 0)
    }
}

// MARK: Workspace routing

@MainActor
struct WorkspaceRoutingTests {
    func makeWorkspace(_ core: TestCore, readOnly: Bool = false) -> (Workspace, FakeRealtime) {
        core.server.on("GET channels", .json(200, channelsJSON))
        core.server.on("GET channels/dm", .json(200, dmsJSON))
        core.server.on("GET channels/unread", .json(200, #"{"channels":{},"threadUnread":{}}"#))
        core.server.on("GET messages/channel/c2", .json(200, pageJSON([messageJSON(id: "m1", seq: 1, channelId: "c2")])))
        let realtime = FakeRealtime()
        return (Workspace(serverId: "srv-1", currentUserId: "u-1", api: core.api, preferences: .inMemory(readOnly: readOnly), realtime: realtime), realtime)
    }

    @Test func socketMessagesReachTheListAndTheOpenConversation() async {
        let core = TestCore(session: sampleSession())
        let (workspace, realtime) = makeWorkspace(core, readOnly: true)
        await workspace.start()
        let store = workspace.conversation(for: ConversationRef(channelId: "c2", title: "random", kind: .channel))
        await store.start()
        realtime.push(.messageNew(makeMessage(messageJSON(id: "m2", seq: 2, channelId: "c2"))))
        #expect(await eventually { await MainActor.run { store.messages.count == 2 } })
        // Read-only: viewing does not read it, so it still counts.
        #expect(workspace.channelList.row(id: "c2")?.unreadCount == 1)
        #expect(workspace.conversation(for: ConversationRef(channelId: "c2", title: "", kind: .channel)) === store)
        await workspace.stop()
    }

    @Test func routesUpdatesTypingReadStateAndNewDMs() async {
        let core = TestCore(session: sampleSession())
        let (workspace, realtime) = makeWorkspace(core)
        await workspace.channelList.load()
        let store = workspace.conversation(for: ConversationRef(channelId: "c2", title: "random", kind: .channel))
        await store.start()
        await workspace.handle(.messageUpdated(makeMessage(messageJSON(id: "m1", seq: 1, channelId: "c2", content: "edited"))))
        #expect(store.message(id: "m1")?.content == "edited")
        await workspace.handle(.agentTyping(AgentTyping(agentId: "a1", serverId: "srv-1", channelId: "c2", callId: "k", isStart: true)))
        await workspace.handle(.agentTyping(AgentTyping(agentId: "a2", serverId: "srv-2", channelId: "c2", callId: "k", isStart: true)))
        #expect(store.typingAgentIds == ["a1"])
        await workspace.handle(.readStateUpdatedBulk([readUpdate(#"{"serverId":"srv-1","scopeId":"c1","readStateVersion":9,"unreadCount":4}"#)]))
        #expect(workspace.channelList.row(id: "c1")?.unreadCount == 4)
        await workspace.handle(.directMessageNew(channelId: "d9"))
        #expect(realtime.joins == ["d9"])
        await workspace.handle(.roomsJoinFailed)
        #expect(workspace.isDegraded)
        await workspace.handle(.roomsJoined)
        #expect(!workspace.isDegraded)
        workspace.channelList.unreadRefresh.cancel()
        workspace.channelList.dmRefresh.cancel()
    }

    @Test func networkMonitorFiresOnlyWhenTheNetworkComesBack() {
        let monitor = NetworkMonitor()
        var restores = 0
        monitor.onRestore = { restores += 1 }
        monitor.update(satisfied: true)
        #expect(restores == 0)
        monitor.update(satisfied: false)
        monitor.update(satisfied: false)
        #expect(restores == 0)
        monitor.update(satisfied: true)
        monitor.update(satisfied: true)
        #expect(restores == 1)
    }

    @Test func networkMonitorSaysWhenTheDeviceMovesToAnotherNetwork() {
        let monitor = NetworkMonitor()
        var restores = 0
        var changes = 0
        monitor.onRestore = { restores += 1 }
        monitor.onChange = { changes += 1 }
        monitor.update(satisfied: true, network: "en0")
        monitor.update(satisfied: true, network: "en0")
        #expect(changes == 0)
        monitor.update(satisfied: true, network: "pdp_ip0")
        #expect(changes == 1)
        // Lost and back elsewhere: the restore covers it.
        monitor.update(satisfied: false, network: "")
        monitor.update(satisfied: true, network: "en0")
        #expect(changes == 1)
        #expect(restores == 1)
    }

    /// A socket that says "connected" is checked too: it may have died while suspended.
    @Test func comingBackChecksTheSocketEvenWhenConnected() async {
        let core = TestCore(session: sampleSession())
        let (workspace, realtime) = makeWorkspace(core)
        await workspace.resumeForeground()
        #expect(realtime.checks == 1)
        workspace.channelList.unreadRefresh.cancel()
    }

    @Test func membershipEventsForThisUserReloadServers() async {
        let core = TestCore(session: sampleSession())
        let (workspace, _) = makeWorkspace(core)
        var calls = 0
        workspace.onMembershipChange = { calls += 1 }
        await workspace.handle(.serverMembership(name: SocketEventName.serverMemberRemoved, serverId: "srv-1", userId: "u-9"))
        await workspace.handle(.serverMembership(name: SocketEventName.serverMemberRemoved, serverId: "srv-1", userId: "u-1"))
        #expect(calls == 1)
    }
}

// MARK: Event decoding

struct StoreEventDecodingTests {
    @Test func decodesAgentTyping() {
        let payload = JSONValue.parse(Data(#"{"agentId":"a1","serverId":"s","channelId":"c","parentMessageId":null,"callId":"k","state":"start","expiresAt":1000}"#.utf8))!
        guard case .agentTyping(let typing) = RealtimeEvent.decode(name: "agent:typing", args: [payload]) else {
            Issue.record("not decoded")
            return
        }
        #expect(typing.isStart && typing.parentMessageId == nil && typing.expiresAtMs == 1000)
        // A far-off or past expiry falls back to the TTL.
        let now = Date(timeIntervalSince1970: 100)
        #expect(typing.deadline(now: now) == now.addingTimeInterval(AgentTyping.ttl))
        let bad = JSONValue.parse(Data(#"{"agentId":"a1","serverId":"s","channelId":"c","callId":"k","state":"maybe"}"#.utf8))!
        if case .agentTyping = RealtimeEvent.decode(name: "agent:typing", args: [bad]) { Issue.record("bad state decoded") }
    }

    @Test func decodesThreadUpdateWithLatestReplyAndJoinFailed() {
        let payload = JSONValue.parse(Data(#"{"parentMessageId":"p","threadChannelId":"t","replyCount":2,"participantIds":["a"],"latestReply":\#(messageJSON(id: "r", seq: 3, channelId: "t"))}"#.utf8))!
        guard case .threadUpdated(let update) = RealtimeEvent.decode(name: "thread:updated", args: [payload]) else {
            Issue.record("not decoded")
            return
        }
        #expect(update.latestReply?.id == "r")
        #expect(update.participantIds == ["a"])
        #expect(RealtimeEvent.decode(name: "rooms:join_failed", args: []) == .roomsJoinFailed)
    }
}

// MARK: Activity read state (mark as read / Mark all read)

@MainActor
struct ActivityReadStateTests {
    static func row(_ id: String, unread: Int, mention: Bool = false, seq: Int64 = 5, at: String = "2026-11-25T10:00:00.000Z") -> String {
        #"{"kind":"channel","channelId":"\#(id)","channelName":"\#(id)","channelType":"channel","lastMessageId":"m\#(seq)","lastMessageAt":"\#(at)","latestActivitySeq":\#(seq),"unreadCount":\#(unread),"hasMention":\#(mention)}"#
    }

    static func page(_ rows: [String]) -> String {
        #"{"items":[\#(rows.joined(separator: ","))],"hasMore":false,"totalUnreadCount":3}"#
    }

    func makeWorkspace(_ core: TestCore) -> Workspace {
        core.server.on("GET channels", .json(200, channelsJSON))
        core.server.on("GET channels/dm", .json(200, dmsJSON))
        core.server.on("GET channels/unread", .json(200, #"{"channels":{},"threadUnread":{}}"#))
        return Workspace(serverId: "srv-1", currentUserId: "u-1", api: core.api, preferences: .inMemory(readOnly: false), realtime: FakeRealtime())
    }

    @Test func markAsReadShowsAtOnceAndSurvivesAStaleReload() async throws {
        let core = TestCore(session: sampleSession())
        let workspace = makeWorkspace(core)
        let stale = Self.page([Self.row("c1", unread: 2, mention: true), Self.row("c2", unread: 1)])
        core.server.on("GET channels/inbox", .json(200, stale))
        await workspace.activity.load()
        #expect(workspace.activity.unreadRowCount == 2)
        core.server.latency = 0.05
        core.server.on("POST channels/c1/read-all", .json(200, "{}"))
        let item = workspace.activity.items[0]
        let write = Task { try await workspace.setActivityRow(item, read: true) }
        // Before the server answers: read, no mention, the badge count down.
        try await Task.sleep(for: .milliseconds(10))
        #expect(workspace.activity.items[0].unreadCount == 0)
        #expect(!workspace.activity.items[0].hasMention)
        #expect(workspace.activity.unreadRowCount == 1)
        try await write.value
        // The reload after the write still says unread: kept read.
        #expect(core.server.count("GET channels/inbox") == 2)
        #expect(workspace.activity.items[0].unreadCount == 0)
        #expect(workspace.activity.unreadRowCount == 1)
        // Realtime-triggered refreshes with the same stale page keep it read too.
        await workspace.activity.load()
        #expect(workspace.activity.items[0].unreadCount == 0)
        // Newer activity in that conversation is real: unread again.
        core.server.on("GET channels/inbox", .json(200, Self.page([Self.row("c1", unread: 1, seq: 6, at: "2026-11-25T10:05:00.000Z"), Self.row("c2", unread: 1)])))
        await workspace.activity.load()
        #expect(workspace.activity.items[0].unreadCount == 1)
    }

    @Test func aFailedWriteRollsBack() async {
        let core = TestCore(session: sampleSession())
        let workspace = makeWorkspace(core)
        core.server.on("GET channels/inbox", .json(200, Self.page([Self.row("c1", unread: 2, mention: true), Self.row("c2", unread: 1)])))
        await workspace.activity.load()
        core.server.on("POST channels/c1/read-all", .json(500, "{}"))
        let item = workspace.activity.items[0]
        await #expect(throws: (any Error).self) { try await workspace.setActivityRow(item, read: true) }
        #expect(workspace.activity.items[0] == item)
        #expect(workspace.activity.unreadRowCount == 2)
        #expect(workspace.activity.localStates.isEmpty)
        // Not re-read: nothing to keep.
        #expect(core.server.count("GET channels/inbox") == 1)
    }

    @Test func underUnreadAReadRowLeavesAndComesBackOnFailure() async {
        let core = TestCore(session: sampleSession())
        let workspace = makeWorkspace(core)
        core.server.on("GET channels/inbox", .json(200, Self.page([Self.row("c1", unread: 2), Self.row("c2", unread: 1)])))
        await workspace.activity.setFilter(.unread)
        let store = workspace.activity
        let first = store.items[0]
        let undo = store.markLocally(first, read: true)
        #expect(store.items.map(\.id) == ["channel:c2"])
        // A stale reload does not bring it back.
        await store.load()
        #expect(store.items.map(\.id) == ["channel:c2"])
        store.undo(undo)
        #expect(store.items.map(\.id) == ["channel:c1", "channel:c2"])
    }

    /// One refused write: the rest still go out, and only the refused one stays unread.
    @Test func markAllReadKeepsGoingPastAFailureAndSaysWhichFailed() async throws {
        let core = TestCore(session: sampleSession())
        let workspace = makeWorkspace(core)
        core.server.on("GET channels", .json(200, channelsJSON))
        core.server.on("GET channels/unread", .json(200, unreadJSON))
        await workspace.channelList.load()
        #expect(workspace.channelList.row(id: "d1")?.unreadCount ?? 0 > 0)
        core.server.on("POST channels/c1/read-all", .json(500, #"{"error":"boom"}"#))
        core.server.on("POST channels/d1/read-all", .json(200, "{}"))
        core.server.on("POST channels/c2/read-all", .json(200, "{}"))
        do {
            try await workspace.markRead(channelIds: ["c1", "d1", "c2"])
            Issue.record("expected MarkReadIncomplete")
        } catch let error as MarkReadIncomplete {
            #expect(error.failedIds == ["c1"])
        }
        #expect(workspace.channelList.row(id: "d1")?.unreadCount == 0)
        #expect(workspace.channelList.row(id: "c1")?.priority != .quiet)
        workspace.channelList.unreadRefresh.cancel()
    }

    @Test func markAllReadSendsFourAtATimeAndWaitsWhenBusy() async throws {
        let core = TestCore(session: sampleSession())
        let workspace = makeWorkspace(core)
        core.server.latency = 0.05
        let ids = (0..<9).map { "x\($0)" }
        for id in ids { core.server.on("POST channels/\(id)/read-all", .json(200, "{}")) }
        core.server.on("POST channels/x0/read-all", replies: [
            .json(429, #"{"code":"read_mutation_busy"}"#, headers: ["Retry-After": "2"]),
            .json(429, #"{"code":"read_mutation_busy"}"#),
            .json(200, "{}"),
        ])
        async let writing: Void = workspace.markRead(channelIds: ids)
        #expect(await eventually { !core.server.requests.isEmpty })
        try await Task.sleep(for: .milliseconds(20))
        #expect(core.server.requests.count(where: { $0.path.hasSuffix("/read-all") }) <= Workspace.markReadsInFlight)
        try await writing
        #expect(core.server.count("POST channels/x0/read-all") == 3)
        #expect(core.sleeps.sleeps == [2, 2])
        for id in ids.dropFirst() { #expect(core.server.count("POST channels/\(id)/read-all") == 1) }
    }

    @Test func markAllReadClearsEveryRowAndRollsBack() async throws {
        let core = TestCore(session: sampleSession())
        let workspace = makeWorkspace(core)
        core.server.on("GET channels/inbox", .json(200, Self.page([Self.row("c1", unread: 2, mention: true), Self.row("c2", unread: 1)])))
        await workspace.activity.load()
        core.server.on("POST channels/inbox/read-all", .json(500, "{}"))
        await #expect(throws: (any Error).self) { try await workspace.markAllActivityRead() }
        #expect(workspace.activity.unreadRowCount == 2)
        core.server.on("POST channels/inbox/read-all", .json(200, "{}"))
        try await workspace.markAllActivityRead()
        // The server's page still says unread: every row stays read.
        #expect(workspace.activity.unreadRowCount == 0)
        #expect(workspace.activity.items.allSatisfy { !$0.hasMention })
    }

    @Test func markUnreadAndTheServerCatchingUp() async {
        let core = TestCore(session: sampleSession())
        let store = ActivityStore(api: core.api, currentUserId: "u-1")
        core.server.on("GET channels/inbox", .json(200, Self.page([Self.row("c1", unread: 0)])))
        await store.load()
        store.markLocally(store.items[0], read: false)
        #expect(store.unreadRowCount == 1)
        await store.load()
        #expect(store.unreadRowCount == 1)
        // The server agrees: the local state is dropped.
        core.server.on("GET channels/inbox", .json(200, Self.page([Self.row("c1", unread: 1)])))
        await store.load()
        #expect(store.localStates.isEmpty)
        // An old local state no longer overrides the server.
        store.markLocally(store.items[0], read: true)
        store.now = { Date().addingTimeInterval(ActivityStore.localStateHold + 1) }
        await store.load()
        #expect(store.unreadRowCount == 1)
        #expect(store.localStates.isEmpty)
    }

    private static func seqRow(_ version: Int, unread: Int, seq: Int64 = 8) -> String {
        #"{"kind":"channel","channelId":"c1","channelName":"c1","channelType":"channel","latestActivitySeq":"\#(seq)","unreadCount":\#(unread),"hasMention":true,"readState":{"kind":"present","readStateVersion":\#(version),"maxReadSeq":"3","latestActivity":{"messageId":"m","seq":"\#(seq)"}}}"#
    }

    /// The first re-read is still from before the read: asked twice more, then left.
    @Test func aStaleRereadIsAskedForAgainAndThenGivenUp() async {
        let core = TestCore(session: sampleSession())
        let store = ActivityStore(api: core.api, currentUserId: "u-1")
        store.awaitedReads.delays = [.milliseconds(10), .milliseconds(10)]
        core.server.on("GET channels/inbox", replies: [
            .json(200, Self.page([Self.seqRow(1, unread: 5)])),
            .json(200, Self.page([Self.seqRow(1, unread: 5)])),
            .json(200, Self.page([Self.seqRow(2, unread: 2)])),
            .json(200, Self.page([Self.seqRow(2, unread: 2)])),
        ])
        await store.load()
        store.applyReadState(readUpdate(#"{"scopeId":"c1","maxReadSeq":6,"readStateVersion":2}"#))
        store.refreshCoalescer.cancel()
        #expect(store.items[0].unreadCount == 5)
        await store.load()
        #expect(await eventually { await MainActor.run { store.items[0].unreadCount == 2 } })
        #expect(store.awaitedReads.isEmpty)
        #expect(core.server.count("GET channels/inbox") == 3)
        // Never caught up: a bounded number of requests.
        store.applyReadState(readUpdate(#"{"scopeId":"c1","maxReadSeq":7,"readStateVersion":9}"#))
        store.refreshCoalescer.cancel()
        await store.load()
        #expect(await eventually { await MainActor.run { store.awaitedReads.isEmpty } })
        #expect(core.server.count("GET channels/inbox") == 6)
    }

    @Test func aReadElsewherePastTheRowClearsItAndAStalePageDoesNotBringItBack() async {
        let core = TestCore(session: sampleSession())
        let store = ActivityStore(api: core.api, currentUserId: "u-1")
        core.server.on("GET channels/inbox", .json(200, Self.page([Self.seqRow(1, unread: 5)])))
        await store.load()
        store.applyReadState(readUpdate(#"{"scopeId":"c1","maxReadSeq":8,"readStateVersion":2}"#))
        #expect(store.items[0].unreadCount == 0)
        #expect(!store.items[0].hasMention)
        #expect(store.awaitedReads.isEmpty)
        await store.load()
        #expect(store.items[0].unreadCount == 0)
        store.refreshCoalescer.cancel()
    }

    @Test func readingAConversationHereMarksItsRowOnlyWhenItWasReadToTheEnd() async {
        let core = TestCore(session: sampleSession())
        let store = ActivityStore(api: core.api, currentUserId: "u-1")
        core.server.on("GET channels/inbox", .json(200, Self.page([Self.seqRow(1, unread: 5), Self.row("c2", unread: 1)])))
        await store.load()
        store.noteLocallyRead(scopeId: "c1", seq: 7)
        #expect(store.items[0].unreadCount == 5)
        store.refreshCoalescer.cancel()
        store.noteLocallyRead(scopeId: "c1", seq: 8)
        #expect(store.items[0].unreadCount == 0)
        #expect(store.items[1].unreadCount == 1)
        await store.load()
        #expect(store.items[0].unreadCount == 0)
    }
}
