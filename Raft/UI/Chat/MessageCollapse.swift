import CoreText
import Observation
import os
import SwiftUI
import UIKit

// MARK: Collapse long messages (spec §23)

/// The setting, the numbers (§23.2) and where a long message's body is cut (§23.4).
enum MessageCollapse {
    /// `@AppStorage` key; this device only, off by default (§23.1).
    static let storageKey = "collapseLongMessages"

    /// Lines shown at most when folded (XIN 6435: 10).
    static let maxLines = 10
    /// Lines shown at least, however large the text (§23.2).
    static let minLines = 4
    /// A message folds only when it hides at least this many lines (fold above N + 3 lines).
    static let hiddenLinesAtLeast = 3
    /// The window height share the folded body may take (§23.2).
    static let windowShare: CGFloat = 0.4
    /// The fade at the cut, in lines (§23.3: 1.6 L, 40pt at the default size).
    static let fadeLines: CGFloat = 1.6
    /// The gap between body blocks (`LitextMessageText`'s stack).
    static let blockGap: CGFloat = 8

    /// N: the lines shown folded, `clamp(⌊0.4 × window ÷ L⌋, 4, 10)`.
    static func visibleLines(windowHeight: CGFloat, lineHeight: CGFloat) -> Int {
        guard lineHeight > 0, windowHeight > 0 else { return maxLines }
        let fit = Int((windowShare * windowHeight / lineHeight).rounded(.down))
        return min(max(fit, minLines), maxLines)
    }

    /// The trigger: a body taller than (N + 3) × L folds.
    static func threshold(lines: Int, lineHeight: CGFloat) -> CGFloat {
        CGFloat(lines + hiddenLinesAtLeast) * lineHeight
    }

    /// Whether a body `height` tall folds (before the block rules, `cut`).
    static func exceeds(height: CGFloat, lines: Int, lineHeight: CGFloat) -> Bool {
        height > threshold(lines: lines, lineHeight: lineHeight) + 0.5
    }

    /// Lines in a plain text body of `height` (rounded to the nearest line).
    static func lineCount(height: CGFloat, lineHeight: CGFloat) -> Int {
        guard lineHeight > 0 else { return 0 }
        return Int((height / lineHeight).rounded())
    }

    /// A body block as laid out: where it starts, how tall it is, how it may be cut.
    struct Block: Equatable {
        enum Kind: Equatable {
            /// Prose, quotes, lists: cut anywhere.
            case text
            /// A code block: cut through, as long as `minVisible` of it shows (its top padding
            /// and three lines), else hidden whole.
            case code(minVisible: CGFloat)
            /// A diagram card, an image, a table: never cut through.
            case solid
        }

        var kind: Kind
        var y: CGFloat
        var height: CGFloat
        /// A text block's lines, top to bottom, from the block's top (none: not known).
        var lines: [ClosedRange<CGFloat>] = []
        /// The space above it (`MessageBlocks.gap`): a cut over the block goes there.
        var gapAbove: CGFloat = MessageCollapse.blockGap

        var maxY: CGFloat { y + height }
    }

    /// Where the body is cut (its visible height), or nil when the message does not fold.
    /// §23.2 trigger, then §23.4: a code block keeps at least `minVisible` above the cut or is
    /// hidden whole; a solid block is never cut through; moved up so far that under 4 lines
    /// show, the block shows whole instead, and with under 3 lines after it nothing folds.
    static func cut(blocks: [Block], fullHeight: CGFloat, lines: Int, lineHeight L: CGFloat) -> CGFloat? {
        cut(blocks: blocks, fullHeight: fullHeight, lines: lines, lineHeight: L, textLines: nil)
    }

