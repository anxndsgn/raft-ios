import CoreText
import Litext
import SwiftUI
import UIKit

// MARK: The message body in Litext (LVK spike)

extension EnvironmentValues {
    /// The ListViewKit stream (`LVKChatList`): message bodies are Litext labels (partial
    /// selection, copy, links), and the row leaves long presses on the text to the label's
    /// selection (the list row's own long press opens the actions menu elsewhere on the row).
    @Entry var litextMessageBody = false
}

extension EnvironmentValues {
    /// VoiceOver reads the message block by block (`MessageRowView`): it has headings, tables or
    /// code, so each block says what it is. Else the row reads the body as one text.
    @Entry var readsByBlock = false
}

/// How a prose block's text is set (`LitextMarkup`): the body, a heading, a table's cell.
struct LitextProseStyle: Hashable {
    /// All of it bold.
    var strong = false
    /// Every line exactly this tall; nil: the face's own, `leading` between lines.
    var lineHeight: CGFloat?
    var alignment: NSTextAlignment = .natural

    static var body: LitextProseStyle { LitextProseStyle() }
}

/// A heading's text next to a body `body` points large, in the design's proportions: 20/26,
/// 17/24, then 15/22 to a 15pt body.
struct HeadingMetrics: Equatable {
    var size: CGFloat
    var lineHeight: CGFloat

    init(level: Int, body: CGFloat) {
        let (size, line): (CGFloat, CGFloat) = switch level {
        case 1: (20, 26)
        case 2: (17, 24)
        default: (15, 22)
        }
        self.size = size * body / 15
        lineHeight = line * body / 15
    }
}

/// `MessageText` drawn with Litext: prose blocks and headings as selectable `TextLabelView`s,
/// tables as `MessageTableBlock`, code blocks as the SwiftUI `MessageCodeBlock`.
struct LitextMessageText: View {
    let content: String
    var mentions: [MessageMention] = []
    var currentUserId: String?
    var channelNames: Set<String> = []
    var taskRefs: TaskRefLookup?
    /// Bare Artifact links drawn as chips (§18), by the link as written.
    var artifactChips: ArtifactLinkChips = [:]

    @Environment(\.colorScheme) private var scheme
    @Environment(\.openURL) private var openURL
    /// The row's actions menu (`LVKRowLift`), offered in the text selection menu.
    @Environment(\.lvkRowLift) private var rowLift
    @AppStorage(MessageTextSize.storageKey) private var level: MessageTextSize = defaultMessageTextSize
    @ScaledMetric(relativeTo: .body) private var scaledBody: CGFloat = 17
    @ScaledMetric(relativeTo: .body) private var bodyLeading: CGFloat = 5
    /// §23: the row's fold (nil: never folds).
    @Environment(\.messageCollapse) private var collapse
    /// §24.3: the message these blocks belong to, for a partial quote's passage highlight.
    @Environment(\.quoteSelectionMessageId) private var messageId
    @Environment(\.readsByBlock) private var readsByBlock

    /// §23.4: a code block cut through shows its header and three lines of code.
    @MainActor private static var codeMinVisibles: [CGFloat: CGFloat] = [:]

    private func codeMinVisible(_ font: RaftFont) -> CGFloat {
        let size = MessageCodeBlock.codeSize(body: font.size * (font.systemScale ?? 1))
        if let cached = Self.codeMinVisibles[size] { return cached }
        let value = Self.measureCodeMinVisible(size)
        Self.codeMinVisibles[size] = value
        return value
    }

    private static func measureCodeMinVisible(_ size: CGFloat) -> CGFloat {
        MessageCodeBlock.headerHeight + CodeTextLayout.top + 3 * CodeTextLayout.pitch(CodeTextLayout.font(size))
    }

    /// The text block a partial quote's passage is highlighted in: the first, in source order,
    /// holding it (nil: none holds it as written — each block tries its own text).
    nonisolated static func passageBlock(_ blocks: [MessageBlock], needle: String) -> Int? {
        blocks.firstIndex { block in
            switch block {
            case .text(let text), .heading(_, let text): return text.contains(needle)
            case .code, .diagram, .table: return false
            }
        }
    }

