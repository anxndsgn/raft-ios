import SwiftUI
import UIKit

// MARK: Quote replies in the stream (§24)

extension Color {
    /// The quote bar (§24.2 / §24.9): `raftStone`, its dark form #636360.
    static let raftQuoteBar = Color(light: Color(hex: 0xC0B9B1), dark: Color(hex: 0x636360))
}

/// What a conversation page lends its rows' quotes: the jump, the author's face, the composer.
struct QuoteActions {
    /// Tap on a resolved quote block: `quote` from the message `fromMessageId`.
    var jump: @MainActor (_ quote: ResolvedQuote, _ fromMessageId: String) -> Void = { _, _ in }
    /// The quoted author's avatar (from the original when it is loaded).
    var persona: @MainActor (ResolvedQuote) -> Persona = { Persona.human(id: "", name: $0.author.name) }
    /// "· 2 images" after the time, when the original is loaded and has files.
    var attachmentSuffix: @MainActor (ResolvedQuote) -> String? = { _ in nil }
    /// A passage selected in a message's text: quoted in the composer. Nil where quoting is off.
    var quoteSelection: (@MainActor (_ messageId: String, _ text: String) -> Void)?
    /// The message's `resolvedQuotes` are being fetched (it came over the socket).
    var isHydrating: @MainActor (_ messageId: String) -> Bool = { _ in false }
}

/// One message's quote data, for its body.
struct MessageQuotes: Equatable {
    var messageId: String?
    var resolved: [String: ResolvedQuote]?
}

extension EnvironmentValues {
    @Entry var quoteActions: QuoteActions? = nil
    @Entry var messageQuotes: MessageQuotes? = nil
}

/// The message body with its quote blocks (§24.1 / §24.9): quote replies and plain `>` quotes as
/// SwiftUI blocks, the text between them as the Litext body (`LitextMessageText`). A body with
/// neither is exactly the Litext body.
struct QuotedMessageBody: View {
    let content: String
    var mentions: [MessageMention] = []
    var currentUserId: String?
    var channelNames: Set<String> = []
    var taskRefs: TaskRefLookup?
    var artifactChips: ArtifactLinkChips = [:]

    @Environment(\.messageQuotes) private var quotes
    @Environment(\.quoteActions) private var actions
    @Environment(\.messageCollapse) private var collapse
    @AppStorage(MessageTextSize.storageKey) private var level: MessageTextSize = defaultMessageTextSize
    @ScaledMetric(relativeTo: .body) private var scaledBody: CGFloat = 17
    @ScaledMetric(relativeTo: .body) private var bodyLeading: CGFloat = 5

    var body: some View {
        let segments = QuoteDisplay.segments(content)
        if segments.count == 1, case .text = segments[0] {
            text(content)
        } else {
            // §23 with quotes: one fold over the whole body; its texts don't fold on their own.
            CollapsibleBody(font: level.bodyFont(scale: scaledBody / 17), leading: bodyLeading) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                    switch segment {
                    case .text(let text):
                        self.text(text).environment(\.messageCollapse, nil)
                    case .quote(let block):
                        quoteBlock(block).collapseBlock(.solid, active: collapse != nil)
                    case .plain(let lines):
                        PlainQuoteBlock(
                            lines: lines,
                            mentions: mentions,
                            currentUserId: currentUserId,
                            channelNames: channelNames,
                            taskRefs: taskRefs,
                            artifactChips: artifactChips
                        ).quoteBlockFrame().collapseBlock(.solid, active: collapse != nil)
                    }
                }
            }
            // Leading quote: 4 under the name row (the body's own 2 + 2).
            .padding(.top, Self.startsWithText(segments) ? 0 : 2)
        }
    }

    private static func startsWithText(_ segments: [QuoteDisplay.Segment]) -> Bool {
        if case .text = segments.first { return true }
        return false
    }

    private func text(_ text: String) -> some View {
        LitextMessageText(
            content: text,
            mentions: mentions,
            currentUserId: currentUserId,
            channelNames: channelNames,
            taskRefs: taskRefs,
            artifactChips: artifactChips
        )
        .environment(\.quoteSelectionMessageId, quotes?.messageId)
    }

    @ViewBuilder private func quoteBlock(_ block: QuoteReply.Block) -> some View {
        if let resolved = quotes?.resolved?[String(block.blockIndex)] {
            QuoteReplyBlock(
                excerpt: block.excerpt,
                state: .resolved(resolved, persona: actions?.persona(resolved) ?? .human(id: "", name: resolved.author.name), suffix: actions?.attachmentSuffix(resolved)),
                action: {
                    guard let id = quotes?.messageId, !LVKRowLift.justLifted else { return }
                    if resolved.isPartial { QuotePassage.shared.show(messageId: resolved.messageId, excerpt: block.excerpt) }
                    actions?.jump(resolved, id)
                }
            )
            .quoteBlockFrame()
        } else if let id = quotes?.messageId, actions?.isHydrating(id) == true {
            // Resolving (a socket message): the header a skeleton, not a button.
            QuoteReplyBlock(excerpt: block.excerpt, state: .loading, action: nil)
                .quoteBlockFrame()
        } else {
            // Degraded: the bar and the excerpt, no header, not a button; `msg=` hidden.
            PlainQuoteBlock(
                lines: block.excerpt.components(separatedBy: "\n").map { .init(depth: 1, text: QuoteDisplay.unquoted($0)) },
                degraded: true,
                mentions: mentions,
                currentUserId: currentUserId,
                channelNames: channelNames,
                taskRefs: taskRefs,
                artifactChips: artifactChips
            )
                .quoteBlockFrame()
        }
    }
}

