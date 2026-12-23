#if DEBUG
import Foundation

/// The batch 1 fixes, ready to be recorded: launch with `RAFT_PREVIEW=batch1-question`,
/// `batch1-attachment` or `batch1-search`. Unlike the other screens these take taps: writes are
/// on, and every request is answered by `Batch1Server` on this device. Nothing reaches a server.
///
/// - `batch1-question`: an open question past its deadline, with long options. Tap one to answer.
/// - `batch1-attachment`: a sent message whose file did not upload (tap its Retry line), and a
///   composer holding another failed file (tap Send for the notice; tap the file to retry it).
/// - `batch1-search`: "deploy" matches nothing until Keep searching; "slow" times out.
@MainActor
enum Batch1PreviewGallery {
    static let question = "batch1-question"
    static let attachment = "batch1-attachment"
    static let search = "batch1-search"

    static func handles(_ screen: String) -> Bool { [question, attachment, search].contains(screen) }

    /// The API of these screens' workspace; nil for every other screen.
    static func api(for screen: String) -> RaftAPI? {
        guard handles(screen) else { return nil }
        let server = Batch1Server()
        let transport = HTTPTransport(appInfo: .current, environment: { .production }) { request in
            let answer = try await server.answer(request)
            guard let url = request.url,
                  let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])
            else { throw URLError(.badServerResponse) }
            return (answer.data, response)
        }
        return RaftAPI(client: RaftHTTPClient(transport: transport, credentials: Batch1Credentials()))
    }

    static func install(_ screen: String, model: AppModel, workspace: Workspace) {
        switch screen {
        case question:
            show(chat(workspace, last: questionMessage()), in: model)
        case attachment:
            let store = chat(workspace, last: nil)
            sendWithFailedFile(store, api: workspace.api)
            let draft = ComposerModel()
            draft.text = "And the build report for the testers"
            draft.add([file(Batch1Server.draftFile, bytes: 96_000)], channelId: store.channelId, api: workspace.api, readOnly: false)
            PreviewGallery.drafts[store.channelId] = draft
            show(store, in: model)
        case search:
            let recent = RecentSearches(serverId: workspace.serverId, userId: workspace.currentUserId, defaults: nil)
            recent.debugSeed(["deploy", "slow"])
            PreviewGallery.searchStore = MessageSearchStore(api: workspace.api, recent: recent)
            model.homePath = [.messageSearch]
        default:
            break
        }
    }

    private static func show(_ store: ConversationStore, in model: AppModel) {
        model.homePath = [.conversation(ConversationRef(channelId: store.channelId, title: store.title, kind: .channel))]
    }

    // MARK: Chat

    private static func chat(_ workspace: Workspace, last: [String: Any]?) -> ConversationStore {
        let store = workspace.conversation(for: ConversationRef(channelId: "c-mobile", title: "ship-mobile", kind: .channel))
        var messages = [
            message("b1", 1, agent: false, id: "u-leo", name: "Leo Park", minutes: 34, "Morning all. Code freeze for 2.4 is at noon."),
            message("b2", 2, agent: true, id: "a-atlas", name: "Atlas", minutes: 32, "Reviewed #482, approved. Release notes for 2.4 are drafted."),
            message("b3", 3, agent: true, id: "a-nova", name: "Nova", minutes: 28, "Build 2.4.0 (318) is on internal testing now."),
        ]
        if let last { messages.append(last) }
        store.debugSeed(phase: .loaded, messages: messages.map(decode))
        return store
    }

    /// A real send: its row joins, the first upload fails, and the row turns failed with its
    /// text and file. Retry uploads the file again, then sends.
    private static func sendWithFailedFile(_ store: ConversationStore, api: RaftAPI) {
        let sent = ComposerModel()
        sent.text = "Here are the final 2.4 release notes"
        sent.add([file(Batch1Server.sentFile, bytes: 248_000)], channelId: store.channelId, api: api, readOnly: false)
        let queued = store.enqueue(
            sent.text,
            hasAttachments: true,
            attachmentNames: sent.attachments.map(\.filename),
            attachments: sent.localAttachments(),
            createdAt: Date().addingTimeInterval(-60)
        )
        guard let randomId = queued else { return }
        Task { await store.deliver(randomId, uploads: sent) }
    }

    private static func file(_ name: String, bytes: Int) -> UploadFile {
        UploadFile(filename: name, mimeType: "application/pdf", data: Data(count: bytes))
    }

    // MARK: Question

    /// Asked 25 hours ago with a day to answer. Its id has the fixtures' prefix, so an answer
    /// goes to `QuestionCardFixtures.answer` (turned on for this screen).
    private static func questionMessage() -> [String: Any] {
        let asked = 1_500.0
        let expiresAt = batch1ISO(asked - 1_440)
        let options = [
            ["value": "now", "label": "Ship now and watch the crash reports"],
            ["value": "staged", "label": "Start with 10% of the testers, widen it a little every day, and stop at once if the crash rate goes up"],
            ["value": "wait", "label": "Wait until everyone signed off on it"],
        ]
        let action: [String: Any] = [
            "type": "question:ask",
            "to": "@maya",
            "addressee": ["kind": "user", "userId": "u-maya", "handle": "maya"],
            "expiresInMinutes": 1_440,
            "expiresAt": expiresAt,
            "questions": [
                ["id": "rollout", "kind": "single", "text": "How should 2.4 roll out?", "required": true, "options": options] as [String: Any],
            ],
        ]
        var value = message(
            QuestionCardFixtures.prefix + "batch1", 4, agent: true, id: "a-ruby", name: "Ruby", minutes: 26,
            "@maya, Ruby asked you a question: How should 2.4 roll out?"
        )
        value["channelId"] = "c-mobile"
        value["messageType"] = "chat"
        value["actionMetadata"] = [
            "kind": "action-card",
            "state": "prepared",
            "sourceServerId": "s-design",
            "requesterAgentId": "a-ruby",
            "answererCanClose": true,
            "expiresAt": expiresAt,
            "presentation": ["card": ["forms": ["answers": ["placement": "inline"]]]],
            "action": action,
        ] as [String: Any]
        return value
    }

    // MARK: Helpers

    private static func message(_ id: String, _ seq: Int, agent: Bool, id senderId: String, name: String, minutes: Double, _ content: String) -> [String: Any] {
        [
            "id": id, "seq": seq, "senderType": agent ? "agent" : "user", "senderId": senderId, "senderName": name,
            "content": content, "createdAt": batch1ISO(minutes),
            "mentions": [String](), "reactions": [String](), "attachments": [String](),
        ]
    }

    private static func decode(_ object: [String: Any]) -> Message {
        do {
            return try RaftJSON.decode(Message.self, from: JSONSerialization.data(withJSONObject: object))
        } catch {
            fatalError("Batch 1 preview message does not decode: \(error)")
        }
    }
}

