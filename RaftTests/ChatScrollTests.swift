import Foundation
import CoreGraphics
import Testing
@testable import Raft

/// What a send does to the chat stream (build 6 §3): held when pinned, on S within a screen and
/// a half, else put on the end at once.
@MainActor
struct SendScrollTests {
    @Test func pinnedStaysHeld() {
        #expect(SendScroll.action(pinned: true, distance: 0, visible: 600, overflows: true) == .hold)
        // Held, but the keyboard's inset left the reading off the end.
        #expect(SendScroll.action(pinned: true, distance: 2000, visible: 600, overflows: true) == .hold)
    }

    @Test func withinAScreenAndAHalfScrollsSmoothly() {
        #expect(SendScroll.action(pinned: false, distance: 100, visible: 600, overflows: true) == .smooth)
        #expect(SendScroll.action(pinned: false, distance: 900, visible: 600, overflows: true) == .smooth)
    }

    @Test func furtherJumpsWithoutAnimation() {
        #expect(SendScroll.action(pinned: false, distance: 901, visible: 600, overflows: true) == .jump)
    }

    @Test func shortContentDoesNotMove() {
        #expect(SendScroll.action(pinned: false, distance: 0, visible: 600, overflows: false) == .none)
        #expect(SendScroll.action(pinned: true, distance: 0, visible: 600, overflows: false) == .none)
    }
}

/// "Pinned to the bottom" (build 6 §2): the last message's bottom within 44pt of the composer's top.
@MainActor
struct BottomPinTests {
    @Test func onTheEndIsPinned() {
        // The end 12pt above the composer.
        #expect(BottomPin.isPinned(top: 500, endTop: 500, overflows: true))
        // Past the end (a bounce).
        #expect(BottomPin.isPinned(top: 520, endTop: 500, overflows: true))
    }

    @Test func upTo44PointsUnderTheComposerIsPinned() {
        // Scrolled up 56pt: the last message's bottom is 44pt under the composer's top.
        #expect(BottomPin.isPinned(top: 444, endTop: 500, overflows: true))
        #expect(!BottomPin.isPinned(top: 443, endTop: 500, overflows: true))
    }

    @Test func shortContentIsPinned() {
        #expect(BottomPin.isPinned(top: 0, endTop: 900, overflows: false))
    }
}

/// The jump-to-latest count (build 6 §2): others' messages after the stream stopped being pinned.
@MainActor
struct NewArrivalsTests {
    private func message(_ id: String, _ seq: Int64, sender: String) -> Message {
        makeMessage(messageJSON(id: id, seq: seq, senderId: sender, senderType: sender == "me" ? "user" : "agent"))
    }

    @Test func countsOthersAfterTheSeq() {
        let messages = [message("a", 1, sender: "luke"), message("b", 2, sender: "me"), message("c", 3, sender: "luke"), message("d", 4, sender: "eva")]
        #expect(NewArrivals.count(messages, after: 1, currentUserId: "me") == 2)
        #expect(NewArrivals.count(messages, after: 4, currentUserId: "me") == 0)
        #expect(NewArrivals.count(messages, after: nil, currentUserId: "me") == 0)
    }
}

/// The typing row and its reply (build 6 §6): the reply takes the typing row's id.
@MainActor
struct TypingHandoffTests {
    @Test func aReplyTakesItsTypingRowsId() throws {
        let handoff = TypingHandoff()
        handoff.update(typing: [], messages: [("m:1", nil)])
        #expect(handoff.slots.isEmpty)
        handoff.update(typing: ["luke"], messages: [("m:1", nil)])
        let slot = try #require(handoff.slots.first)
        #expect(slot.agentId == "luke")
        #expect(TypingHandoff.isTypingId(slot.id))
        // The reply arrives as the typing ends (one store change).
        handoff.update(typing: [], messages: [("m:1", nil), ("m:2", "luke")])
        #expect(handoff.slots.isEmpty)
        #expect(handoff.id(for: "m:2") == slot.id)
        #expect(handoff.id(for: "m:1") == "m:1")
        // Kept for the row's life, as later messages arrive.
        handoff.update(typing: [], messages: [("m:1", nil), ("m:2", "luke"), ("m:3", nil)])
        #expect(handoff.id(for: "m:2") == slot.id)
    }

