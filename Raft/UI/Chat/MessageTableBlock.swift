import CoreText
import Litext
import SwiftUI
import UIKit

/// A table in a message: as wide as its columns need, scrolling sideways inside its border when
/// that is more than the message has. Its cells are Litext labels like the prose around it
/// (chips, links, selection).
struct MessageTableBlock: View {
    let table: MessageTable
    /// The body text's size as drawn; everything in the table is in proportion to it.
    let bodySize: CGFloat
    var mentions: [MessageMention] = []
    var currentUserId: String?
    var channelNames: Set<String> = []
    var taskRefs: TaskRefLookup?
    var artifactChips: ArtifactLinkChips = [:]
    var onActions: (() -> Void)?

    @Environment(\.colorScheme) private var scheme
    @Environment(\.openURL) private var openURL

    var body: some View {
        MessageTableBody(
            table: table,
            cells: cells,
            unit: bodySize / 15,
            dark: scheme == .dark,
            onLink: { openURL($0) },
            onActions: onActions
        )
    }

    private var cells: [[NSAttributedString]] {
        let header = table.header.indices.map { cell(table.header[$0], column: $0, strong: true) }
        let rows = table.rows.map { row in
            row.indices.map { cell(row[$0], column: $0, strong: false) }
        }
        return [header] + rows
    }

    private func cell(_ text: String, column: Int, strong: Bool) -> NSAttributedString {
        let unit = bodySize / 15
        let alignment: NSTextAlignment = switch table.alignments[column] {
        case .leading: .natural
        case .center: .center
        case .trailing: .right
        }
        return LitextMarkup.attributed(
            text,
            mentions: mentions,
            currentUserId: currentUserId,
            channelNames: channelNames,
            taskRefs: taskRefs,
            artifactChips: artifactChips,
            size: 14 * unit,
            leading: 0,
            dark: scheme == .dark,
            style: LitextProseStyle(strong: strong, lineHeight: 20 * unit, alignment: alignment)
        )
    }
}

private struct MessageTableBody: UIViewRepresentable {
    let table: MessageTable
    let cells: [[NSAttributedString]]
    let unit: CGFloat
    let dark: Bool
    let onLink: (URL) -> Void
    let onActions: (() -> Void)?

    func makeUIView(context: Context) -> MessageTableView { MessageTableView() }

    func updateUIView(_ view: MessageTableView, context: Context) {
        view.onLink = onLink
        view.onActions = onActions
        view.show(TableTextLayout.fitting(cells, unit: unit), table: table, dark: dark)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MessageTableView, context: Context) -> CGSize? {
        let size = TableTextLayout.fitting(cells, unit: unit).size
        guard let width = proposal.width, width.isFinite else { return size }
        return CGSize(width: min(size.width, max(width, 0)), height: size.height)
    }
}

// MARK: Layout

/// A table's columns and rows for its cells' text: a column is as wide as its longest cell,
/// from 64 to 200 (in proportion to the text), its text wrapping past that.
@MainActor
final class TableTextLayout {
    static let sidePadding: CGFloat = 12
    static let endPadding: CGFloat = 8
    /// The line to the right of each column and under each row (the last ones are the border).
    static let line: CGFloat = 1

    /// Held: they are the key the layout is kept by.
    let cells: [[NSAttributedString]]
    let unit: CGFloat
    /// Each column's left edge, then the table's right edge; the rows the same way down.
    let columns: [CGFloat]
    let rows: [CGFloat]
    /// How far the text sits under the middle of its line, whose extra height CoreText puts
    /// above the letters: taken back when the cells are placed.
    let textDrop: CGFloat

    var size: CGSize { CGSize(width: columns.last ?? 0, height: rows.last ?? 0) }

    init(_ cells: [[NSAttributedString]], unit: CGFloat) {
        self.cells = cells
        self.unit = unit
        textDrop = max(0, (20 * unit - UIFont.systemFont(ofSize: 14 * unit).lineHeight) / 2)
        let count = cells.first?.count ?? 0
        var columns: [CGFloat] = [0]
        var inner: [CGFloat] = []
        for column in 0..<count {
            let widest = cells.reduce(CGFloat(0)) { max($0, Self.naturalWidth($1[column])) }
            let width = Self.columnWidth(text: widest, unit: unit)
            inner.append(width - 2 * Self.sidePadding)
            columns.append(columns[column] + width + Self.line)
        }
        var rows: [CGFloat] = [0]
        for row in cells {
            var height = 20 * unit
            for (column, text) in row.enumerated() where text.length > 0 {
                height = max(height, Self.height(text, width: inner[column]))
            }
            rows.append(rows[rows.count - 1] + ceil(height) + 2 * Self.endPadding + Self.line)
        }
        self.columns = columns
        self.rows = rows
    }

    nonisolated static func columnWidth(text: CGFloat, unit: CGFloat) -> CGFloat {
        min(max(ceil(text) + 2 * 12, ceil(64 * unit)), ceil(200 * unit))
    }

