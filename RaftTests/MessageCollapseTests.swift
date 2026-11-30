import CoreGraphics
import Testing
import UIKit
@testable import Raft

/// Collapse long messages (§23.2 / §23.4 / §23.7): lines, trigger, cut, opened set.
@MainActor
struct MessageCollapseTests {
    private let L: CGFloat = 25

    private func text(lines: Int) -> [MessageCollapse.Block] {
        [.init(kind: .text, y: 0, height: CGFloat(lines) * L)]
    }

    @Test func shownLinesFollowTheWindow() {
        // 18 Pro at the default size: 10; AX1 (L 38): 9; landscape (402): 6; huge text: 4.
        #expect(MessageCollapse.visibleLines(windowHeight: 874, lineHeight: 25) == 10)
        #expect(MessageCollapse.visibleLines(windowHeight: 874, lineHeight: 38) == 9)
        #expect(MessageCollapse.visibleLines(windowHeight: 402, lineHeight: 25) == 6)
        #expect(MessageCollapse.visibleLines(windowHeight: 874, lineHeight: 120) == 4)
        #expect(MessageCollapse.visibleLines(windowHeight: 2000, lineHeight: 20) == 10)
    }

    @Test func foldsOnlyPastThirteenLines() {
        #expect(MessageCollapse.threshold(lines: 10, lineHeight: L) == 325)
        #expect(!MessageCollapse.exceeds(height: 13 * L, lines: 10, lineHeight: L))
        #expect(MessageCollapse.exceeds(height: 14 * L, lines: 10, lineHeight: L))
        #expect(MessageCollapse.cut(blocks: text(lines: 13), fullHeight: 13 * L, lines: 10, lineHeight: L) == nil)
        #expect(MessageCollapse.cut(blocks: text(lines: 12), fullHeight: 12 * L, lines: 10, lineHeight: L) == nil)
        #expect(MessageCollapse.cut(blocks: text(lines: 14), fullHeight: 14 * L, lines: 10, lineHeight: L) == 250)
        #expect(MessageCollapse.cut(blocks: text(lines: 40), fullHeight: 40 * L, lines: 10, lineHeight: L) == 250)
    }

    @Test func countsLines() {
        #expect(MessageCollapse.lineCount(height: 325, lineHeight: L) == 13)
        #expect(MessageCollapse.lineCount(height: 349, lineHeight: L) == 14)
        #expect(MessageCollapse.lineCount(height: 10, lineHeight: 0) == 0)
    }

    @Test func codeBlockCutThroughWhenThreeLinesShow() {
        // Text 0–150, code from 158: 92pt of it above the cut at 250 (≥ 88): cut there.
        let blocks: [MessageCollapse.Block] = [
            .init(kind: .text, y: 0, height: 150),
            .init(kind: .code(minVisible: 88), y: 158, height: 400),
        ]
        #expect(MessageCollapse.cut(blocks: blocks, fullHeight: 558, lines: 10, lineHeight: L) == 250)
    }

    @Test func codeBlockHiddenWholeWhenTooLittleShows() {
        // Code from 200: 50pt above the cut (< 88): the cut moves over it (to 192).
        let blocks: [MessageCollapse.Block] = [
            .init(kind: .text, y: 0, height: 192),
            .init(kind: .code(minVisible: 88), y: 200, height: 400),
        ]
        #expect(MessageCollapse.cut(blocks: blocks, fullHeight: 600, lines: 10, lineHeight: L) == 192)
    }

    @Test func solidBlockNeverCut() {
        let blocks: [MessageCollapse.Block] = [
            .init(kind: .text, y: 0, height: 142),
            .init(kind: .solid, y: 150, height: 300),
            .init(kind: .text, y: 458, height: 200),
        ]
        #expect(MessageCollapse.cut(blocks: blocks, fullHeight: 658, lines: 10, lineHeight: L) == 142)
    }

    @Test func solidBlockAtTheStartShowsWhole() {
        // A diagram card first, then 15 lines: the card shows whole, cut under it.
        let blocks: [MessageCollapse.Block] = [
            .init(kind: .solid, y: 0, height: 400),
            .init(kind: .text, y: 408, height: 15 * L),
        ]
        #expect(MessageCollapse.cut(blocks: blocks, fullHeight: 408 + 15 * L, lines: 10, lineHeight: L) == 408)
        // A card and one line of text: not folded.
        let short: [MessageCollapse.Block] = [
            .init(kind: .solid, y: 0, height: 400),
            .init(kind: .text, y: 408, height: L),
        ]
        #expect(MessageCollapse.cut(blocks: short, fullHeight: 408 + L, lines: 10, lineHeight: L) == nil)
    }

