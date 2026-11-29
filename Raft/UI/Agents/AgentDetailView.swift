import SwiftUI
import UIKit

// MARK: 51 Agent detail (§16.4)

/// One agent: hero (avatar, name, status chip, handle, description), actions (Message,
/// Interrupt, Stop / Start), info card, activity and reminders.
struct AgentDetailView: View {
    let agentId: String

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @State private var request: AgentControlRequest?
    @State private var webURL: URL?
    @State private var showsTitle = false
    @State private var width: CGFloat = 390

    private var store: AgentsStore { workspace.agents }
    private var agent: AgentProfile? { store.agent(agentId) }

    var body: some View {
        Group {
            if let agent, !agent.isDeleted {
                page(agent)
            } else if store.missing.contains(agentId) || agent?.isDeleted == true {
                removed
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel(Text(verbatim: L10n.t("ios_loading", "Loading")))
            }
        }
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .navigationTitle(Text(verbatim: agent?.visibleName ?? ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(verbatim: agent?.visibleName ?? "")
                    .raftFont(.navTitle)
                    .foregroundStyle(Color.raftTextPrimary)
                    .lineLimit(1)
                    .opacity(showsTitle ? 1 : 0)
                    .animation(.easeOut(duration: 0.15), value: showsTitle)
                    .accessibilityAddTraits(.isHeader)
            }
            if let agent, !agent.isDeleted {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            webURL = model.agentWebURL(agentId)
                        } label: {
                            Label(L10n.t("ios_agents_manage_web", "Manage on the web"), systemImage: "arrow.up.right.square")
                        }
                        Button {
                            UIPasteboard.general.string = agent.handle
                            model.showToast(.success(L10n.t("common_copied", "Copied")))
                        } label: {
                            Label(L10n.t("ios_agent_copy_handle", "Copy handle"), systemImage: "at")
                        }
                    } label: {
                        Label(L10n.t("ios_task_more", "More options"), systemImage: "ellipsis")
                    }
                    .accessibilityIdentifier("agent-more")
                }
            }
        }
        .task {
            if store.phase != .loaded { await store.load() }
            await store.loadDetail(agentId)
        }
        .subscribesAgentActivity(workspace, [agentId])
        .agentControlConfirmations($request)
        .safariSheet($webURL)
    }

    private func page(_ agent: AgentProfile) -> some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            ScrollView {
                VStack(spacing: 0) {
                    AgentHero(agent: agent, state: store.state(of: agent), now: context.date, narrow: width < 340)
                    AgentActions(agent: agent, width: width, request: $request)
                        .padding(.top, 20)
                        .padding(.horizontal, 16)
                    AgentInfoCard(agent: agent, now: context.date)
                        .padding(.top, 20)
                    if store.isPrivate(agentId) {
                        Text(verbatim: L10n.f("ios_agent_activity_permission_note", "Only admins and %1$@’s creator can see its activity, usage, and reminders.", agent.visibleName))
                            .raftFont(.footnote)
                            .foregroundStyle(Color.raftTextSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 30)
                            .padding(.top, 8)
                            .accessibilityIdentifier("agent-private-note")
                    } else {
                        AgentActivitySection(agent: agent, now: context.date)
                            .padding(.top, 20)
                        AgentRemindersSection(agent: agent, now: context.date)
                    }
                }
                .padding(.bottom, 40)
            }
            .scrollContentBackground(.hidden)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > 150
            } action: { _, past in
                showsTitle = past
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .refreshable {
                await store.refreshMachines()
                await store.loadDetail(agentId)
            }
        }
        .accessibilityIdentifier("agent-detail")
    }

    private var removed: some View {
        EmptyStateView(title: L10n.t("ios_agent_removed_title", "This agent was removed")) {
            IllustrationSticker(systemImage: "cpu", color: .raftStone)
        } actions: {
            SecondaryButton(title: L10n.t("ios_back", "Back"), compact: true) { model.pop() }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityIdentifier("agent-removed")
    }
}

// MARK: Hero

private struct AgentHero: View {
    let agent: AgentProfile
    let state: AgentState
    let now: Date
    let narrow: Bool
    @Environment(Workspace.self) private var workspace

    private var store: AgentsStore { workspace.agents }

