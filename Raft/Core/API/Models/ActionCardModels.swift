import Foundation

// Action cards (acard design §1): `agent:create`, `channel:create` and `channel:add_member`, an
// agent's proposal carried on a message's `actionMetadata` (server `actionCards.ts`, 1.45.0). Read
// leniently from the raw JSON: unknown keys are kept (`raw`), never filtered by a whitelist, an
// unknown state reads as ended, and a card of another type (or one whose required fields do not
// read) is a fallback card drawn from its `presentation`. Question cards (`question:ask`) keep
// their own model (`QuestionCard`) and are never read here.

/// The three types drawn natively.
enum ActionCardKind: String, Sendable, Hashable, CaseIterable {
    case agentCreate = "agent:create"
    case channelCreate = "channel:create"
    case channelAddMember = "channel:add_member"
}

enum ChannelVisibility: String, Sendable, Hashable {
    case `public`
    case `private`
}

/// One `suggestedEnvVars` entry (1.45+).
struct ActionCardEnvVar: Sendable, Hashable, Identifiable {
    var key: String
    var value: String
    var id: String { key }
}

/// `agent:create`: name (1–60), description (≤ 500), a required or suggested computer (machine
/// UUID), a suggested runtime, model and reasoning effort, suggested env vars, hosting and a hosted model.
struct AgentCreateCardAction: Sendable, Hashable {
    var name: String
    var description: String?
    var requiredComputer: String?
    var suggestedComputer: String?
    var suggestedRuntime: String?
    /// The model id the form starts on, where the computer and runtime list it (not for a cloud
    /// Agent, whose model is `model`).
    var suggestedModel: String?
    /// The reasoning effort the form starts on, one of `ReasoningEffort.known`.
    var suggestedEffort: String?
    /// Sorted by key (a JSON object has no order once read).
    var suggestedEnvVars: [ActionCardEnvVar]
    /// `computer` / `antiproton`; nil = computer.
    var hosting: String?
    var model: String?

    var isCloud: Bool { hosting == "antiproton" }
}

/// `channel:create`: name (1–80 on the card, 32 on the route), visibility, description and the
/// people and agents to add (UUIDs).
struct ChannelCreateCardAction: Sendable, Hashable {
    var name: String
    var visibility: ChannelVisibility
    var description: String?
    var initialHumans: [String]
    var initialAgents: [String]
}

/// `channel:add_member`: the channel (UUID) and the people and agents to add.
struct ChannelAddMemberCardAction: Sendable, Hashable {
    var channelId: String
    var humans: [String]
    var agents: [String]

    var count: Int { humans.count + agents.count }
}

enum ActionCardAction: Sendable, Hashable {
    case agentCreate(AgentCreateCardAction)
    case channelCreate(ChannelCreateCardAction)
    case addMember(ChannelAddMemberCardAction)

    var kind: ActionCardKind {
        switch self {
        case .agentCreate: .agentCreate
        case .channelCreate: .channelCreate
        case .addMember: .channelAddMember
        }
    }
}

/// `metadata.result` of an executed card: `{kind: "agent" | "channel", id, name}` or
/// `{kind: "channel-members", channelId, channelName, addedHumanIds, addedAgentIds}`.
struct ActionCardResultInfo: Sendable, Hashable {
    var kind: String
    var id: String?
    var name: String?
    var channelId: String?
    var channelName: String?
    var addedHumanIds: [String]?
    var addedAgentIds: [String]?

    init?(_ json: JSONValue?) {
        guard let json, json.objectValue != nil, let kind = json["kind"]?.stringValue else { return nil }
        self.kind = kind
        id = json["id"]?.stringValue
        name = json["name"]?.stringValue
        channelId = json["channelId"]?.stringValue
        channelName = json["channelName"]?.stringValue
        addedHumanIds = json["addedHumanIds"]?.arrayValue?.compactMap(\.stringValue)
        addedAgentIds = json["addedAgentIds"]?.arrayValue?.compactMap(\.stringValue)
    }
}

