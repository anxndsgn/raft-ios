import Foundation

/// A channel in the home list (`GET channels`).
struct Channel: Sendable, Hashable, Codable, Identifiable {
    var id: String
    var name: String
    /// `channel`, `dm`, `thread`, ...: kept as sent.
    var type: String
    var description: String?
    var archivedAt: String?
    /// Joined by this person. A row without the key counts as joined (older servers list only
    /// the channels you are in; the old app's `HomeChannelWireDto` defaults it to true);
    /// `joinedField` says whether the payload carried it.
    var joined: Bool
    var joinedField: Bool?
    var lastMessageAt: String?
    var maxReadSeq: Int64?
    var readStateVersion: Int64?
    var activityMuted: Bool
    var loungeAgentId: String?
    var serverId: String?
    /// Activity mute starts at this seq (messages before it still count).
    var muteFromSeq: Int64?
    var notificationLevel: String?
    /// Not on `GET channels` rows today (the old app never reads one from them); decoded when a
    /// server sends it.
    var memberCount: Int?
    /// The creator, when the payload names one (`createdBy` id, `createdByName`). Today's rows
    /// carry neither, so Channel info hides the "Created by" line.
    var createdById: String?
    var createdByName: String?
    var createdAt: String?
    /// This person's authority here (§19.5/§19.6, server `withHumanChannelAuthorization`):
    /// `{ editChannelMetadata, addChannelMembers, removeChannelMembers, changeChannelMemberRoles, … }`.
    /// Nil when the payload has none (`channel:updated` rows): the held map is kept.
    var channelCapabilities: [String: Bool]?
    var channelRole: String?
    var channelAdminBasis: String?

    private enum CodingKeys: String, CodingKey {
        case id, name, type, description, archivedAt, joined, lastMessageAt, maxReadSeq, readStateVersion
        case activityMuted, loungeAgentId, serverId, muteFromSeq, notificationLevel
        case memberCount, membersCount, createdBy, createdById, creatorId, createdByName, creatorName, createdAt
        case channelCapabilities, channelRole, channelAdminBasis
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.requiredId(.id)
        name = c.lenient(.name) ?? ""
        type = c.lenient(.type) ?? "channel"
        description = c.lenient(.description)
        archivedAt = c.lenient(.archivedAt)
        joinedField = c.lenient(.joined)
        joined = joinedField ?? true
        lastMessageAt = c.lenient(.lastMessageAt)
        maxReadSeq = c.flexibleInt64(.maxReadSeq)
        readStateVersion = c.flexibleInt64(.readStateVersion)
        activityMuted = c.lenient(.activityMuted) ?? false
        loungeAgentId = c.lenient(.loungeAgentId)
        serverId = c.lenient(.serverId)
        muteFromSeq = c.flexibleInt64(.muteFromSeq)
        notificationLevel = c.lenient(.notificationLevel)
        memberCount = c.flexibleInt(.memberCount) ?? c.flexibleInt(.membersCount)
        createdById = c.lenient(.createdById) ?? c.lenient(.creatorId) ?? c.lenient(.createdBy, as: String.self)
        createdByName = c.lenient(.createdByName) ?? c.lenient(.creatorName)
        createdAt = c.lenient(.createdAt)
        if let raw = c.lenient(.channelCapabilities, as: [String: JSONValue].self) {
            channelCapabilities = raw.compactMapValues(\.boolValue)
        }
        channelRole = c.lenient(.channelRole)
        channelAdminBasis = c.lenient(.channelAdminBasis)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(type, forKey: .type)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(archivedAt, forKey: .archivedAt)
        try c.encode(joined, forKey: .joined)
        try c.encodeIfPresent(lastMessageAt, forKey: .lastMessageAt)
        try c.encodeIfPresent(maxReadSeq, forKey: .maxReadSeq)
        try c.encodeIfPresent(readStateVersion, forKey: .readStateVersion)
        try c.encode(activityMuted, forKey: .activityMuted)
        try c.encodeIfPresent(loungeAgentId, forKey: .loungeAgentId)
        try c.encodeIfPresent(serverId, forKey: .serverId)
        try c.encodeIfPresent(muteFromSeq, forKey: .muteFromSeq)
        try c.encodeIfPresent(notificationLevel, forKey: .notificationLevel)
        try c.encodeIfPresent(memberCount, forKey: .memberCount)
        try c.encodeIfPresent(createdById, forKey: .createdById)
        try c.encodeIfPresent(createdByName, forKey: .createdByName)
        try c.encodeIfPresent(createdAt, forKey: .createdAt)
        try c.encodeIfPresent(channelCapabilities, forKey: .channelCapabilities)
        try c.encodeIfPresent(channelRole, forKey: .channelRole)
        try c.encodeIfPresent(channelAdminBasis, forKey: .channelAdminBasis)
    }

