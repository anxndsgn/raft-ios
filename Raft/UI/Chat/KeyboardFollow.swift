import Observation
import QuartzCore
import SwiftUI
import UIKit

/// The software keyboard's height over the screen's bottom edge, for the composer bar that rides
/// it (`ComposerBarInsets`, on a page that ignores the keyboard's safe area).
///
/// Set synchronously from the keyboard's will-change notification by `KeyboardMotion`, inside the
/// keyboard's own animation: SwiftUI interpolates it on the keyboard's curve, frame by frame, and
/// the bar is laid out from it in every frame. An interactive dismissal moves the keyboard with no
/// notification: while a watched stream is dragged, the keyboard's safe area behind the page is
/// taken as it is laid out (`track`), with no animation; its release is a notification again.
@MainActor @Observable
final class KeyboardPresence {
    static let shared = KeyboardPresence()
    /// 0 when the keyboard is down (or a hardware keyboard has none on screen).
    private(set) var overlap: CGFloat = 0
    /// The height before the last notification's move (where a drag had left it, if one did).
    @ObservationIgnored private(set) var overlapBefore: CGFloat = 0
    @ObservationIgnored private var dragSources: [WeakScrollView] = []

    var up: Bool { overlap > 0.5 }

    /// A notification's move: to its end frame, on the keyboard's own animation.
    func update(endTop: CGFloat, screenHeight: CGFloat, animation: Animation?) {
        let overlap = Self.overlap(endTop: endTop, screenHeight: screenHeight)
        overlapBefore = self.overlap
        guard abs(self.overlap - overlap) >= 0.5 else { return }
        if let animation {
            withAnimation(animation) { self.overlap = overlap }
        } else {
            set(overlap)
        }
    }

    /// The streams whose drags can take the keyboard down (`.scrollDismissesKeyboard(.interactively)`).
    func watchDrags(of scrollView: UIScrollView) {
        dragSources.removeAll { $0.view == nil || $0.view === scrollView }
        dragSources.append(WeakScrollView(view: scrollView))
    }

    /// The keyboard's safe area as SwiftUI lays it out behind the page. Taken only while a
    /// watched stream's pan is moving (the keyboard follows the finger then, and no notification
    /// comes): SwiftUI lays a notification's move out up to a frame before the notification
    /// reaches the app, and that move is the notification's, on its animation. At the release the
    /// pan has ended: the notification takes the keyboard from where the drag left it.
    func track(safeAreaBottom: CGFloat, containerBottom: CGFloat) {
        guard isDragging, !KeyboardMotion.shared.isMoving() else { return }
        let overlap = Self.trackedOverlap(safeAreaBottom: safeAreaBottom, containerBottom: containerBottom)
        guard abs(self.overlap - overlap) >= 0.5 else { return }
        set(overlap)
    }

    private var isDragging: Bool {
        dragSources.contains { source in
            guard let pan = source.view?.panGestureRecognizer else { return false }
            return pan.state == .began || pan.state == .changed
        }
    }

    private func set(_ overlap: CGFloat) {
        var still = Transaction(animation: nil)
        still.disablesAnimations = true
        withTransaction(still) { self.overlap = overlap }
    }

    /// The keyboard's timing as a SwiftUI animation: its spring (curve 7) with the same physics,
    /// else its curve over its duration.
    static func animation(_ timing: CAAnimation?, duration: TimeInterval) -> Animation {
        if let spring = timing as? CASpringAnimation {
            return .interpolatingSpring(mass: spring.mass, stiffness: spring.stiffness, damping: spring.damping, initialVelocity: spring.initialVelocity)
        }
        if let function = (timing as? CABasicAnimation)?.timingFunction {
            var c1: [Float] = [0, 0], c2: [Float] = [0, 0]
            function.getControlPoint(at: 1, values: &c1)
            function.getControlPoint(at: 2, values: &c2)
            return .timingCurve(Double(c1[0]), Double(c1[1]), Double(c2[0]), Double(c2[1]), duration: duration)
        }
        return .easeInOut(duration: duration)
    }