/// `presentation.displayItems` entry: the fallback card's rows.
struct ActionCardPresentationItem: Sendable, Hashable {
    var key: String
    var value: String
}

/// An action card read from a message's `actionMetadata` (any type but `question:ask`).
struct ActionCard: Sendable, Hashable {
    /// `action.type` as served.
    var type: String
    /// Nil: a type this app does not draw, or one whose required fields do not read (fallback, D9).
    var action: ActionCardAction?
    var draftHint: String?
    var state: ActionCardState
    var confirmationVersion: Int?
    /// `metadata.expiresAt` (served only while prepared).
    var expiresAtText: String?
    var sourceServerId: String?
    var requesterAgentId: String?
    var requesterUserId: String?
    var executedAt: String?
    var executedByUserId: String?
    var executedByUserName: String?
    var result: ActionCardResultInfo?
    var presentationTitle: String?
    var presentationItems: [ActionCardPresentationItem]
    /// A reason the server gave for freezing the card. 1.45 has no such field (the web shows only
    /// "Frozen"); read leniently in case a later server sends one (§15 Q9).
    var frozenReason: String?
    /// The whole metadata, as received.
    var raw: JSONValue

    /// Nil unless `metadata` is an action card of any type but `question:ask`.
    init?(metadata: JSONValue?) {
        guard let metadata, metadata.objectValue != nil, metadata["kind"]?.stringValue == "action-card" else { return nil }
        let actionJSON = metadata["action"]
        let type = actionJSON?["type"]?.stringValue ?? ""
        guard type != "question:ask" else { return nil }
        self.type = type
        action = actionJSON.flatMap { Self.readAction(type: type, $0) }
        draftHint = Self.text(actionJSON?["draftHint"])
        state = ActionCardState(wire: metadata["state"]?.stringValue ?? "")
        confirmationVersion = metadata["confirmationVersion"]?.int64Value.flatMap { Int(exactly: $0) }
        expiresAtText = metadata["expiresAt"]?.stringValue
        sourceServerId = Self.text(metadata["sourceServerId"])
        requesterAgentId = Self.text(metadata["requesterAgentId"])
        requesterUserId = Self.text(metadata["requesterUserId"])
        executedAt = metadata["executedAt"]?.stringValue
        executedByUserId = Self.text(metadata["executedByUserId"])
        executedByUserName = Self.text(metadata["executedByUserName"])
        result = ActionCardResultInfo(metadata["result"])
        presentationTitle = Self.text(metadata["presentation"]?["title"])
        presentationItems = (metadata["presentation"]?["displayItems"]?.arrayValue ?? []).compactMap { item in
            guard let key = item["key"]?.stringValue, !key.isEmpty else { return nil }
            let value: String
            switch item["value"] {
            case .string(let text)?: value = text
            case .number(let number)?: value = number.rounded() == number ? String(Int64(number)) : String(number)
            case .bool(let flag)?: value = flag ? "true" : "false"
            default: return nil
            }
            guard !value.isEmpty else { return nil }
            return ActionCardPresentationItem(key: key, value: value)
        }
        frozenReason = Self.text(metadata["frozenReason"]) ?? Self.text(metadata["freezeReason"])
        raw = metadata
    }

    var kind: ActionCardKind? { action?.kind }

    /// A card drawn as a card: a type this app knows, or any card with a presentation title (the
    /// fallback card). Anything else keeps the message's text (D9).
    var drawsAsCard: Bool { action != nil || presentationTitle != nil }

    var expiresAt: Date? { RaftDate.parse(expiresAtText) }

    /// Drawn as expired: `expired`, or `prepared` past `expiresAt` (web `isActionCardShownExpired`).
    /// Display only: the server checks no deadline on these three types (D5).
    func isShownExpired(now: Date = Date()) -> Bool {
        if state == .expired { return true }
        guard state == .prepared, let expiresAt else { return false }
        return now > expiresAt
    }

    /// The sheet may open: prepared, not past its deadline.
    func isOpen(now: Date = Date()) -> Bool {
        state == .prepared && !isShownExpired(now: now)
    }

    // MARK: Reading

