import Foundation
import Observation

// The task page's logic (42), kept apart from the views so it can be tested: resolving a
// `TaskRef`, who may do what, the assignee choice → write mapping and the edit diff.

/// What a choice in the assignee picker sends (42d).
enum TaskAssigneeWrite: Equatable, Sendable {
    /// `PATCH claim` ("Assign to me", or picking myself).
    case claim
    /// `PATCH unclaim` (Unassigned while I hold the task).
    case unclaim
    /// `PATCH assignee` with `expectedRevision` (anyone else, or Unassigned for someone else's task).
    case assign(TaskActor?)

    /// The write for `choice` on `task`; nil when it would change nothing.
    static func make(_ choice: AssigneeChoice, task: TaskItem, currentUserId: String) -> TaskAssigneeWrite? {
        let me = TaskActor(type: "user", id: currentUserId)
        let current = task.assignee
        switch choice {
        case .me:
            return same(current, me) ? nil : .claim
        case .unassigned:
            guard let current else { return nil }
            return same(current, me) ? .unclaim : .assign(nil)
        case .actor(let actor):
            if same(current, actor) { return nil }
            return same(actor, me) ? .claim : .assign(actor)
        }
    }

    /// Same person or agent (names are not compared: one side may lack it).
    static func same(_ lhs: TaskActor?, _ rhs: TaskActor?) -> Bool {
        lhs?.type == rhs?.type && lhs?.id == rhs?.id
    }
}

/// The 42f edit sheet's changes, as `PATCH tasks/:id` wants them: only what changed.
struct TaskEditDiff: Equatable, Sendable {
    var title: String?
    var description: String?
    var clearDescription = false

    enum Problem: Error, Equatable { case titleRequired }

    /// Nothing to send.
    var isEmpty: Bool { title == nil && description == nil && !clearDescription }

    /// The trimmed title and description against `task`. An empty title is a problem; a cleared
    /// description is `clearDescription`. A description the page never read (a summary row) is
    /// not cleared by an empty field.
    static func make(task: TaskItem, title: String, description: String) -> Result<TaskEditDiff, Problem> {
        let newTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newTitle.isEmpty else { return .failure(.titleRequired) }
        var diff = TaskEditDiff()
        if newTitle != task.title.trimmingCharacters(in: .whitespacesAndNewlines) { diff.title = newTitle }
        let newDescription = description.trimmingCharacters(in: .whitespacesAndNewlines)
        if let old = originalDescription(task) {
            if newDescription != old {
                if newDescription.isEmpty { diff.clearDescription = true } else { diff.description = newDescription }
            }
        } else if !newDescription.isEmpty {
            diff.description = newDescription
        }
        return .success(diff)
    }

    /// The fields differ from the task (Save turns on; an emptied title counts, so Save can say why).
    static func isDirty(task: TaskItem, title: String, description: String) -> Bool {
        let newTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if newTitle != task.title.trimmingCharacters(in: .whitespacesAndNewlines) { return true }
        let newDescription = description.trimmingCharacters(in: .whitespacesAndNewlines)
        return newDescription != (originalDescription(task) ?? "")
    }

    /// The description as held; nil when the row says there is one but carries no text.
    static func originalDescription(_ task: TaskItem) -> String? {
        if let text = task.description { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return task.hasDescription ? nil : ""
    }

    /// Sends the diff. `expectedRevision`: after a conflict, the revision "Save again" replaces.
    @MainActor
    func send(_ task: TaskItem, to store: TaskStore, expectedRevision: Int64? = nil) async -> Result<TaskItem, TaskActionError> {
        await store.edit(task, title: title, description: description, clearDescription: clearDescription, expectedRevision: expectedRevision)
    }
}

/// Who may do what on the page (§15.5, 42i), and what stands in for the composer.
struct TaskPageAccess: Equatable, Sendable {
    /// What replaces the composer without write access (42i).
    enum Bar: Equatable, Sendable {
        /// The composer: the person can write.
        case none
        /// "Join #ship-mobile to work on this task" + Join.
        case join(channelName: String)
        /// "This channel is archived." (no button).
        case archived
        /// "This is an older task and can't be changed here." (no button).
        case legacy
    }

