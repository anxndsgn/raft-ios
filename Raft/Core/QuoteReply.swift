import Foundation

/// The server's verified target of one quote block (`resolvedQuotes[blockIndex]`, §24.1): who
/// wrote the quoted message, when, and where to jump. Viewer-scoped; never on room-wide socket
/// broadcasts (fetched again: `GET messages/{id}/resolved-quotes`).
struct ResolvedQuote: Sendable, Hashable, Codable {
    struct Author: Sendable, Hashable, Codable {
        var name: String
        /// `user`, `agent`, `external_projection`, `system`.
        var type: String
    }

    var messageId: String
    var shortId: String
    var author: Author
    var createdAt: String
    var isPartial: Bool

    private enum CodingKeys: String, CodingKey { case messageId, shortId, author, createdAt, isPartial }

    init(messageId: String, shortId: String, author: Author, createdAt: String, isPartial: Bool) {
        self.messageId = messageId
        self.shortId = shortId
        self.author = author
        self.createdAt = createdAt
        self.isPartial = isPartial
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        messageId = try c.decode(String.self, forKey: .messageId)
        shortId = (try? c.decode(String.self, forKey: .shortId)) ?? String(messageId.prefix(8)).lowercased()
        author = (try? c.decode(Author.self, forKey: .author)) ?? Author(name: "", type: "user")
        createdAt = (try? c.decode(String.self, forKey: .createdAt)) ?? ""
        isPartial = (try? c.decode(Bool.self, forKey: .isPartial)) ?? false
    }

    var createdDate: Date? { RaftDate.parse(createdAt) }
}

/// `GET messages/{id}/resolved-quotes`.
struct ResolvedQuotesResponse: Sendable, Decodable {
    var resolvedQuotes: [String: ResolvedQuote]

    private enum CodingKeys: String, CodingKey { case resolvedQuotes }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        resolvedQuotes = (try? c.decode([String: ResolvedQuote].self, forKey: .resolvedQuotes)) ?? [:]
    }
}

/// Raft's quote reply format, ported line for line from the web's shared
/// `packages/shared/src/quoteReply.ts` (§24.1):
///
/// ```
/// > <excerpt line 1>
/// >                      ← a blank excerpt line is a bare ">"
/// > msg=<target id's first 8 hex, lowercased>
///
/// <reply body>           ← no blank line and no body when the body is empty
/// ```
enum QuoteReply {
    struct Block: Equatable, Sendable {
        /// 0-based among the message's quote blocks: the key of `resolvedQuotes`.
        var blockIndex: Int
        /// Without the `> ` markers and the `msg=` line.
        var excerpt: String
        /// Lowercased 8-hex short id or full UUID.
        var refId: String
        var rawMarkdown: String
    }

    enum Segment: Equatable, Sendable {
        case text(String)
        case quote(Block)
    }

    static let maxExcerpt = 120

    // MARK: Parse

    nonisolated(unsafe) private static let preCheck = try! NSRegularExpression(
        pattern: #"(?:^|\n)\s{0,3}>\s*msg=[0-9a-f]{8}(?:-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})?\s*(?:\r?\n|$(?![\s\S]))"#,
        options: [.caseInsensitive]
    )
    nonisolated(unsafe) private static let refLine = try! NSRegularExpression(
        pattern: #"^msg=([0-9a-f]{8}|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$"#,
        options: [.caseInsensitive]
    )

    /// `hasSameConversationQuoteRef`: bodies without a `> msg=<id>` line skip the scan.
    static func hasRef(_ content: String) -> Bool {
        guard content.contains("msg="), content.contains(">") else { return false }
        let ns = content as NSString
        return preCheck.firstMatch(in: content, range: NSRange(location: 0, length: ns.length)) != nil
    }

