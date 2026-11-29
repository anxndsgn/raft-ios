import Foundation

// MARK: Computers (§22) wire models

/// `GET servers/{id}/machines` response envelope.
struct ComputersListResponse: Sendable, Equatable, Decodable {
    var machines: [ComputerMachine]
    var latestComputerVersion: String?
    var latestComputerReleaseNotes: String?

    private enum CodingKeys: String, CodingKey {
        case machines, items, latestComputerVersion, latestComputerReleaseNotes
    }

    init(machines: [ComputerMachine] = [], latestComputerVersion: String? = nil, latestComputerReleaseNotes: String? = nil) {
        self.machines = machines
        self.latestComputerVersion = latestComputerVersion
        self.latestComputerReleaseNotes = latestComputerReleaseNotes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let list: [ComputerMachine] = c.lenientArray(.machines)
        machines = list.isEmpty ? c.lenientArray(.items) : list
        latestComputerVersion = c.lenient(.latestComputerVersion)
        latestComputerReleaseNotes = c.lenient(.latestComputerReleaseNotes)
    }
}

/// The person recorded as a computer's owner (`owner` on a machine row; nil = Public).
struct ComputerOwner: Sendable, Hashable, Decodable {
    var id: String
    var name: String?
    var displayName: String?
    var avatarUrl: String?
    var gravatarHash: String?

    private enum CodingKeys: String, CodingKey { case id, name, displayName, avatarUrl, gravatarHash }

    init(id: String, name: String? = nil, displayName: String? = nil, avatarUrl: String? = nil, gravatarHash: String? = nil) {
        self.id = id
        self.name = name
        self.displayName = displayName
        self.avatarUrl = avatarUrl
        self.gravatarHash = gravatarHash
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.requiredId(.id)
        name = c.lenient(.name)
        displayName = c.lenient(.displayName)
        avatarUrl = c.lenient(.avatarUrl)
        gravatarHash = c.lenient(.gravatarHash)
    }

    var visibleName: String {
        [displayName, name].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? id
    }

    /// The `@handle` shown beside the name in the detail info card.
    var handle: String? {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return name.hasPrefix("@") ? name : "@\(name)"
    }
}

/// Disk or memory reading (`diskStatus` / `memoryStatus`, present only while online).
struct ComputerResourceStatus: Sendable, Hashable, Decodable {
    var availableBytes: Int64
    var totalBytes: Int64

    private enum CodingKeys: String, CodingKey { case availableBytes, totalBytes }

    init(availableBytes: Int64, totalBytes: Int64) {
        self.availableBytes = availableBytes
        self.totalBytes = totalBytes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let avail = c.flexibleInt64(.availableBytes),
              let total = c.flexibleInt64(.totalBytes),
              total > 0, avail >= 0, avail <= total else {
            throw DecodingError.dataCorruptedError(forKey: .totalBytes, in: c, debugDescription: "invalid resource status")
        }
        availableBytes = avail
        totalBytes = total
    }

    var usedBytes: Int64 { max(0, totalBytes - availableBytes) }

    /// Fraction used in `0...1`.
    var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(usedBytes) / Double(totalBytes)))
    }

    /// Rounded percentage used (`0...100`).
    var usedPercent: Int {
        Int((usedFraction * 100).rounded())
    }

    /// Free fraction in `0...1`.
    var freeFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(availableBytes) / Double(totalBytes)))
    }

    /// Spec §22.2.4 / §22.3.4: available < 10% (i.e. used >= 90%).
    var isLowDisk: Bool {
        freeFraction < 0.10
    }
}

/// Per-machine broadcast policy (`computerBroadcastPolicy`).
struct ComputerBroadcastPolicy: Sendable, Hashable, Decodable {
    var eligibility: String?
    var targetVersion: String?
    var targetRole: String?
    var migrationClass: String?
    var policyRevision: String?
    var reasonCode: String?

    private enum CodingKeys: String, CodingKey {
        case eligibility, targetVersion, targetRole, migrationClass, policyRevision, reasonCode
    }

    init(
        eligibility: String? = nil,
        targetVersion: String? = nil,
        targetRole: String? = nil,
        migrationClass: String? = nil,
        policyRevision: String? = nil,
        reasonCode: String? = nil
    ) {
        self.eligibility = eligibility
        self.targetVersion = targetVersion
        self.targetRole = targetRole
        self.migrationClass = migrationClass
        self.policyRevision = policyRevision
        self.reasonCode = reasonCode
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        eligibility = c.lenient(.eligibility)
        targetVersion = c.lenient(.targetVersion)
        targetRole = c.lenient(.targetRole)
        migrationClass = c.lenient(.migrationClass)
        policyRevision = c.lenient(.policyRevision)
        reasonCode = c.lenient(.reasonCode)
    }
}

/// Server version floor verdict (`versionGate`). Non-nil when below floor.
struct ComputerVersionGate: Sendable, Hashable, Decodable {
    var status: String?
    var action: String?
    var tier: String?
    var requiredVersion: String?
    var minVersion: String?
    var reason: String?

    private enum CodingKeys: String, CodingKey {
        case status, action, tier, requiredVersion, minVersion, reason
    }

    init(status: String? = nil, action: String? = nil, tier: String? = nil, requiredVersion: String? = nil, minVersion: String? = nil, reason: String? = nil) {
        self.status = status
        self.action = action
        self.tier = tier
        self.requiredVersion = requiredVersion
        self.minVersion = minVersion
        self.reason = reason
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = c.lenient(.status)
        action = c.lenient(.action)
        tier = c.lenient(.tier)
        requiredVersion = c.lenient(.requiredVersion)
        minVersion = c.lenient(.minVersion)
        reason = c.lenient(.reason)
    }

    /// True when the version gate demands a manual reinstall (`reinstall` / `blocked`).
    var requiresReinstall: Bool {
        let values = [action, tier, status, reason].compactMap { $0?.lowercased() }
        if values.contains(where: { $0.contains("reinstall") || $0 == "blocked" || $0 == "too_old" }) {
            return true
        }
        return false
    }
}