    var body: some View {
        let font = level.bodyFont(scale: scaledBody / 17)
        let blocks = MessageMarkup.blocks(content)
        let needle = QuotePassage.shared.needle(for: messageId)
        let passageBlock = needle.flatMap { Self.passageBlock(blocks, needle: $0) }
        CollapsibleBody(font: font, leading: bodyLeading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                blockView(
                    block,
                    gap: MessageBlocks.gap(before: block, after: index > 0 ? blocks[index - 1] : nil),
                    font: font,
                    // Only the first match in the message (build 14, Colo 6480 ④): one
                    // block, its first match, not the first match of every text block.
                    passage: passageBlock == nil || passageBlock == index ? needle : nil
                )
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
    }

    @ViewBuilder private func blockView(_ block: MessageBlock, gap: CGFloat, font: RaftFont, passage: String?) -> some View {
        let folds = collapse != nil
        switch block {
        case .text(let text):
            prose(text, heading: nil, gap: gap, font: font, passage: passage)
        case .heading(let level, let text):
            prose(text, heading: level, gap: gap, font: font, passage: passage)
        case .table(let table):
            MessageTableBlock(
                table: table,
                bodySize: font.size * (font.systemScale ?? 1),
                mentions: mentions,
                currentUserId: currentUserId,
                channelNames: channelNames,
                taskRefs: taskRefs,
                artifactChips: artifactChips,
                onActions: rowLift == nil ? nil : { rowLift?.lift?() }
            )
            .collapseBlock(.solid, active: folds, gap: gap)
        case .code(let code, let info):
            MessageCodeBlock(code: code, language: info, font: font, color: .raftTextPrimary)
                .collapseBlock(.code(minVisible: codeMinVisible(font)), active: folds, gap: gap)
        case .diagram(let source):
            MermaidBlockView(source: source, font: font)
                .collapseBlock(.solid, active: folds, gap: gap)
        }
    }

    private func prose(_ text: String, heading: Int?, gap: CGFloat, font: RaftFont, passage: String?) -> some View {
        let body = font.size * (font.systemScale ?? 1)
        let metrics = heading.map { HeadingMetrics(level: $0, body: body) }
        let size = metrics?.size ?? body
        let attributed = LitextMarkup.attributed(
            text,
            mentions: mentions,
            currentUserId: currentUserId,
            channelNames: channelNames,
            taskRefs: taskRefs,
            artifactChips: artifactChips,
            size: size,
            leading: bodyLeading,
            dark: scheme == .dark,
            style: metrics.map { LitextProseStyle(strong: true, lineHeight: $0.lineHeight) } ?? .body
        )
        let overflow = LitextBodyLabel.overflow(size: size)
        // A heading's lines are not those of the same words in a paragraph.
        let lines = collapse.map {
            CollapseTextLines(id: $0.id, text: heading == nil ? text : "\u{1}" + text, fontSize: size, attributed: attributed)
        }
        return LitextBodyLabel(
            text: attributed,
            passage: passage,
            onLink: { openURL($0) },
            onActions: rowLift == nil ? nil : { rowLift?.lift?() },
            overflow: overflow
        )
        // The label is drawn taller than its text at both ends; the layout keeps the
        // text's height (the row's height is the SwiftUI text's, as before).
        .padding(.top, -overflow.top)
        .padding(.bottom, -overflow.bottom)
        .modifier(ProseAccessibility(active: readsByBlock, text: text, heading: heading != nil))
        .collapseBlock(.text, active: collapse != nil, lines: lines, gap: gap)
    }
}

/// VoiceOver on one prose block of a message read block by block (`readsByBlock`).
private struct ProseAccessibility: ViewModifier {
    let active: Bool
    let text: String
    let heading: Bool

    func body(content: Content) -> some View {
        if active {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: PlainText.from(text).trimmingCharacters(in: .whitespacesAndNewlines)))
                .accessibilityAddTraits(heading ? .isHeader : .isStaticText)
        } else {
            content
        }
    }
}

/// One prose block: a selectable Litext label, measured by Litext at SwiftUI's proposed width.
///
/// The label draws only inside its bounds, and Litext measures the lines to their typographic
/// ascent and descent: a colour emoji's bitmap (above and below) and a chip's box (1pt past the
/// run) reach past them and were cut. So the view is taller than the text at both ends: below,
/// the text stays at its top; above, the view's bounds start at `-overflow.top`
/// (`LitextBodyView`: the text, its selection and its links keep their coordinates). The caller
/// takes both back with negative padding: the layout is unchanged, the label reaching over the
/// header by `overflow.top` (its background clear, it draws nothing there).
struct LitextBodyLabel: UIViewRepresentable {
    let text: NSAttributedString
    /// §24.3: a partial quote's passage, highlighted while it is set (faded out when it goes).
    var passage: String? = nil
    var onLink: (URL) -> Void
    var onActions: (() -> Void)?
    var overflow: (top: CGFloat, bottom: CGFloat) = (0, 0)

