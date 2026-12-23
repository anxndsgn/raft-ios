#if DEBUG
import Foundation

/// Batch 2 in the conversations, ready to be looked at: launch with `RAFT_PREVIEW=<screen>`.
/// They take taps: writes are on, and every request is answered by `Batch2Server` on this
/// device. Nothing reaches a server and nothing is saved.
///
/// - `batch2-unread`: a channel with 28 unread, all held: the pill, the line, the jump.
/// - `batch2-unread-far`: 120 unread, of which 50 are held: the pill reads the first ones.
/// - `batch2-home-drafts`: Home with drafts on two channels, a DM and an unread card.
/// - `batch2-failed`: a message that was not sent, with Retry and Delete, and a draft.
/// - `batch2-deleted`: the same, just deleted (its notice stays a minute).
/// - `batch2-dm-stopped`, `-dm-starting`, `-dm-stuck`, `-dm-no-permission`, `-dm-offline`: a DM
///   with an agent that will not answer. Start and Restart work after 2.5 s.
@MainActor
enum Batch2PreviewGallery {
    static func handles(_ screen: String) -> Bool { screen.hasPrefix("batch2-") }

    /// The API of these screens' workspace; nil for every other screen.
    static func api(for screen: String) -> RaftAPI? {
        guard handles(screen) else { return nil }
        let server = Batch2Server(slowStart: screen == "batch2-dm-starting")
        let transport = HTTPTransport(appInfo: .current, environment: { .production }) { request in
            let data = try await server.answer(request)
            guard let url = request.url,
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])
            else { throw URLError(.badServerResponse) }
            return (data, response)
        }
        return RaftAPI(client: RaftHTTPClient(transport: transport, credentials: Batch2Credentials()))
    }

    static func install(_ screen: String, model: AppModel, workspace: Workspace) {
        switch screen {
        case "batch2-unread":
            workspace.channelList.debugSetUnread("c-mobile", ScopeUnread(unreadCount: 28, maxReadSeq: 16))
            let store = conversation(workspace)
            store.debugSeed(phase: .loaded, messages: (1...44).map { decode(Batch2Messages.message($0, of: 44)) })
            open(store, in: model)
        case "batch2-unread-far":
            workspace.channelList.debugSetUnread("c-mobile", ScopeUnread(unreadCount: 120, maxReadSeq: Int64(Batch2Messages.total - 120)))
            open(conversation(workspace), in: model)
        case "batch2-home-drafts":
            homeDrafts(workspace)
        case "batch2-failed", "batch2-deleted":
            failed(model: model, workspace: workspace, deleted: screen == "batch2-deleted")
        default:
            directMessage(screen, model: model, workspace: workspace)
        }
    }

    // MARK: Channel

    private static func conversation(_ workspace: Workspace) -> ConversationStore {
        workspace.conversation(for: ConversationRef(channelId: "c-mobile", title: "ship-mobile", kind: .channel))
    }

    private static func open(_ store: ConversationStore, in model: AppModel) {
        model.homePath = [.conversation(ConversationRef(channelId: store.channelId, title: store.title, kind: store.kind))]
    }

    private static func failed(model: AppModel, workspace: Workspace, deleted: Bool) {
        let store = conversation(workspace)
        let item = PendingSend(
            randomId: "ios-batch2-1",
            channelId: store.channelId,
            content: "The assets are in the shared folder, Builder exports them all.",
            mentions: [],
            state: .failed("The network connection was lost."),
            createdAt: Date().addingTimeInterval(-60)
        )
        store.debugSeed(phase: .loaded, messages: (1...4).map { decode(Batch2Messages.message($0, of: 4)) }, pending: [item])
        workspace.composer(forKey: "chat:\(store.channelId)").text = "I’ll check the contrast in dark mode once more"
        open(store, in: model)
        guard deleted else { return }
        Task {
            try? await Task.sleep(for: .seconds(1))
            guard let removed = store.discard(item.randomId) else { return }
            var toast = RaftToastItem.unsentDeleted(over: workspace.composer(forKey: "chat:\(store.channelId)").top) { store.restore(removed) }
            toast.duration = .seconds(60)
            model.showToast(toast)
        }
    }

    // MARK: Home

    private static func homeDrafts(_ workspace: Workspace) {
        workspace.composer(forKey: "chat:c-design").text = "I’ll check the contrast in dark mode\nonce more before the review"
        workspace.composer(forKey: "chat:c-general").attachments = [
            .init(filename: "store-hero.png", mimeType: "application/octet-stream", data: Data(count: 1_000), thumbnail: nil, state: .uploaded("att-1")),
            .init(filename: "flows.pdf", mimeType: "application/pdf", data: Data(count: 1_000), thumbnail: nil, state: .uploaded("att-2")),
        ]
        workspace.composer(forKey: "chat:d-nova").text = "Can you split iOS and Android"
        workspace.composer(forKey: "chat:c-release").text = "Notes look good, one question about"
        workspace.drafts.flush()
    }

    // MARK: Direct message

    private static func directMessage(_ screen: String, model: AppModel, workspace: Workspace) {
        var nova = AgentProfile(id: "a-nova", name: "nova", displayName: "Nova", avatarUrl: "pixel:tv", runtime: "claude", activity: "offline", status: "stopped")
        workspace.agents.serverRole = "member"
        switch screen {
        case "batch2-dm-stuck":
            nova.status = "active"
            nova.activity = "working"
            nova.toolStuck = AgentStuck(since: Date().addingTimeInterval(-12 * 60))
        case "batch2-dm-no-permission":
            workspace.agents.serverRole = "guest"
        case "batch2-dm-offline":
            nova.activityDetailKind = "machine_disconnected"
        default:
            break
        }
        workspace.directory.absorbAgent(nova)
        workspace.agents.upsertCreated(nova)
        let store = workspace.conversation(for: ConversationRef(channelId: "d-nova", title: "Nova", kind: .directMessage))
        let messages: [[String: Any]] = [
            Batch2Messages.row("n1", 1, agent: false, id: "u-maya", name: "Maya Chen", minutes: 1_500, "Every Friday, put together a release summary for me."),
            Batch2Messages.row("n2", 2, agent: true, id: "a-nova", name: "Nova", minutes: 1_499, "Sure, it will be here before 18:00 on Friday."),
            Batch2Messages.row("n3", 3, agent: true, id: "a-nova", name: "Nova", minutes: 72, "This week’s release summary is ready, 21 changes in all."),
            Batch2Messages.row("n4", 4, agent: false, id: "u-maya", name: "Maya Chen", minutes: 60, "List iOS and Android separately."),
        ]
        store.debugSeed(phase: .loaded, messages: messages.map(decode))
        open(store, in: model)
        if screen == "batch2-dm-starting" {
            Task { _ = try? await workspace.agents.perform(.start, agentId: "a-nova") }
        }
    }

    private static func decode(_ object: [String: Any]) -> Message {
        do {
            return try RaftJSON.decode(Message.self, from: JSONSerialization.data(withJSONObject: object))
        } catch {
            fatalError("Batch 2 preview message does not decode: \(error)")
        }
    }
}