    /// `cut`, a text block's lines asked for (`textLines`, by block index) only for the block the
    /// cut lands in and only when the block has none set: one Core Text layout per fold at most.
    static func cut(
        blocks: [Block], fullHeight: CGFloat, lines: Int, lineHeight L: CGFloat,
        textLines: ((Int) -> [ClosedRange<CGFloat>])?
    ) -> CGFloat? {
        guard L > 0, exceeds(height: fullHeight, lines: lines, lineHeight: L) else { return nil }
        var cut = CGFloat(lines) * L
        if let block = blocks.first(where: { $0.y < cut - 0.5 && $0.maxY > cut + 0.5 }) {
            switch block.kind {
            case .text:
                break
            case .code(let minVisible):
                if cut - block.y < minVisible {
                    cut = block.y - block.gapAbove
                    if cut < CGFloat(minLines) * L { cut = min(block.y + minVisible, block.maxY) }
                }
            case .solid:
                // §23.4 #2/#3: never inside a card — 8 above its top, else (under 4 lines left
                // above) the card whole and the cut 8 below it.
                cut = block.y - block.gapAbove
                if cut < CGFloat(minLines) * L { cut = block.maxY + blockGap }
            }
        }
        // In a text block, a cut in the space between lines (a paragraph break) goes up to the
        // last line's bottom: the fade lies on text, not on blank space.
        if let index = blocks.firstIndex(where: { $0.y < cut - 0.5 && $0.maxY > cut + 0.5 }), blocks[index].kind == .text {
            var block = blocks[index]
            if block.lines.isEmpty, let textLines { block.lines = textLines(index) }
            if !block.lines.isEmpty { cut = snapToText(cut, block: block) }
        }
        cut = max(cut, 0)
        // Folding must hide at least 3 lines, or it is not worth a tap.
        guard fullHeight - cut >= CGFloat(hiddenLinesAtLeast) * L - 0.5, cut > 0 else { return nil }
        return cut
    }

    /// Whether the fold's fade is drawn at `cut`: not when the cut is the gap next to a card,
    /// image or table (the fade would wash out its bottom edge; there is only blank there).
    static func fades(blocks: [Block], cut: CGFloat) -> Bool {
        !blocks.contains { block in
            guard block.kind == .solid else { return false }
            let below = cut - block.maxY
            let above = block.y - cut
            return (below >= -0.5 && below <= blockGap + 0.5) || (above >= -0.5 && above <= blockGap + 0.5)
        }
    }

    /// The cut moved up out of the space between a text block's lines (see `cut`).
    static func snapToText(_ cut: CGFloat, block: Block) -> CGFloat {
        let local = cut - block.y
        if block.lines.contains(where: { $0.lowerBound < local - 0.5 && $0.upperBound > local + 0.5 }) { return cut }
        guard let above = block.lines.last(where: { $0.upperBound <= local + 0.5 }) else { return cut }
        return block.y + above.upperBound
    }

