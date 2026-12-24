import Foundation
import ImageIO
import Observation
import UIKit

// MARK: - APIError Helpers

extension APIError {
    var isArtifactsNotEnabled: Bool {
        status == 403 && serverCode == "ARTIFACTS_NOT_ENABLED"
    }

    var isSettledNotAvailable: Bool {
        status == 404 && serverCode == "SETTLED_NOT_AVAILABLE"
    }
}

// MARK: - Own Activity Request Tracker

/// Tracks client-minted `X-Raft-Client-Request-Id` tokens (60s TTL) so `activity:changed`
/// socket echoes triggered by this device's own writes don't force a redundant Activity reload.
@MainActor
final class OwnActivityRequestTracker {
    static let ttl: TimeInterval = 60

    private var entries: [String: Date] = [:]
    var now: () -> Date = { Date() }

    func mint() -> String {
        let id = UUID().uuidString.lowercased()
        record(id)
        return id
    }

    func record(_ requestId: String) {
        let stamp = now()
        prune(now: stamp)
        entries[requestId] = stamp
    }

    func contains(_ requestId: String) -> Bool {
        let stamp = now()
        prune(now: stamp)
        return entries[requestId] != nil
    }

    func clear() {
        entries.removeAll()
    }

    private func prune(now stamp: Date) {
        entries = entries.filter { stamp.timeIntervalSince($0.value) <= Self.ttl }
    }
}

// MARK: - ArtifactFeatureFlagStore

/// Server feature flags and app host discovery for Artifacts v1.
@MainActor
@Observable
final class ArtifactFeatureFlagStore {
    var isArtifactsEnabled: Bool = false {
        didSet {
            if isArtifactsEnabled != oldValue {
                onArtifactsEnabledChange?(isArtifactsEnabled)
            }
        }
    }
    var isEvaluated: Bool = false
    var appHosts: Set<String>

    private var settledFlagEnabled: Bool = false
    private var settledObserved: Bool = false
    private var settledForcedUnavailable: Bool = false

    /// True if `artifact_settled_v0` flag is enabled OR any loaded card had `settledKeyPresent`
    /// (persisted per `(accountId, serverId)`), unless `404 SETTLED_NOT_AVAILABLE` was observed.
    var isSettledEnabled: Bool {
        !settledForcedUnavailable && (settledFlagEnabled || settledObserved)
    }

    @ObservationIgnored private let api: RaftAPI
    @ObservationIgnored private let accountId: String
    @ObservationIgnored private let serverId: String
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let settledDefaultsKey: String
    @ObservationIgnored private let initialAppHosts: Set<String>
    @ObservationIgnored var onArtifactsEnabledChange: (@MainActor (Bool) -> Void)?

    init(
        api: RaftAPI,
        accountId: String,
        serverId: String,
        defaults: UserDefaults = .standard
    ) {
        self.api = api
        self.accountId = accountId
        self.serverId = serverId
        self.defaults = defaults
        self.settledDefaultsKey = "raft.artifacts.settledObserved.\(accountId).\(serverId)"

        var hosts: Set<String> = ["app.raft.build", "open.raft.build"]
        if let webHost = api.client.transport.environment().webURL.host?.lowercased(), !webHost.isEmpty {
            hosts.insert(webHost)
        }
        self.initialAppHosts = hosts
        self.appHosts = hosts
        self.settledObserved = defaults.bool(forKey: settledDefaultsKey)
    }

    func load() async {
        async let flagsResult = captureResult {
            try await self.api.evaluateFeatureFlags(
                serverId: self.serverId,
                keys: [
                    ArtifactFeatureFlags.workspaceArtifacts,
                    ArtifactFeatureFlags.artifactSettled,
                ]
            )
        }
        async let fetchedHosts = api.fetchAppHosts()

        let (result, hosts) = await (flagsResult, fetchedHosts)
        if !hosts.isEmpty {
            appHosts.formUnion(hosts.map { $0.lowercased() }.filter { !$0.isEmpty })
        }

        switch result {
        case .success(let flags):
            isArtifactsEnabled = flags[ArtifactFeatureFlags.workspaceArtifacts] ?? false
            settledFlagEnabled = flags[ArtifactFeatureFlags.artifactSettled] ?? false
            isEvaluated = true
        case .failure(let error):
            if let apiError = error as? APIError, apiError.isArtifactsNotEnabled {
                markArtifactsDisabled()
            } else {
                isEvaluated = true
            }
        }
    }

    func noteSettledKeyPresent(_ present: Bool) {
        guard present, !settledForcedUnavailable else { return }
        if !settledObserved {
            settledObserved = true
            defaults.set(true, forKey: settledDefaultsKey)
        }
    }

    func markArtifactsDisabled() {
        isArtifactsEnabled = false
        isEvaluated = true
    }

    func markSettledUnavailable() {
        settledForcedUnavailable = true
        settledObserved = false
        defaults.removeObject(forKey: settledDefaultsKey)
    }

    func clear() {
        isArtifactsEnabled = false
        isEvaluated = false
        settledFlagEnabled = false
        settledForcedUnavailable = false
        appHosts = initialAppHosts
    }
}

// MARK: - ArtifactSummaryStore

/// Coalesces batch summary lookups over a 10ms window (up to 50 refs/batch) with an in-memory
/// TTL cache (60s for `.ok`, 15s for `.unavailable`/`.deleted`, max 1000 entries).
@MainActor
@Observable
final class ArtifactSummaryStore {
    static let okTTL: TimeInterval = 60
    static let missTTL: TimeInterval = 15
    static let maxEntries = 1000
    static let maxBatchSize = 50
    static let coalesceDelay: Duration = .milliseconds(10)