    var body: some View {
        VStack(spacing: 0) {
            AgentAvatar(agent: agent, state: state, side: 72, radius: 8, light: 15, lightOffset: 5, ringWidth: 2, ring: .raftCanvasWarm, hero: true)
                .padding(.top, 9)
            Text(verbatim: agent.visibleName)
                .raftFont(.grotesk(RaftFont.bold, 24, relativeTo: .title2))
                .tracking(-0.24)
                .foregroundStyle(Color.raftTextPrimary)
                .lineLimit(1)
                .padding(.horizontal, narrow ? 24 : 72)
                .padding(.top, 14)
                .accessibilityAddTraits(.isHeader)
            AgentStatusChip(state: state, external: agent.isExternal, text: chipText)
                .padding(.top, 6)
                .padding(.horizontal, 16)
            Text(verbatim: [agent.handle, agent.runtimeLabel].compactMap { $0 }.joined(separator: " · "))
                .raftFont(.monoCaption)
                .foregroundStyle(Color.raftTextTertiary)
                .lineLimit(1)
                .padding(.top, 6)
                .padding(.horizontal, 24)
            if store.permissions(for: agent).showsProfile,
               let description = agent.description?.trimmingCharacters(in: .whitespacesAndNewlines), !description.isEmpty {
                AgentDescription(text: description)
                    .padding(.top, 10)
                    .padding(.horizontal, 32)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var chipText: String {
        if state.isBusy { return store.busyDetail(for: agent, at: now) ?? AgentsStore.detailText(agent) }
        return state.label
    }
}

/// The status chip: light + what the agent is doing / its state, on the state's soft fill.
struct AgentStatusChip: View {
    let state: AgentState
    let external: Bool
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(state.lightColor(external: external))
                .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous).strokeBorder(Color.raftInk, lineWidth: 1))
                .frame(width: 8, height: 8)
            Text(verbatim: text)
                .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                .foregroundStyle(Color.raftTextPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 26)
        .background(state.chipFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .frame(maxWidth: 290)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: L10n.f("ios_agent_status_a11y", "Status: %1$@", text)))
        .accessibilityIdentifier("agent-status-chip")
    }
}

/// The description: 3 lines, then "… More" that opens it in place (it stays open).
private struct AgentDescription: View {
    let text: String
    @State private var expanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var shownHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var truncated: Bool { !expanded && fullHeight > shownHeight + 1 }

    var body: some View {
        Text(verbatim: text)
            .raftFont(.callout)
            .foregroundStyle(Color.raftTextSecondary)
            .multilineTextAlignment(.center)
            .lineLimit(expanded ? nil : 3)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0 }
            .background(alignment: .top) {
                Text(verbatim: text)
                    .raftFont(.callout)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
            }
            .overlay(alignment: .bottomTrailing) {
                if truncated {
                    Button {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { expanded = true }
                    } label: {
                        HStack(spacing: 0) {
                            LinearGradient(colors: [Color.raftCanvasWarm.opacity(0), .raftCanvasWarm], startPoint: .leading, endPoint: .trailing)
                                .frame(width: 22)
                            HStack(spacing: 0) {
                                Text(verbatim: "… ").raftFont(.callout).foregroundStyle(Color.raftTextSecondary)
                                Text(verbatim: L10n.t("ios_agent_description_more", "More"))
                                    .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                                    .foregroundStyle(Color.raftTextPrimary)
                            }
                            .background(Color.raftCanvasWarm)
                        }
                        .fixedSize()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: L10n.t("ios_agent_description_more", "More")))
                    .accessibilityHint(Text(verbatim: L10n.t("ios_agent_description_more_hint_a11y", "Shows the full description")))
                    .accessibilityIdentifier("agent-description-more")
                }
            }
            .accessibilityIdentifier("agent-description")
    }
}

// MARK: Actions

private struct AgentActions: View {
    let agent: AgentProfile
    let width: CGFloat
    @Binding var request: AgentControlRequest?
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @Environment(\.dynamicTypeSize) private var typeSize

    private var store: AgentsStore { workspace.agents }
    private var vertical: Bool { width < 300 || typeSize.isAccessibilitySize }

