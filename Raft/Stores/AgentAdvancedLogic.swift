import Foundation

// MARK: Extended Permissions (§24 Modules A–D)

struct AgentAdvancedPermissions: Sendable, Equatable {
    /// Owner/Admin or human creator of this agent (not guest).
    var isManagerOrCreator: Bool
    /// Owner or Admin on this server.
    var isServerAdmin: Bool
    /// Can view private observation surfaces (Activity, Usage, Reminders, Workspace, Chats, App Access, Built-in Scopes).
    var canViewPrivateSurfaces: Bool
    /// Can edit name, description, avatar, and runtime configuration.
    var canEditProfile: Bool
    /// Can edit runtime form configuration (non-external, non-deleted, editable agent).
    var canEditRuntime: Bool
    /// Can change agent server role (`admin` / `member`).
    var canEditServerRole: Bool
    /// Can restart or reset session (`restart` / `session`).
    var canRestartOrResetSession: Bool
    /// Can perform full reset (`full`).
    var canFullReset: Bool
    /// Can archive the agent or delete archived workspace.
    var canArchive: Bool
    /// Can approve, deny, revoke, or proactively grant app access.
    var canManageAppAccess: Bool
    /// Can modify or reset built-in Raft scopes.
    var canManageBuiltinScopes: Bool
    /// Can interrupt a running sub-agent on supported runtimes.
    var canInterruptSubagent: Bool

    static let runtimesWithSubagents: Set<String> = ["claude", "codex", "kimi-sdk", "qwen", "qoder"]
    static let runtimesSupportingSubagentInterrupt: Set<String> = ["codex", "claude", "kimi-sdk", "qoder"]

    static func resolve(
        agent: AgentProfile,
        role: String?,
        currentUserId: String
    ) -> AgentAdvancedPermissions {
        let normalizedRole = role?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isOwner = normalizedRole == "owner"
        let isAdmin = normalizedRole == "admin"
        let isMember = normalizedRole == "member"
        let isGuest = normalizedRole == "guest"
        let isServerAdmin = isOwner || isAdmin
        let isCreator = agent.creatorType?.lowercased() == "user"
            && agent.creatorId == currentUserId
            && !currentUserId.isEmpty
        let isManagerOrCreator = (isServerAdmin || isCreator) && !isGuest
        let controlsRuntime = (isServerAdmin || isMember || isCreator) && !isGuest

        let active = !agent.isDeleted
        let managed = active && !agent.isExternal
        let isAppBot = agent.isAppBot
        let isAssistant = agent.isPersonalAssistant
        let editableIdentity = active && isManagerOrCreator && !isAppBot && !isAssistant

        // Server role change: owner/admin, active, non-app-bot, recognized role (or default member).
        // Admin cannot demote/modify another owner; agent roles are strictly "admin" or "member".
        let agentRole = agent.serverRole?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let knownRole = agentRole == nil || agentRole == "admin" || agentRole == "member"
        let canChangeRole = active && !isAppBot && !isAssistant && knownRole && (isOwner || (isAdmin && agentRole != "admin"))

        let normalizedRuntime = agent.runtime?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let canStopSubagent = managed && controlsRuntime && runtimesSupportingSubagentInterrupt.contains(normalizedRuntime)

        return AgentAdvancedPermissions(
            isManagerOrCreator: isManagerOrCreator,
            isServerAdmin: isServerAdmin,
            canViewPrivateSurfaces: isManagerOrCreator,
            canEditProfile: editableIdentity,
            canEditRuntime: editableIdentity && !agent.isExternal,
            canEditServerRole: canChangeRole,
            canRestartOrResetSession: managed && controlsRuntime,
            canFullReset: managed && isManagerOrCreator,
            canArchive: active && isManagerOrCreator && !isAppBot,
            canManageAppAccess: active && isManagerOrCreator,
            canManageBuiltinScopes: active && isManagerOrCreator,
            canInterruptSubagent: canStopSubagent
        )
    }

    static func showsSubagentsSection(agent: AgentProfile, subagentCount: Int) -> Bool {
        if subagentCount > 0 { return true }
        let normalized = agent.runtime?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return runtimesWithSubagents.contains(normalized)
    }

