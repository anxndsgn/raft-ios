import Foundation

// MARK: Optional Patch Field (explicit null vs omit)

/// Encodes a tri-state JSON patch field: omit the key, emit explicit `null`, or emit a value.
enum PatchValue<Value: Encodable & Sendable>: Sendable {
    case omit
    case null
    case value(Value)
}

extension PatchValue: Equatable where Value: Equatable {}

// MARK: Module A — Edit Agent & Runtime Form Save (§24.3)

/// Server-reported config application outcome from `PATCH agents/:id`.
enum AgentConfigApply: String, Sendable, Hashable {
    case applied
    case restarted
    case whenIdle = "when_idle"
    case saved

    init?(wire: String?) {
        guard let wire = wire?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !wire.isEmpty else {
            return nil
        }
        self.init(rawValue: wire)
    }
}

/// Non-fatal save warning returned by `PATCH agents/:id`.
struct AgentSaveWarning: Sendable, Hashable, Decodable {
    var code: String
    var url: String?
    var serverId: String?
    var serverName: String?
    var unreadable: [String]

    private enum CodingKeys: String, CodingKey { case code, url, server, unreadable }

    init(code: String, url: String? = nil, serverId: String? = nil, serverName: String? = nil, unreadable: [String] = []) {
        self.code = code
        self.url = url
        self.serverId = serverId
        self.serverName = serverName
        self.unreadable = unreadable
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = c.lenient(.code) ?? ""
        url = c.lenient(.url)
        let srv = c.lenient(.server, as: JSONValue.self)
        serverId = srv?["id"]?.stringValue
        serverName = srv?["name"]?.stringValue
        unreadable = c.lenient(.unreadable) ?? []
    }
}

/// Request body for `PATCH agents/:id`.
struct AgentPatchRequest: Encodable, Sendable {
    var name: String?
    var displayName: String?
    var description: PatchValue<String> = .omit
    var avatarUrl: PatchValue<String> = .omit
    var serverRole: PatchValue<String> = .omit
    var restartMode: AgentResetMode?
    var formDefinitionRef: RuntimeFormRef?
    var formValues: [String: JSONValue]?

    private enum CodingKeys: String, CodingKey {
        case name, displayName, description, avatarUrl, serverRole, restartMode, formDefinitionRef, formValues
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(displayName, forKey: .displayName)
        switch description {
        case .omit: break
        case .null: try c.encodeNil(forKey: .description)
        case .value(let v): try c.encode(v, forKey: .description)
        }
        switch avatarUrl {
        case .omit: break
        case .null: try c.encodeNil(forKey: .avatarUrl)
        case .value(let v): try c.encode(v, forKey: .avatarUrl)
        }
        switch serverRole {
        case .omit: break
        case .null: try c.encodeNil(forKey: .serverRole)
        case .value(let v): try c.encode(v, forKey: .serverRole)
        }
        try c.encodeIfPresent(restartMode?.rawValue, forKey: .restartMode)
        try c.encodeIfPresent(formDefinitionRef, forKey: .formDefinitionRef)
        try c.encodeIfPresent(formValues, forKey: .formValues)
    }
}

/// Decoded response of `PATCH agents/:id`: updated agent profile plus transient config-apply metadata.
struct AgentPatchResponse: Sendable, Hashable, Decodable {
    var agent: AgentProfile
    var configApply: AgentConfigApply?
    var configApplyNewSession: Bool
    var warnings: [AgentSaveWarning]

    private enum CodingKeys: String, CodingKey {
        case configApply, configApplyNewSession, warnings
    }

    init(
        agent: AgentProfile,
        configApply: AgentConfigApply? = nil,
        configApplyNewSession: Bool = false,
        warnings: [AgentSaveWarning] = []
    ) {
        self.agent = agent
        self.configApply = configApply
        self.configApplyNewSession = configApplyNewSession
        self.warnings = warnings
    }

    init(from decoder: Decoder) throws {
        agent = try AgentProfile(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        configApply = AgentConfigApply(wire: c.lenient(.configApply))
        configApplyNewSession = c.lenient(.configApplyNewSession) ?? false
        warnings = c.lenient(.warnings) ?? []
    }
}

/// Response of `GET agents/:id/runtime-form`: extends `RuntimeFormDefinition` with current values
/// and `writeOnlyKeepRequiresUnchanged` constraints.
struct AgentEditRuntimeForm: Sendable, Hashable, Decodable {
    var definition: RuntimeFormDefinition
    var values: [String: JSONValue]
    var writeOnlyKeepRequiresUnchanged: [String: [String]]

    private enum CodingKeys: String, CodingKey {
        case values, writeOnlyKeepRequiresUnchanged
    }

    init(
        definition: RuntimeFormDefinition,
        values: [String: JSONValue] = [:],
        writeOnlyKeepRequiresUnchanged: [String: [String]] = [:]
    ) {
        self.definition = definition
        self.values = values
        self.writeOnlyKeepRequiresUnchanged = writeOnlyKeepRequiresUnchanged
    }