    private static func readAction(type: String, _ json: JSONValue) -> ActionCardAction? {
        guard json.objectValue != nil else { return nil }
        switch ActionCardKind(rawValue: type) {
        case .agentCreate?:
            guard let name = json["name"]?.stringValue else { return nil }
            var vars: [ActionCardEnvVar] = []
            for (key, value) in json["suggestedEnvVars"]?.objectValue ?? [:] {
                guard let text = value.stringValue, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                vars.append(ActionCardEnvVar(key: key, value: text))
            }
            return .agentCreate(AgentCreateCardAction(
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                description: text(json["description"]),
                requiredComputer: text(json["requiredComputer"]),
                suggestedComputer: text(json["suggestedComputer"]),
                suggestedRuntime: text(json["suggestedRuntime"]),
                suggestedModel: text(json["suggestedModel"]).flatMap { $0.count <= 200 ? $0 : nil },
                suggestedEffort: text(json["suggestedEffort"]).flatMap { ReasoningEffort.known.contains($0) ? $0 : nil },
                suggestedEnvVars: vars.sorted { $0.key < $1.key },
                hosting: text(json["hosting"]),
                model: text(json["model"])
            ))
        case .channelCreate?:
            guard let name = json["name"]?.stringValue else { return nil }
            var bare = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if bare.hasPrefix("#") { bare.removeFirst() }
            return .channelCreate(ChannelCreateCardAction(
                name: bare,
                visibility: json["visibility"]?.stringValue == "private" ? .private : .public,
                description: text(json["description"]),
                initialHumans: ids(json["initialHumans"]),
                initialAgents: ids(json["initialAgents"])
            ))
        case .channelAddMember?:
            guard let channel = text(json["channel"]) else { return nil }
            return .addMember(ChannelAddMemberCardAction(channelId: channel, humans: ids(json["humans"]), agents: ids(json["agents"])))
        case nil:
            return nil
        }
    }

    /// A trimmed, non-empty string.
    private static func text(_ json: JSONValue?) -> String? {
        guard let value = json?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    /// Unique non-empty ids, in order.
    private static func ids(_ json: JSONValue?) -> [String] {
        var seen = Set<String>()
        return (json?.arrayValue ?? []).compactMap { text($0) }.filter { seen.insert($0).inserted }
    }
}

extension Message {
    /// The action card (any type but a question) this message carries; nil otherwise.
    var actionCard: ActionCard? { ActionCard(metadata: actionMetadata) }
}

// MARK: Who may run it (§2.2)

/// Who is looking at the card and from where: the conversation's half of the rules (the card's
/// own state and requester are `ActionCard`'s).
struct ActionCardAccess: Equatable, Sendable {
    var currentUserId: String
    /// The current server; a card whose `sourceServerId` differs is a joint channel's copy.
    var serverId: String?
    /// The carrier channel (a thread's parent) is archived.
    var isArchived = false
    /// A server Guest: holds no server capability, so none of the three types.
    var isGuest = false
    /// Not a member of the carrier channel (owners, admins, DMs and Lounges never are): its name
    /// for "Join #name to run this.".
    var outsideChannelName: String?
    /// The `createAgents` capability (server owners and admins).
    var canCreateAgents = true
}

/// Why this person cannot run a card that is otherwise open; only the first that applies shows.
enum ActionCardBlock: Equatable, Sendable {
    case jointCopy
    case archived
    case guest
    case notMember(channel: String)
    case createAgents
    case ownRequest

