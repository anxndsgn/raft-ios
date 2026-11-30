import Foundation
import Observation
import UIKit

/// Editable key/value row for `type: "object", additionalProperties: { type: "string" }` fields (e.g. `envVars`).
struct EnvVarDraftRow: Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var key: String
    var value: String
}

/// Where a new Agent will run (§23.4, §23.6.1).
enum CreateAgentTarget: Hashable, Sendable {
    case computer(machineId: String)
    case cloud
    case none

    var machineId: String? {
        if case .computer(let id) = self { return id }
        return nil
    }

    var isCloud: Bool {
        if case .cloud = self { return true }
        return false
    }
}

/// Outcome of a `CreateAgentStore.submit()` attempt.
enum CreateAgentSubmitOutcome: Sendable {
    case created(AgentProfile, bufferedDMChannelIds: [String])
    case validationFailed(firstMessage: String)
    case formStale
    case failed(message: String)
}

/// Drives the Create Agent sheet (§23): machine & cloud selection, Runtime Form v2/v3
/// loading/cascading/validation, rescan, error mapping, and submission.
@MainActor
@Observable
final class CreateAgentStore {
    // MARK: Identity (§23.3)
    var name: String = "" {
        didSet {
            if name != oldValue { nameError = nil }
        }
    }
    var descriptionText: String = "" {
        didSet {
            if descriptionText != oldValue { descriptionError = nil }
        }
    }
    var avatarKey: String

    // MARK: Target & Catalogs (§23.4, §23.6)
    private(set) var target: CreateAgentTarget = .none
    private(set) var cloudAvailable = false
    private(set) var hostedModels: HostedRuntimeModelsView?
    var selectedHostedModel: String?

    private(set) var runtimeCatalog: RuntimeSelectionCatalog?
    private(set) var selectedRuntimeId: String?
    private(set) var rescanning = false

    // MARK: Runtime Form v2 / v3 (§23.4, §23.5, §23.7)
    private(set) var formDefinition: RuntimeFormDefinition?
    private(set) var optionSources: [String: RuntimeFormOptionSource] = [:]
    private(set) var formValues: [String: JSONValue] = [:]
    /// Per-field editable rows for `stringMap` fields (e.g. `envVars`).
    var mapRows: [String: [EnvVarDraftRow]] = [:]

    // MARK: Loading & Submission
    private(set) var isInitialLoading = true
    private(set) var isLoadingRuntimeOptions = false
    private(set) var isLoadingForm = false
    private(set) var isSubmitting = false

    // MARK: Errors & Capacity (§23.3.1, §23.8)
    private(set) var nameError: String?
    private(set) var descriptionError: String?
    private(set) var fieldErrors: [String: String] = [:]
    private(set) var capacityLimit: ServerCapacityLimit?
    var advancedExpanded = false
    var scrollToFieldId: String?

    @ObservationIgnored private let api: RaftAPI
    @ObservationIgnored private let agentsStore: AgentsStore
    @ObservationIgnored private let workspace: Workspace
    @ObservationIgnored private let preferences: AppPreferences
    @ObservationIgnored private let createPrefs: CreateAgentPreferences
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var formGeneration = 0

    init(
        workspace: Workspace,
        createPrefs: CreateAgentPreferences = CreateAgentPreferences()
    ) {
        self.workspace = workspace
        self.api = workspace.api
        self.agentsStore = workspace.agents
        self.preferences = workspace.preferences
        self.createPrefs = createPrefs
        self.avatarKey = AgentIdentityGenerator.randomAvatarKey()
    }

    // MARK: Derived machine lists

    var allMachines: [AgentMachine] {
        Array(agentsStore.machines.values)
    }

    var onlineMachines: [AgentMachine] {
        Self.sortMachines(allMachines.filter(\.isOnline), currentUserId: workspace.currentUserId)
    }

    var offlineMachines: [AgentMachine] {
        Self.sortMachines(allMachines.filter { !$0.isOnline }, currentUserId: workspace.currentUserId)
    }