    static func canDeleteArchivedWorkspace(
        detail: AgentArchiveDetail?,
        role: String?,
        agent: AgentProfile?,
        currentUserId: String
    ) -> Bool {
        guard let detail else { return false }
        guard !detail.isDeletingWorkspace else { return false }
        guard detail.workspaceState == .onComputer else { return false }
        let normalizedRole = role?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalizedRole == "guest" { return false }
        let isServerAdmin = normalizedRole == "owner" || normalizedRole == "admin"
        let isCreator = agent?.creatorType?.lowercased() == "user"
            && agent?.creatorId == currentUserId
            && !currentUserId.isEmpty
        if agent?.isAppBot == true { return false }
        return isServerAdmin || isCreator
    }
}

// MARK: Module A — Bio Validation & Legacy Over-Limit Compatibility (§24.3 A2)

enum AgentBioValidation {
    static let maxLength = 300
    static let maxAvatarBytes = 5 * 1024 * 1024

    struct State: Sendable, Equatable {
        /// Normalized current text (`\r\n` / `\r` → `\n`, trimmed).
        var normalizedCurrent: String
        /// Length in Unicode scalar / Swift Character count (matching server `.length` after normalization).
        var count: Int
        /// True when the original saved bio exceeded 300 characters.
        var isLegacyOverLimit: Bool
        /// True when the user modified the text relative to the original normalized bio.
        var hasChanged: Bool
        /// True when the text exceeds 300 characters AND was changed by the user (blocks save).
        var blocksSave: Bool
        /// True when Save should be enabled (modified and valid).
        var canSave: Bool
    }

    static func normalize(_ raw: String?) -> String {
        guard let raw else { return "" }
        return raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func utf16Count(_ text: String) -> Int {
        text.utf16.count
    }

    static func evaluate(initial: String?, current: String) -> State {
        let normInitial = normalize(initial)
        let normCurrent = normalize(current)
        let initialLen = utf16Count(normInitial)
        let currentLen = utf16Count(normCurrent)
        let isLegacy = initialLen > maxLength
        let changed = normCurrent != normInitial
        let overLimit = currentLen > maxLength
        let blocks = overLimit && changed
        let canSave = changed && !overLimit
        return State(
            normalizedCurrent: normCurrent,
            count: currentLen,
            isLegacyOverLimit: isLegacy && !changed,
            hasChanged: changed,
            blocksSave: blocks,
            canSave: canSave
        )
    }
}

// MARK: Module A — Edit Profile Draft (§24.3 A1′: name + description in one sheet)

/// The Edit profile sheet's draft against the agent as opened. Pure value logic so the
/// save rules (§4), the legacy > 300 description rules (§5) and the PATCH body (§6) are testable.
struct AgentProfileDraft: Equatable, Sendable {
    static let descriptionLimit = AgentBioValidation.maxLength
    /// The counter turns `raftWarning` from here up to the limit.
    static let descriptionWarnFrom = 270

    enum CounterTone: Equatable, Sendable {
        case normal
        case warning
        case danger
    }

    /// The left side of the hint line under the description.
    enum DescriptionNote: Equatable, Sendable {
        /// The regular guide line (`ios_agent_edit_desc_hint`).
        case hint
        /// Saved description is over the limit and untouched: warning, Save still allowed (§5).
        case legacyOverLimit
        /// Edited and over the limit: error, Save blocked (§5).
        case tooLong
    }

    let originalName: String
    let originalDescription: String?
    var name: String
    var description: String

    init(name: String, description: String?) {
        originalName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        originalDescription = description
        self.name = name
        self.description = description ?? ""
    }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var nameIsEmpty: Bool { trimmedName.isEmpty }
    var nameChanged: Bool { trimmedName != originalName }

    var bio: AgentBioValidation.State {
        AgentBioValidation.evaluate(initial: originalDescription, current: description)
    }

    var descriptionChanged: Bool { bio.hasChanged }
    var descriptionCount: Int { bio.count }
    /// Edited and still over the limit (blocks Save).
    var descriptionTooLong: Bool { bio.blocksSave }
    var isDirty: Bool { nameChanged || descriptionChanged }

    /// §4: something changed, the name is not empty, and the description is untouched or fits.
    var canSave: Bool { isDirty && !nameIsEmpty && !descriptionTooLong }

    var descriptionNote: DescriptionNote {
        if descriptionTooLong { return .tooLong }
        if bio.isLegacyOverLimit { return .legacyOverLimit }
        return .hint
    }

    var counterTone: CounterTone {
        let count = descriptionCount
        if count > Self.descriptionLimit { return descriptionChanged ? .danger : .warning }
        if count >= Self.descriptionWarnFrom { return .warning }
        return .normal
    }