private func batch1ISO(_ minutesAgo: Double) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: Date().addingTimeInterval(-minutesAgo * 60))
}

private struct Batch1Credentials: CredentialProvider {
    func currentAccessToken() async -> String? { "preview" }
    func selectedServerId() async -> String? { "s-design" }
    func refreshAccessToken(rejected: String) async throws -> String { "preview" }
    func expireSession() async {}
}

/// The server's half of the batch 1 screens: uploads (each demo file fails once), sends and
/// message search. Anything else fails as if offline, like the other preview screens.
private actor Batch1Server {
    static let sentFile = "release-notes-2.4.pdf"
    static let draftFile = "build-report-318.pdf"

    struct Answer: Sendable {
        var status = 200
        var data: Data
    }

    private var failedOnce: Set<String> = []
    /// Uploaded files' names by id.
    private var uploaded: [String: String] = [:]
    private var sentCount = 0

    func answer(_ request: URLRequest) async throws -> Answer {
        guard let url = request.url else { throw URLError(.badURL) }
        if url.path.hasSuffix("/attachments/upload") { return try await upload(request.httpBody ?? Data()) }
        if url.path.hasSuffix("/v2/messages") { return try await send(request.httpBody ?? Data()) }
        if url.path.hasSuffix("/messages/search") { return try await search(url) }
        throw URLError(.notConnectedToInternet)
    }

    // MARK: Uploads and sends

    private func upload(_ body: Data) async throws -> Answer {
        let head = String(decoding: body.prefix(2_048), as: UTF8.self)
        let name = [Self.sentFile, Self.draftFile].first { head.contains("filename=\"\($0)\"") }
        if let name, failedOnce.insert(name).inserted { throw URLError(.networkConnectionLost) }
        try await Task.sleep(for: .milliseconds(1_200))
        let id = "att-batch1-\(uploaded.count + 1)"
        uploaded[id] = name ?? "file"
        return try json(["attachments": [attachment(id)]])
    }

    private func attachment(_ id: String) -> [String: Any] {
        let name = uploaded[id] ?? "file"
        let size = name == Self.sentFile ? 248_000 : 96_000
        return ["id": id, "filename": name, "mimeType": "application/pdf", "sizeBytes": size]
    }

    private func send(_ body: Data) async throws -> Answer {
        try await Task.sleep(for: .milliseconds(500))
        let sent = try JSONSerialization.jsonObject(with: body) as? [String: Any] ?? [:]
        sentCount += 1
        let ids = sent["attachmentIds"] as? [String] ?? []
        var message: [String: Any] = [
            "id": "batch1-sent-\(sentCount)", "seq": 100 + sentCount, "channelId": sent["channelId"] as? String ?? "c-mobile",
            "senderType": "user", "senderId": "u-maya", "senderName": "Maya Chen",
            "content": sent["content"] as? String ?? "", "createdAt": batch1ISO(0),
            "mentions": [String](), "reactions": [String](), "attachments": ids.map { attachment($0) },
        ]
        if let randomId = sent["randomId"] as? String { message["randomId"] = randomId }
        return try json(["message": message])
    }

    // MARK: Search

    private func search(_ url: URL) async throws -> Answer {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = (items.first { $0.name == "q" }?.value ?? "").lowercased()
        let cursor = items.first { $0.name == "cursor" }?.value
        switch query {
        case "deploy":
            // Five empty answers in a row and the page asks before going on (`pagesAtOnce`).
            let page = cursor.flatMap { Int($0) } ?? 0
            guard page >= 5 else {
                try await Task.sleep(for: .milliseconds(250))
                return try json(["results": [String](), "hasMore": true, "incomplete": true, "nextCursor": String(page + 1)])
            }
            try await Task.sleep(for: .milliseconds(900))
            return try json(["results": Self.deployHits(), "hasMore": false, "incomplete": false])
        case "slow":
            try await Task.sleep(for: .seconds(2))
            return try json(["error": "Search timed out", "code": "SEARCH_TIMEOUT"], status: 503)
        default:
            // Still being typed: the skeleton stays until the next letter.
            if "deploy".hasPrefix(query) || "slow".hasPrefix(query) { try await Task.sleep(for: .seconds(3)) }
            return try json(["results": [String](), "hasMore": false])
        }
    }

    private static func deployHits() -> [[String: Any]] {
        func hit(_ id: String, _ senderId: String, agent: Bool, _ name: String, channel: (id: String, name: String), days: Double, _ content: String) -> [String: Any] {
            [
                "id": id, "channelId": channel.id, "channelName": channel.name, "channelType": "channel",
                "parentChannelId": channel.id, "parentChannelName": channel.name, "parentChannelType": "channel",
                "senderId": senderId, "senderType": agent ? "agent" : "user", "senderName": name,
                "content": content, "snippet": content, "createdAt": batch1ISO(days * 1_440),
            ]
        }
        let ops = (id: "c-ops", name: "ops-alerts")
        let release = (id: "c-release", name: "release")
        return [
            hit("h1", "a-builder", agent: true, "Builder", channel: ops, days: 94, "The deploy to staging finished, all checks passed."),
            hit("h2", "u-leo", agent: false, "Leo Park", channel: release, days: 101, "Can we deploy the login fix before the weekend?"),
            hit("h3", "a-nova", agent: true, "Nova", channel: ops, days: 120, "Rolled back the last deploy: the crash rate doubled in ten minutes."),
        ]
    }

    private func json(_ object: [String: Any], status: Int = 200) throws -> Answer {
        Answer(status: status, data: try JSONSerialization.data(withJSONObject: object))
    }
}
#endif
