import CoreGraphics
import QuartzCore
import Testing
import SwiftUI
@testable import Raft

/// The last check of a held stream, on the scroll view itself (`ViewportGuard`, XIN 5902 A: #all
/// opened blank on an iPhone until dragged). Numbers from the Pro Max trace of #all: content end
/// 5041.7, bounds 956, insets 119.7 / 86, the end on the bar at offset 4183.7.
struct ViewportGuardTests {
    let settled = StreamViewport(offset: 4183.7, insetTop: 119.7, insetBottom: 86, height: 956, contentHeight: 5054)

    @Test func theEndOnTheComposerIsFine() {
        let end = StreamEnd(content: 5041.7, screen: 858)
        #expect(ViewportGuard.verdict(settled, end: end) == .fine)
    }

    /// The device's state: the scroll view past its content, every row out of sight. The end
    /// marker's last report is from where it was laid out, not from here.
    @Test func pastTheContentWithAStaleEndSnapsToTheEnd() {
        var blank = settled
        blank.offset = 5354
        let stale = StreamEnd(content: 5041.7, screen: 858)
        #expect(!ViewportGuard.isFresh(stale, blank))
        #expect(ViewportGuard.verdict(blank, end: stale) == .snap(blank.maxOffset))
        #expect(abs(blank.maxOffset - 4184) < 0.01)
    }

    /// Past the content where the marker did report (laid out): put back on the bar at once.
    @Test func pastTheEndWithAFreshEndSettles() {
        var past = settled
        past.offset = 5354
        let fresh = StreamEnd(content: 5041.7, screen: 5041.7 - 5354)
        #expect(ViewportGuard.verdict(past, end: fresh) == .settle(4183.7))
    }

    /// The lazy rows' estimate (26415pt for 31 messages) with the scroll view on its end and the
    /// end never laid out: SwiftUI's readings say "on the end"; the guard nudges it so the stack
    /// lays the rows out there.
    @Test func atTheEstimatesEndWithNoEndItNudges() {
        let estimate = StreamViewport(offset: 25459, insetTop: 119.7, insetBottom: 86, height: 956, contentHeight: 26329)
        #expect(ViewportGuard.verdict(estimate, end: nil) == .snap(estimate.maxOffset - 1))
        var elsewhere = estimate
        elsewhere.offset = 1000
        #expect(ViewportGuard.verdict(elsewhere, end: nil) == .snap(estimate.maxOffset))
    }

    @Test func aFewPointsOffTheBarSettles() {
        var low = settled
        low.offset = 4191.7
        let end = StreamEnd(content: 5041.7, screen: 5041.7 - 4191.7)
        #expect(ViewportGuard.verdict(low, end: end) == .settle(4183.7))
    }

    @Test func shortContentIsLeftWhereItLies() {
        let short = StreamViewport(offset: -400, insetTop: 119.7, insetBottom: 86, height: 956, contentHeight: 300)
        let end = StreamEnd(content: 288, screen: 688)
        #expect(ViewportGuard.verdict(short, end: end) == .fine)
    }

    /// Under the keyboard (inset 437) the same rule holds against the raised composer.
    @Test func withTheKeyboardUpTheEndIsOnTheRaisedComposer() {
        let up = StreamViewport(offset: 4534.7, insetTop: 119.7, insetBottom: 437, height: 956, contentHeight: 5054)
        let end = StreamEnd(content: 5041.7, screen: 5041.7 - 4534.7)
        #expect(ViewportGuard.verdict(up, end: end) == .fine)
    }

    @Test func noGeometryIsFine() {
        let none = StreamViewport(offset: 0, insetTop: 0, insetBottom: 0, height: 0, contentHeight: 0)
        #expect(ViewportGuard.verdict(none, end: nil) == .fine)
    }
}