    /// A text's lines laid out by Core Text at `width` (as the Litext label draws it): each line's
    /// top and bottom from the text's top.
    static func lineRanges(_ text: NSAttributedString, width: CGFloat) -> [ClosedRange<CGFloat>] {
        guard width > 0, width.isFinite, text.length > 0 else { return [] }
        #if RAFT_PERF
        if Thread.isMainThread { MainActor.assumeIsolated { PerfMonitor.count("collapse_lines") } }
        #endif
        let setter = CTFramesetterCreateWithAttributedString(text)
        let height: CGFloat = 100_000
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: CGRect(x: 0, y: 0, width: width, height: height), transform: nil), nil)
        guard let lines = CTFrameGetLines(frame) as? [CTLine], !lines.isEmpty else { return [] }
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        var ranges: [ClosedRange<CGFloat>] = []
        let string = text.string as NSString
        for (line, origin) in zip(lines, origins) {
            // An empty line (a blank line between paragraphs) is space, not text.
            let range = CTLineGetStringRange(line)
            let content = string.substring(with: NSRange(location: range.location, length: range.length))
            if content.allSatisfy({ $0.isWhitespace }) { continue }
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            let top = height - origin.y - ascent
            let bottom = height - origin.y + descent
            if bottom > top { ranges.append(top...bottom) }
        }
        return ranges
    }

    /// What a text block's lines are kept by: the message, the block's text, the width and the
    /// body size (the lines are a pure function of these).
    struct LinesKey: Hashable {
        var id: String
        var text: String
        var width: CGFloat
        var fontSize: CGFloat
    }

    private final class LinesKeyBox: NSObject {
        let key: LinesKey
        init(_ key: LinesKey) { self.key = key }
        override var hash: Int { key.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? LinesKeyBox)?.key == key }
    }

    private final class LinesBox {
        let lines: [ClosedRange<CGFloat>]
        init(_ lines: [ClosedRange<CGFloat>]) { self.lines = lines }
    }

    /// Shared by the drawn rows and the list's off-screen sizer (`LVKChatList.measure`).
    nonisolated(unsafe) private static let linesCache: NSCache<LinesKeyBox, LinesBox> = {
        let cache = NSCache<LinesKeyBox, LinesBox>()
        cache.countLimit = 2000
        return cache
    }()

    private static let lineLayoutsLock = OSAllocatedUnfairLock(initialState: 0)

    /// Counts Core Text layouts (`lineRanges` calls through the cache), for tests.
    static var lineLayouts: Int {
        get { lineLayoutsLock.withLock { $0 } }
        set { lineLayoutsLock.withLock { $0 = newValue } }
    }

    /// `lineRanges`, kept by `key` (laid out once per message block, width and size).
    static func cachedLineRanges(_ key: LinesKey, _ text: () -> NSAttributedString) -> [ClosedRange<CGFloat>] {
        let box = LinesKeyBox(key)
        if let hit = linesCache.object(forKey: box) { return hit.lines }
        lineLayoutsLock.withLock { $0 += 1 }
        let lines = lineRanges(text(), width: key.width)
        linesCache.setObject(LinesBox(lines), forKey: box)
        return lines
    }

    static func clearLinesCache() { linesCache.removeAllObjects() }

    @MainActor private static var lineHeights: [CGFloat: CGFloat] = [:]

    /// L: the body font's line height plus the body leading (both already scaled).
    @MainActor
    static func lineHeight(fontSize: CGFloat, leading: CGFloat) -> CGFloat {
        if let cached = lineHeights[fontSize] { return cached + leading }
        let height = UIFont.systemFont(ofSize: fontSize).lineHeight
        lineHeights[fontSize] = height
        return height + leading
    }

    @MainActor private static weak var heightWindow: UIWindow?

    /// The height of the window the app shows in (the foreground scene's). The window is found
    /// once and read again while it stays the key window of an active scene.
    @MainActor
    static func windowHeight() -> CGFloat {
        if let window = heightWindow, window.isKeyWindow, window.windowScene?.activationState == .foregroundActive {
            return window.bounds.height
        }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        if let window = scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first {
            heightWindow = window.isKeyWindow ? window : nil
            return window.bounds.height
        }
        return scene?.screen.bounds.height ?? 874
    }
}

/// Long messages opened this run (§23.7): at most `limit`, the least recently opened dropped.
/// Also which shown messages fold (`foldable`), for VoiceOver's value and actions.
///
/// Observed per message (`Entry`): a row reading its own state is not invalidated when another
/// message is opened or measured (build 14: every visible row re-rendered on each insert).
@MainActor
final class MessageCollapseStore {
    static let limit = 500

    @MainActor
    @Observable
    final class Entry {
        var expanded = false
        var foldable = false
    }

    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    /// Opened messages (not observed; rows read `isExpanded`).
    private(set) var expanded: Set<String> = []
    /// Messages whose body is taller than the trigger at the width shown (not observed; rows read
    /// `isFoldable`).
    private(set) var foldable: Set<String> = []
    /// Thread-safe mirror of the non-observed measurement cache and current foldable set so
    /// `CollapsibleBodyLayout` can call `recordMeasured` from any thread without trapping on
    /// `MainActor.assumeIsolated` under SwiftUI async rendering (iOS 27+).
    private struct MeasuredState: Sendable {
        var measured: [String: Bool] = [:]
        var foldable: Set<String> = []
    }

