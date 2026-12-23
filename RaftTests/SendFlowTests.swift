import Foundation
import Testing
import SwiftUI
import UIKit
@testable import Raft

// Send flow (build 6, items 1, 4, 5): a sent row keeps its identity, height and image from the
// tap to the server's copy; the sending mark waits 2s before it spins.

private func pngData(width: Int, height: Int) -> Data {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).pngData { context in
        UIColor.systemBlue.setFill()
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
}

@MainActor
struct SendFlowTests {
    @Test func serverCopyOfALocalSendKeepsThePendingRowsId() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/channel/c1", .json(200, pageJSON([messageJSON(id: "m1", seq: 1, randomId: "web-1")])))
        core.server.on("POST v2/messages") { request, _ in
            let randomId = request.json?["randomId"]?.stringValue ?? ""
            return .json(201, #"{"message":\#(messageJSON(id: "m2", seq: 2, senderId: "u-1", content: "hello", randomId: randomId))}"#)
        }
        let store = conversationStore(core)
        await store.start()
        let randomId = store.enqueue("hello") ?? ""
        #expect(store.localSendIds == [randomId])
        let before = ChatTimeline.entries(messages: store.messages, pending: store.pending, currentUserId: "u-1", localSends: store.localSendIds)
        #expect(before.last?.id == "p:\(randomId)")
        await store.deliver(randomId, attachmentIds: [])
        let after = ChatTimeline.entries(messages: store.messages, pending: store.pending, currentUserId: "u-1", localSends: store.localSendIds)
        // Same row: the pending entry's id, now the server's message.
        #expect(after.last?.id == "p:\(randomId)")
        if case .message(let message, _) = after.last?.kind {
            #expect(message.id == "m2")
        } else {
            Issue.record("the last entry is not the server's message")
        }
        // A randomId sent elsewhere (the web) keeps the message id.
        #expect(after.contains { $0.id == "m:m1" })
        #expect(after.entryId(forMessage: "m2") == "p:\(randomId)")
        #expect(after.entryId(forMessage: "m1") == "m:m1")
        #expect(after.entryId(forMessage: "gone") == "m:gone")
    }

    @Test func pendingRowAndItsServerCopyTogetherAreOneRow() {
        let copy = makeMessage(messageJSON(id: "m2", seq: 2, senderId: "u-1", content: "hello", randomId: "ios-1"))
        let pending = PendingSend(randomId: "ios-1", channelId: "c1", content: "hello", mentions: [], state: .sending, createdAt: copy.createdDate ?? Date())
        let entries = ChatTimeline.entries(messages: [copy], pending: [pending], currentUserId: "u-1", localSends: ["ios-1"])
        let rows = entries.filter { if case .date = $0.kind { false } else { true } }
        #expect(rows.map(\.id) == ["p:ios-1"])
        #expect(Set(entries.map(\.id)).count == entries.count)
    }

    @Test func timelineMemoRebuildsWhenLocalSendsChange() {
        let memo = TimelineMemo()
        let copy = makeMessage(messageJSON(id: "m2", seq: 2, senderId: "u-1", randomId: "ios-1"))
        #expect(memo.entries(messages: [copy], pending: [], currentUserId: "u-1").last?.id == "m:m2")
        #expect(memo.entries(messages: [copy], pending: [], currentUserId: "u-1", localSends: ["ios-1"]).last?.id == "p:ios-1")
        #expect(memo.builds == 2)
    }

