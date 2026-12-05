import Foundation
import Testing
@testable import Raft

@MainActor
private final class RefreshProbe {
    var finished = false
    var sawCancellation = false
    var steps: [Int] = []
}

@MainActor
struct DetachedRefreshTests {
    /// SwiftUI cancels a pull's task when the body runs again; the reload must not see it and the
    /// pull must still wait for the reload to finish.
    @Test func operationOutlivesACancelledPull() async {
        let probe = RefreshProbe()
        let pull = Task {
            await detachedRefresh {
                try? await Task.sleep(nanoseconds: 200_000_000)
                probe.sawCancellation = Task.isCancelled
                probe.finished = true
            }
        }
        try? await Task.sleep(nanoseconds: 30_000_000)
        pull.cancel()
        #expect(!probe.finished)
        await pull.value
        #expect(probe.finished)
        #expect(!probe.sawCancellation)
    }

    @Test func pullWaitsForTheOperation() async {
        let probe = RefreshProbe()
        await detachedRefresh {
            await Task.yield()
            probe.steps.append(1)
        }
        probe.steps.append(2)
        #expect(probe.steps == [1, 2])
    }
}