    private let measuredLock = OSAllocatedUnfairLock(initialState: MeasuredState())

    private func entry(_ id: String) -> Entry {
        if let entry = entries[id] { return entry }
        let entry = Entry()
        entry.expanded = expanded.contains(id)
        entry.foldable = foldable.contains(id)
        entries[id] = entry
        return entry
    }

    func isExpanded(_ id: String) -> Bool { entry(id).expanded }

    /// Observed: the row is invalidated when this message's foldability is recorded.
    func isFoldable(_ id: String) -> Bool { entry(id).foldable }

    /// Whether the body folds as last measured (nil: not measured yet); observes this id only.
    func measuredFoldable(_ id: String) -> Bool? {
        let observed = entry(id).foldable
        let recorded = measuredLock.withLock { $0.measured[id] }
        return recorded ?? (observed ? true : nil)
    }

    func expand(_ id: String) {
        if expanded.contains(id) {
            order.removeAll { $0 == id }
        } else {
            expanded.insert(id)
            entry(id).expanded = true
        }
        order.append(id)
        while order.count > Self.limit {
            let dropped = order.removeFirst()
            expanded.remove(dropped)
            entries[dropped]?.expanded = false
        }
    }

    func collapse(_ id: String) {
        expanded.remove(id)
        order.removeAll { $0 == id }
        if entries[id]?.expanded == true { entries[id]?.expanded = false }
    }

    /// Recorded by the layout during its pass (not observed, thread-safe). True when the observed
    /// flag differs, and the layout should post `setFoldable` on the main queue after the pass.
    nonisolated func recordMeasured(_ id: String, _ value: Bool) -> Bool {
        measuredLock.withLock { state in
            state.measured[id] = value
            return state.foldable.contains(id) != value
        }
    }

    /// Called by the layout on the main queue after its pass (not during it), on a change only.
    func setFoldable(_ id: String, _ value: Bool) {
        guard foldable.contains(id) != value else { return }
        if value { foldable.insert(id) } else { foldable.remove(id) }
        measuredLock.withLock { state in
            if value { state.foldable.insert(id) } else { state.foldable.remove(id) }
        }
        entry(id).foldable = value
    }
}

/// What a message body needs to fold (set by `MessageRowView`); none: the body never folds.
struct MessageCollapseContext {
    var id: String
    /// Folded (not opened this run).
    var folded: Bool
    /// Show less is offered once opened (not on this device's own sends, §23.8).
    var offersLess: Bool
    var toggle: () -> Void
    var store: MessageCollapseStore
}

extension EnvironmentValues {
    @Entry var messageCollapse: MessageCollapseContext? = nil
}

// MARK: Layout

/// The folded body's state for its mask (written by `CollapsibleBodyLayout`, read by
/// `CollapseFadeMask` in the same pass). Thread-safe for SwiftUI async rendering (iOS 27+).
final class CollapseLayoutBox: Sendable {
    private let storage = OSAllocatedUnfairLock<CGFloat?>(initialState: nil)

    var fadeBottom: CGFloat? {
        get { storage.withLock { $0 } }
        set { storage.withLock { $0 = newValue } }
    }
}

private struct CollapseBlockKey: LayoutValueKey {
    static let defaultValue = MessageCollapse.Block.Kind.text
}

/// A text block's lines at a width (`MessageCollapse.lineRanges`).
private struct CollapseLinesKey: LayoutValueKey {
    static let defaultValue: CollapseLines? = nil
}

/// The space above a block (`MessageBlocks.gap`); nil: `blockGap`, none above the first.
private struct CollapseGapKey: LayoutValueKey {
    static let defaultValue: CGFloat? = nil
}

/// Thread-safe wrapper for the layout-time line-range callback.
struct CollapseLines: Sendable {
    let compute: @Sendable (CGFloat) -> [ClosedRange<CGFloat>]
}

/// Immutable `NSAttributedString` carrier so `CollapseTextLines` never captures `@MainActor`
/// view state in a layout closure.
private struct AttributedStringBox: @unchecked Sendable {
    let value: NSAttributedString
}

