import Foundation
import Testing
@testable import Raft

private let lookup = TaskRefLookup(scopeChannelId: "c1", channelIdsByName: ["ship-mobile": "c9", "general": "c1"], store: nil)

struct TaskRefSyntaxTests {
    @Test func numbersStartAtOneAndStayShort() {
        #expect(TaskRefSyntax.number("12") == 12)
        #expect(TaskRefSyntax.number("1") == 1)
        #expect(TaskRefSyntax.number("07") == nil)
        #expect(TaskRefSyntax.number("0") == nil)
        #expect(TaskRefSyntax.number("") == nil)
        #expect(TaskRefSyntax.number("12a") == nil)
        #expect(TaskRefSyntax.number("123456789") == 123456789)
        #expect(TaskRefSyntax.number("1234567890") == nil)
        #expect(TaskRefSyntax.number("１２") == nil)
    }

    @Test func segmentsSplitRefsChannelsAndQualifiedRefs() {
        typealias S = MessageTextBuilder.Segment
        #expect(MessageTextBuilder.segments("see #12") == [S.text("see "), .sigil("#", "12")])
        #expect(MessageTextBuilder.segments("(#12)") == [S.text("("), .sigil("#", "12"), .text(")")])
        #expect(MessageTextBuilder.segments("done #12.") == [S.text("done "), .sigil("#", "12"), .text(".")])
        #expect(MessageTextBuilder.segments("#ship-mobile:#12 now") == [S.qualifiedTask(channel: "ship-mobile", number: 12), .text(" now")])
        #expect(MessageTextBuilder.segments("#ship:#12abc") == [S.sigil("#", "ship"), .text(":#12abc")])
        #expect(MessageTextBuilder.segments("a#12") == [S.text("a#12")])
        #expect(MessageTextBuilder.segments("@all #general") == [S.sigil("@", "all"), .text(" "), .sigil("#", "general")])
    }

    @Test func taskRefsSkipCodeLinksAndNonRefs() {
        let refs = MessageTextBuilder.taskRefs(
            in: "Fix #12 and (#13), not #07 or #12abc or `#14` or [#15](https://x.y). Also #ship-mobile:#3, #nowhere:#4, #12 again, #general",
            lookup: lookup
        )
        #expect(refs == [
            TaskRefTarget(channelId: "c1", number: 12, label: "#12"),
            TaskRefTarget(channelId: "c1", number: 13, label: "#13"),
            TaskRefTarget(channelId: "c9", number: 3, label: "#ship-mobile:#3"),
        ])
        // No scope (a thread): bare refs are not tasks; qualified ones still are.
        let unscoped = TaskRefLookup(scopeChannelId: nil, channelIdsByName: ["ship-mobile": "c9"], store: nil)
        #expect(MessageTextBuilder.taskRefs(in: "#12 #Ship-Mobile:#3", lookup: unscoped) == [TaskRefTarget(channelId: "c9", number: 3, label: "#Ship-Mobile:#3")])
    }

    @Test func linksRoundTrip() throws {
        let target = TaskRefTarget(channelId: "c 1/x", number: 42, label: "#ship-mobile:#42")
        #expect(target.url.scheme == "raft-task")
        #expect(TaskRefLink.parse(target.url) == target)
        #expect(TaskRefLink.parse(try #require(URL(string: "https://raft.example/open?channel=c1&number=1"))) == nil)
        #expect(TaskRefLink.parse(try #require(URL(string: "raft-task://open?channel=c1&number=0"))) == nil)
        #expect(TaskRefLink.parse(try #require(URL(string: "raft-task://open?number=3"))) == nil)
        #expect(TaskRefLink.parse(try #require(URL(string: "raft-task://open?channel=c1&number=3"))) == TaskRefTarget(channelId: "c1", number: 3, label: "#3"))
    }
}

struct TaskMessageMenuTests {
    private func message(senderType: String = "user", extra: String = "") -> Message {
        makeMessage(messageJSON(id: "m1", seq: 1, senderType: senderType, extra: extra))
    }

    @Test func offeredInChannelsAndDMsThatTakeTasks() {
        let plain = message()
        #expect(TaskMessageMenu.offersCreateTask(kind: .channel, isPreview: false, canWrite: true, message: plain))
        #expect(TaskMessageMenu.offersCreateTask(kind: .directMessage, isPreview: false, canWrite: true, message: plain))
        #expect(!TaskMessageMenu.offersCreateTask(kind: .thread, isPreview: false, canWrite: true, message: plain))
        #expect(!TaskMessageMenu.offersCreateTask(kind: .task, isPreview: false, canWrite: true, message: plain))
        #expect(!TaskMessageMenu.offersCreateTask(kind: .channel, isPreview: true, canWrite: true, message: plain))
        #expect(!TaskMessageMenu.offersCreateTask(kind: .channel, isPreview: false, canWrite: false, message: plain))
        #expect(!TaskMessageMenu.offersCreateTask(kind: .channel, isPreview: false, canWrite: true, message: message(senderType: "system")))
        #expect(!TaskMessageMenu.offersCreateTask(kind: .channel, isPreview: false, canWrite: true, message: message(extra: #","deletedAt":"2026-11-02T10:00:00Z""#)))
    }

    @Test func itemGoesUnderCopyText() {
        var items = ["reply", "save", "copy", "react", "link"].map { MessageMenuItem(id: $0, title: $0, systemImage: "circle", action: {}) }
        TaskMessageMenu.insert(into: &items, offered: false) {}
        #expect(items.map(\.id) == ["reply", "save", "copy", "react", "link"])
        TaskMessageMenu.insert(into: &items, offered: true) {}
        #expect(items.map(\.id) == ["reply", "save", "copy", "task", "react", "link"])
    }
}

@MainActor
struct TaskRefOpeningTests {
    @Test func knownMissingAndFetchedRefs() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        core.server.on("GET tasks/channel/c1/number/12", .json(200, #"{"task":\#(taskJSON(status: "in_progress"))}"#))
        core.server.on("GET tasks/channel/c1/number/99", .json(404, #"{"error":"Task not found","code":"task_not_found"}"#))
        let lookup = TaskRefLookup(scopeChannelId: "c1", channelIdsByName: [:], store: store)
        #expect(lookup.status(channelId: "c1", number: 12) == nil)
        #expect(lookup.accessibilityLabel(TaskRefTarget(channelId: "c1", number: 12, label: "#12")) == TaskStrings.taskNumber(12))
        _ = await store.task(channelId: "c1", number: 12)
        #expect(lookup.status(channelId: "c1", number: 12) == .inProgress)
        #expect(lookup.accessibilityLabel(TaskRefTarget(channelId: "c1", number: 12, label: "#12")) == TaskChatStrings.refA11y(12, .inProgress))
        _ = await store.task(channelId: "c1", number: 99)
        #expect(store.isMissing(channelId: "c1", number: 99))
    }
}
