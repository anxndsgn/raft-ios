import Foundation
import Observation

/// Validation errors for sub-agent interrupt requests.
enum AgentSubagentInterruptError: Error, Equatable, LocalizedError {
    case invalidTaskId

    var errorDescription: String? {
        switch self {
        case .invalidTaskId:
            L10n.t("ios_agent_subagent_toast_failed", "Couldn’t stop sub-agent. Try again.")
        }
    }
}

/// Cursor-paginated App Logs state for one agent (§24 C4).
struct AgentAppEventsState: Sendable, Equatable {
    enum Phase: Sendable, Equatable {
        case idle
        case loading
        case loaded
        case forbidden
        case failed(offline: Bool)
    }

    var phase: Phase = .idle
    var events: [AgentAppEventSummary] = []
    var nextCursor: String?
    var loadingMore = false
    var loadMoreFailed = false
    var selectedClientId: String?
    /// Known apps seen across loaded events (preserved when filtering so filter pills never vanish).
    var knownApps: [AppFilterOption] = []
    var details: [String: AgentAppEventDetail] = [:]
    var loadingDetails: Set<String> = []
    var detailErrors: [String: String] = [:]

    struct AppFilterOption: Sendable, Equatable, Identifiable {
        var clientId: String
        var name: String
        var id: String { clientId }
    }
}

/// Workspace directory or file error preserving server error code (`computer_offline`, etc.).
enum AgentWorkspaceError: Sendable, Equatable {
    case forbidden
    case offline
    case computerOffline
    case notFound
    case tooLarge
    case server(code: String?, message: String?)

    static func classify(_ error: Error) -> AgentWorkspaceError {
        if let apiError = error as? APIError {
            if apiError.status == 403 { return .forbidden }
            if apiError.status == 404 { return .notFound }
            if apiError.status == 413 { return .tooLarge }
            let code = apiError.serverCode?.lowercased()
            if code == "computer_offline" || code == "machine_offline" || code == "agent_computer_offline" {
                return .computerOffline
            }
            if code == "file_too_large" || code == "workspace_file_too_large" {
                return .tooLarge
            }
            if code == "not_found" || code == "workspace_not_found" || code == "file_not_found" {
                return .notFound
            }
            if case .transport = apiError { return .offline }
            return .server(code: apiError.serverCode, message: apiError.serverBody?.displayMessage)
        }
        if error is URLError { return .offline }
        return .server(code: nil, message: error.localizedDescription)
    }
}

/// Workspace section state with rich error classification (offline computer vs missing vs forbidden).
enum AgentWorkspaceState<Value: Sendable & Equatable>: Sendable, Equatable {
    case idle
    case loading
    case loaded(Value)
    case failed(AgentWorkspaceError)

    var value: Value? {
        if case .loaded(let v) = self { return v }
        return nil
    }
}

/// Stateful store for §24 Agent Advanced Batch 1 (Modules A–D).
/// Lives on `Workspace` alongside `AgentsStore` so every view shares cached summaries,
/// single-flight locks, optimistic updates, and realtime refreshes.
@MainActor
@Observable
final class AgentAdvancedStore {
    // MARK: D1 — List Grouping (persisted per account)

    private(set) var storedGroupMode: AgentListGroupMode

    // MARK: Module A — Runtime Form v3 Edit

    private(set) var runtimeForms: [String: AgentSectionState<AgentEditRuntimeForm>] = [:]
    private(set) var optionSources: [String: [String: RuntimeFormOptionSource]] = [:]
    private(set) var optionSourceLoading: [String: Set<String>] = [:]

    // MARK: Module B — Lifecycle Reset & Archive

    private(set) var resetInFlight: [String: AgentResetMode] = [:]
    private(set) var archivedAgents: AgentSectionState<[ArchivedAgentSummary]> = .idle
    private(set) var archiveDetails: [String: AgentSectionState<AgentArchiveDetail>] = [:]
    private(set) var deletingArchivedWorkspace: Set<String> = []

    // MARK: Module C — App Access, Logs & Built-in Scopes

    private(set) var appAccess: [String: AgentSectionState<[AgentAppAccessRow]>] = [:]
    private(set) var grantableApps: [String: AgentSectionState<[AgentGrantableApp]>] = [:]
    private(set) var appEvents: [String: AgentAppEventsState] = [:]
    private(set) var builtinScopes: [String: AgentSectionState<AgentBuiltinScopesState>] = [:]

    // MARK: Module D — Skills, Workspace, Chats & Sub-agents

