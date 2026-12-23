import Foundation
import Observation

/// Why a task write did not happen. `message(fallback:)` is what a toast shows: the server's
/// own sentence when it sent one (research §2: refusals must show the server's reason).
enum TaskActionError: Error, Equatable, Sendable {
    /// Read-only mode is on: nothing was sent.
    case readOnly
    /// 409: someone changed the task first (`currentRevision` when the body has it).
    case conflict(Int64?)
    /// The server refused with this sentence (403 "You must join this channel to modify tasks", …).
    case refused(String)
    case notFound
    /// Anything else (network, decoding); the detail is for logs, not for the screen.
    case other(String)

    func message(fallback: String) -> String {
        switch self {
        case .readOnly: StoreError.readOnly.errorDescription ?? fallback
        case .refused(let sentence): sentence
        case .conflict, .notFound, .other: fallback
        }
    }

    static func from(_ error: Error) -> TaskActionError {
        if let error = error as? TaskActionError { return error }
        if let error = error as? StoreError, error == .readOnly { return .readOnly }
        guard let api = error as? APIError else { return .other(ErrorText.describe(error)) }
        switch api.status {
        case 409:
            let code = (api.serverCode ?? "").lowercased()
            if api.currentRevision != nil || code.contains("revision") || code.contains("conflict") || code.contains("stale") {
                return .conflict(api.currentRevision)
            }
        case 404:
            return .notFound
        default:
            break
        }
        if let sentence = api.serverSentence { return .refused(sentence) }
        return .other(ErrorText.describe(api))
    }
}

enum TaskScope: String, CaseIterable, Sendable, Hashable {
    case mine
    case all
}

/// Which list a group belongs to (fold keys are `"<context>.<group id>"`).
enum TaskListContext: String, Sendable, Hashable {
    case mine
    case all
    case channel
}

/// One loaded list: ids into `TaskStore.items`, so a realtime change shows in every list.
struct TaskListResult: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    var phase: Phase = .idle
    /// Every listed task, in server order.
    var ids: [String] = []
    /// Mine only: the "Assigned to you" part of `ids` (the rest is "Started by you").
    var assignedIds: [String] = []
    /// A reload failed while content stays on screen (the banner with Retry).
    var errorWhileLoaded: String?
    /// The query the list was loaded with (realtime inserts check its filters).
    var query: TaskQuery?
    var loadedAt: Date?
    /// All only, when it stopped at `TaskStore.allCap` with more to come: the server's totals
    /// per status for the same filters (`tasks/server/counts`), for the board's column counts.
    var statusTotals: [TaskStatus: Int]?

    var isLoaded: Bool { phase == .loaded }
}

/// The tasks of the selected server (§15): an entity cache by id, ref lookup for `#12` chips,
/// the Mine / All / per-channel lists, writes with read-only guard and rollback, permissions,
/// per-server list preferences, and realtime patches. Created by `Workspace` as `taskStore`.
@MainActor
@Observable
final class TaskStore {
    /// Every task seen, by id.
    private(set) var items: [String: TaskItem] = [:] {
        didSet { invalidateTaskGroupCaches() }
    }
    /// `"channelId#n"` → task id.
    private(set) var idsByRef: [String: String] = [:]
    /// Refs answered 404 (not found).
    private(set) var missingRefs: Set<String> = []
    /// Deleted while known (`task:deleted`, a 404 on reload, or our own delete).
    private(set) var deletedIds: Set<String> = []
    /// Source message id → the tasks made from it (§19.4 chips under the message).
    private(set) var idsBySourceMessage: [String: [String]] = [:]

    private(set) var mine = TaskListResult() {
        didSet { cachedMineGroups = nil; cachedMineBoard = nil }
    }
    private(set) var all = TaskListResult() {
        didSet { cachedAllGroups = nil; cachedAllBoard = nil }
    }
    private(set) var channel: [String: TaskListResult] = [:]

    @ObservationIgnored private var cachedMineGroups: (sort: TaskSort, groups: [TaskGroup])?
    @ObservationIgnored private var cachedAllGroups: (sort: TaskSort, groups: [TaskGroup])?
    @ObservationIgnored private var cachedMineBoard: (sort: TaskSort, statuses: Set<TaskStatus>, cols: [TaskBoardColumn])?
    @ObservationIgnored private var cachedAllBoard: (sort: TaskSort, statuses: Set<TaskStatus>, cols: [TaskBoardColumn])?

    private func invalidateTaskGroupCaches() {
        cachedMineGroups = nil
        cachedAllGroups = nil
        cachedMineBoard = nil
        cachedAllBoard = nil
    }
    /// Open tasks per channel as last read (`openCount(channelId:)`), kept up to date by
    /// realtime changes: the chat's More menu reads it without a request (§15.13).
    private(set) var openCounts: [String: Int] = [:]

    /// The person's role on this server (`owner`, `admin`, `member`…): delete rights.
    var serverRole: String?
    let prefs: TaskListPrefs

    @ObservationIgnored let api: RaftAPI
    @ObservationIgnored let serverId: String
    @ObservationIgnored let currentUserId: String
    @ObservationIgnored let preferences: AppPreferences
    @ObservationIgnored let channelList: ChannelListStore
    @ObservationIgnored var now: () -> Date = { Date() }
    @ObservationIgnored private var refRequests: [String: Task<TaskItem?, Never>] = [:]
    @ObservationIgnored private var generations: [String: Int] = [:]
    @ObservationIgnored private var detailRequests: Set<String> = []

    /// All-list paging: `limit` per page, stop at `allCap` tasks.
    nonisolated static let pageSize = 200
    nonisolated static let allCap = 500
    /// Mine shows Done tasks for this long after they were completed.
    nonisolated static let recentDoneWindow: TimeInterval = 24 * 3600

    init(
        api: RaftAPI,
        serverId: String,
        currentUserId: String,
        accountId: String? = nil,
        preferences: AppPreferences,
        channelList: ChannelListStore,
        prefsDefaults: UserDefaults? = .standard
    ) {
        self.api = api
        self.serverId = serverId
        self.currentUserId = currentUserId
        self.preferences = preferences
        self.channelList = channelList
        prefs = TaskListPrefs(serverId: serverId, accountId: accountId ?? currentUserId, defaults: prefsDefaults)
    }

    // MARK: Lookup

    func task(id: String) -> TaskItem? { items[id] }

    /// The held task whose own conversation this is (no request).
    func task(conversationChannelId id: String) -> TaskItem? {
        items.values.first { $0.conversationChannelId == id }
    }

    func isDeleted(_ id: String) -> Bool { deletedIds.contains(id) }

    func tasks(_ ids: [String]) -> [TaskItem] { ids.compactMap { items[$0] } }

