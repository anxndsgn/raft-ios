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

    var isLoaded: Bool { phase == .loaded }
}

/// The tasks of the selected server (§15): an entity cache by id, ref lookup for `#12` chips,
/// the Mine / All / per-channel lists, writes with read-only guard and rollback, permissions,
/// per-server list preferences, and realtime patches. Created by `Workspace` as `taskStore`.
@MainActor
@Observable
final class TaskStore {
    /// Every task seen, by id.
    private(set) var items: [String: TaskItem] = [:]
    /// `"channelId#n"` → task id.
    private(set) var idsByRef: [String: String] = [:]
    /// Refs answered 404 (not found).
    private(set) var missingRefs: Set<String> = []
    /// Deleted while known (`task:deleted`, a 404 on reload, or our own delete).
    private(set) var deletedIds: Set<String> = []

    private(set) var mine = TaskListResult()
    private(set) var all = TaskListResult()
    private(set) var channel: [String: TaskListResult] = [:]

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
        preferences: AppPreferences,
        channelList: ChannelListStore,
        prefsDefaults: UserDefaults? = .standard
    ) {
        self.api = api
        self.serverId = serverId
        self.currentUserId = currentUserId
        self.preferences = preferences
        self.channelList = channelList
        prefs = TaskListPrefs(serverId: serverId, defaults: prefsDefaults)
    }

    // MARK: Lookup

    func task(id: String) -> TaskItem? { items[id] }

    func isDeleted(_ id: String) -> Bool { deletedIds.contains(id) }

    func tasks(_ ids: [String]) -> [TaskItem] { ids.compactMap { items[$0] } }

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
        func restricted(_ base: Set<TaskStatus>) -> Set<TaskStatus> {
            guard !query.statuses.isEmpty else { return base }
            return base.intersection(Set(query.statuses.map(\.groupKey)))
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
        let queries = [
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
        for task in assignedTasks + startedTasks { store(task) }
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
        do {
            while true {
                let answer = try await api.serverTasks(page)
                guard generation == generations["all"] else { return }
                collected.append(contentsOf: answer.tasks)
                guard let cursor = answer.nextCursor, collected.count < Self.allCap, !answer.tasks.isEmpty else { break }
                page.cursor = cursor
            }
        } catch {
            guard generation == generations["all"] else { return }
            fail(&all, error)
            return
        }
        let tasks = Array(Self.unique(collected).prefix(Self.allCap))
        for task in tasks { store(task) }
        all = TaskListResult(phase: .loaded, ids: tasks.map(\.id), query: query, loadedAt: now())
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
            for task in tasks { store(task) }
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
            return counts.openCount
        }
        if channel[channelId]?.isLoaded != true { await loadChannel(channelId) }
        guard channel[channelId]?.isLoaded == true else { return nil }
        return tasks(channel[channelId]?.ids ?? []).filter { $0.status.isOpen }.count
    }

    /// After a reconnect: reload what is loaded, with the same queries.
    func refreshLoaded() async {
        if mine.isLoaded { await loadMine(query: mine.query ?? TaskQuery()) }
        if all.isLoaded { await loadAll(query: all.query ?? TaskQuery()) }
        for (channelId, result) in channel where result.isLoaded {
            await loadChannel(channelId)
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
            upsert(task)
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
        channelList.channels.filter { $0.isBrowsable && canWrite(channelId: $0.id) }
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
        upsert(task)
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

    /// Into the cache and every loaded list it belongs to (or out of those it left).
    func upsert(_ task: TaskItem) {
        store(task)
        // As held: with what `store` kept from the copy before (the source sender, for Mine).
        patchLists(with: items[task.id] ?? task)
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
        items[task.id] = task
        idsByRef[task.refKey] = task.id
        missingRefs.remove(task.refKey)
        deletedIds.remove(task.id)
    }

    private func patchLists(with task: TaskItem) {
        if mine.isLoaded {
            let membership = TaskGrouping.mineMembership(task, me: currentUserId, now: now())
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
        if let task = items[id] {
            idsByRef[task.refKey] = nil
            missingRefs.insert(task.refKey)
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
        let assignedSet = Set(mine.assignedIds)
        let assigned = tasks(mine.assignedIds)
        let started = tasks(mine.ids.filter { !assignedSet.contains($0) })
        return TaskGrouping.mineGroups(assigned: assigned, started: started, sort: prefs.sort)
    }

    /// All's groups, by status in menu order (empty ones dropped).
    func allGroups() -> [TaskGroup] {
        TaskGrouping.statusGroups(tasks(all.ids), sort: prefs.sort)
    }

    /// A channel's groups, filtered by `search` client-side (`#12`, `12` or title words).
    func channelGroups(_ channelId: String, search: String = "") -> [TaskGroup] {
        let parsed = TaskGrouping.parseSearch(search)
        let listed = tasks(channel[channelId]?.ids ?? []).filter { TaskGrouping.matches($0, parsed) }
        return TaskGrouping.statusGroups(listed, sort: prefs.sort)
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
        TaskStatus.menuOrder.firstIndex(of: status.groupKey) ?? TaskStatus.menuOrder.count
    }

    /// "Assigned to you" (status order, then `sort`) and "Started by you" (`sort`); empty dropped.
    static func mineGroups(assigned: [TaskItem], started: [TaskItem], sort: TaskSort) -> [TaskGroup] {
        let assignedSorted = self.sort(assigned, by: sort).enumerated().sorted { lhs, rhs in
            let l = statusRank(lhs.element.status)
            let r = statusRank(rhs.element.status)
            return l != r ? l < r : lhs.offset < rhs.offset
        }.map(\.element)
        var groups: [TaskGroup] = []
        if !assignedSorted.isEmpty { groups.append(TaskGroup(id: "assigned", status: nil, tasks: assignedSorted)) }
        if !started.isEmpty { groups.append(TaskGroup(id: "started", status: nil, tasks: self.sort(started, by: sort))) }
        return groups
    }

    /// By `groupKey` in menu order (In review under In progress), then any unknown status;
    /// empty groups dropped.
    static func statusGroups(_ tasks: [TaskItem], sort: TaskSort) -> [TaskGroup] {
        let sorted = self.sort(tasks, by: sort)
        var groups: [TaskGroup] = []
        for status in TaskStatus.menuOrder + [.unknown] {
            let members = sorted.filter { $0.status.groupKey == status }
            if !members.isEmpty { groups.append(TaskGroup(id: status.wire, status: status, tasks: members)) }
        }
        return groups
    }

    /// Open (Todo, In progress, In review) with no activity for 3 days.
    static func isStale(_ task: TaskItem, now: Date = Date()) -> Bool {
        guard task.status.isOpen, let date = task.activityDate else { return false }
        return date < now.addingTimeInterval(-3 * 24 * 3600)
    }

    /// Where a task belongs in Mine for this person (realtime patches).
    static func mineMembership(_ task: TaskItem, me: String, now: Date) -> (assigned: Bool, started: Bool) {
        let mine: (TaskActor?) -> Bool = { $0?.type == "user" && $0?.id == me }
        let assigned = mine(task.assignee) && [.inProgress, .inReview, .todo, .backlog].contains(task.status)
        let fromMyMessage = (task.sourceSenderType ?? "user") == "user" && task.sourceSenderId == me
        let mineOrigin = mine(task.creator) || fromMyMessage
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

/// The Tasks lists' choices, per server (UserDefaults `raft.tasks.<serverId>.<name>`): scope,
/// sort, filters, folded groups, last channel used for a new task.
@MainActor
@Observable
final class TaskListPrefs {
    var scope: TaskScope { didSet { save(scope.rawValue, "scope") } }
    var sort: TaskSort { didSet { save(sort.rawValue, "sort") } }
    var statuses: Set<TaskStatus> { didSet { save(TaskStatus.allCases.filter(statuses.contains).map(\.wire), "statuses") } }
    var channelIds: [String] { didSet { save(channelIds, "channels") } }
    var assignees: [AssigneeFilter] { didSet { save(assignees.map(\.wire), "assignees") } }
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
    init(serverId: String, defaults: UserDefaults?) {
        self.defaults = defaults
        let keyPrefix = "raft.tasks.\(serverId)."
        prefix = keyPrefix
        let read: (String) -> Any? = { name in defaults?.object(forKey: keyPrefix + name) }
        scope = (read("scope") as? String).flatMap(TaskScope.init(rawValue:)) ?? .mine
        sort = (read("sort") as? String).flatMap(TaskSort.init(rawValue:)) ?? .activity
        statuses = Set(((read("statuses") as? [String]) ?? []).map { TaskStatus(wire: $0) }.filter { $0 != .unknown })
        channelIds = (read("channels") as? [String]) ?? []
        assignees = ((read("assignees") as? [String]) ?? []).compactMap(AssigneeFilter.init(wire:))
        collapsed = (read("collapsed") as? [String]).map(Set.init) ?? Self.defaultCollapsed
        lastChannelId = read("lastChannelId") as? String
    }

    func isCollapsed(_ key: String) -> Bool { collapsed.contains(key) }

    func setCollapsed(_ key: String, _ folded: Bool) {
        if folded { collapsed.insert(key) } else { collapsed.remove(key) }
    }

    func toggleCollapsed(_ key: String) { setCollapsed(key, !isCollapsed(key)) }

    var hasFilters: Bool { !statuses.isEmpty || !channelIds.isEmpty || !assignees.isEmpty }

    func clearFilters() {
        statuses = []
        channelIds = []
        assignees = []
    }

    /// The saved choices as a query (search text is the view's).
    func query(search: String? = nil) -> TaskQuery {
        TaskQuery(statuses: statuses, channelIds: channelIds, assignees: assignees, q: search, sort: sort)
    }

    private func save(_ value: Any?, _ name: String) {
        guard let defaults else { return }
        if let value { defaults.set(value, forKey: prefix + name) } else { defaults.removeObject(forKey: prefix + name) }
    }
}