    private(set) var skills: [String: AgentSectionState<AgentSkillsResponse>] = [:]
    private(set) var workspaceDirs: [String: [String: AgentWorkspaceState<[AgentWorkspaceNode]>]] = [:]
    private(set) var workspaceFiles: [String: [String: AgentWorkspaceState<AgentWorkspaceFileContent>]] = [:]
    private(set) var joinedChannels: [String: AgentSectionState<[AgentJoinedChannel]>] = [:]
    private(set) var peerDMs: [String: AgentSectionState<[AgentPeerDM]>] = [:]
    private(set) var stoppingSubagents: Set<String> = []

    @ObservationIgnored let serverId: String
    @ObservationIgnored let accountId: String
    @ObservationIgnored let currentUserId: String
    @ObservationIgnored private let api: RaftAPI?
    @ObservationIgnored private weak var agentsStore: AgentsStore?
    @ObservationIgnored private let preferences: AppPreferences
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var appEventsRequestSeq: [String: Int] = [:]
    @ObservationIgnored private var archivedRefreshTask: Task<Void, Never>?

    #if DEBUG
    @ObservationIgnored private(set) var isSeeded = false
    @ObservationIgnored var debugPatchAgent: ((String, AgentPatchRequest) async throws -> AgentPatchResponse)?
    @ObservationIgnored var debugUploadAvatar: ((String, Data) async throws -> AgentProfile)?
    @ObservationIgnored var debugResetAgent: ((String, AgentResetMode) async throws -> Void)?
    @ObservationIgnored var debugArchiveAgent: ((String, AgentArchiveWorkspaceMode) async throws -> Void)?
    @ObservationIgnored var debugDeleteArchivedWorkspace: ((String) async throws -> AgentArchiveDetail?)?
    @ObservationIgnored var debugApproveRequest: ((String, String) async throws -> Void)?
    @ObservationIgnored var debugDenyRequest: ((String, String) async throws -> Void)?
    @ObservationIgnored var debugVerifyStepUp: ((SecondFactorAnswer) async throws -> SecondFactorResult)?
    @ObservationIgnored var debugRevokeGrant: ((String, String) async throws -> Void)?
    @ObservationIgnored var debugGrantApp: ((String, String, [String]) async throws -> AgentGrantCreateResponse)?
    @ObservationIgnored var debugSaveScopes: ((String, [String]) async throws -> AgentBuiltinScopesState)?
    @ObservationIgnored var debugResetScopes: ((String) async throws -> AgentBuiltinScopesState)?
    @ObservationIgnored var debugInterruptSubagent: ((String, String) async throws -> AgentSubagentInterruptOutcome)?
    #endif

    init(
        api: RaftAPI?,
        agentsStore: AgentsStore,
        serverId: String,
        accountId: String,
        currentUserId: String,
        preferences: AppPreferences,
        defaults: UserDefaults = .standard
    ) {
        self.api = api
        self.agentsStore = agentsStore
        self.serverId = serverId
        self.accountId = accountId
        self.currentUserId = currentUserId
        self.preferences = preferences
        self.defaults = defaults
        let key = Self.groupModeDefaultsKey(accountId: accountId, userId: currentUserId)
        if let raw = defaults.string(forKey: key), let parsed = AgentListGroupMode(rawValue: raw) {
            self.storedGroupMode = parsed
        } else {
            self.storedGroupMode = .status
        }
    }

    // MARK: D1 — Group Mode

    static func groupModeDefaultsKey(accountId: String, userId: String) -> String {
        let scope = accountId.isEmpty ? userId : accountId
        return "raft.agents.groupMode.\(scope)"
    }

    func effectiveGroupMode(hideHumansFromMembers: Bool, serverRole: String?) -> AgentListGroupMode {
        AgentListGrouping.effectiveMode(
            stored: storedGroupMode,
            hideHumansFromMembers: hideHumansFromMembers,
            serverRole: serverRole
        )
    }

    func setGroupMode(_ mode: AgentListGroupMode) {
        storedGroupMode = mode
        let key = Self.groupModeDefaultsKey(accountId: accountId, userId: currentUserId)
        defaults.set(mode.rawValue, forKey: key)
    }

    // MARK: Derived Summaries (for Scheme A Drill-Down Rows)

    func appAccessSummary(for agentId: String) -> AgentAppAccessSummary? {
        guard let rows = appAccess[agentId]?.value else { return nil }
        return AgentAppAccessSummary.make(from: rows)
    }

    func chatsSummary(for agentId: String) -> AgentChatsSummary? {
        let ch = joinedChannels[agentId]?.value
        let dm = peerDMs[agentId]?.value
        guard ch != nil || dm != nil else { return nil }
        return AgentChatsSummary(channelCount: ch?.count ?? 0, dmCount: dm?.count ?? 0)
    }

