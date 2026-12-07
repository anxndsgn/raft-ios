import SwiftUI
import UIKit

// MARK: Module C1–C4 — App Access & App Logs (Independent Push Page)

/// Independent push page (`AgentAppAccessView`) with zero top-level segments:
/// C1 Pending Requests → C2 Authorized Apps (+ C3 Grant App Access) → C4 App Logs.
struct AgentAppAccessView: View {
    let agentId: String

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private struct PendingStepUp: Identifiable {
        let request: AgentAppAccessRow
        let challenge: SecondFactorChallenge
        var id: String { request.id }
    }

    @State private var approvingIds: Set<String> = []
    @State private var denyingIds: Set<String> = []
    @State private var scopeErrorRequestIds: Set<String> = []
    @State private var pendingStepUp: PendingStepUp?
    @State private var revokeTarget: AgentAppGrantGroup?
    @State private var showsGrantSheet = false
    @State private var expandedEventIds: Set<String> = []
    @State private var webURL: URL?

    private var advStore: AgentAdvancedStore { workspace.agentAdvanced }
    private var agent: AgentProfile? { workspace.agents.agent(agentId) }
    private var agentName: String { agent?.visibleName ?? "" }

    private var permissions: AgentAdvancedPermissions {
        if let agent {
            return AgentAdvancedPermissions.resolve(
                agent: agent,
                role: workspace.agents.serverRole,
                currentUserId: workspace.currentUserId
            )
        }
        return AgentAdvancedPermissions(
            isManagerOrCreator: false,
            isServerAdmin: false,
            canViewPrivateSurfaces: false,
            canEditProfile: false,
            canEditRuntime: false,
            canEditServerRole: false,
            canRestartOrResetSession: false,
            canFullReset: false,
            canArchive: false,
            canManageAppAccess: false,
            canManageBuiltinScopes: false,
            canInterruptSubagent: false
        )
    }