    /// §6: one PATCH carrying only what changed; a cleared description is sent as `null`.
    /// Nil when nothing would be sent.
    var patch: AgentPatchRequest? {
        guard isDirty else { return nil }
        var request = AgentPatchRequest()
        if nameChanged {
            request.name = trimmedName
            request.displayName = trimmedName
        }
        if descriptionChanged {
            let value = bio.normalizedCurrent
            request.description = value.isEmpty ? .null : .value(value)
        }
        return request
    }
}

/// Where a refused profile save lands (§6).
enum AgentProfileSaveFailure: Equatable, Sendable {
    /// The server named the name field: show under the name and focus it.
    case name(String)
    /// The server named the description field: show under the description and focus it.
    case description(String)
    /// 403: close, toast, re-read permissions.
    case forbidden
    /// Anything else: generic line under the name field.
    case other

    static func classify(status: Int?, code: String?, sentence: String?) -> AgentProfileSaveFailure {
        if status == 403 { return .forbidden }
        guard let status, status == 400 || status == 409 || status == 422 else { return .other }
        let code = code?.lowercased() ?? ""
        let text = sentence?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else { return .other }
        if code.contains("description") || code.contains("bio") { return .description(text) }
        if code.contains("name") { return .name(text) }
        return .other
    }
}

// MARK: Module A — ConfigApply Toast & 409 Stale Schema Detection (§24.3 A5)

enum AgentEditFeedback {
    static let staleRuntimeFormCodes: Set<String> = [
        "form_definition_ref_required",
        "stale_form_schema",
        "unsupported_form_protocol",
        "unknown_form_runtime",
        "unknown_form_ref_field",
        "form_revision_stale",
    ]

    static func isStaleFormSchemaError(_ error: Error) -> Bool {
        guard let api = error as? APIError else { return false }
        if let code = api.serverCode?.lowercased(), staleRuntimeFormCodes.contains(code) {
            return true
        }
        if case .http(let status, let body, _) = api, status == 409 {
            if let issues = body?.issues, issues.contains(where: { staleRuntimeFormCodes.contains(($0.code ?? "").lowercased()) }) {
                return true
            }
        }
        return false
    }

    struct ConfigApplyToast: Sendable, Equatable {
        var title: String
        var subtitle: String?
        var duration: Duration
    }

    static func configApplyToast(
        configApply: AgentConfigApply?,
        newSession: Bool
    ) -> ConfigApplyToast {
        switch configApply {
        case .applied, .restarted, nil:
            return ConfigApplyToast(
                title: L10n.t("ios_agent_edit_runtime_toast_applied", "Applied"),
                subtitle: nil,
                duration: .seconds(3)
            )
        case .saved:
            return ConfigApplyToast(
                title: L10n.t("ios_agent_edit_runtime_toast_saved", "Saved"),
                subtitle: nil,
                duration: .seconds(3)
            )
        case .whenIdle:
            return ConfigApplyToast(
                title: L10n.t("ios_agent_edit_runtime_toast_saved", "Saved"),
                subtitle: newSession
                    ? L10n.t("ios_agent_edit_runtime_toast_new_session_idle", "Starts a new session when the current reply finishes. Update Raft on this computer to apply right away.")
                    : L10n.t("ios_agent_edit_runtime_toast_when_idle", "Takes effect when the current reply finishes. Update Raft on this computer to apply right away."),
                duration: .seconds(4.5)
            )
        }
    }
}

// MARK: Module C — App Access Grouping & Partial-Failure Revoke State Machine (§24.5 C2)

enum AgentAppAccessLogic {
    /// Groups active grants by `clientId`, preserving first-seen client order and deduplicating scopes.
    static func activeGrantGroups(from rows: [AgentAppAccessRow]) -> [AgentAppGrantGroup] {
        var order: [String] = []
        var byClient: [String: [AgentAppAccessRow]] = [:]
        for row in rows where row.isActiveGrant {
            if byClient[row.clientId] == nil { order.append(row.clientId) }
            byClient[row.clientId, default: []].append(row)
        }
        return order.compactMap { clientId in
            guard let grants = byClient[clientId], let first = grants.first else { return nil }
            var seenScopes: Set<String> = []
            var mergedScopes: [String] = []
            for grant in grants {
                for scope in grant.scopes where seenScopes.insert(scope).inserted {
                    mergedScopes.append(scope)
                }
            }
            return AgentAppGrantGroup(
                clientId: clientId,
                clientName: first.clientName,
                clientHomepageUrl: grants.compactMap(\.clientHomepageUrl).first(where: { !$0.isEmpty }),
                clientLogoUrl: grants.compactMap(\.clientLogoUrl).first(where: { !$0.isEmpty }),
                grants: grants,
                scopes: mergedScopes
            )
        }
    }
}

/// Outcome of revoking a single grant row during a single or batch revoke.
enum AgentRevokeGrantOutcome: Sendable, Equatable {
    case revoked
    case gone
    case refused(message: String?, traceId: String?)
    case failed(message: String?, traceId: String?)

