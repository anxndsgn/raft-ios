import Foundation

// §19.5 / §19.6: channel editing and member management — the rules the screens follow, kept
// apart from the views so they can be tested.

// MARK: Capabilities

/// What this person may do in one channel. `GET channels/{id}` (and list rows) carry
/// `channelCapabilities` (server `withHumanChannelAuthorization`: the
/// `CHANNEL_MANAGEMENT_CAPABILITIES` map, inherited server authority included). A payload without
/// it grants nothing: the actions stay hidden (§19 "hide, don't disable").
struct ChannelPermissions: Equatable, Sendable {
    var capabilities: [String: Bool]
    var channelType: String
    var channelName: String
    var isArchived: Bool
    var isLounge: Bool

    init(capabilities: [String: Bool], channelType: String, channelName: String, isArchived: Bool, isLounge: Bool = false) {
        self.capabilities = capabilities
        self.channelType = channelType
        self.channelName = channelName
        self.isArchived = isArchived
        self.isLounge = isLounge
    }

    init(channel: Channel) {
        self.init(
            capabilities: channel.channelCapabilities ?? [:],
            channelType: channel.type,
            channelName: channel.name,
            isArchived: channel.isArchived,
            isLounge: channel.loungeAgentId != nil
        )
    }

    /// No channel row known: nothing is allowed.
    static let none = ChannelPermissions(capabilities: [:], channelType: "dm", channelName: "", isArchived: true)

    func has(_ capability: String) -> Bool { capabilities[capability] == true }

    /// A public, private or joint channel that is not `#all`, a DM, a thread or a lounge, and is
    /// not archived: the only kind with editable metadata and managed members.
    var isManageable: Bool {
        let kind = channelType.lowercased()
        guard kind == "channel" || kind == "private" || kind == "joint" else { return false }
        var bare = channelName
        if bare.hasPrefix("#") { bare.removeFirst() }
        return !isArchived && !isLounge && bare.lowercased() != "all"
    }

    var canEditMetadata: Bool { isManageable && has("editChannelMetadata") }
    var canAddMembers: Bool { isManageable && has("addChannelMembers") }
    var canRemoveMembers: Bool { isManageable && has("removeChannelMembers") }
    var canChangeRoles: Bool { isManageable && has("changeChannelMemberRoles") }

    /// Remove from channel (menu, swipe): `canRemoveFromChannel` when the row carries it (joint
    /// channels), else the capability, never yourself (you Leave) and never the server owner.
    func canRemove(_ member: ChannelMember, currentUserId: String) -> Bool {
        guard isManageable, !(member.kind == .human && member.id == currentUserId) else { return false }
        if let explicit = member.canRemoveFromChannel { return explicit }
        return canRemoveMembers && member.badge != .owner
    }

    /// Make / Remove channel admin: the row says it may change (`canChangeChannelRole`: not you,
    /// not a server owner, admin or guest) and this person holds the capability. People only.
    func canToggleAdmin(_ member: ChannelMember, currentUserId: String) -> Bool {
        canChangeRoles && member.kind == .human && member.id != currentUserId && member.canChangeChannelRole == true
    }
}

// MARK: Member badges and order

/// The tag beside a member's name (§19.6.2). Plain members carry none.
enum ChannelMemberBadge: String, Equatable, Sendable {
    case owner, admin, channelAdmin, guest, agent

    var title: String {
        switch self {
        case .owner: L10n.t("ios_role_owner", "Owner")
        case .admin: L10n.t("ios_role_admin", "Admin")
        case .channelAdmin: L10n.t("ios_role_channel_admin", "Channel admin")
        case .guest: L10n.t("ios_role_guest", "Guest")
        case .agent: L10n.t("member_label_agent", "Agent")
        }
    }

    /// Sort rank after yourself: owner, admin, channel admin, everyone else.
    var rank: Int {
        switch self {
        case .owner: 0
        case .admin: 1
        case .channelAdmin: 2
        case .guest, .agent: 3
        }
    }
}

extension ChannelMember {
    /// Server owner / admin from the server role; Channel admin when the stored channel role is
    /// what makes them admin (`channelAdminBasis` channel_role); Guest; Agent for agents.
    var badge: ChannelMemberBadge? {
        if kind == .agent { return .agent }
        let server = serverRole?.lowercased()
        let effective = effectiveChannelRole?.lowercased()
        if server == "owner" || effective == "owner" { return .owner }
        if server == "admin" || channelAdminBasis == "server_role" { return .admin }
        if server == "guest" || effective == "guest" { return .guest }
        if isChannelAdmin { return .channelAdmin }
        return nil
    }

