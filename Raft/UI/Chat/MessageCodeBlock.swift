import CoreText
import Observation
import SwiftUI
import UIKit

// MARK: Wrapping, for every code block

/// A list of messages that measures its rows itself (`LVKChatContainer`).
@MainActor
protocol CodeWrapFollower: AnyObject {
    /// Called before the setting changes; what it returns, right after. `holding`: the block whose
    /// button was tapped, to be kept where it is on screen when it is one of the list's.
    func followCodeWrap(holding block: UIView?) -> @MainActor () -> Void
}

/// Whether code wraps, in every code block at once; remembered on this device.
@MainActor
@Observable
final class CodeWrapPreference {
    static let shared = CodeWrapPreference()
    static let storageKey = "codeBlocksWrap"

    private(set) var wraps: Bool
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let followers = NSHashTable<AnyObject>.weakObjects()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        wraps = defaults.bool(forKey: Self.storageKey)
    }

    func follow(_ list: any CodeWrapFollower) { followers.add(list) }

    func set(_ value: Bool, from block: UIView? = nil) {
        guard value != wraps else { return }
        let settle = followers.allObjects.compactMap { ($0 as? any CodeWrapFollower)?.followCodeWrap(holding: block) }
        wraps = value
        defaults.set(value, forKey: Self.storageKey)
        for step in settle { step() }
    }

    #if DEBUG
    /// The preview screens: not remembered.
    func debugShow(_ value: Bool) { wraps = value }
    #endif
}

// MARK: The block

/// A code block in a message: a rounded box with a thin ring over the message's width; the
/// language as written, the wrap switch and Copy at its top. Long lines scroll sideways inside
/// it, or wrap (`CodeWrapPreference`).
struct MessageCodeBlock: View {
    let code: String
    /// As written after the fence; empty: not shown.
    var language = ""
    /// The body font the block sits in: the code follows its size level and Dynamic Type.
    let font: RaftFont
    var color: Color = .raftTextPrimary

    @State private var copied = false
    @State private var copies = 0
    @State private var block = CodeBlockReference()
    @ScaledMetric(relativeTo: .body) private var dynamicType: CGFloat = 1
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 15

    static let headerHeight: CGFloat = 32

    /// The code's size next to a body drawn at `body` points: 15 to 17.
    nonisolated static func codeSize(body: CGFloat) -> CGFloat { body * 15 / 17 }

    private var size: CGFloat { Self.codeSize(body: font.size * (font.systemScale ?? dynamicType)) }

    var body: some View {
        let wraps = CodeWrapPreference.shared.wraps
        VStack(spacing: 0) {
            header(wraps: wraps)
                // Its touch areas reach over the code.
                .zIndex(1)
            CodeText(code: code, size: size, wraps: wraps, color: UIColor(color), label: label, reference: block)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(Color.raftFill))
        .overlay(shape.strokeBorder(Color.raftHairline, lineWidth: 1).allowsHitTesting(false))
        .accessibilityElement(children: .contain)
        .task(id: copies) {
            guard copies > 0 else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { copied = false }
        }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 8, style: .continuous) }

    private var label: String {
        language.isEmpty
            ? L10n.t("code_block_a11y", "Code")
            : L10n.f("code_block_language_a11y", "%1$@ code", language)
    }

    private func header(wraps: Bool) -> some View {
        HStack(spacing: 0) {
            Text(verbatim: language)
                .font(.custom(RaftFont.mono, size: 12, relativeTo: .caption))
                .foregroundStyle(Color.raftTextTertiary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 12)
                .accessibilityHidden(true)
            wrapButton(wraps: wraps)
            copyButton
        }
        .frame(minHeight: Self.headerHeight)
    }

    private func wrapButton(wraps: Bool) -> some View {
        Button {
            CodeWrapPreference.shared.set(!wraps, from: block.view)
        } label: {
            WrapLinesIcon()
                .stroke(style: StrokeStyle(lineWidth: iconSize * 1.25 / 15, lineCap: .round, lineJoin: .round))
                .foregroundStyle(wraps ? Color.raftTextPrimary : Color.raftTextSecondary)
                .frame(width: iconSize, height: iconSize)
                .frame(width: iconSize + 13, height: iconSize + 9)
                .background {
                    if wraps { RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Self.onFill) }
                }
                .frame(minWidth: 44, minHeight: Self.headerHeight)
                .contentShape(TouchArea())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: Binding(get: { wraps }, set: { CodeWrapPreference.shared.set($0, from: block.view) })) {
                Text(L10n.t("code_wrap_a11y", "Wrap lines"))
            }
        }
        .accessibilityIdentifier("code-wrap")
    }

    private static let onFill = Color(light: Color(hex: 0x141111, alpha: 0.12), dark: Color(hex: 0xFAFAF7, alpha: 0.18))

    private var copyButton: some View {
        Button(action: copy) {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: iconSize))
                .foregroundStyle(copied ? Color.raftTextPrimary : Color.raftTextSecondary)
                .frame(minWidth: 44, minHeight: Self.headerHeight)
                .contentShape(TouchArea())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(L10n.t("common_copy", "Copy")))
        .accessibilityIdentifier("code-copy")
    }

    private func copy() {
        UIPasteboard.general.string = code
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        AccessibilityNotification.Announcement(L10n.t("common_copied", "Copied")).post()
        copied = true
        copies += 1
    }
}

