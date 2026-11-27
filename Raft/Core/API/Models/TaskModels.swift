import Foundation

// Tasks (§15): wire models for `tasks/*`. Field names are the live server's (checked 2026-11-25 on
// api.raft.build: camelCase rows, `next_cursor` envelope key). Decoding is lenient like `Channel`;
// snake_case spellings are accepted too in case a route answers with them.

/// A task's status. Unknown wire values decode to `.unknown` (shown neutral, never sent).
enum TaskStatus: String, CaseIterable, Sendable, Hashable, Codable {
    case backlog
    case todo
    case inProgress = "in_progress"
    case inReview = "in_review"
    case done
    case closed
    case unknown

    init(wire: String?) {
        self = wire.flatMap { TaskStatus(rawValue: $0.lowercased()) } ?? .unknown
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(wire: try? container.decode(String.self))
    }

    /// Menus and group order (§15.1): In progress · Todo · Backlog · Done · Closed. In review is
    /// retired for v2 tasks: never offered, grouped under In progress.
    static let menuOrder: [TaskStatus] = [.inProgress, .todo, .backlog, .done, .closed]
    /// What a new task may start as (§15.7); Todo is the default.
    static let createOptions: [TaskStatus] = [.backlog, .todo, .inProgress]

    /// The group a task is listed under (In review → In progress).
    var groupKey: TaskStatus { self == .inReview ? .inProgress : self }

    /// Todo, In progress, In review: counts as open (staleness, Channel info count).
    var isOpen: Bool { self == .todo || self == .inProgress || self == .inReview }

    /// Done or Closed.
    var isFinished: Bool { self == .done || self == .closed }

    /// The status as the server spells it (`unknown` is never sent).
    var wire: String { rawValue }

    /// Translated name (`tasks_status_*`).
    var name: String { TaskStrings.statusName(self) }
}

/// A person, agent or the system acting on a task (creator, assignee).
struct TaskActor: Hashable, Sendable, Codable {
    /// `user`, `agent` or `system`.
    var type: String
    var id: String
    var name: String?

    init(type: String, id: String, name: String? = nil) {
        self.type = type
        self.id = id
        self.name = name
    }

    var isAgent: Bool { type == "agent" }
}

/// One task (`GET tasks/server`, `tasks/channel/:id`, `{task}` answers, realtime payloads).
struct TaskItem: Identifiable, Hashable, Sendable, Decodable {
    var id: String
    /// Bumped on every change; sent back as `expectedRevision` to detect concurrent edits.
    var revision: Int64
    /// `taskNumber`: shown as `#N`, unique per channel.
    var number: Int
    var messageId: String?
    var channelId: String
    var channelName: String?
    /// `channel`, `private`, `dm`, `joint`.
    var channelType: String?
    var threadId: String?
    var title: String
    /// Full text; nil in `detail=summary` rows (see `hasDescription`).
    var description: String?
    var hasDescription: Bool
    var descriptionBytes: Int?
    var status: TaskStatus
    var source: String?
    var creator: TaskActor?
    var assignee: TaskActor?
    var claimedAt: Date?
    var createdAt: Date?
    var updatedAt: Date?
    var completedAt: Date?
    var lastActivityAt: Date?
    /// Set (e.g. `historical_joint_task`) when the task cannot be changed.
    var readOnlyReason: String?
    var hostMessageId: String?
    var sourceMessageId: String?
    var sourceRecorded: Bool
    /// The task's own conversation (v2). Nil until `POST tasks/:id/conversation` made it, and
    /// absent from summary rows.
    var conversationChannelId: String?
    var conversationAnchored: Bool
    var conversationReplyCount: Int
    var isLegacy: Bool
    var sourceSenderType: String?
    var sourceSenderId: String?