/// When the guard may act at all (Colo 5915): entered and untouched, or nothing on screen;
/// never on a task page or during the stream's own motions.
struct ViewportGuardArmingTests {
    @Test func rightAfterEnteringAndHeldItActs() {
        #expect(ViewportGuard.mayAct(page: .chat, untouched: true, held: true, busy: false, parkedInEmptySpace: false))
    }

    /// Scrolled up three screens and resting: touched, messages on screen. Never pulled back.
    @Test func touchedWithMessagesOnScreenItNeverActs() {
        #expect(!ViewportGuard.mayAct(page: .chat, untouched: false, held: false, busy: false, parkedInEmptySpace: false))
        #expect(!ViewportGuard.mayAct(page: .chat, untouched: false, held: true, busy: false, parkedInEmptySpace: false))
        // Untouched but not held (scrolled by a landing elsewhere): not its case either.
        #expect(!ViewportGuard.mayAct(page: .chat, untouched: true, held: false, busy: false, parkedInEmptySpace: false))
    }

    @Test func parkedInEmptySpaceItActsEvenAfterATouch() {
        #expect(ViewportGuard.mayAct(page: .chat, untouched: false, held: false, busy: false, parkedInEmptySpace: true))
    }

    @Test func neverOnATaskPage() {
        #expect(!ViewportGuard.mayAct(page: .task, untouched: true, held: true, busy: false, parkedInEmptySpace: false))
        #expect(!ViewportGuard.mayAct(page: .task, untouched: false, held: false, busy: false, parkedInEmptySpace: true))
    }

    /// A far jump, jump to latest, a send's lift, a landing, the keyboard, a scroll: busy.
    @Test func neverDuringTheStreamsOwnMotions() {
        #expect(!ViewportGuard.mayAct(page: .chat, untouched: true, held: true, busy: true, parkedInEmptySpace: false))
        #expect(!ViewportGuard.mayAct(page: .chat, untouched: false, held: false, busy: true, parkedInEmptySpace: true))
    }

    /// #all: rows end at 5041.7 (content 5054); bounds 956, insets 119.7 / 86. The marker's
    /// report is fresh where it was laid out at this offset (`at`).
    @Test func emptySpaceIsTheBandPastTheRowsEnd() {
        func at(_ offset: CGFloat) -> StreamEnd { StreamEnd(content: 5041.7, screen: 5041.7 - offset) }
        var v = StreamViewport(offset: 4183.7, insetTop: 119.7, insetBottom: 86, height: 956, contentHeight: 5054)
        #expect(!ViewportGuard.isParkedInEmptySpace(v, end: at(v.offset)))
        // Three screens up: messages on screen (the marker is not laid out there: its last report).
        v.offset = 1900
        #expect(!ViewportGuard.isParkedInEmptySpace(v, end: at(4183.7)))
        // The last 20pt of a row still under the header's bottom edge: on screen.
        v.offset = 5041.7 - 119.7 - 20
        #expect(!ViewportGuard.isParkedInEmptySpace(v, end: at(v.offset)))
        // Wholly past the end (the device's blank list), fresh or not.
        v.offset = 5354
        #expect(ViewportGuard.isParkedInEmptySpace(v, end: at(v.offset)))
        #expect(ViewportGuard.isParkedInEmptySpace(v, end: at(4183.7)))
        // No report: the content size.
        v.offset = 5100
        #expect(ViewportGuard.isParkedInEmptySpace(v, end: nil))
        // Above the start.
        v.offset = -1000
        #expect(ViewportGuard.isParkedInEmptySpace(v, end: at(4183.7)))
    }

