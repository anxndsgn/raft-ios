import Foundation
import Testing
@testable import Raft

// Drafts and unsent messages kept across a relaunch (batch 2, item 5): a new vault on the same
// folder stands for the app opened again.

@MainActor
struct DraftStoreTests {
    private let root = URL.temporaryDirectory.appendingPathComponent("raft-drafts-\(UUID().uuidString)", isDirectory: true)

    private func workspace(_ core: TestCore, account: String = "a-1", server: String = "srv-1") -> Workspace {
        core.server.on("GET messages/channel/c1", .json(200, pageJSON([messageJSON(id: "m1", seq: 1)])))
        return Workspace(
            serverId: server,
            currentUserId: "u-1",
            accountId: account,
            api: core.api,
            preferences: .inMemory(readOnly: false),
            realtime: nil,
            drafts: DraftVault(root: root).store(accountId: account, serverId: server)
        )
    }

    private func conversation(_ workspace: Workspace) -> ConversationStore {
        workspace.conversation(for: ConversationRef(channelId: "c1", title: "general", kind: .channel))
    }

    private func savedFiles() -> [String] {
        let paths = FileManager.default.enumerator(atPath: root.path)?.allObjects as? [String] ?? []
        return paths.filter { $0.contains("/files/") }
    }

    @Test func draftsComeBackAfterARelaunch() {
        let core = TestCore(session: sampleSession())
        core.server.on("POST attachments/upload", .json(500, "{}"))
        let before = workspace(core)
        let composer = before.composer(forKey: "chat:c1")
        composer.text = "Contrast in\ndark mode"
        composer.mentions = [MessageMention(type: "agent", id: "a1", name: "Nova")]
        composer.add([UploadFile(filename: "notes.txt", mimeType: "text/plain", data: Data("hello".utf8))], channelId: "c1", api: core.api, readOnly: false)
        before.composer(forKey: "thread:m1").text = "in the thread"
        before.drafts.flush(wait: true)

        let after = workspace(core)
        #expect(after.drafts.preview(channelId: "c1") == DraftPreview(text: "Contrast in dark mode", attachments: 1))
        let back = after.composer(forKey: "chat:c1")
        #expect(back !== composer)
        #expect(back.text == "Contrast in\ndark mode")
        #expect(back.attachments.map(\.filename) == ["notes.txt"])
        #expect(back.attachments.first?.data == Data("hello".utf8))
        #expect(after.composer(forKey: "thread:m1").text == "in the thread")
    }

    @Test func draftsAreKeptApartByAccountAndServer() {
        let core = TestCore(session: sampleSession())
        let first = workspace(core)
        first.composer(forKey: "chat:c1").text = "mine"
        first.drafts.flush(wait: true)
        #expect(workspace(core, account: "a-2").composer(forKey: "chat:c1").text.isEmpty)
        #expect(workspace(core, server: "srv-2").composer(forKey: "chat:c1").text.isEmpty)
    }

    @Test func purgeDeletesOneAccount() {
        let vault = DraftVault(root: root)
        for account in ["a-1", "a-2"] {
            let composer = ComposerModel()
            composer.text = account
            vault.store(accountId: account, serverId: "srv-1").noteChange(composer, key: "chat:c1")
        }
        vault.flush(wait: true)
        let closed = vault.store(accountId: "a-1", serverId: "srv-1")
        vault.purge(accountId: "a-1")
        // A page still open must not bring it back.
        let late = ComposerModel()
        late.text = "late"
        closed.noteChange(late, key: "chat:c1")
        closed.flush(wait: true)

        let again = DraftVault(root: root)
        #expect(again.store(accountId: "a-1", serverId: "srv-1").isEmpty)
        #expect(again.store(accountId: "a-2", serverId: "srv-1").preview(channelId: "c1")?.line == "a-2")
    }

    @Test func aSentOrEmptiedDraftGoes() {
        let core = TestCore(session: sampleSession())
        let space = workspace(core)
        let composer = space.composer(forKey: "chat:c1")
        composer.text = "hello"
        space.drafts.flush()
        #expect(space.drafts.preview(channelId: "c1") != nil)
        composer.sent = true
        #expect(space.drafts.preview(channelId: "c1") == nil)
        space.drafts.flush(wait: true)
        #expect(workspace(core).drafts.isEmpty)
    }

    /// A page keeps the composer it was opened with; dropped while empty, then written in again.
    @Test func aPrunedComposerWrittenInAgainIsTheDraft() {
        let core = TestCore(session: sampleSession())
        let space = workspace(core)
        let composer = space.composer(forKey: "chat:c1")
        space.pruneEmptyComposer(forKey: "chat:c1")
        composer.text = "after coming back"
        space.drafts.flush()
        #expect(space.drafts.preview(channelId: "c1")?.line == "after coming back")
        #expect(space.composer(forKey: "chat:c1") === composer)
    }