    var selectedMachine: AgentMachine? {
        guard let id = target.machineId else { return nil }
        return agentsStore.machines[id]
    }

    var selectedRuntimeOption: RuntimeSelectionOption? {
        guard let id = selectedRuntimeId else { return nil }
        return runtimeCatalog?.options.first { $0.runtimeId == id }
    }

    var installedRuntimes: [RuntimeSelectionOption] {
        (runtimeCatalog?.options ?? []).filter(\.canSelectInThisContext)
    }

    var notInstalledRuntimes: [RuntimeSelectionOption] {
        (runtimeCatalog?.options ?? []).filter { !$0.canSelectInThisContext }
    }

    var hasNoOnlineComputersBanner: Bool {
        !isInitialLoading && onlineMachines.isEmpty && !target.isCloud
    }

    var isFormSupported: Bool {
        guard let def = formDefinition else { return true }
        return RuntimeFormEngine.isSupported(definition: def, values: formValues)
    }

    /// Visible basic (non-advanced) field keys in schema order.
    var basicFieldKeys: [String] {
        guard let def = formDefinition else { return [] }
        return RuntimeFormEngine.orderedFieldKeys(definition: def).filter { key in
            RuntimeFormEngine.isVisible(fieldKey: key, definition: def, values: formValues)
                && !RuntimeFormEngine.isAdvanced(fieldKey: key, definition: def, values: formValues)
                && RuntimeFormEngine.fieldKind(for: key, definition: def) != .unknown
        }
    }

    /// Visible advanced field keys in schema order.
    var advancedFieldKeys: [String] {
        guard let def = formDefinition else { return [] }
        return RuntimeFormEngine.orderedFieldKeys(definition: def).filter { key in
            RuntimeFormEngine.isVisible(fieldKey: key, definition: def, values: formValues)
                && RuntimeFormEngine.isAdvanced(fieldKey: key, definition: def, values: formValues)
                && RuntimeFormEngine.fieldKind(for: key, definition: def) != .unknown
        }
    }

    var showsAdvancedSection: Bool {
        !target.isCloud && !isInitialLoading && !isLoadingForm && !advancedFieldKeys.isEmpty
    }

    var isDescriptionTooLong: Bool {
        AgentNameValidator.isDescriptionTooLong(descriptionText)
    }

    var canCreate: Bool {
        guard !isSubmitting, !isInitialLoading, !isLoadingRuntimeOptions, !isLoadingForm else { return false }
        guard capacityLimit == nil else { return false }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard !isDescriptionTooLong else { return false }

        switch target {
        case .none:
            return false
        case .cloud:
            return cloudAvailable
        case .computer:
            guard let machine = selectedMachine, machine.isOnline else { return false }
            guard let opt = selectedRuntimeOption, opt.canSelectInThisContext else { return false }
            guard let def = formDefinition, isFormSupported else { return false }
            return !RuntimeFormEngine.hasMissingRequiredOrUnavailable(
                definition: def,
                optionSources: optionSources,
                values: formValues
            )
        }
    }

    func agentCount(for machineId: String) -> Int {
        agentsStore.agents.values.filter { !$0.isDeleted && ($0.machineId == machineId || $0.computerId == machineId) }.count
    }

    // MARK: Actions

    func shuffleAvatar() {
        avatarKey = AgentIdentityGenerator.randomAvatarKey(excluding: avatarKey)
    }

    func generateRandomName() {
        name = AgentIdentityGenerator.randomName()
        nameError = nil
    }