    var canEdit = false
    var canAssign = false
    var canDelete = false
    /// Done: the assignee row is locked and the footnote says so.
    var assigneeLocked = false
    var bar: Bar = .none

    /// `legacy`: the server has no v2 conversation for the task (409 on ensure).
    @MainActor
    static func make(task: TaskItem, store: TaskStore, channelName: String, legacy: Bool = false) -> TaskPageAccess {
        var access = TaskPageAccess()
        let readOnly = task.isReadOnly || legacy
        access.canEdit = store.canEdit(task) && !readOnly
        access.canAssign = access.canEdit && store.canAssign(task)
        access.canDelete = access.canEdit && store.canDelete(task)
        access.assigneeLocked = access.canEdit && task.status == .done
        if store.channelList.channel(id: task.channelId)?.isArchived == true {
            access.bar = .archived
        } else if readOnly {
            access.bar = .legacy
        } else if !store.canWrite(channelId: task.channelId) {
            access.bar = .join(channelName: channelName)
        }
        return access
    }
}

/// One step of a task's history (42g), formatted (research §4, the old app's
/// `TaskConversationDetailsApi.kt`).
struct TaskHistoryLine: Identifiable, Equatable {
    enum Detail: Equatable {
        case none
        case text(String)
        /// One "Title: old → new" line per field.
        case fields([String])
        /// Chip → chip, with the backlog reason under it.
        case status(from: TaskStatus, to: TaskStatus, reason: String?)
        /// A message linked to the task (`message_linked`): its sender and excerpt, quoted;
        /// `messageId` opens it in the task's channel (nil when deleted or not given).
        case message(sender: String?, excerpt: String?, messageId: String?)
    }

    var id: String
    var title: String
    /// `actorName`, else `actorType`.
    var actor: String
    var date: Date?
    /// The marker square's status; nil draws the neutral stone square.
    var marker: TaskStatus?
    var detail: Detail

    /// `name` resolves an assignee id to a name (`assignee_changed` carries ids only).
    static func make(_ event: TaskHistoryEvent, name: (TaskActor) -> String) -> TaskHistoryLine {
        let payload = event.payload
        let actor = [event.actorName, event.actorType].compactMap { $0 }.first { !$0.isEmpty } ?? ""
        return TaskHistoryLine(
            id: event.id,
            title: title(event.eventType),
            actor: actor,
            date: event.createdAt,
            marker: marker(event.eventType, payload),
            detail: detail(event.eventType, payload, name: name)
        )
    }

    static func title(_ type: String) -> String {
        switch type {
        case "created": return L10n.t("ios_task_hist_created", "Created task")
        case "amended": return L10n.t("ios_task_hist_amended", "Updated task")
        case "status_changed": return L10n.t("ios_task_hist_status", "Changed status")
        case "assignee_changed": return L10n.t("ios_task_hist_assignee", "Changed assignee")
        case "reopened": return L10n.t("ios_task_hist_reopened", "Reopened task")
        case "closed": return L10n.t("ios_task_hist_closed", "Closed task")
        case "message_linked": return L10n.t("ios_task_hist_message_linked", "Linked a message")
        default:
            // "priority_changed" → "Priority changed".
            let words = type.replacingOccurrences(of: "_", with: " ")
            return words.prefix(1).uppercased() + words.dropFirst()
        }
    }

    /// The first of `to`, `status`, `from` that is a real status; else Closed for `closed`, In
    /// progress for `reopened`; else none.
    static func marker(_ type: String, _ payload: JSONValue) -> TaskStatus? {
        for key in ["to", "status", "from"] {
            if let status = exactStatus(payload[key]?.stringValue) { return status }
        }
        switch type {
        case "closed": return .closed
        case "reopened": return .inProgress
        default: return nil
        }
    }

