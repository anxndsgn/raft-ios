import Foundation
import Testing
@testable import Raft

// WP3: the task page's logic (42): who may do what, the assignee choice → write mapping, the
// backlog reason, the edit diff, history lines, resolving a ref, delete.

private func taskReply(_ json: String) -> FakeServer.Reply { .json(200, #"{"task":\#(json)}"#) }

@MainActor
struct TaskPageAccessTests {
    @Test func joinedChannelCanDoEverythingButDeleteSomeoneElsesTask() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let access = TaskPageAccess.make(task: makeTask(taskJSON()), store: store, channelName: "#general")
        #expect(access.canEdit && access.canAssign)
        #expect(!access.canDelete)
        #expect(!access.assigneeLocked)
        #expect(access.bar == .none)
    }

    @Test func creatorAndAdminsMayDelete() async {
        let core = TestCore(session: sampleSession())
        let mine = await makeTaskStore(core)
        #expect(TaskPageAccess.make(task: makeTask(taskJSON(createdById: "u-1")), store: mine, channelName: "#general").canDelete)
        let admin = await makeTaskStore(TestCore(session: sampleSession()), role: "admin")
        #expect(TaskPageAccess.make(task: makeTask(taskJSON()), store: admin, channelName: "#general").canDelete)
        let owner = await makeTaskStore(TestCore(session: sampleSession()), role: "Owner")
        #expect(TaskPageAccess.make(task: makeTask(taskJSON()), store: owner, channelName: "#general").canDelete)
        let member = await makeTaskStore(TestCore(session: sampleSession()), role: "member")
        #expect(!TaskPageAccess.make(task: makeTask(taskJSON()), store: member, channelName: "#general").canDelete)
    }

    @Test func notJoinedShowsTheJoinBar() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let task = makeTask(taskJSON(channelId: "c4", channelName: "other", createdById: "u-1"))
        let access = TaskPageAccess.make(task: task, store: store, channelName: "#other")
        #expect(!access.canEdit && !access.canAssign && !access.canDelete)
        #expect(access.bar == .join(channelName: "#other"))
    }

    @Test func archivedChannelIsReadOnlyWithoutAButton() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let task = makeTask(taskJSON(channelId: "c3", channelName: "old", createdById: "u-1"))
        let access = TaskPageAccess.make(task: task, store: store, channelName: "#old")
        #expect(!access.canEdit && !access.canDelete)
        #expect(access.bar == .archived)
    }

    @Test func legacyTasksAreReadOnly() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        var task = makeTask(taskJSON(createdById: "u-1"))
        task.isLegacy = true
        let access = TaskPageAccess.make(task: task, store: store, channelName: "#general")
        #expect(!access.canEdit && !access.canAssign && !access.canDelete)
        #expect(access.bar == .legacy)
        // No v2 conversation (409 on ensure) reads the same.
        let noConversation = TaskPageAccess.make(task: makeTask(taskJSON()), store: store, channelName: "#general", legacy: true)
        #expect(!noConversation.canEdit && noConversation.bar == .legacy)
    }

    @Test func doneLocksTheAssignee() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let access = TaskPageAccess.make(task: makeTask(taskJSON(status: "done")), store: store, channelName: "#general")
        #expect(access.canEdit)
        #expect(!access.canAssign)
        #expect(access.assigneeLocked)
    }

    @Test func barTextsStandInForTheComposer() {
        let join = ComposerJoin(channelName: "#other") {}
        #expect(TaskPageContext.bar(.none, join: join) == nil)
        let joinBar = TaskPageContext.bar(.join(channelName: "#other"), join: join)
        #expect(joinBar?.message == "Join #other to work on this task")
        #expect(joinBar?.buttonTitle == "Join")
        #expect(joinBar?.showsButton == true)
        let archived = TaskPageContext.bar(.archived, join: join)
        #expect(archived?.message == "This channel is archived.")
        #expect(archived?.showsButton == false)
        let legacy = TaskPageContext.bar(.legacy, join: join)
        #expect(legacy?.message == "This is an older task and can’t be changed here.")
        #expect(legacy?.showsButton == false)
    }

    @Test func closedTasksOfferReopen() {
        #expect(TaskStrings.menuTitle(.todo, current: .closed) == "Reopen to Todo")
        #expect(TaskStrings.menuTitle(.todo, current: .done) == "Todo")
        #expect(TaskStrings.menuTitle(.inProgress, current: .closed) == "In progress")
    }
}

