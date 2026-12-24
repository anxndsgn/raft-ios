import SwiftUI
import UIKit

/// Marks a run of message text drawn on a chip (§2.4 / §2.5).
struct ChipAttribute: TextAttribute {
    enum Kind: Hashable {
        /// `@you`: yellow, ink ring.
        case me
        /// `#channel`: pink, ink ring.
        case channel
        /// Inline code: fill only.
        case code
        /// A task ref (`#12`, `#ship-mobile:#12`, §15.8): the status's soft fill, ink ring; nil
        /// while the status loads.
        case task(TaskStatus?)
        /// A bare Artifact link (§18): light blue, ink ring.
        case artifact
    }

    var kind: Kind
    /// One chip; a chip's text can be split into several runs (a font fallback for the thin
    /// spaces), which share one background. Numbered in order within one message's text, so the
    /// same message builds an equal `Text` every time (a random id made every rebuild a new text,
    /// laid out again).
    var id: Int
}

/// Draws chip backgrounds behind runs carrying `ChipAttribute`, then the text.
struct ChipTextRenderer: TextRenderer {
    var dark: Bool

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            // Union of each chip's runs on this line, in order of appearance.
            var chips: [(chip: ChipAttribute, rect: CGRect)] = []
            for run in line {
                guard let chip = run[ChipAttribute.self] else { continue }
                let rect = run.typographicBounds.rect
                if let index = chips.firstIndex(where: { $0.chip.id == chip.id }) {
                    chips[index].rect = chips[index].rect.union(rect)
                } else {
                    chips.append((chip, rect))
                }
            }
            for (chip, rect) in chips where rect.width >= 8 {
                // A sliver (< 8pt) is just the padding space left behind when the chip wraps.
                let bounds = rect.insetBy(dx: 0, dy: -1)
                let path = Path(roundedRect: bounds, cornerRadius: 4, style: .continuous)
                context.fill(path, with: .color(fill(chip.kind)))
                if chip.kind != .code {
                    context.stroke(Path(roundedRect: bounds.insetBy(dx: RaftLine.ink / 2, dy: RaftLine.ink / 2), cornerRadius: 3.5, style: .continuous), with: .color(.raftInk), lineWidth: RaftLine.ink)
                    if dark {
                        context.stroke(Path(roundedRect: bounds.insetBy(dx: -RaftLine.ink / 2, dy: -RaftLine.ink / 2), cornerRadius: 4.75, style: .continuous), with: .color(Color(hex: 0xFAFAF7, alpha: 0.35)), lineWidth: RaftLine.ink)
                    }
                }
            }
            for run in line {
                context.draw(run)
            }
        }
    }

    private func fill(_ kind: ChipAttribute.Kind) -> Color {
        switch kind {
        case .me: .raftYellow
        case .channel: .raftChannelChip
        case .artifact: .raftArtifactChip
        case .code: dark ? Color(hex: 0x32322F) : Color(hex: 0xF3F3F3)
        case .task(let status?): status.softFill
        // Loading: the neutral ref fill. In dark the chip's text is light (`raftTextPrimary`, the
        // link tint), so the neutral is the dark fill there.
        case .task(nil): dark ? TaskStatus.unknown.softFill : .raftRefChip
        }
    }
}