    private(set) var answers: [String: ArtifactSummaryAnswer] = [:]

    @ObservationIgnored private let api: RaftAPI
    @ObservationIgnored private let serverId: String
    @ObservationIgnored private weak var flags: ArtifactFeatureFlagStore?
    @ObservationIgnored private var cachedAt: [String: Date] = [:]
    @ObservationIgnored private var lruOrder: [String] = []
    @ObservationIgnored private var pendingRefs: [String: ArtifactSummaryRef] = [:]
    @ObservationIgnored private var pendingOrder: [String] = []
    @ObservationIgnored private var inFlightKeys: Set<String> = []
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored var now: () -> Date = { Date() }

    init(api: RaftAPI, serverId: String, flags: ArtifactFeatureFlagStore? = nil) {
        self.api = api
        self.serverId = serverId
        self.flags = flags
    }

    func answer(for ref: ArtifactSummaryRef) -> ArtifactSummaryAnswer? {
        answers[ref.cacheKey]
    }

    func request(_ refs: [ArtifactSummaryRef]) {
        let stamp = now()
        var added = false
        for ref in refs {
            let key = ref.cacheKey
            if isFresh(key: key, at: stamp) || inFlightKeys.contains(key) || pendingRefs[key] != nil {
                continue
            }
            pendingRefs[key] = ref
            pendingOrder.append(key)
            added = true
        }
        guard added, flushTask == nil else { return }
        flushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.coalesceDelay)
            guard !Task.isCancelled, let self else { return }
            self.flushTask = nil
            await self.flushPending()
        }
    }

    func refresh(_ ref: ArtifactSummaryRef) async -> ArtifactSummaryAnswer {
        do {
            let fetched = try await api.artifactSummaries(serverId: serverId, refs: [ref])
            let resolved = fetched[ref]
                ?? fetched.first(where: { $0.key.cacheKey == ref.cacheKey })?.value
                ?? .unavailable
            store(answer: resolved, forKey: ref.cacheKey)
            return resolved
        } catch {
            if let apiError = error as? APIError, apiError.isArtifactsNotEnabled {
                flags?.markArtifactsDisabled()
                store(answer: .unavailable, forKey: ref.cacheKey)
                return .unavailable
            }
            return answers[ref.cacheKey] ?? .unavailable
        }
    }

    func updateCard(_ card: ArtifactCard) {
        if card.settledKeyPresent {
            flags?.noteSettledKeyPresent(true)
        }
        let targetId = card.canonicalId
        let stamp = now()
        for (key, answer) in answers {
            guard case .ok(var existing) = answer, existing.canonicalId == targetId else { continue }
            if key == targetId {
                answers[key] = .ok(card)
            } else {
                existing.title = card.title
                existing.updatedAt = card.updatedAt
                existing.latestVersion = card.latestVersion ?? max(existing.latestVersion ?? existing.version, card.version)
                existing.commentCount = card.commentCount
                existing.following = card.following
                existing.settled = card.settled
                existing.settledKeyPresent = existing.settledKeyPresent || card.settledKeyPresent
                existing.reopened = card.reopened
                existing.home = card.home
                existing.description = card.description
                answers[key] = .ok(existing)
            }
            cachedAt[key] = stamp
            touchLRU(key)
        }
    }

    func evict(canonicalId: String) {
        let keysToRemove = answers.keys.filter { key in
            if key == canonicalId || key.hasPrefix("\(canonicalId);") {
                return true
            }
            if case .ok(let card) = answers[key], card.canonicalId == canonicalId {
                return true
            }
            return false
        }
        guard !keysToRemove.isEmpty else { return }
        let removeSet = Set(keysToRemove)
        for key in removeSet {
            answers.removeValue(forKey: key)
            cachedAt.removeValue(forKey: key)
        }
        lruOrder.removeAll { removeSet.contains($0) }
    }

    func clear() {
        flushTask?.cancel()
        flushTask = nil
        pendingRefs.removeAll()
        pendingOrder.removeAll()
        inFlightKeys.removeAll()
        answers.removeAll()
        cachedAt.removeAll()
        lruOrder.removeAll()
    }

    private func flushPending() async {
        guard !pendingOrder.isEmpty else { return }
        let keys = pendingOrder
        let refsByKey = pendingRefs
        pendingOrder.removeAll()
        pendingRefs.removeAll()

        let batchRefs = keys.compactMap { refsByKey[$0] }
        var index = 0
        while index < batchRefs.count {
            let end = min(index + Self.maxBatchSize, batchRefs.count)
            let chunk = Array(batchRefs[index..<end])
            index = end
            let chunkKeys = chunk.map(\.cacheKey)
            for key in chunkKeys { inFlightKeys.insert(key) }
            defer {
                for key in chunkKeys { inFlightKeys.remove(key) }
            }

            do {
                let fetched = try await api.artifactSummaries(serverId: serverId, refs: chunk)
                var byCacheKey: [String: ArtifactSummaryAnswer] = [:]
                byCacheKey.reserveCapacity(fetched.count)
                for (ref, answer) in fetched {
                    byCacheKey[ref.cacheKey] = answer
                }
                let stamp = now()
                var nextAnswers = answers
                var settledSeen = false
                for ref in chunk {
                    let answer = byCacheKey[ref.cacheKey] ?? .unavailable
                    if case .ok(let card) = answer, card.settledKeyPresent {
                        settledSeen = true
                    }
                    let key = ref.cacheKey
                    nextAnswers[key] = answer
                    cachedAt[key] = stamp
                    touchLRU(key)
                }
                if settledSeen { flags?.noteSettledKeyPresent(true) }
                while lruOrder.count > Self.maxEntries {
                    let evicted = lruOrder.removeFirst()
                    nextAnswers.removeValue(forKey: evicted)
                    cachedAt.removeValue(forKey: evicted)
                }
                if nextAnswers != answers { answers = nextAnswers }
            } catch {
                if let apiError = error as? APIError, apiError.isArtifactsNotEnabled {
                    flags?.markArtifactsDisabled()
                    return
                }
            }
        }

        if !pendingOrder.isEmpty && flushTask == nil {
            flushTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.coalesceDelay)
                guard !Task.isCancelled, let self else { return }
                self.flushTask = nil
                await self.flushPending()
            }
        }
    }

    private func isFresh(key: String, at stamp: Date) -> Bool {
        guard let answer = answers[key], let storedAt = cachedAt[key] else { return false }
        let ttl: TimeInterval
        switch answer {
        case .ok: ttl = Self.okTTL
        case .deleted, .unavailable: ttl = Self.missTTL
        }
        return stamp.timeIntervalSince(storedAt) < ttl
    }

    #if DEBUG
    /// A preview's prepared card (`Batch2RenderPreview`).
    func debugSeed(_ card: ArtifactCard, for ref: ArtifactSummaryRef) { store(answer: .ok(card), forKey: ref.cacheKey) }
    #endif

    private func store(answer: ArtifactSummaryAnswer, forKey key: String) {
        if case .ok(let card) = answer, card.settledKeyPresent {
            flags?.noteSettledKeyPresent(true)
        }
        answers[key] = answer
        cachedAt[key] = now()
        touchLRU(key)
        trimIfNeeded()
    }

    private func touchLRU(_ key: String) {
        lruOrder.removeAll { $0 == key }
        lruOrder.append(key)
    }

    private func trimIfNeeded() {
        while lruOrder.count > Self.maxEntries {
            let evicted = lruOrder.removeFirst()
            answers.removeValue(forKey: evicted)
            cachedAt.removeValue(forKey: evicted)
        }
    }
}