@MainActor
struct TaskAssigneeChoiceTests {
    private let me = TaskActor(type: "user", id: "u-1")
    private let bot = TaskActor(type: "agent", id: "a1", name: "Bot")

    @Test func unassignedTask() {
        let task = makeTask(taskJSON())
        #expect(TaskAssigneeWrite.make(.me, task: task, currentUserId: "u-1") == .claim)
        #expect(TaskAssigneeWrite.make(.unassigned, task: task, currentUserId: "u-1") == nil)
        #expect(TaskAssigneeWrite.make(.actor(bot), task: task, currentUserId: "u-1") == .assign(bot))
        // Picking myself from the People list is a claim.
        #expect(TaskAssigneeWrite.make(.actor(me), task: task, currentUserId: "u-1") == .claim)
    }

    @Test func myTask() {
        let task = makeTask(taskJSON(claimedById: "u-1"))
        #expect(TaskAssigneeWrite.make(.me, task: task, currentUserId: "u-1") == nil)
        #expect(TaskAssigneeWrite.make(.unassigned, task: task, currentUserId: "u-1") == .unclaim)
        #expect(TaskAssigneeWrite.make(.actor(bot), task: task, currentUserId: "u-1") == .assign(bot))
    }

    @Test func someoneElsesTask() {
        let task = makeTask(taskJSON(claimedById: "u-3"))
        #expect(TaskAssigneeWrite.make(.me, task: task, currentUserId: "u-1") == .claim)
        #expect(TaskAssigneeWrite.make(.unassigned, task: task, currentUserId: "u-1") == .assign(nil))
        #expect(TaskAssigneeWrite.make(.actor(TaskActor(type: "user", id: "u-3")), task: task, currentUserId: "u-1") == nil)
        // Same id, other kind: a different assignee.
        #expect(TaskAssigneeWrite.make(.actor(TaskActor(type: "agent", id: "u-3")), task: task, currentUserId: "u-1") == .assign(TaskActor(type: "agent", id: "u-3")))
    }

    @Test func choicesHitTheirEndpoints() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        store.upsert(makeTask(taskJSON()))
        core.server.on("PATCH tasks/t1/claim", taskReply(taskJSON(revision: 4, claimedById: "u-1")))
        core.server.on("PATCH tasks/t1/unclaim", taskReply(taskJSON(revision: 5)))
        core.server.on("PATCH tasks/t1/assignee", taskReply(taskJSON(revision: 6, claimedById: "a1", claimedByType: "agent")))
        let model = TaskPageModel(ref: TaskRef(channelId: "c1", number: 12, taskId: "t1"), tasks: store)