/// 44pt tall around a button drawn in the 32pt header.
private struct TouchArea: Shape {
    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: 0, dy: min(0, (rect.height - 44) / 2)))
    }
}

/// Two lines of text, the second turning back at the end onto a third (no SF Symbol shows it).
/// Drawn in a 15pt box; stroke it 1.25.
struct WrapLinesIcon: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 2.7, y: 3.9))
        path.addLine(to: CGPoint(x: 13.3, y: 3.9))
        path.move(to: CGPoint(x: 2.7, y: 8.1))
        path.addLine(to: CGPoint(x: 11, y: 8.1))
        path.addArc(center: CGPoint(x: 11, y: 10.2), radius: 2.1, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
        path.addLine(to: CGPoint(x: 8.7, y: 12.3))
        path.move(to: CGPoint(x: 10.4, y: 10.6))
        path.addLine(to: CGPoint(x: 8.7, y: 12.3))
        path.addLine(to: CGPoint(x: 10.4, y: 14))
        path.move(to: CGPoint(x: 2.7, y: 12.3))
        path.addLine(to: CGPoint(x: 6, y: 12.3))
        let scale = min(rect.width, rect.height) / 15
        return path.applying(CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: scale, y: scale))
    }
}

/// The block's UIKit view, for the wrap button to say which block to hold still.
@MainActor
final class CodeBlockReference {
    weak var view: UIView?
}

// MARK: The code

private struct CodeText: UIViewRepresentable {
    let code: String
    let size: CGFloat
    let wraps: Bool
    let color: UIColor
    let label: String
    let reference: CodeBlockReference

    func makeUIView(context: Context) -> CodeScrollView {
        let view = CodeScrollView()
        reference.view = view
        return view
    }

    func updateUIView(_ view: CodeScrollView, context: Context) {
        reference.view = view
        view.show(code: code, size: size, wraps: wraps, color: color)
        view.accessibilityLabel = label
        view.accessibilityValue = code
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: CodeScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: CodeTextLayout.fitting(code: code, size: size, width: width, wraps: wraps).blockHeight)
    }
}

/// Code laid out line by line, all lines the same height (whatever fonts its characters fall back
/// to). Unwrapped, a line is as long as it is; wrapped, it keeps its indentation, which is never
/// left alone on a line: a first word too long to follow it is broken instead.
final class CodeTextLayout {
    struct Line {
        /// Nil: a blank line.
        let line: CTLine?
        let width: CGFloat
    }

    static let side: CGFloat = 12
    static let top: CGFloat = 2
    static let bottom: CGFloat = 12

    let lines: [Line]
    let pitch: CGFloat
    /// From a line's top to its baseline.
    let baseline: CGFloat
    /// The longest line.
    let width: CGFloat

