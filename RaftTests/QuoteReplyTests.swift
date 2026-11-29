import Foundation
import Testing
@testable import Raft

// The web's `packages/shared/src/quoteReply.test.ts`, case for case, plus the iOS display split.
@Suite struct QuoteReplyTests {
    @Test func parsesSingleTopQuoteAndInterleavedQuotes() {
        let content = [
            "> first quoted sentence",
            "> msg=54a733de",
            "",
            "Reply to point 1.",
            "",
            "> second quoted sentence",
            "> second line of quote",
            "> msg=91C2B8AA",
            "",
            "Reply to point 2.",
        ].joined(separator: "\n")
        #expect(QuoteReply.hasRef(content))
        #expect(QuoteReply.segments(content) == [
            .quote(.init(blockIndex: 0, excerpt: "first quoted sentence", refId: "54a733de", rawMarkdown: "> first quoted sentence\n> msg=54a733de")),
            .text("Reply to point 1."),
            .quote(.init(blockIndex: 1, excerpt: "second quoted sentence\nsecond line of quote", refId: "91c2b8aa", rawMarkdown: "> second quoted sentence\n> second line of quote\n> msg=91C2B8AA")),
            .text("Reply to point 2."),
        ])
    }

    @Test func ignoresPlainQuotesCrossChannelBareMsgAndFences() {
        let content = [
            "> legacy plain quote",
            "",
            "> #proj-frontend msg=f901c2d3",
            "",
            "> msg=54a733de",
            "",
            "```markdown",
            "> code example quote",
            "> msg=54a733de",
            "```",
            "",
            "~~~txt",
            "> tilde fence quote",
            "> msg=deadbeef",
            "~~~",
        ].joined(separator: "\n")
        #expect(QuoteReply.blocks(content).isEmpty)
    }

    @Test func serializesTheCanonicalFormat() {
        let serialized = QuoteReply.serialize(excerpt: "Line one\nLine two", targetMessageId: "54a733de-0001-4000-8000-000000000001", body: "Sounds good.")
        #expect(serialized == "> Line one\n> Line two\n> msg=54a733de\n\nSounds good.")
        let blocks = QuoteReply.blocks(serialized)
        #expect(blocks.count == 1)
        #expect(blocks.first?.excerpt == "Line one\nLine two")
        #expect(blocks.first?.refId == "54a733de")
    }

    @Test func serializesBlankLinesEmptyBodyAndUppercaseIds() {
        #expect(QuoteReply.serialize(excerpt: "  a  \n\n  b ", targetMessageId: " CF3B257B-AAAA-4000-8000-000000000001 ", body: "  ") == "> a\n>\n> b\n> msg=cf3b257b")
        #expect(QuoteReply.serialize(excerpt: "x\r\ny", targetMessageId: "cf3b257b", body: "ok") == "> x\n> y\n> msg=cf3b257b\n\nok")
    }

    @Test func roundTripsEveryShape() {
        let cases: [(String, String)] = [
            ("one line", "hello"),
            ("two\nlines", ""),
            ("with **bold** and @wenyi", "reply with\nseveral lines"),
            ("a\n\nb", "```\ncode\n```"),
        ]
        for (excerpt, body) in cases {
            let content = QuoteReply.serialize(excerpt: excerpt, targetMessageId: "6417aaaa-0000-4000-8000-000000000000", body: body)
            let segments = QuoteReply.segments(content)
            guard case .quote(let block) = segments.first else {
                Issue.record("no quote for \(excerpt)")
                continue
            }
            #expect(block.excerpt == excerpt)
            #expect(block.refId == "6417aaaa")
            #expect(QuoteReply.replyText(content) == body)
        }
    }

    @Test func trailingBareMarkerFullUUIDAndCase() {
        let content = "> quoted\n> msg=54A733DE-0001-4000-8000-000000000001\n>\n\nbody"
        let blocks = QuoteReply.blocks(content)
        #expect(blocks.count == 1)
        #expect(blocks.first?.refId == "54a733de-0001-4000-8000-000000000001")
        #expect(blocks.first?.excerpt == "quoted")
        #expect(QuoteReply.replyText(content) == "body")
        // Like the web's `includes("msg=")` pre-check, an upper-case key is plain text.
        #expect(QuoteReply.blocks("> quoted\n> MSG=54a733de\n\nbody").isEmpty)
    }

    @Test func needsAnExcerptLine() {
        #expect(QuoteReply.blocks("> msg=54a733de\n\nbody").isEmpty)
        #expect(QuoteReply.blocks(">\n> msg=54a733de").isEmpty)
        #expect(!QuoteReply.hasRef("msg=54a733de"))
        #expect(!QuoteReply.hasRef("> see msg=54a733de here"))
    }

    @Test func xinsMessage() {
        // The shape Rafto showed raw (">", "msg=cf3b257b").
        let content = "> 我觉得引用的样式可以再轻一点\n> msg=cf3b257b\n\n同意，竖条就够了"
        let segments = QuoteDisplay.segments(content)
        #expect(segments.count == 2)
        guard case .quote(let block) = segments.first else { Issue.record("no quote"); return }
        #expect(block.excerpt == "我觉得引用的样式可以再轻一点")
        #expect(segments.last == .text("同意，竖条就够了"))
    }

    @Test func wholeMessageExcerpt() {
        let long = String(repeating: "a", count: 140) + "\nsecond line"
        let result = QuoteReply.wholeMessageExcerpt(long)
        #expect(result.truncated)
        #expect(result.excerpt == String(repeating: "a", count: 120) + "…")

        let reply = "> ancestor quote\n> msg=11111111\n\nMy own answer here."
        #expect(QuoteReply.stripLeading(reply) == "My own answer here.")
        #expect(QuoteReply.wholeMessageExcerpt(reply).excerpt == "My own answer here.")
        #expect(QuoteReply.wholeMessageExcerpt("first\nsecond").excerpt == "first…")
        #expect(QuoteReply.wholeMessageExcerpt("  one   line  ").excerpt == "one line")
    }

    @Test func composerQuoteSendArtifacts() {
        let quote = ComposerQuote(messageId: "54a733de-0001-4000-8000-000000000001", authorName: "wenyi", authorType: "user", excerpt: "the plan", isPartial: true, createdAt: "2026-11-27T19:00:00.000Z")
        let artifacts = quote.sendArtifacts(body: "Yes")
        #expect(artifacts.content == "> the plan\n> msg=54a733de\n\nYes")
        #expect(artifacts.resolved["0"]?.shortId == "54a733de")
        #expect(artifacts.resolved["0"]?.isPartial == true)
        #expect(artifacts.resolved["0"]?.author.name == "wenyi")
    }

    @Test func plainQuotesSplitOutsideFences() {
        let content = "before\n> plain one\n>> nested\n\nafter\n```\n> in code\n```"
        let segments = QuoteDisplay.segments(content)
        #expect(segments.count == 3)
        #expect(segments[0] == .text("before"))
        #expect(segments[1] == .plain([.init(depth: 1, text: "plain one"), .init(depth: 2, text: "nested")]))
        guard case .text(let rest) = segments[2] else { Issue.record("no text"); return }
        #expect(rest.contains("> in code"))
        #expect(QuoteDisplay.segments("no quotes here") == [.text("no quotes here")])
    }

    @Test func previewsAndCopy() {
        let content = "> quoted words\n> msg=54a733de\n\nMy **answer**"
        #expect(PlainText.preview(content) == "↩\u{FE0E} My answer")
        #expect(PlainText.preview("> quoted words\n> msg=54a733de") == "↩\u{FE0E} Quoted message")
        #expect(QuoteReply.replyText(content) == "My **answer**")
    }

    @Test func shortLinks() {
        #expect(QuoteDisplay.shortLink("https://raft.build/blog/2026/constructed-initial-context/") == "raft.build/…/constructed-initial-context/")
        #expect(QuoteDisplay.shortLink("https://raft.build/a") == "raft.build/a")
    }

    @Test func decodesResolvedQuotes() throws {
        let json = #"{"id":"m1","senderType":"user","senderId":"u1","content":"> hi\n> msg=54a733de","resolvedQuotes":{"0":{"messageId":"54a733de-0001-4000-8000-000000000001","shortId":"54a733de","author":{"name":"wenyi","type":"user"},"createdAt":"2026-11-27T19:00:00.000Z","isPartial":false}}}"#
        let message = try RaftJSON.decode(Message.self, from: Data(json.utf8))
        #expect(message.resolvedQuotes?["0"]?.author.name == "wenyi")
        #expect(message.resolvedQuotes?["0"]?.createdDate != nil)
        let plain = try RaftJSON.decode(Message.self, from: Data(#"{"id":"m2","senderType":"user","senderId":"u1","content":"x"}"#.utf8))
        #expect(plain.resolvedQuotes == nil)
    }
}

@Suite struct QuoteJumpTests {
    @Test func passageNeedleIsTheFirstNonBlankLine() {
        #expect(QuotePassage.needle("\n  second line here \nthird") == "second line here")
        #expect(QuotePassage.needle(" \n ") == nil)
    }

    @MainActor @Test func passageHighlightsWhereFoundOnly() {
        let text = NSAttributedString(string: "Line 1 of the intro. Line 2")
        let hit = LitextBodyLabel.highlighting(text, passage: "of the")
        #expect(hit?.attribute(.backgroundColor, at: 7, effectiveRange: nil) != nil)
        #expect(hit?.attribute(.backgroundColor, at: 0, effectiveRange: nil) == nil)
        #expect(LitextBodyLabel.highlighting(text, passage: "missing") == nil)
    }

    @Test func backToReplyGoesAfterMoreThanAScreen() {
        #expect(!QuoteReturn.movedAScreen(from: 1000, to: 1500, screen: 600))
        #expect(QuoteReturn.movedAScreen(from: 1000, to: 1601, screen: 600))
        #expect(QuoteReturn.movedAScreen(from: 1000, to: 399, screen: 600))
        #expect(!QuoteReturn.movedAScreen(from: 0, to: 10, screen: 0))
    }
}

@MainActor
struct QuotePassageFirstMatchTests {
    @Test func onlyTheFirstTextBlockHoldingTheNeedle() {
        // Build 14 (Colo 6480 ④): "the" before and after a code block — highlighted once.
        let blocks = MessageMarkup.blocks("Line 2 of the intro.\n```\nlet a = 1\n```\nAfter the code, line 1.")
        let index = LitextMessageText.passageBlock(blocks, needle: "the")
        #expect(index == 0)
        #expect(LitextMessageText.passageBlock(blocks, needle: "After the code") == blocks.lastIndex { if case .text = $0 { return true }; return false })
        #expect(LitextMessageText.passageBlock(blocks, needle: "nowhere") == nil)
    }
}