    /// Review b7 #1: the reader scrolled to the top, older pages load above; the bottom anchor
    /// moves the offset down by each page. The marker's report (end 5041.7, from before) is
    /// stale: past it is no longer past the rows' end, and the reader is never snapped.
    @Test func scrollToTopOlderPagesLoadNeverSnapped() {
        let stale = StreamEnd(content: 5041.7, screen: 858)
        var v = StreamViewport(offset: -119.7, insetTop: 119.7, insetBottom: 86, height: 956, contentHeight: 5054)
        #expect(!ViewportGuard.isParkedInEmptySpace(v, end: stale))
        for page in 1...4 {
            v.offset += 3000
            v.contentHeight += 3000
            #expect(!ViewportGuard.isFresh(stale, v))
            #expect(!ViewportGuard.isParkedInEmptySpace(v, end: stale), "page \(page)")
            // Not held and touched: the guard may not act at all.
            #expect(!ViewportGuard.mayAct(page: .chat, untouched: false, held: false, busy: false,
                                          parkedInEmptySpace: ViewportGuard.isParkedInEmptySpace(v, end: stale)))
        }
        // One page (≈ 7000 past the first offset, content 8054): the case of the review.
        let one = StreamViewport(offset: 6880.3, insetTop: 119.7, insetBottom: 86, height: 956, contentHeight: 8054)
        #expect(!ViewportGuard.isParkedInEmptySpace(one, end: stale))
        // Cleared on the merge (`streamEnd = nil`): the content size.
        #expect(!ViewportGuard.isParkedInEmptySpace(one, end: nil))
    }

    /// While older pages load (and the hold anchors the bottom) the guard is busy.
    @Test func olderPagesLoadingIsBusy() {
        #expect(!ViewportGuard.mayAct(page: .chat, untouched: true, held: true, busy: true, parkedInEmptySpace: true))
    }

    /// Review b7 #3: at most `perSecond` writes in any second and `perVisit` in a visit, whatever
    /// the verdicts in between.
    @Test func theGuardsWritesAreCapped() {
        var budget = ViewportGuard.Budget()
        var now: CFTimeInterval = 100
        for _ in 0..<ViewportGuard.Budget.perSecond {
            let allowed = budget.allow(now: now)
            #expect(allowed)
        }
        let fourth = budget.allow(now: now + 0.5)
        #expect(!fourth)
        now += 1
        var granted = budget.used
        for step in 0..<40 where budget.allow(now: now + Double(step) * 0.1) { granted += 1 }
        #expect(granted == ViewportGuard.Budget.perVisit)
        let pastVisit = budget.allow(now: now + 100)
        #expect(!pastVisit)
        // A new visit starts afresh.
        budget = ViewportGuard.Budget()
        let fresh = budget.allow(now: now + 100)
        #expect(fresh)
    }
}

/// Which content-offset changes are drawn along the keyboard (`KeyboardFollow`, XIN 5902 B: on an
/// iPhone the held list jumped the keyboard's height in one frame).
struct KeyboardFollowTests {
    /// Opening: the keyboard's top rises 347pt (-347); the anchor moves the offset up by it.
    @Test func theAnchorsUnanimatedMoveIsFollowed() {
        #expect(KeyboardFollow.followed(delta: 347, keyboardDelta: -347, moving: true, animated: false, touched: false, allowed: true) == 347)
        // Closing, in steps as on the device (136, 99, 107): each one.
        #expect(KeyboardFollow.followed(delta: -136, keyboardDelta: 347, moving: true, animated: false, touched: false, allowed: true) == -136)
    }

    @Test func anAnimatedMoveIsLeftToItsAnimation() {
        #expect(KeyboardFollow.followed(delta: 347, keyboardDelta: -347, moving: true, animated: true, touched: false, allowed: true) == nil)
    }

    @Test func outsideAMoveOrWhileTouchedOrNotHeldNothingIsFollowed() {
        #expect(KeyboardFollow.followed(delta: 347, keyboardDelta: -347, moving: false, animated: false, touched: false, allowed: true) == nil)
        #expect(KeyboardFollow.followed(delta: 347, keyboardDelta: -347, moving: true, animated: false, touched: true, allowed: true) == nil)
        #expect(KeyboardFollow.followed(delta: 347, keyboardDelta: -347, moving: true, animated: false, touched: false, allowed: false) == nil)
    }