    init(from decoder: Decoder) throws {
        definition = try RuntimeFormDefinition(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        values = c.lenient(.values) ?? [:]
        writeOnlyKeepRequiresUnchanged = c.lenient(.writeOnlyKeepRequiresUnchanged) ?? [:]
    }
}

// MARK: Module B — Lifecycle Reset & Archive (§24.4)

/// Three-tier reset mode for `POST agents/:id/reset`.
enum AgentResetMode: String, Sendable, Hashable, CaseIterable {
    case restart
    case session
    case full
}

/// Workspace handling option for `DELETE agents/:id`.
enum AgentArchiveWorkspaceMode: String, Sendable, Hashable, CaseIterable {
    case keep
    case delete
}

/// Workspace state of an archived agent.
enum AgentArchiveWorkspaceState: String, Sendable, Hashable {
    case onComputer = "on_computer"
    case deleted
    case unknown

    init(wire: String?) {
        switch wire?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "on_computer": self = .onComputer
        case "deleted": self = .deleted
        default: self = .unknown
        }
    }
}

/// One row of `GET agents/archived` (`{ agents: [...] }`).
struct ArchivedAgentSummary: Sendable, Hashable, Decodable, Identifiable {
    var agentId: String
    var name: String
    var displayName: String?
    var avatarUrl: String?
    var archivedAt: String?
    var workspaceState: AgentArchiveWorkspaceState
    var pendingOp: String?
    var machineName: String?

    var id: String { agentId }

    var visibleName: String {
        if let displayName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !displayName.isEmpty {
            return displayName
        }
        return name
    }

    var pixelKey: String? {
        guard let avatarUrl, avatarUrl.hasPrefix("pixel:") else { return nil }
        let key = String(avatarUrl.dropFirst("pixel:".count))
        return key.isEmpty ? nil : key
    }

    var archivedDate: Date? { RaftDate.parse(archivedAt) }
    var isDeletingWorkspace: Bool { pendingOp != nil && !(pendingOp?.isEmpty ?? true) }

    private enum CodingKeys: String, CodingKey {
        case agentId, id, name, displayName, avatarUrl, archivedAt, workspaceState, pendingOp, machineName
    }

    init(
        agentId: String,
        name: String,
        displayName: String? = nil,
        avatarUrl: String? = nil,
        archivedAt: String? = nil,
        workspaceState: AgentArchiveWorkspaceState = .unknown,
        pendingOp: String? = nil,
        machineName: String? = nil
    ) {
        self.agentId = agentId
        self.name = name
        self.displayName = displayName
        self.avatarUrl = avatarUrl
        self.archivedAt = archivedAt
        self.workspaceState = workspaceState
        self.pendingOp = pendingOp
        self.machineName = machineName
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let aid: String = c.lenient(.agentId), !aid.isEmpty {
            agentId = aid
        } else {
            agentId = try c.requiredId(.id)
        }
        name = c.lenient(.name) ?? agentId
        displayName = c.lenient(.displayName)
        avatarUrl = c.lenient(.avatarUrl)
        archivedAt = c.timestamp(.archivedAt)
        workspaceState = AgentArchiveWorkspaceState(wire: c.lenient(.workspaceState))
        pendingOp = c.lenient(.pendingOp)
        machineName = c.lenient(.machineName)
    }
}

/// Detail object from `GET agents/:id/archive` or `POST agents/:id/archive/workspace`.
struct AgentArchiveDetail: Sendable, Hashable, Decodable {
    var agentId: String
    var archivedAt: String?
    var archivedByUserId: String?
    var machineId: String?
    var machineName: String?
    var workspaceState: AgentArchiveWorkspaceState
    var pendingOp: String?
    var waitingForComputer: Bool
    var lastErrorCode: String?
    var lastErrorAt: String?

    var archivedDate: Date? { RaftDate.parse(archivedAt) }
    var isDeletingWorkspace: Bool { pendingOp != nil && !(pendingOp?.isEmpty ?? true) }

    private enum CodingKeys: String, CodingKey {
        case agentId, archivedAt, archivedByUserId, machineId, machineName, workspaceState
        case pendingOp, waitingForComputer, lastErrorCode, lastErrorAt
    }

    init(
        agentId: String,
        archivedAt: String? = nil,
        archivedByUserId: String? = nil,
        machineId: String? = nil,
        machineName: String? = nil,
        workspaceState: AgentArchiveWorkspaceState = .unknown,
        pendingOp: String? = nil,
        waitingForComputer: Bool = false,
        lastErrorCode: String? = nil,
        lastErrorAt: String? = nil
    ) {
        self.agentId = agentId
        self.archivedAt = archivedAt
        self.archivedByUserId = archivedByUserId
        self.machineId = machineId
        self.machineName = machineName
        self.workspaceState = workspaceState
        self.pendingOp = pendingOp
        self.waitingForComputer = waitingForComputer
        self.lastErrorCode = lastErrorCode
        self.lastErrorAt = lastErrorAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        agentId = c.lenient(.agentId) ?? ""
        archivedAt = c.timestamp(.archivedAt)
        archivedByUserId = c.lenient(.archivedByUserId)
        machineId = c.lenient(.machineId)
        machineName = c.lenient(.machineName)
        workspaceState = AgentArchiveWorkspaceState(wire: c.lenient(.workspaceState))
        pendingOp = c.lenient(.pendingOp)
        waitingForComputer = c.lenient(.waitingForComputer) ?? false
        lastErrorCode = c.lenient(.lastErrorCode)
        lastErrorAt = c.timestamp(.lastErrorAt)
    }
}

// MARK: Module C — App Access & Built-in Scopes (§24.5)

/// One row of `GET integrations/agents/:agentId` (either a pending request or an active grant).
struct AgentAppAccessRow: Sendable, Hashable, Decodable, Identifiable {
    enum RowType: String, Sendable, Hashable {
        case pending
        case active
        case unknown
    }