    /// Room above the first line and below the last for what is drawn past them, at body size
    /// `size`.
    static func overflow(size: CGFloat) -> (top: CGFloat, bottom: CGFloat) {
        drawsOverflow ? (ceil(size * 0.2), ceil(size * 0.35)) : (0, 0)
    }

    /// Off: the label exactly its text's height (the clipped rendering; tests' before/after).
    nonisolated(unsafe) static var drawsOverflow = true


    /// A label for message text, `coordinator` answering its links and menus. It keeps the
    /// coordinator weakly.
    static func makeLabel(_ coordinator: Coordinator) -> LitextBodyView {
        let label = LitextBodyView()
        label.isSelectable = true
        label.backgroundColor = .clear
        label.isOpaque = false
        label.lineRenderer = ChipLineRenderer.shared
        label.delegate = coordinator
        label.linkHighlightColor = LitextBodyView.linkPressColor
        coordinator.linkMenu.label = label
        label.addInteraction(UIContextMenuInteraction(delegate: coordinator.linkMenu))
        return label
    }

    func makeUIView(context: Context) -> LitextBodyView {
        let label = Self.makeLabel(context.coordinator)
        label.topOverflow = overflow.top
        label.setContentHuggingPriority(.required, for: .vertical)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.attributedText = shown
        context.coordinator.highlighted = shown !== text
        context.coordinator.quote = Coordinator.quote(context.environment)
        return label
    }

    func updateUIView(_ label: LitextBodyView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.quote = Coordinator.quote(context.environment)
        label.topOverflow = overflow.top
        let shown = shown
        let highlighted = shown !== text
        if label.attributedText !== shown && !label.attributedText.isEqual(to: shown) {
            // The passage's highlight fades out (0.8s; at once with Reduce Motion).
            if context.coordinator.highlighted, !highlighted, !UIAccessibility.isReduceMotionEnabled, label.window != nil {
                UIView.transition(with: label, duration: 0.8, options: [.transitionCrossDissolve, .allowUserInteraction]) {
                    label.attributedText = shown
                }
            } else {
                label.attributedText = shown
            }
        }
        context.coordinator.highlighted = highlighted
    }

    /// The text, with the passage's background when it is found in it.
    private var shown: NSAttributedString {
        guard let passage, let highlighted = Self.highlighting(text, passage: passage) else { return text }
        return highlighted
    }

    static func highlighting(_ text: NSAttributedString, passage: String) -> NSAttributedString? {
        let range = (text.string as NSString).range(of: passage)
        guard range.location != NSNotFound, range.length > 0 else { return nil }
        let copy = NSMutableAttributedString(attributedString: text)
        copy.addAttribute(.backgroundColor, value: UIColor(Color.raftYellow).withAlphaComponent(0.62), range: range)
        return copy
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView label: LitextBodyView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let target = shown
        if label.attributedText !== target && !label.attributedText.isEqual(to: target) { label.attributedText = target }
        let size = label.sizeThatFits(CGSize(width: width, height: 0))
        return CGSize(width: width, height: size.height + overflow.top + overflow.bottom)
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor
    final class Coordinator: NSObject, TextLabelViewDelegate {
        var parent: LitextBodyLabel

        let linkMenu = LitextLinkMenu()
        /// The passage highlight is drawn now (its removal fades).
        var highlighted = false

        init(parent: LitextBodyLabel) {
            self.parent = parent
            super.init()
            linkMenu.open = { [weak self] url in self?.parent.onLink(url) }
        }

        func textLabelView(_ textLabelView: TextLabelView, didTapHighlightRegion region: TextLabel.HighlightRegion, at location: CGPoint) {
            guard let url = region.linkURL else { return }
            parent.onLink(url)
        }

        /// The system's Copy / Look Up / Translate / Share, plus the message's actions menu: a
        /// long press on the text selects (it does not open the menu), so the menu stays one
        /// tap away from the selection.
        /// §24.5 (138): Quote the selected passage, after Copy.
        var quote: ((String) -> Void)?

        static func quote(_ environment: EnvironmentValues) -> ((String) -> Void)? {
            guard let messageId = environment.quoteSelectionMessageId, let quote = environment.quoteActions?.quoteSelection else { return nil }
            return { text in MainActor.assumeIsolated { quote(messageId, text) } }
        }

        func textLabelView(_ textLabelView: TextLabelView, editMenuForSelection selection: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            var children = suggestedActions
            if let quote, let text = Self.selectedText(textLabelView.attributedText, selection) {
                let action = UIAction(title: L10n.t("ios_quote_action", "Quote"), image: UIImage(systemName: "text.quote")) { [weak textLabelView] _ in
                    textLabelView?.clearSelection()
                    quote(text)
                }
                children.insert(action, at: min(1, children.count))
            }
            if let actions = parent.onActions {
                let more = UIAction(title: L10n.t("ios_lvk_message_actions", "Message actions…"), image: UIImage(systemName: "ellipsis.circle")) { [weak textLabelView] _ in
                    textLabelView?.clearSelection()
                    actions()
                }
                children.append(more)
            }
            return children.count == suggestedActions.count ? nil : UIMenu(children: children)
        }

        /// The selection's text without the chips' padding; nil when blank.
        static func selectedText(_ text: NSAttributedString, _ range: NSRange) -> String? {
            guard range.location != NSNotFound, range.length > 0, NSMaxRange(range) <= text.length else { return nil }
            let value = text.attributedSubstring(from: range).string
                .replacingOccurrences(of: "\u{202F}", with: "")
                .replacingOccurrences(of: "\u{2060}", with: "")
                .replacingOccurrences(of: "\u{FFFC}", with: "")
            return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        }
    }
}

/// A Litext label whose text starts `topOverflow` below its top edge: its bounds' origin is at
/// `-topOverflow`, so the text, the selection and the links keep their coordinates while the
/// room above is drawn (what reaches above the first line).
final class LitextBodyView: TextLabelView {
    var topOverflow: CGFloat = 0 {
        didSet { if topOverflow != oldValue { setNeedsLayout() } }
    }