/// The made-up messages, for the seeded screens and the server.
private enum Batch2Messages {
    /// In the server's channel.
    static let total = 200

    private static let people: [(agent: Bool, id: String, name: String)] = [
        (false, "u-leo", "Leo Park"), (true, "a-atlas", "Atlas"), (true, "a-nova", "Nova"), (false, "u-rae", "Rae Okafor"),
    ]
    private static let lines = [
        "Code freeze for 2.4 is at noon.",
        "Reviewed #482, approved. The release notes are drafted.",
        "The build is on internal testing now. It carries the login fix, the new share sheet and the smaller settings page; please try all three on an older phone too.",
        "The crash rate is flat after the first hour.",
        "Can someone check the store screenshots against the last build?",
        "All 41 tests passed.",
    ]

    /// Message `seq` of a channel with `count`, one every four minutes up to now.
    static func message(_ seq: Int, of count: Int) -> [String: Any] {
        let person = people[seq % people.count]
        return row("b2-\(seq)", seq, agent: person.agent, id: person.id, name: person.name, minutes: Double(count - seq) * 4 + 1, "\(seq). \(lines[seq % lines.count])")
    }

    static func row(_ id: String, _ seq: Int, agent: Bool, id senderId: String, name: String, minutes: Double, _ content: String) -> [String: Any] {
        [
            "id": id, "seq": seq, "senderType": agent ? "agent" : "user", "senderId": senderId, "senderName": name,
            "content": content, "createdAt": iso(minutes),
            "mentions": [String](), "reactions": [String](), "attachments": [String](),
        ]
    }

