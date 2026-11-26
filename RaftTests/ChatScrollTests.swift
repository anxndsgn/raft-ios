import CoreGraphics
import Testing
@testable import Raft

/// What a send does to the chat stream: never an edge scroll, held at the end when it is there.
@MainActor
struct SendScrollTests {
    @Test func heldAtTheEndStaysHeld() {
        #expect(SendScroll.action(holdsBottom: true, atBottom: true, overflows: true) == .hold)
        // Held, but the keyboard's inset left the reading a few points off the end.
        #expect(SendScroll.action(holdsBottom: true, atBottom: false, overflows: true) == .hold)
        // At the end, after a scroll that has not come to rest yet.
        #expect(SendScroll.action(holdsBottom: false, atBottom: true, overflows: true) == .hold)
    }

    @Test func awayFromTheEndJumpsToLatest() {
        #expect(SendScroll.action(holdsBottom: false, atBottom: false, overflows: true) == .jump)
    }

    @Test func shortContentDoesNotMove() {
        #expect(SendScroll.action(holdsBottom: false, atBottom: true, overflows: false) == .none)
        #expect(SendScroll.action(holdsBottom: true, atBottom: false, overflows: false) == .none)
    }
}
