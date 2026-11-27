#if DEBUG
import Foundation

/// A task with a long discussion, for checking the task page (§15.5) without a server or a
/// send: launch with `-RaftSeedTaskDiscussion 120` (or `RAFT_SEED_TASK_DISCUSSION=120`).
///
/// The app opens signed in to a local fixture on Tasks › Mine, with task #42 listed; its page
/// pages the discussion from a local fake of `GET messages/channel/:id` (`after` / `before` /
/// newest, as the live server), with a short delay. `-RaftSeedTaskIncomingEvery 8` (or
/// `RAFT_SEED_TASK_INCOMING=8`) delivers an agent's message every 8 seconds, as the socket would.
/// Read-only, every other request fails offline: nothing is written anywhere. Debug builds only.
@MainActor
enum TaskDiscussionSeed {
    nonisolated static let channelId = "c-seed"
    nonisolated static let conversationId = "conv-seed"
    nonisolated static let taskId = "t-seed"
    nonisolated static let number = 42

    /// The number of messages asked for at launch; nil without the argument.
    static var requestedCount: Int? {
        value(argument: "RaftSeedTaskDiscussion", environment: "RAFT_SEED_TASK_DISCUSSION").flatMap { $0 > 0 ? $0 : nil }
    }

    private static var incomingEvery: Int? {
        value(argument: "RaftSeedTaskIncomingEvery", environment: "RAFT_SEED_TASK_INCOMING").flatMap { $0 > 0 ? $0 : nil }
    }

    private static func value(argument: String, environment: String) -> Int? {
        if let text = ProcessInfo.processInfo.environment[environment], let value = Int(text) { return value }
        guard UserDefaults.standard.object(forKey: argument) != nil else { return nil }
        return UserDefaults.standard.integer(forKey: argument)
    }

    static func model(count: Int) -> AppModel {
        SeedServer.shared.reset(count: count)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SeedProtocol.self]
        let me = AuthUser(id: SeedServer.me, email: "maya@raft.build", name: "maya", displayName: "Maya Chen")
        let server = AuthServer(id: "s-seed", name: "Seed", slug: "seed", role: "owner")
        let session = StoredSession(
            user: me,
            tokens: TokenPair(accessToken: "seed", refreshToken: "seed"),
            servers: [server],
            selectedServerId: server.id,
            signedInAt: .now
        )
        // The client sends a token (a fake one, to the local fake): kept in memory only.
        let secure = InMemorySecureStore()
        try? SessionVault(secure: secure).save(session, environment: .production)
        let core = CoreServices.make(
            environment: .production,
            appInfo: .current,
            secure: secure,
            urlSession: URLSession(configuration: configuration)
        )
        let model = AppModel(core: core, preferences: .inMemory(readOnly: true), isPreview: true)
        model.session.debugSet(phase: .signedIn, session: session)
        let workspace = Workspace(serverId: server.id, currentUserId: me.id, api: model.core.api, preferences: model.preferences, realtime: nil)
        model.installPreview(workspace: workspace)
        if let task = try? RaftJSON.decode(TaskItem.self, from: Data(SeedServer.taskJSON(replies: count).utf8)) {
            workspace.taskStore.debugSeed(tasks: [task], mineAssigned: [task.id])
        }
        model.tab = .tasks
        if let every = incomingEvery {
            let ref = ConversationRef(channelId: conversationId, title: "ship-mobile", kind: .task)
            Task { @MainActor in
                while true {
                    try? await Task.sleep(for: .seconds(every))
                    let message = SeedServer.shared.arrive()
                    if let decoded = try? RaftJSON.decode(Message.self, from: Data(message.utf8)) {
                        workspace.conversation(for: ref).receive(decoded)
                    }
                }
            }
        }
        return model
    }
}

/// The fake server's messages (seq 1...count, then arrivals).
private final class SeedServer: @unchecked Sendable {
    static let shared = SeedServer()
    static let me = "u-maya"

    private let lock = NSLock()
    private var count: Int64 = 0

    func reset(count: Int) {
        lock.withLock { self.count = Int64(count) }
    }

    var replies: Int { lock.withLock { Int(count) } }

    /// One more message, from the agent; its JSON (as `message:new` carries it).
    func arrive() -> String {
        let seq: Int64 = lock.withLock {
            count += 1
            return count
        }
        return Self.messageJSON(seq: seq, arrival: true)
    }

