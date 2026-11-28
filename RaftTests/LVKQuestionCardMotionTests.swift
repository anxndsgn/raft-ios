import CoreGraphics
import Testing
@testable import Raft

/// Build 9 qcard review A: a question card that changes size (answered, ended) is drawn at its new
/// size at once and the rows around it slide from where they stood; rows that only come on screen
/// because of the change travel with their neighbour.
@MainActor @Suite struct LVKRowSlideTests {
    private func rect(_ y: CGFloat, _ height: CGFloat) -> CGRect { CGRect(x: 0, y: y, width: 400, height: height) }

    @Test func rowsStartWhereTheyStood() {
        // The card (b) shrank 206 → 147: c rose 59pt.
        let before = ["a": rect(0, 100), "b": rect(100, 206), "c": rect(306, 80)]
        let rows = [("a", rect(0, 100)), ("b", rect(100, 147)), ("c", rect(247, 80))].map { (id: $0.0, now: $0.1) }
        let starts = LVKChatContainer.slideStarts(rows: rows, before: before)
        #expect(starts["a"] == rect(0, 100))
        // The card's box closes from its old height, its top where it was.
        #expect(starts["b"] == rect(100, 206))
        #expect(starts["c"] == rect(306, 80))
    }

    @Test func aRowComingOnScreenMovesWithTheRowAboveIt() {
        // d came on screen under c as the card shrank: drawn from c's bottom edge's start.
        let before = ["b": rect(100, 206), "c": rect(306, 80)]
        let rows = [("b", rect(100, 147)), ("c", rect(247, 80)), ("d", rect(327, 60))].map { (id: $0.0, now: $0.1) }
        let starts = LVKChatContainer.slideStarts(rows: rows, before: before)
        #expect(starts["d"] == rect(386, 60))
    }

    @Test func aRowAboveEverythingKnownMovesWithTheRowBelow() {
        // On the end: the card shrank, the rows above it came down 59pt; x is new on screen.
        let before = ["b": rect(41, 206)]
        let rows = [("x", rect(0, 100)), ("b", rect(100, 147))].map { (id: $0.0, now: $0.1) }
        let starts = LVKChatContainer.slideStarts(rows: rows, before: before)
        #expect(starts["x"] == rect(-59, 100))
        #expect(starts["b"] == rect(41, 206))
    }

    @Test func nothingKnownIsNotSlid() {
        let rows = [("x", rect(0, 100))].map { (id: $0.0, now: $0.1) }
        #expect(LVKChatContainer.slideStarts(rows: rows, before: [:]).isEmpty)
    }

    @Test func aBoxStartsAtTheScreensEdgeNotOffScreen() {
        // The answered card: 500pt tall from 250pt above the screen, now 90pt at 116, the rows
        // below held. Its box closes from the screen's top: 116pt, not 366pt.
        let start = LVKChatContainer.visibleStart(rect(-250, 500), now: rect(116, 90), visibleHeight: 678)
        #expect(start == rect(0, 250))
        // On screen, a long way from its end: from where it stood (the row above slides from
        // there too; no blank band between them).
        #expect(LVKChatContainer.visibleStart(rect(230, 312), now: rect(452, 90), visibleHeight: 678) == rect(230, 312))
        // Its bottom past the screen's bottom: kept to it.
        #expect(LVKChatContainer.visibleStart(rect(300, 600), now: rect(300, 100), visibleHeight: 678) == rect(300, 378))
        // On screen: as it stood.
        #expect(LVKChatContainer.visibleStart(rect(100, 206), now: rect(100, 147), visibleHeight: 678) == rect(100, 206))
    }

    @Test func aRowWhollyOffScreenStartsJustPastTheEdge() {
        #expect(LVKChatContainer.visibleStart(rect(-400, 80), now: rect(20, 80), visibleHeight: 678) == rect(-80, 80))
        #expect(LVKChatContainer.visibleStart(rect(900, 80), now: rect(500, 80), visibleHeight: 678) == rect(678, 80))
        // Still off screen after: not moved past where it ends.
        #expect(LVKChatContainer.visibleStart(rect(-400, 80), now: rect(-200, 80), visibleHeight: 678) == rect(-200, 80))
        #expect(LVKChatContainer.visibleStart(rect(50, 80), now: rect(20, 80), visibleHeight: 678) == rect(50, 80))
    }

    @Test func theSlideKeepsToTheReviewWindow() {
        #expect((0.25...0.4).contains(LVKChatContainer.slideDuration))
        for travel in [CGFloat(10), 44, 90, 120, 222, 600] {
            #expect((0.25...0.4).contains(LVKChatContainer.slideMotion(travel: travel).duration))
        }
    }