extension EnvironmentValues {
    /// The message a text selection's Quote would quote (`LitextBodyLabel`).
    @Entry var quoteSelectionMessageId: String? = nil
}

/// A body split for display: text, quote replies, plain quotes.
enum QuoteDisplay {
    enum Segment: Equatable {
        case text(String)
        case quote(QuoteReply.Block)
        case plain([QuoteReply.PlainLine])
    }

    private final class Box: NSObject {
        let segments: [Segment]
        init(_ segments: [Segment]) { self.segments = segments }
    }

    nonisolated(unsafe) private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 1000
        return cache
    }()

    static func clearCache() {
        cache.removeAllObjects()
    }

    /// Whether the body may hold a quote at all (the fast path skips everything else).
    static func mayQuote(_ content: String) -> Bool {
        content.contains("msg=") || content.contains("\n>") || content.hasPrefix(">") || content.contains("\n >") || content.contains("\n  >") || content.contains("\n   >")
    }

    static func segments(_ content: String) -> [Segment] {
        guard mayQuote(content) else { return [.text(content)] }
        let key = content as NSString
        if let hit = cache.object(forKey: key) { return hit.segments }
        var out: [Segment] = []
        for segment in QuoteReply.segments(content) {
            switch segment {
            case .quote(let block): out.append(.quote(block))
            case .text(let text): out.append(contentsOf: plainSplit(text))
            }
        }
        if out.isEmpty || (out.count == 1 && { if case .text = out[0] { true } else { false } }()) { out = [.text(content)] }
        cache.setObject(Box(out), forKey: key)
        return out
    }

    /// Text with its plain `>` blocks (outside fenced code) taken out.
    static func plainSplit(_ text: String) -> [Segment] {
        var out: [Segment] = []
        var prose: [String] = []
        var quote: [String] = []
        var fence: MessageBlocks.Fence?

        func flushProse() {
            let joined = prose.joined(separator: "\n")
            if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(.text(joined)) }
            prose = []
        }
        func flushQuote() {
            guard !quote.isEmpty else { return }
            flushProse()
            out.append(.plain(QuoteReply.plainQuoteLines(quote)))
            quote = []
        }

        for line in QuoteReply.lines(text) {
            if let open = fence {
                prose.append(line)
                if MessageBlocks.closingFence(line, opening: open) != nil { fence = nil }
                continue
            }
            if QuoteReply.blockquoteInner(line) != nil {
                quote.append(line)
                continue
            }
            flushQuote()
            if let open = MessageBlocks.fence(line), open.indent <= 3 { fence = open }
            prose.append(line)
        }
        flushQuote()
        flushProse()
        return out
    }

    /// An excerpt line shown as plain text: a leading `> ` dropped (no second level, §24.1.6).
    static func unquoted(_ line: String) -> String {
        QuoteReply.blockquoteInner(line) ?? line
    }

    // MARK: Excerpt text (§24.2)

    /// Bare links without `https://`, a long one folded in its middle: `host/…/last/`.
    static func shortLink(_ link: String) -> String {
        var text = link
        for scheme in ["https://", "http://"] where text.lowercased().hasPrefix(scheme) {
            text = String(text.dropFirst(scheme.count))
        }
        guard text.count > 32 else { return text }
        let trailingSlash = text.hasSuffix("/")
        let parts = text.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 3, let host = parts.first, let last = parts.last else { return text }
        return "\(host)/…/\(last)\(trailingSlash ? "/" : "")"
    }

    nonisolated(unsafe) private static let urlPattern = try! NSRegularExpression(pattern: #"https?://[^\s<>()]+"#, options: [.caseInsensitive])
    nonisolated(unsafe) private static let mentionPattern = try! NSRegularExpression(pattern: #"(?<![\w@])@[\w.\-]+"#)

    /// The excerpt as shown: bold and @mentions semibold, everything else flat text.
    static func excerpt(_ excerpt: String, size: CGFloat, weight: Font.Weight = .regular) -> AttributedString {
        let source = excerpt.components(separatedBy: "\n").map(unquoted).joined(separator: "\n")
        var result = AttributedString()
        for run in MessageMarkup.runs(source) {
            var piece = run.text
            if let link = run.link, piece == link.absoluteString { piece = shortLink(piece) }
            piece = shortenLinks(piece)
            var part = AttributedString(piece)
            part.font = .system(size: size, weight: run.strong ? .semibold : weight)
            for range in mentionRanges(in: part, text: piece) {
                part[range].font = .system(size: size, weight: .semibold)
            }
            result += part
        }
        return result
    }

    static func shortenLinks(_ text: String) -> String {
        let ns = text as NSString
        let matches = urlPattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var out = text
        for match in matches.reversed() {
            guard let range = Range(match.range, in: out) else { continue }
            out.replaceSubrange(range, with: shortLink(String(out[range])))
        }
        return out
    }

    private static func mentionRanges(in attributed: AttributedString, text: String) -> [Range<AttributedString.Index>] {
        let ns = text as NSString
        return mentionPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            guard let range = Range(match.range, in: text),
                  let lower = AttributedString.Index(range.lowerBound, within: attributed),
                  let upper = AttributedString.Index(range.upperBound, within: attributed) else { return nil }
            return lower..<upper
        }
    }

    /// Today `19:00`; this year `Nov 27 · 19:00`; before `Oct 3, 2025` (the web's
    /// `formatShortDateTime().replace(",", " ·")`).
    static func time(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return RaftFormat.clock(date) }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return monthDay.string(from: date) + " · " + RaftFormat.clock(date)
        }
        return fullDay.string(from: date)
    }

    nonisolated(unsafe) private static let monthDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter
    }()
    nonisolated(unsafe) private static let fullDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("yMMMd")
        return formatter
    }()

    /// `1 image` / `3 images` / `1 file` / `3 attachments`.
    static func attachmentSuffix(_ attachments: [MessageAttachment]) -> String? {
        guard !attachments.isEmpty else { return nil }
        let count = attachments.count
        if attachments.allSatisfy(\.isImage) {
            return L10n.f("ios_quote_images", "%1$d images", count)
        }
        if count == 1 { return L10n.t("ios_quote_one_file", "1 file") }
        return L10n.f("ios_quote_attachments", "%1$d attachments", count)
    }

    /// The excerpt as VoiceOver reads it: one line, at most 120 characters.
    static func spokenExcerpt(_ excerpt: String) -> String {
        let plain = PlainText.from(excerpt.components(separatedBy: "\n").map(unquoted).joined(separator: " "))
        let folded = QuoteReply.foldOneLine(plain)
        if folded.isEmpty { return L10n.t("ios_quote_empty_excerpt", "Quoted message") }
        return folded.count > 120 ? String(folded.prefix(120)) + "…" : folded
    }

    /// "Quote from wenyi: …" for each quote block, then the plain quotes (the row's label).
    static func spokenQuotes(_ content: String, resolved: [String: ResolvedQuote]?) -> [String] {
        guard mayQuote(content) else { return [] }
        return segments(content).compactMap { segment in
            switch segment {
            case .text: return nil
            case .quote(let block):
                if let quote = resolved?[String(block.blockIndex)] {
                    return L10n.f("ios_quote_block_a11y", "Quote from %1$@: %2$@", quote.author.name, spokenExcerpt(block.excerpt))
                }
                return L10n.f("ios_quote_plain_a11y", "Quote: %1$@", spokenExcerpt(block.excerpt))
            case .plain:
                // Read with the reply's text (`QuoteReply.replyText` keeps plain quotes).
                return nil
            }
        }
    }
}