    func archivedSummary(for agentId: String) -> ArchivedAgentSummary? {
        archivedAgents.value?.first(where: { $0.agentId == agentId })
    }

    /// Synthesizes a minimal `AgentProfile` from an archived summary so `AgentDetailView`
    /// can open archived agents immediately even when they are no longer in the active list.
    func archivedFallbackProfile(for agentId: String) -> AgentProfile? {
        guard let summary = archivedSummary(for: agentId) else { return nil }
        return AgentProfile(
            id: summary.agentId,
            name: summary.name,
            displayName: summary.displayName,
            avatarUrl: summary.avatarUrl,
            status: "stopped",
            deletedAt: summary.archivedAt ?? "archived",
            description: nil,
            machineId: archiveDetails[agentId]?.value?.machineId,
            runtimeMachineName: archiveDetails[agentId]?.value?.machineName ?? summary.machineName
        )
    }

    // MARK: Detail Supplementary Loader

    /// Loads Scheme A root-page supplementary signals in parallel:
    /// Skills (all non-remote active agents), App Access + Built-in Scopes + Chats (private access),
    /// or Archive detail (archived agents).
    func loadDetailSupplementary(
        agentId: String,
        isArchived: Bool,
        isRemoteProfileOnly: Bool,
        hasPrivateAccess: Bool
    ) async {
        if isArchived {
            await loadArchiveDetail(agentId)
            return
        }
        guard !isRemoteProfileOnly else { return }
        async let skillsLoad: Void = loadSkills(agentId)
        if hasPrivateAccess {
            async let appsLoad: Void = loadAppAccess(agentId)
            async let scopesLoad: Void = loadBuiltinScopes(agentId)
            async let chatsLoad: Void = loadChats(agentId)
            _ = await (skillsLoad, appsLoad, scopesLoad, chatsLoad)
        } else {
            _ = await skillsLoad
        }
    }

    // MARK: Module A — Edit Agent, Avatar & Runtime Form v3

    func loadRuntimeForm(_ agentId: String, force: Bool = false) async {
        #if DEBUG
        if isSeeded { return }
        #endif
        guard let api else { return }
        if !force, runtimeForms[agentId]?.value != nil { return }
        if runtimeForms[agentId]?.value == nil { runtimeForms[agentId] = .loading }
        do {
            let form = try await api.agentRuntimeForm(id: agentId)
            runtimeForms[agentId] = .loaded(form)
            // Seed embedded option sources from the form definition when present.
            var sources = optionSources[agentId] ?? [:]
            for (sourceId, ref) in form.definition.optionSources {
                if let embedded = ref.embeddedSource {
                    sources[sourceId] = embedded
                }
            }
            optionSources[agentId] = sources
        } catch let error as APIError where error.status == 404 {
            runtimeForms[agentId] = .unavailable
        } catch {
            runtimeForms[agentId] = Self.failureState(error)
        }
    }

    func loadOptionSource(
        agentId: String,
        machineId: String,
        runtimeId: String,
        sourceId: String,
        formRevision: String?,
        refresh: Bool = false
    ) async {
        #if DEBUG
        if isSeeded { return }
        #endif
        guard let api else { return }
        if !refresh, optionSources[agentId]?[sourceId] != nil { return }
        var loading = optionSourceLoading[agentId] ?? []
        guard loading.insert(sourceId).inserted else { return }
        optionSourceLoading[agentId] = loading
        defer {
            var current = optionSourceLoading[agentId] ?? []
            current.remove(sourceId)
            optionSourceLoading[agentId] = current
        }
        do {
            let source = try await api.runtimeFormOptionSource(
                serverId: serverId,
                machineId: machineId,
                runtimeId: runtimeId,
                sourceId: sourceId,
                formRevision: formRevision,
                refresh: refresh
            )
            var map = optionSources[agentId] ?? [:]
            map[sourceId] = source
            optionSources[agentId] = map
        } catch {
            // Keep existing cached source if any.
        }
    }

    func patchAgent(
        _ agentId: String,
        body: AgentPatchRequest,
        includeRuntimeFormCapabilities: Bool = false
    ) async throws -> AgentPatchResponse {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        #if DEBUG
        if let debugPatchAgent {
            let result = try await debugPatchAgent(agentId, body)
            agentsStore?.upsertEdited(result.agent)
            return result
        }
        #endif
        guard let api else { throw StoreError.notReady }
        let response = try await api.updateAgent(
            id: agentId,
            body: body,
            includeRuntimeFormCapabilities: includeRuntimeFormCapabilities
        )
        agentsStore?.upsertEdited(response.agent)
        if includeRuntimeFormCapabilities {
            runtimeForms[agentId] = nil
        }
        Task { [weak self] in await self?.agentsStore?.refreshAgent(agentId) }
        return response
    }