    @Test func aLongSlideIsSlowerAndEven() {
        // Short: eased out over 0.3s.
        #expect(LVKChatContainer.slideMotion(travel: 44).duration == 0.3)
        // 222pt (an answered card closing on the end): 0.4s, its steepest part ≤ 1.1× the
        // average — ≤ 20pt a 30fps frame, ≤ 10pt a 60Hz one.
        let long = LVKChatContainer.slideMotion(travel: 222)
        #expect(long.duration == 0.4)
        let c = long.curve.map(Double.init)
        var steepest = 0.0
        var last = (x: 0.0, y: 0.0)
        for i in 1...1000 {
            let t = Double(i) / 1000
            let x = 3 * (1 - t) * (1 - t) * t * c[0] + 3 * (1 - t) * t * t * c[2] + t * t * t
            let y = 3 * (1 - t) * (1 - t) * t * c[1] + 3 * (1 - t) * t * t * c[3] + t * t * t
            if x - last.x > 1e-9 { steepest = max(steepest, (y - last.y) / (x - last.x)) }
            last = (x, y)
        }
        #expect(steepest <= 1.1)
    }
}

/// Build 9 qcard review B: the field's reveal rides the keyboard's rise instead of being sprung
/// after it (one 40pt frame).
@MainActor @Suite struct LVKRevealTimingTests {
    private let motion = LVKKeyboardMotion(began: 10, duration: 0.5, curve: 7)

    @Test func beforeTheKeyboardMovesTheRevealWaitsForItsResize() {
        #expect(LVKChatContainer.revealTiming(keyboardUp: false, motion: nil, lastResize: 0, now: 10) == .withResize)
        // The keyboard's notification came, the list not resized yet.
        #expect(LVKChatContainer.revealTiming(keyboardUp: true, motion: motion, lastResize: 9, now: 10.02) == .withResize)
    }

    @Test func afterTheResizeItGoesOnTheRestOfTheCurve() {
        let timing = LVKChatContainer.revealTiming(keyboardUp: true, motion: motion, lastResize: 10.01, now: 10.1)
        guard case .alongRest(let remaining) = timing else {
            Issue.record("expected alongRest, got \(timing)")
            return
        }
        #expect(abs(remaining - 0.4) < 0.001)
    }

    @Test func withTheKeyboardUpAndStillItIsSprung() {
        #expect(LVKChatContainer.revealTiming(keyboardUp: true, motion: motion, lastResize: 10.01, now: 12) == .spring)
        #expect(LVKChatContainer.revealTiming(keyboardUp: true, motion: nil, lastResize: 0, now: 12) == .spring)
    }

    @Test func theOffsetBringsTheRowBottomAboveTheVisibleBottom() {
        // Row bottom at 900, visible 0…600 + 100 offset: up by 900 + 12 − 700 = 212.
        #expect(LVKChatContainer.revealOffset(rowMaxY: 900, margin: 12, offset: 100, visibleHeight: 600, maxOffset: 2000) == 312)
        // Never past the end.
        #expect(LVKChatContainer.revealOffset(rowMaxY: 900, margin: 12, offset: 100, visibleHeight: 600, maxOffset: 250) == 250)
        // In view already: nothing.
        #expect(LVKChatContainer.revealOffset(rowMaxY: 650, margin: 12, offset: 100, visibleHeight: 600, maxOffset: 2000) == nil)
    }

    @Test func theRevealRidesOnlyTheComposersRise() {
        // Keyboard from off screen (678) to 374: the bar gives up 38 for 8, it rises 274.
        #expect(LVKChatContainer.composerRise(fromTop: 678, toTop: 374, screenHeight: 678, insetChange: 30, done: 0) == 274)
        // Half way already: the half still to come.
        #expect(LVKChatContainer.composerRise(fromTop: 678, toTop: 374, screenHeight: 678, insetChange: 30, done: 0.5) == 137)
        // Already up (a taller keyboard): the bar's inset stays, it rises with the keyboard.
        #expect(LVKChatContainer.composerRise(fromTop: 400, toTop: 374, screenHeight: 678, insetChange: 30, done: 0) == 26)
        // Going down: nothing rides.
        #expect(LVKChatContainer.composerRise(fromTop: 374, toTop: 678, screenHeight: 678, insetChange: 30, done: 0) == 0)
    }

    @Test func aRevealLongerThanTheRiseFinishesAfterIt() {
        let long = LVKChatContainer.revealSplit(total: 423, ride: 274)
        #expect(long.ride == 274 && long.rest == 149)
        let short = LVKChatContainer.revealSplit(total: 126, ride: 274)
        #expect(short.ride == 126 && short.rest == 0)
        let none = LVKChatContainer.revealSplit(total: 0, ride: 274)
        #expect(none.ride == 0 && none.rest == 0)
    }
}