/// The yellow quote sticker (§24.2): 16×16 `raftYellow`, ink ring, a Space Grotesk Bold “; the
/// die-cut ring in dark. Decoration: hidden from VoiceOver.
struct QuoteSticker: View {
    var side: CGFloat = 16

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        shape
            .fill(Color.raftYellow)
            .overlay(shape.strokeBorder(Color.raftInk, lineWidth: RaftLine.ink))
            .overlay {
                Text(verbatim: "\u{201C}")
                    .font(.custom(RaftFont.bold, fixedSize: 17 * side / 16))
                    .foregroundStyle(Color.raftInk)
                    // Only the marks' shape shows: the glyph's baseline sits low in the box.
                    .offset(y: 4 * side / 16)
            }
            .clipShape(shape)
            .frame(width: side, height: side)
            .dieCut(radius: 4)
            .accessibilityHidden(true)
    }
}

/// The quote's bar: 3pt, r1.5, 2 in from the block's top and bottom.
private struct QuoteBar: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
            .fill(Color.raftQuoteBar)
            .frame(width: 3)
            .padding(.vertical, 2)
    }
}

/// A quote reply block (§24.2–24.4): bar, the sticker + avatar + name + time header, the excerpt
/// (3 lines). A button to the original when resolved; the header a skeleton while it resolves.
struct QuoteReplyBlock: View {
    enum State {
        case resolved(ResolvedQuote, persona: Persona, suffix: String?)
        case loading
    }