        guard case .success = await model.pick(.me) else { Issue.record("claim failed"); return }
        #expect(core.server.count("PATCH tasks/t1/claim") == 1)
        #expect(model.successTick == 1)
        // Unassigned while I hold it: unclaim.
        guard case .success = await model.pick(.unassigned) else { Issue.record("unclaim failed"); return }
        #expect(core.server.count("PATCH tasks/t1/unclaim") == 1)
        // Someone else: assign with the revision held.
        guard case .success = await model.pick(.actor(bot)) else { Issue.record("assign failed"); return }
        let body = core.server.requests("PATCH tasks/t1/assignee").first?.json
        #expect(body?["assignee"]?["id"]?.stringValue == "a1")
        #expect(body?["expectedRevision"]?.int64Value == 5)
        // Picking the current assignee sends nothing.
        #expect(await model.pick(.actor(bot)) == nil)
        #expect(core.server.count("PATCH tasks/t1/assignee") == 1)
    }

    @Test func assignConflictKeepsThePickerOpen() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        store.upsert(makeTask(taskJSON()))
        core.server.on("PATCH tasks/t1/assignee", .json(409, #"{"error":"Task was changed","code":"task_revision_conflict","currentRevision":5}"#))
        core.server.on("GET tasks/channel/c1/number/12", taskReply(taskJSON(revision: 5, claimedById: "u-3")))
        let model = TaskPageModel(ref: TaskRef(channelId: "c1", number: 12, taskId: "t1"), tasks: store)
        let result = await model.pick(.actor(bot))
        #expect(result?.failureValue == .conflict(5))
        #expect(model.errorTick == 1)
        // The ticks follow the reloaded task.
        #expect(model.task?.assignee?.id == "u-3")
    }

    @Test func claimFromTheFactsCard() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        store.upsert(makeTask(taskJSON()))
        core.server.on("PATCH tasks/t1/claim", taskReply(taskJSON(revision: 4, claimedById: "u-1")))
        let model = TaskPageModel(ref: TaskRef(channelId: "c1", number: 12), tasks: store)
        guard case .success = await model.claim() else { Issue.record("claim failed"); return }
        #expect(store.isMe(model.task?.assignee))
        #expect(model.successTick == 1)
    }
}

@MainActor
struct TaskStatusChangeTests {
    @Test func backlogReasonIsTrimmedCappedAndOptional() {
        #expect(RaftAPI.backlogReason("  waiting on design  ", for: .backlog) == "waiting on design")
        #expect(RaftAPI.backlogReason(String(repeating: "a", count: 620), for: .backlog)?.count == 500)
        #expect(RaftAPI.backlogReason("   ", for: .backlog) == nil)
        #expect(RaftAPI.backlogReason(nil, for: .backlog) == nil)
        #expect(RaftAPI.backlogReason("ignored", for: .todo) == nil)
    }

    @Test func statusFromThePageSendsTheReasonOnlyForBacklog() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        store.upsert(makeTask(taskJSON()))
        core.server.on("PATCH tasks/t1/status", replies: [
            taskReply(taskJSON(status: "backlog", revision: 4)),
            taskReply(taskJSON(status: "in_progress", revision: 5)),
            taskReply(taskJSON(status: "backlog", revision: 6)),
        ])
        let model = TaskPageModel(ref: TaskRef(channelId: "c1", number: 12, taskId: "t1"), tasks: store)
        _ = await model.setStatus(.backlog, reason: "  waiting  ")
        _ = await model.setStatus(.inProgress, reason: "ignored")
        _ = await model.setStatus(.backlog, reason: "   ")
        let bodies = core.server.requests("PATCH tasks/t1/status").compactMap(\.json)
        #expect(bodies.count == 3)
        #expect(bodies[0]["reason"]?.stringValue == "waiting")
        #expect(bodies[1].objectValue?["reason"] == nil)
        #expect(bodies[2]["status"]?.stringValue == "backlog")
        #expect(bodies[2].objectValue?["reason"] == nil)
        #expect(model.selectionTick == 3)
        // The same status again sends nothing.
        #expect(await model.setStatus(.backlog) == nil)
        #expect(core.server.count("PATCH tasks/t1/status") == 3)
    }
}

@MainActor
struct TaskEditDiffTests {
    @Test func unchangedSendsNothing() throws {
        let task = makeTask(taskJSON())
        let diff = try TaskEditDiff.make(task: task, title: " Ship it ", description: "Details\n").get()
        #expect(diff.isEmpty)
        #expect(!TaskEditDiff.isDirty(task: task, title: "Ship it", description: "Details"))
    }

    @Test func onlyWhatChangedIsSent() throws {
        let task = makeTask(taskJSON())
        let diff = try TaskEditDiff.make(task: task, title: "  Ship it today ", description: "Details").get()
        #expect(diff == TaskEditDiff(title: "Ship it today", description: nil, clearDescription: false))
        let described = try TaskEditDiff.make(task: task, title: "Ship it", description: " More ").get()
        #expect(described == TaskEditDiff(title: nil, description: "More", clearDescription: false))
    }

