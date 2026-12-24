import Foundation
import Observation

/// Someone `@` can name in the composer.
struct MentionCandidate: Identifiable, Hashable, Sendable {
    var id: String
    /// `user` or `agent` (the send body's mention type).
    var type: String
    var name: String
    var handle: String
    var persona: Persona

    var isAgent: Bool { type == "agent" }
}

/// The people and agents of one server: avatars, runtimes, presence and mention candidates.
/// `GET agents` and `GET servers/{id}/members`, read when the workspace opens and on foreground.
@MainActor
@Observable
final class DirectoryStore {
    private(set) var agents: [String: AgentProfile] = [:] {
        didSet { cachedMentionCandidates = nil }
    }
    private(set) var members: [String: ServerMember] = [:] {
        didSet { cachedMentionCandidates = nil }
    }
    /// Live online state per computer (`machine:status` and machine list loads), used when
    /// deriving agent avatar presence dots.
    private(set) var machineOnline: [String: Bool] = [:] {
        didSet { cachedMentionCandidates = nil }
    }
    private(set) var loaded = false
    /// People's avatars learned beside the member list, by user id: from channel rosters, member
    /// profiles and payloads that carry one. `""` marks a person known to have none. A server
    /// with `hideHumansFromMembers` (Raft Community) lists only the caller in
    /// `servers/{id}/members`, and messages carry no avatar, so this is where most people's
    /// faces come from there.
    private(set) var learnedAvatars: [String: String] = [:]
    /// When each agent's main body started working (working / thinking), as far as this device
    /// saw: the live event's timestamp, else the agent's `activityUpdatedAt`, else when it was
    /// first seen busy. Cleared when it stops. Orders the channel's working-here list.
    private(set) var busySince: [String: Date] = [:]

    @ObservationIgnored private var cachedMentionCandidates: [MentionCandidate]?

    @ObservationIgnored let serverId: String
    @ObservationIgnored private let api: RaftAPI?
    @ObservationIgnored private var agentsRefreshTask: Task<Void, Never>?
    /// Per-agent monotonic serverSeq of the newest live activity event applied.
    @ObservationIgnored private var lastActivitySeq: [String: Int64] = [:]
    /// Incremented whenever a REST load begins or a live activity event lands, so an in-flight
    /// REST snapshot never overwrites a newer live socket transition.
    @ObservationIgnored private var activityGeneration = 0
    @ObservationIgnored private var liveActivityGeneration: [String: Int] = [:]
    /// Channels whose roster was read (or is being read) for avatars.
    @ObservationIgnored private var rostersAsked: Set<String> = []
    /// People whose profile was asked for (or is being asked for).
    @ObservationIgnored private var profilesAsked: Set<String> = []
    /// Profile requests at once.
    @ObservationIgnored var profileConcurrency = 4

    private var baseURL: URL? { api?.client.transport.environment().apiBaseURL }

    init(api: RaftAPI?, serverId: String) {
        self.api = api
        self.serverId = serverId
    }

    func load() async {
        guard let api else { return }
        let serverId = self.serverId
        activityGeneration += 1
        let startGeneration = activityGeneration
        async let agentsResult = captureResult { try await api.agents() }
        async let membersResult = captureResult { try await api.members(serverId: serverId) }
        async let machinesResult = captureResult { try await api.machines(serverId: serverId) }
        let (loadedAgents, loadedMembers, loadedMachines) = await (agentsResult, membersResult, machinesResult)
        if case .success(let list) = loadedMachines {
            absorbMachines(list)
        }
        if case .success(let list) = loadedAgents {
            applyAgents(list, startedAtGeneration: startGeneration)
        }
        if case .success(let list) = loadedMembers {
            members = Dictionary(list.map { ($0.userId, $0) }, uniquingKeysWith: { first, _ in first })
        }
        loaded = true
    }