/// A text block's lines for the fold, laid out once per message block, width and size
/// (`MessageCollapse.cachedLineRanges`).
struct CollapseTextLines {
    var id: String
    var text: String
    var fontSize: CGFloat
    var attributed: NSAttributedString

    var compute: @Sendable (CGFloat) -> [ClosedRange<CGFloat>] {
        let id = id, text = text, size = fontSize, box = AttributedStringBox(value: attributed)
        return { width in
            MessageCollapse.cachedLineRanges(.init(id: id, text: text, width: width, fontSize: size)) { box.value }
        }
    }
}

/// A body block's kind for the cut, and its clip (it is shown only as tall as it is offered).
struct CollapseBlockModifier: ViewModifier {
    var kind: MessageCollapse.Block.Kind
    var lines: (@Sendable (CGFloat) -> [ClosedRange<CGFloat>])?
    var gap: CGFloat?

    func body(content: Content) -> some View {
        TopClipLayout { content }
            .clipShape(OpenTopClip())
            .layoutValue(key: CollapseBlockKey.self, value: kind)
            .layoutValue(key: CollapseLinesKey.self, value: lines.map(CollapseLines.init))
            .layoutValue(key: CollapseGapKey.self, value: gap)
    }
}

/// Its child at its full height, reported only as tall as offered (cut at the bottom).
/// The child is measured once per width (`sizeThatFits`, then `placeSubviews`, reuse it).
private struct TopClipLayout: Layout {
    struct Cache {
        var width: CGFloat??
        var size: CGSize = .zero
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    private func full(_ child: LayoutSubview, width: CGFloat?, cache: inout Cache) -> CGSize {
        if let cached = cache.width, cached == width { return cache.size }
        let size = child.sizeThatFits(ProposedViewSize(width: width, height: nil))
        cache.width = .some(width)
        cache.size = size
        return size
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let full = full(child, width: proposal.width, cache: &cache)
        return CGSize(width: full.width, height: min(full.height, proposal.height ?? full.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        guard let child = subviews.first else { return }
        let full = full(child, width: bounds.width, cache: &cache)
        child.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: full.height))
    }
}

/// Cuts at the bottom only: what the body draws above its first line and to the sides (emoji,
/// chips, `LitextBodyLabel`'s overflow) is kept.
private struct OpenTopClip: Shape {
    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX - 40, y: rect.minY - 40, width: rect.width + 80, height: rect.height + 40))
    }
}

/// The body's blocks stacked 8 apart (as the plain stack) and, when the message folds, cut at
/// `MessageCollapse.cut`; the last subview is the Show more / Show less control, under the
/// body. Measured once: the full height and the cut come from one `sizeThatFits` (§23.14).
struct CollapsibleBodyLayout: Layout {
    var id: String
    var folded: Bool
    var offersLess: Bool
    var lineHeight: CGFloat
    var lines: Int
    var controlHeight: CGFloat
    var box: CollapseLayoutBox
    var store: MessageCollapseStore?

    struct Plan {
        var width: CGFloat
        var sizes: [CGSize]
        var ys: [CGFloat]
        var full: CGFloat
        var cut: CGFloat?
        var fades = true
    }

    /// The last plan, by the width asked (`sizeThatFits` and `placeSubviews` of one pass share
    /// it; SwiftUI makes a new cache when the subviews change).
    struct Cache {
        var width: CGFloat??
        var plan: Plan?
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    private func plan(width: CGFloat?, subviews: Subviews, cache: inout Cache) -> Plan {
        if let cached = cache.width, cached == width, let plan = cache.plan { return plan }
        let plan = plan(width: width, subviews: subviews)
        cache.width = .some(width)
        cache.plan = plan
        if let store, let width, width.isFinite, width > 0 {
            let id = id, foldable = plan.cut != nil
            if store.recordMeasured(id, foldable) {
                // Recorded on the main queue after this pass (never trapping if laid out elsewhere).
                DispatchQueue.main.async { MainActor.assumeIsolated { store.setFoldable(id, foldable) } }
            }
        }
        return plan
    }