// MARK: - ArtifactImageStore

/// In-memory image cache for Artifact screenshots and cover images, with 30s failure suppression.
/// Uses per-key `@Observable` slots + a cost-bounded `NSCache` + off-main-thread ImageIO downsampling
/// so loading one card never invalidates sibling cards and large images never stall scrolling.
@MainActor
final class ArtifactImageStore {
    enum FailureKind: Sendable, Equatable {
        case gone
        case transientFailure
    }

    @MainActor
    @Observable
    final class Slot {
        var revision: Int = 0
        var isLoading: Bool = false
    }

    static let failureSuppressionTTL: TimeInterval = 30
    static let maxCachedImages = 200

    private let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = maxCachedImages
        c.totalCostLimit = 64 * 1024 * 1024
        return c
    }()
    private var slots: [String: Slot] = [:]

    private let api: RaftAPI
    private let serverId: String
    private var failures: [String: (kind: FailureKind, at: Date)] = [:]
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    var now: () -> Date = { Date() }

    init(api: RaftAPI, serverId: String) {
        self.api = api
        self.serverId = serverId
    }

    private func slot(for key: String) -> Slot {
        if let existing = slots[key] { return existing }
        let created = Slot()
        slots[key] = created
        return created
    }

    static func screenshotKey(id: String, fileId: String) -> String {
        "screenshot:\(id):\(fileId)"
    }

    static func coverKey(id: String, path: String, version: Int) -> String {
        "cover:\(id):v\(version):\(path)"
    }

    func image(forKey key: String) -> UIImage? {
        _ = slot(for: key).revision
        return cache.object(forKey: key as NSString)
    }

    func isLoading(key: String) -> Bool {
        slot(for: key).isLoading
    }

    func failureKind(forKey key: String) -> FailureKind? {
        guard let failure = failures[key],
              now().timeIntervalSince(failure.at) < Self.failureSuppressionTTL else {
            return nil
        }
        return failure.kind
    }

    @discardableResult
    func loadScreenshot(id: String, fileId: String) async -> UIImage? {
        let key = Self.screenshotKey(id: id, fileId: fileId)
        return await load(key: key) { [api, serverId] in
            try await api.artifactScreenshotData(serverId: serverId, id: id, fileId: fileId)
        }
    }

    @discardableResult
    func loadCover(id: String, path: String, version: Int) async -> UIImage? {
        let key = Self.coverKey(id: id, path: path, version: version)
        return await load(key: key) { [api, serverId] in
            try await api.artifactCoverImageData(serverId: serverId, id: id, path: path, version: version)
        }
    }

    func clear() {
        for task in inFlight.values { task.cancel() }
        inFlight.removeAll()
        cache.removeAllObjects()
        for slot in slots.values {
            slot.isLoading = false
            slot.revision &+= 1
        }
        slots.removeAll()
        failures.removeAll()
    }

    private func load(key: String, fetch: @escaping @Sendable () async throws -> Data) async -> UIImage? {
        if let cached = cache.object(forKey: key as NSString) {
            return cached
        }
        if let failure = failures[key] {
            if now().timeIntervalSince(failure.at) < Self.failureSuppressionTTL {
                return nil
            }
            failures.removeValue(forKey: key)
        }
        if let existing = inFlight[key] {
            return await existing.value
        }

        let entry = slot(for: key)
        entry.isLoading = true
        let task = Task<UIImage?, Never> { @MainActor [weak self] in
            defer {
                if let self {
                    self.slots[key]?.isLoading = false
                    self.inFlight.removeValue(forKey: key)
                }
            }
            do {
                let data = try await fetch()
                guard !Task.isCancelled, let self else { return nil }
                // Decode and downsample off the main thread so large screenshots never stall scrolling.
                let image = await Task.detached(priority: .userInitiated) {
                    await RaftImageCache.decode(data, maxPixel: 1280)
                }.value
                guard !Task.isCancelled else { return nil }
                guard let image else {
                    self.failures[key] = (.transientFailure, self.now())
                    return nil
                }
                self.failures.removeValue(forKey: key)
                let cost = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
                self.cache.setObject(image, forKey: key as NSString, cost: max(1, cost))
                self.slot(for: key).revision &+= 1
                return image
            } catch {
                guard !Task.isCancelled, let self else { return nil }
                let kind: FailureKind
                if let apiError = error as? APIError,
                   let status = apiError.status,
                   status == 403 || status == 404 || status == 410 {
                    kind = .gone
                } else {
                    kind = .transientFailure
                }
                self.failures[key] = (kind, self.now())
                return nil
            }
        }
        inFlight[key] = task
        return await task.value
    }
}

