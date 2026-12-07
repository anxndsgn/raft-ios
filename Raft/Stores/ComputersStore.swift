import Foundation
import Observation

/// Grouping of computers on the Computers page (§22.2.2).
enum ComputerGroupKind: String, Hashable, CaseIterable, Sendable, Identifiable {
    case attention
    case online
    case offline

    var id: String { rawValue }
}

struct ComputerGroup: Identifiable, Equatable, Sendable {
    let kind: ComputerGroupKind
    let machines: [ComputerMachine]

    var id: ComputerGroupKind { kind }
}

/// Ephemeral toast/announcement event emitted by `ComputersStore` for UI consumption.
struct ComputerFeedbackEvent: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case restarted(name: String)
        case updated(version: String)
        case error(String)
    }

    let id = UUID()
    let machineId: String
    let kind: Kind
}

/// The Computers page and detail store (§22).
@MainActor
@Observable
final class ComputersStore {
    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(offline: Bool)
    }

    private(set) var phase: Phase = .idle
    private(set) var machines: [String: ComputerMachine] = [:]
    private(set) var latestComputerVersion: String?
    private(set) var lastLoadedAt: Date?
    /// A refresh after the first load failed (the list stays; the banner says so).
    private(set) var refreshFailed = false

    /// Detail-level runtime auth & usage (populated only when viewer can control and machine is online).
    private(set) var runtimeAuth: [String: ComputerRuntimeAuthResponse] = [:]
    private(set) var runtimeUsage: [String: [String: ComputerRuntimeUsageResponse]] = [:]

    /// Active restart operations (machineId → start time).
    private(set) var restarting: [String: Date] = [:]
    /// Machine had a restart that timed out after 2 minutes (§22.5.2).
    private(set) var restartTimedOut: Set<String> = []
    /// Machine is submitting an upgrade POST (before `upgradeRequest` arrives).
    private(set) var upgradeSubmitting: [String: String] = [:]
    /// Machine went offline at least once during its current pending upgrade (step 3: Reconnect).
    private(set) var sawOfflineDuringUpgrade: Set<String> = []
    /// Refusals returned by `POST /computer/upgrade`, cleared when machine state changes.
    private(set) var upgradeRefusals: [String: ComputerUpgradeRefusal] = [:]
    /// Brief 3-second success state after an upgrade finishes (§22.5.1).
    private(set) var recentlyUpdated: [String: String] = [:]

    /// Per-machine, per-runtime-id active runtime upgrade indicator.
    private(set) var runtimeUpgrading: [String: Set<String>] = [:]
    /// Per-machine, per-runtime-id result shown inline until leaving detail (§22.5.3).
    private(set) var runtimeUpgradeResults: [String: [String: ComputerRuntimeUpgradeResult]] = [:]

    /// Latest feedback event for toasts / VoiceOver announcements.
    private(set) var lastFeedback: ComputerFeedbackEvent?

    /// The caller's role on the server (`owner` / `admin` / `member` / `guest`).
    var serverRole: String?

    @ObservationIgnored let serverId: String
    @ObservationIgnored let currentUserId: String
    @ObservationIgnored private let api: RaftAPI?
    @ObservationIgnored private let preferences: AppPreferences
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var restartTimeoutTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var recentlyUpdatedTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var now: () -> Date = { Date() }
    @ObservationIgnored var staleAfter: TimeInterval = 30
    @ObservationIgnored var restartTimeoutSeconds: TimeInterval = 120

    init(api: RaftAPI?, serverId: String, currentUserId: String, preferences: AppPreferences) {
        self.api = api
        self.serverId = serverId
        self.currentUserId = currentUserId
        self.preferences = preferences
    }

    // MARK: Permissions & Derived State

    var canViewMachines: Bool {
        ComputerPermissions.canViewMachines(serverRole: serverRole)
    }

    func canControl(_ machine: ComputerMachine) -> Bool {
        ComputerPermissions.canControl(machine: machine, serverRole: serverRole)
    }

    func canAct(_ machine: ComputerMachine) -> Bool {
        ComputerPermissions.canAct(machine: machine, serverRole: serverRole)
    }

    func machine(_ id: String) -> ComputerMachine? {
        machines[id]
    }

    var isEmpty: Bool {
        machines.isEmpty
    }

    func needsAttention(_ machine: ComputerMachine) -> Bool {
        ComputerAttentionResolver.needsAttention(machine: machine, canControl: canControl(machine))
    }

    func attentionSummary(for machine: ComputerMachine, at date: Date = .now) -> ComputerAttentionSummary? {
        ComputerAttentionResolver.resolve(machine: machine, canControl: canControl(machine), now: date)
    }

    func updateEligibility(for machine: ComputerMachine) -> ComputerUpdateEligibility {
        ComputerUpdateEligibility.evaluate(
            machine: machine,
            latestComputerVersion: latestComputerVersion,
            refusal: upgradeRefusals[machine.id],
            submittingVersion: upgradeSubmitting[machine.id]
        )
    }

    func isUpdating(_ machine: ComputerMachine) -> Bool {
        if let req = machine.upgradeRequest, req.isPending { return true }
        return upgradeSubmitting[machine.id] != nil
    }

    func isRestarting(_ machine: ComputerMachine) -> Bool {
        restarting[machine.id] != nil
    }

    func isBusy(_ machine: ComputerMachine) -> Bool {
        isUpdating(machine) || isRestarting(machine)
    }

    func upgradeStep(for machine: ComputerMachine) -> ComputerUpgradeStep? {
        guard let req = machine.upgradeRequest, req.isPending else {
            if upgradeSubmitting[machine.id] != nil {
                return .install
            }
            return nil
        }
        return ComputerUpgradeStep.derive(
            request: req,
            isOnline: machine.isOnline,
            sawOffline: sawOfflineDuringUpgrade.contains(machine.id)
        )
    }

    /// Count of online computers that the current user can control and that need attention (§22.1.1).
    var actionableAttentionCount: Int {
        machines.values.filter { $0.isOnline && canControl($0) && needsAttention($0) }.count
    }

    /// Three fixed groups: Needs attention → Online → Offline (empty groups omitted, §22.2.2).
    var groups: [ComputerGroup] {
        var attention: [ComputerMachine] = []
        var online: [ComputerMachine] = []
        var offline: [ComputerMachine] = []

        for machine in machines.values {
            if !machine.isOnline {
                offline.append(machine)
            } else if needsAttention(machine) {
                attention.append(machine)
            } else {
                online.append(machine)
            }
        }

        let byName: (ComputerMachine, ComputerMachine) -> Bool = {
            $0.visibleName.localizedCaseInsensitiveCompare($1.visibleName) == .orderedAscending
        }
        attention.sort(by: byName)
        online.sort(by: byName)
        offline.sort(by: byName)

        var result: [ComputerGroup] = []
        if !attention.isEmpty { result.append(ComputerGroup(kind: .attention, machines: attention)) }
        if !online.isEmpty { result.append(ComputerGroup(kind: .online, machines: online)) }
        if !offline.isEmpty { result.append(ComputerGroup(kind: .offline, machines: offline)) }
        return result
    }

    // MARK: Loading

    func refreshIfStale() async {
        guard canViewMachines else { return }
        if phase == .idle || phase == .failed(offline: false) || phase == .failed(offline: true) {
            await load()
            return
        }
        if let lastLoadedAt, now().timeIntervalSince(lastLoadedAt) < staleAfter { return }
        await load()
    }

    func load() async {
        guard canViewMachines, let api else { return }
        let hadLoaded = phase == .loaded
        if !hadLoaded { phase = .loading }
        do {
            let response = try await api.computers(serverId: serverId)
            applyLoaded(response)
        } catch {
            if hadLoaded {
                refreshFailed = true
            } else {
                phase = .failed(offline: Self.isOffline(error))
            }
        }
    }

    func applyLoaded(_ response: ComputersListResponse) {
        let previous = machines
        var next: [String: ComputerMachine] = [:]
        for machine in response.machines {
            next[machine.id] = machine
            // Detect upgrade completion between refreshes.
            if let prev = previous[machine.id],
               prev.upgradeRequest?.isPending == true,
               let req = machine.upgradeRequest, req.isSucceeded {
                noteUpgradeSucceeded(machineId: machine.id, version: req.targetVersion)
            }
            if machine.upgradeRequest?.isPending != true {
                upgradeSubmitting[machine.id] = nil
                sawOfflineDuringUpgrade.remove(machine.id)
            } else if !machine.isOnline {
                sawOfflineDuringUpgrade.insert(machine.id)
            }
            if restarting[machine.id] != nil, machine.isOnline, previous[machine.id]?.isOnline == false {
                noteRestartCompleted(machine: machine)
            }
        }
        machines = next
        if let latest = response.latestComputerVersion {
            latestComputerVersion = latest
        }
        lastLoadedAt = now()
        refreshFailed = false
        phase = .loaded
    }

    /// Loads runtime auth & usage for a single computer when the viewer has control permissions and it is online.
    /// Regular members never call these endpoints (§22.3.5, api-check #7).
    func loadDetail(machineId: String) async {
        if phase != .loaded { await load() }
        guard let api, let machine = machines[machineId], machine.isOnline, canControl(machine) else { return }

        async let authResult: ComputerRuntimeAuthResponse? = try? api.runtimeAuth(serverId: serverId, machineId: machineId)

        // Load usage concurrently with runtimeAuth for providers present on this computer.
        let providers = Set(machine.runtimes.compactMap(ComputerRuntimeInfo.usageProvider))
        let usageMap: [String: ComputerRuntimeUsageResponse]
        if providers.isEmpty {
            usageMap = [:]
        } else {
            usageMap = await withTaskGroup(of: (String, ComputerRuntimeUsageResponse?).self) { group in
                for provider in providers {
                    group.addTask { [api, serverId] in
                        let resp = try? await api.runtimeAccountUsage(serverId: serverId, machineId: machineId, provider: provider)
                        return (provider, resp)
                    }
                }
                var collected = runtimeUsage[machineId] ?? [:]
                for await (provider, resp) in group {
                    if let resp { collected[provider] = resp }
                }
                return collected
            }
        }
        if let auth = await authResult {
            runtimeAuth[machineId] = auth
        }
        if !providers.isEmpty {
            runtimeUsage[machineId] = usageMap
        }
    }

    func clearRuntimeUpgradeResults(machineId: String) {
        runtimeUpgradeResults[machineId] = nil
    }

    // MARK: Realtime Events

    @discardableResult
    func handle(name: String, payload: JSONValue) -> Bool {
        switch name {
        case SocketEventName.machineStatus:
            guard let machineId = payload["machineId"]?.stringValue, !machineId.isEmpty,
                  let status = payload["status"]?.stringValue, !status.isEmpty else { return true }
            let incomingVersion = payload["statusVersion"]?.int64Value.map(Int.init)
            applyStatus(machineId: machineId, status: status, statusVersion: incomingVersion)
            return true

        case SocketEventName.machineUpdated, SocketEventName.machineCapabilities:
            scheduleRefresh()
            return true

        case SocketEventName.machineUpgradeRequest:
            guard let machineId = payload["machineId"]?.stringValue, !machineId.isEmpty else { return true }
            if let reqJSON = payload["upgradeRequest"],
               let req = try? reqJSON.decode(ComputerUpgradeRequest.self) {
                applyUpgradeRequest(machineId: machineId, request: req)
            } else {
                scheduleRefresh()
            }
            return true

        case SocketEventName.computerRestartDone:
            guard let machineId = payload["machineId"]?.stringValue, !machineId.isEmpty else { return true }
            let ok = payload["ok"]?.boolValue ?? true
            let errorText = payload["error"]?.stringValue
            applyRestartDone(machineId: machineId, ok: ok, error: errorText)
            return true

        case SocketEventName.machineRuntimeAuthUpdated:
            if let machineId = payload["machineId"]?.stringValue, runtimeAuth[machineId] != nil {
                Task { await loadDetail(machineId: machineId) }
            }
            return true

        default:
            return false
        }
    }

    /// In-place status patch; drops events older than `statusVersion` (api-check #11).
    func applyStatus(machineId: String, status: String, statusVersion: Int?) {
        guard var machine = machines[machineId] else {
            scheduleRefresh()
            return
        }
        if let incoming = statusVersion, incoming <= machine.statusVersion {
            return
        }
        let wasOnline = machine.isOnline
        machine.status = status
        if let statusVersion { machine.statusVersion = statusVersion }
        if !machine.isOnline {
            machine.diskStatus = nil
            machine.memoryStatus = nil
            if machine.upgradeRequest?.isPending == true {
                sawOfflineDuringUpgrade.insert(machineId)
            }
        }
        machines[machineId] = machine

        if !wasOnline && machine.isOnline {
            if restarting[machineId] != nil {
                noteRestartCompleted(machine: machine)
            }
            // Refresh to pick up fresh disk/memory/versions once back online.
            scheduleRefresh()
        }
    }

    func applyUpgradeRequest(machineId: String, request: ComputerUpgradeRequest) {
        guard var machine = machines[machineId] else {
            scheduleRefresh()
            return
        }
        let wasPending = machine.upgradeRequest?.isPending == true || upgradeSubmitting[machineId] != nil
        machine.upgradeRequest = request
        machines[machineId] = machine
        upgradeSubmitting[machineId] = nil

        if request.isPending {
            if !machine.isOnline { sawOfflineDuringUpgrade.insert(machineId) }
        } else {
            sawOfflineDuringUpgrade.remove(machineId)
            if wasPending && request.isSucceeded {
                noteUpgradeSucceeded(machineId: machineId, version: request.targetVersion)
                scheduleRefresh()
            } else if request.isFailed {
                scheduleRefresh()
            }
        }
    }

    func applyRestartDone(machineId: String, ok: Bool, error: String?) {
        restartTimeoutTasks[machineId]?.cancel()
        restartTimeoutTasks[machineId] = nil
        restarting[machineId] = nil
        if ok {
            restartTimedOut.remove(machineId)
            let name = machines[machineId]?.visibleName ?? machineId
            lastFeedback = ComputerFeedbackEvent(machineId: machineId, kind: .restarted(name: name))
            scheduleRefresh()
        } else {
            restartTimedOut.insert(machineId)
            if let error, !error.isEmpty {
                lastFeedback = ComputerFeedbackEvent(machineId: machineId, kind: .error(error))
            }
        }
    }

    private func noteRestartCompleted(machine: ComputerMachine) {
        restartTimeoutTasks[machine.id]?.cancel()
        restartTimeoutTasks[machine.id] = nil
        restarting[machine.id] = nil
        restartTimedOut.remove(machine.id)
        lastFeedback = ComputerFeedbackEvent(machineId: machine.id, kind: .restarted(name: machine.visibleName))
    }

    private func noteUpgradeSucceeded(machineId: String, version: String) {
        recentlyUpdated[machineId] = version
        lastFeedback = ComputerFeedbackEvent(machineId: machineId, kind: .updated(version: version))
        recentlyUpdatedTasks[machineId]?.cancel()
        recentlyUpdatedTasks[machineId] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.recentlyUpdated[machineId] = nil
        }
    }

    /// 500ms debounced refetch of `GET /machines` (§22.2.6, api-check #11).
    func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            await self?.load()
        }
    }

    // MARK: Actions (§22.5)

    func restart(machineId: String) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        guard let api else { throw StoreError.notReady }
        restartTimedOut.remove(machineId)
        restarting[machineId] = now()
        do {
            _ = try await api.restartComputer(serverId: serverId, machineId: machineId)
            startRestartTimeout(machineId: machineId)
        } catch {
            restarting[machineId] = nil
            scheduleRefresh()
            throw error
        }
    }

    private func startRestartTimeout(machineId: String) {
        restartTimeoutTasks[machineId]?.cancel()
        let timeout = restartTimeoutSeconds
        restartTimeoutTasks[machineId] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled, let self, self.restarting[machineId] != nil else { return }
            self.restarting[machineId] = nil
            self.restartTimedOut.insert(machineId)
        }
    }

    func upgrade(machineId: String, targetVersion: String) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        guard let api else { throw StoreError.notReady }
        upgradeSubmitting[machineId] = targetVersion
        upgradeRefusals[machineId] = nil
        do {
            let response = try await api.upgradeComputer(serverId: serverId, machineId: machineId, targetVersion: targetVersion)
            if let req = response.upgradeRequest, var machine = machines[machineId] {
                machine.upgradeRequest = req
                machines[machineId] = machine
            }
            upgradeSubmitting[machineId] = nil
            scheduleRefresh()
        } catch {
            upgradeSubmitting[machineId] = nil
            if let apiError = error as? APIError {
                let refusal = ComputerUpgradeRefusal.from(serverCode: apiError.serverCode)
                if refusal != .unknown {
                    upgradeRefusals[machineId] = refusal
                }
            }
            scheduleRefresh()
            throw error
        }
    }

    func upgradeRuntime(machineId: String, runtime: String) async throws -> ComputerRuntimeUpgradeResult {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        guard let api else { throw StoreError.notReady }
        var set = runtimeUpgrading[machineId] ?? []
        set.insert(runtime)
        runtimeUpgrading[machineId] = set
        defer {
            var updated = runtimeUpgrading[machineId] ?? []
            updated.remove(runtime)
            runtimeUpgrading[machineId] = updated
        }
        let result = try await api.upgradeRuntime(serverId: serverId, machineId: machineId, runtime: runtime)
        var results = runtimeUpgradeResults[machineId] ?? [:]
        results[runtime] = result
        runtimeUpgradeResults[machineId] = results
        scheduleRefresh()
        Task { [weak self] in await self?.loadDetail(machineId: machineId) }
        return result
    }

    // MARK: Error formatting (§22.5.4, Camo final copy)

    static func actionErrorToast(error: Error, action: String, machineName: String, ownerName: String?) -> String {
        if let storeError = error as? StoreError, storeError == .readOnly {
            return L10n.t("ios_readonly_refusal", "Read-only mode is on")
        }
        guard let apiError = error as? APIError else {
            return L10n.t("ios_computer_err_network", "Couldn’t reach Raft. Try again.")
        }
        let code = apiError.serverCode
        switch code {
        case "computer_offline":
            if action == "update" {
                return L10n.f("ios_computer_err_offline_update", "Couldn’t update %1$@. It went offline.", machineName)
            }
            return L10n.f("ios_computer_err_offline_restart", "Couldn’t restart %1$@. It went offline.", machineName)
        case "not_a_computer":
            return L10n.t("ios_computer_err_not_a_computer", "This computer is too old to restart or update from here.")
        case "insufficient_role", "forbidden":
            if let ownerName, !ownerName.isEmpty {
                return L10n.f("ios_computer_err_forbidden_owner", "Only admins and %1$@ can do this.", ownerName)
            }
            return L10n.t("ios_computer_err_forbidden_admins", "Only admins can do this.")
        case "computer_upgrade_required":
            return L10n.t("ios_computer_err_upgrade_required", "Update Raft Computer first.")
        case "rate_limited":
            return L10n.t("ios_computer_err_rate_limited", "Too many requests. Try again in a minute.")
        case "computer_timeout":
            return L10n.f("ios_computer_err_timeout", "%1$@ didn’t answer. It may still finish; check back in a minute.", machineName)
        default:
            if case .transport = apiError {
                return L10n.t("ios_computer_err_network", "Couldn’t reach Raft. Try again.")
            }
            if apiError.status == 429 {
                return L10n.t("ios_computer_err_rate_limited", "Too many requests. Try again in a minute.")
            }
            if apiError.status == 403 {
                if let ownerName, !ownerName.isEmpty {
                    return L10n.f("ios_computer_err_forbidden_owner", "Only admins and %1$@ can do this.", ownerName)
                }
                return L10n.t("ios_computer_err_forbidden_admins", "Only admins can do this.")
            }
            return L10n.t("ios_computer_err_network", "Couldn’t reach Raft. Try again.")
        }
    }

    private static func isOffline(_ error: Error) -> Bool {
        if case APIError.transport = error { return true }
        return false
    }
}