    static func iso(_ minutesAgo: Double) -> String {
        ISO8601DateFormatter().string(from: Date().addingTimeInterval(-minutesAgo * 60))
    }
}

private struct Batch2Credentials: CredentialProvider {
    func currentAccessToken() async -> String? { "preview" }
    func selectedServerId() async -> String? { "s-design" }
    func refreshAccessToken(rejected: String) async throws -> String { "preview" }
    func expireSession() async {}
}

/// The server's half of these screens: a channel's pages, sends, and an agent's start and
/// restart. Anything else fails as if offline.
private actor Batch2Server {
    private let slowStart: Bool
    private var sentCount = 0

    init(slowStart: Bool) { self.slowStart = slowStart }

    func answer(_ request: URLRequest) async throws -> Data {
        guard let url = request.url else { throw URLError(.badURL) }
        if url.path.hasSuffix("/messages/channel/c-mobile") { return try await page(url) }
        if url.path.hasSuffix("/v2/messages") { return try await send(request.httpBody ?? Data()) }
        if url.path.hasSuffix("/agents/a-nova/start") || url.path.hasSuffix("/agents/a-nova/reset") {
            try await Task.sleep(for: slowStart ? .seconds(600) : .milliseconds(2_500))
            return try json(["ok": true])
        }
        if url.path.hasSuffix("/agents/a-nova") {
            return try json([
                "id": "a-nova", "name": "nova", "displayName": "Nova", "avatarUrl": "pixel:tv", "runtime": "claude",
                "status": "active", "activity": "online",
            ])
        }
        throw URLError(.notConnectedToInternet)
    }

    private func page(_ url: URL) async throws -> Data {
        try await Task.sleep(for: .milliseconds(500))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> Int? { items.first { $0.name == name }?.value.flatMap { Int($0) } }
        let limit = value("limit") ?? 50
        let total = Batch2Messages.total
        let range: ClosedRange<Int>
        if let after = value("after") {
            range = (after + 1)...max(after + 1, min(total, after + limit))
        } else {
            let last = min(total, (value("before") ?? total + 1) - 1)
            range = min(max(1, last - limit + 1), max(1, last))...max(1, last)
        }
        let messages = range.filter { $0 <= total }.map { Batch2Messages.message($0, of: total) }
        return try json(["messages": messages, "historyLimited": false])
    }

    private func send(_ body: Data) async throws -> Data {
        try await Task.sleep(for: .milliseconds(500))
        let sent = try JSONSerialization.jsonObject(with: body) as? [String: Any] ?? [:]
        sentCount += 1
        var message = Batch2Messages.row(
            "batch2-sent-\(sentCount)", 1_000 + sentCount, agent: false, id: "u-maya", name: "Maya Chen", minutes: 0,
            sent["content"] as? String ?? ""
        )
        message["channelId"] = sent["channelId"] as? String ?? "c-mobile"
        if let randomId = sent["randomId"] as? String { message["randomId"] = randomId }
        return try json(["message": message])
    }

    private func json(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }
}
#endif