// MARK: - ArtifactsHome Filter Enums

enum ArtifactsHomeViewMode: String, Codable, Sendable, Hashable {
    case grid
    case list
}

enum ArtifactsHomeStatusFilter: String, Codable, Sendable, Hashable, CaseIterable {
    case unsettled
    case all
    case settled
}

enum ArtifactsHomeLocationFilter: Equatable, Hashable, Codable, Sendable {
    case all
    case publicScope
    case serverScope
    case conversation(id: String, name: String, type: String)
}

enum ArtifactsHomeAuthorFilter: Equatable, Hashable, Codable, Sendable {
    case all
    /// `key` is `"user:<id>"` or `"agent:<id>"`.
    case actor(key: String, displayName: String)
}

// MARK: - ArtifactsHomeGrouping

/// Pure, testable grouping and settled-filter logic for the Artifacts Home screen.
enum ArtifactsHomeGrouping {
    static let adaptiveSplitThreshold = 8

    enum BucketKind: Equatable, Hashable, Sendable {
        case today
        case yesterday
        /// Start-of-day `Date` in the local calendar for a specific day within the recent window.
        case weekdayDate(Date)
        case thisWeek
        case lastWeek
        case earlier
    }

    struct DisplayRow: Equatable, Hashable, Sendable, Identifiable {
        let row: ArtifactDashboardRow
        let isDimmed: Bool

        var id: String { row.id }
    }

    struct DateGroup: Equatable, Hashable, Sendable, Identifiable {
        let kind: BucketKind
        let rows: [DisplayRow]

        var id: BucketKind { kind }
    }

    struct Result: Equatable, Sendable {
        let effectiveStatus: ArtifactsHomeStatusFilter
        let isSearchMode: Bool
        let searchResults: [ArtifactDashboardRow]
        let searchDisplayRows: [DisplayRow]
        let forYou: [DisplayRow]
        let dateGroups: [DateGroup]
        let hiddenSettledCount: Int
        let dimmedSettledCount: Int
    }

    static func effectiveStatus(
        requested: ArtifactsHomeStatusFilter,
        settledEnabled: Bool
    ) -> ArtifactsHomeStatusFilter {
        settledEnabled ? requested : .all
    }

    static func sortDate(
        for row: ArtifactDashboardRow,
        sort: ArtifactDashboardSort,
        relevantOnly: Bool
    ) -> Date {
        if sort == .opened && !relevantOnly,
           let opened = row.openedAt, !opened.isEmpty,
           let parsed = RaftDate.parse(opened) {
            return parsed
        }
        return RaftDate.parse(row.card.updatedAt) ?? .distantPast
    }