    var body: some View {
        let state = store.state(of: agent)
        let permissions = store.permissions(for: agent)
        VStack(spacing: 0) {
            if agent.isExternal {
                messageRow
            } else if state.isUp {
                tiles(state: state, permissions: permissions)
                if !permissions.showsStop {
                    note(L10n.f("ios_agent_stop_permission_note", "Only admins and %1$@’s creator can stop it.", agent.visibleName))
                        .padding(.top, 8)
                }
            } else if state == .stopped {
                if permissions.showsStart {
                    PrimaryButton(
                        title: L10n.f("ios_agent_action_start_named", "Start %1$@", agent.visibleName),
                        systemImage: "play.fill",
                        isLoading: store.inFlight[agent.id] == .start
                    ) {
                        AgentControlRunner.run(.start, agentId: agent.id, name: agent.visibleName, store: store, model: model)
                    }
                    .accessibilityIdentifier("agent-start")
                }
                note(L10n.t("ios_agent_stopped_note", "Stopped — won’t receive messages until restarted."))
                    .padding(.top, permissions.showsStart ? 8 : 0)
                messageRow.padding(.top, 12)
            } else if state == .computerOffline {
                if permissions.showsStart {
                    Button {} label: {
                        HStack(spacing: 8) {
                            Image(systemName: "play.fill").font(.system(size: 20))
                            Text(verbatim: L10n.f("ios_agent_action_start_named", "Start %1$@", agent.visibleName)).raftFont(.buttonLabel)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                    .disabled(true)
                    .accessibilityIdentifier("agent-start")
                }
                ComputerOfflineCard(agent: agent)
                    .padding(.top, permissions.showsStart ? 12 : 0)
                messageRow.padding(.top, 12)
            } else {
                messageRow
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .raftFont(.footnote)
            .foregroundStyle(Color.raftTextSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func tiles(state: AgentState, permissions: AgentPermissions) -> some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            AgentActionTile(title: L10n.t("ios_agent_action_message", "Message"), systemImage: "bubble.left", vertical: vertical) {
                AgentControlRunner.message(agentId: agent.id, workspace: workspace, model: model)
            }
            .accessibilityIdentifier("agent-message")
            if permissions.showsInterrupt {
                AgentActionTile(title: L10n.t("ios_agent_action_interrupt", "Interrupt"), systemImage: "stop.circle", vertical: vertical, loading: store.inFlight[agent.id] == .interrupt) {
                    request = AgentControlRequest(action: .interrupt, agentId: agent.id, name: agent.visibleName)
                }
                .disabled(!permissions.canInterrupt)
                .accessibilityLabel(Text(verbatim: L10n.t("ios_agent_action_interrupt_turn", "Interrupt turn")))
                .accessibilityHint(permissions.canInterrupt ? Text(verbatim: "") : Text(verbatim: L10n.f("ios_agent_interrupt_disabled_hint", "%1$@ isn’t working on anything right now", agent.visibleName)))
                .accessibilityIdentifier("agent-interrupt")
            }
            if permissions.showsStop {
                AgentActionTile(title: L10n.t("ios_agent_action_stop", "Stop"), systemImage: "power", tint: .raftDanger, vertical: vertical, loading: store.inFlight[agent.id] == .stop) {
                    request = AgentControlRequest(action: .stop, agentId: agent.id, name: agent.visibleName)
                }
                .accessibilityLabel(Text(verbatim: L10n.f("ios_agent_action_stop_a11y", "Stop %1$@", agent.visibleName)))
                .accessibilityIdentifier("agent-stop")
            }
        }
    }

    private var messageRow: some View {
        Button {
            AgentControlRunner.message(agentId: agent.id, workspace: workspace, model: model)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "bubble.left").font(.system(size: 20))
                Text(verbatim: L10n.t("ios_agent_action_message", "Message"))
                    .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
            }
            .foregroundStyle(Color.raftTextPrimary)
            .frame(maxWidth: .infinity, minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(TileButtonStyle())
        .accessibilityIdentifier("agent-message")
    }
}

/// A 64-tall action tile (icon over label) on `raftCard`; 52-tall rows when vertical.
private struct AgentActionTile: View {
    let title: String
    let systemImage: String
    var tint: Color = .raftTextPrimary
    var vertical = false
    var loading = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Group {
                if vertical {
                    HStack(spacing: 8) {
                        icon(20)
                        label
                    }
                    .frame(maxWidth: .infinity, minHeight: 52)
                } else {
                    VStack(spacing: 4) {
                        icon(22)
                        label
                    }
                    .frame(maxWidth: .infinity, minHeight: 64)
                }
            }
            .foregroundStyle(isEnabled ? tint : Color.raftTextDisabled)
            .contentShape(Rectangle())
        }
        .buttonStyle(TileButtonStyle())
        .allowsHitTesting(!loading)
    }

    @ViewBuilder private func icon(_ size: CGFloat) -> some View {
        if loading {
            ProgressView().controlSize(.small).frame(height: size)
        } else {
            Image(systemName: systemImage).font(.system(size: size))
        }
    }

    private var label: some View {
        Text(verbatim: title)
            .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
            .lineLimit(1)
    }
}

private struct TileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.raftCard)
                if configuration.isPressed {
                    RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.raftRowPressed)
                }
            }
    }
}