    /// The tasks made from `messageId` (`sourceMessageId`), by number (§19.4).
    func tasks(fromMessage messageId: String) -> [TaskItem] {
        guard let ids = idsBySourceMessage[messageId] else { return [] }
        return ids.compactMap { items[$0] }.sorted { $0.number < $1.number }
    }

    /// A cached task by ref (no request).
    func cachedTask(channelId: String, number: Int) -> TaskItem? {
        idsByRef[TaskItem.refKey(channelId: channelId, number: number)].flatMap { items[$0] }
    }

    /// The status of `#n` in a channel; nil while unknown (chips stay neutral).
    func status(channelId: String, number: Int) -> TaskStatus? {
        cachedTask(channelId: channelId, number: number)?.status
    }

    /// The ref was looked up and does not exist.
    func isMissing(channelId: String, number: Int) -> Bool {
        missingRefs.contains(TaskItem.refKey(channelId: channelId, number: number))
    }

    /// Starts a lookup for an unknown ref. Repeated asks share one request; a 404 is remembered.
    func resolveRef(channelId: String, number: Int) {
        _ = refRequest(channelId: channelId, number: number)
    }

    /// The task behind a ref: the cache, else one `GET tasks/channel/:id/number/:n`.
    func task(channelId: String, number: Int) async -> TaskItem? {
        if let cached = cachedTask(channelId: channelId, number: number) { return cached }
        guard let request = refRequest(channelId: channelId, number: number) else { return nil }
        return await request.value
    }

    private func refRequest(channelId: String, number: Int) -> Task<TaskItem?, Never>? {
        let key = TaskItem.refKey(channelId: channelId, number: number)
        if idsByRef[key] != nil || missingRefs.contains(key) { return nil }
        if let running = refRequests[key] { return running }
        let api = api
        let request = Task<TaskItem?, Never> { [weak self] in
            let result = await Self.fetchRef(api, channelId: channelId, number: number)
            guard let self else { return nil }
            self.refRequests[key] = nil
            switch result {
            case .success(let task?):
                self.upsert(task)
                return task
            case .success(nil):
                self.missingRefs.insert(key)
                return nil
            case .failure:
                // Network trouble: not remembered, a later ask tries again.
                return nil
            }
        }
        refRequests[key] = request
        return request
    }

    /// Fetches the task again (after a 409, or when a page opens). Nil and marked deleted on 404.
    @discardableResult
    func reload(_ task: TaskItem) async -> TaskItem? {
        do {
            if let fresh = try await api.channelTask(channelId: task.channelId, number: task.number) {
                upsert(fresh)
                return fresh
            }
            markDeleted(task.id)
            return nil
        } catch {
            return items[task.id]
        }
    }

    /// A listed summary row with a description it does not carry: its full row, read once, so a
    /// task page opened from the list shows the description from its first frame (no skeleton
    /// swapped for text under the title).
    func prefetchDetail(_ task: TaskItem) async {
        guard Self.needsDetail(items[task.id] ?? task), !detailRequests.contains(task.id) else { return }
        detailRequests.insert(task.id)
        let fresh = try? await api.channelTask(channelId: task.channelId, number: task.number)
        guard let fresh else {
            // Network trouble or gone: a later appearance may ask again (a page open handles 404).
            detailRequests.remove(task.id)
            return
        }
        if let held = items[task.id], held.revision > fresh.revision { return }
        upsert(fresh)
    }

    /// A summary row: it says there is a description but has no text.
    nonisolated static func needsDetail(_ task: TaskItem) -> Bool {
        task.hasDescription && task.description == nil
    }

    // MARK: Lists

    /// Mine (§15.3): "Assigned to you" (assignee me; In progress, In review, Todo, Backlog) and
    /// "Started by you" (created by me or from my message; unfinished, plus Done in the last 24 h).
    /// `relation` takes one value on the live server, so this is up to five requests in parallel.
    /// A task in both groups is listed only under "Assigned to you". `query` carries the person's
    /// filters, search and sort; its relation, statuses window and paging are set here.
    func loadMine(query: TaskQuery = TaskQuery()) async {
        let generation = nextGeneration("mine")
        begin(&mine)
        let since = now().addingTimeInterval(-Self.recentDoneWindow)
        // A status filter widens both groups (as the original app): "Assigned to you" is no
        // longer only unfinished tasks, "Started by you" no longer only Done in the last 24 h.
        let statusFiltered = !query.statuses.isEmpty
        let picked = Set(query.statuses.map(\.groupKey))
        func restricted(_ base: Set<TaskStatus>) -> Set<TaskStatus> {
            guard statusFiltered else { return base }
            return base.intersection(picked)
        }
        func variant(_ relation: String, _ statuses: Set<TaskStatus>, completedSince: Date? = nil) -> TaskQuery? {
            guard !statuses.isEmpty else { return nil }
            var q = query
            q.relation = relation
            q.statuses = statuses
            q.completedSince = completedSince
            q.limit = Self.pageSize
            q.cursor = nil
            return q
        }
        let unfinished = restricted([.inProgress, .todo, .backlog])
        let recentDone = restricted([.done])
        let api = api
        let queries = statusFiltered ? [
            variant("assigned_to_me", picked),
            variant("created_by_me", picked),
            variant("from_my_message", picked),
            nil,
            nil,
        ] : [
            variant("assigned_to_me", unfinished),
            variant("created_by_me", unfinished),
            variant("from_my_message", unfinished),
            variant("created_by_me", recentDone, completedSince: since),
            variant("from_my_message", recentDone, completedSince: since),
        ]
        async let assigned = Self.fetchTasks(api, queries[0])
        async let created = Self.fetchTasks(api, queries[1])
        async let fromMessage = Self.fetchTasks(api, queries[2])
        async let createdDone = Self.fetchTasks(api, queries[3])
        async let fromMessageDone = Self.fetchTasks(api, queries[4])
        let results = await [assigned, created, fromMessage, createdDone, fromMessageDone]
        guard generation == generations["mine"] else { return }
        var lists: [[TaskItem]] = []
        for result in results {
            switch result {
            case .success(let tasks): lists.append(tasks)
            case .failure(let error):
                fail(&mine, error)
                return
            }
        }
        let assignedTasks = Self.unique(lists[0])
        let assignedSet = Set(assignedTasks.map(\.id))
        let startedTasks = Self.unique(lists[1...].flatMap { $0 }).filter { !assignedSet.contains($0.id) }
        storeBatch(assignedTasks + startedTasks)
        mine = TaskListResult(
            phase: .loaded,
            ids: assignedTasks.map(\.id) + startedTasks.map(\.id),
            assignedIds: assignedTasks.map(\.id),
            query: query,
            loadedAt: now()
        )
    }