/// Whether the systemd scope allows remote upgrades (`upgradeScope`).
struct ComputerUpgradeScope: Sendable, Hashable, Decodable {
    var ok: Bool?
    var reason: String?

    private enum CodingKeys: String, CodingKey { case ok, reason }

    init(ok: Bool? = nil, reason: String? = nil) {
        self.ok = ok
        self.reason = reason
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = c.lenient(.ok)
        reason = c.lenient(.reason)
    }
}

/// Advisory hint that the installer state needs a repair run (`installerRepairHint`).
struct ComputerInstallerRepairHint: Sendable, Hashable, Decodable {
    var reason: String?

    private enum CodingKeys: String, CodingKey { case reason }

    init(reason: String? = nil) { self.reason = reason }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        reason = c.lenient(.reason)
    }
}

/// Latest remote upgrade request (`upgradeRequest` on a machine or in `machine:upgrade-request`).
struct ComputerUpgradeRequest: Sendable, Hashable, Decodable, Identifiable {
    var id: String
    var targetVersion: String
    var requestedAt: String?
    /// `"pending"`, `"succeeded"`, `"failed"`, `"timed_out"`, `"no_response"`, `"cancelled"`, etc.
    var state: String
    var observedVersion: String?
    var reason: String?
    var resolvedAt: String?
    var failureHint: String?
    var deadlineAt: String?
    /// `"draining"` or `"installing"` while pending.
    var phase: String?
    var drainingAgentIds: [String]?
    var drainDeadlineAt: String?
    var autoRetry: Bool?
    var autoRetryOfRequestId: String?

    private enum CodingKeys: String, CodingKey {
        case id, targetVersion, requestedAt, state, observedVersion, reason, resolvedAt
        case failureHint, deadlineAt, phase, drainingAgentIds, drainDeadlineAt, autoRetry, autoRetryOfRequestId
    }

    init(
        id: String,
        targetVersion: String,
        requestedAt: String? = nil,
        state: String,
        observedVersion: String? = nil,
        reason: String? = nil,
        resolvedAt: String? = nil,
        failureHint: String? = nil,
        deadlineAt: String? = nil,
        phase: String? = nil,
        drainingAgentIds: [String]? = nil,
        drainDeadlineAt: String? = nil,
        autoRetry: Bool? = nil,
        autoRetryOfRequestId: String? = nil
    ) {
        self.id = id
        self.targetVersion = targetVersion
        self.requestedAt = requestedAt
        self.state = state
        self.observedVersion = observedVersion
        self.reason = reason
        self.resolvedAt = resolvedAt
        self.failureHint = failureHint
        self.deadlineAt = deadlineAt
        self.phase = phase
        self.drainingAgentIds = drainingAgentIds
        self.drainDeadlineAt = drainDeadlineAt
        self.autoRetry = autoRetry
        self.autoRetryOfRequestId = autoRetryOfRequestId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenient(.id) ?? UUID().uuidString
        targetVersion = c.lenient(.targetVersion) ?? ""
        requestedAt = c.timestamp(.requestedAt)
        state = c.lenient(.state) ?? ""
        observedVersion = c.lenient(.observedVersion)
        reason = c.lenient(.reason)
        resolvedAt = c.timestamp(.resolvedAt)
        failureHint = c.lenient(.failureHint)
        deadlineAt = c.timestamp(.deadlineAt)
        phase = c.lenient(.phase)
        drainingAgentIds = c.lenient(.drainingAgentIds)
        drainDeadlineAt = c.timestamp(.drainDeadlineAt)
        autoRetry = c.lenient(.autoRetry)
        autoRetryOfRequestId = c.lenient(.autoRetryOfRequestId)
    }

    var isPending: Bool { state.lowercased() == "pending" }
    var isSucceeded: Bool {
        switch state.lowercased() {
        case "done", "succeeded_late", "succeeded", "completed", "applied":
            return true
        default:
            return false
        }
    }
    var isFailed: Bool {
        switch state.lowercased() {
        case "failed", "no_response", "timed_out":
            return true
        default:
            return false
        }
    }

    /// True iff this request failed and the machine is still strictly below `targetVersion`.
    func isOutcomeStillTrue(currentVersion: String?) -> Bool {
        guard isFailed else { return false }
        guard let current = ComputerSemver.parse(currentVersion),
              let target = ComputerSemver.parse(targetVersion) else {
            return false
        }
        return current < target
    }

    var deadlineDate: Date? { RaftDate.parse(deadlineAt) }
}

/// Semver parser and comparator matching `packages/shared/src/index.ts:compareComputerVersions`.
struct ComputerSemver: Sendable, Equatable, Comparable {
    let major: Int
    let minor: Int
    let patch: Int
    let prerelease: [String]

    static func parse(_ raw: String?) -> ComputerSemver? {
        guard let raw else { return nil }
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)[...]
        guard !text.isEmpty else { return nil }
        if text.first == "v" || text.first == "V" {
            text = text.dropFirst()
        }
        if let plus = text.firstIndex(of: "+") {
            text = text[..<plus]
        }
        let core: Substring
        let prerelease: [String]
        if let dash = text.firstIndex(of: "-") {
            core = text[..<dash]
            let pre = text[text.index(after: dash)...]
            guard !pre.isEmpty else { return nil }
            let parts = pre.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.allSatisfy({ !$0.isEmpty }) else { return nil }
            prerelease = parts.map(String.init)
        } else {
            core = text
            prerelease = []
        }