    var blockHeight: CGFloat { Self.top + CGFloat(lines.count) * pitch + Self.bottom }

    init(code: String, size: CGFloat, wrapWidth: CGFloat?) {
        let font = Self.font(size)
        pitch = Self.pitch(font)
        baseline = (pitch - font.lineHeight) / 2 + font.ascender
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]
        var lines: [Line] = []
        for source in code.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let text = Self.expandingTabs(source)
            guard text.contains(where: { $0 != " " }) else {
                lines.append(Line(line: nil, width: 0))
                continue
            }
            let attributed = NSAttributedString(string: text, attributes: attributes)
            guard let wrapWidth else {
                lines.append(Self.line(CTLineCreateWithAttributedString(attributed)))
                continue
            }
            let typesetter = CTTypesetterCreateWithAttributedString(attributed)
            for range in Self.ranges(text, typesetter: typesetter, width: max(wrapWidth, 20)) {
                lines.append(Self.line(CTTypesetterCreateLine(typesetter, range)))
            }
        }
        self.lines = lines
        width = lines.reduce(0) { max($0, $1.width) }
    }

    private static func line(_ line: CTLine) -> Line {
        Line(line: line, width: ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))))
    }

    /// Where a line of code is broken at `width`.
    private static func ranges(_ text: String, typesetter: CTTypesetter, width: CGFloat) -> [CFRange] {
        let length = text.utf16.count
        let indent = text.utf16.prefix(while: { $0 == 0x20 }).count
        var ranges: [CFRange] = []
        var start = 0
        while start < length {
            var count = CTTypesetterSuggestLineBreak(typesetter, start, Double(width))
            if start == 0, count <= indent { count = CTTypesetterSuggestClusterBreak(typesetter, 0, Double(width)) }
            count = min(max(count, 1), length - start)
            ranges.append(CFRange(location: start, length: count))
            start += count
        }
        return ranges
    }

    /// Tabs as spaces, to the next multiple of 4 columns.
    static func expandingTabs(_ line: String) -> String {
        guard line.contains("\t") else { return line }
        var result = ""
        var column = 0
        for character in line {
            if character == "\t" {
                let spaces = 4 - column % 4
                result += String(repeating: " ", count: spaces)
                column += spaces
            } else {
                result.append(character)
                column += 1
            }
        }
        return result
    }

    static func font(_ size: CGFloat) -> UIFont {
        UIFont(name: RaftFont.mono, size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// A line's height: the face's own and 3 between lines, in whole points.
    static func pitch(_ font: UIFont) -> CGFloat { (font.lineHeight + 3).rounded() }

    // MARK: Kept

    private final class Key: NSObject {
        let code: String
        let size: CGFloat
        let wrapWidth: CGFloat?
        init(code: String, size: CGFloat, wrapWidth: CGFloat?) {
            self.code = code
            self.size = size
            self.wrapWidth = wrapWidth
        }

        override var hash: Int {
            var hasher = Hasher()
            hasher.combine(code)
            hasher.combine(size)
            hasher.combine(wrapWidth)
            return hasher.finalize()
        }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? Key else { return false }
            return size == other.size && wrapWidth == other.wrapWidth && code == other.code
        }
    }

    @MainActor private static let cache: NSCache<Key, CodeTextLayout> = {
        let cache = NSCache<Key, CodeTextLayout>()
        cache.countLimit = 200
        return cache
    }()

    @MainActor static func clearCache() { cache.removeAllObjects() }

    /// The layout in a block `width` wide: measured and drawn from the same one, kept.
    @MainActor static func fitting(code: String, size: CGFloat, width: CGFloat, wraps: Bool) -> CodeTextLayout {
        let key = Key(code: code, size: size, wrapWidth: wraps ? width - 2 * side : nil)
        if let hit = cache.object(forKey: key) { return hit }
        let layout = CodeTextLayout(code: code, size: size, wrapWidth: key.wrapWidth)
        cache.setObject(layout, forKey: key)
        return layout
    }
}