    /// `GET messages/channel/:id?limit&after&before`.
    func page(query: [String: String]) -> String {
        let total = lock.withLock { count }
        let limit = Int64(query["limit"] ?? "50") ?? 50
        let all = total > 0 ? Array(1...total) : []
        let seqs: [Int64]
        if let after = query["after"].flatMap({ Int64($0) }) {
            seqs = Array(all.filter { $0 > after }.prefix(Int(limit)))
        } else if let before = query["before"].flatMap({ Int64($0) }) {
            seqs = Array(all.filter { $0 < before }.suffix(Int(limit)))
        } else {
            seqs = Array(all.suffix(Int(limit)))
        }
        let messages = seqs.map { Self.messageJSON(seq: $0, arrival: false) }.joined(separator: ",")
        return #"{"messages":[\#(messages)],"historyLimited":false,"threadSummariesByParentMessageId":{}}"#
    }

    private static let lines = [
        "Repro steps: open a deep link from a notification while the app is cold. Crash in the router.",
        "I can take this one.",
        "Stack trace points at `NavigationPath.append` on a background queue. Moving it to the main actor.",
        "👍",
        "Build 318 still shows it on iPad, only in split view. Checking the scene delegate next.",
        "Pushed a fix to the branch. The deep link now waits for the session before routing; the cold start path goes through the same queue as a warm one.",
        "Can we also cover the case where the server switch happens while the link opens?",
        "Yes, added a test for that.",
    ]

    private static let people: [(type: String, id: String, name: String)] = [
        ("user", "u-leo", "Leo Park"),
        ("agent", "a-ruby", "Ruby"),
        ("user", me, "Maya Chen"),
    ]

    static func messageJSON(seq: Int64, arrival: Bool) -> String {
        let person = arrival ? people[1] : people[Int(seq) % people.count]
        let text = arrival ? "New update \(seq): checked again, still green." : "\(seq). " + lines[Int(seq) % lines.count]
        let minutes = arrival ? 0 : Double(60 * 24 * 3) - Double(seq) * 20
        let createdAt = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-minutes * 60))
        let content = text.replacingOccurrences(of: "\"", with: "\\\"")
        return #"{"id":"seed-\#(seq)","seq":\#(seq),"channelId":"\#(TaskDiscussionSeed.conversationId)","senderType":"\#(person.type)","senderId":"\#(person.id)","senderName":"\#(person.name)","content":"\#(content)","createdAt":"\#(createdAt)","mentions":[],"reactions":[],"attachments":[]}"#
    }

    static func taskJSON(replies: Int) -> String {
        let id = TaskDiscussionSeed.taskId
        let created = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-3 * 86_400))
        return #"{"id":"\#(id)","revision":3,"taskNumber":\#(TaskDiscussionSeed.number),"messageId":"m-\#(id)","channelId":"\#(TaskDiscussionSeed.channelId)","channelName":"ship-mobile","channelType":"channel","threadId":null,"title":"Crash when opening a deep link from a notification","status":"in_progress","source":"manual","createdByType":"user","createdById":"u-leo","createdByName":"Leo Park","claimedByType":"user","claimedById":"\#(me)","claimedByName":"Maya Chen","claimedAt":null,"createdAt":"\#(created)","updatedAt":"\#(created)","completedAt":null,"lastActivityAt":"\#(created)","readOnlyReason":null,"hostMessageId":"h-\#(id)","sourceMessageId":null,"sourceRecorded":false,"conversationChannelId":"\#(TaskDiscussionSeed.conversationId)","conversationAnchored":false,"conversationReplyCount":\#(replies),"isLegacy":false,"description":"Cold start + notification deep link crashes in the router. Seeded locally (-RaftSeedTaskDiscussion)."}"#
    }
}

/// Answers the seeded task and its discussion's pages (after a short delay, as a network would);
/// fails everything else as if offline.
private final class SeedProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, (request.httpMethod ?? "GET") == "GET" else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let path = url.path
        var query: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        let body: String
        if path.hasSuffix("/messages/channel/\(TaskDiscussionSeed.conversationId)") {
            body = SeedServer.shared.page(query: query)
        } else if path.hasSuffix("/tasks/channel/\(TaskDiscussionSeed.channelId)/number/\(TaskDiscussionSeed.number)") {
            body = #"{"task":\#(SeedServer.taskJSON(replies: SeedServer.shared.replies))}"#
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        // As a network would take (on URLSession's loading thread; debug only).
        Thread.sleep(forTimeInterval: 0.3)
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
#endif
