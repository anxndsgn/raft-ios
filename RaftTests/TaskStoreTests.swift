import Foundation
import Testing
@testable import Raft

@MainActor
func makeTaskStore(_ core: TestCore, readOnly: Bool = false, role: String? = nil) async -> TaskStore {
    core.server.on("GET channels", .json(200, channelsJSON))
    core.server.on("GET channels/dm", .json(200, dmsJSON))
    core.server.on("GET channels/unread", .json(200, unreadJSON))
    let list = listStore(core)
    await list.load()
    let store = TaskStore(api: core.api, serverId: "srv-1", currentUserId: "u-1", preferences: .inMemory(readOnly: readOnly), channelList: list, prefsDefaults: nil)
    store.serverRole = role
    return store
}

private func taskReply(_ json: String) -> FakeServer.Reply { .json(200, #"{"task":\#(json)}"#) }

@MainActor
struct TaskStoreWriteTests {
    @Test func statusSendsAReasonOnlyForBacklog() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let task = makeTask(taskJSON())
        store.upsert(task)
        core.server.on("PATCH tasks/t1/status", taskReply(taskJSON(status: "backlog", revision: 4)))
        let result = await store.setStatus(task, to: .backlog, reason: "  waiting on design ")
        #expect((try? result.get())?.status == .backlog)
        #expect(store.task(id: "t1")?.revision == 4)
        _ = await store.setStatus(task, to: .todo, reason: "ignored")
        let bodies = core.server.requests("PATCH tasks/t1/status").compactMap(\.json)
        #expect(bodies.first?["status"]?.stringValue == "backlog")
        #expect(bodies.first?["reason"]?.stringValue == "waiting on design")
        #expect(bodies.last?["status"]?.stringValue == "todo")
        #expect(bodies.last?.objectValue?["reason"] == nil)
    }

    @Test func failedStatusRollsBack() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let task = makeTask(taskJSON())
        store.upsert(task)
        core.server.on("PATCH tasks/t1/status", .json(500, #"{"error":"Internal"}"#))
        let result = await store.setStatus(task, to: .done)
        guard case .failure = result else { Issue.record("expected a failure"); return }
        #expect(store.task(id: "t1")?.status == .todo)
        #expect(store.task(id: "t1")?.completedAt == nil)
    }

    @Test func unassignSendsAnExplicitNullAndTheRevision() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let task = makeTask(taskJSON(claimedById: "u-2"))
        store.upsert(task)
        core.server.on("PATCH tasks/t1/assignee", taskReply(taskJSON(revision: 4)))
        _ = await store.assign(task, to: nil)
        _ = await store.assign(task, to: TaskActor(type: "agent", id: "a1", name: "Bot"))
        let bodies = core.server.requests("PATCH tasks/t1/assignee").compactMap(\.json)
        #expect(bodies.first?.objectValue?["assignee"] == .null)
        #expect(bodies.first?["expectedRevision"]?.int64Value == 3)
        #expect(bodies.last?["assignee"]?["type"]?.stringValue == "agent")
        #expect(bodies.last?["assignee"]?["id"]?.stringValue == "a1")
        #expect(bodies.last?["assignee"]?["name"] == nil)
        #expect(bodies.last?["expectedRevision"]?.int64Value == 4)
    }

    @Test func assignConflictCarriesTheRevisionAndReloads() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let task = makeTask(taskJSON())
        store.upsert(task)
        core.server.on("PATCH tasks/t1/assignee", .json(409, #"{"error":"Task was changed","code":"task_revision_conflict","currentRevision":5}"#))
        core.server.on("GET tasks/channel/c1/number/12", taskReply(taskJSON(revision: 5, claimedById: "u-3")))
        let result = await store.assign(task, to: TaskActor(type: "user", id: "u-1"))
        #expect(result.failureValue == .conflict(5))
        #expect(store.task(id: "t1")?.revision == 5)
        #expect(store.task(id: "t1")?.assignee?.id == "u-3")
    }

    @Test func refusalsCarryTheServerSentence() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let task = makeTask(taskJSON())
        core.server.on("PATCH tasks/t1/claim", .json(403, #"{"error":"You must join this channel to modify tasks","code":"forbidden"}"#))
        let result = await store.claim(task)
        #expect(result.failureValue == .refused("You must join this channel to modify tasks"))
    }

    @Test func editSendsClearDescriptionAndExpectedRevision() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let task = makeTask(taskJSON())
        store.upsert(task)
        core.server.on("PATCH tasks/t1", taskReply(taskJSON(title: "New", revision: 4)))
        _ = await store.edit(task, title: "New", description: nil, clearDescription: true)
        _ = await store.edit(task, title: nil, description: "More", expectedRevision: 9)
        let bodies = core.server.requests("PATCH tasks/t1").compactMap(\.json)
        #expect(bodies.first?["title"]?.stringValue == "New")
        #expect(bodies.first?["clearDescription"]?.boolValue == true)
        #expect(bodies.first?["description"] == nil)
        #expect(bodies.first?["expectedRevision"]?.int64Value == 3)
        #expect(bodies.last?["title"] == nil)
        #expect(bodies.last?["clearDescription"] == nil)
        #expect(bodies.last?["description"]?.stringValue == "More")
        #expect(bodies.last?["expectedRevision"]?.int64Value == 9)
    }

    @Test func createSendsTheSourceMessageAndRemembersTheChannel() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        core.server.on("POST tasks/channel/c1", .json(201, #"{"tasks":[\#(taskJSON(number: 13))]}"#))
        let result = await store.create(channelId: "c1", title: "  From a message ", description: "  ", status: .inProgress, sourceMessageId: "m9")
        #expect((try? result.get())?.number == 13)
        let body = core.server.requests("POST tasks/channel/c1").first?.json
        #expect(body?["status"]?.stringValue == "in_progress")
        #expect(body?["tasks"]?.arrayValue?.count == 1)
        #expect(body?["tasks"]?.arrayValue?.first?["title"]?.stringValue == "From a message")
        #expect(body?["tasks"]?.arrayValue?.first?["sourceMessageId"]?.stringValue == "m9")
        #expect(body?["tasks"]?.arrayValue?.first?["description"] == nil)
        #expect(store.prefs.lastChannelId == "c1")
        #expect(store.cachedTask(channelId: "c1", number: 13) != nil)
    }

    @Test func deleteRemovesTheTaskEverywhere() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let task = makeTask(taskJSON())
        store.debugSeed(tasks: [task], mineAssigned: ["t1"], channels: ["c1": ["t1"]])
        core.server.on("DELETE tasks/t1", .json(200, #"{"ok":true}"#))
        let result = await store.delete(task)
        guard case .success = result else { Issue.record("delete failed"); return }
        #expect(store.isDeleted("t1"))
        #expect(store.task(id: "t1") == nil)
        #expect(store.mine.ids.isEmpty && store.all.ids.isEmpty && store.channel["c1"]?.ids == [])
        #expect(store.isMissing(channelId: "c1", number: 12))
    }

    @Test func readOnlySendsNothing() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core, readOnly: true)
        let task = makeTask(taskJSON())
        store.upsert(task)
        let before = core.server.requests.count
        #expect(await store.setStatus(task, to: .done).failureValue == .readOnly)
        #expect(await store.claim(task).failureValue == .readOnly)
        #expect(await store.unclaim(task).failureValue == .readOnly)
        #expect(await store.assign(task, to: nil).failureValue == .readOnly)
        #expect(await store.edit(task, title: "x", description: nil).failureValue == .readOnly)
        #expect(await store.create(channelId: "c1", title: "x").failureValue == .readOnly)
        guard case .failure(.readOnly) = await store.delete(task) else { Issue.record("delete was sent"); return }
        #expect(core.server.requests.count == before)
        #expect(store.task(id: "t1")?.status == .todo)
    }
}

@MainActor
struct TaskStoreListTests {
    @Test func mineAsksEachRelationAloneAndListsATaskOnce() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let both = taskJSON(id: "t1", number: 1, status: "in_progress", claimedById: "u-1", createdById: "u-1")
        let created = taskJSON(id: "t2", number: 2, createdById: "u-1")
        let fromMessage = taskJSON(id: "t3", number: 3, extra: #","sourceSenderType":"user","sourceSenderId":"u-1""#)
        let done = taskJSON(id: "t4", number: 4, status: "done", createdById: "u-1", completedAt: "2026-11-25T08:00:00.000Z")
        core.server.on("GET tasks/server") { request, _ in
            let isDone = request.query["completed_since"] != nil
            switch (request.query["relation"], isDone) {
            case ("assigned_to_me", _): return .json(200, #"{"tasks":[\#(both)],"next_cursor":null}"#)
            case ("created_by_me", false): return .json(200, #"{"tasks":[\#(both),\#(created)],"next_cursor":null}"#)
            case ("from_my_message", false): return .json(200, #"{"tasks":[\#(fromMessage)],"next_cursor":null}"#)
            case ("created_by_me", true): return .json(200, #"{"tasks":[\#(done)],"next_cursor":null}"#)
            default: return .json(200, #"{"tasks":[],"next_cursor":null}"#)
            }
        }
        await store.loadMine()
        let requests = core.server.requests("GET tasks/server")
        #expect(requests.count == 5)
        #expect(requests.allSatisfy { !($0.query["relation"] ?? "").contains(",") })
        let assigned = requests.first { $0.query["relation"] == "assigned_to_me" }
        #expect(assigned?.query["status"] == "in_progress,in_review,todo,backlog")
        let doneQuery = requests.first { $0.query["completed_since"] != nil }
        #expect(doneQuery?.query["status"] == "done")
        #expect(store.mine.phase == .loaded)
        #expect(store.mine.assignedIds == ["t1"])
        #expect(Set(store.mine.ids) == ["t1", "t2", "t3", "t4"])
        #expect(store.mine.ids.count == 4)
        let groups = store.mineGroups()
        #expect(groups.map(\.id) == ["assigned", "started"])
        #expect(groups.last?.tasks.contains { $0.id == "t1" } == false)
    }

    @Test func mineFailureShowsAsFailedThenAsABannerOverContent() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        core.server.on("GET tasks/server", replies: [.json(500, "{}")])
        await store.loadMine()
        guard case .failed = store.mine.phase else { Issue.record("not failed"); return }
        core.server.on("GET tasks/server", .json(200, #"{"tasks":[],"next_cursor":null}"#))
        await store.loadMine()
        #expect(store.mine.phase == .loaded)
        core.server.on("GET tasks/server", .json(500, "{}"))
        await store.loadMine()
        #expect(store.mine.phase == .loaded && store.mine.errorWhileLoaded != nil)
    }

    @Test func cancelledLoadsAreNotFailures() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let empty = #"{"tasks":[],"next_cursor":null}"#
        // A cancelled first load leaves the list idle (loaded again on the next appearance).
        core.server.on("GET tasks/server", .transportFailure(.cancelled))
        await store.loadAll()
        #expect(store.all.phase == .idle)
        await store.loadMine()
        #expect(store.mine.phase == .idle)
        // Loaded, then a reload cancelled by a push: no banner.
        core.server.on("GET tasks/server", .json(200, empty))
        await store.loadAll()
        await store.loadMine()
        core.server.on("GET tasks/server", .transportFailure(.cancelled))
        await store.loadAll()
        await store.loadMine()
        #expect(store.all.phase == .loaded && store.all.errorWhileLoaded == nil)
        #expect(store.mine.phase == .loaded && store.mine.errorWhileLoaded == nil)
        // A real failure shows the banner; the next success clears it.
        core.server.on("GET tasks/server", .json(500, "{}"))
        await store.loadAll()
        #expect(store.all.errorWhileLoaded != nil)
        core.server.on("GET tasks/server", .json(200, empty))
        await store.loadAll()
        #expect(store.all.phase == .loaded && store.all.errorWhileLoaded == nil)
    }

    /// Pull to refresh: SwiftUI cancels the pull's task while the reload is in flight (a new
    /// refresh action when the body runs again); the reload still lands.
    @Test func refreshOutlivesACancelledPull() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        core.server.on("GET tasks/server", .json(200, #"{"tasks":[],"next_cursor":null}"#))
        core.server.on("GET tasks/channel/c1", .json(200, #"{"tasks":[]}"#))
        await store.loadAll()
        await store.loadChannel("c1")
        #expect(store.all.ids.isEmpty && store.channel["c1"]?.ids.isEmpty == true)
        core.server.latency = 0.2
        core.server.on("GET tasks/server", .json(200, #"{"tasks":[\#(taskJSON(id: "t1"))],"next_cursor":null}"#))
        core.server.on("GET tasks/channel/c1", .json(200, #"{"tasks":[\#(taskJSON(id: "t1"))]}"#))
        let pull = Task { await store.refresh(.all, query: TaskQuery()) }
        let channelPull = Task { await store.refreshChannel("c1") }
        try? await Task.sleep(nanoseconds: 50_000_000)
        pull.cancel()
        channelPull.cancel()
        await pull.value
        await channelPull.value
        #expect(store.all.phase == .loaded && store.all.errorWhileLoaded == nil)
        #expect(store.all.ids == ["t1"])
        #expect(store.channel["c1"]?.ids == ["t1"])
    }

    @Test func cancellationIsRecognised() {
        #expect(TaskStore.isCancellation(CancellationError()))
        #expect(TaskStore.isCancellation(URLError(.cancelled)))
        #expect(!TaskStore.isCancellation(URLError(.timedOut)))
        #expect(!TaskStore.isCancellation(APIError.transport("offline")))
    }

    @Test func allPagesTheCursor() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        core.server.on("GET tasks/server", replies: [
            .json(200, #"{"tasks":[\#(taskJSON(id: "t1", number: 1))],"next_cursor":"p2"}"#),
            .json(200, #"{"tasks":[\#(taskJSON(id: "t2", number: 2, status: "in_review"))],"next_cursor":null}"#),
        ])
        var query = TaskQuery()
        query.statuses = [.inProgress]
        await store.loadAll(query: query)
        let requests = core.server.requests("GET tasks/server")
        #expect(requests.count == 2)
        #expect(requests.last?.query["cursor"] == "p2")
        #expect(requests.first?.query["relation"] == nil)
        #expect(requests.first?.query["status"] == "in_progress,in_review")
        #expect(store.all.ids == ["t1", "t2"])
    }

    @Test func channelListAndOpenCount() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        core.server.on("GET tasks/server/counts", .json(200, #"{"counts":{"todo":2,"in_progress":1,"done":9},"relations":{}}"#))
        #expect(await store.openCount(channelId: "c1") == 3)
        #expect(core.server.requests("GET tasks/server/counts").first?.query["channel"] == "c1")
        // DMs (and servers without the counts route) count the channel's list.
        core.server.on("GET tasks/channel/d1", .json(200, #"{"tasks":[\#(taskJSON(id: "t1", channelId: "d1")),\#(taskJSON(id: "t2", number: 2, channelId: "d1", status: "done"))]}"#))
        #expect(await store.openCount(channelId: "d1") == 1)
        #expect(store.channel["d1"]?.ids == ["t1", "t2"])
        let groups = store.channelGroups("d1")
        #expect(groups.map(\.id) == ["todo", "done"])
        #expect(store.channelGroups("d1", search: "#2").map(\.id) == ["done"])
    }

    @Test func resolveRefSharesOneRequestAndRemembersMisses() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        core.server.latency = 0.05
        core.server.on("GET tasks/channel/c1/number/12", taskReply(taskJSON(status: "in_progress")))
        store.resolveRef(channelId: "c1", number: 12)
        store.resolveRef(channelId: "c1", number: 12)
        let task = await store.task(channelId: "c1", number: 12)
        #expect(task?.id == "t1")
        #expect(store.status(channelId: "c1", number: 12) == .inProgress)
        store.resolveRef(channelId: "c1", number: 12)
        #expect(core.server.count("GET tasks/channel/c1/number/12") == 1)

        core.server.on("GET tasks/channel/c1/number/99", .json(404, #"{"error":"Task not found","code":"task_not_found"}"#))
        #expect(await store.task(channelId: "c1", number: 99) == nil)
        #expect(store.isMissing(channelId: "c1", number: 99))
        #expect(await store.task(channelId: "c1", number: 99) == nil)
        #expect(core.server.count("GET tasks/channel/c1/number/99") == 1)
    }

    @Test func permissionsFollowTheChannel() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        #expect(store.canWrite(channelId: "c1"))
        #expect(!store.canWrite(channelId: "c3"))   // archived
        #expect(!store.canWrite(channelId: "c4"))   // not joined
        #expect(store.canWrite(channelId: "d1"))    // DM
        #expect(store.canWrite(channelId: "zzz"))   // unknown
        let mine = makeTask(taskJSON(createdById: "u-1"))
        let theirs = makeTask(taskJSON(id: "t2", createdById: "u-2"))
        let done = makeTask(taskJSON(id: "t3", status: "done"))
        var legacy = makeTask(taskJSON(id: "t4"))
        legacy.isLegacy = true
        let elsewhere = makeTask(taskJSON(id: "t5", channelId: "c4", createdById: "u-1"))
        #expect(store.canDelete(mine) && !store.canDelete(theirs))
        #expect(store.canAssign(theirs) && !store.canAssign(done))
        #expect(!store.canEdit(legacy) && !store.canEdit(elsewhere) && !store.canDelete(elsewhere))
        store.serverRole = "admin"
        #expect(store.canDelete(theirs))
        #expect(store.canCreateAnywhere)
        #expect(Set(store.writableChannels.map(\.id)) == ["c1", "c2"])
    }
}

@MainActor
struct TaskStoreRealtimeTests {
    @Test func updatesPatchListsAndIgnoreOlderRevisions() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let task = makeTask(taskJSON(revision: 3))
        store.debugSeed(tasks: [task], channels: ["c1": ["t1"]])
        store.apply(updated: makeTask(taskJSON(title: "Old", revision: 2)))
        #expect(store.task(id: "t1")?.title == "Ship it")
        store.apply(updated: makeTask(taskJSON(status: "done", revision: 4)))
        #expect(store.task(id: "t1")?.status == .done)
        #expect(store.allGroups().map(\.id) == ["done"])

        store.apply(created: makeTask(taskJSON(id: "t2", number: 13, revision: 1)))
        #expect(store.channel["c1"]?.ids == ["t2", "t1"])
        #expect(store.all.ids.first == "t2")
        // A DM task never joins All.
        store.apply(created: makeTask(taskJSON(id: "t3", number: 1, channelId: "d1", channelType: "dm")))
        #expect(!store.all.ids.contains("t3"))

        store.apply(deleted: "t1")
        #expect(store.isDeleted("t1") && !(store.channel["c1"]?.ids.contains("t1") ?? true))
    }

    @Test func mineGainsAndLosesTasksLive() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        store.now = { RaftDate.parse("2026-11-25T10:00:00.000Z")! }
        store.debugSeed(tasks: [], mineAssigned: [], mineStarted: ["seed"], allLoaded: false)
        store.apply(updated: makeTask(taskJSON(id: "t1", claimedById: "u-1")))
        #expect(store.mine.assignedIds == ["t1"])
        store.apply(updated: makeTask(taskJSON(id: "t1", revision: 4)))
        #expect(!store.mine.ids.contains("t1"))
        // Done by me within 24 h stays under "Started by you"; older drops out.
        store.apply(updated: makeTask(taskJSON(id: "t2", number: 2, status: "done", createdById: "u-1", completedAt: "2026-11-25T01:00:00.000Z")))
        #expect(store.mine.ids.contains("t2") && !store.mine.assignedIds.contains("t2"))
        store.apply(updated: makeTask(taskJSON(id: "t3", number: 3, status: "done", createdById: "u-1", completedAt: "2026-11-23T01:00:00.000Z")))
        #expect(!store.mine.ids.contains("t3"))
    }
}

@MainActor
struct TaskGroupingTests {
    let now = RaftDate.parse("2026-11-25T10:00:00.000Z")!

    @Test func statusGroupsFoldInReviewAndDropEmpties() {
        let tasks = [
            makeTask(taskJSON(id: "a", number: 1, status: "in_review", lastActivityAt: "2026-11-20T10:00:00.000Z")),
            makeTask(taskJSON(id: "b", number: 2, status: "in_progress", lastActivityAt: "2026-11-21T10:00:00.000Z")),
            makeTask(taskJSON(id: "c", number: 3, status: "closed")),
            makeTask(taskJSON(id: "d", number: 4, status: "weird")),
        ]
        let groups = TaskGrouping.statusGroups(tasks, sort: .activity)
        #expect(groups.map(\.id) == ["in_progress", "closed", "unknown"])
        #expect(groups.first?.tasks.map(\.id) == ["b", "a"])
        #expect(TaskGrouping.statusGroups(tasks, sort: .activityAsc).first?.tasks.map(\.id) == ["a", "b"])
        #expect(groups.first?.collapseKey(.all) == "all.in_progress")
    }

    @Test func sortByCreatedAndTiesByNumber() {
        let older = makeTask(taskJSON(id: "a", number: 1))
        var newer = makeTask(taskJSON(id: "b", number: 2))
        newer.createdAt = RaftDate.parse("2026-11-10T00:00:00Z")
        #expect(TaskGrouping.sort([older, newer], by: .created).map(\.id) == ["b", "a"])
        #expect(TaskGrouping.sort([older, makeTask(taskJSON(id: "c", number: 5))], by: .activity).map(\.id) == ["c", "a"])
    }

    @Test func mineGroupsOrderAssignedByStatus() {
        let todo = makeTask(taskJSON(id: "a", number: 1, status: "todo", lastActivityAt: "2026-11-24T10:00:00.000Z"))
        let progress = makeTask(taskJSON(id: "b", number: 2, status: "in_progress", lastActivityAt: "2026-11-01T10:00:00.000Z"))
        let groups = TaskGrouping.mineGroups(assigned: [todo, progress], started: [], sort: .activity)
        #expect(groups.map(\.id) == ["assigned"])
        #expect(groups.first?.tasks.map(\.id) == ["b", "a"])
    }

    @Test func staleAfterThreeDaysWhenOpen() {
        let fresh = makeTask(taskJSON(lastActivityAt: "2026-11-23T10:00:00.000Z"))
        let old = makeTask(taskJSON(lastActivityAt: "2026-11-21T10:00:00.000Z"))
        let oldBacklog = makeTask(taskJSON(status: "backlog", lastActivityAt: "2026-11-01T10:00:00.000Z"))
        #expect(!TaskGrouping.isStale(fresh, now: now))
        #expect(TaskGrouping.isStale(old, now: now))
        #expect(!TaskGrouping.isStale(oldBacklog, now: now))
    }

    @Test func searchParsing() {
        #expect(TaskGrouping.parseSearch(" #12 ").number == 12)
        #expect(TaskGrouping.parseSearch("12").number == 12)
        #expect(TaskGrouping.parseSearch("ship 12").number == nil)
        #expect(TaskGrouping.parseSearch(String(repeating: "a", count: 300)).text.count == 200)
        let task = makeTask(taskJSON(title: "Ship the Café"))
        #expect(TaskGrouping.matches(task, TaskGrouping.parseSearch("cafe")))
        #expect(TaskGrouping.matches(task, TaskGrouping.parseSearch("#12")))
        #expect(!TaskGrouping.matches(task, TaskGrouping.parseSearch("#13")))
    }

    @Test func prefsAreKeptPerServer() {
        let suite = "raft.tests.tasks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let one = TaskListPrefs(serverId: "srv-1", defaults: defaults)
        #expect(one.scope == .mine && one.sort == .activity)
        #expect(one.isCollapsed("all.done") && one.isCollapsed("channel.backlog") && !one.isCollapsed("mine.started"))
        #expect(one.tabView == .list && one.channelView == .list)
        one.scope = .all
        one.sort = .created
        one.tabView = .board
        one.statuses = [.todo]
        one.assignees = [.unassigned]
        one.creators = [.agent("a1")]
        one.toggleCollapsed("all.done")
        one.lastChannelId = "c2"
        #expect(one.hasFilters)
        let again = TaskListPrefs(serverId: "srv-1", defaults: defaults)
        #expect(again.scope == .all && again.sort == .created)
        // List or board is kept (the tab's and the channel pages' apart); the four filters are
        // not (§15.12 §7: they last while the app runs).
        #expect(again.tabView == .board && again.channelView == .list)
        #expect(again.statuses.isEmpty && again.assignees.isEmpty && again.creators.isEmpty && !again.hasFilters)
        #expect(!again.isCollapsed("all.done") && again.lastChannelId == "c2")
        let other = TaskListPrefs(serverId: "srv-2", defaults: defaults)
        #expect(other.scope == .mine && other.isCollapsed("all.done") && other.lastChannelId == nil)
        #expect(other.tabView == .list)
        one.clearFilters()
        #expect(!one.hasFilters)
    }

    @Test func filtersSavedByOlderBuildsAreDropped() {
        let suite = "raft.tests.tasks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["todo"], forKey: "raft.tasks.srv-1.statuses")
        defaults.set(["c1"], forKey: "raft.tasks.srv-1.channels")
        defaults.set(["unassigned"], forKey: "raft.tasks.srv-1.assignees")
        let prefs = TaskListPrefs(serverId: "srv-1", defaults: defaults)
        #expect(!prefs.hasFilters)
        #expect(defaults.object(forKey: "raft.tasks.srv-1.statuses") == nil)
        #expect(defaults.object(forKey: "raft.tasks.srv-1.channels") == nil)
        #expect(defaults.object(forKey: "raft.tasks.srv-1.assignees") == nil)
    }
}

extension Result {
    var failureValue: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
