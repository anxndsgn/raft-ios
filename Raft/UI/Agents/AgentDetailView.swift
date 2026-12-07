import SwiftUI
import UIKit

// MARK: 51 Agent detail (§16.4)

/// One agent: Scheme A native drill-down root page (§24.2).
/// Hero → Actions → Pending Approvals Banner (conditional) → Activity & Management Card (conditional)
/// → Info & Usage Card → Skills → Reminders (or Archived read-only state).
struct AgentDetailView: View {
    let agentId: String

    private enum ActiveSheet: Identifiable, Hashable {
        case editProfile(focus: AgentProfileField)
        case editRole
        case editAvatar
        case editRuntime
        case archive

        var id: Int { hashValue }
    }

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @State private var request: AgentControlRequest?
    @State private var resetRequest: AgentResetRequest?
    @State private var activeSheet: ActiveSheet?
    @State private var webURL: URL?
    @State private var showsTitle = false
    @State private var width: CGFloat = 390
    #if DEBUG
    @State private var previewSheetOpened = false
    #endif

    private var store: AgentsStore { workspace.agents }
    private var advStore: AgentAdvancedStore { workspace.agentAdvanced }

    private var agent: AgentProfile? {
        store.agent(agentId) ?? advStore.archivedFallbackProfile(for: agentId)
    }

    private var isArchived: Bool {
        if let agent, agent.isDeleted { return true }
        return advStore.archivedSummary(for: agentId) != nil || advStore.archiveDetails[agentId]?.value != nil
    }

    private func advPermissions(for agent: AgentProfile) -> AgentAdvancedPermissions {
        AgentAdvancedPermissions.resolve(
            agent: agent,
            role: store.serverRole,
            currentUserId: workspace.currentUserId
        )
    }

    private var isRemoteProfileOnly: Bool {
        guard let agent else { return false }
        return !store.permissions(for: agent).showsProfile
    }