    /// An admin of this channel through its stored channel role.
    var isChannelAdmin: Bool {
        if let basis = channelAdminBasis { return basis == "channel_role" || basis == "both" }
        return channelRole?.lowercased() == "admin"
    }

    /// The same member with the channel role set (optimistic role change).
    func withChannelRole(admin: Bool) -> ChannelMember {
        var copy = self
        copy.channelRole = admin ? "admin" : "member"
        copy.effectiveChannelRole = admin ? "admin" : "member"
        copy.channelAdminBasis = admin ? "channel_role" : nil
        return copy
    }

    /// `@handle`.
    var handle: String? { name.isEmpty ? nil : "@\(name)" }

    /// Search by name or handle (case- and diacritic-insensitive).
    func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return visibleName.range(of: needle, options: options) != nil || name.range(of: needle, options: options) != nil
    }
}

/// The members page's two groups (§19.6.2): People then Agents, each sorted yourself → Owner →
/// Admin → Channel admin → the rest by name.
struct ChannelMemberGroups: Equatable {
    var people: [ChannelMember]
    var agents: [ChannelMember]

    var isEmpty: Bool { people.isEmpty && agents.isEmpty }
    var count: Int { people.count + agents.count }

    static func make(_ members: [ChannelMember], currentUserId: String, query: String = "") -> ChannelMemberGroups {
        let shown = members.filter { $0.matches(query) }
        return ChannelMemberGroups(
            people: sorted(shown.filter { $0.kind == .human }, currentUserId: currentUserId),
            agents: sorted(shown.filter { $0.kind == .agent }, currentUserId: currentUserId)
        )
    }

    static func sorted(_ members: [ChannelMember], currentUserId: String) -> [ChannelMember] {
        members.sorted { lhs, rhs in
            let leftSelf = lhs.kind == .human && lhs.id == currentUserId
            let rightSelf = rhs.kind == .human && rhs.id == currentUserId
            if leftSelf != rightSelf { return leftSelf }
            let left = lhs.badge?.rank ?? 3
            let right = rhs.badge?.rank ?? 3
            if left != right { return left < right }
            return lhs.visibleName.localizedStandardCompare(rhs.visibleName) == .orderedAscending
        }
    }
}

// MARK: Channel name (§19.5.3)

/// The server's rule (`@botiverse/raft-shared` `validateNameReason`, NAME_REGEX
/// `/^[\p{L}][\p{L}\p{N}_-]*$/u`, 1–32): trimmed, 1–32 UTF-16 units (JS `length`), a letter of
/// any script first, then letters, numbers, `-` and `_`.
enum ChannelNameProblem: Equatable, Sendable {
    case required
    case tooLong
    case pattern

    static let maxLength = 32

    static func check(_ raw: String) -> ChannelNameProblem? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return .required }
        if name.utf16.count > maxLength { return .tooLong }
        if name.range(of: #"^\p{L}[\p{L}\p{N}_-]*$"#, options: .regularExpression) == nil { return .pattern }
        return nil
    }

    var message: String {
        switch self {
        case .required: L10n.t("ios_chedit_name_required", "Channel name is required")
        case .tooLong: L10n.t("ios_chedit_name_too_long", "Channel name must be at most 32 characters")
        case .pattern: L10n.t("ios_chedit_name_pattern", "Start with a letter, then use letters, numbers, - or _")
        }
    }
}

/// The Edit channel sheet's draft against the channel as opened.
struct ChannelEditDraft: Equatable, Sendable {
    static let descriptionLimit = 500
    /// The name counter shows from this many characters.
    static let nameCounterFrom = 25

    var originalName: String
    var originalDescription: String
    var name: String
    var description: String

    init(name: String, description: String?) {
        var bare = name
        if bare.hasPrefix("#") { bare.removeFirst() }
        originalName = bare
        originalDescription = description ?? ""
        self.name = bare
        self.description = description ?? ""
    }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var nameChanged: Bool { trimmedName != originalName }
    var descriptionChanged: Bool { description != originalDescription }
    var isDirty: Bool { nameChanged || descriptionChanged }
    var nameProblem: ChannelNameProblem? { ChannelNameProblem.check(name) }
    var descriptionLength: Int { description.utf16.count }
    var nameLength: Int { trimmedName.utf16.count }
    var descriptionTooLong: Bool { descriptionLength > Self.descriptionLimit }
    var showsNameCounter: Bool { nameLength >= Self.nameCounterFrom }