    init(
        id: String,
        revision: Int64 = 1,
        number: Int,
        channelId: String,
        channelName: String? = nil,
        channelType: String? = "channel",
        title: String,
        description: String? = nil,
        status: TaskStatus = .todo,
        creator: TaskActor? = nil,
        assignee: TaskActor? = nil,
        createdAt: Date? = nil,
        updatedAt: Date? = nil,
        completedAt: Date? = nil,
        lastActivityAt: Date? = nil,
        readOnlyReason: String? = nil,
        messageId: String? = nil,
        hostMessageId: String? = nil,
        sourceMessageId: String? = nil,
        conversationChannelId: String? = nil,
        conversationReplyCount: Int = 0,
        isLegacy: Bool = false,
        sourceSenderType: String? = nil,
        sourceSenderId: String? = nil
    ) {
        self.id = id
        self.revision = revision
        self.number = number
        self.messageId = messageId
        self.channelId = channelId
        self.channelName = channelName
        self.channelType = channelType
        threadId = nil
        self.title = title
        self.description = description
        hasDescription = !(description ?? "").isEmpty
        descriptionBytes = description.map { $0.utf8.count }
        self.status = status
        source = nil
        self.creator = creator
        self.assignee = assignee
        claimedAt = nil
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.completedAt = completedAt
        self.lastActivityAt = lastActivityAt
        self.readOnlyReason = readOnlyReason
        self.hostMessageId = hostMessageId
        self.sourceMessageId = sourceMessageId
        sourceRecorded = sourceMessageId != nil
        self.conversationChannelId = conversationChannelId
        conversationAnchored = false
        self.conversationReplyCount = conversationReplyCount
        self.isLegacy = isLegacy
        self.sourceSenderType = sourceSenderType
        self.sourceSenderId = sourceSenderId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyCodingKey.self)
        func key(_ names: [String]) -> AnyCodingKey? {
            names.lazy.map { AnyCodingKey($0) }.first { c.contains($0) }
        }
        func string(_ names: String...) -> String? {
            guard let k = key(names) else { return nil }
            if let text = c.lenient(k, as: String.self) { return text }
            return c.flexibleInt64(k).map(String.init)
        }
        func int64(_ names: String...) -> Int64? { key(names).flatMap { c.flexibleInt64($0) } }
        func bool(_ names: String...) -> Bool? { key(names).flatMap { c.lenient($0, as: Bool.self) } }
        func date(_ names: String...) -> Date? { key(names).flatMap { RaftDate.parse(c.timestamp($0)) } }
        func person(type: String, id: String, name: String) -> TaskActor? {
            guard let actorId = string(id, snake(id)), !actorId.isEmpty else { return nil }
            return TaskActor(type: string(type, snake(type)) ?? "user", id: actorId, name: string(name, snake(name)))
        }