    @Test func unusedFilesAreRemoved() {
        let core = TestCore(session: sampleSession())
        core.server.on("POST attachments/upload", .json(500, "{}"))
        let space = workspace(core)
        let composer = space.composer(forKey: "chat:c1")
        composer.add([UploadFile(filename: "a.txt", mimeType: "text/plain", data: Data("a".utf8)), UploadFile(filename: "b.txt", mimeType: "text/plain", data: Data("b".utf8))], channelId: "c1", api: core.api, readOnly: false)
        space.drafts.flush(wait: true)
        #expect(savedFiles().count == 2)
        composer.remove(composer.attachments[0].id)
        space.drafts.cleanNow()
        space.drafts.flush(wait: true)
        #expect(savedFiles().count == 1)
    }

    /// On its way when the app was killed: not sent, nothing goes out by itself, and a Retry
    /// uploads its file again and sends it under the same client id.
    @Test func anUnsentMessageComesBackAndIsRetriedWithTheSameId() async throws {
        let core = TestCore(session: sampleSession())
        let before = workspace(core)
        let composer = before.composer(forKey: "chat:c1")
        composer.text = "the export"
        core.server.on("POST attachments/upload", .json(500, "{}"))
        composer.add([UploadFile(filename: "notes.txt", mimeType: "text/plain", data: Data("hello".utf8))], channelId: "c1", api: core.api, readOnly: false)
        let id = try #require(conversation(before).enqueue(composer.text, hasAttachments: true, attachmentNames: ["notes.txt"], attachments: composer.localAttachments()))
        composer.sent = true
        before.drafts.flush(wait: true)

        let after = workspace(core)
        let store = conversation(after)
        await store.start()
        let item = try #require(store.pending.first)
        #expect(item.randomId == id)
        #expect(item.content == "the export")
        #expect(item.attachments.map(\.filename) == ["notes.txt"])
        guard case .failed = item.state else { Issue.record("not failed"); return }
        #expect(core.server.count("POST v2/messages") == 0)

        core.server.on("POST attachments/upload", .json(200, #"{"attachments":[{"id":"att-9","filename":"notes.txt","mimeType":"text/plain","sizeBytes":5}]}"#))
        core.server.on("POST v2/messages") { request, _ in
            let randomId = request.json?["randomId"]?.stringValue ?? ""
            return .json(201, #"{"message":\#(messageJSON(id: "m2", seq: 2, senderId: "u-1", content: "the export", randomId: randomId))}"#)
        }
        await store.retry(id)
        #expect(store.pending.isEmpty)
        #expect(core.server.requests("POST v2/messages").first?.json?["randomId"]?.stringValue == id)
        after.drafts.flush(wait: true)
        #expect(conversation(workspace(core)).pending.isEmpty)
    }

    @Test func aDeletedMessageComesBackWithUndoAndStaysDeletedWithoutIt() throws {
        let core = TestCore(session: sampleSession())
        let space = workspace(core)
        let store = conversation(space)
        let first = try #require(store.enqueue("one", createdAt: Date(timeIntervalSince1970: 1)))
        _ = store.enqueue("two", createdAt: Date(timeIntervalSince1970: 2))
        let removed = try #require(store.discard(first))
        #expect(store.pending.map(\.content) == ["two"])
        store.restore(removed)
        #expect(store.pending.map(\.content) == ["one", "two"])
        store.discard(first)
        space.drafts.flush(wait: true)
        #expect(conversation(workspace(core)).pending.map(\.content) == ["two"])
    }

    @Test func aFirstReplyWhoseThreadWasNotCreatedComesBack() throws {
        let core = TestCore(session: sampleSession())
        let ref = ThreadRef(parentChannelId: "c1", parentMessageId: "m1", title: "general")
        let before = workspace(core)
        let id = try #require(before.thread(for: ref).enqueueReply("first reply"))
        before.drafts.flush(wait: true)
        let back = workspace(core).thread(for: ref).pendingBeforeThread
        #expect(back.map(\.randomId) == [id])
        guard case .failed? = back.first?.state else { Issue.record("not failed"); return }
    }

    @Test func spacesAloneAreNoDraft() {
        let core = TestCore(session: sampleSession())
        let space = workspace(core)
        space.composer(forKey: "chat:c1").text = " \n "
        space.drafts.flush(wait: true)
        #expect(space.drafts.preview(channelId: "c1") == nil)
        #expect(!space.hasUnsentDrafts)
    }

    @Test func aMessageOverTheLimitIsRefusedWithItsQuote() {
        let composer = ComposerModel()
        composer.text = String(repeating: "a", count: SendMessageBody.maxContentLength)
        #expect(!composer.isTooLong)
        composer.text += "a"
        #expect(composer.isTooLong)
        composer.text = "\n" + String(repeating: "a", count: SendMessageBody.maxContentLength) + "  "
        #expect(!composer.isTooLong)
    }

    @Test func attachmentsAloneAreCounted() {
        #expect(DraftPreview(text: "", attachments: 2).line.contains("2"))
        #expect(DraftPreview.oneLine(" a\n\nb  c ") == "a b c")
    }
}
