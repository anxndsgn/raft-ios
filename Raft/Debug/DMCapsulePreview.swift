#if DEBUG
import Foundation

/// Debug-only preview launcher for the DM top capsule live activity and floating recent-steps card.
///
/// Launch with `-UITestDMCapsulePreview <state>` (or `RAFT_DM_CAPSULE_PREVIEW=<state>`):
/// - `idle`: Agent online, capsule row 2 shows runtime ("Claude Code").
/// - `working`: Agent actively running a command, capsule collapsed.
/// - `working-open`: Agent actively running a command with the floating recent-steps card expanded (6 steps).
/// - `done-open`: Agent completed while card remained expanded ("已完成 · 6 步" / "Done · 6 steps").
/// - `error`: Agent error state, capsule collapsed.
/// - `error-open`: Agent error state with the floating recent-steps card expanded.
/// - `guest`: Workspace guest degraded working state (three breathing dots + "Working…", non-expandable).
/// Passing `-UITestDMCapsulePreview` without a recognized state name defaults to `working-open`.
@MainActor
enum DMCapsulePreview {
    enum State: String {
        case idle
        case working
        case workingOpen = "working-open"
        case doneOpen = "done-open"
        case error
        case errorOpen = "error-open"
        case guest
    }

    static let channelId = "d-cindy"
    static let agentId = "a-cindy"

    private(set) static var activeState: State?
    static var isActive: Bool { activeState != nil }

    static var requestedState: State? {
        if let env = ProcessInfo.processInfo.environment["RAFT_DM_CAPSULE_PREVIEW"], !env.isEmpty {
            return State(rawValue: env.lowercased()) ?? .workingOpen
        }
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-UITestDMCapsulePreview") {
            let nextIdx = idx + 1
            if nextIdx < args.count, !args[nextIdx].hasPrefix("-") {
                return State(rawValue: args[nextIdx].lowercased()) ?? .workingOpen
            }
            return .workingOpen
        }
        if let raw = UserDefaults.standard.string(forKey: "UITestDMCapsulePreview"), !raw.isEmpty {
            return State(rawValue: raw.lowercased()) ?? .workingOpen
        }
        return nil
    }

    static func model(for state: State) -> AppModel {
        activeState = state
        let model = PreviewGallery.model(for: "10")
        if let workspace = model.workspace {
            let role = state == .guest ? "guest" : "owner"
            workspace.agents.serverRole = role
            workspace.taskStore.serverRole = role
            if var agent = workspace.directory.agent(agentId) {
                switch state {
                case .idle:
                    agent.activity = "online"
                case .error, .errorOpen:
                    agent.activity = "error"
                case .working, .workingOpen, .doneOpen, .guest:
                    agent.activity = "working"
                }
                var agents = Array(workspace.directory.agents.values)
                if let idx = agents.firstIndex(where: { $0.id == agentId }) {
                    agents[idx] = agent
                }
                workspace.directory.debugSeed(
                    agents: agents,
                    members: Array(workspace.directory.members.values)
                )
                workspace.agents.debugSeed(agents: [agent], machines: [])
            }
        }
        return model
    }

    /// Applies the preview state once to the DM's `DMActivityTracker` when opened.
    @discardableResult
    static func applyIfNeeded(to tracker: DMActivityTracker, channelId: String) -> Bool {
        guard let state = activeState, channelId == Self.channelId else { return false }
        let now = Date()

        func step(
            activity: String = "working",
            detail: String? = nil,
            detailKind: String? = nil,
            startedAgo: TimeInterval,
            endedAgo: TimeInterval? = nil,
            isError: Bool = false
        ) -> DMActivityStep {
            let p = DMActivityMapper.resolve(activity: activity, detail: detail, detailKind: detailKind)
            return DMActivityStep(
                key: p.key,
                activeLabel: p.activeLabel,
                completedLabel: p.completedLabel,
                symbol: p.symbol,
                startedAt: now.addingTimeInterval(-startedAgo),
                endedAt: endedAgo.map { now.addingTimeInterval(-$0) },
                isError: isError
            )
        }

        let workingSteps: [DMActivityStep] = [
            step(detail: "Running command", startedAgo: 3),
            step(detail: "Editing file", startedAgo: 15, endedAgo: 8),
            step(detail: "Searching files", startedAgo: 26, endedAgo: 19),
            step(detail: "Reading file", startedAgo: 38, endedAgo: 31),
            step(detail: "Checking messages", startedAgo: 50, endedAgo: 42),
            step(activity: "thinking", detailKind: "thinking_started", startedAgo: 62, endedAgo: 53),
        ]

        switch state {
        case .idle:
            tracker.debugApply(phase: .idle, steps: [], isExpanded: false, isGuest: false)
        case .working:
            tracker.debugApply(phase: .working, steps: workingSteps, totalStepCount: 6, isExpanded: false, isGuest: false)
        case .workingOpen:
            tracker.debugApply(phase: .working, steps: workingSteps, totalStepCount: 6, isExpanded: true, isGuest: false)
        case .doneOpen:
            let doneSteps: [DMActivityStep] = [
                step(detail: "Running command", startedAgo: 9, endedAgo: 0),
                step(detail: "Editing file", startedAgo: 21, endedAgo: 11),
                step(detail: "Searching files", startedAgo: 33, endedAgo: 24),
                step(detail: "Reading file", startedAgo: 45, endedAgo: 36),
                step(detail: "Checking messages", startedAgo: 57, endedAgo: 48),
                step(activity: "thinking", detailKind: "thinking_started", startedAgo: 69, endedAgo: 60),
            ]
            tracker.debugApply(phase: .doneOpen, steps: doneSteps, totalStepCount: 6, isExpanded: true, isGuest: false)
        case .error:
            let errorSteps: [DMActivityStep] = [
                step(activity: "error", startedAgo: 0, endedAgo: 0, isError: true),
                step(detail: "Running command", startedAgo: 18, endedAgo: 8),
                step(detail: "Editing file", startedAgo: 32, endedAgo: 21),
                step(detail: "Reading file", startedAgo: 46, endedAgo: 35),
            ]
            tracker.debugApply(phase: .error, steps: errorSteps, totalStepCount: 4, isExpanded: false, isGuest: false)
        case .errorOpen:
            let errorSteps: [DMActivityStep] = [
                step(activity: "error", startedAgo: 0, endedAgo: 0, isError: true),
                step(detail: "Running command", startedAgo: 18, endedAgo: 8),
                step(detail: "Editing file", startedAgo: 32, endedAgo: 21),
                step(detail: "Reading file", startedAgo: 46, endedAgo: 35),
            ]
            tracker.debugApply(phase: .error, steps: errorSteps, totalStepCount: 4, isExpanded: true, isGuest: false)
        case .guest:
            let guestSteps: [DMActivityStep] = [
                step(activity: "working", startedAgo: 5),
            ]
            tracker.debugApply(phase: .working, steps: guestSteps, totalStepCount: 1, isExpanded: false, isGuest: true)
        }
        return true
    }
}
#endif
