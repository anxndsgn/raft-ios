import ListViewKit
import Litext
import SwiftUI
import UIKit

// MARK: ListViewKit stream (every channel, build 8)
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

    /// Ends the momentum a release left (as `UIScrollView.setContentOffset(_:animated: false)`
    /// does: ListViewKit's override of it moves the offset without stopping UIKit's deceleration).
    func stopMomentum() {
        guard isDecelerating else { return }
        let selector = #selector(UIScrollView.setContentOffset(_:animated:))
        typealias Set = @convention(c) (AnyObject, Selector, CGPoint, Bool) -> Void
        let set = unsafeBitCast(class_getMethodImplementation(UIScrollView.self, selector), to: Set.self)
        set(self, selector, contentOffset, false)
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
        // ListViewKit rows clip; the SwiftUI list never did. A row draws past its box: the
        // presence light sits 4pt below the avatar (past a one-line row's bottom), and the
        // body's last-line overflow (`LitextBodyLabel`). Both fall in the next row's top
        // padding, as in the SwiftUI list. ListViewKit clips a row itself while it unfolds.
        clipsToBounds = false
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
    var onLanded: (String?) -> Void = { _ in }
    var hasOlder = false
    /// A message to open on (search, Activity, a notification): the first layout centres it
    /// instead of resting on the end (`land`). Taken once.
    var landingTarget: String?
    private var landed = false
    /// The floating title's inset (`headerInset`): the first row starts below it and the status
    /// bar (`listTop`). The page's GeometryReader ignores the top safe area, so its proxy has
    /// none to give: the status bar is read from the window here (build 8: at the top of the
    /// history the first date line sat under the title pill, 62pt short on the Pro Max).
    var topInset: CGFloat = 0 {
        didSet { if topInset != oldValue { setNeedsLayout() } }
    }
    weak var controller: LVKChatController?

    /// The space below the last row, above the composer (`BottomPin.gap`).
    static let bottomGap: CGFloat = 12
    /// The re-pin after a swipe's dismissal: one ease-in-out curve over a duration (a spring's
    /// tail left the last point to ~0.6s), from rest (the swipe's momentum is dropped), its
    /// peak speed kept under `repinPeakSpeed` (`repinPeak`× the mean), within `repinDuration`.
    /// Timed from its first drawn frame: the keyboard's leaving lays the page out first (an
    /// ~80ms stall on the simulator), and a curve begun at the release caught up in one 36pt
    /// step. 0.32 at most: with that stall, settled ~0.4s after the release.
    static let repinDuration: ClosedRange<TimeInterval> = 0.25...0.31
    /// 20pt a 60Hz frame.
    static let repinPeakSpeed: CGFloat = 1200
    /// Cosine ramps over the first and last quarter, steady between: peak 1/(1 − 0.25) of the mean.
    static let repinRamp: Double = 0.25
    static var repinPeak: Double { 1 / (1 - repinRamp) }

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
    /// The keyboard's drawn top when a pinned drag began (how far the drag has taken it).
    private var keyboardRestTop: CGFloat?
    private var lastDragEnd: CFTimeInterval = 0
    /// A re-pin of ours is running: the keyboard follower stands aside.
    private var repinUntil: CFTimeInterval = 0
    private var repinLink: CADisplayLink?
    private var repinReleased: CFTimeInterval = 0
    private var repinRun: (start: CFTimeInterval, from: CGFloat, duration: TimeInterval)?
    /// The curve's own clock: a frame at most a tick (a stall delays the curve, never skips it).
    private var repinClock: (elapsed: TimeInterval, last: CFTimeInterval) = (0, 0)
    /// The re-pin's own offset writes (`repinTick`): any other change during a re-pin is the
    /// layout's (`layoutMovedDuringRepin`).
    private var repinWriting = false
    /// The offset at the last `scrollViewDidScroll`.
    private var lastOffsetY: CGFloat = 0
    private var asideCounter = 0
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
                    row.show(self.hosted(item, lift: row.lift, drawn: true))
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
            drawnHeights = [:]
            list.reloadData()
            if pinned { pinAfterLayout() }
        }
        self.styleKey = styleKey
        guard new != items else { return }
        let old = items
        items = new
        // A changed row is measured afresh (its drawn height was for what it showed before).
        if !drawnHeights.isEmpty {
            let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for item in new where before[item.id] != item { drawnHeights[item.id] = nil }
        }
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
        StreamLog.note(String(format: "lvk anchor %@ kept: offset +%.1f, now %.1f below the top (was %.1f)", String(anchor.id.suffix(6)), dy, list.rectForRow(with: anchor.id).minY - list.contentOffset.y, anchor.offset))
    }

    /// `drawn`: the row on screen (not the sizer). Its content reports its height as laid out
    /// (`rowDrew`) and sits at the row's top: a row taller than its content (measured before an
    /// image came in) is not centred on it, a gap above and below.
    private func hosted(_ item: LVKChatItem, lift: LVKRowLift?, drawn: Bool = false) -> AnyView {
        let id = item.id
        let view = render(item)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self] size in
                guard drawn else { return }
                self?.rowDrew(id, size: size)
            }
            .frame(maxWidth: .infinity, maxHeight: drawn ? .infinity : nil, alignment: .topLeading)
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
        if drawnWidth != width {
            drawnWidth = width
            drawnHeights = [:]
        }
        if let drawn = drawnHeights[item.id] { return drawn }
        sizer.rootView = hosted(item, lift: nil)
        let size = sizer.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        return max(1, ceil(size.height))
    }

    /// Rows drawn at another height than they were measured at: a row's content changed size
    /// after it was measured, not its item (build 8 §x: an image whose size came with its load —
    /// the 4:3 placeholder measured, the real ratio drawn, 50–90pt of blank around the row — a
    /// thread summary, a card filled in). Measured again at the height drawn, which wins over
    /// the sizer's for that row until its item changes (the sizer's fresh view has none of the
    /// row's state). Coalesced to one pass a turn; on the end, the end stays.
    private var drawnHeights: [String: CGFloat] = [:]
    private var drawnWidth: CGFloat = 0
    private var remeasure: Set<String> = []

    private func rowDrew(_ id: String, size: CGSize) {
        let drawn = max(1, ceil(size.height))
        // Laid out at the list's width only (a row view mounting is sized from zero).
        guard drawnWidth > 0, abs(size.width - drawnWidth) < 1, list.content.contains(where: { $0.id == id }) else { return }
        let laid = list.rectForRow(with: id).height
        guard laid > 0, abs(drawn - laid) >= 1, drawnHeights[id] != drawn else { return }
        drawnHeights[id] = drawn
        let first = remeasure.isEmpty
        remeasure.insert(id)
        StreamLog.note(String(format: "lvk row %@ drawn %.1f, laid out %.1f: measured again", String(id.suffix(6)), drawn, laid))
        guard first else { return }
        DispatchQueue.main.async { [weak self] in self?.remeasureDrawnRows() }
    }

    private func remeasureDrawnRows() {
        let ids = remeasure.filter { id in list.content.contains { $0.id == id } }
        remeasure = []
        guard !ids.isEmpty else { return }
        let pinned = pinnedOnce && isPinned && !list.isScrollOffsetOwnedByUser && repinRun == nil
        list.invalidateLayout(forRowsWith: Array(ids), animated: false)
        list.layoutIfNeeded()
        if pinned { list.scrollToBottom(animated: false) }
        lastOffsetY = list.contentOffset.y
    }

    // MARK: Layout

    private var isPinned: Bool { list.isScrolledToBottom(tolerance: 4) }

    /// Held on the end with nobody else moving the list: a keyboard resize keeps the end there.
    private var followsKeyboard: Bool {
        pinnedOnce && isPinned && !list.isScrollOffsetOwnedByUser && CACurrentMediaTime() >= repinUntil && repinRun == nil
    }

    var draggedRecently: Bool {
        list.isTracking || list.isDragging || CACurrentMediaTime() - lastDragEnd < 0.35
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let pinned = pinnedOnce && isPinned && !list.isScrollOffsetOwnedByUser
        let widthChanged = bounds.width != lastWidth
        lastWidth = bounds.width
        let top = listTop
        let insets = UIEdgeInsets(top: top, left: 0, bottom: Self.bottomGap, right: 0)
        if list.contentInset != insets {
            let wasPinned = pinnedOnce && isPinned
            list.contentInset = insets
            list.verticalScrollIndicatorInsets = UIEdgeInsets(top: top, left: 0, bottom: 0, right: 0)
            if wasPinned { pinAfterLayout() }
        }
        if list.frame != bounds { list.frame = bounds }
        pinIfReady()
        // A new width (Duo fold/unfold, rotation) reflows every row; on the end, stay there.
        if pinned, widthChanged { pinAfterLayout() }
    }

    /// Where the rows start: under the status bar (the part of the window's top safe area this
    /// view reaches into) and the floating title.
    private var listTop: CGFloat {
        guard let window else { return topInset }
        let reach = window.safeAreaInsets.top - convert(CGPoint.zero, to: window).y
        return topInset + max(0, reach)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
        if window != nil {
            follower.attach(list)
            adoptAsContentScrollView()
            #if DEBUG
            startSampler()
            #endif
        } else {
            follower.detach()
            stopRepin()
            #if DEBUG
            sampler?.invalidate()
            sampler = nil
            #endif
        }
    }

    /// The iOS 26 top scroll edge (the soft blur under the status bar and the title capsule):
    /// the bars find the page's scroll view on their own only once it scrolls (XIN 6048: #all
    /// opened sharp under the header, blurred after a scroll; on the folded Duo not even then).
    /// The list is made its page's content scroll view for the top edge as it comes into the
    /// window, its edge soft as the SwiftUI stream's (`scrollEdgeEffectStyle(.soft, for: .top)`).
    private func adoptAsContentScrollView() {
        list.topEdgeEffect.style = .soft
        list.topEdgeEffect.isHidden = false
        list.bottomEdgeEffect.isHidden = true
        var responder: UIResponder? = next
        var controllers: [UIViewController] = []
        while let current = responder {
            if let controller = current as? UIViewController { controllers.append(controller) }
            responder = current.next
        }
        if let navigation = controllers.lazy.compactMap({ $0.navigationController }).first, let top = navigation.topViewController, !controllers.contains(top) {
            controllers.append(top)
        }
        for controller in controllers where !(controller is UINavigationController) {
            controller.setContentScrollView(list, for: .top)
        }
        #if DEBUG
        StreamLog.note("lvk content scroll view for the top edge: \(controllers.map { String(describing: type(of: $0)).prefix(40) })")
        #endif
    }

    private func pinIfReady() {
        guard !pinnedOnce, bounds.width > 0, bounds.height > 0, !items.isEmpty else { return }
        pinnedOnce = true
        list.layoutIfNeeded()
        if !land() { list.scrollToBottom(animated: false) }
        // Again with the rows in: the page's controllers are all in place by now.
        adoptAsContentScrollView()
        reportEdges()
    }

    /// The first layout on the landing target, as the SwiftUI stream lands (`AnchoredLanding`):
    /// centred in the visible area (under the title, over the composer), kept inside the content
    /// (a message near either end sits as near the centre as the content allows). ListViewKit
    /// measures the rows the viewport shows there before it moves; the rows above and below are
    /// measured as they come in, the list keeping what is on screen in place. A target not among
    /// the rows (not a row of this stream) rests on the end, as the SwiftUI stream's landing
    /// does. Reports the row landed on (nil: none), for the highlight.
    private func land() -> Bool {
        guard !landed, let target = landingTarget else { return false }
        landed = true
        let present = items.contains { $0.id == target }
        if present {
            // ListViewKit measures the rows around it on the way (`scrollToRow`), then the
            // offset is the SwiftUI stream's (`landingOffset`), twice: on the measured frame.
            for _ in 0..<2 {
                list.scrollToRow(with: target, at: .middle, animated: false)
                list.layoutIfNeeded()
                let y = Self.landingOffset(row: list.rectForRow(with: target), height: list.bounds.height, top: list.contentInset.top, range: list.minimumContentOffset.y...list.maximumContentOffset.y)
                list.setContentOffset(CGPoint(x: list.contentOffset.x, y: y), animated: false)
                list.layoutIfNeeded()
            }
            lastOffsetY = list.contentOffset.y
            let rect = list.rectForRow(with: target)
            StreamLog.note(String(format: "lvk landed on %@: row %.1f–%.1f, offset %.1f (%.1f…%.1f)", String(target.suffix(6)), rect.minY, rect.maxY, list.contentOffset.y, list.minimumContentOffset.y, list.maximumContentOffset.y))
        } else {
            StreamLog.note("lvk landing target \(target.suffix(6)) not a row: on the end")
        }
        DispatchQueue.main.async { [weak self] in self?.onLanded(present ? target : nil) }
        return present
    }

    /// The landing's offset, as the SwiftUI stream lands (`AnchoredLanding.finalStep`): there the
    /// row's middle ends up half the visible height (title to composer) below the screen's top
    /// edge, the centre it works out taken from the visible top while the scroll view measures
    /// from its own (measured on the Pro Max: the same message's row 376pt from the top, with
    /// the visible area 120…870). Kept inside the content: a message near either end sits as
    /// near there as the content allows.
    static func landingOffset(row: CGRect, height: CGFloat, top: CGFloat, range: ClosedRange<CGFloat>) -> CGFloat {
        let wanted = row.midY - max(0, height - top) / 2
        return min(max(wanted, range.lowerBound), range.upperBound)
    }

    private func pinAfterLayout() {
        list.layoutIfNeeded()
        list.scrollToBottom(animated: false)
    }

    /// Jump to latest from far up (a landing's window, a long read): the last screens only are
    /// scrolled through, as the SwiftUI stream's jump approaches its end (`jumpApproachRows`).
    func scrollToBottom(animated: Bool) {
        let animated = animated && window != nil
        if animated {
            list.layoutIfNeeded()
            let approach = list.maximumContentOffset.y - 1.5 * list.bounds.height
            if list.contentOffset.y < approach {
                list.stopMomentum()
                list.setContentOffset(CGPoint(x: list.contentOffset.x, y: approach), animated: false)
                list.layoutIfNeeded()
            }
        }
        list.scrollToBottom(animated: animated)
    }

    // MARK: Scrolling

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let y = list.contentOffset.y
        let moved = y - lastOffsetY
        lastOffsetY = y
        if repinRun != nil, !repinWriting, !list.isTracking, UIView.inheritedAnimationDuration == 0, abs(moved) >= 0.5 { layoutMovedDuringRepin(moved) }
        reportEdges()
    }

    /// A shallow hold's release (the keyboard dragged ≤40% down, then let go): UIKit dismisses
    /// the keyboard in 0.10–0.16s and the page's layout grows the list by the rest of the
    /// keyboard in one step, which moved the offset onto the new end at once: the list jumped
    /// +60 / +111pt (Pro Max) and +98pt (Duo) in one frame, ahead of the re-pin. The step is drawn
    /// from where the list was, on the re-pin's own curve (≤20pt a frame); the re-pin goes on
    /// from the new offset. A step and its undo in one turn (the layout's back and forth) cancel.
    private func layoutMovedDuringRepin(_ moved: CGFloat) {
        repinRun?.from += moved
        let duration = min(max(Self.repinPeak * TimeInterval(abs(moved) / Self.repinPeakSpeed), Self.repinDuration.lowerBound), Self.repinDuration.upperBound)
        let samples = 24
        let animation = CAKeyframeAnimation(keyPath: "bounds.origin.y")
        animation.values = (0...samples).map { -moved * CGFloat(1 - Self.repinCurve(Double($0) / Double(samples))) }
        animation.calculationMode = .linear
        animation.duration = duration
        animation.isAdditive = true
        animation.fillMode = .removed
        animation.isRemovedOnCompletion = true
        asideCounter += 1
        // Under the keyboard follower's keys: a touch puts the list back on its model (`cancel`).
        list.layer.add(animation, forKey: "raft.keyboardFollow.repinAside.\(asideCounter)")
        StreamLog.note(String(format: "lvk re-pin: the layout moved the offset %.1f, drawn from where the list was over %.3fs", moved, duration))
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
        keyboardRestTop = dragBeganPinned ? KeyboardScrollFollower.keyboardShownTop(near: list) : nil
        follower.cancel()
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        lastDragEnd = CACurrentMediaTime()
        StreamLog.note(String(format: "lvk drag end: began pinned %d, keyboard went %d, up %d, rest %.1f, shown %.1f, velocity %.2f", dragBeganPinned ? 1 : 0, keyboardWentWithDrag ? 1 : 0, KeyboardPresence.shared.up ? 1 : 0, keyboardRestTop ?? -1, KeyboardScrollFollower.keyboardShownTop(near: list) ?? -1, velocity.y))
        guard dragBeganPinned else { return }
        if keyboardWentWithDrag || !KeyboardPresence.shared.up || keyboardGoesWithRelease(velocity: velocity.y) {
            // The swipe took the keyboard: no momentum, back on the end. Released with the
            // keyboard dragged most of the way down, UIKit lets it go but tells only ~0.3s
            // later (the list was parked meanwhile): re-pinned at the release.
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

    /// Released with the keyboard dragged at least half way down and the finger not going back
    /// up: UIKit dismisses it (it puts it back only for an upward fling or a short drag).
    private func keyboardGoesWithRelease(velocity: CGFloat) -> Bool {
        guard let rest = keyboardRestTop, let shown = KeyboardScrollFollower.keyboardShownTop(near: list), let window else { return false }
        let hidden = window.screen.bounds.height
        guard hidden - rest > 1 else { return false }
        let done = (shown - rest) / (hidden - rest)
        // `velocity`: the offset's, points per ms; a finger going down lowers the offset.
        let goes = done >= 0.5 && velocity <= 0.1
        StreamLog.note(String(format: "lvk release: keyboard %.0f%% down, velocity %.2f → %@", done * 100, velocity, goes ? "re-pin now" : "wait for the keyboard"))
        return goes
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
        let distance = list.maximumContentOffset.y - list.contentOffset.y
        StreamLog.note("lvk re-pin from \(String(format: "%.1f", distance))pt")
        guard window != nil, abs(distance) >= 0.5 else {
            list.scrollToBottom(animated: false)
            return
        }
        let duration = min(max(Self.repinPeak * TimeInterval(abs(distance) / Self.repinPeakSpeed), Self.repinDuration.lowerBound), Self.repinDuration.upperBound)
        repinUntil = CACurrentMediaTime() + duration + 0.05
        repinLink?.invalidate()
        // From rest: the release's momentum (a keyboard notification after the release) would
        // carry the list on for a frame before the curve took it back.
        list.stopMomentum()
        repinRun = (0, list.contentOffset.y, duration)
        repinReleased = CACurrentMediaTime()
        let target = DisplayLinkTarget()
        target.action = { [weak self] in self?.repinTick() }
        let link = CADisplayLink(target: target, selector: #selector(DisplayLinkTarget.tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        repinLink = link
    }

    /// A frame of the re-pin: on the curve towards the end as it is now (the keyboard's leaving
    /// grows the list meanwhile), the last frame on it exactly.
    private func repinTick() {
        guard let run = repinRun, let link = repinLink else { return }
        if list.isTracking {
            stopRepin()
            return
        }
        if run.start == 0 {
            // The first frame drawn: the curve's clock starts here (`repinDuration`).
            // From where it is drawn now (anything that moved it since `repin` is not undone).
            list.stopMomentum()
            repinRun?.start = link.timestamp
            repinRun?.from = list.contentOffset.y
            repinClock = (0, link.timestamp)
            return
        }
        let frame = max(link.targetTimestamp - link.timestamp, 1.0 / 120)
        repinClock.elapsed += min(link.targetTimestamp - repinClock.last, frame)
        repinClock.last = link.targetTimestamp
        let t = min(max(repinClock.elapsed / run.duration, 0), 1)
        let p = Self.repinCurve(t)
        let target = list.maximumContentOffset.y
        repinWriting = true
        list.setContentOffset(CGPoint(x: list.contentOffset.x, y: run.from + (target - run.from) * CGFloat(p)), animated: false)
        repinWriting = false
        if t >= 1 {
            StreamLog.note(String(format: "lvk re-pin settled %.3fs after its first frame, %.3fs after the release", CACurrentMediaTime() - run.start, CACurrentMediaTime() - repinReleased))
            stopRepin()
        }
    }

    /// From rest to rest: cosine ramps (`repinRamp`) and a steady middle.
    static func repinCurve(_ u: Double) -> Double {
        let a = repinRamp, v = repinPeak
        func ramp(_ x: Double) -> Double { v / 2 * (x - a / .pi * sin(.pi * x / a)) }
        if u <= 0 { return 0 }
        if u >= 1 { return 1 }
        if u < a { return ramp(u) }
        if u > 1 - a { return 1 - ramp(1 - u) }
        return v * a / 2 + v * (u - a)
    }

    private func stopRepin() {
        repinLink?.invalidate()
        repinLink = nil
        repinRun = nil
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
        guard let window, !list.content.isEmpty else { return }
        let shownOffset = list.layer.presentation()?.bounds.origin.y ?? list.contentOffset.y
        let listTop = list.convert(CGPoint(x: 0, y: list.contentOffset.y), to: window).y
        // The last row's drawn bottom (-1 off screen), and a row in the middle of the screen:
        // its id and drawn top (how far the content moves a frame while reading).
        var end: CGFloat = -1
        if let last = list.content.last, let row = list.rowView(for: last.id) {
            end = listTop + (row.layer.presentation()?.frame ?? row.frame).maxY - shownOffset
        }
        var probe = "-"
        let visible = Array(list.indicesForVisibleRows).sorted()
        if !visible.isEmpty {
            let index = visible[visible.count / 2]
            if list.content.indices.contains(index), let row = list.rowView(for: list.content[index].id) {
                probe = String(format: "%@@%.1f", String(list.content[index].id.suffix(6)), listTop + (row.layer.presentation()?.frame ?? row.frame).minY - shownOffset)
            }
        }
        let keyboard = KeyboardScrollFollower.keyboardShownTop(near: list) ?? -1
        let line = String(format: "lvk frame end=%.1f kb=%.1f off=%.1f shown=%.1f h=%.1f rows=%d mid=%@", end, keyboard, list.contentOffset.y, shownOffset, list.bounds.height, list.content.count, probe)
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
    var landOn: String? = nil
    let render: (LVKChatItem) -> AnyView
    let onNearTop: () -> Void
    let onTap: () -> Void
    let onPinned: (Bool) -> Void
    let onFarFromEnd: (Bool) -> Void
    var onLanded: (String?) -> Void = { _ in }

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
        container.onLanded = onLanded
        if container.landingTarget == nil { container.landingTarget = landOn }
        container.hasOlder = hasOlder
        container.topInset = topInset
        container.update(items: items, environment: context.environment, styleKey: styleKey)
    }
}