    static func detail(_ type: String, _ payload: JSONValue, name: (TaskActor) -> String) -> Detail {
        switch type {
        case "created":
            let number = display(payload["taskNumber"]) ?? "—"
            let status = TaskStatus(wire: payload["status"]?.stringValue ?? "todo")
            return .text(L10n.f("ios_task_hist_created_detail", "Task #%1$@ · Status: %2$@", number, status.name))
        case "status_changed", "closed", "reopened":
            let fromText = payload["from"]?.stringValue
            let toText = payload["to"]?.stringValue
            if let from = exactStatus(fromText), let to = exactStatus(toText) {
                let reason = to == .backlog ? trimmed(payload["reason"]?.stringValue) : nil
                return .status(from: from, to: to, reason: reason)
            }
            if fromText == nil && toText == nil { return raw(payload) }
            return .text("\(statusText(fromText)) → \(statusText(toText))")
        case "amended":
            guard let changes = payload["changes"]?.objectValue, !changes.isEmpty else { return raw(payload) }
            let order = ["title", "description"]
            let keys = changes.keys.sorted { lhs, rhs in
                let left = order.firstIndex(of: lhs) ?? order.count
                let right = order.firstIndex(of: rhs) ?? order.count
                return left == right ? lhs < rhs : left < right
            }
            let lines = keys.map { key in
                let change = changes[key] ?? .null
                return L10n.f("ios_task_hist_field", "%1$@: %2$@ → %3$@", fieldLabel(key), display(change["from"]) ?? "—", display(change["to"]) ?? "—")
            }
            return .fields(lines)
        case "assignee_changed":
            guard let id = payload["assigneeId"]?.stringValue, !id.isEmpty else {
                return .text(L10n.t("ios_task_hist_unassigned", "Unassigned"))
            }
            let type = payload["assigneeType"]?.stringValue == "agent" ? "agent" : "user"
            let given = payload["assigneeName"]?.stringValue
            let who = given.flatMap { $0.isEmpty ? nil : $0 } ?? name(TaskActor(type: type, id: id))
            return .text(L10n.f("ios_task_hist_assigned", "Assigned to %1$@", who))
        case "message_linked":
            return message(payload) ?? Detail.none
        default:
            return message(payload) ?? raw(payload)
        }
    }

    /// The linked message: `payload.message` (`excerpt`, `senderName`, `messageId`, `deleted`),
    /// else the payload's own `messageId`. Nil when the payload names no message.
    static func message(_ payload: JSONValue) -> Detail? {
        let message = payload["message"]?.objectValue.map(JSONValue.object)
        let id = trimmed(message?["messageId"]?.stringValue) ?? trimmed(payload["messageId"]?.stringValue)
        guard message != nil || id != nil else { return nil }
        // A deleted message: the title alone.
        if message?["deleted"]?.boolValue == true { return Detail.none }
        let excerpt = trimmed(message?["excerpt"]?.stringValue)?
            .replacingOccurrences(of: "\n", with: " ")
        let sender = trimmed(message?["senderName"]?.stringValue)
        if excerpt == nil && id == nil { return Detail.none }
        return .message(sender: sender, excerpt: excerpt, messageId: id)
    }

    /// Any other event: `key: value · key: value` of its plain values (sorted by key), skipping
    /// nulls, `false`, ids and nested objects or lists, so no row ever shows raw JSON.
    static func raw(_ payload: JSONValue) -> Detail {
        guard let object = payload.objectValue else { return .none }
        let parts = object.keys.sorted().compactMap { key -> String? in
            guard let value = object[key], !value.isNull, value.boolValue != false else { return nil }
            if value.objectValue != nil || value.arrayValue != nil { return nil }
            if key == "id" || key.hasSuffix("Id") || key.hasSuffix("_id") { return nil }
            guard let text = display(value), !text.isEmpty else { return nil }
            return "\(key): \(text)"
        }
        return parts.isEmpty ? .none : .text(parts.joined(separator: " · "))
    }