        guard let id = string("id", "taskId", "task_id"), !id.isEmpty else {
            throw DecodingError.keyNotFound(AnyCodingKey("id"), .init(codingPath: c.codingPath, debugDescription: "task id"))
        }
        guard let channelId = string("channelId", "channel_id"), !channelId.isEmpty else {
            throw DecodingError.keyNotFound(AnyCodingKey("channelId"), .init(codingPath: c.codingPath, debugDescription: "task channel"))
        }
        guard let number = int64("taskNumber", "task_number", "number").flatMap({ Int(exactly: $0) }) else {
            throw DecodingError.keyNotFound(AnyCodingKey("taskNumber"), .init(codingPath: c.codingPath, debugDescription: "task number"))
        }
        self.id = id
        self.channelId = channelId
        self.number = number
        revision = int64("revision") ?? 0
        messageId = string("messageId", "message_id")
        channelName = string("channelName", "channel_name")
        channelType = string("channelType", "channel_type")
        threadId = string("threadId", "thread_id")
        title = string("title") ?? ""
        description = string("description")
        hasDescription = bool("hasDescription", "has_description") ?? !(description ?? "").isEmpty
        descriptionBytes = int64("descriptionBytes", "description_bytes").flatMap { Int(exactly: $0) }
        status = TaskStatus(wire: string("status"))
        source = string("source")
        creator = person(type: "createdByType", id: "createdById", name: "createdByName")
        assignee = person(type: "claimedByType", id: "claimedById", name: "claimedByName")
        claimedAt = date("claimedAt", "claimed_at")
        createdAt = date("createdAt", "created_at")
        updatedAt = date("updatedAt", "updated_at")
        completedAt = date("completedAt", "completed_at")
        lastActivityAt = date("lastActivityAt", "last_activity_at", "activityAt", "activity_at")
        let reason = string("readOnlyReason", "read_only_reason")
        readOnlyReason = (reason ?? "").isEmpty ? nil : reason
        hostMessageId = string("hostMessageId", "host_message_id")
        sourceMessageId = string("sourceMessageId", "source_message_id")
        sourceRecorded = bool("sourceRecorded", "source_recorded") ?? (sourceMessageId != nil)
        conversationChannelId = string("conversationChannelId", "conversation_channel_id")
        conversationAnchored = bool("conversationAnchored", "conversation_anchored") ?? false
        conversationReplyCount = int64("conversationReplyCount", "conversation_reply_count").flatMap { Int(exactly: $0) } ?? 0
        isLegacy = bool("isLegacy", "is_legacy") ?? false
        sourceSenderType = string("sourceSenderType", "source_sender_type")
        sourceSenderId = string("sourceSenderId", "source_sender_id")
    }

    /// `lastActivityAt ?? updatedAt`: list sorting and staleness.
    var activityDate: Date? { lastActivityAt ?? updatedAt ?? createdAt }

    /// The title, or `#N` when it is blank.
    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "#\(number)" : trimmed
    }

    /// Nothing about the task can be changed (a legacy task, or the server says so).
    var isReadOnly: Bool { readOnlyReason != nil || isLegacy }

    /// `#ship-mobile:#12` (the copyable ref); `#12` without a channel name.
    func refText(channelName name: String? = nil) -> String {
        var bare = name ?? channelName ?? ""
        while bare.hasPrefix("#") { bare.removeFirst() }
        return bare.isEmpty ? "#\(number)" : "#\(bare):#\(number)"
    }

    /// The `"channelId#n"` key of `TaskStore`'s ref cache.
    var refKey: String { TaskItem.refKey(channelId: channelId, number: number) }

    static func refKey(channelId: String, number: Int) -> String { "\(channelId)#\(number)" }
}

/// camelCase → snake_case (`createdByType` → `created_by_type`).
private func snake(_ name: String) -> String {
    var out = ""
    for character in name {
        if character.isUppercase {
            out.append("_")
            out.append(contentsOf: character.lowercased())
        } else {
            out.append(character)
        }
    }
    return out
}

/// `{ tasks, next_cursor }` (`GET tasks/server`), `{ tasks }` (`GET tasks/channel/:id`), or a bare array.
struct TaskPage: Sendable, Hashable, Decodable {
    var tasks: [TaskItem]
    var nextCursor: String?

    init(tasks: [TaskItem], nextCursor: String? = nil) {
        self.tasks = tasks
        self.nextCursor = nextCursor
    }

    init(from decoder: Decoder) throws {
        if let bare = try? decoder.singleValueContainer().decode(LenientArray<TaskItem>.self) {
            tasks = bare.elements
            nextCursor = nil
            return
        }
        let c = try decoder.container(keyedBy: AnyCodingKey.self)
        tasks = c.lenientArray(AnyCodingKey("tasks"))
        let cursor: String? = c.lenient(AnyCodingKey("next_cursor")) ?? c.lenient(AnyCodingKey("nextCursor"))
        nextCursor = (cursor ?? "").isEmpty ? nil : cursor
    }
}

/// `GET tasks/server/counts`: `{ counts: {backlog,todo,in_progress,done,closed}, relations:
/// {assigned_to_me,created_by_me,from_my_message} }`. The live server folds In review into
/// `in_progress` here.
struct TaskCounts: Sendable, Hashable, Decodable {
    var byStatus: [TaskStatus: Int]
    var relations: [String: Int]

