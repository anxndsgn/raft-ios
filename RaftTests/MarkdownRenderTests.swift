import CoreText
import Observation
import SwiftUI
import Testing
import UIKit
@testable import Raft

/// Headings and tables: what is one, what stays text, what is read and copied.
@Suite struct MarkdownBlockTests {
    typealias B = MessageBlock

    private func tables(_ content: String) -> [MessageTable] {
        var found: [MessageTable] = []
        for case .table(let table) in MessageBlocks.parse(content) { found.append(table) }
        return found
    }

    // MARK: Headings

    @Test func headings() {
        #expect(MessageBlocks.parse("# One\nbody\n### Three ###\n###### Six") == [
            .heading(level: 1, text: "One"), .text("body"), .heading(level: 3, text: "Three"), .heading(level: 6, text: "Six"),
        ])
        #expect(MessageBlocks.parse("   ## Indented") == [.heading(level: 2, text: "Indented")])
        #expect(MessageBlocks.parse("# C#") == [.heading(level: 1, text: "C#")])
    }

    @Test func aHashThatIsNoHeadingStaysText() {
        for content in ["#general", "#12 is done", "#", "##", "## ##", "####### seven", "see # here", "- # item"] {
            #expect(MessageBlocks.parse(content) == [.text(content)], "\(content)")
        }
        #expect(MessageBlocks.parse("```\n# a comment\n| a | b |\n| - | - |\n```") == [.code("# a comment\n| a | b |\n| - | - |", info: "")])
    }

    @Test func gaps() {
        let heading = B.heading(level: 1, text: "T")
        #expect(MessageBlocks.gap(before: heading, after: nil) == 4)
        #expect(MessageBlocks.gap(before: heading, after: .text("a")) == 14)
        #expect(MessageBlocks.gap(before: .text("a"), after: heading) == 4)
        #expect(MessageBlocks.gap(before: .text("a"), after: nil) == 0)
        #expect(MessageBlocks.gap(before: .code("a", info: ""), after: .text("a")) == 8)
    }

    // MARK: Tables

    @Test func aTableBetweenTexts() {
        let blocks = MessageBlocks.parse("Intro\n| a | b | c |\n| :-- | :-: | --: |\n| 1 | 2 | 3 |\n\nafter")
        let table = MessageTable(header: ["a", "b", "c"], alignments: [.leading, .center, .trailing], rows: [["1", "2", "3"]])
        #expect(blocks == [.text("Intro"), .table(table), .text("after")])
    }

    @Test func cells() {
        // The outer pipes are optional; `\|` is a pipe; short rows are filled, long ones cut.
        let table = tables("a | b\n--- | ---\nx \\| y | **z**\n| only |\n| 1 | 2 | 3 |").first
        #expect(table?.header == ["a", "b"])
        #expect(table?.rows == [["x | y", "**z**"], ["only", ""], ["1", "2"]])
        #expect(MessageTable.cells("| a || b |") == ["a", "", "b"])
    }

    @Test func aHeaderAloneIsATable() {
        #expect(tables("| a | b |\n| - | - |").first?.rows.isEmpty == true)
    }

    @Test func malformedTablesStayText() {
        for content in [
            "| a | b |",
            "| a | b |\n| 1 | 2 |",
            "| a | b |\n| --- |",
            "| a | b |\n| --- | --- | --- |",
            "| a | b |\n| --- | -x- |",
            "| a | b |\n\n| --- | --- |",
            "a \\| b\n--- \\| ---",
        ] {
            #expect(MessageBlocks.parse(content) == [.text(content)], "\(content)")
        }
    }

    @Test func aTableEndsAtAnotherBlock() {
        let head = "| a | b |\n| - | - |\n| 1 | 2 |\n"
        #expect(MessageBlocks.parse(head + "done").last == .text("done"))
        #expect(MessageBlocks.parse(head + "# T | x").last == .heading(level: 1, text: "T | x"))
        #expect(MessageBlocks.parse(head + "```\nx | y\n```").last == .code("x | y", info: ""))
    }

    /// A message being written: whatever has come so far parses, its tables are whole, and the
    /// text before them stays.
    @Test func everyPrefixOfAStreamedMessageIsSafe() {
        let whole = "Intro\n\n## Items\n| a | `b` | c |\n| :-- | :-: | --: |\n| 1 | **2** | 3 |\n| x \\| y | | z |\n\n```swift\nlet a = 1 | 2\n```\nend"
        for end in whole.indices.dropFirst(7) {
            let blocks = MessageBlocks.parse(String(whole[..<end]))
            #expect(blocks.first.map { if case .text(let text) = $0 { text.hasPrefix("Intro") } else { false } } == true)
            for case .table(let table) in blocks {
                #expect(table.header.count == 3)
                #expect(table.alignments.count == 3)
                #expect(table.rows.allSatisfy { $0.count == 3 })
            }
        }
        #expect(tables(whole).first?.rows == [["1", "**2**", "3"], ["x | y", "", "z"]])
    }

    // MARK: As text

    @Test @MainActor func readAndCopiedWithoutMarkers() {
        let content = "## Plan\n| a | **b** |\n| - | - |\n| 1 | `2` |"
        #expect(PlainText.from(content) == "Plan\na\tb\n1\t2")
        #expect(PlainText.preview(content) == "Plan a b 1 2")
        #expect(MessageMarkup.hasBlocks(content))
        #expect(!MessageMarkup.hasBlocks("just #general and a | b"))
    }

    @Test @MainActor func taskRefsInCellsAndHeadings() {
        let lookup = TaskRefLookup(scopeChannelId: "c1", channelIdsByName: [:], store: nil)
        let refs = MessageTextBuilder.taskRefs(in: "# About #4\n| a | b |\n| - | - |\n| #7 | `#8` |", lookup: lookup)
        #expect(refs.map(\.number) == [4, 7])
    }

    @Test @MainActor func columnWidths() {
        // 64 to 200, both in proportion to the text; the padding is part of it.
        #expect(TableTextLayout.columnWidth(text: 10, unit: 1) == 64)
        #expect(TableTextLayout.columnWidth(text: 100, unit: 1) == 124)
        #expect(TableTextLayout.columnWidth(text: 900, unit: 1) == 200)
        #expect(TableTextLayout.columnWidth(text: 10, unit: 2) == 128)
        #expect(TableTextLayout.columnWidth(text: 900, unit: 2) == 400)
    }

    @Test @MainActor func aLongCellMakesItsRowTaller() {
        func cell(_ text: String) -> NSAttributedString {
            NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: 14)])
        }
        let long = String(repeating: "several words ", count: 20)
        let layout = TableTextLayout([[cell("a"), cell("b")], [cell("1"), cell(long)]], unit: 1)
        #expect(layout.columns == [0, 65, 266])
        #expect(layout.rows[1] == 37)
        #expect(layout.rows[2] - layout.rows[1] > 60)
        #expect(layout.size == CGSize(width: 266, height: layout.rows[2]))
    }
}