    let excerpt: String
    let state: State
    let action: (() -> Void)?

    @AppStorage(MessageTextSize.storageKey) private var level: MessageTextSize = defaultMessageTextSize
    @ScaledMetric(relativeTo: .body) private var scaledBody: CGFloat = 17
    @ScaledMetric(relativeTo: .footnote) private var smallLeading: CGFloat = 3
    @ScaledMetric(relativeTo: .footnote) private var avatarSide: CGFloat = 16

    private var excerptSize: CGFloat {
        let font = level.bodyFont(scale: scaledBody / 17)
        return font.size * (font.systemScale ?? 1) * 15 / 17
    }

    var body: some View {
        Button(action: { action?() }) {
            content
        }
        .buttonStyle(QuotePressStyle())
        .disabled(action == nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityHint(action == nil ? Text(verbatim: "") : Text(L10n.t("ios_quote_jump_hint", "Jumps to the original message")))
        .accessibilityAddTraits(action == nil ? [] : .isButton)
    }

    private var label: String {
        let spoken = QuoteDisplay.spokenExcerpt(excerpt)
        if case .resolved(let quote, _, _) = state {
            return L10n.f("ios_quote_block_a11y", "Quote from %1$@: %2$@", quote.author.name, spoken)
        }
        return L10n.f("ios_quote_plain_a11y", "Quote: %1$@", spoken)
    }

    private var content: some View {
        HStack(alignment: .top, spacing: 10) {
            QuoteBar()
            VStack(alignment: .leading, spacing: 2) {
                header
                excerptText
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(EdgeInsets(top: 2, leading: 0, bottom: 4, trailing: 4))
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var header: some View {
        switch state {
        case .resolved(let quote, let persona, let suffix):
            HStack(alignment: .center, spacing: 6) {
                QuoteSticker()
                AvatarView(persona: persona, size: .xs, maxSide: avatarSide)
                Text(verbatim: quote.author.name)
                    .font(.custom(RaftFont.semibold, size: 13, relativeTo: .footnote))
                    .foregroundStyle(Color.raftTextPrimary)
                    .lineLimit(1)
                if let date = quote.createdDate {
                    (Text(verbatim: QuoteDisplay.time(date))
                        .font(.custom(RaftFont.mono, size: 11, relativeTo: .caption2))
                     + Text(verbatim: suffix.map { " · " + $0 } ?? "")
                        .font(.system(size: 12)))
                        .foregroundStyle(Color.raftTextTertiary)
                        .lineLimit(1)
                        .layoutPriority(-1)
                }
            }
            .frame(minHeight: 18)
        case .loading:
            HStack(alignment: .center, spacing: 6) {
                RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.raftSkeleton).frame(width: 16, height: 16)
                Capsule().fill(Color.raftSkeleton).frame(width: 72, height: 10)
            }
            .frame(minHeight: 18)
        }
    }

    @ViewBuilder private var excerptText: some View {
        if excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text(L10n.t("ios_quote_empty_excerpt", "Quoted message"))
                .font(.system(size: excerptSize))
                .foregroundStyle(Color.raftTextTertiary)
        } else {
            Text(QuoteDisplay.excerpt(excerpt, size: excerptSize))
                .foregroundStyle(Color.raftTextSecondary)
                .lineSpacing(smallLeading)
                .lineLimit(3)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Pressed: ink 6% (white 6% in dark) over the whole block, r6, no scale.
private struct QuotePressStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(configuration.isPressed ? (scheme == .dark ? Color.white.opacity(0.06) : Color.raftInk.opacity(0.06)) : .clear)
            )
    }
}

/// A plain Markdown quote (§24.9) or a degraded quote reply: a bar per level (3 at most), 12
/// to the text, body size, secondary.
struct PlainQuoteBlock: View {
    let lines: [QuoteReply.PlainLine]
    var degraded = false
    var mentions: [MessageMention] = []
    var currentUserId: String?
    var channelNames: Set<String> = []
    var taskRefs: TaskRefLookup?
    var artifactChips: ArtifactLinkChips = [:]

    var body: some View {
        let groups = Self.groups(lines)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                HStack(alignment: .top, spacing: 0) {
                    ForEach(0..<group.depth, id: \.self) { _ in
                        QuoteBar().padding(.trailing, 12)
                    }
                    MessageText(
                        content: group.text,
                        mentions: mentions,
                        currentUserId: currentUserId,
                        channelNames: channelNames,
                        color: .raftTextSecondary,
                        taskRefs: taskRefs,
                        linkColor: .raftTextPrimary,
                        artifactChips: artifactChips
                    )
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: L10n.f("ios_quote_plain_a11y", "Quote: %1$@", QuoteDisplay.spokenExcerpt(lines.map(\.text).joined(separator: "\n")))))
    }

    /// Consecutive lines of one depth, as one text.
    static func groups(_ lines: [QuoteReply.PlainLine]) -> [(depth: Int, text: String)] {
        var out: [(depth: Int, text: String)] = []
        for line in lines {
            if let last = out.last, last.depth == line.depth {
                out[out.count - 1].text += "\n" + line.text
            } else {
                out.append((line.depth, line.text))
            }
        }
        return out.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

// MARK: Composer (§24.5, 137)

/// The quote over the composer's text: bar + 8 + sticker, name / one line of excerpt; ✕.
struct ComposerQuoteBar: View {
    let quote: ComposerQuote
    let open: () -> Void
    let remove: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 0) {
            Button(action: open) {
                HStack(alignment: .center, spacing: 8) {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Color.raftQuoteBar)
                        .frame(width: 3)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            QuoteSticker()
                            Text(verbatim: quote.authorName)
                                .font(.custom(RaftFont.semibold, size: 13, relativeTo: .footnote))
                                .foregroundStyle(Color.raftTextPrimary)
                                .lineLimit(1)
                        }
                        Text(verbatim: QuoteDisplay.shortenLinks(QuoteReply.foldOneLine(PlainText.from(quote.excerpt))))
                            .font(.system(size: 14))
                            .foregroundStyle(Color.raftTextSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: L10n.f("ios_quote_composer_a11y", "Quoting %1$@: %2$@", quote.authorName, QuoteDisplay.spokenExcerpt(quote.excerpt))))
            .accessibilityHint(Text(L10n.t("ios_quote_jump_hint", "Jumps to the original message")))
            .accessibilityAddTraits(.isButton)

            Button(action: remove) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.raftTextSecondary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(scheme == .dark ? Color.white.opacity(0.12) : Color.raftInk.opacity(0.08)))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(L10n.t("ios_quote_remove", "Remove quote")))
        }
        .frame(minHeight: 40)
    }
}