    var id: String
    var type: RowType
    var serverId: String?
    var agentId: String?
    var clientId: String
    var clientKey: String?
    var clientName: String
    var clientDescription: String?
    var clientHomepageUrl: String?
    var clientLogoUrl: String?
    var scopes: [String]
    var remember: Bool
    var createdAt: String?
    var resolvedAt: String?
    var resolvedByUserId: String?
    var revokedAt: String?
    var grantSource: String?

    var isPending: Bool {
        type == .pending
            && (resolvedAt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            && (revokedAt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }
    var isActiveGrant: Bool {
        type == .active && (revokedAt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }
    var createdDate: Date? { RaftDate.parse(createdAt) }

    private enum CodingKeys: String, CodingKey {
        case id, type, serverId, agentId, clientId, clientKey, clientName
        case clientDescription, clientHomepageUrl, clientLogoUrl
        case scopes, remember, createdAt, resolvedAt, resolvedByUserId, revokedAt, grantSource
    }

    init(
        id: String,
        type: RowType,
        serverId: String? = nil,
        agentId: String? = nil,
        clientId: String,
        clientKey: String? = nil,
        clientName: String,
        clientDescription: String? = nil,
        clientHomepageUrl: String? = nil,
        clientLogoUrl: String? = nil,
        scopes: [String] = [],
        remember: Bool = true,
        createdAt: String? = nil,
        resolvedAt: String? = nil,
        resolvedByUserId: String? = nil,
        revokedAt: String? = nil,
        grantSource: String? = nil
    ) {
        self.id = id
        self.type = type
        self.serverId = serverId
        self.agentId = agentId
        self.clientId = clientId
        self.clientKey = clientKey
        self.clientName = clientName
        self.clientDescription = clientDescription
        self.clientHomepageUrl = clientHomepageUrl
        self.clientLogoUrl = clientLogoUrl
        self.scopes = scopes
        self.remember = remember
        self.createdAt = createdAt
        self.resolvedAt = resolvedAt
        self.resolvedByUserId = resolvedByUserId
        self.revokedAt = revokedAt
        self.grantSource = grantSource
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.requiredId(.id)
        let rawType: String? = c.lenient(.type)
        switch rawType?.lowercased() {
        case "pending": type = .pending
        case "active": type = .active
        default: type = .unknown
        }
        serverId = c.lenient(.serverId)
        agentId = c.lenient(.agentId)
        clientId = c.lenient(.clientId) ?? id
        clientKey = c.lenient(.clientKey)
        clientName = c.lenient(.clientName) ?? clientKey ?? clientId
        clientDescription = c.lenient(.clientDescription)
        clientHomepageUrl = c.lenient(.clientHomepageUrl)
        clientLogoUrl = c.lenient(.clientLogoUrl)
        scopes = c.lenient(.scopes) ?? []
        remember = c.lenient(.remember) ?? true
        createdAt = c.timestamp(.createdAt)
        resolvedAt = c.timestamp(.resolvedAt)
        resolvedByUserId = c.lenient(.resolvedByUserId)
        revokedAt = c.timestamp(.revokedAt)
        grantSource = c.lenient(.grantSource)
    }
}

/// Active app grants grouped by `clientId` for display and batch revoke.
struct AgentAppGrantGroup: Sendable, Hashable, Identifiable {
    var clientId: String
    var clientName: String
    var clientHomepageUrl: String?
    var clientLogoUrl: String?
    var grants: [AgentAppAccessRow]
    var scopes: [String]

    var id: String { clientId }
}

/// Summary cached by `AgentsStore` for the Agent detail drill-down row badge.
struct AgentAppAccessSummary: Sendable, Hashable {
    var pendingCount: Int
    var authorizedAppCount: Int
    var firstPendingAppName: String?

    static func make(from rows: [AgentAppAccessRow]) -> AgentAppAccessSummary {
        let pending = rows.filter(\.isPending)
        let activeClientIds = Set(rows.filter(\.isActiveGrant).map(\.clientId))
        return AgentAppAccessSummary(
            pendingCount: pending.count,
            authorizedAppCount: activeClientIds.count,
            firstPendingAppName: pending.first?.clientName
        )
    }
}

/// Plain-language presentation for an external app scope (C0, fixed display order).
enum AgentAppScopeCapability: Sendable, Hashable, Identifiable {
    case identity
    case email
    case agentRead
    case computerRead
    case eventWrite
    case notifWrite
    case actionWrite
    case raw(String)

    var id: String {
        switch self {
        case .identity: "cap:identity"
        case .email: "cap:email"
        case .agentRead: "cap:agent:read"
        case .computerRead: "cap:agent_computer:read"
        case .eventWrite: "cap:agent:event:write"
        case .notifWrite: "cap:agent:notification:write"
        case .actionWrite: "cap:agent:action_request:write"
        case .raw(let value): "raw:\(value)"
        }
    }

    var isRaw: Bool {
        if case .raw = self { return true }
        return false
    }

    var systemImage: String {
        switch self {
        case .identity: "person.crop.circle"
        case .email: "envelope"
        case .agentRead: "cpu"
        case .computerRead: "laptopcomputer"
        case .eventWrite: "bolt"
        case .notifWrite: "bell"
        case .actionWrite: "hand.tap"
        case .raw: "terminal"
        }
    }

    var title: String {
        switch self {
        case .identity: L10n.t("ios_agent_app_cap_identity", "Sign-in identity")
        case .email: L10n.t("ios_agent_app_cap_email", "Email address")
        case .agentRead: L10n.t("ios_agent_app_cap_agent_read", "Agent directory")
        case .computerRead: L10n.t("ios_agent_app_cap_computer_read", "Computer info")
        case .eventWrite: L10n.t("ios_agent_app_cap_event_write", "Send events")
        case .notifWrite: L10n.t("ios_agent_app_cap_notif_write", "Send notifications")
        case .actionWrite: L10n.t("ios_agent_app_cap_action_write", "Request actions")
        case .raw(let value): value
        }
    }

    static func classify(_ scope: String) -> AgentAppScopeCapability {
        switch scope.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "identity", "openid", "profile": .identity
        case "email": .email
        case "agent:read": .agentRead
        case "agent_computer:read": .computerRead
        case "agent:event:write": .eventWrite
        case "agent:notification:write": .notifWrite
        case "agent:action_request:write": .actionWrite
        default: .raw(scope)
        }
    }

    /// Maps raw scope strings to deduplicated capabilities in the fixed C0 order (raw scopes last).
    static func ordered(_ scopes: [String]) -> [AgentAppScopeCapability] {
        var seen: Set<AgentAppScopeCapability> = []
        var known: [AgentAppScopeCapability] = []
        var unknown: [AgentAppScopeCapability] = []
        for scope in scopes {
            let cap = classify(scope)
            if seen.insert(cap).inserted {
                if cap.isRaw { unknown.append(cap) } else { known.append(cap) }
            }
        }
        let order: [AgentAppScopeCapability] = [.identity, .email, .agentRead, .computerRead, .eventWrite, .notifWrite, .actionWrite]
        let sortedKnown = order.filter { known.contains($0) }
        return sortedKnown + unknown
    }
}

/// One server app eligible for proactive grant (`GET integrations/agents/:agentId/grantable-apps`).
struct AgentGrantableApp: Sendable, Hashable, Decodable, Identifiable {
    var clientId: String
    var clientKey: String?
    var name: String
    var description: String?
    var logoUrl: String?
    var scopes: [String]

    var id: String { clientId }

    private enum CodingKeys: String, CodingKey {
        case clientId, clientKey, name, description, logoUrl, scopes
    }

    init(
        clientId: String,
        clientKey: String? = nil,
        name: String,
        description: String? = nil,
        logoUrl: String? = nil,
        scopes: [String] = []
    ) {
        self.clientId = clientId
        self.clientKey = clientKey
        self.name = name
        self.description = description
        self.logoUrl = logoUrl
        self.scopes = scopes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        clientId = try c.requiredId(.clientId)
        clientKey = c.lenient(.clientKey)
        name = c.lenient(.name) ?? clientKey ?? clientId
        description = c.lenient(.description)
        logoUrl = c.lenient(.logoUrl)
        scopes = c.lenient(.scopes) ?? []
    }
}

/// Response of `POST integrations/agents/:agentId/grants`.
struct AgentGrantCreateResponse: Sendable, Hashable, Decodable {
    var grantId: String
    var created: Bool
    var scopes: [String]

    private enum CodingKeys: String, CodingKey { case grantId, created, scopes }

    init(grantId: String, created: Bool = true, scopes: [String] = []) {
        self.grantId = grantId
        self.created = created
        self.scopes = scopes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        grantId = c.lenient(.grantId) ?? ""
        created = c.lenient(.created) ?? true
        scopes = c.lenient(.scopes) ?? []
    }
}

/// Delivery status for an integration event (`queued` / `pending` / `delivered` / `ok` / `failed` / `error` / `rejected` / `expired`; unknown maps to nil).
enum AgentAppEventStatus: String, Sendable, Hashable {
    case queued
    case pending
    case delivered
    case ok
    case failed
    case error
    case rejected
    case expired

    init?(wire: String?) {
        guard let wire = wire?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return nil }
        self.init(rawValue: wire)
    }
}

/// One row of `GET integrations/agents/:agentId/events`.
struct AgentAppEventSummary: Sendable, Hashable, Decodable, Identifiable {
    var id: String
    var appClientId: String?
    var appName: String
    var appLogoUrl: String?
    var kind: String
    var summary: String
    var status: AgentAppEventStatus?
    var externalEventId: String?
    var createdAt: String?
    var deliveredAt: String?
    var expiresAt: String?
    var payloadBytes: Int64?