    func load() async {
        isInitialLoading = true
        loadGeneration += 1
        let gen = loadGeneration

        async let machinesRefresh: Void = agentsStore.refreshMachines()
        async let providerStatus: AgentRuntimeProviderStatus? = try? await api.agentRuntimeProvider(kind: "antiproton")

        _ = await machinesRefresh
        let provider = await providerStatus
        guard gen == loadGeneration else { return }

        cloudAvailable = provider?.available == true
        let initialTarget = Self.chooseInitialTarget(
            onlineMachines: onlineMachines,
            currentUserId: workspace.currentUserId,
            rememberedMachineId: createPrefs.lastMachineId(serverId: workspace.serverId, accountId: workspace.accountId),
            cloudAvailable: cloudAvailable
        )
        target = initialTarget
        isInitialLoading = false

        switch initialTarget {
        case .computer(let machineId):
            await loadRuntimeOptions(for: machineId, generation: gen)
        case .cloud:
            await loadHostedModels(generation: gen)
        case .none:
            break
        }
    }

    func selectTarget(_ next: CreateAgentTarget) {
        guard next != target else { return }
        target = next
        fieldErrors = [:]
        formDefinition = nil
        optionSources = [:]
        formValues = [:]
        mapRows = [:]
        runtimeCatalog = nil
        selectedRuntimeId = nil
        advancedExpanded = false

        loadGeneration += 1
        let gen = loadGeneration
        Task {
            switch next {
            case .computer(let machineId):
                await loadRuntimeOptions(for: machineId, generation: gen)
            case .cloud:
                await loadHostedModels(generation: gen)
            case .none:
                break
            }
        }
    }

    func selectRuntime(_ runtimeId: String) {
        guard runtimeId != selectedRuntimeId else { return }
        selectedRuntimeId = runtimeId
        fieldErrors = [:]
        formDefinition = nil
        optionSources = [:]
        formValues = [:]
        mapRows = [:]
        advancedExpanded = false

        guard let machineId = target.machineId else { return }
        formGeneration += 1
        let gen = formGeneration
        Task {
            await loadForm(machineId: machineId, runtimeId: runtimeId, generation: gen)
        }
    }

