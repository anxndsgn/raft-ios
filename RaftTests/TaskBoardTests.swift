import Foundation
import SwiftUI
import Testing
@testable import Raft

// Build 9: the board and the filter bar (§15.12), the chat's ⋯ menu open count (§15.13), the
// task capsule's number (XIN 5770).

private func item(
    _ id: String,
    _ number: Int,
    _ status: TaskStatus,
    channel: String = "c1",
    assignee: TaskActor? = nil,
    creator: TaskActor? = TaskActor(type: "user", id: "u-2", name: "Ann"),
    title: String = "Task",
    hoursAgo: Double = 1
) -> TaskItem {
    TaskItem(
        id: id,
        number: number,
        channelId: channel,
        channelName: channel == "c1" ? "general" : "design",
        title: title,
        status: status,
        creator: creator,
        assignee: assignee,
        lastActivityAt: Date(timeIntervalSince1970: 1_800_000_000 - hoursAgo * 3600)
    )
}

private let ruby = TaskActor(type: "user", id: "u-2", name: "Ruby")
private let atlas = TaskActor(type: "agent", id: "a1", name: "Atlas")

@MainActor
struct TaskBoardGroupingTests {
    @Test func everyStatusHasAColumnInWorkflowOrderEvenEmpty() {
        let tasks = [item("t1", 1, .todo), item("t2", 2, .inReview), item("t3", 3, .done), item("t4", 4, .unknown)]
        let groups = TaskGrouping.boardColumns(tasks, statuses: [], sort: .activity)
        #expect(groups.map(\.id) == ["in_progress", "todo", "backlog", "done", "closed"])
        // In review sits in In progress; an unknown status has no column.
        #expect(groups[0].tasks.map(\.id) == ["t2"])
        #expect(groups[2].tasks.isEmpty && groups[4].tasks.isEmpty)
        #expect(groups.flatMap(\.tasks).count == 3)
    }

    @Test func aStatusFilterShowsOnlyThePickedColumns() {
        let tasks = [item("t1", 1, .todo), item("t2", 2, .inReview), item("t3", 3, .done)]
        let picked = TaskGrouping.boardColumns(tasks, statuses: [.done, .inProgress], sort: .activity)
        #expect(picked.map(\.id) == ["in_progress", "done"])
        #expect(picked[0].tasks.map(\.id) == ["t2"])
        let empty = TaskGrouping.boardColumns([], statuses: [.backlog], sort: .activity)
        #expect(empty.map(\.id) == ["backlog"] && empty[0].tasks.isEmpty)
    }

    @Test func cardsFollowTheSort() {
        let tasks = [item("old", 1, .todo, hoursAgo: 50), item("new", 2, .todo, hoursAgo: 1), item("mid", 3, .todo, hoursAgo: 10)]
        #expect(TaskGrouping.boardColumns(tasks, statuses: [.todo], sort: .activity)[0].tasks.map(\.id) == ["new", "mid", "old"])
        #expect(TaskGrouping.boardColumns(tasks, statuses: [.todo], sort: .activityAsc)[0].tasks.map(\.id) == ["old", "mid", "new"])
    }

    @Test func headerCountsAreTheServerTotalsWhenKnown() {
        let groups = TaskGrouping.boardColumns([item("t1", 1, .todo), item("t2", 2, .todo)], statuses: [], sort: .activity)
        let held = TaskGrouping.boardCounts(groups, totals: nil)
        #expect(held.map(\.count) == [0, 2, 0, 0, 0])
        let totals = TaskGrouping.groupedTotals([.inProgress: 3, .inReview: 2, .todo: 40, .unknown: 9])
        #expect(totals == [.inProgress: 5, .todo: 40])
        let counted = TaskGrouping.boardCounts(groups, totals: totals)
        #expect(counted.map(\.count) == [5, 40, 0, 0, 0])
        // Never fewer than the cards held (a total read before a realtime insert).
        #expect(TaskGrouping.boardCounts(groups, totals: [.todo: 1])[1].count == 2)
        #expect(counted[0].title == TaskStatus.inProgress.name)
    }