/// The computer is offline (51b2): since when, that the agent comes back by itself, and how to
/// bring the computer back.
private struct ComputerOfflineCard: View {
    let agent: AgentProfile
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let store = workspace.agents
        let machine = store.machine(for: agent)
        let computer = store.computerName(for: agent)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "laptopcomputer")
                    .font(.system(size: 18))
                    .foregroundStyle(Color.raftTextSecondary)
                    .frame(width: 18)
                title(computer: computer, since: RaftDate.parse(machine?.lastHeartbeat))
                    .foregroundStyle(Color.raftTextPrimary)
            }
            Group {
                Text(verbatim: L10n.f("ios_agent_computer_offline_body", "%1$@ starts by itself when the computer is back. Messages sent in the meantime are kept.", agent.visibleName))
                    .foregroundStyle(Color.raftTextSecondary)
                    .padding(.top, 6)
                VStack(alignment: .leading, spacing: 4) {
                    step(1, Text(verbatim: stepOne(owner: machine?.ownerName, computer: computer)))
                    step(2, stepTwo)
                }
                .foregroundStyle(Color.raftTextPrimary)
                .padding(.top, 8)
            }
            .raftFont(.footnote)
            .padding(.leading, 26)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.raftCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("agent-computer-offline-card")
    }

    private func title(computer: String?, since: Date?) -> Text {
        let name = computer ?? agent.visibleName
        let bold = Text(verbatim: name).font(.custom(RaftFont.monoBold, size: 14, relativeTo: .subheadline))
        let format: String
        var args: [String] = []
        if let since {
            format = L10n.t("ios_agent_computer_offline_since", "%1$@ has been offline since %2$@")
            args = [RaftFormat.listTime(since)]
        } else {
            format = L10n.t("ios_agent_computer_offline_no_time", "%1$@ is offline")
        }
        // Split the sentence around the computer's name so the name alone is bold mono.
        let filled = args.isEmpty ? format : format.replacingOccurrences(of: "%2$@", with: args[0])
        let parts = filled.components(separatedBy: "%1$@")
        let body = Font.custom(RaftFont.semibold, size: 15, relativeTo: .subheadline)
        var text = Text(verbatim: parts.first ?? "").font(body)
        if parts.count > 1 {
            text = text + bold + Text(verbatim: parts.dropFirst().joined(separator: name)).font(body)
        }
        return text
    }

    private func stepOne(owner: String?, computer: String?) -> String {
        let computer = computer ?? L10n.t("ios_agent_info_computer", "Computer")
        if let owner, !owner.isEmpty {
            return L10n.f("ios_agent_computer_offline_step1_owner", "Turn on %1$@’s computer, %2$@, and keep it awake.", owner, computer)
        }
        return L10n.f("ios_agent_computer_offline_step1", "Turn on %1$@ and keep it awake.", computer)
    }

    private var stepTwo: Text {
        let sentence = L10n.t("ios_agent_computer_offline_step2", "On it, open Raft Desktop, or run `raft-computer restart`.")
        // The command is inline code (monoCode on raftFill) that never breaks inside: its
        // spaces are no-break and a word joiner follows each hyphen.
        var attributed = AttributedString()
        for (index, part) in sentence.components(separatedBy: "`").enumerated() {
            if index % 2 == 1 {
                let unbroken = part.replacingOccurrences(of: " ", with: "\u{00A0}").replacingOccurrences(of: "-", with: "-\u{2060}")
                var code = AttributedString("\u{00A0}" + unbroken + "\u{00A0}")
                code.font = RaftFont.monoCode.font
                code.backgroundColor = .raftFill
                attributed += code
            } else {
                attributed += AttributedString(part)
            }
        }
        return Text(attributed)
    }

    private func step(_ number: Int, _ text: Text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: "\(number).").monospacedDigit()
            text.fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: Info card