    /// `GET tasks/channel/:id/number/:n` off the main actor.
    nonisolated private static func fetchRef(_ api: RaftAPI, channelId: String, number: Int) async -> Result<TaskItem?, Error> {
        await captureResult { try await api.channelTask(channelId: channelId, number: number) }
    }

    /// One page of `GET tasks/server`; no request for a nil query (a group the filters rule out).
    nonisolated private static func fetchTasks(_ api: RaftAPI, _ query: TaskQuery?) async -> Result<[TaskItem], Error> {
        guard let query else { return .success([]) }
        return await captureResult { try await api.serverTasks(query).tasks }
    }

    /// All (§15.3): `GET tasks/server`, paging `cursor` until done, at most 500 tasks.
    func loadAll(query: TaskQuery = TaskQuery()) async {
        let generation = nextGeneration("all")
        begin(&all)
        var collected: [TaskItem] = []
        var page = query
        page.relation = nil
        page.limit = Self.pageSize
        page.cursor = nil
        var capped = false
        do {
            while true {
                let answer = try await api.serverTasks(page)
                guard generation == generations["all"] else { return }
                collected.append(contentsOf: answer.tasks)
                guard let cursor = answer.nextCursor, !answer.tasks.isEmpty else { break }
                if collected.count >= Self.allCap {
                    capped = true
                    break
                }
                page.cursor = cursor
            }
        } catch {
            guard generation == generations["all"] else { return }
            fail(&all, error)
            return
        }
        // More than the list holds: the board's columns count from the server's totals.
        var totals: [TaskStatus: Int]?
        if capped, let counts = try? await api.serverTaskCounts(query) {
            guard generation == generations["all"] else { return }
            totals = TaskGrouping.groupedTotals(counts.byStatus)
        }
        let tasks = Array(Self.unique(collected).prefix(Self.allCap))
        storeBatch(tasks)
        all = TaskListResult(phase: .loaded, ids: tasks.map(\.id), query: query, loadedAt: now(), statusTotals: totals)
    }

    /// A channel's tasks (41): `GET tasks/channel/:id` (all of them; search is client-side).
    func loadChannel(_ channelId: String) async {
        let key = "channel.\(channelId)"
        let generation = nextGeneration(key)
        var result = channel[channelId] ?? TaskListResult()
        begin(&result)
        channel[channelId] = result
        do {
            let tasks = Self.unique(try await api.channelTasks(channelId: channelId))
            guard generation == generations[key] else { return }
            storeBatch(tasks)
            channel[channelId] = TaskListResult(phase: .loaded, ids: tasks.map(\.id), query: TaskQuery(channelIds: [channelId]), loadedAt: now())
        } catch {
            guard generation == generations[key] else { return }
            var failed = channel[channelId] ?? TaskListResult()
            fail(&failed, error)
            channel[channelId] = failed
        }
    }

    /// Open tasks (Todo, In progress, In review) of a channel: Channel info's Tasks row. The
    /// counts route first (it covers channels, not DMs), else counted from the channel's list.
    func openCount(channelId: String) async -> Int? {
        if !channelList.isDirectMessage(channelId),
           let counts = try? await api.serverTaskCounts(TaskQuery(channelIds: [channelId])) {
            openCounts[channelId] = counts.openCount
            return counts.openCount
        }
        if channel[channelId]?.isLoaded != true { await loadChannel(channelId) }
        guard channel[channelId]?.isLoaded == true else { return nil }
        let count = TaskGrouping.openCount(tasks(channel[channelId]?.ids ?? []))
        openCounts[channelId] = count
        return count
    }

    /// The open count without a request (the chat's More menu, §15.13): from the channel's
    /// loaded list when there is one, else as last read by `openCount(channelId:)`; nil when
    /// neither is known.
    func cachedOpenCount(channelId: String) -> Int? {
        if let result = channel[channelId], result.isLoaded {
            return TaskGrouping.openCount(tasks(result.ids))
        }
        return openCounts[channelId]
    }

    /// Pull to refresh on Mine / All, through `detachedRefresh`: the load's `begin` writes the
    /// list, so run in the pull's own task it was cancelled within milliseconds (`-999`).
    func refresh(_ scope: TaskScope, query: TaskQuery) async {
        await detachedRefresh {
            switch scope {
            case .mine: await self.loadMine(query: query)
            case .all: await self.loadAll(query: query)
            }
        }
    }

    /// Pull to refresh on a channel's tasks (see `refresh(_:query:)`).
    func refreshChannel(_ channelId: String) async {
        await detachedRefresh { await self.loadChannel(channelId) }
    }

    /// After a reconnect: reload what is loaded in parallel, with the same queries.
    func refreshLoaded() async {
        let shouldMine = mine.isLoaded
        let mineQuery = mine.query ?? TaskQuery()
        let shouldAll = all.isLoaded
        let allQuery = all.query ?? TaskQuery()
        let loadedChannels = channel.compactMap { $0.value.isLoaded ? $0.key : nil }
        await withTaskGroup(of: Void.self) { group in
            if shouldMine { group.addTask { await self.loadMine(query: mineQuery) } }
            if shouldAll { group.addTask { await self.loadAll(query: allQuery) } }
            for channelId in loadedChannels {
                group.addTask { await self.loadChannel(channelId) }
            }
        }
    }

    private func nextGeneration(_ key: String) -> Int {
        let next = (generations[key] ?? 0) + 1
        generations[key] = next
        return next
    }

    /// Loading keeps what is shown (a reload does not blank the list).
    private func begin(_ result: inout TaskListResult) {
        if result.phase != .loaded { result.phase = .loading }
    }

    /// A load cancelled by its caller (the list's `.task` ends when the page is covered by a push
    /// or a tab switch) is not a failure: it leaves no banner, and a list that was still loading
    /// goes back to idle so the next appearance loads it again.
    private func fail(_ result: inout TaskListResult, _ error: Error) {
        if Self.isCancellation(error) {
            if result.phase == .loading { result.phase = .idle }
            return
        }
        let text = ErrorText.describe(error)
        if result.phase == .loaded {
            result.errorWhileLoaded = text
        } else {
            result.phase = .failed(text)
        }
    }