    /// The width of the cell's longest line, unwrapped.
    private static func naturalWidth(_ text: NSAttributedString) -> CGFloat {
        guard text.length > 0 else { return 0 }
        var widest: CGFloat = 0
        (text.string as NSString).enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: [.byParagraphs, .substringNotRequired]) { _, range, _, _ in
            let line = CTLineCreateWithAttributedString(text.attributedSubstring(from: range))
            widest = max(widest, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
        }
        // A point to spare: a text exactly as wide as its column wrapped by a rounding.
        return widest + 1
    }

    private static func height(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        let setter = CTFramesetterCreateWithAttributedString(text)
        return CTFramesetterSuggestFrameSizeWithConstraints(
            setter, CFRange(location: 0, length: 0), nil, CGSize(width: width, height: .greatestFiniteMagnitude), nil
        ).height
    }

    /// The cell's text, inside its padding.
    func textFrame(row: Int, column: Int) -> CGRect {
        CGRect(
            x: columns[column] + Self.sidePadding,
            y: rows[row] + Self.endPadding,
            width: columns[column + 1] - columns[column] - Self.line - 2 * Self.sidePadding,
            height: rows[row + 1] - rows[row] - Self.line - 2 * Self.endPadding
        )
    }

    func cellFrame(row: Int, column: Int) -> CGRect {
        CGRect(x: columns[column], y: rows[row], width: columns[column + 1] - columns[column], height: rows[row + 1] - rows[row])
    }

    // MARK: Kept

    private final class Key: NSObject {
        let cells: [[NSAttributedString]]
        let unit: CGFloat

        init(cells: [[NSAttributedString]], unit: CGFloat) {
            self.cells = cells
            self.unit = unit
        }

        override var hash: Int {
            var hasher = Hasher()
            hasher.combine(unit)
            hasher.combine(cells.count)
            hasher.combine(cells.last?.last?.string)
            hasher.combine(cells.first?.first?.string)
            return hasher.finalize()
        }

        /// The same strings (`LitextMarkup` keeps them), or equal ones built again.
        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? Key, other.unit == unit, other.cells.count == cells.count else { return false }
            return zip(cells, other.cells).allSatisfy { row, otherRow in
                row.count == otherRow.count && zip(row, otherRow).allSatisfy { $0 === $1 || $0.isEqual(to: $1) }
            }
        }
    }

    private static let cache: NSCache<Key, TableTextLayout> = {
        let cache = NSCache<Key, TableTextLayout>()
        cache.countLimit = 200
        return cache
    }()

    static func clearCache() { cache.removeAllObjects() }

    static func fitting(_ cells: [[NSAttributedString]], unit: CGFloat) -> TableTextLayout {
        let key = Key(cells: cells, unit: unit)
        if let hit = cache.object(forKey: key) { return hit }
        let layout = TableTextLayout(cells, unit: unit)
        cache.setObject(layout, forKey: key)
        return layout
    }
}

// MARK: View

/// The table drawn: the border stays, the cells scroll inside it. Only the cells near the screen
/// have a label.
final class MessageTableView: SideScrollView {
    var onLink: (URL) -> Void = { _ in }
    var onActions: (() -> Void)?

    private struct Place: Hashable {
        var row: Int
        var column: Int
    }

    private struct Cell {
        let label: LitextBodyView
        let coordinator: LitextBodyLabel.Coordinator
        var text: NSAttributedString
    }