    /// A step the other way (the composer's padding before its spring; the device's one-frame
    /// flash back) is drawn along the rest of the move too; far bigger than the keyboard or a
    /// few points is not the keyboard's.
    @Test func aStepAgainstTheKeyboardIsDrawnAlongButNotTooFar() {
        #expect(KeyboardFollow.followed(delta: -93, keyboardDelta: -347, moving: true, animated: false, touched: false, allowed: true) == -93)
        #expect(KeyboardFollow.followed(delta: -34, keyboardDelta: -347, moving: true, animated: false, touched: false, allowed: true) == -34)
        #expect(KeyboardFollow.followed(delta: 5, keyboardDelta: 347, moving: true, animated: false, touched: false, allowed: true) == nil)
        #expect(KeyboardFollow.followed(delta: 2000, keyboardDelta: -347, moving: true, animated: false, touched: false, allowed: true) == nil)
        #expect(KeyboardFollow.followed(delta: 0.2, keyboardDelta: -347, moving: true, animated: false, touched: false, allowed: true) == nil)
        // A frame of an interpolation (SwiftUI's composer spring moving the offset each frame).
        #expect(KeyboardFollow.followed(delta: 30, keyboardDelta: -347, moving: true, animated: false, touched: false, allowed: true) == nil)
        #expect(KeyboardFollow.followed(delta: -99, keyboardDelta: 366, moving: true, animated: false, touched: false, allowed: true) == -99)
    }

    /// Drawn from where the list is now, on the rest of the keyboard's curve: a change a third
    /// into the move starts 1/(1-done) further out, so it is at -delta now and 0 at the end.
    @Test func itRidesTheRestOfTheKeyboardsCurve() {
        #expect(KeyboardFollow.additiveStart(delta: 347, done: 0) == -347)
        #expect(abs(KeyboardFollow.additiveStart(delta: -100, done: 0.5)! - 200) < 0.001)
        #expect(KeyboardFollow.additiveStart(delta: 347, done: 0.99) == nil)
    }

    /// A spring and a bezier both run 0 → 1 and only forward. (The values are only a heavily
    /// overdamped example: at runtime the keyboard's own `CASpringAnimation` is copied.)
    @Test func theKeyboardsCurveRunsForward() {
        let spring = KeyboardFollow.Curve.spring(mass: 3, stiffness: 1000, damping: 500, velocity: 0, duration: 0.5)
        let bezier = KeyboardFollow.Curve.bezier(CGPoint(x: 0.2, y: 0.9), CGPoint(x: 0.3, y: 1), duration: 0.38)
        for curve in [spring, bezier] {
            #expect(KeyboardFollow.progress(curve, elapsed: 0) == 0)
            #expect(KeyboardFollow.progress(curve, elapsed: 1) == 1)
            var last: CGFloat = 0
            for step in 1..<30 {
                let p = KeyboardFollow.progress(curve, elapsed: Double(step) * 0.01)
                #expect(p >= last && p <= 1.0001)
                last = p
            }
        }
        #expect(abs(KeyboardFollow.bezier(CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.75, y: 0.75), x: 0.4) - 0.4) < 0.001)
    }

    @Test func aMoveIsMovingForItsDurationAndAFrame() {
        let move = KeyboardMotion.Move(start: 10, duration: 0.35, curve: 7, fromTop: 956, toTop: 609, timing: nil)
        #expect(move.rises)
        #expect(move.isMoving(at: 10))
        #expect(move.isMoving(at: 10.39))
        #expect(!move.isMoving(at: 10.41))
        #expect(!move.isMoving(at: 9.9))
        #expect(abs(move.remaining(at: 10.1) - 0.25) < 0.0001)
        #expect(move.remaining(at: 11) == 0)
    }
}