/// Message text: headings, tables, code blocks; inline Markdown (bold, code, links), mentions (bold; `@you` chip) and channel
/// chips. Space Grotesk has no italic: emphasis renders upright.
struct MessageText: View {
    let content: String
    var mentions: [MessageMention] = []
    var currentUserId: String?
    var channelNames: Set<String> = []
    /// Nil: the message body at the Settings text size (`MessageTextSize`).
    var font: RaftFont?
    var color: Color = .raftTextPrimary
    var lineLimit: Int?
    /// Task refs become status chips that open the task (§15.8); nil: `#482` stays plain text.
    var taskRefs: TaskRefLookup?
    /// The colour of links and task chips' text; nil: `color`.
    var linkColor: Color?
    /// Bare Artifact links drawn as chips (§18), by the link as written.
    var artifactChips: ArtifactLinkChips = [:]

    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.openURL) private var openURL
    @AppStorage(MessageTextSize.storageKey) private var level: MessageTextSize = defaultMessageTextSize
    @ScaledMetric(relativeTo: .body) private var scaledBody: CGFloat = 17
    /// 12b-B (XIN 5817): the message body's leading, between lines only (none above the first
    /// line, so the 2pt from the name row holds; no extra paragraph spacing).
    @ScaledMetric(relativeTo: .body) private var bodyLeading: CGFloat = 5
    /// 12b-B: callout and footnote text in the stream (system notices, hand-off reasons).
    @ScaledMetric(relativeTo: .footnote) private var smallLeading: CGFloat = 3

    private func leading(_ font: RaftFont) -> CGFloat {
        guard self.font != nil else { return bodyLeading }
        guard font.family == .system else { return font.lineSpacing }
        switch font.relativeTo {
        case .body: return bodyLeading
        case .callout, .subheadline, .footnote: return smallLeading
        default: return font.lineSpacing
        }
    }

    /// One run of prose: the inline Markdown text with its chips. `heading`: all of it bold.
    private func prose(_ text: String, font: RaftFont, lineSpacing: CGFloat? = nil, heading: Bool = false) -> some View {
        var builder = MessageTextBuilder(content: text, mentions: mentions, currentUserId: currentUserId, channelNames: channelNames, font: font, color: color)
        builder.taskRefs = taskRefs
        builder.artifactChips = artifactChips
        builder.dark = scheme == .dark
        builder.displayScale = displayScale
        builder.heading = heading
        return builder
            .text
            .lineSpacing(lineSpacing ?? leading(font))
            .lineLimit(lineLimit)
            .textRenderer(ChipTextRenderer(dark: scheme == .dark))
            .tint(linkColor ?? color)
    }

    /// The body text's size as drawn.
    private func bodySize(_ font: RaftFont) -> CGFloat {
        font.size * (font.systemScale ?? scaledBody / 17)
    }

    private func headingText(_ text: String, level: Int, font: RaftFont) -> some View {
        let metrics = HeadingMetrics(level: level, body: bodySize(font))
        let headingFont = RaftFont(name: RaftFont.bold, size: metrics.size, relativeTo: font.relativeTo, family: .system, systemScale: 1)
        let natural = UIFont.systemFont(ofSize: metrics.size).lineHeight
        return prose(text, font: headingFont, lineSpacing: max(0, metrics.lineHeight - natural), heading: true)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func blockView(_ block: MessageBlock, font: RaftFont) -> some View {
        switch block {
        case .text(let text):
            prose(text, font: font)
        case .heading(let level, let text):
            headingText(text, level: level, font: font)
        case .table(let table):
            MessageTableBlock(
                table: table,
                bodySize: bodySize(font),
                mentions: mentions,
                currentUserId: currentUserId,
                channelNames: channelNames,
                taskRefs: taskRefs,
                artifactChips: artifactChips
            )
        case .code(let code, let info):
            MessageCodeBlock(code: code, language: info, font: font, color: color)
        case .diagram(let source):
            MermaidBlockView(source: source, font: font)
        }
    }

    var body: some View {
        #if RAFT_PERF
        PerfMonitor.count("text")
        #endif
        let font = self.font ?? level.bodyFont(scale: scaledBody / 17)
        let blocks = lineLimit == nil ? MessageMarkup.blocks(content) : [.text(MessageMarkup.flattened(content))]
        let keepsElements = blocks.contains { block in
            switch block {
            case .heading, .table: true
            case .text, .code, .diagram: false
            }
        }
        return Group {
            if blocks.count == 1, case .text(let text) = blocks[0] {
                prose(text, font: font)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                        blockView(block, font: font)
                            .padding(.top, MessageBlocks.gap(before: block, after: index > 0 ? blocks[index - 1] : nil))
                    }
                }
                // One element for VoiceOver (the row labels it); each block's copy is an action.
                // With headings or a table, each block its own: the headings can be jumped to and
                // the table read by cell.
                .accessibilityElement(children: keepsElements ? .contain : .combine)
                .accessibilityActions {
                    ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                        if case .code(let code, _) = block {
                            Button(L10n.t("common_copy", "Copy") + ": " + (code.split(separator: "\n").first.map(String.init) ?? "")) {
                                UIPasteboard.general.string = code
                            }
                        } else if case .diagram(let source) = block {
                            Button(L10n.t("ios_mermaid_copy_source", "Copy source")) {
                                UIPasteboard.general.string = source
                            }
                        }
                    }
                }
            }
        }
        .task(id: taskRefs != nil && content.contains("#") ? "\(taskRefs?.scopeChannelId ?? "")|\(taskRefs?.channelIdsByName.count ?? 0)|\(content)" : "") {
            guard let taskRefs, content.contains("#"), let store = taskRefs.store else { return }
            for ref in MessageTextBuilder.taskRefs(in: content, lookup: taskRefs)
            where store.status(channelId: ref.channelId, number: ref.number) == nil
                && !store.isMissing(channelId: ref.channelId, number: ref.number) {
                store.resolveRef(channelId: ref.channelId, number: ref.number)
            }
        }
        .accessibilityActions {
            if let taskRefs, content.contains("#") {
                ForEach(MessageTextBuilder.taskRefs(in: content, lookup: taskRefs).filter {
                    !taskRefs.isMissing(channelId: $0.channelId, number: $0.number)
                }, id: \.self) { ref in
                    Button(taskRefs.accessibilityLabel(ref)) { openURL(ref.url) }
                }
            }
        }
    }
}