    var isSettled: Bool {
        switch self {
        case .revoked, .gone: true
        case .refused, .failed: false
        }
    }

    var isRetryable: Bool {
        if case .failed = self { return true }
        return false
    }

    var isForbidden: Bool {
        if case .refused = self { return true }
        return false
    }

    static func classify(error: Error) -> AgentRevokeGrantOutcome {
        guard let api = error as? APIError else {
            return .failed(message: L10n.t("ios_agent_error_network", "Couldn’t reach the server. Try again."), traceId: nil)
        }
        let traceId = api.traceId
        if api.status == 404 {
            return .gone
        }
        if api.status == 403 {
            return .refused(message: api.serverSentence, traceId: traceId)
        }
        return .failed(message: api.serverSentence ?? L10n.t("ios_agent_error_network", "Couldn’t reach the server. Try again."), traceId: traceId)
    }
}

/// One grant item still pending or failed inside `RevokeAppAccessSheet`.
struct AgentRevokeFailureItem: Sendable, Equatable, Identifiable {
    var grant: AgentAppAccessRow
    var outcome: AgentRevokeGrantOutcome

    var id: String { grant.id }
    var isForbidden: Bool { outcome.isForbidden }
    var isRetryable: Bool { outcome.isRetryable }
    var serverMessage: String? {
        switch outcome {
        case .refused(let msg, _), .failed(let msg, _): return msg
        default: return nil
        }
    }
    var traceId: String? {
        switch outcome {
        case .refused(_, let trace), .failed(_, let trace): return trace
        default: return nil
        }
    }
}

/// Partial-failure state machine for `RevokeAppAccessSheet` (retrying automatically skips 403 items).
struct AgentRevokeBatchState: Sendable, Equatable {
    var failures: [AgentRevokeFailureItem] = []

    var allSucceeded: Bool { failures.isEmpty }
    var retryableGrants: [AgentAppAccessRow] { failures.filter(\.isRetryable).map(\.grant) }
    var hasRetryableFailures: Bool { !retryableGrants.isEmpty }

    mutating func applyPass(results: [(AgentAppAccessRow, AgentRevokeGrantOutcome)]) {
        // Retain prior 403 refusals that were skipped during a retry pass, plus any new failures.
        var nextById: [String: AgentRevokeFailureItem] = [:]
        var order: [String] = []
        for existing in failures where existing.isForbidden {
            nextById[existing.id] = existing
            order.append(existing.id)
        }
        for (grant, outcome) in results {
            if outcome.isSettled {
                nextById.removeValue(forKey: grant.id)
            } else {
                if nextById[grant.id] == nil { order.append(grant.id) }
                nextById[grant.id] = AgentRevokeFailureItem(grant: grant, outcome: outcome)
            }
        }
        failures = order.compactMap { nextById[$0] }
    }
}

// MARK: Module C — Built-in Scopes Draft State (§24.5 C5)

struct AgentBuiltinScopesDraft: Sendable, Equatable {
    var serverState: AgentBuiltinScopesState
    var draftEnabled: Set<String>

    init(serverState: AgentBuiltinScopesState) {
        self.serverState = serverState
        self.draftEnabled = serverState.effectiveSet
    }

    var baselineEnabled: Set<String> { serverState.effectiveSet }

    var isDirty: Bool { draftEnabled != baselineEnabled }

    var enabledCount: Int { draftEnabled.count }

    mutating func toggle(_ key: AgentBuiltinScopeKey, isOn: Bool) {
        if isOn {
            draftEnabled.insert(key.rawValue)
        } else {
            draftEnabled.remove(key.rawValue)
        }
    }

    mutating func discard() {
        draftEnabled = baselineEnabled
    }

    mutating func applyServerState(_ updated: AgentBuiltinScopesState) {
        serverState = updated
        draftEnabled = updated.effectiveSet
    }

    var sortedPayloadScopes: [String] {
        AgentBuiltinScopeKey.allCases.map(\.rawValue).filter { draftEnabled.contains($0) }
    }
}

// MARK: Module D — Agents List Grouping with hideHumansFromMembers Fallback (§24.1 D1)

enum AgentListGrouping {
    /// Returns the menu options visible to this caller.
    /// Removes `.creator` when `hideHumansFromMembers && !isServerAdmin`.
    static func availableModes(hideHumansFromMembers: Bool, serverRole: String?) -> [AgentListGroupMode] {
        let role = serverRole?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isServerAdmin = role == "owner" || role == "admin"
        if hideHumansFromMembers && !isServerAdmin {
            return [.status, .computer, .none]
        }
        return [.status, .creator, .computer, .none]
    }