    @Test func oneLineAndADiagramCardDoesNotFold() {
        // Build 14 (Colo 6480 ⑤): "[Pluso test b13] Mermaid" — a line, then a card: the cut
        // would land in the card, moved up it leaves one line, so the card shows whole and
        // nothing is left to hide.
        let blocks: [MessageCollapse.Block] = [
            .init(kind: .text, y: 0, height: L),
            .init(kind: .solid, y: L + 8, height: 400),
        ]
        #expect(MessageCollapse.cut(blocks: blocks, fullHeight: L + 408, lines: 10, lineHeight: L) == nil)
        // Two more lines after the card: still under 3, not folded.
        let two: [MessageCollapse.Block] = blocks + [.init(kind: .text, y: L + 416, height: 2 * L)]
        #expect(MessageCollapse.cut(blocks: two, fullHeight: 3 * L + 416, lines: 10, lineHeight: L) == nil)
    }

    @Test func cutNeverLandsInsideACard() {
        // "Mermaid wide + unsupported": text, a tall card, more text and cards. Every cut is
        // outside every solid block, and no fade lies on a card's edge.
        let blocks: [MessageCollapse.Block] = [
            .init(kind: .text, y: 0, height: 2 * L),
            .init(kind: .solid, y: 2 * L + 8, height: 522),
            .init(kind: .text, y: 2 * L + 538, height: L),
            .init(kind: .solid, y: 3 * L + 546, height: 216),
            .init(kind: .text, y: 3 * L + 770, height: 6 * L),
        ]
        let full = 9 * L + 770
        let cut = MessageCollapse.cut(blocks: blocks, fullHeight: full, lines: 10, lineHeight: L)
        #expect(cut == 2 * L + 538)
        for block in blocks where block.kind == .solid {
            #expect(!(block.y < cut! - 0.5 && block.maxY > cut! + 0.5))
        }
        #expect(!MessageCollapse.fades(blocks: blocks, cut: cut!))
        // A cut in plain text keeps its fade.
        let text: [MessageCollapse.Block] = [.init(kind: .text, y: 0, height: 20 * L)]
        #expect(MessageCollapse.fades(blocks: text, cut: 10 * L))
    }

    @Test func cutInAParagraphBreakMovesUpToText() {
        // Lines of 25 down to 225, a paragraph break, then lines from 260: the cut at 250 sits in
        // the break and goes up to the last line's bottom (225).
        var lines = (0..<9).map { CGFloat($0) * L...CGFloat($0 + 1) * L }
        lines += (0..<10).map { 260 + CGFloat($0) * L...260 + CGFloat($0 + 1) * L }
        let block = MessageCollapse.Block(kind: .text, y: 0, height: 510, lines: lines)
        #expect(MessageCollapse.cut(blocks: [block], fullHeight: 510, lines: 10, lineHeight: L) == 225)
    }

    @Test func blankLinesAreNotText() {
        let text = NSAttributedString(string: "one\n\ntwo", attributes: [.font: UIFont.systemFont(ofSize: 17)])
        #expect(MessageCollapse.lineRanges(text, width: 300).count == 2)
    }

    @Test func cutThroughALineStays() {
        let lines = (0..<20).map { CGFloat($0) * 24...CGFloat($0) * 24 + 20 }
        let block = MessageCollapse.Block(kind: .text, y: 0, height: 480, lines: lines)
        // 250 falls in line 10 (240–260): kept.
        #expect(MessageCollapse.cut(blocks: [block], fullHeight: 480, lines: 10, lineHeight: L) == 250)
    }

    @Test func openedSetKeepsTheNewest500() {
        let store = MessageCollapseStore()
        store.expand("a")
        #expect(store.isExpanded("a"))
        store.collapse("a")
        #expect(!store.isExpanded("a"))
        for i in 0..<(MessageCollapseStore.limit + 1) { store.expand("m\(i)") }
        #expect(!store.isExpanded("m0"))
        #expect(store.isExpanded("m1"))
        #expect(store.expanded.count == MessageCollapseStore.limit)
        // Opened again: the newest, kept over the next.
        store.expand("m1")
        store.expand("x")
        #expect(store.isExpanded("m1"))
        #expect(!store.isExpanded("m2"))
    }

    // MARK: Plan cache (build 15)

