import SwiftUI
import UIKit

// MARK: Module B1 — Three-tier Reset Confirmations (§24.4 B1)

struct AgentResetRequest: Identifiable, Hashable {
    var mode: AgentResetMode
    var agentId: String
    var agentName: String
    var computerName: String?
    var id: String { "\(mode.rawValue):\(agentId)" }
}

extension View {
    /// `perform`: what to do once confirmed, in place of the reset and its toasts (a DM shows the
    /// restart in its own reminder).
    func agentResetConfirmations(
        _ request: Binding<AgentResetRequest?>,
        perform: ((AgentResetRequest) -> Void)? = nil
    ) -> some View {
        modifier(AgentResetConfirmationsModifier(request: request, perform: perform))
    }
}

private struct AgentResetConfirmationsModifier: ViewModifier {
    @Binding var request: AgentResetRequest?
    let perform: ((AgentResetRequest) -> Void)?
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace

    private var presented: Binding<Bool> {
        Binding(get: { request != nil }, set: { if !$0 { request = nil } })
    }

    private func title(for req: AgentResetRequest) -> String {
        switch req.mode {
        case .restart:
            return L10n.f("ios_agent_restart_confirm_title", "Restart %1$@?", req.agentName)
        case .session:
            return L10n.f("ios_agent_reset_session_confirm_title", "Reset %1$@’s session?", req.agentName)
        case .full:
            return L10n.f("ios_agent_full_reset_confirm_title", "Full reset %1$@?", req.agentName)
        }
    }

    private func detail(for req: AgentResetRequest) -> String {
        switch req.mode {
        case .restart:
            return L10n.t("ios_agent_restart_confirm_detail", "Restarts the runtime process. Conversation context and workspace files are kept.")
        case .session:
            return L10n.t("ios_agent_reset_session_confirm_detail", "Clears the current conversation context and restarts the runtime. Workspace files are kept.")
        case .full:
            return L10n.t("ios_agent_full_reset_confirm_detail", "Clears the conversation context and permanently deletes all files in its workspace. This can’t be undone.")
        }
    }

    private func buttonTitle(for req: AgentResetRequest) -> String {
        switch req.mode {
        case .restart: return L10n.t("ios_agent_action_restart", "Restart")
        case .session: return L10n.t("ios_agent_action_reset_session", "Reset session")
        case .full: return L10n.t("ios_agent_action_full_reset", "Full reset")
        }
    }

    func body(content: Content) -> some View {
        content.alert(
            request.map(title(for:)) ?? "",
            isPresented: presented,
            presenting: request
        ) { req in
            Button(role: .cancel) {
                request = nil
            } label: {
                Text(L10n.t("common_cancel", "Cancel"))
            }
            if req.mode == .full {
                Button(role: .destructive) {
                    runReset(req)
                } label: {
                    Text(verbatim: buttonTitle(for: req))
                }
            } else {
                Button {
                    runReset(req)
                } label: {
                    Text(verbatim: buttonTitle(for: req))
                }
            }
        } message: { req in
            Text(verbatim: detail(for: req))
        }
    }