    @Test func clearedDescriptionIsClearDescription() throws {
        let task = makeTask(taskJSON())
        let diff = try TaskEditDiff.make(task: task, title: "Ship it", description: "  \n").get()
        #expect(diff.clearDescription)
        #expect(diff.description == nil && diff.title == nil)
        #expect(TaskEditDiff.isDirty(task: task, title: "Ship it", description: ""))
    }

    @Test func emptyTitleIsAProblem() {
        let task = makeTask(taskJSON())
        #expect(TaskEditDiff.make(task: task, title: "   ", description: "Details") == .failure(.titleRequired))
        // Dirty, so Save can say why.
        #expect(TaskEditDiff.isDirty(task: task, title: "", description: "Details"))
    }

    @Test func anUnreadDescriptionIsNotCleared() throws {
        var task = makeTask(taskJSON())
        task.description = nil
        task.hasDescription = true
        #expect(TaskEditDiff.originalDescription(task) == nil)
        let diff = try TaskEditDiff.make(task: task, title: "Ship it", description: "").get()
        #expect(diff.isEmpty)
    }

    @Test func diffBecomesThePatchBody() async throws {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let task = makeTask(taskJSON())
        store.upsert(task)
        core.server.on("PATCH tasks/t1", replies: [
            taskReply(taskJSON(title: "New", revision: 4)),
            .json(409, #"{"error":"Task was changed","code":"task_revision_conflict","currentRevision":7}"#),
        ])
        let diff = try TaskEditDiff.make(task: task, title: "New", description: "").get()
        let saved = await diff.send(task, to: store)
        #expect((try? saved.get())?.title == "New")
        let again = await diff.send(task, to: store, expectedRevision: 4)
        #expect(again.failureValue == .conflict(7))
        let bodies = core.server.requests("PATCH tasks/t1").compactMap(\.json)
        #expect(bodies.first?["title"]?.stringValue == "New")
        #expect(bodies.first?["clearDescription"]?.boolValue == true)
        #expect(bodies.first?["description"] == nil)
        #expect(bodies.first?["expectedRevision"]?.int64Value == 3)
        #expect(bodies.last?["expectedRevision"]?.int64Value == 4)
    }
}

@MainActor
struct TaskHistoryLineTests {
    private func line(_ type: String, _ payload: [String: JSONValue], actorName: String? = "Ruby", actorType: String? = "user") -> TaskHistoryLine {
        let event = TaskHistoryEvent(id: "e1", eventType: type, actorType: actorType, actorName: actorName, payload: .object(payload))
        return TaskHistoryLine.make(event) { actor in actor.id == "a1" ? "Bot" : actor.id }
    }

    @Test func created() {
        let created = line("created", ["taskNumber": .number(12), "status": .string("todo")])
        #expect(created.title == "Created task")
        #expect(created.detail == .text("Task #12 · Status: Todo"))
        #expect(created.marker == .todo)
        #expect(created.actor == "Ruby")
    }

    @Test func amendedListsEachField() {
        let amended = line("amended", ["changes": .object([
            "description": .object(["from": .string("a"), "to": .string("b")]),
            "title": .object(["from": .string("Old"), "to": .string("New")]),
        ])])
        #expect(amended.title == "Updated task")
        #expect(amended.detail == .fields(["Title: Old → New", "Description: a → b"]))
        #expect(amended.marker == nil)
        let cleared = line("amended", ["changes": .object(["description": .object(["from": .string("a"), "to": .null])])])
        #expect(cleared.detail == .fields(["Description: a → —"]))
    }

    @Test func statusChangedShowsChipsAndTheBacklogReason() {
        let backlog = line("status_changed", ["from": .string("todo"), "to": .string("backlog"), "reason": .string("  waiting ")])
        #expect(backlog.title == "Changed status")
        #expect(backlog.detail == .status(from: .todo, to: .backlog, reason: "waiting"))
        #expect(backlog.marker == .backlog)
        let started = line("status_changed", ["from": .string("todo"), "to": .string("in_progress"), "reason": .string("x")])
        #expect(started.detail == .status(from: .todo, to: .inProgress, reason: nil))
        let odd = line("status_changed", ["from": .string("todo"), "to": .string("blocked")])
        #expect(odd.detail == .text("Todo → blocked"))
        #expect(odd.marker == .todo)
    }