/// Code: its lines wrapped and not, and the setting.
@MainActor
@Suite struct CodeBlockTests {
    @Test func unwrappedCodeKeepsItsLines() {
        let code = "short\n" + String(repeating: "long ", count: 80) + "\n\n中文"
        let layout = CodeTextLayout(code: code, size: 15, wrapWidth: nil)
        #expect(layout.lines.count == 4)
        #expect(layout.width > 1000)
        #expect(layout.lines[2].line == nil)
        #expect(layout.blockHeight == CodeTextLayout.top + 4 * layout.pitch + CodeTextLayout.bottom)
    }

    @Test func wrappedCodeFitsEveryWidth() {
        let code = "func a() {\n        let value = something(long: 1, other: 2)\n\n" + String(repeating: "x", count: 200) + "\n}"
        for width in stride(from: CGFloat(60), through: 700, by: 40) {
            let layout = CodeTextLayout(code: code, size: 15, wrapWidth: width)
            #expect(layout.width <= width + 1, "\(width)")
            #expect(layout.lines.count >= 5)
        }
        // Wide enough: as it was written.
        #expect(CodeTextLayout(code: "a\nb", size: 15, wrapWidth: 700).lines.count == 2)
    }

    @Test func theIndentationStaysWithTheFirstWord() throws {
        // The first word does not fit after the eight spaces: it is broken, not moved down.
        let code = String(repeating: " ", count: 8) + String(repeating: "x", count: 60)
        let layout = CodeTextLayout(code: code, size: 15, wrapWidth: 200)
        let first = try #require(layout.lines.first?.line)
        #expect(CTLineGetStringRange(first).length > 8)
    }

