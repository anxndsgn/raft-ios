import SwiftUI
import UIKit

// MARK: Look of a state (§16.3, §16.4)

extension AgentState {
    /// The light on the avatar.
    func lightColor(external: Bool) -> Color {
        switch self {
        case .working, .thinking: external ? .raftCyan : .raftYellow
        case .online: external ? .raftCyan : .raftLime
        case .error: .raftOrange
        case .stopped, .computerOffline, .offline, .removed: .raftStone
        }
    }

    /// The word for the state (chip, VoiceOver).
    var label: String {
        switch self {
        case .working: L10n.t("ios_presence_busy", "Working")
        case .thinking: L10n.t("ios_agent_log_thinking", "Thinking")
        case .online: L10n.t("member_label_connected", "Online")
        case .stopped: L10n.t("ios_agents_status_stopped", "Stopped")
        case .computerOffline: L10n.t("ios_agents_computer_offline", "Computer offline")
        case .offline, .removed: L10n.t("member_label_offline", "Offline")
        case .error: L10n.t("ios_agents_status_error", "Error")
        }
    }

    /// The detail chip's fill.
    var chipFill: Color {
        switch self {
        case .working, .thinking: .raftHighlight
        case .online: Color(light: Color(hex: 0xDCFAC1), dark: Color(hex: 0x167641, alpha: 0.28))
        case .error: .taskTodoSoft
        case .stopped, .computerOffline, .offline, .removed: .taskClosedSoft
        }
    }

    var groupTitle: String {
        switch self {
        case .working, .thinking: L10n.t("ios_presence_busy", "Working")
        case .online: L10n.t("member_label_connected", "Online")
        default: L10n.t("member_label_offline", "Offline")
        }
    }
}

extension AgentGroupKind {
    var title: String {
        switch self {
        case .working: L10n.t("ios_presence_busy", "Working")
        case .online: L10n.t("member_label_connected", "Online")
        case .offline: L10n.t("member_label_offline", "Offline")
        }
    }
}

// MARK: Avatar

/// An agent's pixel face with its status light cut out of `ring` (§16.3: 40, radius 5, light
/// 12; §16.4: 72, radius 8, light 15, hard shadow). Grows with the text size up to 1.5×.
struct AgentAvatar: View {
    let agent: AgentProfile
    let state: AgentState
    var side: CGFloat = 40
    var radius: CGFloat = 5
    var light: CGFloat = 12
    var lightOffset: CGFloat = 4
    var ringWidth: CGFloat = 1.5
    var ring: Color = .raftCard
    var hero = false
    @Environment(Workspace.self) private var workspace: Workspace?
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    private var photoURL: URL? {
        guard agent.pixelKey == nil else { return nil }
        return Persona.httpURL(agent.avatarUrl, relativeTo: workspace?.api.client.transport.environment().apiBaseURL)
    }

    var body: some View {
        let factor = min(max(scale, 1), 1.5)
        let size = side * factor
        Group {
            if let url = photoURL {
                AvatarImage(url: url)
            } else {
                let key = AgentFace.key(agent.pixelKey)
                ZStack {
                    AgentFace.background(key)
                    Image("Agents/\(key)")
                        .resizable()
                        .interpolation(.none)
                        .clipShape(.rect(cornerRadius: 1.5))
                        .padding(max(0, (hero ? 2.5 : 1.5) - RaftLine.ink))
                }
            }
        }
        .inkFramed(side: size, radius: radius)
        .dieCut(radius: radius)
        .modifier(HeroShadow(on: hero))
        .overlay(alignment: .bottomTrailing) {
            let side = light * factor
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(state.lightColor(external: agent.isExternal))
                .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous).strokeBorder(Color.raftInk, lineWidth: RaftLine.ink))
                .frame(width: side, height: side)
                .padding(ringWidth)
                .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(ring))
                .offset(x: lightOffset, y: lightOffset)
        }
        .accessibilityHidden(true)
    }

    private struct HeroShadow: ViewModifier {
        let on: Bool
        func body(content: Content) -> some View {
            if on { content.hardShadow(3) } else { content }
        }
    }
}

/// The computer's dot (7×7, radius 1.5, 1 ink): lime online, stone offline.
struct ComputerDot: View {
    let online: Bool
    @ScaledMetric(relativeTo: .caption) private var side: CGFloat = 7