    func uploadAvatar(
        _ agentId: String,
        filename: String,
        mimeType: String,
        data: Data
    ) async throws -> AgentProfile {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        #if DEBUG
        if let debugUploadAvatar {
            let updated = try await debugUploadAvatar(agentId, data)
            agentsStore?.upsertEdited(updated)
            return updated
        }
        #endif
        guard let api else { throw StoreError.notReady }
        let updated = try await api.uploadAgentAvatar(
            id: agentId,
            filename: filename,
            mimeType: mimeType,
            data: data
        )
        agentsStore?.upsertEdited(updated)
        Task { [weak self] in await self?.agentsStore?.refreshAgent(agentId) }
        return updated
    }

    // MARK: Module B — Lifecycle Reset & Archive

    func resetAgent(_ agentId: String, mode: AgentResetMode) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        guard resetInFlight[agentId] == nil else { throw AgentControlError.inFlight }
        resetInFlight[agentId] = mode
        defer { resetInFlight[agentId] = nil }
        #if DEBUG
        if let debugResetAgent {
            try await debugResetAgent(agentId, mode)
            return
        }
        #endif
        guard let api else { throw StoreError.notReady }
        try await api.resetAgent(id: agentId, mode: mode)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            await self?.agentsStore?.refreshAgent(agentId)
        }
    }

    func archiveAgent(_ agentId: String, workspace: AgentArchiveWorkspaceMode) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        #if DEBUG
        if let debugArchiveAgent {
            try await debugArchiveAgent(agentId, workspace)
            agentsStore?.markArchived(agentId)
            return
        }
        #endif
        guard let api else { throw StoreError.notReady }
        try await api.archiveAgent(id: agentId, workspace: workspace)
        agentsStore?.markArchived(agentId)
        Task { [weak self] in
            await self?.loadArchivedAgents(force: true)
            await self?.loadArchiveDetail(agentId, force: true)
        }
    }

    func loadArchivedAgents(force: Bool = false) async {
        #if DEBUG
        if isSeeded { return }
        #endif
        guard let api else { return }
        if !force, archivedAgents.value != nil { return }
        if archivedAgents.value == nil { archivedAgents = .loading }
        do {
            let list = try await api.archivedAgents()
            archivedAgents = .loaded(list)
        } catch {
            if archivedAgents.value == nil || AgentsStore.isForbidden(error) {
                archivedAgents = Self.failureState(error)
            }
        }
    }

    func loadArchiveDetail(_ agentId: String, force: Bool = false) async {
        #if DEBUG
        if isSeeded { return }
        #endif
        guard let api else { return }
        if !force, archiveDetails[agentId]?.value != nil { return }
        if archiveDetails[agentId]?.value == nil { archiveDetails[agentId] = .loading }
        do {
            if let detail = try await api.agentArchiveDetail(id: agentId) {
                archiveDetails[agentId] = .loaded(detail)
            } else {
                archiveDetails[agentId] = .unavailable
            }
        } catch {
            if archiveDetails[agentId]?.value == nil || AgentsStore.isForbidden(error) {
                archiveDetails[agentId] = Self.failureState(error)
            }
        }
    }

    func deleteArchivedWorkspace(_ agentId: String) async throws -> AgentArchiveDetail? {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        guard deletingArchivedWorkspace.insert(agentId).inserted else { throw AgentControlError.inFlight }
        defer { deletingArchivedWorkspace.remove(agentId) }
        #if DEBUG
        if let debugDeleteArchivedWorkspace {
            let updated = try await debugDeleteArchivedWorkspace(agentId)
            if let updated { applyArchiveDetailUpdate(updated) }
            return updated
        }
        #endif
        guard let api else { throw StoreError.notReady }
        let updated = try await api.deleteArchivedAgentWorkspace(id: agentId)
        if let updated {
            applyArchiveDetailUpdate(updated)
        } else {
            await loadArchiveDetail(agentId, force: true)
        }
        await loadArchivedAgents(force: true)
        return updated
    }

    private func applyArchiveDetailUpdate(_ detail: AgentArchiveDetail) {
        archiveDetails[detail.agentId] = .loaded(detail)
        if case .loaded(var list) = archivedAgents,
           let idx = list.firstIndex(where: { $0.agentId == detail.agentId }) {
            list[idx].workspaceState = detail.workspaceState
            list[idx].pendingOp = detail.pendingOp
            if let machineName = detail.machineName { list[idx].machineName = machineName }
            archivedAgents = .loaded(list)
        }
    }

    // MARK: Module C — App Access, Logs & Built-in Scopes

    func loadAppAccess(_ agentId: String, force: Bool = false) async {
        #if DEBUG
        if isSeeded { return }
        #endif
        guard let api else { return }
        if !force, appAccess[agentId]?.value != nil { return }
        if appAccess[agentId]?.value == nil { appAccess[agentId] = .loading }
        do {
            let rows = try await api.agentAppAccess(agentId: agentId)
            appAccess[agentId] = .loaded(rows)
        } catch {
            if appAccess[agentId]?.value == nil || AgentsStore.isForbidden(error) {
                appAccess[agentId] = Self.failureState(error)
            }
        }
    }

    func approveAppRequest(requestId: String, agentId: String) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        #if DEBUG
        if let debugApproveRequest {
            try await debugApproveRequest(requestId, agentId)
            return
        }
        #endif
        guard let api else { throw StoreError.notReady }
        try await api.approveIntegrationRequest(requestId: requestId, remember: true)
        await loadAppAccess(agentId, force: true)
    }

    func denyAppRequest(requestId: String, agentId: String) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        #if DEBUG
        if let debugDenyRequest {
            try await debugDenyRequest(requestId, agentId)
            return
        }
        #endif
        guard let api else { throw StoreError.notReady }
        try await api.denyIntegrationRequest(requestId: requestId)
        await loadAppAccess(agentId, force: true)
    }

    func verifyStepUp(_ answer: SecondFactorAnswer) async throws -> SecondFactorResult {
        #if DEBUG
        if let debugVerifyStepUp {
            return try await debugVerifyStepUp(answer)
        }
        #endif
        guard let api else { throw StoreError.notReady }
        return try await api.stepUpSecondFactor(answer)
    }

    func revokeAppGrant(grantId: String, agentId: String) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        #if DEBUG
        if let debugRevokeGrant {
            try await debugRevokeGrant(grantId, agentId)
            return
        }
        #endif
        guard let api else { throw StoreError.notReady }
        try await api.revokeIntegrationGrant(grantId: grantId)
    }

    func loadGrantableApps(_ agentId: String) async {
        #if DEBUG
        if isSeeded { return }
        #endif
        guard let api else { return }
        if grantableApps[agentId]?.value == nil { grantableApps[agentId] = .loading }
        do {
            let apps = try await api.agentGrantableApps(agentId: agentId)
            grantableApps[agentId] = .loaded(apps)
        } catch {
            grantableApps[agentId] = Self.failureState(error)
        }
    }

    func grantAppAccess(agentId: String, clientId: String, scopes: [String]) async throws -> AgentGrantCreateResponse {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        #if DEBUG
        if let debugGrantApp {
            return try await debugGrantApp(agentId, clientId, scopes)
        }
        #endif
        guard let api else { throw StoreError.notReady }
        let response = try await api.grantAgentApp(agentId: agentId, clientId: clientId, scopes: scopes)
        await loadAppAccess(agentId, force: true)
        return response
    }

    func loadAppEvents(_ agentId: String, clientId: String? = nil, reset: Bool = true) async {
        #if DEBUG
        if isSeeded {
            var state = appEvents[agentId] ?? AgentAppEventsState()
            state.selectedClientId = clientId
            appEvents[agentId] = state
            return
        }
        #endif
        guard let api else { return }
        let nextSeq = (appEventsRequestSeq[agentId] ?? 0) + 1
        appEventsRequestSeq[agentId] = nextSeq

        var state = appEvents[agentId] ?? AgentAppEventsState()
        let cursor: String?
        if reset {
            state.selectedClientId = clientId
            if state.events.isEmpty { state.phase = .loading }
            state.loadMoreFailed = false
            cursor = nil
        } else {
            guard !state.loadingMore, let existingCursor = state.nextCursor else { return }
            state.loadingMore = true
            state.loadMoreFailed = false
            cursor = existingCursor
        }
        appEvents[agentId] = state

        do {
            let page = try await api.agentAppEvents(
                agentId: agentId,
                clientId: state.selectedClientId,
                before: cursor,
                limit: 30
            )
            // Guard against out-of-order responses after switching app filter or refreshing.
            guard appEventsRequestSeq[agentId] == nextSeq else { return }
            var updated = appEvents[agentId] ?? state
            if reset {
                updated.events = page.events
            } else {
                let existingIds = Set(updated.events.map(\.id))
                updated.events.append(contentsOf: page.events.filter { !existingIds.contains($0.id) })
                updated.loadingMore = false
            }
            updated.nextCursor = page.nextCursor
            updated.phase = .loaded
            // Merge discovered apps into knownApps preserving insertion order.
            var seenClients = Set(updated.knownApps.map(\.clientId))
            for ev in page.events {
                if let cid = ev.appClientId, !cid.isEmpty, seenClients.insert(cid).inserted {
                    updated.knownApps.append(.init(clientId: cid, name: ev.appName.isEmpty ? cid : ev.appName))
                }
            }
            appEvents[agentId] = updated
        } catch {
            guard appEventsRequestSeq[agentId] == nextSeq else { return }
            var updated = appEvents[agentId] ?? state
            if reset {
                if AgentsStore.isForbidden(error) {
                    updated.phase = .forbidden
                } else {
                    updated.phase = .failed(offline: AgentsStore.isOffline(error))
                }
            } else {
                updated.loadingMore = false
                updated.loadMoreFailed = true
            }
            appEvents[agentId] = updated
        }
    }

    func loadAppEventDetail(agentId: String, eventId: String) async {
        #if DEBUG
        if isSeeded { return }
        #endif
        guard let api else { return }
        var state = appEvents[agentId] ?? AgentAppEventsState()
        if state.details[eventId] != nil || state.loadingDetails.contains(eventId) { return }
        state.loadingDetails.insert(eventId)
        state.detailErrors[eventId] = nil
        appEvents[agentId] = state
        do {
            let detail = try await api.agentAppEventDetail(agentId: agentId, eventId: eventId)
            var updated = appEvents[agentId] ?? state
            updated.loadingDetails.remove(eventId)
            updated.details[eventId] = detail
            appEvents[agentId] = updated
        } catch {
            var updated = appEvents[agentId] ?? state
            updated.loadingDetails.remove(eventId)
            updated.detailErrors[eventId] = L10n.t("ios_agent_app_logs_detail_failed", "Couldn’t load event details.")
            appEvents[agentId] = updated
        }
    }

    func loadBuiltinScopes(_ agentId: String, force: Bool = false) async {
        #if DEBUG
        if isSeeded { return }
        #endif
        guard let api else { return }
        if !force, builtinScopes[agentId]?.value != nil { return }
        if builtinScopes[agentId]?.value == nil { builtinScopes[agentId] = .loading }
        do {
            let state = try await api.agentScopes(id: agentId)
            builtinScopes[agentId] = .loaded(state)
        } catch {
            if builtinScopes[agentId]?.value == nil || AgentsStore.isForbidden(error) {
                builtinScopes[agentId] = Self.failureState(error)
            }
        }
    }

    func saveBuiltinScopes(_ agentId: String, scopes: [String]) async throws -> AgentBuiltinScopesState {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        #if DEBUG
        if let debugSaveScopes {
            let updated = try await debugSaveScopes(agentId, scopes)
            builtinScopes[agentId] = .loaded(updated)
            return updated
        }
        #endif
        guard let api else { throw StoreError.notReady }
        let updated = try await api.updateAgentScopes(id: agentId, scopes: scopes)
        builtinScopes[agentId] = .loaded(updated)
        return updated
    }

    func resetBuiltinScopes(_ agentId: String) async throws -> AgentBuiltinScopesState {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        #if DEBUG
        if let debugResetScopes {
            let updated = try await debugResetScopes(agentId)
            builtinScopes[agentId] = .loaded(updated)
            return updated
        }
        #endif
        guard let api else { throw StoreError.notReady }
        let updated = try await api.resetAgentScopes(id: agentId)
        builtinScopes[agentId] = .loaded(updated)
        return updated
    }

    // MARK: Module D — Skills, Workspace, Chats & Sub-agents

    func loadSkills(_ agentId: String, force: Bool = false) async {
        #if DEBUG
        if isSeeded { return }
        #endif
        guard let api else { return }
        if !force, skills[agentId]?.value != nil { return }
        if skills[agentId]?.value == nil { skills[agentId] = .loading }
        do {
            let result = try await api.agentSkills(id: agentId)
            skills[agentId] = .loaded(result)
        } catch {
            if let apiError = error as? APIError,
               let code = apiError.serverCode?.lowercased(),
               code == "machine_offline" || code == "computer_offline" {
                skills[agentId] = .loaded(AgentSkillsResponse(state: .machineOffline))
                return
            }
            if skills[agentId]?.value == nil || AgentsStore.isForbidden(error) {
                skills[agentId] = Self.failureState(error)
            }
        }
    }

    func loadWorkspaceDirectory(_ agentId: String, dirPath: String = "", force: Bool = false) async {
        #if DEBUG
        if isSeeded { return }
        #endif
        guard let api else { return }
        let key = dirPath
        if !force, workspaceDirs[agentId]?[key]?.value != nil { return }
        var map = workspaceDirs[agentId] ?? [:]
        if map[key]?.value == nil {
            map[key] = .loading
            workspaceDirs[agentId] = map
        }
        do {
            let nodes = try await api.agentWorkspaceFiles(id: agentId, dirPath: key.isEmpty ? nil : key)
            let sorted = Self.sortWorkspaceNodes(nodes)
            var next = workspaceDirs[agentId] ?? [:]
            next[key] = .loaded(sorted)
            workspaceDirs[agentId] = next
        } catch {
            var next = workspaceDirs[agentId] ?? [:]
            next[key] = .failed(AgentWorkspaceError.classify(error))
            workspaceDirs[agentId] = next
        }
    }

    func loadWorkspaceFile(_ agentId: String, path: String, force: Bool = false) async {
        #if DEBUG
        if isSeeded { return }
        #endif
        guard let api else { return }
        if !force, workspaceFiles[agentId]?[path]?.value != nil { return }
        var map = workspaceFiles[agentId] ?? [:]
        map[path] = .loading
        workspaceFiles[agentId] = map
        do {
            let file = try await api.agentWorkspaceReadFile(id: agentId, path: path)
            var next = workspaceFiles[agentId] ?? [:]
            next[path] = .loaded(file)
            workspaceFiles[agentId] = next
        } catch {
            var next = workspaceFiles[agentId] ?? [:]
            next[path] = .failed(AgentWorkspaceError.classify(error))
            workspaceFiles[agentId] = next
        }
    }

    nonisolated static func sortWorkspaceNodes(_ nodes: [AgentWorkspaceNode]) -> [AgentWorkspaceNode] {
        nodes.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            if lhs.isMemoryFile != rhs.isMemoryFile { return lhs.isMemoryFile }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    func loadChats(_ agentId: String, force: Bool = false) async {
        #if DEBUG
        if isSeeded { return }
        #endif
        guard let api else { return }
        async let channelsLoad: Void = loadJoinedChannels(agentId, force: force, api: api)
        async let dmsLoad: Void = loadPeerDMs(agentId, force: force, api: api)
        _ = await (channelsLoad, dmsLoad)
    }

    private func loadJoinedChannels(_ agentId: String, force: Bool, api: RaftAPI) async {
        if !force, joinedChannels[agentId]?.value != nil { return }
        if joinedChannels[agentId]?.value == nil { joinedChannels[agentId] = .loading }
        do {
            let list = try await api.agentChannels(id: agentId)
            joinedChannels[agentId] = .loaded(list)
        } catch {
            if joinedChannels[agentId]?.value == nil || AgentsStore.isForbidden(error) {
                joinedChannels[agentId] = Self.failureState(error)
            }
        }
    }

    private func loadPeerDMs(_ agentId: String, force: Bool, api: RaftAPI) async {
        if !force, peerDMs[agentId]?.value != nil { return }
        if peerDMs[agentId]?.value == nil { peerDMs[agentId] = .loading }
        do {
            let list = try await api.agentPeerDMs(id: agentId)
            peerDMs[agentId] = .loaded(Array(list.prefix(8)))
        } catch {
            if peerDMs[agentId]?.value == nil || AgentsStore.isForbidden(error) {
                peerDMs[agentId] = Self.failureState(error)
            }
        }
    }

    func subagentStopKey(agentId: String, taskId: String) -> String {
        "\(agentId)|\(taskId)"
    }

    func isStoppingSubagent(agentId: String, taskId: String) -> Bool {
        stoppingSubagents.contains(subagentStopKey(agentId: agentId, taskId: taskId))
    }

    func interruptSubagent(agentId: String, taskId: String) async throws -> AgentSubagentInterruptOutcome {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        let trimmedTaskId = taskId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AgentSubagentLineageBuilder.isValidTaskId(trimmedTaskId) else {
            throw AgentSubagentInterruptError.invalidTaskId
        }
        let key = subagentStopKey(agentId: agentId, taskId: trimmedTaskId)
        guard stoppingSubagents.insert(key).inserted else { throw AgentControlError.inFlight }
        defer { stoppingSubagents.remove(key) }
        #if DEBUG
        if let debugInterruptSubagent {
            return try await debugInterruptSubagent(agentId, trimmedTaskId)
        }
        #endif
        guard let api else { throw StoreError.notReady }
        let outcome = try await api.interruptSubagent(agentId: agentId, taskId: trimmedTaskId)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            await self?.agentsStore?.loadLog(agentId)
        }
        return outcome
    }

    // MARK: Realtime Events

    func handle(name: String, payload: JSONValue) {
        #if DEBUG
        if isSeeded { return }
        #endif
        switch name {
        case SocketEventName.agentArchiveUpdated, "agent:archive_updated":
            let agentId = payload["agentId"]?.stringValue
            scheduleArchivedRefresh(agentId: agentId)
        case SocketEventName.agentDeleted:
            let agentId = payload["agentId"]?.stringValue
            scheduleArchivedRefresh(agentId: agentId)
        case SocketEventName.agentUpdated:
            if let id = payload["agentId"]?.stringValue {
                runtimeForms[id] = nil
            }
        case SocketEventName.machineStatus:
            // If an archived agent was waiting for its computer to come online, refresh archive state.
            if archivedAgents.value != nil {
                scheduleArchivedRefresh(agentId: nil)
            }
        default:
            break
        }
    }

    private func scheduleArchivedRefresh(agentId: String?) {
        archivedRefreshTask?.cancel()
        archivedRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            if self.archivedAgents != .idle {
                await self.loadArchivedAgents(force: true)
            }
            if let agentId, self.archiveDetails[agentId] != nil {
                await self.loadArchiveDetail(agentId, force: true)
            }
        }
    }

    private static func failureState<T: Sendable & Equatable>(_ error: Error) -> AgentSectionState<T> {
        AgentsStore.isForbidden(error) ? .forbidden : .failed(offline: AgentsStore.isOffline(error))
    }

    // MARK: DEBUG Fixtures

    #if DEBUG
    func debugSeed(
        runtimeForms forms: [String: AgentEditRuntimeForm] = [:],
        optionSources sources: [String: [String: RuntimeFormOptionSource]] = [:],
        archivedAgents archived: [ArchivedAgentSummary] = [],
        archiveDetails details: [String: AgentArchiveDetail] = [:],
        appAccess access: [String: [AgentAppAccessRow]] = [:],
        grantableApps grantable: [String: [AgentGrantableApp]] = [:],
        appEvents events: [String: AgentAppEventsState] = [:],
        builtinScopes scopes: [String: AgentBuiltinScopesState] = [:],
        skills skillMap: [String: AgentSkillsResponse] = [:],
        workspaceDirs dirs: [String: [String: [AgentWorkspaceNode]]] = [:],
        workspaceFiles files: [String: [String: AgentWorkspaceFileContent]] = [:],
        joinedChannels channels: [String: [AgentJoinedChannel]] = [:],
        peerDMs dms: [String: [AgentPeerDM]] = [:]
    ) {
        isSeeded = true
        for (id, form) in forms { runtimeForms[id] = .loaded(form) }
        optionSources = sources
        archivedAgents = .loaded(archived)
        for (id, detail) in details { archiveDetails[id] = .loaded(detail) }
        for (id, rows) in access { appAccess[id] = .loaded(rows) }
        for (id, list) in grantable { grantableApps[id] = .loaded(list) }
        appEvents = events
        for (id, state) in scopes { builtinScopes[id] = .loaded(state) }
        for (id, resp) in skillMap { skills[id] = .loaded(resp) }
        for (id, dirMap) in dirs {
            var seeded: [String: AgentWorkspaceState<[AgentWorkspaceNode]>] = [:]
            for (path, nodes) in dirMap { seeded[path] = .loaded(Self.sortWorkspaceNodes(nodes)) }
            workspaceDirs[id] = seeded
        }
        for (id, fileMap) in files {
            var seeded: [String: AgentWorkspaceState<AgentWorkspaceFileContent>] = [:]
            for (path, content) in fileMap { seeded[path] = .loaded(content) }
            workspaceFiles[id] = seeded
        }
        for (id, chs) in channels { joinedChannels[id] = .loaded(chs) }
        for (id, dmList) in dms { peerDMs[id] = .loaded(dmList) }
    }

    func debugSetAppAccess(_ rows: [AgentAppAccessRow], for agentId: String) {
        appAccess[agentId] = .loaded(rows)
    }

    func debugSetArchivedAgents(_ list: [ArchivedAgentSummary]) {
        archivedAgents = .loaded(list)
    }

    func debugSetArchiveDetail(_ detail: AgentArchiveDetail, for agentId: String) {
        applyArchiveDetailUpdate(detail)
    }
    #endif
}