    var text: String {
        switch self {
        case .jointCopy: L10n.t("ios_acard_blocked_joint_copy", "Actions can only be run on the server where they were created.")
        case .archived: L10n.t("actionCard.blocked.archived", "This channel is archived, so its actions can no longer be run.")
        case .guest: L10n.t("actionCard.blocked.guest", "Guests can’t run channel actions.")
        case .notMember(let channel): L10n.f("actionCard.blocked.notMember", "Join #%1$@ to run this.", channel)
        case .createAgents: L10n.t("ios_acard_blocked_create_agent", "You don’t have permission to create Agents.")
        case .ownRequest: L10n.t("ios_acard_blocked_own_request", "You can’t run an action card you prepared yourself.")
        }
    }
}

/// What the card shows (§2.1), first match wins.
enum ActionCardDisplay: Equatable, Sendable {
    /// A type this app does not draw (or a malformed one): read-only, "Open on the web".
    case fallback
    case done
    case closed
    /// The date it ran out, when known.
    case expired(Date?)
    case frozen
    /// `reconfirm_required`: "Confirm again", or blocked.
    case reconfirm(ActionCardBlock?)
    /// `prepared`: the type's button, or blocked.
    case prepared(ActionCardBlock?)

    /// Highlighted with the ink ring and a pink button (§3).
    var isActionable: Bool {
        switch self {
        case .prepared(nil), .reconfirm(nil): true
        default: false
        }
    }

    var block: ActionCardBlock? {
        switch self {
        case .prepared(let block), .reconfirm(let block): block
        default: nil
        }
    }
}

enum ActionCardRules {
    /// Server roles holding `createAgents` (serverPermissions.ts: owner and admin).
    static func canCreateAgents(role: String?) -> Bool {
        let role = (role ?? "").lowercased()
        return role == "owner" || role == "admin"
    }

    /// §2.1.
    static func display(_ card: ActionCard, access: ActionCardAccess, now: Date = Date()) -> ActionCardDisplay {
        guard card.action != nil else { return .fallback }
        switch card.state {
        case .executed:
            return .done
        case .closed, .withdrawn, .unknown:
            return .closed
        case .expired:
            return .expired(card.expiresAt)
        case .frozen:
            return .frozen
        case .reconfirmRequired:
            if card.isShownExpired(now: now) { return .expired(card.expiresAt) }
            return .reconfirm(block(card, access: access))
        case .prepared:
            if card.isShownExpired(now: now) { return .expired(card.expiresAt) }
            return .prepared(block(card, access: access))
        }
    }

    /// §2.2, in the web's order (`useActionCardAccess`); only the first shows.
    static func block(_ card: ActionCard, access: ActionCardAccess) -> ActionCardBlock? {
        if let source = card.sourceServerId, let serverId = access.serverId, !serverId.isEmpty, source != serverId { return .jointCopy }
        if access.isArchived { return .archived }
        if access.isGuest { return .guest }
        if let channel = access.outsideChannelName { return .notMember(channel: channel) }
        if card.kind == .agentCreate, !access.canCreateAgents { return .createAgents }
        if let requester = card.requesterUserId, !access.currentUserId.isEmpty, requester == access.currentUserId { return .ownRequest }
        return nil
    }

    /// "Expired on Nov 3." (the year when it is not this year), else the generic line (§4.2).
    static func expiredNote(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date else {
            return L10n.t("ios_acard_expired_generic", "This card has expired. Ask the Agent to prepare a new card.")
        }
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        formatter.setLocalizedDateFormatFromTemplate(sameYear ? "MMMd" : "yMMMd")
        return L10n.f("ios_acard_expired_on", "Expired on %1$@. Ask the Agent to prepare a new card.", formatter.string(from: date))
    }
}

// MARK: Channel name (§6.2)

/// The create route's rule (`validateName` + reserved `all`): trimmed, 1–32 UTF-16 units (JS
/// `length`), a letter of any script first, then letters, numbers, `-` and `_`, not `all`.
enum ChannelCreateNameProblem: Equatable, Sendable {
    case required
    case tooLong
    case pattern
    case reserved

    static let maxLength = ChannelNameProblem.maxLength

    static func check(_ raw: String) -> ChannelCreateNameProblem? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return .required }
        if name.utf16.count > maxLength { return .tooLong }
        if name.range(of: #"^\p{L}[\p{L}\p{N}_-]*$"#, options: .regularExpression) == nil { return .pattern }
        if name.lowercased() == "all" { return .reserved }
        return nil
    }

