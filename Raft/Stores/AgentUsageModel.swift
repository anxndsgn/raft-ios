import Foundation
import Observation

/// The Usage page's state (§19.3): one answer per range (twice the range, so switching and the
/// comparison need no second request), the picked day and the cache switch.
@MainActor
@Observable
final class AgentUsageModel {
    enum Phase: Equatable {
        case idle
        case loading
        case loaded(AgentUsageReport)
        case failed
        /// 404 / 403: the page goes back and the Today row goes (§19.3.6).
        case refused
    }

    let agentId: String
    private(set) var phases: [AgentUsageRange: Phase] = [:]
    var range: AgentUsageRange {
        didSet { if range != oldValue { selectedKey = nil } }
    }
    /// The picked bar (`YYYY-MM-DD`), nil for the whole period.
    var selectedKey: String?
    var includeCacheReads = false

    @ObservationIgnored private let fetch: @MainActor (String, String) async throws -> AgentUsageReport
    @ObservationIgnored var now: () -> Date = { Date() }

    init(agentId: String, range: AgentUsageRange = .week, fetch: @escaping @MainActor (String, String) async throws -> AgentUsageReport) {
        self.agentId = agentId
        self.range = range
        self.fetch = fetch
    }

    convenience init(agentId: String, range: AgentUsageRange, api: RaftAPI, serverId: String) {
        self.init(agentId: agentId, range: range) { from, to in
            try await api.agentUsageReport(serverId: serverId, agentId: agentId, from: from, to: to)
        }
    }

    var phase: Phase { phases[range] ?? .idle }

    var report: AgentUsageReport? {
        if case .loaded(let report) = phase { return report }
        return nil
    }

    var isRefused: Bool { phases.values.contains(.refused) }

    var figures: AgentUsageFigures? {
        report.map { AgentUsageFigures(report: $0, range: range, selectedKey: selectedKey, includeCacheReads: includeCacheReads, now: now()) }
    }

    /// Picks `key`, or clears the pick when it is the picked one (tap the same bar again).
    func toggle(_ key: String?) {
        selectedKey = (key == nil || key == selectedKey) ? nil : key
    }

    /// Loads the current range. `silent`: keeps what is shown while it reloads (pull to refresh,
    /// the minute refresh); a failure then keeps the old answer.
    func load(silent: Bool = false) async {
        let range = range
        let held = phases[range]
        if case .loaded = held, silent {} else { phases[range] = .loading }
        let days = AgentUsageFigures.requestDays(range, now: now())
        do {
            let report = try await fetch(days.from, days.to)
            phases[range] = .loaded(report)
            if let selectedKey, AgentUsageFigures(report: report, range: range, selectedKey: selectedKey, includeCacheReads: false, now: now()).selected == nil {
                self.selectedKey = nil
            }
        } catch let error as APIError where error.status == 404 || error.status == 403 {
            phases[range] = .refused
        } catch {
            if Task.isCancelled || error is CancellationError {
                if phases[range] == .loading { phases[range] = held == .loading ? .idle : (held ?? .idle) }
                return
            }
            if case .loaded = held, silent { phases[range] = held; return }
            phases[range] = .failed
        }
    }
}