    /// Resolves the effective display mode without mutating stored preferences.
    static func effectiveMode(
        stored: AgentListGroupMode,
        hideHumansFromMembers: Bool,
        serverRole: String?
    ) -> AgentListGroupMode {
        let allowed = availableModes(hideHumansFromMembers: hideHumansFromMembers, serverRole: serverRole)
        if allowed.contains(stored) { return stored }
        // Fallback when stored == .creator and hidden: fall back to .computer.
        return .computer
    }

    static func sections(
        items: [AgentListItem],
        mode: AgentListGroupMode,
        currentUserId: String,
        machines: [AgentMachine],
        creatorName: (AgentProfile) -> String?
    ) -> [AgentListSection] {
        let visible = items.filter { $0.state != .removed }
        func byName(_ a: AgentListItem, _ b: AgentListItem) -> Bool {
            let order = a.agent.visibleName.localizedStandardCompare(b.agent.visibleName)
            if order != .orderedSame { return order == .orderedAscending }
            let handleOrder = a.agent.handle.localizedStandardCompare(b.agent.handle)
            return handleOrder == .orderedSame ? a.agent.id < b.agent.id : handleOrder == .orderedAscending
        }

        switch mode {
        case .status:
            return AgentGrouping.groups(visible).map { group in
                AgentListSection(id: "status:\(group.id)", title: group.kind.title, items: group.items)
            }

        case .none:
            let sorted = visible.sorted(by: byName)
            return sorted.isEmpty ? [] : [AgentListSection(id: "all", title: nil, items: sorted)]

        case .creator:
            var mine: [AgentListItem] = []
            var myName: String?
            var knownOrder: [String] = []
            var knownLabels: [String: String] = [:]
            var knownIsAgent: [String: Bool] = [:]
            var knownItems: [String: [AgentListItem]] = [:]
            var unknown: [AgentListItem] = []

            for item in visible {
                let agent = item.agent
                let creatorType = agent.creatorType?.lowercased()
                let creatorId = agent.creatorId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if creatorType == "user", !currentUserId.isEmpty, creatorId == currentUserId {
                    if myName == nil {
                        myName = creatorName(agent)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    mine.append(item)
                } else if !creatorId.isEmpty, let name = creatorName(agent)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                    let key = "\(creatorType ?? "user"):\(creatorId)"
                    if knownItems[key] == nil {
                        knownOrder.append(key)
                        knownLabels[key] = name
                        knownIsAgent[key] = creatorType == "agent"
                    }
                    knownItems[key, default: []].append(item)
                } else {
                    unknown.append(item)
                }
            }

            var result: [AgentListSection] = []
            if !mine.isEmpty {
                let myTitle: String
                if let myName, !myName.isEmpty {
                    myTitle = L10n.f("ios_agents_creator_you", "%1$@ (you)", myName)
                } else {
                    myTitle = L10n.t("ios_agents_creator_you_short", "Created by you")
                }
                result.append(AgentListSection(
                    id: "creator:you",
                    title: myTitle,
                    items: mine.sorted(by: byName)
                ))
            }
            let sortedKnownKeys = knownOrder.sorted { a, b in
                let la = knownLabels[a] ?? a
                let lb = knownLabels[b] ?? b
                let cmp = la.localizedStandardCompare(lb)
                return cmp == .orderedSame ? a < b : cmp == .orderedAscending
            }
            for key in sortedKnownKeys {
                result.append(AgentListSection(
                    id: "creator:\(key)",
                    title: knownLabels[key] ?? key,
                    isCreatorAgent: knownIsAgent[key] == true,
                    items: (knownItems[key] ?? []).sorted(by: byName)
                ))
            }
            if !unknown.isEmpty {
                result.append(AgentListSection(
                    id: "creator:unknown",
                    title: L10n.t("ios_agents_creator_unknown", "Unknown creator"),
                    items: unknown.sorted(by: byName)
                ))
            }
            return result

        case .computer:
            let machineIndex = Dictionary(uniqueKeysWithValues: machines.enumerated().map { ($0.element.id, $0.offset) })
            let machineById = Dictionary(uniqueKeysWithValues: machines.map { ($0.id, $0) })

            var knownBuckets: [String: [AgentListItem]] = [:]
            var unknownMachineOrder: [String] = []
            var unknownMachineNames: [String: String] = [:]
            var unknownMachineBuckets: [String: [AgentListItem]] = [:]
            var externalOrCloud: [AgentListItem] = []

            for item in visible {
                let agent = item.agent
                if agent.isExternal || agent.isCloud || (agent.machineId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
                    externalOrCloud.append(item)
                } else if let mid = agent.machineId {
                    if machineIndex[mid] != nil {
                        knownBuckets[mid, default: []].append(item)
                    } else {
                        if unknownMachineBuckets[mid] == nil {
                            unknownMachineOrder.append(mid)
                            unknownMachineNames[mid] = [agent.computerName, agent.runtimeMachineName, agent.computerHostname]
                                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                                .first { !$0.isEmpty } ?? mid
                        }
                        unknownMachineBuckets[mid, default: []].append(item)
                    }
                }
            }

            var result: [AgentListSection] = []
            for machine in machines {
                guard let bucket = knownBuckets[machine.id], !bucket.isEmpty else { continue }
                result.append(AgentListSection(
                    id: "computer:\(machine.id)",
                    title: machine.visibleName ?? machine.id,
                    isComputerOnline: machineById[machine.id]?.isOnline,
                    items: bucket.sorted(by: byName)
                ))
            }
            for mid in unknownMachineOrder {
                guard let bucket = unknownMachineBuckets[mid], !bucket.isEmpty else { continue }
                result.append(AgentListSection(
                    id: "computer:\(mid)",
                    title: unknownMachineNames[mid] ?? mid,
                    isComputerOnline: false,
                    items: bucket.sorted(by: byName)
                ))
            }
            if !externalOrCloud.isEmpty {
                result.append(AgentListSection(
                    id: "computer:external-cloud",
                    title: L10n.t("ios_agents_computer_external_cloud", "External & cloud"),
                    items: externalOrCloud.sorted(by: byName)
                ))
            }
            return result
        }
    }
}

// MARK: Module D — Sub-agent Explicit Lineage Aggregation (§24.6 D5)

enum AgentSubagentLineageBuilder {
    static let maxTaskIdLength = 160

