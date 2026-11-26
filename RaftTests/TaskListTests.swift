import Foundation
import SwiftUI
import Testing
@testable import Raft

// WP2: the Tasks tab, a channel's task list and the New task sheet (§15.3, §15.4, §15.7).

@MainActor
private func storeWith(channels: String, dms: String) async -> (TestCore, TaskStore) {
    let core = TestCore(session: sampleSession())
    core.server.on("GET channels", .json(200, channels))
    core.server.on("GET channels/dm", .json(200, dms))
    core.server.on("GET channels/unread", .json(200, unreadJSON))
    let list = listStore(core)
    await list.load()
    let store = TaskStore(api: core.api, serverId: "srv-1", currentUserId: "u-1", preferences: .inMemory(readOnly: false), channelList: list, prefsDefaults: nil)
    return (core, store)
}

private func pickerChannel(_ id: String, _ name: String) -> Channel {
    try! RaftJSON.decode(Channel.self, from: Data(#"{"id":"\#(id)","name":"\#(name)","type":"channel","joined":true}"#.utf8))
}

@MainActor
struct TaskListSearchTests {
    @Test func numbersWithOrWithoutTheHash() {
        #expect(TaskGrouping.parseSearch("#12") == TaskSearch(text: "#12", number: 12))
        #expect(TaskGrouping.parseSearch(" 12 ") == TaskSearch(text: "12", number: 12))
        #expect(TaskGrouping.parseSearch("#12a").number == nil)
        #expect(TaskGrouping.parseSearch("#").number == nil)
    }

    @Test func textIsTrimmedAndCappedAt200() {
        #expect(TaskGrouping.parseSearch("  fix login  ") == TaskSearch(text: "fix login", number: nil))
        #expect(TaskGrouping.parseSearch("   ").isEmpty)
        let long = String(repeating: "a", count: 250)
        #expect(TaskGrouping.parseSearch(long).text.count == TaskQuery.maxSearchLength)
    }

    @Test func theListQueryCarriesTheSearchAndTheSavedChoices() {
        let prefs = TaskListPrefs(serverId: "srv-1", defaults: nil)
        prefs.sort = .created
        prefs.statuses = [.todo]
        prefs.channelIds = ["c1"]
        let numbered = TasksView.listQuery(prefs, search: " #12 ")
        #expect(numbered.q == "#12")
        #expect(numbered.sort == .created && numbered.statuses == [.todo] && numbered.channelIds == ["c1"])
        #expect(TasksView.listQuery(prefs, search: "   ").q == nil)
        let long = TasksView.listQuery(prefs, search: String(repeating: "b", count: 300))
        #expect(long.q?.count == 200)
        #expect(long.queryItems.first { $0.name == "q" }?.value?.count == 200)
    }

    @Test func aChannelListMatchesNumbersAndTitlesClientSide() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let crash = makeTask(taskJSON(id: "t1", number: 12, title: "Fix login crash"))
        let notes = makeTask(taskJSON(id: "t2", number: 8, title: "Release notes"))
        store.debugSeed(tasks: [crash, notes], allLoaded: false, channels: ["c1": ["t1", "t2"]])
        #expect(store.channelGroups("c1", search: "#12").flatMap(\.tasks).map(\.id) == ["t1"])
        #expect(store.channelGroups("c1", search: "8").flatMap(\.tasks).map(\.id) == ["t2"])
        #expect(store.channelGroups("c1", search: "LOGIN").flatMap(\.tasks).map(\.id) == ["t1"])
        #expect(store.channelGroups("c1", search: "nothing").isEmpty)
        #expect(store.channelGroups("c1").flatMap(\.tasks).count == 2)
    }
}

@MainActor
struct TaskListPermissionTests {
    @Test func canCreateWithAJoinedChannel() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        #expect(store.canCreateAnywhere)
        #expect(Set(store.writableChannels.map(\.id)) == ["c1", "c2"])
    }

    @Test func archivedAndUnjoinedChannelsTakeNoTask() async {
        let channels = #"[{"id":"c3","name":"old","type":"channel","joined":true,"archivedAt":"2026-01-01T00:00:00Z"},{"id":"c4","name":"other","type":"channel","joined":false}]"#
        let (_, store) = await storeWith(channels: channels, dms: "[]")
        #expect(store.writableChannels.isEmpty)
        #expect(!store.canCreateAnywhere)
    }

    @Test func aDirectMessageIsSomewhereToCreate() async {
        let channels = #"[{"id":"c4","name":"other","type":"channel","joined":false}]"#
        let (_, store) = await storeWith(channels: channels, dms: dmsJSON)
        #expect(store.writableChannels.isEmpty)
        #expect(store.canCreateAnywhere)
    }
}