/// The composer's bottom inset around the keyboard (§2.8; XIN 5902 B: a 4pt step on focus; b7
/// acceptance: a 30pt pop before a tap close, a 30pt dip before an open).
struct ComposerBarInsetsTests {
    @Test func focusBeforeTheKeyboardKeepsTheScreenInset() {
        #expect(ComposerBarInsets.bottom(focused: false, keyboardUp: false, hardwareKeyboard: false, bottomSafeArea: 34) == 38)
        #expect(ComposerBarInsets.bottom(focused: true, keyboardUp: false, hardwareKeyboard: false, bottomSafeArea: 34) == 38)
        #expect(ComposerBarInsets.sides(focused: true, keyboardUp: false, hardwareKeyboard: false) == 38)
    }

    /// Up: 8 above the keyboard and 10pt sides, focused or not (a tap close drops the focus
    /// first; by focus the bar popped up 30pt before the keyboard moved).
    @Test func whileTheKeyboardIsUpItSitsEightAboveIt() {
        for focused in [true, false] {
            #expect(ComposerBarInsets.bottom(focused: focused, keyboardUp: true, hardwareKeyboard: false, bottomSafeArea: 34) == 8)
            #expect(ComposerBarInsets.sides(focused: focused, keyboardUp: true, hardwareKeyboard: false) == 10)
        }
    }

    @Test func aHardwareKeyboardSitsAboveTheHomeIndicator() {
        #expect(ComposerBarInsets.bottom(focused: true, keyboardUp: false, hardwareKeyboard: true, bottomSafeArea: 34) == 42)
        #expect(ComposerBarInsets.sides(focused: true, keyboardUp: false, hardwareKeyboard: true) == 10)
        #expect(ComposerBarInsets.sides(focused: false, keyboardUp: false, hardwareKeyboard: true) == 38)
        #expect(ComposerBarInsets.bottom(focused: false, keyboardUp: false, hardwareKeyboard: true, bottomSafeArea: 34) == 38)
    }

    /// The keyboard's end frame: on screen is up; at or past the bottom, or empty, is gone.
    @Test func keyboardPresenceFromTheEndFrame() {
        #expect(KeyboardPresence.isUp(endTop: 610, screenHeight: 956))
        #expect(!KeyboardPresence.isUp(endTop: 956, screenHeight: 956))
        #expect(!KeyboardPresence.isUp(endTop: 0, screenHeight: 956))
        #expect(KeyboardPresence.isUp(endTop: 900, screenHeight: 956))
        #expect(!KeyboardPresence.isUp(endTop: 1200, screenHeight: 956))
    }

    /// The keyboard's spring as the bar's animation: the same physics.
    @MainActor @Test func theBarChangesOnTheKeyboardsSpring() {
        let spring = CASpringAnimation()
        spring.mass = 3; spring.stiffness = 1000; spring.damping = 500
        #expect(KeyboardPresence.animation(spring, duration: 0.38) == .interpolatingSpring(mass: 3, stiffness: 1000, damping: 500, initialVelocity: 0))
    }

    /// Observation tells of a change on its willSet, where SwiftUI may evaluate the bar at once:
    /// what it reads there is the new value (b7 round 2: the bar kept its old insets, glued to
    /// the keyboard on a tap close, 38pt over it when it was up).
    @MainActor @Test func aChangeIsReadAsTheNewValueWhenItIsTold() {
        let presence = KeyboardPresence()
        let seen = Seen()
        withObservationTracking { _ = presence.up } onChange: { MainActor.assumeIsolated { seen.values.append(presence.up) } }
        presence.update(endTop: 609, screenHeight: 956, animation: nil)
        #expect(seen.values == [true])
        #expect(presence.up)
        withObservationTracking { _ = presence.up } onChange: { MainActor.assumeIsolated { seen.values.append(presence.up) } }
        presence.update(endTop: 956, screenHeight: 956, animation: .easeOut)
        #expect(seen.values == [true, false])
    }

    private final class Seen: @unchecked Sendable { var values: [Bool] = [] }
}