    private func runReset(_ req: AgentResetRequest) {
        if let perform { return perform(req) }
        if req.mode == .full {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
        Task {
            do {
                try await workspace.agentAdvanced.resetAgent(req.agentId, mode: req.mode)
                let toast: String
                switch req.mode {
                case .restart:
                    toast = L10n.f("ios_agent_toast_restarting", "Restarting %1$@", req.agentName)
                case .session:
                    toast = L10n.f("ios_agent_toast_resetting_session", "Resetting %1$@’s session", req.agentName)
                case .full:
                    toast = L10n.f("ios_agent_toast_full_resetting", "Resetting %1$@", req.agentName)
                }
                model.showToast(.success(toast))
            } catch {
                if let api = error as? APIError,
                   api.serverCode?.lowercased() == "kimi_reasoning_effort_upgrade_required" {
                    let comp = req.computerName ?? L10n.t("ios_agent_info_computer", "Computer")
                    model.showToast(.failure(L10n.f(
                        "ios_agent_error_kimi_reasoning_upgrade",
                        "Update Raft on %1$@ to use this reasoning setting.",
                        comp
                    )))
                    return
                }
                if let api = error as? APIError,
                   ["computer_offline", "machine_offline", "agent_computer_offline"].contains(api.serverCode?.lowercased() ?? "") {
                    model.showToast(.failure(L10n.f("ios_agent_error_computer_offline", "%1$@’s computer is offline", req.agentName)))
                    return
                }
                let fallback = req.mode == .restart
                    ? L10n.f("ios_agent_error_restart_failed", "Couldn’t restart %1$@. Try again.", req.agentName)
                    : L10n.f("ios_agent_error_reset_failed", "Couldn’t reset %1$@. Try again.", req.agentName)
                model.showToast(.failure(AgentAdvancedErrorText.describe(error, fallback: fallback)))
            }
        }
    }
}

// MARK: Module B2 — Archive Agent Sheet (§24.4 B2)

struct ArchiveAgentSheet: View {
    let agent: AgentProfile
    var onArchived: (() -> Void)?

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var workspaceMode: AgentArchiveWorkspaceMode = .keep
    @State private var submitting = false
    @State private var errorMessage: String?
    @State private var warningTick = 0

    private var hasComputerWorkspace: Bool {
        !agent.isExternal && !agent.isCloud && (agent.machineId != nil || agent.computerId != nil)
    }

    private var computerName: String {
        workspace.agents.computerName(for: agent) ?? L10n.t("ios_agent_info_computer", "Computer")
    }

    private var deletesFiles: Bool {
        hasComputerWorkspace && workspaceMode == .delete
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let errorMessage {
                        agentDangerBanner(errorMessage)
                            .accessibilityIdentifier("archive-agent-error")
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(Color.raftOrange)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .strokeBorder(Color.raftInk, lineWidth: RaftLine.ink)
                                )
                            Image(systemName: "archivebox.fill")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(Color.raftInk)
                        }
                        .frame(width: 44, height: 44)
                        .dieCut(radius: 11)
                        .accessibilityHidden(true)

                        Text(verbatim: L10n.f("ios_agent_archive_confirm_title", "Archive %1$@?", agent.visibleName))
                            .raftFont(.grotesk(RaftFont.bold, 20, relativeTo: .title3))
                            .foregroundStyle(Color.raftTextPrimary)

                        Text(verbatim: L10n.f(
                            "ios_agent_archive_confirm_detail",
                            "Archiving can’t be undone. %1$@ will stop running, its reminders will be canceled, and its credentials will be revoked. Past messages stay in chat.",
                            agent.visibleName
                        ))
                        .raftFont(.callout)
                        .foregroundStyle(Color.raftTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)

                    if hasComputerWorkspace {
                        RaftGroupCard {
                            radioRow(
                                mode: .keep,
                                title: L10n.f("ios_agent_archive_ws_keep", "Keep workspace files on %1$@", computerName),
                                detail: L10n.t("ios_agent_archive_ws_keep_detail", "You can browse or delete them later from Archived Agents."),
                                isDestructive: false
                            )
                            RowDivider(inset: 46)
                            radioRow(
                                mode: .delete,
                                title: L10n.f("ios_agent_archive_ws_delete", "Delete workspace files on %1$@", computerName),
                                detail: nil,
                                isDestructive: true
                            )
                        }

                        if deletesFiles {
                            agentDangerBanner(
                                L10n.f(
                                    "ios_agent_archive_ws_delete_warning",
                                    "All workspace files on %1$@ will be permanently deleted and can’t be recovered.",
                                    computerName
                                )
                            )
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                            .accessibilityIdentifier("archive-agent-delete-warning")
                        }
                    }