    /// Up when its end frame's top is on screen (an empty end frame: gone).
    nonisolated static func isUp(endTop: CGFloat, screenHeight: CGFloat) -> Bool {
        endTop > 0 && endTop < screenHeight - 0.5
    }

    /// The height over the screen's bottom edge for an end frame's top.
    nonisolated static func overlap(endTop: CGFloat, screenHeight: CGFloat) -> CGFloat {
        isUp(endTop: endTop, screenHeight: screenHeight) ? screenHeight - endTop : 0
    }

    /// From the keyboard's safe area behind a page reaching the screen's bottom edge: the larger
    /// of the keyboard's height and the home indicator's area. Within the latter it is down (the
    /// bar is at rest there anyway).
    nonisolated static func trackedOverlap(safeAreaBottom: CGFloat, containerBottom: CGFloat) -> CGFloat {
        safeAreaBottom > containerBottom + 0.5 ? safeAreaBottom : 0
    }
}

private struct WeakScrollView {
    weak var view: UIScrollView?
}

/// The software keyboard's current move (b7, XIN 5902 B), from its will-change notification.
///
/// Observed from app launch, before SwiftUI's own keyboard avoidance registers: the move is known
/// (and the chat's own corrections stand aside, `ChatView`) before SwiftUI lays out the new safe
/// area in the same notification.
@MainActor
final class KeyboardMotion {
    static let shared = KeyboardMotion()

    struct Move: Equatable {
        /// `CACurrentMediaTime()` at the notification: the keyboard's animation starts then.
        var start: CFTimeInterval
        var duration: TimeInterval
        /// `UIView.AnimationCurve` raw value (7, the keyboard's own curve).
        var curve: Int
        /// The keyboard's top before and after, in screen coordinates (the screen's height: down).
        var fromTop: CGFloat
        var toTop: CGFloat
        /// The keyboard's own timing, copied from a UIKit animation with its duration and curve.
        var timing: CAAnimation?

        /// Showing (its top goes up) or hiding.
        var rises: Bool { toTop < fromTop }

        /// Whether the keyboard is still moving at `time` (and a frame after).
        func isMoving(at time: CFTimeInterval) -> Bool {
            time >= start - 0.001 && time <= start + max(duration, 0) + KeyboardMotion.settleMargin
        }

        /// What is left of the move at `time`.
        func remaining(at time: CFTimeInterval) -> TimeInterval {
            max(start + duration - time, 0)
        }
    }

    /// A frame and a bit: the last frame of the move is drawn, layout after it is the move's too.
    nonisolated static let settleMargin: TimeInterval = 0.05

    private(set) var move: Move?
    private var token: NSObjectProtocol?
    private var lastTop: CGFloat?
    private var listeners: [UUID: (Move) -> Void] = [:]