    @Test func aTypingRowEndingWithoutAReplyGoes() {
        let handoff = TypingHandoff()
        handoff.update(typing: ["luke"], messages: [("m:1", nil)])
        handoff.update(typing: [], messages: [("m:1", nil)])
        #expect(handoff.slots.isEmpty)
        handoff.update(typing: [], messages: [("m:1", nil), ("m:2", "luke")])
        #expect(handoff.id(for: "m:2") == "m:2")
    }

    @Test func eachAgentHasItsRowAndANewTypingANewId() throws {
        let handoff = TypingHandoff()
        handoff.update(typing: ["luke", "eva"], messages: [])
        #expect(handoff.slots.map(\.agentId) == ["luke", "eva"])
        let eva = try #require(handoff.slots.last)
        handoff.update(typing: ["eva"], messages: [("m:5", "luke")])
        #expect(handoff.slots == [eva])
        handoff.update(typing: [], messages: [("m:5", "luke")])
        handoff.update(typing: ["luke"], messages: [("m:5", "luke")])
        let again = try #require(handoff.slots.first)
        #expect(again.id != handoff.id(for: "m:5"))
    }

    @Test func streamItemsPutTheTypingRowsLast() {
        let handoff = TypingHandoff()
        handoff.update(typing: ["luke"], messages: [])
        let entries = [ChatEntry(id: "d:1", kind: .date("Today"))]
        let items = StreamItem.items(entries, handoff: handoff)
        #expect(items.map(\.id) == ["d:1", handoff.slots[0].id])
        #expect(items.last?.slot != nil)
    }
}

/// Streamed text, at most 10 updates a second (build 6 §6).
struct UpdateThrottleTests {
    @Test func secondUpdateWithinATenthWaits() throws {
        var throttle = UpdateThrottle()
        let start = Date(timeIntervalSince1970: 0)
        let first = throttle.admit("m", at: start)
        #expect(first == nil)
        let admitted = throttle.admit("m", at: start.addingTimeInterval(0.04))
        let wait = try #require(admitted)
        #expect(abs(wait - 0.06) < 0.0001)
        let other = throttle.admit("other", at: start.addingTimeInterval(0.04))
        #expect(other == nil)
        let later = throttle.admit("m", at: start.addingTimeInterval(0.1))
        #expect(later == nil)
    }
}

/// One target for the held end (`EndHold`): the Duo composer freeze's geometry replayed (visible
/// 166pt, content 1778pt, the end's offset 1611.3). The scroll view resolved the offset request
/// 94pt past the end (1705.3); a by-id re-anchor put it 12pt short (1599.3); asked again and
/// again, the two never agreed.
@MainActor
struct EndHoldTests {
    /// The scroll view as it behaved in the trace: an offset request for the end, from anywhere
    /// but the end, lands 94pt past it; the last row by id lands 12pt short.
    struct DuoScrollView {
        static let target: CGFloat = 1611.33
        var top: CGFloat = 1705.33
        var requests = 0

        mutating func apply(_ correction: EndHold.Correction) {
            requests += 1
            switch correction {
            case .offset(let y): top = abs(y - Self.target) < 0.5 ? 1705.33 : y
            case .lastRow: top = 1599.33
            }
        }
    }

    @Test func theHoldAndTheSettleDoNotFightOverTheEnd() {
        var view = DuoScrollView()
        var hold = EndHold()
        let visible: CGFloat = 166, maxTop: CGFloat = 1778 - 166
        // Every layout pass: the hold, then (resting past the end) the settle; both on the end's
        // offset. Before, the settle was a by-id re-anchor here and this never ended.
        for _ in 0..<100 {
            if let correction = hold.correction(top: view.top, target: DuoScrollView.target) { view.apply(correction) }
            if view.top > maxTop + visible / 2, hold.mayRequest(top: view.top, target: DuoScrollView.target) {
                view.apply(.offset(DuoScrollView.target))
            }
        }
        #expect(view.requests <= 2)
    }

    @Test func aRequestThatLandsIsNotRepeated() {
        var hold = EndHold()
        #expect(hold.correction(top: 1683, target: 1611) == .offset(1611))
        #expect(hold.correction(top: 1611, target: 1611) == nil)
        // Moved off again (the keyboard, an arrival): held again.
        #expect(hold.correction(top: 1640, target: 1611) == .offset(1611))
    }