    var body: some View {
        Group {
            if let agent, isArchived {
                archivedPage(agent)
            } else if let agent, !agent.isDeleted {
                page(agent)
            } else if store.missing.contains(agentId) {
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
            if let agent, !isArchived, !agent.isDeleted {
                ToolbarItem(placement: .topBarTrailing) {
                    moreMenu(agent)
                }
            }
        }
        .task {
            if store.phase != .loaded { await store.load() }
            if isArchived {
                await advStore.loadArchiveDetail(agentId)
            } else if let resolved = agent {
                let perms = advPermissions(for: resolved)
                let hasPrivate = perms.canViewPrivateSurfaces && !store.isPrivate(agentId)
                let remoteOnly = isRemoteProfileOnly
                async let detailTask: Void = store.loadDetail(agentId)
                async let suppTask: Void = advStore.loadDetailSupplementary(
                    agentId: agentId,
                    isArchived: false,
                    isRemoteProfileOnly: remoteOnly,
                    hasPrivateAccess: hasPrivate
                )
                _ = await (detailTask, suppTask)
            } else {
                await store.loadDetail(agentId)
                if let resolved = agent {
                    let perms = advPermissions(for: resolved)
                    await advStore.loadDetailSupplementary(
                        agentId: agentId,
                        isArchived: false,
                        isRemoteProfileOnly: isRemoteProfileOnly,
                        hasPrivateAccess: perms.canViewPrivateSurfaces && !store.isPrivate(agentId)
                    )
                }
            }
            #if DEBUG
            if !previewSheetOpened {
                switch PreviewGallery.screen {
                case "adv-edit-profile-name":
                    previewSheetOpened = true
                    activeSheet = .editProfile(focus: .name)
                case "adv-edit-profile-desc", "adv-edit-profile-legacy", "adv-edit-profile-legacy-edited":
                    previewSheetOpened = true
                    activeSheet = .editProfile(focus: .description)
                case "adv-edit-avatar":
                    previewSheetOpened = true
                    activeSheet = .editAvatar
                case "adv-edit-runtime", "adv-edit-runtime-empty":
                    previewSheetOpened = true
                    activeSheet = .editRuntime
                case "adv-archive":
                    previewSheetOpened = true
                    activeSheet = .archive
                default:
                    break
                }
            }
            #endif
        }
        .subscribesAgentActivity(workspace, isArchived ? [] : [agentId])
        .agentControlConfirmations($request)
        .agentResetConfirmations($resetRequest)
        .safariSheet($webURL)
        .sheet(item: $activeSheet) { sheet in
            if let agent {
                switch sheet {
                case .editProfile(let focus):
                    EditAgentProfileSheet(agent: agent, initialFocus: focus)
                case .editRole:
                    AgentServerRoleSheet(agent: agent)
                case .editAvatar:
                    EditAgentAvatarSheet(agent: agent)
                case .editRuntime:
                    EditAgentRuntimeSheet(agent: agent)
                case .archive:
                    ArchiveAgentSheet(agent: agent) {
                        Task { await advStore.loadArchiveDetail(agent.id, force: true) }
                    }
                }
            }
        }
    }

    private func moreMenu(_ agent: AgentProfile) -> some View {
        let perms = advPermissions(for: agent)
        let readOnly = workspace.preferences.readOnly
        let canEditAny = !readOnly && !isRemoteProfileOnly && (perms.canEditProfile || perms.canEditRuntime)
        let canResetAny = !readOnly && !isRemoteProfileOnly && !agent.isExternal && (perms.canRestartOrResetSession || perms.canFullReset)

        return Menu {
            // Section 1: Edit
            if canEditAny {
                Section {
                    if perms.canEditProfile {
                        Button {
                            activeSheet = .editProfile(focus: .name)
                        } label: {
                            Label(L10n.t("ios_agent_edit_profile_title", "Edit profile"), systemImage: "pencil")
                        }
                        .accessibilityIdentifier("agent-menu-edit-profile")
                        Button {
                            activeSheet = .editAvatar
                        } label: {
                            Label(L10n.t("ios_agent_edit_avatar_title", "Edit avatar"), systemImage: "face.smiling")
                        }
                    }
                    if perms.canEditRuntime {
                        Button {
                            activeSheet = .editRuntime
                        } label: {
                            Label(L10n.t("ios_agent_edit_runtime_action", "Edit runtime config"), systemImage: "slider.horizontal.3")
                        }
                    }
                }
            }

            // Section 2: Runtime control
            if canResetAny {
                Section {
                    if perms.canRestartOrResetSession {
                        Button {
                            resetRequest = AgentResetRequest(
                                mode: .restart,
                                agentId: agent.id,
                                agentName: agent.visibleName,
                                computerName: store.computerName(for: agent)
                            )
                        } label: {
                            Label(L10n.t("ios_agent_action_restart", "Restart"), systemImage: "arrow.clockwise")
                        }
                        Button {
                            resetRequest = AgentResetRequest(
                                mode: .session,
                                agentId: agent.id,
                                agentName: agent.visibleName,
                                computerName: store.computerName(for: agent)
                            )
                        } label: {
                            Label(L10n.t("ios_agent_action_reset_session", "Reset session"), systemImage: "arrow.counterclockwise")
                        }
                    }
                    if perms.canFullReset {
                        Button(role: .destructive) {
                            resetRequest = AgentResetRequest(
                                mode: .full,
                                agentId: agent.id,
                                agentName: agent.visibleName,
                                computerName: store.computerName(for: agent)
                            )
                        } label: {
                            Label(L10n.t("ios_agent_action_full_reset", "Full reset"), systemImage: "trash.slash")
                        }
                    }
                }
            }

            // Section 3: General
            Section {
                Button {
                    UIPasteboard.general.string = agent.handle
                    model.showToast(.success(L10n.t("common_copied", "Copied")))
                } label: {
                    Label(L10n.t("ios_agent_copy_handle", "Copy handle"), systemImage: "at")
                }
                if !isRemoteProfileOnly {
                    Button {
                        webURL = model.agentWebURL(agentId)
                    } label: {
                        Label(L10n.t("ios_agents_manage_web", "Manage on the web"), systemImage: "arrow.up.right.square")
                    }
                }
            }

            // Section 4: Archive
            if !readOnly && !isRemoteProfileOnly && perms.canArchive {
                Section {
                    Button(role: .destructive) {
                        activeSheet = .archive
                    } label: {
                        Label(L10n.t("ios_agent_action_archive", "Archive Agent"), systemImage: "archivebox")
                    }
                }
            }
        } label: {
            Label(L10n.t("ios_task_more", "More options"), systemImage: "ellipsis")
        }
        .accessibilityIdentifier("agent-more")
    }

    private func page(_ agent: AgentProfile) -> some View {
        let perms = advPermissions(for: agent)
        let readOnly = workspace.preferences.readOnly
        let hasPrivate = perms.canViewPrivateSurfaces && !store.isPrivate(agent.id) && !isRemoteProfileOnly
        let appSummary = advStore.appAccessSummary(for: agent.id)
        let pendingCount = appSummary?.pendingCount ?? 0

        return TimelineView(.periodic(from: .now, by: 60)) { context in
            ScrollView {
                VStack(spacing: 0) {
                    AgentHero(
                        agent: agent,
                        state: store.state(of: agent),
                        now: context.date,
                        narrow: width < 340,
                        isResetting: advStore.resetInFlight[agent.id] != nil,
                        canEditProfile: perms.canEditProfile && !readOnly && !isRemoteProfileOnly,
                        onEditAvatar: { activeSheet = .editAvatar },
                        onEditName: { activeSheet = .editProfile(focus: .name) },
                        onEditDescription: { activeSheet = .editProfile(focus: .description) }
                    )

                    AgentActions(agent: agent, width: width, request: $request)
                        .padding(.top, 20)
                        .padding(.horizontal, 16)

                    if hasPrivate && pendingCount > 0 {
                        PendingAppAccessBanner(
                            count: pendingCount,
                            firstPendingAppName: appSummary?.firstPendingAppName
                        ) {
                            model.push(.agentAppAccess(agent.id))
                        }
                        .padding(.top, 16)
                    }

                    if hasPrivate {
                        AgentManagementCard(agent: agent, now: context.date)
                            .padding(.top, 18)
                    }

                    VStack(spacing: 0) {
                        AgentSectionHeader(
                            title: hasPrivate
                                ? L10n.t("ios_agent_section_config_usage", "Config & usage")
                                : L10n.t("ios_agent_section_basic_info", "Basic info")
                        )
                        AgentInfoCard(
                            agent: agent,
                            now: context.date,
                            canEditRuntime: perms.canEditRuntime && !readOnly && !isRemoteProfileOnly,
                            canEditServerRole: perms.canEditServerRole && !readOnly && !isRemoteProfileOnly,
                            isArchived: false,
                            onEditRuntime: { activeSheet = .editRuntime },
                            onEditServerRole: { activeSheet = .editRole }
                        )
                    }
                    .padding(.top, 18)

                    if !isRemoteProfileOnly {
                        AgentSkillsSection(agent: agent)
                    }

                    if !isRemoteProfileOnly {
                        if !hasPrivate {
                            Text(verbatim: L10n.f("ios_agent_activity_permission_note", "Only admins and %1$@’s creator can see its activity, usage, workspace, and permissions.", agent.visibleName))
                                .raftFont(.footnote)
                                .foregroundStyle(Color.raftTextSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 30)
                                .padding(.top, 12)
                                .accessibilityIdentifier("agent-private-note")
                        } else {
                            AgentRemindersSection(agent: agent, now: context.date)
                                .padding(.top, 20)
                        }
                    }
                }
                .padding(.bottom, 44)
            }
            .scrollContentBackground(.hidden)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > 150
            } action: { _, past in
                showsTitle = past
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .refreshable {
                await detachedRefresh {
                    let remoteOnly = isRemoteProfileOnly
                    async let machinesTask: Void = store.refreshMachines()
                    async let detailTask: Void = store.loadDetail(agentId)
                    async let suppTask: Void = advStore.loadDetailSupplementary(
                        agentId: agentId,
                        isArchived: false,
                        isRemoteProfileOnly: remoteOnly,
                        hasPrivateAccess: hasPrivate
                    )
                    _ = await (machinesTask, detailTask, suppTask)
                }
            }
        }
        .accessibilityIdentifier("agent-detail")
    }

    private func archivedPage(_ agent: AgentProfile) -> some View {
        let detail = advStore.archiveDetails[agent.id]?.value
        let summary = advStore.archivedSummary(for: agent.id)
        let workspaceState = detail?.workspaceState ?? summary?.workspaceState ?? .unknown
        let computerName = detail?.machineName ?? summary?.machineName ?? store.computerName(for: agent)

        return TimelineView(.periodic(from: .now, by: 60)) { context in
            ScrollView {
                VStack(spacing: 0) {
                    // Archived Hero: desaturated avatar, stone Archived chip, no actions
                    VStack(spacing: 0) {
                        ArchivedAgentAvatar(avatarUrl: agent.avatarUrl, pixelKey: agent.pixelKey, side: 72, radius: 8, hero: true)
                            .hardShadow(3)
                            .padding(.top, 9)
                        Text(verbatim: agent.visibleName)
                            .raftFont(.grotesk(RaftFont.bold, 24, relativeTo: .title2))
                            .tracking(-0.24)
                            .foregroundStyle(Color.raftTextPrimary)
                            .lineLimit(1)
                            .padding(.horizontal, width < 340 ? 24 : 72)
                            .padding(.top, 14)
                            .accessibilityAddTraits(.isHeader)
                        Text(verbatim: L10n.t("ios_agent_archived_badge", "Archived"))
                            .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                            .foregroundStyle(Color.raftTextSecondary)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 26)
                            .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .padding(.top, 6)
                            .accessibilityIdentifier("agent-archived-badge")
                        Text(verbatim: [agent.handle, agent.runtimeLabel].compactMap { $0 }.joined(separator: " · "))
                            .raftFont(.monoCaption)
                            .foregroundStyle(Color.raftTextTertiary)
                            .lineLimit(1)
                            .padding(.top, 6)
                            .padding(.horizontal, 24)
                    }
                    .frame(maxWidth: .infinity)

                    ArchivedAgentStatusCard(agent: agent, detail: detail)
                        .padding(.top, 20)

                    if workspaceState == .onComputer {
                        RaftGroupCard {
                            AgentDrillDownRow(
                                systemImage: "folder",
                                title: L10n.t("ios_agent_entry_workspace", "Workspace"),
                                summary: {
                                    let comp = computerName ?? L10n.t("ios_agent_info_computer", "Computer")
                                    return "\(comp) · \(L10n.t("ios_agent_workspace_readonly_badge", "Read-only"))"
                                }()
                            ) {
                                model.push(.agentWorkspace(agent.id))
                            }
                            .accessibilityIdentifier("archived-detail-workspace-entry")
                        }
                        .padding(.top, 16)
                    }

                    AgentInfoCard(
                        agent: agent,
                        now: context.date,
                        canEditRuntime: false,
                        canEditServerRole: false,
                        isArchived: true,
                        onEditRuntime: {},
                        onEditServerRole: {}
                    )
                    .padding(.top, 16)
                }
                .padding(.bottom, 44)
            }
            .scrollContentBackground(.hidden)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > 150
            } action: { _, past in
                showsTitle = past
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .refreshable {
                await detachedRefresh {
                    await advStore.loadArchiveDetail(agent.id, force: true)
                }
            }
        }
        .accessibilityIdentifier("agent-archived-detail")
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
    let isResetting: Bool
    let canEditProfile: Bool
    let onEditAvatar: () -> Void
    let onEditName: () -> Void
    let onEditDescription: () -> Void
    @Environment(Workspace.self) private var workspace

    private var store: AgentsStore { workspace.agents }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if canEditProfile {
                    Button(action: onEditAvatar) {
                        AgentAvatar(agent: agent, state: state, side: 72, radius: 8, light: 15, lightOffset: 5, ringWidth: 2, ring: .raftCanvasWarm, hero: true)
                            .overlay(alignment: .topTrailing) {
                                ZStack {
                                    Circle()
                                        .fill(Color.raftCard)
                                        .overlay(Circle().strokeBorder(Color.raftInk, lineWidth: 1.25))
                                    Image(systemName: "pencil")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(Color.raftTextPrimary)
                                }
                                .frame(width: 22, height: 22)
                                .offset(x: 6, y: -6)
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: L10n.t("ios_agent_edit_avatar_title", "Edit avatar")))
                    .accessibilityIdentifier("agent-hero-edit-avatar")
                } else {
                    AgentAvatar(agent: agent, state: state, side: 72, radius: 8, light: 15, lightOffset: 5, ringWidth: 2, ring: .raftCanvasWarm, hero: true)
                }
            }
            .padding(.top, 9)