    static func startOfMondayWeek(for date: Date, calendar: Calendar) -> Date {
        let dayStart = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: dayStart) // 1 = Sun, 2 = Mon, ..., 7 = Sat
        let daysSinceMonday = (weekday + 5) % 7
        return calendar.date(byAdding: .day, value: -daysSinceMonday, to: dayStart) ?? dayStart
    }

    static func group(
        rows: [ArtifactDashboardRow],
        viewMode: ArtifactsHomeViewMode,
        searchText: String,
        statusFilter: ArtifactsHomeStatusFilter,
        settledEnabled: Bool,
        relevantOnly: Bool,
        sort: ArtifactDashboardSort,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Result {
        let effStatus = effectiveStatus(requested: statusFilter, settledEnabled: settledEnabled)
        let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        var hiddenSettledCount = 0
        var dimmedSettledCount = 0
        var filtered: [DisplayRow] = []
        filtered.reserveCapacity(rows.count)

        for row in rows {
            let isSettled = row.card.isSettled
            switch effStatus {
            case .unsettled:
                let keep = !isSettled || row.news.hasMention || row.news.newComments > 0
                if keep {
                    filtered.append(DisplayRow(row: row, isDimmed: false))
                } else if settledEnabled && isSettled {
                    hiddenSettledCount += 1
                }
            case .all:
                let dimmed = settledEnabled && isSettled
                if dimmed { dimmedSettledCount += 1 }
                filtered.append(DisplayRow(row: row, isDimmed: dimmed))
            case .settled:
                if isSettled {
                    filtered.append(DisplayRow(row: row, isDimmed: false))
                }
            }
        }

        if !trimmedSearch.isEmpty {
            return Result(
                effectiveStatus: effStatus,
                isSearchMode: true,
                searchResults: filtered.map(\.row),
                searchDisplayRows: filtered,
                forYou: [],
                dateGroups: [],
                hiddenSettledCount: hiddenSettledCount,
                dimmedSettledCount: dimmedSettledCount
            )
        }

        var forYou: [DisplayRow] = []
        var remaining: [DisplayRow] = []
        for item in filtered {
            if !relevantOnly && item.row.news.hasAny {
                forYou.append(item)
            } else {
                remaining.append(item)
            }
        }

        let sortedRemaining = remaining
            .enumerated()
            .sorted { lhs, rhs in
                let d1 = sortDate(for: lhs.element.row, sort: sort, relevantOnly: relevantOnly)
                let d2 = sortDate(for: rhs.element.row, sort: sort, relevantOnly: relevantOnly)
                if d1 != d2 { return d1 > d2 }
                return lhs.offset < rhs.offset
            }
            .map(\.element)

        let dateGroups: [DateGroup]
        switch viewMode {
        case .list:
            dateGroups = buildDayBuckets(
                rows: sortedRemaining,
                sort: sort,
                relevantOnly: relevantOnly,
                now: now,
                calendar: calendar,
                includeEarlierCutoff: true
            )
        case .grid:
            dateGroups = buildGridBuckets(
                rows: sortedRemaining,
                sort: sort,
                relevantOnly: relevantOnly,
                now: now,
                calendar: calendar
            )
        }

        return Result(
            effectiveStatus: effStatus,
            isSearchMode: false,
            searchResults: [],
            searchDisplayRows: [],
            forYou: forYou,
            dateGroups: dateGroups,
            hiddenSettledCount: hiddenSettledCount,
            dimmedSettledCount: dimmedSettledCount
        )
    }

    private static func buildGridBuckets(
        rows: [DisplayRow],
        sort: ArtifactDashboardSort,
        relevantOnly: Bool,
        now: Date,
        calendar: Calendar
    ) -> [DateGroup] {
        let thisWeekStart = startOfMondayWeek(for: now, calendar: calendar)
        let lastWeekStart = calendar.date(byAdding: .day, value: -7, to: thisWeekStart) ?? thisWeekStart

        var thisWeekRows: [DisplayRow] = []
        var lastWeekRows: [DisplayRow] = []
        var earlierRows: [DisplayRow] = []

        for item in rows {
            let date = sortDate(for: item.row, sort: sort, relevantOnly: relevantOnly)
            if date >= thisWeekStart {
                thisWeekRows.append(item)
            } else if date >= lastWeekStart {
                lastWeekRows.append(item)
            } else {
                earlierRows.append(item)
            }
        }

        var groups: [DateGroup] = []

        if thisWeekRows.count >= adaptiveSplitThreshold {
            groups.append(contentsOf: buildDayBuckets(
                rows: thisWeekRows,
                sort: sort,
                relevantOnly: relevantOnly,
                now: now,
                calendar: calendar,
                includeEarlierCutoff: false
            ))
        } else if !thisWeekRows.isEmpty {
            groups.append(DateGroup(kind: .thisWeek, rows: thisWeekRows))
        }

        if lastWeekRows.count >= adaptiveSplitThreshold {
            groups.append(contentsOf: buildDayBuckets(
                rows: lastWeekRows,
                sort: sort,
                relevantOnly: relevantOnly,
                now: now,
                calendar: calendar,
                includeEarlierCutoff: false
            ))
        } else if !lastWeekRows.isEmpty {
            groups.append(DateGroup(kind: .lastWeek, rows: lastWeekRows))
        }

        if !earlierRows.isEmpty {
            groups.append(DateGroup(kind: .earlier, rows: earlierRows))
        }

        return groups
    }

    private static func buildDayBuckets(
        rows: [DisplayRow],
        sort: ArtifactDashboardSort,
        relevantOnly: Bool,
        now: Date,
        calendar: Calendar,
        includeEarlierCutoff: Bool
    ) -> [DateGroup] {
        let startOfToday = calendar.startOfDay(for: now)
        let startOfYesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday) ?? startOfToday
        let startOfRecentWindow = calendar.date(byAdding: .day, value: -6, to: startOfToday) ?? startOfToday

        var todayRows: [DisplayRow] = []
        var yesterdayRows: [DisplayRow] = []
        var weekdayMap: [Date: [DisplayRow]] = [:]
        var earlierRows: [DisplayRow] = []

        for item in rows {
            let date = sortDate(for: item.row, sort: sort, relevantOnly: relevantOnly)
            let dayStart = calendar.startOfDay(for: date)
            if dayStart >= startOfToday {
                todayRows.append(item)
            } else if dayStart >= startOfYesterday {
                yesterdayRows.append(item)
            } else if !includeEarlierCutoff || dayStart >= startOfRecentWindow {
                weekdayMap[dayStart, default: []].append(item)
            } else {
                earlierRows.append(item)
            }
        }

        var groups: [DateGroup] = []
        if !todayRows.isEmpty {
            groups.append(DateGroup(kind: .today, rows: todayRows))
        }
        if !yesterdayRows.isEmpty {
            groups.append(DateGroup(kind: .yesterday, rows: yesterdayRows))
        }
        for day in weekdayMap.keys.sorted(by: >) {
            if let bucketRows = weekdayMap[day], !bucketRows.isEmpty {
                groups.append(DateGroup(kind: .weekdayDate(day), rows: bucketRows))
            }
        }
        if !earlierRows.isEmpty {
            groups.append(DateGroup(kind: .earlier, rows: earlierRows))
        }
        return groups
    }
}

// MARK: - ArtifactsHomeStore

/// State and actions for the Artifacts Home dashboard tab (§17.2).
@MainActor
@Observable
final class ArtifactsHomeStore {
    enum LoadPhase: Equatable, Sendable {
        case idle
        case loading
        case loaded
        case disabled
        case failed(String)
    }