    @Test func theStoreBuildsColumnsForAllAndForAChannel() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let tasks = [
            item("t1", 1, .todo, assignee: ruby),
            item("t2", 2, .inProgress, channel: "c2", assignee: atlas, creator: atlas, title: "Login crash"),
            item("t3", 3, .done, assignee: nil),
        ]
        store.debugSeed(tasks: tasks, channels: ["c1": ["t1", "t3"], "c2": ["t2"]])
        let all = store.boardColumns(.all)
        #expect(all.map(\.count) == [1, 1, 0, 1, 0])
        let channel = store.channelBoardColumns("c1")
        #expect(channel.map(\.count) == [0, 1, 0, 1, 0])
        let unassigned = store.channelBoardColumns("c1", filters: TaskFilters(assignees: [.unassigned]))
        #expect(unassigned.flatMap(\.tasks).map(\.id) == ["t3"])
        let byAgent = store.channelBoardColumns("c2", filters: TaskFilters(creators: [.agent("a1")]))
        #expect(byAgent.flatMap(\.tasks).map(\.id) == ["t2"])
        let searched = store.channelBoardColumns("c2", search: "login", filters: TaskFilters(statuses: [.inProgress]))
        #expect(searched.map(\.id) == ["in_progress"] && searched[0].tasks.map(\.id) == ["t2"])
        // Under a status filter an empty picked column is left out (Colo 6077); unfiltered it stays.
        let picked = store.channelBoardColumns("c1", filters: TaskFilters(statuses: [.backlog, .done]))
        #expect(picked.map(\.id) == ["done"])
        #expect(store.channelBoardColumns("c1", filters: TaskFilters(statuses: [.backlog])).isEmpty)
        #expect(store.channelBoardColumns("c1").map(\.id).contains("backlog"))
        #expect(store.channelGroups("c1", filters: TaskFilters(statuses: [.done])).map(\.id) == ["done"])
    }

    @Test func allBeyondTheCapCountsColumnsFromTheServer() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        func page(_ range: ClosedRange<Int>, next: String) -> String {
            let rows = range.map { taskJSON(id: "t\($0)", number: $0) }.joined(separator: ",")
            return #"{"tasks":[\#(rows)],"next_cursor":"\#(next)"}"#
        }
        core.server.on("GET tasks/server", replies: [
            .json(200, page(1...200, next: "p2")),
            .json(200, page(201...400, next: "p3")),
            .json(200, page(401...600, next: "p4")),
        ])
        core.server.on("GET tasks/server/counts", .json(200, #"{"counts":{"todo":812,"in_progress":4,"in_review":3},"relations":{}}"#))
        var query = TaskQuery()
        query.assignees = [.unassigned]
        await store.loadAll(query: query)
        #expect(store.all.ids.count == TaskStore.allCap)
        #expect(core.server.requests("GET tasks/server").count == 3)
        #expect(core.server.requests("GET tasks/server/counts").first?.query["assignee"] == "unassigned")
        #expect(store.all.statusTotals == [.todo: 812, .inProgress: 7])
        let columns = store.boardColumns(.all)
        #expect(columns.map(\.count) == [7, 812, 0, 0, 0])
    }

    @Test func allUnderTheCapAsksForNoCounts() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        core.server.on("GET tasks/server", .json(200, #"{"tasks":[\#(taskJSON(id: "t1"))],"next_cursor":null}"#))
        await store.loadAll()
        #expect(core.server.requests("GET tasks/server/counts").isEmpty)
        #expect(store.all.statusTotals == nil)
        #expect(store.boardColumns(.all).map(\.count) == [0, 1, 0, 0, 0])
    }

    @Test func boardLayoutShowsOneColumnAndThePeekOfTheNext() {
        #expect(TaskBoardLayout.columnWidth(402) == 340)
        #expect(402 - TaskBoardLayout.margin - TaskBoardLayout.columnWidth(402) - TaskBoardLayout.spacing == 36)
        #expect(TaskBoardLayout.columnWidth(375) == 315)
        #expect(TaskBoardLayout.columnWidth(1024) == 340)
        #expect(TaskBoardLayout.columnWidth(40) == 0)
        #expect(TaskBoardLayout.bottomInset == 120)
    }

    @Test func columnHeadersReadTheirCount() {
        #expect(TaskBoardColumnHeader.accessibilityLabel(title: "In progress", count: 3) == "In progress, 3 tasks")
        #expect(TaskBoardColumnHeader.accessibilityLabel(title: "Todo", count: 1) == "Todo, 1 task")
    }
}

@MainActor
struct TaskFilterBarTests {
    @Test func filtersMatchAsTheServerDoes() {
        let review = item("t1", 1, .inReview, assignee: ruby, creator: atlas)
        #expect(TaskFilters(statuses: [.inProgress]).matches(review))
        #expect(!TaskFilters(statuses: [.todo]).matches(review))
        #expect(TaskFilters(channelIds: ["c1"]).matches(review) && !TaskFilters(channelIds: ["c2"]).matches(review))
        #expect(TaskFilters(assignees: [.user("u-2")]).matches(review) && !TaskFilters(assignees: [.unassigned]).matches(review))
        #expect(TaskFilters(creators: [.agent("a1")]).matches(review) && !TaskFilters(creators: [.user("u-2")]).matches(review))
        #expect(!TaskFilters(creators: [.unassigned]).matches(review))
        #expect(TaskFilters().matches(review) && TaskFilters().isEmpty)
    }

    @Test func clearAllKeepsTheSortAndTheSearch() {
        let prefs = TaskListPrefs(serverId: "srv-1", defaults: nil)
        prefs.sort = .created
        prefs.filters = TaskFilters(statuses: [.todo], channelIds: ["c1"], assignees: [.unassigned], creators: [.user("u-2")])
        #expect(prefs.hasFilters)
        let query = TasksView.listQuery(prefs, search: "crash")
        #expect(query.creators == [.user("u-2")] && query.q == "crash")
        prefs.clearFilters()
        #expect(!prefs.hasFilters && prefs.sort == .created)
        #expect(TasksView.listQuery(prefs, search: "crash").q == "crash")
        var filters = TaskFilters(statuses: [.done])
        filters.clear()
        #expect(filters.isEmpty)
    }

    @Test func theCreatorFilterGoesToTheServer() {
        var query = TaskQuery()
        query.creators = [.user("u-2"), .agent("a1"), .unassigned]
        let items = Dictionary(query.queryItems.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        #expect(items["creator"] == "user:u-2,agent:a1")
        #expect(TaskQuery().queryItems.allSatisfy { $0.name != "creator" })
        let task = item("t1", 1, .todo, creator: ruby)
        #expect(AssigneeFilter.user("u-2").matchesCreator(task))
        #expect(!AssigneeFilter.agent("u-2").matchesCreator(task))
        #expect(!AssigneeFilter.unassigned.matchesCreator(task))
    }

    @Test func chipsSayTheirNameTheValueOrHowMany() {
        #expect(TaskFilterStrings.chipTitle(.status, values: []) == "Status")
        #expect(TaskFilterStrings.chipTitle(.creator, values: []) == "Creator")
        #expect(TaskFilterStrings.chipTitle(.status, values: ["Todo"]) == "Todo")
        #expect(TaskFilterStrings.chipTitle(.channel, values: ["#ship-mobile"]) == "#ship-mobile")
        #expect(TaskFilterStrings.chipTitle(.status, values: ["Todo", "In progress"]) == "Status 2")
        #expect(TaskFilterStrings.chipTitle(.assignee, values: ["Ruby", "Unassigned", "Atlas"]) == "Assignee 3")
    }

    @Test func chipsReadTheirValuesAsAList() {
        let en = Locale(identifier: "en")
        #expect(TaskFilterStrings.chipA11y(.status, values: [], locale: en) == "Status")
        #expect(TaskFilterStrings.chipA11y(.status, values: ["Todo", "In progress"], locale: en) == "Status filter: Todo, In progress")
        #expect(TaskFilterStrings.chipA11y(.assignee, values: ["Ruby"], locale: en) == "Assignee filter: Ruby")
        #expect(TaskFilterKind.creator.removeLabel == "Remove creator filter")
        #expect(TaskFilterStrings.sortA11y(.activity) == "Sort: Recently updated")
        // The system's list format, not a hand-written separator.
        let zh = TaskFilterStrings.list(["待办", "进行中"], locale: Locale(identifier: "zh-Hans"))
        #expect(zh.hasPrefix("待办") && zh.hasSuffix("进行中") && !zh.contains(","))
    }

    @Test func labelsNameStatusesChannelsAndPeople() {
        let labels = TaskFilterLabels(
            channelName: { ["c1": "ship-mobile"][$0] },
            actorName: { $0 == .agent("a1") ? "Atlas" : nil }
        )
        #expect(labels.statusNames([.inProgress, .todo]) == ["Todo", "In progress"])
        #expect(labels.channelNames(["c1", "gone"]) == ["ship-mobile"])
        #expect(labels.actorNames([.agent("a1"), .unassigned, .user("x")]) == ["Atlas", "Unassigned", "?"])
    }
}

@MainActor
struct TaskMineStatusFilterTests {
    @Test func aStatusFilterDropsTheUnfinishedAnd24HourLimits() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let doneLongAgo = taskJSON(id: "t1", number: 1, status: "done", claimedById: "u-1", completedAt: "2026-01-01T08:00:00.000Z")
        let createdDone = taskJSON(id: "t2", number: 2, status: "done", createdById: "u-1", completedAt: "2026-01-02T08:00:00.000Z")
        core.server.on("GET tasks/server") { request, _ in
            switch request.query["relation"] {
            case "assigned_to_me": return .json(200, #"{"tasks":[\#(doneLongAgo)],"next_cursor":null}"#)
            case "created_by_me": return .json(200, #"{"tasks":[\#(createdDone)],"next_cursor":null}"#)
            default: return .json(200, #"{"tasks":[],"next_cursor":null}"#)
            }
        }
        var query = TaskQuery()
        query.statuses = [.done]
        await store.loadMine(query: query)
        let requests = core.server.requests("GET tasks/server")
        #expect(requests.count == 3)
        #expect(requests.allSatisfy { $0.query["status"] == "done" && $0.query["completed_since"] == nil })
        #expect(store.mine.assignedIds == ["t1"])
        #expect(Set(store.mine.ids) == ["t1", "t2"])
        #expect(store.boardColumns(.mine).map(\.id) == ["done"])
    }

    @Test func membershipUnderAStatusFilterIgnoresTheStatus() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var closed = item("t1", 1, .closed, assignee: TaskActor(type: "user", id: "u-1"), creator: TaskActor(type: "user", id: "u-1"))
        closed.completedAt = now.addingTimeInterval(-30 * 24 * 3600)
        let plain = TaskGrouping.mineMembership(closed, me: "u-1", now: now)
        #expect(!plain.assigned && !plain.started)
        let filtered = TaskGrouping.mineMembership(closed, me: "u-1", now: now, statusFiltered: true)
        #expect(filtered.assigned && filtered.started)
    }
}

@MainActor
struct ChatMoreMenuCountTests {
    @Test func openIsTodoAndInProgressNotBacklog() {
        let tasks = [item("t1", 1, .todo), item("t2", 2, .inProgress), item("t3", 3, .inReview), item("t4", 4, .backlog), item("t5", 5, .done), item("t6", 6, .closed)]
        #expect(TaskGrouping.openCount(tasks) == 3)
    }

    @Test func theCountIsReadFromTheCacheAndFollowsRealtime() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        #expect(store.cachedOpenCount(channelId: "c1") == nil)
        core.server.on("GET tasks/server/counts", .json(200, #"{"counts":{"todo":2,"in_progress":1,"backlog":4},"relations":{}}"#))
        #expect(await store.openCount(channelId: "c1") == 3)
        let requests = core.server.requests.count
        #expect(store.cachedOpenCount(channelId: "c1") == 3)
        // A held task finishing, a new one, one deleted, one moved away.
        store.debugSeed(tasks: [makeTask(taskJSON(id: "t1", status: "todo", revision: 3)), makeTask(taskJSON(id: "t9", number: 9, status: "in_progress", revision: 1))], allLoaded: false)
        store.apply(updated: makeTask(taskJSON(id: "t1", status: "done", revision: 4)))
        #expect(store.cachedOpenCount(channelId: "c1") == 2)
        store.apply(created: makeTask(taskJSON(id: "t2", number: 13, revision: 1)))
        #expect(store.cachedOpenCount(channelId: "c1") == 3)
        store.apply(deleted: "t2")
        #expect(store.cachedOpenCount(channelId: "c1") == 2)
        store.apply(updated: makeTask(taskJSON(id: "t9", number: 9, channelId: "c2", status: "in_progress", revision: 2)))
        #expect(store.cachedOpenCount(channelId: "c1") == 1)
        // A task first seen in an update (not held) is taken as already counted.
        store.apply(updated: makeTask(taskJSON(id: "t7", number: 7, status: "todo", revision: 5)))
        #expect(store.cachedOpenCount(channelId: "c1") == 1)
        #expect(core.server.requests.count == requests)
    }

    @Test func aLoadedChannelListIsTheCount() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        store.debugSeed(tasks: [item("t1", 1, .todo), item("t2", 2, .backlog), item("t3", 3, .inReview)], allLoaded: false, channels: ["c1": ["t1", "t2", "t3"]])
        #expect(store.cachedOpenCount(channelId: "c1") == 2)
        #expect(core.server.requests("GET tasks/server/counts").isEmpty)
    }

    @Test func theTasksRowReadsItsCount() {
        #expect(ChatMoreMenu.tasksAccessibilityLabel(openCount: 3) == "Tasks, 3 open")
        #expect(ChatMoreMenu.tasksAccessibilityLabel(openCount: 0) == "Tasks")
    }
}

@MainActor
struct TaskCapsuleNumberTests {
    @Test func onlyTheHashIsTertiary() {
        let text = TaskGlassTitle.numberText(12)
        #expect(String(text.characters) == "Task #12")
        let colored = text.runs.compactMap { run -> String? in
            run[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] == nil ? nil : String(text[run.range].characters)
        }
        #expect(colored == ["#"])
    }
}

@MainActor
struct TaskBoardFilteredColumnsTests {
    @Test func emptyPickedColumnsAreLeftOutOnlyUnderAStatusFilter() {
        let columns = TaskGrouping.boardCounts(TaskGrouping.boardColumns([item("t1", 1, .done)], statuses: [.backlog, .done], sort: .activity), totals: nil)
        #expect(TaskGrouping.shownColumns(columns, statusFiltered: true).map(\.id) == ["done"])
        #expect(TaskGrouping.shownColumns(columns, statusFiltered: false).map(\.id) == ["backlog", "done"])
        // A capped list's server total keeps a column whose cards are not held.
        let counted = TaskGrouping.boardCounts(TaskGrouping.boardColumns([], statuses: [.todo], sort: .activity), totals: [.todo: 3])
        #expect(TaskGrouping.shownColumns(counted, statusFiltered: true).map(\.id) == ["todo"])
    }
}

@MainActor
struct TaskViewMenuTests {
    @Test func buttonShowsTheCurrentViewAndMenuListsBothInOrder() {
        #expect(TaskViewToggle.symbol(.list) == "list.bullet")
        #expect(TaskViewToggle.symbol(.board) == "rectangle.split.3x1")
        #expect(TaskViewToggle.modes == [.list, .board])
        #expect(TaskViewToggle.title(.list) == "List")
        #expect(TaskViewToggle.title(.board) == "Board")
        #expect(TaskFilterStrings.view == "View")
        #expect(TaskFilterStrings.viewHint == "Switches between list and board")
    }
}

struct TaskBoardTrailingMarginTests {
    @Test func lastColumnRestsAtTheMarginLikeTheOthers() {
        // 402pt iPhone: 340 columns; the last stop puts Closed at 16, the one before peeking 6.
        let width = TaskBoardLayout.columnWidth(402)
        let trailing = TaskBoardLayout.trailingMargin(container: 402, columnWidth: width, count: 5)
        #expect(trailing == 46)
        let content = 16 + 5 * width + 4 * 10 + trailing
        let maxOffset = content - 402
        #expect(maxOffset == 4 * (width + 10))
        // Two columns still one a screen.
        #expect(TaskBoardLayout.trailingMargin(container: 402, columnWidth: width, count: 2) == 46)
    }

    @Test func boardsThatFitOrHoldNothingKeepSixteen() {
        #expect(TaskBoardLayout.trailingMargin(container: 402, columnWidth: 340, count: 1) == 16)
        #expect(TaskBoardLayout.trailingMargin(container: 402, columnWidth: 340, count: 0) == 16)
        #expect(TaskBoardLayout.trailingMargin(container: 1400, columnWidth: 340, count: 3) == 16)
    }

    @Test func wideBoardsEndOnAColumnBoundary() {
        // 1000pt: 340 columns, five of them; the last stop is a whole number of steps.
        let trailing = TaskBoardLayout.trailingMargin(container: 1000, columnWidth: 340, count: 5)
        let maxOffset = 16 + 5 * 340 + 4 * 10 + trailing - 1000
        #expect(trailing >= 16)
        #expect(maxOffset.truncatingRemainder(dividingBy: 350) == 0)
    }
}