    var message: String {
        switch self {
        case .required: L10n.t("ios_chedit_name_required", "Channel name is required")
        case .tooLong: L10n.t("ios_chedit_name_too_long", "Channel name must be at most 32 characters")
        case .pattern: L10n.t("ios_chcreate_name_pattern", "Start with a letter, then use letters, numbers, - or _")
        case .reserved: L10n.t("ios_chcreate_name_reserved", "“all” is reserved. Choose another name.")
        }
    }
}

/// The Create channel sheet's form against the card's values.
struct ChannelCreateDraft: Equatable, Sendable {
    static let descriptionLimit = ChannelEditDraft.descriptionLimit

    var name: String
    var description: String
    var visibility: ChannelVisibility
    var userIds: [String]
    var agentIds: [String]
    let original: Original

    struct Original: Equatable, Sendable {
        var name: String
        var description: String
        var visibility: ChannelVisibility
        var userIds: [String]
        var agentIds: [String]
    }

    init(_ action: ChannelCreateCardAction) {
        name = action.name
        description = action.description ?? ""
        visibility = action.visibility
        userIds = action.initialHumans
        agentIds = action.initialAgents
        original = Original(name: name, description: description, visibility: visibility, userIds: userIds, agentIds: agentIds)
    }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var nameProblem: ChannelCreateNameProblem? { ChannelCreateNameProblem.check(name) }
    var nameLength: Int { trimmedName.utf16.count }
    var descriptionLength: Int { description.utf16.count }
    var descriptionTooLong: Bool { descriptionLength > Self.descriptionLimit }
    var memberCount: Int { userIds.count + agentIds.count }

    /// Changed from what the card prefilled: closing asks first.
    var isDirty: Bool {
        name != original.name || description != original.description || visibility != original.visibility
            || userIds != original.userIds || agentIds != original.agentIds
    }

    /// Create is on: the name passes, the description fits (no change needed, unlike Edit).
    var canCreate: Bool { nameProblem == nil && !descriptionTooLong }
}

// MARK: Suggested env vars (§5.2)

enum SuggestedEnvVarRules {
    /// Runtime config directories: shown unticked with a warning (actionCardSuggestedEnvVars.ts).
    static let sensitiveKeys: Set<String> = ["CODEX_HOME", "CLAUDE_CONFIG_DIR", "PI_CODING_AGENT_DIR", "XDG_CONFIG_HOME"]

    /// Trimmed, case-insensitive.
    static func isSensitive(_ key: String) -> Bool {
        sensitiveKeys.contains(key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
    }

    /// The sheet's rows: normal keys ticked, then the sensitive ones unticked (A2a; the web lists
    /// config directories after the other variables).
    static func rows(_ vars: [ActionCardEnvVar]) -> [SuggestedEnvRow] {
        let rows = vars.map { SuggestedEnvRow(key: $0.key, value: $0.value, included: !isSensitive($0.key), sensitive: isSensitive($0.key)) }
        return rows.filter { !$0.sensitive } + rows.filter(\.sensitive)
    }

    /// `formValues.envVars`: the ticked suggestions, then the hand-written rows (a name written by
    /// hand wins over the suggestion of the same name).
    static func merged(suggested: [SuggestedEnvRow], manual: [EnvVarDraftRow]) -> [String: JSONValue] {
        var values: [String: JSONValue] = [:]
        for row in suggested where row.included {
            let key = row.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            values[key] = .string(row.value)
        }
        for row in manual {
            let key = row.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            values[key] = .string(row.value)
        }
        return values
    }
}

/// One suggested variable in the Create Agent sheet.
struct SuggestedEnvRow: Identifiable, Hashable, Sendable {
    var key: String
    var value: String
    var included: Bool
    var sensitive: Bool
    var id: String { key }
}

// MARK: Requests (§5.2, §6.2, §7.2, §8)

/// What a sheet opened from a card sends with its create request.
struct ActionCardWriteContext: Sendable, Hashable {
    var messageId: String
    /// `metadata.confirmationVersion`; left out when the card has none.
    var confirmationVersion: Int?
}

/// `POST channels`.
struct CreateChannelRequest: Encodable, Sendable, Equatable {
    var name: String
    /// Left out when empty.
    var description: String?
    var visibility: String
    var userIds: [String]
    var agentIds: [String]
    var actionCardMessageId: String?
    var actionCardConfirmationVersion: Int?
}

/// `POST channels/{id}/members/batch`.
struct ChannelMemberBatchRequest: Encodable, Sendable, Equatable {
    var userIds: [String]
    var agentIds: [String]
    var actionCardMessageId: String?
    var actionCardConfirmationVersion: Int?
}

/// `metadata.result` the app reports through mark-executed (§1 table).
enum ActionCardOutcome: Sendable, Hashable, Encodable {
    case agent(id: String, name: String)
    case channel(id: String, name: String)
    /// The ids submitted (not the batch's `added`): the web's rule.
    case channelMembers(channelId: String, channelName: String, humanIds: [String], agentIds: [String])