    struct Aggregation: Sendable, Equatable {
        /// Sub-agent runs sorted with `.running` first, then `startedAt` descending.
        var runs: [AgentSubagentRun]
        /// Maps an activity log entry's `id` or `callId` to the corresponding sub-agent `run.id`
        /// so the Log tab can show a direct `Sub-agent ›` pill.
        var runIdByEntryId: [String: String]
        var runIdByCallId: [String: String]
    }

    /// Aggregates activity log entries strictly from explicit `entry.subagent` metadata.
    /// `entries` may be in any order (newest-first or oldest-first); internally processed oldest-first.
    static func build(from rawEntries: [AgentLogEntry]) -> Aggregation {
        // Ensure oldest-first chronological order.
        let ordered: [AgentLogEntry] = {
            if rawEntries.count >= 2,
               let first = rawEntries.first?.timestamp,
               let last = rawEntries.last?.timestamp,
               first > last {
                return Array(rawEntries.reversed())
            }
            return rawEntries
        }()

        // Step 1: Collect tasksByCall[parentToolUseId] = Set<taskId> and spawnSummaries[callId].
        var tasksByCall: [String: Set<String>] = [:]
        var spawnSummaries: [String: (title: String?, at: Date?)] = [:]
        var spawnEntryIdByCallId: [String: String] = [:]

        for entry in ordered {
            if entry.kind == "tool_start", let callId = entry.callId?.nonEmptyTrimmed {
                spawnSummaries[callId] = (entry.spawnTitle ?? entry.toolTarget.map(AgentLogEntry.stripCodexSpawnPrefix), entry.timestamp)
                spawnEntryIdByCallId[callId] = entry.id
            }
            if let sub = entry.subagent,
               let parent = sub.parentToolUseId?.nonEmptyTrimmed,
               let taskId = sub.taskId?.nonEmptyTrimmed {
                tasksByCall[parent, default: []].insert(taskId)
            }
        }

        // Key resolver matching upstream `agentActivitySubagentKeyResolver`.
        func resolveKey(_ sub: AgentLogSubagentMeta) -> String? {
            let parent = sub.parentToolUseId?.nonEmptyTrimmed
            let task = sub.taskId?.nonEmptyTrimmed
            if let parent {
                let effectiveTask: String? = task ?? (tasksByCall[parent]?.count == 1 ? tasksByCall[parent]?.first : nil)
                if let effectiveTask {
                    return "\(parent)\u{0000}\(effectiveTask)"
                }
                return parent
            }
            return task
        }

        struct MutableRun {
            var id: String
            var parentToolUseId: String?
            var taskId: String?
            var subagentType: String?
            var model: String?
            var title: String?
            var status: AgentSubagentStatus = .ended
            var startedAt: Date?
            var endedAt: Date?
            var lastAt: Date?
            var stepCount: Int = 0
            var lastToolName: String?
            var entries: [AgentLogEntry] = []
        }

        var order: [String] = []
        var runsByKey: [String: MutableRun] = [:]
        var runIdByEntryId: [String: String] = [:]
        var runIdByCallId: [String: String] = [:]

        for entry in ordered {
            guard let sub = entry.subagent, let key = resolveKey(sub) else { continue }
            var run = runsByKey[key] ?? MutableRun(id: key)
            if runsByKey[key] == nil { order.append(key) }

            if run.parentToolUseId == nil, let parent = sub.parentToolUseId?.nonEmptyTrimmed {
                run.parentToolUseId = parent
            }
            if run.taskId == nil, let taskId = sub.taskId?.nonEmptyTrimmed {
                run.taskId = taskId
            }
            if run.subagentType == nil, let subType = sub.subagentType?.nonEmptyTrimmed {
                run.subagentType = subType
            }
            if let model = sub.model?.nonEmptyTrimmed {
                run.model = model
            }
            if let ts = entry.timestamp {
                if let existingStart = run.startedAt {
                    run.startedAt = min(existingStart, ts)
                } else {
                    run.startedAt = ts
                }
                if let existingLast = run.lastAt {
                    run.lastAt = max(existingLast, ts)
                } else {
                    run.lastAt = ts
                }
            }

            let isSubagentActivityStatus = entry.kind == "status" && entry.detailKind == "subagent_activity"
            let isLifecycleRow = isSubagentActivityStatus || entry.kind == "system"
            if isLifecycleRow, let phase = sub.phase?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                if phase == "started" || phase == "progress" {
                    run.status = .running
                    run.endedAt = nil
                } else if phase == "notification" || phase == "ended" {
                    run.endedAt = entry.timestamp ?? run.lastAt
                    run.status = AgentSubagentStatus.fromOutcome(sub.outcome)
                }
            }

            if !isSubagentActivityStatus && entry.detailKind != "freshness_hold" {
                run.entries.append(entry)
                if entry.kind == "tool_start" {
                    run.stepCount += 1
                    if let toolName = entry.toolName?.nonEmptyTrimmed {
                        run.lastToolName = toolName
                    }
                }
            }

            runIdByEntryId[entry.id] = key
            runsByKey[key] = run
        }