    var isArchived: Bool { !(archivedAt ?? "").isEmpty }

    /// Private (or joint, which the old app treats as private): listed in Browse only once joined.
    var isPrivate: Bool {
        let kind = type.lowercased()
        return kind == "private" || kind == "joint"
    }

    /// A regular channel (not a DM, thread, task or lounge).
    var isBrowsable: Bool {
        let kind = type.lowercased()
        return (kind == "channel" || kind == "private" || kind == "joint") && loungeAgentId == nil
    }

    /// `#all`: everyone is in it, so it cannot be left.
    var isAllChannel: Bool {
        var bare = name
        if bare.hasPrefix("#") { bare.removeFirst() }
        return bare.lowercased() == "all"
    }

    /// The old app's `LeaveChannelConfirm` rule: joined, not archived, not a DM, not `#all`.
    var canLeave: Bool { joined && !isArchived && isBrowsable && !isAllChannel }
}

/// One person or agent of a channel (`GET channels/{id}/members`).
struct ChannelMember: Sendable, Hashable, Identifiable {
    enum Kind: String, Sendable, Hashable { case human, agent }

    var id: String
    var kind: Kind
    var name: String
    var displayName: String?
    var avatarUrl: String?
    var role: String?
    /// Server role (`serverRole`; people's rows also send it as `role`): owner, admin, member, guest.
    var serverRole: String?
    /// The stored channel role (`member` / `admin`).
    var channelRole: String?
    /// owner / admin / member / guest, as the server projects it.
    var effectiveChannelRole: String?
    /// `server_role`, `channel_role`, `both` or nil.
    var channelAdminBasis: String?
    /// The viewer may make / unmake this member a channel admin.
    var canChangeChannelRole: Bool?
    /// Joint channels only: the viewer may remove this member.
    var canRemoveFromChannel: Bool?

    var visibleName: String {
        if let displayName, !displayName.isEmpty { return displayName }
        return name.isEmpty ? id : name
    }

    var pixelKey: String? {
        guard let avatarUrl, avatarUrl.hasPrefix("pixel:") else { return nil }
        return String(avatarUrl.dropFirst("pixel:".count))
    }

    /// The creator first, then by name.
    static func ordered(_ members: [ChannelMember], creatorId: String?) -> [ChannelMember] {
        members.sorted { lhs, rhs in
            let left = lhs.id == creatorId || lhs.role == "owner" || lhs.role == "creator"
            let right = rhs.id == creatorId || rhs.role == "owner" || rhs.role == "creator"
            if left != right { return left }
            return lhs.visibleName.localizedStandardCompare(rhs.visibleName) == .orderedAscending
        }
    }
}

/// `GET channels/{id}/members`: `{ humans, agents, externalMembers }` (old app
/// `WireChannelMembers`); a bare array or `{ members }` also decodes.
struct ChannelRoster: Sendable, Hashable, Decodable {
    var members: [ChannelMember]

    init(members: [ChannelMember]) { self.members = members }

    private struct Entry: Decodable {
        var member: ChannelMember

