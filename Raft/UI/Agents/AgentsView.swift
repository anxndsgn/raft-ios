import SwiftUI

// MARK: 50 Agents (§16.3)

/// The server's agents in three groups (Working, Online, Offline), each row showing what the
/// agent is doing and where it runs. A tap opens the agent (51); a long press offers Message,
/// Interrupt turn and Stop / Start.
struct AgentsView: View {
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @State private var showsSkeleton = false
    @State private var request: AgentControlRequest?
    @State private var webURL: URL?
    @State private var showsCreateAgent = false

    private var store: AgentsStore { workspace.agents }
    private var advStore: AgentAdvancedStore { workspace.agentAdvanced }
    private var showsBanner: Bool { workspace.isOffline || store.refreshFailed }
    private var canCreateAgents: Bool { model.servers.selectedServer?.canCreateAgents == true }

    private var availableGroupModes: [AgentListGroupMode] {
        AgentListGrouping.availableModes(
            hideHumansFromMembers: store.hideHumansFromMembers,
            serverRole: store.serverRole
        )
    }

    private var effectiveGroupMode: AgentListGroupMode {
        advStore.effectiveGroupMode(
            hideHumansFromMembers: store.hideHumansFromMembers,
            serverRole: store.serverRole
        )
    }

    var body: some View {
        ScrollView {
            content
        }
        .scrollContentBackground(.hidden)
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .raftNavigationTitle(L10n.t("ios_tab_agents", "Agents"))
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Section(L10n.t("ios_agents_group_menu_title", "Group by")) {
                        ForEach(availableGroupModes) { mode in
                            Button {
                                UISelectionFeedbackGenerator().selectionChanged()
                                advStore.setGroupMode(mode)
                            } label: {
                                if effectiveGroupMode == mode {
                                    Label(groupModeTitle(mode), systemImage: "checkmark")
                                } else {
                                    Label(groupModeTitle(mode), systemImage: groupModeIcon(mode))
                                }
                            }
                            .accessibilityIdentifier("agents-group-\(mode.rawValue)")
                        }
                    }
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "line.3.horizontal.decrease")
                            .font(.system(size: 17, weight: .semibold))
                        if effectiveGroupMode != .status {
                            Circle()
                                .fill(Color.raftYellow)
                                .overlay(Circle().strokeBorder(Color.raftInk, lineWidth: 1))
                                .frame(width: 6, height: 6)
                                .offset(x: 2, y: -1)
                        }
                    }
                }
                .accessibilityLabel(Text(verbatim: L10n.t("ios_agents_group_button_a11y", "Group Agents")))
                .accessibilityHint(Text(verbatim: L10n.t("ios_agents_group_button_hint_a11y", "Changes how the list is grouped")))
                .accessibilityIdentifier("agents-group-menu")

                if canCreateAgents {
                    Button {
                        showsCreateAgent = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 17, weight: .semibold))
                    }
                    .accessibilityLabel(Text(verbatim: L10n.t("ios_agent_create_new", "New Agent")))
                    .raftLargeContent(systemImage: "plus", label: L10n.t("ios_agent_create_new", "New Agent"))
                    .accessibilityIdentifier("agents-new")
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if showsBanner, store.phase == .loaded {
                StatusBanner(updatedAt: store.lastLoadedAt ?? workspace.lastConnectedAt)
                    .padding(.vertical, 4)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.25), value: showsBanner)
        .refreshable { await detachedRefresh { await store.load() } }
        .task { await store.refreshIfStale() }
        .subscribesAgentActivity(workspace, store.agents.values.filter { !$0.isDeleted }.map(\.id))
        .task(id: store.phase == .loading) {
            showsSkeleton = false
            guard store.phase == .loading || store.phase == .idle else { return }
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { showsSkeleton = true }
        }
        .sheet(isPresented: $showsCreateAgent) {
            CreateAgentSheet { created, bufferedDMIds in
                CreatedAgentNavigator.openDirectMessageOrToast(
                    agent: created,
                    bufferedDMChannelIds: bufferedDMIds,
                    workspace: workspace,
                    model: model
                )
            }
        }
        .agentControlConfirmations($request)
        .safariSheet($webURL)
        .accessibilityIdentifier("agents-page")
    }

    @ViewBuilder private var content: some View {
        switch store.phase {
        case .idle, .loading:
            if showsSkeleton {
                AgentsSkeleton().padding(.top, 18)
            }
        case .failed:
            LoadErrorView(title: L10n.t("ios_agents_load_failed", "Couldn’t load agents")) {
                Task { await store.load() }
            }
        case .loaded:
            if store.isEmpty {
                EmptyStateView(
                    title: L10n.t("ios_agents_empty_title", "No agents yet"),
                    detail: canCreateAgents
                        ? L10n.t("ios_agents_empty_detail_can_create", "Tap New Agent to create one. When it joins this server, you’ll see what it’s working on here.")
                        : L10n.t("ios_agents_empty_detail", "Agents are created on the web. When one joins this server, you’ll see what it’s working on here.")
                ) {
                    IllustrationSticker(systemImage: "cpu", color: .raftStone)
                } actions: {
                    if canCreateAgents {
                        VStack(spacing: 12) {
                            PrimaryButton(title: L10n.t("ios_agent_create_new", "New Agent"), systemImage: "plus") {
                                showsCreateAgent = true
                            }
                            .frame(maxWidth: 240)
                            .accessibilityIdentifier("agents-empty-new")

                            Button {
                                webURL = model.agentWebURL(nil)
                            } label: {
                                HStack(spacing: 4) {
                                    Text(verbatim: L10n.t("ios_open_web", "Open on the web"))
                                        .underline(true, color: .raftTextSecondary)
                                    Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .bold))
                                }
                                .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                                .foregroundStyle(Color.raftTextSecondary)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("agents-open-web")
                        }
                    } else {
                        SecondaryButton(title: L10n.t("ios_open_web", "Open on the web"), systemImage: "arrow.up.right", compact: true) {
                            webURL = model.agentWebURL(nil)
                        }
                        .accessibilityIdentifier("agents-open-web")
                    }
                }
            } else {
                list
            }
        }
    }

    private var list: some View {
        let allItems = store.agents.values.map(store.item)
        let sections = AgentListGrouping.sections(
            items: allItems,
            mode: effectiveGroupMode,
            currentUserId: workspace.currentUserId,
            machines: Array(store.machines.values),
            creatorName: { agent in
                guard let cid = agent.creatorId, !cid.isEmpty else { return nil }
                if agent.creatorType?.lowercased() == "agent" {
                    return store.agent(cid)?.visibleName ?? agent.creatorName
                }
                if let member = workspace.directory.members[cid] {
                    let name = [member.displayName, member.name].compactMap { $0 }.first { !$0.isEmpty }
                    if let name { return name }
                }
                return agent.creatorName
            }
        )
        return TimelineView(.periodic(from: .now, by: 30)) { context in
            LazyVStack(spacing: 0) {
                ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                    AgentListSectionView(
                        section: section,
                        mode: effectiveGroupMode,
                        now: context.date,
                        top: index == 0 ? 0 : 24,
                        request: $request
                    )
                }
                if !workspace.isOffline {
                    footer
                }
            }
            .padding(.top, 18)
            .padding(.bottom, workspace.isOffline ? 130 : 0)
        }
    }

    private func groupModeTitle(_ mode: AgentListGroupMode) -> String {
        switch mode {
        case .status: L10n.t("ios_agents_group_by_status", "Status")
        case .creator: L10n.t("ios_agents_group_by_creator", "Creator")
        case .computer: L10n.t("ios_agents_group_by_computer", "Computer")
        case .none: L10n.t("ios_agents_group_none", "None (A–Z)")
        }
    }

    private func groupModeIcon(_ mode: AgentListGroupMode) -> String {
        switch mode {
        case .status: "circle.dotted.circle"
        case .creator: "person.2"
        case .computer: "laptopcomputer"
        case .none: "textformat.abc"
        }
    }

    private var footer: some View {
        VStack(spacing: 6) {
            Text(verbatim: canCreateAgents
                 ? L10n.t("ios_agents_web_footer_can_create", "Change Agent settings on the web.")
                 : L10n.t("ios_agents_web_footer", "Create agents and change their settings on the web."))
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextTertiary)
                .multilineTextAlignment(.center)
            Button {
                webURL = model.agentWebURL(nil)
            } label: {
                HStack(spacing: 4) {
                    Text(verbatim: L10n.t("ios_agents_manage_web", "Manage on the web"))
                        .underline(true, color: .raftTextSecondary)
                        .baselineOffset(0)
                    Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .bold))
                }
                .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                .foregroundStyle(Color.raftTextSecondary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("agents-manage-web")
        }
        .padding(.horizontal, 32)
        .padding(.top, 30)
        .padding(.bottom, 130)
    }
}