                    Button(action: submit) {
                        HStack(spacing: 8) {
                            if submitting {
                                ProgressView()
                                    .tint(.white)
                            }
                            Text(verbatim: deletesFiles
                                ? L10n.t("ios_agent_archive_confirm_delete_button", "Archive and delete files")
                                : L10n.t("ios_agent_archive_confirm_button", "Archive")
                            )
                            .raftFont(.grotesk(RaftFont.semibold, 16, relativeTo: .body))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(
                            deletesFiles
                                ? Color.raftSwipeRemove
                                : Color(light: Color(hex: 0xA8520F), dark: Color(hex: 0xD9772B)),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(submitting)
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .accessibilityIdentifier("archive-agent-confirm")

                    Color.clear.frame(height: 16)
                }
                .animation(reduceMotion ? .easeInOut(duration: 0.15) : .snappy(duration: 0.22), value: deletesFiles)
            }
            .background(Color.raftCanvasWarm.ignoresSafeArea())
            .navigationTitle(Text(verbatim: L10n.t("ios_agent_action_archive", "Archive Agent")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) {
                        dismiss()
                    } label: {
                        Text(L10n.t("common_cancel", "Cancel"))
                    }
                    .disabled(submitting)
                    .accessibilityIdentifier("archive-agent-cancel")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.raftCanvasWarm)
        .interactiveDismissDisabled(submitting)
        .sensoryFeedback(.warning, trigger: warningTick)
    }