    /// A payload value as text: strings as they are, whole numbers without ".0", nil for null.
    static func display(_ value: JSONValue?) -> String? {
        guard let value, !value.isNull else { return nil }
        switch value {
        case .string(let text): return text
        case .number(let number):
            if number.rounded() == number, abs(number) < 1e15 { return String(Int64(number)) }
            return String(number)
        case .bool(let flag): return flag ? "true" : "false"
        default: return value.jsonString()
        }
    }

    private static func exactStatus(_ text: String?) -> TaskStatus? {
        guard let text, let status = TaskStatus(rawValue: text.lowercased()), status != .unknown else { return nil }
        return status
    }

    private static func trimmed(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    private static func statusText(_ text: String?) -> String {
        guard let text else { return "—" }
        return exactStatus(text)?.name ?? text
    }

    private static func fieldLabel(_ key: String) -> String {
        switch key {
        case "title": L10n.t("ios_task_edit_title", "Title")
        case "description": L10n.t("ios_task_edit_desc", "Description")
        default: key
        }
    }
}

/// Opens the 42f sheet; `focusDescription` from "Add a description".
struct TaskEditRequest: Identifiable, Equatable {
    let id = UUID()
    var task: TaskItem
    var focusDescription = false
}

/// The task page's state: the task (live from `TaskStore`), its conversation, and the sheets and
/// dialogs the head opens.
@MainActor
@Observable
final class TaskPageModel {
    enum Phase: Equatable {
        case loading
        case loaded
        /// 404 or a live `task:deleted`.
        case deleted
        /// Not found for another reason (network): Retry.
        case failed
    }

    /// The discussion under the head.
    enum Discussion: Equatable {
        /// Not known yet (the task is loading, or the conversation is being made).
        case pending
        /// The task's conversation channel.
        case ready(String)
        /// Read-only mode (no `POST conversation`), or the request failed: head only.
        case unavailable
        /// The server has no v2 conversation for this task (an older task).
        case legacy
    }

    let ref: TaskRef
    @ObservationIgnored let tasks: TaskStore
    private(set) var phase: Phase = .loading
    private(set) var discussion: Discussion = .pending
    private(set) var taskId: String?
    /// The history row's count (`GET tasks/:id/history`), once read.
    private(set) var historyCount: Int?
    /// The task as last seen, for the moments it is gone from the store (deleting it here).
    private(set) var snapshot: TaskItem?
    /// Deleted from this page: it pops instead of showing the deleted state.
    private(set) var deletingHere = false

    var editing: TaskEditRequest?
    var pickingAssignee = false
    var confirmingDelete = false
    var askingBacklog = false
    /// The head is on screen (the capsule's tap scrolls to it only when it is not).
    var headInView = true
    /// Haptics (`.selection` on a status pick, `.success` on claim / assign, `.error`).
    private(set) var selectionTick = 0
    private(set) var successTick = 0
    private(set) var errorTick = 0

    /// The facts card's Source line, for `sourceKey` (the source message id).
    private var sourceLine: TaskFacts.SourceState = .idle
    private var sourceKey: String?

    @ObservationIgnored private var ensureAsked = false
    @ObservationIgnored private var isLoading = false

    init(ref: TaskRef, tasks: TaskStore) {
        self.ref = ref
        self.tasks = tasks
        let cached = ref.taskId.flatMap(tasks.task(id:)) ?? tasks.cachedTask(channelId: ref.channelId, number: ref.number)
        if let cached {
            taskId = cached.id
            snapshot = cached
            phase = .loaded
        }
        // A known conversation opens the discussion at once (no swap from the head-only page).
        if let id = ref.conversationChannelId ?? cached?.conversationChannelId, !id.isEmpty {
            discussion = .ready(id)
        }
    }