    private enum CodingKeys: String, CodingKey { case kind, id, name, channelId, channelName, addedHumanIds, addedAgentIds }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .agent(let id, let name):
            try c.encode("agent", forKey: .kind)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
        case .channel(let id, let name):
            try c.encode("channel", forKey: .kind)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
        case .channelMembers(let channelId, let channelName, let humanIds, let agentIds):
            try c.encode("channel-members", forKey: .kind)
            try c.encode(channelId, forKey: .channelId)
            try c.encode(channelName, forKey: .channelName)
            try c.encode(humanIds, forKey: .addedHumanIds)
            try c.encode(agentIds, forKey: .addedAgentIds)
        }
    }
}

/// `POST actions/{messageId}/mark-executed` body: `{result, expectedConfirmationVersion?}`.
struct MarkActionExecutedBody: Encodable, Sendable, Hashable {
    var result: ActionCardOutcome
    var expectedConfirmationVersion: Int?
}

/// `POST actions/{messageId}/reconfirm` answer: `{messageId, metadata, confirmationVersion}`.
struct ActionReconfirmResult: Sendable, Hashable, Decodable {
    var messageId: String
    var metadata: JSONValue
    var confirmationVersion: Int?

    private enum CodingKeys: String, CodingKey { case messageId, metadata, confirmationVersion }

    init(messageId: String, metadata: JSONValue, confirmationVersion: Int? = nil) {
        self.messageId = messageId
        self.metadata = metadata
        self.confirmationVersion = confirmationVersion
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        messageId = try c.requiredId(.messageId)
        guard let metadata = c.nonNullJSON(.metadata), metadata.objectValue != nil else {
            throw DecodingError.keyNotFound(CodingKeys.metadata, .init(codingPath: c.codingPath, debugDescription: "metadata"))
        }
        self.metadata = metadata
        confirmationVersion = c.flexibleInt64(.confirmationVersion).flatMap { Int(exactly: $0) }
    }
}

// MARK: Refusals (§8, §9)

/// What a refused card write (a create request, mark-executed, reconfirm) means.
enum ActionCardFailure: Equatable, Sendable {
    /// 409 `action_card_conversion_frozen` (also the server's fallback: the card ran, or is gone).
    case conversionFrozen
    /// 409 `action_card_reconfirmation_required`.
    case reconfirmRequired
    /// 409 `CONFIRMATION_VERSION_REQUIRED` / `CONFIRMATION_VERSION_MISMATCH`.
    case stale
    /// 409 `ACTION_CARD_EXPIRED`.
    case expired
    /// 409 `REQUIRED_COMPUTER_MISMATCH` (mark-executed of an agent:create card).
    case computerMismatch
    /// 403 `OWN_REQUEST`.
    case ownRequest
    /// 403 `MISSING_CREATE_AGENTS_CAPABILITY`.
    case missingCreateAgents
    /// 403 `channel_create_forbidden`.
    case channelCreateForbidden
    /// 403 `GUEST_OTHER_CHANNEL_CODE`: a Guest among the initial members.
    case guestMember
    /// Any other 403.
    case forbidden(code: String?)
    /// 404 `unsupported_capability` (or a 404 without a code): an older server.
    case unsupported
    /// 404 outside the server's history window.
    case historyLimited
    /// Another 404.
    case notFound
    /// A 4xx this list does not name; `message`: the server's own sentence.
    case other(status: Int?, code: String?, message: String?)
    /// Network, timeout, 5xx: worth one quiet retry (mark-executed).
    case transient