        private enum CodingKeys: String, CodingKey { case id, userId, agentId, name, displayName, avatarUrl, role, channelRole, effectiveChannelRole, type, kind, memberType
            case serverRole, channelAdminBasis, canChangeChannelRole, canRemoveFromChannel
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let id = c.lenient(.id, as: String.self) ?? c.lenient(.userId, as: String.self) ?? c.lenient(.agentId, as: String.self)
            guard let id, !id.isEmpty else {
                throw DecodingError.keyNotFound(CodingKeys.id, .init(codingPath: c.codingPath, debugDescription: "member id"))
            }
            let kindText: String? = c.lenient(.type) ?? c.lenient(.kind) ?? c.lenient(.memberType)
            member = ChannelMember(
                id: id,
                kind: kindText == "agent" ? .agent : .human,
                name: c.lenient(.name) ?? "",
                displayName: c.lenient(.displayName),
                avatarUrl: c.lenient(.avatarUrl),
                role: c.lenient(.effectiveChannelRole) ?? c.lenient(.channelRole) ?? c.lenient(.role),
                serverRole: c.lenient(.serverRole) ?? c.lenient(.role),
                channelRole: c.lenient(.channelRole),
                effectiveChannelRole: c.lenient(.effectiveChannelRole),
                channelAdminBasis: c.lenient(.channelAdminBasis),
                canChangeChannelRole: c.lenient(.canChangeChannelRole),
                canRemoveFromChannel: c.lenient(.canRemoveFromChannel)
            )
        }
    }

    private enum CodingKeys: String, CodingKey { case humans, agents, members }

    init(from decoder: Decoder) throws {
        if let bare = try? LenientArray<Entry>(from: decoder) {
            members = bare.elements.map(\.member)
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let humans: [Entry] = c.lenientArray(.humans)
        var agents: [Entry] = c.lenientArray(.agents)
        for index in agents.indices { agents[index].member.kind = .agent }
        let listed: [Entry] = c.lenientArray(.members)
        members = (humans + agents + listed).map(\.member)
    }
}

/// The lounge (an agent's side conversation) attached to a DM or standing alone.
struct LoungeLink: Sendable, Hashable, Codable {
    var channelId: String
    var joined: Bool
    var unreadCount: Int?
    var mentionCount: Int?

    private enum CodingKeys: String, CodingKey { case channelId, joined, unreadCount, mentionCount }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        channelId = try c.requiredId(.channelId)
        joined = c.lenient(.joined) ?? false
        unreadCount = c.flexibleInt(.unreadCount)
        mentionCount = c.flexibleInt(.mentionCount)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(channelId, forKey: .channelId)
        try c.encode(joined, forKey: .joined)
        try c.encodeIfPresent(unreadCount, forKey: .unreadCount)
        try c.encodeIfPresent(mentionCount, forKey: .mentionCount)
    }
}

/// A direct-message conversation (`GET channels/dm`).
struct DirectMessageChannel: Sendable, Hashable, Codable, Identifiable {
    var id: String
    var name: String
    var type: String
    var description: String?
    var lastMessageAt: String?
    /// `user` or `agent`.
    var peerType: String
    var peerId: String
    var peerName: String
    var peerDisplayName: String?
    var peerAvatarUrl: String?
    var maxReadSeq: Int64?
    var lastMessagePreview: String?
    var lastMessageSenderName: String?
    var lounge: LoungeLink?
    var readStateVersion: Int64?
    var activityMuted: Bool

    private enum CodingKeys: String, CodingKey {
        case id, name, type, description, lastMessageAt, peerType, peerId, peerName, peerDisplayName, peerAvatarUrl
        case maxReadSeq, lastMessagePreview, lastMessageSenderName, lounge, readStateVersion, activityMuted
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.requiredId(.id)
        name = c.lenient(.name) ?? ""
        type = c.lenient(.type) ?? "dm"
        description = c.lenient(.description)
        lastMessageAt = c.lenient(.lastMessageAt)
        peerType = c.lenient(.peerType) ?? "user"
        peerId = c.lenient(.peerId) ?? ""
        peerName = c.lenient(.peerName) ?? ""
        peerDisplayName = c.lenient(.peerDisplayName)
        peerAvatarUrl = c.lenient(.peerAvatarUrl)
        maxReadSeq = c.flexibleInt64(.maxReadSeq)
        lastMessagePreview = c.lenient(.lastMessagePreview)
        lastMessageSenderName = c.lenient(.lastMessageSenderName)
        lounge = c.lenient(.lounge)
        readStateVersion = c.flexibleInt64(.readStateVersion)
        activityMuted = c.lenient(.activityMuted) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(type, forKey: .type)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(lastMessageAt, forKey: .lastMessageAt)
        try c.encode(peerType, forKey: .peerType)
        try c.encode(peerId, forKey: .peerId)
        try c.encode(peerName, forKey: .peerName)
        try c.encodeIfPresent(peerDisplayName, forKey: .peerDisplayName)
        try c.encodeIfPresent(peerAvatarUrl, forKey: .peerAvatarUrl)
        try c.encodeIfPresent(maxReadSeq, forKey: .maxReadSeq)
        try c.encodeIfPresent(lastMessagePreview, forKey: .lastMessagePreview)
        try c.encodeIfPresent(lastMessageSenderName, forKey: .lastMessageSenderName)
        try c.encodeIfPresent(lounge, forKey: .lounge)
        try c.encodeIfPresent(readStateVersion, forKey: .readStateVersion)
        try c.encode(activityMuted, forKey: .activityMuted)
    }