    @Test func assigneeChanged() {
        let assigned = line("assignee_changed", ["assigneeId": .string("a1"), "assigneeType": .string("agent")])
        #expect(assigned.title == "Changed assignee")
        #expect(assigned.detail == .text("Assigned to Bot"))
        let unassigned = line("assignee_changed", ["assigneeId": .null, "previousAssigneeId": .string("u-2")])
        #expect(unassigned.detail == .text("Unassigned"))
        #expect(unassigned.marker == nil)
    }

    @Test func reopenedAndClosed() {
        let reopened = line("reopened", [:])
        #expect(reopened.title == "Reopened task")
        #expect(reopened.marker == .inProgress)
        #expect(reopened.detail == .none)
        let closed = line("closed", ["from": .string("todo"), "to": .string("closed")])
        #expect(closed.title == "Closed task")
        #expect(closed.marker == .closed)
        #expect(closed.detail == .status(from: .todo, to: .closed, reason: nil))
        #expect(line("closed", [:]).marker == .closed)
    }

    @Test func anythingElseIsRaw() {
        let other = line("priority_changed", ["priority": .number(2), "urgent": .bool(false), "note": .null, "label": .string("p1")], actorName: nil, actorType: "agent")
        #expect(other.title == "Priority changed")
        #expect(other.detail == .text("label: p1 · priority: 2"))
        #expect(other.marker == nil)
        #expect(other.actor == "agent")
    }

    @Test func messageLinkedIsAHumanRow() {
        let message: JSONValue = .object([
            "deleted": .bool(false),
            "excerpt": .string("Starting on it\nnow"),
            "messageId": .string("m-1"),
            "senderName": .string("Betty"),
            "senderType": .string("agent"),
            "seq": .number(3761),
        ])
        let linked = line("message_linked", ["message": message, "messageId": .string("m-1")], actorName: "Betty")
        #expect(linked.title == "Linked a message")
        #expect(linked.detail == .message(sender: "Betty", excerpt: "Starting on it now", messageId: "m-1"))
        #expect(linked.marker == nil)
        // Only the id: still tappable, no JSON.
        #expect(line("message_linked", ["messageId": .string("m-2")]).detail == .message(sender: nil, excerpt: nil, messageId: "m-2"))
        // Deleted: the title alone, nothing to open.
        let deleted: JSONValue = .object(["deleted": .bool(true), "excerpt": .string("gone"), "messageId": .string("m-3")])
        #expect(line("message_linked", ["message": deleted, "messageId": .string("m-3")]).detail == .none)
        #expect(line("message_linked", [:]).detail == .none)
    }

    @Test func noEventShowsRawJSON() {
        let nested = line("label_added", [
            "label": .object(["id": .string("l1"), "name": .string("bug")]),
            "labels": .array([.string("a")]),
            "labelId": .string("l1"),
            "count": .number(2),
        ])
        #expect(nested.title == "Label added")
        #expect(nested.detail == .text("count: 2"))
        let onlyNested = line("something", ["data": .object(["a": .number(1)])])
        #expect(onlyNested.detail == .none)
        // Any other event carrying a message reads as one.
        let other = line("message_unlinked", ["message": .object(["excerpt": .string("hi"), "messageId": .string("m-9")])])
        #expect(other.detail == .message(sender: nil, excerpt: "hi", messageId: "m-9"))
    }