    /// `CancellationError` (what the HTTP client makes of `URLError.cancelled`) or a raw
    /// `URLError.cancelled`.
    nonisolated static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let url = error as? URLError, url.code == .cancelled { return true }
        return false
    }

    private static func unique(_ tasks: [TaskItem]) -> [TaskItem] {
        var seen: Set<String> = []
        return tasks.filter { seen.insert($0.id).inserted }
    }

    // MARK: Writes

    /// `PATCH status`, optimistic: the change shows at once and is rolled back on failure.
    @discardableResult
    func setStatus(_ task: TaskItem, to status: TaskStatus, reason: String? = nil) async -> Result<TaskItem, TaskActionError> {
        guard !preferences.readOnly else { return .failure(.readOnly) }
        let before = items[task.id] ?? task
        var optimistic = before
        optimistic.status = status
        if status == .done, optimistic.completedAt == nil { optimistic.completedAt = now() }
        if !status.isFinished { optimistic.completedAt = nil }
        optimistic.lastActivityAt = now()
        upsert(optimistic)
        do {
            let answered = try await api.setTaskStatus(id: task.id, status: status, reason: reason)
            let result = answered ?? optimistic
            upsert(result)
            return .success(result)
        } catch {
            if let current = items[task.id], current.status == status, current.revision == optimistic.revision {
                upsert(before)
            }
            return .failure(.from(error))
        }
    }

    /// `PATCH claim`: assign to me. Not optimistic (the Claim button fades out on success).
    @discardableResult
    func claim(_ task: TaskItem) async -> Result<TaskItem, TaskActionError> {
        guard !preferences.readOnly else { return .failure(.readOnly) }
        do {
            var fallback = items[task.id] ?? task
            fallback.assignee = TaskActor(type: "user", id: currentUserId)
            let result = try await api.claimTask(id: task.id) ?? fallback
            upsert(result)
            return .success(result)
        } catch {
            return .failure(.from(error))
        }
    }

    /// `PATCH unclaim`: no assignee.
    @discardableResult
    func unclaim(_ task: TaskItem) async -> Result<TaskItem, TaskActionError> {
        guard !preferences.readOnly else { return .failure(.readOnly) }
        do {
            var fallback = items[task.id] ?? task
            fallback.assignee = nil
            let result = try await api.unclaimTask(id: task.id) ?? fallback
            upsert(result)
            return .success(result)
        } catch {
            return .failure(.from(error))
        }
    }

    /// `PATCH assignee` with `expectedRevision = task.revision`. 409 → `.conflict`, and the task is
    /// fetched again so pickers show the real assignee.
    @discardableResult
    func assign(_ task: TaskItem, to assignee: TaskActor?) async -> Result<TaskItem, TaskActionError> {
        guard !preferences.readOnly else { return .failure(.readOnly) }
        let current = items[task.id] ?? task
        do {
            var fallback = current
            fallback.assignee = assignee
            let result = try await api.setTaskAssignee(id: task.id, assignee: assignee, expectedRevision: current.revision) ?? fallback
            upsert(result)
            return .success(result)
        } catch {
            let failure = TaskActionError.from(error)
            if case .conflict = failure { await reload(current) }
            return .failure(failure)
        }
    }

    /// `PATCH tasks/:id`. Pass only what changed (nil = unchanged). `expectedRevision` defaults to
    /// the cached revision; after a `.conflict(rev)` "Save again" passes `rev`.
    @discardableResult
    func edit(
        _ task: TaskItem,
        title: String?,
        description: String?,
        clearDescription: Bool = false,
        expectedRevision: Int64? = nil
    ) async -> Result<TaskItem, TaskActionError> {
        guard !preferences.readOnly else { return .failure(.readOnly) }
        let current = items[task.id] ?? task
        do {
            var fallback = current
            if let title { fallback.title = title }
            if clearDescription {
                fallback.description = nil
                fallback.hasDescription = false
            } else if let description {
                fallback.description = description
                fallback.hasDescription = !description.isEmpty
            }
            let result = try await api.editTask(
                id: task.id,
                title: title,
                description: description,
                clearDescription: clearDescription,
                expectedRevision: expectedRevision ?? current.revision
            ) ?? fallback
            upsert(result)
            return .success(result)
        } catch {
            return .failure(.from(error))
        }
    }

    /// `DELETE tasks/:id`; on success the task leaves every list and reads as deleted.
    @discardableResult
    func delete(_ task: TaskItem) async -> Result<Void, TaskActionError> {
        guard !preferences.readOnly else { return .failure(.readOnly) }
        do {
            try await api.deleteTask(id: task.id)
            markDeleted(task.id)
            return .success(())
        } catch {
            return .failure(.from(error))
        }
    }

    /// `POST tasks/channel/:id` with one task. Remembers the channel as last used.
    @discardableResult
    func create(
        channelId: String,
        title: String,
        description: String? = nil,
        status: TaskStatus = .todo,
        sourceMessageId: String? = nil
    ) async -> Result<TaskItem, TaskActionError> {
        guard !preferences.readOnly else { return .failure(.readOnly) }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = description?.trimmingCharacters(in: .whitespacesAndNewlines)
        let input = NewTaskInput(title: trimmed, description: (detail ?? "").isEmpty ? nil : detail, sourceMessageId: sourceMessageId)
        do {
            let created = try await api.createTasks(channelId: channelId, items: [input], status: status)
            guard let task = created.first else { return .failure(.other("no task in the answer")) }
            upsert(task, isNew: items[task.id] == nil)
            prefs.lastChannelId = channelId
            return .success(task)
        } catch {
            return .failure(.from(error))
        }
    }

    // MARK: Permissions (research §2, `canWriteTasksInChannel`)

    /// Archived → no; DM, lounge or `#all` → yes; joined → yes; not joined → no; unknown → yes.
    func canWrite(channelId: String) -> Bool {
        if let channel = channelList.channel(id: channelId) {
            if channel.isArchived { return false }
            let kind = channel.type.lowercased()
            if kind == "dm" || channel.loungeAgentId != nil || channel.isAllChannel { return true }
            return channel.joined
        }
        if channelList.isDirectMessage(channelId) { return true }
        return true
    }

    func canEdit(_ task: TaskItem) -> Bool {
        canWrite(channelId: task.channelId) && !task.isReadOnly
    }

    /// A Done task's assignee is frozen.
    func canAssign(_ task: TaskItem) -> Bool {
        canEdit(task) && task.status != .done
    }

    /// Creator, or owners and admins (`deleteAnyTask`).
    func canDelete(_ task: TaskItem) -> Bool {
        guard canEdit(task) else { return false }
        if let creator = task.creator, creator.type == "user", creator.id == currentUserId { return true }
        let role = (serverRole ?? "").lowercased()
        return role == "owner" || role == "admin"
    }

    /// Regular channels the person can create tasks in (the New task sheet's picker).
    var writableChannels: [Channel] {
        channelList.channels.filter { channel in
            guard channel.isBrowsable, !channel.isArchived else { return false }
            let kind = channel.type.lowercased()
            if kind == "dm" || channel.loungeAgentId != nil || channel.isAllChannel { return true }
            return channel.joined
        }
    }

    /// Some channel or DM takes a new task (the Tasks tab's plus button).
    var canCreateAnywhere: Bool {
        !writableChannels.isEmpty || !channelList.directMessages.isEmpty
    }

    func isMe(_ actor: TaskActor?) -> Bool {
        guard let actor else { return false }
        return actor.type == "user" && actor.id == currentUserId
    }

    // MARK: Realtime

    func apply(created task: TaskItem) {
        upsert(task, isNew: items[task.id] == nil)
    }

    /// An older copy than the one held (lower revision) is ignored.
    func apply(updated task: TaskItem) {
        if let held = items[task.id], held.revision > task.revision { return }
        upsert(task)
    }

    func apply(deleted id: String, channelId: String? = nil) {
        markDeleted(id)
    }

    // MARK: Cache

    /// Into the cache and every loaded list it belongs to (or out of those it left). `isNew`: a
    /// task just created (here or by realtime), counted into its channel's open count; a task
    /// not held before is otherwise taken as already counted.
    func upsert(_ task: TaskItem, isNew: Bool = false) {
        adjustOpenCount(from: items[task.id], to: task, isNew: isNew)
        store(task)
        // As held: with what `store` kept from the copy before (the source sender, for Mine).
        patchLists(with: items[task.id] ?? task)
    }

    /// Keeps `openCounts` in step with a change: a task opened, finished, moved or created.
    private func adjustOpenCount(from before: TaskItem?, to task: TaskItem, isNew: Bool) {
        guard before != nil || isNew else { return }
        if let before, before.status.isOpen, let known = openCounts[before.channelId] {
            openCounts[before.channelId] = max(0, known - 1)
        }
        if task.status.isOpen, let known = openCounts[task.channelId] {
            openCounts[task.channelId] = known + 1
        }
    }

    /// Inserts a batch of tasks with at most one Observation mutation per collection.
    private func storeBatch(_ list: [TaskItem]) {
        guard !list.isEmpty else { return }
        var nextItems = items
        var nextRefs = idsByRef
        var nextMissing = missingRefs
        var nextDeleted = deletedIds
        var nextSources = idsBySourceMessage
        for raw in list {
            var task = raw
            let held = nextItems[task.id]
            if task.description == nil, task.hasDescription, let desc = held?.description, !desc.isEmpty {
                task.description = desc
            }
            if task.conversationChannelId == nil, let conv = held?.conversationChannelId {
                task.conversationChannelId = conv
            }
            if task.sourceSenderId == nil, let held, held.sourceSenderId != nil,
               task.sourceMessageId == nil || task.sourceMessageId == held.sourceMessageId {
                task.sourceSenderId = held.sourceSenderId
                task.sourceSenderType = task.sourceSenderType ?? held.sourceSenderType
            }
            let heldSource = held?.sourceMessageId
            if task.sourceMessageId == nil, let heldSource { task.sourceMessageId = heldSource }
            if heldSource != task.sourceMessageId, let heldSource {
                nextSources[heldSource]?.removeAll { $0 == task.id }
                if nextSources[heldSource]?.isEmpty == true { nextSources[heldSource] = nil }
            }
            if let source = task.sourceMessageId, !source.isEmpty, nextSources[source]?.contains(task.id) != true {
                nextSources[source, default: []].append(task.id)
            }
            nextItems[task.id] = task
            nextRefs[task.refKey] = task.id
            nextMissing.remove(task.refKey)
            nextDeleted.remove(task.id)
        }
        if nextItems != items { items = nextItems }
        if nextRefs != idsByRef { idsByRef = nextRefs }
        if nextMissing != missingRefs { missingRefs = nextMissing }
        if nextDeleted != deletedIds { deletedIds = nextDeleted }
        if nextSources != idsBySourceMessage { idsBySourceMessage = nextSources }
    }

    private func store(_ task: TaskItem) {
        var task = task
        // Summary rows carry no description text: keep a full one already held.
        if task.description == nil, task.hasDescription, let held = items[task.id]?.description, held.isEmpty == false {
            task.description = held
        }
        if task.conversationChannelId == nil, let held = items[task.id]?.conversationChannelId {
            task.conversationChannelId = held
        }
        // The full row (`tasks/channel/:id/number/:n`, `task:updated`) has no source sender: keep
        // the list row's, or "from my message" is lost and the task leaves Mine.
        if task.sourceSenderId == nil, let held = items[task.id], held.sourceSenderId != nil,
           task.sourceMessageId == nil || task.sourceMessageId == held.sourceMessageId {
            task.sourceSenderId = held.sourceSenderId
            task.sourceSenderType = task.sourceSenderType ?? held.sourceSenderType
        }
        let heldSource = items[task.id]?.sourceMessageId
        // A row without the source (some answers leave it out) keeps the one held: the chip
        // under the source message stays (§19.4).
        if task.sourceMessageId == nil, let heldSource { task.sourceMessageId = heldSource }
        if heldSource != task.sourceMessageId, let heldSource {
            idsBySourceMessage[heldSource]?.removeAll { $0 == task.id }
            if idsBySourceMessage[heldSource]?.isEmpty == true { idsBySourceMessage[heldSource] = nil }
        }
        if let source = task.sourceMessageId, !source.isEmpty, idsBySourceMessage[source]?.contains(task.id) != true {
            idsBySourceMessage[source, default: []].append(task.id)
        }
        items[task.id] = task
        idsByRef[task.refKey] = task.id
        missingRefs.remove(task.refKey)
        deletedIds.remove(task.id)
    }

    private func patchLists(with task: TaskItem) {
        if mine.isLoaded {
            let statusFiltered = !(mine.query?.statuses.isEmpty ?? true)
            let membership = TaskGrouping.mineMembership(task, me: currentUserId, now: now(), statusFiltered: statusFiltered)
            let passes = mine.query.map { $0.matchesFilters(task) } ?? true
            var assigned = mine.assignedIds
            var ids = mine.ids
            let inAssigned = passes && membership.assigned
            let inStarted = passes && !inAssigned && membership.started
            if inAssigned {
                if !assigned.contains(task.id) { assigned.insert(task.id, at: 0) }
            } else {
                assigned.removeAll { $0 == task.id }
            }
            if inAssigned || inStarted {
                if !ids.contains(task.id) { ids.insert(task.id, at: 0) }
            } else {
                ids.removeAll { $0 == task.id }
            }
            if assigned != mine.assignedIds || ids != mine.ids {
                mine.assignedIds = assigned
                mine.ids = ids
            }
        }
        if all.isLoaded {
            let query = all.query ?? TaskQuery()
            let listed = all.ids.contains(task.id)
            let isDM = task.channelType == "dm"
            if query.matchesFilters(task) && !isDM {
                if !listed && !query.hasSearch { all.ids.insert(task.id, at: 0) }
            } else if listed {
                all.ids.removeAll { $0 == task.id }
            }
        }
        if var result = channel[task.channelId], result.isLoaded, !result.ids.contains(task.id) {
            result.ids.insert(task.id, at: 0)
            channel[task.channelId] = result
        }
    }

    private func markDeleted(_ id: String) {
        deletedIds.insert(id)
        if let task = items[id], task.status.isOpen, let known = openCounts[task.channelId] {
            openCounts[task.channelId] = max(0, known - 1)
        }
        if let task = items[id] {
            idsByRef[task.refKey] = nil
            missingRefs.insert(task.refKey)
            if let source = task.sourceMessageId {
                idsBySourceMessage[source]?.removeAll { $0 == id }
                if idsBySourceMessage[source]?.isEmpty == true { idsBySourceMessage[source] = nil }
            }
        }
        items[id] = nil
        if mine.ids.contains(id) {
            mine.ids.removeAll { $0 == id }
            mine.assignedIds.removeAll { $0 == id }
        }
        if all.ids.contains(id) { all.ids.removeAll { $0 == id } }
        for (channelId, result) in channel where result.ids.contains(id) {
            var next = result
            next.ids.removeAll { $0 == id }
            channel[channelId] = next
        }
    }

    // MARK: Groups for the views

    /// Mine's groups: "Assigned to you" then "Started by you" (empty ones dropped).
    func mineGroups() -> [TaskGroup] {
        let sort = prefs.sort
        _ = (items.count, mine.ids.count, mine.assignedIds.count)
        if let cached = cachedMineGroups, cached.sort == sort { return cached.groups }
        let assignedSet = Set(mine.assignedIds)
        let assigned = tasks(mine.assignedIds)
        let started = tasks(mine.ids.filter { !assignedSet.contains($0) })
        let groups = TaskGrouping.mineGroups(assigned: assigned, started: started, sort: sort)
        cachedMineGroups = (sort, groups)
        return groups
    }

    /// All's groups, by status in menu order (empty ones dropped).
    func allGroups() -> [TaskGroup] {
        let sort = prefs.sort
        _ = (items.count, all.ids.count)
        if let cached = cachedAllGroups, cached.sort == sort { return cached.groups }
        let groups = TaskGrouping.statusGroups(tasks(all.ids), sort: sort)
        cachedAllGroups = (sort, groups)
        return groups
    }

    /// A channel's groups, filtered by `search` (`#12`, `12` or title words) and the filter
    /// bar's `filters`, client-side.
    func channelGroups(_ channelId: String, search: String = "", filters: TaskFilters = TaskFilters()) -> [TaskGroup] {
        TaskGrouping.statusGroups(channelTasks(channelId, search: search, filters: filters), sort: prefs.sort)
    }

    /// A channel's listed tasks that pass `search` and `filters` (client-side).
    func channelTasks(_ channelId: String, search: String = "", filters: TaskFilters = TaskFilters()) -> [TaskItem] {
        let parsed = TaskGrouping.parseSearch(search)
        return tasks(channel[channelId]?.ids ?? []).filter { TaskGrouping.matches($0, parsed) && filters.matches($0) }
    }

    /// The board's columns for Mine or All (§15.12): every status column; under a status filter
    /// only the picked ones that hold tasks (Colo 6077). Counts are the server's totals when
    /// All is capped.
    func boardColumns(_ scope: TaskScope) -> [TaskBoardColumn] {
        let result = scope == .mine ? mine : all
        let sort = prefs.sort
        let statuses = result.query?.statuses ?? prefs.statuses
        _ = (items.count, result.ids.count)
        if scope == .mine, let cached = cachedMineBoard, cached.sort == sort, cached.statuses == statuses {
            return cached.cols
        }
        if scope == .all, let cached = cachedAllBoard, cached.sort == sort, cached.statuses == statuses {
            return cached.cols
        }
        let groups = TaskGrouping.boardColumns(tasks(result.ids), statuses: statuses, sort: sort)
        let cols = TaskGrouping.shownColumns(TaskGrouping.boardCounts(groups, totals: result.statusTotals), statusFiltered: !statuses.isEmpty)
        if scope == .mine { cachedMineBoard = (sort, statuses, cols) } else { cachedAllBoard = (sort, statuses, cols) }
        return cols
    }

    /// A channel's board (41 as a board): its tasks passing `search` and `filters`.
    func channelBoardColumns(_ channelId: String, search: String = "", filters: TaskFilters = TaskFilters()) -> [TaskBoardColumn] {
        let groups = TaskGrouping.boardColumns(channelTasks(channelId, search: search, filters: filters), statuses: filters.statuses, sort: prefs.sort)
        return TaskGrouping.shownColumns(TaskGrouping.boardCounts(groups, totals: nil), statusFiltered: !filters.statuses.isEmpty)
    }

    #if DEBUG
    /// Preview gallery and tests: seeds lists without a server.
    func debugSeed(tasks: [TaskItem], mineAssigned: [String] = [], mineStarted: [String] = [], allLoaded: Bool = true, channels: [String: [String]] = [:]) {
        for task in tasks { store(task) }
        if !mineAssigned.isEmpty || !mineStarted.isEmpty {
            mine = TaskListResult(phase: .loaded, ids: mineAssigned + mineStarted, assignedIds: mineAssigned, query: TaskQuery(), loadedAt: now())
        }
        if allLoaded {
            all = TaskListResult(phase: .loaded, ids: tasks.map(\.id), query: TaskQuery(), loadedAt: now())
        }
        for (channelId, ids) in channels {
            channel[channelId] = TaskListResult(phase: .loaded, ids: ids, query: TaskQuery(channelIds: [channelId]), loadedAt: now())
        }
    }

    func debugSetPhase(_ phase: TaskListResult.Phase, scope: TaskScope) {
        switch scope {
        case .mine: mine.phase = phase
        case .all: all.phase = phase
        }
    }
    #endif
}