    var peerVisibleName: String {
        [peerDisplayName, peerName, name].compactMap { $0 }.first { !$0.isEmpty } ?? id
    }
}

/// A lounge with no DM to hang off (`lounges` of `GET channels/dm?include=lounges`).
struct StandaloneLounge: Sendable, Hashable, Decodable {
    var agentId: String
    var peerType: String
    var peerName: String
    var peerDisplayName: String?
    var peerAvatarUrl: String?
    var lounge: LoungeLink?

    private enum CodingKeys: String, CodingKey { case agentId, peerType, peerName, peerDisplayName, peerAvatarUrl, lounge }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        agentId = try c.requiredId(.agentId)
        peerType = c.lenient(.peerType) ?? "agent"
        peerName = c.lenient(.peerName) ?? ""
        peerDisplayName = c.lenient(.peerDisplayName)
        peerAvatarUrl = c.lenient(.peerAvatarUrl)
        lounge = c.lenient(.lounge)
    }
}

/// `GET channels/dm?include=lounges`: older servers answer a bare array of DMs, newer ones
/// `{ dms: [...], lounges: [...] }`. Both decode here.
struct DirectMessageList: Sendable, Hashable, Decodable {
    var dms: [DirectMessageChannel]
    var lounges: [StandaloneLounge]

    init(dms: [DirectMessageChannel], lounges: [StandaloneLounge]) {
        self.dms = dms
        self.lounges = lounges
    }

    private enum CodingKeys: String, CodingKey { case dms, lounges }

    init(from decoder: Decoder) throws {
        if let bare = try? LenientArray<DirectMessageChannel>(from: decoder) {
            dms = bare.elements
            lounges = []
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dms = c.lenientArray(.dms)
        lounges = c.lenientArray(.lounges)
    }
}

/// `GET channels/unread?summary=1`.
struct UnreadSummary: Sendable, Hashable, Decodable {
    struct ChannelUnread: Sendable, Hashable, Decodable {
        var unreadCount: Int
        var hasMention: Bool
        var hasAnyMention: Bool
        var readState: JSONValue?
        var hasNew: Bool?
        var parentChannelId: String?

        private enum CodingKeys: String, CodingKey { case unreadCount, hasMention, hasAnyMention, readState, hasNew, parentChannelId }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            unreadCount = c.flexibleInt(.unreadCount) ?? 0
            hasMention = c.lenient(.hasMention) ?? false
            hasAnyMention = c.lenient(.hasAnyMention) ?? hasMention
            readState = c.lenient(.readState)
            hasNew = c.lenient(.hasNew)
            parentChannelId = c.lenient(.parentChannelId)
        }
    }

    struct ThreadUnread: Sendable, Hashable, Decodable {
        var count: Int
        var hasMention: Bool

        private enum CodingKeys: String, CodingKey { case count, hasMention }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            count = c.flexibleInt(.count) ?? 0
            hasMention = c.lenient(.hasMention) ?? false
        }
    }

    var channels: [String: ChannelUnread]
    var threadUnread: [String: ThreadUnread]
    var stale: Bool

    private enum CodingKeys: String, CodingKey { case channels, threadUnread, stale }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        channels = c.lenientMap(.channels)
        threadUnread = c.lenientMap(.threadUnread)
        stale = c.lenient(.stale) ?? false
    }

    var totalUnread: Int { channels.values.reduce(0) { $0 + $1.unreadCount } }
}

