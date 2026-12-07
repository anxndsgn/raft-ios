import Foundation

// MARK: Agents page (§16.3–16.6) wire models

/// A computer of `GET servers/{id}/machines` (server `buildMachineList`): what the agent rows
/// and the detail page show about where an agent runs.
struct AgentMachine: Sendable, Hashable, Decodable, Identifiable {
    var id: String
    var name: String?
    var hostname: String?
    /// `online` / `offline`.
    var status: String?
    var lastHeartbeat: String?
    var ownerUserId: String?
    /// The owner's name (`owner.displayName ?? owner.name`); nil for a public computer.
    var ownerName: String?

    private enum CodingKeys: String, CodingKey { case id, name, hostname, status, lastHeartbeat, ownerUserId, owner }

    init(id: String, name: String? = nil, hostname: String? = nil, status: String? = nil, lastHeartbeat: String? = nil, ownerUserId: String? = nil, ownerName: String? = nil) {
        self.id = id
        self.name = name
        self.hostname = hostname
        self.status = status
        self.lastHeartbeat = lastHeartbeat
        self.ownerUserId = ownerUserId
        self.ownerName = ownerName
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.requiredId(.id)
        name = c.lenient(.name)
        hostname = c.lenient(.hostname)
        status = c.lenient(.status)
        lastHeartbeat = c.timestamp(.lastHeartbeat)
        ownerUserId = c.lenient(.ownerUserId)
        let owner = c.lenient(.owner, as: JSONValue.self)
        ownerName = [owner?["displayName"]?.stringValue, owner?["name"]?.stringValue].compactMap { $0 }.first { !$0.isEmpty }
    }

    var isOnline: Bool { status?.lowercased() == "online" }

    var visibleName: String? {
        [name, hostname].compactMap { $0 }.first { !$0.isEmpty }
    }
}

/// Explicit sub-agent lineage metadata nested in `entry.subagent` of an activity log row.
struct AgentLogSubagentMeta: Sendable, Hashable {
    var parentToolUseId: String?
    var subagentType: String?
    var model: String?
    var taskId: String?
    var phase: String?
    var outcome: String?

    init(
        parentToolUseId: String? = nil,
        subagentType: String? = nil,
        model: String? = nil,
        taskId: String? = nil,
        phase: String? = nil,
        outcome: String? = nil
    ) {
        self.parentToolUseId = parentToolUseId
        self.subagentType = subagentType
        self.model = model
        self.taskId = taskId
        self.phase = phase
        self.outcome = outcome
    }

    init?(json: JSONValue?) {
        guard let json, json.objectValue != nil else { return nil }
        let parentToolUseId = json["parentToolUseId"]?.stringValue
        let subagentType = json["subagentType"]?.stringValue
        let model = json["model"]?.stringValue
        let taskId = json["taskId"]?.stringValue
        let phase = json["phase"]?.stringValue
        let outcome = json["outcome"]?.stringValue
        guard parentToolUseId != nil || subagentType != nil || model != nil || taskId != nil || phase != nil || outcome != nil else {
            return nil
        }
        self.init(
            parentToolUseId: parentToolUseId,
            subagentType: subagentType,
            model: model,
            taskId: taskId,
            phase: phase,
            outcome: outcome
        )
    }
}

/// One step of `GET agents/{id}/activity-log` (`{ timestamp, entry: { kind, ... } }`).
struct AgentLogEntry: Sendable, Hashable, Identifiable {
    var id: String
    var timestamp: Date?
    var kind: String
    var text: String?
    var summary: String?
    var title: String?
    var toolName: String?
    /// The tool's input, flattened to the path / command / query it acts on.
    var toolTarget: String?
    /// Tool call id (`entry.callId`) used to correlate spawn calls with child sub-agent events.
    var callId: String?
    /// Title extracted from spawn tool input (with Codex `spawnAgent:` prefix stripped).
    var spawnTitle: String?
    /// Explicit sub-agent lineage object (`entry.subagent`).
    var subagent: AgentLogSubagentMeta?
    var activity: String?
    var detail: String?
    var detailKind: String?
    /// A `status` step's turn trigger sender (`trigger.sender.name`), when it has one.
    var actor: String?