    /// The task, live.
    var task: TaskItem? {
        if let taskId, let live = tasks.task(id: taskId) { return live }
        return deletingHere ? snapshot : nil
    }

    var number: Int { task?.number ?? ref.number }

    var isDeleted: Bool {
        if deletingHere { return false }
        if phase == .deleted { return true }
        if let taskId, tasks.isDeleted(taskId) { return true }
        return false
    }

    /// "ship-mobile" (no #).
    var channelName: String {
        var name = task?.channelName ?? ref.channelName ?? tasks.channelList.channel(id: ref.channelId)?.name ?? ""
        while name.hasPrefix("#") { name.removeFirst() }
        return name
    }

    var access: TaskPageAccess {
        guard let task else { return TaskPageAccess() }
        return TaskPageAccess.make(task: task, store: tasks, channelName: "#\(channelName)", legacy: discussion == .legacy)
    }

    /// The conversation the discussion is.
    var conversationRef: ConversationRef? {
        guard case .ready(let id) = discussion else { return nil }
        return ConversationRef(channelId: id, title: channelName, kind: .task)
    }

    /// Where the page's discussion opens (§15.5, XIN 5911): always at the top, the head fully in
    /// view and the discussion's earliest messages under it, however long it is; never on the
    /// latest message, and nothing scrolls it after the first frame. A discussion longer than a
    /// screen shows "jump to latest"; arrivals leave the list where it is; a send of one's own
    /// goes to the end as in a channel (send-flow §3). Decided before the rows are laid out.
    /// `loadedCount`: the messages already loaded, when known (they no longer change the choice).
    func opensAtTop(loadedCount: Int?) -> Bool {
        Self.opensAtTop(loadedCount: loadedCount, replyCount: task?.conversationReplyCount)
    }

    /// The initial anchor's choice for any discussion length (§15.5): the top.
    nonisolated static func opensAtTop(loadedCount: Int?, replyCount: Int?) -> Bool { true }

    /// The Source line read for `messageId`; idle until read (or for another message). A line
    /// read by an earlier page of the task shows at once (a reopened page has it on its first frame).
    func source(for messageId: String?) -> TaskFacts.SourceState {
        guard let messageId else { return .idle }
        if sourceKey == messageId { return sourceLine }
        return Self.readSources[messageId] ?? .idle
    }

    func setSource(_ state: TaskFacts.SourceState, for messageId: String) {
        sourceKey = messageId
        sourceLine = state
        guard case .loaded = state else { return }
        if Self.readSources.count >= 200 { Self.readSources.removeAll() }
        Self.readSources[messageId] = state
    }

    /// Source lines read this run, by message id (ids are unique across servers).
    private static var readSources: [String: TaskFacts.SourceState] = [:]

    static func clearReadSources() {
        readSources.removeAll()
    }

    // MARK: Loading

    /// The task (cache, then the full row), then its conversation.
    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        if let taskId, tasks.isDeleted(taskId) {
            phase = .deleted
            return
        }
        let loaded: TaskItem
        if let cached = ref.taskId.flatMap(tasks.task(id:)) ?? tasks.cachedTask(channelId: ref.channelId, number: ref.number) {
            show(cached)
            // List rows are summaries (no description, no conversation id): read the full row.
            guard let fresh = await tasks.reload(cached) else {
                phase = .deleted
                return
            }
            loaded = fresh
        } else {
            if phase != .loaded { phase = .loading }
            if let fetched = await tasks.task(channelId: ref.channelId, number: ref.number) {
                loaded = fetched
            } else {
                phase = tasks.isMissing(channelId: ref.channelId, number: ref.number) ? .deleted : .failed
                return
            }
        }
        show(loaded)
        await resolveDiscussion(loaded)
    }