    var createdDate: Date? { RaftDate.parse(createdAt) }
    var deliveredDate: Date? { RaftDate.parse(deliveredAt) }
    var expiresDate: Date? { RaftDate.parse(expiresAt) }

    private enum CodingKeys: String, CodingKey {
        case id, app, kind, summary, status, externalEventId, createdAt, deliveredAt, expiresAt, payloadBytes
    }

    init(
        id: String,
        appClientId: String? = nil,
        appName: String,
        appLogoUrl: String? = nil,
        kind: String,
        summary: String,
        status: AgentAppEventStatus? = nil,
        externalEventId: String? = nil,
        createdAt: String? = nil,
        deliveredAt: String? = nil,
        expiresAt: String? = nil,
        payloadBytes: Int64? = nil
    ) {
        self.id = id
        self.appClientId = appClientId
        self.appName = appName
        self.appLogoUrl = appLogoUrl
        self.kind = kind
        self.summary = summary
        self.status = status
        self.externalEventId = externalEventId
        self.createdAt = createdAt
        self.deliveredAt = deliveredAt
        self.expiresAt = expiresAt
        self.payloadBytes = payloadBytes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.requiredId(.id)
        let app = c.lenient(.app, as: JSONValue.self)
        appClientId = app?["clientId"]?.stringValue
        appName = app?["name"]?.stringValue ?? app?["clientKey"]?.stringValue ?? appClientId ?? ""
        appLogoUrl = app?["logoUrl"]?.stringValue
        kind = c.lenient(.kind) ?? ""
        summary = c.lenient(.summary) ?? ""
        status = AgentAppEventStatus(wire: c.lenient(.status))
        externalEventId = c.lenient(.externalEventId)
        createdAt = c.timestamp(.createdAt)
        deliveredAt = c.timestamp(.deliveredAt)
        expiresAt = c.timestamp(.expiresAt)
        payloadBytes = c.flexibleInt64(.payloadBytes)
    }
}

/// Cursor-paginated page from `GET integrations/agents/:agentId/events`.
struct AgentAppEventsPage: Sendable, Hashable, Decodable {
    var events: [AgentAppEventSummary]
    var nextCursor: String?