    /// Litext's press highlight on an ordinary link.
    static let linkPressColor = UIColor.label.withAlphaComponent(0.12)

    /// The chip being pressed: drawn in its pressed fill (§18.3) instead of under Litext's
    /// highlight, which is off for the press.
    private var pressedChip: LitextChip? {
        didSet {
            guard pressedChip !== oldValue else { return }
            oldValue?.isPressed = false
            pressedChip?.isPressed = true
            setNeedsDisplay()
        }
    }

    private func pressableChip(at point: CGPoint) -> LitextChip? {
        guard let region = highlightRegion(at: point), region.kind == .link,
              let chip = region.attributes[.raftChip] as? LitextChip, chip.pressedFill != nil
        else { return nil }
        return chip
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let chip = touches.count == 1 ? touches.first.flatMap { pressableChip(at: $0.location(in: self)) } : nil
        linkHighlightColor = chip == nil ? Self.linkPressColor : .clear
        pressedChip = chip
        super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesMoved(touches, with: event)
        if let chip = pressedChip, let touch = touches.first, pressableChip(at: touch.location(in: self)) !== chip {
            pressedChip = nil
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        pressedChip = nil
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        pressedChip = nil
    }

    /// A long press on a web link opens the link menu (`LitextLinkMenu`), not a selection;
    /// elsewhere on the text it still selects.
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer.view === self,
           String(describing: type(of: gestureRecognizer)).contains("LongPressSelection"),
           LitextLinkMenu.webLink(in: self, at: gestureRecognizer.location(in: self)) != nil {
            return false
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    override func layoutSubviews() {
        if bounds.origin.y != -topOverflow { bounds.origin.y = -topOverflow }
        super.layoutSubviews()
    }
}

// MARK: Attributed text

/// The chip fill behind a run (`ChipLineRenderer`): the colour, whether it has the ink ring, and
/// the chip's number (runs of one chip are filled as one box).
final class LitextChip: NSObject {
    let fill: UIColor
    let ring: Bool
    let id: Int
    /// Dark mode's outer light ring (§18.2), drawn outside the ink ring.
    let halo: UIColor?
    /// The fill while pressed (an Artifact chip, §18.3); nil: not pressable.
    let pressedFill: UIColor?
    var isPressed = false
    init(fill: UIColor, ring: Bool, id: Int, halo: UIColor? = nil, pressedFill: UIColor? = nil) {
        self.fill = fill
        self.ring = ring
        self.id = id
        self.halo = halo
        self.pressedFill = pressedFill
    }

    var currentFill: UIColor { isPressed ? pressedFill ?? fill : fill }
}

/// The system's link menu for a long press on a web link in a message body: Open, Copy Link,
/// Share, over a preview of the link.
@MainActor
final class LitextLinkMenu: NSObject, UIContextMenuInteractionDelegate {
    weak var label: TextLabelView?
    var open: (URL) -> Void = { _ in }
    private var rects: [CGRect] = []

    static func webLink(in label: TextLabelView, at point: CGPoint) -> (url: URL, rects: [CGRect])? {
        guard let region = label.highlightRegion(at: point), region.kind == .link,
              let url = region.linkURL, ["http", "https"].contains(url.scheme?.lowercased() ?? "")
        else { return nil }
        return (url, region.rects.map { label.viewRect(fromLayoutRect: $0) })
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let label, let link = Self.webLink(in: label, at: location) else { return nil }
        rects = link.rects
        let url = link.url
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: [
                UIAction(title: L10n.t("ios_link_menu_open", "Open"), image: UIImage(systemName: "safari")) { _ in
                    self?.open(url)
                },
                UIAction(title: L10n.t("ios_link_menu_copy", "Copy Link"), image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.url = url
                },
                UIAction(title: L10n.t("ios_link_menu_share", "Share…"), image: UIImage(systemName: "square.and.arrow.up")) { _ in
                    self?.share(url)
                },
            ])
        }
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        preview()
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        preview()
    }