// MARK: Group

private struct AgentListSectionView: View {
    let section: AgentListSection
    let mode: AgentListGroupMode
    let now: Date
    let top: CGFloat
    @Binding var request: AgentControlRequest?

    var body: some View {
        VStack(spacing: 0) {
            if let title = section.title {
                HStack(alignment: .center, spacing: 6) {
                    if let online = section.isComputerOnline {
                        ComputerDot(online: online)
                    }
                    Text(verbatim: title)
                        .font(mode == .computer && section.isComputerOnline != nil
                            ? .custom(RaftFont.monoBold, size: 13, relativeTo: .footnote)
                            : RaftFont.footnoteStrong.font
                        )
                        .foregroundStyle(Color.raftTextSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if section.isCreatorAgent {
                        Text(verbatim: L10n.t("ios_agents_creator_agent_badge", "Agent"))
                            .raftFont(.grotesk(RaftFont.semibold, 11, relativeTo: .caption2))
                            .foregroundStyle(Color.raftTextSecondary)
                            .padding(.horizontal, 6)
                            .frame(minHeight: 18)
                            .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    Text(verbatim: String(section.items.count))
                        .raftFont(.monoCaption)
                        .foregroundStyle(Color.raftTextTertiary)
                    Spacer(minLength: 8)
                }
                .padding(.horizontal, 30)
                .padding(.bottom, 8)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: L10n.f("ios_agents_group_a11y", "%1$@, %2$d agents", title, section.items.count)))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("agents-group-\(section.id)")
            }

            RaftGroupCard {
                ForEach(Array(section.items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { RowDivider(inset: 66) }
                    AgentRowButton(item: item, now: now, request: $request)
                }
            }
        }
        .padding(.top, top)
    }
}

// MARK: Row

private struct AgentRowButton: View {
    let item: AgentListItem
    let now: Date
    @Binding var request: AgentControlRequest?
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace

    private var store: AgentsStore { workspace.agents }

    var body: some View {
        let agent = item.agent
        let permissions = store.permissions(for: agent)
        let busyLine = busyLine(agent)
        let computer = store.computerName(for: agent)
        Button {
            model.push(.agent(agent.id))
        } label: {
            AgentRow(item: item, busyLine: busyLine, computer: computer)
        }
        .buttonStyle(RowButtonStyle())
        .raftRowContextMenu {
            menuItems(permissions)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: label(busyLine: busyLine, computer: computer)))
        .accessibilityAddTraits(.isButton)
        .accessibilityActions { a11yActions(permissions) }
        .accessibilityIdentifier("agent-row-\(agent.name)")
    }

    private func busyLine(_ agent: AgentProfile) -> String? {
        guard let detail = store.busyDetail(for: agent, at: now) else { return nil }
        guard item.state.isBusy, let since = item.busySince else { return detail }
        return "\(detail) · \(AgentFormat.duration(since: since, now: now))"
    }

    private func label(busyLine: String?, computer: String?) -> String {
        let agent = item.agent
        var parts = [agent.visibleName, L10n.t("composer_mention_actor_agent", "Agent").lowercased(), item.state.label.lowercased()]
        if let busyLine, item.state.isBusy { parts.append(busyLine) }
        if agent.isExternal {
            parts.append(L10n.t("ios_agents_external", "External"))
        } else if item.state == .computerOffline, let computer {
            parts.append(L10n.f("ios_agents_row_computer_offline_a11y", "computer %1$@ offline", computer))
        } else {
            if let computer { parts.append(L10n.f("ios_agents_row_on_computer_a11y", "on %1$@", computer)) }
            if let runtime = agent.runtimeLabel { parts.append(runtime) }
        }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder private func menuItems(_ permissions: AgentPermissions) -> some View {
        let agent = item.agent
        Button {
            AgentControlRunner.message(agentId: agent.id, workspace: workspace, model: model)
        } label: {
            Label(L10n.t("ios_agent_action_message", "Message"), systemImage: "bubble.left")
        }
        if permissions.showsInterrupt && item.state.isBusy {
            Button {
                request = AgentControlRequest(action: .interrupt, agentId: agent.id, name: agent.visibleName)
            } label: {
                Label(L10n.t("ios_agent_action_interrupt_turn", "Interrupt turn"), systemImage: "stop.circle")
            }
        }
        if permissions.showsStop {
            Button(role: .destructive) {
                request = AgentControlRequest(action: .stop, agentId: agent.id, name: agent.visibleName)
            } label: {
                Label(L10n.t("ios_agent_action_stop", "Stop"), systemImage: "power")
            }
        }
        if permissions.showsStart {
            Button {
                AgentControlRunner.run(.start, agentId: agent.id, name: agent.visibleName, store: store, model: model)
            } label: {
                Label(L10n.t("ios_agents_action_start", "Start"), systemImage: "play.fill")
            }
            .disabled(!permissions.canStart)
        }
    }

    @ViewBuilder private func a11yActions(_ permissions: AgentPermissions) -> some View {
        let agent = item.agent
        Button(L10n.t("ios_agent_action_message", "Message")) {
            AgentControlRunner.message(agentId: agent.id, workspace: workspace, model: model)
        }
        if permissions.showsInterrupt && item.state.isBusy {
            Button(L10n.t("ios_agent_action_interrupt_turn", "Interrupt turn")) {
                request = AgentControlRequest(action: .interrupt, agentId: agent.id, name: agent.visibleName)
            }
        }
        if permissions.showsStop {
            Button(L10n.t("ios_agent_action_stop", "Stop")) {
                request = AgentControlRequest(action: .stop, agentId: agent.id, name: agent.visibleName)
            }
        }
        if permissions.showsStart && permissions.canStart {
            Button(L10n.t("ios_agents_action_start", "Start")) {
                AgentControlRunner.run(.start, agentId: agent.id, name: agent.visibleName, store: store, model: model)
            }
        }
    }
}

/// One agent: avatar with light, name (and Stopped / Error), what it is doing, computer · runtime.
struct AgentRow: View {
    let item: AgentListItem
    let busyLine: String?
    let computer: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let agent = item.agent
        HStack(alignment: .top, spacing: 12) {
            AgentAvatar(agent: agent, state: item.state)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 8) {
                    Text(verbatim: agent.visibleName)
                        .raftFont(.rowTitle)
                        .foregroundStyle(Color.raftTextPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if item.state == .stopped || item.state == .error {
                        Text(verbatim: item.state.label)
                            .raftFont(.grotesk(RaftFont.medium, 12, relativeTo: .caption))
                            .foregroundStyle(Color.raftTextTertiary)
                    }
                }
                if let busyLine {
                    Text(verbatim: busyLine)
                        .raftFont(.grotesk(RaftFont.medium, 13, relativeTo: .footnote))
                        .foregroundStyle(Color.raftTextSecondary)
                        .lineLimit(1)
                        .transition(.opacity)
                }
                computerLine
                    .padding(.top, 2)
            }
            .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: busyLine == nil)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var computerLine: some View {
        let agent = item.agent
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                if agent.isExternal {
                    Text(verbatim: L10n.t("ios_agents_external", "External"))
                        .foregroundStyle(Color.raftTextTertiary)
                    if let runtime = agent.runtimeLabel {
                        Text(verbatim: runtime)
                    }
                } else {
                    if let computer {
                        HStack(spacing: 5) {
                            ComputerDot(online: item.state != .computerOffline)
                            Text(verbatim: computer)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    if item.state == .computerOffline {
                        Text(verbatim: L10n.t("ios_agents_computer_offline", "Computer offline"))
                            .raftFont(.grotesk(RaftFont.semibold, 12, relativeTo: .caption))
                            .foregroundStyle(Color.raftTextSecondary)
                            .lineLimit(1)
                    } else if let runtime = agent.runtimeLabel {
                        Text(verbatim: runtime)
                            .lineLimit(1)
                    }
                }
            }
            .raftFont(.monoCaption)
            .foregroundStyle(Color.raftTextTertiary)
        } else {
            HStack(spacing: 5) {
                if agent.isExternal {
                    Text(verbatim: L10n.t("ios_agents_external", "External"))
                        .foregroundStyle(Color.raftTextTertiary)
                    if let runtime = agent.runtimeLabel {
                        Text(verbatim: "·")
                        Text(verbatim: runtime).layoutPriority(1)
                    }
                } else {
                    if let computer {
                        ComputerDot(online: item.state != .computerOffline)
                        Text(verbatim: computer)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    if item.state == .computerOffline {
                        if computer != nil { Text(verbatim: "·") }
                        Text(verbatim: L10n.t("ios_agents_computer_offline", "Computer offline"))
                            .raftFont(.grotesk(RaftFont.semibold, 12, relativeTo: .caption))
                            .foregroundStyle(Color.raftTextSecondary)
                            .fixedSize()
                    } else if let runtime = agent.runtimeLabel {
                        if computer != nil { Text(verbatim: "·") }
                        Text(verbatim: runtime)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }
            .raftFont(.monoCaption)
            .foregroundStyle(Color.raftTextTertiary)
            .lineLimit(1)
        }
    }
}

// MARK: Skeleton (50b)

private struct AgentsSkeleton: View {
    var body: some View {
        VStack(spacing: 24) {
            group(header: 90, names: [80, 60], threeLines: true)
            group(header: 70, names: [70, 90, 56], threeLines: false)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: L10n.t("ios_loading", "Loading")))
    }

    private func group(header: CGFloat, names: [CGFloat], threeLines: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SkeletonBlock(width: header, height: 12)
                .padding(.horizontal, 30)
            RaftGroupCard {
                ForEach(Array(names.enumerated()), id: \.offset) { index, width in
                    if index > 0 { RowDivider(inset: 66) }
                    HStack(alignment: .top, spacing: 12) {
                        SkeletonBlock(width: 40, height: 40)
                        VStack(alignment: .leading, spacing: 8) {
                            SkeletonBlock(width: width, height: 14)
                            SkeletonBlock(width: 150, height: 10)
                            if threeLines { SkeletonBlock(width: 110, height: 10) }
                        }
                        .padding(.top, 3)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 12)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 64)
                }
            }
        }
    }
}
