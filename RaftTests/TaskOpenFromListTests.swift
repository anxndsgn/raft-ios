import Foundation
import Testing
@testable import Raft

/// Opening a task from the Tasks list (build 7 round 2): the full row the page reads must not
/// take the task out of Mine, list rows read their description ahead of the page, and the
/// facts card's Source line outlives the page's body swap.
@MainActor
struct TaskOpenFromListTests {
    /// A `detail=summary` row: a description is said to exist, its text is not sent.
    private func summaryJSON(_ json: String) -> String {
        json.replacingOccurrences(of: #""description":"Details""#, with: #""hasDescription":true,"descriptionBytes":7"#)
    }

    private let fromMe = #","sourceMessageId":"m-src","sourceSenderType":"user","sourceSenderId":"u-1""#

    @Test func theFullRowKeepsATaskFromMyMessageInMine() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        // Created by an agent from my message (live #2): Mine has it through `from_my_message`.
        let row = summaryJSON(taskJSON(id: "t3", number: 3, createdById: "a-luke", extra: fromMe))
            .replacingOccurrences(of: #""sourceMessageId":null,"#, with: "")
        core.server.on("GET tasks/server") { request, _ in
            request.query["relation"] == "from_my_message" && request.query["completed_since"] == nil
                ? .json(200, #"{"tasks":[\#(row)],"next_cursor":null}"#)
                : .json(200, #"{"tasks":[],"next_cursor":null}"#)
        }
        await store.loadMine()
        #expect(store.mine.ids == ["t3"])
        // `GET tasks/channel/:id/number/:n` answers without the source sender.
        let full = taskJSON(id: "t3", number: 3, createdById: "a-luke")
            .replacingOccurrences(of: #""sourceMessageId":null"#, with: #""sourceMessageId":"m-src""#)
        core.server.on("GET tasks/channel/c1/number/3", .json(200, #"{"task":\#(full)}"#))
        let task = store.task(id: "t3")!
        let fresh = await store.reload(task)
        #expect(fresh?.description == "Details")
        #expect(store.task(id: "t3")?.sourceSenderId == "u-1")
        #expect(store.task(id: "t3")?.description == "Details")
        #expect(store.mine.ids == ["t3"])
        #expect(store.mineGroups().first?.tasks.map(\.id) == ["t3"])
    }

    @Test func anotherSourceMessageDoesNotInheritTheSender() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        store.upsert(makeTask(taskJSON(id: "t3", number: 3, extra: fromMe)
            .replacingOccurrences(of: #""sourceMessageId":null,"#, with: "")))
        let other = taskJSON(id: "t3", number: 3, revision: 4)
            .replacingOccurrences(of: #""sourceMessageId":null"#, with: #""sourceMessageId":"m-other""#)
        store.upsert(makeTask(other))
        #expect(store.task(id: "t3")?.sourceSenderId == nil)
    }

    @Test func aListedSummaryRowReadsItsDescriptionOnce() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let summary = makeTask(summaryJSON(taskJSON(id: "t3", number: 3)))
        #expect(TaskStore.needsDetail(summary))
        store.upsert(summary)
        core.server.on("GET tasks/channel/c1/number/3", .json(200, #"{"task":\#(taskJSON(id: "t3", number: 3))}"#))
        await store.prefetchDetail(summary)
        await store.prefetchDetail(summary)
        #expect(store.task(id: "t3")?.description == "Details")
        #expect(core.server.requests("GET tasks/channel/c1/number/3").count == 1)
        // A later summary (a list reload) keeps the text read.
        store.upsert(summary)
        #expect(store.task(id: "t3")?.description == "Details")
        #expect(!TaskStore.needsDetail(store.task(id: "t3")!))
    }

    @Test func rowsWithTextOrWithoutADescriptionAreNotRead() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let full = makeTask(taskJSON(id: "t1", number: 1))
        var bare = makeTask(taskJSON(id: "t2", number: 2))
        bare.description = nil
        bare.hasDescription = false
        #expect(!TaskStore.needsDetail(full))
        #expect(!TaskStore.needsDetail(bare))
        await store.prefetchDetail(full)
        await store.prefetchDetail(bare)
        #expect(core.server.requests("GET tasks/channel/c1/number/1").isEmpty)
        #expect(core.server.requests("GET tasks/channel/c1/number/2").isEmpty)
    }

    @Test func aFailedReadIsAskedAgainLater() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let summary = makeTask(summaryJSON(taskJSON(id: "t3", number: 3)))
        store.upsert(summary)
        core.server.on("GET tasks/channel/c1/number/3", replies: [.json(500, "{}"), .json(200, #"{"task":\#(taskJSON(id: "t3", number: 3))}"#)])
        await store.prefetchDetail(summary)
        #expect(store.task(id: "t3")?.description == nil)
        await store.prefetchDetail(summary)
        #expect(store.task(id: "t3")?.description == "Details")
    }

    @Test func theSourceLineIsKeptOnThePageModel() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let model = TaskPageModel(ref: TaskRef(makeTask(taskJSON())), tasks: store)
        #expect(model.source(for: "m1") == .idle)
        model.setSource(.failed, for: "m1")
        #expect(model.source(for: "m1") == .failed)
        #expect(model.source(for: "m2") == .idle)
        #expect(model.source(for: nil) == .idle)
        // A loaded line is there for the next page of the task; a failure is asked again.
        let line = TaskFacts.SourceState.loaded(persona: Persona.human(id: "u-2", name: "Ann"), name: "Ann", line: "Hi", channelId: "c1")
        model.setSource(line, for: "m-open-again")
        let next = TaskPageModel(ref: TaskRef(makeTask(taskJSON())), tasks: store)
        #expect(next.source(for: "m-open-again") == line)
        #expect(next.source(for: "m1") == .idle)
    }
}
