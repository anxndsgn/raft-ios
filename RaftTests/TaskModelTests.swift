import Foundation
import Testing
@testable import Raft

// MARK: Fixtures

/// A full `tasks/*` row as the live server sends it (camelCase, checked 2026-11-25).
func taskJSON(
    id: String = "t1",
    number: Int = 12,
    channelId: String = "c1",
    channelName: String = "general",
    channelType: String = "channel",
    title: String = "Ship it",
    status: String = "todo",
    revision: Int = 3,
    claimedById: String? = nil,
    claimedByType: String = "user",
    createdById: String = "u-2",
    lastActivityAt: String = "2026-11-20T10:00:00.000Z",
    completedAt: String? = nil,
    extra: String = ""
) -> String {
    let claim = claimedById.map { #""claimedByType":"\#(claimedByType)","claimedById":"\#($0)","claimedByName":"Ruby""# }
        ?? #""claimedByType":null,"claimedById":null,"claimedByName":null"#
    let completed = completedAt.map { #""\#($0)""# } ?? "null"
    return #"{"id":"\#(id)","revision":\#(revision),"taskNumber":\#(number),"messageId":"m-\#(id)","channelId":"\#(channelId)","channelName":"\#(channelName)","channelType":"\#(channelType)","threadId":null,"title":"\#(title)","status":"\#(status)","source":"manual","createdByType":"user","createdById":"\#(createdById)","createdByName":"Ann",\#(claim),"claimedAt":null,"createdAt":"2026-11-01T10:00:00.000Z","updatedAt":"2026-11-02T10:00:00.000Z","completedAt":\#(completed),"lastActivityAt":"\#(lastActivityAt)","readOnlyReason":null,"hostMessageId":"h-\#(id)","sourceMessageId":null,"sourceRecorded":false,"conversationChannelId":null,"conversationAnchored":false,"conversationReplyCount":2,"isLegacy":false,"description":"Details"\#(extra)}"#
}

func makeTask(_ json: String) -> TaskItem {
    try! RaftJSON.decode(TaskItem.self, from: Data(json.utf8))
}

struct TaskModelTests {
    @Test func decodesAFullRow() {
        let task = makeTask(taskJSON(claimedById: "u-1"))
        #expect(task.id == "t1" && task.number == 12 && task.revision == 3)
        #expect(task.channelId == "c1" && task.channelName == "general")
        #expect(task.status == .todo)
        #expect(task.assignee == TaskActor(type: "user", id: "u-1", name: "Ruby"))
        #expect(task.creator?.id == "u-2")
        #expect(task.description == "Details" && task.hasDescription)
        #expect(task.hostMessageId == "h-t1")
        #expect(task.conversationReplyCount == 2)
        #expect(task.activityDate == RaftDate.parse("2026-11-20T10:00:00.000Z"))
        #expect(!task.isReadOnly)
        #expect(task.refText() == "#general:#12")
    }

    @Test func decodesASummaryRow() {
        let json = #"{"id":"t2","revision":1,"taskNumber":4,"channelId":"c1","title":"Short","status":"in_progress","hasDescription":true,"descriptionBytes":120,"sourceSenderType":"user","sourceSenderId":"u-1","createdByType":"agent","createdById":"a1"}"#
        let task = makeTask(json)
        #expect(task.description == nil && task.hasDescription && task.descriptionBytes == 120)
        #expect(task.status == .inProgress)
        #expect(task.creator?.isAgent == true)
        #expect(task.assignee == nil)
        #expect(task.sourceSenderId == "u-1")
    }

    @Test func snakeCaseIsAcceptedToo() {
        let json = #"{"id":"t3","task_number":"7","channel_id":"c2","title":"x","status":"done","claimed_by_type":"agent","claimed_by_id":"a1","read_only_reason":"historical_joint_task"}"#
        let task = makeTask(json)
        #expect(task.number == 7 && task.channelId == "c2")
        #expect(task.assignee == TaskActor(type: "agent", id: "a1"))
        #expect(task.isReadOnly)
    }

    @Test func blankTitleShowsTheNumberAndUnknownStatusDecodes() {
        let task = makeTask(taskJSON(title: "  ", status: "parked"))
        #expect(task.displayTitle == "#12")
        #expect(task.status == .unknown)
        #expect(TaskStatus(wire: "IN_REVIEW") == .inReview)
        #expect(TaskStatus.inReview.groupKey == .inProgress)
        #expect(TaskStatus.inReview.isOpen && !TaskStatus.backlog.isOpen)
        #expect(TaskStatus.closed.isFinished)
    }

    @Test func pagesAcceptBothCursorKeysAndBareArrays() throws {
        let snake = try RaftJSON.decode(TaskPage.self, from: Data(#"{"tasks":[\#(taskJSON())],"next_cursor":"abc"}"#.utf8))
        #expect(snake.tasks.count == 1 && snake.nextCursor == "abc")
        let camel = try RaftJSON.decode(TaskPage.self, from: Data(#"{"tasks":[],"nextCursor":"def"}"#.utf8))
        #expect(camel.nextCursor == "def")
        let end = try RaftJSON.decode(TaskPage.self, from: Data(#"{"tasks":[\#(taskJSON())],"next_cursor":null}"#.utf8))
        #expect(end.nextCursor == nil)
        let bare = try RaftJSON.decode(TaskPage.self, from: Data("[\(taskJSON()),{\"broken\":true}]".utf8))
        #expect(bare.tasks.map(\.id) == ["t1"])
    }

    @Test func countsSumOpenStatuses() throws {
        let counts = try RaftJSON.decode(TaskCounts.self, from: Data(#"{"counts":{"backlog":1,"todo":2,"in_progress":3,"done":4,"closed":5},"relations":{"assigned_to_me":6}}"#.utf8))
        #expect(counts.openCount == 5)
        #expect(counts.relations["assigned_to_me"] == 6)
    }

    @Test func queryItemsAddInReviewAndJoinLists() {
        var query = TaskQuery()
        query.statuses = [.todo, .inProgress]
        query.channelIds = ["c1", "c2"]
        query.assignees = [.user("u-1"), .agent("a1"), .unassigned]
        query.relation = "assigned_to_me"
        query.q = "  #12  "
        query.limit = 900
        query.cursor = "cur"
        let items = Dictionary(uniqueKeysWithValues: query.queryItems.map { ($0.name, $0.value ?? "") })
        #expect(items["status"] == "in_progress,in_review,todo")
        #expect(items["channel"] == "c1,c2")
        #expect(items["assignee"] == "user:u-1,agent:a1,unassigned")
        #expect(items["relation"] == "assigned_to_me")
        #expect(items["q"] == "#12")
        #expect(items["sort"] == "activity")
        #expect(items["limit"] == "500")
        #expect(items["cursor"] == "cur")
        #expect(items["detail"] == "summary")
        // An empty query still sends the sort (the server's default is not `activity`).
        #expect(TaskQuery().queryItems.map(\.name) == ["sort", "detail"])
        let since = TaskQuery(completedSince: Date(timeIntervalSince1970: 0)).queryItems.first { $0.name == "completed_since" }
        #expect(since?.value == "1970-01-01T00:00:00.000Z")
    }

    @Test func assigneeFiltersRoundTrip() {
        for filter in [AssigneeFilter.user("u-1"), .agent("a:b"), .unassigned] {
            #expect(AssigneeFilter(wire: filter.wire) == filter)
        }
        #expect(AssigneeFilter(wire: "robot:1") == nil)
        let task = makeTask(taskJSON(claimedById: "a1", claimedByType: "agent"))
        #expect(AssigneeFilter.agent("a1").matches(task) && !AssigneeFilter.user("a1").matches(task))
    }

    @Test func historyEventsDecode() throws {
        let json = #"{"events":[{"id":"e1","seq":1,"eventType":"status_changed","actorType":"user","actorName":"Ann","payload":{"from":"todo","to":"backlog","reason":"later"},"createdAt":"2026-11-02T10:00:00Z"}]}"#
        let events = try ListEnvelope<TaskHistoryEvent>.decode(Data(json.utf8), keys: ["events"], path: "t", traceId: nil)
        #expect(events.first?.payload["to"]?.stringValue == "backlog")
        #expect(events.first?.eventType == "status_changed")
    }

    @Test func backlogReasonIsTrimmedCappedAndOnlyForBacklog() {
        #expect(RaftAPI.backlogReason("  wait  ", for: .backlog) == "wait")
        #expect(RaftAPI.backlogReason("   ", for: .backlog) == nil)
        #expect(RaftAPI.backlogReason("wait", for: .todo) == nil)
        #expect(RaftAPI.backlogReason(String(repeating: "x", count: 600), for: .backlog)?.count == 500)
    }

    @Test func errorBodiesMapToActionErrors() {
        let conflict = APIError.http(status: 409, body: ServerErrorBody.parse(Data(#"{"error":"Task changed","code":"task_revision_conflict","currentRevision":5}"#.utf8)), traceId: nil)
        #expect(TaskActionError.from(conflict) == .conflict(5))
        let refused = APIError.http(status: 403, body: ServerErrorBody.parse(Data(#"{"error":"You must join this channel to modify tasks"}"#.utf8)), traceId: nil)
        #expect(TaskActionError.from(refused) == .refused("You must join this channel to modify tasks"))
        #expect(TaskActionError.from(refused).message(fallback: "x") == "You must join this channel to modify tasks")
        #expect(TaskActionError.other("boom").message(fallback: "Could not") == "Could not")
    }
}
