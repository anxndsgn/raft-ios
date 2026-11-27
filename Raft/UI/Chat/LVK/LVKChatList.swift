import ListViewKit
import Litext
import SwiftUI
import UIKit

// MARK: ListViewKit stream (spike, #all only)
//
// The channel's messages in a ListViewKit `ListView` instead of the SwiftUI `LazyVStack`
// (`LVKSwitch`). Rows are the SwiftUI rows (`MessageRowView` and friends) hosted one per list
// row, with the body text in Litext (`LitextMessageText`). The composer stays SwiftUI: it is the
// list's bottom safe-area bar, so the list's frame ends on the composer's top and moves with the
// keyboard as SwiftUI lays the keyboard's safe area out. ListViewKit keeps a list resting on its
// end there across a resize (`keepBottomAcrossResize`), inside whatever animation the resize is
// part of: the keyboard's, the composer growing. Where that resize comes without an animation
// (a device, `KeyboardScrollFollower`), the offset change is drawn along the keyboard.

/// One row of the stream.
///
/// Equal when the row would draw the same: its entry, its row model (the persona, the thread,
/// the reactions resolved for it) and its highlight. Hashed by id only (equal items share it).
struct LVKChatItem: Identifiable, Hashable {
    enum Kind: Hashable {
        case entry(ChatEntry)
        /// A typing row (`TypingHandoff`), or the reply that took its place.
        case typing(agentId: String?, entry: ChatEntry?)
        case loadingOlder
    }

    let id: String
    let kind: Kind
    var row: MessageRowModel?
    var highlighted = false

    /// Whether a long press opens the row's actions menu.
    var isMessage: Bool {
        guard let row else { return false }
        return row.state != .deleted && (row.message != nil || row.pending != nil)
    }

