import ListViewKit
import Litext
import SwiftUI
import UIKit

// MARK: ListViewKit stream (every conversation, build 9)
//
// A conversation's messages in a ListViewKit `ListView` instead of the SwiftUI `LazyVStack`
// (`LVKSwitch`): channels, DMs, tasks' conversations, threads and the task page's discussion.
// Rows are the SwiftUI rows (`MessageRowView` and friends) hosted one per list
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
        case typing(agentId: String?, presence: Presence?, entry: ChatEntry?)
        case loadingOlder
        /// A row of the page's own above or around the messages, drawn by the page (`render`):
        /// a thread's parent and its reply count, the task page's head, a loading or empty
        /// state. `key` is what it draws (equal keys draw the same); the reading position the
        /// list keeps as rows come in above is never one of these (`readingAnchor`).
        case header(String)
    }

    let id: String
    let kind: Kind
    var row: MessageRowModel?
    var highlighted = false
    /// The first of its run (a thread's first reply, under the reply count: no top padding).
    var first = false

    var isHeader: Bool {
        if case .header = kind { return true }
        return false
    }

    /// A card's row (a question card, or another action card): a change of its card is drawn at
    /// once and the rows around it slide (`LVKChatContainer.slideRows`).
    var isQuestionCard: Bool { ActionCardMerge.carriesCard(row?.message?.actionMetadata) }

    /// The server's position of the row's message (nil: a date line, a pending send, a header).
    var seq: Int64? {
        let entry: ChatEntry? = switch kind {
        case .entry(let entry): entry
        case .typing(_, _, let entry): entry
        case .loadingOlder, .header: nil
        }
        switch entry?.kind {
        case .message(let message, _)?, .system(let message)?, .taskHandoff(let message, _)?: return message.seq
        default: return nil
        }
    }

    /// Whether a long press opens the row's actions menu.
    var isMessage: Bool {
        guard let row else { return false }
        return row.state != .deleted && (row.message != nil || row.pending != nil)
    }

    static func == (lhs: LVKChatItem, rhs: LVKChatItem) -> Bool {
        lhs.id == rhs.id && lhs.kind == rhs.kind && lhs.row == rhs.row && lhs.highlighted == rhs.highlighted && lhs.first == rhs.first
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
    /// The row's quote blocks, in its space (`QuoteBlockFrame`).
    var quoteFrames: [UUID: CGRect] = [:]
    /// Set while a long press that began on a quote block lifts its row: no Quote (§24.5).
    static var pressStartedOnQuote = false
    /// When a row was last lifted by a long press: the button under the finger (a quote
    /// block) does not act on that touch's release.
    static var liftedAt: CFTimeInterval = 0
    static var justLifted: Bool { CACurrentMediaTime() - liftedAt < 1.5 }
    /// §23.6: a long message opening or folding (`change` flips it): the list measures the row
    /// again and keeps the reading position (`LVKChatContainer.resizeRow`).
    var resize: ((_ expanding: Bool, _ change: () -> Void) -> Void)?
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
    /// How far the list row reaches past the row's content on each side: the page's side safe
    /// areas the list runs under (Duo folded: the trailing rail, `LVKChatStream`). Full-width
    /// backgrounds (the located message's flash) reach out by it; text stays inside.
    @Entry var lvkRowSideOutset = EdgeInsets()
}

/// A message the list opens on (`LVKChatContainer.land`).
struct LVKLanding: Equatable {
    enum Placement: Equatable {
        /// Centred in the visible area, as the SwiftUI stream lands (search, Activity, a
        /// notification → a message); the page flashes it.
        case middle
        /// Its top at the visible top, under the title (a thread's first unread reply).
        case top
    }

    let id: String
    var placement: Placement = .middle
}

/// The page's handle on its list (scroll requests from SwiftUI).
@MainActor
final class LVKChatController {
    /// What the next content change ends with.
    enum Settle: Equatable {
        /// On the end: sprung there (a send), or at once (`animated` false: the newest page
        /// replacing a window away from it, a send from there).
        case end(animated: Bool)
        /// On a row, unless the list was touched since it opened (a thread shown at its top
        /// while its replies loaded, then opening at its first unread one).
        case row(LVKLanding)
        /// On a row the person asked for (the first unread message on a page just loaded).
        case jump(LVKLanding)
    }

    weak var container: LVKChatContainer?
    /// Taken by the next content change.
    var nextUpdate: Settle?

    /// The next content change ends with the list sprung to its end (a send).
    var revealsNextUpdate: Bool {
        get { nextUpdate == .end(animated: true) }
        set { nextUpdate = newValue ? .end(animated: true) : nil }
    }

    func scrollToBottom(animated: Bool) { container?.scrollToBottom(animated: animated) }

    /// Back to the first row (the task page's title: its head).
    func scrollToTop(animated: Bool) { container?.scrollToTop(animated: animated) }

    /// A quote's jump (§24.3): the row sprung to the middle; false when it is not a row.
    func scrollToRow(_ id: String) -> Bool { container?.scrollToRow(id) ?? false }

    /// A row's top to the visible top (the unread line); false when it is not a row.
    func bringToTop(_ id: String, animated: Bool) -> Bool { container?.bringToTop(id, animated: animated) ?? false }

    /// Some of the row is on screen (Back to reply, §24.3).
    func isRowVisible(_ id: String) -> Bool { container?.isRowVisible(id) ?? false }

    /// Where the row sits on screen (its top under the list's top) and the visible height: Back
    /// to reply's "a screen away" (§24.3), steady while older pages come in above.
    func screenPosition(of id: String) -> (offset: CGFloat, screen: CGFloat)? { container?.screenPosition(of: id) }

    /// Writing begins (`LVKChatContainer.holdEndForWriting`).
    func holdEndForWriting(reach: CGFloat) { container?.holdEndForWriting(reach: reach) }

    /// A row's bottom brought into view (`LVKChatContainer.revealBottom`).
    func revealBottom(of id: String, margin: CGFloat = 12) { container?.revealBottom(of: id, margin: margin) }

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

    /// The hosted content drawn for what it shows now, on this frame (not on the hosting
    /// view's next pass).
    func drawNow() {
        layoutIfNeeded()
        host?.view.setNeedsLayout()
        host?.view.layoutIfNeeded()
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
        let point = recognizer.location(in: self)
        LVKRowLift.pressStartedOnQuote = lift.quoteFrames.values.contains { $0.contains(point) }
        defer { LVKRowLift.pressStartedOnQuote = false }
        LVKRowLift.liftedAt = CACurrentMediaTime()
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
            // A table's cell scrolled out of the table's frame is not under the finger.
            if let block = SideScrollView.around(label), !block.bounds.contains(block.convert(point, from: self)) { return false }
            over = label.layoutLines.contains { label.viewRect(fromLayoutRect: $0.rect).insetBy(dx: -4, dy: -3).contains(local) }
            return over
        }
        return over
    }

    private final class LongPressGate: NSObject, UIGestureRecognizerDelegate {
        weak var row: LVKHostRow?

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let row, row.isMessage, row.lift.lift != nil else { return false }
            // A finger moving a table or code sideways, or stopping it, does not lift the row.
            let point = gestureRecognizer.location(in: row)
            if let block = SideScrollView.around(row.hitTest(point, with: nil)), block.isDragging || block.isDecelerating { return false }
            return !row.isOverText(gestureRecognizer.location(in: row))
        }

        /// With the row's buttons (a quote block, §24.3): a long press on one still lifts the row.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }
}

/// The list's host view: lays the list out over its bounds, keeps the insets, and runs the
/// stream's scroll rules (opens on the end, at its top or on a message, follows arrivals on the
/// end, re-pins after a swipe that took the keyboard down, keeps the reading position when
/// older messages come in above).
final class LVKChatContainer: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate, CodeWrapFollower {
    let list = LVKList()
    var render: (LVKChatItem) -> AnyView = { _ in AnyView(EmptyView()) }
    var onNearTop: () -> Void = {}
    /// Near the end of a window loaded from the oldest (`hasNewer`, the task page).
    var onNearBottom: () -> Void = {}
    var onTap: () -> Void = {}
    var onBeginDragging: () -> Void = {}
    var onPinned: (Bool) -> Void = { _ in }
    var onFarFromEnd: (Bool) -> Void = { _ in }
    var onLanded: (String?) -> Void = { _ in }
    /// What the list shows, told when it changes: the `seq` of the last message on screen, and
    /// whether `watchedRow` (the unread line) is. Nil: not wanted.
    var onShown: ((_ lastSeq: Int64?, _ watched: Bool) -> Void)?
    var watchedRow: String?
    /// The list is moved to measure, not for the person (`bringToTop`): nothing is reported.
    private var findsRow = false
    private var shownReported: (lastSeq: Int64?, watched: Bool)?
    var hasOlder = false
    /// Newer pages follow below (loaded from the oldest, the task page): the end is not the
    /// conversation's, and resting on it keeps nothing (`followsEnd`).
    var hasNewer = false
    /// Opens at its top (the task page, a thread of a few replies) instead of on its end; a
    /// landing whose message is not a row rests there too. Read at the first layout with rows.
    /// Such a list keeps its end in view (arrivals, the keyboard, a row measured again) only
    /// once it was taken there (`followsEnd`), as the SwiftUI stream's hold (`holdsBottom`).
    var opensAtTop = false
    /// A message to open on (search, Activity, a notification; a thread's first unread reply):
    /// the first layout puts it there instead of on the resting edge (`land`). Taken once.
    var landing: LVKLanding?
    private var landed = false
    /// The landing placed at the opening: placed again while the page settles around the list
    /// (its height, its top inset), for a moment and until the list is touched.
    private var placedLanding: LVKLanding? {
        didSet {
            placedUntil = placedLanding == nil ? 0 : CACurrentMediaTime() + 1.5
            landingWatch?.invalidate()
            landingWatch = nil
            guard placedLanding != nil else {
                revealLanding()
                return
            }
            // Rows measured inside the list (an image's, a long message's) move the landed row
            // without a layout of the container: looked at every frame while it settles.
            let watch = CADisplayLink(target: LandingWatchTarget(self), selector: #selector(LandingWatchTarget.tick(_:)))
            watch.add(to: .main, forMode: .common)
            landingWatch = watch
        }
    }
    private var placedUntil: CFTimeInterval = 0
    /// Ends itself when the container is gone (`LandingWatchTarget`).
    private var landingWatch: CADisplayLink?

    fileprivate func watchLanding() {
        guard settlingLanding != nil else {
            landingWatch?.invalidate()
            landingWatch = nil
            revealLanding()
            return
        }
        guard window != nil else { return }
        keepLanding()
        guard let hidden = landingHidden else { return }
        landingStillFrames += 1
        let now = CACurrentMediaTime()
        if landingStillFrames >= Self.landingStillFramesToShow || now >= hidden.deadline {
            StreamLog.note(String(format: "lvk landing shown %.3fs after it landed (%@)", now - hidden.since, landingStillFrames >= Self.landingStillFramesToShow ? "still" : "deadline"))
            revealLanding()
        }
    }

    /// A landing's list is drawn only once its row stays put (build 9 review d: pushed from
    /// Search, the page's bars and the rows around the target came in over ~0.3s and the
    /// landing was placed again 3–5 times as they did). Hidden from the opening until the row
    /// has not moved for this many frames, at most `landingHideLimit`; then it fades in where
    /// it ends, and the page flashes it (`onLanded`).
    static let landingStillFramesToShow = 8
    static let landingHideLimit: CFTimeInterval = 0.8
    private var landingHidden: (since: CFTimeInterval, deadline: CFTimeInterval, target: String)?
    private var landingStillFrames = 0

    /// The landed row moved (placed again): its stillness counts from here.
    private func landingMoved() {
        landingStillFrames = 0
    }

    private func revealLanding() {
        guard let hidden = landingHidden else { return }
        landingHidden = nil
        if window != nil {
            UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) { self.list.alpha = 1 }
        } else {
            list.alpha = 1
        }
        let target = hidden.target
        DispatchQueue.main.async { [weak self] in self?.onLanded(target) }
    }

