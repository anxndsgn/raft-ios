import Foundation
import Testing
@testable import Raft

private func payload(_ json: String) -> JSONValue { JSONValue.parse(json)! }

struct TaskRealtimeDecodingTests {
    @Test func decodesWrappedAndBareTasks() {
        guard case .taskUpdated(let wrapped) = RealtimeEvent.decode(name: "task:updated", args: [payload(#"{"task":\#(taskJSON(status: "done"))}"#)]) else {
            Issue.record("wrapped task:updated not decoded")
            return
        }
        #expect(wrapped.status == .done)
        guard case .taskCreated(let bare) = RealtimeEvent.decode(name: "task:created", args: [payload(taskJSON(id: "t9"))]) else {
            Issue.record("bare task:created not decoded")
            return
        }
        #expect(bare.id == "t9")
        #expect(RealtimeEvent.taskCreated(bare).name == "task:created")
    }

    @Test func deletedReadsEverySpelling() {
        let cases: [(String, String?)] = [
            (#"{"taskId":"t1","channelId":"c1"}"#, "c1"),
            (#"{"id":"t1"}"#, nil),
            (#"{"task":{"id":"t1","channelId":"c2"}}"#, "c2"),
            (#""t1""#, nil),
        ]
        for (json, channel) in cases {
            guard case .taskDeleted(let id, let channelId) = RealtimeEvent.decode(name: "task:deleted", args: [payload(json)]) else {
                Issue.record("not decoded: \(json)")
                continue
            }
            #expect(id == "t1" && channelId == channel)
        }
    }

    @Test func undecodablePayloadsFallBackToOther() {
        if case .other = RealtimeEvent.decode(name: "task:updated", args: [payload(#"{"task":{"title":"no id"}}"#)]) {} else {
            Issue.record("expected .other")
        }
        if case .other = RealtimeEvent.decode(name: "task:deleted", args: [payload(#"{}"#)]) {} else {
            Issue.record("expected .other")
        }
    }
}

@MainActor
struct TaskWorkspaceRoutingTests {
    @Test func workspacePassesTaskEventsToTheStore() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET channels", .json(200, channelsJSON))
        core.server.on("GET channels/dm", .json(200, dmsJSON))
        core.server.on("GET channels/unread", .json(200, #"{"channels":{},"threadUnread":{}}"#))
        let workspace = Workspace(serverId: "srv-1", currentUserId: "u-1", api: core.api, preferences: .inMemory(readOnly: true), realtime: FakeRealtime())
        let store = workspace.taskStore
        store.debugSeed(tasks: [], channels: ["c1": []])
        await workspace.handle(.taskCreated(makeTask(taskJSON(revision: 1))))
        #expect(store.channel["c1"]?.ids == ["t1"])
        await workspace.handle(.taskUpdated(makeTask(taskJSON(status: "in_progress", revision: 2))))
        #expect(store.status(channelId: "c1", number: 12) == .inProgress)
        await workspace.handle(.taskDeleted(id: "t1", channelId: "c1"))
        #expect(store.isDeleted("t1"))
        #expect(store.channel["c1"]?.ids == [])
    }
}