    static func == (lhs: LVKChatItem, rhs: LVKChatItem) -> Bool {
        lhs.id == rhs.id && lhs.kind == rhs.kind && lhs.row == rhs.row && lhs.highlighted == rhs.highlighted
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

/// A list row's handle on its message row's long press: `MessageRowView` puts its lift here
/// (with its own frame and pressed state), the row's UIKit long press and the text selection
/// menu call it.
@MainActor
final class LVKRowLift {
    var lift: (() -> Void)?
    /// The list row: frames in its space (`space`) are put in the window through it.
    weak var view: UIView?

    /// The hosted root's coordinate space (the list row's bounds).
    nonisolated static let space = "lvk.row"

    func windowFrame(_ local: CGRect) -> CGRect {
        view?.convert(local, to: nil) ?? local
    }
}

extension EnvironmentValues {
    /// The ListViewKit row the view is hosted in (`LVKHostRow`); nil elsewhere.
    @Entry var lvkRowLift: LVKRowLift? = nil
}

/// The page's handle on its list (scroll requests from SwiftUI).
@MainActor
final class LVKChatController {
    weak var container: LVKChatContainer?
    /// The next content change ends with the list scrolled to its end (a send).
    var revealsNextUpdate = false

    func scrollToBottom(animated: Bool) { container?.scrollToBottom(animated: animated) }

    /// A finger is on the list, or let go of it a moment ago: a keyboard move now is the
    /// drag's dismissal (or its cancel).
    var draggedRecently: Bool { container?.draggedRecently ?? false }
}

/// The list, with a faster spring for the scrolls that ask for one (the re-pin after a swipe
/// that took the keyboard down).
final class LVKList: ListView<LVKChatItem> {
    /// The angular frequency of the next programmatic scroll (nil: ListViewKit's 10).
    var nextScrollFrequency: Double?

    override init(frame: CGRect) {
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    override func scroll(to offset: CGPoint, angularFrequency: Double? = nil, preserveVelocity: Bool = true) {
        let frequency = angularFrequency ?? nextScrollFrequency
        nextScrollFrequency = nil
        super.scroll(to: offset, angularFrequency: frequency, preserveVelocity: preserveVelocity)
    }
}

/// A list row hosting its SwiftUI content. Its long press opens the message's actions, except on
/// the body text, where the Litext label's long press selects.
final class LVKHostRow: ListRowView {
    private var host: UIHostingController<AnyView>?
    let lift = LVKRowLift()
    var isMessage = false
    private let gate = LongPressGate()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
        press.minimumPressDuration = 0.35
        press.allowableMovement = 12
        gate.row = self
        lift.view = self
        press.delegate = gate
        addGestureRecognizer(press)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    func show(_ view: AnyView) {
        if let host {
            host.rootView = view
        } else {
            let host = UIHostingController(rootView: view)
            host.sizingOptions = []
            host.safeAreaRegions = []
            host.view.backgroundColor = .clear
            host.view.frame = bounds
            addSubview(host.view)
            self.host = host
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        host?.view.frame = bounds
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        isMessage = false
        clearSelections()
    }

    /// A selection left in a row that scrolled away is not kept.
    func clearSelections() {
        forEachLabel { label in
            label.clearSelection()
            return false
        }
    }

    @objc private func pressed(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began, isMessage else { return }
        lift.lift?()
    }

    /// Calls `body` with each Litext label in the row until it returns true.
    private func forEachLabel(_ body: (TextLabelView) -> Bool) {
        var stack: [UIView] = [self]
        while let view = stack.popLast() {
            if let label = view as? TextLabelView {
                if body(label) { return }
                continue
            }
            stack.append(contentsOf: view.subviews)
        }
    }

    /// Whether `point` (in this row) is on a line of a Litext label's text.
    func isOverText(_ point: CGPoint) -> Bool {
        var over = false
        forEachLabel { label in
            let local = label.convert(point, from: self)
            guard label.bounds.contains(local) else { return false }
            over = label.layoutLines.contains { label.viewRect(fromLayoutRect: $0.rect).insetBy(dx: -4, dy: -3).contains(local) }
            return over
        }
        return over
    }

    private final class LongPressGate: NSObject, UIGestureRecognizerDelegate {
        weak var row: LVKHostRow?

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let row, row.isMessage, row.lift.lift != nil else { return false }
            return !row.isOverText(gestureRecognizer.location(in: row))
        }
    }
}

/// The list's host view: lays the list out over its bounds, keeps the insets, and runs the
/// stream's scroll rules (opens on the end, follows arrivals there, re-pins after a swipe that
/// took the keyboard down, keeps the reading position when older messages come in above).
final class LVKChatContainer: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    let list = LVKList()
    var render: (LVKChatItem) -> AnyView = { _ in AnyView(EmptyView()) }
    var onNearTop: () -> Void = {}
    var onTap: () -> Void = {}
    var onPinned: (Bool) -> Void = { _ in }
    var onFarFromEnd: (Bool) -> Void = { _ in }
    var hasOlder = false
    /// The safe area's top and the floating title's inset: the first row starts below them.
    var topInset: CGFloat = 0 {
        didSet { if topInset != oldValue { setNeedsLayout() } }
    }
    weak var controller: LVKChatController?

    /// The space below the last row, above the composer (`BottomPin.gap`).
    static let bottomGap: CGFloat = 12
    /// How fast the re-pin after a swipe's dismissal springs (ListViewKit's default is 10:
    /// ~0.5s+; 16 left a 1pt tail to ~0.65s on the sim; 20: 95% at ~0.24s, within 1pt of a
    /// ~280pt re-pin at ~0.4s, critically damped, no overshoot).
    static let repinFrequency: Double = 20

    private var items: [LVKChatItem] = []
    private var environment: EnvironmentValues?
    private var styleKey: String?
    private var pinnedOnce = false
    private var farFromEnd = false
    private var pinnedReported = true
    private var lastWidth: CGFloat = 0
    /// A drag that began on the end with the keyboard up: if the keyboard goes with it, the
    /// list goes back on its end once the finger lets go.
    private var dragBeganPinned = false
    private var keyboardWentWithDrag = false
    private var lastDragEnd: CFTimeInterval = 0
    /// A re-pin of ours is running: the keyboard follower stands aside.
    private var repinUntil: CFTimeInterval = 0
    private let sizer: UIHostingController<AnyView> = {
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        host.sizingOptions = []
        host.safeAreaRegions = []
        return host
    }()
    nonisolated(unsafe) private var keyboardToken: NSObjectProtocol?
    /// Draws a keyboard resize that reached the list without an animation along the keyboard
    /// (the device's case, `KeyboardScrollFollower`); in the simulator the resize is animated
    /// and it stands aside.
    private let follower = KeyboardScrollFollower()
    #if DEBUG
    private var sampler: CADisplayLink?
    private var lastSample = ""
    #endif

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        list.backgroundColor = .clear
        list.keyboardDismissMode = .interactive
        list.contentInsetAdjustmentBehavior = .never
        list.estimatedRowHeight = 72
        // Rows under the composer's glass are drawn (the list ends on its top): not clipped,
        // and kept mounted half a screen past either edge.
        list.clipsToBounds = false
        list.preparationRange = .viewports(ahead: 0.5, behind: 0.5)
        list.delegate = self
        addSubview(list)
        list.rows {
            ListRow(LVKHostRow.self)
                .estimatedHeight(72)
                .height { [weak self] item, context in
                    self?.measure(item, width: context.width) ?? 44
                }
                .configure { [weak self] row, item, _ in
                    guard let self else { return }
                    row.isMessage = item.isMessage
                    row.show(self.hosted(item, lift: row.lift))
                }
        }
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        list.addGestureRecognizer(tap)
        keyboardToken = NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { [weak self] note in
            let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            MainActor.assumeIsolated { self?.keyboardWillChange(endTop: end.minY) }
        }
        follower.allowed = { [weak self] in self?.followsKeyboard ?? false }
        follower.holdsEnd = { [weak self] in self?.followsKeyboard ?? false }
        follower.solvesBeginFromKeyboard = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    deinit {
        if let keyboardToken { NotificationCenter.default.removeObserver(keyboardToken) }
    }

    // MARK: Content

    /// `styleKey`: what every row's height depends on beyond its item (the colour scheme, the
    /// Dynamic Type size, the message text size): a change refills and re-measures them all.
    func update(items new: [LVKChatItem], environment env: EnvironmentValues, styleKey: String) {
        environment = env
        if let old = self.styleKey, old != styleKey, !items.isEmpty {
            // Every row is refilled and measured again. Pinned, the end stays.
            let pinned = isPinned
            self.styleKey = styleKey
            list.reloadData()
            if pinned { pinAfterLayout() }
        }
        self.styleKey = styleKey
        guard new != items else { return }
        let old = items
        items = new
        let reveal = controller?.revealsNextUpdate ?? false
        controller?.revealsNextUpdate = false
        let pinned = !pinnedOnce || isPinned
        if new.count > old.count, !old.isEmpty, zip(old, new).allSatisfy({ $0 == $1 }) {
            // A send, an arrival: appended, nothing above revisited.
            list.append(contentsOf: new[old.count...])
        } else {
            let anchor = pinned ? nil : readingAnchor()
            list.apply(new)
            if let anchor { restore(anchor) }
        }
        guard pinnedOnce else {
            pinIfReady()
            return
        }
        if reveal || (pinned && !list.isScrollOffsetOwnedByUser) {
            list.scrollToBottom(animated: window != nil)
        }
        reportEdges()
    }

    /// The first row on screen and how far below the visible top it starts.
    private func readingAnchor() -> (id: String, offset: CGFloat)? {
        guard let index = list.indicesForVisibleRows.first, list.content.indices.contains(index) else { return nil }
        let id = list.content[index].id
        return (id, list.rectForRow(with: id).minY - list.contentOffset.y)
    }

    /// Puts the anchor row back where it was on screen (rows came in or went above it).
    private func restore(_ anchor: (id: String, offset: CGFloat)) {
        guard list.content.contains(where: { $0.id == anchor.id }) else { return }
        let dy = list.rectForRow(with: anchor.id).minY - anchor.offset - list.contentOffset.y
        guard abs(dy) >= 0.5 else { return }
        list.compensateScrollOffset(by: dy)
        list.layoutIfNeeded()
    }

    private func hosted(_ item: LVKChatItem, lift: LVKRowLift?) -> AnyView {
        let view = render(item)
            .frame(maxWidth: .infinity, alignment: .leading)
            .coordinateSpace(name: LVKRowLift.space)
            .environment(\.lvkRowLift, lift)
            .environment(\.litextMessageBody, true)
            // A row view reused for another item starts its SwiftUI state afresh.
            .id(item.id)
        guard let environment else { return AnyView(view) }
        // The page's environment (its stores, the interactions, Dynamic Type, the scheme); the
        // row's own entries above win over it.
        var env = environment
        env.lvkRowLift = lift
        env.litextMessageBody = true
        return AnyView(view.environment(\.self, env))
    }

    private func measure(_ item: LVKChatItem, width: CGFloat) -> CGFloat {
        sizer.rootView = hosted(item, lift: nil)
        let size = sizer.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        return max(1, ceil(size.height))
    }

    // MARK: Layout

    private var isPinned: Bool { list.isScrolledToBottom(tolerance: 4) }

    /// Held on the end with nobody else moving the list: a keyboard resize keeps the end there.
    private var followsKeyboard: Bool {
        pinnedOnce && isPinned && !list.isScrollOffsetOwnedByUser && CACurrentMediaTime() >= repinUntil
    }

    var draggedRecently: Bool {
        list.isTracking || list.isDragging || CACurrentMediaTime() - lastDragEnd < 0.35
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let pinned = pinnedOnce && isPinned && !list.isScrollOffsetOwnedByUser
        let widthChanged = bounds.width != lastWidth
        lastWidth = bounds.width
        let insets = UIEdgeInsets(top: topInset, left: 0, bottom: Self.bottomGap, right: 0)
        if list.contentInset != insets {
            let wasPinned = pinnedOnce && isPinned
            list.contentInset = insets
            list.verticalScrollIndicatorInsets = UIEdgeInsets(top: topInset, left: 0, bottom: 0, right: 0)
            if wasPinned { pinAfterLayout() }
        }
        if list.frame != bounds { list.frame = bounds }
        pinIfReady()
        // A new width (Duo fold/unfold, rotation) reflows every row; on the end, stay there.
        if pinned, widthChanged { pinAfterLayout() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
        if window != nil {
            follower.attach(list)
            #if DEBUG
            startSampler()
            #endif
        } else {
            follower.detach()
            #if DEBUG
            sampler?.invalidate()
            sampler = nil
            #endif
        }
    }

    private func pinIfReady() {
        guard !pinnedOnce, bounds.width > 0, bounds.height > 0, !items.isEmpty else { return }
        pinnedOnce = true
        list.layoutIfNeeded()
        list.scrollToBottom(animated: false)
        reportEdges()
    }

    private func pinAfterLayout() {
        list.layoutIfNeeded()
        list.scrollToBottom(animated: false)
    }

    func scrollToBottom(animated: Bool) {
        list.scrollToBottom(animated: animated && window != nil)
    }

    // MARK: Scrolling

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        reportEdges()
    }

    private func reportEdges() {
        guard pinnedOnce else { return }
        let distance = list.maximumContentOffset.y - list.contentOffset.y
        let far = distance > list.bounds.height
        if far != farFromEnd {
            farFromEnd = far
            DispatchQueue.main.async { [weak self] in self?.onFarFromEnd(far) }
        }
        // On the end (as `StreamEdges.atBottom`): arrivals stop counting as unseen.
        let pinned = distance <= 60
        if pinned != pinnedReported {
            pinnedReported = pinned
            DispatchQueue.main.async { [weak self] in self?.onPinned(pinned) }
        }
        if hasOlder, list.contentOffset.y - list.minimumContentOffset.y < 600 {
            DispatchQueue.main.async { [weak self] in self?.onNearTop() }
        }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        dragBeganPinned = isPinned && KeyboardPresence.shared.up
        keyboardWentWithDrag = false
        follower.cancel()
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        lastDragEnd = CACurrentMediaTime()
        guard dragBeganPinned else { return }
        if keyboardWentWithDrag || !KeyboardPresence.shared.up {
            // The swipe took the keyboard: no momentum, back on the end.
            targetContentOffset.pointee = scrollView.contentOffset
            DispatchQueue.main.async { [weak self] in self?.repin() }
        } else {
            // The keyboard stays until the release decides; its notification re-pins then.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, !self.keyboardWentWithDrag else { return }
                self.dragBeganPinned = false
            }
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        lastDragEnd = CACurrentMediaTime()
    }

    private func keyboardWillChange(endTop: CGFloat) {
        let screen = window?.screen.bounds.height ?? bounds.height
        guard dragBeganPinned, !KeyboardPresence.isUp(endTop: endTop, screenHeight: screen) else { return }
        keyboardWentWithDrag = true
        // The release's notification comes before the pan ends (20–110ms): re-pinned then, at
        // `scrollViewWillEndDragging`; after it, now.
        let state = list.panGestureRecognizer.state
        if state != .began, state != .changed { repin() }
    }

    private func repin() {
        guard dragBeganPinned else { return }
        dragBeganPinned = false
        keyboardWentWithDrag = false
        repinUntil = CACurrentMediaTime() + 0.5
        list.nextScrollFrequency = Self.repinFrequency
        list.scrollToBottom(animated: window != nil)
        StreamLog.note("lvk re-pin from \(String(format: "%.1f", list.maximumContentOffset.y - list.contentOffset.y))pt")
    }

    @objc private func tapped() { onTap() }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    // MARK: Debug

    #if DEBUG
    /// With `RAFT_STREAM_LOG=1`: the last row's bottom as drawn on screen, the keyboard's drawn
    /// top and the list's offset, every frame one of them changes (how far the end moves a frame).
    private func startSampler() {
        guard StreamLog.enabled, sampler == nil else { return }
        let target = DisplayLinkTarget()
        target.action = { [weak self] in self?.sample() }
        let link = CADisplayLink(target: target, selector: #selector(DisplayLinkTarget.tick))
        link.add(to: .main, forMode: .common)
        sampler = link
    }

    private func sample() {
        guard let window, let last = list.content.last, let row = list.rowView(for: last.id) else { return }
        let shownOffset = list.layer.presentation()?.bounds.origin.y ?? list.contentOffset.y
        let shownFrame = row.layer.presentation()?.frame ?? row.frame
        let listTop = list.convert(CGPoint(x: 0, y: list.contentOffset.y), to: window).y
        let end = listTop + shownFrame.maxY - shownOffset
        let keyboard = KeyboardScrollFollower.keyboardShownTop(near: list) ?? -1
        let line = String(format: "lvk frame end=%.1f kb=%.1f off=%.1f shown=%.1f h=%.1f", end, keyboard, list.contentOffset.y, shownOffset, list.bounds.height)
        guard line != lastSample else { return }
        lastSample = line
        StreamLog.note(line)
    }
    #endif
}

/// The stream as a ListViewKit list (`LVKChatContainer`).
struct LVKChatList: UIViewRepresentable {
    let items: [LVKChatItem]
    let topInset: CGFloat
    let hasOlder: Bool
    let styleKey: String
    let controller: LVKChatController
    let render: (LVKChatItem) -> AnyView
    let onNearTop: () -> Void
    let onTap: () -> Void
    let onPinned: (Bool) -> Void
    let onFarFromEnd: (Bool) -> Void

    func makeUIView(context: Context) -> LVKChatContainer {
        let container = LVKChatContainer()
        container.controller = controller
        controller.container = container
        return container
    }

    func updateUIView(_ container: LVKChatContainer, context: Context) {
        container.controller = controller
        controller.container = container
        container.render = render
        container.onNearTop = onNearTop
        container.onTap = onTap
        container.onPinned = onPinned
        container.onFarFromEnd = onFarFromEnd
        container.hasOlder = hasOlder
        container.topInset = topInset
        container.update(items: items, environment: context.environment, styleKey: styleKey)
    }
}