    private enum CodingKeys: String, CodingKey { case events, nextCursor }

    init(events: [AgentAppEventSummary] = [], nextCursor: String? = nil) {
        self.events = events
        self.nextCursor = nextCursor
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        events = c.lenient(.events) ?? []
        let rawCursor: String? = c.lenient(.nextCursor)
        nextCursor = (rawCursor?.isEmpty == false) ? rawCursor : nil
    }
}

/// Detailed event payload from `GET integrations/agents/:agentId/events/:eventId`.
struct AgentAppEventDetail: Sendable, Hashable, Decodable {
    var summary: AgentAppEventSummary
    var payload: JSONValue?

    private enum CodingKeys: String, CodingKey { case payload }

    init(summary: AgentAppEventSummary, payload: JSONValue? = nil) {
        self.summary = summary
        self.payload = payload
    }

    init(from decoder: Decoder) throws {
        summary = try AgentAppEventSummary(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = c.lenient(.payload, as: JSONValue.self)
        payload = (raw == .null) ? nil : raw
    }

    /// Inert, pretty-printed JSON string for read-only display.
    var prettyPayload: String? {
        guard let payload, payload != .null else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(payload),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }
}

/// Built-in Raft scope definition (2 groups, 9 categories, 14 toggles — §24.5 C5).
enum AgentBuiltinScopeKey: String, Sendable, Hashable, CaseIterable, Identifiable {
    case inboxReceive = "inbox:receive"
    case serverRead = "server:read"
    case channelRead = "channel:read"
    case channelJoin = "channel:join"
    case channelLeave = "channel:leave"
    case threadUnfollow = "thread:unfollow"
    case messageRead = "message:read"
    case messageSend = "message:send"
    case attachmentUpload = "attachment:upload"
    case attachmentView = "attachment:view"
    case taskRead = "task:read"
    case taskWrite = "task:write"
    case knowledgeRead = "knowledge:read"
    case actionPrepare = "action:prepare"

    var id: String { rawValue }

    enum Group: String, Sendable, CaseIterable, Identifiable {
        case notifications
        case cli

        var id: String { rawValue }

        var title: String {
            switch self {
            case .notifications: L10n.t("ios_agent_scope_group_notifications", "Notifications & inbox")
            case .cli: L10n.t("ios_agent_scope_group_cli", "Raft CLI")
            }
        }

        var categories: [Category] {
            switch self {
            case .notifications: [.inbox]
            case .cli: [.server, .channels, .threads, .messages, .attachments, .tasks, .knowledge, .actions]
            }
        }
    }

    enum Category: String, Sendable, CaseIterable, Identifiable {
        case inbox
        case server
        case channels
        case threads
        case messages
        case attachments
        case tasks
        case knowledge
        case actions

        var id: String { rawValue }

        var title: String {
            switch self {
            case .inbox: L10n.t("ios_agent_scope_cat_inbox", "Inbox")
            case .server: L10n.t("ios_agent_scope_cat_server", "Server")
            case .channels: L10n.t("ios_agent_scope_cat_channel", "Channels")
            case .threads: L10n.t("ios_agent_scope_cat_thread", "Threads")
            case .messages: L10n.t("ios_agent_scope_cat_message", "Messages")
            case .attachments: L10n.t("ios_agent_scope_cat_attachment", "Attachments")
            case .tasks: L10n.t("ios_agent_scope_cat_task", "Tasks")
            case .knowledge: L10n.t("ios_agent_scope_cat_knowledge", "Knowledge")
            case .actions: L10n.t("ios_agent_scope_cat_action", "Actions")
            }
        }

        var keys: [AgentBuiltinScopeKey] {
            switch self {
            case .inbox: [.inboxReceive]
            case .server: [.serverRead]
            case .channels: [.channelRead, .channelJoin, .channelLeave]
            case .threads: [.threadUnfollow]
            case .messages: [.messageRead, .messageSend]
            case .attachments: [.attachmentUpload, .attachmentView]
            case .tasks: [.taskRead, .taskWrite]
            case .knowledge: [.knowledgeRead]
            case .actions: [.actionPrepare]
            }
        }
    }

