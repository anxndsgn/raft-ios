import CoreText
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

    @Test func excludesNonTaskKeywordsBeforeBareNumbers() {
        typealias S = MessageTextBuilder.Segment
        // Space-separated and tight forms (case-insensitive) stay plain text.
        for sample in [
            "PR #49", "pr #49", "Pr #49", "PR   #49", "PR#3",
            "pull #12", "PULL #12", "Pull #12",
            "MR #7", "mr #7",
            "issue #3", "Issue #3", "ISSUE #3",
            "PRs #12", "prs #12", "pull request #12", "Pull Request #12", "pull requests #12", "pull  requests #12",
            "MRs #7", "issues #3", "pulls #12",
            "PRs #57, #58", "PRs #57 and #58", "pull requests #9, #57, and #58", "PRs #57 & #58", "PR#9, #10",
            "看下PR #49", "这个issue #37", "(PR #49)", "fix: pull #12",
        ] {
            #expect(MessageTextBuilder.taskRefs(in: sample, lookup: lookup).isEmpty, "Expected excluded: \(sample)")
        }
        // Inline Markdown run boundaries around the keyword or number.
        for sample in ["**PRs** #49", "**pull request** #49", "pull **request** #49", "**PR** #49", "PR **#49**", "**PR #49**", "**PR**#3", "**issue** #12"] {
            #expect(MessageTextBuilder.taskRefs(in: sample, lookup: lookup).isEmpty, "Expected excluded: \(sample)")
        }
        // Explicit #channel:#12 and channel chips after keywords are unaffected.
        #expect(MessageTextBuilder.taskRefs(in: "PR #ship-mobile:#12 and issue #Ship-Mobile:#3", lookup: lookup) == [
            TaskRefTarget(channelId: "c9", number: 12, label: "#ship-mobile:#12"),
            TaskRefTarget(channelId: "c9", number: 3, label: "#Ship-Mobile:#3"),
        ])
        #expect(MessageTextBuilder.segments("PR #general") == [S.text("PR "), .sigil("#", "general")])
        // Non-matching words, compound identifiers, newlines, and punctuation before # still resolve.
        for sample in ["task #37", "reissue #37", "myPR #37", "pr_1 #37", "PR\n#37", "PR: #37", "#37", "request #37", "requests #37", "pull the request #37", "PR task #37", "PRs\n#37"] {
            #expect(MessageTextBuilder.taskRefs(in: sample, lookup: lookup) == [
                TaskRefTarget(channelId: "c1", number: 37, label: "#37"),
            ], "Expected task ref: \(sample)")
        }
        // A list ends at the first word that is not part of it.
        #expect(MessageTextBuilder.taskRefs(in: "PR #57 fixes #37", lookup: lookup) == [
            TaskRefTarget(channelId: "c1", number: 37, label: "#37"),
        ])
        // Mixed sentence with collision: PR #37 ignored, task #37 and #ship-mobile:#12 kept.
        #expect(MessageTextBuilder.taskRefs(in: "看下 task #37，另外 PR #49、PR #37 和 #ship-mobile:#12", lookup: lookup) == [
            TaskRefTarget(channelId: "c1", number: 37, label: "#37"),
            TaskRefTarget(channelId: "c9", number: 12, label: "#ship-mobile:#12"),
        ])
    }

    @Test func recognizesRefsAfterCJKPunctuation() {
        #expect(MessageTextBuilder.taskRefs(
            in: "引用块验证：task #1、PR #1、#99999、#ship-mobile:#37",
            lookup: lookup
        ) == [
            TaskRefTarget(channelId: "c1", number: 1, label: "#1"),
            TaskRefTarget(channelId: "c1", number: 99999, label: "#99999"),
            TaskRefTarget(channelId: "c9", number: 37, label: "#ship-mobile:#37"),
        ])
        for sample in ["任务：#12", "做完了，#12", "列表、#12", "（#12）", "【#12】", "【前端】#12", "PR、#12", "PR，#12", "PR：#12"] {
            #expect(MessageTextBuilder.taskRefs(in: sample, lookup: lookup) == [
                TaskRefTarget(channelId: "c1", number: 12, label: "#12"),
            ], "Expected bare ref after CJK punctuation: \(sample)")
        }
        for sample in ["、#ship-mobile:#37", "，#ship-mobile:#37", "（#ship-mobile:#37）", "：#ship-mobile:#37", "【#ship-mobile:#37】"] {
            #expect(MessageTextBuilder.taskRefs(in: sample, lookup: lookup) == [
                TaskRefTarget(channelId: "c9", number: 37, label: "#ship-mobile:#37"),
            ], "Expected qualified ref after CJK punctuation: \(sample)")
        }
        for sample in ["（PR #12）", "、PR #12", "，issue #12", "：pull #12", "foo:#12", "PR#12"] {
            #expect(MessageTextBuilder.taskRefs(in: sample, lookup: lookup).isEmpty, "Expected excluded or non-boundary: \(sample)")
        }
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
        #expect(lookup.bareTarget(word: "12") == TaskRefTarget(channelId: "c1", number: 12, label: "#12"))
        #expect(lookup.bareTarget(word: "99") == nil)
        #expect(lookup.bareTarget(word: "07") == nil)
    }

    @Test func litextRendersLoadingExistingMissingAndExcludedConsistently() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        core.server.on("GET tasks/channel/c1/number/37", .json(200, #"{"task":\#(taskJSON(id: "t37", number: 37, status: "done"))}"#))
        core.server.on("GET tasks/channel/c1/number/99", .json(404, #"{"error":"Task not found","code":"task_not_found"}"#))
        core.server.on("GET tasks/channel/c9/number/88", .json(404, #"{"error":"Task not found","code":"task_not_found"}"#))
        let lookup = TaskRefLookup(scopeChannelId: "c1", channelIdsByName: ["ship-mobile": "c9"], store: store)

        func tokenRange(in attributed: NSAttributedString, substring: String) -> NSRange {
            let full = attributed.string as NSString
            let unbreakable = ArtifactLinkChip.unbreakable(substring)
            let chipRange = full.range(of: unbreakable)
            return chipRange.location != NSNotFound ? chipRange : full.range(of: substring)
        }
        func hasChip(_ attributed: NSAttributedString, substring: String) -> Bool {
            let range = tokenRange(in: attributed, substring: substring)
            guard range.location != NSNotFound else { return false }
            return attributed.attribute(.raftChip, at: range.location, effectiveRange: nil) != nil
        }
        func hasLink(_ attributed: NSAttributedString, substring: String) -> Bool {
            let range = tokenRange(in: attributed, substring: substring)
            guard range.location != NSNotFound else { return false }
            return attributed.attribute(.link, at: range.location, effectiveRange: nil) != nil
        }
        func render(_ content: String, refs: TaskRefLookup? = lookup) -> NSAttributedString {
            LitextMarkup.attributed(content, mentions: [], currentUserId: nil, channelNames: ["ship-mobile"], taskRefs: refs, size: 17, leading: 5, dark: false)
        }

        // Loading: gray placeholder chip while unresolved.
        let loading = render("check #37 and #99 and #ship-mobile:#88")
        #expect(hasChip(loading, substring: "#37"))
        #expect(hasChip(loading, substring: "#99"))
        #expect(hasChip(loading, substring: "#ship-mobile:#88"))

        // Resolve #37 (exists) and #99 / #ship-mobile:#88 (404).
        _ = await store.task(channelId: "c1", number: 37)
        _ = await store.task(channelId: "c1", number: 99)
        _ = await store.task(channelId: "c9", number: 88)

        let resolved = render("task #37, missing #99, missing #ship-mobile:#88, unknown #nowhere:#4, invalid #07")
        #expect(hasChip(resolved, substring: "#37"))
        #expect(hasLink(resolved, substring: "#37"))
        #expect(!hasChip(resolved, substring: "#99"))
        #expect(!hasLink(resolved, substring: "#99"))
        #expect(!hasChip(resolved, substring: "#ship-mobile:#88"))
        #expect(!hasLink(resolved, substring: "#ship-mobile:#88"))
        #expect(!hasChip(resolved, substring: "#nowhere:#4"))
        #expect(!hasLink(resolved, substring: "#nowhere:#4"))
        #expect(!hasChip(resolved, substring: "#07"))
        #expect(!hasLink(resolved, substring: "#07"))

        // Collision: PR #37 stays plain text even though task #37 exists; task #37 stays a chip.
        let collision = render("PR #37 vs task #37")
        let full = collision.string as NSString
        let prHash = full.range(of: "#37")
        let taskHash = full.range(of: ArtifactLinkChip.unbreakable("#37"), range: NSRange(location: prHash.upperBound, length: full.length - prHash.upperBound))
        #expect(prHash.location != NSNotFound)
        #expect(taskHash.location != NSNotFound)
        #expect(collision.attribute(.raftChip, at: prHash.location, effectiveRange: nil) == nil)
        #expect(collision.attribute(.link, at: prHash.location, effectiveRange: nil) == nil)
        #expect(collision.attribute(.raftChip, at: taskHash.location, effectiveRange: nil) != nil)
        #expect(collision.attribute(.link, at: taskHash.location, effectiveRange: nil) != nil)

        // No taskRefs lookup: bare numbers stay plain text (no fallback gray ref chip).
        let noLookup = render("see #37 and #ship-mobile:#12", refs: nil)
        #expect(!hasChip(noLookup, substring: "#37"))
        #expect(!hasChip(noLookup, substring: "#ship-mobile:#12"))

        // Deleted task reverts to plain text; newly created task upgrades back to a chip.
        store.apply(deleted: "t37")
        let afterDelete = render("task #37")
        #expect(!hasChip(afterDelete, substring: "#37"))
        #expect(!hasLink(afterDelete, substring: "#37"))

        store.upsert(makeTask(taskJSON(id: "t99", number: 99, status: "todo")))
        let afterCreate = render("task #99")
        #expect(hasChip(afterCreate, substring: "#99"))
        #expect(hasLink(afterCreate, substring: "#99"))
    }

    @Test func chipsWrapWholeAndSelectionStripsJoiners() async {
        let core = TestCore(session: sampleSession())
        let store = await makeTaskStore(core)
        let lookup = TaskRefLookup(scopeChannelId: "c1", channelIdsByName: ["bookmark-gallery": "c9"], store: store)
        let rendered = LitextMarkup.attributed(
            "引用块：#bookmark-gallery:#37 和 #bookmark-gallery",
            mentions: [],
            currentUserId: nil,
            channelNames: ["bookmark-gallery"],
            taskRefs: lookup,
            size: 17,
            leading: 5,
            dark: false
        )

        // CoreText layout at a width where "引用块：#bookmark-" would fit on line 1,
        // verifying the hyphenated chip wraps as a single intact unit onto line 2.
        let framesetter = CTFramesetterCreateWithAttributedString(rendered)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: 220, height: 400), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        let lines = (CTFrameGetLines(frame) as? [CTLine]) ?? []
        let lineTexts = lines.map { line -> String in
            let range = CTLineGetStringRange(line)
            return (rendered.string as NSString).substring(with: NSRange(location: range.location, length: range.length))
                .replacingOccurrences(of: "\u{2060}", with: "")
                .replacingOccurrences(of: "\u{202F}", with: "")
        }
        #expect(lineTexts.contains { $0.contains("#bookmark-gallery:#37") }, "Task chip split across lines: \(lineTexts)")
        #expect(lineTexts.contains { $0.contains("#bookmark-gallery") && !$0.hasSuffix("#bookmark-") }, "Channel chip split across lines: \(lineTexts)")

        // Selection strips thin spaces and word joiners cleanly.
        let selected = LitextBodyLabel.Coordinator.selectedText(rendered, NSRange(location: 0, length: rendered.length))
        #expect(selected == "引用块：#bookmark-gallery:#37 和 #bookmark-gallery")
    }
}