    func rescanRuntimes() async {
        guard let machineId = target.machineId, !rescanning else { return }
        rescanning = true
        defer { rescanning = false }
        let startRev = agentsStore.capabilitiesRevision[machineId] ?? 0
        do {
            try await api.rescanRuntimes(serverId: workspace.serverId, machineId: machineId)
        } catch {
            return
        }
        // Wait briefly for `machine:capabilities` socket event, up to 5s.
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if (agentsStore.capabilitiesRevision[machineId] ?? 0) > startRev {
                break
            }
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { return }
        }
        loadGeneration += 1
        await loadRuntimeOptions(for: machineId, generation: loadGeneration)
    }

    func retryOptionSource(_ sourceId: String) async {
        guard let machineId = target.machineId,
              let runtimeId = selectedRuntimeId,
              let def = formDefinition else { return }
        do {
            let refreshed = try await api.runtimeFormOptionSource(
                serverId: workspace.serverId,
                machineId: machineId,
                runtimeId: runtimeId,
                sourceId: sourceId,
                formRevision: def.revision,
                refresh: true
            )
            optionSources[sourceId] = refreshed
            reconcileAfterOptionSourceRefresh(definition: def)
        } catch let error as APIError where error.status == 409 && error.serverCode == "form_revision_stale" {
            formGeneration += 1
            await loadForm(machineId: machineId, runtimeId: runtimeId, generation: formGeneration)
        } catch {
            // Keep existing unavailable state so user can retry again.
        }
    }

    func setFieldValue(_ value: JSONValue, for fieldKey: String) {
        fieldErrors[fieldKey] = nil
        guard let def = formDefinition else {
            formValues[fieldKey] = value
            return
        }
        formValues = RuntimeFormEngine.applyChange(
            fieldKey: fieldKey,
            newValue: value,
            values: formValues,
            definition: def,
            optionSources: optionSources
        )
    }

    func addEnvVarRow(for fieldKey: String) {
        fieldErrors[fieldKey] = nil
        var rows = mapRows[fieldKey] ?? []
        rows.append(EnvVarDraftRow(key: "", value: ""))
        mapRows[fieldKey] = rows
        syncMapToFormValues(fieldKey: fieldKey)
    }

    func updateEnvVarRow(fieldKey: String, id: UUID, key: String? = nil, value: String? = nil) {
        fieldErrors[fieldKey] = nil
        guard var rows = mapRows[fieldKey],
              let idx = rows.firstIndex(where: { $0.id == id }) else { return }
        if let key { rows[idx].key = key }
        if let value { rows[idx].value = value }
        mapRows[fieldKey] = rows
        syncMapToFormValues(fieldKey: fieldKey)
    }

    func removeEnvVarRow(fieldKey: String, id: UUID) {
        fieldErrors[fieldKey] = nil
        guard var rows = mapRows[fieldKey] else { return }
        rows.removeAll { $0.id == id }
        mapRows[fieldKey] = rows
        syncMapToFormValues(fieldKey: fieldKey)
    }

    func resolvedChoices(for fieldKey: String) -> ResolvedOptionChoices {
        guard let def = formDefinition else {
            return ResolvedOptionChoices(choices: [], defaultValue: nil, customValueAllowed: false, status: nil, reason: nil, retryable: false)
        }
        return RuntimeFormEngine.resolvedChoices(
            for: fieldKey,
            definition: def,
            optionSources: optionSources,
            values: formValues
        )
    }

    // MARK: Submission (§23.8)

    func submit() async -> CreateAgentSubmitOutcome {
        if preferences.readOnly {
            return .failed(message: StoreError.readOnly.errorDescription ?? L10n.t("ios_readonly_refused", "Read-only mode is on. Turn it off in Settings to make changes."))
        }

        // Local identity validation (§23.3.2)
        if let err = AgentNameValidator.validate(name) {
            let msg = err.localizedMessage
            nameError = msg
            announceError(msg)
            return .validationFailed(firstMessage: msg)
        }
        if isDescriptionTooLong {
            let msg = L10n.t("ios_agent_create_error_desc_too_long", "Description must be 300 characters or fewer.")
            descriptionError = msg
            announceError(msg)
            return .validationFailed(firstMessage: msg)
        }

        guard canCreate else {
            return .failed(message: L10n.t("ios_agent_create_failed", "Couldn’t create Agent. Try again."))
        }

        let request: CreateAgentRequest
        let clientCapabilities: String?
        let chosenMachineId: String?
        let chosenRuntimeId: String?

        switch target {
        case .computer(let machineId):
            guard let runtimeId = selectedRuntimeId, let def = formDefinition else {
                return .failed(message: L10n.t("ios_agent_create_failed", "Couldn’t create Agent. Try again."))
            }
            let submittedValues = RuntimeFormEngine.submissionValues(definition: def, values: formValues)
            request = .computerHosted(
                name: name,
                description: descriptionText,
                avatarKey: avatarKey,
                machineId: machineId,
                runtimeId: runtimeId,
                protocolVersion: def.protocolVersion,
                formValues: submittedValues
            )
            clientCapabilities = RaftAPI.runtimeFormClientCapabilities
            chosenMachineId = machineId
            chosenRuntimeId = runtimeId
        case .cloud:
            request = .cloudHosted(
                name: name,
                description: descriptionText,
                avatarKey: avatarKey,
                provider: "antiproton",
                hostedModel: selectedHostedModel
            )
            clientCapabilities = nil
            chosenMachineId = nil
            chosenRuntimeId = nil
        case .none:
            return .failed(message: L10n.t("ios_agent_create_failed", "Couldn’t create Agent. Try again."))
        }

        isSubmitting = true
        defer { isSubmitting = false }

        // Buffer any `dm:new` events arriving during POST /agents so we never miss a fast event (§23.8).
        var bufferedDMIds: [String] = []
        let dmToken = workspace.addDirectMessageNewListener { channelId in
            bufferedDMIds.append(channelId)
        }
        defer { workspace.removeDirectMessageNewListener(dmToken) }

        do {
            let created = try await api.createAgent(request, clientCapabilities: clientCapabilities)
            if let chosenMachineId, let chosenRuntimeId {
                createPrefs.save(serverId: workspace.serverId, machineId: chosenMachineId, runtimeId: chosenRuntimeId, accountId: workspace.accountId)
            }
            agentsStore.upsertCreated(created)
            return .created(created, bufferedDMChannelIds: bufferedDMIds)
        } catch {
            return await handleSubmitError(error)
        }
    }

    // MARK: Private loaders

    private func loadHostedModels(generation: Int) async {
        isLoadingForm = true
        defer { if generation == loadGeneration { isLoadingForm = false } }
        if let models = try? await api.agentRuntimeProviderModels(kind: "antiproton") {
            guard generation == loadGeneration else { return }
            hostedModels = models
            selectedHostedModel = nil
        }
    }

    private func loadRuntimeOptions(for machineId: String, generation: Int) async {
        isLoadingRuntimeOptions = true
        defer { if generation == loadGeneration { isLoadingRuntimeOptions = false } }

        do {
            let catalog = try await api.runtimeOptions(serverId: workspace.serverId, machineId: machineId)
            guard generation == loadGeneration else { return }
            runtimeCatalog = catalog

            let picked = Self.chooseInitialRuntime(
                options: catalog.options,
                rememberedRuntimeId: createPrefs.lastRuntimeId(serverId: workspace.serverId, machineId: machineId, accountId: workspace.accountId)
            )
            selectedRuntimeId = picked
            if let picked {
                formGeneration += 1
                await loadForm(machineId: machineId, runtimeId: picked, generation: formGeneration)
            } else {
                formDefinition = nil
                optionSources = [:]
                formValues = [:]
                mapRows = [:]
            }
        } catch {
            guard generation == loadGeneration else { return }
            runtimeCatalog = nil
            selectedRuntimeId = nil
            formDefinition = nil
        }
    }

    private func loadForm(machineId: String, runtimeId: String, generation: Int) async {
        isLoadingForm = true
        defer { if generation == formGeneration { isLoadingForm = false } }

        do {
            let def = try await api.runtimeForm(
                serverId: workspace.serverId,
                machineId: machineId,
                runtimeId: runtimeId
            )
            guard generation == formGeneration else { return }

            // Fetch all option sources in parallel.
            let sourceIds = Array(def.optionSources.keys)
            var loadedSources: [String: RuntimeFormOptionSource] = [:]
            await withTaskGroup(of: (String, RuntimeFormOptionSource?).self) { group in
                for sourceId in sourceIds {
                    group.addTask { [api, serverId = workspace.serverId] in
                        let src = try? await api.runtimeFormOptionSource(
                            serverId: serverId,
                            machineId: machineId,
                            runtimeId: runtimeId,
                            sourceId: sourceId,
                            formRevision: def.revision,
                            refresh: false
                        )
                        return (sourceId, src)
                    }
                }
                for await (id, src) in group {
                    if let src {
                        loadedSources[id] = src
                    } else {
                        loadedSources[id] = RuntimeFormOptionSource(
                            sourceId: id,
                            kind: def.optionSources[id]?.kind ?? "select",
                            status: "unavailable",
                            retryable: true
                        )
                    }
                }
            }
            guard generation == formGeneration else { return }

            formDefinition = def
            optionSources = loadedSources
            let seeded = RuntimeFormEngine.initialValues(definition: def, optionSources: loadedSources)
            formValues = seeded
            rebuildMapRows(definition: def, values: seeded)
            advancedExpanded = RuntimeFormEngine.hasNonEmptyAdvancedValue(definition: def, values: seeded)
        } catch {
            guard generation == formGeneration else { return }
            formDefinition = nil
            optionSources = [:]
            formValues = [:]
            mapRows = [:]
        }
    }

    private func reconcileAfterOptionSourceRefresh(definition: RuntimeFormDefinition) {
        let keys = RuntimeFormEngine.orderedFieldKeys(definition: definition)
        var next = formValues
        for key in keys {
            let kind = RuntimeFormEngine.fieldKind(for: key, definition: definition)
            guard case .select = kind else { continue }
            let resolved = RuntimeFormEngine.resolvedChoices(for: key, definition: definition, optionSources: optionSources, values: next)
            let current = next[key]?.stringValue ?? ""
            if current.isEmpty || (!resolved.customValueAllowed && !resolved.choices.contains(where: { $0.value == current })) {
                next[key] = .string(resolved.defaultValue ?? resolved.choices.first?.value ?? "")
            }
        }
        for _ in 0..<2 {
            for key in keys {
                guard case .dependentSelect = RuntimeFormEngine.fieldKind(for: key, definition: definition) else { continue }
                let resolved = RuntimeFormEngine.resolvedChoices(for: key, definition: definition, optionSources: optionSources, values: next)
                let current = next[key]?.stringValue ?? ""
                if current.isEmpty || (!resolved.customValueAllowed && !resolved.choices.contains(where: { $0.value == current })) {
                    next[key] = .string(resolved.defaultValue ?? resolved.choices.first?.value ?? "")
                }
            }
        }
        formValues = next
    }

    private func rebuildMapRows(definition: RuntimeFormDefinition, values: [String: JSONValue]) {
        var next: [String: [EnvVarDraftRow]] = [:]
        for key in RuntimeFormEngine.orderedFieldKeys(definition: definition) {
            guard RuntimeFormEngine.fieldKind(for: key, definition: definition) == .stringMap else { continue }
            if case .object(let dict)? = values[key] {
                next[key] = dict.keys.sorted().map { k in
                    EnvVarDraftRow(key: k, value: dict[k]?.stringValue ?? "")
                }
            } else {
                next[key] = []
            }
        }
        mapRows = next
    }

    private func syncMapToFormValues(fieldKey: String) {
        let rows = mapRows[fieldKey] ?? []
        var dict: [String: JSONValue] = [:]
        for row in rows {
            let trimmedKey = row.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedKey.isEmpty else { continue }
            dict[trimmedKey] = .string(row.value)
        }
        formValues[fieldKey] = .object(dict)
    }

    // MARK: Error Mapping (§23.8)

    private func handleSubmitError(_ error: Error) async -> CreateAgentSubmitOutcome {
        guard let apiError = error as? APIError else {
            return .failed(message: L10n.t("ios_agent_create_failed", "Couldn’t create Agent. Try again."))
        }
        let body = apiError.serverBody
        let code = body?.code?.lowercased() ?? ""

        switch code {
        case "agent_name_taken":
            let msg = L10n.t("ios_agent_create_error_name_taken", "This name is already taken in this server.")
            nameError = msg
            announceError(msg)
            return .validationFailed(firstMessage: msg)

        case "agent_name_invalid":
            let msg = L10n.t("ios_agent_create_error_name_invalid", "Use 1–32 letters, numbers, - or _, starting with a letter.")
            nameError = msg
            announceError(msg)
            return .validationFailed(firstMessage: msg)

        case "profile_description_invalid":
            let msg = L10n.t("ios_agent_create_error_desc_too_long", "Description must be 300 characters or fewer.")
            descriptionError = msg
            announceError(msg)
            return .validationFailed(firstMessage: msg)

        case "agent_limit_reached", "agent_create_limit_reached":
            let limit = body?.capacityLimit ?? ServerCapacityLimit(limit: 0, agents: 0)
            capacityLimit = limit
            let msg = L10n.f("ios_agent_create_limit_reached", "Agent limit reached (%1$d/%2$d). Add seats on the web to create more Agents.", limit.usedCount, limit.limit ?? 0)
            announceError(msg)
            return .validationFailed(firstMessage: msg)

        case "env_var_not_allowed":
            let rejected = (body?.names ?? []).joined(separator: ", ")
            let msg = rejected.isEmpty
                ? (body?.message ?? body?.error ?? L10n.t("ios_agent_create_failed", "Couldn’t create Agent. Try again."))
                : L10n.f("ios_agent_create_error_env_not_allowed", "Not allowed: %1$@", rejected)
            let envKey = formDefinition.flatMap { def in
                RuntimeFormEngine.orderedFieldKeys(definition: def).first {
                    RuntimeFormEngine.fieldKind(for: $0, definition: def) == .stringMap
                }
            } ?? "envVars"
            fieldErrors[envKey] = msg
            advancedExpanded = true
            scrollToFieldId = envKey
            announceError(msg)
            return .validationFailed(firstMessage: msg)

        case "form_revision_stale":
            if let machineId = target.machineId, let runtimeId = selectedRuntimeId {
                formGeneration += 1
                await loadForm(machineId: machineId, runtimeId: runtimeId, generation: formGeneration)
            }
            return .formStale

        default:
            break
        }

        // Map Runtime Form v2/v3 `issues` to inline field errors (§23.8).
        if let issues = body?.issues, !issues.isEmpty {
            var firstMessage: String?
            var firstAdvancedKey: String?
            for issue in issues {
                guard let pointer = issue.pointer,
                      let key = RuntimeFormEngine.fieldKey(fromPointer: pointer) else { continue }
                let msg = issue.message ?? body?.message ?? body?.error ?? L10n.t("ios_agent_create_failed", "Couldn’t create Agent. Try again.")
                fieldErrors[key] = msg
                if firstMessage == nil { firstMessage = msg }
                if let def = formDefinition,
                   RuntimeFormEngine.isAdvanced(fieldKey: key, definition: def, values: formValues),
                   firstAdvancedKey == nil {
                    firstAdvancedKey = key
                }
            }
            if let firstAdvancedKey {
                advancedExpanded = true
                scrollToFieldId = firstAdvancedKey
            }
            if let firstMessage {
                announceError(firstMessage)
                return .validationFailed(firstMessage: firstMessage)
            }
        }

        let fallback = body?.message ?? body?.error ?? L10n.t("ios_agent_create_failed", "Couldn’t create Agent. Try again.")
        return .failed(message: fallback)
    }

    private func announceError(_ message: String) {
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    // MARK: Pure Selection Rules (tested)

    nonisolated static func sortMachines(_ machines: [AgentMachine], currentUserId: String) -> [AgentMachine] {
        machines.sorted { a, b in
            let aMine = a.ownerUserId == currentUserId
            let bMine = b.ownerUserId == currentUserId
            if aMine != bMine { return aMine }
            let aName = (a.visibleName ?? a.id).lowercased()
            let bName = (b.visibleName ?? b.id).lowercased()
            if aName != bName { return aName < bName }
            return a.id < b.id
        }
    }

    /// §23.4.2 default computer selection rule:
    /// 1. Remembered `machineId` (if online)
    /// 2. User's first online computer (`ownerUserId == currentUserId`)
    /// 3. First online computer
    /// 4. `Hosted by Raft` if `cloudAvailable == true`
    nonisolated static func chooseInitialTarget(
        onlineMachines: [AgentMachine],
        currentUserId: String,
        rememberedMachineId: String?,
        cloudAvailable: Bool
    ) -> CreateAgentTarget {
        if let remembered = rememberedMachineId,
           onlineMachines.contains(where: { $0.id == remembered }) {
            return .computer(machineId: remembered)
        }
        if let own = onlineMachines.first(where: { $0.ownerUserId == currentUserId }) {
            return .computer(machineId: own.id)
        }
        if let first = onlineMachines.first {
            return .computer(machineId: first.id)
        }
        if cloudAvailable {
            return .cloud
        }
        return .none
    }

    /// §23.4.2 default runtime selection rule:
    /// Remembered runtime for this computer if `canSelectInThisContext == true`, else first selectable option.
    nonisolated static func chooseInitialRuntime(
        options: [RuntimeSelectionOption],
        rememberedRuntimeId: String?
    ) -> String? {
        if let remembered = rememberedRuntimeId,
           options.contains(where: { $0.runtimeId == remembered && $0.canSelectInThisContext }) {
            return remembered
        }
        return options.first(where: \.canSelectInThisContext)?.runtimeId
    }
}