    @Test func anUnreachableTargetIsAskedOnceFromEachPlace() {
        var hold = EndHold()
        #expect(hold.correction(top: 1683, target: 1611) == .offset(1611))
        // It landed past the end: asked once from there, then not again.
        #expect(hold.correction(top: 1705, target: 1611) == .offset(1611))
        #expect(hold.correction(top: 1705, target: 1611) == nil)
        #expect(hold.correction(top: 1683, target: 1611) == nil)
        #expect(hold.mayRequest(top: 1705, target: 1611) == false)
        // The end moved (a new row): asked for.
        #expect(hold.correction(top: 1705, target: 1660) == .offset(1660))
    }

    /// Two places the scroll view alternates between, neither the target: the asks stop.
    @Test func anAlternationEnds() {
        var hold = EndHold()
        var top: CGFloat = 1705
        var asks = 0
        for _ in 0..<20 {
            if hold.correction(top: top, target: 1611) != nil { asks += 1 }
            top = top == 1705 ? 1599 : 1705
        }
        #expect(asks == 2)
    }

    /// The reply that grew under a pinned stream (build 6 §6, preview trace): a request for the
    /// stale end (1992) landed after the one for the new end (2060.7) was made. The reading where
    /// the stale one landed is not taken for where the new one did: the new end is asked again.
    @Test func aReadingFromAnEarlierRequestDoesNotStopTheHold() {
        var hold = EndHold()
        #expect(hold.correction(top: 2061, target: 1992) == .offset(1992))
        #expect(hold.correction(top: 2140, target: 2060.7) == .offset(2060.7))
        #expect(hold.correction(top: 1992, target: 2060.7) == .offset(2060.7))
        #expect(hold.correction(top: 2060.7, target: 2060.7) == nil)
    }

    @Test func theLastRowIsAskedForOnceWhileTheEndIsNotLaidOut() {
        var hold = EndHold()
        #expect(hold.correction(top: 0, target: nil) == .lastRow)
        #expect(hold.correction(top: 300, target: nil) == nil)
        #expect(hold.correction(top: 300, target: 900) == .offset(900))
    }
}

/// What the pinned stream follows on S (`StreamFollow`, build 6 §6).
struct StreamFollowTests {
    @Test func aReplyGrowingUnderThePinnedStreamIsFollowed() {
        // The preview trace: the typing row's place grew into a three-line reply.
        #expect(StreamFollow.growth(old: 2702, new: 2770, visible: 722, motion: true, pinned: true) == 68)
    }

    @Test func notPinnedOrNotAMotionIsNotFollowed() {
        #expect(StreamFollow.growth(old: 2702, new: 2770, visible: 722, motion: true, pinned: false) == nil)
        // Estimates settling, a load above: no stream motion.
        #expect(StreamFollow.growth(old: 2702, new: 2770, visible: 722, motion: false, pinned: true) == nil)
    }

    @Test func shrinkingOrAScreenOrMoreIsNotFollowed() {
        #expect(StreamFollow.growth(old: 2770, new: 2702, visible: 722, motion: true, pinned: true) == nil)
        #expect(StreamFollow.growth(old: 2000, new: 2800, visible: 722, motion: true, pinned: true) == nil)
    }
}

/// The jump-to-latest button (send-flow b6 #14): gone on the frame a jump lands on the end, on a
/// short fade, also with messages still counted as unseen.
@MainActor
struct JumpToLatestTests {
    @Test func shownFarFromTheEndOrOnAnOlderPage() {
        #expect(JumpToLatest.isShown(farFromEnd: true, detached: false, unseen: 0, atEnd: false, landing: false, loaded: true))
        #expect(JumpToLatest.isShown(farFromEnd: false, detached: true, unseen: 0, atEnd: true, landing: false, loaded: true))
        #expect(!JumpToLatest.isShown(farFromEnd: false, detached: false, unseen: 0, atEnd: false, landing: false, loaded: true))
    }

    @Test func unseenMessagesKeepItOnlyUntilTheEndIsReached() {
        #expect(JumpToLatest.isShown(farFromEnd: false, detached: false, unseen: 2, atEnd: false, landing: false, loaded: true))
        // Landed on the end: hidden in that frame, before the hold takes the stream again.
        #expect(!JumpToLatest.isShown(farFromEnd: false, detached: false, unseen: 2, atEnd: true, landing: false, loaded: true))
    }

    @Test func neverWhileLandingOrLoading() {
        #expect(!JumpToLatest.isShown(farFromEnd: true, detached: true, unseen: 3, atEnd: false, landing: true, loaded: true))
        #expect(!JumpToLatest.isShown(farFromEnd: true, detached: true, unseen: 3, atEnd: false, landing: false, loaded: false))
    }