    static let searchDebounceDelay: Duration = .milliseconds(250)
    static let maxSearchLength = 200

    var viewMode: ArtifactsHomeViewMode = .grid {
        didSet {
            guard !isRestoring, viewMode != oldValue else { return }
            persistPreferences()
        }
    }

    var searchText: String = "" {
        didSet {
            guard !isRestoring, searchText != oldValue else { return }
            scheduleDebouncedSearch()
        }
    }

    var locationFilter: ArtifactsHomeLocationFilter = .all {
        didSet {
            guard !isRestoring, locationFilter != oldValue else { return }
            persistPreferences()
            if !isBatchUpdating && phase != .idle { scheduleImmediateReload() }
        }
    }

    var authorFilter: ArtifactsHomeAuthorFilter = .all {
        didSet {
            guard !isRestoring, authorFilter != oldValue else { return }
            persistPreferences()
            if !isBatchUpdating && phase != .idle { scheduleImmediateReload() }
        }
    }

    var statusFilter: ArtifactsHomeStatusFilter = .unsettled {
        didSet {
            guard !isRestoring, statusFilter != oldValue else { return }
            persistPreferences()
        }
    }

    var relevantOnly: Bool = false {
        didSet {
            guard !isRestoring, relevantOnly != oldValue else { return }
            persistPreferences()
            if !isBatchUpdating && phase != .idle { scheduleImmediateReload() }
        }
    }

    var sort: ArtifactDashboardSort = .opened {
        didSet {
            guard !isRestoring, sort != oldValue else { return }
            persistPreferences()
            if !isBatchUpdating && phase != .idle { scheduleImmediateReload() }
        }
    }

    var forYouCollapsed: Bool = false {
        didSet {
            guard !isRestoring, forYouCollapsed != oldValue else { return }
            persistPreferences()
        }
    }

    private(set) var rows: [ArtifactDashboardRow] = []
    private(set) var counts: ArtifactDashboardCounts?
    private(set) var nextCursor: String?
    private(set) var phase: LoadPhase = .idle
    private(set) var isLoadingMore: Bool = false
    private(set) var loadMoreFailed: Bool = false
    private(set) var authorOptions: [ArtifactActor] = []
    private(set) var conversationOptions: [ArtifactDashboardConversation] = []

    @ObservationIgnored private let api: RaftAPI
    @ObservationIgnored private let accountId: String
    @ObservationIgnored private let serverId: String
    @ObservationIgnored private let preferences: AppPreferences
    @ObservationIgnored private let flags: ArtifactFeatureFlagStore
    @ObservationIgnored private weak var summaries: ArtifactSummaryStore?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let prefsDefaultsKey: String
    @ObservationIgnored private let refreshCoalescer = Coalescer(delay: .seconds(2))
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var authorsGeneration = 0
    @ObservationIgnored private var conversationsGeneration = 0
    @ObservationIgnored private var cachedGrouping: (key: GroupingCacheKey, result: ArtifactsHomeGrouping.Result)?
    @ObservationIgnored private var lastLoadedSearch = ""

    private struct GroupingCacheKey: Equatable {
        var rows: [ArtifactDashboardRow]
        var viewMode: ArtifactsHomeViewMode
        var searchText: String
        var statusFilter: ArtifactsHomeStatusFilter
        var settledEnabled: Bool
        var relevantOnly: Bool
        var sort: ArtifactDashboardSort
        var day: Date
    }
    @ObservationIgnored private var isRestoring = false
    @ObservationIgnored private var isBatchUpdating = false
    @ObservationIgnored var now: () -> Date = { Date() }
    @ObservationIgnored var calendar: Calendar = .current

    private struct PersistedPreferences: Codable {
        var viewMode: ArtifactsHomeViewMode
        var locationFilter: ArtifactsHomeLocationFilter
        var authorFilter: ArtifactsHomeAuthorFilter
        var statusFilter: ArtifactsHomeStatusFilter
        var relevantOnly: Bool
        var sort: ArtifactDashboardSort
        var forYouCollapsed: Bool
    }

    init(
        api: RaftAPI,
        accountId: String,
        serverId: String,
        preferences: AppPreferences,
        flags: ArtifactFeatureFlagStore,
        summaries: ArtifactSummaryStore? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.api = api
        self.accountId = accountId
        self.serverId = serverId
        self.preferences = preferences
        self.flags = flags
        self.summaries = summaries
        self.defaults = defaults
        self.prefsDefaultsKey = "raft.artifacts.home.prefs.\(accountId).\(serverId)"
        restorePreferences()
    }

