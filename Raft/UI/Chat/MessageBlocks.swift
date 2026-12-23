import CoreGraphics
import Foundation

/// A message body split into prose, headings, tables and code blocks. Message text is otherwise parsed inline only
/// (`MessageMarkup.runs`), so the block syntax is found here first:
///
/// - fenced code: a line of 3+ backticks or tildes, indented 0–3 spaces, with an optional info
///   string (no backticks in a backtick fence's info), up to a closing fence of the same
///   character at least as long with nothing after it but spaces; unclosed, it runs to the end.
///   A fence may interrupt a paragraph (`**读**` then ```` ``` ```` on the next line). Content
///   lines lose up to the opening fence's indentation.
/// - fences inside list items: indented up to the item's content column + 3, or on the item's
///   marker line (`- ```bash`).
/// - indented code: 4+ spaces (a tab counts 4) after a blank line or at the start, outside a list
///   (inside one, the indentation is the item's continuation); blank lines inside it are kept,
///   trailing ones are not.
/// - headings: 1-6 `#`, a space, the text, on a line of its own indented 0-3 spaces.
/// - GFM tables (`MessageTable.parse`); malformed ones stay text.
///
/// Everything else stays as text, exactly as written (the inline parse trims each text block).
enum MessageBlock: Equatable, Sendable {
    case text(String)
    /// The code exactly as written, without the fences and the final line break; `info` is the
    /// fence's info string ("bash", "" for none or indented code).
    case code(String, info: String)
    /// A closed ```` ```mermaid ```` / `~~~mermaid` fence (any case, §21.1): the diagram's source.
    /// Unclosed (an agent still streaming it) it stays `.code`.
    case diagram(String)
    /// `## Title`: its level (1-6) and its inline Markdown.
    case heading(level: Int, text: String)
    case table(MessageTable)

    /// A block of its own (code or diagram), not prose.
    var isCode: Bool {
        switch self {
        case .code, .diagram: true
        case .text, .heading, .table: false
        }
    }

    var isText: Bool {
        if case .text = self { return true }
        return false
    }

    var isHeading: Bool {
        if case .heading = self { return true }
        return false
    }
}

enum MessageBlocks {
    /// The space above `block`: a heading stands 14 from what comes before it (4 at the start of
    /// the message) and 4 from what follows; other blocks are 8 apart.
    static func gap(before block: MessageBlock, after previous: MessageBlock?) -> CGFloat {
        guard let previous else { return block.isHeading ? 4 : 0 }
        if block.isHeading { return 14 }
        return previous.isHeading ? 4 : 8
    }

