import CoreGraphics
import Observation
import Testing
import UIKit
@testable import Raft

@MainActor
struct AgentDMSwipeBackTests {

    // MARK: - BarInsetsCalculator

    @Test func barInsetsPortraitAtRest() {
        let window = CGRect(x: 0, y: 0, width: 402, height: 874)
        let bounds = CGRect(x: 0, y: 0, width: 402, height: 50)
        let input = BarInsetsCalculator.Input(
            bounds: bounds,
            guideFrame: bounds,
            inWindow: CGRect(x: 0, y: 116, width: 402, height: 50),
            windowBounds: window,
            windowSafeArea: UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0),
            isRTL: false,
            navigationBarFrame: CGRect(x: 0, y: 62, width: 402, height: 54),
            isInTransition: false,
            previous: nil
        )

        let result = BarInsetsCalculator.measure(input)
        #expect(result == BarInsets(
            leading: 0,
            trailing: 0,
            windowTop: 62,
            navigationBarTop: 62,
            navigationBarBottom: 116,
            originY: 116
        ))
    }

    @Test func barInsetsLandscapeNotchAndRoundedCorners() {
        let window = CGRect(x: 0, y: 0, width: 874, height: 402)
        let bounds = CGRect(x: 0, y: 0, width: 874, height: 50)
        // Rounded display corner guide narrower than safe area on right (80pt vs 62pt).
        let guide = CGRect(x: 62, y: 0, width: 874 - 62 - 80, height: 50)
        let input = BarInsetsCalculator.Input(
            bounds: bounds,
            guideFrame: guide,
            inWindow: CGRect(x: 0, y: 0, width: 874, height: 50),
            windowBounds: window,
            windowSafeArea: UIEdgeInsets(top: 0, left: 62, bottom: 21, right: 62),
            isRTL: false,
            navigationBarFrame: CGRect(x: 0, y: 0, width: 874, height: 44),
            isInTransition: false,
            previous: nil
        )

        let result = BarInsetsCalculator.measure(input)
        #expect(result?.leading == 62)
        #expect(result?.trailing == 80)
    }

    @Test func barInsetsDuoFoldedVerticalBarRespectsOverlapAndRTL() {
        let window = CGRect(x: 0, y: 0, width: 402, height: 700)
        let safe = UIEdgeInsets(top: 24, left: 0, bottom: 24, right: 68)

        // Compact TopTitleBlock inside safe area (does not overlap the 68pt vertical bar):
        let compactBounds = CGRect(x: 0, y: 0, width: 334, height: 1)
        let compact = BarInsetsCalculator.measure(.init(
            bounds: compactBounds,
            guideFrame: compactBounds,
            inWindow: CGRect(x: 0, y: 82, width: 334, height: 1),
            windowBounds: window,
            windowSafeArea: safe,
            isRTL: false,
            navigationBarFrame: CGRect(x: 0, y: 24, width: 334, height: 58),
            isInTransition: false,
            previous: nil
        ))
        #expect(compact?.leading == 0)
        #expect(compact?.trailing == 0)
        #expect(compact?.navigationBarBottom == 82)

        // Full-width bar ignoring horizontal safe area overlaps the 68pt vertical bar:
        let fullBounds = CGRect(x: 0, y: 0, width: 402, height: 50)
        let fullLTR = BarInsetsCalculator.measure(.init(
            bounds: fullBounds,
            guideFrame: fullBounds,
            inWindow: CGRect(x: 0, y: 24, width: 402, height: 50),
            windowBounds: window,
            windowSafeArea: safe,
            isRTL: false,
            navigationBarFrame: nil,
            isInTransition: false,
            previous: nil
        ))
        #expect(fullLTR?.leading == 0)
        #expect(fullLTR?.trailing == 68)

        let fullRTL = BarInsetsCalculator.measure(.init(
            bounds: fullBounds,
            guideFrame: fullBounds,
            inWindow: CGRect(x: 0, y: 24, width: 402, height: 50),
            windowBounds: window,
            windowSafeArea: safe,
            isRTL: true,
            navigationBarFrame: nil,
            isInTransition: false,
            previous: nil
        ))
        #expect(fullRTL?.leading == 68)
        #expect(fullRTL?.trailing == 0)
    }

    @Test func barInsetsIgnoresUnlaidOutZeroGuideFrame() {
        let window = CGRect(x: 0, y: 0, width: 402, height: 874)
        let bounds = CGRect(x: 0, y: 0, width: 402, height: 50)
        let sides = BarInsetsCalculator.sideInsets(
            bounds: bounds,
            guideFrame: .zero,
            inWindow: CGRect(x: 0, y: 62, width: 402, height: 50),
            windowBounds: window,
            windowSafeArea: UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0)
        )
        #expect(sides.left == 0)
        #expect(sides.right == 0)
    }

    @Test func barInsetsSuppressesOffscreenRightwardSwipeDisplacement() {
        let window = CGRect(x: 0, y: 0, width: 402, height: 874)
        let bounds = CGRect(x: 0, y: 0, width: 402, height: 50)
        let settled = BarInsets(leading: 0, trailing: 0, windowTop: 62, navigationBarTop: 62, navigationBarBottom: 116, originY: 116)

        for dx in [CGFloat(20), 120, 220, 355, 447] {
            let inWindow = CGRect(x: dx, y: 116, width: 402, height: 50)
            #expect(BarInsetsCalculator.isHorizontallyDisplaced(inWindow: inWindow, windowBounds: window))

            // Even without a transition coordinator, horizontal displacement must skip updates.
            let measured = BarInsetsCalculator.measure(.init(
                bounds: bounds,
                guideFrame: bounds,
                inWindow: inWindow,
                windowBounds: window,
                windowSafeArea: UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0),
                isRTL: false,
                navigationBarFrame: CGRect(x: 0, y: 62, width: 402, height: 54),
                isInTransition: false,
                previous: settled
            ))
            #expect(measured == nil)

            // Direct side-inset math must never convert rightward swipe offset into right padding.
            let sides = BarInsetsCalculator.sideInsets(
                bounds: bounds,
                guideFrame: bounds,
                inWindow: inWindow,
                windowBounds: window,
                windowSafeArea: UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0)
            )
            #expect(sides.left == 0)
            #expect(sides.right == 0)
        }
    }

    @Test func barInsetsSuppressesOffscreenLeftwardSwipeDisplacement() {
        let window = CGRect(x: 0, y: 0, width: 402, height: 874)
        let bounds = CGRect(x: 0, y: 0, width: 402, height: 50)
        let settled = BarInsets(leading: 0, trailing: 0, windowTop: 62, navigationBarTop: 62, navigationBarBottom: 116, originY: 116)
        let inWindow = CGRect(x: -140, y: 116, width: 402, height: 50)

        #expect(BarInsetsCalculator.isHorizontallyDisplaced(inWindow: inWindow, windowBounds: window))
        let measured = BarInsetsCalculator.measure(.init(
            bounds: bounds,
            guideFrame: bounds,
            inWindow: inWindow,
            windowBounds: window,
            windowSafeArea: UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0),
            isRTL: false,
            navigationBarFrame: CGRect(x: 0, y: 62, width: 402, height: 54),
            isInTransition: false,
            previous: settled
        ))
        #expect(measured == nil)

        let sides = BarInsetsCalculator.sideInsets(
            bounds: bounds,
            guideFrame: bounds,
            inWindow: inWindow,
            windowBounds: window,
            windowSafeArea: UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0)
        )
        #expect(sides.left == 0)
        #expect(sides.right == 0)
    }

    @Test func barInsetsSuppressesUpdateDuringActiveTransitionEvenWithinWindowBounds() {
        let window = CGRect(x: 0, y: 0, width: 402, height: 700)
        let compactBounds = CGRect(x: 0, y: 0, width: 334, height: 1)
        let settled = BarInsets(leading: 0, trailing: 0, windowTop: 24, navigationBarTop: 24, navigationBarBottom: 82, originY: 82)

        // Small 20pt rightward drag in Duo folded compact mode: maxX (354) is still <= 402,
        // so `isInTransition` must suppress updates from the first pixel of the gesture.
        let measured = BarInsetsCalculator.measure(.init(
            bounds: compactBounds,
            guideFrame: compactBounds,
            inWindow: CGRect(x: 20, y: 82, width: 334, height: 1),
            windowBounds: window,
            windowSafeArea: UIEdgeInsets(top: 24, left: 0, bottom: 24, right: 68),
            isRTL: false,
            navigationBarFrame: CGRect(x: 0, y: 24, width: 334, height: 58),
            isInTransition: true,
            previous: settled
        ))
        #expect(measured == nil)
    }

    @Test func barInsetsInitialPushProvidesAccurateVerticalInsetsWithoutSwipePadding() {
        let window = CGRect(x: 0, y: 0, width: 402, height: 874)
        let bounds = CGRect(x: 0, y: 0, width: 402, height: 50)

        // Incoming push starts off-screen right at x=402 with `previous == nil`:
        let measured = BarInsetsCalculator.measure(.init(
            bounds: bounds,
            guideFrame: bounds,
            inWindow: CGRect(x: 402, y: 116, width: 402, height: 50),
            windowBounds: window,
            windowSafeArea: UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0),
            isRTL: false,
            navigationBarFrame: CGRect(x: 0, y: 62, width: 402, height: 54),
            isInTransition: true,
            previous: nil
        ))
        #expect(measured == BarInsets(
            leading: 0,
            trailing: 0,
            windowTop: 62,
            navigationBarTop: 62,
            navigationBarBottom: 116,
            originY: 116
        ))
    }

    // MARK: - WindowFrameReader Filtering

    @Test func windowFrameReaderSuppressesTransitionAndDisplacedFrames() {
        let window = CGRect(x: 0, y: 0, width: 402, height: 874)
        let settledRaw = CGRect(x: 120.2, y: 102.3, width: 162.4, height: 42.6)

        // Normal resting measurement is half-point rounded.
        let normal = WindowFrameReader.measuredFrame(raw: settledRaw, windowBounds: window, isInTransition: false)
        #expect(normal == CGRect(x: 120, y: 102.5, width: 162.5, height: 42.5))

        // Mid-transition measurement is suppressed.
        #expect(WindowFrameReader.measuredFrame(raw: settledRaw, windowBounds: window, isInTransition: true) == nil)

        // Off-screen rightward or leftward swipe displacement is suppressed.
        let swipedRight = CGRect(x: 310, y: 102, width: 162, height: 42)
        #expect(WindowFrameReader.measuredFrame(raw: swipedRight, windowBounds: window, isInTransition: false) == nil)

        let swipedLeft = CGRect(x: -40, y: 102, width: 162, height: 42)
        #expect(WindowFrameReader.measuredFrame(raw: swipedLeft, windowBounds: window, isInTransition: false) == nil)

        // Empty rects are rejected.
        #expect(WindowFrameReader.measuredFrame(raw: .zero, windowBounds: window, isInTransition: false) == nil)
    }

    // MARK: - DMActivityAnchor State Isolation

    private final class SendableCounter: @unchecked Sendable {
        var count = 0
        func increment() { count += 1 }
    }

    @Test func dmActivityAnchorIsolatesUpdatesFromNonReadersAndDeduplicates() {
        let anchor = DMActivityAnchor()

        // Simulates ChatView.body: holds/passes the anchor reference without reading `capsuleFrame`.
        let nonReaderInvalidations = SendableCounter()
        withObservationTracking {
            _ = ObjectIdentifier(anchor)
        } onChange: {
            nonReaderInvalidations.increment()
        }

        // Simulates expanded DMActivityCardOverlay: reads `capsuleFrame`.
        let readerInvalidations = SendableCounter()
        withObservationTracking {
            _ = anchor.capsuleFrame
        } onChange: {
            readerInvalidations.increment()
        }

        let rect = CGRect(x: 120, y: 102, width: 162, height: 42)
        anchor.updateCapsuleFrame(rect)

        #expect(anchor.capsuleFrame == rect)
        #expect(nonReaderInvalidations.count == 0)
        #expect(readerInvalidations.count == 1)

        // Identical frame update must not trigger another invalidation.
        let duplicateInvalidations = SendableCounter()
        withObservationTracking {
            _ = anchor.capsuleFrame
        } onChange: {
            duplicateInvalidations.increment()
        }
        anchor.updateCapsuleFrame(rect)
        #expect(duplicateInvalidations.count == 0)

        // Invalidation clears frame cleanly (e.g. orientation/fold change while collapsed).
        anchor.invalidate()
        #expect(anchor.capsuleFrame == .zero)
    }

    // MARK: - TopTitleSlot Transition Suppression

    @Test func topTitleSlotSuppressesUpdatesDuringSwipeBackTransition() {
        let slot = TopTitleSlot()
        var transitioning = false
        slot.transitionOverride = { transitioning }

        // Initial resting placement:
        slot.updateOverlayOrigin(.zero)
        slot.updateTitleFrame(CGRect(x: 96, y: 24, width: 142, height: 80))
        #expect(slot.localFrame == CGRect(x: 96, y: 24, width: 142, height: 80))

        // Track observation invalidations while swiping back:
        let invalidations = SendableCounter()
        withObservationTracking {
            _ = slot.localFrame
        } onChange: {
            invalidations.increment()
        }

        transitioning = true
        for dx in stride(from: CGFloat(10), through: 350, by: 20) {
            slot.updateOverlayOrigin(CGPoint(x: dx, y: 0))
            slot.updateTitleFrame(CGRect(x: 96 + dx, y: 24, width: 142, height: 80))
        }
        #expect(invalidations.count == 0)
        #expect(slot.localFrame == CGRect(x: 96, y: 24, width: 142, height: 80))

        // Cancelled swipe-back returns to rest at x=0 -> still exact, 0 spurious invalidations.
        transitioning = false
        slot.updateOverlayOrigin(.zero)
        slot.updateTitleFrame(CGRect(x: 96, y: 24, width: 142, height: 80))
        #expect(invalidations.count == 0)
        #expect(slot.localFrame == CGRect(x: 96, y: 24, width: 142, height: 80))
    }

    @Test func topTitleSlotAllowsInitialPlacementDuringPushTransition() {
        let slot = TopTitleSlot()
        var transitioning = true
        slot.transitionOverride = { transitioning }

        // Incoming push from x=402: localFrame is nil, so initial relative frame is computed.
        slot.updateOverlayOrigin(CGPoint(x: 402, y: 0))
        slot.updateTitleFrame(CGRect(x: 498, y: 24, width: 142, height: 80))
        #expect(slot.localFrame == CGRect(x: 96, y: 24, width: 142, height: 80))

        // Subsequent mid-push frames are suppressed.
        let midPushInvalidations = SendableCounter()
        withObservationTracking {
            _ = slot.localFrame
        } onChange: {
            midPushInvalidations.increment()
        }
        slot.updateOverlayOrigin(CGPoint(x: 200, y: 0))
        slot.updateTitleFrame(CGRect(x: 296, y: 24, width: 142, height: 80))
        #expect(midPushInvalidations.count == 0)

        // Settled at rest after push ends:
        transitioning = false
        slot.updateOverlayOrigin(.zero)
        slot.updateTitleFrame(CGRect(x: 96, y: 24, width: 142, height: 80))
        #expect(midPushInvalidations.count == 0)
        #expect(slot.localFrame == CGRect(x: 96, y: 24, width: 142, height: 80))
    }

    // MARK: - BarOriginState & Pre-Attach Push Regression (iPhone 18 Pro Max)

    @Test func barOriginRejectsNegativePreAttachDuringPushAndAcceptsRealOrigin() {
        var state = BarOriginState()
        let windowHeight: CGFloat = 956

        // Frame 1 of push on iPhone 18 Pro Max: SwiftUI reports -windowHeight / 2 (-478) before
        // the view settles into the window coordinate space. Must NOT poison `origin`.
        let acceptedPreAttach = state.receive(-478, isTransitioning: true, windowHeight: windowHeight)
        #expect(!acceptedPreAttach)
        #expect(state.origin == nil)
        #expect(state.pending == nil)

        // Frame 2 (21ms later, still mid-push): SwiftUI reports real safe-area bar minY (116).
        // Because `origin` is still nil, it is accepted immediately during the push.
        let acceptedReal = state.receive(116, isTransitioning: true, windowHeight: windowHeight)
        #expect(acceptedReal)
        #expect(state.origin == 116)
        #expect(state.pending == nil)

        // Resulting top padding under horizontal navBarTop=62 is -54 (avatar at y=68), never +540.
        #expect(62 - (state.origin ?? 20) == -54)
    }

    @Test func barOriginBuffersMidTransitionChangeAndFlushesOnSettle() {
        var state = BarOriginState()

        // First valid value during push:
        let first = state.receive(62, isTransitioning: true, windowHeight: 956)
        #expect(first)
        #expect(state.origin == 62)

        // Second valid value arrives while still transitioning (e.g. nav bar settles to 116):
        // buffered without mutating `origin` during the transition.
        let deferred = state.receive(116, isTransitioning: true, windowHeight: 956)
        #expect(!deferred)
        #expect(state.origin == 62)
        #expect(state.pending == 116)

        // Flushing while still transitioning does nothing:
        let flushedWhileActive = state.flushPending(isTransitioning: true, windowHeight: 956)
        #expect(!flushedWhileActive)
        #expect(state.origin == 62)

        // Once the transition finishes, pending value is applied so origin is never stuck stale:
        let flushedAtRest = state.flushPending(isTransitioning: false, windowHeight: 956)
        #expect(flushedAtRest)
        #expect(state.origin == 116)
        #expect(state.pending == nil)
    }

    @Test func barOriginSuppressesSwipeBackAndAvoidsRedrawOnCancel() {
        var state = BarOriginState()
        let initial = state.receive(116, isTransitioning: false, windowHeight: 956)
        #expect(initial)

        // Mid swipe-back jitter does not mutate `origin`:
        let mid1 = state.receive(82, isTransitioning: true, windowHeight: 956)
        let mid2 = state.receive(116, isTransitioning: true, windowHeight: 956)
        #expect(!mid1)
        #expect(!mid2)
        #expect(state.origin == 116)

        // Cancelled swipe-back settles back to 116 -> flush returns false (0 redraws):
        let flushed = state.flushPending(isTransitioning: false, windowHeight: 956)
        #expect(!flushed)
        #expect(state.origin == 116)
    }

    @Test func barOriginValidatesRangeAndAllowsZeroForLandscape() {
        var state = BarOriginState()
        let r1 = state.receive(-.infinity, isTransitioning: false, windowHeight: 956)
        let r2 = state.receive(.infinity, isTransitioning: false, windowHeight: 956)
        let r3 = state.receive(.nan, isTransitioning: false, windowHeight: 956)
        let r4 = state.receive(-1, isTransitioning: false, windowHeight: 956)
        let r5 = state.receive(956, isTransitioning: false, windowHeight: 956)
        #expect(!r1 && !r2 && !r3 && !r4 && !r5)
        #expect(state.origin == nil)

        // 0 is valid (e.g. landscape / no top safe area):
        let zeroAccepted = state.receive(0, isTransitioning: false, windowHeight: 440)
        #expect(zeroAccepted)
        #expect(state.origin == 0)

        // Duo folded scroll changes minY from 82 -> 24 when at rest:
        let atTop = state.receive(82, isTransitioning: false, windowHeight: 700)
        #expect(atTop)
        #expect(state.origin == 82)
        let scrolled = state.receive(24, isTransitioning: false, windowHeight: 700)
        #expect(scrolled)
        #expect(state.origin == 24)
    }

    @Test func barInsetsRejectsNegativePreAttachVerticalOrigin() {
        let window = CGRect(x: 0, y: 0, width: 440, height: 956)
        let bounds = CGRect(x: 0, y: 0, width: 440, height: 50)
        let measured = BarInsetsCalculator.measure(.init(
            bounds: bounds,
            guideFrame: bounds,
            inWindow: CGRect(x: 440, y: -478, width: 440, height: 50),
            windowBounds: window,
            windowSafeArea: UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0),
            isRTL: false,
            navigationBarFrame: CGRect(x: 0, y: 62, width: 440, height: 54),
            isInTransition: true,
            previous: nil
        ))
        #expect(measured == nil)
    }

    @Test func topTitleSlotRejectsNegativePreAttachAndFlushesDeferredPushUpdate() {
        let slot = TopTitleSlot()
        var transitioning = true
        slot.transitionOverride = { transitioning }

        // Pre-attach bogus negative y frames must be ignored completely:
        slot.updateOverlayOrigin(CGPoint(x: 402, y: -350))
        slot.updateTitleFrame(CGRect(x: 498, y: -350, width: 142, height: 80))
        #expect(slot.localFrame == nil)

        // Real frames arrive during push (initially before lift at y=82):
        slot.updateOverlayOrigin(CGPoint(x: 402, y: 0))
        slot.updateTitleFrame(CGRect(x: 498, y: 82, width: 142, height: 80))
        #expect(slot.localFrame == CGRect(x: 96, y: 82, width: 142, height: 80))

        // Mid-push, TopTitleBlock lifts to y=24: deferred without mid-transition redraw:
        let midPushInvalidations = SendableCounter()
        withObservationTracking {
            _ = slot.localFrame
        } onChange: {
            midPushInvalidations.increment()
        }
        slot.updateTitleFrame(CGRect(x: 498, y: 24, width: 142, height: 80))
        #expect(midPushInvalidations.count == 0)
        #expect(slot.localFrame == CGRect(x: 96, y: 82, width: 142, height: 80))

        // When transition settles, deferred frame flushes cleanly to y=24:
        transitioning = false
        slot.flushPendingAfterTransition()
        #expect(slot.localFrame == CGRect(x: 96, y: 24, width: 142, height: 80))
    }
}