    private func plan(width: CGFloat?, subviews: Subviews) -> Plan {
        #if RAFT_PERF
        if Thread.isMainThread { MainActor.assumeIsolated { PerfMonitor.count("collapse_plan") } }
        #endif
        let blocks = subviews.dropLast()
        var sizes: [CGSize] = []
        var ys: [CGFloat] = []
        var y: CGFloat = 0
        var models: [MessageCollapse.Block] = []
        var w: CGFloat = 0
        for (index, block) in blocks.enumerated() {
            let size = block.sizeThatFits(ProposedViewSize(width: width, height: nil))
            let gap = block[CollapseGapKey.self] ?? (index > 0 ? MessageCollapse.blockGap : 0)
            y += gap
            sizes.append(size)
            ys.append(y)
            models.append(.init(kind: block[CollapseBlockKey.self], y: y, height: size.height, gapAbove: gap))
            y += size.height
            w = max(w, size.width)
        }
        // Lines only for the text block the cut lands in (one Core Text layout, cached).
        let cut = MessageCollapse.cut(blocks: models, fullHeight: y, lines: lines, lineHeight: lineHeight) { index in
            let block = blocks[blocks.startIndex + index]
            return block[CollapseLinesKey.self].map { $0.compute(width ?? sizes[index].width) } ?? []
        }
        return Plan(width: width ?? w, sizes: sizes, ys: ys, full: y, cut: cut, fades: cut.map { MessageCollapse.fades(blocks: models, cut: $0) } ?? true)
    }

    private func shownHeight(_ plan: Plan) -> (body: CGFloat, control: Bool) {
        guard let cut = plan.cut else { return (plan.full, false) }
        return folded ? (cut, true) : (plan.full, offersLess)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let plan = plan(width: proposal.width, subviews: subviews, cache: &cache)
        let shown = shownHeight(plan)
        return CGSize(width: plan.width, height: shown.body + (shown.control ? controlHeight : 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let plan = plan(width: bounds.width, subviews: subviews, cache: &cache)
        let shown = shownHeight(plan)
        let isFolded = plan.cut != nil && folded
        for (index, block) in subviews.dropLast().enumerated() {
            let full = plan.sizes[index].height
            let height = isFolded ? min(max(shown.body - plan.ys[index], 0), full) : full
            block.place(
                at: CGPoint(x: bounds.minX, y: bounds.minY + plan.ys[index]),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: height)
            )
        }
        if let control = subviews.last {
            control.place(
                at: CGPoint(x: bounds.minX, y: bounds.minY + shown.body),
                anchor: .topLeading,
                proposal: shown.control ? ProposedViewSize(width: bounds.width, height: controlHeight) : .zero
            )
        }
        box.fadeBottom = isFolded && plan.fades ? shown.body : nil
    }
}

/// The fade at the cut (§23.3): an opacity mask, opaque down to F above the cut, clear at the
/// cut, opaque again under it (the control). Not folded: opaque, except past the body's
/// bounds (a hidden control's text).
struct CollapseFadeMask: View {
    var box: CollapseLayoutBox
    var fade: CGFloat

    var body: some View {
        CollapseFadeMaskLayout(box: box, fade: fade) {
            Color.black
            LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
            Color.black
        }
    }
}

private struct CollapseFadeMaskLayout: Layout {
    /// Past the largest text size's overflow above the first line.
    static let reach: CGFloat = 24

    var box: CollapseLayoutBox
    var fade: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let cut = box.fadeBottom.map { min(max($0, 0), bounds.height) }
        let top = cut.map { max($0 - fade, 0) } ?? bounds.height
        let bottom = cut ?? bounds.height
        // Above the band (and the whole body, unfolded): opaque, from above the body, where the
        // first line's chips and emoji reach (`LitextBodyLabel.overflow`).
        let above = Self.reach
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.minY - above), anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: top + above))
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + top), anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: bottom - top))
        subviews[2].place(at: CGPoint(x: bounds.minX, y: bounds.minY + bottom), anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: bounds.height - bottom))
    }
}