@MainActor
struct TaskListFilterTests {
    private var labels: TaskFilterLabels {
        TaskFilterLabels(
            channelName: { ["c1": "ship-mobile", "c2": "design"][$0] },
            actorName: { filter in
                if case .user("u-2") = filter { return "Ruby" }
                return nil
            }
        )
    }

    @Test func statusesReadInWorkflowOrder() {
        #expect(labels.statuses([.inProgress, .todo]) == "Todo, In progress")
        #expect(labels.statuses([.done, .backlog, .closed]) == "Backlog, Done, Closed")
        #expect(labels.statuses([]) == nil)
    }

    @Test func channelsAndAssignees() {
        #expect(labels.channels(["c1"]) == "#ship-mobile")
        #expect(labels.channels(["c1", "c2", "gone"]) == "#ship-mobile, #design")
        #expect(labels.channels([]) == nil)
        #expect(labels.assignees([.user("u-2"), .unassigned]) == "Ruby, Unassigned")
        #expect(labels.assignees([]) == nil)
    }

    @Test func sortTitles() {
        #expect(TaskFilterLabels.sortTitle(.activity) == "Recently updated")
        #expect(TaskFilterLabels.sortTitle(.activityAsc) == "Least recently updated")
        #expect(TaskFilterLabels.sortTitle(.created) == "Recently created")
    }

    @Test func clearAllDropsEveryFilter() {
        let prefs = TaskListPrefs(serverId: "srv-1", defaults: nil)
        prefs.statuses = [.todo, .inProgress]
        prefs.channelIds = ["c1"]
        prefs.assignees = [.unassigned]
        #expect(prefs.hasFilters)
        prefs.clearFilters()
        #expect(!prefs.hasFilters)
        #expect(prefs.query(search: nil) == TaskQuery(sort: prefs.sort))
    }

    @Test func assigneePicksKeepTheirOrder() {
        let current: [AssigneeFilter] = [.user("u-2"), .unassigned]
        #expect(TasksView.mergeAssignees(current, [.unassigned, .user("u-2")]) == current)
        #expect(TasksView.mergeAssignees(current, [.unassigned]) == [.unassigned])
        #expect(TasksView.mergeAssignees(current, [.user("u-2"), .unassigned, .agent("a1")]) == [.user("u-2"), .unassigned, .agent("a1")])
        #expect(TasksView.mergeAssignees(current, []).isEmpty)
    }

    @Test func channelPickerSearchesNamesInOrder() {
        let list = [pickerChannel("c2", "ship-mobile"), pickerChannel("c1", "design"), pickerChannel("c3", "Shipping")]
        #expect(TaskChannelPickerSheet.filter(list, query: "").map(\.id) == ["c1", "c2", "c3"])
        #expect(TaskChannelPickerSheet.filter(list, query: "#ship").map(\.id) == ["c2", "c3"])
        #expect(TaskChannelPickerSheet.filter(list, query: "  DES ").map(\.id) == ["c1"])
        #expect(TaskChannelPickerSheet.filter(list, query: "zzz").isEmpty)
    }
}

@MainActor
struct TaskListFoldTests {
    private func group(_ status: TaskStatus) -> TaskGroup {
        TaskGroup(id: status.wire, status: status, tasks: [])
    }

    @Test func backlogDoneAndClosedStartFoldedInAllAndChannels() {
        let prefs = TaskListPrefs(serverId: "srv-1", defaults: nil)
        for context in [TaskListContext.all, .channel] {
            for status in [TaskStatus.backlog, .done, .closed] {
                #expect(prefs.isCollapsed(group(status).collapseKey(context)))
            }
            for status in [TaskStatus.inProgress, .todo] {
                #expect(!prefs.isCollapsed(group(status).collapseKey(context)))
            }
        }
        #expect(!prefs.isCollapsed(TaskGroup(id: "assigned", status: nil, tasks: []).collapseKey(.mine)))
        #expect(!prefs.isCollapsed(TaskGroup(id: "started", status: nil, tasks: []).collapseKey(.mine)))
    }