    init(byStatus: [TaskStatus: Int], relations: [String: Int] = [:]) {
        self.byStatus = byStatus
        self.relations = relations
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyCodingKey.self)
        var statuses: [TaskStatus: Int] = [:]
        for (name, value) in c.lenient(AnyCodingKey("counts"), as: [String: JSONValue].self) ?? [:] {
            let status = TaskStatus(wire: name)
            guard status != .unknown, let count = value.int64Value.flatMap({ Int(exactly: $0) }) else { continue }
            statuses[status, default: 0] += count
        }
        byStatus = statuses
        var relations: [String: Int] = [:]
        for (name, value) in c.lenient(AnyCodingKey("relations"), as: [String: JSONValue].self) ?? [:] {
            if let count = value.int64Value.flatMap({ Int(exactly: $0) }) { relations[name] = count }
        }
        self.relations = relations
    }

    /// Todo + In progress (+ In review when counted apart): Channel info's Tasks row.
    var openCount: Int {
        TaskStatus.allCases.filter(\.isOpen).reduce(0) { $0 + (byStatus[$1] ?? 0) }
    }
}

/// One entry of `GET tasks/:id/history` (`{ events }`, oldest first). `payload` per type, live:
/// `status_changed {from, to, reason?}`, `assignee_changed {assigneeId, assigneeType,
/// previousAssigneeId?, previousAssigneeType?}` (ids only, no names).
struct TaskHistoryEvent: Identifiable, Sendable, Hashable, Decodable {
    var id: String
    var seq: Int64?
    var eventType: String
    var actorType: String?
    var actorName: String?
    var payload: JSONValue
    var createdAt: Date?

    /// Not shown (research §4).
    static let hiddenTypes: Set<String> = ["resource_receipt_recorded"]

    init(id: String, seq: Int64? = nil, eventType: String, actorType: String? = nil, actorName: String? = nil, payload: JSONValue = .null, createdAt: Date? = nil) {
        self.id = id
        self.seq = seq
        self.eventType = eventType
        self.actorType = actorType
        self.actorName = actorName
        self.payload = payload
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey { case id, seq, eventType, actorType, actorName, payload, createdAt }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.requiredId(.id)
        seq = c.flexibleInt64(.seq)
        eventType = c.lenient(.eventType) ?? ""
        actorType = c.lenient(.actorType)
        actorName = c.lenient(.actorName)
        payload = c.lenient(.payload) ?? .null
        createdAt = RaftDate.parse(c.timestamp(.createdAt))
    }
}

/// `GET tasks/server` sort (`cursor` is only valid with the same sort). The server's own
/// default is not `activity`, so it is always sent.
enum TaskSort: String, CaseIterable, Sendable, Hashable, Codable {
    case activity
    case activityAsc = "activity_asc"
    case created
}

/// One `assignee=` filter value.
enum AssigneeFilter: Hashable, Sendable {
    case user(String)
    case agent(String)
    case unassigned

    var wire: String {
        switch self {
        case .user(let id): "user:\(id)"
        case .agent(let id): "agent:\(id)"
        case .unassigned: "unassigned"
        }
    }

    init?(wire: String) {
        if wire == "unassigned" { self = .unassigned; return }
        let parts = wire.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, !parts[1].isEmpty else { return nil }
        switch parts[0] {
        case "user": self = .user(parts[1])
        case "agent": self = .agent(parts[1])
        default: return nil
        }
    }

    /// Whether `task` passes this filter.
    func matches(_ task: TaskItem) -> Bool {
        switch self {
        case .unassigned: task.assignee == nil
        case .user(let id): task.assignee?.type == "user" && task.assignee?.id == id
        case .agent(let id): task.assignee?.type == "agent" && task.assignee?.id == id
        }
    }

    /// Whether `task` was created by this person or agent (the `creator=` filter; `.unassigned`
    /// is not a creator and matches nothing).
    func matchesCreator(_ task: TaskItem) -> Bool {
        switch self {
        case .unassigned: false
        case .user(let id): task.creator?.type == "user" && task.creator?.id == id
        case .agent(let id): task.creator?.type == "agent" && task.creator?.id == id
        }
    }
}