// MARK: Grouping (pure, testable)

/// One section of a task list.
struct TaskGroup: Identifiable, Equatable, Sendable {
    /// `assigned`, `started`, or a status's wire value (`in_progress`, `todo`, …).
    var id: String
    /// The status of a status group (nil for Mine's groups).
    var status: TaskStatus?
    var tasks: [TaskItem]

    var title: String {
        switch id {
        case "assigned": TaskStrings.groupAssigned
        case "started": TaskStrings.groupStarted
        default: status?.name ?? id
        }
    }

    /// The fold key in `TaskListPrefs` for this group in `context`.
    func collapseKey(_ context: TaskListContext) -> String { "\(context.rawValue).\(id)" }
}

/// What the search field asked for: a task number (`#12` / `12`), or title text.
struct TaskSearch: Equatable, Sendable {
    var text: String
    var number: Int?

    var isEmpty: Bool { text.isEmpty }
}

/// One board column (§15.12 §2–3): a status, its cards in list order, and the count its header
/// shows (the server's total for the filters when known, else the cards).
struct TaskBoardColumn: Identifiable, Equatable, Sendable {
    var status: TaskStatus
    var tasks: [TaskItem]
    var count: Int

    var id: String { status.wire }
    var title: String { status.name }
}

/// The filter bar's four filters (§15.12 §7): status, channel, assignee, creator. Not
/// remembered across launches (as the original app); sort is kept apart, per server.
struct TaskFilters: Hashable, Sendable {
    var statuses: Set<TaskStatus> = []
    var channelIds: [String] = []
    var assignees: [AssigneeFilter] = []
    var creators: [AssigneeFilter] = []