    var category: Category {
        switch self {
        case .inboxReceive: .inbox
        case .serverRead: .server
        case .channelRead, .channelJoin, .channelLeave: .channels
        case .threadUnfollow: .threads
        case .messageRead, .messageSend: .messages
        case .attachmentUpload, .attachmentView: .attachments
        case .taskRead, .taskWrite: .tasks
        case .knowledgeRead: .knowledge
        case .actionPrepare: .actions
        }
    }

    var actionTitle: String {
        switch self {
        case .inboxReceive: L10n.t("ios_agent_scope_inbox_receive", "Receive notifications")
        case .serverRead: L10n.t("ios_agent_scope_server_read", "Read")
        case .channelRead: L10n.t("ios_agent_scope_channel_read", "Read")
        case .channelJoin: L10n.t("ios_agent_scope_channel_join", "Join")
        case .channelLeave: L10n.t("ios_agent_scope_channel_leave", "Leave")
        case .threadUnfollow: L10n.t("ios_agent_scope_thread_unfollow", "Unfollow")
        case .messageRead: L10n.t("ios_agent_scope_message_read", "Read")
        case .messageSend: L10n.t("ios_agent_scope_message_send", "Send")
        case .attachmentUpload: L10n.t("ios_agent_scope_attachment_upload", "Upload")
        case .attachmentView: L10n.t("ios_agent_scope_attachment_view", "View")
        case .taskRead: L10n.t("ios_agent_scope_task_read", "Read")
        case .taskWrite: L10n.t("ios_agent_scope_task_write", "Write")
        case .knowledgeRead: L10n.t("ios_agent_scope_knowledge_read", "Read")
        case .actionPrepare: L10n.t("ios_agent_scope_action_prepare", "Prepare actions")
        }
    }

    var accessibilityLabel: String {
        L10n.f("ios_agent_scope_toggle_a11y", "%1$@: %2$@", category.title, actionTitle)
    }
}

/// Response of `GET/PUT agents/:id/scopes`.
struct AgentBuiltinScopesState: Sendable, Hashable, Decodable {
    enum Mode: String, Sendable, Hashable {
        case `default`
        case custom
    }

    var agentId: String
    var granted: [String]
    var mode: Mode
    var revision: Int64
    var updatedAt: String?

    var grantedSet: Set<String> { Set(granted) }
    var isCustom: Bool { mode == .custom }

    /// Count of enabled built-in scopes out of 14. In `default` mode with empty `granted`,
    /// the server grants all 14 defaults; if `granted` is populated, count recognized keys.
    var enabledCount: Int {
        let allKnown = Set(AgentBuiltinScopeKey.allCases.map(\.rawValue))
        if mode == .default && granted.isEmpty {
            return AgentBuiltinScopeKey.allCases.count
        }
        return Set(granted).intersection(allKnown).count
    }

    /// The effective enabled keys shown on the toggle sheet.
    var effectiveSet: Set<String> {
        let allKnown = Set(AgentBuiltinScopeKey.allCases.map(\.rawValue))
        if mode == .default && granted.isEmpty {
            return allKnown
        }
        return Set(granted).intersection(allKnown)
    }

    private enum CodingKeys: String, CodingKey { case agentId, granted, mode, revision, updatedAt }

    init(
        agentId: String,
        granted: [String] = [],
        mode: Mode = .default,
        revision: Int64 = 0,
        updatedAt: String? = nil
    ) {
        self.agentId = agentId
        self.granted = granted
        self.mode = mode
        self.revision = revision
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        agentId = c.lenient(.agentId) ?? ""
        granted = c.lenient(.granted) ?? []
        let rawMode: String? = c.lenient(.mode)
        mode = rawMode?.lowercased() == "custom" ? .custom : .default
        revision = c.flexibleInt64(.revision) ?? 0
        updatedAt = c.timestamp(.updatedAt)
    }
}

// MARK: Module D — Skills, Workspace, Chats & Sub-agents (§24.6)

/// One skill item from `GET agents/:id/skills`.
struct AgentSkill: Sendable, Hashable, Decodable, Identifiable {
    var name: String
    var displayName: String?
    var description: String?
    var userInvocable: Bool
    var sourcePath: String?

    var id: String { "\(sourcePath ?? "")|\(name)" }

    var visibleName: String {
        if let displayName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !displayName.isEmpty {
            return displayName
        }
        return name
    }

    private enum CodingKeys: String, CodingKey {
        case name, displayName, description, userInvocable, sourcePath
    }

    init(
        name: String,
        displayName: String? = nil,
        description: String? = nil,
        userInvocable: Bool = false,
        sourcePath: String? = nil
    ) {
        self.name = name
        self.displayName = displayName
        self.description = description
        self.userInvocable = userInvocable
        self.sourcePath = sourcePath
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.lenient(.name) ?? ""
        displayName = c.lenient(.displayName)
        description = c.lenient(.description)
        userInvocable = c.lenient(.userInvocable) ?? false
        let rawPath: String? = c.lenient(.sourcePath)
        sourcePath = (rawPath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? rawPath : nil
    }
}

/// Response of `GET agents/:id/skills`.
struct AgentSkillsResponse: Sendable, Hashable, Decodable {
    enum CacheState: String, Sendable, Hashable {
        case ok
        case stale
        case unavailable
        case machineOffline = "machine_offline"
    }