    var trimmedSearchQuery: String {
        String(searchText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxSearchLength))
    }

    var hasActiveFilters: Bool {
        locationFilter != .all
            || authorFilter != .all
            || relevantOnly
            || (flags.isSettledEnabled && statusFilter != .unsettled)
    }

    var grouping: ArtifactsHomeGrouping.Result {
        let currentNow = now()
        let day = calendar.startOfDay(for: currentNow)
        let query = trimmedSearchQuery
        let settled = flags.isSettledEnabled
        let key = GroupingCacheKey(
            rows: rows,
            viewMode: viewMode,
            searchText: query,
            statusFilter: statusFilter,
            settledEnabled: settled,
            relevantOnly: relevantOnly,
            sort: sort,
            day: day
        )
        if let cached = cachedGrouping, cached.key == key { return cached.result }
        let built = ArtifactsHomeGrouping.group(
            rows: rows,
            viewMode: viewMode,
            searchText: query,
            statusFilter: statusFilter,
            settledEnabled: settled,
            relevantOnly: relevantOnly,
            sort: sort,
            now: currentNow,
            calendar: calendar
        )
        cachedGrouping = (key, built)
        return built
    }

    // MARK: Actions

    func load() async {
        if flags.isEvaluated && !flags.isArtifactsEnabled {
            phase = .disabled
            rows = []
            counts = nil
            nextCursor = nil
            return
        }

        loadGeneration += 1
        let generation = loadGeneration
        let search = trimmedSearchQuery
        lastLoadedSearch = search
        if rows.isEmpty { phase = .loading }

        do {
            let response = try await api.artifactsDashboard(
                serverId: serverId,
                query: currentQuery(cursor: nil, search: search)
            )
            guard generation == loadGeneration else { return }
            rows = response.rows
            counts = response.counts
            nextCursor = response.nextCursor
            loadMoreFailed = false
            phase = .loaded
            if response.rows.contains(where: { $0.card.settledKeyPresent }) {
                flags.noteSettledKeyPresent(true)
            }
        } catch {
            guard generation == loadGeneration else { return }
            if let apiError = error as? APIError, apiError.isArtifactsNotEnabled {
                flags.markArtifactsDisabled()
                phase = .disabled
                rows = []
                counts = nil
                nextCursor = nil
                return
            }
            if rows.isEmpty {
                phase = .failed(ErrorText.describe(error))
            }
        }
    }

    func refresh() async {
        await load()
    }

    func loadMore() async {
        guard let cursor = nextCursor, !cursor.isEmpty, !isLoadingMore, phase == .loaded else { return }
        isLoadingMore = true
        loadMoreFailed = false
        defer { isLoadingMore = false }
        let generation = loadGeneration
        let search = trimmedSearchQuery

        do {
            let response = try await api.artifactsDashboard(
                serverId: serverId,
                query: currentQuery(cursor: cursor, search: search)
            )
            guard generation == loadGeneration else { return }
            let known = Set(rows.map(\.id))
            let added = response.rows.filter { !known.contains($0.id) }
            rows.append(contentsOf: added)
            nextCursor = response.nextCursor
            if let updatedCounts = response.counts {
                counts = updatedCounts
            }
            if added.contains(where: { $0.card.settledKeyPresent }) {
                flags.noteSettledKeyPresent(true)
            }
        } catch {
            guard generation == loadGeneration else { return }
            if let apiError = error as? APIError, apiError.isArtifactsNotEnabled {
                flags.markArtifactsDisabled()
                phase = .disabled
                return
            }
            loadMoreFailed = true
        }
    }

    func loadAuthors(q: String? = nil) async {
        authorsGeneration += 1
        let gen = authorsGeneration
        do {
            let result = try await api.artifactsDashboardAuthors(serverId: serverId, q: q)
            guard gen == authorsGeneration else { return }
            authorOptions = result
        } catch {
            guard gen == authorsGeneration else { return }
            if let apiError = error as? APIError, apiError.isArtifactsNotEnabled {
                flags.markArtifactsDisabled()
                phase = .disabled
            }
        }
    }

    func loadConversations(q: String? = nil) async {
        conversationsGeneration += 1
        let gen = conversationsGeneration
        do {
            let result = try await api.artifactsDashboardConversations(serverId: serverId, q: q)
            guard gen == conversationsGeneration else { return }
            conversationOptions = result
        } catch {
            guard gen == conversationsGeneration else { return }
            if let apiError = error as? APIError, apiError.isArtifactsNotEnabled {
                flags.markArtifactsDisabled()
                phase = .disabled
            }
        }
    }

    func clearAllFilters() {
        searchTask?.cancel()
        searchTask = nil
        isBatchUpdating = true
        searchText = ""
        locationFilter = .all
        authorFilter = .all
        statusFilter = .unsettled
        relevantOnly = false
        sort = .opened
        isBatchUpdating = false
        persistPreferences()
        if phase != .idle {
            scheduleImmediateReload()
        }
    }

    @discardableResult
    func setFollowing(artifactId: String, following: Bool) async -> Bool {
        guard !preferences.readOnly else { return false }
        let matchIndices = rows.indices.filter {
            rows[$0].card.id == artifactId || rows[$0].card.canonicalId == artifactId
        }
        let previous = matchIndices.map { ($0, rows[$0].card.following) }
        for idx in matchIndices {
            rows[idx].card.following = following
        }
        do {
            let response = try await api.setArtifactSubscription(
                serverId: serverId,
                id: artifactId,
                following: following
            )
            for idx in rows.indices where rows[idx].card.id == artifactId || rows[idx].card.canonicalId == artifactId {
                rows[idx].card.following = response.following
                summaries?.updateCard(rows[idx].card)
            }
            return true
        } catch {
            for (idx, oldFollowing) in previous where idx < rows.count {
                rows[idx].card.following = oldFollowing
            }
            if let apiError = error as? APIError, apiError.isArtifactsNotEnabled {
                flags.markArtifactsDisabled()
                phase = .disabled
            }
            return false
        }
    }

    @discardableResult
    func setSettled(artifactId: String, settled: Bool) async -> Result<ArtifactSettlementResponse, Error> {
        guard !preferences.readOnly else { return .failure(StoreError.readOnly) }
        do {
            let response = try await api.setArtifactSettled(
                serverId: serverId,
                id: artifactId,
                settled: settled
            )
            flags.noteSettledKeyPresent(true)
            for idx in rows.indices where rows[idx].card.id == artifactId || rows[idx].card.canonicalId == artifactId {
                rows[idx].card.settled = response.settled
                rows[idx].card.settledKeyPresent = true
                summaries?.updateCard(rows[idx].card)
            }
            return .success(response)
        } catch {
            if let apiError = error as? APIError {
                if apiError.isSettledNotAvailable {
                    flags.markSettledUnavailable()
                } else if apiError.isArtifactsNotEnabled {
                    flags.markArtifactsDisabled()
                    phase = .disabled
                }
            }
            return .failure(error)
        }
    }

    func scheduleRefresh() {
        guard phase == .loaded else { return }
        refreshCoalescer.schedule { [weak self] in
            await self?.load()
        }
    }

    func clear() {
        searchTask?.cancel()
        searchTask = nil
        reloadTask?.cancel()
        reloadTask = nil
        refreshCoalescer.cancel()
        rows = []
        counts = nil
        nextCursor = nil
        authorOptions = []
        conversationOptions = []
        isLoadingMore = false
        loadMoreFailed = false
        phase = .idle
    }

    // MARK: Private

    private func currentQuery(cursor: String?, search: String) -> ArtifactDashboardQuery {
        let home: String?
        let conversation: String?
        switch locationFilter {
        case .all:
            home = nil
            conversation = nil
        case .publicScope:
            home = "public"
            conversation = nil
        case .serverScope:
            home = "server"
            conversation = nil
        case .conversation(let id, _, _):
            home = nil
            conversation = id
        }

        let author: String?
        switch authorFilter {
        case .all:
            author = nil
        case .actor(let key, _):
            author = key
        }

        return ArtifactDashboardQuery(
            home: home,
            conversation: conversation,
            author: author,
            q: search.isEmpty ? nil : search,
            relevant: relevantOnly,
            sort: relevantOnly ? .updated : sort,
            cursor: cursor
        )
    }

    private func scheduleDebouncedSearch() {
        searchTask?.cancel()
        guard phase != .idle else { return }
        let query = trimmedSearchQuery
        if query == lastLoadedSearch { return }
        searchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.searchDebounceDelay)
            guard !Task.isCancelled, let self else { return }
            await self.load()
        }
    }

    private func scheduleImmediateReload() {
        reloadTask?.cancel()
        reloadTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let self else { return }
            await self.load()
        }
    }

    private func restorePreferences() {
        guard let data = defaults.data(forKey: prefsDefaultsKey),
              let saved = try? JSONDecoder().decode(PersistedPreferences.self, from: data) else {
            return
        }
        isRestoring = true
        viewMode = saved.viewMode
        locationFilter = saved.locationFilter
        authorFilter = saved.authorFilter
        statusFilter = saved.statusFilter
        relevantOnly = saved.relevantOnly
        sort = saved.sort
        forYouCollapsed = saved.forYouCollapsed
        isRestoring = false
    }

    private func persistPreferences() {
        let payload = PersistedPreferences(
            viewMode: viewMode,
            locationFilter: locationFilter,
            authorFilter: authorFilter,
            statusFilter: statusFilter,
            relevantOnly: relevantOnly,
            sort: sort,
            forYouCollapsed: forYouCollapsed
        )
        if let data = try? JSONEncoder().encode(payload) {
            defaults.set(data, forKey: prefsDefaultsKey)
        }
    }
}

