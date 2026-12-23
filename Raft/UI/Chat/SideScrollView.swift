import UIKit

/// A block of a message wider than the message: a table, unwrapped code. It scrolls sideways
/// inside its own frame, and only sideways:
///
/// - A drag that starts mostly up or down is never its own: the list scrolls.
/// - A sideways drag is its own even at either end of the content, so scrolling back to the
///   start and a bit further never turns into the page's swipe back. A block whose content fits
///   takes no drag at all: the swipe back starts on it as on any text.
/// - A drag from the screen's left edge always goes to the page.
///
/// Its content is mounted by the part near the screen (`mount(in:)`): long code and big tables
/// would not fit in one layer.
class SideScrollView: UIScrollView, UIGestureRecognizerDelegate {
    /// How far from the window's left edge a swipe belongs to the page.
    nonisolated static let screenEdge: CGFloat = 24
    /// Taller blocks also follow the list's scrolling to mount only what is near the screen.
    private static let tall: CGFloat = 1600

    private var outer: NSKeyValueObservation?
    private weak var outerScroll: UIScrollView?
    private var mountedAt: CGFloat?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true
        contentInsetAdjustmentBehavior = .never
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        alwaysBounceVertical = false
        alwaysBounceHorizontal = false
        isDirectionalLockEnabled = true
        // Else a tap on the status bar finds several candidates and scrolls none of them.
        scrollsToTop = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    // MARK: Gestures

    var scrollsSideways: Bool { contentSize.width > bounds.width + 0.5 }

    /// Whether a drag with this velocity is the block's own (the rules above).
    nonisolated static func takesDrag(velocity: CGPoint, startX: CGFloat, scrolls: Bool) -> Bool {
        scrolls && startX >= screenEdge && abs(velocity.x) > abs(velocity.y)
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === panGestureRecognizer else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
        var velocity = panGestureRecognizer.velocity(in: self)
        let moved = panGestureRecognizer.translation(in: self)
        if velocity == .zero { velocity = moved }
        let startX = panGestureRecognizer.location(in: nil).x - moved.x
        return Self.takesDrag(velocity: velocity, startX: startX, scrolls: scrollsSideways)
    }

    /// The page's swipe back (ours, `SwipeBackWithoutBar`, or the system's from the content) waits
    /// for this pan to fail, which it does at once unless the drag is the block's own. Not the
    /// lists' pans, nor the system's pan from the screen edge.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        gestureRecognizer === panGestureRecognizer && other is UIPanGestureRecognizer
            && !(other is UIScreenEdgePanGestureRecognizer) && !(other.view is UIScrollView)
            && other.view.map { $0 !== self && self.isDescendant(of: $0) } ?? false
    }

    /// The block around `view`, or `view` itself.
    static func around(_ view: UIView?) -> SideScrollView? {
        var current = view
        while let candidate = current {
            if let block = candidate as? SideScrollView { return block }
            current = candidate.superview
        }
        return nil
    }

    // MARK: Mounting

    /// Shows what intersects `rect` (in the content), drops the rest. Called on every scroll
    /// step: cheap when nothing changes.
    func mount(in rect: CGRect) {}

    override func layoutSubviews() {
        super.layoutSubviews()
        guard window != nil, bounds.width > 0, bounds.height > 0 else { return }
        followOuterScroll()
        let rect = mountRect
        UIView.performWithoutAnimation { mount(in: rect) }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            outer = nil
            outerScroll = nil
        } else {
            setNeedsLayout()
        }
    }

    private var mountRect: CGRect {
        var rect = CGRect(x: contentOffset.x - 160, y: 0, width: bounds.width + 320, height: bounds.height)
        guard bounds.height > Self.tall, let window else {
            mountedAt = nil
            return rect
        }
        let seen = convert(window.bounds, from: window)
        mountedAt = seen.minY
        let reach = window.bounds.height
        let top = min(max(seen.minY - reach, 0), bounds.height)
        rect.origin.y = top
        rect.size.height = max(min(seen.maxY + reach, bounds.height) - top, 0)
        return rect
    }

    private func followOuterScroll() {
        guard bounds.height > Self.tall else {
            outer = nil
            outerScroll = nil
            return
        }
        var ancestor = superview
        while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
        guard let scroll = ancestor as? UIScrollView, scroll !== outerScroll else { return }
        outerScroll = scroll
        outer = scroll.observe(\.bounds) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.outerScrolled() }
        }
    }

    private func outerScrolled() {
        guard let window, let mountedAt else { return }
        let top = convert(window.bounds, from: window).minY
        if abs(top - mountedAt) > window.bounds.height / 2 { setNeedsLayout() }
    }
}