    private func prose(_ lines: Int) -> NSAttributedString {
        let text = (0..<lines).map { "Line \($0) of a long message" }.joined(separator: "\n")
        return NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: 17)])
    }

    @Test func lineRangesAreLaidOutOncePerKey() {
        MessageCollapse.clearLinesCache()
        let text = prose(20)
        let key = MessageCollapse.LinesKey(id: "plan-a", text: text.string, width: 300, fontSize: 17)
        let before = MessageCollapse.lineLayouts
        let first = MessageCollapse.cachedLineRanges(key) { text }
        let second = MessageCollapse.cachedLineRanges(key) { Issue.record("laid out again"); return text }
        #expect(MessageCollapse.lineLayouts == before + 1)
        #expect(first == second)
        #expect(first == MessageCollapse.lineRanges(text, width: 300))
    }

    @Test func lineRangesCacheKeysOnWidthSizeTextAndMessage() {
        MessageCollapse.clearLinesCache()
        let text = prose(20)
        let key = MessageCollapse.LinesKey(id: "plan-b", text: text.string, width: 300, fontSize: 17)
        _ = MessageCollapse.cachedLineRanges(key) { text }
        let before = MessageCollapse.lineLayouts
        var other = key; other.width = 200
        _ = MessageCollapse.cachedLineRanges(other) { text }
        other = key; other.fontSize = 20
        _ = MessageCollapse.cachedLineRanges(other) { text }
        other = key; other.id = "plan-c"
        _ = MessageCollapse.cachedLineRanges(other) { text }
        other = key; other.text = "edited"
        _ = MessageCollapse.cachedLineRanges(other) { NSAttributedString(string: "edited") }
        #expect(MessageCollapse.lineLayouts == before + 4)
    }

    @Test func linesAskedOnlyForTheBlockTheCutLandsIn() {
        // Text, text, text: the cut at 250 lands in the second block only.
        let blocks: [MessageCollapse.Block] = [
            .init(kind: .text, y: 0, height: 4 * L),
            .init(kind: .text, y: 4 * L + 8, height: 10 * L),
            .init(kind: .text, y: 14 * L + 16, height: 10 * L),
        ]
        var asked: [Int] = []
        let cut = MessageCollapse.cut(blocks: blocks, fullHeight: 24 * L + 16, lines: 10, lineHeight: L) { index in
            asked.append(index)
            return []
        }
        #expect(asked == [1])
        #expect(cut == MessageCollapse.cut(blocks: blocks, fullHeight: 24 * L + 16, lines: 10, lineHeight: L))
    }

    @Test func lazyLinesGiveTheSameCut() {
        // The same paragraph break as `cutInAParagraphBreakMovesUpToText`, lines given lazily.
        var lines = (0..<9).map { CGFloat($0) * L...CGFloat($0 + 1) * L }
        lines += (0..<10).map { 260 + CGFloat($0) * L...260 + CGFloat($0 + 1) * L }
        let block = MessageCollapse.Block(kind: .text, y: 0, height: 510)
        #expect(MessageCollapse.cut(blocks: [block], fullHeight: 510, lines: 10, lineHeight: L) { _ in lines } == 225)
    }

    @Test func shortMessagesAskForNoLines() {
        let blocks = text(lines: 12)
        let cut = MessageCollapse.cut(blocks: blocks, fullHeight: 12 * L, lines: 10, lineHeight: L) { _ in
            Issue.record("lines asked for a body that does not fold")
            return []
        }
        #expect(cut == nil)
    }

    @Test func foldableIsPostedOnChangeOnly() {
        let store = MessageCollapseStore()
        #expect(store.measuredFoldable("f") == nil)
        #expect(store.recordMeasured("f", true))
        #expect(store.measuredFoldable("f") == true)
        store.setFoldable("f", true)
        #expect(store.isFoldable("f"))
        #expect(!store.recordMeasured("f", true))
        #expect(store.recordMeasured("f", false))
        store.setFoldable("f", false)
        #expect(!store.isFoldable("f"))
        #expect(!store.isFoldable("g"))
    }

    @Test func recordMeasuredIsSafeOffMainThread() async {
        let store = MessageCollapseStore()
        let changed = await Task.detached(priority: .userInitiated) {
            store.recordMeasured("off-main", true)
        }.value
        #expect(changed)
        #expect(store.measuredFoldable("off-main") == true)
        store.setFoldable("off-main", true)
        let unchanged = await Task.detached(priority: .userInitiated) {
            store.recordMeasured("off-main", true)
        }.value
        #expect(!unchanged)
    }

    @Test func messageRowEqualityIsSafeOffMainThread() async {
        let core = TestCore(session: sampleSession())
        let directory = DirectoryStore(api: core.api, serverId: "srv-1")
        let attachments = AttachmentStore(api: core.api)
        let context = ChatContext(currentUserId: "u-1", channelNames: [], directory: directory, attachments: attachments)
        let row = MessageRowModel(id: "m-1", persona: .human(id: "u-1", name: "Me"), isMine: true, date: nil, text: "hello", mentions: [])
        let lhs = MessageRowView(row: row, context: context)
        let rhs = MessageRowView(row: row, context: context)
        let equal = await Task.detached(priority: .userInitiated) {
            lhs == rhs
        }.value
        #expect(equal)
    }

    @Test func collapseLayoutBoxAndLineRangesAreSafeOffMainThread() async {
        let box = CollapseLayoutBox()
        let text = String(repeating: "Hello world off main thread. ", count: 20)
        let attributed = NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: 17)])
        let compute = CollapseTextLines(id: "off-main-lines-\(UUID().uuidString)", text: text, fontSize: 17, attributed: attributed).compute
        let (fadeBottom, linesCount) = await Task.detached(priority: .userInitiated) {
            box.fadeBottom = 240
            let lines = compute(260)
            return (box.fadeBottom, lines.count)
        }.value
        #expect(fadeBottom == 240)
        #expect(linesCount > 1)
    }
}