    @Test func pendingSendCarriesItsLocalFiles() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/channel/c1", .json(200, pageJSON([])))
        let store = conversationStore(core)
        await store.start()
        let image = MessageAttachment(id: "local:a", filename: "IMG_1.jpeg", mimeType: "image/jpeg", sizeBytes: 10, width: 1200, height: 900)
        let file = MessageAttachment(id: "local:b", filename: "notes.pdf", mimeType: "application/pdf", sizeBytes: 20)
        _ = store.enqueue("", hasAttachments: true, attachmentNames: ["IMG_1.jpeg", "notes.pdf"], attachments: [image, file])
        let pending = store.pending.first
        #expect(pending?.attachments.map(\.id) == ["local:a", "local:b"])
        #expect(pending?.attachments.first?.isImage == true)
        #expect(pending?.attachments.first?.width == 1200)
    }

    @Test func threadReplyMovingIntoTheRepliesStoreKeepsItsFiles() {
        let item = PendingSend(
            randomId: "ios-2", channelId: "c1", content: "", mentions: [], state: .sending, createdAt: Date(),
            attachmentNames: ["a.png"],
            attachments: [MessageAttachment(id: "local:x", filename: "a.png", mimeType: "image/png")]
        )
        #expect(item.attachments.first?.id == "local:x")
        #expect(item.attachments.first?.thumbnailUrl == nil)
        #expect(item.attachments.first?.commentCount == 0)
    }

    @Test func sendingMarkSpinsOnlyAfterTwoSeconds() {
        let start = Date(timeIntervalSince1970: 1_000)
        #expect(PendingMark.spinnerWait(since: start, now: start) == 2)
        #expect(abs(PendingMark.spinnerWait(since: start, now: start.addingTimeInterval(0.5)) - 1.5) < 0.0001)
        #expect(PendingMark.spinnerWait(since: start, now: start.addingTimeInterval(2)) == 0)
        #expect(PendingMark.spinnerWait(since: start, now: start.addingTimeInterval(9)) == 0)
        #expect(PendingMark.spinnerWait(since: nil) == 2)
    }

    @Test func localPreviewKeepsTheImagesRatioAndCapsItsSide() throws {
        let preview = try #require(LocalSendImages.preview(pngData(width: 2000, height: 1500)))
        #expect(max(preview.size.width * preview.scale, preview.size.height * preview.scale) <= 960)
        #expect(abs(preview.size.width / preview.size.height - 4.0 / 3.0) < 0.01)
        let small = try #require(LocalSendImages.preview(pngData(width: 300, height: 600)))
        #expect(small.size.width * small.scale == 300 && small.size.height * small.scale == 600)
        #expect(LocalSendImages.preview(Data("not an image".utf8)) == nil)
    }

    @Test func uploadedFilesDrawTheSameLocalImage() async throws {
        let composer = ComposerModel()
        composer.attachments = [
            .init(filename: "IMG_1.png", mimeType: "image/png", data: pngData(width: 1200, height: 900), thumbnail: nil, state: .uploaded("att-1")),
            .init(filename: "notes.pdf", mimeType: "application/pdf", data: Data("pdf".utf8), thumbnail: nil, state: .uploaded("att-2")),
        ]
        #expect(composer.needsPreviews)
        await composer.preparePreviews()
        #expect(!composer.needsPreviews)
        let files = composer.localAttachments()
        #expect(files.map(\.id) == composer.attachments.map(\.localId))
        #expect(files.allSatisfy { LocalSendImages.isLocal($0.id) })
        // The decoded size (at most the tile's 320pt at the screen's scale), in the image's ratio.
        let width = try #require(files[0].width), height = try #require(files[0].height)
        #expect(width * 3 == height * 4 && width <= 1200 && CGFloat(width) <= 320 * ComposerModel.displayScale)
        #expect(files[1].width == nil && files[1].sizeBytes == 3)
        let local = try #require(LocalSendImages.shared.image(for: files[0].id))
        #expect(LocalSendImages.shared.image(for: files[1].id) == nil)
        composer.aliasUploads()
        // The server's id is the same image: the sent row neither downloads nor resizes it.
        #expect(LocalSendImages.shared.image(for: "att-1") === local)
        #expect(LocalSendImages.shared.image(for: "att-2") == nil)
    }

    @Test func displayImageIsTheTilesBitmapMadeBeforeTheRow() throws {
        // 4:3: exactly the 240×180pt tile, at the screen's scale.
        let wide = try #require(LocalSendImages.display(pngData(width: 2000, height: 1500), scale: 3))
        #expect(wide.image.size == CGSize(width: 240, height: 180))
        #expect(wide.image.scale == 3)
        #expect(wide.pixelSize == CGSize(width: 960, height: 720))
        // Taller than the 320pt cap: the bitmap keeps the ratio and covers the clamped tile.
        let tall = try #require(LocalSendImages.display(pngData(width: 300, height: 1200), scale: 2))
        let tile = MessageImageLayout.first(width: 300, height: 1200, column: MessageImageLayout.maxWidth)
        #expect(tile == CGSize(width: 240, height: 320))
        #expect(tall.image.size.width >= tile.width && tall.image.size.height >= tile.height)
        #expect(abs(tall.image.size.width / tall.image.size.height - 0.25) < 0.01)
        #expect(LocalSendImages.display(Data("not an image".utf8), scale: 3) == nil)
    }

    @Test func aSendWaitsOnlyForImagesWhosePreviewIsNotMade() async {
        let composer = ComposerModel()
        composer.attachments = [
            .init(filename: "notes.pdf", mimeType: "application/pdf", data: Data("pdf".utf8), thumbnail: nil, state: .uploaded("att-2")),
        ]
        #expect(!composer.needsPreviews)
        composer.attachments.append(.init(filename: "bad.png", mimeType: "image/png", data: Data("nope".utf8), thumbnail: nil, state: .uploaded("att-3")))
        #expect(composer.needsPreviews)
        await composer.preparePreviews()
        // Undecodable: done, with no image (the row shows its placeholder size).
        #expect(!composer.needsPreviews)
        #expect(composer.attachments[1].preview == nil)
        #expect(composer.localAttachments()[1].width == nil)
    }

    @Test func aSentDraftDrawsEmptyButKeepsWhatItSends() {
        let composer = ComposerModel()
        composer.text = "two lines @luk"
        composer.attachments = [
            .init(filename: "notes.pdf", mimeType: "application/pdf", data: Data("pdf".utf8), thumbnail: nil, state: .uploaded("att-2")),
        ]
        #expect(composer.canSend && composer.hasDraft && !composer.showsEmpty)
        #expect(composer.mentionQuery == "luk")
        composer.sent = true
        // Drawn empty and collapsing (no draft, no picker, no second send) ...
        #expect(!composer.canSend && !composer.hasDraft && composer.showsEmpty)
        #expect(composer.mentionQuery == nil)
        // ... while what it sends is kept (its uploads are awaited on it).
        #expect(composer.text == "two lines @luk")
        #expect(composer.uploadedIds == ["att-2"])
        // Replaced once the collapse has run: empty, but keeping anything typed since the send.
        #expect(composer.successor(sentText: "two lines @luk").text == "")
        composer.text += "next"
        let next = composer.successor(sentText: "two lines @luk")
        #expect(next.text == "next" && !next.sent && next.attachments.isEmpty)
    }

    @Test func aSentDraftClearsOnItsCollapsesClock() {
        // Not sent: as it rests (the placeholder and grey send only while empty / unsendable).
        #expect(SentFade.opacity(0, sent: false, incoming: false) == 1)
        #expect(SentFade.opacity(0, sent: false, incoming: true, idle: 0) == 0)
        // The collapse's first frames: the text still there, the placeholder not yet.
        #expect(SentFade.opacity(0, sent: true, incoming: false) == 1)
        #expect(SentFade.opacity(0.1, sent: true, incoming: false) > 0.6)
        #expect(SentFade.opacity(0.1, sent: true, incoming: true) == 0)
        // A third of the way: the text gone, then the placeholder in.
        #expect(SentFade.opacity(SentFade.outEnd, sent: true, incoming: false) == 0)
        #expect(SentFade.opacity(0.5, sent: true, incoming: true) > 0)
        #expect(SentFade.opacity(1, sent: true, incoming: true) == 1)
    }

    @Test func aSentImageIsDrawnEmptyOnlyNearItsEnd() {
        // A line or two (≤ 30pt to close): gone a third of the way, as before.
        #expect(SentFade.outEnd(collapse: 0) == SentFade.outEnd)
        #expect(SentFade.outEnd(collapse: 22) == SentFade.outEnd)
        #expect(SentFade.outEnd(collapse: 30) == SentFade.outEnd)
        // A tray and a 2-line caption (~125pt): never empty with more than `emptyRest` to close.
        let out = SentFade.outEnd(collapse: 125)
        #expect(out > 0.8 && out <= 0.9)
        #expect((1 - out) * 125 <= SentFade.emptyRest + 0.01)
        // Pro Max b7f3 #7: the first frame drawn was ~0.56 of the way (~55pt to close): the
        // caption still shows there, the placeholder not yet.
        #expect(SentFade.opacity(0.56, sent: true, incoming: false, out: out) > 0.3)
        #expect(SentFade.opacity(0.56, sent: true, incoming: true, out: out) == 0)
        #expect(SentFade.opacity(out, sent: true, incoming: false, out: out) == 0)
        #expect(SentFade.opacity(out + 0.01, sent: true, incoming: true, out: out) > 0)
        #expect(SentFade.opacity(0.99, sent: true, incoming: true, out: out) == 1)
        // Never later than 0.9, so the placeholder is in before S has run.
        #expect(SentFade.outEnd(collapse: 1000) == 0.9)
        // The default window is the third's: in from 0.35 to 0.7.
        #expect(SentFade.opacity(0.7, sent: true, incoming: true) > 0.999)
        #expect(SentFade.opacity(0.35, sent: true, incoming: true) == 0)
    }

    @Test func aTallLiftRisesNoFasterThanTheTopSpeed() {
        // A line or two: S, committed as before.
        #expect(SendLift.duration(lift: 30) == 0.3)
        #expect(SendLift.animation(lift: 30) == .raftSend)
        #expect(SendLift.commitDelay(lift: 30) == SendLift.commitDelay)
        // An image and its caption: longer, its top speed (lift · 2π / (e · duration)) capped.
        let duration = SendLift.duration(lift: 150)
        #expect(duration > 1.1 && duration < 1.4)
        #expect(150 * 2 * .pi / (exp(1) * duration) <= SendLift.topSpeed + 0.5)
        #expect(SendLift.commitDelay(lift: 150) >= duration + 0.15)
    }

    @Test func localImagesKeepTheNewestSixty() {
        let store = LocalSendImages()
        let image = UIImage()
        for index in 0..<61 { store.set(image, for: "local:\(index)") }
        #expect(store.image(for: "local:0") == nil)
        #expect(store.image(for: "local:1") != nil)
        #expect(store.image(for: "local:60") != nil)
        store.alias("att-9", to: "local:60")
        #expect(store.image(for: "att-9") != nil)
        #expect(store.image(for: "local:1") == nil)
        store.alias("att-x", to: "local:missing")
        #expect(store.image(for: "att-x") == nil)
    }

    @Test func onlyAFreshPendingRowPushesIn() {
        let now = Date()
        #expect(SentRowPushIn.pushesIn(createdAt: now, now: now))
        #expect(SentRowPushIn.pushesIn(createdAt: now.addingTimeInterval(-0.3), now: now))
        // An old pending row (reopened chat, scrolled back into view) appears in place.
        #expect(!SentRowPushIn.pushesIn(createdAt: now.addingTimeInterval(-0.6), now: now))
        #expect(!SentRowPushIn.pushesIn(createdAt: now.addingTimeInterval(5), now: now))
        #expect(!SentRowPushIn.pushesIn(createdAt: nil, now: now))
    }
}

