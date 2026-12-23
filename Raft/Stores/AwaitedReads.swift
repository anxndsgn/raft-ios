import Foundation

/// Reads made on another device whose count only the server knows: the event said how far, not
/// how many are left, so the count shown stays until an answer computed after that read (its
/// `readStateVersion` has reached the event's) arrives. An answer that is older, or that failed,
/// is asked for again after `delays`, then given up until the next change.
@MainActor
final class AwaitedReads {
    var delays: [Duration]
    private var versions: [String: Int64] = [:]
    private var attempts = 0
    private var timer: Task<Void, Never>?

    init(delays: [Duration]) {
        self.delays = delays
    }

    var isEmpty: Bool { versions.isEmpty }

    /// `scopeId` was read, as of `version` (nil: any answer will do). The caller asks first.
    func expect(_ scopeId: String, version: Int64?) {
        versions[scopeId] = max(versions[scopeId] ?? 0, version ?? 0)
        stopTimer()
    }

    /// The count of `scopeId` is known.
    func settle(_ scopeId: String) {
        versions[scopeId] = nil
        if versions.isEmpty { stopTimer() }
    }

    /// The server answered: scopes it answers for (`isCurrent(scopeId, version)`) are done, and
    /// `ask` runs again later for the rest. A failed request answers for none.
    func answered(ask: @escaping @MainActor () async -> Void, isCurrent: (String, Int64) -> Bool) {
        versions = versions.filter { !isCurrent($0.key, $0.value) }
        guard !versions.isEmpty else {
            stopTimer()
            return
        }
        guard timer == nil else { return }
        guard attempts < delays.count else {
            versions = [:]
            attempts = 0
            return
        }
        let delay = delays[attempts]
        attempts += 1
        timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.timer = nil
            await ask()
        }
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
        attempts = 0
    }
}