struct MessageTextBuilder {
    let content: String
    var mentions: [MessageMention]
    var currentUserId: String?
    var channelNames: Set<String>
    var font: RaftFont
    var color: Color
    /// False for one-line previews (Home Unread cards, Activity rows): code, `#482` refs,
    /// channels and `@you` render as plain text there; pills only appear in the chat body.
    var pills: Bool = true
    /// Task refs become status chips linking to the task; nil: `#482` stays plain text.
    var taskRefs: TaskRefLookup?
    /// Bare Artifact links drawn as chips (§18), by the link as written.
    var artifactChips: ArtifactLinkChips = [:]
    /// For the task chips' status square bitmap.
    var dark = false
    var displayScale: CGFloat = 3
    /// A heading: all its text bold.
    var heading = false

    /// Mono pills (code, `#482`): 13pt next to 17pt body text, in step with the text size level.
    /// `font.size` is the unscaled level size; the pills' `relativeTo` adds Dynamic Type.
    private var monoSize: CGFloat { font.size * 13 / 17 }
    /// Grotesk pills (`@you`, `#channel`): 15pt next to 17pt body text.
    private var chipSize: CGFloat { font.size * 15 / 17 }

    /// Chip padding. Narrow NO-BREAK space: a breakable thin space (U+2009) let a wrapped
    /// chip leave its leading pad on the previous line, drawn as an empty ring.
    private var thin: String { "\u{202F}" }
    /// The space at a chip's end, measured also at a line's end (as `LitextMarkup`).
    private var thinEnd: String { thin + "\u{2060}" }

    @MainActor var text: Text {
        var result = Text(verbatim: "")
        var chips = 0
        for run in MessageMarkup.runs(content) {
            let piece = run.text
            if run.code, pills {
                result = result + Text(verbatim: thin + piece + thinEnd)
                    .font(.custom(RaftFont.mono, size: monoSize, relativeTo: font.relativeTo))
                    .foregroundStyle(color)
                    .customAttribute(ChipAttribute(kind: .code, id: chips))
                chips += 1
                continue
            }
            let strong = run.strong || heading
            if let link = run.link {
                if pills, let chip = ArtifactLinkChipResolver.chip(text: piece, link: link, in: artifactChips) {
                    result = result + artifactChip(chip, link: link, id: chips)
                    chips += 1
                    continue
                }
                var value = AttributedString(piece)
                value.link = link
                value.underlineStyle = .single
                result = result + Text(value).font(font.weighted(strong ? .bold : .medium, groteskName: strong ? RaftFont.bold : RaftFont.medium)).foregroundStyle(color)
                continue
            }
            result = result + tokens(run.segments, strong: strong, chips: &chips)
        }
        return result
    }

    /// The runs of `content` that are plain text (not code, not links), as `text` reads them.
    static func plainRuns(_ content: String, pills: Bool = true) -> [String] {
        MessageMarkup.runs(content).compactMap { run in
            if (run.code && pills) || run.link != nil { return nil }
            return run.text
        }
    }