            Group {
                if canEditProfile {
                    Button(action: onEditName) {
                        HStack(spacing: 6) {
                            Text(verbatim: agent.visibleName)
                                .raftFont(.grotesk(RaftFont.bold, 24, relativeTo: .title2))
                                .tracking(-0.24)
                                .foregroundStyle(Color.raftTextPrimary)
                                .lineLimit(1)
                            Image(systemName: "pencil")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Color.raftTextTertiary)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: L10n.t("ios_agent_edit_profile_a11y", "Edit Agent profile")))
                    .accessibilityValue(Text(verbatim: agent.visibleName))
                    .accessibilityHint(Text(verbatim: L10n.t("ios_agent_edit_profile_hint_a11y", "Opens name and description editor")))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("agent-hero-edit-name")
                } else {
                    Text(verbatim: agent.visibleName)
                        .raftFont(.grotesk(RaftFont.bold, 24, relativeTo: .title2))
                        .tracking(-0.24)
                        .foregroundStyle(Color.raftTextPrimary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, narrow ? 24 : 56)
            .padding(.top, 12)
            .accessibilityAddTraits(.isHeader)

            HStack(spacing: 6) {
                if isResetting {
                    ProgressView().controlSize(.mini)
                }
                AgentStatusChip(state: state, external: agent.isExternal, text: chipText)
            }
            .padding(.top, 6)
            .padding(.horizontal, 16)

            Text(verbatim: [agent.handle, agent.runtimeLabel].compactMap { $0 }.joined(separator: " · "))
                .raftFont(.monoCaption)
                .foregroundStyle(Color.raftTextTertiary)
                .lineLimit(1)
                .padding(.top, 6)
                .padding(.horizontal, 24)

            if store.permissions(for: agent).showsProfile {
                if let description = agent.description?.trimmingCharacters(in: .whitespacesAndNewlines), !description.isEmpty {
                    AgentDescription(text: description, onEdit: canEditProfile ? onEditDescription : nil)
                        .padding(.top, 10)
                    .padding(.horizontal, 32)
                } else if canEditProfile {
                    Button(action: onEditDescription) {
                        HStack(spacing: 5) {
                            Image(systemName: "plus")
                                .font(.system(size: 12, weight: .semibold))
                            Text(verbatim: L10n.t("ios_agent_edit_desc_add", "Add a description"))
                                .raftFont(.grotesk(RaftFont.medium, 14, relativeTo: .subheadline))
                        }
                        .foregroundStyle(Color.raftTextTertiary)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 8)
                    .accessibilityHint(Text(verbatim: L10n.t("ios_agent_edit_profile_hint_a11y", "Opens name and description editor")))
                    .accessibilityIdentifier("agent-hero-add-desc")
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var chipText: String {
        if state.isBusy { return store.busyDetail(for: agent, at: now) ?? AgentsStore.detailText(agent) }
        return state.label
    }
}

// MARK: Scheme A Pending Approvals Banner & Activity/Management Drill-Down Card (§24.2)

private struct PendingAppAccessBanner: View {
    let count: Int
    var firstPendingAppName: String? = nil
    let action: () -> Void

    private var labelText: String {
        if count == 1, let appName = firstPendingAppName, !appName.isEmpty {
            return L10n.f("ios_agent_pending_banner_single_named", "%1$@ is waiting for approval", appName)
        }
        return L10n.f("ios_agent_pending_banner_count", "%1$d pending app requests", count)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "bell.badge.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.raftWarning)
                    .accessibilityHidden(true)
                Text(verbatim: labelText)
                    .raftFont(.grotesk(RaftFont.semibold, 14, relativeTo: .subheadline))
                    .foregroundStyle(Color.raftTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 6)
                HStack(spacing: 3) {
                    Text(verbatim: L10n.t("ios_agent_pending_banner_action", "Review"))
                        .raftFont(.grotesk(RaftFont.semibold, 13.5, relativeTo: .footnote))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                }
                .foregroundStyle(Color.raftTextPrimary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .background(Color.raftHighlight, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.raftHighlightStroke, lineWidth: 1)
            )
            .padding(.horizontal, 16)
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text(verbatim: L10n.t("ios_agent_pending_banner_hint_a11y", "Opens App access to review pending requests")))
        .accessibilityIdentifier("agent-pending-apps-banner")
    }
}

private struct AgentManagementCard: View {
    let agent: AgentProfile
    let now: Date

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace

    private var store: AgentsStore { workspace.agents }
    private var advStore: AgentAdvancedStore { workspace.agentAdvanced }

    private var isActivityLive: Bool {
        if store.state(of: agent).isBusy { return true }
        let entries = store.logs[agent.id]?.value ?? []
        return AgentSubagentLineageBuilder.build(from: entries).runs.contains(where: { $0.status.isRunning })
    }

    private var activitySummary: String {
        let entries = store.logs[agent.id]?.value ?? []
        let runs = AgentSubagentLineageBuilder.build(from: entries).runs
        let runningSubs = runs.filter { $0.status.isRunning }.count
        if store.state(of: agent).isBusy || runningSubs > 0 {
            if runningSubs > 0 {
                return L10n.f("ios_agent_row_activity_running_subagents", "Running · %1$d sub-agents", runningSubs)
            }
            return L10n.t("ios_agent_subagent_status_running", "Running")
        }
        if store.state(of: agent) == .computerOffline {
            return L10n.t("member_label_offline", "Offline")
        }
        let stepCount = AgentStep.steps(entries).count
        if stepCount > 0 {
            return L10n.f("ios_agent_row_activity_recent_events", "%1$d recent events", stepCount)
        }
        return L10n.t("ios_agent_row_activity_none", "No recent activity")
    }

    private var workspaceSummary: String {
        guard let comp = store.computerName(for: agent), !comp.isEmpty else {
            return L10n.t("ios_agent_workspace_readonly_badge", "Read-only")
        }
        if store.state(of: agent) == .computerOffline {
            return L10n.f("ios_agent_row_workspace_offline", "%1$@ · Offline", comp)
        }
        return L10n.f("ios_agent_row_workspace_readonly", "%1$@ · Read-only", comp)
    }

    private var chatsSummaryText: String? {
        guard let sum = advStore.chatsSummary(for: agent.id) else { return nil }
        if sum.channelCount == 0 && sum.dmCount == 0 {
            return L10n.t("ios_agent_row_chats_none", "None")
        }
        let ch = L10n.f("ios_agent_row_chats_channels_count", "%1$d channels", sum.channelCount)
        let dm = L10n.f("ios_agent_row_chats_dms_count", "%1$d DMs", sum.dmCount)
        return L10n.f("ios_agent_row_chats_pair", "%1$@ · %2$@", ch, dm)
    }

    private var scopesSummaryText: String? {
        guard let state = advStore.builtinScopes[agent.id]?.value else { return nil }
        let mode = state.isCustom
            ? L10n.t("ios_agent_scopes_mode_custom", "Custom")
            : L10n.t("ios_agent_scopes_mode_default", "Default")
        return L10n.f("ios_agent_row_scopes_summary", "%1$@ · %2$d/%3$d", mode, state.enabledCount, 14)
    }

    private var activityA11yLabel: String {
        let entries = store.logs[agent.id]?.value ?? []
        let runningSubs = AgentSubagentLineageBuilder.build(from: entries).runs.filter { $0.status.isRunning }.count
        if (store.state(of: agent).isBusy || runningSubs > 0), runningSubs > 0 {
            return L10n.f("ios_agent_entry_activity_running_subagents_a11y", "Activity, running, %1$d sub-agents", runningSubs)
        }
        return L10n.f("ios_agent_entry_row_a11y", "%1$@, %2$@", L10n.t("ios_agent_section_activity", "Activity"), activitySummary)
    }

    private var workspaceA11yLabel: String {
        guard let comp = store.computerName(for: agent), !comp.isEmpty else {
            return L10n.f("ios_agent_entry_row_a11y", "%1$@, %2$@", L10n.t("ios_agent_entry_workspace", "Workspace"), workspaceSummary)
        }
        if store.state(of: agent) == .computerOffline {
            return L10n.f("ios_agent_entry_workspace_offline_a11y", "Workspace, %1$@, offline", comp)
        }
        return L10n.f("ios_agent_entry_workspace_readonly_a11y", "Workspace, %1$@, read-only", comp)
    }

    private var chatsA11yLabel: String {
        let title = L10n.t("ios_agent_entry_chats", "Chats")
        guard let sum = advStore.chatsSummary(for: agent.id) else { return title }
        if sum.channelCount == 0 && sum.dmCount == 0 {
            return L10n.f("ios_agent_entry_row_a11y", "%1$@, %2$@", title, L10n.t("ios_agent_row_chats_none", "None"))
        }
        let ch = L10n.f("ios_agent_row_chats_channels_count", "%1$d channels", sum.channelCount)
        let dm = L10n.f("ios_agent_row_chats_dms_count", "%1$d DMs", sum.dmCount)
        return L10n.f("ios_agent_entry_chats_a11y", "Chats, %1$@, %2$@", ch, dm)
    }

    private func appAccessA11yLabel(summary: AgentAppAccessSummary?) -> String {
        let pendingCount = summary?.pendingCount ?? 0
        if pendingCount > 0 {
            return L10n.f("ios_agent_entry_apps_pending_a11y", "App access, %1$d pending requests", pendingCount)
        }
        guard let summary else {
            return L10n.t("ios_agent_entry_app_access", "App access")
        }
        if summary.authorizedAppCount > 0 {
            return L10n.f("ios_agent_entry_apps_authorized_a11y", "App access, %1$d authorized apps", summary.authorizedAppCount)
        }
        return L10n.t("ios_agent_entry_apps_none_a11y", "App access, no authorized apps")
    }

    private var scopesA11yLabel: String {
        guard let state = advStore.builtinScopes[agent.id]?.value else {
            return L10n.t("ios_agent_entry_builtin_scopes", "Built-in permissions")
        }
        let mode = state.isCustom
            ? L10n.t("ios_agent_scopes_mode_custom", "Custom")
            : L10n.t("ios_agent_scopes_mode_default", "Default")
        return L10n.f("ios_agent_entry_scopes_a11y", "Built-in permissions, %1$@, %2$d of %3$d enabled", mode, state.enabledCount, 14)
    }

    var body: some View {
        let appSummary = advStore.appAccessSummary(for: agent.id)
        let pendingCount = appSummary?.pendingCount ?? 0
        let authCount = appSummary?.authorizedAppCount ?? 0

        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: L10n.t("ios_agent_section_manage", "Activity & management"))
                .raftFont(.grotesk(RaftFont.bold, 13, relativeTo: .footnote))
                .foregroundStyle(Color.raftTextTertiary)
                .padding(.horizontal, 20)
                .padding(.bottom, 6)
                .accessibilityAddTraits(.isHeader)

            RaftGroupCard {
                // 1. Activity
                AgentDrillDownRow(
                    systemImage: "waveform.path.ecg",
                    title: L10n.t("ios_agent_section_activity", "Activity"),
                    summary: activitySummary,
                    highlighted: isActivityLive,
                    liveDot: isActivityLive,
                    accessibilityLabelOverride: activityA11yLabel,
                    accessibilityHintText: L10n.t("ios_agent_entry_activity_hint_a11y", "Opens activity log and sub-agents")
                ) {
                    model.push(.agentLog(agent.id))
                }
                .accessibilityIdentifier("agent-entry-activity")

                // 2. Workspace (hidden for External agents)
                if !agent.isExternal {
                    RowDivider(inset: 54)
                    AgentDrillDownRow(
                        systemImage: "folder",
                        title: L10n.t("ios_agent_entry_workspace", "Workspace"),
                        summary: workspaceSummary,
                        accessibilityLabelOverride: workspaceA11yLabel,
                        accessibilityHintText: L10n.t("ios_agent_entry_workspace_hint_a11y", "Opens read-only workspace files")
                    ) {
                        model.push(.agentWorkspace(agent.id))
                    }
                    .accessibilityIdentifier("agent-entry-workspace")
                }

                // 3. Chats
                RowDivider(inset: 54)
                AgentDrillDownRow(
                    systemImage: "bubble.left.and.bubble.right",
                    title: L10n.t("ios_agent_entry_chats", "Chats"),
                    summary: chatsSummaryText,
                    accessibilityLabelOverride: chatsA11yLabel,
                    accessibilityHintText: L10n.t("ios_agent_entry_chats_hint_a11y", "Opens joined channels and Agent DMs")
                ) {
                    model.push(.agentChats(agent.id))
                }
                .accessibilityIdentifier("agent-entry-chats")

                // 4. App access
                RowDivider(inset: 54)
                AgentDrillDownRow(
                    systemImage: "key",
                    title: L10n.t("ios_agent_entry_app_access", "App access"),
                    summary: pendingCount > 0
                        ? L10n.f("ios_agent_row_apps_pending", "%1$d pending", pendingCount)
                        : (appSummary != nil
                            ? (authCount > 0
                                ? L10n.f("ios_agent_row_apps_authorized", "%1$d authorized", authCount)
                                : L10n.t("ios_agent_row_apps_none", "None"))
                            : nil),
                    badgeCount: pendingCount,
                    accessibilityLabelOverride: appAccessA11yLabel(summary: appSummary),
                    accessibilityHintText: L10n.t("ios_agent_entry_apps_hint_a11y", "Opens app authorization requests and logs")
                ) {
                    model.push(.agentAppAccess(agent.id))
                }
                .accessibilityIdentifier("agent-entry-app-access")

                // 5. Built-in permissions
                RowDivider(inset: 54)
                AgentDrillDownRow(
                    systemImage: "checkmark.shield",
                    title: L10n.t("ios_agent_entry_builtin_scopes", "Built-in permissions"),
                    summary: scopesSummaryText,
                    monoSummary: true,
                    accessibilityLabelOverride: scopesA11yLabel,
                    accessibilityHintText: L10n.t("ios_agent_entry_scopes_hint_a11y", "Opens built-in Raft permissions")
                ) {
                    model.push(.agentBuiltinScopes(agent.id))
                }
                .accessibilityIdentifier("agent-entry-builtin-scopes")
            }
        }
    }
}