    /// The `msg=` id of a trimmed excerpt line, lowercased.
    static func refId(_ line: String) -> String? {
        let ns = line as NSString
        guard let match = refLine.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: match.range(at: 1)).lowercased()
    }

    /// JS `\s` (and line terminators).
    static func isJSSpace(_ c: Character) -> Bool {
        c.unicodeScalars.allSatisfy { $0.properties.isWhitespace || $0 == "\u{FEFF}" }
    }

    static func jsTrim(_ s: String) -> String {
        var sub = Substring(s)
        while let f = sub.first, isJSSpace(f) { sub.removeFirst() }
        while let l = sub.last, isJSSpace(l) { sub.removeLast() }
        return String(sub)
    }

    /// `^\s{0,3}> ?(.*)$`: the line inside the `>` marker.
    static func blockquoteInner(_ line: String) -> String? {
        var index = line.startIndex
        var spaces = 0
        while index < line.endIndex, isJSSpace(line[index]), line[index] != "\n" {
            spaces += 1
            index = line.index(after: index)
        }
        guard spaces <= 3, index < line.endIndex, line[index] == ">" else { return nil }
        index = line.index(after: index)
        if index < line.endIndex, line[index] == " " { index = line.index(after: index) }
        return String(line[index...])
    }

    /// `^\s{0,3}(`{3,}|~{3,})`: the fence's character and length, and what follows the run.
    private static func fenceOpen(_ line: String) -> (char: Character, length: Int, rest: Substring)? {
        var index = line.startIndex
        var spaces = 0
        while index < line.endIndex, isJSSpace(line[index]) {
            spaces += 1
            index = line.index(after: index)
        }
        guard spaces <= 3, index < line.endIndex else { return nil }
        let ch = line[index]
        guard ch == "`" || ch == "~" else { return nil }
        let run = line[index...].prefix(while: { $0 == ch })
        guard run.count >= 3 else { return nil }
        return (ch, run.count, line[run.endIndex...])
    }

    /// `^\s{0,3}CHAR{len,}\s*$`.
    private static func closesFence(_ line: String, char: Character, length: Int) -> Bool {
        var index = line.startIndex
        var spaces = 0
        while index < line.endIndex, isJSSpace(line[index]) {
            spaces += 1
            index = line.index(after: index)
        }
        guard spaces <= 3 else { return false }
        let run = line[index...].prefix(while: { $0 == char })
        guard run.count >= length else { return false }
        return line[run.endIndex...].allSatisfy(isJSSpace)
    }

    /// `/\r?\n/` split.
    static func lines(_ content: String) -> [String] {
        // Swift keeps "\r\n" as one Character: normalise it first.
        content.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    }

    private static func trimNewlines(_ s: String) -> String {
        var sub = Substring(s)
        while sub.first == "\n" { sub.removeFirst() }
        while sub.last == "\n" { sub.removeLast() }
        return String(sub)
    }

    /// `parseMessageQuoteSegments`: text and quote blocks in order, fenced code skipped.
    static func segments(_ content: String) -> [Segment] {
        guard hasRef(content) else { return content.isEmpty ? [] : [.text(content)] }
        var segments: [Segment] = []
        var textLines: [String] = []
        var quoteRaw: [String] = []
        var quoteInner: [String] = []
        var fenceChar: Character?
        var fenceLength = 0
        var nextIndex = 0

        func flushText() {
            guard !textLines.isEmpty else { return }
            let joined = textLines.joined(separator: "\n")
            if !jsTrim(joined).isEmpty { segments.append(.text(trimNewlines(joined))) }
            textLines = []
        }

        func flushQuote() {
            guard !quoteRaw.isEmpty else { return }
            var last = quoteInner.count - 1
            while last >= 0, jsTrim(quoteInner[last]).isEmpty { last -= 1 }
            let lastLine = last >= 0 ? jsTrim(quoteInner[last]) : ""
            if let ref = refId(lastLine), last > 0 {
                var end = last - 1
                while end >= 0, jsTrim(quoteInner[end]).isEmpty { end -= 1 }
                var start = 0
                while start <= end, jsTrim(quoteInner[start]).isEmpty { start += 1 }
                if start <= end {
                    flushText()
                    segments.append(.quote(Block(
                        blockIndex: nextIndex,
                        excerpt: quoteInner[start...end].joined(separator: "\n"),
                        refId: ref,
                        rawMarkdown: quoteRaw.joined(separator: "\n")
                    )))
                    nextIndex += 1
                    quoteRaw = []
                    quoteInner = []
                    return
                }
            }
            textLines.append(contentsOf: quoteRaw)
            quoteRaw = []
            quoteInner = []
        }

        for line in lines(content) {
            if let char = fenceChar {
                textLines.append(line)
                if closesFence(line, char: char, length: fenceLength) {
                    fenceChar = nil
                    fenceLength = 0
                }
                continue
            }
            if let inner = blockquoteInner(line) {
                quoteRaw.append(line)
                quoteInner.append(inner)
                continue
            }
            flushQuote()
            if let open = fenceOpen(line), open.char == "~" || !open.rest.contains("`") {
                fenceChar = open.char
                fenceLength = open.length
            }
            textLines.append(line)
        }
        flushQuote()
        flushText()
        return segments
    }

    static func blocks(_ content: String) -> [Block] {
        segments(content).compactMap { if case .quote(let block) = $0 { block } else { nil } }
    }

    /// `stripLeadingQuoteReplyBlocks`: a reply's own words, its leading quote blocks gone.
    static func stripLeading(_ content: String) -> String {
        guard hasRef(content) else { return content }
        let segments = segments(content)
        var start = 0
        while start < segments.count, case .quote = segments[start] { start += 1 }
        guard start > 0 else { return content }
        let rest = segments[start...].map { segment -> String in
            switch segment {
            case .text(let text): text
            case .quote(let block): block.rawMarkdown
            }
        }
        return jsTrim(rest.joined(separator: "\n\n"))
    }

    /// The reply without any of its quote blocks (list previews, Copy text, §24.6).
    static func replyText(_ content: String) -> String {
        guard hasRef(content) else { return content }
        let texts = segments(content).compactMap { if case .text(let text) = $0 { text } else { nil } }
        return jsTrim(texts.joined(separator: "\n\n"))
    }

    // MARK: Compose

    /// `serializeInlineQuoteReply`.
    static func serialize(excerpt: String, targetMessageId: String, body: String) -> String {
        let shortId = String(jsTrim(targetMessageId).prefix(8)).lowercased()
        let clean = jsTrim(excerpt.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
        let quoteLines = clean.components(separatedBy: "\n")
            .map { line in jsTrim(line).isEmpty ? ">" : "> \(jsTrim(line))" }
            .joined(separator: "\n")
        let reply = jsTrim(body)
        return reply.isEmpty ? "\(quoteLines)\n> msg=\(shortId)" : "\(quoteLines)\n> msg=\(shortId)\n\n\(reply)"
    }

    /// Every universal line separator (`AGENT_BODY_LINE_SEPARATOR`).
    private static func isLineSeparator(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0A, 0x0D, 0x0B, 0x0C, 0x1C, 0x1D, 0x1E, 0x85, 0x2028, 0x2029: true
        default: false
        }
    }

    /// `foldAgentOneLineText`: runs of whitespace and separators become one space.
    static func foldOneLine(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var inRun = false
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace || scalar == "\u{FEFF}" || isLineSeparator(scalar) {
                if !inRun { out.append(" ") }
                inRun = true
            } else {
                out.append(scalar)
                inRun = false
            }
        }
        return jsTrim(String(out))
    }

    /// `agentInboxPreview`: the first non-blank line, folded, at most 120 UTF-16 units.
    static func preview(_ text: String) -> (preview: String?, truncated: Bool) {
        guard !text.isEmpty else { return (nil, false) }
        // /\r\n|[\r\n\u0085\u2028\u2029]/
        var linesOut: [String] = []
        var current = String.UnicodeScalarView()
        var previousCR = false
        for scalar in text.unicodeScalars {
            if scalar == "\n", previousCR { previousCR = false; continue }
            previousCR = scalar == "\r"
            if scalar == "\r" || scalar == "\n" || scalar == "\u{85}" || scalar == "\u{2028}" || scalar == "\u{2029}" {
                linesOut.append(String(current))
                current = String.UnicodeScalarView()
            } else {
                current.append(scalar)
            }
        }
        linesOut.append(String(current))
        let firstLine = linesOut.first { !jsTrim($0).isEmpty } ?? ""
        let folded = foldOneLine(firstLine)
        guard !folded.isEmpty else { return (nil, false) }
        let cutForLines = firstLine.utf16.count < jsTrim(text).utf16.count
        let units = Array(folded.utf16)
        if units.count <= maxExcerpt { return (folded, cutForLines) }
        var cut = maxExcerpt
        if (0xD800...0xDBFF).contains(units[cut - 1]) { cut -= 1 }
        return (String(decoding: units[0..<cut], as: UTF16.self), true)
    }

    /// `buildWholeMessageQuoteExcerpt`.
    static func wholeMessageExcerpt(_ content: String) -> (excerpt: String, truncated: Bool) {
        let stripped = jsTrim(stripLeading(content))
        let source = stripped.isEmpty ? jsTrim(content) : stripped
        let result = preview(source)
        guard let text = result.preview else { return ("", false) }
        if result.truncated {
            var trimmed = Substring(text)
            while let last = trimmed.last, isJSSpace(last) { trimmed.removeLast() }
            return (trimmed + "…", true)
        }
        return (text, false)
    }

    // MARK: Plain blockquotes (§24.9)

    /// A plain `>` block's text: each line's markers gone, its depth (1–3) kept.
    struct PlainLine: Equatable, Sendable {
        var depth: Int
        var text: String
    }

    /// The lines of a run of `>` lines, nested `>>` counted up to 3 deep.
    static func plainQuoteLines(_ raw: [String]) -> [PlainLine] {
        raw.map { line in
            var depth = 0
            var rest = line
            while let inner = blockquoteInner(rest) {
                depth += 1
                rest = inner
            }
            return PlainLine(depth: min(max(depth, 1), 3), text: rest)
        }
    }

    // MARK: Who can be quoted (`canQuoteThisMessage`, §24.5)

    static func canQuote(_ message: Message) -> Bool {
        guard !message.isDeleted, message.senderType != "system", message.messageType != "system" else { return false }
        guard message.actionMetadata == nil, message.forwardBundle == nil else { return false }
        if message.attachments.count > 0, PlainText.attachmentsOnlyCount(message.content) != nil { return false }
        return !wholeMessageExcerpt(message.content).excerpt.isEmpty
    }
}