    var isEmpty: Bool { statuses.isEmpty && channelIds.isEmpty && assignees.isEmpty && creators.isEmpty }

    /// Clear all: the four filters (not the search or the sort).
    mutating func clear() { self = TaskFilters() }

    /// Client-side, as the server filters: In progress takes In review along.
    func matches(_ task: TaskItem) -> Bool {
        TaskQuery(statuses: statuses, channelIds: channelIds, assignees: assignees, creators: creators).matchesFilters(task)
    }
}

enum TaskGrouping {
    /// `activity`: newest activity first; `activityAsc`: oldest first; `created`: newest first.
    /// Ties by number, highest first.
    static func sort(_ tasks: [TaskItem], by sort: TaskSort) -> [TaskItem] {
        tasks.sorted { lhs, rhs in
            let left: Date?
            let right: Date?
            switch sort {
            case .activity, .activityAsc:
                left = lhs.activityDate
                right = rhs.activityDate
            case .created:
                left = lhs.createdAt
                right = rhs.createdAt
            }
            let l = left ?? .distantPast
            let r = right ?? .distantPast
            if l != r { return sort == .activityAsc ? l < r : l > r }
            return lhs.number > rhs.number
        }
    }

    static func statusRank(_ status: TaskStatus) -> Int {
        switch status.groupKey {
        case .inProgress: 0
        case .todo: 1
        case .backlog: 2
        case .done: 3
        case .closed: 4
        case .inReview: 0
        case .unknown: 5
        }
    }