    /// The task refs `content` shows as task chips, in order, without repeats.
    static func taskRefs(in content: String, lookup: TaskRefLookup) -> [TaskRefTarget] {
        var result: [TaskRefTarget] = []
        for run in MessageMarkup.blocks(content).flatMap(MessageMarkup.proseRuns) where !run.code && run.link == nil {
            for segment in run.segments {
                let target: TaskRefTarget?
                switch segment {
                case .sigil("#", let word):
                    target = TaskRefSyntax.number(word).flatMap { n in lookup.scopeChannelId.map { TaskRefTarget(channelId: $0, number: n, label: "#" + word) } }
                case .qualifiedTask(let channel, let number):
                    target = lookup.channelId(named: channel).map { TaskRefTarget(channelId: $0, number: number, label: "#\(channel):#\(number)") }
                default:
                    target = nil
                }
                if let target, !result.contains(target) { result.append(target) }
            }
        }
        return result
    }

    /// One piece of plain text split at `@` / `#` words (at a word boundary) and `#channel:#12`.
    enum Segment: Equatable, Sendable {
        case text(String)
        /// `@word` / `#word`: a chip when `classify` takes it, else plain text.
        case sigil(Character, String)
        /// `#channel:#12`: task 12 of `#channel`.
        case qualifiedTask(channel: String, number: Int)
    }

    /// Characters allowed immediately before `@` or `#` to start a mention, channel, or task ref:
    /// start of text, whitespace, ASCII opening brackets, and common CJK / fullwidth punctuation.
    private static let boundaryCharacters: Set<Character> = Set("([{、，。；：！？（）【】「」『』《》〈〉〔〕［］｛｝“”‘’—–～·")

    static func isSigilBoundary(_ beforeChar: Character?) -> Bool {
        guard let beforeChar else { return true }
        return beforeChar.isWhitespace || boundaryCharacters.contains(beforeChar)
    }

    static func segments(_ piece: String, preceding: String = "") -> [Segment] {
        var result: [Segment] = []
        var buffer = ""
        func flush() {
            if !buffer.isEmpty { result.append(.text(buffer)); buffer = "" }
        }
        var index = piece.startIndex
        while index < piece.endIndex {
            let character = piece[index]
            let beforeChar: Character? = index == piece.startIndex ? preceding.last : piece[piece.index(before: index)]
            let atBoundary = isSigilBoundary(beforeChar)
            if (character == "@" || character == "#"), atBoundary {
                var end = piece.index(after: index)
                while end < piece.endIndex, piece[end].isLetter || piece[end].isNumber || "-_.".contains(piece[end]) { end = piece.index(after: end) }
                // A trailing dot ends the sentence, not the name.
                while end > piece.index(after: index), piece[piece.index(before: end)] == "." { end = piece.index(before: end) }
                let word = String(piece[piece.index(after: index)..<end])
                if character == "#", case let (number, after)? = TaskRefSyntax.qualified(channel: word, in: piece, from: end) {
                    flush()
                    result.append(.qualifiedTask(channel: word, number: number))
                    index = after
                    continue
                }
                if character == "#",
                   TaskRefSyntax.number(word) != nil,
                   TaskRefSyntax.hasExcludedPrecedingWord(in: piece, before: index, preceding: preceding) {
                    buffer.append(contentsOf: piece[index..<end])
                    index = end
                    continue
                }
                if !word.isEmpty {
                    flush()
                    result.append(.sigil(character, word))
                    index = end
                    continue
                }
            }
            buffer.append(character)
            index = piece.index(after: index)
        }
        flush()
        return result
    }

    private func base(_ text: String, strong: Bool) -> Text {
        Text(verbatim: text)
            .font(strong ? font.weighted(.bold, groteskName: RaftFont.bold) : font.font)
            .tracking(font.tracking)
            .foregroundStyle(color)
    }