    @Test func onlyFinishedAndParkedGroupsFold() {
        #expect(TaskGroupSection.isFoldable(group(.backlog)))
        #expect(TaskGroupSection.isFoldable(group(.done)))
        #expect(TaskGroupSection.isFoldable(group(.closed)))
        #expect(!TaskGroupSection.isFoldable(group(.inProgress)))
        #expect(!TaskGroupSection.isFoldable(group(.todo)))
        #expect(!TaskGroupSection.isFoldable(TaskGroup(id: "assigned", status: nil, tasks: [])))
    }

    @Test func aFoldIsRememberedPerServer() {
        let defaults = UserDefaults(suiteName: "TaskListFoldTests")!
        defaults.removePersistentDomain(forName: "TaskListFoldTests")
        let one = TaskListPrefs(serverId: "srv-1", defaults: defaults)
        one.toggleCollapsed("all.done")
        one.toggleCollapsed("all.todo")
        let again = TaskListPrefs(serverId: "srv-1", defaults: defaults)
        #expect(!again.isCollapsed("all.done"))
        #expect(again.isCollapsed("all.todo"))
        let other = TaskListPrefs(serverId: "srv-2", defaults: defaults)
        #expect(other.isCollapsed("all.done"))
        defaults.removePersistentDomain(forName: "TaskListFoldTests")
    }

    @Test func groupHeadersReadCountAndState() {
        let done = TaskGroup(id: "done", status: .done, tasks: [makeTask(taskJSON(status: "done"))])
        #expect(TaskGroupSection.headerA11y(done, collapsed: true, foldable: true) == "Done, 1 task, collapsed")
        #expect(TaskGroupSection.headerA11y(done, collapsed: false, foldable: true) == "Done, 1 task, expanded")
        #expect(TaskGroupSection.headerA11y(done, collapsed: false, foldable: false) == "Done, 1 task")
        let two = TaskGroup(id: "done", status: .done, tasks: [makeTask(taskJSON(status: "done")), makeTask(taskJSON(status: "done"))])
        #expect(TaskGroupSection.headerA11y(two, collapsed: true, foldable: true) == "Done, 2 tasks, collapsed")
        #expect(TaskGroupSection.headerA11y(two, collapsed: false, foldable: false) == "Done, 2 tasks")
    }

    /// The catalog's plural variations (one/other) pick the English form by count.
    @Test func messageCountIsPlural() {
        #expect(L10n.f("ios_tasks_messages_count", "%1$d messages", 1) == "1 message")
        #expect(L10n.f("ios_tasks_messages_count", "%1$d messages", 3) == "3 messages")
    }
}

@MainActor
struct NewTaskSheetTests {
    @Test func prefillIsTheFirstLineWithoutMarkdown() {
        #expect(NewTaskSheet.prefillTitle("**Fix** the _login_ crash\nIt happens on iPad") == "Fix the login crash")
        #expect(NewTaskSheet.prefillTitle("\n\n   \n  Second line  \nthird") == "Second line")
        #expect(NewTaskSheet.prefillTitle("Check `retry` in [the doc](https://example.com)") == "Check retry in the doc")
        #expect(NewTaskSheet.prefillTitle("") == "")
    }

    @Test func prefillStopsAt120Characters() {
        let long = String(repeating: "word ", count: 60)
        let title = NewTaskSheet.prefillTitle(long)
        #expect(title.count == NewTaskSheet.prefillLimit)
        #expect(long.hasPrefix(title))
    }

