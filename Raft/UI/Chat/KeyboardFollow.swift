import Observation
import QuartzCore
import SwiftUI
import UIKit

/// Whether the software keyboard is up, for the composer bar's insets (`ComposerBarInsets`).
///
/// Set synchronously from the keyboard's will-change notification by `KeyboardMotion` (observed
/// from launch, before SwiftUI's own keyboard avoidance), inside the keyboard's own animation:
/// the bar's 8↔38 bottom and 10↔38 sides change on the keyboard's curve, from its first frame,
/// alongside the keyboard's safe area that carries the bar (and the held list) up and down.
///
/// Not by focus (b7 acceptance): the focus flips a frame or more apart from the keyboard's
/// notification. On a tap close it dropped first and the bar and the held list popped up 30pt
/// before the keyboard moved; on an open the inset came a frame after it began, a 30pt dip.
///
/// (Laying the bar out from the keyboard's height frame by frame, by the app, kept the gap at 8
/// but stuttered: the simulator laid the chat out at 30–40 frames a second, the list moved in
/// 100–200pt steps between still frames, while the keyboard and the safe area's own animation
/// run in the render server.)
@MainActor @Observable
final class KeyboardPresence {
    static let shared = KeyboardPresence()

    /// Whether the keyboard is up (its last notification's end frame is on screen).
    ///
    /// Stored apart from what is observed (`revision`): Observation tells SwiftUI on the
    /// change's willSet, and in the keyboard's notification SwiftUI can evaluate the bar at once,
    /// in that willSet. An observed `up` was then read before it was set: the bar kept its old
    /// insets until some other change evaluated it again (b7 round 2: on a tap close the bar
    /// stayed glued to the keyboard and stepped 20–28pt in one frame near its end; in a
    /// simulator session it never took the 8pt keyboard gap at all). Set first, then observed:
    /// any evaluation from the change reads the new value.
    var up: Bool {
        access(keyPath: \.revision)
        return stored
    }
    @ObservationIgnored private var stored = false
    private var revision = 0