    @Test func itsOwnJumpKeepsItUntilTheStreamHasLanded() {
        // Within a screen of the end the jump's scroll is still running: still shown.
        #expect(JumpToLatest.isShown(farFromEnd: false, detached: false, unseen: 0, atEnd: false, landing: false, loaded: true, jumping: true, landed: false))
        // Landed: gone in that frame, whatever else holds it.
        #expect(!JumpToLatest.isShown(farFromEnd: true, detached: false, unseen: 2, atEnd: false, landing: false, loaded: true, jumping: true, landed: true))
        #expect(JumpToLatest.hasLanded(distanceToEnd: 3))
        #expect(JumpToLatest.hasLanded(distanceToEnd: -20))
        #expect(!JumpToLatest.hasLanded(distanceToEnd: 9))
    }

    @Test func hidesOnAShortFadeAndShowsOnTheSpring() {
        #expect(JumpToLatest.animation(shown: false) == .easeOut(duration: 0.15))
        #expect(JumpToLatest.animation(shown: true) == JumpToLatest.showAnimation)
    }
}

/// A pinned send's lift (`SendLift`, build 6 send fix): the stream rises once, by what puts the
/// new row's end 12pt above the composer's final top, whatever the composer did meanwhile.
struct SendLiftTests {
    @Test func aTwoLineComposerLiftsByTheRowLessWhatTheComposerGaveBack() {
        // Duo trace: a two-line composer (top 264) collapsing to one line (284).
        let start = SendLift.Start(top: 1490, visible: 170, barTop: 264)
        #expect(SendLift.lift(endContent: 1691, barTop: 284, from: start) == 23)
        // Measured against the composer as it stood, the lift would be 20pt too much (the dip).
        #expect(SendLift.lift(endContent: 1691, barTop: 264, from: start) == 43)
    }

    @Test func anImageSendLiftsAboveTheComposerItsPreviewLeft() {
        let start = SendLift.Start(top: 1922, visible: 100, barTop: 194)
        #expect(abs(SendLift.lift(endContent: 2220.5, barTop: 284, from: start) - 120.5) < 0.001)
    }

    @Test func shortContentStaysAtTheTop() {
        let start = SendLift.Start(top: 0, visible: 600, barTop: 700)
        #expect(SendLift.lift(endContent: 300, barTop: 700, from: start) == 0)
        // Scrolled further than the end needs: the lift is negative, down onto the end.
        let scrolled = SendLift.Start(top: 100, visible: 600, barTop: 700)
        #expect(SendLift.lift(endContent: 650, barTop: 700, from: scrolled) == -38)
    }

    @Test func theCommitWaitsForTheComposersHeight() {
        let start = SendLift.Start(top: 1922, visible: 100, barTop: 194)
        #expect(SendLift.barSettled(visible: 190, barTop: 284, from: start))
        #expect(SendLift.barSettled(visible: 189.7, barTop: 284, from: start))
        #expect(!SendLift.barSettled(visible: 187.25, barTop: 284, from: start))
    }
}

/// A jump to the end (far-up send, jump to latest) asks for the stream's tail by id: it lands on
/// the hold's own target in the jump's frame, with nothing left for the hold to move (build 6
/// send fix: the last row by id landed 12pt short and the hold moved it the next frame).
struct StreamTailTests {
    @Test func theTailLandsOnTheHoldTarget() {
        // Duo far-up send: the end at 2310.1 in the content, 190pt visible.
        #expect(BottomPin.tailLandingTop(endContent: 2310.1, visible: 190) == BottomPin.endTop(endContent: 2310.1, visible: 190))
        // Duo jump to latest, keyboard down.
        #expect(BottomPin.tailLandingTop(endContent: 2401, visible: 498) == 1915)
        #expect(BottomPin.endTop(endContent: 2401, visible: 498) == 1915)
    }

    @Test func theLastRowLandedAGapShort() {
        // Its bottom on the visible bottom: the end the gap short of the hold's target.
        let lastRowTop: CGFloat = 2401 - 498
        #expect(BottomPin.endTop(endContent: 2401, visible: 498) - lastRowTop == BottomPin.gap)
    }

    @Test func shortContentStaysAtTheTop() {
        #expect(BottomPin.endTop(endContent: 300, visible: 600) == 0)
        #expect(BottomPin.tailLandingTop(endContent: 300, visible: 600) == 0)
    }
}
