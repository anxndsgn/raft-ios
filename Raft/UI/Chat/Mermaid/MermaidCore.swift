import CryptoKit
import Foundation
import UIKit

// MARK: - Mermaid diagrams in messages (§21): the pure parts (detection, keys, layout math).

/// The kind of diagram a ```` ```mermaid ```` block draws, read on the Swift side from the
/// source's first keyword (§21.4) so the title row can show before Pele answers.
enum MermaidKind: String, Equatable, Sendable, CaseIterable {
    case flowchart, sequence, classDiagram, state, er, gantt, pie, mindmap, timeline, gitGraph, journey
    case requirement, c4, architecture, block, xychart, quadrant, radar, treemap, kanban, swimlane, other

    /// From the source: skips a `---` frontmatter, `%%` comments and `%%{init}%%` directives, and
    /// reads the first word of the first line left.
    static func detect(_ source: String) -> MermaidKind {
        var lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")[...]
        // Frontmatter.
        if let first = lines.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
           first.trimmingCharacters(in: .whitespaces) == "---" {
            lines = lines.drop(while: { $0.trimmingCharacters(in: .whitespaces) != "---" }).dropFirst()
            if let close = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
                lines = lines[(close + 1)...]
            }
        }
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("%%") { continue }
            let word = trimmed.prefix(while: { !$0.isWhitespace && $0 != ";" && $0 != ":" }).lowercased()
            return kind(forKeyword: word)
        }
        return .other
    }

    static func kind(forKeyword word: String) -> MermaidKind {
        switch word {
        case "flowchart", "graph", "flowchart-elk": .flowchart
        case "sequencediagram": .sequence
        case "classdiagram", "classdiagram-v2": .classDiagram
        case "statediagram", "statediagram-v2": .state
        case "erdiagram": .er
        case "gantt": .gantt
        case "pie": .pie
        case "mindmap": .mindmap
        case "timeline": .timeline
        case "gitgraph": .gitGraph
        case "journey": .journey
        case "requirementdiagram", "requirement": .requirement
        case "c4context", "c4container", "c4component", "c4dynamic", "c4deployment": .c4
        case "architecture-beta", "architecture": .architecture
        case "block-beta", "block": .block
        case "xychart-beta", "xychart": .xychart
        case "quadrantchart": .quadrant
        case "radar-beta", "radar": .radar
        case "treemap-beta", "treemap": .treemap
        case "kanban": .kanban
        case "swimlane": .swimlane
        default: .other
        }
    }

    /// The type name (Camo's final copy, b13).
    var title: String {
        switch self {
        case .flowchart, .swimlane: L10n.t("ios_mermaid_type_flowchart", "Flowchart")
        case .sequence: L10n.t("ios_mermaid_type_sequence", "Sequence diagram")
        case .classDiagram: L10n.t("ios_mermaid_type_class", "Class diagram")
        case .state: L10n.t("ios_mermaid_type_state", "State diagram")
        case .er: L10n.t("ios_mermaid_type_er", "ER diagram")
        case .gantt: L10n.t("ios_mermaid_type_gantt", "Gantt chart")
        case .pie: L10n.t("ios_mermaid_type_pie", "Pie chart")
        case .mindmap: L10n.t("ios_mermaid_type_mindmap", "Mind map")
        case .timeline: L10n.t("ios_mermaid_type_timeline", "Timeline")
        case .gitGraph: L10n.t("ios_mermaid_type_gitgraph", "Git graph")
        case .journey: L10n.t("ios_mermaid_type_journey", "User journey")
        default: L10n.t("ios_mermaid_type_other", "Diagram")
        }
    }

    /// Lower-case English for export file names (`flowchart-20261128-0912.png`).
    var fileStem: String {
        switch self {
        case .classDiagram: "class"
        case .other: "diagram"
        default: rawValue.lowercased()
        }
    }

    /// §21.16.
    var symbol: String {
        switch self {
        case .flowchart, .swimlane: "flowchart"
        case .sequence: "arrow.left.arrow.right"
        case .classDiagram, .er, .requirement, .c4, .architecture, .block: "square.stack.3d.up"
        case .state: "circle.circle"
        case .gantt, .timeline: "chart.bar.doc.horizontal"
        case .pie: "chart.pie"
        case .xychart, .quadrant, .radar: "chart.xyaxis.line"
        case .gitGraph: "arrow.triangle.branch"
        case .mindmap, .treemap: "point.3.connected.trianglepath.dotted"
        case .journey, .kanban, .other: "rectangle.connected.to.line.below"
        }
    }

    /// The VoiceOver label (§21.14): type + size, or type + accTitle.
    func accessibilityLabel(count: Int?, accTitle: String?) -> String {
        if let accTitle, !accTitle.isEmpty { return title + ", " + accTitle }
        guard let count, count > 0 else { return title }
        switch self {
        case .flowchart:
            // Plural variants in the String Catalog (1 node / %lld nodes).
            let format = NSLocalizedString("ios_mermaid_a11y_flowchart_nodes", value: "Flowchart, %lld nodes", comment: "")
            return String.localizedStringWithFormat(format, Int64(count))
        case .sequence:
            let format = NSLocalizedString("ios_mermaid_a11y_sequence_participants", value: "Sequence diagram, %lld participants", comment: "")
            return String.localizedStringWithFormat(format, Int64(count))
        default:
            return title
        }
    }
}

/// Why a block falls back to its code (§21.8).
enum MermaidFailure: Equatable, Sendable {
    case syntax(line: Int?)
    case unsupported
    case tooLarge

    /// Pele's `PeleError.code` and `line` (0: none).
    init(code: String, line: Int) {
        switch code {
        case "unsupported-diagram": self = .unsupported
        case "limit": self = .tooLarge
        default: self = .syntax(line: line > 0 ? line : nil)
        }
    }