    /// Splits `@mentions`, `#channels` and task refs out of plain text (its `segments`).
    @MainActor private func tokens(_ segments: [Segment], strong: Bool, chips: inout Int) -> Text {
        var result = Text(verbatim: "")
        var buffer = ""
        let mentionNames = Dictionary(mentions.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        func flush() {
            if !buffer.isEmpty { result = result + base(buffer, strong: strong); buffer = "" }
        }
        for segment in segments {
            switch segment {
            case .text(let text):
                buffer += text
            case .sigil(let sigil, let word):
                if let chip = classify(sigil, word, mentionNames, id: chips) {
                    chips += 1
                    flush()
                    result = result + chip
                } else {
                    buffer += String(sigil) + word
                }
            case .qualifiedTask(let channel, let number):
                let label = "#\(channel):#\(number)"
                guard pills, let taskRefs, let target = taskRefs.qualifiedTarget(channel: channel, number: number) else {
                    buffer += label
                    continue
                }
                flush()
                result = result + taskChip(target, taskRefs, id: chips)
                chips += 1
            }
        }
        flush()
        return result
    }

    /// `[▤ Title]` (§18.2): the kind's icon, then the title, all one link; never broken inside.
    private func artifactChip(_ chip: ArtifactLinkChip, link: URL, id: Int) -> Text {
        let attribute = ChipAttribute(kind: .artifact, id: id)
        let chipFont = Font.custom(RaftFont.semibold, size: chipSize, relativeTo: font.relativeTo)
        func linked(_ text: String) -> Text {
            var value = AttributedString(text)
            value.link = link
            value.foregroundColor = .raftInk
            return Text(value).font(chipFont).foregroundStyle(Color.raftInk).customAttribute(attribute)
        }
        let icon = Text(Image(systemName: chip.symbol))
            .font(chipFont)
            .fontWeight(.medium)
            .foregroundStyle(Color.raftInk.opacity(0.68))
            .customAttribute(attribute)
        return linked(thin) + icon + linked("\u{2060}\u{202F}\u{2060}" + chip.unbreakableTitle + thinEnd)
    }

    /// `[■ #12]`: the status square (a clear one while loading, so the width holds), then the
    /// label; the text runs link to the task (`TaskRefLink`), which the chat's `openURL` opens.
    @MainActor private func taskChip(_ target: TaskRefTarget, _ lookup: TaskRefLookup, id: Int) -> Text {
        let status = lookup.status(channelId: target.channelId, number: target.number)
        let chip = ChipAttribute(kind: .task(status), id: id)
        let mono = Font.custom(RaftFont.monoBold, size: monoSize, relativeTo: font.relativeTo)
        func linked(_ text: String) -> Text {
            var value = AttributedString(text)
            value.link = target.url
            return Text(value).font(mono).customAttribute(chip)
        }
        let image = TaskRefChipImage.image(status: status, dark: dark, scale: displayScale)
        // The square's centre on the digits' centre (about 0.35 em above the baseline).
        let offset = monoSize * 0.35 - image.size.height / 2
        let square = Text(Image(uiImage: image).renderingMode(.original))
            .baselineOffset(offset)
            .customAttribute(chip)
        let label = ArtifactLinkChip.unbreakable(target.label)
        return linked(thin + "\u{2060}") + square + linked("\u{2060}" + label + thinEnd)
    }

    @MainActor private func classify(_ sigil: Character, _ word: String, _ mentionNames: [String: MessageMention], id: Int) -> Text? {
        if sigil == "@" {
            let mention = mentionNames[word.lowercased()]
            let isMe = mention.map { $0.id == currentUserId } ?? false
            if isMe, pills {
                return Text(verbatim: thin + ArtifactLinkChip.unbreakable("@" + L10n.t("ios_mention_you", "you")) + thinEnd)
                    .font(.custom(RaftFont.bold, size: chipSize, relativeTo: font.relativeTo))
                    .foregroundStyle(Color.raftInk)
                    .customAttribute(ChipAttribute(kind: .me, id: id))
            }
            guard mention != nil || word.lowercased() == "all" || word.lowercased() == "here" else { return nil }
            return Text(verbatim: "@" + word)
                .font(font.weighted(.bold, groteskName: RaftFont.bold))
                .foregroundStyle(color)
        }
        guard pills else { return nil }
        if word.allSatisfy(\.isNumber) {
            guard let taskRefs, let target = taskRefs.bareTarget(word: word) else { return nil }
            return taskChip(target, taskRefs, id: id)
        }
        guard channelNames.contains(word.lowercased()) else { return nil }
        return Text(verbatim: thin + ArtifactLinkChip.unbreakable("#" + word) + thinEnd)
            .font(.custom(RaftFont.semibold, size: chipSize, relativeTo: font.relativeTo))
            .foregroundStyle(Color.raftInk)
            .customAttribute(ChipAttribute(kind: .channel, id: id))
    }
}

/// Message Markdown parsed once per text: rows asked for it on every body (the text, its task
/// refs for the accessibility actions and the task-status lookups), and a row's body runs each
/// time it scrolls into view. `NSCache` is thread-safe and evicts under memory pressure.
enum MessageMarkup {
    /// One inline run, as `MessageTextBuilder` draws it.
    struct Run: Sendable {
        var text: String
        var code: Bool
        var strong: Bool
        var link: URL?
        /// `MessageTextBuilder.segments(text)`, for runs that are not links (code too: one-line
        /// previews draw it as plain text).
        var segments: [MessageTextBuilder.Segment]
    }