    /// The opening's landing while it is still being placed again (`placedLanding`).
    private var settlingLanding: LVKLanding? {
        guard let placedLanding, CACurrentMediaTime() < placedUntil, !touched, !list.isScrollOffsetOwnedByUser else { return nil }
        return placedLanding
    }
    /// The floating title's inset (`headerInset`): the first row starts below it and the status
    /// bar (`listTop`). The page's GeometryReader ignores the top safe area, so its proxy has
    /// none to give: the status bar is read from the window here (build 8: at the top of the
    /// history the first date line sat under the title pill, 62pt short on the Pro Max).
    var topInset: CGFloat = 0 {
        didSet { if topInset != oldValue { setNeedsLayout() } }
    }
    /// The page's side safe areas, which the list runs under (Colo 6122: content passes under
    /// the Duo's rail, as under the iPhone's tab bar): every row is inset by them
    /// (`hosted`), the scroll indicator too. Zero on an iPhone held upright. A change refills
    /// the rows (`LVKChatStream` puts them in the style key).
    var sideInsets = EdgeInsets() {
        didSet { if sideInsets != oldValue { setNeedsLayout() } }
    }
    /// The page's safe-area top on screen (`LVKChatStream`, SwiftUI's global space): the bars
    /// standing over the list's top, which the window's safe area does not hold — a DM's header
    /// under the navigation bar, the title block of the vertical bar (Duo folded). Nil: the
    /// window's safe-area top.
    var safeTop: CGFloat? {
        didSet {
            guard safeTop != oldValue else { return }
            setNeedsLayout()
            #if DEBUG
            if StreamLog.enabled {
                StreamLog.note(String(format: "lvk safe top set %.1f: tracking %d, off %.1f", safeTop ?? -1, list.isTracking ? 1 : 0, list.contentOffset.y))
            }
            #endif
        }
    }
    weak var controller: LVKChatController?