    @Test func historyHidesReceipts() async throws {
        let core = TestCore(session: sampleSession())
        core.server.on("GET tasks/t1/history", .json(200, #"{"events":[{"id":"e1","seq":1,"eventType":"created","actorType":"user","actorName":"Ann","payload":{"taskNumber":12,"status":"todo"},"createdAt":"2026-11-01T10:00:00.000Z"},{"id":"e2","seq":2,"eventType":"resource_receipt_recorded","actorType":"agent","payload":{}},{"id":"e3","seq":3,"eventType":"status_changed","actorType":"user","actorName":"Ann","payload":{"from":"todo","to":"in_progress"}}]}"#))
        let events = try await core.api.taskHistory(id: "t1")
        #expect(events.map(\.id) == ["e1", "e3"])
        let lines = events.map { event in TaskHistoryLine.make(event) { actor in actor.id } }
        #expect(lines.map(\.title) == ["Created task", "Changed status"])
    }
}

@MainActor
struct TaskPageResolutionTests {
    @Test func missingConversationIsMadeOnce() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        core.server.on("GET tasks/channel/c1/number/12", taskReply(taskJSON()))
        core.server.on("POST tasks/t1/conversation", .json(200, #"{"conversationChannelId":"cv1"}"#))
        let model = TaskPageModel(ref: TaskRef(channelId: "c1", number: 12), tasks: store)
        #expect(model.phase == .loading)
        await model.load()
        #expect(model.phase == .loaded)
        #expect(model.discussion == .ready("cv1"))
        #expect(model.conversationRef?.channelId == "cv1")
        #expect(model.conversationRef?.kind == .task)
        #expect(store.task(id: "t1")?.conversationChannelId == "cv1")
        await model.load()
        #expect(core.server.count("POST tasks/t1/conversation") == 1)
        // A second page for the task skips the request (the id is on the task now).
        let again = TaskPageModel(ref: TaskRef(channelId: "c1", number: 12), tasks: store)
        #expect(again.discussion == .ready("cv1"))
        await again.load()
        #expect(core.server.count("POST tasks/t1/conversation") == 1)
    }

    @Test func knownConversationNeedsNoRequest() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        core.server.on("GET tasks/channel/c1/number/12", taskReply(taskJSON()))
        let model = TaskPageModel(ref: TaskRef(channelId: "c1", number: 12, conversationChannelId: "cv9"), tasks: store)
        #expect(model.discussion == .ready("cv9"))
        await model.load()
        #expect(core.server.count("POST tasks/t1/conversation") == 0)
    }

    @Test func readOnlyModeNeverMakesTheConversation() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core, readOnly: true)
        core.server.on("GET tasks/channel/c1/number/12", taskReply(taskJSON()))
        let model = TaskPageModel(ref: TaskRef(channelId: "c1", number: 12), tasks: store)
        await model.load()
        #expect(model.phase == .loaded)
        #expect(model.discussion == .unavailable)
        #expect(core.server.count("POST tasks/t1/conversation") == 0)
        await model.retry()
        #expect(core.server.count("POST tasks/t1/conversation") == 0)
    }