        let coreParts = core.split(separator: ".", omittingEmptySubsequences: false)
        guard coreParts.count == 3,
              let major = parseNonNegativeDigits(coreParts[0]),
              let minor = parseNonNegativeDigits(coreParts[1]),
              let patch = parseNonNegativeDigits(coreParts[2]) else {
            return nil
        }
        return ComputerSemver(major: major, minor: minor, patch: patch, prerelease: prerelease)
    }

    static func compare(_ lhs: String?, _ rhs: String?) -> Int? {
        guard let a = parse(lhs), let b = parse(rhs) else { return nil }
        if a < b { return -1 }
        if a > b { return 1 }
        return 0
    }

    static func < (lhs: ComputerSemver, rhs: ComputerSemver) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        switch (lhs.prerelease.isEmpty, rhs.prerelease.isEmpty) {
        case (true, true): return false
        case (true, false): return false
        case (false, true): return true
        case (false, false):
            for (a, b) in zip(lhs.prerelease, rhs.prerelease) {
                if a == b { continue }
                let aNum = parseNonNegativeDigits(a[...])
                let bNum = parseNonNegativeDigits(b[...])
                switch (aNum, bNum) {
                case let (x?, y?):
                    if x != y { return x < y }
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    return a.utf8.lexicographicallyPrecedes(b.utf8)
                }
            }
            return lhs.prerelease.count < rhs.prerelease.count
        }
    }

    private static func parseNonNegativeDigits(_ slice: Substring) -> Int? {
        guard !slice.isEmpty, slice.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return nil }
        return Int(slice)
    }
}

/// One item in `attention.items[]`.
struct ComputerAttentionItem: Sendable, Hashable, Decodable {
    /// Present for admins/controllers; nil for regular members viewing someone else's computer.
    var code: String?
    /// Runtime id or resource name when relevant (e.g. `"claude"`, `"codex"`).
    var resource: String?
    /// `"server_admin"`, `"computer_owner"`, `"agent_owner"`.
    var actor: String?
    var actorName: String?
    /// `"sign_in"`, `"verify_account"`, `"update_computer"`, `"fix"`.
    var action: String?
    var agentIds: [String]?
    var agentCount: Int?

    private enum CodingKeys: String, CodingKey {
        case code, resource, actor, actorName, action, agentIds, agentCount
    }

    init(
        code: String? = nil,
        resource: String? = nil,
        actor: String? = nil,
        actorName: String? = nil,
        action: String? = nil,
        agentIds: [String]? = nil,
        agentCount: Int? = nil
    ) {
        self.code = code
        self.resource = resource
        self.actor = actor
        self.actorName = actorName
        self.action = action
        self.agentIds = agentIds
        self.agentCount = agentCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = c.lenient(.code)
        resource = c.lenient(.resource)
        actor = c.lenient(.actor)
        actorName = c.lenient(.actorName)
        action = c.lenient(.action)
        agentIds = c.lenient(.agentIds)
        agentCount = c.lenient(.agentCount)
    }
}

/// Readiness attention summary (`attention` on a machine row).
struct ComputerAttention: Sendable, Hashable, Decodable {
    var count: Int
    var items: [ComputerAttentionItem]
    var waitingAgents: Int
    /// Earliest quota reset time in epoch milliseconds.
    var waitingUntil: Int64?

    private enum CodingKeys: String, CodingKey { case count, items, waitingAgents, waitingUntil }

    init(count: Int = 0, items: [ComputerAttentionItem] = [], waitingAgents: Int = 0, waitingUntil: Int64? = nil) {
        self.count = count
        self.items = items
        self.waitingAgents = waitingAgents
        self.waitingUntil = waitingUntil
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = c.lenientArray(.items)
        count = c.lenient(.count) ?? items.count
        waitingAgents = c.lenient(.waitingAgents) ?? 0
        waitingUntil = c.flexibleInt64(.waitingUntil)
    }

    var waitingUntilDate: Date? {
        guard let waitingUntil, waitingUntil > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(waitingUntil) / 1000)
    }
}

/// Full wire model of a computer from `GET servers/{id}/machines`.
struct ComputerMachine: Sendable, Hashable, Decodable, Identifiable {
    var id: String
    var serverId: String?
    var name: String?
    var description: String?
    /// `"online"` or `"offline"`.
    var status: String
    var statusVersion: Int
    var runtimes: [String]
    var runtimeVersions: [String: String]
    var hostname: String?
    var os: String?
    var osRelease: String?
    var deviceClass: String?
    var hostProvider: String?
    var lastHeartbeat: String?
    var daemonVersion: String?
    var computerVersion: String?
    var isComputer: Bool
    var ownerUserId: String?
    var computerAttachedByCurrentUser: Bool
    var controlledByCurrentUser: Bool
    var agentCount: Int
    var diskStatus: ComputerResourceStatus?
    var memoryStatus: ComputerResourceStatus?
    var owner: ComputerOwner?
    var versionGate: ComputerVersionGate?
    var computerUpgradeAvailable: Bool?
    var computerBroadcastPolicy: ComputerBroadcastPolicy?
    var installerRepairHint: ComputerInstallerRepairHint?
    var upgradeScope: ComputerUpgradeScope?
    var upgradeRequest: ComputerUpgradeRequest?
    var remoteUpgradeSupported: Bool?
    var attention: ComputerAttention?

    private enum CodingKeys: String, CodingKey {
        case id, serverId, name, description, status, statusVersion, runtimes, runtimeVersions
        case hostname, os, osRelease, deviceClass, hostProvider, lastHeartbeat
        case daemonVersion, computerVersion, isComputer, ownerUserId
        case computerAttachedByCurrentUser, controlledByCurrentUser, agentCount
        case diskStatus, memoryStatus, owner, versionGate
        case computerUpgradeAvailable, computerBroadcastPolicy, installerRepairHint
        case upgradeScope, upgradeRequest, remoteUpgradeSupported, attention
    }

