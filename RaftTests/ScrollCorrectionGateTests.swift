import CoreGraphics
import Testing
@testable import Raft

/// The stream's own scroll corrections are bounded per run-loop turn (`ScrollCorrectionGate`):
/// two corrections that disagree on the end can no longer undo each other forever inside one
/// layout pass (the composer freeze on iPhone Duo folded).
@MainActor
struct ScrollCorrectionGateTests {
    /// A run loop whose next turn runs only when the test says so.
    @MainActor
    final class Turns {
        var pending: [@MainActor @Sendable () -> Void] = []
        func schedule(_ work: @escaping @MainActor @Sendable () -> Void) { pending.append(work) }
        func next() {
            let work = pending
            pending = []
            work.forEach { $0() }
        }
    }

    @Test func allowsABudgetPerTurn() {
        let turns = Turns()
        let gate = ScrollCorrectionGate(nextTurn: turns.schedule)
        for _ in 0..<ScrollCorrectionGate.perTurn {
            #expect(gate.allow())
        }
        #expect(!gate.allow())
        #expect(!gate.allow())
        #expect(gate.refused == 2)
        // One reset is scheduled per turn, however many corrections it made.
        #expect(turns.pending.count == 1)
        turns.next()
        #expect(gate.allow())
        #expect(turns.pending.count == 1)
    }

    @Test func anUnusedTurnSchedulesNothing() {
        let turns = Turns()
        _ = ScrollCorrectionGate(nextTurn: turns.schedule)
        #expect(turns.pending.isEmpty)
    }

    /// The fight recorded on the Duo (visible 166pt, content 1778pt, last row's end 1765.3):
    /// the offset hold asks for 1611.3 and the scroll view resolves it 94pt further (1705.3);
    /// that reads as past the end, so the re-anchor scrolls by id and lands 12pt short (1599.3);
    /// the hold corrects again. Each correction is another layout pass in the same commit.
    private func passes(gate: ScrollCorrectionGate?, limit: Int = 10_000) -> Int {
        let visible: CGFloat = 166, contentHeight: CGFloat = 1778, rowEnd: CGFloat = 1765.33
        let target = rowEnd + 12 - visible
        let maxTop = contentHeight - visible
        var top: CGFloat = 1599.33
        var count = 0
        while count < limit {
            count += 1
            var requested: CGFloat?
            // holdBottom: by offset, resolved past the end.
            if abs(top - target) >= 0.5, gate?.allow() ?? true { requested = target + 94 }
            // reanchor: past the end by more than half the visible height, by id.
            let pastEnd = top > maxTop + visible / 2
            if pastEnd, gate?.allow() ?? true { requested = rowEnd - visible }
            guard let requested, requested != top else { return count }
            top = requested
        }
        return count
    }

    @Test func theRecordedFightNeverSettlesUngated() {
        #expect(passes(gate: nil) == 10_000)
    }

    @Test func theGateEndsTheFightWithinTheTurn() {
        let turns = Turns()
        let gate = ScrollCorrectionGate(nextTurn: turns.schedule)
        #expect(passes(gate: gate) <= ScrollCorrectionGate.perTurn + 1)
        #expect(gate.refused > 0)
    }
}