    private let canvas = TableCanvas()
    private let headerFill = UIView()
    private let grid = CAShapeLayer()
    private var layout: TableTextLayout?
    private var table: MessageTable?
    private var dark = false
    private var labels: [Place: Cell] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
        layer.borderWidth = TableTextLayout.line
        canvas.addSubview(headerFill)
        canvas.layer.addSublayer(grid)
        addSubview(canvas)
        canvas.accessibilityContainerType = .semanticGroup
        canvas.elements = { [weak self] in self?.accessibleCells() ?? [] }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    func show(_ layout: TableTextLayout, table: MessageTable, dark: Bool) {
        if self.dark != dark || self.layout == nil {
            self.dark = dark
            paint()
        }
        guard layout !== self.layout || table != self.table else { return }
        self.layout = layout
        self.table = table
        UIView.performWithoutAnimation {
            canvas.frame = CGRect(origin: .zero, size: layout.size)
            // Past the ends too: the header's fill reaches the border while the table bounces.
            headerFill.frame = CGRect(x: -500, y: 0, width: layout.size.width + 1000, height: layout.rows.count > 1 ? layout.rows[1] : 0)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        grid.path = Self.lines(layout)
        CATransaction.commit()
        contentSize = layout.size
        canvas.accessibilityLabel = L10n.f("md_table_a11y", "Table, %1$lld rows, %2$lld columns", table.rows.count, table.columnCount)
        canvas.reset()
        setNeedsLayout()
    }

    private func paint() {
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        let hairline = UIColor(Color.raftHairline).resolvedColor(with: traits).cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.borderColor = hairline
        grid.fillColor = hairline
        CATransaction.commit()
        headerFill.backgroundColor = UIColor(Color.raftFill).resolvedColor(with: traits)
    }

    /// The lines between the cells, as one shape: crossing, they do not darken each other.
    private static func lines(_ layout: TableTextLayout) -> CGPath {
        let path = CGMutablePath()
        let line = TableTextLayout.line
        for x in layout.columns.dropFirst().dropLast() {
            path.addRect(CGRect(x: x - line, y: 0, width: line, height: layout.size.height))
        }
        for y in layout.rows.dropFirst().dropLast() {
            path.addRect(CGRect(x: 0, y: y - line, width: layout.size.width, height: line))
        }
        return path
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Narrower content (an edit, a wider screen): not left scrolled past its end.
        let end = max(0, contentSize.width - bounds.width)
        if contentOffset.x > end, !isTracking, !isDecelerating { contentOffset.x = end }
    }

    override func mount(in rect: CGRect) {
        guard let layout else { return }
        let overflow = LitextBodyLabel.overflow(size: 14 * layout.unit)
        var wanted = Set<Place>()
        for row in 0..<(layout.rows.count - 1) where layout.rows[row] < rect.maxY && layout.rows[row + 1] > rect.minY {
            for column in 0..<(layout.columns.count - 1) where layout.columns[column] < rect.maxX && layout.columns[column + 1] > rect.minX {
                let text = layout.cells[row][column]
                guard text.length > 0 else { continue }
                let place = Place(row: row, column: column)
                wanted.insert(place)
                var cell = labels[place] ?? makeCell(text, overflow: overflow)
                if cell.text !== text {
                    cell.label.attributedText = text
                    cell.text = text
                }
                cell.label.topOverflow = overflow.top
                var frame = layout.textFrame(row: row, column: column)
                frame.origin.y -= overflow.top + layout.textDrop
                frame.size.height += overflow.top + overflow.bottom
                if cell.label.frame != frame { cell.label.frame = frame }
                labels[place] = cell
            }
        }
        for (place, cell) in labels where !wanted.contains(place) {
            cell.label.removeFromSuperview()
            labels[place] = nil
        }
    }

    private func makeCell(_ text: NSAttributedString, overflow: (top: CGFloat, bottom: CGFloat)) -> Cell {
        let coordinator = LitextBodyLabel.Coordinator(parent: LitextBodyLabel(
            text: text,
            onLink: { [weak self] in self?.onLink($0) },
            onActions: onActions == nil ? nil : { [weak self] in self?.onActions?() },
            overflow: overflow
        ))
        let label = LitextBodyLabel.makeLabel(coordinator)
        label.attributedText = text
        canvas.addSubview(label)
        return Cell(label: label, coordinator: coordinator, text: text)
    }

    // MARK: VoiceOver

    /// Every cell, mounted or not: its column's name, then its text; a link opens on a double tap.
    private func accessibleCells() -> [Any] {
        guard let layout, let table else { return [] }
        var elements: [Any] = []
        for row in layout.cells.indices {
            for column in layout.cells[row].indices {
                let element = TableCellElement(accessibilityContainer: canvas)
                let name = MessageMarkup.plain(table.header[column])
                let frame = layout.cellFrame(row: row, column: column)
                element.accessibilityFrameInContainerSpace = frame
                element.accessibilityTraits = row == 0 ? .header : .staticText
                if row == 0 {
                    element.accessibilityLabel = name
                } else {
                    let text = MessageMarkup.plain(table.rows[row - 1][column])
                    element.accessibilityLabel = [name, text].filter { !$0.isEmpty }.joined(separator: ", ")
                }
                if let link = Self.link(in: layout.cells[row][column]) {
                    element.accessibilityTraits.insert(.link)
                    element.open = { [weak self] in self?.onLink(link) }
                }
                element.focused = { [weak self] in self?.scrollRectToVisible(frame, animated: false) }
                elements.append(element)
            }
        }
        return elements
    }

    private static func link(in text: NSAttributedString) -> URL? {
        var found: URL?
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            if let url = value as? URL {
                found = url
                stop.pointee = true
            }
        }
        return found
    }
}

/// The table's content; its VoiceOver elements are made when they are first asked for.
private final class TableCanvas: UIView {
    var elements: () -> [Any] = { [] }
    private var made: [Any]?

    func reset() { made = nil }

    override var isAccessibilityElement: Bool {
        get { false }
        set {}
    }

    override var accessibilityElements: [Any]? {
        get {
            if let made { return made }
            let made = elements()
            self.made = made
            return made
        }
        set {}
    }
}

private final class TableCellElement: UIAccessibilityElement {
    var open: (() -> Void)?
    var focused: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        guard let open else { return false }
        open()
        return true
    }

    override func accessibilityElementDidBecomeFocused() {
        focused?()
    }
}