    /// "Assigned to you" (status order, then `sort`) and "Started by you" (`sort`); empty dropped.
    static func mineGroups(assigned: [TaskItem], started: [TaskItem], sort: TaskSort) -> [TaskGroup] {
        let assignedSorted = assigned.sorted { lhs, rhs in
            let lr = statusRank(lhs.status)
            let rr = statusRank(rhs.status)
            if lr != rr { return lr < rr }
            let l = (sort == .created ? lhs.createdAt : lhs.activityDate) ?? .distantPast
            let r = (sort == .created ? rhs.createdAt : rhs.activityDate) ?? .distantPast
            if l != r { return sort == .activityAsc ? l < r : l > r }
            return lhs.number > rhs.number
        }
        var groups: [TaskGroup] = []
        if !assignedSorted.isEmpty { groups.append(TaskGroup(id: "assigned", status: nil, tasks: assignedSorted)) }
        if !started.isEmpty { groups.append(TaskGroup(id: "started", status: nil, tasks: self.sort(started, by: sort))) }
        return groups
    }

    /// By `groupKey` in menu order (In review under In progress), then any unknown status;
    /// empty groups dropped.
    static func statusGroups(_ tasks: [TaskItem], sort: TaskSort) -> [TaskGroup] {
        let sorted = self.sort(tasks, by: sort)
        var buckets: [TaskStatus: [TaskItem]] = Dictionary(minimumCapacity: 6)
        for task in sorted {
            buckets[task.status.groupKey, default: []].append(task)
        }
        var groups: [TaskGroup] = []
        groups.reserveCapacity(buckets.count)
        for status in TaskStatus.menuOrder + [.unknown] {
            if let members = buckets[status], !members.isEmpty {
                groups.append(TaskGroup(id: status.wire, status: status, tasks: members))
            }
        }
        return groups
    }

    /// The board's columns (§15.12 §2): In progress · Todo · Backlog · Done · Closed, empty ones
    /// kept (fixed places); under a status filter only the picked columns. In review sits in In
    /// progress. Tasks of an unknown status have no column.
    static func boardColumns(_ tasks: [TaskItem], statuses: Set<TaskStatus>, sort: TaskSort) -> [TaskGroup] {
        let sorted = self.sort(tasks, by: sort)
        var buckets: [TaskStatus: [TaskItem]] = Dictionary(minimumCapacity: 6)
        for task in sorted {
            buckets[task.status.groupKey, default: []].append(task)
        }
        let picked = Set(statuses.map(\.groupKey))
        let shown = picked.isEmpty ? TaskStatus.menuOrder : TaskStatus.menuOrder.filter(picked.contains)
        return shown.map { status in
            TaskGroup(id: status.wire, status: status, tasks: buckets[status] ?? [])
        }
    }

    /// Columns with their header counts: `totals` (the server's, per grouped status) when given
    /// and not below what is held, else the cards held.
    static func boardCounts(_ groups: [TaskGroup], totals: [TaskStatus: Int]?) -> [TaskBoardColumn] {
        groups.compactMap { group in
            guard let status = group.status else { return nil }
            let total = totals?[status].map { max($0, group.tasks.count) } ?? group.tasks.count
            return TaskBoardColumn(status: status, tasks: group.tasks, count: total)
        }
    }

    /// Under a status filter an empty column is left out (Colo 6077); unfiltered, every column
    /// keeps its place, empty or not (45c).
    static func shownColumns(_ columns: [TaskBoardColumn], statusFiltered: Bool) -> [TaskBoardColumn] {
        statusFiltered ? columns.filter { $0.count > 0 || !$0.tasks.isEmpty } : columns
    }

    /// Counts by status with In review added to In progress (the board's columns).
    static func groupedTotals(_ counts: [TaskStatus: Int]) -> [TaskStatus: Int] {
        var totals: [TaskStatus: Int] = [:]
        for (status, count) in counts where status != .unknown {
            totals[status.groupKey, default: 0] += count
        }
        return totals
    }

    /// Open tasks: Todo and In progress (with In review), not Backlog (§15.13).
    static func openCount(_ tasks: [TaskItem]) -> Int {
        tasks.filter(\.status.isOpen).count
    }