    static func from(_ error: Error) -> ActionCardFailure {
        if error is CancellationError { return .transient }
        guard let api = error as? APIError else { return .transient }
        guard let status = api.status else { return .transient }
        let body = api.serverBody
        return from(status: status, code: api.serverCode, message: body?.displayMessage)
    }

    static func from(status: Int, code: String?, message: String?) -> ActionCardFailure {
        let lower = code?.lowercased()
        switch status {
        case 409:
            switch code {
            case "action_card_conversion_frozen": return .conversionFrozen
            case "action_card_reconfirmation_required": return .reconfirmRequired
            case "CONFIRMATION_VERSION_REQUIRED", "CONFIRMATION_VERSION_MISMATCH": return .stale
            case "ACTION_CARD_EXPIRED": return .expired
            case "REQUIRED_COMPUTER_MISMATCH": return .computerMismatch
            default: return .other(status: status, code: code, message: message)
            }
        case 403:
            switch code {
            case "OWN_REQUEST": return .ownRequest
            case "MISSING_CREATE_AGENTS_CAPABILITY": return .missingCreateAgents
            case "channel_create_forbidden": return .channelCreateForbidden
            case "GUEST_OTHER_CHANNEL_CODE", "guest_other_channel": return .guestMember
            default: return .forbidden(code: code)
            }
        case 404:
            if code == nil || lower == "unsupported_capability" { return .unsupported }
            if let lower, lower.contains("history") { return .historyLimited }
            return .notFound
        case 408, 429, 500...599:
            return .transient
        default:
            return .other(status: status, code: code, message: message)
        }
    }

    /// The sheet closes and the card is read again (§9).
    var refetches: Bool {
        switch self {
        case .conversionFrozen, .reconfirmRequired, .stale: true
        default: false
        }
    }
}

// MARK: Held copies (§10)

/// How an action card's held copy meets an incoming copy of its message (a `message:updated`,
/// a page read again). Not the question card's rule (`QuestionCard.keepsHeld`): the newest
/// metadata wins by `updatedAt` (an equal one is ignored), and once the card here is executed no
/// copy that is not executed replaces it.
enum ActionCardMerge {
    /// Whether `metadata` is any action card (a question card too).
    static func carriesCard(_ metadata: JSONValue?) -> Bool {
        metadata?["kind"]?.stringValue == "action-card"
    }

    /// Whether `metadata` is an action card of any type but a question.
    static func isActionCard(_ metadata: JSONValue?) -> Bool {
        guard let metadata, metadata["kind"]?.stringValue == "action-card" else { return false }
        return metadata["action"]?["type"]?.stringValue != "question:ask"
    }

    static func keepsHeld(_ held: Message, over incoming: Message) -> Bool {
        guard isActionCard(held.actionMetadata) else { return false }
        // An update without metadata (an edit that left it out) keeps the card.
        guard let metadata = incoming.actionMetadata else { return true }
        let heldState = held.actionMetadata?["state"]?.stringValue
        let incomingState = metadata["state"]?.stringValue
        if heldState == "executed", incomingState != "executed" { return true }
        if let heldAt = RaftDate.parse(held.updatedAt), let incomingAt = RaftDate.parse(incoming.updatedAt) {
            return incomingAt <= heldAt
        }
        return false
    }
}

extension Message {
    /// This copy, with the held copy's card when that one wins: a question card by
    /// `QuestionCard.keepsHeld`, any other action card by `ActionCardMerge.keepsHeld`.
    func keepingCard(of held: Message?) -> Message {
        guard let held else { return self }
        if held.questionCard != nil { return keepingQuestionCard(of: held) }
        guard ActionCardMerge.keepsHeld(held, over: self) else { return self }
        var copy = self
        copy.actionMetadata = held.actionMetadata
        return copy
    }
}
