import Foundation
import Observation

/// A part of the agent page that loads by itself (activity, usage, reminders).
enum AgentSectionState<Value: Sendable & Equatable>: Sendable, Equatable {
    case idle
    case loading
    case loaded(Value)
    /// Not for this person (403): the page hides the part and says why once.
    case forbidden
    /// The server does not have it (agent usage behind a flag, 404).
    case unavailable
    case failed(offline: Bool)

    var value: Value? {
        if case .loaded(let value) = self { return value }
        return nil
    }

    var isForbidden: Bool { self == .forbidden }
}

/// The Agents page and agent pages (§16.3–16.7): the server's agents with their computers,
/// each agent's activity, usage and reminders, live activity from the socket, and Start /
/// Stop / Interrupt (refused in read-only mode, one at a time per agent).
@MainActor
@Observable
final class AgentsStore {
    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(offline: Bool)
    }

    private(set) var phase: Phase = .idle
    private(set) var agents: [String: AgentProfile] = [:] {
        didSet { cachedGroups = nil }
    }
    private(set) var machines: [String: AgentMachine] = [:] {
        didSet { cachedGroups = nil }
    }
    private(set) var lastLoadedAt: Date?
    /// A refresh after the first load failed (the list stays; the banner says so).
    private(set) var refreshFailed = false
    /// When each busy agent started working, as far as this device saw.
    private(set) var busySince: [String: Date] = [:] {
        didSet { cachedGroups = nil }
    }

    @ObservationIgnored private var cachedGroups: [AgentGroup]?
    /// The last live signal per agent (an activity event, or the load that showed it busy).
    private(set) var lastSignal: [String: Date] = [:]
    /// What an agent was doing when it went idle, kept 5s so the row does not flicker between
    /// turns.
    private(set) var lingering: [String: String] = [:]
    private(set) var logs: [String: AgentSectionState<[AgentLogEntry]>] = [:]
    private(set) var usage: [String: AgentSectionState<AgentUsageSummary>] = [:]
    private(set) var reminders: [String: AgentSectionState<[AgentReminder]>] = [:]
    /// Agents read one by one (`GET agents/{id}`) that the list does not have, and ones the
    /// server says are gone.
    private(set) var missing: Set<String> = []
    /// The control running per agent.
    private(set) var inFlight: [String: AgentControlAction] = [:]
    /// New log steps that arrived per agent since the log was read (the Full log's pill).
    private(set) var newSteps: [String: Int] = [:]
    /// Bumped per machine when `machine:capabilities` arrives (used by Create Agent rescan).
    private(set) var capabilitiesRevision: [String: Int] = [:]

    /// The caller's role on the server (`owner` / `admin` / `member` / `guest`).
    var serverRole: String?
    /// Whether the server hides human members from non-admins (§24 D1).
    var hideHumansFromMembers = false

    @ObservationIgnored let serverId: String
    @ObservationIgnored let currentUserId: String
    @ObservationIgnored private let api: RaftAPI?
    @ObservationIgnored private let preferences: AppPreferences
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var logRefresh: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var lingerTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var lastActivitySeq: [String: Int64] = [:]
    @ObservationIgnored private var activityGeneration = 0
    @ObservationIgnored private var liveActivityGeneration: [String: Int] = [:]
    @ObservationIgnored var onAgentMutated: (@MainActor (AgentProfile) -> Void)?
    @ObservationIgnored var onMachinesLoaded: (@MainActor ([AgentMachine]) -> Void)?
    @ObservationIgnored var now: () -> Date = { Date() }
    /// Stale after this long: a visit, pull or foreground reads the list again.
    @ObservationIgnored var staleAfter: TimeInterval = 30
    #if DEBUG
    /// Fixtures (`RAFT_AGENT_FIXTURES=1`): no requests; controls answer from here.
    @ObservationIgnored var debugControl: ((AgentControlAction, String) async throws -> AgentControlResult)?
    @ObservationIgnored private(set) var isSeeded = false
    #endif

    init(api: RaftAPI?, serverId: String, currentUserId: String, preferences: AppPreferences) {
        self.api = api
        self.serverId = serverId
        self.currentUserId = currentUserId
        self.preferences = preferences
    }

    // MARK: Reading

    func agent(_ id: String) -> AgentProfile? { agents[id] }

    func machine(for agent: AgentProfile) -> AgentMachine? {
        if let id = agent.machineId ?? agent.computerId, let machine = machines[id] { return machine }
        return nil
    }

    func state(of agent: AgentProfile) -> AgentState {
        AgentState.derive(agent, machine: machine(for: agent))
    }

    func item(_ agent: AgentProfile) -> AgentListItem {
        let state = state(of: agent)
        return AgentListItem(agent: agent, machine: machine(for: agent), state: state, busySince: state.isBusy ? busySince[agent.id] : nil)
    }

    var groups: [AgentGroup] {
        _ = (agents.count, machines.count, busySince.count)
        if let cached = cachedGroups { return cached }
        let built = AgentGrouping.groups(agents.values.map(item))
        cachedGroups = built
        return built
    }

    /// No agent to show (removed ones do not count).
    var isEmpty: Bool { !agents.values.contains { !$0.isDeleted } }

    func permissions(for agent: AgentProfile) -> AgentPermissions {
        AgentPermissions.resolve(agent: agent, state: state(of: agent), role: serverRole, currentUserId: currentUserId)
    }

    /// The computer's name: the agent's, else its runtime profile's, else the host name, else
    /// the computer list's.
    func computerName(for agent: AgentProfile) -> String? {
        [agent.computerName, agent.runtimeMachineName, agent.computerHostname, machine(for: agent)?.visibleName]
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }

    /// The busy line's text (§16.3): what it is doing, while busy and heard from in the last
    /// 90s, or for 5s after it went idle. Nil hides the line.
    func busyDetail(for agent: AgentProfile, at date: Date) -> String? {
        if let kept = lingering[agent.id] { return kept }
        guard state(of: agent).isBusy else { return nil }
        if let signal = lastSignal[agent.id], date.timeIntervalSince(signal) > 90 { return nil }
        return Self.detailText(agent)
    }

    /// `activityDetail`, else a word for the activity.
    static func detailText(_ agent: AgentProfile) -> String {
        if let detail = agent.activityDetail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty { return detail }
        return AgentRuntimeStatus.normalized(activity: agent.activity, status: agent.status) == .thinking
            ? L10n.t("ios_agents_thinking_ellipsis", "Thinking…")
            : L10n.t("ios_agents_working_ellipsis", "Working…")
    }

    /// Activity, usage or reminders answered 403: the page shows none of the three.
    func isPrivate(_ agentId: String) -> Bool {
        logs[agentId]?.isForbidden == true || usage[agentId]?.isForbidden == true || reminders[agentId]?.isForbidden == true
    }

    // MARK: Loading

    /// Inserts a newly created agent into the local cache immediately (§23.8).
    func upsertCreated(_ agent: AgentProfile) {
        missing.remove(agent.id)
        agents[agent.id] = agent
        if phase == .idle { phase = .loaded }
    }

    /// Updates an existing agent after an in-app edit (name, bio, role, avatar, runtime config — §24 A).
    func upsertEdited(_ agent: AgentProfile) {
        missing.remove(agent.id)
        let previous = agents[agent.id]
        if let previous, previous.avatarUrl != agent.avatarUrl {
            let base = baseURL
            AvatarImageCache.shared.invalidate(avatarURL: previous.avatarUrl, relativeTo: base)
            AvatarImageCache.shared.invalidate(avatarURL: agent.avatarUrl, relativeTo: base)
        }
        agents[agent.id] = agent
        onAgentMutated?(agent)
    }

    /// Marks an agent as archived immediately after `POST agents/:id/archive` (§24 B2).
    func markArchived(_ agentId: String) {
        guard var agent = agents[agentId] else { return }
        agent.deletedAt = agent.deletedAt ?? ISO8601DateFormatter().string(from: now())
        agent.status = "stopped"
        agent.activity = "offline"
        agent.activityDetail = nil
        agent.activityKind = nil
        agents[agentId] = agent
        busySince[agentId] = nil
        lingering[agentId] = nil
        onAgentMutated?(agent)
    }

    /// Reads the agents and computers. The list stays on screen while it reloads.
    func load() async {
        #if DEBUG
        if isSeeded {
            lastLoadedAt = now()
            return
        }
        #endif
        guard let api else { return }
        if phase != .loaded { phase = .loading }
        let serverId = self.serverId
        activityGeneration += 1
        let startGeneration = activityGeneration
        async let agentResult = captureResult { try await api.agents() }
        async let machineResult = captureResult { try await api.machines(serverId: serverId) }
        let (loadedAgents, loadedMachines) = await (agentResult, machineResult)
        if case .success(let list) = loadedMachines {
            machines = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            onMachinesLoaded?(list)
        }
        switch loadedAgents {
        case .success(let list):
            apply(list: list, startedAtGeneration: startGeneration)
            refreshFailed = false
            phase = .loaded
            lastLoadedAt = now()
        case .failure(let error):
            if phase == .loaded {
                refreshFailed = true
            } else {
                phase = .failed(offline: Self.isOffline(error))
            }
        }
    }

    /// Reads again when the last read is older than 30s (a visit, the app coming back).
    func refreshIfStale() async {
        if let lastLoadedAt, now().timeIntervalSince(lastLoadedAt) < staleAfter, phase == .loaded { return }
        await load()
    }

    /// One agent again (its page's pull, after a control). A 404 marks it removed.
    func refreshAgent(_ id: String) async {
        #if DEBUG
        if isSeeded {
            // A real agent (a message's sender) the fixtures do not have: removed, not a spinner.
            if agents[id] == nil { missing.insert(id) }
            return
        }
        #endif
        guard let api else { return }
        activityGeneration += 1
        let startGeneration = activityGeneration
        do {
            if let agent = try await api.agent(id: id) {
                missing.remove(id)
                update(agent, startedAtGeneration: startGeneration)
            } else {
                missing.insert(id)
                if var gone = agents[id] {
                    gone.deletedAt = gone.deletedAt ?? ISO8601DateFormatter().string(from: now())
                    agents[id] = gone
                }
            }
        } catch {
            // The page keeps what it has.
        }
    }

    func refreshMachines() async {
        #if DEBUG
        if isSeeded { return }
        #endif
        guard let api else { return }
        if let list = try? await api.machines(serverId: serverId) {
            machines = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            onMachinesLoaded?(list)
        }
    }

    /// The activity log, newest first.
    func loadLog(_ agentId: String) async {
        #if DEBUG
        if isSeeded { return }
        #endif
        guard let api else { return }
        if logs[agentId]?.value == nil { logs[agentId] = .loading }
        do {
            let entries = try await api.agentActivityLog(id: agentId, limit: 50)
            logs[agentId] = .loaded(Array(entries.reversed()))
            newSteps[agentId] = 0
        } catch {
            if logs[agentId]?.value == nil || Self.isForbidden(error) {
                let state: AgentSectionState<[AgentLogEntry]> = Self.failureState(error)
                logs[agentId] = state
            }
        }
    }

    /// Today's usage (device's today, in the server's UTC days).
    func loadUsage(_ agentId: String) async {
        #if DEBUG
        if isSeeded { return }
        #endif
        guard let api else { return }
        if usage[agentId]?.value == nil { usage[agentId] = .loading }
        do {
            let summary = try await api.agentUsage(serverId: serverId, agentId: agentId, days: AgentNumbers.usageDays(now: now()))
            usage[agentId] = .loaded(summary)
        } catch let error as APIError where error.status == 404 {
            usage[agentId] = .unavailable
        } catch {
            if usage[agentId]?.value == nil || Self.isForbidden(error) {
                let state: AgentSectionState<AgentUsageSummary> = Self.failureState(error)
                usage[agentId] = state
            }
        }
    }

    /// The Usage page was refused (404 / 403, §19.3.6): the Today row and its way in go.
    func revokeUsage(_ agentId: String) {
        usage[agentId] = .unavailable
    }

    /// Scheduled reminders, next first.
    func loadReminders(_ agentId: String) async {
        #if DEBUG
        if isSeeded { return }
        #endif
        guard let api else { return }
        if reminders[agentId]?.value == nil { reminders[agentId] = .loading }
        do {
            let list = try await api.agentReminders(agentId: agentId)
            reminders[agentId] = .loaded(Self.sortedReminders(list))
        } catch {
            if reminders[agentId]?.value == nil || Self.isForbidden(error) {
                let state: AgentSectionState<[AgentReminder]> = Self.failureState(error)
                reminders[agentId] = state
            }
        }
    }

    /// Everything the agent page shows, in parallel.
    func loadDetail(_ agentId: String) async {
        async let agent: Void = refreshAgent(agentId)
        async let log: Void = loadLog(agentId)
        async let usage: Void = loadUsage(agentId)
        async let reminders: Void = loadReminders(agentId)
        _ = await (agent, log, usage, reminders)
    }

    static func sortedReminders(_ list: [AgentReminder]) -> [AgentReminder] {
        list.filter { ($0.status ?? "scheduled") == "scheduled" }
            .sorted { ($0.fireDate ?? .distantFuture) < ($1.fireDate ?? .distantFuture) }
    }

    nonisolated static func isOffline(_ error: Error) -> Bool {
        if case .transport = error as? APIError { return true }
        return error is URLError
    }

    nonisolated static func isForbidden(_ error: Error) -> Bool {
        (error as? APIError)?.status == 403
    }

    private static func failureState<T: Sendable & Equatable>(_ error: Error) -> AgentSectionState<T> {
        isForbidden(error) ? .forbidden : .failed(offline: isOffline(error))
    }

    private var baseURL: URL? { api?.client.transport.environment().apiBaseURL }

    private func apply(list: [AgentProfile], startedAtGeneration: Int = 0) {
        var next: [String: AgentProfile] = [:]
        for var agent in list where next[agent.id] == nil {
            if startedAtGeneration > 0, let liveGen = liveActivityGeneration[agent.id], liveGen > startedAtGeneration, let previous = agents[agent.id] {
                agent.activity = previous.activity
                agent.activityDetail = previous.activityDetail
                agent.activityDetailKind = previous.activityDetailKind
                agent.activityKind = previous.activityKind
                agent.toolStuck = previous.toolStuck
            }
            next[agent.id] = agent
        }
        let base = baseURL
        for (id, updated) in next {
            if let previous = agents[id], previous.avatarUrl != updated.avatarUrl {
                AvatarImageCache.shared.invalidate(avatarURL: previous.avatarUrl, relativeTo: base)
                AvatarImageCache.shared.invalidate(avatarURL: updated.avatarUrl, relativeTo: base)
            }
        }
        let date = now()
        for agent in next.values {
            let busy = AgentState.derive(agent, machine: machine(for: agent)).isBusy
            if busy {
                if busySince[agent.id] == nil {
                    busySince[agent.id] = RaftDate.parse(agent.activityUpdatedAt) ?? date
                }
                lastSignal[agent.id] = date
            } else {
                busySince[agent.id] = nil
            }
        }
        agents = next
    }

    private func update(_ incoming: AgentProfile, startedAtGeneration: Int = 0) {
        var agent = incoming
        let previous = agents[agent.id]
        if startedAtGeneration > 0, let liveGen = liveActivityGeneration[agent.id], liveGen > startedAtGeneration, let previous {
            agent.activity = previous.activity
            agent.activityDetail = previous.activityDetail
            agent.activityDetailKind = previous.activityDetailKind
            agent.activityKind = previous.activityKind
            agent.toolStuck = previous.toolStuck
        }
        if previous?.avatarUrl != agent.avatarUrl {
            let base = baseURL
            AvatarImageCache.shared.invalidate(avatarURL: previous?.avatarUrl, relativeTo: base)
            AvatarImageCache.shared.invalidate(avatarURL: agent.avatarUrl, relativeTo: base)
        }
        let wasBusy = previous.map { state(of: $0).isBusy } ?? false
        agents[agent.id] = agent
        onAgentMutated?(agent)
        let busy = state(of: agent).isBusy
        if busy {
            if !wasBusy || busySince[agent.id] == nil { busySince[agent.id] = RaftDate.parse(agent.activityUpdatedAt) ?? now() }
            lastSignal[agent.id] = now()
        } else {
            busySince[agent.id] = nil
        }
    }

    // MARK: Live (§16.7)

    /// `agent:activity`, `agent:activity_state`, `machine:status`, `agent:*`, `reminder:fired`.
    /// Returns true when the event was one of these.
    @discardableResult
    func handle(name: String, payload: JSONValue, isSubscribed: (String) -> Bool = { _ in false }) -> Bool {
        switch name {
        case SocketEventName.agentActivity:
            guard let id = payload["agentId"]?.stringValue else { return true }
            applyActivity(
                agentId: id,
                activity: payload["activity"]?.stringValue,
                detail: payload["detail"]?.stringValue,
                detailKind: payload["detailKind"]?.stringValue,
                kind: payload["activityKind"]?.stringValue,
                timestamp: RaftDate.parseTimestamp(payload["timestamp"]),
                serverSeq: payload["serverSeq"]?.int64Value,
                heartbeat: payload["isHeartbeat"]?.boolValue == true
            )
            noteStuck(id, payload: payload, coarse: false)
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
            applyActivity(
                agentId: id,
                activity: activity,
                detail: nil,
                detailKind: nil,
                kind: nil,
                timestamp: RaftDate.parseTimestamp(payload["timestamp"]),
                serverSeq: seq,
                heartbeat: false,
                keepDetail: true
            )
            noteStuck(id, payload: payload, coarse: true)
        case SocketEventName.machineStatus:
            if let id = payload["machineId"]?.stringValue, var machine = machines[id] {
                machine.status = payload["status"]?.stringValue ?? machine.status
                if !machine.isOnline { machine.lastHeartbeat = machine.lastHeartbeat ?? ISO8601DateFormatter().string(from: now()) }
                machines[id] = machine
            }
            scheduleRefresh()
        case SocketEventName.machineCapabilities:
            if let id = payload["machineId"]?.stringValue {
                capabilitiesRevision[id, default: 0] += 1
            }
            scheduleRefresh()
        case SocketEventName.agentCreated, SocketEventName.agentUpdated, SocketEventName.agentDeleted, SocketEventName.machineUpdated:
            if name == SocketEventName.agentUpdated, let id = payload["agentId"]?.stringValue {
                AvatarImageCache.shared.invalidate(avatarURL: agents[id]?.avatarUrl, relativeTo: baseURL)
            }
            scheduleRefresh()
        case SocketEventName.reminderFired, SocketEventName.reminderScheduled, SocketEventName.reminderCanceled:
            if let owner = payload["ownerAgentId"]?.stringValue, reminders[owner] != nil {
                if let id = payload["reminderId"]?.stringValue, case .loaded(var list)? = reminders[owner] {
                    // A one-off leaves; a repeating one moves to its next time until the next read.
                    if let next = payload["nextFireAt"]?.stringValue, let index = list.firstIndex(where: { $0.id == id }) {
                        list[index].fireAt = next
                    } else if name == SocketEventName.reminderFired || name == SocketEventName.reminderCanceled {
                        list.removeAll { $0.id == id }
                    }
                    reminders[owner] = .loaded(Self.sortedReminders(list))
                }
                Task { await loadReminders(owner) }
            }
        default:
            return false
        }
        return true
    }

    /// `toolStuck` of an activity event just applied (not of one older than what is shown).
    private func noteStuck(_ agentId: String, payload: JSONValue, coarse: Bool) {
        if let seq = payload["serverSeq"]?.int64Value, let last = lastActivitySeq[agentId], seq < last { return }
        guard var agent = agents[agentId] else { return }
        agent.absorbStuck(payload, coarse: coarse)
        if agent != agents[agentId] { agents[agentId] = agent }
    }

    func applyActivity(
        agentId: String,
        activity: String?,
        detail: String?,
        detailKind: String?,
        kind: String?,
        timestamp: Date?,
        serverSeq: Int64? = nil,
        heartbeat: Bool,
        keepDetail: Bool = false
    ) {
        if let serverSeq, let previousSeq = lastActivitySeq[agentId], serverSeq < previousSeq {
            return
        }
        if let serverSeq { lastActivitySeq[agentId] = serverSeq }
        let date = now()
        if !heartbeat || lastSignal[agentId].map({ date.timeIntervalSince($0) >= 15 }) ?? true {
            lastSignal[agentId] = date
        }
        guard var agent = agents[agentId] else {
            if !heartbeat { scheduleRefresh() }
            return
        }
        let before = agent
        let wasBusy = state(of: agent).isBusy
        let previousDetail = wasBusy ? Self.detailText(agent) : nil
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
        let busy = state(of: agent).isBusy
        if busy {
            if !wasBusy || busySince[agentId] == nil { busySince[agentId] = timestamp ?? date }
            if lingering[agentId] != nil { lingering[agentId] = nil }
            lingerTasks[agentId]?.cancel()
        } else {
            if busySince[agentId] != nil { busySince[agentId] = nil }
            if wasBusy, let previousDetail {
                lingering[agentId] = previousDetail
                lingerTasks[agentId]?.cancel()
                lingerTasks[agentId] = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(5))
                    guard !Task.isCancelled else { return }
                    self?.lingering[agentId] = nil
                }
            }
        }
        if !heartbeat, logs[agentId]?.value != nil { scheduleLogRefresh(agentId) }
    }

    /// The list again in a moment (several events often come together).
    func scheduleRefresh() {
        #if DEBUG
        if isSeeded { return }
        #endif
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await self?.load()
        }
    }

    private func scheduleLogRefresh(_ agentId: String) {
        #if DEBUG
        if isSeeded { return }
        #endif
        logRefresh[agentId]?.cancel()
        logRefresh[agentId] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            let before = self.logs[agentId]?.value?.count ?? 0
            await self.loadLog(agentId)
            let after = self.logs[agentId]?.value?.count ?? 0
            self.newSteps[agentId] = max(0, after - before)
        }
    }

    func clearNewSteps(_ agentId: String) {
        newSteps[agentId] = 0
    }

    // MARK: Controls (§16.5, §16.6)

    /// Start, Stop or Interrupt. Refused in read-only mode and while another control for the
    /// same agent runs. The agent's state changes at once on success and is read again after.
    func perform(_ action: AgentControlAction, agentId: String) async throws -> AgentControlResult {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        guard inFlight[agentId] == nil else { throw AgentControlError.inFlight }
        inFlight[agentId] = action
        defer { inFlight[agentId] = nil }
        let result = try await send(action, agentId: agentId)
        applyResult(result, agentId: agentId)
        Task { [weak self] in await self?.refreshAgent(agentId) }
        return result
    }

    private func send(_ action: AgentControlAction, agentId: String) async throws -> AgentControlResult {
        #if DEBUG
        if let debugControl { return try await debugControl(action, agentId) }
        #endif
        guard let api else { throw StoreError.notReady }
        switch action {
        case .start:
            try await api.startAgent(id: agentId)
            return .started
        case .stop:
            try await api.stopAgent(id: agentId)
            return .stopped
        case .interrupt:
            return .interrupt(try await api.interruptAgentTurn(id: agentId))
        }
    }

    private func applyResult(_ result: AgentControlResult, agentId: String) {
        guard var agent = agents[agentId] else { return }
        switch result {
        case .started:
            agent.status = "active"
            agent.activity = "online"
        case .stopped:
            agent.status = "stopped"
            agent.activity = "offline"
        case .interrupt(.notRunning):
            return
        case .interrupt:
            agent.activity = "online"
        }
        agent.activityDetail = nil
        agent.toolStuck = nil
        agent.activityKind = nil
        agents[agentId] = agent
        onAgentMutated?(agent)
        busySince[agentId] = nil
        lingering[agentId] = nil
    }

    // MARK: Fixtures

    #if DEBUG
    /// Shows `agents` and `machines` as loaded, with the given detail parts; no requests.
    func debugSeed(
        agents list: [AgentProfile],
        machines machineList: [AgentMachine],
        busySince since: [String: Date] = [:],
        logs logList: [String: [AgentLogEntry]] = [:],
        usage usageList: [String: AgentUsageSummary] = [:],
        reminders reminderList: [String: [AgentReminder]] = [:],
        forbidden: Set<String> = []
    ) {
        isSeeded = true
        machines = Dictionary(machineList.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        agents = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        busySince = since
        let date = now()
        for agent in list { lastSignal[agent.id] = date }
        for (id, entries) in logList { logs[id] = .loaded(entries) }
        for (id, value) in usageList { usage[id] = .loaded(value) }
        for (id, value) in reminderList { reminders[id] = .loaded(Self.sortedReminders(value)) }
        for id in forbidden {
            logs[id] = .forbidden
            usage[id] = .forbidden
            reminders[id] = .forbidden
        }
        phase = .loaded
        lastLoadedAt = date
    }

    /// Seeded agents keep signalling, so busy lines stay up as they would with a live socket.
    func debugTouchSignals() {
        guard isSeeded else { return }
        let date = now()
        for id in agents.keys { lastSignal[id] = date }
    }

    func debugSetPhase(_ phase: Phase) {
        self.phase = phase
    }
    #endif
}