/// A quote waiting in the composer (`PendingComposerQuote`).
struct ComposerQuote: Equatable, Sendable, Codable {
    var messageId: String
    var authorName: String
    var authorType: String
    var excerpt: String
    var isPartial: Bool
    var createdAt: String

    /// A whole message (`isPartial` false) or a passage of it.
    static func make(message: Message, authorName: String, selection: String? = nil) -> ComposerQuote? {
        let raw: String
        let partial = selection != nil
        if let selection {
            raw = QuoteReply.jsTrim(selection)
        } else {
            raw = QuoteReply.jsTrim(message.content)
        }
        guard !raw.isEmpty else { return nil }
        let excerpt = partial ? raw : (QuoteReply.wholeMessageExcerpt(raw).excerpt.isEmpty ? raw : QuoteReply.wholeMessageExcerpt(raw).excerpt)
        return ComposerQuote(
            messageId: message.id,
            authorName: authorName,
            authorType: message.senderType.isEmpty ? "user" : message.senderType,
            excerpt: excerpt,
            isPartial: partial,
            createdAt: message.createdAt ?? RaftJSON.isoFormatter.string(from: Date())
        )
    }

    /// `buildInlineQuoteSendArtifacts`: the wire content and the optimistic `resolvedQuotes`.
    func sendArtifacts(body: String) -> (content: String, resolved: [String: ResolvedQuote]) {
        let content = QuoteReply.serialize(excerpt: excerpt, targetMessageId: messageId, body: body)
        let resolved = ResolvedQuote(
            messageId: messageId,
            shortId: String(messageId.prefix(8)).lowercased(),
            author: .init(name: authorName, type: authorType),
            createdAt: createdAt,
            isPartial: isPartial
        )
        return (content, ["0": resolved])
    }
}