/// The filters of `GET tasks/server` (and `/counts`).
struct TaskQuery: Hashable, Sendable {
    var statuses: Set<TaskStatus> = []
    var channelIds: [String] = []
    var assignees: [AssigneeFilter] = []
    /// `creator=user:id|agent:id` (comma list), the filter bar's Creator chip (§15.12 §7).
    var creators: [AssigneeFilter] = []
    /// `assigned_to_me`, `created_by_me` or `from_my_message` (one value; the live server refuses
    /// a comma list with 400 INVALID_TASK_FILTER).
    var relation: String?
    var completedSince: Date?
    /// Title words, `12` or `#12` (≤ 200 characters).
    var q: String?
    var sort: TaskSort = .activity
    var limit: Int?
    var cursor: String?
    /// `detail=summary`: no description text (smaller rows).
    var summary = true

    static let maxSearchLength = 200

    /// Statuses as sent: in menu order, with `in_review` added to `in_progress` (the server does
    /// not add it by itself).
    var wireStatuses: [String] {
        var set = statuses
        set.remove(.unknown)
        if set.contains(.inProgress) { set.insert(.inReview) }
        let order: [TaskStatus] = [.inProgress, .inReview, .todo, .backlog, .done, .closed]
        return order.filter(set.contains).map(\.wire)
    }

    var queryItems: [URLQueryItem] {
        var items: [URLQueryItem] = []
        let statuses = wireStatuses
        if !statuses.isEmpty { items.append(URLQueryItem(name: "status", value: statuses.joined(separator: ","))) }
        if !channelIds.isEmpty { items.append(URLQueryItem(name: "channel", value: channelIds.joined(separator: ","))) }
        if !assignees.isEmpty { items.append(URLQueryItem(name: "assignee", value: assignees.map(\.wire).joined(separator: ","))) }
        let creatorValues = creators.filter { $0 != .unassigned }.map(\.wire)
        if !creatorValues.isEmpty { items.append(URLQueryItem(name: "creator", value: creatorValues.joined(separator: ","))) }
        if let relation, !relation.isEmpty { items.append(URLQueryItem(name: "relation", value: relation)) }
        if let completedSince {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            items.append(URLQueryItem(name: "completed_since", value: formatter.string(from: completedSince)))
        }
        if let text = q?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            items.append(URLQueryItem(name: "q", value: String(text.prefix(Self.maxSearchLength))))
        }
        items.append(URLQueryItem(name: "sort", value: sort.rawValue))
        if let limit { items.append(URLQueryItem(name: "limit", value: String(min(500, max(1, limit))))) }
        if let cursor, !cursor.isEmpty { items.append(URLQueryItem(name: "cursor", value: cursor)) }
        if summary { items.append(URLQueryItem(name: "detail", value: "summary")) }
        return items
    }

    /// The filters (status, channel, assignee, creator) a task must pass to be listed (realtime inserts).
    /// `q` is not checked: a searched list only patches what it already holds.
    func matchesFilters(_ task: TaskItem) -> Bool {
        if !statuses.isEmpty {
            var set = statuses
            if set.contains(.inProgress) { set.insert(.inReview) }
            if !set.contains(task.status) { return false }
        }
        if !channelIds.isEmpty, !channelIds.contains(task.channelId) { return false }
        if !assignees.isEmpty, !assignees.contains(where: { $0.matches(task) }) { return false }
        if !creators.isEmpty, !creators.contains(where: { $0.matchesCreator(task) }) { return false }
        return true
    }

    var hasSearch: Bool { !(q ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// How `POST tasks/:id/conversation` went.
enum TaskConversationOutcome: Sendable, Hashable {
    /// The conversation exists (its channel id when the answer names it, and the task when sent).
    case ready(conversationChannelId: String?, task: TaskItem?)
    /// 409 `task_v2_not_enabled` / `task_without_conversation`: there is nothing to open.
    case unavailable(code: String)
}