    init(
        id: String,
        serverId: String? = nil,
        name: String? = nil,
        description: String? = nil,
        status: String = "offline",
        statusVersion: Int = 0,
        runtimes: [String] = [],
        runtimeVersions: [String: String] = [:],
        hostname: String? = nil,
        os: String? = nil,
        osRelease: String? = nil,
        deviceClass: String? = nil,
        hostProvider: String? = nil,
        lastHeartbeat: String? = nil,
        daemonVersion: String? = nil,
        computerVersion: String? = nil,
        isComputer: Bool = true,
        ownerUserId: String? = nil,
        computerAttachedByCurrentUser: Bool = false,
        controlledByCurrentUser: Bool = false,
        agentCount: Int = 0,
        diskStatus: ComputerResourceStatus? = nil,
        memoryStatus: ComputerResourceStatus? = nil,
        owner: ComputerOwner? = nil,
        versionGate: ComputerVersionGate? = nil,
        computerUpgradeAvailable: Bool? = nil,
        computerBroadcastPolicy: ComputerBroadcastPolicy? = nil,
        installerRepairHint: ComputerInstallerRepairHint? = nil,
        upgradeScope: ComputerUpgradeScope? = nil,
        upgradeRequest: ComputerUpgradeRequest? = nil,
        remoteUpgradeSupported: Bool? = nil,
        attention: ComputerAttention? = nil
    ) {
        self.id = id
        self.serverId = serverId
        self.name = name
        self.description = description
        self.status = status
        self.statusVersion = statusVersion
        self.runtimes = runtimes
        self.runtimeVersions = runtimeVersions
        self.hostname = hostname
        self.os = os
        self.osRelease = osRelease
        self.deviceClass = deviceClass
        self.hostProvider = hostProvider
        self.lastHeartbeat = lastHeartbeat
        self.daemonVersion = daemonVersion
        self.computerVersion = computerVersion
        self.isComputer = isComputer
        self.ownerUserId = ownerUserId
        self.computerAttachedByCurrentUser = computerAttachedByCurrentUser
        self.controlledByCurrentUser = controlledByCurrentUser
        self.agentCount = agentCount
        self.diskStatus = diskStatus
        self.memoryStatus = memoryStatus
        self.owner = owner
        self.versionGate = versionGate
        self.computerUpgradeAvailable = computerUpgradeAvailable
        self.computerBroadcastPolicy = computerBroadcastPolicy
        self.installerRepairHint = installerRepairHint
        self.upgradeScope = upgradeScope
        self.upgradeRequest = upgradeRequest
        self.remoteUpgradeSupported = remoteUpgradeSupported
        self.attention = attention
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.requiredId(.id)
        serverId = c.lenient(.serverId)
        name = c.lenient(.name)
        description = c.lenient(.description)
        status = c.lenient(.status) ?? "offline"
        statusVersion = c.lenient(.statusVersion) ?? 0
        runtimes = c.lenientArray(.runtimes)
        runtimeVersions = c.lenient(.runtimeVersions) ?? [:]
        hostname = c.lenient(.hostname)
        os = c.lenient(.os)
        osRelease = c.lenient(.osRelease)
        deviceClass = c.lenient(.deviceClass)
        hostProvider = c.lenient(.hostProvider)
        lastHeartbeat = c.timestamp(.lastHeartbeat)
        daemonVersion = c.lenient(.daemonVersion)
        computerVersion = c.lenient(.computerVersion)
        isComputer = c.lenient(.isComputer) ?? false
        ownerUserId = c.lenient(.ownerUserId)
        computerAttachedByCurrentUser = c.lenient(.computerAttachedByCurrentUser) ?? false
        controlledByCurrentUser = c.lenient(.controlledByCurrentUser) ?? false
        agentCount = c.lenient(.agentCount) ?? 0
        diskStatus = c.lenient(.diskStatus)
        memoryStatus = c.lenient(.memoryStatus)
        owner = c.lenient(.owner)
        versionGate = c.lenient(.versionGate)
        computerUpgradeAvailable = c.lenient(.computerUpgradeAvailable)
        computerBroadcastPolicy = c.lenient(.computerBroadcastPolicy)
        installerRepairHint = c.lenient(.installerRepairHint)
        upgradeScope = c.lenient(.upgradeScope)
        upgradeRequest = c.lenient(.upgradeRequest)
        remoteUpgradeSupported = c.lenient(.remoteUpgradeSupported)
        attention = c.lenient(.attention)
    }

    var isOnline: Bool { status.lowercased() == "online" }

    var visibleName: String {
        [name, hostname].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? id
    }

    var lastHeartbeatDate: Date? { RaftDate.parse(lastHeartbeat) }

    /// The client version shown in the info card (`computerVersion ?? daemonVersion`).
    var displayVersion: String? {
        let raw = [computerVersion, daemonVersion].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        return raw
    }

    /// SF Symbol for the device tile (§22.2.3, §22.9).
    var deviceSymbol: String {
        let kind = deviceClass?.lowercased()
        if kind == "laptop" { return "laptopcomputer" }
        if kind == "server" || kind == "cloud" { return "server.rack" }
        if let provider = hostProvider?.trimmingCharacters(in: .whitespacesAndNewlines), !provider.isEmpty {
            return "server.rack"
        }
        return "desktopcomputer"
    }

    /// Human-readable OS label (`osRelease` if present, else platform mapped from `os`).
    var osDisplayName: String? {
        if let release = osRelease?.trimmingCharacters(in: .whitespacesAndNewlines), !release.isEmpty {
            return release
        }
        guard let raw = os?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        switch raw.lowercased() {
        case "darwin", "macos": return "macOS"
        case "win32", "win", "windows": return "Windows"
        case "linux": return "Linux"
        default: return raw
        }
    }