private struct AgentInfoCard: View {
    let agent: AgentProfile
    let now: Date
    @Environment(Workspace.self) private var workspace
    @Environment(AppModel.self) private var app

    private var store: AgentsStore { workspace.agents }

    var body: some View {
        let isPrivate = store.isPrivate(agent.id)
        let usage = store.usage[agent.id]
        RaftGroupCard {
            computerRow
            if let runtime = agent.runtimeLabel {
                RowDivider(inset: 14)
                row(L10n.t("ios_agent_info_runtime", "Runtime")) {
                    Text(verbatim: runtime)
                        .raftFont(.grotesk(RaftFont.medium, 15, relativeTo: .subheadline))
                        .foregroundStyle(Color.raftTextPrimary)
                        .lineLimit(1)
                    if let model = agent.model, !model.isEmpty {
                        Text(verbatim: model)
                            .raftFont(.monoCaption)
                            .foregroundStyle(Color.raftTextTertiary)
                            .lineLimit(1)
                    }
                }
                .accessibilityIdentifier("agent-info-runtime")
            }
            if !isPrivate, !agent.isExternal, usage != .unavailable {
                RowDivider(inset: 14)
                // §19.3.1: the whole row opens the Usage page.
                Button {
                    app.push(.agentUsage(agent.id))
                } label: {
                    row(L10n.t("ios_agent_info_today", "Today"), chevron: true) { today(usage) }
                }
                .buttonStyle(AgentInfoRowPressStyle())
                .accessibilityHint(Text(verbatim: L10n.t("ios_usage_open_hint_a11y", "Opens usage")))
                .accessibilityIdentifier("agent-info-today")
                if let value = usage?.value, let used = value.contextUsed, let window = value.contextWindow, window > 0 {
                    RowDivider(inset: 14)
                    row(L10n.t("ios_agent_info_context", "Context")) { context(used: used, window: window) }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(verbatim: L10n.f("ios_agent_context_a11y", "Context, %1$@ of %2$@ tokens used", AgentNumbers.compact(used), AgentNumbers.compact(window))))
                        .accessibilityIdentifier("agent-info-context")
                }
            }
        }
    }

    @ViewBuilder private var computerRow: some View {
        let label = L10n.t("ios_agent_info_computer", "Computer")
        if agent.isExternal {
            row(label) {
                let seen = RaftDate.parse(agent.lastSeenAt).map { L10n.f("ios_agent_last_seen", "last seen %1$@", AgentFormat.stepTime($0, now: now)) }
                Text(verbatim: [L10n.t("ios_agents_external", "External"), seen].compactMap { $0 }.joined(separator: " · "))
                    .raftFont(.callout)
                    .foregroundStyle(Color.raftTextTertiary)
                    .lineLimit(1)
            }
            .accessibilityIdentifier("agent-info-computer")
        } else {
            let machine = store.machine(for: agent)
            let online = store.state(of: agent) != .computerOffline
            let machineId = agent.machineId ?? agent.computerId
            if workspace.computers.canViewMachines, let machineId {
                Button {
                    app.push(.computer(machineId))
                } label: {
                    row(label, chevron: true) {
                        computerRowContent(online: online, machine: machine)
                    }
                }
                .buttonStyle(AgentInfoRowPressStyle())
                .accessibilityHint(Text(verbatim: L10n.t("ios_computer_row_hint_a11y", "Opens computer details")))
                .accessibilityIdentifier("agent-info-computer")
            } else {
                row(label) {
                    computerRowContent(online: online, machine: machine)
                }
                .accessibilityIdentifier("agent-info-computer")
            }
        }
    }

    @ViewBuilder private func computerRowContent(online: Bool, machine: AgentMachine?) -> some View {
        if let name = store.computerName(for: agent) {
            ComputerDot(online: online)
            Text(verbatim: name)
                .font(.custom(RaftFont.monoBold, size: 14, relativeTo: .subheadline))
                .foregroundStyle(Color.raftTextPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        Text(verbatim: status(online: online, machine: machine))
            .raftFont(.callout)
            .foregroundStyle(Color.raftTextTertiary)
            .lineLimit(1)
            .fixedSize()
    }

    private func status(online: Bool, machine: AgentMachine?) -> String {
        if online { return L10n.t("member_label_connected", "Online") }
        let offline = L10n.t("member_label_offline", "Offline")
        guard let since = RaftDate.parse(machine?.lastHeartbeat) else { return offline }
        return "\(offline) · \(RaftFormat.listTime(since, now: now))"
    }

    @ViewBuilder private func today(_ state: AgentSectionState<AgentUsageSummary>?) -> some View {
        switch state {
        case .loaded(let value):
            if !value.reported {
                tertiary(L10n.t("ios_agent_usage_not_reported", "Not reported"))
            } else if value.hasUsage {
                usageText(value)
            } else {
                tertiary(L10n.t("ios_agent_usage_none_today", "No usage today"))
            }
        case .failed:
            tertiary("—")
        default:
            SkeletonBlock(width: 120, height: 12)
        }
    }

    private func usageText(_ value: AgentUsageSummary) -> some View {
        let number = Font.custom(RaftFont.mono, size: 15, relativeTo: .subheadline)
        let unit = RaftFont.callout.font
        let turns = L10n.f("ios_agent_usage_turns", "%1$d turns", value.turns)
        let tokens = L10n.f("ios_agent_usage_tokens", "%1$@ tokens", AgentNumbers.compact(value.tokens))
        return (styled(turns, number: String(value.turns), numberFont: number, unitFont: unit)
            + Text(verbatim: " · ").font(unit).foregroundColor(.raftTextTertiary)
            + styled(tokens, number: AgentNumbers.compact(value.tokens), numberFont: number, unitFont: unit))
            .lineLimit(1)
    }

    /// `text` with its number in the number face and the rest as a tertiary unit.
    private func styled(_ text: String, number: String, numberFont: Font, unitFont: Font) -> Text {
        guard let range = text.range(of: number) else { return Text(verbatim: text).font(unitFont).foregroundColor(.raftTextTertiary) }
        return Text(verbatim: String(text[..<range.lowerBound])).font(unitFont).foregroundColor(.raftTextTertiary)
            + Text(verbatim: number).font(numberFont).foregroundColor(.raftTextPrimary)
            + Text(verbatim: String(text[range.upperBound...])).font(unitFont).foregroundColor(.raftTextTertiary)
    }

    private func context(used: Int64, window: Int64) -> some View {
        let fraction = min(1, max(0, Double(used) / Double(window)))
        return HStack(spacing: 8) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.raftFill)
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(fraction >= 0.85 ? Color.raftWarning : Color.raftTextPrimary.opacity(0.55))
                    .frame(width: 96 * fraction)
            }
            .frame(width: 96, height: 6)
            Text(verbatim: "\(AgentNumbers.compact(used)) / \(AgentNumbers.compact(window))")
                .raftFont(.monoCaption)
                .foregroundStyle(Color.raftTextPrimary)
                .lineLimit(1)
        }
    }

    private func tertiary(_ text: String) -> some View {
        Text(verbatim: text)
            .raftFont(.callout)
            .foregroundStyle(Color.raftTextTertiary)
            .lineLimit(1)
    }

    private func row<Value: View>(_ label: String, chevron: Bool = false, @ViewBuilder value: () -> Value) -> some View {
        HStack(spacing: 0) {
            Text(verbatim: label)
                .raftFont(.grotesk(RaftFont.medium, 15, relativeTo: .subheadline))
                .foregroundStyle(Color.raftTextTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: 88, alignment: .leading)
            HStack(spacing: 8) { value() }
            Spacer(minLength: 0)
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.raftTextTertiary)
                    .padding(.leading, 8)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// A tappable info row held down: ink 6% behind it.
private struct AgentInfoRowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.raftInk.opacity(configuration.isPressed ? 0.06 : 0))
    }
}