    /// Bodies without a fence, a `#`, a `|` or an indented line skip the scan: `[.text(content)]`, untouched.
    static func parse(_ content: String) -> [MessageBlock] {
        guard content.contains("```") || content.contains("~~~") || content.contains("\n    ") || content.contains("\n\t") || content.hasPrefix("    ") || content.hasPrefix("\t")
            || content.utf8.contains(where: { $0 == UInt8(ascii: "#") || $0 == UInt8(ascii: "|") }) else {
            return [.text(content)]
        }
        let normalized = content.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var blocks: [MessageBlock] = []
        var text: [String] = []

        func isBlank(_ line: String) -> Bool { line.allSatisfy { $0 == " " || $0 == "\t" } }
        /// The pending prose, without the blank lines around it (block spacing replaces them).
        func flushText() {
            while let first = text.first, isBlank(first) { text.removeFirst() }
            while let last = text.last, isBlank(last) { text.removeLast() }
            if !text.isEmpty { blocks.append(.text(text.joined(separator: "\n"))) }
            text = []
        }

        /// The content column of the innermost list item the scan is in; nil outside lists.
        var listContent: Int?
        var previousBlank = true
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let blank = line.allSatisfy { $0 == " " || $0 == "\t" }
            let indent = indentation(line)

            if blank {
                text.append(line)
                previousBlank = true
                index += 1
                continue
            }

            // A list item: its marker may carry a fence (`- ```bash`).
            var fenceLine = line
            var fenceIndentLimit = 3
            var markerText: String?
            if let item = listItem(line) {
                listContent = item.contentColumn
                let rest = String(line.dropFirst(item.prefixLength))
                if fence(rest) != nil {
                    markerText = String(line.prefix(item.prefixLength)).trimmingCharacters(in: .whitespaces)
                    fenceLine = String(repeating: " ", count: item.contentColumn) + rest
                }
            } else if indent == 0, previousBlank {
                // A paragraph at the margin after a blank line ends the list.
                listContent = nil
            }
            if let listContent { fenceIndentLimit = listContent + 3 }

            if let open = fence(fenceLine), open.indent <= fenceIndentLimit {
                if let markerText { text.append(markerText) }
                flushText()
                var body: [String] = []
                var cursor = index + 1
                while cursor < lines.count {
                    let candidate = lines[cursor]
                    if let close = closingFence(candidate, opening: open), close <= max(3, open.indent + 3) { break }
                    body.append(stripIndent(candidate, upTo: open.indent))
                    cursor += 1
                }
                // Unclosed: the block runs to the end; its trailing blank lines are not code.
                let closed = cursor < lines.count
                if !closed {
                    while let last = body.last, last.allSatisfy({ $0 == " " || $0 == "\t" }) { body.removeLast() }
                }
                if closed, MessageBlock.isMermaid(info: open.info) {
                    blocks.append(.diagram(body.joined(separator: "\n")))
                } else {
                    blocks.append(.code(body.joined(separator: "\n"), info: open.info))
                }
                index = cursor + 1
                previousBlank = true
                continue
            }

            if let heading = heading(line) {
                flushText()
                blocks.append(.heading(level: heading.level, text: heading.text))
                index += 1
                previousBlank = true
                continue
            }

            if let found = MessageTable.parse(lines, at: index, maxIndent: fenceIndentLimit) {
                flushText()
                blocks.append(.table(found.table))
                index = found.next
                previousBlank = true
                continue
            }

            if indent >= 4, previousBlank, listContent == nil {
                flushText()
                var body: [String] = []
                var cursor = index
                while cursor < lines.count {
                    let candidate = lines[cursor]
                    let candidateBlank = candidate.allSatisfy { $0 == " " || $0 == "\t" }
                    guard candidateBlank || indentation(candidate) >= 4 else { break }
                    body.append(candidateBlank ? "" : stripIndent(candidate, upTo: 4))
                    cursor += 1
                }
                var trailingBlanks = 0
                while let last = body.last, last.isEmpty { body.removeLast(); trailingBlanks += 1 }
                blocks.append(.code(body.joined(separator: "\n"), info: ""))
                index = cursor
                // The blank lines after the block separate it from what follows.
                previousBlank = trailingBlanks > 0 || cursor >= lines.count
                continue
            }

            text.append(line)
            previousBlank = false
            index += 1
        }
        flushText()
        if blocks.allSatisfy(\.isText) { return [.text(content)] }
        return blocks
    }

    /// An ATX heading: 0-3 spaces, 1-6 `#`, a space, the text (closing `#`s dropped). A `#` with
    /// nothing after it, or right before a word (`#channel`, `#12`), is text.
    static func heading(_ line: String) -> (level: Int, text: String)? {
        let rest = line.drop(while: { $0 == " " })
        guard line.count - rest.count <= 3 else { return nil }
        let level = rest.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(level) else { return nil }
        let after = rest.dropFirst(level)
        guard let space = after.first, space == " " || space == "\t" else { return nil }
        var text = after.trimmingCharacters(in: .whitespaces)
        let closing = text.reversed().prefix(while: { $0 == "#" }).count
        let before = text.dropLast(closing)
        if closing > 0, before.isEmpty || before.last == " " || before.last == "\t" {
            text = before.trimmingCharacters(in: .whitespaces)
        }
        return text.isEmpty ? nil : (level, text)
    }

    struct Fence: Equatable {
        var character: Character
        var length: Int
        var indent: Int
        var info: String
    }

    /// An opening fence: 0+ spaces (the caller limits them), 3+ backticks or tildes, an info string.
    static func fence(_ line: String) -> Fence? {
        let indent = indentation(line)
        let rest = line.drop(while: { $0 == " " || $0 == "\t" })
        guard let first = rest.first, first == "`" || first == "~" else { return nil }
        let run = rest.prefix(while: { $0 == first })
        guard run.count >= 3 else { return nil }
        let info = rest.dropFirst(run.count).trimmingCharacters(in: .whitespaces)
        if first == "`", info.contains("`") { return nil }
        // The first word only (` ```bash title="x" ` is `bash`).
        let language = info.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
        return Fence(character: first, length: run.count, indent: indent, info: language)
    }

    /// The closing fence's indentation, when `line` closes `opening`.
    static func closingFence(_ line: String, opening: Fence) -> Int? {
        let indent = indentation(line)
        let rest = line.drop(while: { $0 == " " || $0 == "\t" })
        let run = rest.prefix(while: { $0 == opening.character })
        guard run.count >= opening.length else { return nil }
        guard rest.dropFirst(run.count).allSatisfy({ $0 == " " || $0 == "\t" }) else { return nil }
        return indent
    }

    /// A list item's marker: `-`, `+`, `*` or `1.` / `1)`, indented 0–3, then 1–4 spaces (or the
    /// end of the line). `contentColumn` is where the item's text starts.
    static func listItem(_ line: String) -> (prefixLength: Int, contentColumn: Int)? {
        let chars = Array(line)
        var i = 0
        while i < chars.count, chars[i] == " " { i += 1 }
        guard i <= 3, i < chars.count else { return nil }
        let markerStart = i
        if "-+*".contains(chars[i]) {
            i += 1
        } else {
            while i < chars.count, chars[i].isASCII, chars[i].isNumber, i - markerStart < 9 { i += 1 }
            guard i > markerStart, i < chars.count, chars[i] == "." || chars[i] == ")" else { return nil }
            i += 1
        }
        if i == chars.count { return (i, i + 1) }
        guard chars[i] == " " else { return nil }
        var spaces = 0
        while i + spaces < chars.count, chars[i + spaces] == " " { spaces += 1 }
        // 5+ spaces: the item's text is indented code; its content column is one past the marker.
        if spaces > 4 { return (i + 1, i + 1) }
        return (i + spaces, i + spaces)
    }

    /// Leading columns, a tab to the next multiple of 4.
    static func indentation(_ line: String) -> Int {
        var column = 0
        for character in line {
            if character == " " { column += 1 } else if character == "\t" { column += 4 - column % 4 } else { break }
        }
        return column
    }

    /// `line` without up to `count` columns of leading whitespace.
    static func stripIndent(_ line: String, upTo count: Int) -> String {
        var column = 0
        var index = line.startIndex
        while index < line.endIndex, column < count {
            let character = line[index]
            if character == " " {
                column += 1
            } else if character == "\t" {
                let width = 4 - column % 4
                if column + width > count {
                    // A tab wider than what is left: the rest of it stays as spaces.
                    return String(repeating: " ", count: column + width - count) + line[line.index(after: index)...]
                }
                column += width
            } else {
                break
            }
            index = line.index(after: index)
        }
        return String(line[index...])
    }

    /// Markdown stripped to its text, line breaks of code blocks kept (Copy text, VoiceOver).
    /// `diagram`: what a diagram reads as (its source when nil; list previews pass its type name).
    static func plainText(_ blocks: [MessageBlock], inline: (String) -> String, diagram: ((String) -> String)? = nil) -> String {
        blocks.map { block in
            switch block {
            case .text(let text): inline(text.trimmingCharacters(in: .whitespacesAndNewlines))
            case .code(let code, _): code
            case .diagram(let source): diagram?(source) ?? source
            case .heading(_, let text): inline(text)
            // A line per row, a tab between cells (it pastes into a spreadsheet as a table).
            case .table(let table):
                ([table.header] + table.rows).map { $0.map(inline).joined(separator: "\t") }.joined(separator: "\n")
            }
        }
        .joined(separator: "\n")
    }

    /// `blocks` as inline Markdown for a text cut to a few lines (a folded task description): a
    /// heading is bold, a table's cells follow each other. Code stays as it is written.
    static func flattened(_ blocks: [MessageBlock]) -> String {
        blocks.map { block in
            switch block {
            case .text(let text): text
            case .code(let code, let info): "```\(info)\n\(code)\n```"
            case .diagram(let source): "```mermaid\n\(source)\n```"
            case .heading(_, let text): text.contains("**") ? text : "**\(text)**"
            case .table(let table):
                ([table.header] + table.rows).map { $0.filter { !$0.isEmpty }.joined(separator: "  ") }.joined(separator: "\n")
            }
        }
        .joined(separator: "\n")
    }
}