    /// Hero subtitle: `{osDisplayName} · {hostname}` (§22.3.2).
    var heroSubtitle: String? {
        let host = hostname?.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = [osDisplayName, host?.isEmpty == false ? host : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

// MARK: Runtime auth & upgrade responses

struct ComputerRuntimeAuthAccount: Sendable, Hashable, Decodable {
    var maskedLabel: String?
    var planLabel: String?
    var methodLabel: String?

    private enum CodingKeys: String, CodingKey { case maskedLabel, planLabel, methodLabel }

    init(maskedLabel: String? = nil, planLabel: String? = nil, methodLabel: String? = nil) {
        self.maskedLabel = maskedLabel
        self.planLabel = planLabel
        self.methodLabel = methodLabel
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        maskedLabel = c.lenient(.maskedLabel)
        planLabel = c.lenient(.planLabel)
        methodLabel = c.lenient(.methodLabel)
    }
}

struct ComputerRuntimeAuthEntry: Sendable, Hashable, Decodable {
    /// `"logged_in"`, `"logged_out"`, `"unknown"`, `"unavailable"`.
    var kind: String
    var account: ComputerRuntimeAuthAccount?
    var reason: String?

    private enum CodingKeys: String, CodingKey { case kind, account, reason }

    init(kind: String, account: ComputerRuntimeAuthAccount? = nil, reason: String? = nil) {
        self.kind = kind
        self.account = account
        self.reason = reason
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = c.lenient(.kind) ?? "unknown"
        account = c.lenient(.account)
        reason = c.lenient(.reason)
    }
}

struct ComputerRuntimeUpdateCheck: Sendable, Hashable, Decodable {
    /// `"ok"` or `"unavailable"`.
    var kind: String
    var installed: String?
    var latest: String?
    var updateAvailable: Bool
    var reason: String?

    private enum CodingKeys: String, CodingKey { case kind, installed, latest, updateAvailable, reason }

    init(kind: String = "ok", installed: String? = nil, latest: String? = nil, updateAvailable: Bool = false, reason: String? = nil) {
        self.kind = kind
        self.installed = installed
        self.latest = latest
        self.updateAvailable = updateAvailable
        self.reason = reason
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = c.lenient(.kind) ?? "unavailable"
        installed = c.lenient(.installed)
        latest = c.lenient(.latest)
        updateAvailable = c.lenient(.updateAvailable) ?? false
        reason = c.lenient(.reason)
    }
}

/// `GET servers/{id}/machines/{mid}/runtime-auth`
struct ComputerRuntimeAuthResponse: Sendable, Equatable, Decodable {
    var statusByRuntime: [String: ComputerRuntimeAuthEntry]
    var availability: String?
    var canAct: Bool
    var runtimeUpgrade: Bool
    var upgradableRuntimes: [String]
    var runtimeUpdates: [String: ComputerRuntimeUpdateCheck]

    private enum CodingKeys: String, CodingKey {
        case status, availability, canAct, runtimeUpgrade, upgradableRuntimes, runtimeUpdates
    }

    init(
        statusByRuntime: [String: ComputerRuntimeAuthEntry] = [:],
        availability: String? = nil,
        canAct: Bool = false,
        runtimeUpgrade: Bool = false,
        upgradableRuntimes: [String] = [],
        runtimeUpdates: [String: ComputerRuntimeUpdateCheck] = [:]
    ) {
        self.statusByRuntime = statusByRuntime
        self.availability = availability
        self.canAct = canAct
        self.runtimeUpgrade = runtimeUpgrade
        self.upgradableRuntimes = upgradableRuntimes
        self.runtimeUpdates = runtimeUpdates
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        availability = c.lenient(.availability)
        canAct = c.lenient(.canAct) ?? false
        runtimeUpgrade = c.lenient(.runtimeUpgrade) ?? false
        upgradableRuntimes = c.lenientArray(.upgradableRuntimes)
        runtimeUpdates = c.lenient(.runtimeUpdates) ?? [:]
        // `status` is `{ runtimes: { claude: { kind: ... } } }` or a bare dictionary.
        if let raw = c.lenient(.status, as: JSONValue.self) {
            let map = raw["runtimes"]?.objectValue ?? raw.objectValue ?? [:]
            var parsed: [String: ComputerRuntimeAuthEntry] = [:]
            for (key, value) in map {
                if let entry = try? value.decode(ComputerRuntimeAuthEntry.self) {
                    parsed[key] = entry
                }
            }
            statusByRuntime = parsed
        } else {
            statusByRuntime = [:]
        }
    }
}

/// One usage window inside `GET servers/{id}/machines/{mid}/runtime-account-usage/{provider}`.
struct ComputerRuntimeUsageWindow: Sendable, Hashable, Decodable, Identifiable {
    var id: String
    var label: String
    /// `"ok"`, `"limit_reached"`, `"parse_unavailable"`.
    var status: String
    var usedRatio: Double?
    var resetsAt: String?

    private enum CodingKeys: String, CodingKey { case id, label, status, usedRatio, resetsAt }

    init(id: String, label: String, status: String = "ok", usedRatio: Double? = nil, resetsAt: String? = nil) {
        self.id = id
        self.label = label
        self.status = status
        self.usedRatio = usedRatio
        self.resetsAt = resetsAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenient(.id) ?? UUID().uuidString
        label = c.lenient(.label) ?? ""
        status = c.lenient(.status) ?? "ok"
        usedRatio = c.lenient(.usedRatio)
        resetsAt = c.timestamp(.resetsAt)
    }

    var isLimitReached: Bool {
        status.lowercased() == "limit_reached" || (usedRatio ?? 0) >= 1.0
    }

    var usedPercent: Int? {
        guard let usedRatio else { return nil }
        return Int((min(1, max(0, usedRatio)) * 100).rounded())
    }

    var resetsAtDate: Date? { RaftDate.parse(resetsAt) }
}

struct ComputerRuntimeUsageAccount: Sendable, Hashable, Decodable {
    var accountKey: String?
    var maskedLabel: String?
    var planLabel: String?
    var displayName: String?
    var health: String?
    var windows: [ComputerRuntimeUsageWindow]

    private enum CodingKeys: String, CodingKey {
        case accountKey, maskedLabel, planLabel, displayName, health, windows
    }

    init(accountKey: String? = nil, maskedLabel: String? = nil, planLabel: String? = nil, displayName: String? = nil, health: String? = nil, windows: [ComputerRuntimeUsageWindow] = []) {
        self.accountKey = accountKey
        self.maskedLabel = maskedLabel
        self.planLabel = planLabel
        self.displayName = displayName
        self.health = health
        self.windows = windows
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accountKey = c.lenient(.accountKey)
        maskedLabel = c.lenient(.maskedLabel)
        planLabel = c.lenient(.planLabel)
        displayName = c.lenient(.displayName)
        health = c.lenient(.health)
        windows = c.lenientArray(.windows)
    }
}

struct ComputerRuntimeUsageSnapshot: Sendable, Equatable, Decodable {
    var provider: String?
    var collectedAt: String?
    var accounts: [ComputerRuntimeUsageAccount]

    private enum CodingKeys: String, CodingKey { case provider, collectedAt, accounts }

    init(provider: String? = nil, collectedAt: String? = nil, accounts: [ComputerRuntimeUsageAccount] = []) {
        self.provider = provider
        self.collectedAt = collectedAt
        self.accounts = accounts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = c.lenient(.provider)
        collectedAt = c.timestamp(.collectedAt)
        accounts = c.lenientArray(.accounts)
    }
}

/// `GET servers/{id}/machines/{mid}/runtime-account-usage/{provider}`
struct ComputerRuntimeUsageResponse: Sendable, Equatable, Decodable {
    var state: String
    var snapshot: ComputerRuntimeUsageSnapshot?

    private enum CodingKeys: String, CodingKey { case state, snapshot }

    init(state: String = "missing", snapshot: ComputerRuntimeUsageSnapshot? = nil) {
        self.state = state
        self.snapshot = snapshot
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        state = c.lenient(.state) ?? "missing"
        snapshot = c.lenient(.snapshot)
    }
}

/// `POST servers/{id}/machines/{mid}/computer/restart`
struct ComputerRestartResponse: Sendable, Equatable, Decodable {
    var ok: Bool?
    var action: String?
    var requestId: String?
    var operationId: String?
    var queued: Bool?

    private enum CodingKeys: String, CodingKey { case ok, action, requestId, operationId, queued }

    init(ok: Bool? = nil, action: String? = nil, requestId: String? = nil, operationId: String? = nil, queued: Bool? = nil) {
        self.ok = ok
        self.action = action
        self.requestId = requestId
        self.operationId = operationId
        self.queued = queued
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = c.lenient(.ok)
        action = c.lenient(.action)
        requestId = c.lenient(.requestId)
        operationId = c.lenient(.operationId)
        queued = c.lenient(.queued)
    }
}

/// `POST servers/{id}/machines/{mid}/computer/upgrade`
struct ComputerUpgradeResponse: Sendable, Equatable, Decodable {
    var upgradeRequest: ComputerUpgradeRequest?

    private enum CodingKeys: String, CodingKey { case upgradeRequest }

    init(upgradeRequest: ComputerUpgradeRequest? = nil) {
        self.upgradeRequest = upgradeRequest
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        upgradeRequest = c.lenient(.upgradeRequest)
    }
}

/// `POST servers/{id}/machines/{mid}/runtimes/{runtime}/upgrade` → `{ result: ... }`
enum ComputerRuntimeUpgradeResult: Sendable, Equatable {
    case upgraded(from: String?, to: String?)
    case current(version: String?)
    case unchanged(version: String?)
    case failed(exitCode: Int?)
    case unsupported(reason: String?)
    case notInstalled
    case error(code: String?)

    static func decode(from data: Data) -> ComputerRuntimeUpgradeResult {
        guard let root = JSONValue.parse(data) else { return .error(code: "decode") }
        let obj = root["result"] ?? root
        let kind = obj["kind"]?.stringValue?.lowercased() ?? ""
        switch kind {
        case "upgraded":
            return .upgraded(from: obj["from"]?.stringValue, to: obj["to"]?.stringValue)
        case "current":
            return .current(version: obj["version"]?.stringValue)
        case "unchanged":
            return .unchanged(version: obj["version"]?.stringValue)
        case "failed":
            let code = obj["exitCode"]?.int64Value.map(Int.init)
            return .failed(exitCode: code)
        case "unsupported":
            return .unsupported(reason: obj["reason"]?.stringValue)
        case "not_installed":
            return .notInstalled
        default:
            return .error(code: obj["code"]?.stringValue)
        }
    }
}

// MARK: Pure domain rules (permissions, attention, update eligibility, progress phase)

enum ComputerPermissions {
    /// `viewMachines`: owner, admin, member (everyone except guest).
    static func canViewMachines(serverRole: String?) -> Bool {
        guard let role = serverRole?.lowercased(), !role.isEmpty else { return true }
        return role != "guest"
    }

    /// `controlComputers` role (owner / admin).
    static func hasControlComputersRole(serverRole: String?) -> Bool {
        let role = serverRole?.lowercased()
        return role == "owner" || role == "admin"
    }

    /// Spec §22.6 & api-check #6: `capabilities.controlComputers || controlledByCurrentUser`.
    static func canControl(machine: ComputerMachine, serverRole: String?) -> Bool {
        hasControlComputersRole(serverRole: serverRole) || machine.controlledByCurrentUser
    }

    /// Whether action tiles (Restart / Update) can be offered for this machine.
    static func canAct(machine: ComputerMachine, serverRole: String?) -> Bool {
        machine.isOnline && machine.isComputer && canControl(machine: machine, serverRole: serverRole)
    }
}

/// Refusal codes from `POST /computer/upgrade`, matching web `upgradeRefusalFromCode`.
enum ComputerUpgradeRefusal: String, Sendable, Equatable {
    case webUpgradeOff = "web_upgrade_off"
    case tooOld = "too_old"
    case notAllowed = "not_allowed"
    case managedByDesktop = "managed_by_desktop"
    case systemService = "system_service"
    case unknown

    static func from(serverCode: String?) -> ComputerUpgradeRefusal {
        switch serverCode {
        case "remote_upgrade_disabled": return .webUpgradeOff
        case "computer_remote_upgrade_unsupported": return .tooOld
        case "computer_broadcast_not_eligible": return .notAllowed
        case "computer_managed_by_desktop": return .managedByDesktop
        case "scope_unavailable": return .systemService
        default: return .unknown
        }
    }
}

/// Decision order matching web `useComputerUpgradeCard.ts` (§22.3.3, api-check #5).
enum ComputerUpdateEligibility: Sendable, Equatable {
    case reinstall
    case upgrading(targetVersion: String)
    case managedByDesktop
    case manualUpgrade(targetVersion: String?)
    case systemService(targetVersion: String?)
    case oneClick(targetVersion: String)
    case upToDate

    static func evaluate(
        machine: ComputerMachine,
        latestComputerVersion: String? = nil,
        refusal: ComputerUpgradeRefusal? = nil,
        submittingVersion: String? = nil
    ) -> ComputerUpdateEligibility {
        // 1. versionGate reinstall
        if machine.versionGate?.requiresReinstall == true {
            return .reinstall
        }
        // 2. upgradeRequest in flight (or optimistic submit)
        if let req = machine.upgradeRequest, req.isPending {
            return .upgrading(targetVersion: req.targetVersion)
        }
        if let submittingVersion, !submittingVersion.isEmpty {
            return .upgrading(targetVersion: submittingVersion)
        }
        let policy = machine.computerBroadcastPolicy
        let reasonCode = policy?.reasonCode
        let availableVersion = policy?.targetVersion ?? latestComputerVersion

        // 3. managed_by_desktop
        if reasonCode == "managed_by_desktop" || refusal == .managedByDesktop {
            return .managedByDesktop
        }
        // 4. POST refusal
        if let refusal {
            switch refusal {
            case .systemService: return .systemService(targetVersion: availableVersion)
            case .notAllowed, .webUpgradeOff, .tooOld: return .manualUpgrade(targetVersion: availableVersion)
            case .managedByDesktop: return .managedByDesktop
            case .unknown: break
            }
        }
        // Determine whether an update is available at all
        let hasUpdate = machine.computerUpgradeAvailable == true
            || (machine.attention?.items.contains(where: { $0.code == "computer_update_available" || $0.code == "computer_update_required" || $0.action == "update_computer" }) ?? false)

        if !hasUpdate {
            return .upToDate
        }
        // 5. remoteUpgradeSupported == false
        if machine.remoteUpgradeSupported == false {
            return .manualUpgrade(targetVersion: availableVersion)
        }
        // 6. upgradeScope.ok == false → system service
        if machine.upgradeScope?.ok == false {
            return .systemService(targetVersion: availableVersion)
        }
        // 7. Broadcast gate / platform hold hides one-click
        if reasonCode == "platform_held" || reasonCode == "broadcast_gate_unavailable" || reasonCode == "broadcast_disabled" {
            return .manualUpgrade(targetVersion: availableVersion)
        }
        // 8. One-click when eligible with targetVersion
        if machine.computerUpgradeAvailable == true,
           policy?.eligibility == "eligible",
           let target = policy?.targetVersion, !target.isEmpty {
            return .oneClick(targetVersion: target)
        }
        return .manualUpgrade(targetVersion: availableVersion)
    }

    var oneClickTargetVersion: String? {
        if case .oneClick(let version) = self { return version }
        return nil
    }

    /// Whether the upgrade-failed banner should be shown on Computer Detail.
    static func shouldShowFailureBanner(
        machine: ComputerMachine,
        eligibility: ComputerUpdateEligibility,
        canControl: Bool
    ) -> Bool {
        guard canControl, let req = machine.upgradeRequest, req.isFailed else {
            return false
        }
        switch eligibility {
        case .upToDate, .upgrading, .managedByDesktop:
            return false
        case .oneClick, .manualUpgrade, .systemService, .reinstall:
            return req.isOutcomeStillTrue(currentVersion: machine.displayVersion)
        }
    }
}

/// Three-step progress bar for a pending Computer update (§22.5.1).
enum ComputerUpgradeStep: Sendable, Equatable {
    case finishWork(waitingAgents: Int)
    case install
    case reconnect

    /// 1-based step index for VoiceOver ("Step 1 of 3").
    var index: Int {
        switch self {
        case .finishWork: return 1
        case .install: return 2
        case .reconnect: return 3
        }
    }

    static func derive(request: ComputerUpgradeRequest, isOnline: Bool, sawOffline: Bool) -> ComputerUpgradeStep {
        if !isOnline || sawOffline {
            return .reconnect
        }
        switch request.phase?.lowercased() {
        case "draining":
            return .finishWork(waitingAgents: request.drainingAgentIds?.count ?? 0)
        case "installing":
            return .install
        default:
            return .install
        }
    }
}

/// Runtime display names & OAR id mapping (matches raft-source `AUTH_RUNTIME_BY_RAFT_RUNTIME`).
enum ComputerRuntimeInfo {
    static func authRuntimeId(for raftRuntimeId: String) -> String? {
        switch raftRuntimeId.lowercased() {
        case "claude", "claude-code": return "claude"
        case "codex": return "codex"
        case "kimi-sdk", "kimi", "kimi-code": return "kimi"
        case "qoder": return "qoder"
        case "qwen": return "qwen"
        case "antigravity": return "antigravity"
        case "pi": return "pi"
        case "grok": return "grok"
        case "opencode": return "opencode"
        case "dsh": return "dsh"
        default: return nil
        }
    }

    static let usageProviders: Set<String> = ["claude", "codex", "kimi", "grok", "antigravity"]

    static func usageProvider(for raftRuntimeId: String) -> String? {
        guard let authId = authRuntimeId(for: raftRuntimeId), usageProviders.contains(authId) else { return nil }
        return authId
    }

    static func displayName(for runtimeId: String) -> String {
        switch runtimeId.lowercased() {
        case "claude", "claude-code": return "Claude Code"
        case "codex": return "Codex"
        case "kimi", "kimi-sdk", "kimi-code": return "Kimi Code"
        case "qoder": return "Qoder"
        case "qwen": return "Qwen Code"
        case "antigravity": return "Antigravity"
        case "pi": return "Pi"
        case "grok": return "Grok Build"
        case "opencode": return "OpenCode"
        case "dsh": return "DeepSeek Harness"
        default: return runtimeId
        }
    }
}

/// Line 3 attention text for a computer row (§22.2.4, Camo final copy).
struct ComputerAttentionSummary: Sendable, Equatable {
    var primaryText: String
    /// Number of additional issues beyond the primary one (`+N`).
    var extraCount: Int

    var formattedLine: String {
        extraCount > 0 ? "\(primaryText) · +\(extraCount)" : primaryText
    }
}

enum ComputerAttentionResolver {
    static func needsAttention(machine: ComputerMachine, canControl: Bool) -> Bool {
        guard machine.isOnline else { return false }
        if (machine.attention?.count ?? 0) > 0 { return true }
        if machine.attention?.waitingUntilDate != nil { return true }
        if machine.versionGate?.requiresReinstall == true { return true }
        if canControl, machine.diskStatus?.isLowDisk == true { return true }
        return false
    }

    static func resolve(machine: ComputerMachine, canControl: Bool, now: Date = .now) -> ComputerAttentionSummary? {
        guard machine.isOnline else { return nil }
        let items = machine.attention?.items ?? []
        let lowDisk = canControl && machine.diskStatus?.isLowDisk == true
        let hasWaitingUntil = machine.attention?.waitingUntilDate != nil

        // Total count for "+N" suffix.
        var total = max(machine.attention?.count ?? 0, items.count)
        if lowDisk { total += 1 }
        if total == 0 && (hasWaitingUntil || machine.versionGate?.requiresReinstall == true) {
            total = 1
        }
        guard total > 0 else { return nil }

        let hasAnyCode = items.contains { $0.code != nil }
        let primary: String

        if hasAnyCode || machine.versionGate?.requiresReinstall == true || lowDisk || hasWaitingUntil {
            primary = resolveWithCodes(machine: machine, items: items, lowDisk: lowDisk, now: now)
        } else {
            primary = resolveMemberActionOnly(items: items)
        }
        return ComputerAttentionSummary(primaryText: primary, extraCount: max(0, total - 1))
    }

    private static func resolveWithCodes(machine: ComputerMachine, items: [ComputerAttentionItem], lowDisk: Bool, now: Date) -> String {
        // 1. computer_too_old or versionGate reinstall
        if machine.versionGate?.requiresReinstall == true || items.contains(where: { $0.code == "computer_too_old" }) {
            return L10n.t("ios_computer_attn_too_old", "Too old to run Agents")
        }
        // 2. computer_update_required
        if items.contains(where: { $0.code == "computer_update_required" }) {
            return L10n.t("ios_computer_attn_update_required", "Update required")
        }
        // 3. runtime_missing
        if let item = items.first(where: { $0.code == "runtime_missing" }) {
            let rt = item.resource.map(ComputerRuntimeInfo.displayName) ?? L10n.t("ios_agent_info_runtime", "Runtime")
            return L10n.f("ios_computer_attn_runtime_missing", "%1$@ not installed", rt)
        }
        // 4. verification_required
        if let item = items.first(where: { $0.code == "verification_required" }) {
            let rt = item.resource.map(ComputerRuntimeInfo.displayName) ?? L10n.t("ios_agent_info_runtime", "Runtime")
            return L10n.f("ios_computer_attn_verification_required", "%1$@ needs verification · on the web", rt)
        }
        // 5. action == sign_in
        if let item = items.first(where: { $0.action == "sign_in" }) {
            let rt = item.resource.map(ComputerRuntimeInfo.displayName) ?? L10n.t("ios_agent_info_runtime", "Runtime")
            return L10n.f("ios_computer_attn_signed_out", "%1$@ signed out", rt)
        }
        // 6. waitingUntil (quota used up)
        if let until = machine.attention?.waitingUntilDate {
            let rt = items.first(where: { $0.resource != nil })?.resource.map(ComputerRuntimeInfo.displayName)
                ?? machine.runtimes.first.map(ComputerRuntimeInfo.displayName)
                ?? L10n.t("ios_agent_info_runtime", "Runtime")
            let remaining = formatDuration(until.timeIntervalSince(now))
            return L10n.f("ios_computer_attn_used_up", "%1$@ used up · back in %2$@", rt, remaining)
        }
        // 7. Low disk (< 10% free)
        if lowDisk, let disk = machine.diskStatus {
            let free = ByteCountFormatter.string(fromByteCount: disk.availableBytes, countStyle: .file)
            return L10n.f("ios_computer_attn_low_disk", "Low disk · %1$@ free", free)
        }
        // 8. computer_update_available
        if items.contains(where: { $0.code == "computer_update_available" || $0.action == "update_computer" }) {
            return L10n.t("ios_computer_attn_update_available", "Update available")
        }
        return resolveMemberActionOnly(items: items)
    }

    private static func resolveMemberActionOnly(items: [ComputerAttentionItem]) -> String {
        if items.contains(where: { $0.action == "update_computer" }) {
            return L10n.t("ios_computer_attn_update_available", "Update available")
        }
        if let fix = items.first(where: { $0.action == "fix" }), let actorName = fix.actorName, !actorName.isEmpty {
            return L10n.f("ios_computer_attn_actor_can_fix", "Needs attention · %1$@ can fix it", actorName)
        }
        return L10n.t("ios_computer_group_attention", "Needs attention")
    }

    static func formatDuration(_ seconds: TimeInterval) -> String {
        let clamped = max(60, Int(seconds))
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        if hours > 0 && minutes > 0 {
            return "\(hours)h \(minutes)m"
        } else if hours > 0 {
            return "\(hours)h"
        }
        return "\(max(1, minutes))m"
    }
}