/// Show more / Show less (§23.5): plain text, SG SemiBold 15 ink, left on the body column, its
/// row 32 tall, its touch area reaching 12 up into the fade and 8 to the sides. No haptic.
struct CollapseControl: View {
    var folded: Bool
    var toggle: () -> Void
    @ScaledMetric(relativeTo: .subheadline) private var reach: CGFloat = 12

    var body: some View {
        Button(action: toggle) {
            Text(folded ? L10n.t("ios_message_show_more", "Show more") : L10n.t("ios_message_show_less", "Show less"))
                .raftFont(.buttonLabelSmall)
                .foregroundStyle(Color.raftTextPrimary)
                .frame(maxHeight: .infinity)
                .contentShape(ReachShape(top: reach, side: 8))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHidden(true)
        .accessibilityIdentifier(folded ? "message-show-more" : "message-show-less")
    }
}

private struct ReachShape: Shape {
    var top: CGFloat
    var side: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX - side, y: rect.minY - top, width: rect.width + 2 * side, height: rect.height + top))
    }
}

/// The body blocks of `LitextMessageText` folded when the row asks (`messageCollapse`); else
/// the plain stack, as before.
struct CollapsibleBody<Content: View>: View {
    var font: RaftFont
    var leading: CGFloat
    /// Between the blocks when the body never folds; 0 where the blocks bring their own gaps
    /// (`collapseBlock(gap:)`).
    var spacing: CGFloat = MessageCollapse.blockGap
    @ViewBuilder var content: () -> Content

    @Environment(\.messageCollapse) private var collapse
    @ScaledMetric(relativeTo: .subheadline) private var controlHeight: CGFloat = 32
    @State private var box = CollapseLayoutBox()

    var body: some View {
        if let collapse {
            let measured = collapse.store.measuredFoldable(collapse.id)
            let masked = collapse.folded && measured != false
            let size = font.size * (font.systemScale ?? 1)
            let L = MessageCollapse.lineHeight(fontSize: size, leading: leading)
            CollapsibleBodyLayout(
                id: collapse.id,
                folded: collapse.folded,
                offersLess: collapse.offersLess,
                lineHeight: L,
                lines: MessageCollapse.visibleLines(windowHeight: MessageCollapse.windowHeight(), lineHeight: L),
                controlHeight: controlHeight,
                box: box,
                store: collapse.store
            ) {
                content()
                // Unmasked, a hidden control (proposed zero) is not drawn past the body.
                CollapseControl(folded: collapse.folded, toggle: collapse.toggle)
                    .opacity(masked || (measured == true && collapse.offersLess) ? 1 : 0)
            }
            // The mask (an offscreen pass) only where the fold's fade can be drawn: folded, and
            // not known to be short (build 15: it was on every body with the setting on).
            .modifier(CollapseMaskModifier(active: masked, box: box, fade: MessageCollapse.fadeLines * L))
        } else {
            VStack(alignment: .leading, spacing: spacing) { content() }
        }
    }
}

private struct CollapseMaskModifier: ViewModifier {
    var active: Bool
    var box: CollapseLayoutBox
    var fade: CGFloat

    func body(content: Content) -> some View {
        if active {
            content.mask { CollapseFadeMask(box: box, fade: fade) }
        } else {
            content
        }
    }
}

extension View {
    /// A body block's kind for the fold's cut; only applied inside a folding body. `gap`: the
    /// space above it, in either body (nil: the stack's own spacing).
    @ViewBuilder func collapseBlock(_ kind: MessageCollapse.Block.Kind, active: Bool, lines: CollapseTextLines? = nil, gap: CGFloat? = nil) -> some View {
        if active { modifier(CollapseBlockModifier(kind: kind, lines: lines?.compute, gap: gap)) } else { padding(.top, gap ?? 0) }
    }
}