        // Step 2: Enrich with spawn summaries & scrolled-out fallbacks.
        var finalRuns: [AgentSubagentRun] = []
        for key in order {
            guard var run = runsByKey[key] else { continue }
            if let parent = run.parentToolUseId {
                if runIdByCallId[parent] == nil {
                    runIdByCallId[parent] = key
                }
                if let spawnEntryId = spawnEntryIdByCallId[parent], runIdByEntryId[spawnEntryId] == nil {
                    runIdByEntryId[spawnEntryId] = key
                }
                if let spawn = spawnSummaries[parent] {
                    if let spawnTitle = spawn.title?.nonEmptyTrimmed {
                        run.title = spawnTitle
                    }
                    if let spawnAt = spawn.at {
                        if let existingStart = run.startedAt {
                            run.startedAt = min(existingStart, spawnAt)
                        } else {
                            run.startedAt = spawnAt
                        }
                    }
                }
            }
            if !run.status.isRunning && run.endedAt == nil {
                run.endedAt = run.lastAt
            }
            finalRuns.append(AgentSubagentRun(
                id: run.id,
                parentToolUseId: run.parentToolUseId,
                taskId: run.taskId,
                subagentType: run.subagentType,
                model: run.model,
                title: run.title,
                status: run.status,
                startedAt: run.startedAt,
                endedAt: run.endedAt,
                lastAt: run.lastAt,
                stepCount: run.stepCount,
                lastToolName: run.lastToolName,
                entries: run.entries
            ))
        }

        // Step 3: Sort Running first, then startedAt descending.
        finalRuns.sort { a, b in
            if a.status.isRunning != b.status.isRunning {
                return a.status.isRunning
            }
            let da = a.startedAt ?? .distantPast
            let db = b.startedAt ?? .distantPast
            if da != db { return da > db }
            return a.id < b.id
        }