// MARK: Back to reply (§24.3)

/// The glass capsule over the composer after a quote's jump: back to the reply.
struct BackToReplyButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down")
                    .font(.system(size: 15, weight: .semibold))
                Text(L10n.t("ios_quote_back_to_reply", "Back to reply"))
                    .font(.custom(RaftFont.semibold, size: 14, relativeTo: .subheadline))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .frame(height: 36)
            .contentShape(Capsule())
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("back-to-reply")
    }
}

/// The reply a quote's jump left (§24.3): Back to reply goes there, for 8s.
struct QuoteReturn: Equatable {
    let entryId: String
    let token = UUID()

    static let lifetime: Duration = .seconds(8)

    /// Out after its lifetime, or once the list is more than a screen from where the jump
    /// left it (§24.3: "the user scrolls more than a screen").
    @MainActor static func waitOut(_ lvk: LVKChatController, reply entryId: String) async {
        let step = Duration.milliseconds(200)
        var left = lifetime
        // Measured from where the jump's spring comes to rest.
        var start = lvk.screenPosition(of: entryId)
        for _ in 0..<5 {
            try? await Task.sleep(for: step)
            left -= step
            let now = lvk.screenPosition(of: entryId)
            if let a = start, let b = now, abs(a.offset - b.offset) < 0.5 { break }
            start = now
        }
        while left > .zero {
            try? await Task.sleep(for: step)
            left -= step
            if let start, let now = lvk.screenPosition(of: entryId), Self.movedAScreen(from: start.offset, to: now.offset, screen: now.screen) { return }
        }
    }