/// A swipe's release re-pin (`KeyboardScrollFollower.shift`, b7 round 2): along the keyboard's
/// own curve when its first frame is small, else an ease out of 0.25–0.4s paced to ~15pt a frame.
struct KeyboardShiftTimingTests {
    @Test func nothingToShift() {
        #expect(KeyboardFollow.shiftTiming(delta: 0.2, remaining: 0.3) == nil)
    }

    @Test func aSmallShiftRidesTheKeyboardsCurve() {
        let timing = KeyboardFollow.shiftTiming(delta: 40, remaining: 0.3)
        #expect(timing?.keyboardCurve == true)
        #expect(timing?.duration == 0.3)
    }

    @Test func aLargerOneOrOneAtTheMovesEndEasesOutWithinFourTenthsOfASecond() {
        for (delta, remaining) in [(CGFloat(74), 0.38), (-74, 0.05), (20, 0.05), (600, 0.38)] {
            let timing = KeyboardFollow.shiftTiming(delta: delta, remaining: remaining)
            #expect(timing?.keyboardCurve == false)
            #expect(timing.map { $0.duration >= 0.25 && $0.duration <= 0.4 } == true)
        }
    }

    /// Paced so its fastest frame (the ease out's start, ~1.75× its average) stays under 20pt.
    @Test func aThreadsReleaseRepinStaysUnderTwentyPointsAFrame() {
        for delta in [CGFloat(96), 101, 130] {
            guard let timing = KeyboardFollow.shiftTiming(delta: delta, remaining: 0.05) else { Issue.record("no timing"); continue }
            #expect(delta * 1.75 * 0.033 / CGFloat(timing.duration) <= 20)
        }
    }

    @Test func aMoveSizedChangeOfTheVisibleHeightWaitsForTheKeyboard() {
        #expect(KeyboardFollow.awaitsMove(visibleChange: -304, keyboardInvolved: true, moving: false))
        #expect(!KeyboardFollow.awaitsMove(visibleChange: -304, keyboardInvolved: true, moving: true))
        #expect(!KeyboardFollow.awaitsMove(visibleChange: -40, keyboardInvolved: true, moving: false))
        #expect(!KeyboardFollow.awaitsMove(visibleChange: -304, keyboardInvolved: false, moving: false))
        #expect(!KeyboardFollow.awaitsMove(visibleChange: 304, keyboardInvolved: true, moving: false))
    }
}

/// The thread's first open (b7 acceptance: a blank page and a spinner for ~220ms).
struct ThreadOpeningTests {
    @Test func theParentShowsWhileAShortThreadLoads() {
        #expect(ThreadView.showsParentWhileLoading(phase: .loading, parentKnown: true, opensAtReply: false, expectedReplies: 2))
        #expect(ThreadView.showsParentWhileLoading(phase: .idle, parentKnown: true, opensAtReply: false, expectedReplies: 4))
        #expect(ThreadView.showsParentWhileLoading(phase: .loading, parentKnown: true, opensAtReply: false, expectedReplies: 0))
    }

    /// Opening on its newest replies or at a reply, it is hidden until laid out there; with no
    /// parent held there is nothing to show yet; loaded or failed is the page itself.
    @Test func otherwiseTheSpinnerStays() {
        #expect(!ThreadView.showsParentWhileLoading(phase: .loading, parentKnown: true, opensAtReply: false, expectedReplies: 5))
        #expect(!ThreadView.showsParentWhileLoading(phase: .loading, parentKnown: true, opensAtReply: true, expectedReplies: 2))
        #expect(!ThreadView.showsParentWhileLoading(phase: .loading, parentKnown: false, opensAtReply: false, expectedReplies: 2))
        #expect(!ThreadView.showsParentWhileLoading(phase: .loaded, parentKnown: true, opensAtReply: false, expectedReplies: 2))
        #expect(!ThreadView.showsParentWhileLoading(phase: .failed("x"), parentKnown: true, opensAtReply: false, expectedReplies: 2))
    }
}