        return Aggregation(
            runs: finalRuns,
            runIdByEntryId: runIdByEntryId,
            runIdByCallId: runIdByCallId
        )
    }

    static func isValidTaskId(_ taskId: String?) -> Bool {
        guard let trimmed = taskId?.nonEmptyTrimmed else { return false }
        return trimmed.count <= maxTaskIdLength
    }

    static func canStop(run: AgentSubagentRun, permissions: AgentAdvancedPermissions) -> Bool {
        guard permissions.canInterruptSubagent else { return false }
        guard run.status.isRunning else { return false }
        return isValidTaskId(run.taskId)
    }

    nonisolated(unsafe) private static let stripMarkdownRegexes: [(NSRegularExpression, String)] = {
        let specs: [(String, String)] = [
            (#"```[\s\S]*?```"#, " "),
            (#"`([^`]+)`"#, "$1"),
            (#"!\[([^\]]*)\]\([^)]+\)"#, "$1"),
            (#"\[([^\]]+)\]\([^)]+\)"#, "$1"),
            (#"\*\*(.*?)\*\*"#, "$1"),
            (#"(?<!\w)__(.*?)__(?!\w)"#, "$1"),
            (#"\*(.*?)\*"#, "$1"),
            (#"(?<!\w)_(.*?)_(?!\w)"#, "$1"),
            (#"(?m)^#{1,6}\s+"#, ""),
            (#"(?m)^>\s?"#, ""),
            (#"\s+"#, " "),
        ]
        return specs.compactMap { pattern, replacement in
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            return (regex, replacement)
        }
    }()

    /// Strips basic Markdown markers from a peer DM preview string for plain read-only audit display.
    static func stripMarkdown(_ text: String) -> String {
        var result = text
        for (regex, replacement) in stripMarkdownRegexes {
            let range = NSRange(location: 0, length: (result as NSString).length)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: replacement)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: Pixel Avatar Categories (for Avatar Picker Sheet — §24.3 A4)

struct AgentPixelCategory: Sendable, Identifiable {
    var id: String
    var titleKey: String
    var fallbackTitle: String
    var keys: [String]

    var title: String { L10n.t(titleKey, fallbackTitle) }

    static let all: [AgentPixelCategory] = [
        AgentPixelCategory(id: "bots", titleKey: "ios_agent_avatar_group_bots", fallbackTitle: "Bots", keys: ["robot", "antenna", "visor", "drone", "tv", "led", "catbot", "boxbot"]),
        AgentPixelCategory(id: "critters", titleKey: "ios_agent_avatar_group_critters", fallbackTitle: "Critters", keys: ["cat", "dog", "fox", "frog", "bunny", "bear", "penguin", "owl"]),
        AgentPixelCategory(id: "space", titleKey: "ios_agent_avatar_group_space", fallbackTitle: "Space", keys: ["alien", "star", "rocket", "planet", "moon", "ufo", "astronaut", "satellite"]),
        AgentPixelCategory(id: "desk", titleKey: "ios_agent_avatar_group_desk", fallbackTitle: "Desk", keys: ["bell", "terminal", "bulb", "magnifier", "pencil", "plane", "clipboard", "floppy"]),
        AgentPixelCategory(id: "food", titleKey: "ios_agent_avatar_group_food", fallbackTitle: "Food", keys: ["onigiri", "donut", "icecream", "strawberry", "pizza", "egg", "cookie", "cupcake"]),
        AgentPixelCategory(id: "quest", titleKey: "ios_agent_avatar_group_quest", fallbackTitle: "Quest", keys: ["crown", "diamond", "heart", "sword", "shield", "potion", "key", "chest"]),
        AgentPixelCategory(id: "weather", titleKey: "ios_agent_avatar_group_weather", fallbackTitle: "Weather", keys: ["sun", "cloud", "bolt", "umbrella", "rainbow", "snowman", "raincloud", "partlysunny"]),
        AgentPixelCategory(id: "plants", titleKey: "ios_agent_avatar_group_plants", fallbackTitle: "Plants", keys: ["tree", "mushroom", "cactus", "tulip", "sunflower", "pine", "leaf", "sprout"]),
        AgentPixelCategory(id: "spooky", titleKey: "ios_agent_avatar_group_spooky", fallbackTitle: "Spooky", keys: ["ghost", "skull", "eye", "flame", "pumpkin", "bat", "wizard", "spider"]),
    ]
}

private extension String {
    var nonEmptyTrimmed: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