    static func movedAScreen(from: CGFloat, to: CGFloat, screen: CGFloat) -> Bool {
        screen > 0 && abs(to - from) > screen
    }
}


// MARK: Passage highlight (§24.3)

/// A partial quote's passage in the original, after a jump: `raftYellow@62%` behind the text of
/// the excerpt's first line, 1.4s, then faded out over 0.8s (2.2s in all). Not found: only the
/// row's flash. Uses per-message `@Observable` entries so highlighting one message never
/// invalidates sibling message rows.
@MainActor
final class QuotePassage {
    static let shared = QuotePassage()

    @MainActor
    @Observable
    final class Entry {
        var needle: String?
    }

    struct Current: Equatable {
        let messageId: String
        let needle: String
        let token = UUID()
    }

    private(set) var current: Current?
    private var entries: [String: Entry] = [:]

    private func entry(for messageId: String) -> Entry {
        if let existing = entries[messageId] { return existing }
        let created = Entry()
        entries[messageId] = created
        return created
    }

    func show(messageId: String, excerpt: String) {
        guard let needle = Self.needle(excerpt) else { return }
        if let prev = current, prev.messageId != messageId {
            entries[prev.messageId]?.needle = nil
        }
        let shown = Current(messageId: messageId, needle: needle)
        current = shown
        entry(for: messageId).needle = needle
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(UIAccessibility.isReduceMotionEnabled ? 2200 : 1400))
            guard let self, self.current == shown else { return }
            self.current = nil
            self.entries[messageId]?.needle = nil
        }
    }

    func needle(for messageId: String?) -> String? {
        guard let messageId else { return nil }
        return entry(for: messageId).needle
    }

    /// The excerpt's first non-blank line, trimmed.
    nonisolated static func needle(_ excerpt: String) -> String? {
        excerpt.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }
}

// MARK: Long press on a quote (§24.5)

extension View {
    /// The block's frame in its list row: a long press starting on it offers no Quote.
    func quoteBlockFrame() -> some View { modifier(QuoteBlockFrame()) }
}

private struct QuoteBlockFrame: ViewModifier {
    @Environment(\.lvkRowLift) private var rowLift
    @State private var key = UUID()

    func body(content: Content) -> some View {
        if let rowLift {
            content
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(LVKRowLift.space)) } action: { rowLift.quoteFrames[key] = $0 }
                .onDisappear { rowLift.quoteFrames[key] = nil }
        } else {
            content
        }
    }
}