    private var canManage: Bool {
        permissions.canManageAppAccess && !workspace.preferences.readOnly
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !canManage, case .loaded = advStore.appAccess[agentId] {
                    readOnlyBanner(L10n.t("ios_agent_apps_readonly_note", "Read-only. You don’t have permission to manage app access."))
                }

                accessSections
                appLogsSection
            }
            .padding(.top, 12)
            .padding(.bottom, 40)
        }
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .raftNavigationTitle(L10n.t("ios_agent_entry_app_access", "App access"), subtitle: agent?.visibleName)
        .refreshable {
            await detachedRefresh {
                let selectedClient = advStore.appEvents[agentId]?.selectedClientId
                async let accessTask: Void = advStore.loadAppAccess(agentId, force: true)
                async let eventsTask: Void = advStore.loadAppEvents(agentId, clientId: selectedClient, reset: true)
                _ = await (accessTask, eventsTask)
            }
        }
        .task {
            async let accessTask: Void = advStore.loadAppAccess(agentId)
            async let eventsTask: Void = advStore.loadAppEvents(agentId, clientId: nil, reset: true)
            _ = await (accessTask, eventsTask)
        }
        .sheet(item: $pendingStepUp) { stepUp in
            AgentStepUpSheet(
                reason: L10n.f("ios_agent_apps_step_up_reason", "Verify your identity to approve app access for %1$@.", agentName),
                challenge: stepUp.challenge
            ) {
                let req = stepUp.request
                pendingStepUp = nil
                Task { await approveRequest(req, afterStepUp: true) }
            }
        }
        .sheet(item: $revokeTarget) { group in
            RevokeAppAccessSheet(agentId: agentId, agentName: agentName, group: group)
        }
        .sheet(isPresented: $showsGrantSheet) {
            GrantAppAccessSheet(agentId: agentId, agentName: agentName)
        }
        .safariSheet($webURL)
        .accessibilityIdentifier("agent-app-access-page")
    }

    // MARK: C1 & C2 — Pending + Authorized

    @ViewBuilder
    private var accessSections: some View {
        switch advStore.appAccess[agentId] {
        case .idle, .loading, nil:
            RaftGroupCard {
                VStack(alignment: .leading, spacing: 14) {
                    SkeletonBlock(width: 160, height: 15)
                    SkeletonBlock(width: 240, height: 12)
                    SkeletonBlock(width: 200, height: 12)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .forbidden:
            RaftGroupCard {
                AgentCardNote(text: L10n.t("ios_agent_error_forbidden", "You don’t have permission to do that"))
            }
        case .unavailable:
            EmptyView()
        case .failed:
            RaftGroupCard {
                AgentInlineRetry(
                    text: L10n.t("ios_agent_apps_load_failed", "Couldn’t load app access."),
                    retrying: false
                ) {
                    Task { await advStore.loadAppAccess(agentId, force: true) }
                }
            }
        case .loaded(let rows):
            let pending = rows.filter(\.isPending)
            let groups = AgentAppAccessLogic.activeGrantGroups(from: rows)

            if !pending.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    AgentSectionHeader(title: L10n.t("ios_agent_apps_pending_section", "Pending requests"))
                    ForEach(pending) { req in
                        pendingCard(req)
                    }
                }
                .accessibilityIdentifier("agent-apps-pending-section")
            }

            VStack(alignment: .leading, spacing: 8) {
                AgentSectionHeader(title: L10n.t("ios_agent_apps_authorized_section", "Authorized apps"))

                if groups.isEmpty {
                    RaftGroupCard {
                        VStack(spacing: 8) {
                            Image(systemName: "app.badge.checkmark")
                                .font(.system(size: 24, weight: .regular))
                                .foregroundStyle(Color.raftTextTertiary)
                                .accessibilityHidden(true)
                            Text(verbatim: L10n.t("ios_agent_apps_empty", "No authorized apps"))
                                .raftFont(.callout)
                                .foregroundStyle(Color.raftTextSecondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 20)
                    }
                } else {
                    RaftGroupCard {
                        ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                            if index > 0 { RowDivider(inset: 14) }
                            authorizedGroupRow(group)
                        }
                    }
                }

                if !agentName.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "person.badge.shield.checkmark")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.raftTextTertiary)
                            .padding(.top, 1)
                            .accessibilityHidden(true)
                        Text(verbatim: L10n.f("ios_agent_apps_identity_note", "Signs in as %1$@ — doesn’t use anyone’s personal account.", agentName))
                            .raftFont(.footnote)
                            .foregroundStyle(Color.raftTextTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 20)
                }

                if canManage {
                    RaftGroupCard {
                        Button {
                            showsGrantSheet = true
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "plus.circle.fill")
                                    .font(.system(size: 18))
                                    .foregroundStyle(Color.raftTextPrimary)
                                Text(verbatim: L10n.t("ios_agent_apps_grant_action", "Grant app access"))
                                    .raftFont(.rowTitleMedium)
                                    .foregroundStyle(Color.raftTextPrimary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Color.raftTextDisabled)
                            }
                            .padding(.horizontal, 14)
                            .frame(minHeight: 50)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(RowButtonStyle())
                        .accessibilityIdentifier("agent-apps-grant-button")
                    }
                    .padding(.top, 4)
                }
            }
            .accessibilityIdentifier("agent-apps-authorized-section")
        }
    }

    private func pendingCard(_ req: AgentAppAccessRow) -> some View {
        let busy = approvingIds.contains(req.id) || denyingIds.contains(req.id)
        let capabilities = AgentAppScopeCapability.ordered(req.scopes)
        let isAX = dynamicTypeSize.isAccessibilitySize

        let pendingBadge = Text(verbatim: L10n.t("ios_agent_apps_pending_badge", "Pending"))
            .raftFont(.grotesk(RaftFont.bold, 11.5, relativeTo: .caption2))
            .foregroundStyle(Color.raftInk)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.raftYellow, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.raftInk, lineWidth: 1))

        let denyButton = Button {
            Task { await denyRequest(req) }
        } label: {
            HStack(spacing: 6) {
                if denyingIds.contains(req.id) {
                    ProgressView().controlSize(.small)
                }
                Text(verbatim: L10n.t("ios_agent_apps_deny", "Deny"))
                    .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
            }
            .foregroundStyle(Color.raftTextPrimary)
            .frame(maxWidth: .infinity, minHeight: isAX ? 44 : 42)
            .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityIdentifier("agent-app-deny-\(req.id)")

        let approveButton = Button {
            Task { await approveRequest(req, afterStepUp: false) }
        } label: {
            HStack(spacing: 6) {
                if approvingIds.contains(req.id) {
                    ProgressView().controlSize(.small).tint(Color.raftCard)
                }
                Text(verbatim: L10n.t("ios_agent_apps_approve", "Approve"))
                    .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
            }
            .foregroundStyle(Color.raftCard)
            .frame(maxWidth: .infinity, minHeight: isAX ? 44 : 42)
            .background(Color.raftTextPrimary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityIdentifier("agent-app-approve-\(req.id)")

        return VStack(alignment: .leading, spacing: 12) {
            if isAX {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 10) {
                        AppLogoTile(name: req.clientName, logoUrl: req.clientLogoUrl, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: req.clientName)
                                .raftFont(.grotesk(RaftFont.bold, 16, relativeTo: .body))
                                .foregroundStyle(Color.raftTextPrimary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            if let date = req.createdDate {
                                Text(verbatim: AgentFormat.stepTime(date))
                                    .raftFont(.monoCaption)
                                    .foregroundStyle(Color.raftTextTertiary)
                            }
                        }
                    }
                    pendingBadge
                }
            } else {
                HStack(alignment: .center, spacing: 10) {
                    AppLogoTile(name: req.clientName, logoUrl: req.clientLogoUrl, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: req.clientName)
                            .raftFont(.grotesk(RaftFont.bold, 16, relativeTo: .body))
                            .foregroundStyle(Color.raftTextPrimary)
                            .lineLimit(1)
                        if let date = req.createdDate {
                            Text(verbatim: AgentFormat.stepTime(date))
                                .raftFont(.monoCaption)
                                .foregroundStyle(Color.raftTextTertiary)
                        }
                    }
                    Spacer(minLength: 6)
                    pendingBadge
                }
            }

            if !capabilities.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: L10n.t("ios_agent_apps_requested_access", "Requested access"))
                        .raftFont(.footnote)
                        .foregroundStyle(Color.raftTextTertiary)
                    AppCapabilitiesList(capabilities: capabilities)
                }
            }

            if scopeErrorRequestIds.contains(req.id) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.raftDanger)
                        .padding(.top, 1)
                        .accessibilityHidden(true)
                    Text(verbatim: L10n.t("ios_agent_apps_err_scope_unapproved", "Some requested permissions aren’t approved on this server."))
                        .raftFont(.footnote)
                        .foregroundStyle(Color.raftDanger)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.raftDangerBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityIdentifier("agent-app-scope-error-\(req.id)")
            }

            if canManage {
                if isAX {
                    VStack(spacing: 8) {
                        approveButton
                        denyButton
                    }
                } else {
                    HStack(spacing: 10) {
                        denyButton
                        approveButton
                    }
                }
            }
        }
        .padding(14)
        .background(Color.raftCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color(light: Color.raftInk, dark: Color.raftYellow.opacity(0.65)), lineWidth: 1.5)
        )
        .padding(.horizontal, 16)
        .accessibilityIdentifier("agent-app-pending-card-\(req.id)")
    }

    private func authorizedGroupRow(_ group: AgentAppGrantGroup) -> some View {
        let capabilities = AgentAppScopeCapability.ordered(group.scopes)
        let isAX = dynamicTypeSize.isAccessibilitySize
        let homepageURL: URL? = {
            guard let raw = group.clientHomepageUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty,
                  let url = URL(string: raw),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else { return nil }
            return url
        }()

        @ViewBuilder
        var appTitleView: some View {
            if let homepageURL {
                Button {
                    webURL = homepageURL
                } label: {
                    HStack(spacing: 4) {
                        Text(verbatim: group.clientName)
                            .raftFont(.rowTitle)
                            .foregroundStyle(Color.raftTextPrimary)
                            .lineLimit(isAX ? 2 : 1)
                            .fixedSize(horizontal: false, vertical: true)
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.raftTextTertiary)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 36, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("agent-app-homepage-\(group.clientId)")
            } else {
                Text(verbatim: group.clientName)
                    .raftFont(.rowTitle)
                    .foregroundStyle(Color.raftTextPrimary)
                    .lineLimit(isAX ? 2 : 1)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        let revokeButton = Button {
            revokeTarget = group
        } label: {
            Text(verbatim: L10n.t("ios_agent_apps_revoke", "Revoke"))
                .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                .foregroundStyle(Color.raftDanger)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, isAX ? 14 : 10)
                .frame(minHeight: isAX ? 38 : 30)
                .background(Color.raftDangerBg, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("agent-app-revoke-\(group.clientId)")

        return VStack(alignment: .leading, spacing: 10) {
            if isAX {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 10) {
                        AppLogoTile(name: group.clientName, logoUrl: group.clientLogoUrl, size: 36)
                        appTitleView
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if canManage {
                        revokeButton
                            .padding(.leading, 46)
                    }
                }
            } else {
                HStack(alignment: .center, spacing: 10) {
                    AppLogoTile(name: group.clientName, logoUrl: group.clientLogoUrl, size: 36)
                    appTitleView
                        .layoutPriority(1)
                    Spacer(minLength: 8)
                    if canManage {
                        revokeButton
                    }
                }
            }
            if !capabilities.isEmpty {
                AppCapabilitiesList(capabilities: capabilities)
                    .padding(.leading, isAX ? 0 : 46)
            }
        }
        .padding(14)
        .accessibilityIdentifier("agent-app-authorized-\(group.clientId)")
    }

    private func approveRequest(_ req: AgentAppAccessRow, afterStepUp: Bool) async {
        guard !approvingIds.contains(req.id) else { return }
        scopeErrorRequestIds.remove(req.id)
        approvingIds.insert(req.id)
        defer { approvingIds.remove(req.id) }
        do {
            try await advStore.approveAppRequest(requestId: req.id, agentId: agentId)
            model.showToast(.success(L10n.f("ios_agent_apps_approved_toast", "Approved %1$@", req.clientName)))
        } catch {
            if !afterStepUp, let api = error as? APIError {
                if case .secondFactorRequired(let challenge) = api {
                    pendingStepUp = PendingStepUp(request: req, challenge: challenge)
                    return
                }
                if case .http(let status, let body, _) = api,
                   status == 403,
                   body?.code?.lowercased() == SecondFactorChallenge.requiredCode {
                    let challenge = SecondFactorChallenge(
                        methodNames: body?.methods ?? [],
                        serverMessage: body?.displayMessage,
                        path: "integrations/requests/\(req.id)/approve"
                    )
                    pendingStepUp = PendingStepUp(request: req, challenge: challenge)
                    return
                }
            }
            if let api = error as? APIError,
               (api.status == nil || api.status == 409),
               api.serverCode?.lowercased() == "scope_not_approved" {
                scopeErrorRequestIds.insert(req.id)
                model.showToast(.failure(L10n.t("ios_agent_apps_err_scope_unapproved", "Some requested permissions aren’t approved on this server.")))
                return
            }
            model.showToast(.failure(AgentAdvancedErrorText.describe(
                error,
                fallback: L10n.t("ios_agent_apps_err_approve_failed", "Couldn’t approve request. Try again.")
            )))
        }
    }

    private func denyRequest(_ req: AgentAppAccessRow) async {
        guard !denyingIds.contains(req.id) else { return }
        scopeErrorRequestIds.remove(req.id)
        denyingIds.insert(req.id)
        defer { denyingIds.remove(req.id) }
        do {
            try await advStore.denyAppRequest(requestId: req.id, agentId: agentId)
            model.showToast(.success(L10n.f("ios_agent_apps_denied_toast", "Denied %1$@", req.clientName)))
        } catch {
            model.showToast(.failure(AgentAdvancedErrorText.describe(
                error,
                fallback: L10n.t("ios_agent_apps_err_deny_failed", "Couldn’t deny request. Try again.")
            )))
        }
    }

    // MARK: C4 — App Logs

    @ViewBuilder
    private var appLogsSection: some View {
        let state = advStore.appEvents[agentId]
        let shouldShow: Bool = {
            guard let state else { return false }
            switch state.phase {
            case .idle, .forbidden: return false
            case .loading, .failed: return true
            case .loaded: return !state.events.isEmpty || state.selectedClientId != nil
            }
        }()

        if shouldShow, let state {
            VStack(alignment: .leading, spacing: 8) {
                AgentSectionHeader(title: L10n.t("ios_agent_app_logs_section", "App logs"))

                if state.knownApps.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            filterPill(
                                title: L10n.t("ios_agent_app_logs_all", "All apps"),
                                selected: state.selectedClientId == nil
                            ) {
                                Task { await advStore.loadAppEvents(agentId, clientId: nil, reset: true) }
                            }
                            ForEach(state.knownApps) { app in
                                filterPill(
                                    title: app.name,
                                    selected: state.selectedClientId == app.clientId
                                ) {
                                    Task { await advStore.loadAppEvents(agentId, clientId: app.clientId, reset: true) }
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .accessibilityIdentifier("agent-app-logs-filters")
                }

                switch state.phase {
                case .loading:
                    RaftGroupCard {
                        VStack(alignment: .leading, spacing: 12) {
                            SkeletonBlock(width: 200, height: 14)
                            SkeletonBlock(width: 150, height: 11)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                case .failed:
                    RaftGroupCard {
                        AgentInlineRetry(
                            text: L10n.t("ios_agent_app_logs_load_failed", "Couldn’t load app logs."),
                            retrying: false
                        ) {
                            Task { await advStore.loadAppEvents(agentId, clientId: state.selectedClientId, reset: true) }
                        }
                    }
                case .loaded:
                    if !state.events.isEmpty {
                        RaftGroupCard {
                            ForEach(Array(state.events.enumerated()), id: \.element.id) { idx, ev in
                                if idx > 0 { RowDivider(inset: 14) }
                                appEventRow(ev, state: state)
                            }
                            if state.nextCursor != nil {
                                RowDivider(inset: 0)
                                if state.loadingMore {
                                    HStack {
                                        Spacer()
                                        ProgressView().controlSize(.small)
                                        Spacer()
                                    }
                                    .frame(minHeight: 46)
                                } else {
                                    Button {
                                        Task { await advStore.loadAppEvents(agentId, clientId: state.selectedClientId, reset: false) }
                                    } label: {
                                        Text(verbatim: L10n.t("ios_agent_app_logs_load_more", "Load more"))
                                            .raftFont(.grotesk(RaftFont.semibold, 14, relativeTo: .subheadline))
                                            .foregroundStyle(Color.raftTextPrimary)
                                            .frame(maxWidth: .infinity, minHeight: 46)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(RowButtonStyle())
                                    .accessibilityIdentifier("agent-app-logs-load-more")
                                }
                            }
                        }
                    }
                default:
                    EmptyView()
                }
            }
            .accessibilityIdentifier("agent-app-logs-section")
        }
    }

    private func filterPill(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                .foregroundStyle(selected ? Color.raftCard : Color.raftTextPrimary)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(selected ? Color.raftTextPrimary : Color.raftCard, in: Capsule())
                .overlay(Capsule().strokeBorder(selected ? Color.clear : Color.raftHairline, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private func appEventRow(_ ev: AgentAppEventSummary, state: AgentAppEventsState) -> some View {
        let expanded = expandedEventIds.contains(ev.id)
        let dotColor: Color = {
            switch ev.status {
            case .delivered, .ok: .raftLime
            case .queued, .pending: .raftWarning
            case .failed, .error, .rejected: .raftDanger
            case .expired: .raftTextDisabled
            case nil: .raftTextTertiary
            }
        }()
        let titleText = ev.summary.isEmpty ? ev.kind : ev.summary
        let metaText = [ev.appName, ev.createdDate.map { AgentFormat.stepTime($0) }]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if expanded {
                    expandedEventIds.remove(ev.id)
                } else {
                    expandedEventIds.insert(ev.id)
                    Task { await advStore.loadAppEventDetail(agentId: agentId, eventId: ev.id) }
                }
            } label: {
                HStack(alignment: .center, spacing: 10) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: titleText)
                            .raftFont(.grotesk(RaftFont.semibold, 14.5, relativeTo: .subheadline))
                            .foregroundStyle(Color.raftTextPrimary)
                            .lineLimit(2)
                        if !metaText.isEmpty {
                            Text(verbatim: metaText)
                                .raftFont(.monoCaption)
                                .foregroundStyle(Color.raftTextTertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.raftTextTertiary)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityHint(Text(verbatim: L10n.t("ios_agent_app_logs_row_hint_a11y", "Shows or hides event details")))

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    if state.loadingDetails.contains(ev.id) {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(verbatim: L10n.t("ios_agent_app_logs_loading_detail", "Loading details…"))
                                .raftFont(.footnote)
                                .foregroundStyle(Color.raftTextSecondary)
                        }
                    } else if let err = state.detailErrors[ev.id] {
                        HStack(spacing: 8) {
                            Text(verbatim: err)
                                .raftFont(.footnote)
                                .foregroundStyle(Color.raftDanger)
                            Spacer()
                            Button(L10n.t("common_retry", "Retry")) {
                                Task { await advStore.loadAppEventDetail(agentId: agentId, eventId: ev.id) }
                            }
                            .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                        }
                    } else if let detail = state.details[ev.id], let pretty = detail.prettyPayload {
                        // Inert, non-link-detecting JSON block (§24.5 C4)
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(verbatim: pretty)
                                .font(.custom(RaftFont.mono, size: 11.5, relativeTo: .caption2))
                                .foregroundStyle(Color.raftTextPrimary)
                                .fixedSize(horizontal: true, vertical: true)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .allowsHitTesting(true)
                    } else {
                        Text(verbatim: ev.kind)
                            .raftFont(.monoCaption)
                            .foregroundStyle(Color.raftTextTertiary)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            }
        }
    }
}

// MARK: Native In-Session 2FA Step-Up Sheet (C1)

struct AgentStepUpSheet: View {
    let reason: String
    let challenge: SecondFactorChallenge
    let onVerified: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss

    @State private var useBackupCode: Bool
    @State private var totpCode = ""
    @State private var backupCode = ""
    @State private var busy = false
    @State private var errorMessage: String?
    @State private var errorTick = 0
    @State private var webURL: URL?
    @FocusState private var fieldFocused: Bool

    init(
        reason: String,
        challenge: SecondFactorChallenge = SecondFactorChallenge(methodNames: [], serverMessage: nil, path: ""),
        onVerified: @escaping () -> Void
    ) {
        self.reason = reason
        self.challenge = challenge
        self.onVerified = onVerified
        let usable = challenge.methodNames.isEmpty ? SecondFactorMethod.supportedInApp : challenge.usableMethods
        _useBackupCode = State(initialValue: !usable.contains(.totp) && usable.contains(.backupCode))
    }

    private var usableMethods: [SecondFactorMethod] {
        challenge.methodNames.isEmpty ? SecondFactorMethod.supportedInApp : challenge.usableMethods
    }

    private var isPasskeyOnly: Bool {
        challenge.passkeyOnly || (!challenge.methodNames.isEmpty && usableMethods.isEmpty)
    }

    private var canSwitchMethod: Bool {
        usableMethods.contains(.totp) && usableMethods.contains(.backupCode)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(verbatim: reason)
                        .raftFont(.callout)
                        .foregroundStyle(Color.raftTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if isPasskeyOnly {
                        agentWarningBanner(
                            L10n.t("ios_error_passkey_only", "This account signs in with a passkey. Use Continue in browser."),
                            icon: "person.badge.key.fill"
                        )
                        .padding(.horizontal, -16)

                        PrimaryButton(
                            title: L10n.t("settings_step_up_web_continue", "Continue in browser"),
                            systemImage: "safari"
                        ) {
                            webURL = model.webURL("settings/account#two-step")
                        }
                        .accessibilityIdentifier("step-up-web-continue")
                    } else {
                        if useBackupCode {
                            RaftGroupCard {
                                TextField(
                                    "",
                                    text: $backupCode,
                                    prompt: Text(verbatim: L10n.t("settings_step_up_backup_code_label", "Backup code"))
                                        .foregroundStyle(Color.raftTextDisabled)
                                )
                                .font(.custom(RaftFont.mono, size: 17, relativeTo: .body))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .focused($fieldFocused)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                                .accessibilityIdentifier("step-up-backup-field")
                            }
                        } else {
                            totpBoxes
                        }

                        if let errorMessage {
                            inlineErrorRow(errorMessage)
                                .accessibilityIdentifier("step-up-error")
                        }

                        PrimaryButton(
                            title: busy
                                ? L10n.t("settings_step_up_verifying", "Verifying…")
                                : L10n.t("settings_step_up_verify", "Verify"),
                            isLoading: busy,
                            action: submit
                        )
                        .disabled(busy || (useBackupCode ? backupCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : totpCode.count < 6))
                        .accessibilityIdentifier("step-up-verify-button")

                        if canSwitchMethod {
                            Button {
                                useBackupCode.toggle()
                                errorMessage = nil
                                fieldFocused = true
                            } label: {
                                Text(verbatim: useBackupCode
                                    ? L10n.t("settings_step_up_use_authenticator", "Use authenticator code")
                                    : L10n.t("settings_step_up_use_backup_code", "Use a backup code")
                                )
                                .raftFont(.link)
                                .foregroundStyle(Color.raftTextPrimary)
                                .frame(maxWidth: .infinity, minHeight: 40)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("step-up-switch-mode")
                        }

                        Button {
                            webURL = model.webURL("settings/account#two-step")
                        } label: {
                            Text(verbatim: L10n.t("settings_step_up_web_continue", "Continue in browser"))
                                .raftFont(.footnote)
                                .foregroundStyle(Color.raftTextTertiary)
                                .frame(maxWidth: .infinity, minHeight: 34)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
            }
            .background(Color.raftCanvasWarm.ignoresSafeArea())
            .navigationTitle(Text(verbatim: L10n.t("settings_account_two_step_title", "Two-step verification")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) {
                        dismiss()
                    } label: {
                        Text(L10n.t("common_cancel", "Cancel"))
                    }
                    .disabled(busy)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.raftCanvasWarm)
        .interactiveDismissDisabled(busy)
        .sensoryFeedback(.error, trigger: errorTick)
        .safariSheet($webURL)
        .onAppear { fieldFocused = true }
    }

    private var totpBoxes: some View {
        let digits = Array(totpCode)
        let active = min(digits.count, 5)
        return ZStack {
            TextField("", text: $totpCode)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .focused($fieldFocused)
                .opacity(0.02)
                .frame(width: 1, height: 1)
                .accessibilityHidden(true)
                .onChange(of: totpCode) { _, value in
                    let filtered = String(value.filter(\.isNumber).prefix(6))
                    if filtered != value { totpCode = filtered }
                    if !filtered.isEmpty { errorMessage = nil }
                    if filtered.count == 6 { submit() }
                }
                .disabled(busy)

            HStack(spacing: 8) {
                ForEach(0..<6, id: \.self) { idx in
                    let digit = idx < digits.count ? String(digits[idx]) : nil
                    let isActive = fieldFocused && idx == active && !busy
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isActive ? Color.raftYellow : Color.raftFieldFill)
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(errorMessage != nil ? Color.raftRed : Color.raftInk, lineWidth: RaftLine.ink)
                        if let digit {
                            Text(verbatim: digit)
                                .font(RaftFont.monoDigit.font)
                                .foregroundStyle(isActive ? Color.raftInk : Color.raftTextPrimary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 56)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { fieldFocused = true }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(L10n.t("settings_step_up_code_label", "Authenticator code")))
        .accessibilityValue(Text(L10n.f("ios_totp_progress", "%1$d of 6 digits entered", digits.count)))
        .accessibilityIdentifier("step-up-totp-boxes")
    }

    private func submit() {
        guard !busy else { return }
        let answer: SecondFactorAnswer
        if useBackupCode {
            let trimmed = backupCode.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            answer = .backupCode(trimmed)
        } else {
            guard totpCode.count == 6 else { return }
            answer = .totp(totpCode)
        }

        busy = true
        errorMessage = nil
        Task {
            do {
                let result = try await workspace.agentAdvanced.verifyStepUp(answer)
                busy = false
                switch result {
                case .verified:
                    onVerified()
                    dismiss()
                case .codeInvalid:
                    errorTick += 1
                    totpCode = ""
                    fieldFocused = true
                    errorMessage = useBackupCode
                        ? L10n.t("settings_step_up_backup_code_invalid", "That backup code didn’t work. Check it and try again.")
                        : L10n.t("settings_step_up_code_invalid", "That code didn’t work. Check the time on your phone is set automatically, then try the newest code.")
                default:
                    errorTick += 1
                    errorMessage = result.displayMessage
                }
            } catch {
                busy = false
                errorTick += 1
                errorMessage = AgentAdvancedErrorText.describe(
                    error,
                    fallback: L10n.t("ios_agent_error_network", "Couldn’t reach the server. Try again.")
                )
            }
        }
    }
}

// MARK: Module C2 — Revoke App Access Sheet (with Partial-Failure Retry + X-Trace-Id)

struct RevokeAppAccessSheet: View {
    let agentId: String
    let agentName: String
    let group: AgentAppGrantGroup

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss

    @State private var revoking = false
    @State private var batchState = AgentRevokeBatchState()
    @State private var warningTick = 0

    init(agentId: String, agentName: String, group: AgentAppGrantGroup) {
        self.agentId = agentId
        self.agentName = agentName
        self.group = group
    }

    private var hasPartialFailure: Bool { !batchState.allSucceeded }
    private var hasRetryableFailures: Bool { batchState.hasRetryableFailures }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if hasPartialFailure {
                        partialFailureContent
                    } else {
                        confirmContent
                    }
                }
                .padding(.top, 16)
                .padding(.bottom, 24)
            }
            .background(Color.raftCanvasWarm.ignoresSafeArea())
            .navigationTitle(Text(verbatim: hasPartialFailure
                ? L10n.t("ios_agent_apps_revoke_partial_title", "Some permissions weren’t revoked")
                : L10n.f("ios_agent_apps_revoke_title", "Revoke %1$@’s access?", group.clientName)
            ))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) {
                        dismiss()
                    } label: {
                        Text(hasPartialFailure ? L10n.t("common_close", "Close") : L10n.t("common_cancel", "Cancel"))
                    }
                    .disabled(revoking)
                    .accessibilityIdentifier("revoke-app-cancel")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.raftCanvasWarm)
        .interactiveDismissDisabled(revoking)
        .sensoryFeedback(.warning, trigger: warningTick)
    }

    private var confirmContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: L10n.f(
                "ios_agent_apps_revoke_detail",
                "%1$@ will immediately lose these permissions on %2$@:",
                agentName,
                group.clientName
            ))
            .raftFont(.callout)
            .foregroundStyle(Color.raftTextSecondary)
            .padding(.horizontal, 20)

            RaftGroupCard {
                AppCapabilitiesList(capabilities: AgentAppScopeCapability.ordered(group.scopes))
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            agentDangerBanner(
                L10n.f(
                    "ios_agent_apps_revoke_warning",
                    "%1$@ won’t be able to use %2$@ until it’s approved again.",
                    agentName,
                    group.clientName
                )
            )

            Button {
                Task { await performRevoke(grants: group.grants) }
            } label: {
                HStack(spacing: 8) {
                    if revoking {
                        ProgressView().tint(.white)
                    }
                    Text(verbatim: revoking
                        ? L10n.t("ios_agent_apps_revoking", "Revoking…")
                        : L10n.t("ios_agent_apps_revoke_confirm", "Revoke access")
                    )
                    .raftFont(.grotesk(RaftFont.semibold, 16, relativeTo: .body))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(Color.raftSwipeRemove, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(revoking)
            .padding(.horizontal, 16)
            .accessibilityIdentifier("revoke-app-confirm")
        }
    }

    private var partialFailureContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: L10n.t("ios_agent_apps_revoke_partial_detail", "Review the remaining items below."))
                .raftFont(.callout)
                .foregroundStyle(Color.raftTextSecondary)
                .padding(.horizontal, 20)

            RaftGroupCard {
                ForEach(Array(batchState.failures.enumerated()), id: \.element.id) { idx, fail in
                    if idx > 0 { RowDivider(inset: 14) }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(verbatim: fail.grant.scopes.map { AgentAppScopeCapability.classify($0).title }.joined(separator: ", "))
                                .raftFont(.rowTitleMedium)
                                .foregroundStyle(Color.raftTextPrimary)
                                .lineLimit(2)
                            Spacer(minLength: 6)
                            Text(verbatim: fail.isForbidden
                                ? L10n.t("ios_agent_apps_revoke_reason_forbidden", "No permission")
                                : L10n.t("ios_agent_apps_revoke_reason_failed", "Couldn’t revoke")
                            )
                            .raftFont(.grotesk(RaftFont.semibold, 11.5, relativeTo: .caption2))
                            .foregroundStyle(Color.raftDanger)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.raftDangerBg, in: Capsule())
                        }
                        if let msg = fail.serverMessage?.trimmingCharacters(in: .whitespacesAndNewlines), !msg.isEmpty {
                            Text(verbatim: msg)
                                .raftFont(.footnote)
                                .foregroundStyle(Color.raftTextSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("revoke-error-message")
                        }
                        if let trace = fail.traceId, !trace.isEmpty {
                            Text(verbatim: L10n.f("ios_agent_trace_id", "Reference: %1$@", trace))
                                .raftFont(.monoCaption)
                                .foregroundStyle(Color.raftTextTertiary)
                                .accessibilityIdentifier("revoke-trace-id")
                        }
                    }
                    .padding(14)
                }
            }

            VStack(spacing: 10) {
                if hasRetryableFailures {
                    Button {
                        let retryGrants = batchState.retryableGrants
                        Task { await performRevoke(grants: retryGrants) }
                    } label: {
                        HStack(spacing: 8) {
                            if revoking {
                                ProgressView().tint(.white)
                            }
                            Text(verbatim: revoking
                                ? L10n.t("ios_agent_apps_revoking", "Revoking…")
                                : L10n.t("common_retry", "Retry")
                            )
                            .raftFont(.grotesk(RaftFont.semibold, 16, relativeTo: .body))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(Color.raftSwipeRemove, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(revoking)
                    .accessibilityIdentifier("revoke-app-retry")
                }

                Button {
                    dismiss()
                } label: {
                    Text(verbatim: L10n.t("common_close", "Close"))
                        .raftFont(.grotesk(RaftFont.semibold, 16, relativeTo: .body))
                        .foregroundStyle(Color.raftTextPrimary)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(revoking)
                .accessibilityIdentifier("revoke-app-close")
            }
            .padding(.horizontal, 16)
        }
    }

    private func performRevoke(grants: [AgentAppAccessRow]) async {
        guard !revoking, !grants.isEmpty else { return }
        revoking = true
        warningTick += 1
        let advStore = workspace.agentAdvanced
        let targetAgentId = agentId
        let results: [(AgentAppAccessRow, AgentRevokeGrantOutcome)] = await withTaskGroup(
            of: (Int, AgentAppAccessRow, AgentRevokeGrantOutcome).self
        ) { group in
            for (index, grant) in grants.enumerated() {
                group.addTask {
                    do {
                        try await advStore.revokeAppGrant(grantId: grant.id, agentId: targetAgentId)
                        return (index, grant, .revoked)
                    } catch {
                        return (index, grant, AgentRevokeGrantOutcome.classify(error: error))
                    }
                }
            }
            var collected: [(Int, AgentAppAccessRow, AgentRevokeGrantOutcome)] = []
            collected.reserveCapacity(grants.count)
            for await item in group {
                collected.append(item)
            }
            return collected.sorted { $0.0 < $1.0 }.map { ($0.1, $0.2) }
        }
        await workspace.agentAdvanced.loadAppAccess(agentId, force: true)
        batchState.applyPass(results: results)
        revoking = false
        if batchState.allSucceeded {
            model.showToast(.success(L10n.f("ios_agent_apps_revoked_toast", "Revoked %1$@", group.clientName)))
            dismiss()
        }
    }
}

// MARK: Module C3 — Grant App Access Sheet

struct GrantAppAccessSheet: View {
    let agentId: String
    let agentName: String

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss

    @State private var selectedApp: AgentGrantableApp?
    @State private var selectedScopes: Set<String> = []
    @State private var submitting = false
    @State private var errorMessage: String?

    private var advStore: AgentAdvancedStore { workspace.agentAdvanced }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let errorMessage {
                        agentDangerBanner(errorMessage)
                    }
                    if let app = selectedApp {
                        scopePicker(for: app)
                    } else {
                        appList
                    }
                }
                .padding(.top, 16)
                .padding(.bottom, 28)
            }
            .background(Color.raftCanvasWarm.ignoresSafeArea())
            .navigationTitle(Text(verbatim: selectedApp?.name ?? L10n.t("ios_agent_apps_grant_action", "Grant app access")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if selectedApp != nil {
                        Button {
                            selectedApp = nil
                            selectedScopes = []
                            errorMessage = nil
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.left")
                                Text(L10n.t("common_cancel", "Cancel"))
                            }
                        }
                        .disabled(submitting)
                    } else {
                        Button(role: .cancel) {
                            dismiss()
                        } label: {
                            Text(L10n.t("common_cancel", "Cancel"))
                        }
                        .disabled(submitting)
                    }
                }
                if let app = selectedApp {
                    ToolbarItem(placement: .confirmationAction) {
                        if submitting {
                            ProgressView()
                                .accessibilityLabel(Text(verbatim: L10n.t("ios_agent_apps_granting", "Granting…")))
                        } else {
                            Button {
                                Task { await submitGrant(app: app) }
                            } label: {
                                Text(verbatim: L10n.t("ios_agent_apps_grant_confirm", "Grant access"))
                                    .font(.custom(RaftFont.semibold, size: 17, relativeTo: .body))
                            }
                            .disabled(selectedScopes.isEmpty || submitting)
                            .accessibilityIdentifier("grant-app-confirm")
                        }
                    }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.raftCanvasWarm)
        .interactiveDismissDisabled(submitting)
        .task { await advStore.loadGrantableApps(agentId) }
    }

    @ViewBuilder
    private var appList: some View {
        switch advStore.grantableApps[agentId] {
        case .idle, .loading, nil:
            RaftGroupCard {
                VStack(alignment: .leading, spacing: 12) {
                    SkeletonBlock(width: 150, height: 15)
                    SkeletonBlock(width: 220, height: 12)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .failed:
            RaftGroupCard {
                AgentInlineRetry(
                    text: L10n.t("ios_agent_apps_load_failed", "Couldn’t load app access."),
                    retrying: false
                ) {
                    Task { await advStore.loadGrantableApps(agentId) }
                }
            }
        case .loaded(let apps):
            if apps.isEmpty {
                EmptyStateView(
                    title: L10n.t("ios_agent_apps_grant_empty_title", "No apps available to grant"),
                    detail: L10n.t("ios_agent_apps_grant_empty_detail", "Install apps on the web to grant them to Agents.")
                ) {
                    IllustrationSticker(systemImage: "app.badge", color: .raftStone)
                }
                .padding(.top, 24)
            } else {
                AgentSectionHeader(title: L10n.t("ios_agent_apps_grant_choose_app", "Choose an app"))
                RaftGroupCard {
                    ForEach(Array(apps.enumerated()), id: \.element.id) { idx, app in
                        if idx > 0 { RowDivider(inset: 60) }
                        Button {
                            selectedApp = app
                            selectedScopes = Set(app.scopes)
                            errorMessage = nil
                        } label: {
                            HStack(spacing: 12) {
                                AppLogoTile(name: app.name, logoUrl: app.logoUrl, size: 36)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: app.name)
                                        .raftFont(.rowTitle)
                                        .foregroundStyle(Color.raftTextPrimary)
                                    if let desc = app.description, !desc.isEmpty {
                                        Text(verbatim: desc)
                                            .raftFont(.footnote)
                                            .foregroundStyle(Color.raftTextSecondary)
                                            .lineLimit(2)
                                    }
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Color.raftTextDisabled)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .frame(minHeight: 56)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(RowButtonStyle())
                        .accessibilityIdentifier("grant-app-row-\(app.clientId)")
                    }
                }
            }
        default:
            EmptyView()
        }
    }

    private func scopePicker(for app: AgentGrantableApp) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: L10n.f("ios_agent_apps_grant_scope_hint", "Choose which permissions %1$@ gets on %2$@.", agentName, app.name))
                .raftFont(.callout)
                .foregroundStyle(Color.raftTextSecondary)
                .padding(.horizontal, 20)

            RaftGroupCard {
                ForEach(Array(app.scopes.enumerated()), id: \.element) { idx, rawScope in
                    if idx > 0 { RowDivider(inset: 48) }
                    let cap = AgentAppScopeCapability.classify(rawScope)
                    let checked = selectedScopes.contains(rawScope)
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        if checked {
                            selectedScopes.remove(rawScope)
                        } else {
                            selectedScopes.insert(rawScope)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 20))
                                .foregroundStyle(checked ? Color.raftTextPrimary : Color.raftTextDisabled)
                            Text(verbatim: cap.title)
                                .raftFont(cap.isRaw ? .monoCaption : .rowTitleMedium)
                                .foregroundStyle(Color.raftTextPrimary)
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RowButtonStyle())
                    .accessibilityAddTraits(checked ? [.isButton, .isSelected] : .isButton)
                }
            }

            if selectedScopes.isEmpty {
                inlineErrorRow(L10n.t("ios_agent_apps_grant_select_one", "Select at least one permission."))
                    .padding(.horizontal, 20)
            }
        }
    }

    private func submitGrant(app: AgentGrantableApp) async {
        guard !submitting, !selectedScopes.isEmpty else { return }
        submitting = true
        errorMessage = nil
        let orderedScopes = app.scopes.filter { selectedScopes.contains($0) }
        do {
            _ = try await advStore.grantAppAccess(agentId: agentId, clientId: app.clientId, scopes: orderedScopes)
            submitting = false
            model.showToast(.success(L10n.f("ios_agent_apps_granted_toast", "Granted %1$@", app.name)))
            dismiss()
        } catch {
            submitting = false
            errorMessage = AgentAdvancedErrorText.describe(
                error,
                fallback: L10n.t("ios_agent_apps_grant_failed", "Couldn’t grant access. Try again.")
            )
        }
    }
}

// MARK: Module C5 — Built-in Raft Scopes (Independent Push Page)

struct AgentBuiltinScopesView: View {
    let agentId: String

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var draft: AgentBuiltinScopesDraft?
    @State private var saving = false
    @State private var confirmsReset = false
    @State private var confirmsDiscard = false
    @State private var successTick = 0

    private var advStore: AgentAdvancedStore { workspace.agentAdvanced }
    private var agent: AgentProfile? { workspace.agents.agent(agentId) }
    private var hasUnsavedChanges: Bool { draft?.isDirty == true && canManage }

    private var canManage: Bool {
        guard let agent, !workspace.preferences.readOnly else { return false }
        return AgentAdvancedPermissions.resolve(
            agent: agent,
            role: workspace.agents.serverRole,
            currentUserId: workspace.currentUserId
        ).canManageBuiltinScopes
    }

    private var windowBottomSafeArea: CGFloat {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return scene?.keyWindow?.safeAreaInsets.bottom ?? 0
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                content
            }
            .padding(.top, 12)
            .padding(.bottom, hasUnsavedChanges ? 24 : max(windowBottomSafeArea, 16) + 24)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if hasUnsavedChanges {
                dirtyFloatingBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .ignoresSafeArea(.container, edges: .bottom)
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .raftNavigationTitle(L10n.t("ios_agent_entry_builtin_scopes", "Built-in permissions"), subtitle: agent?.visibleName)
        .navigationBarBackButtonHidden(hasUnsavedChanges)
        .toolbar {
            if hasUnsavedChanges {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        confirmsDiscard = true
                    } label: {
                        Image(systemName: "chevron.backward")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(minWidth: 32, minHeight: 32)
                    }
                    .disabled(saving)
                    .accessibilityLabel(Text(verbatim: L10n.t("ios_back", "Back")))
                    .accessibilityIdentifier("scopes-back-button")
                }
            }
        }
        .animation(.snappy(duration: 0.22), value: hasUnsavedChanges)
        .refreshable {
            await detachedRefresh {
                await advStore.loadBuiltinScopes(agentId, force: true)
                syncDraftFromStore(overwriteDirty: true)
            }
        }
        .onAppear {
            syncDraftFromStore(overwriteDirty: false)
            #if DEBUG
            if PreviewGallery.screen == "adv-08-dirty", var active = draft, !active.isDirty {
                let key: AgentBuiltinScopeKey = .channelJoin
                active.toggle(key, isOn: !active.draftEnabled.contains(key.rawValue))
                draft = active
            }
            #endif
        }
        .task {
            await advStore.loadBuiltinScopes(agentId)
            syncDraftFromStore(overwriteDirty: false)
            #if DEBUG
            if PreviewGallery.screen == "adv-08-dirty", var active = draft, !active.isDirty {
                let key: AgentBuiltinScopeKey = .channelJoin
                active.toggle(key, isOn: !active.draftEnabled.contains(key.rawValue))
                draft = active
            }
            #endif
        }
        .onChange(of: advStore.builtinScopes[agentId]) { _, _ in
            syncDraftFromStore(overwriteDirty: false)
        }
        .sensoryFeedback(.success, trigger: successTick)
        .alert(
            L10n.t("ios_agent_scopes_reset_confirm_title", "Reset permissions to default?"),
            isPresented: $confirmsReset
        ) {
            Button(L10n.t("common_cancel", "Cancel"), role: .cancel) {}
            Button(L10n.t("ios_agent_scopes_reset_default", "Reset to default"), role: .destructive) {
                Task { await resetToDefault() }
            }
        } message: {
            Text(verbatim: L10n.t("ios_agent_scopes_reset_confirm_detail", "Replaces custom permissions with the server defaults."))
        }
        .alert(
            L10n.t("ios_agent_scopes_discard_title", "Discard unsaved changes?"),
            isPresented: $confirmsDiscard
        ) {
            Button(L10n.t("ios_agent_scopes_keep_editing", "Keep editing"), role: .cancel) {}
            Button(L10n.t("ios_agent_scopes_discard", "Discard changes"), role: .destructive) {
                draft?.discard()
                dismiss()
            }
        } message: {
            Text(verbatim: L10n.t("ios_agent_scopes_discard_detail", "Your permission changes haven’t been saved yet."))
        }
        .accessibilityIdentifier("agent-builtin-scopes-page")
    }

    @ViewBuilder
    private var content: some View {
        switch advStore.builtinScopes[agentId] {
        case .idle, .loading, nil:
            RaftGroupCard {
                VStack(alignment: .leading, spacing: 12) {
                    SkeletonBlock(width: 140, height: 15)
                    SkeletonBlock(width: 240, height: 12)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .forbidden:
            RaftGroupCard {
                AgentCardNote(text: L10n.t("ios_agent_error_forbidden", "You don’t have permission to do that"))
            }
        case .unavailable:
            EmptyView()
        case .failed:
            RaftGroupCard {
                AgentInlineRetry(
                    text: L10n.t("ios_agent_scopes_load_failed", "Couldn’t load permissions."),
                    retrying: false
                ) {
                    Task {
                        await advStore.loadBuiltinScopes(agentId, force: true)
                        syncDraftFromStore(overwriteDirty: true)
                    }
                }
            }
        case .loaded(let serverState):
            let activeDraft = draft ?? AgentBuiltinScopesDraft(serverState: serverState)

            if !canManage {
                readOnlyBanner(L10n.t("ios_agent_scopes_readonly_note", "Read-only. You don’t have permission to edit these settings."))
            }

            // Mode Status Card
            RaftGroupCard {
                VStack(alignment: .leading, spacing: 8) {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 8) {
                            modeChip(isCustom: serverState.isCustom)
                            Text(verbatim: L10n.f("ios_agent_scopes_revision", "Revision %1$d", Int(serverState.revision)))
                                .font(.custom(RaftFont.mono, size: 12, relativeTo: .caption))
                                .foregroundStyle(Color.raftTextTertiary)
                                .fixedSize(horizontal: false, vertical: true)
                            if activeDraft.isDirty && canManage {
                                unsavedBadge
                            }
                            if serverState.isCustom && canManage {
                                resetToDefaultButton
                            }
                        }
                    } else {
                        HStack(spacing: 8) {
                            modeChip(isCustom: serverState.isCustom)
                            Text(verbatim: L10n.f("ios_agent_scopes_revision", "Revision %1$d", Int(serverState.revision)))
                                .font(.custom(RaftFont.mono, size: 12, relativeTo: .caption))
                                .foregroundStyle(Color.raftTextTertiary)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            // Strictly shown ONLY when mode == .custom && canManage == true
                            if serverState.isCustom && canManage {
                                resetToDefaultButton
                            }
                        }
                        if activeDraft.isDirty && canManage {
                            unsavedBadge
                        }
                    }
                    Text(verbatim: serverState.isCustom
                        ? L10n.t("ios_agent_scopes_custom_note", "Custom permissions are active for this Agent.")
                        : L10n.t("ios_agent_scopes_default_note", "Using the server’s default permissions for Agents.")
                    )
                    .raftFont(.footnote)
                    .foregroundStyle(Color.raftTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            // 2 Groups · 9 Categories · 14 Toggles
            ForEach(AgentBuiltinScopeKey.Group.allCases) { group in
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: group.title)
                        .raftFont(.grotesk(RaftFont.bold, 15, relativeTo: .headline))
                        .foregroundStyle(Color.raftTextPrimary)
                        .padding(.horizontal, 20)
                        .accessibilityAddTraits(.isHeader)

                    ForEach(group.categories) { category in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: category.title)
                                .raftFont(.grotesk(RaftFont.semibold, 12, relativeTo: .caption))
                                .foregroundStyle(Color.raftTextTertiary)
                                .padding(.horizontal, 20)

                            RaftGroupCard {
                                ForEach(Array(category.keys.enumerated()), id: \.element.id) { idx, key in
                                    if idx > 0 { RowDivider(inset: 14) }
                                    Toggle(
                                        isOn: Binding(
                                            get: { activeDraft.draftEnabled.contains(key.rawValue) },
                                            set: { newValue in
                                                var next = draft ?? activeDraft
                                                next.toggle(key, isOn: newValue)
                                                draft = next
                                            }
                                        )
                                    ) {
                                        Text(verbatim: key.actionTitle)
                                            .raftFont(.rowTitleMedium)
                                            .foregroundStyle(Color.raftTextPrimary)
                                    }
                                    .disabled(!canManage || saving)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .frame(minHeight: 48)
                                    // Mandatory VoiceOver label combining category + action
                                    .accessibilityLabel(Text(verbatim: key.accessibilityLabel))
                                    .accessibilityIdentifier("scope-toggle-\(key.rawValue)")
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func modeChip(isCustom: Bool) -> some View {
        Text(verbatim: isCustom
            ? L10n.t("ios_agent_scopes_mode_custom", "Custom")
            : L10n.t("ios_agent_scopes_mode_default", "Default")
        )
        .raftFont(.grotesk(RaftFont.semibold, 12, relativeTo: .caption))
        .foregroundStyle(Color.raftTextPrimary)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(isCustom ? Color.raftHighlight : Color.raftFill, in: Capsule())
        .overlay(Capsule().strokeBorder(isCustom ? Color.raftHighlightStroke : Color.clear, lineWidth: 1))
    }

    private var unsavedBadge: some View {
        Text(verbatim: L10n.t("ios_agent_scopes_unsaved", "Unsaved changes"))
            .raftFont(.grotesk(RaftFont.semibold, 11, relativeTo: .caption2))
            .foregroundStyle(Color.raftWarning)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.raftHighlight, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.raftHighlightStroke, lineWidth: 1))
            .accessibilityIdentifier("scopes-unsaved-badge")
    }

    private var resetToDefaultButton: some View {
        Button {
            confirmsReset = true
        } label: {
            Text(verbatim: L10n.t("ios_agent_scopes_reset_default", "Reset to default"))
                .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                .foregroundStyle(Color.raftTextPrimary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .disabled(saving)
        .accessibilityIdentifier("scopes-reset-default")
    }

    private var dirtyFloatingBar: some View {
        let bottomInset = max(windowBottomSafeArea - 10, 14)
        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
                VStack(spacing: 8) {
                    Button {
                        Task { await saveDraft() }
                    } label: {
                        HStack(spacing: 6) {
                            if saving {
                                ProgressView().controlSize(.small).tint(Color.raftCard)
                            }
                            Text(verbatim: saving
                                ? L10n.t("ios_chedit_saving", "Saving…")
                                : L10n.t("ios_agent_scopes_save", "Save permissions")
                            )
                            .raftFont(.grotesk(RaftFont.semibold, 14, relativeTo: .subheadline))
                            .multilineTextAlignment(.center)
                        }
                        .foregroundStyle(Color.raftCard)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color.raftTextPrimary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(saving)
                    .accessibilityIdentifier("scopes-save")

                    Button {
                        draft?.discard()
                    } label: {
                        Text(verbatim: L10n.t("ios_agent_scopes_discard", "Discard changes"))
                            .raftFont(.grotesk(RaftFont.semibold, 14, relativeTo: .subheadline))
                            .foregroundStyle(Color.raftTextPrimary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(saving)
                    .accessibilityIdentifier("scopes-discard")
                }
                .padding(12)
                .background(Color.raftCard.opacity(0.97), in: shape)
                .overlay(shape.strokeBorder(Color.raftHairline, lineWidth: 0.5))
                .shadow(color: Color.black.opacity(0.10), radius: 14, y: 4)
            } else {
                let shape = Capsule()
                HStack(spacing: 10) {
                    Button {
                        draft?.discard()
                    } label: {
                        Text(verbatim: L10n.t("ios_agent_scopes_discard", "Discard changes"))
                            .raftFont(.grotesk(RaftFont.semibold, 14, relativeTo: .subheadline))
                            .foregroundStyle(Color.raftTextSecondary)
                            .lineLimit(1)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 42)
                    }
                    .buttonStyle(.plain)
                    .disabled(saving)
                    .accessibilityIdentifier("scopes-discard")

                    Spacer(minLength: 4)

                    Button {
                        Task { await saveDraft() }
                    } label: {
                        HStack(spacing: 6) {
                            if saving {
                                ProgressView().controlSize(.small).tint(Color.raftCard)
                            }
                            Text(verbatim: saving
                                ? L10n.t("ios_chedit_saving", "Saving…")
                                : L10n.t("ios_agent_scopes_save", "Save permissions")
                            )
                            .raftFont(.grotesk(RaftFont.semibold, 14, relativeTo: .subheadline))
                            .lineLimit(1)
                        }
                        .foregroundStyle(Color.raftCard)
                        .padding(.horizontal, 18)
                        .frame(minHeight: 42)
                        .background(Color.raftTextPrimary, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(saving)
                    .accessibilityIdentifier("scopes-save")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.raftCard.opacity(0.97), in: shape)
                .overlay(shape.strokeBorder(Color.raftHairline, lineWidth: 0.5))
                .shadow(color: Color.black.opacity(0.10), radius: 14, y: 4)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, bottomInset)
        .frame(maxWidth: .infinity)
        .background {
            LinearGradient(
                stops: [
                    .init(color: Color.raftCanvasWarm.opacity(0), location: 0),
                    .init(color: Color.raftCanvasWarm.opacity(0.92), location: 0.28),
                    .init(color: Color.raftCanvasWarm, location: 0.55),
                    .init(color: Color.raftCanvasWarm, location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)
        }
    }

    private func syncDraftFromStore(overwriteDirty: Bool) {
        guard case .loaded(let serverState) = advStore.builtinScopes[agentId] else { return }
        if draft == nil || overwriteDirty || draft?.isDirty == false {
            draft = AgentBuiltinScopesDraft(serverState: serverState)
        }
    }

    private func saveDraft() async {
        guard let active = draft, active.isDirty, !saving else { return }
        saving = true
        do {
            let updated = try await advStore.saveBuiltinScopes(agentId, scopes: active.sortedPayloadScopes)
            draft = AgentBuiltinScopesDraft(serverState: updated)
            saving = false
            successTick += 1
            model.showToast(.success(L10n.t("ios_agent_scopes_saved_toast", "Permissions saved")))
        } catch {
            saving = false
            model.showToast(.failure(AgentAdvancedErrorText.describe(
                error,
                fallback: L10n.t("ios_agent_scopes_save_failed", "Couldn’t save permissions. Try again.")
            )))
        }
    }

    private func resetToDefault() async {
        guard !saving else { return }
        saving = true
        do {
            let updated = try await advStore.resetBuiltinScopes(agentId)
            draft = AgentBuiltinScopesDraft(serverState: updated)
            saving = false
            successTick += 1
            model.showToast(.success(L10n.t("ios_agent_scopes_reset_toast", "Permissions reset to default")))
        } catch {
            saving = false
            model.showToast(.failure(AgentAdvancedErrorText.describe(
                error,
                fallback: L10n.t("ios_agent_scopes_save_failed", "Couldn’t save permissions. Try again.")
            )))
        }
    }
}

// MARK: Shared App Access Sub-components

private struct AppLogoTile: View {
    let name: String
    let logoUrl: String?
    var size: CGFloat = 36
    @Environment(Workspace.self) private var workspace: Workspace?

    private var resolvedURL: URL? {
        Persona.httpURL(logoUrl, relativeTo: workspace?.api.client.transport.environment().apiBaseURL)
    }

    var body: some View {
        Group {
            if let url = resolvedURL {
                AvatarImage(url: url)
            } else {
                ZStack {
                    Color.raftFill
                    Text(verbatim: String(name.prefix(1)).uppercased())
                        .raftFont(.grotesk(RaftFont.bold, size * 0.45, relativeTo: .headline))
                        .foregroundStyle(Color.raftTextPrimary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.raftHairline, lineWidth: 0.5))
        .accessibilityHidden(true)
    }
}

private struct AppCapabilitiesList: View {
    let capabilities: [AgentAppScopeCapability]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(capabilities) { cap in
                HStack(spacing: 8) {
                    Image(systemName: cap.systemImage)
                        .font(.system(size: 14))
                        .foregroundStyle(Color.raftTextSecondary)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    if cap.isRaw {
                        Text(verbatim: cap.title)
                            .raftFont(.monoCaption)
                            .foregroundStyle(Color.raftTextPrimary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    } else {
                        Text(verbatim: cap.title)
                            .raftFont(.callout)
                            .foregroundStyle(Color.raftTextPrimary)
                    }
                }
            }
        }
    }
}

@MainActor
private func readOnlyBanner(_ text: String) -> some View {
    HStack(spacing: 8) {
        Image(systemName: "eye")
            .font(.system(size: 13))
            .foregroundStyle(Color.raftTextSecondary)
            .accessibilityHidden(true)
        Text(verbatim: text)
            .raftFont(.footnote)
            .foregroundStyle(Color.raftTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .padding(.horizontal, 16)
}
