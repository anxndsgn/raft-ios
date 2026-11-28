import SwiftUI
import UIKit

/// A message body split into prose and code blocks. Message text is otherwise parsed inline only
/// (`MessageMarkup.runs`), so the CommonMark block syntax for code is found here first:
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

    /// A block of its own (code or diagram), not prose.
    var isCode: Bool {
        switch self {
        case .code, .diagram: true
        case .text: false
        }
    }
}

enum MessageBlocks {
    /// Bodies without a fence or an indented line skip the scan: `[.text(content)]`, untouched.
    static func parse(_ content: String) -> [MessageBlock] {
        guard content.contains("```") || content.contains("~~~") || content.contains("\n    ") || content.contains("\n\t") || content.hasPrefix("    ") || content.hasPrefix("\t") else {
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
        if !blocks.contains(where: \.isCode) { return [.text(content)] }
        return blocks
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
            }
        }
        .joined(separator: "\n")
    }
}

/// A code block in a message (official app: one rounded light-grey box with a thin ring, full
/// width, monospaced, line breaks kept, long lines wrap inside, copy button at the top right).
struct MessageCodeBlock: View {
    let code: String
    /// The body font the block sits in: the code follows its size level and Dynamic Type.
    let font: RaftFont
    var color: Color = .raftTextPrimary

    @State private var copied = false
    @ScaledMetric(relativeTo: .body) private var copySize: CGFloat = 15

    /// 15pt mono next to a 17pt body (inline code pills are 13): the official app's blocks read
    /// at about the body size.
    private var monoSize: CGFloat { font.size * 15 / 17 }

    var body: some View {
        Text(verbatim: code.isEmpty ? " " : code)
            .font(.custom(RaftFont.mono, size: monoSize, relativeTo: font.relativeTo))
            .lineSpacing(3)
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 12)
            .padding(.trailing, 12 + copySize + 10)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.raftFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.raftHairline, lineWidth: 1)
            )
            .overlay(alignment: .topTrailing) {
                Button(action: copy) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: copySize, weight: .regular))
                        .foregroundStyle(Color.raftTextSecondary)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 1)
                .padding(.trailing, 2)
                .accessibilityLabel(Text(copied ? L10n.t("common_copied", "Copied") : L10n.t("common_copy", "Copy")))
            }
    }

    private func copy() {
        UIPasteboard.general.string = code
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}