struct AgentDrillDownRow: View {
    let systemImage: String
    let title: String
    var summary: String? = nil
    var highlighted: Bool = false
    var liveDot: Bool = false
    var badgeCount: Int = 0
    var monoSummary: Bool = false
    var accessibilityLabelOverride: String? = nil
    var accessibilityHintText: String? = nil
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    private var isAX: Bool { typeSize.isAccessibilitySize }

    private var a11yLabel: String {
        if let accessibilityLabelOverride, !accessibilityLabelOverride.isEmpty {
            return accessibilityLabelOverride
        }
        if let summary, !summary.isEmpty {
            return "\(title), \(summary)"
        }
        return title
    }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(highlighted ? Color.raftHighlight : Color.raftFill)
                        .overlay {
                            if highlighted {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(Color.raftHighlightStroke, lineWidth: 1)
                            }
                        }
                    Image(systemName: systemImage)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(highlighted ? Color(light: Color.raftInk, dark: Color.raftYellow) : Color.raftTextPrimary)
                }
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)

                if isAX {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: title)
                            .raftFont(.grotesk(RaftFont.semibold, 15.5, relativeTo: .body))
                            .foregroundStyle(Color.raftTextPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        trailingBadgeOrSummary
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 8) {
                            Text(verbatim: title)
                                .raftFont(.grotesk(RaftFont.semibold, 15.5, relativeTo: .body))
                                .foregroundStyle(Color.raftTextPrimary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: 8)
                            trailingBadgeOrSummary
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: title)
                                .raftFont(.grotesk(RaftFont.semibold, 15.5, relativeTo: .body))
                                .foregroundStyle(Color.raftTextPrimary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            trailingBadgeOrSummary
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.raftTextTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: a11yLabel))
        .accessibilityHint(Text(verbatim: accessibilityHintText ?? ""))
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var trailingBadgeOrSummary: some View {
        if badgeCount > 0 {
            Text(verbatim: "\(badgeCount)")
                .font(.custom(RaftFont.monoBold, size: 11, relativeTo: .caption2))
                .foregroundStyle(Color.raftInk)
                .padding(.horizontal, 6)
                .frame(minWidth: 19, minHeight: 19)
                .background(Color.raftYellow, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.raftInk, lineWidth: 1))
        } else if let summary, !summary.isEmpty {
            HStack(spacing: 5) {
                if liveDot {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Color.raftYellow)
                        .overlay(RoundedRectangle(cornerRadius: 1.5, style: .continuous).strokeBorder(Color.raftInk, lineWidth: 0.75))
                        .frame(width: 6, height: 6)
                }
                Text(verbatim: summary)
                    .font(monoSummary ? .custom(RaftFont.mono, size: 12, relativeTo: .caption) : .system(size: 13))
                    .foregroundStyle(Color.raftTextTertiary)
                    .lineLimit(isAX ? 2 : 1)
            }
        }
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
    /// Editable agents: tapping the text opens Edit profile on the description (§24.3 A1′ §1).
    var onEdit: (() -> Void)? = nil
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
            .contentShape(Rectangle())
            .onTapGesture { onEdit?() }
            .accessibilityLabel(Text(verbatim: text))
            .accessibilityHint(onEdit == nil ? Text(verbatim: "") : Text(verbatim: L10n.t("ios_agent_edit_profile_hint_a11y", "Opens name and description editor")))
            .accessibilityAddTraits(onEdit == nil ? [] : .isButton)
            .accessibilityAction { onEdit?() }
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
    let canEditRuntime: Bool
    let canEditServerRole: Bool
    let isArchived: Bool
    let onEditRuntime: () -> Void
    let onEditServerRole: () -> Void
    @Environment(Workspace.self) private var workspace
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize

    private var store: AgentsStore { workspace.agents }

    var body: some View {
        let isPrivate = store.isPrivate(agent.id)
        let usage = store.usage[agent.id]
        RaftGroupCard {
            computerRow
            if let runtime = agent.runtimeLabel {
                RowDivider(inset: 14)
                if canEditRuntime {
                    Button(action: onEditRuntime) {
                        row(L10n.t("ios_agent_info_runtime", "Runtime"), chevron: true) {
                            runtimeValue(runtime)
                        }
                    }
                    .buttonStyle(AgentInfoRowPressStyle())
                    .accessibilityIdentifier("agent-info-runtime")
                } else {
                    row(L10n.t("ios_agent_info_runtime", "Runtime")) {
                        runtimeValue(runtime)
                    }
                    .accessibilityIdentifier("agent-info-runtime")
                }
            }
            if !isArchived, let roleLabel = serverRoleDisplay {
                RowDivider(inset: 14)
                if canEditServerRole {
                    Button(action: onEditServerRole) {
                        row(L10n.t("ios_agent_info_server_role", "Server role"), chevron: true) {
                            Text(verbatim: roleLabel)
                                .raftFont(.grotesk(RaftFont.medium, 15, relativeTo: .subheadline))
                                .foregroundStyle(Color.raftTextPrimary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(AgentInfoRowPressStyle())
                    .accessibilityIdentifier("agent-info-role")
                } else {
                    row(L10n.t("ios_agent_info_server_role", "Server role")) {
                        Text(verbatim: roleLabel)
                            .raftFont(.grotesk(RaftFont.medium, 15, relativeTo: .subheadline))
                            .foregroundStyle(Color.raftTextPrimary)
                            .lineLimit(1)
                    }
                    .accessibilityIdentifier("agent-info-role")
                }
            }
            if !isArchived, !isPrivate, !agent.isExternal, usage != .unavailable {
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

    @ViewBuilder
    private func runtimeValue(_ runtime: String) -> some View {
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

    private var serverRoleDisplay: String? {
        switch agent.normalizedServerRole {
        case "admin": return L10n.t("ios_role_admin", "Admin")
        case "member": return L10n.t("ios_role_member", "Member")
        case "owner": return L10n.t("ios_role_owner", "Owner")
        default: return nil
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
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: label)
                        .raftFont(.grotesk(RaftFont.medium, 15, relativeTo: .subheadline))
                        .foregroundStyle(Color.raftTextTertiary)
                    HStack(spacing: 8) { value() }
                }
                .padding(.vertical, 8)
            } else {
                Text(verbatim: label)
                    .raftFont(.grotesk(RaftFont.medium, 15, relativeTo: .subheadline))
                    .foregroundStyle(Color.raftTextTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: 88, alignment: .leading)
                HStack(spacing: 8) { value() }
            }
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