    var builtin: [AgentSkill]
    var global: [AgentSkill]
    var workspace: [AgentSkill]
    var state: CacheState

    var isEmpty: Bool { builtin.isEmpty && global.isEmpty && workspace.isEmpty }

    private enum CodingKeys: String, CodingKey { case builtin, global, workspace, state }

    init(
        builtin: [AgentSkill] = [],
        global: [AgentSkill] = [],
        workspace: [AgentSkill] = [],
        state: CacheState = .ok
    ) {
        self.builtin = builtin
        self.global = global
        self.workspace = workspace
        self.state = state
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        builtin = c.lenient(.builtin) ?? []
        global = c.lenient(.global) ?? []
        workspace = c.lenient(.workspace) ?? []
        let rawState: String? = c.lenient(.state)
        switch rawState?.lowercased() {
        case "stale": state = .stale
        case "unavailable": state = .unavailable
        case "machine_offline", "computer_offline": state = .machineOffline
        default: state = .ok
        }
    }
}

/// One node in `GET agents/:id/workspace-files`.
struct AgentWorkspaceNode: Sendable, Hashable, Decodable, Identifiable {
    var name: String
    var path: String
    var isDirectory: Bool
    var size: Int64?
    var modifiedAt: String?
    var children: [AgentWorkspaceNode]?

    var id: String { path }
    var isMemoryFile: Bool { !isDirectory && name.lowercased() == "memory.md" }
    var modifiedDate: Date? { RaftDate.parse(modifiedAt) }

    private enum CodingKeys: String, CodingKey {
        case name, path, isDirectory, size, modifiedAt, children
    }

    init(
        name: String,
        path: String,
        isDirectory: Bool,
        size: Int64? = nil,
        modifiedAt: String? = nil,
        children: [AgentWorkspaceNode]? = nil
    ) {
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.size = size
        self.modifiedAt = modifiedAt
        self.children = children
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.lenient(.name) ?? ""
        path = c.lenient(.path) ?? name
        isDirectory = c.lenient(.isDirectory) ?? false
        size = c.flexibleInt64(.size)
        modifiedAt = c.timestamp(.modifiedAt)
        children = c.lenient(.children)
    }
}

/// Response of `GET agents/:id/workspace-files/read?path=`.
struct AgentWorkspaceFileContent: Sendable, Hashable, Decodable {
    var path: String
    var content: String?
    var binary: Bool
    var size: Int64?
    var mimeType: String?
    var encoding: String?
    var modifiedAt: String?

    var modifiedDate: Date? { RaftDate.parse(modifiedAt) }

    var isInlineImage: Bool {
        binary
            && content != nil
            && encoding?.lowercased() == "base64"
            && (mimeType?.lowercased().hasPrefix("image/") == true)
    }

    var isMarkdown: Bool {
        guard !binary, content != nil else { return false }
        let lowerPath = path.lowercased()
        let lowerMime = mimeType?.lowercased() ?? ""
        return lowerPath.hasSuffix(".md") || lowerPath.hasSuffix(".markdown") || lowerMime.contains("markdown")
    }

    var isText: Bool {
        !binary && content != nil
    }

    private enum CodingKeys: String, CodingKey {
        case path, content, binary, size, mimeType, encoding, modifiedAt
    }

    init(
        path: String,
        content: String? = nil,
        binary: Bool = false,
        size: Int64? = nil,
        mimeType: String? = nil,
        encoding: String? = nil,
        modifiedAt: String? = nil
    ) {
        self.path = path
        self.content = content
        self.binary = binary
        self.size = size
        self.mimeType = mimeType
        self.encoding = encoding
        self.modifiedAt = modifiedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = c.lenient(.path) ?? ""
        content = c.lenient(.content)
        binary = c.lenient(.binary) ?? false
        size = c.flexibleInt64(.size)
        mimeType = c.lenient(.mimeType)
        encoding = c.lenient(.encoding)
        modifiedAt = c.timestamp(.modifiedAt)
    }
}

/// One joined channel from `GET agents/:id/channels` (read-only audit).
struct AgentJoinedChannel: Sendable, Hashable, Decodable, Identifiable {
    var id: String
    var name: String
    var description: String?
    var type: String?
    var isPrivate: Bool
    var createdAt: String?
    var archivedAt: String?
    var activityMuted: Bool
    var loungeAgentId: String?

    var isArchived: Bool {
        archivedAt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, description, type, isPrivate, createdAt, archivedAt, activityMuted, loungeAgentId
    }

    init(
        id: String,
        name: String,
        description: String? = nil,
        type: String? = "channel",
        isPrivate: Bool = false,
        createdAt: String? = nil,
        archivedAt: String? = nil,
        activityMuted: Bool = false,
        loungeAgentId: String? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.type = type
        self.isPrivate = isPrivate
        self.createdAt = createdAt
        self.archivedAt = archivedAt
        self.activityMuted = activityMuted
        self.loungeAgentId = loungeAgentId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.requiredId(.id)
        name = c.lenient(.name) ?? id
        description = c.lenient(.description)
        type = c.lenient(.type)
        isPrivate = c.lenient(.isPrivate) ?? false
        createdAt = c.timestamp(.createdAt)
        archivedAt = c.timestamp(.archivedAt)
        activityMuted = c.lenient(.activityMuted) ?? false
        loungeAgentId = c.lenient(.loungeAgentId)
    }
}

/// One peer Agent DM from `GET agents/:id/agent-dms` (read-only audit, capped at 8 rows).
struct AgentPeerDM: Sendable, Hashable, Decodable, Identifiable {
    var id: String
    var peerId: String?
    var peerName: String
    var peerDisplayName: String?
    var peerAvatarUrl: String?
    var lastMessageAt: String?
    var lastMessagePreview: String?

