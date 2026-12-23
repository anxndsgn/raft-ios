import SwiftUI

/// Why the agent of a DM will not answer now, and what this person can do about it (batch 2,
/// item 6). Nil state: it is up, or nothing is known.
enum DMAgentReminder: Equatable, Sendable {
    case stopped(canStart: Bool)
    case starting
    case restarting
    /// `since`: from the server; nil when it does not say.
    case stuck(since: Date?, canRestart: Bool)
    /// Starting it would not help.
    case computerOffline

    /// The same rules as the agent's page: who may start and restart, and that a restart is not
    /// offered while read-only.
    static func resolve(
        agent: AgentProfile,
        state: AgentState,
        starting: Bool,
        restarting: Bool,
        role: String?,
        currentUserId: String,
        readOnly: Bool
    ) -> DMAgentReminder? {
        guard !agent.isExternal, !agent.isDeleted else { return nil }
        if starting { return .starting }
        if restarting { return .restarting }
        switch state {
        case .stopped:
            let permissions = AgentPermissions.resolve(agent: agent, state: state, role: role, currentUserId: currentUserId)
            return .stopped(canStart: permissions.canStart)
        case .computerOffline:
            return .computerOffline
        case .removed:
            return nil
        default:
            guard let stuck = agent.stuck else { return nil }
            let permissions = AgentAdvancedPermissions.resolve(agent: agent, role: role, currentUserId: currentUserId)
            return .stuck(since: stuck.since, canRestart: permissions.canRestartOrResetSession && !readOnly)
        }
    }

    func text(name: String, now: Date) -> String {
        switch self {
        case .stopped:
            return L10n.f("dm_agent_stopped", "%1$@ is stopped and won’t get messages until it’s started", name)
        case .starting:
            return L10n.t("dm_agent_starting", "Starting…")
        case .restarting:
            return L10n.t("dm_agent_restarting", "Restarting…")
        case .computerOffline:
            return L10n.f("ios_agent_error_computer_offline", "%1$@’s computer is offline", name)
        case .stuck(let since, _):
            let minutes = since.map { Int(now.timeIntervalSince($0) / 60) } ?? 0
            if minutes >= 60 {
                return L10n.f("dm_agent_stuck_hours", "%1$@ hasn’t responded for %2$lld hours", name, minutes / 60)
            }
            if minutes >= 1 {
                return L10n.f("dm_agent_stuck_minutes", "%1$@ hasn’t responded for %2$lld minutes", name, minutes)
            }
            return L10n.f("dm_agent_stuck", "%1$@ isn’t responding", name)
        }
    }

    enum Action: Equatable, Sendable { case start, restart }

    var action: Action? {
        switch self {
        case .stopped(canStart: true): .start
        case .stuck(since: _, canRestart: true): .restart
        default: nil
        }
    }

    var isRunning: Bool { self == .starting || self == .restarting }

    /// What VoiceOver says once: not again as the minutes pass.
    var spokenKey: String {
        switch self {
        case .stopped: "stopped"
        case .starting: "starting"
        case .restarting: "restarting"
        case .stuck: "stuck"
        case .computerOffline: "offline"
        }
    }
}

/// The reminder of one DM: read from the live agent, and its action.
@MainActor
@Observable
final class DMAgentReminderModel {
    /// A start or restart went through: the reminder is gone at once, and does not come back
    /// while the agent's state catches up.
    private(set) var isSettling = false
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    /// The state VoiceOver last said.
    @ObservationIgnored private var announced: String?

    static let settleTime: Duration = .seconds(8)

    /// The agent as the page's header shows it (the directory follows live events everywhere).
    static func agent(_ id: String, in workspace: Workspace) -> AgentProfile? {
        workspace.directory.agent(id) ?? workspace.agents.agent(id)
    }

    /// Changes when the agent has to be read again: another DM, it went down or came back (the
    /// event does not say whether it was stopped), or the agents list has another status.
    static func refreshKey(agentId: String?, workspace: Workspace) -> String? {
        guard let agentId else { return nil }
        let down = workspace.directory.agent(agentId)?.activity == "offline"
        return "\(agentId)|\(down)|\(workspace.agents.agent(agentId)?.status ?? "")"
    }

    func reminder(agentId: String?, workspace: Workspace) -> DMAgentReminder? {
        guard let agentId, let agent = Self.agent(agentId, in: workspace) else { return nil }
        let reminder = DMAgentReminder.resolve(
            agent: agent,
            state: AgentState.derive(agent, machineOnline: workspace.directory.machineIsOnline(for: agent)),
            starting: workspace.agents.inFlight[agentId] == .start,
            restarting: workspace.agentAdvanced.resetInFlight[agentId] == .restart,
            role: workspace.agents.serverRole,
            currentUserId: workspace.currentUserId,
            readOnly: workspace.preferences.readOnly
        )
        if isSettling, reminder?.isRunning != true { return nil }
        return reminder
    }