    private func radioRow(
        mode: AgentArchiveWorkspaceMode,
        title: String,
        detail: String?,
        isDestructive: Bool
    ) -> some View {
        let selected = workspaceMode == mode
        let circleFill: Color = selected ? (isDestructive ? .raftDanger : .raftTextPrimary) : .clear
        let circleStroke: Color = selected ? circleFill : .raftHairline

        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            workspaceMode = mode
            errorMessage = nil
        } label: {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    Circle()
                        .strokeBorder(circleStroke, lineWidth: selected ? 0 : 1.5)
                        .background(Circle().fill(circleFill))
                        .frame(width: 20, height: 20)
                    if selected {
                        Circle()
                            .fill(Color.raftCard)
                            .frame(width: 7, height: 7)
                    }
                }
                .padding(.top, 2)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title)
                        .raftFont(.rowTitleMedium)
                        .foregroundStyle(isDestructive && selected ? Color.raftDanger : Color.raftTextPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail {
                        Text(verbatim: detail)
                            .raftFont(.footnote)
                            .foregroundStyle(Color.raftTextSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [title, detail].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("archive-agent-ws-\(mode.rawValue)")
    }

    private func submit() {
        guard !submitting else { return }
        submitting = true
        errorMessage = nil
        warningTick += 1
        let chosenMode: AgentArchiveWorkspaceMode = hasComputerWorkspace ? workspaceMode : .keep
        Task {
            do {
                try await workspace.agentAdvanced.archiveAgent(agent.id, workspace: chosenMode)
                submitting = false
                model.showToast(.success(L10n.f("ios_agent_toast_archived", "Archived %1$@", agent.visibleName)))
                dismiss()
                onArchived?()
            } catch {
                submitting = false
                if let api = error as? APIError {
                    switch api.serverCode?.lowercased() {
                    case "archive_migration_active":
                        errorMessage = L10n.f(
                            "ios_agent_error_archive_migrating",
                            "%1$@ is currently migrating. Wait until it finishes before archiving.",
                            agent.visibleName
                        )
                        return
                    case "app_bot_lifecycle_managed":
                        errorMessage = L10n.t(
                            "ios_agent_error_archive_app_bot",
                            "This Agent is managed by an app and can’t be archived here."
                        )
                        return
                    default:
                        break
                    }
                }
                errorMessage = AgentAdvancedErrorText.describe(
                    error,
                    fallback: L10n.f("ios_agent_error_archive_failed", "Couldn’t archive %1$@. Try again.", agent.visibleName)
                )
            }
        }
    }
}

// MARK: Module B3 — Archived Agents List (Settings › Archived Agents)

struct ArchivedAgentsView: View {
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace

    private var advStore: AgentAdvancedStore { workspace.agentAdvanced }

    var body: some View {
        ScrollView {
            content
                .padding(.top, 12)
                .padding(.bottom, 40)
        }
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .raftNavigationTitle(L10n.t("ios_settings_archived_agents", "Archived Agents"))
        .refreshable { await detachedRefresh { await advStore.loadArchivedAgents(force: true) } }
        .task { await advStore.loadArchivedAgents() }
        .accessibilityIdentifier("archived-agents-page")
    }

    @ViewBuilder
    private var content: some View {
        switch advStore.archivedAgents {
        case .idle, .loading:
            RaftGroupCard {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(0..<3, id: \.self) { idx in
                        if idx > 0 { RowDivider(inset: 66) }
                        HStack(spacing: 12) {
                            SkeletonBlock(width: 40, height: 40)
                            VStack(alignment: .leading, spacing: 6) {
                                SkeletonBlock(width: 140, height: 14)
                                SkeletonBlock(width: 210, height: 11)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                    }
                }
            }
        case .failed:
            LoadErrorView(title: L10n.t("ios_agent_archived_load_failed", "Couldn’t load archived Agents.")) {
                Task { await advStore.loadArchivedAgents(force: true) }
            }
        case .forbidden, .unavailable:
            EmptyView()
        case .loaded(let list):
            if list.isEmpty {
                RaftGroupCard {
                    AgentCardNote(text: L10n.t("ios_agents_empty_title", "No agents yet"))
                }
            } else {
                RaftGroupCard {
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, summary in
                        if index > 0 { RowDivider(inset: 66) }
                        ArchivedAgentRow(summary: summary)
                    }
                }
            }
        }
    }
}

private struct ArchivedAgentRow: View {
    let summary: ArchivedAgentSummary
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace

    private var workspaceLabel: String {
        ArchivedAgentCopy.workspaceStatus(
            state: summary.workspaceState,
            isDeleting: summary.isDeletingWorkspace,
            machineName: summary.machineName
        )
    }

    private var subtitle: String {
        if let date = summary.archivedDate {
            return L10n.f("ios_agent_archived_row_sub", "Archived %1$@ · %2$@", RaftFormat.listTime(date), workspaceLabel)
        }
        return workspaceLabel
    }

    var body: some View {
        HStack(spacing: 12) {
            Button {
                model.push(.agent(summary.agentId))
            } label: {
                HStack(spacing: 12) {
                    ArchivedAgentAvatar(avatarUrl: summary.avatarUrl, pixelKey: summary.pixelKey, side: 40, radius: 5)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: summary.visibleName)
                            .raftFont(.rowTitle)
                            .foregroundStyle(Color.raftTextPrimary)
                            .lineLimit(1)
                        HStack(spacing: 5) {
                            if summary.isDeletingWorkspace {
                                ProgressView()
                                    .controlSize(.mini)
                            }
                            Text(verbatim: subtitle)
                                .raftFont(.footnote)
                                .foregroundStyle(Color.raftTextTertiary)
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "\(summary.visibleName), \(subtitle)"))
            .accessibilityHint(Text(verbatim: L10n.t("ios_agent_archived_row_hint_a11y", "Opens archived Agent details")))
            .accessibilityIdentifier("archived-agent-row-\(summary.agentId)")

            if summary.workspaceState == .onComputer {
                Button {
                    model.push(.agentWorkspace(summary.agentId))
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder")
                            .font(.system(size: 12, weight: .semibold))
                        Text(verbatim: L10n.t("ios_agent_archived_view_workspace", "View workspace"))
                            .raftFont(.grotesk(RaftFont.semibold, 12.5, relativeTo: .caption))
                    }
                    .foregroundStyle(Color.raftTextPrimary)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(Color.raftFill, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("archived-agent-view-ws-\(summary.agentId)")
            } else {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.raftTextDisabled)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(minHeight: 62)
    }
}

/// Desaturated agent avatar for archived state (no status dot, grayscale + reduced opacity).
struct ArchivedAgentAvatar: View {
    let avatarUrl: String?
    let pixelKey: String?
    var side: CGFloat = 40
    var radius: CGFloat = 5
    var hero = false
    @Environment(Workspace.self) private var workspace: Workspace?

    private var photoURL: URL? {
        guard pixelKey == nil else { return nil }
        return Persona.httpURL(avatarUrl, relativeTo: workspace?.api.client.transport.environment().apiBaseURL)
    }

    var body: some View {
        Group {
            if let url = photoURL {
                AvatarImage(url: url)
            } else {
                let key = AgentFace.key(pixelKey)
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
        .saturation(0)
        .opacity(hero ? 0.65 : 0.6)
        .inkFramed(side: side, radius: radius)
        .dieCut(radius: radius)
        .accessibilityHidden(true)
    }
}

// MARK: Module B3 — Archived Agent Detail Status Card

struct ArchivedAgentStatusCard: View {
    let agent: AgentProfile
    let detail: AgentArchiveDetail?

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace

    @State private var confirmsDelete = false
    @State private var warningTick = 0

    private var advStore: AgentAdvancedStore { workspace.agentAdvanced }

    private var computerName: String? {
        detail?.machineName ?? workspace.agents.computerName(for: agent)
    }

    private var archivedByName: String? {
        guard let uid = detail?.archivedByUserId, !uid.isEmpty else { return nil }
        if let member = workspace.directory.members[uid] {
            let name = [member.displayName, member.name].compactMap { $0 }.first { !$0.isEmpty }
            if let name { return name }
        }
        return uid
    }

    private var canDeleteWorkspace: Bool {
        AgentAdvancedPermissions.canDeleteArchivedWorkspace(
            detail: detail,
            role: workspace.agents.serverRole,
            agent: agent,
            currentUserId: workspace.currentUserId
        )
    }

    private var isDeleting: Bool {
        detail?.isDeletingWorkspace == true || advStore.deletingArchivedWorkspace.contains(agent.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RaftGroupCard {
                VStack(spacing: 0) {
                    if let date = detail?.archivedDate ?? RaftDate.parse(agent.deletedAt) {
                        infoRow(
                            label: L10n.t("ios_agent_archived_info_date", "Archived"),
                            value: AgentFormat.absolute(date)
                        )
                        RowDivider(inset: 14)
                    }
                    if let by = archivedByName {
                        infoRow(
                            label: L10n.t("ios_agent_archived_info_by", "Archived by"),
                            value: by
                        )
                        RowDivider(inset: 14)
                    }
                    infoRow(
                        label: L10n.t("ios_agent_entry_workspace", "Workspace"),
                        value: ArchivedAgentCopy.workspaceStatus(
                            state: detail?.workspaceState ?? .unknown,
                            isDeleting: isDeleting,
                            machineName: computerName
                        ),
                        loading: isDeleting
                    )
                }
            }

            if detail?.waitingForComputer == true {
                let comp = computerName ?? L10n.t("ios_agent_info_computer", "Computer")
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text(verbatim: L10n.f(
                        "ios_agent_archived_waiting_computer",
                        "Waiting for %1$@ to come online to delete workspace files.",
                        comp
                    ))
                    .raftFont(.footnote)
                    .foregroundStyle(Color.raftTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(
                    Color(light: Color(hex: 0xFFF3E6), dark: Color(hex: 0xF8A16F, alpha: 0.14)),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .padding(.horizontal, 16)
                .accessibilityIdentifier("archived-waiting-computer")
            }

            if let errorCode = detail?.lastErrorCode, !errorCode.isEmpty {
                let msg = ArchivedAgentCopy.errorMessage(code: errorCode, machineName: computerName)
                if errorCode.uppercased() == "ARCHIVE_WORKSPACE_MISSING" {
                    agentWarningBanner(msg)
                        .accessibilityIdentifier("archived-error-banner")
                } else {
                    agentDangerBanner(msg)
                        .accessibilityIdentifier("archived-error-banner")
                }
            }

            if canDeleteWorkspace {
                RaftGroupCard {
                    DangerTextButton(
                        title: computerName.map {
                            L10n.f("ios_agent_archived_delete_ws_named", "Delete workspace on %1$@", $0)
                        } ?? L10n.t("ios_agent_archived_delete_ws", "Delete workspace")
                    ) {
                        confirmsDelete = true
                    }
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .disabled(isDeleting)
                    .accessibilityIdentifier("archived-delete-workspace-btn")
                }
            }
        }
        .sensoryFeedback(.warning, trigger: warningTick)
        .alert(
            L10n.f("ios_agent_archived_delete_ws_title", "Delete %1$@’s workspace?", agent.visibleName),
            isPresented: $confirmsDelete
        ) {
            Button(L10n.t("common_cancel", "Cancel"), role: .cancel) {}
            Button(L10n.t("ios_agent_archived_delete_ws", "Delete workspace"), role: .destructive) {
                deleteWorkspace()
            }
        } message: {
            Text(verbatim: L10n.f(
                "ios_agent_archived_delete_ws_detail",
                "Permanently deletes all workspace files on %1$@. This can’t be undone.",
                computerName ?? L10n.t("ios_agent_info_computer", "Computer")
            ))
        }
    }

    private func infoRow(label: String, value: String, loading: Bool = false) -> some View {
        HStack(spacing: 12) {
            Text(verbatim: label)
                .raftFont(.rowTitleMedium)
                .foregroundStyle(Color.raftTextPrimary)
            Spacer(minLength: 8)
            if loading {
                ProgressView()
                    .controlSize(.mini)
            }
            Text(verbatim: value)
                .raftFont(.callout)
                .foregroundStyle(Color.raftTextSecondary)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(minHeight: 46)
    }

    private func deleteWorkspace() {
        warningTick += 1
        let comp = computerName ?? L10n.t("ios_agent_info_computer", "Computer")
        Task {
            do {
                _ = try await advStore.deleteArchivedWorkspace(agent.id)
                model.showToast(.success(L10n.f("ios_agent_archived_delete_ws_toast", "Deleting workspace on %1$@", comp)))
            } catch {
                model.showToast(.failure(AgentAdvancedErrorText.describe(
                    error,
                    fallback: L10n.t("ios_agent_archived_err_generic", "Couldn’t delete workspace files. Try again.")
                )))
            }
        }
    }
}

enum ArchivedAgentCopy {
    static func workspaceStatus(
        state: AgentArchiveWorkspaceState,
        isDeleting: Bool,
        machineName: String?
    ) -> String {
        if isDeleting {
            return L10n.t("ios_agent_archived_ws_deleting", "Deleting workspace…")
        }
        switch state {
        case .onComputer:
            if let machineName, !machineName.isEmpty {
                return L10n.f("ios_agent_archived_ws_on_computer", "Workspace on %1$@", machineName)
            }
            return L10n.t("ios_agent_archived_ws_on_computer_generic", "Workspace on computer")
        case .deleted:
            return L10n.t("ios_agent_archived_ws_deleted", "Workspace deleted")
        case .unknown:
            return L10n.t("ios_agent_archived_ws_unknown", "Workspace location unknown")
        }
    }

    static func errorMessage(code: String, machineName: String?) -> String {
        let comp = machineName ?? L10n.t("ios_agent_info_computer", "Computer")
        switch code.uppercased() {
        case "ARCHIVE_WORKSPACE_MISSING":
            return L10n.f("ios_agent_archived_err_missing", "Workspace folder wasn’t found on %1$@.", comp)
        case "ARCHIVE_DELETE_UNCONFIRMED":
            return L10n.t("ios_agent_archived_err_unconfirmed", "Couldn’t confirm workspace deletion. Try again.")
        case "ARCHIVE_DELETE_TIMED_OUT":
            return L10n.f("ios_agent_archived_err_timeout", "Workspace deletion timed out. Check that %1$@ is online and try again.", comp)
        default:
            return L10n.t("ios_agent_archived_err_generic", "Couldn’t delete workspace files. Try again.")
        }
    }
}