    @Test func prefillComesOnlyFromAMessage() {
        let message = makeMessage(messageJSON(id: "m9", seq: 3, content: #"Avatars load blank\nafter switching"#))
        #expect(NewTaskSheet.prefill(.message(message, channelId: "c1")) == "Avatars load blank")
        #expect(NewTaskSheet.prefill(.tasksTab) == "")
        #expect(NewTaskSheet.prefill(.channel("c1")) == "")
        #expect(NewTaskSheet.sourceMessageId(.message(message, channelId: "c1")) == "m9")
        #expect(NewTaskSheet.sourceMessageId(.channel("c1")) == nil)
    }

    @Test func aBlankTitleDisablesCreate() {
        #expect(!NewTaskSheet.canCreate(title: "", channelId: "c1", sending: false))
        #expect(!NewTaskSheet.canCreate(title: " \n\t ", channelId: "c1", sending: false))
        #expect(!NewTaskSheet.canCreate(title: "Ship", channelId: nil, sending: false))
        #expect(!NewTaskSheet.canCreate(title: "Ship", channelId: "c1", sending: true))
        #expect(NewTaskSheet.canCreate(title: "Ship", channelId: "c1", sending: false))
    }

    @Test func theChannelStartsAtTheOriginThenTheLastOneUsed() {
        let writable = [pickerChannel("c2", "random"), pickerChannel("c1", "general")]
        #expect(NewTaskSheet.initialChannel(.channel("c9"), lastChannelId: "c2", writable: writable) == "c9")
        #expect(NewTaskSheet.initialChannel(.tasksTab, lastChannelId: "c2", writable: writable) == "c2")
        #expect(NewTaskSheet.initialChannel(.tasksTab, lastChannelId: "gone", writable: writable) == "c1")
        #expect(NewTaskSheet.initialChannel(.tasksTab, lastChannelId: nil, writable: []) == nil)
    }

    @Test func fromAMessageTheTaskGoesToItsChannelWithTheSource() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        core.server.on("POST tasks/channel/c1", .json(201, #"{"tasks":[\#(taskJSON(number: 21))]}"#))
        let message = makeMessage(messageJSON(id: "m9", seq: 3, content: "Avatars load blank"))
        // The picked channel cannot move a message's task elsewhere.
        let result = await NewTaskSheet.create(store, origin: .message(message, channelId: "c1"), channelId: "c2", title: "Avatars load blank", detail: "", status: .todo)
        #expect((try? result.get())?.number == 21)
        #expect(core.server.requests("POST tasks/channel/c2").isEmpty)
        let body = core.server.requests("POST tasks/channel/c1").first?.json
        #expect(body?["tasks"]?.arrayValue?.first?["sourceMessageId"]?.stringValue == "m9")
        #expect(body?["tasks"]?.arrayValue?.first?["title"]?.stringValue == "Avatars load blank")
        #expect(body?["status"]?.stringValue == "todo")
    }

    @Test func fromAChannelListTheTaskHasNoSource() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        core.server.on("POST tasks/channel/c2", .json(201, #"{"tasks":[\#(taskJSON(number: 3, channelId: "c2"))]}"#))
        let result = await NewTaskSheet.create(store, origin: .channel("c2"), channelId: "c2", title: "Write notes", detail: " Steps ", status: .backlog)
        #expect((try? result.get())?.number == 3)
        let body = core.server.requests("POST tasks/channel/c2").first?.json
        #expect(body?["tasks"]?.arrayValue?.first?.objectValue?["sourceMessageId"] == nil)
        #expect(body?["tasks"]?.arrayValue?.first?["description"]?.stringValue == "Steps")
        #expect(body?["status"]?.stringValue == "backlog")
        #expect(store.prefs.lastChannelId == "c2")
    }

    @Test func aRefusedCreateSaysWhy() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        core.server.on("POST tasks/channel/c1", .json(403, #"{"error":"Join the channel to add tasks.","code":"forbidden"}"#))
        let result = await NewTaskSheet.create(store, origin: .tasksTab, channelId: "c1", title: "x", detail: "", status: .todo)
        guard case .failure(let error) = result else { Issue.record("create passed"); return }
        #expect(!error.message(fallback: "Couldn’t create the task. Try again.").isEmpty)
    }
}

@MainActor
struct TaskRowLabelTests {
    @Test func readsAsOneSentence() {
        let task = makeTask(taskJSON(number: 12, title: "Fix login crash", status: "in_progress", lastActivityAt: "2026-11-25T08:00:00.000Z"))
        let now = RaftDate.parse("2026-11-25T10:00:00.000Z")!
        let label = TaskRow.accessibilityLabel(task: task, assigneeName: "Ruby", channelName: "ship-mobile", stale: false, now: now)
        #expect(label.hasPrefix("#12, Fix login crash, In progress, assigned to Ruby, ship-mobile, 2 messages, updated "))
        let stale = TaskRow.accessibilityLabel(task: task, assigneeName: nil, channelName: nil, stale: true, now: now)
        #expect(stale.hasSuffix(", no update for 3 days"))
        #expect(!stale.contains("assigned to"))
    }
}

struct TopTitleBlockTests {
    /// Duo folded (compact): the block stays inside the side safe areas, so the title is centred
    /// on the content column left of the vertical bar; Duo unfolded (regular): on the screen.
    @Test func centresOnTheContentColumnOnlyWhenCompact() {
        #expect(TopTitleBlock<EmptyView>.ignoredSideSafeArea(.compact) == [])
        #expect(TopTitleBlock<EmptyView>.ignoredSideSafeArea(nil) == [])
        #expect(TopTitleBlock<EmptyView>.ignoredSideSafeArea(.regular) == .horizontal)
    }
}
