import CoreGraphics
import Foundation
import Testing
@testable import Raft

/// LVK spike: the list drawn along a keyboard still at its start when its begin was solved is held
/// at the first frame only when the keyboard has not moved by then (the iPhone Duo's tap-close);
/// a keyboard moving at the solve or by the first frame (the Pro Max's) keeps the drawing as begun.
struct KeyboardFirstFrameTests {
    /// The keyboard's spring (UIKit's, 0.3833s).
    let curve = KeyboardFollow.Curve.spring(mass: 3, stiffness: 1000, damping: 500, velocity: 0, duration: 0.3833)

    /// Closing on the Duo: 374 → 678.
    @Test func aKeyboardStillAtItsStartIsHeld() {
        #expect(KeyboardFollow.holdsAtFirstFrame(shown: 374.0, fromTop: 374))
        #expect(KeyboardFollow.holdsAtFirstFrame(shown: 374.3, fromTop: 374))
        // Opening: 678 → 374.
        #expect(KeyboardFollow.holdsAtFirstFrame(shown: 678.0, fromTop: 678))
    }

    /// The Pro Max: the keyboard has moved by the first frame (and the Duo's 1.7pt): not held.
    @Test func aKeyboardThatHasMovedIsNotHeld() {
        #expect(!KeyboardFollow.holdsAtFirstFrame(shown: 375.7, fromTop: 374))
        #expect(!KeyboardFollow.holdsAtFirstFrame(shown: 409.6, fromTop: 374))
        #expect(!KeyboardFollow.holdsAtFirstFrame(shown: 661.5, fromTop: 678))
        // No keyboard found: nothing to wait for.
        #expect(!KeyboardFollow.holdsAtFirstFrame(shown: nil, fromTop: 374))
    }

    /// A keyboard already moving when the begin is solved is never looked at again: the drawing
    /// is the one made before this change.
    @Test func onlyAKeyboardAtItsStartIsLookedAtAgain() {
        #expect(KeyboardFollow.checksFirstFrame(done: 0))
        #expect(!KeyboardFollow.checksFirstFrame(done: KeyboardFollow.done(shown: 378.5, fromTop: 374, toTop: 678)))
        #expect(!KeyboardFollow.checksFirstFrame(done: KeyboardFollow.done(shown: 661.5, fromTop: 678, toTop: 374)))
    }

    @Test func theDoneShareIsClampedAndDirectionFree() {
        #expect(KeyboardFollow.done(shown: 374, fromTop: 374, toTop: 678) == 0)
        #expect(abs(KeyboardFollow.done(shown: 526, fromTop: 374, toTop: 678) - 0.5) < 0.0001)
        #expect(abs(KeyboardFollow.done(shown: 526, fromTop: 678, toTop: 374) - 0.5) < 0.0001)
        #expect(KeyboardFollow.done(shown: 700, fromTop: 374, toTop: 678) == 1)
        #expect(KeyboardFollow.done(shown: 360, fromTop: 374, toTop: 678) == 0)
    }

    /// The begin solved from where the keyboard is: the curve's own elapsed time back.
    @Test func theElapsedTimeIsTheCurvesInverse() {
        #expect(KeyboardFollow.elapsed(done: 0, curve: curve, duration: 0.3833) < 0.001)
        for t in [0.016, 0.033, 0.1, 0.2] {
            let done = KeyboardFollow.progress(curve, elapsed: t)
            #expect(abs(KeyboardFollow.elapsed(done: done, curve: curve, duration: 0.3833) - t) < 0.001)
        }
    }
}