    init(
        id: String,
        timestamp: Date?,
        kind: String,
        text: String? = nil,
        summary: String? = nil,
        title: String? = nil,
        toolName: String? = nil,
        toolTarget: String? = nil,
        callId: String? = nil,
        spawnTitle: String? = nil,
        subagent: AgentLogSubagentMeta? = nil,
        activity: String? = nil,
        detail: String? = nil,
        detailKind: String? = nil,
        actor: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.kind = kind
        self.text = text
        self.summary = summary
        self.title = title
        self.toolName = toolName
        self.toolTarget = toolTarget
        self.callId = callId
        self.spawnTitle = spawnTitle
        self.subagent = subagent
        self.activity = activity
        self.detail = detail
        self.detailKind = detailKind
        self.actor = actor
    }

    /// Decoded from one element of the log; nil when it has no `entry.kind`.
    init?(json: JSONValue, index: Int) {
        let entry = json["entry"] ?? json
        guard let kind = entry["kind"]?.stringValue, !kind.isEmpty else { return nil }
        let stamp = json["timestamp"]
        let date: Date? = {
            if let text = stamp?.stringValue { return RaftDate.parse(text) }
            if let number = stamp?.doubleValue {
                return Date(timeIntervalSince1970: number > 100_000_000_000 ? number / 1000 : number)
            }
            return nil
        }()
        let toolInput = entry["toolInput"]
        self.init(
            id: "\(index)|\(stamp?.stringValue ?? stamp?.doubleValue.map { String($0) } ?? "")|\(kind)",
            timestamp: date,
            kind: kind,
            text: entry["text"]?.stringValue,
            summary: entry["summary"]?.stringValue,
            title: entry["title"]?.stringValue,
            toolName: entry["toolName"]?.stringValue,
            toolTarget: Self.target(of: toolInput),
            callId: entry["callId"]?.stringValue,
            spawnTitle: Self.extractSpawnTitle(from: toolInput),
            subagent: AgentLogSubagentMeta(json: entry["subagent"]),
            activity: entry["activity"]?.stringValue,
            detail: entry["detail"]?.stringValue,
            detailKind: entry["detailKind"]?.stringValue,
            actor: entry["trigger"]?["sender"]?["name"]?.stringValue ?? entry["trigger"]?["sender"]?["displayName"]?.stringValue
        )
    }