    var peerVisibleName: String {
        if let display = peerDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines), !display.isEmpty {
            return display
        }
        return peerName
    }

    var pixelKey: String? {
        guard let peerAvatarUrl, peerAvatarUrl.hasPrefix("pixel:") else { return nil }
        let key = String(peerAvatarUrl.dropFirst("pixel:".count))
        return key.isEmpty ? nil : key
    }

    var lastMessageDate: Date? { RaftDate.parse(lastMessageAt) }

    private enum CodingKeys: String, CodingKey {
        case id, peerId, peerName, peerDisplayName, peerAvatarUrl, lastMessageAt, lastMessagePreview
    }

    init(
        id: String,
        peerId: String? = nil,
        peerName: String,
        peerDisplayName: String? = nil,
        peerAvatarUrl: String? = nil,
        lastMessageAt: String? = nil,
        lastMessagePreview: String? = nil
    ) {
        self.id = id
        self.peerId = peerId
        self.peerName = peerName
        self.peerDisplayName = peerDisplayName
        self.peerAvatarUrl = peerAvatarUrl
        self.lastMessageAt = lastMessageAt
        self.lastMessagePreview = lastMessagePreview
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.requiredId(.id)
        peerId = c.lenient(.peerId)
        peerName = c.lenient(.peerName) ?? id
        peerDisplayName = c.lenient(.peerDisplayName)
        peerAvatarUrl = c.lenient(.peerAvatarUrl)
        lastMessageAt = c.timestamp(.lastMessageAt)
        lastMessagePreview = c.lenient(.lastMessagePreview)
    }
}

/// Summary of an agent's read-only chats for the Detail drill-down row.
struct AgentChatsSummary: Sendable, Hashable {
    var channelCount: Int
    var dmCount: Int
}

// MARK: Sub-agents (§24.6 D5)

enum AgentSubagentStatus: String, Sendable, Hashable {
    case running
    case done
    case failed
    case ceiling
    case stopped
    case ended

    static func fromOutcome(_ outcome: String?) -> AgentSubagentStatus {
        switch outcome?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "done": .done
        case "failed": .failed
        case "ceiling": .ceiling
        case "stopped": .stopped
        default: .ended
        }
    }

    var isRunning: Bool { self == .running }

    var label: String {
        switch self {
        case .running: L10n.t("ios_agent_subagent_status_running", "Running")
        case .done: L10n.t("ios_agent_subagent_status_done", "Done")
        case .failed: L10n.t("ios_agent_subagent_status_failed", "Failed")
        case .ceiling: L10n.t("ios_agent_subagent_status_ceiling", "Ceiling")
        case .stopped: L10n.t("ios_agent_subagent_status_stopped", "Stopped")
        case .ended: L10n.t("ios_agent_subagent_status_ended", "Ended")
        }
    }
}

/// Aggregated sub-agent run built strictly from explicit `entry.subagent` lineage.
struct AgentSubagentRun: Sendable, Hashable, Identifiable {
    var id: String
    var parentToolUseId: String?
    var taskId: String?
    var subagentType: String?
    var model: String?
    var title: String?
    var status: AgentSubagentStatus
    var startedAt: Date?
    var endedAt: Date?
    var lastAt: Date?
    var stepCount: Int
    var lastToolName: String?
    /// Entries belonging to this sub-agent in chronological (oldest-first) order.
    var entries: [AgentLogEntry]

    var displayTitle: String {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        if let subagentType = subagentType?.trimmingCharacters(in: .whitespacesAndNewlines), !subagentType.isEmpty {
            return subagentType
        }
        return L10n.t("ios_agent_subagent_untitled", "Untitled")
    }

    func durationSeconds(now: Date = .now) -> TimeInterval? {
        guard let startedAt else { return nil }
        let end = status.isRunning ? now : (endedAt ?? lastAt ?? startedAt)
        return max(0, end.timeIntervalSince(startedAt))
    }
}

/// Outcome of `POST agents/:id/subagents/:taskId/interrupt`.
enum AgentSubagentInterruptOutcome: String, Sendable, Hashable {
    case interrupted
    case notRunning = "not_running"
    case unsupported

    init(wire: String?) {
        switch wire?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "interrupted": self = .interrupted
        case "unsupported": self = .unsupported
        default: self = .notRunning
        }
    }
}

// MARK: List Grouping (§24.1 D1)

enum AgentListGroupMode: String, Sendable, Hashable, CaseIterable, Identifiable {
    case status
    case creator
    case computer
    case none

    var id: String { rawValue }
}

/// One section rendered by `AgentsView` under any grouping mode.
struct AgentListSection: Sendable, Equatable, Identifiable {
    var id: String
    /// Nil for ungrouped (`none`) mode (no section header).
    var title: String?
    /// Optional status dot / subtitle accent for computer groups.
    var isComputerOnline: Bool?
    /// True when the creator group represents an Agent creator (renders the `Agent` badge).
    var isCreatorAgent: Bool = false
    var items: [AgentListItem]
}
