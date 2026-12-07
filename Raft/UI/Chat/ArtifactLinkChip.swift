import SwiftUI
import UIKit

// MARK: - Artifact link chips (§18)

/// A bare Artifact link drawn as a chip in message text (§18): the summary's title behind the
/// kind's icon, on `raftArtifactChip` with the ink ring.
struct ArtifactLinkChip: Hashable, Sendable {
    /// The summary title (the id when empty), in full: VoiceOver reads it.
    let fullTitle: String
    let kind: ArtifactKind

    /// §18.2: at most 28 characters (CJK count 2), else cut to 27 and "…".
    var displayTitle: String { Self.truncated(fullTitle) }

    /// `displayTitle` that never breaks inside the chip: spaces are no-break spaces and a word
    /// joiner (U+2060) sits between every two characters.
    var unbreakableTitle: String { Self.unbreakable(displayTitle) }

    var symbol: String { Self.symbol(for: kind) }

    /// "Artifact, <full title>" / "Artifact，<完整标题>".
    var accessibilityLabel: String {
        L10n.f("ios_artifact_chip_a11y", "Artifact, %1$@", fullTitle)
    }

    static let maxUnits = 28

    static func symbol(for kind: ArtifactKind) -> String {
        switch kind {
        case .html: "doc.richtext"
        case .markdown, .text, .pdf: "doc.text"
        case .image: "photo"
        case .video: "video"
        case .csv: "tablecells"
        case .other: "doc"
        }
    }

    static func isWide(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
                 0xA000...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60,
                 0xFFE0...0xFFE6, 0x20000...0x2FFFD, 0x30000...0x3FFFD:
                return true
            default:
                return false
            }
        }
    }

    static func units(_ text: String) -> Int {
        text.reduce(0) { $0 + (isWide($1) ? 2 : 1) }
    }

    static func truncated(_ title: String) -> String {
        guard units(title) > maxUnits else { return title }
        var result = ""
        var used = 0
        for character in title {
            let width = isWide(character) ? 2 : 1
            if used + width > maxUnits - 1 { break }
            result.append(character)
            used += width
        }
        while result.last?.isWhitespace == true { result.removeLast() }
        return result + "…"
    }

    static func unbreakable(_ title: String) -> String {
        var result = ""
        for (index, character) in title.enumerated() {
            if index > 0 { result.append("\u{2060}") }
            result.append(character.isWhitespace ? "\u{00A0}" : character)
        }
        return result
    }
}

/// The chips of one message: by the bare link's text (the URL as written).
typealias ArtifactLinkChips = [String: ArtifactLinkChip]

enum ArtifactLinkChipResolver {
    /// The chips for `text`'s Artifact links whose summary is in (`.ok`): loading, missing,
    /// deleted and failed links stay underlined URLs (§18.1).
    @MainActor static func chips(for text: String, workspace: Workspace?) -> ArtifactLinkChips {
        guard let workspace, workspace.artifactFlags.isArtifactsEnabled, text.contains("http") else { return [:] }
        let appHosts = workspace.artifactFlags.appHosts
        return chips(for: text, appHosts: appHosts) { workspace.artifactSummaries.answer(for: $0) }
    }

    private static let trailingPunctuation: Set<Character> = [".", ",", ";", ":", "!", "?", "'", "\""]

    static func chips(
        for text: String,
        appHosts: Set<String>,
        answer: (ArtifactSummaryRef) -> ArtifactSummaryAnswer?
    ) -> ArtifactLinkChips {
        guard text.contains("://"), let regex = ArtifactLinks.urlRegex else { return [:] }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return [:] }
        let loweredHosts = Set(appHosts.map { $0.lowercased() })
        var result: ArtifactLinkChips = [:]
        for match in matches {
            var candidate = ns.substring(with: match.range)
            while let last = candidate.last, trailingPunctuation.contains(last) { candidate.removeLast() }
            guard !candidate.isEmpty, result[candidate] == nil else { continue }
            guard let target = ArtifactLinks.parseTarget(candidate, appHosts: loweredHosts)
                ?? ArtifactLinks.parseOpenAddress(candidate, appHosts: loweredHosts),
                case .ok(let card)? = answer(target.ref) else { continue }
            let title = card.title.trimmingCharacters(in: .whitespacesAndNewlines)
            result[candidate] = ArtifactLinkChip(fullTitle: title.isEmpty ? target.id : title, kind: card.kind)
        }
        return result
    }

    /// The chip for a Markdown link run: only a bare link (its text is the URL itself).
    static func chip(text: String, link: URL, in chips: ArtifactLinkChips) -> ArtifactLinkChip? {
        guard !chips.isEmpty else { return nil }
        let written = text.trimmingCharacters(in: .whitespaces)
        guard let chip = chips[written] else { return nil }
        guard written == link.absoluteString || URL(string: written) == link else { return nil }
        return chip
    }

    /// `content` as VoiceOver reads it: each chip's link as "Artifact, <title>".
    static func spoken(_ content: String, chips: ArtifactLinkChips) -> String {
        var result = content
        for (url, chip) in chips.sorted(by: { $0.key.count > $1.key.count }) {
            result = result.replacingOccurrences(of: url, with: chip.accessibilityLabel)
        }
        return result
    }
}