/// A server member (`GET servers/{id}/members`).
struct ServerMember: Sendable, Hashable, Decodable, Identifiable {
    var userId: String
    var name: String
    var displayName: String?
    var email: String?
    var avatarUrl: String?
    var role: String?
    var membershipStatus: String?
    var description: String?
    /// When they joined the server: the member profile sends it (`server_members.joined_at`),
    /// the member list does not.
    var joinedAt: String?
    /// The member profile's agents this person created (server-filtered: not deleted, findable
    /// by the viewer); nil when the payload has none (the member list).
    var createdAgents: [AgentProfile]?

    var id: String { userId }

    private enum CodingKeys: String, CodingKey { case userId, id, name, displayName, email, avatarUrl, role, membershipStatus, description, joinedAt, createdAgents }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let userId = c.lenient(.userId, as: String.self) ?? c.lenient(.id, as: String.self), !userId.isEmpty else {
            throw DecodingError.keyNotFound(CodingKeys.userId, .init(codingPath: c.codingPath, debugDescription: "member id"))
        }
        self.userId = userId
        name = c.lenient(.name) ?? ""
        displayName = c.lenient(.displayName)
        email = c.lenient(.email)
        avatarUrl = c.lenient(.avatarUrl)
        role = c.lenient(.role)
        membershipStatus = c.lenient(.membershipStatus)
        description = c.lenient(.description)
        joinedAt = c.timestamp(.joinedAt)
        createdAgents = c.contains(.createdAgents) ? c.lenientArray(.createdAgents, of: AgentProfile.self) : nil
    }
}

extension KeyedDecodingContainer {
    /// A non-empty string id at `key`, else a decoding error (the row is unusable without it).
    func requiredId(_ key: Key) throws -> String {
        guard contains(key) else {
            throw DecodingError.keyNotFound(key, .init(codingPath: codingPath, debugDescription: "required id"))
        }
        if let text = try? decode(String.self, forKey: key) {
            if !text.isEmpty { return text }
            throw DecodingError.typeMismatch(String.self, .init(codingPath: codingPath + [key], debugDescription: "required id"))
        }
        if let int = try? decode(Int64.self, forKey: key) {
            return String(int)
        }
        if let num = try? decode(Double.self, forKey: key),
           num.isFinite, num.rounded() == num, abs(num) < 9.2e18 {
            return String(Int64(num))
        }
        throw DecodingError.typeMismatch(String.self, .init(codingPath: codingPath + [key], debugDescription: "required id"))
    }

    /// A `{ key: T }` map decoded directly in a single pass; entries that do not decode are skipped.
    func lenientMap<T: Decodable>(_ key: Key, of type: T.Type = T.self) -> [String: T] {
        guard contains(key), let map = try? nestedContainer(keyedBy: AnyCodingKey.self, forKey: key) else { return [:] }
        var result: [String: T] = Dictionary(minimumCapacity: map.allKeys.count)
        for entryKey in map.allKeys {
            if let decoded = try? map.decode(T.self, forKey: entryKey) {
                result[entryKey.stringValue] = decoded
            }
        }
        return result
    }
}

/// App metadata on an app-managed bot agent (`managedByApp`).
struct AgentManagedByApp: Sendable, Hashable, Decodable {
    var clientId: String?
    var name: String?
    var logoUrl: String?
    var description: String?
    var botStatusText: String?

    private enum CodingKeys: String, CodingKey { case clientId, name, logoUrl, description, botStatusText }

    init(clientId: String? = nil, name: String? = nil, logoUrl: String? = nil, description: String? = nil, botStatusText: String? = nil) {
        self.clientId = clientId
        self.name = name
        self.logoUrl = logoUrl
        self.description = description
        self.botStatusText = botStatusText
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        clientId = c.lenient(.clientId)
        name = c.lenient(.name)
        logoUrl = c.lenient(.logoUrl)
        description = c.lenient(.description)
        botStatusText = c.lenient(.botStatusText)
    }
}