    /// A notification's move: up when its end frame is on screen, on the keyboard's animation.
    func update(endTop: CGFloat, screenHeight: CGFloat, animation: Animation?) {
        let up = Self.isUp(endTop: endTop, screenHeight: screenHeight)
        guard up != stored else { return }
        stored = up
        if let animation {
            withAnimation(animation) { revision &+= 1 }
        } else {
            var still = Transaction(animation: nil)
            still.disablesAnimations = true
            withTransaction(still) { revision &+= 1 }
        }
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

    /// Whether a finger still moves `scrollView` (its pan began or changed). At the release
    /// notification of a drag's dismissal the pan has ended, though the scroll view may still
    /// report tracking for that turn.
    static func fingerDown(on scrollView: UIScrollView) -> Bool {
        let state = scrollView.panGestureRecognizer.state
        return state == .began || state == .changed
    }

    /// Up when its end frame's top is on screen (an empty end frame: gone).
    nonisolated static func isUp(endTop: CGFloat, screenHeight: CGFloat) -> Bool {
        endTop > 0 && endTop < screenHeight - 0.5
    }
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

    /// How a re-pin of `delta` is animated with `remaining` of the keyboard's move left: on the
    /// keyboard's own curve over its rest while that moves it at most `maxFrameStep` a frame
    /// (the keyboard's spring moves ~a third of the way in its first 33ms frame); a longer step
    /// eases out (it starts at once: an ease in read as a pause after the release) over the rest, at least `minimumShift`, at most `maximumShift` (b7
    /// final3: re-pinned within 0.4s, no frame over 20pt). Nil: at once (nothing left to move).
    static func shiftTiming(delta: CGFloat, remaining: TimeInterval) -> (duration: TimeInterval, keyboardCurve: Bool)? {
        guard abs(delta) >= 0.5 else { return nil }
        if abs(delta) * springFirstFrame <= maxFrameStep, remaining > 0.12 { return (remaining, true) }
        // Long enough that its start, the fastest part, moves at most ~15pt a 33ms frame (an
        // ease out starts at ~1.75× its average speed).
        let paced = TimeInterval(abs(delta) * 1.75 * 0.033 / 15)
        return (min(max(remaining, minimumShift, paced), maximumShift), false)
    }

    /// Whether a change of the visible height is the keyboard's, laid out ahead of its
    /// notification: the hold waits for the move then (`awaitsMove`). SwiftUI lays the keyboard's
    /// safe area out first (30ms before the notification on the simulator); a hold's correction
    /// made on that layout was a position request resolved ahead of the keyboard and off by the
    /// top inset: the list jumped 245pt up for a frame and 120pt back (b7 final3, #all, every open;
    /// +397/−94 in a DM).
    static func awaitsMove(visibleChange: CGFloat, keyboardInvolved: Bool, moving: Bool) -> Bool {
        keyboardInvolved && !moving && visibleChange <= -keyboardSized
    }

    /// The smallest visible-height change taken for the keyboard's (a composer's line is ~20pt,
    /// its expansion ~80pt; the keyboard 260–350pt).
    static let keyboardSized: CGFloat = 150

    static let maxFrameStep: CGFloat = 18
    static let springFirstFrame: CGFloat = 0.35
    static let minimumShift: TimeInterval = 0.25
    /// 0.4s: a thread's 96–130pt re-pin capped at 0.3s moved 22–37pt a frame (b7 final3, Duo).
    static let maximumShift: TimeInterval = 0.4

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

    /// The part of `move` (fromTop → toTop) the keyboard drawn at `shown` has done (0…1).
    static func done(shown: CGFloat, fromTop: CGFloat, toTop: CGFloat) -> CGFloat {
        guard abs(toTop - fromTop) > 1 else { return 1 }
        return min(max((fromTop - shown) / (fromTop - toTop), 0), 1)
    }

    /// How long into its `curve` the keyboard is when it has done `done` of its move.
    static func elapsed(done: CGFloat, curve: Curve, duration: TimeInterval) -> TimeInterval {
        var lo: TimeInterval = 0, hi: TimeInterval = duration
        for _ in 0..<24 {
            let mid = (lo + hi) / 2
            if progress(curve, elapsed: mid) < done { lo = mid } else { hi = mid }
        }
        return (lo + hi) / 2
    }

    /// How far the keyboard has to be drawn from its move's start to count as moving.
    static let keyboardStill: CGFloat = 0.5

    /// LVK spike (iPhone Duo tap-close): whether the list, drawn from the commit along a keyboard
    /// still at its start when its begin was solved, is held at the first frame after the commit.
    /// Only when the keyboard is still where it was then (the Duo's keyboard began 1–2 frames
    /// after the commit: the list led it by 32–45pt). A keyboard that has moved by then (the Pro
    /// Max's) keeps the drawing as it was begun.
    static func holdsAtFirstFrame(shown: CGFloat?, fromTop: CGFloat) -> Bool {
        guard let shown else { return false }
        return abs(shown - fromTop) < keyboardStill
    }

    /// Whether a drawing begun on a keyboard drawn `done` into its move is looked at again at the
    /// first frame (`holdsAtFirstFrame`): only one still at its start. One already moving (the Pro
    /// Max's, mostly) is drawn as before, untouched.
    static func checksFirstFrame(done: CGFloat) -> Bool { done <= 0 }

    /// The longest a list is held for a keyboard that has not moved (then drawn from now).
    static let longestHold: CFTimeInterval = 0.15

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
    /// A release's re-pin (`shift`), UIKit's animation kept under this follower's name.
    private static let shiftPrefix = keyPrefix + "shift."
    /// The follower's own change (`shift`): not observed as another writer's.
    private var shifting = false
    /// Called when a finger lets go of the list (its pan ends), after UIKit has begun the
    /// release's deceleration.
    var onRelease: (() -> Void)?
    private let release = PanRelease()
    /// LVK spike: when the keyboard's animation is not found, its begin is solved from where
    /// the keyboard is drawn now (`draw`). Off for the SwiftUI stream (unchanged).
    var solvesBeginFromKeyboard = false

    func attach(_ scrollView: UIScrollView) {
        guard self.scrollView !== scrollView || observation == nil else { return }
        if let old = self.scrollView, old !== scrollView { old.panGestureRecognizer.removeTarget(release, action: #selector(PanRelease.changed(_:))) }
        self.scrollView = scrollView
        // After the scroll view's own target (added when it was made): its release has begun the
        // deceleration when this runs.
        release.action = { [weak self] in self?.onRelease?() }
        scrollView.panGestureRecognizer.removeTarget(release, action: #selector(PanRelease.changed(_:)))
        scrollView.panGestureRecognizer.addTarget(release, action: #selector(PanRelease.changed(_:)))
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
    /// the finger is what the touch hits. `shifts`: a release's re-pin (`shift`) too; not when the
    /// offset changes under a drag that is ending (its re-pin is what goes on: removed, the list
    /// stepped 72pt in one frame).
    func cancel(shifts: Bool = true) {
        recent = nil
        guard let layer = scrollView?.layer else { return }
        for key in layer.animationKeys() ?? [] where key.hasPrefix(Self.keyPrefix) && (shifts || !key.hasPrefix(Self.shiftPrefix)) {
            layer.removeAnimation(forKey: key)
        }
    }

    // MARK: Taller than the screen (iPhone Duo)

    /// A drag's dismissal on the iPhone Duo laid the scroll view out 38pt past the screen's
    /// bottom as the keyboard neared it (716pt on a 678pt screen: SwiftUI's keyboard safe area
    /// below the container's, which the page ignores), sprung back to the screen over ~0.45s
    /// after the release. The bottom anchor put the end on the taller layout and left it there
    /// as the height came back: the last message sat 38pt low under the composer, and the hold
    /// put it up 35pt in one frame once the keyboard was gone. While held, each frame's lost
    /// height is added to the offset, so the end stays on the bar as the height comes back.
    private var oversizeLink: CADisplayLink?
    private var oversizeUntil: CFTimeInterval = 0
    private var lastHeight: CGFloat?
    private let oversizeTarget = DisplayLinkTarget()
    /// How long after a closing move its height may still come back.
    static let oversizeTail: CFTimeInterval = 0.8

    /// Laid out taller than the screen still (coming back from a dismissal's release): a
    /// position request resolved on this layout put the list 86pt off for a frame.
    var outgrown: Bool {
        guard let scrollView, let window = scrollView.window else { return false }
        return scrollView.bounds.height > window.bounds.height + 0.01
    }

    private func watchOversize(until deadline: CFTimeInterval) {
        oversizeUntil = deadline
        lastHeight = scrollView?.bounds.height
        guard oversizeLink == nil else { return }
        oversizeTarget.action = { [weak self] in self?.oversizeTick() }
        let link = CADisplayLink(target: oversizeTarget, selector: #selector(DisplayLinkTarget.tick))
        link.add(to: .main, forMode: .common)
        oversizeLink = link
    }

    private func stopOversize() {
        oversizeLink?.invalidate()
        oversizeLink = nil
        lastHeight = nil
    }

    private func oversizeTick() {
        guard let scrollView, let window = scrollView.window, CACurrentMediaTime() < oversizeUntil else { return stopOversize() }
        let height = scrollView.bounds.height
        defer { lastHeight = height }
        guard let last = lastHeight, last > window.bounds.height + 0.5, height < last else { return }
        let lost = last - max(height, window.bounds.height)
        guard lost > 0.01, allowed(), !scrollView.isTracking, !scrollView.isDecelerating else { return }
        shifting = true
        scrollView.contentOffset.y += lost
        shifting = false
        StreamLog.note(String(format: "keyboard oversize %.1f→%.1f: offset +%.1f", last, height, lost))
    }

    func detach() {
        stopOversize()
        stopFirstFrame()
        cancel()
        scrollView?.panGestureRecognizer.removeTarget(release, action: #selector(PanRelease.changed(_:)))
        KeyboardMotion.shared.stopListening(listener)
        observation = nil
        scrollView = nil
        recent = nil
    }

    private func offsetChanged(old: CGFloat, new: CGFloat) {
        guard old != new, !shifting, let scrollView else { return }
        guard !scrollView.isTracking, !scrollView.isDecelerating else {
            cancel(shifts: false)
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
        if !move.rises { watchOversize(until: move.start + move.duration + Self.oversizeTail) }
        if Self.strips, let scrollView { DispatchQueue.main.async { [weak scrollView] in scrollView.map(Self.strip) } }
        guard let recent, move.start - recent.time < Self.notificationLag else { return }
        follow(old: recent.old, new: recent.new, animated: recent.animated, move: move)
    }

    private func follow(old: CGFloat, new: CGFloat, animated inherited: Bool, move: KeyboardMotion.Move) {
        guard let scrollView else { return }
        let now = CACurrentMediaTime()
        // Animations of the bounds that are not this follower's: the change follows already.
        // A re-pin of this follower's (`shift`) is UIKit's own animation of the bounds too.
        var systemKeys = (scrollView.layer.animationKeys() ?? []).filter { (!$0.hasPrefix(Self.keyPrefix) && $0.hasPrefix("bounds")) || $0.hasPrefix(Self.shiftPrefix) }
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
        var drawn = delta, new = new
        // SwiftUI's bottom anchor resolved a rise short of the end by the top inset (a thread
        // that fits the screen: 158 for 278, the rest put on in one 120pt frame at the move's
        // end): the held list is put on its end now, drawn along the keyboard with the rest.
        if move.rises, holdsEnd(), let end = endOffset, abs(end - new) >= 0.5, abs(end - new) <= Self.endMiss {
            shifting = true
            scrollView.contentOffset.y = end
            shifting = false
            StreamLog.note(String(format: "keyboard offset %.1f put on the end %.1f", new, end))
            drawn += end - new
            new = end
        }
        draw(delta: drawn, along: move, old: old, new: new)
    }

    /// Whether the list is held on its end (a rise's offset is put there, `follow`).
    var holdsEnd: () -> Bool = { false }
    /// How far short of the end an anchor's rise may land to be put on it (the top inset).
    static let endMiss: CGFloat = 160

    /// Moves the offset by `delta` now (0: only stops a drag's momentum), in a UIKit animation
    /// along the rest of the keyboard's `move` (`KeyboardFollow.shiftTiming`).
    ///
    /// Not drawn as this follower's additive drawing (`draw`): the release's own bounds
    /// animations (the keyboard's safe area, the composer folding as the focus goes) are UIKit's,
    /// and over an additive drawing of ours the list was drawn 60pt past both ends for a frame.
    /// The animation is kept under this follower's keys, so a debug strip of the system's
    /// animations (`RAFT_KEYBOARD_STRIP=1`) leaves it (stripped, the re-pin was one 99pt frame).
    func shift(by delta: CGFloat, along move: KeyboardMotion.Move) {
        guard let scrollView else { return }
        let step = abs(delta) >= 0.5 ? delta : 0
        let target = CGPoint(x: scrollView.contentOffset.x, y: scrollView.contentOffset.y + step)
        shifting = true
        // Stops the momentum where it is, first.
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        // Where the list is drawn. A re-pin begun while the finger was still down (the close's
        // notification comes 20–110ms before the pan's end) was not drawn until the scroll view's
        // release, and then only its tail, at 22–25pt a frame: it is begun again from here.
        let shown = scrollView.layer.presentation()?.bounds.origin.y ?? scrollView.contentOffset.y
        let left = target.y - shown
        if abs(left) >= 0.5, let timing = KeyboardFollow.shiftTiming(delta: left, remaining: move.remaining(at: CACurrentMediaTime())) {
            for key in scrollView.layer.animationKeys() ?? [] where key.hasPrefix(Self.shiftPrefix) {
                scrollView.layer.removeAnimation(forKey: key)
            }
            UIView.performWithoutAnimation { scrollView.contentOffset.y = shown }
            let before = Set(scrollView.layer.animationKeys() ?? [])
            let curve = timing.keyboardCurve ? UIView.AnimationOptions(rawValue: UInt(move.curve) << 16) : .curveEaseOut
            UIView.animate(withDuration: timing.duration, delay: 0, options: [curve, .allowUserInteraction]) {
                scrollView.contentOffset = target
            }
            for key in scrollView.layer.animationKeys() ?? [] where !before.contains(key) && !key.hasPrefix(Self.keyPrefix) {
                guard let animation = scrollView.layer.animation(forKey: key) else { continue }
                scrollView.layer.removeAnimation(forKey: key)
                counter += 1
                scrollView.layer.add(animation, forKey: Self.shiftPrefix + "\(counter)." + key)
            }
            StreamLog.note(String(format: "keyboard shift %.1f (%.1f from the drawn %.1f) over %.3fs (%@)", step, left, shown, timing.duration, timing.keyboardCurve ? "keyboard curve" : "ease out"))
        } else {
            scrollView.contentOffset = target
            StreamLog.note(String(format: "keyboard shift %.1f at once (momentum stopped)", step))
        }
        shifting = false
    }

    /// Moves the offset by `delta` now and draws it from where the list was along the rest of
    /// the keyboard's `move` (the keyboard's rise, `ChatView.holdAlongKeyboard`).
    func move(by delta: CGFloat, along move: KeyboardMotion.Move) {
        guard let scrollView, abs(delta) >= 0.5 else { return }
        shifting = true
        scrollView.contentOffset.y += delta
        shifting = false
        draw(delta: delta, along: move)
    }

    /// The scroll view's largest offset: its content's end on the bottom bar.
    var endOffset: CGFloat? {
        guard let scrollView else { return nil }
        let inset = scrollView.adjustedContentInset
        return max(scrollView.contentSize.height + inset.bottom - scrollView.bounds.height, -inset.top)
    }

    /// The offset now (the model's, where an animation goes).
    var offset: CGFloat? { scrollView?.contentOffset.y }

    /// Draws an offset change just made (`delta`: new − old) along the rest of the keyboard's
    /// `move`, from where the list was drawn: the offset, the layout and every reading are the new
    /// ones at once.
    func draw(delta: CGFloat, along move: KeyboardMotion.Move, old: CGFloat? = nil, new: CGFloat? = nil) {
        guard let scrollView, abs(delta) >= 0.5 else { return }
        let now = CACurrentMediaTime()
        // On the keyboard's own clock: begun when it began, with its duration and curve, from
        // where the list is drawn now.
        // A step in the move's own turn (the usual one) begins with it, at this commit: where
        // UIKit begins the keyboard's animation too (the notification's time is earlier: begun
        // then, the list led the keyboard by a frame).
        // On the clock of the keyboard's own animation when it is known (`keyboardBegin`).
        let keyboardBegin = Self.keyboardBegin(near: scrollView, move: move)
        var begin = keyboardBegin ?? move.start
        var sameTurn = keyboardBegin == nil && now - move.start < KeyboardFollow.sameTurn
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
        // LVK spike: the keyboard's begin read off where it is drawn now (its presentation),
        // solved on its own curve; on iOS 26 `keyboardBegin` finds no animation, and the
        // notification's time made the list lead the keyboard by ~2 frames (~90pt).
        var checksFirstFrame = false
        if keyboardBegin == nil, solvesBeginFromKeyboard,
           let shown = Self.keyboardShownTop(near: scrollView), abs(move.toTop - move.fromTop) > 1 {
            let done = KeyboardFollow.done(shown: shown, fromTop: move.fromTop, toTop: move.toTop)
            begin = now - KeyboardFollow.elapsed(done: done, curve: curve, duration: move.duration)
            sameTurn = false
            checksFirstFrame = KeyboardFollow.checksFirstFrame(done: done)
            StreamLog.note(String(format: "keyboard shown at %.1f (%.0f%% of the move): begun %.3fs after the notification", shown, done * 100, begin - move.start))
        }
        let elapsed = sameTurn ? 0 : max(now - begin, 0)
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
        animation.beginTime = sameTurn ? 0 : scrollView.layer.convertTime(begin, from: nil)
        animation.timeOffset = 0
        animation.fillMode = .removed
        animation.isRemovedOnCompletion = true
        counter += 1
        let key = Self.keyPrefix + "\(counter)"
        scrollView.layer.add(animation, forKey: key)
        StreamLog.note(String(format: "keyboard offset %.1f→%.1f drawn along the keyboard from %.1f, %.3fs into %.3fs", old, new, from, elapsed, move.duration))
        if checksFirstFrame { checkFirstFrame(key: key, animation: animation, from: from, begin: begin, curve: curve, move: move) }
    }

    // MARK: A keyboard late to its commit (LVK spike, iPhone Duo)

    private var firstFrameLink: CADisplayLink?
    /// Debug (`RAFT_KEYBOARD_FORCE_HOLD=1`): the list is held at the first frame even when the
    /// keyboard has moved by then, to see the hold's release on a simulator whose keyboard is on
    /// time.
    #if DEBUG
    private static let forcesHold = ProcessInfo.processInfo.environment["RAFT_KEYBOARD_FORCE_HOLD"] == "1"
    #else
    private static let forcesHold = false
    #endif
    private let firstFrameTarget = DisplayLinkTarget()

    /// The drawing under `key` was begun with a keyboard still at its start: at the first frame
    /// after the commit, the keyboard is looked at again. Moved (the Pro Max), nothing changes.
    /// Still there (the Duo's tap-close: it began 1–2 frames after the commit), the list is held
    /// where it is drawn until the keyboard moves, and then drawn along it from there, on the
    /// begin solved from where it is.
    private func checkFirstFrame(key: String, animation: CABasicAnimation, from start: CGFloat, begin drawnSince: CFTimeInterval, curve: KeyboardFollow.Curve, move: KeyboardMotion.Move) {
        stopFirstFrame()
        var held: (since: CFTimeInterval, value: CGFloat, key: String)?
        firstFrameTarget.action = { [weak self] in
            guard let self, let scrollView = self.scrollView else { return }
            let now = CACurrentMediaTime()
            let shown = Self.keyboardShownTop(near: scrollView)
            guard let hold = held else {
                // The first frame after the commit.
                guard Self.forcesHold || KeyboardFollow.holdsAtFirstFrame(shown: shown, fromTop: move.fromTop),
                      scrollView.layer.animation(forKey: key) != nil else {
                    StreamLog.note(String(format: "keyboard at %.1f at the first frame (%.1f moved): drawing kept", shown ?? -1, abs((shown ?? move.fromTop) - move.fromTop)))
                    return self.stopFirstFrame()
                }
                // Where this drawing has the list now (not the other drawings on the bounds).
                let value = start * (1 - KeyboardFollow.progress(curve, elapsed: max(now - drawnSince, 0)))
                scrollView.layer.removeAnimation(forKey: key)
                let holding = CABasicAnimation(keyPath: "bounds.origin.y")
                holding.fromValue = value
                holding.toValue = value
                holding.isAdditive = true
                holding.duration = KeyboardFollow.longestHold + 0.1
                holding.fillMode = .removed
                holding.isRemovedOnCompletion = true
                self.counter += 1
                let holdKey = Self.keyPrefix + "hold.\(self.counter)"
                scrollView.layer.add(holding, forKey: holdKey)
                held = (now, value, holdKey)
                StreamLog.note(String(format: "keyboard still at %.1f at the first frame: list held at %.1f", shown ?? -1, value))
                return
            }
            // Cancelled (a touch) or replaced: nothing left to hold.
            guard scrollView.layer.animation(forKey: hold.key) != nil else { return self.stopFirstFrame() }
            let done = shown.map { KeyboardFollow.done(shown: $0, fromTop: move.fromTop, toTop: move.toTop) } ?? 0
            let late = now - hold.since >= KeyboardFollow.longestHold
            guard done > 0 || late else { return }
            let elapsed = done > 0 ? KeyboardFollow.elapsed(done: done, curve: curve, duration: move.duration) : 0
            let begin = now - elapsed
            scrollView.layer.removeAnimation(forKey: hold.key)
            self.stopFirstFrame()
            // From the held place (no step on this frame) along the rest of the keyboard's
            // curve from where it is drawn now: both end together (no lag). A keyboard that has
            // only just moved (the Duo's late one) leaves the list as drawn from the keyboard's
            // start; one far into its move is caught up over its remaining frames.
            guard let from = KeyboardFollow.additiveStart(delta: -hold.value, done: KeyboardFollow.progress(curve, elapsed: elapsed)) else {
                StreamLog.note("keyboard held to the move's end: drawn at once")
                return
            }
            let drawing = animation.copy() as! CABasicAnimation
            drawing.fromValue = from
            drawing.toValue = 0
            drawing.beginTime = scrollView.layer.convertTime(begin, from: nil)
            scrollView.layer.add(drawing, forKey: key)
            StreamLog.note(String(format: "keyboard moved after a %.3fs hold: shown at %.1f (%.0f%%), list drawn from %.1f, %.3fs into %.3fs%@", now - hold.since, shown ?? -1, done * 100, from, elapsed, move.duration, late && done <= 0 ? " (hold timed out)" : ""))
        }
        let link = CADisplayLink(target: firstFrameTarget, selector: #selector(DisplayLinkTarget.tick))
        link.add(to: .main, forMode: .common)
        firstFrameLink = link
    }

    private func stopFirstFrame() {
        firstFrameLink?.invalidate()
        firstFrameLink = nil
        firstFrameTarget.action = nil
    }

    /// When the keyboard's own animation of `move` began (media time): its view's position
    /// animation in the keyboard's window (`UIKeyboardItemContainerView`), set by UIKit after the
    /// notification, as the keyboard's layout ran (20–60ms later on the simulator). Drawn from the
    /// notification's time instead, the list led the keyboard by up to 66pt, and from its own
    /// commit, it lagged the keyboard's first frame by 84pt (b7 final3).
    private static func keyboardBegin(near scrollView: UIScrollView, move: KeyboardMotion.Move) -> CFTimeInterval? {
        guard let view = keyboardView(near: scrollView) else { return nil }
        for key in view.layer.animationKeys() ?? [] where key.hasPrefix("position") {
            guard let animation = view.layer.animation(forKey: key), animation.beginTime > 0 else { continue }
            let begin = view.layer.convertTime(animation.beginTime, to: nil)
            guard begin >= move.start - 0.01, begin <= move.start + 0.25 else { continue }
            StreamLog.note(String(format: "keyboard animation began %.3fs after the notification, %.3fs ago", begin - move.start, CACurrentMediaTime() - begin))
            return begin
        }
        return nil
    }

    private static func keyboardView(near scrollView: UIScrollView) -> UIView? {
        guard let scene = scrollView.window?.windowScene else { return nil }
        func find(_ view: UIView, _ depth: Int) -> UIView? {
            if String(describing: type(of: view)).contains("KeyboardItemContainer") { return view }
            guard depth < 6 else { return nil }
            for sub in view.subviews { if let found = find(sub, depth + 1) { return found } }
            return nil
        }
        for window in scene.windows where window !== scrollView.window {
            if let view = find(window, 0) { return view }
        }
        return nil
    }

    /// The keyboard's drawn top in screen points (debug: `StreamFrameSampler`).
    static func keyboardShownTop(near scrollView: UIScrollView) -> CGFloat? {
        guard let view = keyboardView(near: scrollView), let window = view.window, let shown = view.layer.presentation() else { return nil }
        let origin = view.superview?.layer.presentation().map { $0.convert(shown.frame.origin, to: window.layer) } ?? shown.frame.origin
        return origin.y
    }

    private static func strip(_ scrollView: UIScrollView) {
        for key in scrollView.layer.animationKeys() ?? [] where !key.hasPrefix(keyPrefix) && key.hasPrefix("bounds") {
            scrollView.layer.removeAnimation(forKey: key)
        }
    }
}

/// A pan gesture's target that reports its release (ended or cancelled).
@MainActor
final class PanRelease: NSObject {
    var action: (() -> Void)?

    @objc func changed(_ pan: UIPanGestureRecognizer) {
        guard pan.state == .ended || pan.state == .cancelled else { return }
        action?()
    }
}

/// A display link's target (the link retains it, not the follower).
@MainActor
final class DisplayLinkTarget: NSObject {
    var action: (() -> Void)?

    @objc func tick() { action?() }
}