    /// Starts observing. Call once, early (`RaftApp.init`): observers are called in the order
    /// they registered, and this one must see the move before SwiftUI lays it out.
    func start() {
        guard token == nil else { return }
        token = NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: nil) { note in
            let info = note.userInfo ?? [:]
            let end = (info[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            let begin = (info[UIResponder.keyboardFrameBeginUserInfoKey] as? CGRect) ?? .zero
            let duration = (info[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
            let curve = (info[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int) ?? 7
            MainActor.assumeIsolated {
                KeyboardMotion.shared.began(beginTop: begin.minY, endTop: end.minY, duration: duration, curve: curve)
            }
        }
    }

    /// Called with each move, synchronously from the notification (before SwiftUI's layout).
    func listen(_ id: UUID, _ action: @escaping (Move) -> Void) { listeners[id] = action }
    func stopListening(_ id: UUID) { listeners[id] = nil }

    func isMoving(at time: CFTimeInterval = CACurrentMediaTime()) -> Bool {
        move?.isMoving(at: time) ?? false
    }

    private func began(beginTop: CGFloat, endTop: CGFloat, duration: TimeInterval, curve: Int) {
        // The first move's begin frame can be empty (zero): the keyboard comes from off screen.
        let screen = UIScreen.main.bounds.height
        let timing = duration > 0 ? Self.timing(duration: duration, curve: curve) : nil
        KeyboardPresence.shared.update(endTop: endTop, screenHeight: screen, animation: duration > 0 ? KeyboardPresence.animation(timing, duration: duration) : nil)
        let from = lastTop ?? (beginTop > 0 ? beginTop : screen)
        lastTop = endTop
        guard duration > 0, abs(from - endTop) >= 0.5 else { return }
        let move = Move(start: CACurrentMediaTime(), duration: duration, curve: curve, fromTop: from, toTop: endTop, timing: timing)
        self.move = move
        StreamLog.note("keyboard move \(String(format: "%.1f→%.1f", from, endTop)) dur \(duration) curve \(curve) timing \(move.timing.map { String(describing: type(of: $0)) } ?? "none")")
        for listener in listeners.values { listener(move) }
    }

    /// The timing of a UIKit animation with the keyboard's duration and curve (curve 7 has no
    /// public timing function): made on a probe view, the same way UIKit animates alongside the
    /// keyboard.
    private static func timing(duration: TimeInterval, curve: Int) -> CAAnimation? {
        let probe = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        UIView.animate(withDuration: duration, delay: 0, options: [UIView.AnimationOptions(rawValue: UInt(curve) << 16)]) {
            probe.center = CGPoint(x: 0.5, y: 1.5)
        }
        let key = probe.layer.animationKeys()?.first { $0.hasPrefix("position") }
        let animation = key.flatMap { probe.layer.animation(forKey: $0) }
        probe.layer.removeAllAnimations()
        return animation
    }
}

/// How a held stream follows a keyboard move that reached the scroll view without its animation.
///
/// The bottom size-change anchor moves the content offset by the keyboard's height when the
/// keyboard's safe area changes. In the simulator that change lands inside the keyboard's UIKit
/// animation and the list rides the keyboard's curve; on a device (iPhone 17 Pro, 60fps, XIN
/// 5902) it landed outside it: the whole list jumped by the keyboard's height in one frame,
/// before the keyboard and the composer began to move (open), or ahead of them (close). Such a
/// change is drawn from where the list was, back to the new offset on the keyboard's own timing
/// (an additive animation of the scroll view's bounds: the offset, the layout and every reading
/// are the new ones at once; only the drawing follows the keyboard).
enum KeyboardFollow {
    /// The offset change to draw along the keyboard: nil when it is not the keyboard's (another
    /// writer's, a scroll), or when it was animated already.
    ///
    /// - `delta`: the offset change (new − old).
    /// - `keyboardDelta`: how far the keyboard's top moves (to − from; negative: it rises).
    /// - `animated`: the change was made inside a UIKit animation (it follows already).
    /// - `touched`: the user is dragging or the scroll view decelerates.
    static func followed(delta: CGFloat, keyboardDelta: CGFloat, moving: Bool, animated: Bool, touched: Bool, allowed: Bool) -> CGFloat? {
        guard moving, !animated, !touched, allowed else { return nil }
        guard abs(delta) >= 0.5, abs(delta) <= abs(keyboardDelta) + slack else { return nil }
        if delta * keyboardDelta < 0 {
            // With the keyboard (the anchor moves the offset against its top: it rises, the
            // offset grows). A step, not a frame of an interpolation: SwiftUI's own animations
            // move the offset a few points per frame, each frame; drawn again over the rest of the
            // move, those would trail behind. The device's steps were 99–338pt for a 366pt move.
            guard abs(delta) >= abs(keyboardDelta) * minimumShare else { return nil }
        } else {
            // Against it: no interpolation of the move goes this way. A step back (the composer's
            // padding before its spring, 34pt; the device's one-frame flashes back, 90pt) is
            // drawn along the rest of the move instead of in one frame.
            guard abs(delta) >= againstMinimum else { return nil }
        }
        return delta
    }

    /// The smallest step against the keyboard followed (smaller ones are within a frame's
    /// tolerance).
    static let againstMinimum: CGFloat = 8

    /// A step this soon after the move's notification is made in its turn.
    static let sameTurn: CFTimeInterval = 0.012

    /// The smallest step followed, as a share of the keyboard's move (a frame of its own curve
    /// moves it up to ~15%).
    static let minimumShare: CGFloat = 0.2

    /// The composer's padding and its expansion change with the keyboard (up to ~80pt).
    static let slack: CGFloat = 120

    /// The keyboard's curve: the part of the move done `elapsed` into it (0…1).
    static func progress(_ curve: Curve, elapsed: TimeInterval) -> CGFloat {
        guard elapsed > 0 else { return 0 }
        switch curve {
        case let .spring(mass, stiffness, damping, velocity, duration):
            guard elapsed < duration else { return 1 }
            return 1 - springRemaining(mass: mass, stiffness: stiffness, damping: damping, velocity: velocity, at: elapsed)
        case let .bezier(c1, c2, duration):
            guard duration > 0, elapsed < duration else { return 1 }
            return bezier(c1, c2, x: CGFloat(elapsed / duration))
        }
    }

    /// The additive start of the drawing, on the keyboard's own clock: `-delta` now (where the
    /// list was drawn), 0 at the move's end, the keyboard's curve between. Nil when the move is
    /// (all but) over: drawn at once.
    static func additiveStart(delta: CGFloat, done: CGFloat) -> CGFloat? {
        let left = 1 - min(max(done, 0), 1)
        guard left > 0.02 else { return nil }
        return -delta / left
    }

    enum Curve: Equatable {
        case spring(mass: Double, stiffness: Double, damping: Double, velocity: Double, duration: TimeInterval)
        case bezier(CGPoint, CGPoint, duration: TimeInterval)
    }

    /// A damped spring's remaining fraction (1 → 0) at `t`.
    static func springRemaining(mass: Double, stiffness: Double, damping: Double, velocity: Double, at t: Double) -> CGFloat {
        let m = max(mass, 0.0001), k = max(stiffness, 0.0001)
        let w0 = (k / m).squareRoot()
        let zeta = damping / (2 * (k * m).squareRoot())
        let x: Double
        if zeta > 1.0001 {
            let root = (zeta * zeta - 1).squareRoot()
            let r1 = -w0 * (zeta - root), r2 = -w0 * (zeta + root)
            let c1 = (-velocity - r2) / (r1 - r2)
            x = c1 * exp(r1 * t) + (1 - c1) * exp(r2 * t)
        } else if zeta < 0.9999 {
            let wd = w0 * (1 - zeta * zeta).squareRoot()
            x = exp(-zeta * w0 * t) * (cos(wd * t) + ((zeta * w0 - velocity) / wd) * sin(wd * t))
        } else {
            x = (1 + (w0 - velocity) * t) * exp(-w0 * t)
        }
        return CGFloat(x)
    }

    /// A cubic timing curve (0,0)…(1,1) through `c1`, `c2`: y at x.
    static func bezier(_ c1: CGPoint, _ c2: CGPoint, x: CGFloat) -> CGFloat {
        func point(_ a: CGFloat, _ b: CGFloat, _ s: CGFloat) -> CGFloat {
            3 * (1 - s) * (1 - s) * s * a + 3 * (1 - s) * s * s * b + s * s * s
        }
        var low: CGFloat = 0, high: CGFloat = 1
        for _ in 0..<40 {
            let mid = (low + high) / 2
            if point(c1.x, c2.x, mid) < x { low = mid } else { high = mid }
        }
        return point(c1.y, c2.y, (low + high) / 2)
    }
}

/// Watches the stream's scroll view for keyboard offset changes that were not animated and
/// draws them along the keyboard (`KeyboardFollow`), as they are made: before Core Animation
/// commits them, so no frame shows the step.
///
/// SwiftUI lays the keyboard's safe area out before the will-change notification reaches the
/// app's observers (the simulator's trace: the whole 347pt step, then the notification, in the
/// same turn). A change made with no known move is kept for a moment, and followed when the
/// move's notification comes right after it.
@MainActor
final class KeyboardScrollFollower {
    private weak var scrollView: UIScrollView?
    private var observation: NSKeyValueObservation?
    private let listener = UUID()
    /// Whether the stream follows the keyboard now (held on its end, no lift or jump of its own).
    var allowed: () -> Bool = { false }
    private var counter = 0
    /// The last change made with no keyboard move known (its notification may come next).
    private var recent: (time: CFTimeInterval, old: CGFloat, new: CGFloat, animated: Bool)?
    /// How long a change waits for its move's notification.
    static let notificationLag: CFTimeInterval = 0.05
    /// Debug (`RAFT_KEYBOARD_STRIP=1`): the system's own animation of the change is removed, as
    /// on the device where it was missing, to see this follow in the simulator.
    #if DEBUG
    private static let strips = ProcessInfo.processInfo.environment["RAFT_KEYBOARD_STRIP"] == "1"
    #else
    private static let strips = false
    #endif
    private static let keyPrefix = "raft.keyboardFollow."
    /// The follower's own change (`shift`): not observed as another writer's.
    private var shifting = false

    func attach(_ scrollView: UIScrollView) {
        guard self.scrollView !== scrollView || observation == nil else { return }
        self.scrollView = scrollView
        observation = scrollView.observe(\.contentOffset, options: [.old, .new]) { [weak self] _, change in
            guard let old = change.oldValue, let new = change.newValue else { return }
            MainActor.assumeIsolated {
                self?.offsetChanged(old: old.y, new: new.y)
            }
        }
        KeyboardMotion.shared.listen(listener) { [weak self] move in self?.moveBegan(move) }
    }

    /// Whether the follower watches a scroll view now.
    var isAttached: Bool { observation != nil }

    /// A touch on the list: its drawing goes back to the model at once, so what is drawn under
    /// the finger is what the touch hits.
    func cancel() {
        recent = nil
        guard let layer = scrollView?.layer else { return }
        for key in layer.animationKeys() ?? [] where key.hasPrefix(Self.keyPrefix) {
            layer.removeAnimation(forKey: key)
        }
    }

    func detach() {
        cancel()
        KeyboardMotion.shared.stopListening(listener)
        observation = nil
        scrollView = nil
        recent = nil
    }

    private func offsetChanged(old: CGFloat, new: CGFloat) {
        guard old != new, !shifting, let scrollView else { return }
        guard !scrollView.isTracking, !scrollView.isDecelerating else {
            cancel()
            return
        }
        let animated = UIView.inheritedAnimationDuration > 0
        let now = CACurrentMediaTime()
        if let move = KeyboardMotion.shared.move, move.isMoving(at: now) {
            follow(old: old, new: new, animated: animated, move: move)
        } else if let recent, now - recent.time < Self.notificationLag {
            self.recent = (recent.time, recent.old, new, recent.animated || animated)
        } else {
            recent = (now, old, new, animated)
        }
    }

    private func moveBegan(_ move: KeyboardMotion.Move) {
        defer { recent = nil }
        if Self.strips, let scrollView { DispatchQueue.main.async { [weak scrollView] in scrollView.map(Self.strip) } }
        guard let recent, move.start - recent.time < Self.notificationLag else { return }
        follow(old: recent.old, new: recent.new, animated: recent.animated, move: move)
    }

    private func follow(old: CGFloat, new: CGFloat, animated inherited: Bool, move: KeyboardMotion.Move) {
        guard let scrollView else { return }
        let now = CACurrentMediaTime()
        // Animations of the bounds that are not this follower's: the change follows already.
        var systemKeys = (scrollView.layer.animationKeys() ?? []).filter { !$0.hasPrefix(Self.keyPrefix) && $0.hasPrefix("bounds") }
        if Self.strips {
            Self.strip(scrollView)
            systemKeys = []
            // What UIKit adds later in the turn, too.
            DispatchQueue.main.async { [weak scrollView] in scrollView.map(Self.strip) }
        }
        if StreamLog.keyboardFollowOff { return }
        let animated = (inherited && !Self.strips) || !systemKeys.isEmpty
        let touched = scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating
        guard let delta = KeyboardFollow.followed(delta: new - old, keyboardDelta: move.toTop - move.fromTop, moving: move.isMoving(at: now), animated: animated, touched: touched, allowed: allowed()) else {
            StreamLog.note(String(format: "keyboard offset %.1f→%.1f not followed (animated %d touched %d keys %@)", old, new, animated ? 1 : 0, touched ? 1 : 0, systemKeys.joined(separator: ",")))
            return
        }
        draw(delta: delta, along: move, old: old, new: new)
    }

    /// Moves the offset by `delta` now (0: only stops a drag's momentum) and draws the change
    /// along the rest of the keyboard's `move` (`draw`).
    func shift(by delta: CGFloat, along move: KeyboardMotion.Move) {
        guard let scrollView else { return }
        let step = abs(delta) >= 0.5 ? delta : 0
        shifting = true
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: scrollView.contentOffset.y + step), animated: false)
        shifting = false
        if step != 0 { draw(delta: step, along: move) }
    }

    /// Draws an offset change just made (`delta`: new − old) along the rest of the keyboard's
    /// `move`, from where the list was drawn: the offset, the layout and every reading are the new
    /// ones at once. Also for a change of the stream's own made in the move's turn (the end taken
    /// back after a drag took the keyboard down, `ChatView`).
    func draw(delta: CGFloat, along move: KeyboardMotion.Move, old: CGFloat? = nil, new: CGFloat? = nil) {
        guard let scrollView, abs(delta) >= 0.5 else { return }
        let now = CACurrentMediaTime()
        // On the keyboard's own clock: begun when it began, with its duration and curve, from
        // where the list is drawn now.
        // A step in the move's own turn (the usual one) begins with it, at this commit: where
        // UIKit begins the keyboard's animation too (the notification's time is earlier: begun
        // then, the list led the keyboard by a frame).
        let sameTurn = now - move.start < KeyboardFollow.sameTurn
        let elapsed = sameTurn ? 0 : now - move.start
        let animation: CABasicAnimation
        let curve: KeyboardFollow.Curve
        if let spring = move.timing?.copy() as? CASpringAnimation {
            animation = spring
            curve = .spring(mass: spring.mass, stiffness: spring.stiffness, damping: spring.damping, velocity: spring.initialVelocity, duration: move.duration)
        } else {
            let basic = (move.timing?.copy() as? CABasicAnimation) ?? CABasicAnimation()
            if basic.timingFunction == nil { basic.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1) }
            var c1: [Float] = [0, 0], c2: [Float] = [0, 0]
            basic.timingFunction?.getControlPoint(at: 1, values: &c1)
            basic.timingFunction?.getControlPoint(at: 2, values: &c2)
            animation = basic
            curve = .bezier(CGPoint(x: CGFloat(c1[0]), y: CGFloat(c1[1])), CGPoint(x: CGFloat(c2[0]), y: CGFloat(c2[1])), duration: move.duration)
        }
        let old = old ?? scrollView.contentOffset.y - delta
        let new = new ?? scrollView.contentOffset.y
        guard let from = KeyboardFollow.additiveStart(delta: delta, done: KeyboardFollow.progress(curve, elapsed: elapsed)) else {
            StreamLog.note(String(format: "keyboard offset %.1f→%.1f at the move's end: not followed", old, new))
            return
        }
        animation.keyPath = "bounds.origin.y"
        animation.duration = move.duration
        animation.speed = 1
        animation.fromValue = from
        animation.toValue = 0
        animation.isAdditive = true
        animation.beginTime = sameTurn ? 0 : scrollView.layer.convertTime(move.start, from: nil)
        animation.timeOffset = 0
        animation.fillMode = .removed
        animation.isRemovedOnCompletion = true
        counter += 1
        scrollView.layer.add(animation, forKey: Self.keyPrefix + "\(counter)")
        StreamLog.note(String(format: "keyboard offset %.1f→%.1f drawn along the keyboard from %.1f, %.3fs into %.3fs", old, new, from, elapsed, move.duration))
    }

    private static func strip(_ scrollView: UIScrollView) {
        for key in scrollView.layer.animationKeys() ?? [] where !key.hasPrefix(keyPrefix) && key.hasPrefix("bounds") {
            scrollView.layer.removeAnimation(forKey: key)
        }
    }
}