    private func preview() -> UITargetedPreview? {
        guard let label, label.window != nil, !rects.isEmpty else { return nil }
        // Just the link's own boxes (text-line rects would pull in the lines around it). No
        // vertical outset: it would reach the neighbouring line's glyphs, which showed as dark
        // fragments over a wrapped link.
        let path = UIBezierPath()
        for rect in rects { path.append(UIBezierPath(roundedRect: rect.insetBy(dx: -4, dy: 0), cornerRadius: 7)) }
        let parameters = UIPreviewParameters()
        parameters.visiblePath = path
        return UITargetedPreview(view: label, parameters: parameters)
    }

    private func share(_ url: URL) {
        guard let label else { return }
        var responder: UIResponder? = label
        while let next = responder, !(next is UIViewController) { responder = next.next }
        guard var controller = responder as? UIViewController else { return }
        while let presented = controller.presentedViewController { controller = presented }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = label
        sheet.popoverPresentationController?.sourceRect = rects.reduce(CGRect.null) { $0.union($1) }
        controller.present(sheet, animated: true)
    }
}

extension NSAttributedString.Key {
    static let raftChip = NSAttributedString.Key("RaftLitextChip")
    /// A no-break space widened to hold this image (a tinted `UIImage`), drawn by
    /// `ChipLineRenderer` centred in the run (an Artifact chip's kind icon, §18.2).
    static let raftChipIcon = NSAttributedString.Key("RaftLitextChipIcon")
}

/// `MessageTextBuilder`'s inline Markdown, mentions, channels and task refs as an
/// `NSAttributedString` for Litext. The task chips' status square is not drawn (spike).
@MainActor
enum LitextMarkup {
    private struct TaskChipKey: Hashable {
        var channelId: String
        var number: Int
        var status: TaskStatus?
        var missing: Bool
    }

    private struct FontSet {
        let body: UIFont
        let bold: UIFont
        let medium: UIFont
        let mono: UIFont
        let monoBold: UIFont
        let chipFont: UIFont
        let channelFont: UIFont
        let nbspWidth: CGFloat
    }

    private struct IconKey: Hashable {
        let symbol: String
        let pointSize: CGFloat
    }

    /// What a built text depends on: channel names are only included when `#` appears, and task
    /// ref statuses / artifact chips are captured in the key so every message caches cleanly.
    private struct Key: Hashable {
        var content: String
        var mentions: [MessageMention]
        var currentUserId: String?
        var channelNames: Set<String>
        var taskStates: [TaskChipKey]
        var artifactChips: ArtifactLinkChips
        var size: CGFloat
        var leading: CGFloat
        var dark: Bool
        var style: LitextProseStyle
    }

    private final class KeyBox: NSObject {
        let key: Key
        init(_ key: Key) { self.key = key }
        override var hash: Int { key.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? KeyBox)?.key == key }
    }

    private static let cache: NSCache<KeyBox, NSAttributedString> = {
        let cache = NSCache<KeyBox, NSAttributedString>()
        // A table takes an entry per cell.
        cache.countLimit = 4000
        return cache
    }()

    private static var fontCache: [CGFloat: FontSet] = [:]
    private static var artifactIconCache: [IconKey: UIImage] = [:]

