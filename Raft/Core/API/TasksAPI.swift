import Foundation

/// One task to create (`POST tasks/channel/:id` `tasks[]`).
struct NewTaskInput: Sendable, Hashable, Encodable {
    var title: String
    var description: String?
    var sourceMessageId: String?

    init(title: String, description: String? = nil, sourceMessageId: String? = nil) {
        self.title = title
        self.description = description
        self.sourceMessageId = sourceMessageId
    }
}

/// Tasks routes (§15, research §2). Paths are relative to the API base like every other call.
/// Writes are not guarded here: `TaskStore` checks read-only mode before calling.
extension RaftAPI {
    // MARK: Lists

    /// `GET tasks/server?…` → `{ tasks, next_cursor }`. DM and agent boards are not included.
    func serverTasks(_ query: TaskQuery) async throws -> TaskPage {
        try await client.send(.get("tasks/server", query: query.queryItems), as: TaskPage.self)
    }

    /// `GET tasks/server/counts` with the same filters (sort, cursor and limit are not sent).
    /// Nil on 404/405 (an older server): callers fall back to counting a list.
    func serverTaskCounts(_ query: TaskQuery) async throws -> TaskCounts? {
        let items = query.queryItems.filter { !["sort", "limit", "cursor", "detail"].contains($0.name) }
        do {
            return try await client.send(.get("tasks/server/counts", query: items), as: TaskCounts.self)
        } catch let error as APIError where error.status == 404 || error.status == 405 {
            return nil
        }
    }

    /// `GET tasks/channel/:id` → `{ tasks }` (every task of the channel, full rows).
    func channelTasks(channelId: String) async throws -> [TaskItem] {
        try await client.send(.get("tasks/channel/\(Self.segment(channelId))"), as: TaskPage.self).tasks
    }

    /// `GET tasks/channel/:id/number/:n` → `{ task }` (live). Nil on 404 (`task_not_found`).
    /// There is no `GET tasks/:id` (404 `not_found` live), so refs resolve by channel + number.
    func channelTask(channelId: String, number: Int) async throws -> TaskItem? {
        do {
            let response = try await client.send(.get("tasks/channel/\(Self.segment(channelId))/number/\(number)"))
            return try Self.decodeTask(response, path: "tasks/channel/{id}/number/{n}")
        } catch let error as APIError where error.status == 404 {
            return nil
        }
    }

    /// `GET tasks/:id/history` → `{ events }`, oldest first, `resource_receipt_recorded` dropped.
    /// A 409 means a legacy task (thrown as is).
    func taskHistory(id: String) async throws -> [TaskHistoryEvent] {
        let response = try await client.send(.get("tasks/\(Self.segment(id))/history"))
        let events = try ListEnvelope<TaskHistoryEvent>.decode(response.data, keys: ["events"], path: "tasks/{id}/history", traceId: response.traceId)
        return events.filter { !TaskHistoryEvent.hiddenTypes.contains($0.eventType) }
    }

    // MARK: Writes

    /// `POST tasks/channel/:id { tasks: [{title, description?, sourceMessageId?}], status? }` →
    /// `{ tasks }`. Blank titles are dropped by the server.
    func createTasks(channelId: String, items: [NewTaskInput], status: TaskStatus? = nil) async throws -> [TaskItem] {
        struct Body: Encodable {
            let tasks: [NewTaskInput]
            let status: String?
        }
        let body = Body(tasks: items, status: status?.wire)
        let response = try await client.send(.json("POST", "tasks/channel/\(Self.segment(channelId))", body: body))
        return try ListEnvelope<TaskItem>.decode(response.data, keys: ["tasks"], path: "tasks/channel/{id}", traceId: response.traceId)
    }

    /// `POST tasks/:id/conversation`: makes sure the v2 conversation exists. 409
    /// `task_v2_not_enabled` / `task_without_conversation` → `.unavailable`.
    func ensureTaskConversation(id: String) async throws -> TaskConversationOutcome {
        do {
            let response = try await client.send(.post("tasks/\(Self.segment(id))/conversation"))
            let json = JSONValue.parse(response.data)
            let task = (json?["task"]).flatMap { try? $0.decode(TaskItem.self) }
            let channelId = json?["conversationChannelId"]?.stringValue
                ?? json?["channelId"]?.stringValue
                ?? json?["conversation"]?["channelId"]?.stringValue
                ?? json?["conversation"]?["id"]?.stringValue
                ?? task?.conversationChannelId
            return .ready(conversationChannelId: channelId, task: task)
        } catch let error as APIError where error.status == 409 {
            if let code = error.serverCode, ["task_v2_not_enabled", "task_without_conversation"].contains(code) {
                return .unavailable(code: code)
            }
            throw error
        }
    }