/// The code under the header: scrolls sideways when a line is longer than the block. Drawn in
/// tiles, only those near the screen that hold text.
final class CodeScrollView: SideScrollView {
    private struct TileKey: Hashable {
        var row: Int
        var column: Int
    }

    private static let tileLines = 24
    private static let tileWidth: CGFloat = 512

    private var code = ""
    private var size: CGFloat = 15
    private var wraps = false
    private var color = UIColor.label
    private var layout: CodeTextLayout?
    private var tiles: [TileKey: CodeTile] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
        layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        isAccessibilityElement = true
        accessibilityTraits = .staticText
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    func show(code: String, size: CGFloat, wraps: Bool, color: UIColor) {
        if color != self.color {
            self.color = color
            for tile in tiles.values { tile.color = color }
        }
        guard code != self.code || size != self.size || wraps != self.wraps || layout == nil else { return }
        if wraps != self.wraps { contentOffset.x = 0 }
        self.code = code
        self.size = size
        self.wraps = wraps
        setNeedsLayout()
    }

    override func layoutSubviews() {
        if bounds.width > 0 {
            let fitting = CodeTextLayout.fitting(code: code, size: size, width: bounds.width, wraps: wraps)
            if fitting !== layout {
                layout = fitting
                for tile in tiles.values { tile.removeFromSuperview() }
                tiles = [:]
            }
            let content = CGSize(width: wraps ? bounds.width : max(bounds.width, fitting.width + 2 * CodeTextLayout.side), height: bounds.height)
            if content != contentSize {
                contentSize = content
                let end = content.width - bounds.width
                if contentOffset.x > end, !isTracking { contentOffset.x = end }
            }
        }
        super.layoutSubviews()
    }

    override func mount(in rect: CGRect) {
        guard let layout, !layout.lines.isEmpty else { return }
        let tileHeight = CGFloat(Self.tileLines) * layout.pitch
        var wanted = Set<TileKey>()
        for row in 0...((layout.lines.count - 1) / Self.tileLines) {
            let first = row * Self.tileLines
            let range = first..<min(first + Self.tileLines, layout.lines.count)
            let y = CodeTextLayout.top + CGFloat(row) * tileHeight
            guard y < rect.maxY, y + tileHeight > rect.minY else { continue }
            let longest = layout.lines[range].reduce(0) { max($0, $1.width) }
            guard longest > 0 else { continue }
            let last = min(CodeTextLayout.side + longest, rect.maxX)
            var column = Int(max(rect.minX, 0) / Self.tileWidth)
            while CGFloat(column) * Self.tileWidth < last {
                let key = TileKey(row: row, column: column)
                wanted.insert(key)
                if tiles[key] == nil {
                    let x = CGFloat(column) * Self.tileWidth
                    let width = min(Self.tileWidth, ceil(CodeTextLayout.side + longest) + 2 - x)
                    let tile = CodeTile(layout: layout, range: range, x: CodeTextLayout.side - x, color: color)
                    tile.frame = CGRect(x: x, y: y, width: width, height: CGFloat(range.count) * layout.pitch)
                    addSubview(tile)
                    tiles[key] = tile
                }
                column += 1
            }
        }
        for (key, tile) in tiles where !wanted.contains(key) {
            tile.removeFromSuperview()
            tiles[key] = nil
        }
    }
}

/// Some lines of the code, from `x` in the tile.
private final class CodeTile: UIView {
    private let layout: CodeTextLayout
    private let range: Range<Int>
    private let x: CGFloat
    var color: UIColor {
        didSet { setNeedsDisplay() }
    }

    init(layout: CodeTextLayout, range: Range<Int>, x: CGFloat, color: UIColor) {
        self.layout = layout
        self.range = range
        self.x = x
        self.color = color
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (tile: CodeTile, _: UITraitCollection) in
            tile.setNeedsDisplay()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.setFillColor(color.resolvedColor(with: traitCollection).cgColor)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for index in range {
            guard let line = layout.lines[index].line else { continue }
            context.textPosition = CGPoint(x: x, y: CGFloat(index - range.lowerBound) * layout.pitch + layout.baseline)
            CTLineDraw(line, context)
        }
    }
}
