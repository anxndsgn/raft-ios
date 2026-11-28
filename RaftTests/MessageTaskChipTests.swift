import Foundation
import Testing
import UIKit
@testable import Raft

// MARK: Task chips under the source message (§19.4)

private func sourced(_ id: String, _ number: Int, source: String?, status: TaskStatus = .todo, channel: String = "c1") -> TaskItem {
    TaskItem(id: id, number: number, channelId: channel, title: "Task \(number)", status: status, sourceMessageId: source)
}

private func reply(_ id: String, _ number: Int, status: String, revision: Int) -> FakeServer.Reply {
    .json(200, #"{"task":\#(taskJSON(id: id, number: number, status: status, revision: revision))}"#)
}

@MainActor
struct MessageTaskChipTests {
    @Test func storeIndexesTasksBySourceMessageInNumberOrder() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        store.upsert(sourced("t13", 13, source: "m1"))
        store.upsert(sourced("t12", 12, source: "m1"))
        store.upsert(sourced("t20", 20, source: "m2"))
        store.upsert(sourced("t30", 30, source: nil))
        #expect(store.tasks(fromMessage: "m1").map(\.number) == [12, 13])
        #expect(store.tasks(fromMessage: "m2").map(\.number) == [20])
        #expect(store.tasks(fromMessage: "m3").isEmpty)
    }

    @Test func aRowWithoutTheSourceKeepsTheChip() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        store.upsert(sourced("t1", 12, source: "m1"))
        var update = sourced("t1", 12, source: nil, status: .inProgress)
        update.revision = 2
        store.apply(updated: update)
        #expect(store.tasks(fromMessage: "m1").first?.status == .inProgress)
    }

    @Test func deletedTasksLeaveTheMessage() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        store.upsert(sourced("t1", 12, source: "m1"))
        store.apply(deleted: "t1")
        #expect(store.tasks(fromMessage: "m1").isEmpty)
    }

    @Test func menuActionFollowsTheStatus() {
        #expect(MessageTaskChipAction(status: .todo) == .markDone)
        #expect(MessageTaskChipAction(status: .inProgress) == .markDone)
        #expect(MessageTaskChipAction(status: .done) == .reopen)
        #expect(MessageTaskChipAction(status: .closed) == .reopen)
        #expect(MessageTaskChipAction.reopen.target == .todo)
        #expect(MessageTaskChipAction.markDone.target == .done)
    }

    @Test func markDoneShowsUndoThatRestoresThePreviousStatus() async throws {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let task = makeTask(taskJSON(id: "t1", number: 12, status: "in_progress"))
        store.upsert(task)
        core.server.on("PATCH tasks/t1/status", replies: [reply("t1", 12, status: "done", revision: 4), reply("t1", 12, status: "in_progress", revision: 5)])
        var toasts: [RaftToastItem] = []
        var haptics: [UINotificationFeedbackGenerator.FeedbackType] = []
        let controller = MessageTaskChipController(store: store, toast: { toasts.append($0) }, haptic: { haptics.append($0) })
        let ok = await controller.perform(.markDone, on: task)
        #expect(ok)
        #expect(store.task(id: "t1")?.status == .done)
        #expect(haptics == [.success])
        let toast = try #require(toasts.first)
        #expect(toast.kind == .success)
        #expect(toast.text == "Marked #12 as done")
        toast.action?.perform()
        for _ in 0..<50 where store.task(id: "t1")?.status != .inProgress {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(store.task(id: "t1")?.status == .inProgress)
        let bodies = core.server.requests("PATCH tasks/t1/status").compactMap(\.json)
        #expect(bodies.map { $0["status"]?.stringValue } == ["done", "in_progress"])
    }

    @Test func failureRollsBackAndSays() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let task = makeTask(taskJSON(id: "t1", number: 12, status: "todo"))
        store.upsert(task)
        core.server.on("PATCH tasks/t1/status", .json(500, #"{"error":"Internal"}"#))
        var toasts: [RaftToastItem] = []
        var haptics: [UINotificationFeedbackGenerator.FeedbackType] = []
        let controller = MessageTaskChipController(store: store, toast: { toasts.append($0) }, haptic: { haptics.append($0) })
        let ok = await controller.perform(.markDone, on: task)
        #expect(!ok)
        #expect(store.task(id: "t1")?.status == .todo)
        #expect(toasts.first?.kind == .failure)
        #expect(toasts.first?.text == "Couldn’t update #12. Try again.")
        #expect(haptics == [.error])
    }

    @Test func reopenHasNoUndoToast() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let task = makeTask(taskJSON(id: "t1", number: 12, status: "done"))
        store.upsert(task)
        core.server.on("PATCH tasks/t1/status", reply("t1", 12, status: "todo", revision: 4))
        var toasts: [RaftToastItem] = []
        let controller = MessageTaskChipController(store: store, toast: { toasts.append($0) }, haptic: { _ in })
        #expect(await controller.perform(.reopen, on: task))
        #expect(store.task(id: "t1")?.status == .todo)
        #expect(toasts.isEmpty)
    }

    @Test func flowCapsChipsAtTheColumnWidth() {
        let frames = TaskChipFlow.frames(sizes: [CGSize(width: 100, height: 28), CGSize(width: 150, height: 28), CGSize(width: 400, height: 28)], width: 293, spacing: 6)
        #expect(frames[0].origin == .zero)
        #expect(frames[1].origin == CGPoint(x: 106, y: 0))
        #expect(frames[2].origin == CGPoint(x: 0, y: 34))
        #expect(frames[2].width == 293)
    }

    @Test func accessibilityLabelReadsTheFullTitle() {
        let task = sourced("t1", 12, source: "m1", status: .inProgress)
        #expect(MessageTaskChipStrings.a11y(task) == "Task 12, Task 12, In progress")
        #expect(MessageTaskChipStrings.menuHeader(12, .inProgress) == "#12 · In progress")
    }
}