    private static func fonts(for size: CGFloat) -> FontSet {
        if let cached = fontCache[size] { return cached }
        let body = UIFont.systemFont(ofSize: size)
        let bold = UIFont.systemFont(ofSize: size, weight: .bold)
        let medium = UIFont.systemFont(ofSize: size, weight: .medium)
        let mono = UIFont(name: RaftFont.mono, size: size * 13 / 17) ?? .monospacedSystemFont(ofSize: size * 13 / 17, weight: .regular)
        let monoBold = UIFont(name: RaftFont.monoBold, size: size * 13 / 17) ?? .monospacedSystemFont(ofSize: size * 13 / 17, weight: .bold)
        let chipFont = UIFont(name: RaftFont.bold, size: size * 15 / 17) ?? bold
        let channelFont = UIFont(name: RaftFont.semibold, size: size * 15 / 17) ?? bold
        let nbspWidth = ("\u{00A0}" as NSString).size(withAttributes: [.font: channelFont]).width
        let set = FontSet(body: body, bold: bold, medium: medium, mono: mono, monoBold: monoBold, chipFont: chipFont, channelFont: channelFont, nbspWidth: nbspWidth)
        fontCache[size] = set
        return set
    }

    private static func artifactIcon(symbol: String, pointSize: CGFloat, ink: UIColor) -> UIImage? {
        let key = IconKey(symbol: symbol, pointSize: pointSize)
        if let cached = artifactIconCache[key] { return cached }
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        guard let image = UIImage(systemName: symbol, withConfiguration: symbolConfig) else { return nil }
        let tinted = image.withTintColor(ink.withAlphaComponent(0.68), renderingMode: .alwaysOriginal)
        let rendered = UIGraphicsImageRenderer(size: image.size).image { _ in tinted.draw(at: .zero) }
        artifactIconCache[key] = rendered
        return rendered
    }

    static func clearCache() {
        cache.removeAllObjects()
    }

    /// Collects the resolved status of any task refs present in `content` (recording SwiftUI
    /// observation on `taskRefs.store` only when the message actually contains task refs).
    private static func taskStates(in content: String, taskRefs: TaskRefLookup?) -> [TaskChipKey] {
        guard let taskRefs, content.contains("#") else { return [] }
        var states: [TaskChipKey] = []
        for run in MessageMarkup.runs(content) where !run.code && run.link == nil {
            for segment in run.segments {
                switch segment {
                case .sigil("#", let word) where word.allSatisfy(\.isNumber):
                    if let scope = taskRefs.scopeChannelId, let num = TaskRefSyntax.number(word) {
                        let missing = taskRefs.isMissing(channelId: scope, number: num)
                        let status = missing ? nil : taskRefs.status(channelId: scope, number: num)
                        states.append(TaskChipKey(channelId: scope, number: num, status: status, missing: missing))
                    }
                case .qualifiedTask(let channel, let number):
                    if let channelId = taskRefs.channelId(named: channel) {
                        let missing = taskRefs.isMissing(channelId: channelId, number: number)
                        let status = missing ? nil : taskRefs.status(channelId: channelId, number: number)
                        states.append(TaskChipKey(channelId: channelId, number: number, status: status, missing: missing))
                    }
                default:
                    break
                }
            }
        }
        return states
    }

    /// Built once per text, mentions, size, resolved chips and appearance.
    static func attributed(
        _ content: String,
        mentions: [MessageMention],
        currentUserId: String?,
        channelNames: Set<String>,
        taskRefs: TaskRefLookup?,
        artifactChips: ArtifactLinkChips = [:],
        size: CGFloat,
        leading: CGFloat,
        dark: Bool,
        style: LitextProseStyle = .body
    ) -> NSAttributedString {
        let hasHash = content.contains("#")
        let hasAt = content.contains("@")
        let effectiveMentions = hasAt ? mentions : []
        let effectiveChannels = hasHash ? channelNames : []
        let resolvedTasks = hasHash ? taskStates(in: content, taskRefs: taskRefs) : []
        let key = KeyBox(Key(
            content: content,
            mentions: effectiveMentions,
            currentUserId: hasAt ? currentUserId : nil,
            channelNames: effectiveChannels,
            taskStates: resolvedTasks,
            artifactChips: artifactChips,
            size: size,
            leading: leading,
            dark: dark,
            style: style
        ))
        if let hit = cache.object(forKey: key) { return hit }
        let built = build(content, mentions: effectiveMentions, currentUserId: currentUserId, channelNames: effectiveChannels, taskRefs: taskRefs, artifactChips: artifactChips, size: size, leading: leading, dark: dark, style: style)
        cache.setObject(built, forKey: key)
        return built
    }