/// An agent's `toolStuck`: a tool it runs has stopped answering.
struct AgentStuck: Sendable, Hashable {
    /// Since when, when the server says so; never guessed.
    var since: Date?

    init(since: Date?) { self.since = since }

    /// Nil for a missing, null or false value.
    init?(_ value: JSONValue?) {
        guard let value, !value.isNull, value.boolValue != false else { return nil }
        since = ["since", "stuckSince", "toolStartedAt", "startedAt"].lazy.compactMap { RaftDate.parseTimestamp(value[$0]) }.first
    }
}

/// An agent row of `GET agents` / `GET agents/{id}` (server `routes/agents.ts`
/// `buildAgentListItems`): only the fields the app shows. `avatarUrl` is `pixel:<key>` for the
/// built-in pixel faces.
struct AgentProfile: Sendable, Hashable, Decodable, Identifiable {
    var id: String
    var name: String
    var displayName: String?
    var avatarUrl: String?
    /// Runtime id (`claude`, `codex`, ..., `external`).
    var runtime: String?
    /// `online`, `working`, `thinking`, `error`, `offline` (orchestrator activity).
    var activity: String?
    /// Lifecycle: `active`, `inactive`, `stopped`.
    var status: String?
    /// Set on a deleted agent: `GET agents` still lists them (status `inactive`).
    var deletedAt: String?
    /// What it is doing (free text, "Replying in #research").
    var activityDetail: String?
    /// `machine_disconnected` when its computer dropped, ...
    var activityDetailKind: String?
    var activityKind: String?
    /// When the activity last changed, when the server says so.
    var activityUpdatedAt: String?
    /// Shown under the name on its page (null for guests).
    var description: String?
    var model: String?
    var machineId: String?
    var computerId: String?
    var computerName: String?
    var computerHostname: String?
    /// `runtimeProfile.current.machineName`.
    var runtimeMachineName: String?
    /// `user` or `agent`.
    var creatorType: String?
    var creatorId: String?
    /// Optional creator name nested in `creator.{displayName,name}`.
    var creatorName: String?
    /// External agents: the last time its credential was used.
    var lastSeenAt: String?
    var external: Bool?
    /// Agent's server role (`admin` / `member`).
    var serverRole: String?
    /// `computer` / `cloud` / `external` / etc.
    var executionMode: String?
    var daemonVersion: String?
    var createdAt: String?
    /// Non-nil for personal assistant agents (profile edit disabled).
    var assistantOwnerUserId: String?
    /// Non-nil for app-managed bot agents (profile/avatar/archive disabled).
    var managedByAppInstallId: String?
    var managedByApp: AgentManagedByApp?
    /// `"channel_summary"` for cross-server remote agents (`RemoteProfileOnly`).
    var profileProjection: String?
    /// `runtimeProfile.current.workspacePathRef` (string or `{ path }`).
    var workspacePath: String?
    /// `runtimeProfile.current.reasoningEffort`.
    var reasoningEffort: String?
    /// The server says a tool it runs has stopped answering (`toolStuck`).
    var toolStuck: AgentStuck?

    /// Takes `toolStuck` from an activity event. The full event says it when it holds, a
    /// heartbeat may leave it out, and the coarse one never says it (but an idle or stopped
    /// agent is not stuck).
    mutating func absorbStuck(_ payload: JSONValue, coarse: Bool) {
        if let stuck = AgentStuck(payload["toolStuck"]) {
            toolStuck = stuck
        } else if coarse {
            if !["working", "thinking", "error"].contains(activity ?? "") {
                toolStuck = nil
                if activityDetailKind == "runtime_stalled" { activityDetailKind = nil }
            }
        } else if payload["isHeartbeat"]?.boolValue != true {
            toolStuck = nil
        }
    }

    /// It is not responding, as the server says: a stuck tool, or a stalled runtime.
    var stuck: AgentStuck? {
        toolStuck ?? (activityDetailKind == "runtime_stalled" ? AgentStuck(since: nil) : nil)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, displayName, avatarUrl, runtime, activity, status, deletedAt
        case activityDetail, activityDetailKind, activityKind, activityUpdatedAt, activityChangedAt
        case description, model, machineId, computerId, computerName, computerHostname, runtimeProfile
        case creatorType, creatorId, creator, lastSeenAt, external
        case serverRole, executionMode, daemonVersion, createdAt
        case assistantOwnerUserId, managedByAppInstallId, managedByApp, profileProjection, workspacePath, toolStuck
    }