    /// Save is on: something changed, the name passes, the description fits.
    var canSave: Bool { isDirty && nameProblem == nil && !descriptionTooLong }

    /// `PATCH channels/{id}` body: only what changed (a cleared description is `""`).
    var update: ChannelUpdate {
        ChannelUpdate(name: nameChanged ? trimmedName : nil, description: descriptionChanged ? description : nil)
    }
}

/// `PATCH channels/{id}` body; nil fields are left out.
struct ChannelUpdate: Encodable, Equatable, Sendable {
    var name: String?
    var description: String?

    var isEmpty: Bool { name == nil && description == nil }
}

/// What a refused save means for the sheet (§19.5.4).
enum ChannelEditFailure: Equatable, Sendable {
    /// 400 `channel_name_invalid`: inline under the name.
    case nameInvalid
    /// 400 `channel_description_invalid`.
    case descriptionInvalid
    /// 409 plain "already taken".
    case nameTaken(String)
    /// 409 `archived_name_collision`: held by an archived channel the person can see.
    case archivedNameHeld(name: String, canUnarchive: Bool)
    /// 409 `channel_archived`: alert, then close.
    case channelArchived
    /// 403: close, toast, Edit goes away.
    case forbidden
    /// Network / 5xx: toast, the sheet stays.
    case other

    static func from(_ error: Error, attemptedName: String) -> ChannelEditFailure {
        guard let api = error as? APIError, let status = api.status else { return .other }
        let code = api.serverCode
        switch status {
        case 400:
            if code == "channel_name_invalid" { return .nameInvalid }
            if code == "channel_description_invalid" { return .descriptionInvalid }
            return .other
        case 403:
            return .forbidden
        case 409:
            if code == "channel_archived" { return .channelArchived }
            if case .http(_, let body, _) = api, code == "archived_name_collision" || body?.archivedChannelId != nil {
                return .archivedNameHeld(name: body?.archivedChannelName ?? attemptedName, canUnarchive: body?.canUnarchiveArchivedChannel == true)
            }
            return .nameTaken(attemptedName)
        default:
            return .other
        }
    }

    /// The red line under the name field, when the failure belongs there.
    var nameMessage: String? {
        switch self {
        case .nameInvalid:
            return ChannelNameProblem.pattern.message
        case .nameTaken(let name):
            return L10n.f("ios_chedit_name_taken", "#%1$@ is already taken. Try another name.", name)
        case .archivedNameHeld(let name, let canUnarchive):
            let first = L10n.f("ios_chedit_archived_held", "The name #%1$@ is held by an archived channel.", name)
            let second = canUnarchive
                ? L10n.t("ios_chedit_archived_can", "Unarchive it to keep its history, or choose a different name.")
                : L10n.t("ios_chedit_archived_cannot", "Pick a different name, or ask an admin to unarchive it.")
            return first + " " + second
        default:
            return nil
        }
    }

    var descriptionMessage: String? {
        self == .descriptionInvalid ? ChannelEditStrings.descriptionTooLong : nil
    }
}

enum ChannelEditStrings {
    static var descriptionTooLong: String { L10n.t("ios_chedit_description_too_long", "Description must be at most 500 characters") }
}

// MARK: Members (§19.6)

/// `POST channels/{id}/members/batch` answer: `{ ok, added: { userIds, agentIds }, alreadyMembers: {…} }`.
struct ChannelMemberBatchResult: Decodable, Equatable, Sendable {
    var addedUserIds: [String]
    var addedAgentIds: [String]
    var alreadyUserIds: [String]
    var alreadyAgentIds: [String]

    init(addedUserIds: [String], addedAgentIds: [String], alreadyUserIds: [String] = [], alreadyAgentIds: [String] = []) {
        self.addedUserIds = addedUserIds
        self.addedAgentIds = addedAgentIds
        self.alreadyUserIds = alreadyUserIds
        self.alreadyAgentIds = alreadyAgentIds
    }