    var body: some View {
        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
            .fill(online ? Color.raftLime : Color.raftStone)
            .overlay(RoundedRectangle(cornerRadius: 1.5, style: .continuous).strokeBorder(Color.raftInk, lineWidth: 1))
            .frame(width: min(side, 10.5), height: min(side, 10.5))
            .accessibilityHidden(true)
    }
}

// MARK: Times

enum AgentFormat {
    /// `now`, `2m`, `1h` (how long it has been working).
    static func duration(since date: Date, now: Date = .now) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return L10n.t("activity_list_time_now", "now") }
        if seconds < 3600 { return L10n.f("ios_agent_time_minutes", "%1$dm", Int(seconds / 60)) }
        return L10n.f("ios_agent_time_hours", "%1$dh", Int(seconds / 3600))
    }

    /// A step's time (§16.4): `now`, `2m` within the hour, then as Home's rows (`9:12`, `Tue`).
    static func stepTime(_ date: Date, now: Date = .now) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return L10n.t("activity_list_time_now", "now") }
        if seconds < 3600 { return L10n.f("ios_agent_time_minutes", "%1$dm", Int(seconds / 60)) }
        return RaftFormat.listTime(date, now: now)
    }

    nonisolated(unsafe) private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        return formatter
    }()

    /// "in 19 minutes" (named, full).
    static func relative(_ date: Date, now: Date = .now) -> String {
        relativeFormatter.localizedString(for: date, relativeTo: now)
    }

    /// "Nov 27, 10:00" in the system's style.
    static func absolute(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    static func spokenAbsolute(_ date: Date) -> String {
        date.formatted(.dateTime.month(.wide).day().hour().minute())
    }
}

// MARK: Web pages

extension AppModel {
    /// The server's web pages under `/s/<slug>/`: an agent's (`agent/<id>`), or the root.
    func agentWebURL(_ agentId: String?) -> URL {
        guard let slug = servers.selectedServer?.slug, !slug.isEmpty else { return webURL("") }
        if let agentId { return webURL("s/\(slug)/agent/\(agentId)") }
        return webURL("s/\(slug)")
    }
}

// MARK: Controls (§16.6)

/// A control waiting for its confirmation (Stop, Interrupt).
struct AgentControlRequest: Identifiable, Equatable {
    let action: AgentControlAction
    let agentId: String
    let name: String

    var id: String { "\(action.rawValue)|\(agentId)" }
}

@MainActor
enum AgentControlRunner {
    /// Sends `action` (after its confirmation), then the toast and haptics of §16.6.
    static func run(_ action: AgentControlAction, agentId: String, name: String, store: AgentsStore, model: AppModel) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        Task {
            do {
                let result = try await store.perform(action, agentId: agentId)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                model.showToast(.success(AgentControlFeedback.success(result, name: name).text))
            } catch AgentControlError.inFlight {
                return
            } catch {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                let feedback = AgentControlFeedback.failure(error, name: name)
                var toastAction: RaftToastItem.Action?
                switch feedback.follow {
                case .none:
                    break
                case .refresh:
                    Task {
                        await store.refreshMachines()
                        await store.refreshAgent(agentId)
                    }
                case .refreshPermissions:
                    Task { await store.refreshAgent(agentId) }
                case .manageOnWeb:
                    let url = model.agentWebURL(agentId)
                    toastAction = RaftToastItem.Action(title: L10n.t("ios_agents_manage_web", "Manage on the web")) {
                        UIApplication.shared.open(url)
                    }
                }
                model.showToast(.failure(feedback.text, action: toastAction))
            }
        }
    }

    /// Opens (or creates) the DM with the agent and pushes it.
    /// The agent page sits right on top of a DM with that agent.
    static func returnsToDirectMessage(path: [AppRoute], agentId: String, peerOf: (String) -> String?) -> Bool {
        guard path.count >= 2, path[path.count - 1] == .agent(agentId),
              case .conversation(let ref) = path[path.count - 2], ref.kind == .directMessage else { return false }
        return peerOf(ref.channelId) == agentId
    }

    static func message(agentId: String, workspace: Workspace, model: AppModel) {
        // Pushed from this agent's DM (§16.15): back to it, not another chat on top.
        let path = model.path(for: model.tab)
        if returnsToDirectMessage(path: path, agentId: agentId, peerOf: { channelId in
            workspace.channelList.directMessages.first { $0.id == channelId }.flatMap { $0.peerType == "agent" ? $0.peerId : nil }
        }) {
            model.pop()
            return
        }
        Task {
            do {
                let dm = try await workspace.openDirectMessage(with: DirectMessagePeer(type: "agent", id: agentId))
                let row = workspace.channelList.row(id: dm.id)
                model.push(.conversation(ConversationRef(
                    channelId: dm.id,
                    title: row?.title ?? dm.peerVisibleName,
                    kind: .directMessage,
                    lastReadSeq: row?.maxReadSeq ?? dm.maxReadSeq
                )))
            } catch let error as StoreError {
                model.showToast(.failure(error.errorDescription ?? ErrorText.describe(error)))
            } catch DirectMessageOpenError.offline {
                model.showToast(.failure(L10n.t("ios_agent_error_network", "Couldn’t reach the server. Try again.")))
            } catch {
                model.showToast(.failure(L10n.t("ios_new_message_open_failed", "Couldn’t open conversation. Try again.")))
            }
        }
    }
}