    init(
        id: String,
        name: String,
        displayName: String? = nil,
        avatarUrl: String? = nil,
        runtime: String? = nil,
        activity: String? = nil,
        status: String? = nil,
        deletedAt: String? = nil,
        activityDetail: String? = nil,
        activityDetailKind: String? = nil,
        activityKind: String? = nil,
        activityUpdatedAt: String? = nil,
        description: String? = nil,
        model: String? = nil,
        machineId: String? = nil,
        computerId: String? = nil,
        computerName: String? = nil,
        computerHostname: String? = nil,
        runtimeMachineName: String? = nil,
        creatorType: String? = nil,
        creatorId: String? = nil,
        creatorName: String? = nil,
        lastSeenAt: String? = nil,
        external: Bool? = nil,
        serverRole: String? = nil,
        executionMode: String? = nil,
        daemonVersion: String? = nil,
        createdAt: String? = nil,
        assistantOwnerUserId: String? = nil,
        managedByAppInstallId: String? = nil,
        managedByApp: AgentManagedByApp? = nil,
        profileProjection: String? = nil,
        workspacePath: String? = nil,
        reasoningEffort: String? = nil,
        toolStuck: AgentStuck? = nil
    ) {
        self.toolStuck = toolStuck
        self.id = id
        self.name = name
        self.displayName = displayName
        self.avatarUrl = avatarUrl
        self.runtime = runtime
        self.activity = activity
        self.status = status
        self.deletedAt = deletedAt
        self.activityDetail = activityDetail
        self.activityDetailKind = activityDetailKind
        self.activityKind = activityKind
        self.activityUpdatedAt = activityUpdatedAt
        self.description = description
        self.model = model
        self.machineId = machineId
        self.computerId = computerId
        self.computerName = computerName
        self.computerHostname = computerHostname
        self.runtimeMachineName = runtimeMachineName
        self.creatorType = creatorType
        self.creatorId = creatorId
        self.creatorName = creatorName
        self.lastSeenAt = lastSeenAt
        self.external = external
        self.serverRole = serverRole
        self.executionMode = executionMode
        self.daemonVersion = daemonVersion
        self.createdAt = createdAt
        self.assistantOwnerUserId = assistantOwnerUserId
        self.managedByAppInstallId = managedByAppInstallId
        self.managedByApp = managedByApp
        self.profileProjection = profileProjection
        self.workspacePath = workspacePath
        self.reasoningEffort = reasoningEffort
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.requiredId(.id)
        name = c.lenient(.name) ?? ""
        displayName = c.lenient(.displayName)
        avatarUrl = c.lenient(.avatarUrl)
        runtime = c.lenient(.runtime)
        activity = c.lenient(.activity)
        status = c.lenient(.status)
        deletedAt = c.lenient(.deletedAt)
        activityDetail = c.lenient(.activityDetail)
        activityDetailKind = c.lenient(.activityDetailKind)
        activityKind = c.lenient(.activityKind)
        activityUpdatedAt = c.timestamp(.activityUpdatedAt) ?? c.timestamp(.activityChangedAt)
        description = c.lenient(.description)
        model = c.lenient(.model)
        machineId = c.lenient(.machineId)
        computerId = c.lenient(.computerId)
        computerName = c.lenient(.computerName)
        computerHostname = c.lenient(.computerHostname)
        let profile = c.lenient(.runtimeProfile, as: JSONValue.self)
        let currentProfile = profile?["current"]
        runtimeMachineName = currentProfile?["machineName"]?.stringValue
        if machineId == nil { machineId = currentProfile?["machineId"]?.stringValue }
        if runtime == nil { runtime = currentProfile?["runtime"]?.stringValue }
        if model == nil { model = currentProfile?["model"]?.stringValue }
        executionMode = c.lenient(.executionMode) ?? currentProfile?["executionMode"]?.stringValue
        daemonVersion = c.lenient(.daemonVersion) ?? currentProfile?["daemonVersion"]?.stringValue
        reasoningEffort = currentProfile?["reasoningEffort"]?.stringValue
        let wsRef = currentProfile?["workspacePathRef"]
        let extractedWS = wsRef?.stringValue ?? wsRef?["path"]?.stringValue
        workspacePath = c.lenient(.workspacePath) ?? extractedWS
        creatorType = c.lenient(.creatorType)
        creatorId = c.lenient(.creatorId)
        let creatorObj = c.lenient(.creator, as: JSONValue.self)
        creatorName = [creatorObj?["displayName"]?.stringValue, creatorObj?["name"]?.stringValue]
            .compactMap { $0 }
            .first { !$0.isEmpty }
        lastSeenAt = c.timestamp(.lastSeenAt)
        external = c.lenient(.external)
        serverRole = c.lenient(.serverRole)
        createdAt = c.timestamp(.createdAt)
        assistantOwnerUserId = c.lenient(.assistantOwnerUserId)
        managedByAppInstallId = c.lenient(.managedByAppInstallId)
        managedByApp = c.lenient(.managedByApp)
        profileProjection = c.lenient(.profileProjection)
        toolStuck = AgentStuck(c.lenient(.toolStuck, as: JSONValue.self))
    }