    private struct Ids: Decodable {
        var userIds: [String]
        var agentIds: [String]
        private enum CodingKeys: String, CodingKey { case userIds, agentIds }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            userIds = c.lenient(.userIds) ?? []
            agentIds = c.lenient(.agentIds) ?? []
        }
    }

    private enum CodingKeys: String, CodingKey { case added, alreadyMembers }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let added: Ids? = c.lenient(.added)
        let already: Ids? = c.lenient(.alreadyMembers)
        addedUserIds = added?.userIds ?? []
        addedAgentIds = added?.agentIds ?? []
        alreadyUserIds = already?.userIds ?? []
        alreadyAgentIds = already?.agentIds ?? []
    }

    var addedCount: Int { addedUserIds.count + addedAgentIds.count }
}

/// How an add went, for the toast (§19.6.6).
enum ChannelAddOutcome: Equatable, Sendable {
    case all(Int)
    case some(added: Int, total: Int)
    case none

    init(added: Int, requested: Int) {
        if added <= 0 {
            self = .none
        } else if added >= requested {
            self = .all(added)
        } else {
            self = .some(added: added, total: requested)
        }
    }

    func message(channelName: String) -> String {
        switch self {
        case .all(let count) where count == 1:
            return L10n.f("ios_chmem_added_all_one", "Added 1 member to #%1$@", channelName)
        case .all(let count):
            return L10n.f("ios_chmem_added_all", "Added %1$d members to #%2$@", count, channelName)
        case .some(let added, let total):
            return L10n.f("ios_chmem_added_some", "Added %1$d of %2$d. Some members couldn’t be added.", added, total)
        case .none:
            return L10n.t("ios_chmem_added_none", "Couldn’t add the selected members.")
        }
    }
}

/// A refused role change (§19.6.5).
enum ChannelRoleFailure: Equatable, Sendable {
    case noPermission
    case protectedServerRole
    case other

    static func from(_ error: Error) -> ChannelRoleFailure {
        guard let api = error as? APIError, api.status == 403 else { return .other }
        switch api.serverCode {
        case "protected_server_role": return .protectedServerRole
        case "channel_capability_required": return .noPermission
        default: return .noPermission
        }
    }
}

/// Someone who may be added (§19.6.6): a person of the server or an agent.
struct AddMemberCandidate: Identifiable, Hashable, Sendable {
    enum Kind: String, Hashable, Sendable { case human, agent }

    var kind: Kind
    var memberId: String
    var name: String
    var handle: String
    var inChannel: Bool

    var id: String { "\(kind.rawValue):\(memberId)" }

    func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return name.range(of: needle, options: options) != nil || handle.range(of: needle, options: options) != nil
    }

    /// People and agents of the server, those already in the channel last in each group (§19.6.6),
    /// otherwise by name. Deleted agents and people who left are not offered.
    static func make(members: [ServerMember], agents: [AgentProfile], inChannel: [ChannelMember], query: String = "") -> (people: [AddMemberCandidate], agents: [AddMemberCandidate]) {
        let humanIds = Set(inChannel.filter { $0.kind == .human }.map(\.id))
        let agentIds = Set(inChannel.filter { $0.kind == .agent }.map(\.id))
        let people = members
            .filter { $0.membershipStatus == nil || $0.membershipStatus == "active" }
            .map { member in
                AddMemberCandidate(
                    kind: .human,
                    memberId: member.userId,
                    name: [member.displayName, member.name].compactMap { $0 }.first { !$0.isEmpty } ?? member.userId,
                    handle: member.name,
                    inChannel: humanIds.contains(member.userId)
                )
            }
        let bots = agents
            .filter { !$0.isDeleted }
            .map { AddMemberCandidate(kind: .agent, memberId: $0.id, name: $0.visibleName, handle: $0.name, inChannel: agentIds.contains($0.id)) }
        return (order(people.filter { $0.matches(query) }), order(bots.filter { $0.matches(query) }))
    }

    static func order(_ list: [AddMemberCandidate]) -> [AddMemberCandidate] {
        list.sorted { lhs, rhs in
            if lhs.inChannel != rhs.inChannel { return !lhs.inChannel }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}

/// The Add button's title (§19.7, Camo: plural variants).
enum AddMembersStrings {
    static func cta(_ count: Int) -> String {
        switch count {
        case 0: L10n.t("ios_chmem_add_title", "Add members")
        case 1: L10n.t("ios_chmem_add_one", "Add 1 member")
        default: L10n.f("ios_chmem_add_many", "Add %1$d members", count)
        }
    }
}