// MARK: Files that did not upload

/// Send tapped while files upload: the message never goes out without one of them. The row keeps
/// its text and files, turns failed, and its retry uploads what is missing before it sends.
@MainActor
struct SendWithFailedUploadTests {
    private func serve(_ core: TestCore, failing: String?) {
        core.server.on("POST attachments/upload") { request, _ in
            let body = request.body.map { String(decoding: $0, as: UTF8.self) } ?? ""
            let name = body.contains("good.pdf") ? "good" : "bad"
            if name == failing { return .json(500, #"{"error":"upload broke"}"#) }
            return .json(201, #"{"attachments":[{"id":"att-\#(name)","filename":"\#(name).pdf"}]}"#)
        }
    }

    private func draft(_ core: TestCore, channelId: String) -> ComposerModel {
        let composer = ComposerModel()
        composer.text = "two files"
        composer.add([
            UploadFile(filename: "good.pdf", mimeType: "application/pdf", data: Data("g".utf8)),
            UploadFile(filename: "bad.pdf", mimeType: "application/pdf", data: Data("b".utf8)),
        ], channelId: channelId, api: core.api, readOnly: false)
        return composer
    }

    @Test func nothingIsSentUntilEveryFileIsUp() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET messages/channel/c1", .json(200, pageJSON([])))
        serve(core, failing: "bad")
        core.server.on("POST v2/messages") { request, _ in
            let randomId = request.json?["randomId"]?.stringValue ?? ""
            return .json(201, #"{"message":\#(messageJSON(id: "m1", seq: 1, senderId: "u-1", content: "two files", randomId: randomId))}"#)
        }
        let store = conversationStore(core)
        await store.start()
        let composer = draft(core, channelId: "c1")
        #expect(composer.isUploading)
        let files = composer.localAttachments()
        let randomId = store.enqueue(composer.text, hasAttachments: true, attachmentNames: files.map(\.filename), attachments: files) ?? ""
        composer.sent = true
        await store.deliver(randomId, uploads: composer)
        // Not sent; the row is failed, with its text and both files.
        #expect(core.server.count("POST v2/messages") == 0)
        #expect(core.server.count("POST attachments/upload") == 2)
        guard let row = store.pending.first, case .failed = row.state else {
            Issue.record("expected a failed row")
            return
        }
        #expect(row.content == "two files")
        #expect(row.attachments.map(\.filename) == ["good.pdf", "bad.pdf"])
        // Still failing: still failed, still not sent.
        await store.retry(randomId)
        #expect(core.server.count("POST v2/messages") == 0)
        #expect(core.server.count("POST attachments/upload") == 3)
        // Retry: only the missing file goes up again, then the message goes with both.
        serve(core, failing: nil)
        await store.retry(randomId)
        #expect(core.server.count("POST attachments/upload") == 4)
        let sent = core.server.requests("POST v2/messages")
        #expect(sent.count == 1)
        #expect(sent.first?.json?["attachmentIds"]?.arrayValue?.compactMap(\.stringValue) == ["att-good", "att-bad"])
        #expect(sent.first?.json?["randomId"]?.stringValue == randomId)
        #expect(sent.first?.json?["content"]?.stringValue == "two files")
        #expect(store.pending.isEmpty)
        #expect(store.messages.map(\.id) == ["m1"])
    }

    @Test func aFirstReplyWaitsForItsFilesBeforeTheThreadIsMade() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET channels/c1/threads", .json(200, "{}"))
        core.server.on("POST channels/c1/threads", .json(201, #"{"threadChannelId":"t1","parentMessageId":"p1","created":true}"#))
        core.server.on("GET messages/channel/t1", .json(200, pageJSON([])))
        core.server.on("POST v2/messages") { request, _ in
            let randomId = request.json?["randomId"]?.stringValue ?? ""
            return .json(201, #"{"message":\#(messageJSON(id: "r1", seq: 1, channelId: "t1", senderId: "u-1", content: "two files", randomId: randomId))}"#)
        }
        serve(core, failing: "bad")
        let workspace = Workspace(serverId: "srv-1", currentUserId: "u-1", api: core.api, preferences: .inMemory(readOnly: false), realtime: FakeRealtime())
        let store = workspace.thread(for: ThreadRef(parentChannelId: "c1", parentMessageId: "p1", title: "general", parent: makeMessage(messageJSON(id: "p1", seq: 1))))
        await store.start()
        let composer = draft(core, channelId: "c1")
        let files = composer.localAttachments()
        let randomId = store.enqueueReply(composer.text, hasAttachments: true, attachmentNames: files.map(\.filename), attachments: files) ?? ""
        await store.deliverReply(randomId, uploads: composer)
        #expect(core.server.count("POST channels/c1/threads") == 0)
        guard let row = store.pendingBeforeThread.first, case .failed = row.state else {
            Issue.record("expected a failed first reply")
            return
        }
        #expect(row.attachments.count == 2)
        serve(core, failing: nil)
        await store.retryBeforeThread(randomId)
        #expect(core.server.count("POST channels/c1/threads") == 1)
        #expect(store.pendingBeforeThread.isEmpty)
        #expect(store.replies?.messages.map(\.id) == ["r1"])
        #expect(core.server.requests("POST v2/messages").first?.json?["attachmentIds"]?.arrayValue?.compactMap(\.stringValue) == ["att-good", "att-bad"])
    }

    /// Failed before Send: the draft stays, and the send is refused with the notice.
    @Test func aDraftWithAFailedFileIsHeldBack() async {
        let core = TestCore(session: sampleSession())
        serve(core, failing: "bad")
        let composer = draft(core, channelId: "c1")
        #expect(!composer.hasFailedUploads)
        await composer.waitForUploads()
        #expect(composer.canSend)
        #expect(composer.hasFailedUploads)
        guard let bad = composer.attachments.first(where: { $0.filename == "bad.pdf" }) else { return }
        composer.remove(bad.id)
        #expect(!composer.hasFailedUploads)
    }
}