    /// Refreshes the agent directory after `agent:created`, `agent:updated` or `agent:deleted`.
    func scheduleAgentsRefresh(updatedAgentId: String? = nil) {
        if let updatedAgentId {
            AvatarImageCache.shared.invalidate(avatarURL: agents[updatedAgentId]?.avatarUrl, relativeTo: baseURL)
        }
        agentsRefreshTask?.cancel()
        agentsRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await self?.refreshAgents(updatedAgentId: updatedAgentId)
        }
    }

    func refreshAgents(updatedAgentId: String? = nil) async {
        guard let api else { return }
        if let updatedAgentId {
            AvatarImageCache.shared.invalidate(avatarURL: agents[updatedAgentId]?.avatarUrl, relativeTo: baseURL)
        }
        activityGeneration += 1
        let startGeneration = activityGeneration
        if let list = try? await api.agents() {
            applyAgents(list, forceInvalidateId: updatedAgentId, startedAtGeneration: startGeneration)
        }
    }

    func absorbMachines(_ list: [AgentMachine]) {
        var next = machineOnline
        for machine in list {
            next[machine.id] = machine.isOnline
        }
        if next != machineOnline {
            machineOnline = next
            refreshBusySince()
        }
    }

    /// Mirrors an optimistic or refreshed agent update (e.g. Start/Stop/Interrupt from AgentsStore).
    func absorbAgent(_ updated: AgentProfile) {
        let previous = agents[updated.id]
        if previous?.avatarUrl != updated.avatarUrl {
            let base = baseURL
            AvatarImageCache.shared.invalidate(avatarURL: previous?.avatarUrl, relativeTo: base)
            AvatarImageCache.shared.invalidate(avatarURL: updated.avatarUrl, relativeTo: base)
        }
        activityGeneration += 1
        liveActivityGeneration[updated.id] = activityGeneration
        if previous != updated { agents[updated.id] = updated }
        noteBusy(updated, at: nil)
    }

    /// Keeps `busySince` for one agent in step with its state.
    private func noteBusy(_ agent: AgentProfile, at date: Date?) {
        let busy = AgentState.derive(agent, machineOnline: machineIsOnline(for: agent)).isBusy
        if busy {
            if busySince[agent.id] == nil {
                busySince[agent.id] = date ?? RaftDate.parse(agent.activityUpdatedAt) ?? Date()
            }
        } else if busySince[agent.id] != nil {
            busySince[agent.id] = nil
        }
    }

    /// Applies live socket presence events (`agent:activity`, `agent:activity_state`, `machine:status`)
    /// so every avatar dot across Home, Chat, Threads, Members and Tasks updates immediately.
    @discardableResult
    func handle(name: String, payload: JSONValue, isSubscribed: (String) -> Bool = { _ in false }) -> Bool {
        switch name {
        case SocketEventName.agentActivity:
            guard let id = payload["agentId"]?.stringValue else { return true }
            applyLiveActivity(
                agentId: id,
                activity: payload["activity"]?.stringValue,
                detail: payload["detail"]?.stringValue,
                detailKind: payload["detailKind"]?.stringValue,
                kind: payload["activityKind"]?.stringValue,
                serverSeq: payload["serverSeq"]?.int64Value,
                heartbeat: payload["isHeartbeat"]?.boolValue == true,
                keepDetail: false,
                timestamp: RaftDate.parseTimestamp(payload["timestamp"])
            )
            noteStuck(id, payload: payload, coarse: false)
            return true
        case SocketEventName.agentActivityState:
            guard let id = payload["agentId"]?.stringValue else { return true }
            let seq = payload["serverSeq"]?.int64Value
            if isSubscribed(id) {
                if let seq, let last = lastActivitySeq[id], seq <= last { return true }
                if seq == nil, lastActivitySeq[id] != nil { return true }
            }
            let state = payload["state"]?.stringValue?.lowercased()
            let activity = payload["activity"]?.stringValue ?? {
                switch state {
                case "busy": return "working"
                case "online": return "online"
                case "error": return "error"
                case "offline": return "offline"
                default: return nil
                }
            }()
            applyLiveActivity(
                agentId: id,
                activity: activity,
                detail: nil,
                detailKind: nil,
                kind: nil,
                serverSeq: seq,
                heartbeat: false,
                keepDetail: true,
                timestamp: RaftDate.parseTimestamp(payload["timestamp"])
            )
            noteStuck(id, payload: payload, coarse: true)
            return true
        case SocketEventName.machineStatus:
            guard let id = payload["machineId"]?.stringValue,
                  let status = payload["status"]?.stringValue?.trimmingCharacters(in: .whitespaces).lowercased() else { return true }
            let online = status == "online"
            if machineOnline[id] != online {
                machineOnline[id] = online
                refreshBusySince()
            }
            if online { scheduleAgentsRefresh() }
            return true
        default:
            return false
        }
    }

    /// `toolStuck` of an activity event just applied (not of one older than what is shown).
    private func noteStuck(_ agentId: String, payload: JSONValue, coarse: Bool) {
        if let seq = payload["serverSeq"]?.int64Value, let last = lastActivitySeq[agentId], seq < last { return }
        guard var agent = agents[agentId] else { return }
        agent.absorbStuck(payload, coarse: coarse)
        if agent != agents[agentId] { agents[agentId] = agent }
    }

    private func applyLiveActivity(
        agentId: String,
        activity: String?,
        detail: String?,
        detailKind: String?,
        kind: String?,
        serverSeq: Int64?,
        heartbeat: Bool,
        keepDetail: Bool,
        timestamp: Date? = nil
    ) {
        if let serverSeq, let previousSeq = lastActivitySeq[agentId], serverSeq < previousSeq {
            return
        }
        if let serverSeq { lastActivitySeq[agentId] = serverSeq }
        guard var agent = agents[agentId] else {
            if !heartbeat { scheduleAgentsRefresh() }
            return
        }
        let before = agent
        if let activity { agent.activity = activity }
        if !keepDetail {
            agent.activityDetail = detail
            agent.activityDetailKind = detailKind
            agent.activityKind = kind
        } else if let activity {
            let mapped = AgentRuntimeStatus.map(activity)
            if mapped == .online || mapped == .idle || mapped == .working || mapped == .thinking {
                if agent.activityDetailKind == "machine_disconnected" {
                    agent.activityDetailKind = nil
                }
                if mapped != .working && mapped != .thinking {
                    agent.activityDetail = nil
                    agent.activityKind = nil
                }
            }
        }
        activityGeneration += 1
        liveActivityGeneration[agentId] = activityGeneration
        if agent != before { agents[agentId] = agent }
        noteBusy(agent, at: timestamp)
    }

    private func applyAgents(_ list: [AgentProfile], forceInvalidateId: String? = nil, startedAtGeneration: Int = 0) {
        var next = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let base = baseURL
        for (id, var updated) in next {
            let previous = agents[id]
            if id == forceInvalidateId || previous?.avatarUrl != updated.avatarUrl {
                AvatarImageCache.shared.invalidate(avatarURL: previous?.avatarUrl, relativeTo: base)
                AvatarImageCache.shared.invalidate(avatarURL: updated.avatarUrl, relativeTo: base)
            }
            if startedAtGeneration > 0, let liveGen = liveActivityGeneration[id], liveGen > startedAtGeneration, let previous {
                updated.activity = previous.activity
                updated.activityDetail = previous.activityDetail
                updated.activityDetailKind = previous.activityDetailKind
                updated.activityKind = previous.activityKind
                updated.toolStuck = previous.toolStuck
                next[id] = updated
            }
        }
        if next != agents { agents = next }
        refreshBusySince()
    }

    /// `busySince` for the whole directory (after a list load or a computer's state change).
    private func refreshBusySince() {
        var since: [String: Date] = [:]
        let now = Date()
        for agent in agents.values where AgentState.derive(agent, machineOnline: machineIsOnline(for: agent)).isBusy {
            since[agent.id] = busySince[agent.id] ?? RaftDate.parse(agent.activityUpdatedAt) ?? now
        }
        if since != busySince { busySince = since }
    }

    /// Both lists in parallel, applied together only when both arrive (New message, 28: people
    /// and agents must not appear one list after the other). Throws the first failure.
    func reloadPeople() async throws {
        guard let api else { return }
        let serverId = self.serverId
        activityGeneration += 1
        let startGeneration = activityGeneration
        async let agentsResult = captureResult { try await api.agents() }
        async let membersResult = captureResult { try await api.members(serverId: serverId) }
        async let machinesResult = captureResult { try await api.machines(serverId: serverId) }
        let (loadedAgents, loadedMembers, loadedMachines) = await (agentsResult, membersResult, machinesResult)
        let agentList = try loadedAgents.get()
        let memberList = try loadedMembers.get()
        if case .success(let list) = loadedMachines { absorbMachines(list) }
        applyAgents(agentList, startedAtGeneration: startGeneration)
        members = Dictionary(memberList.map { ($0.userId, $0) }, uniquingKeysWith: { first, _ in first })
        loaded = true
    }

    /// People and agents are held (from an earlier load).
    var hasPeople: Bool { !agents.isEmpty || !members.isEmpty }

    func agent(_ id: String) -> AgentProfile? { agents[id] }

    func machineIsOnline(for agent: AgentProfile) -> Bool? {
        guard let id = agent.machineId ?? agent.computerId else { return nil }
        return machineOnline[id]
    }

    func presence(for agent: AgentProfile) -> Presence {
        Presence(state: AgentState.derive(agent, machineOnline: machineIsOnline(for: agent)))
    }

    func presence(forAgent id: String) -> Presence {
        guard let agent = agents[id] else { return .offline }
        return presence(for: agent)
    }

    /// The avatar of a message's sender.
    func persona(for message: Message) -> Persona {
        persona(type: message.senderType, id: message.senderId, name: message.senderName, avatarURL: message.senderAvatarUrl)
    }

    func persona(type: String, id: String, name: String?, avatarURL: String? = nil) -> Persona {
        if type == "agent" {
            let agent = agents[id]
            let display = agent?.visibleName ?? name ?? L10n.t("thread_agent_typing_agent_fallback", "Agent")
            let rawAvatar = agent != nil ? agent?.avatarUrl : avatarURL
            return .agent(
                id: id,
                name: display,
                avatarURL: rawAvatar,
                presence: agent.map(presence(for:)) ?? .offline,
                runtime: agent?.runtimeName,
                relativeTo: baseURL
            )
        }
        let member = members[id]
        let display = [member?.displayName, member?.name, name].compactMap { $0 }.first { !$0.isEmpty } ?? "?"
        return .human(id: id, name: display, avatarURL: self.avatarURL(forUser: id, given: avatarURL), relativeTo: baseURL)
    }

    // MARK: People's avatars

    /// A person's photo: the one the payload gave, else the member list's, else a learned one.
    /// Only `http(s)` URLs (or server-relative `/...` paths) count; nil when none is known.
    func avatarURL(forUser id: String, given: String? = nil) -> String? {
        Self.firstAvatar([given, members[id]?.avatarUrl, learnedAvatars[id]], relativeTo: baseURL)
    }

    /// The first candidate that is a usable photo URL.
    nonisolated static func firstAvatar(_ candidates: [String?], relativeTo baseURL: URL? = nil) -> String? {
        for candidate in candidates {
            if let candidate, Persona.httpURL(candidate, relativeTo: baseURL) != nil { return candidate }
        }
        return nil
    }

    /// The person's avatar is settled: known, known to be absent, or the member list has them.
    func knowsAvatar(of id: String) -> Bool {
        avatarURL(forUser: id) != nil || learnedAvatars[id] != nil || members[id] != nil
    }

    /// Avatars a payload carried (reply previews, Activity rows, DM peers). A missing value says
    /// nothing (search results send null for everyone), so only photos are kept.
    func learn(avatars: [(id: String, url: String?)]) {
        var found: [String: String] = [:]
        for entry in avatars where !entry.id.isEmpty {
            if let url = Self.firstAvatar([entry.url]) { found[entry.id] = url }
        }
        record(found)
    }

    /// A channel roster is authoritative for the people it lists: their photo, or none.
    func learn(roster: [ChannelMember]) {
        var found: [String: String] = [:]
        for member in roster where member.kind == .human {
            found[member.id] = Self.firstAvatar([member.avatarUrl]) ?? ""
        }
        record(found)
    }

    /// The reply previews under messages (`latestReplies`) carry their senders' avatars.
    func learn(replies: [ThreadReplyPreview]) {
        learn(avatars: replies.filter { $0.senderType != "agent" }.map { ($0.senderId, $0.senderAvatarUrl) })
    }

    /// Settles the avatars of `userIds` the directory does not know yet: the rosters of
    /// `channelIds` first (one request covers a channel's people), then each person still unknown
    /// by their member profile. Each channel and person is asked once; a failed request may be
    /// asked again later. Waits for the first directory load (the member list may already know).
    func resolveAvatars(userIds: [String], channelIds: [String] = []) async {
        guard let api, loaded else { return }
        var missing = Set(userIds.filter { !$0.isEmpty && !knowsAvatar(of: $0) })
        guard !missing.isEmpty else { return }
        var seenChannels = Set<String>()
        for channelId in channelIds where !channelId.isEmpty && seenChannels.insert(channelId).inserted {
            guard !missing.isEmpty, !rostersAsked.contains(channelId) else { continue }
            rostersAsked.insert(channelId)
            do {
                learn(roster: try await api.channelMembers(channelId: channelId))
            } catch {
                rostersAsked.remove(channelId)
            }
            missing = missing.filter { !knowsAvatar(of: $0) }
        }
        let asking = missing.subtracting(profilesAsked).sorted()
        guard !asking.isEmpty else { return }
        profilesAsked.formUnion(asking)
        let serverId = self.serverId
        let limit = max(profileConcurrency, 1)
        // nil: the request failed (ask again later); "": the person has no photo (or left).
        let answers: [(String, String?)] = await withTaskGroup(of: (String, String?).self) { group in
            var results: [(String, String?)] = []
            var index = 0
            while index < asking.count || !group.isEmpty {
                while index < asking.count, index - results.count < limit {
                    let id = asking[index]
                    index += 1
                    group.addTask {
                        do {
                            let profile = try await api.memberProfile(serverId: serverId, userId: id)
                            return (id, DirectoryStore.firstAvatar([profile?.avatarUrl]) ?? "")
                        } catch {
                            return (id, nil)
                        }
                    }
                }
                if let result = await group.next() { results.append(result) }
            }
            return results
        }
        var found: [String: String] = [:]
        for (id, url) in answers {
            if let url { found[id] = url } else { profilesAsked.remove(id) }
        }
        record(found)
    }

    /// Merges learned avatars, publishing only a real change.
    private func record(_ found: [String: String]) {
        var next = learnedAvatars
        for (id, url) in found { next[id] = url }
        if next != learnedAvatars { learnedAvatars = next }
    }

    nonisolated static func pixelKey(_ avatarURL: String?) -> String? {
        guard let avatarURL, avatarURL.hasPrefix("pixel:") else { return nil }
        return String(avatarURL.dropFirst("pixel:".count))
    }

    /// Agents first, then people; both by name.
    var mentionCandidates: [MentionCandidate] {
        _ = (agents.count, members.count, machineOnline.count)
        if let cached = cachedMentionCandidates { return cached }
        let base = baseURL
        let agentRows = agents.values
            .filter { ($0.status ?? "") != "deleted" }
            .map { agent in
                MentionCandidate(
                    id: agent.id, type: "agent", name: agent.visibleName, handle: agent.name,
                    persona: .agent(id: agent.id, name: agent.visibleName, avatarURL: agent.avatarUrl, presence: presence(for: agent), runtime: agent.runtimeName, relativeTo: base)
                )
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let people = members.values
            .filter { ($0.membershipStatus ?? "active") == "active" }
            .map { member in
                let name = [member.displayName, member.name].compactMap { $0 }.first { !$0.isEmpty } ?? member.userId
                return MentionCandidate(id: member.userId, type: "user", name: name, handle: member.name, persona: .human(id: member.userId, name: name, avatarURL: member.avatarUrl, relativeTo: base))
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let built = agentRows + people
        cachedMentionCandidates = built
        return built
    }

    /// Prefix match on name words and handle, at most `limit`.
    func mentionMatches(_ query: String, excluding userId: String?, limit: Int = 5) -> [MentionCandidate] {
        guard limit > 0 else { return [] }
        let needle = query.lowercased()
        var matches: [MentionCandidate] = []
        matches.reserveCapacity(limit)
        for candidate in mentionCandidates {
            if candidate.id == userId { continue }
            if !needle.isEmpty {
                if !candidate.handle.lowercased().hasPrefix(needle) {
                    let lowerName = candidate.name.lowercased()
                    if !lowerName.hasPrefix(needle) && !lowerName.split(separator: " ").contains(where: { $0.hasPrefix(needle) }) {
                        continue
                    }
                }
            }
            matches.append(candidate)
            if matches.count == limit { break }
        }
        return matches
    }

    #if DEBUG
    func debugSeed(agents: [AgentProfile], members: [ServerMember], busySince: [String: Date] = [:]) {
        self.agents = Dictionary(agents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.members = Dictionary(members.map { ($0.userId, $0) }, uniquingKeysWith: { first, _ in first })
        self.busySince = busySince
        refreshBusySince()
        loaded = true
    }
    #endif
}

/// Home's extras beside the list: the Saved count, pinned conversations and the server's
/// notification level.
@MainActor
@Observable
final class HomeExtrasStore {
    /// The Saved chip's number (the saved store's total).
    var savedCount: Int? { savedStore?.total }
    private(set) var pinned: [SidebarOrder.PinnedRef] = []
    /// DMs closed from Home (sidebar-order `hiddenDmIds`).
    private(set) var hiddenDmIds: [String] = []
    private(set) var notificationLevel: NotificationLevel?
    /// The newest unread message per conversation (Unread cards), from Activity's unread rows;
    /// keyed by channel id (thread rows by their parent channel).
    private(set) var previews: [String: UnreadPreview] = [:]
    var errorMessage: String?

    struct UnreadPreview: Hashable, Sendable {
        var sender: String?
        var text: String?
        /// A followed thread's reply: the thread's root text.
        var threadTitle: String?
    }

    @ObservationIgnored let serverId: String
    @ObservationIgnored private let api: RaftAPI?
    @ObservationIgnored private let preferences: AppPreferences
    @ObservationIgnored private let savedStore: SavedStore?
    @ObservationIgnored private let accountId: String?
    @ObservationIgnored private let cache: HomeListCache?
    /// Counts this person's own changes to the order: an answer asked for before one is out of date.
    @ObservationIgnored private var orderEdits = 0

    init(
        api: RaftAPI?,
        serverId: String,
        preferences: AppPreferences,
        saved: SavedStore? = nil,
        accountId: String? = nil,
        cache: HomeListCache? = nil
    ) {
        self.accountId = accountId
        self.cache = cache
        self.api = api
        self.serverId = serverId
        self.preferences = preferences
        savedStore = saved
        // The list is shown from its cache at launch: the pins with it, not once the server answers.
        if let accountId, let order = cache?.loadOrder(accountId: accountId, serverId: serverId) {
            pinned = order.pinned
            hiddenDmIds = order.hiddenDmIds
        }
    }

    private func persistOrder() {
        guard let accountId else { return }
        cache?.saveOrder(SidebarOrder(pinned: pinned, hiddenDmIds: hiddenDmIds), accountId: accountId, serverId: serverId)
    }

    func load() async {
        guard let api else { return }
        let edits = orderEdits
        let serverId = self.serverId
        async let savedResult = captureResult { try await api.saved(limit: 1) }
        async let orderResult = captureResult { try await api.sidebarOrder(serverId: serverId) }
        async let levelResult = captureResult { try await api.notificationLevels() }
        let (savedPage, order, level) = await (savedResult, orderResult, levelResult)
        if case .success(let page) = savedPage { savedStore?.absorbTotal(page) }
        if case .success(let value) = order, edits == orderEdits {
            pinned = value.pinned
            hiddenDmIds = value.hiddenDmIds
            persistOrder()
        }
        if case .success(let value) = level { notificationLevel = value.server }
    }

    func loadPreviews() async {
        guard let api, let page = try? await api.inbox(filter: "unread", limit: 50, offset: 0) else { return }
        var next: [String: UnreadPreview] = [:]
        for item in page.items {
            if item.isSubConversation {
                guard let parent = item.parentChannelId, next[parent] == nil else { continue }
                next[parent] = UnreadPreview(sender: item.senderName, text: item.preview, threadTitle: item.parentMessagePreview ?? "")
            } else if let channelId = item.channelId {
                next[channelId] = UnreadPreview(sender: item.senderName, text: item.preview)
            }
        }
        previews = next
    }

    /// Writes the server level (refused in read-only mode; the menu shows the error).
    func setNotificationLevel(_ level: NotificationLevel) async {
        guard !preferences.readOnly else {
            errorMessage = StoreError.readOnly.errorDescription
            return
        }
        guard let api else { return }
        let previous = notificationLevel
        notificationLevel = level
        do {
            try await api.setServerNotificationLevel(serverId: serverId, level: level)
        } catch {
            notificationLevel = previous
            errorMessage = ErrorText.describe(error)
        }
    }

    /// Writes the whole pinned list (optimistic; put back and rethrown when the write fails).
    func setPinned(_ next: [SidebarOrder.PinnedRef]) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        guard let api else { return }
        let previous = pinned
        pinned = next
        orderEdits += 1
        defer {
            orderEdits += 1
            persistOrder()
        }
        do {
            if let answered = try await api.setSidebarPinned(serverId: serverId, pinned: next), !answered.pinned.isEmpty || next.isEmpty {
                pinned = answered.pinned
            }
        } catch {
            pinned = previous
            throw error
        }
    }

    /// Close conversation: the DM joins `hiddenDmIds` (optimistic, put back on failure).
    func closeDirectMessage(_ id: String) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        guard let api, !hiddenDmIds.contains(id) else { return }
        let previous = hiddenDmIds
        hiddenDmIds.append(id)
        orderEdits += 1
        defer {
            orderEdits += 1
            persistOrder()
        }
        do {
            try await api.setSidebarHiddenDms(serverId: serverId, hiddenDmIds: hiddenDmIds)
        } catch {
            hiddenDmIds = previous
            throw error
        }
    }

    /// A closed DM opened again (or written in): shown again locally; the server drops it from
    /// `hiddenDmIds` when the person writes there.
    func noteDirectMessageReopened(_ id: String) {
        guard hiddenDmIds.contains(id) else { return }
        hiddenDmIds.removeAll { $0 == id }
        orderEdits += 1
        persistOrder()
    }

    #if DEBUG
    func debugSeed(hiddenDmIds: [String]) { self.hiddenDmIds = hiddenDmIds }

    func debugSeed(pinned: [SidebarOrder.PinnedRef], level: NotificationLevel?, previews: [String: UnreadPreview] = [:]) {
        self.previews = previews
        self.pinned = pinned
        notificationLevel = level
    }
    #endif
}