// MARK: - ConversationArtifactsStore

/// Paginated list of Artifacts in a single channel or DM (§17.6).
@MainActor
@Observable
final class ConversationArtifactsStore {
    let channelId: String
    private(set) var rows: [ArtifactCard] = []
    private(set) var nextCursor: String?
    private(set) var isLoading: Bool = false
    private(set) var isLoadingMore: Bool = false
    private(set) var hasLoaded: Bool = false
    private(set) var error: String?

    var hasMore: Bool {
        if let cursor = nextCursor, !cursor.isEmpty { return true }
        return false
    }

    @ObservationIgnored private let api: RaftAPI
    @ObservationIgnored private let serverId: String
    @ObservationIgnored private weak var flags: ArtifactFeatureFlagStore?
    @ObservationIgnored private var loadGeneration = 0

    init(
        api: RaftAPI,
        serverId: String,
        channelId: String,
        flags: ArtifactFeatureFlagStore? = nil
    ) {
        self.api = api
        self.serverId = serverId
        self.channelId = channelId
        self.flags = flags
    }

    func load() async {
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        error = nil
        defer { if generation == loadGeneration { isLoading = false } }

        do {
            let response = try await api.conversationArtifacts(
                serverId: serverId,
                channelId: channelId,
                cursor: nil
            )
            guard generation == loadGeneration else { return }
            rows = response.rows
            nextCursor = response.nextCursor
            hasLoaded = true
            if response.rows.contains(where: { $0.settledKeyPresent }) {
                flags?.noteSettledKeyPresent(true)
            }
        } catch {
            guard generation == loadGeneration else { return }
            if let apiError = error as? APIError, apiError.isArtifactsNotEnabled {
                flags?.markArtifactsDisabled()
            }
            self.error = ErrorText.describe(error)
        }
    }

    func loadMore() async {
        guard let cursor = nextCursor, !cursor.isEmpty, !isLoading, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let generation = loadGeneration

        do {
            let response = try await api.conversationArtifacts(
                serverId: serverId,
                channelId: channelId,
                cursor: cursor
            )
            guard generation == loadGeneration else { return }
            let known = Set(rows.map(\.id))
            let added = response.rows.filter { !known.contains($0.id) }
            rows.append(contentsOf: added)
            nextCursor = response.nextCursor
            if added.contains(where: { $0.settledKeyPresent }) {
                flags?.noteSettledKeyPresent(true)
            }
        } catch {
            guard generation == loadGeneration else { return }
            if let apiError = error as? APIError, apiError.isArtifactsNotEnabled {
                flags?.markArtifactsDisabled()
            }
            self.error = ErrorText.describe(error)
        }
    }
}