    var note: String {
        switch self {
        case .syntax(let line?): L10n.f("ios_mermaid_error_line", "Couldn’t draw this diagram · Line %1$d", line)
        case .syntax(nil): L10n.t("ios_mermaid_error", "Couldn’t draw this diagram")
        case .unsupported: L10n.t("ios_mermaid_unsupported", "Can’t show this diagram type")
        case .tooLarge: L10n.t("ios_mermaid_too_large", "This diagram is too large to show")
        }
    }
}

enum MermaidAppearance: String, Sendable, Hashable {
    case light, dark
}

/// Cache keys (§21.2). The size key ignores the theme (colours never change the layout); the image
/// key adds it.
struct MermaidKey: Hashable, Sendable {
    let sourceHash: String
    let fontSize: CGFloat
    let maxWidth: CGFloat

    init(source: String, fontSize: CGFloat, maxWidth: CGFloat) {
        self.sourceHash = Self.hash(source)
        // Rounded to the pixel so tiny float noise from layout does not miss the cache.
        self.fontSize = (fontSize * 2).rounded() / 2
        self.maxWidth = maxWidth.rounded(.down)
    }

    nonisolated(unsafe) private static let hashCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 500
        return cache
    }()

    static func hash(_ source: String) -> String {
        let ns = source as NSString
        if let hit = hashCache.object(forKey: ns) { return hit as String }
        let digest = SHA256.hash(data: Data(source.utf8))
        let hexChars: [UInt8] = Array("0123456789abcdef".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(64)
        for byte in digest {
            out.append(hexChars[Int(byte >> 4)])
            out.append(hexChars[Int(byte & 0x0F)])
        }
        let result = String(decoding: out, as: UTF8.self)
        hashCache.setObject(result as NSString, forKey: ns)
        return result
    }

    var sizeKey: String { "\(sourceHash)-f\(Self.number(fontSize))-w\(Self.number(maxWidth))" }

    func imageKey(_ appearance: MermaidAppearance, clipHeight: CGFloat) -> String {
        "\(sizeKey)-\(appearance.rawValue)-h\(Self.number(clipHeight.rounded(.up)))"
    }

    private static func number(_ value: CGFloat) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", Double(value))
    }
}

/// What the layout gave for a key (kept on disk).
struct MermaidMetrics: Codable, Equatable, Sendable {
    var width: CGFloat
    var height: CGFloat
    var type: String
    var count: Int
    var accTitle: String?
    var accDescr: String?
}

/// The diagram's place in the card (§21.5, §21.6).
struct MermaidFit: Equatable {
    /// The diagram's scale in the card: 1, or down to `minScale` when Pele's layout is wider.
    var scale: CGFloat
    /// The image's on-screen size (after the scale and the caps).
    var displaySize: CGSize
    /// Cut on the right (still too wide at `minScale`).
    var clipsRight: Bool
    /// Cut at the bottom (taller than the cap).
    var clipsBottom: Bool

    var isCapped: Bool { clipsRight || clipsBottom }

    static let minScale: CGFloat = 0.75

    /// `size`: Pele's width/height; `innerWidth`: the card's image area (card − 24); `maxHeight`: H.
    static func fit(size: CGSize, innerWidth: CGFloat, maxHeight: CGFloat) -> MermaidFit {
        guard size.width > 0, size.height > 0, innerWidth > 0 else {
            return MermaidFit(scale: 1, displaySize: .zero, clipsRight: false, clipsBottom: false)
        }
        var scale: CGFloat = 1
        if size.width > innerWidth { scale = max(minScale, innerWidth / size.width) }
        let scaledWidth = size.width * scale
        let scaledHeight = size.height * scale
        let clipsRight = scaledWidth > innerWidth + 0.5
        let clipsBottom = scaledHeight > maxHeight + 0.5
        return MermaidFit(
            scale: scale,
            displaySize: CGSize(width: min(scaledWidth, innerWidth), height: min(scaledHeight, maxHeight)),
            clipsRight: clipsRight,
            clipsBottom: clipsBottom
        )
    }

    /// H = clamp(320, 0.5 × window height, 480).
    static func maxHeight(windowHeight: CGFloat) -> CGFloat {
        min(480, max(320, (windowHeight * 0.5).rounded(.down)))
    }

    /// First sight, size unknown (§21.7): min(H, 60 + 56 × lines with an arrow).
    static func estimatedHeight(source: String, maxHeight: CGFloat) -> CGFloat {
        let rows = source.components(separatedBy: "\n").filter { $0.contains("-->") || $0.contains("->>") }.count
        return min(maxHeight, 60 + 56 * CGFloat(max(1, rows)))
    }

    /// The labels' size (§21.14): body − 1, times Dynamic Type, at most 22.
    static func fontSize(bodySize: CGFloat, dynamicTypeScale: CGFloat) -> CGFloat {
        min(22, (bodySize - 1) * dynamicTypeScale)
    }

    /// Export (§21.12): 3×, 24pt margin, longest side ≤ 4096px.
    static func exportScale(size: CGSize, margin: CGFloat = 24, preferred: CGFloat = 3, maxPixels: CGFloat = 4096) -> CGFloat {
        let longest = max(size.width, size.height) + 2 * margin
        guard longest > 0 else { return preferred }
        return min(preferred, maxPixels / longest)
    }
}

/// Mermaid sources above this are not rendered (§21.8, Rafto's limit).
let mermaidSourceLimit = 20_000

extension MessageBlock {
    /// ```` ```mermaid ```` (any case) — the info strings that draw a diagram once the fence closes.
    static func isMermaid(info: String) -> Bool { info.lowercased() == "mermaid" }
}