    func perform(_ action: DMAgentReminder.Action, agentId: String, workspace: Workspace, model: AppModel) {
        let name = Self.agent(agentId, in: workspace)?.visibleName ?? ""
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        Task {
            do {
                let spoken: String
                switch action {
                case .start:
                    _ = try await workspace.agents.perform(.start, agentId: agentId)
                    spoken = L10n.f("ios_agent_toast_started", "Started %1$@", name)
                case .restart:
                    try await workspace.agentAdvanced.resetAgent(agentId, mode: .restart)
                    spoken = L10n.f("ios_agent_toast_restarting", "Restarting %1$@", name)
                }
                settle()
                AccessibilityNotification.Announcement(spoken).post()
            } catch AgentControlError.inFlight {
                return
            } catch {
                model.showToast(.failure(Self.failureText(error, action: action, name: name)))
                await workspace.agents.refreshAgent(agentId)
            }
        }
    }

    /// Says a new state once (not again when the person comes back to the page, nor as the
    /// minutes pass).
    func announce(_ bar: DMAgentReminderBar?) async {
        guard let bar else {
            announced = nil
            return
        }
        guard announced != bar.reminder.spokenKey else { return }
        // After the page's own announcement when the DM opens.
        try? await Task.sleep(for: .milliseconds(600))
        guard !Task.isCancelled else { return }
        announced = bar.reminder.spokenKey
        AccessibilityNotification.Announcement(bar.reminder.text(name: bar.name, now: Date())).post()
    }

    private func settle() {
        isSettling = true
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: Self.settleTime)
            guard !Task.isCancelled else { return }
            self?.isSettling = false
        }
    }

    static func failureText(_ error: Error, action: DMAgentReminder.Action, name: String) -> String {
        let code = (error as? APIError)?.serverCode?.lowercased() ?? ""
        if ["computer_offline", "machine_offline", "agent_computer_offline"].contains(code) {
            return L10n.f("ios_agent_error_computer_offline", "%1$@’s computer is offline", name)
        }
        let fallback = action == .start
            ? L10n.f("ios_agent_error_start_failed", "Couldn’t start %1$@. Try again.", name)
            : L10n.f("ios_agent_error_restart_failed", "Couldn’t restart %1$@. Try again.", name)
        return AgentAdvancedErrorText.describe(error, fallback: fallback)
    }
}

/// The reminder's row, at the top of the composer's panel: 13/18 secondary text, the action
/// semibold at its right with a 44pt reach.
struct DMAgentReminderBar: View {
    let reminder: DMAgentReminder
    let name: String
    let act: (DMAgentReminder.Action) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if reminder.isRunning {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.8)
                        .frame(width: 14, height: 14)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                        .accessibilityHidden(true)
                }
                text
            }
            Spacer(minLength: 0)
            if let action = reminder.action { button(action) }
        }
        .padding(EdgeInsets(top: 10, leading: 16, bottom: 0, trailing: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dm-agent-reminder")
    }

    @ViewBuilder private var text: some View {
        if case .stuck(since: .some(_), canRestart: _) = reminder {
            TimelineView(.everyMinute) { _ in label(now: Date()) }
        } else {
            label(now: Date())
        }
    }

    private func label(now: Date) -> some View {
        Text(verbatim: reminder.text(name: name, now: now))
            .raftFont(.footnote)
            .foregroundStyle(Color.raftTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func button(_ action: DMAgentReminder.Action) -> some View {
        Button { act(action) } label: {
            Text(verbatim: title(action))
                .font(.custom(RaftFont.semibold, size: 13, relativeTo: .footnote))
                .foregroundStyle(Color.raftTextPrimary)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 12)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -12)
        .padding(.vertical, -13)
        .accessibilityLabel(Text(verbatim: spokenTitle(action)))
        .accessibilityIdentifier(action == .start ? "dm-agent-start" : "dm-agent-restart")
    }

    private func title(_ action: DMAgentReminder.Action) -> String {
        switch action {
        case .start: L10n.t("ios_agents_action_start", "Start")
        case .restart: L10n.t("ios_agent_action_restart", "Restart")
        }
    }

    private func spokenTitle(_ action: DMAgentReminder.Action) -> String {
        switch action {
        case .start: L10n.f("ios_agent_action_start_named", "Start %1$@", name)
        case .restart: L10n.f("ios_agent_action_restart_named", "Restart %1$@", name)
        }
    }
}