    private final class Runs: NSObject, Sendable {
        let runs: [Run]
        init(_ runs: [Run]) { self.runs = runs }
    }

    private final class Plain: NSObject, Sendable {
        let text: String
        init(_ text: String) { self.text = text }
    }

    nonisolated(unsafe) private static let runsCache: NSCache<NSString, Runs> = {
        let cache = NSCache<NSString, Runs>()
        cache.countLimit = 4000
        return cache
    }()

    nonisolated(unsafe) private static let plainCache: NSCache<NSString, Plain> = {
        let cache = NSCache<NSString, Plain>()
        cache.countLimit = 4000
        return cache
    }()

    private final class Blocks: NSObject, Sendable {
        let blocks: [MessageBlock]
        init(_ blocks: [MessageBlock]) { self.blocks = blocks }
    }

    nonisolated(unsafe) private static let blocksCache: NSCache<NSString, Blocks> = {
        let cache = NSCache<NSString, Blocks>()
        cache.countLimit = 2000
        return cache
    }()

    static func clearCache() {
        runsCache.removeAllObjects()
        plainCache.removeAllObjects()
        blocksCache.removeAllObjects()
    }

    /// `content` split into prose and code blocks (`MessageBlocks.parse`), remembered.
    static func blocks(_ content: String) -> [MessageBlock] {
        let key = content as NSString
        if let hit = blocksCache.object(forKey: key) { return hit.blocks }
        let blocks = MessageBlocks.parse(content)
        blocksCache.setObject(Blocks(blocks), forKey: key)
        return blocks
    }

    /// A block's inline runs; none for code (it is never chips or task refs).
    static func proseRuns(_ block: MessageBlock) -> [Run] {
        switch block {
        case .text(let text), .heading(_, let text): runs(text)
        case .table(let table): (table.header + table.rows.joined()).flatMap(runs)
        case .code, .diagram: []
        }
    }

    /// Whether the text has blocks VoiceOver reads one by one: headings, tables, code.
    static func hasBlocks(_ content: String) -> Bool {
        blocks(content).contains { !$0.isText }
    }

    /// `content` for a text cut to a few lines: headings and tables without their markers.
    static func flattened(_ content: String) -> String {
        let blocks = Self.blocks(content)
        let marked = blocks.contains { block in
            switch block {
            case .heading, .table: true
            case .text, .code, .diagram: false
            }
        }
        return marked ? MessageBlocks.flattened(blocks) : content
    }