    /// Extracts a human-readable sub-agent spawn title from `toolInput`, stripping Codex's
    /// `spawnAgent:` prefix when present.
    static func extractSpawnTitle(from input: JSONValue?) -> String? {
        guard let input else { return nil }
        let raw: String?
        if let text = input.stringValue {
            if let parsed = JSONValue.parse(Data(text.utf8)), parsed.objectValue != nil {
                return extractSpawnTitle(from: parsed)
            }
            raw = text
        } else {
            raw = ["description", "prompt", "title", "task", "message", "input"]
                .compactMap { input[$0]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
        }
        guard let raw else { return nil }
        let stripped = stripCodexSpawnPrefix(raw)
        return stripped.isEmpty ? nil : stripped
    }

    static func stripCodexSpawnPrefix(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("spawnAgent") else { return trimmed }
        let rest = trimmed.dropFirst("spawnAgent".count)
        if rest.isEmpty { return "" }
        guard rest.first == ":" else { return trimmed }
        return rest.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The part of a tool's input worth a line: a path, a command, a pattern or a URL.
    static func target(of input: JSONValue?) -> String? {
        guard let input else { return nil }
        if let text = input.stringValue {
            // Some runtimes send the input as JSON text.
            if let parsed = JSONValue.parse(Data(text.utf8)), parsed.objectValue != nil { return target(of: parsed) }
            return text.isEmpty ? nil : text
        }
        for key in ["file_path", "path", "filePath", "notebook_path", "command", "cmd", "pattern", "query", "url", "description"] {
            if let value = input[key]?.stringValue, !value.isEmpty { return value }
        }
        return nil
    }
}

/// What `POST agents/{id}/interrupt-turn` did.
enum AgentInterruptOutcome: String, Sendable, Equatable {
    case interrupted
    case restarted
    case notRunning

    init(wire: String?) {
        switch wire?.lowercased() {
        case "interrupted": self = .interrupted
        case "restarted": self = .restarted
        default: self = .notRunning
        }
    }
}

/// `GET servers/{id}/agent-usage` for one agent and one day: turns and tokens, whether its
/// computer reports usage, and the latest context window reading.
struct AgentUsageSummary: Sendable, Hashable {
    /// False when the computer (or runtime) does not report usage ("Not reported").
    var reported: Bool
    var turns: Int
    var tokens: Int64
    var contextUsed: Int64?
    var contextWindow: Int64?

    static let empty = AgentUsageSummary(reported: true, turns: 0, tokens: 0)

    var hasUsage: Bool { turns > 0 || tokens > 0 }

    /// Reads the usage body (snake_case from the server, camelCase from older builds) for
    /// `agentId`, summing the rows of `days`.
    static func parse(_ data: Data, agentId: String, days: Set<String>) -> AgentUsageSummary {
        guard let root = JSONValue.parse(data) else { return .empty }
        func field(_ object: JSONValue, _ names: String...) -> JSONValue? {
            for name in names { if let value = object[name], value != .null { return value } }
            return nil
        }
        func id(_ object: JSONValue) -> String? { field(object, "agent_id", "agentId")?.stringValue }
        var summary = AgentUsageSummary.empty
        if let agent = root["agents"]?.arrayValue?.first(where: { id($0) == agentId }) {
            let computer = field(agent, "computer_reports_usage", "computerReportsUsage")?.boolValue
            let runtime = field(agent, "runtime_reports_usage", "runtimeReportsUsage")?.boolValue
            summary.reported = computer != false && runtime != false
        }
        for row in root["rows"]?.arrayValue ?? [] where id(row) == agentId {
            if let day = field(row, "day")?.stringValue, !days.contains(String(day.prefix(10))) { continue }
            summary.turns += Int(field(row, "turns")?.int64Value ?? 0)
            // Same count as the Usage page's default (§19.3.5): new input + cache write + output.
            // Cache reads are left out; reasoning is already inside output.
            for key in [("input_new", "inputNew"), ("cache_write", "cacheWrite"), ("output", "output")] {
                summary.tokens += field(row, key.0, key.1)?.int64Value ?? 0
            }
        }
        let readings = (root["context"]?.arrayValue ?? []).filter { id($0) == agentId }
        let latest = readings.max { (RaftDate.parse(field($0, "at")?.stringValue) ?? .distantPast) < (RaftDate.parse(field($1, "at")?.stringValue) ?? .distantPast) }
        if let latest {
            summary.contextUsed = field(latest, "context_used", "contextUsed")?.int64Value
            summary.contextWindow = field(latest, "context_window", "contextWindow")?.int64Value
        }
        return summary
    }
}

/// One scheduled reminder of `GET reminders?ownerAgentId=` (`ReminderSummary`).
struct AgentReminder: Sendable, Hashable, Decodable, Identifiable {
    var id: String
    var title: String
    var fireAt: String?
    var status: String?
    /// `#channel` when it posts to a channel.
    var msgRef: String?
    var msgPermalink: String?
    /// The server's English rule ("daily at 10:00 Asia/Shanghai"); nil for a one-off.
    var recurrence: String?

    private enum CodingKeys: String, CodingKey { case reminderId, id, title, fireAt, status, msgRef, msgPermalink, recurrence }

    init(id: String, title: String, fireAt: String?, status: String? = "scheduled", msgRef: String? = nil, msgPermalink: String? = nil, recurrence: String? = nil) {
        self.id = id
        self.title = title
        self.fireAt = fireAt
        self.status = status
        self.msgRef = msgRef
        self.msgPermalink = msgPermalink
        self.recurrence = recurrence
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let value: String = c.lenient(.reminderId), !value.isEmpty {
            id = value
        } else {
            id = try c.requiredId(.id)
        }
        title = c.lenient(.title) ?? ""
        fireAt = c.timestamp(.fireAt)
        status = c.lenient(.status)
        msgRef = c.lenient(.msgRef)
        msgPermalink = c.lenient(.msgPermalink)
        let rule = c.lenient(.recurrence, as: JSONValue.self)
        recurrence = rule?["description"]?.stringValue ?? rule?.stringValue
    }

    var fireDate: Date? { RaftDate.parse(fireAt) }

    /// The channel of `.../s/<slug>/channel/<channelId>` when the reminder posts to one.
    var channelId: String? {
        guard let msgRef, msgRef.hasPrefix("#"), let link = msgPermalink, let url = URL(string: link) else { return nil }
        let parts = url.pathComponents
        guard let index = parts.firstIndex(of: "channel"), parts.indices.contains(index + 1) else { return nil }
        let id = parts[index + 1]
        return id.isEmpty ? nil : id
    }

    /// The channel's name without `#`.
    var channelName: String? {
        guard let msgRef, msgRef.hasPrefix("#") else { return nil }
        let name = String(msgRef.dropFirst())
        return name.isEmpty ? nil : name
    }
}