    /// `PATCH tasks/:id/claim` → `{ task }`.
    func claimTask(id: String) async throws -> TaskItem? {
        let response = try await client.send(APIRequest(method: "PATCH", path: "tasks/\(Self.segment(id))/claim"))
        return try Self.decodeTask(response, path: "tasks/{id}/claim")
    }

    /// `PATCH tasks/:id/unclaim` → `{ task }`.
    func unclaimTask(id: String) async throws -> TaskItem? {
        let response = try await client.send(APIRequest(method: "PATCH", path: "tasks/\(Self.segment(id))/unclaim"))
        return try Self.decodeTask(response, path: "tasks/{id}/unclaim")
    }

    /// `PATCH tasks/:id/status { status, reason? }`. `reason` is only sent for Backlog, trimmed,
    /// at most 500 characters, and only when not blank (anything else is
    /// `task_status_reason_invalid`). Answers `{ task }` (unverified: nil when it does not).
    func setTaskStatus(id: String, status: TaskStatus, reason: String? = nil) async throws -> TaskItem? {
        struct Body: Encodable {
            let status: String
            let reason: String?
        }
        let body = Body(status: status.wire, reason: Self.backlogReason(reason, for: status))
        let response = try await client.send(.json("PATCH", "tasks/\(Self.segment(id))/status", body: body))
        return try Self.decodeTask(response, path: "tasks/{id}/status")
    }

    /// `PATCH tasks/:id/assignee { assignee: {type, id} | null, expectedRevision? }` → `{ task }`.
    /// 409 carries `currentRevision`.
    func setTaskAssignee(id: String, assignee: TaskActor?, expectedRevision: Int64?) async throws -> TaskItem? {
        let body = AssigneeBody(assignee: assignee, expectedRevision: expectedRevision)
        let response = try await client.send(.json("PATCH", "tasks/\(Self.segment(id))/assignee", body: body))
        return try Self.decodeTask(response, path: "tasks/{id}/assignee")
    }

    /// `PATCH tasks/:id { title?, description?, clearDescription?, expectedRevision? }` → `{ task }`.
    /// 400 for an empty title, 409 with `currentRevision`, 403 with a sentence.
    func editTask(id: String, title: String?, description: String?, clearDescription: Bool = false, expectedRevision: Int64?) async throws -> TaskItem? {
        struct Body: Encodable {
            let title: String?
            let description: String?
            let clearDescription: Bool?
            let expectedRevision: Int64?
        }
        let body = Body(title: title, description: clearDescription ? nil : description, clearDescription: clearDescription ? true : nil, expectedRevision: expectedRevision)
        let response = try await client.send(.json("PATCH", "tasks/\(Self.segment(id))", body: body))
        return try Self.decodeTask(response, path: "tasks/{id}")
    }

    /// `DELETE tasks/:id` → `{ ok: true }`. Creator, or owners/admins (`deleteAnyTask`).
    func deleteTask(id: String) async throws {
        let response = try await client.send(.delete("tasks/\(Self.segment(id))"))
        try Self.requireOk(response, path: "tasks/{id}")
    }

    // MARK: Helpers

    /// The `reason` a status change sends: Backlog only, trimmed, ≤ 500, nil when blank.
    static func backlogReason(_ reason: String?, for status: TaskStatus) -> String? {
        guard status == .backlog, let reason else { return nil }
        let line = reason.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return line.isEmpty ? nil : String(line.prefix(500))
    }

    /// `{ task }` or the bare task; nil for an answer without one (`{ ok: true }`, empty body).
    static func decodeTask(_ response: HTTPResponse, path: String) throws -> TaskItem? {
        guard let json = JSONValue.parse(response.data), json.objectValue != nil else { return nil }
        if let inner = json["task"], !inner.isNull {
            do {
                return try inner.decode(TaskItem.self)
            } catch {
                throw APIError.decoding(path: path, detail: RaftHTTPClient.describe(error), traceId: response.traceId)
            }
        }
        return try? json.decode(TaskItem.self)
    }
}

/// `{ assignee: {type, id} | null, expectedRevision? }`: `null` is written explicitly (a
/// synthesized `Encodable` would drop it, and an absent `assignee` is not "unassign").
struct AssigneeBody: Encodable {
    let assignee: TaskActor?
    let expectedRevision: Int64?

    private enum CodingKeys: String, CodingKey { case assignee, expectedRevision }
    private struct Ref: Encodable {
        let type: String
        let id: String
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if let assignee {
            try c.encode(Ref(type: assignee.type, id: assignee.id), forKey: .assignee)
        } else {
            try c.encodeNil(forKey: .assignee)
        }
        try c.encodeIfPresent(expectedRevision, forKey: .expectedRevision)
    }
}