    /// The space below the last row, above the composer (`BottomPin.gap`).
    static let bottomGap: CGFloat = 12
    /// The space kept between the last row and a toast that keeps the end clear.
    static let toastGap: CGFloat = 8
    /// The top of a toast that keeps the end clear (`RaftToastItem.keepsListClear`), global.
    /// Held on the end, the list eases its last rows up above it, and back down as it goes
    /// (build 9 review 4: "Answer sent" covered the "You answered" line of the card just
    /// answered).
    var toastTop: CGFloat? {
        didSet {
            guard toastTop != oldValue else { return }
            var target: CGFloat = 0
            if let toastTop, let window {
                let bottom = convert(CGPoint(x: 0, y: bounds.maxY), to: window).y
                target = max(0, bottom - toastTop + Self.toastGap - Self.bottomGap)
                StreamLog.note(String(format: "lvk toast top %.1f, list bottom %.1f: lift %.1f", toastTop, bottom, target))
            }
            guard abs(target - toastLift) >= 0.5 || liftLink != nil else { return }
            let holds = pinnedOnce && keepsEnd && !list.isScrollOffsetOwnedByUser && window != nil
            guard holds || liftLink != nil else {
                toastLift = target
                setNeedsLayout()
                return
            }
            liftFrom = toastLift
            liftTo = target
            liftBegan = CACurrentMediaTime()
            if liftLink == nil {
                let link = CADisplayLink(target: ToastLiftTarget(self), selector: #selector(ToastLiftTarget.tick(_:)))
                link.add(to: .main, forMode: .common)
                liftLink = link
            }
        }
    }
    /// The room over the composer's gap kept for the toast now (eased, `toastTop`).
    private var toastLift: CGFloat = 0
    private var liftFrom: CGFloat = 0
    private var liftTo: CGFloat = 0
    private var liftBegan: CFTimeInterval = 0
    private var liftLink: CADisplayLink?
    static let toastLiftDuration: TimeInterval = 0.3

    /// A frame of the lift: the inset eased (ease in-out), the end kept on it unless a finger
    /// took the list.
    fileprivate func stepToastLift() {
        let t = min(1, (CACurrentMediaTime() - liftBegan) / Self.toastLiftDuration)
        let eased = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
        toastLift = liftFrom + (liftTo - liftFrom) * CGFloat(eased)
        let insets = listInsets
        if list.contentInset != insets {
            list.contentInset = insets
            if !list.isTracking && !list.isDragging {
                list.layoutIfNeeded()
                list.setContentOffset(CGPoint(x: list.contentOffset.x, y: list.maximumContentOffset.y), animated: false)
            }
        }
        if t >= 1 {
            liftLink?.invalidate()
            liftLink = nil
        }
    }

    /// Below the last row: the gap over the composer, and the room kept for a toast.
    private var bottomInset: CGFloat { Self.bottomGap + toastLift }

    private var listInsets: UIEdgeInsets {
        UIEdgeInsets(top: listTop, left: 0, bottom: bottomInset, right: 0)
    }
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
    /// A list that opened at its top keeps its end from now on (`keepsEnd`): it was taken there
    /// (a send, jump to latest, writing near it, `holdEndForWriting`) or came to rest there after
    /// a scroll, with more rows than fit. A drag lets go of it.
    private var followsEnd = false
    /// A finger has scrolled the list since it opened: a placement after the opening
    /// (`LVKChatController.Settle.row`) is not made.
    private var touched = false
    /// Writing began a little short of the end (`holdEndForWriting`): the keyboard's resize
    /// takes the list onto its end, inside the resize's animation (`layoutSubviews`).
    private var writingMoveUntil: CFTimeInterval = 0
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
    /// The last keyboard frame change: when it began, its duration and curve.
    private var keyboardMotion: LVKKeyboardMotion?
    /// When the list last took a new height (`resizeList`).
    private var lastResize: CFTimeInterval = 0
    /// A row's bottom to bring above the keyboard along the keyboard's resize (`revealBottom`).
    private var pendingReveal: (id: String, margin: CGFloat, until: CFTimeInterval)?
    private var slideCounter = 0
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
                    let id = item.id
                    row.lift.resize = { [weak self] expanding, change in
                        guard let self else { return change() }
                        self.resizeRow(id, expanding: expanding, change: change)
                    }
                    row.show(self.hosted(item, lift: row.lift, drawn: true))
                }
        }
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        list.addGestureRecognizer(tap)
        keyboardToken = NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { [weak self] note in
            let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0.25
            let curve = (note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.uintValue ?? 7
            MainActor.assumeIsolated {
                self?.keyboardMotion = LVKKeyboardMotion(began: CACurrentMediaTime(), duration: duration, curve: curve)
                self?.keyboardWillChange(endTop: end.minY)
            }
        }
        follower.allowed = { [weak self] in self?.followsKeyboard ?? false }
        follower.holdsEnd = { [weak self] in self?.followsKeyboard ?? false }
        follower.solvesBeginFromKeyboard = true
        CodeWrapPreference.shared.follow(self)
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
            let pinned = keepsEnd
            // Not on the end: the first row on screen keeps its place (§23.7, the collapse
            // setting turned off or on: every long message opens or folds at once).
            let anchor = pinned || !pinnedOnce ? nil : readingAnchor(before: items)
            self.styleKey = styleKey
            drawnHeights = [:]
            lastDrawn = [:]
            list.reloadData()
            if pinned { pinAfterLayout() }
            if let anchor {
                list.layoutIfNeeded()
                restore(anchor)
            }
        }
        self.styleKey = styleKey
        let settle = controller?.nextUpdate
        controller?.nextUpdate = nil
        guard new != items else {
            // Nothing changed (the newest page was what the list held): the settle still runs.
            if pinnedOnce, let settle { apply(settle, pinned: false) }
            return
        }
        let old = items
        items = new
        var indexMap: [String: Int] = Dictionary(minimumCapacity: new.count)
        for (idx, item) in new.enumerated() { indexMap[item.id] = idx }
        itemIndexById = indexMap
        nearTopReported = false
        nearBottomReported = false

        // Fast path when IDs and count are identical (e.g., 10 Hz streaming chunk, reaction edit):
        // avoids allocating a `previous` dictionary over all N items.
        var slide: (before: [String: CGRect], cards: Set<String>)?
        let sameOrder = new.count == old.count && zip(old, new).allSatisfy { $0.id == $1.id }
        if sameOrder {
            var changedIds: [String] = []
            for i in 0..<new.count where old[i] != new[i] {
                let id = new[i].id
                drawnHeights[id] = nil
                changedIds.append(id)
            }
            if !changedIds.isEmpty, pinnedOnce, window != nil {
                let shown = shownRowFrames()
                var cards = Set<String>()
                for id in changedIds where shown[id] != nil {
                    if let idx = indexMap[id], new[idx].isQuestionCard || old[idx].isQuestionCard {
                        cards.insert(id)
                    }
                }
                if !cards.isEmpty { slide = (shown, cards) }
            }
        } else {
            let previous = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            // A changed row is measured afresh (its drawn height was for what it showed before).
            if !drawnHeights.isEmpty {
                for item in new where previous[item.id] != item { drawnHeights[item.id] = nil }
            }
            // A question card on screen that changed (answered, ended, sending): drawn at once at its
            // new size, the rows around it sliding there (`slideRows`).
            if pinnedOnce, window != nil {
                let shown = shownRowFrames()
                let cards = Set(new.filter { item in
                    guard let was = previous[item.id], was != item, shown[item.id] != nil else { return false }
                    return item.isQuestionCard || was.isQuestionCard
                }.map(\.id))
                if !cards.isEmpty { slide = (shown, cards) }
            }
        }
        let pinned = !pinnedOnce || keepsEnd
        if new.count > old.count, !old.isEmpty, zip(old, new).allSatisfy({ $0 == $1 }) {
            // A send, an arrival, a newer page: appended, nothing above revisited.
            list.append(contentsOf: new[old.count...])
        } else {
            var toEnd = false
            if case .end? = settle { toEnd = true }
            let anchor = pinned || toEnd ? nil : readingAnchor(before: new)
            list.apply(new)
            if let anchor { restore(anchor) }
        }
        guard pinnedOnce else {
            // Through the layout: the insets (the bars over the list) and the list's frame
            // first, then the opening (`pinIfReady`).
            setNeedsLayout()
            layoutIfNeeded()
            return
        }
        if let slide, settle == nil {
            // On the end it stays there at once (not sprung): the slide draws the move.
            if pinned && !list.isScrollOffsetOwnedByUser {
                list.layoutIfNeeded()
                list.scrollToBottom(animated: false)
            }
            slideRows(from: slide.before, resized: slide.cards)
        } else {
            apply(settle, pinned: pinned)
        }
        keepLanding()
        reportEdges()
    }

    /// The rows on screen and where they are drawn in the list's bounds (content minus offset).
    private func shownRowFrames() -> [String: CGRect] {
        let content = list.content
        var frames: [String: CGRect] = [:]
        for index in list.indicesForVisibleRows where content.indices.contains(index) {
            let id = content[index].id
            frames[id] = list.rectForRow(with: id).offsetBy(dx: 0, dy: -list.contentOffset.y)
        }
        return frames
    }

    /// How long rows slide to their new places when a question card changes size (A: 0.25–0.4s).
    static let slideDuration: CFTimeInterval = 0.3

    /// A slide's length and curve for its longest move (`travel`, pt): a short one eases out over
    /// `slideDuration`; a long one (an answered card closing 220pt on the end, every row above it
    /// coming down) takes 0.4s on a near-even curve, so no frame carries much more than another
    /// (eased out over 0.3s its first 30fps frame moved 50pt). The curve's control points.
    nonisolated static func slideMotion(travel: CGFloat) -> (duration: CFTimeInterval, curve: [Float]) {
        travel <= 90 ? (0.3, [0, 0, 0.58, 1]) : (0.4, [0.33, 0.33, 0.9, 1])
    }

    /// Rows that moved on screen because rows in `resized` changed height (already laid out at
    /// their new places): drawn from where they were (`before`) to there (`slideMotion`), and
    /// the resized rows' boxes closing or opening on the same curve, their content (drawn at its
    /// new size at once, `drawNow`) cut at the box meanwhile. No row stands over another on any
    /// frame, and none jumps (build 9 qcard review A: the old card stood at its full height over
    /// the rows below for ~0.9s, then they snapped).
    private func slideRows(from before: [String: CGRect], resized: Set<String>) {
        list.layoutIfNeeded()
        let content = list.content
        let rows: [(id: String, now: CGRect)] = list.indicesForVisibleRows.sorted().filter { content.indices.contains($0) }.map { index in
            let id = content[index].id
            return (id, list.rectForRow(with: id).offsetBy(dx: 0, dy: -list.contentOffset.y))
        }
        let starts = Self.slideStarts(rows: rows, before: before)
        var slides: [(view: UIView, host: LVKHostRow?, dy: CGFloat, dh: CGFloat)] = []
        var travel: CGFloat = 0
        for row in rows {
            guard let view = list.rowView(for: row.id) else { continue }
            let host = view as? LVKHostRow
            if resized.contains(row.id) { host?.drawNow() }
            guard let start = starts[row.id] else { continue }
            let from = Self.visibleStart(start, now: row.now, visibleHeight: list.bounds.height)
            let dh = from.height - row.now.height
            let anchor = view.layer.anchorPoint.y
            // The box's top from `from.minY` to `now.minY` while its height goes from one to the
            // other: the layer's position carries both.
            let dy = (from.minY + anchor * from.height) - (row.now.minY + anchor * row.now.height)
            guard abs(dy) >= 0.5 || abs(dh) >= 0.5 else { continue }
            travel = max(travel, abs(from.minY - row.now.minY), abs(from.maxY - row.now.maxY))
            slides.append((view, host, dy, dh))
        }
        let motion = Self.slideMotion(travel: travel)
        let points = motion.curve
        CATransaction.begin()
        var clipped: [LVKHostRow] = []
        for (view, host, dy, dh) in slides {
            slideCounter += 1
            let timing = CAMediaTimingFunction(controlPoints: points[0], points[1], points[2], points[3])
            if abs(dy) >= 0.5 {
                let slide = CABasicAnimation(keyPath: "position.y")
                slide.fromValue = dy
                slide.toValue = 0
                slide.isAdditive = true
                slide.duration = motion.duration
                slide.timingFunction = timing
                view.layer.add(slide, forKey: "raft.slide.\(slideCounter)")
            }
            if abs(dh) >= 0.5 {
                let box = CABasicAnimation(keyPath: "bounds.size.height")
                box.fromValue = dh
                box.toValue = 0
                box.isAdditive = true
                box.duration = motion.duration
                box.timingFunction = timing
                view.layer.add(box, forKey: "raft.slideBox.\(slideCounter)")
                if let host, !host.clipsToBounds {
                    host.clipsToBounds = true
                    clipped.append(host)
                }
            }
        }
        let moved = slides.count
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated {
                for host in clipped { host.clipsToBounds = false }
            }
        }
        CATransaction.commit()
        lastOffsetY = list.contentOffset.y
        if moved > 0 {
            StreamLog.note(String(format: "lvk slide: %d rows, %.0fpt over %.2fs (%@ resized)", moved, travel, motion.duration, resized.map { String($0.suffix(6)) }.sorted().joined(separator: ",")))
        }
    }

    /// A slide's start (`from`, list-visible coordinates) kept to the screen: a box's part off
    /// screen does not travel in (build 9 qcard review: an answered card whose top stood 250pt
    /// above the screen, the rows below it held, slid its summary down from there — a blank band
    /// for four frames, then 100pt frames). A row's top starts at most at the screen's top, its
    /// bottom at most at the screen's bottom; a row wholly off screen starts just past the edge.
    /// (Not nearer than that: the rows next to it slide from where they stood, a box started
    /// nearer its end leaves a blank band between them.)
    nonisolated static func visibleStart(_ from: CGRect, now: CGRect, visibleHeight: CGFloat) -> CGRect {
        if abs(from.height - now.height) < 0.5 {
            if from.maxY < 0 { return CGRect(x: from.minX, y: max(from.minY, min(now.minY, -now.height)), width: from.width, height: from.height) }
            if from.minY > visibleHeight { return CGRect(x: from.minX, y: min(from.minY, max(now.minY, visibleHeight)), width: from.width, height: from.height) }
            return from
        }
        let top = max(from.minY, min(now.minY, 0))
        let bottom = min(from.maxY, max(now.maxY, visibleHeight))
        guard bottom > top else { return from }
        return CGRect(x: from.minX, y: top, width: from.width, height: bottom - top)
    }

    /// Where each row on screen (`rows`, in order, with their frames now) is drawn from: its
    /// frame before (`before`), else carried by the nearest row above that was there (its
    /// bottom edge's move), else by the nearest below (its top edge's). Nil: nothing known.
    nonisolated static func slideStarts(rows: [(id: String, now: CGRect)], before: [String: CGRect]) -> [String: CGRect] {
        var starts: [String: CGRect] = [:]
        for row in rows {
            if let was = before[row.id] { starts[row.id] = CGRect(x: row.now.minX, y: was.minY, width: row.now.width, height: was.height) }
        }
        for (position, row) in rows.enumerated() where starts[row.id] == nil {
            var move: CGFloat?
            for above in stride(from: position - 1, through: 0, by: -1) {
                if let was = before[rows[above].id] {
                    move = was.maxY - rows[above].now.maxY
                    break
                }
            }
            if move == nil {
                for below in rows.indices.dropFirst(position + 1) {
                    if let was = before[rows[below].id] {
                        move = was.minY - rows[below].now.minY
                        break
                    }
                }
            }
            if let move { starts[row.id] = row.now.offsetBy(dx: 0, dy: move) }
        }
        return starts
    }

    /// After a content change: the page's request (`LVKChatController.Settle`), else on the end
    /// when the list kept it (`pinned`).
    private func apply(_ settle: LVKChatController.Settle?, pinned: Bool) {
        switch settle {
        case .end(let animated)?:
            placedLanding = nil
            if animated {
                scrollToBottom(animated: true)
            } else {
                followsEnd = !hasNewer
                list.stopMomentum()
                pinAfterLayout()
                lastOffsetY = list.contentOffset.y
            }
        case .row(let landing)?:
            guard !touched, !list.isScrollOffsetOwnedByUser else { return }
            place(landing)
            placedLanding = landing
            StreamLog.note("lvk placed on \(landing.id.suffix(6)) after the opening (\(landing.placement == .top ? "top" : "middle"))")
        case .jump(let landing)?:
            place(landing)
            placedLanding = landing
        case nil:
            if pinned && !list.isScrollOffsetOwnedByUser {
                list.scrollToBottom(animated: window != nil)
            }
        }
    }

    /// The first row on screen and how far below the visible top it starts: kept there as the
    /// rows change. Not a header (`LVKChatItem.isHeader`) when rows come in or go above the
    /// first message row on screen: older replies come in under a thread's parent and its reply
    /// count, and the replies on screen stay where they are, not the parent. A header that only
    /// changed (the parent's reactions, an edit) keeps its place: at the top, the top stays.
    private func readingAnchor(before new: [LVKChatItem]) -> (id: String, offset: CGFloat)? {
        let content = list.content
        let visible = list.indicesForVisibleRows.sorted().filter { content.indices.contains($0) }
        guard var index = visible.first else { return nil }
        if content[index].isHeader, let reply = visible.first(where: { !content[$0].isHeader }) {
            let replyId = content[reply].id
            let above = content[..<reply].map(\.id)
            let aboveNow = new.prefix { $0.id != replyId }.map(\.id)
            if above != aboveNow { index = reply }
        }
        // A row cut by the top that changes (a question card shrinking to its answer once sent):
        // the next row keeps its place, so the change happens above it, in view. Anchored on its
        // own top, the shrink went up out of sight and the rows under it rose by it in one frame
        // (build 9 qcard review: the answered card was off screen).
        let top = list.contentOffset.y + list.contentInset.top
        if list.rectForRow(with: content[index].id).minY < top - 0.5,
           let changed = new.first(where: { $0.id == content[index].id }), changed != content[index],
           let next = visible.first(where: { $0 > index }) {
            index = next
        }
        let id = content[index].id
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
        let side = sideInsets
        let view = render(item)
            .frame(maxWidth: .infinity, alignment: .leading)
            // The list runs under the side safe areas (the Duo's rail); the rows keep out of them.
            .padding(.leading, side.leading)
            .padding(.trailing, side.trailing)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self] size in
                guard drawn else { return }
                self?.rowDrew(item, size: size)
            }
            // `minHeight: 0`: a drawn row's content grown before the row is measured again (a
            // card's Other… field opening) overflows below the row's top, not centred on it — the
            // hosting view centres a root taller than itself (a 26pt blip up and back).
            .frame(minHeight: drawn ? 0 : nil, maxHeight: drawn ? .infinity : nil, alignment: .topLeading)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .coordinateSpace(name: LVKRowLift.space)
            .environment(\.lvkRowLift, lift)
            .environment(\.litextMessageBody, true)
            .environment(\.lvkRowSideOutset, side)
            // A row view reused for another item starts its SwiftUI state afresh.
            .id(item.id)
        guard let environment else { return AnyView(view) }
        // The page's environment (its stores, the interactions, Dynamic Type, the scheme); the
        // row's own entries above win over it.
        var env = environment
        env.lvkRowLift = lift
        env.litextMessageBody = true
        env.lvkRowSideOutset = side
        return AnyView(view.environment(\.self, env))
    }

    private func measure(_ item: LVKChatItem, width: CGFloat) -> CGFloat {
        if drawnWidth != width {
            drawnWidth = width
            drawnHeights = [:]
            lastDrawn = [:]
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
    private var itemIndexById: [String: Int] = [:]
    private var nearTopReported = false
    private var nearBottomReported = false
    /// Every row's content height as last drawn at the list's width (`rowDrew`), kept even when
    /// it matched the laid-out height then: `verifyShownRows` compares it again after a fold.
    private var lastDrawn: [String: CGFloat] = [:]

    private func rowDrew(_ item: LVKChatItem, size: CGSize) {
        let id = item.id
        let drawn = max(1, ceil(size.height))
        if drawnWidth > 0, abs(size.width - drawnWidth) < 1 { lastDrawn[id] = drawn }
        // Laid out at the list's width only (a row view mounting is sized from zero). Only a
        // view of the row's current item: the view of the item it replaced, still on screen
        // while the row reloads, reported its old height after the new one was measured (build
        // 9 qcard review: a question card going to Expired kept its open height, 59pt of blank
        // under it).
        let currentItem: LVKChatItem? = itemIndexById[id].flatMap { idx in
            let content = list.content
            return content.indices.contains(idx) && content[idx].id == id ? content[idx] : content.first(where: { $0.id == id })
        } ?? list.content.first(where: { $0.id == id })
        guard drawnWidth > 0, abs(size.width - drawnWidth) < 1, currentItem == item else { return }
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
        let pinned = pinnedOnce && keepsEnd && !list.isScrollOffsetOwnedByUser && repinRun == nil
        let anchor = pinned ? nil : anchorUnderCutRow(changing: ids)
        // A question card drawn at another height than measured: slid there too (`slideRows`).
        let shown = shownRowFrames()
        let cards = ids.filter { id in shown[id] != nil && list.content.contains { $0.id == id && $0.isQuestionCard } }
        list.invalidateLayout(forRowsWith: Array(ids), animated: false)
        list.layoutIfNeeded()
        if pinned { list.scrollToBottom(animated: false) }
        if let anchor { restore(anchor) }
        if window != nil, !cards.isEmpty { slideRows(from: shown, resized: cards) }
        lastOffsetY = list.contentOffset.y
    }

    /// §23.6: a long message opening (Show more) or folding (Show less) in place. Opening: the
    /// offset stays, so everything above the control keeps its place and the rows below are
    /// pushed down; the end is no longer followed. Folding: with the message's top on screen
    /// the top stays; with it above the screen the control (the row's bottom) stays, the
    /// message's first lines coming back above it. The row's box slides between the heights
    /// (`slideRows`), or changes at once with Reduce Motion.
    func resizeRow(_ id: String, expanding: Bool, change: () -> Void) {
        guard pinnedOnce, list.content.contains(where: { $0.id == id }) else {
            change()
            return
        }
        let shown = shownRowFrames()
        let was = list.rectForRow(with: id)
        let topInView = was.minY >= list.contentOffset.y + list.contentInset.top - 0.5
        let bottomOnScreen = was.maxY - list.contentOffset.y
        if expanding { followsEnd = false }
        list.stopMomentum()
        change()
        drawnHeights[id] = nil
        remeasure.remove(id)
        list.invalidateLayout(forRowsWith: [id], animated: false)
        list.layoutIfNeeded()
        if !expanding, !topInView {
            let dy = (list.rectForRow(with: id).maxY - list.contentOffset.y) - bottomOnScreen
            if abs(dy) >= 0.5 {
                list.compensateScrollOffset(by: dy)
                list.layoutIfNeeded()
            }
        }
        let now = list.rectForRow(with: id)
        StreamLog.note(String(format: "lvk collapse %@ %@: %.1f→%.1f, top %.1f→%.1f, bottom %.1f→%.1f on screen", String(id.suffix(6)), expanding ? "open" : "fold", was.height, now.height, was.minY - (list.contentOffset.y), now.minY - list.contentOffset.y, bottomOnScreen, now.maxY - list.contentOffset.y))
        if window != nil, !UIAccessibility.isReduceMotionEnabled {
            slideRows(from: shown, resized: [id])
        } else {
            (list.rowView(for: id) as? LVKHostRow)?.drawNow()
        }
        lastOffsetY = list.contentOffset.y
        reportEdges()
        // Build 14 (b13 review, Duo): after Show more/less and a scroll, rows stood over each
        // other — a row laid out at a height its content no longer had (a diagram card inside
        // a fold drawn after the measure, the sizer's fresh view). Once the slide is over,
        // every row on screen is checked against its drawn height and laid out again if off.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.slideMotion(travel: .greatestFiniteMagnitude).duration + 0.05) { [weak self] in
            self?.verifyShownRows()
        }
    }

    /// Every code block wraps, or stops wrapping (`CodeWrapPreference`): the rows with code are
    /// measured again and drawn at once. The block whose button was tapped stays where it is on
    /// screen, whatever changes above it; without one, the end when the list rests on it, else
    /// the first row on screen.
    func followCodeWrap(holding block: UIView?) -> @MainActor () -> Void {
        let held = block.flatMap { $0.isDescendant(of: list) ? $0 : nil }
        let heldTop = held.map { $0.convert($0.bounds.origin, to: self).y }
        let pinned = held == nil && pinnedOnce && keepsEnd
        let anchor = held != nil || pinned || !pinnedOnce ? nil : readingAnchor(before: items)
        return { [weak self, weak held] in
            guard let self else { return }
            // A header row (a thread's parent) may hold code its item does not show.
            let ids = items.filter { $0.isHeader || MessageMarkup.hasBlocks($0.row?.text ?? "") }.map(\.id)
            guard !ids.isEmpty else { return }
            for id in ids {
                drawnHeights[id] = nil
                lastDrawn[id] = nil
                remeasure.remove(id)
            }
            if held != nil {
                placedLanding = nil
                list.stopMomentum()
            }
            list.invalidateLayout(forRowsWith: ids, animated: false)
            guard pinnedOnce, window != nil else { return }
            list.layoutIfNeeded()
            for index in list.indicesForVisibleRows where list.content.indices.contains(index) {
                (list.rowView(for: list.content[index].id) as? LVKHostRow)?.drawNow()
            }
            if let held, let heldTop, held.isDescendant(of: list) {
                let moved = held.convert(held.bounds.origin, to: self).y - heldTop
                let wanted = min(max(list.contentOffset.y + moved, list.minimumContentOffset.y), max(list.maximumContentOffset.y, list.minimumContentOffset.y))
                if abs(wanted - list.contentOffset.y) >= 0.5 {
                    list.compensateScrollOffset(by: wanted - list.contentOffset.y)
                    list.layoutIfNeeded()
                }
            } else if pinned, !list.isScrollOffsetOwnedByUser {
                list.scrollToBottom(animated: false)
            } else if let anchor {
                restore(anchor)
            }
            lastOffsetY = list.contentOffset.y
            reportEdges()
            DispatchQueue.main.async { [weak self] in self?.verifyShownRows() }
        }
    }

    /// Rows on screen laid out at another height than their content was last drawn at: measured
    /// again at the drawn height (`remeasureDrawnRows`). After a fold and when a scroll settles.
    func verifyShownRows() {
        guard drawnWidth > 0 else { return }
        let content = list.content
        for index in list.indicesForVisibleRows where content.indices.contains(index) {
            let id = content[index].id
            guard let drawn = lastDrawn[id] else { continue }
            let laid = list.rectForRow(with: id).height
            guard laid > 0, abs(drawn - laid) >= 1 else { continue }
            drawnHeights[id] = drawn
            remeasure.insert(id)
        }
        guard !remeasure.isEmpty else { return }
        StreamLog.note("lvk verify: \(remeasure.count) rows off their drawn height")
        remeasureDrawnRows()
    }

    /// The first row on screen changing height while cut by the top (a question card going to
    /// Undo, sending, its answer): the row under it keeps its place, as `readingAnchor` does for
    /// a changed item. Nil otherwise (the offset stays, as before).
    private func anchorUnderCutRow(changing ids: Set<String>) -> (id: String, offset: CGFloat)? {
        let content = list.content
        let visible = list.indicesForVisibleRows.sorted().filter { content.indices.contains($0) }
        guard let first = visible.first, ids.contains(content[first].id),
              list.rectForRow(with: content[first].id).minY < list.contentOffset.y + list.contentInset.top - 0.5,
              let next = visible.first(where: { $0 > first }) else { return nil }
        let id = content[next].id
        return (id, list.rectForRow(with: id).minY - list.contentOffset.y)
    }

    // MARK: Layout

    private var isPinned: Bool { list.isScrolledToBottom(tolerance: 4) }

    /// A quote's jump (§24.3) is under way from the end: the list still reads as on it, and a
    /// row changing then (the target's flash) pinned it back to the end, so the tap seemed lost.
    private var rowJumping = false
    private var rowJumpToken = 0

    /// Resting on the end and keeping it there: rows coming in, a row measured again, the
    /// keyboard and the composer resizing the list. A list that opened at its top only once it
    /// was taken there (`followsEnd`): a short thread or task discussion stays at its top as it
    /// grows, as the SwiftUI stream's top anchor kept it ("pinning its bottom pushed the parent
    /// up out of sight").
    private var keepsEnd: Bool {
        guard isPinned, !rowJumping else { return false }
        return !opensAtTop || followsEnd
    }

    /// More rows than fit: the end is not the top.
    private var overflows: Bool { list.maximumContentOffset.y - list.minimumContentOffset.y >= 0.5 }

    /// Held on the end with nobody else moving the list: a keyboard resize keeps the end there.
    private var followsKeyboard: Bool {
        pinnedOnce && keepsEnd && !list.isScrollOffsetOwnedByUser && CACurrentMediaTime() >= repinUntil && repinRun == nil
    }

    var draggedRecently: Bool {
        list.isTracking || list.isDragging || CACurrentMediaTime() - lastDragEnd < 0.35
    }

    override func layoutSubviews() {
        #if DEBUG
        let began = CACurrentMediaTime()
        defer {
            let took = CACurrentMediaTime() - began
            if StreamLog.enabled, took > 0.03 { StreamLog.note(String(format: "lvk layout took %.0fms (h %.1f)", took * 1000, bounds.height)) }
        }
        #endif
        super.layoutSubviews()
        let pinned = pinnedOnce && keepsEnd && !list.isScrollOffsetOwnedByUser
        let widthChanged = bounds.width != lastWidth
        lastWidth = bounds.width
        let top = listTop
        let insets = UIEdgeInsets(top: top, left: 0, bottom: bottomInset, right: 0)
        if list.contentInset != insets {
            let wasPinned = pinnedOnce && keepsEnd
            // Resting at its top (opened there, the bars' height coming in): the first row stays
            // under them.
            let wasAtTop = pinnedOnce && !wasPinned && list.contentOffset.y <= list.minimumContentOffset.y + 0.5 && !list.isScrollOffsetOwnedByUser
            list.contentInset = insets
            list.verticalScrollIndicatorInsets = indicatorInsets(top: top)
            if let placed = settlingLanding {
                // Landed before the bars settled (a push from Search: the safe top passes through
                // made-up values first): the row goes where the landing says under the real top.
                place(placed)
                StreamLog.note(String(format: "lvk landing placed again under the top %.1f: offset %.1f", top, list.contentOffset.y))
            } else if wasPinned {
                pinAfterLayout()
            } else if wasAtTop {
                list.setContentOffset(CGPoint(x: list.contentOffset.x, y: list.minimumContentOffset.y), animated: false)
            }
        }
        if list.frame != bounds {
            resizeList()
        }
        let indicators = indicatorInsets(top: top)
        if list.verticalScrollIndicatorInsets != indicators { list.verticalScrollIndicatorInsets = indicators }
        pinIfReady()
        // A new width (Duo fold/unfold, rotation) reflows every row; on the end, stay there.
        if pinned, widthChanged { pinAfterLayout() }
        keepLanding()
    }

    /// The scroll indicator's insets: under the top bars, and clear of the side safe areas the
    /// list runs under (the rail).
    private func indicatorInsets(top: CGFloat) -> UIEdgeInsets {
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        return UIEdgeInsets(
            top: top,
            left: rtl ? sideInsets.trailing : sideInsets.leading,
            bottom: 0,
            right: rtl ? sideInsets.leading : sideInsets.trailing
        )
    }

    /// The opening's landing kept where it says while the page settles (`settlingLanding`): the
    /// rows around it measured (estimated first: an image, a long message), the list sized, its
    /// top inset come in. Placed again when its row has drifted.
    private func keepLanding() {
        guard let placed = settlingLanding, list.content.contains(where: { $0.id == placed.id }) else { return }
        let row = list.rectForRow(with: placed.id)
        let range = list.minimumContentOffset.y...list.maximumContentOffset.y
        let wanted: CGFloat = switch placed.placement {
        case .middle: Self.landingOffset(row: row, height: list.bounds.height, top: list.contentInset.top, range: range)
        case .top: Self.topOffset(row: row, top: list.contentInset.top, range: range)
        }
        guard abs(wanted - list.contentOffset.y) >= 0.5 else { return }
        let from = list.contentOffset.y
        place(placed)
        StreamLog.note(String(format: "lvk landing kept on %@: offset %.1f → %.1f", String(placed.id.suffix(6)), from, list.contentOffset.y))
    }

    /// The list takes the container's new frame (the keyboard, the composer's height, a fold).
    /// ListViewKit keeps a list resting on its end there (`keepBottomAcrossResize`), inside the
    /// resize's animation. A list that does not keep its end (`keepsEnd`: opened at its top, not
    /// taken to the end) keeps its offset instead: a short thread or task discussion counts as
    /// resting on its end, and the keyboard pushed it up by what it then covered. Writing begun a
    /// little short of the end (`holdEndForWriting`) is taken onto it, along the same resize.
    private func resizeList() {
        let before = list.contentOffset.y
        let oldHeight = list.frame.height
        let keeps = !pinnedOnce || oldHeight <= 0 || keepsEnd || list.isScrollOffsetOwnedByUser
        let writing = pinnedOnce && followsEnd && CACurrentMediaTime() < writingMoveUntil && bounds.height < oldHeight
        list.frame = bounds
        if let placed = settlingLanding, !writing, abs(oldHeight - bounds.height) >= 0.5 {
            // Landed while the page was still sizing the list (pushed from Search, the list
            // came in short): the row goes where the landing says in the list's real height.
            place(placed)
            StreamLog.note(String(format: "lvk landing placed again in the height %.0f→%.0f: offset %.1f", oldHeight, bounds.height, list.contentOffset.y))
            return
        }
        lastResize = CACurrentMediaTime()
        if let pending = pendingReveal, bounds.height < oldHeight - 0.5, CACurrentMediaTime() < pending.until {
            // A question card's field took the keyboard: its bottom comes above it along the
            // keyboard's resize, on its curve (build 9 qcard review B: sprung after it, a 40pt frame).
            pendingReveal = nil
            list.layoutIfNeeded()
            if !keeps {
                // Not held on the end (a thread opened at its top): ListViewKit's keep of the end
                // in this layout is taken back, the reveal moves the list from where it was (build
                // 9 qcard review B, a thread: the end kept outside the keyboard's animation, 242pt
                // up in one frame, the card's field then in view and no reveal).
                let kept = min(max(before, list.minimumContentOffset.y), list.maximumContentOffset.y)
                if abs(list.contentOffset.y - kept) >= 0.5 {
                    StreamLog.note(String(format: "lvk resize %.0f→%.0f: offset kept at %.1f for the reveal (moved to %.1f)", oldHeight, bounds.height, kept, list.contentOffset.y))
                    list.contentOffset.y = kept
                }
            }
            revealAlongKeyboard(pending.id, margin: pending.margin, remaining: nil)
            lastOffsetY = list.contentOffset.y
            return
        }
        // Only the origin or the width (the page settling): ListViewKit's own measuring moves stand.
        guard !keeps || writing, abs(oldHeight - bounds.height) >= 0.5 else { return }
        list.layoutIfNeeded()
        if writing {
            writingMoveUntil = 0
            let end = list.maximumContentOffset.y
            if abs(list.contentOffset.y - end) >= 0.5 {
                StreamLog.note(String(format: "lvk writing: onto the end %.1f → %.1f along the resize (%.0f→%.0f, animated %d)", list.contentOffset.y, end, oldHeight, bounds.height, UIView.inheritedAnimationDuration > 0 ? 1 : 0))
                list.contentOffset.y = end
            }
            lastOffsetY = list.contentOffset.y
            return
        }
        let kept = min(max(before, list.minimumContentOffset.y), list.maximumContentOffset.y)
        if abs(list.contentOffset.y - kept) >= 0.5 {
            StreamLog.note(String(format: "lvk resize %.0f→%.0f: offset kept at %.1f (not held on the end; moved to %.1f)", oldHeight, bounds.height, kept, list.contentOffset.y))
            list.contentOffset.y = kept
        }
        lastOffsetY = list.contentOffset.y
    }

    /// Where the rows start: under the bars over the list's top (`safeTop`, else the window's
    /// safe-area top: the status bar) and the floating title.
    private var listTop: CGFloat {
        guard let window else { return topInset }
        let reach = (safeTop ?? window.safeAreaInsets.top) - convert(CGPoint.zero, to: window).y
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
        // Called from a content change too, before this view's layout: the list takes its frame
        // first (build 9 review d: a landing pushed from Search was placed in a list still 0pt
        // tall, and placed again as the height came in).
        if list.frame != bounds { list.frame = bounds }
        list.layoutIfNeeded()
        if !land() { rest() }
        // Again with the rows in: the page's controllers are all in place by now.
        adoptAsContentScrollView()
        reportEdges()
    }

    /// The opening's resting edge: the end, or (`opensAtTop`) the top, the first row under the bars.
    private func rest() {
        if opensAtTop {
            list.setContentOffset(CGPoint(x: list.contentOffset.x, y: list.minimumContentOffset.y), animated: false)
            lastOffsetY = list.contentOffset.y
            StreamLog.note(String(format: "lvk opened at the top: offset %.1f, end %.1f, rows %d", list.contentOffset.y, list.maximumContentOffset.y, items.count))
        } else {
            list.scrollToBottom(animated: false)
            followsEnd = true
        }
    }

    /// The first layout on the landing target, as the SwiftUI stream lands (`AnchoredLanding`):
    /// centred in the visible area (under the title, over the composer), kept inside the content
    /// (a message near either end sits as near the centre as the content allows); or (a
    /// thread's first unread reply, `LVKLanding.Placement.top`) at the visible top. ListViewKit
    /// measures the rows the viewport shows there before it moves; the rows above and below are
    /// measured as they come in, the list keeping what is on screen in place. A target not among
    /// the rows (not a row of this stream) rests on the resting edge, as the SwiftUI stream's
    /// landing does. Reports the row landed on (nil: none), for the highlight.
    private func land() -> Bool {
        guard !landed, let landing else { return false }
        landed = true
        let target = landing.id
        let present = items.contains { $0.id == target }
        if present {
            place(landing)
            // A thread's first unread (`.top`) opens with the page, in place from the first frame.
            if landing.placement == .middle, window != nil || superview != nil {
                let now = CACurrentMediaTime()
                landingHidden = (now, now + Self.landingHideLimit, target)
                landingStillFrames = 0
                list.alpha = 0
            }
            placedLanding = landing
            let rect = list.rectForRow(with: target)
            StreamLog.note(String(format: "lvk landed on %@ (%@): row %.1f–%.1f, offset %.1f (%.1f…%.1f), h %.1f, top %.1f, safe top %.1f, y %.1f", String(target.suffix(6)), landing.placement == .top ? "top" : "middle", rect.minY, rect.maxY, list.contentOffset.y, list.minimumContentOffset.y, list.maximumContentOffset.y, list.bounds.height, list.contentInset.top, safeTop ?? -1, window.map { convert(CGPoint.zero, to: $0).y } ?? -1))
        } else {
            StreamLog.note("lvk landing target \(target.suffix(6)) not a row: on the resting edge")
        }
        // Flashed once shown (`revealLanding`).
        if landingHidden == nil {
            DispatchQueue.main.async { [weak self] in self?.onLanded(present ? target : nil) }
        }
        return present
    }

    /// Puts a row where `landing` says, at once. ListViewKit measures the rows around it on the
    /// way (`scrollToRow`), then the offset is worked out on the measured frame, twice.
    private func place(_ landing: LVKLanding) {
        guard list.content.contains(where: { $0.id == landing.id }) else { return }
        landingMoved()
        list.stopMomentum()
        for _ in 0..<2 {
            list.scrollToRow(with: landing.id, at: landing.placement == .top ? .top : .middle, animated: false)
            list.layoutIfNeeded()
            let row = list.rectForRow(with: landing.id)
            let range = list.minimumContentOffset.y...list.maximumContentOffset.y
            let y: CGFloat = switch landing.placement {
            case .middle: Self.landingOffset(row: row, height: list.bounds.height, top: list.contentInset.top, range: range)
            case .top: Self.topOffset(row: row, top: list.contentInset.top, range: range)
            }
            list.setContentOffset(CGPoint(x: list.contentOffset.x, y: y), animated: false)
            list.layoutIfNeeded()
        }
        lastOffsetY = list.contentOffset.y
        // On the end (a target near it): held there, as an opening on the end.
        followsEnd = isPinned && overflows && !hasNewer
    }

    /// The landing's offset: the row's middle in the middle of the visible area, between the
    /// top inset (`top`: the bars, the title) and the list's bottom (the composer). Build 8 copied
    /// the SwiftUI stream's landing (`AnchoredLanding.finalStep`), whose centre was taken from the
    /// screen's top edge: half the top inset higher, the row in the upper third on the Duo
    /// (build 9 review d: its top ~165pt of 678). Kept inside the content: a message near either
    /// end sits as near there as the content allows.
    static func landingOffset(row: CGRect, height: CGFloat, top: CGFloat, range: ClosedRange<CGFloat>) -> CGFloat {
        let wanted = row.midY - (top + max(top, height)) / 2
        return min(max(wanted, range.lowerBound), range.upperBound)
    }

    /// The offset that puts the row's top at the visible top (`top`: the inset over the first
    /// row), as the SwiftUI thread's `scrollTo(id:anchor: .top)`; kept inside the content.
    static func topOffset(row: CGRect, top: CGFloat, range: ClosedRange<CGFloat>) -> CGFloat {
        min(max(row.minY - top, range.lowerBound), range.upperBound)
    }

    private func pinAfterLayout() {
        list.layoutIfNeeded()
        list.scrollToBottom(animated: false)
    }

    /// Jump to latest from far up (a landing's window, a long read): the last screens only are
    /// scrolled through, as the SwiftUI stream's jump approaches its end (`jumpApproachRows`).
    /// The list keeps its end from here (`followsEnd`).
    func scrollToBottom(animated: Bool) {
        rowJumping = false
        let animated = animated && window != nil
        followsEnd = !hasNewer
        placedLanding = nil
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

    /// Back to the first row (the task page's title tap: its head), sprung there from at most
    /// 1.5 screens away. The end is let go of.
    func scrollToTop(animated: Bool) {
        guard pinnedOnce else { return }
        if opensAtTop { followsEnd = false }
        placedLanding = nil
        list.stopMomentum()
        list.layoutIfNeeded()
        let top = list.minimumContentOffset.y
        guard animated, window != nil else {
            list.setContentOffset(CGPoint(x: list.contentOffset.x, y: top), animated: false)
            return
        }
        let approach = top + 1.5 * list.bounds.height
        if list.contentOffset.y > approach {
            list.setContentOffset(CGPoint(x: list.contentOffset.x, y: approach), animated: false)
            list.layoutIfNeeded()
        }
        list.scroll(to: CGPoint(x: list.contentOffset.x, y: top))
    }

    /// A quote's jump (§24.3): the row sprung to the middle of the visible area, the end let go
    /// of. False: not a row of the list.
    func scrollToRow(_ id: String) -> Bool {
        guard pinnedOnce, list.content.contains(where: { $0.id == id }) else { return false }
        followsEnd = false
        placedLanding = nil
        list.stopMomentum()
        list.layoutIfNeeded()
        rowJumping = true
        rowJumpToken += 1
        let token = rowJumpToken
        list.scrollToRow(with: id, at: .middle, animated: window != nil)
        // Over once the spring has run (or a drag takes the list).
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self, self.rowJumpToken == token else { return }
            self.rowJumping = false
        }
        return true
    }

    /// A row's top sprung to the visible top, from at most 1.5 screens away (as `scrollToTop`);
    /// the rows around it are measured first. False: not a row of the list.
    func bringToTop(_ id: String, animated: Bool) -> Bool {
        guard pinnedOnce, list.content.contains(where: { $0.id == id }) else { return false }
        followsEnd = false
        placedLanding = nil
        let start = list.contentOffset.y
        let landing = LVKLanding(id: id, placement: .top)
        // Moved only to find where the row lies: nobody has seen it there. Reported as shown, the
        // unread line counted as read before the scroll began, and all under it with it.
        let animates = animated && window != nil
        findsRow = animates
        defer { findsRow = false }
        place(landing)
        guard animates else {
            placedLanding = landing
            return true
        }
        rowJumping = true
        rowJumpToken += 1
        let token = rowJumpToken
        let reach = 1.5 * list.bounds.height
        let there = list.contentOffset.y
        let from = min(max(start, there - reach), there + reach)
        list.setContentOffset(CGPoint(x: list.contentOffset.x, y: from), animated: false)
        list.layoutIfNeeded()
        let range = list.minimumContentOffset.y...list.maximumContentOffset.y
        let target = Self.topOffset(row: list.rectForRow(with: id), top: list.contentInset.top, range: range)
        list.scroll(to: CGPoint(x: list.contentOffset.x, y: target))
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self, self.rowJumpToken == token else { return }
            self.rowJumping = false
        }
        return true
    }

    func screenPosition(of id: String) -> (offset: CGFloat, screen: CGFloat)? {
        guard list.content.contains(where: { $0.id == id }) else { return nil }
        return (list.rectForRow(with: id).minY - list.contentOffset.y, list.bounds.height - list.adjustedContentInset.top - list.adjustedContentInset.bottom)
    }

    /// Some of the row is inside the visible area (between the insets).
    func isRowVisible(_ id: String) -> Bool {
        guard list.content.contains(where: { $0.id == id }) else { return false }
        let row = list.rectForRow(with: id)
        let top = list.contentOffset.y + list.adjustedContentInset.top
        let bottom = list.contentOffset.y + list.bounds.height - list.adjustedContentInset.bottom
        return row.maxY > top && row.minY < bottom
    }

    /// Writing begins (the composer takes the focus, before the keyboard's resize) on a list
    /// that opened at its top (a thread of a few replies): with its end in view, or a little
    /// short of it (`reach`), it keeps its end from now on, so the keyboard carries the last
    /// rows up with the composer, inside the resize's animation, as the SwiftUI thread's
    /// `holdWhileWriting` did (b7 round 2). Short of it, the resize takes it onto the end
    /// (`resizeList`); with the keyboard already up, it springs there. Further up, nothing
    /// moves: the keyboard covers what is below.
    func holdEndForWriting(reach: CGFloat) {
        guard pinnedOnce, opensAtTop, !followsEnd, !hasNewer, !list.isScrollOffsetOwnedByUser else { return }
        let distance = list.maximumContentOffset.y - list.contentOffset.y
        StreamLog.note(String(format: "lvk writing: %.1f from the end (reach %.0f)", distance, reach))
        guard distance <= reach else { return }
        followsEnd = true
        guard distance >= 0.5 else { return }
        if KeyboardPresence.shared.up {
            list.scrollToBottom(animated: true)
        } else {
            writingMoveUntil = CACurrentMediaTime() + 1
        }
    }

    /// A question card's field took the keyboard: its row's bottom (the field and Answer) is
    /// brought to `margin` above the list's bottom (the composer, over the keyboard), as the
    /// spec's `scrollTo(cardID, anchor: .bottom)` (qcard-spec §4.4), along the keyboard: inside
    /// the keyboard's resize of the list when it is still to come (`resizeList`), on the rest of
    /// its curve when it already came, sprung when the keyboard was up already. Nothing moves when
    /// it is in view already, or the row is not in the list.
    func revealBottom(of id: String, margin: CGFloat) {
        guard pinnedOnce, list.content.contains(where: { $0.id == id }) else { return }
        let now = CACurrentMediaTime()
        switch Self.revealTiming(keyboardUp: KeyboardPresence.shared.up, motion: keyboardMotion, lastResize: lastResize, now: now) {
        case .withResize:
            pendingReveal = (id, margin, now + Self.revealWait)
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.revealWait) { [weak self] in
                // No resize came (the keyboard was there after all): sprung now.
                guard let self, let pending = self.pendingReveal, pending.id == id else { return }
                self.pendingReveal = nil
                self.springReveal(id, margin: margin)
            }
        case .alongRest(let remaining):
            pendingReveal = nil
            revealAlongKeyboard(id, margin: margin, remaining: remaining)
        case .spring:
            pendingReveal = nil
            springReveal(id, margin: margin)
        }
    }

    /// How long a reveal waits for the keyboard's resize.
    static let revealWait: TimeInterval = 0.6

    enum RevealTiming: Equatable {
        /// The keyboard's resize is still to come: the reveal goes inside it.
        case withResize
        /// The resize came already and the keyboard is still moving: along the rest of its curve.
        case alongRest(TimeInterval)
        /// The keyboard is up and still.
        case spring
    }

    /// When a reveal asked for `now` moves the list (`revealBottom`): `motion` the keyboard's last
    /// frame change, `lastResize` when the list last took a new height.
    nonisolated static func revealTiming(keyboardUp: Bool, motion: LVKKeyboardMotion?, lastResize: CFTimeInterval, now: CFTimeInterval) -> RevealTiming {
        guard let motion, now - motion.began < motion.duration + 0.05 else {
            // No keyboard change under way: coming (not up yet) or up and still.
            return keyboardUp ? .spring : .withResize
        }
        if lastResize >= motion.began { return .alongRest(max(motion.began + motion.duration - now, 0.1)) }
        return .withResize
    }

    /// Where the offset goes for `id`'s bottom to stand `margin` above the visible bottom; nil
    /// when it does already.
    nonisolated static func revealOffset(rowMaxY: CGFloat, margin: CGFloat, offset: CGFloat, visibleHeight: CGFloat, maxOffset: CGFloat) -> CGFloat? {
        let overshoot = rowMaxY + margin - (offset + visibleHeight)
        guard overshoot > 0.5 else { return nil }
        let y = min(offset + overshoot, maxOffset)
        return y - offset > 0.5 ? y : nil
    }

    private func revealTarget(_ id: String, margin: CGFloat) -> CGFloat? {
        guard list.content.contains(where: { $0.id == id }) else { return nil }
        list.layoutIfNeeded()
        let row = list.rectForRow(with: id)
        return Self.revealOffset(rowMaxY: row.maxY, margin: margin, offset: list.contentOffset.y,
                                 visibleHeight: list.bounds.height - list.adjustedContentInset.bottom, maxOffset: list.maximumContentOffset.y)
    }

    /// Inside the resize's animation (the keyboard's, `remaining` nil) or on the keyboard's curve
    /// over `remaining`: only by what the composer still rises with the keyboard, so the card
    /// keeps its distance to the composer and never passes it (build 9 qcard round 3: a 423pt
    /// reveal on the keyboard's 0.38s outran a 274pt rise by up to 45pt a frame). The rest is
    /// scrolled once the keyboard has settled (`finishReveal`).
    private func revealAlongKeyboard(_ id: String, margin: CGFloat, remaining: TimeInterval?) {
        guard let y = revealTarget(id, margin: margin) else { return }
        placedLanding = nil
        list.stopMomentum()
        let from = list.contentOffset.y
        let inherited = UIView.inheritedAnimationDuration
        let move = KeyboardMotion.shared.move
        let rise: CGFloat
        if let move, move.rises {
            let shown = KeyboardScrollFollower.keyboardShownTop(near: list)
            let done = shown.map { KeyboardFollow.done(shown: $0, fromTop: move.fromTop, toTop: move.toTop) } ?? 0
            rise = Self.composerRise(fromTop: move.fromTop, toTop: move.toTop, screenHeight: window?.bounds.height ?? move.fromTop,
                                     insetChange: ComposerBarInsets.screenInset - ComposerBarInsets.keyboardGap, done: done)
        } else {
            rise = y - from
        }
        let split = Self.revealSplit(total: y - from, ride: rise)
        if split.ride >= 0.5 { moveAlongKeyboard(to: from + split.ride, remaining: remaining) }
        StreamLog.note(String(format: "lvk reveal %@ along the keyboard: +%.1f, then +%.1f (%@)", String(id.suffix(6)), split.ride, split.rest, remaining.map { String(format: "rest %.2fs", $0) } ?? (inherited > 0 ? String(format: "in the resize %.2fs", inherited) : "own curve")))
        lastOffsetY = list.contentOffset.y
        guard split.rest >= 0.5 else { return }
        let settle = move.map { max($0.start + $0.duration - CACurrentMediaTime(), 0) } ?? (remaining ?? 0.4)
        let token = UUID()
        revealFinish = token
        DispatchQueue.main.asyncAfter(deadline: .now() + settle + 0.02) { [weak self] in
            guard let self, self.revealFinish == token else { return }
            self.revealFinish = nil
            self.finishReveal(id, margin: margin)
        }
    }

    /// The reveal's rest after the keyboard (`revealAlongKeyboard`): eased out over 0.3s.
    private var revealFinish: UUID?

    private func finishReveal(_ id: String, margin: CGFloat) {
        guard KeyboardPresence.shared.up, !draggedRecently, !list.isDecelerating, let y = revealTarget(id, margin: margin) else { return }
        StreamLog.note(String(format: "lvk reveal %@ rest after the keyboard: +%.1f over %.2fs", String(id.suffix(6)), y - list.contentOffset.y, Self.revealRestDuration))
        UIView.animate(withDuration: Self.revealRestDuration, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
            self.list.contentOffset.y = y
        }
        lastOffsetY = list.contentOffset.y
    }

    static let revealRestDuration: TimeInterval = 0.3

    /// How far the composer still rises with a keyboard move from `fromTop` to `toTop` that is
    /// `done` (0…1) of the way: the keyboard's rise, less the bar's screen inset given up for
    /// its keyboard gap when the keyboard comes from off screen (`ComposerBarInsets`, 38 → 8).
    nonisolated static func composerRise(fromTop: CGFloat, toTop: CGFloat, screenHeight: CGFloat, insetChange: CGFloat, done: CGFloat) -> CGFloat {
        var rise = fromTop - toTop
        guard rise > 0 else { return 0 }
        if fromTop >= screenHeight - 0.5 { rise -= insetChange }
        return max(rise, 0) * (1 - min(max(done, 0), 1))
    }

    /// A reveal of `total` split into what rides the keyboard (at most `ride`) and the rest.
    nonisolated static func revealSplit(total: CGFloat, ride: CGFloat) -> (ride: CGFloat, rest: CGFloat) {
        guard total > 0 else { return (0, 0) }
        let along = min(total, max(ride, 0))
        return (along, total - along)
    }

    /// The offset to `y` inside the animation under way (the keyboard's resize), else on the
    /// keyboard's curve over `remaining` (nil: its whole duration).
    private func moveAlongKeyboard(to y: CGFloat, remaining: TimeInterval?) {
        if remaining == nil, UIView.inheritedAnimationDuration > 0 {
            list.contentOffset.y = y
            return
        }
        let motion = keyboardMotion ?? LVKKeyboardMotion(began: CACurrentMediaTime(), duration: 0.25, curve: 7)
        let duration = remaining ?? max(motion.began + motion.duration - CACurrentMediaTime(), 0.1)
        UIView.animate(withDuration: duration, delay: 0,
                       options: [UIView.AnimationOptions(rawValue: motion.curve << 16), .beginFromCurrentState, .allowUserInteraction]) {
            self.list.contentOffset.y = y
        }
    }

    private func springReveal(_ id: String, margin: CGFloat) {
        guard let y = revealTarget(id, margin: margin) else { return }
        StreamLog.note(String(format: "lvk reveal %@: +%.1f", String(id.suffix(6)), y - list.contentOffset.y))
        placedLanding = nil
        list.scroll(to: CGPoint(x: list.contentOffset.x, y: y))
    }

    // MARK: Scrolling

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        holdTopUnderKeyboardDrag()
        let y = list.contentOffset.y
        let moved = y - lastOffsetY
        lastOffsetY = y
        if repinRun != nil, !repinWriting, !list.isTracking, UIView.inheritedAnimationDuration == 0, abs(moved) >= 0.5 { layoutMovedDuringRepin(moved) }
        reportEdges()
    }

    /// With the keyboard up, a finger pulling the list down past its top is the start of the
    /// keyboard's interactive dismissal: the list is held at its top instead of stretched (build
    /// 9 review b: a thread at its top was pulled 47pt past it, and when the keyboard took the
    /// finger UIKit let the stretch go in one frame, after a 100ms stall).
    private func holdTopUnderKeyboardDrag() {
        guard list.isTracking, KeyboardPresence.shared.up else { return }
        let top = list.minimumContentOffset.y
        guard list.contentOffset.y < top - 0.25 else { return }
        list.contentOffset.y = top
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
        reportShown()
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
        let nearTop = hasOlder && list.contentOffset.y - list.minimumContentOffset.y < 600
        if nearTop && !nearTopReported {
            nearTopReported = true
            DispatchQueue.main.async { [weak self] in self?.onNearTop() }
        } else if !nearTop {
            nearTopReported = false
        }
        let nearBottom = hasNewer && list.maximumContentOffset.y - list.contentOffset.y < 600
        if nearBottom && !nearBottomReported {
            nearBottomReported = true
            DispatchQueue.main.async { [weak self] in self?.onNearBottom() }
        } else if !nearBottom {
            nearBottomReported = false
        }
    }

    private func reportShown() {
        guard onShown != nil, !findsRow, bounds.height > 0 else { return }
        let content = list.content
        let top = list.contentOffset.y + list.contentInset.top
        var lastSeq: Int64?
        var watched = false
        for index in list.indicesForVisibleRows.sorted().reversed() where content.indices.contains(index) {
            let item = content[index]
            if lastSeq == nil { lastSeq = item.seq }
            if item.id == watchedRow { watched = list.rectForRow(with: item.id).maxY > top }
        }
        if let last = shownReported, last.lastSeq == lastSeq, last.watched == watched { return }
        shownReported = (lastSeq, watched)
        DispatchQueue.main.async { [weak self] in self?.onShown?(lastSeq, watched) }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        onBeginDragging()
        #if RAFT_PERF
        PerfMonitor.shared.setScrolling(true)
        #endif
        rowJumping = false
        dragBeganPinned = keepsEnd && KeyboardPresence.shared.up
        keyboardWentWithDrag = false
        keyboardRestTop = dragBeganPinned ? KeyboardScrollFollower.keyboardShownTop(near: list) : nil
        follower.cancel()
        touched = true
        placedLanding = nil
        writingMoveUntil = 0
        // A list that opened at its top keeps its end again once a scroll rests there (`cameToRest`).
        if opensAtTop, !dragBeganPinned { followsEnd = false }
    }

    /// A scroll came to rest: a list that opened at its top keeps its end when it rests there
    /// with more rows than fit, and the end is the conversation's (as the SwiftUI stream's hold
    /// after a scroll, `BottomPin.isPinned`).
    private func cameToRest() {
        guard opensAtTop, repinRun == nil else { return }
        followsEnd = isPinned && overflows && !hasNewer
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        #if RAFT_PERF
        PerfMonitor.shared.setScrolling(false)
        #endif
        cameToRest()
        verifyShownRows()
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
        if !decelerate {
            #if RAFT_PERF
            PerfMonitor.shared.setScrolling(false)
            #endif
            cameToRest()
            verifyShownRows()
        }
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
        followsEnd = true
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
    var hasNewer = false
    let styleKey: String
    let controller: LVKChatController
    var landOn: LVKLanding? = nil
    var opensAtTop = false
    var safeTop: CGFloat? = nil
    /// The side safe areas the list runs under (`LVKChatContainer.sideInsets`).
    var sideInsets = EdgeInsets()
    var toastTop: CGFloat? = nil
    let render: (LVKChatItem) -> AnyView
    let onNearTop: () -> Void
    var onNearBottom: () -> Void = {}
    let onTap: () -> Void
    var onBeginDragging: () -> Void = {}
    let onPinned: (Bool) -> Void
    let onFarFromEnd: (Bool) -> Void
    var onLanded: (String?) -> Void = { _ in }
    var watchedRow: String? = nil
    var onShown: ((Int64?, Bool) -> Void)? = nil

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
        container.onNearBottom = onNearBottom
        container.onTap = onTap
        container.onBeginDragging = onBeginDragging
        container.onPinned = onPinned
        container.onFarFromEnd = onFarFromEnd
        container.onLanded = onLanded
        container.watchedRow = watchedRow
        container.onShown = onShown
        if container.landing == nil { container.landing = landOn }
        container.opensAtTop = opensAtTop
        container.hasOlder = hasOlder
        container.hasNewer = hasNewer
        container.topInset = topInset
        container.safeTop = safeTop
        container.sideInsets = sideInsets
        container.update(items: items, environment: context.environment, styleKey: styleKey)
        container.toastTop = toastTop
    }
}