    @Test func tabsGoToTheNextStop() {
        #expect(CodeTextLayout.expandingTabs("\ta") == "    a")
        #expect(CodeTextLayout.expandingTabs("ab\tc") == "ab  c")
    }

    @Test func wrappingIsRemembered() throws {
        let name = "CodeBlockTests.wrapping"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        let first = CodeWrapPreference(defaults: defaults)
        #expect(!first.wraps)
        first.set(true)
        #expect(first.wraps)
        #expect(CodeWrapPreference(defaults: defaults).wraps)
        first.set(false)
        #expect(!CodeWrapPreference(defaults: defaults).wraps)
    }

    @Test func whichDragsAreTheBlocks() {
        func takes(_ x: CGFloat, _ y: CGFloat, startX: CGFloat = 200, scrolls: Bool = true) -> Bool {
            SideScrollView.takesDrag(velocity: CGPoint(x: x, y: y), startX: startX, scrolls: scrolls)
        }
        #expect(takes(-300, 40))
        // Back to the start and past it: still the block's, not the page's swipe back.
        #expect(takes(300, 40))
        // Up and down: the list. From the edge, or nothing to scroll: the page.
        #expect(!takes(40, -300))
        #expect(!takes(300, 0, startX: 8))
        #expect(!takes(300, 0, scrolls: false))
    }

    // MARK: The list when wrapping changes

    @MainActor @Observable final class Wrapping {
        var on = false
    }

    /// Stands for a code block: 100pt, wrapped 260.
    private struct Block: View {
        let wrapping: Wrapping
        let marked: Bool

        var body: some View {
            Color.gray
                .overlay { if marked { Mark() } }
                .frame(height: wrapping.on ? 260 : 100)
        }
    }

    private struct Mark: UIViewRepresentable {
        static let tag = 7_606
        func makeUIView(context: Context) -> UIView {
            // Its own view each time: the list also draws a copy of the row to measure it.
            let view = UIView()
            view.tag = Self.tag
            return view
        }
        func updateUIView(_ view: UIView, context: Context) {}
    }

    @Test func theTappedBlockStaysWhereItIsWhenAllBlocksWrap() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }

        let wrapping = Wrapping()
        let container = LVKChatContainer()
        let controller = LVKChatController()
        container.controller = controller
        controller.container = container
        container.safeTop = 0
        container.opensAtTop = true
        container.render = { item in AnyView(Block(wrapping: wrapping, marked: item.id == "r6")) }
        container.frame = window.bounds
        root.view.addSubview(container)
        container.layoutIfNeeded()
        let items = (0..<20).map { LVKChatItem(id: "r\($0)", kind: .header("r\($0)")) }
        container.update(items: items, environment: EnvironmentValues(), styleKey: "test")
        container.layoutIfNeeded()
        container.list.setContentOffset(CGPoint(x: 0, y: 330), animated: false)
        container.list.layoutIfNeeded()

        for on in [true, false] {
            // On screen, with blocks above it that change height too.
            let mark = try #require(container.list.viewWithTag(Mark.tag))
            let before = mark.convert(mark.bounds.origin, to: container).y
            let settle = container.followCodeWrap(holding: mark)
            wrapping.on = on
            settle()
            let height = container.list.rectForRow(with: "r6").height
            #expect(abs(height - (on ? 260 : 100)) < 0.5)
            let after = mark.convert(mark.bounds.origin, to: container).y
            #expect(abs(after - before) < 1, "\(before) to \(after)")
        }
    }
}