    @Test func noV2ConversationIsTheOlderTaskState() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        core.server.on("GET tasks/channel/c1/number/12", taskReply(taskJSON()))
        core.server.on("POST tasks/t1/conversation", .json(409, #"{"error":"Task v2 is not enabled","code":"task_v2_not_enabled"}"#))
        let model = TaskPageModel(ref: TaskRef(channelId: "c1", number: 12), tasks: store)
        await model.load()
        #expect(model.discussion == .legacy)
        #expect(model.conversationRef == nil)
        #expect(model.access.bar == .legacy)
        #expect(!model.access.canEdit)
    }

    @Test func failedConversationRequestCanBeRetried() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        core.server.on("GET tasks/channel/c1/number/12", taskReply(taskJSON()))
        core.server.on("POST tasks/t1/conversation", replies: [
            .json(500, #"{"error":"Internal"}"#),
            .json(200, #"{"conversationChannelId":"cv1"}"#),
        ])
        let model = TaskPageModel(ref: TaskRef(channelId: "c1", number: 12), tasks: store)
        await model.load()
        #expect(model.discussion == .unavailable)
        await model.retry()
        #expect(model.discussion == .ready("cv1"))
    }

    @Test func notFoundIsTheDeletedState() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        core.server.on("GET tasks/channel/c1/number/12", .json(404, #"{"error":"Task not found","code":"task_not_found"}"#))
        let model = TaskPageModel(ref: TaskRef(channelId: "c1", number: 12), tasks: store)
        await model.load()
        #expect(model.phase == .deleted)
        #expect(model.isDeleted)
        #expect(core.server.count("POST tasks/t1/conversation") == 0)
    }

    @Test func aNetworkFailureCanBeRetried() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        core.server.on("GET tasks/channel/c1/number/12", replies: [.transportFailure(), taskReply(taskJSON())])
        core.server.on("POST tasks/t1/conversation", .json(200, #"{"conversationChannelId":"cv1"}"#))
        let model = TaskPageModel(ref: TaskRef(channelId: "c1", number: 12), tasks: store)
        await model.load()
        #expect(model.phase == .failed)
        #expect(!model.isDeleted)
        await model.retry()
        #expect(model.phase == .loaded)
        #expect(model.discussion == .ready("cv1"))
    }

    @Test func aCachedSummaryIsShownAtOnceThenReadInFull() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        var summary = makeTask(taskJSON())
        summary.description = nil
        summary.hasDescription = true
        store.upsert(summary)
        core.server.on("GET tasks/channel/c1/number/12", taskReply(taskJSON(revision: 4)))
        core.server.on("POST tasks/t1/conversation", .json(200, #"{"conversationChannelId":"cv1"}"#))
        let model = TaskPageModel(ref: TaskRef(channelId: "c1", number: 12), tasks: store)
        #expect(model.phase == .loaded)
        #expect(model.task?.description == nil)
        await model.load()
        #expect(model.task?.description == "Details")
        #expect(model.task?.revision == 4)
    }

    @Test func liveDeletionShowsTheDeletedState() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        store.upsert(makeTask(taskJSON()))
        let model = TaskPageModel(ref: TaskRef(channelId: "c1", number: 12), tasks: store)
        #expect(!model.isDeleted)
        store.apply(deleted: "t1", channelId: "c1")
        #expect(model.isDeleted)
    }

    @Test func discussionsOpenAtTheTopWhateverTheirLength() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        store.upsert(makeTask(taskJSON()))
        let model = TaskPageModel(ref: TaskRef(channelId: "c1", number: 12), tasks: store)
        // §15.5 (XIN 5911): the head first, never the latest message, short or long.
        #expect(model.opensAtTop(loadedCount: nil))
        #expect(model.opensAtTop(loadedCount: 0))
        #expect(model.opensAtTop(loadedCount: 4))
        #expect(model.opensAtTop(loadedCount: 5))
        #expect(model.opensAtTop(loadedCount: 50))
        #expect(model.opensAtTop(loadedCount: 500))
    }

    @Test func initialAnchorIgnoresTheReplyCount() {
        for replies in [nil, 0, 1, 4, 5, 49, 50, 51, 1_000] as [Int?] {
            #expect(TaskPageModel.opensAtTop(loadedCount: nil, replyCount: replies))
            #expect(TaskPageModel.opensAtTop(loadedCount: replies, replyCount: replies))
        }
    }
}

@MainActor
struct TaskPageDeleteTests {
    @Test func deleteFromThePageKeepsTheTaskUntilItPops() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        store.upsert(makeTask(taskJSON(createdById: "u-1")))
        core.server.on("DELETE tasks/t1", .json(200, #"{"ok":true}"#))
        let model = TaskPageModel(ref: TaskRef(channelId: "c1", number: 12), tasks: store)
        guard case .success = await model.delete() else { Issue.record("delete failed"); return }
        #expect(store.isDeleted("t1"))
        // Not the deleted state: the page pops with a toast instead.
        #expect(!model.isDeleted)
        #expect(model.task?.id == "t1")
        #expect(model.number == 12)
    }

    @Test func refusedDeleteStays() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        store.upsert(makeTask(taskJSON()))
        core.server.on("DELETE tasks/t1", .json(403, #"{"error":"Only the creator can delete this task","code":"forbidden"}"#))
        let model = TaskPageModel(ref: TaskRef(channelId: "c1", number: 12), tasks: store)
        let result = await model.delete()
        #expect(result?.failureValue == .refused("Only the creator can delete this task"))
        #expect(model.errorTick == 1)
        #expect(!store.isDeleted("t1"))
        #expect(model.task?.id == "t1")
    }
}