    /// Open (Todo, In progress, In review) with no activity for 3 days.
    static func isStale(_ task: TaskItem, now: Date = Date()) -> Bool {
        guard task.status.isOpen, let date = task.activityDate else { return false }
        return date < now.addingTimeInterval(-3 * 24 * 3600)
    }

    /// Where a task belongs in Mine for this person (realtime patches). With a status filter
    /// (`statusFiltered`) neither group is limited by status here: the filter decides.
    static func mineMembership(_ task: TaskItem, me: String, now: Date, statusFiltered: Bool = false) -> (assigned: Bool, started: Bool) {
        let mine: (TaskActor?) -> Bool = { $0?.type == "user" && $0?.id == me }
        let fromMyMessage = (task.sourceSenderType ?? "user") == "user" && task.sourceSenderId == me
        let mineOrigin = mine(task.creator) || fromMyMessage
        if statusFiltered { return (mine(task.assignee), mineOrigin) }
        let assigned = mine(task.assignee) && [.inProgress, .inReview, .todo, .backlog].contains(task.status)
        let recentDone = task.status == .done && (task.completedAt ?? task.activityDate).map { $0 >= now.addingTimeInterval(-TaskStore.recentDoneWindow) } == true
        let started = mineOrigin && (!task.status.isFinished || recentDone)
        return (assigned, started)
    }

    /// `#12` or `12` → number 12 (also sent as `q`); other text → title search. ≤ 200 characters.
    static func parseSearch(_ raw: String) -> TaskSearch {
        let text = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(TaskQuery.maxSearchLength))
        var digits = Substring(text)
        if digits.hasPrefix("#") { digits = digits.dropFirst() }
        let number = !digits.isEmpty && digits.allSatisfy(\.isASCIIDigitCharacter) ? Int(digits) : nil
        return TaskSearch(text: text, number: number)
    }

    /// Client-side match (channel lists): the number, or the title containing the text.
    static func matches(_ task: TaskItem, _ search: TaskSearch) -> Bool {
        guard !search.isEmpty else { return true }
        if let number = search.number, task.number == number { return true }
        return task.title.range(of: search.text, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}

private extension Character {
    var isASCIIDigitCharacter: Bool { isASCII && isNumber }
}

// MARK: Preferences

/// How a task list is shown (§15.12 §1): the list (default) or the board.
enum TaskViewMode: String, Sendable, Hashable {
    case list
    case board
}

/// The Tasks lists' choices, per server (UserDefaults `raft.tasks.<serverId>.<name>`): scope,
/// sort, list or board (the Tasks tab and channel task lists apart), folded groups, last channel
/// used for a new task. The filter bar's four filters live here too but are not saved (§15.12
/// §7, as the original app): they last while the app runs.
@MainActor
@Observable
final class TaskListPrefs {
    var scope: TaskScope { didSet { save(scope.rawValue, "scope") } }
    var sort: TaskSort { didSet { save(sort.rawValue, "sort") } }
    /// The Tasks tab: list or board.
    var tabView: TaskViewMode { didSet { save(tabView.rawValue, "view") } }
    /// Channel task lists (41): list or board.
    var channelView: TaskViewMode { didSet { save(channelView.rawValue, "channelView") } }
    var statuses: Set<TaskStatus> = []
    var channelIds: [String] = []
    var assignees: [AssigneeFilter] = []
    var creators: [AssigneeFilter] = []
    private(set) var collapsed: Set<String> { didSet { save(collapsed.sorted(), "collapsed") } }
    var lastChannelId: String? { didSet { save(lastChannelId, "lastChannelId") } }

    /// Folded until opened: Backlog, Done and Closed in All and in channel lists.
    static let defaultCollapsed: Set<String> = [
        "all.backlog", "all.done", "all.closed",
        "channel.backlog", "channel.done", "channel.closed",
    ]

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let prefix: String

    /// `defaults: nil` keeps everything in memory (previews, tests).
    /// When `accountId` is supplied, keys are partitioned per `(accountId, serverId)` so two
    /// accounts on the same server never share task list preferences.
    init(serverId: String, accountId: String? = nil, defaults: UserDefaults?) {
        self.defaults = defaults
        let keyPrefix: String
        if let accountId, !accountId.isEmpty {
            keyPrefix = "raft.tasks.\(accountId).\(serverId)."
        } else {
            keyPrefix = "raft.tasks.\(serverId)."
        }
        prefix = keyPrefix
        let read: (String) -> Any? = { name in defaults?.object(forKey: keyPrefix + name) }
        scope = (read("scope") as? String).flatMap(TaskScope.init(rawValue:)) ?? .mine
        sort = (read("sort") as? String).flatMap(TaskSort.init(rawValue:)) ?? .activity
        tabView = (read("view") as? String).flatMap(TaskViewMode.init(rawValue:)) ?? .list
        channelView = (read("channelView") as? String).flatMap(TaskViewMode.init(rawValue:)) ?? .list
        // Filters saved by builds before the filter bar: no longer restored, so dropped.
        for name in ["statuses", "channels", "assignees"] { defaults?.removeObject(forKey: keyPrefix + name) }
        collapsed = (read("collapsed") as? [String]).map(Set.init) ?? Self.defaultCollapsed
        lastChannelId = read("lastChannelId") as? String
    }

    func isCollapsed(_ key: String) -> Bool { collapsed.contains(key) }

    func setCollapsed(_ key: String, _ folded: Bool) {
        if folded { collapsed.insert(key) } else { collapsed.remove(key) }
    }

    func toggleCollapsed(_ key: String) { setCollapsed(key, !isCollapsed(key)) }

    var hasFilters: Bool { !filters.isEmpty }

    /// The four filters together (the filter bar).
    var filters: TaskFilters {
        get { TaskFilters(statuses: statuses, channelIds: channelIds, assignees: assignees, creators: creators) }
        set {
            if statuses != newValue.statuses { statuses = newValue.statuses }
            if channelIds != newValue.channelIds { channelIds = newValue.channelIds }
            if assignees != newValue.assignees { assignees = newValue.assignees }
            if creators != newValue.creators { creators = newValue.creators }
        }
    }

    /// Clear all: status, channel, assignee and creator (not the search or the sort).
    func clearFilters() {
        filters = TaskFilters()
    }

    /// The choices as a query (search text is the view's).
    func query(search: String? = nil) -> TaskQuery {
        TaskQuery(statuses: statuses, channelIds: channelIds, assignees: assignees, creators: creators, q: search, sort: sort)
    }

    private func save(_ value: Any?, _ name: String) {
        guard let defaults else { return }
        if let value { defaults.set(value, forKey: prefix + name) } else { defaults.removeObject(forKey: prefix + name) }
    }
}