/// The page's stream: the list over the page's height, its top under the bars (the status bar,
/// a DM's header, the vertical bar's title block: `safeTop`) and the floating title
/// (`topInset`). The list runs on up to the screen's top, under the bars' soft edge; its rows
/// start under them. The composer is the page's bottom bar (`safeAreaBar`), outside.
struct LVKChatStream: View {
    let items: [LVKChatItem]
    let topInset: CGFloat
    let hasOlder: Bool
    var hasNewer = false
    let styleKey: String
    let controller: LVKChatController
    var landOn: LVKLanding? = nil
    var opensAtTop = false
    let render: (LVKChatItem) -> AnyView
    let onNearTop: () -> Void
    var onNearBottom: () -> Void = {}
    let onTap: () -> Void
    var onBeginDragging: () -> Void = {}
    let onPinned: (Bool) -> Void
    let onFarFromEnd: (Bool) -> Void
    var onLanded: (String?) -> Void = { _ in }
    /// The unread line's row, and what the list shows (`LVKChatContainer.onShown`).
    var watchedRow: String? = nil
    var onShown: ((Int64?, Bool) -> Void)? = nil
    /// The page's safe-area top on screen, read by a view that keeps to the safe area (the
    /// overlay below): the list's own frame ignores it.
    @State private var safeTop: CGFloat?
    @State private var pendingSafeTop = PendingSafeTop()
    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
        GeometryReader { proxy in
            // Sideways the list runs on under the side safe areas (Duo folded: the rail, Colo
            // 6122), as it runs under the bars above it; its rows are inset by them, so text
            // never sits under the rail's buttons. Only the list: the page's overlays (the
            // empty states, jump to latest) keep to the safe area.
            let side = EdgeInsets(top: 0, leading: proxy.safeAreaInsets.leading, bottom: 0, trailing: proxy.safeAreaInsets.trailing)
            LVKChatList(
                items: items,
                topInset: topInset,
                hasOlder: hasOlder,
                hasNewer: hasNewer,
                styleKey: "\(styleKey)|\(side.leading)|\(side.trailing)",
                controller: controller,
                landOn: landOn,
                opensAtTop: opensAtTop,
                safeTop: safeTop,
                sideInsets: side,
                toastTop: model?.toastTop,
                render: render,
                onNearTop: onNearTop,
                onNearBottom: onNearBottom,
                onTap: onTap,
                onBeginDragging: onBeginDragging,
                onPinned: onPinned,
                onFarFromEnd: onFarFromEnd,
                onLanded: onLanded,
                watchedRow: watchedRow,
                onShown: onShown
            )
            .ignoresSafeArea(.container, edges: .horizontal)
        }
        .ignoresSafeArea(.container, edges: .top)
        .overlay(alignment: .top) {
            Color.clear
                .frame(height: 1)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { top in
                    // Taken once a turn, its last value: dragging a channel with the vertical
                    // bar (Duo folded), the system takes the scroll off the page's top safe area
                    // and the title block (`TopTitleBlock`) gives it back in a second pass of the
                    // same frame, and the list's top inset flipped 82 → 73–78 → 82 every frame
                    // (build 9 review a). Only while the list moves under a finger (or coasts
                    // from one): deferred, a page opening at its top was laid out under the
                    // push's interim value for a frame, then moved 82pt.
                    let moving = controller.container.map { $0.draggedRecently || $0.list.isDecelerating } ?? false
                    pendingSafeTop.value = top
                    guard moving, safeTop != nil else {
                        guard safeTop != top else { return }
                        StreamLog.note(String(format: "lvk safe top %.1f", top))
                        safeTop = top
                        return
                    }
                    guard !pendingSafeTop.scheduled else { return }
                    pendingSafeTop.scheduled = true
                    DispatchQueue.main.async {
                        pendingSafeTop.scheduled = false
                        let top = pendingSafeTop.value
                        guard safeTop.map({ abs($0 - top) >= 0.5 }) ?? true else { return }
                        StreamLog.note(String(format: "lvk safe top %.1f", top))
                        safeTop = top
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// The safe top read in a turn, applied at its end (`LVKChatStream`).
@MainActor private final class PendingSafeTop {
    var value: CGFloat = 0
    var scheduled = false
}

/// The display link's target for the landing's watch (`LVKChatContainer.placedLanding`), weak
/// on the container.
@MainActor private final class ToastLiftTarget: NSObject {
    weak var container: LVKChatContainer?

    init(_ container: LVKChatContainer) {
        self.container = container
    }

    @objc func tick(_ link: CADisplayLink) {
        guard let container else {
            link.invalidate()
            return
        }
        container.stepToastLift()
    }
}

@MainActor private final class LandingWatchTarget: NSObject {
    weak var container: LVKChatContainer?

    init(_ container: LVKChatContainer) {
        self.container = container
    }

    @objc func tick(_ link: CADisplayLink) {
        guard let container else {
            link.invalidate()
            return
        }
        container.watchLanding()
    }
}

/// A keyboard frame change: when it began, how long it runs and its curve (the notification's).
struct LVKKeyboardMotion: Equatable, Sendable {
    let began: CFTimeInterval
    let duration: TimeInterval
    let curve: UInt
}