    static var options: AttributedString.MarkdownParsingOptions {
        .init(allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
    }

    /// The inline runs of `content`, trimmed first (agents often end a message with blank lines;
    /// they would show as empty space).
    static func runs(_ content: String) -> [Run] {
        let key = content as NSString
        if let hit = runsCache.object(forKey: key) { return hit.runs }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = (try? AttributedString(markdown: trimmed, options: options)) ?? AttributedString(trimmed)
        var runs: [Run] = []
        // Only the last `TaskRefSyntax.trackerWindow` characters of preceding text are ever inspected by `segments`
        // (sigil boundary + the tracker words before a number). Keeping a short tail makes this O(M) instead of O(M²).
        var precedingTail = ""
        for run in parsed.runs {
            let text = String(parsed[run.range].characters)
            let intent = run.inlinePresentationIntent ?? []
            let code = intent.contains(.code)
            runs.append(Run(
                text: text,
                code: code,
                strong: intent.contains(.stronglyEmphasized),
                link: run.link,
                segments: run.link != nil ? [] : MessageTextBuilder.segments(text, preceding: precedingTail)
            ))
            if text.count >= TaskRefSyntax.trackerWindow {
                precedingTail = String(text.suffix(TaskRefSyntax.trackerWindow))
            } else {
                precedingTail += text
                if precedingTail.count > TaskRefSyntax.trackerWindow {
                    precedingTail = String(precedingTail.suffix(TaskRefSyntax.trackerWindow))
                }
            }
        }
        runsCache.setObject(Runs(runs), forKey: key)
        return runs
    }

    /// `PlainText.from`, remembered.
    static func plain(_ content: String) -> String {
        let key = content as NSString
        if let hit = plainCache.object(forKey: key) { return hit.text }
        let parts = Self.blocks(content)
        let text: String
        if parts.count == 1, case .text = parts[0] {
            text = inlinePlain(content)
        } else {
            // Headings and tables lose their markers; code blocks keep their line breaks (inline, a fence read as one code span lost them).
            text = MessageBlocks.plainText(parts, inline: inlinePlain)
        }
        plainCache.setObject(Plain(text), forKey: key)
        return text
    }
}

extension MessageMarkup {
    /// List previews: diagrams by their type name.
    fileprivate static func previewPlain(_ blocks: [MessageBlock]) -> String {
        MessageBlocks.plainText(blocks, inline: inlinePlain, diagram: { MermaidKind.detect($0).title })
    }

    fileprivate static func inlinePlain(_ content: String) -> String {
        // Reuse already-parsed runs when cached (avoids a second `AttributedString(markdown:)` parse).
        if let hit = runsCache.object(forKey: content as NSString),
           content.first?.isWhitespace != true,
           content.last?.isWhitespace != true {
            var out = ""
            out.reserveCapacity(content.count)
            for run in hit.runs { out += run.text }
            return out
        }
        let parsed = try? AttributedString(markdown: content, options: options)
        return parsed.map { String($0.characters) } ?? content
    }
}

enum PlainText {
    /// Markdown stripped to its text (previews, VoiceOver, Copy text).
    static func from(_ content: String) -> String {
        MessageMarkup.plain(content)
    }

    /// The file count when `content` is only the body sent for files alone: "[1 attachment]",
    /// "[N attachments]" (ours, `ConversationStore.wireContent`, and the web's
    /// `message.composer.attachmentsOnlyBody`) or "[N 个附件]".
    nonisolated static func attachmentsOnlyCount(_ content: String) -> Int? {
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("["), text.hasSuffix("]") else { return nil }
        let inner = text.dropFirst().dropLast()
        guard let space = inner.firstIndex(of: " "), let count = Int(inner[..<space]), count > 0 else { return nil }
        let word = inner[inner.index(after: space)...]
        return word == "attachment" || word == "attachments" || word == "个附件" ? count : nil
    }

    /// One line for list previews (channel and DM lists, Activity, thread previews, search,
    /// Saved). The files-only body reads without its brackets: "1 attachment", "3 个附件".
    static func preview(_ content: String?) -> String {
        guard let content else { return "" }
        if let count = attachmentsOnlyCount(content) {
            return count == 1
                ? L10n.t("ios_attachment_one_a11y", "1 attachment")
                : L10n.f("ios_attachments_count_a11y", "%1$d attachments", count)
        }
        // §24.6: a quote reply shows its own words, marked as a reply ("↩︎ Quoted message" alone).
        if QuoteReply.hasRef(content) {
            let reply = QuoteReply.replyText(content)
            return "↩\u{FE0E} " + (reply.isEmpty ? L10n.t("ios_quote_empty_excerpt", "Quoted message") : preview(reply))
        }
        // Markers CommonMark leaves as text (bold next to CJK punctuation, a server-cut "**…").
        // A diagram reads as its type name, no brackets (§21.1, Camo b13): "Flowchart".
        let blocks = MessageMarkup.blocks(content)
        let plain = blocks.contains(where: { if case .diagram = $0 { true } else { false } })
            ? MessageMarkup.previewPlain(blocks)
            : from(content)
        var text = plain
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
        if text.hasSuffix("*…") { text = String(text.dropLast(2)) + "…" }
        return text.trimmingCharacters(in: .whitespaces)
    }
}