    private static func build(
        _ content: String,
        mentions: [MessageMention],
        currentUserId: String?,
        channelNames: Set<String>,
        taskRefs: TaskRefLookup?,
        artifactChips: ArtifactLinkChips,
        size: CGFloat,
        leading: CGFloat,
        dark: Bool,
        style: LitextProseStyle
    ) -> NSAttributedString {
        #if RAFT_PERF
        PerfMonitor.count("litext_attr")
        #endif
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        func resolved(_ color: Color) -> UIColor { UIColor(color).resolvedColor(with: traits) }
        let text = resolved(.raftTextPrimary)
        let ink = UIColor(Color.raftInk)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = style.alignment
        if let lineHeight = style.lineHeight {
            paragraph.minimumLineHeight = lineHeight
            paragraph.maximumLineHeight = lineHeight
        } else {
            paragraph.lineSpacing = leading
        }
        let f = fonts(for: size)
        let body = style.strong ? f.bold : f.body
        let bold = f.bold
        let medium = style.strong ? f.bold : f.medium
        let mono = f.mono
        let monoBold = f.monoBold
        let chipFont = f.chipFont
        let channelFont = f.channelFont
        let thin = "\u{202F}"
        // A chip's last space ends a line: in Chinese Core Text lets a line's trailing spaces hang
        // past the column, so the box ran out of it and its right edge was cut (the blank line
        // after it went too). Before a word joiner the space is measured (it was already
        // unbreakable on both sides).
        let thinEnd = thin + "\u{2060}"
        let result = NSMutableAttributedString()
        var chips = 0
        func add(_ string: String, _ font: UIFont, color: UIColor? = nil, link: URL? = nil, chip: LitextChip? = nil, underline: Bool = false) {
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color ?? text, .paragraphStyle: paragraph]
            if let link { attributes[.link] = link }
            if underline { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if let chip { attributes[.raftChip] = chip }
            result.append(NSAttributedString(string: string, attributes: attributes))
        }
        func chip(_ fill: Color, ring: Bool = true) -> LitextChip {
            defer { chips += 1 }
            return LitextChip(fill: resolved(fill), ring: ring, id: chips)
        }
        let mentionNames = mentions.isEmpty ? [:] : Dictionary(mentions.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        func taskChip(_ target: TaskRefTarget) {
            let status = taskRefs?.status(channelId: target.channelId, number: target.number)
            let fill: Color = status?.softFill ?? (dark ? TaskStatus.unknown.softFill : .raftRefChip)
            add(thin + ArtifactLinkChip.unbreakable(target.label) + thinEnd, monoBold, color: status == nil && dark ? text : ink, link: target.url, chip: chip(fill))
        }
        for run in MessageMarkup.runs(content) {
            if run.code {
                add(thin + run.text + thinEnd, mono, chip: chip(dark ? Color(hex: 0x32322F) : Color(hex: 0xF3F3F3), ring: false))
                continue
            }
            let base = run.strong ? bold : body
            if let link = run.link {
                if let artifact = ArtifactLinkChipResolver.chip(text: run.text, link: link, in: artifactChips) {
                    let box = LitextChip(fill: resolved(.raftArtifactChip), ring: true, id: chips, halo: dark ? UIColor(Color(hex: 0xFAFAF7, alpha: 0.35)) : nil, pressedFill: resolved(.raftArtifactChipPressed))
                    chips += 1
                    add(thin, channelFont, color: ink, link: link, chip: box)
                    if let icon = artifactIcon(symbol: artifact.symbol, pointSize: channelFont.pointSize, ink: ink) {
                        var attributes: [NSAttributedString.Key: Any] = [
                            .font: channelFont, .foregroundColor: ink, .paragraphStyle: paragraph,
                            .link: link, .raftChip: box, .raftChipIcon: icon,
                            .kern: icon.size.width + 4 - f.nbspWidth,
                        ]
                        attributes[.underlineStyle] = nil
                        result.append(NSAttributedString(string: "\u{00A0}", attributes: attributes))
                    }
                    add("\u{2060}" + artifact.unbreakableTitle + thinEnd, channelFont, color: ink, link: link, chip: box)
                    continue
                }
                add(run.text, run.strong ? bold : medium, link: link, underline: true)
                continue
            }
            for segment in run.segments {
                switch segment {
                case .text(let piece):
                    add(piece, base)
                case .sigil(let sigil, let word):
                    if sigil == "@" {
                        let mention = mentionNames[word.lowercased()]
                        if let mention, mention.id == currentUserId {
                            add(thin + ArtifactLinkChip.unbreakable("@" + L10n.t("ios_mention_you", "you")) + thinEnd, chipFont, color: ink, chip: chip(.raftYellow))
                        } else if mention != nil || ["all", "here"].contains(word.lowercased()) {
                            add("@" + word, bold)
                        } else {
                            add("@" + word, base)
                        }
                    } else if word.allSatisfy(\.isNumber) {
                        if let taskRefs, let target = taskRefs.bareTarget(word: word) {
                            taskChip(target)
                        } else {
                            add("#" + word, base)
                        }
                    } else if channelNames.contains(word.lowercased()) {
                        add(thin + ArtifactLinkChip.unbreakable("#" + word) + thinEnd, channelFont, color: ink, chip: chip(.raftChannelChip))
                    } else {
                        add("#" + word, base)
                    }
                case .qualifiedTask(let channel, let number):
                    if let taskRefs, let target = taskRefs.qualifiedTarget(channel: channel, number: number) {
                        taskChip(target)
                    } else {
                        add("#\(channel):#\(number)", base)
                    }
                }
            }
        }
        return result
    }
}

/// Fills the chips behind their glyphs (as `ChipTextRenderer` does for SwiftUI text): one
/// rounded box per chip and line, the ink ring on all but code.
@MainActor
final class ChipLineRenderer: TextLabel.LineRenderer {
    static let shared = ChipLineRenderer()
    private static let inkCGColor = UIColor(Color.raftInk).cgColor