extension View {
    /// The Stop and Interrupt confirmations (§16.6) for `request`; confirming runs it.
    func agentControlConfirmations(_ request: Binding<AgentControlRequest?>) -> some View {
        modifier(AgentControlConfirmations(request: request))
    }
}

private struct AgentControlConfirmations: ViewModifier {
    @Binding var request: AgentControlRequest?
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace

    private var presented: Binding<Bool> {
        Binding(get: { request != nil }, set: { if !$0 { request = nil } })
    }

    private var title: String {
        guard let request else { return "" }
        switch request.action {
        case .stop: return L10n.f("ios_agent_stop_confirm_title", "Stop %1$@?", request.name)
        case .interrupt: return L10n.f("ios_agent_interrupt_confirm_title", "Interrupt %1$@’s current turn?", request.name)
        case .start: return L10n.f("ios_agent_action_start_named", "Start %1$@", request.name)
        }
    }

    func body(content: Content) -> some View {
        content.confirmationDialog(Text(verbatim: title), isPresented: presented, titleVisibility: .visible, presenting: request) { request in
            switch request.action {
            case .stop:
                Button(role: .destructive) {
                    AgentControlRunner.run(.stop, agentId: request.agentId, name: request.name, store: workspace.agents, model: model)
                } label: {
                    Text(verbatim: L10n.t("ios_agent_stop_confirm_button", "Stop agent"))
                }
            case .interrupt:
                Button {
                    AgentControlRunner.run(.interrupt, agentId: request.agentId, name: request.name, store: workspace.agents, model: model)
                } label: {
                    Text(verbatim: L10n.t("ios_agent_action_interrupt_turn", "Interrupt turn"))
                }
            case .start:
                Button {
                    AgentControlRunner.run(.start, agentId: request.agentId, name: request.name, store: workspace.agents, model: model)
                } label: {
                    Text(verbatim: L10n.f("ios_agent_action_start_named", "Start %1$@", request.name))
                }
            }
            Button(role: .cancel) {} label: { Text(verbatim: L10n.t("common_cancel", "Cancel")) }
        } message: { request in
            switch request.action {
            case .stop:
                Text(verbatim: L10n.f("ios_agent_stop_confirm_detail", "%1$@’s current turn ends and it won’t receive messages until someone starts it again.", request.name))
            case .interrupt:
                Text(verbatim: L10n.f("ios_agent_interrupt_confirm_detail", "%1$@ stops what it’s doing now and waits for the next message. It stays online.", request.name))
            case .start:
                EmptyView()
            }
        }
    }
}

/// A row's long-press items and VoiceOver actions: Message, Interrupt turn, Stop / Start.
struct AgentRowActions {
    let agent: AgentProfile
    let permissions: AgentPermissions
    let state: AgentState

    var showsInterrupt: Bool { permissions.showsInterrupt && state.isBusy }
}

extension AgentProfile {
    /// The runtime's display name ("Claude Code"); nil for none and for `external`.
    var runtimeLabel: String? {
        runtime == "external" ? nil : runtimeName
    }
}
