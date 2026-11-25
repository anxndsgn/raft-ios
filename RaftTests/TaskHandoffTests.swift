import Foundation
import Testing
@testable import Raft

private func party(_ type: String, _ id: String, _ name: String? = nil) -> String {
    let display = name.map { #","displayName":"\#($0)""# } ?? ""
    return #"{"type":"\#(type)","id":"\#(id)"\#(display)}"#
}

private func assignment(_ id: String, seq: Int64, number: Int = 12, actor: String, assignee: String?, reason: String? = nil, previous: String? = nil) -> Message {
    var metadata = #""kind":"task-assignment","taskNumber":\#(number),"actor":\#(actor)"#
    metadata += #","assignee":\#(assignee ?? "null")"#
    if let reason { metadata += #","reason":"\#(reason)""# }
    if let previous { metadata += #","previousAssignee":\#(previous)"# }
    return makeMessage(messageJSON(id: id, seq: seq, senderId: "system", senderType: "system", content: "📌 moved", extra: #","actionMetadata":{\#(metadata)}"#))
}

private let leo = party("user", "u-leo", "Leo")
private let ruby = party("user", "u-ruby", "Ruby")
private let me = party("user", "u-1", "Maya")
private let atlas = party("agent", "a-atlas", "Atlas")

private func names(_ party: TaskAssignmentParty) -> String { party.displayName ?? party.id }

struct TaskAssignmentNoticeTests {
    @Test func readsTheMetadata() throws {
        let notice = try #require(TaskAssignmentNotice.read(assignment("n1", seq: 1, actor: leo, assignee: ruby, reason: "  you know the API  ").actionMetadata))
        #expect(notice.taskNumber == 12)
        #expect(notice.actor == TaskAssignmentParty(type: "user", id: "u-leo", name: nil, displayName: "Leo"))
        #expect(notice.assignee?.id == "u-ruby")
        #expect(notice.reason == "you know the API")
        #expect(!notice.previousAssigneeRecorded)
        #expect(notice.isHandoff)

        let blank = try #require(TaskAssignmentNotice.read(assignment("n2", seq: 2, actor: leo, assignee: ruby, reason: "  ", previous: "null").actionMetadata))
        #expect(blank.reason == nil)
        #expect(blank.previousAssigneeRecorded && blank.previousAssignee == nil)
    }

    @Test func claimsUnassignsAndJunkAreNotHandoffs() {
        let claim = TaskAssignmentNotice.read(assignment("n1", seq: 1, actor: ruby, assignee: ruby).actionMetadata)
        #expect(claim != nil && claim?.isHandoff == false)
        let unassign = TaskAssignmentNotice.read(assignment("n2", seq: 2, actor: ruby, assignee: nil).actionMetadata)
        #expect(unassign != nil && unassign?.isHandoff == false)
        #expect(TaskAssignmentNotice.read(.object(["kind": .string("task-status")])) == nil)
        #expect(TaskAssignmentNotice.read(assignment("n3", seq: 3, number: 0, actor: leo, assignee: ruby).actionMetadata) == nil)
        #expect(TaskAssignmentNotice.read(assignment("n4", seq: 4, actor: party("bot", "x"), assignee: ruby).actionMetadata) == nil)
        #expect(TaskAssignmentNotice.read(nil) == nil)
    }
}

struct TaskHandoffTimelineTests {
    @Test func titlesForYouToBackAndReassigned() throws {
        let messages = [
            assignment("n1", seq: 1, actor: leo, assignee: ruby),          // Leo → Ruby
            assignment("n2", seq: 2, actor: ruby, assignee: leo),          // Ruby hands it back to Leo
            assignment("n3", seq: 3, actor: atlas, assignee: me),          // Atlas, not the holder: reassigned from Leo
            assignment("n4", seq: 4, actor: me, assignee: atlas, previous: "null"), // back to whoever gave it to me
            assignment("n5", seq: 5, actor: leo, assignee: ruby, previous: me), // recorded holder: Maya
        ]
        let handoffs = TaskHandoffTimeline.handoffs(messages)
        #expect(try #require(handoffs["n1"]).title(me: "u-1", name: names) == .to("Ruby"))
        #expect(try #require(handoffs["n2"]).title(me: "u-1", name: names) == .back("Leo"))
        #expect(try #require(handoffs["n3"]).title(me: "u-1", name: names) == .you)
        #expect(try #require(handoffs["n3"]).title(me: "u-other", name: names) == .reassigned(from: "Leo", to: "Maya"))
        #expect(try #require(handoffs["n4"]).title(me: "u-1", name: names) == .back("Atlas"))
        // The recorded previous assignee wins over the timeline's holder (Atlas).
        #expect(try #require(handoffs["n5"]).title(me: "u-1", name: names) == .reassigned(from: "Maya", to: "Ruby"))
    }

    @Test func involvesTheViewerAsAssigneeOrActor() throws {
        let handoffs = TaskHandoffTimeline.handoffs([
            assignment("n1", seq: 1, actor: leo, assignee: me),
            assignment("n2", seq: 2, actor: me, assignee: ruby),
            assignment("n3", seq: 3, actor: ruby, assignee: atlas),
        ])
        #expect(try #require(handoffs["n1"]).involves(me: "u-1"))
        #expect(try #require(handoffs["n2"]).involves(me: "u-1"))
        #expect(try #require(handoffs["n3"]).involves(me: "u-1") == false)
        // An agent with the viewer's id is not the viewer.
        #expect(!TaskHandoffTimeline.handoffs([assignment("n4", seq: 4, actor: leo, assignee: party("agent", "u-1"))])["n4"]!.involves(me: "u-1"))
    }

    @Test func chatTimelineDrawsHandoffsAsCardsAndClaimsAsLines() {
        let messages = [
            makeMessage(messageJSON(id: "m1", seq: 1, content: "hello")),
            assignment("n1", seq: 2, actor: leo, assignee: ruby, reason: "API"),
            assignment("n2", seq: 3, actor: ruby, assignee: ruby),
            assignment("n3", seq: 4, actor: ruby, assignee: nil),
            makeMessage(messageJSON(id: "s1", seq: 5, senderId: "system", senderType: "system", content: "📋 1 new task created: #13")),
        ]
        let kinds = ChatTimeline.entries(messages: messages, pending: [], currentUserId: "u-1").compactMap { entry -> String? in
            switch entry.kind {
            case .message(let message, _): "message:\(message.id)"
            case .system(let message): "system:\(message.id)"
            case .taskHandoff(let message, _): "handoff:\(message.id)"
            default: nil
            }
        }
        #expect(kinds == ["message:m1", "handoff:n1", "system:n2", "system:n3", "system:s1"])
    }
}