    override func drawBackground(of line: CTLine, at index: Int, in context: CGContext, layout: TextLabel.Layout) {
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun], !runs.isEmpty else { return }
        let origin = context.textPosition
        var boxes: [(chip: LitextChip, rect: CGRect)] = []
        var hasIcons = false
        for run in runs {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            if attributes[NSAttributedString.Key.raftChipIcon] != nil { hasIcons = true }
            guard let chip = attributes[NSAttributedString.Key.raftChip] as? LitextChip else { continue }
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let width = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), &ascent, &descent, nil))
            var position = CGPoint.zero
            CTRunGetPositions(run, CFRange(location: 0, length: 1), &position)
            let rect = CGRect(x: origin.x + position.x, y: origin.y - descent - 1, width: width, height: ascent + descent + 2)
            if let last = boxes.indices.last, boxes[last].chip.id == chip.id {
                boxes[last].rect = boxes[last].rect.union(rect)
            } else {
                boxes.append((chip, rect))
            }
        }
        guard !boxes.isEmpty else { return }
        context.saveGState()
        let column = layout.containerSize.width
        for var box in boxes where box.rect.width >= 8 {
            // The view draws nothing past the column: the outer ring needs its 1.5pt inside it.
            if box.chip.halo != nil { box.rect.size.width = min(box.rect.maxX, max(column - 1.5, box.rect.minX)) - box.rect.minX }
            let path = CGPath(roundedRect: box.rect, cornerWidth: 4, cornerHeight: 4, transform: nil)
            context.addPath(path)
            context.setFillColor(box.chip.currentFill.cgColor)
            context.fillPath()
            if let halo = box.chip.halo {
                var outer = box.rect.insetBy(dx: -0.75, dy: -0.75)
                if outer.minX < 0.75 { outer = CGRect(x: 0.75, y: outer.minY, width: outer.maxX - 0.75, height: outer.height) }
                context.addPath(CGPath(roundedRect: outer, cornerWidth: 4.75, cornerHeight: 4.75, transform: nil))
                context.setStrokeColor(halo.cgColor)
                context.setLineWidth(1.5)
                context.strokePath()
            }
            if box.chip.ring {
                context.addPath(CGPath(roundedRect: box.rect.insetBy(dx: 0.75, dy: 0.75), cornerWidth: 3.5, cornerHeight: 3.5, transform: nil))
                context.setStrokeColor(Self.inkCGColor)
                context.setLineWidth(1.5)
                context.strokePath()
            }
        }
        if hasIcons {
            for run in runs {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                guard let icon = attributes[NSAttributedString.Key.raftChipIcon] as? UIImage, let image = icon.cgImage else { continue }
                var ascent: CGFloat = 0, descent: CGFloat = 0
                CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), &ascent, &descent, nil)
                var position = CGPoint.zero
                CTRunGetPositions(run, CFRange(location: 0, length: 1), &position)
                let capHeight = (attributes[NSAttributedString.Key.font] as? UIFont)?.capHeight ?? (ascent - descent)
                let centerY = origin.y + capHeight / 2
                let rect = CGRect(x: origin.x + position.x, y: centerY - icon.size.height / 2, width: icon.size.width, height: icon.size.height)
                context.draw(image, in: rect)
            }
        }
        context.restoreGState()
        context.textPosition = origin
    }
}