    /// An external agent (`runtime == "external"`, or the payload says so).
    var isExternal: Bool { external == true || runtime == "external" }

    /// A cloud-hosted agent.
    var isCloud: Bool { executionMode?.lowercased() == "cloud" }

    /// Hosted on a user's Raft Computer (has machineId, neither external nor cloud).
    var isComputerHosted: Bool {
        !isExternal && !isCloud && !(machineId ?? computerId ?? "").isEmpty
    }

    /// App-managed bot agent.
    var isAppBot: Bool { !(managedByAppInstallId ?? "").isEmpty || managedByApp != nil }

    /// Personal assistant agent.
    var isPersonalAssistant: Bool { !(assistantOwnerUserId ?? "").isEmpty }

    /// Cross-server remote projection (only public profile allowed).
    var isRemoteProfileOnly: Bool { profileProjection == "channel_summary" }

    /// Workspace path shown in the read-only Workspace screen (nil for external).
    var effectiveWorkspacePath: String? {
        guard !isExternal else { return nil }
        if let workspacePath, !workspacePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return workspacePath
        }
        return "~/.slock/agents/\(id)/"
    }

    /// Normalized server role (`admin` / `member`), or nil if absent/unrecognized.
    var normalizedServerRole: String? {
        switch serverRole?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "admin": return "admin"
        case "member": return "member"
        default: return nil
        }
    }

    /// `@name`.
    var handle: String { "@\(name)" }

    /// Deleted (kept in `GET agents` for old messages): not someone to message or mention.
    var isDeleted: Bool { !(deletedAt ?? "").isEmpty || status == "deleted" }

    var visibleName: String {
        if let displayName, !displayName.isEmpty { return displayName }
        return name
    }

    /// The pixel face key of `pixel:<key>`.
    var pixelKey: String? {
        guard let avatarUrl, avatarUrl.hasPrefix("pixel:") else { return nil }
        return String(avatarUrl.dropFirst("pixel:".count))
    }

    /// Runtime display name (shared `runtimeCatalog.ts`).
    var runtimeName: String? {
        guard let runtime, !runtime.isEmpty else { return nil }
        return Self.runtimeDisplayName(runtime)
    }

    /// "claude" → "Claude Code"; an unknown id as it is.
    static func runtimeDisplayName(_ runtime: String) -> String {
        let names = [
            "claude": "Claude Code", "codex": "Codex", "grok": "Grok Build", "builtin": "Built-in Pi",
            "antigravity": "Antigravity CLI", "kimi-sdk": "Kimi Code", "kimi": "Kimi CLI", "copilot": "Copilot CLI",
            "cursor": "Cursor CLI", "gemini": "Gemini CLI", "opencode": "OpenCode", "pi": "Pi", "qwen": "Qwen Code",
            "qoder": "Qoder", "dsh": "DeepSeek Harness",
        ]
        return names[runtime] ?? runtime
    }
}