    func retry() async {
        if phase == .failed { phase = .loading }
        if discussion == .unavailable, !tasks.preferences.readOnly {
            discussion = .pending
            ensureAsked = false
        }
        await load()
    }

    private func show(_ task: TaskItem) {
        taskId = task.id
        snapshot = task
        phase = .loaded
    }

    /// The conversation id from the ref or the task; else `POST tasks/:id/conversation`, once,
    /// and never in read-only mode. 409 (no v2 conversation) is the older-task state.
    private func resolveDiscussion(_ task: TaskItem) async {
        if case .ready = discussion { return }
        if let id = ref.conversationChannelId ?? task.conversationChannelId, !id.isEmpty {
            discussion = .ready(id)
            return
        }
        if task.isLegacy {
            discussion = .legacy
            return
        }
        guard !tasks.preferences.readOnly else {
            discussion = .unavailable
            return
        }
        guard !ensureAsked else { return }
        ensureAsked = true
        do {
            switch try await tasks.api.ensureTaskConversation(id: task.id) {
            case .ready(let channelId, let answered):
                var held = answered ?? tasks.task(id: task.id) ?? task
                guard let id = channelId ?? held.conversationChannelId, !id.isEmpty else {
                    discussion = .unavailable
                    return
                }
                // Remembered on the task, so the next opening skips the request.
                if held.conversationChannelId != id { held.conversationChannelId = id }
                if answered != nil || tasks.task(id: task.id) != nil { tasks.upsert(held) }
                discussion = .ready(id)
            case .unavailable:
                discussion = .legacy
            }
        } catch {
            discussion = .unavailable
        }
    }

    /// The count on the History row.
    func loadHistoryCount() async {
        guard let task, !task.isLegacy, discussion != .legacy else { return }
        if let events = try? await tasks.api.taskHistory(id: task.id) {
            historyCount = events.count
        }
    }

    // MARK: Writes (each answers nil when there was nothing to send)

    /// Any status but Backlog right away; Backlog after the reason alert (the caller's).
    func setStatus(_ status: TaskStatus, reason: String? = nil) async -> Result<TaskItem, TaskActionError>? {
        guard let task, status != task.status else { return nil }
        selectionTick += 1
        let result = await tasks.setStatus(task, to: status, reason: RaftAPI.backlogReason(reason, for: status))
        settle(result, success: false)
        return result
    }

    func claim() async -> Result<TaskItem, TaskActionError>? {
        guard let task else { return nil }
        let result = await tasks.claim(task)
        settle(result, success: true)
        return result
    }

    /// Counts the new history event and plays the haptic.
    private func settle(_ result: Result<TaskItem, TaskActionError>, success: Bool) {
        switch result {
        case .success:
            historyCount = historyCount.map { $0 + 1 }
            if success { successTick += 1 }
        case .failure:
            errorTick += 1
        }
    }

    /// The picker's choice: claim, unclaim or assign (with the revision held).
    func pick(_ choice: AssigneeChoice) async -> Result<TaskItem, TaskActionError>? {
        guard let task, let write = TaskAssigneeWrite.make(choice, task: task, currentUserId: tasks.currentUserId) else { return nil }
        let result: Result<TaskItem, TaskActionError>
        switch write {
        case .claim: result = await tasks.claim(task)
        case .unclaim: result = await tasks.unclaim(task)
        case .assign(let actor): result = await tasks.assign(task, to: actor)
        }
        settle(result, success: true)
        return result
    }

    /// The edit sheet saved (or failed).
    func edited(_ result: Result<TaskItem, TaskActionError>) {
        switch result {
        case .success: historyCount = historyCount.map { $0 + 1 }
        case .failure: errorTick += 1
        }
    }

    func delete() async -> Result<Void, TaskActionError>? {
        guard let task else { return nil }
        snapshot = task
        deletingHere = true
        let result = await tasks.delete(task)
        if case .failure = result {
            deletingHere = false
            errorTick += 1
        }
        return result
    }
}
