import SwiftUI
import UIKit

// MARK: 113 Computer detail (§22.3)

/// One computer: hero (tile, name, status chip, OS · hostname), action tiles (Restart / Update),
/// progress / failure / offline / permission banners, info card, resources (disk & memory),
/// runtimes (auth, usage, inline update), assigned Agents, and web management card.
struct ComputerDetailView: View {
    let machineId: String

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @State private var request: ComputerControlRequest?
    @State private var webURL: URL?
    @State private var showsTitle = false
    @State private var width: CGFloat = 390

    private var store: ComputersStore { workspace.computers }
    private var machine: ComputerMachine? { store.machine(machineId) }

    var body: some View {
        Group {
            if let machine {
                page(machine)
            } else if store.phase == .loaded {
                removed
            } else if case .failed = store.phase {
                LoadErrorView(title: L10n.t("ios_computers_load_failed", "Couldn’t load computers")) {
                    Task { await store.loadDetail(machineId: machineId) }
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel(Text(verbatim: L10n.t("ios_loading", "Loading")))
            }
        }
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .navigationTitle(Text(verbatim: machine?.visibleName ?? ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(verbatim: machine?.visibleName ?? "")
                    .font(.custom(RaftFont.monoBold, size: 16, relativeTo: .headline))
                    .foregroundStyle(Color.raftTextPrimary)
                    .lineLimit(1)
                    .opacity(showsTitle ? 1 : 0)
                    .animation(.easeOut(duration: 0.15), value: showsTitle)
                    .accessibilityAddTraits(.isHeader)
            }
            if let machine {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            webURL = model.computerWebURL(machine.id)
                        } label: {
                            Label(L10n.t("ios_agents_manage_web", "Manage on the web"), systemImage: "arrow.up.right.square")
                        }
                        if let host = machine.hostname?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty {
                            Button {
                                UIPasteboard.general.string = host
                                model.showToast(.success(L10n.t("common_copied", "Copied")))
                            } label: {
                                Label(L10n.t("ios_computer_copy_hostname", "Copy hostname"), systemImage: "doc.on.doc")
                            }
                        }
                    } label: {
                        Label(L10n.t("ios_task_more", "More options"), systemImage: "ellipsis")
                    }
                    .accessibilityIdentifier("computer-more")
                }
            }
        }
        .task {
            let needAgents = workspace.agents.phase != .loaded
            async let detailTask: Void = store.loadDetail(machineId: machineId)
            async let agentsTask: Void = { @MainActor in
                if needAgents {
                    await workspace.agents.load()
                }
            }()
            _ = await (detailTask, agentsTask)
        }
        .onDisappear {
            store.clearRuntimeUpgradeResults(machineId: machineId)
        }
        .onChange(of: store.lastFeedback?.id) { _, _ in
            if let event = store.lastFeedback, event.machineId == machineId {
                ComputerActionRunner.handleFeedback(event, model: model)
            }
        }
        .computerControlConfirmations($request)
        .safariSheet($webURL)
    }

    private func page(_ machine: ComputerMachine) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let state = ComputerVisualState.resolve(machine: machine, store: store)
            let canControl = store.canControl(machine)
            let eligibility = store.updateEligibility(for: machine)

            ScrollView {
                VStack(spacing: 0) {
                    ComputerHero(machine: machine, state: state, narrow: width < 340)

                    let showsProgressOverlay = store.isUpdating(machine)
                        || store.isRestarting(machine)
                        || store.recentlyUpdated[machine.id] != nil

                    if store.canAct(machine) && !showsProgressOverlay {
                        ComputerActionTiles(
                            machine: machine,
                            eligibility: eligibility,
                            width: width,
                            request: $request
                        )
                        .padding(.top, 20)
                        .padding(.horizontal, 16)
                    }

                    // Status banners: upgrading, restarting, restart timed out, recently updated, failed, reinstall, offline
                    statusBanners(machine: machine, eligibility: eligibility, canControl: canControl, now: context.date)

                    // Info card
                    ComputerInfoCard(machine: machine, eligibility: eligibility, now: context.date)
                        .padding(.top, 20)

                    if machine.isOnline && !canControl {
                        memberPermissionNote(machine: machine)
                            .padding(.top, 8)
                    }

                    // Resources (Disk & Memory): visible when online
                    if machine.isOnline && (machine.diskStatus != nil || machine.memoryStatus != nil) {
                        ComputerResourcesCard(disk: machine.diskStatus, memory: machine.memoryStatus)
                            .padding(.top, 20)
                    }

                    // Runtimes
                    if !machine.runtimes.isEmpty {
                        ComputerRuntimesSection(
                            machine: machine,
                            canControl: canControl,
                            now: context.date,
                            openWeb: { webURL = model.computerWebURL(machine.id) }
                        )
                        .padding(.top, 20)
                    }

                    // Assigned Agents
                    ComputerAgentsSection(machine: machine, now: context.date)
                        .padding(.top, 20)

                    // Manage on the web card
                    if !workspace.isOffline {
                        ComputerManageWebCard {
                            webURL = model.computerWebURL(machine.id)
                        }
                        .padding(.top, 20)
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
                    async let listTask: Void = store.load()
                    async let detailTask: Void = store.loadDetail(machineId: machineId)
                    _ = await (listTask, detailTask)
                }
            }
        }
        .accessibilityIdentifier("computer-detail")
    }

    @ViewBuilder
    private func statusBanners(
        machine: ComputerMachine,
        eligibility: ComputerUpdateEligibility,
        canControl: Bool,
        now: Date
    ) -> some View {
        if case .upgrading(let targetVersion) = eligibility {
            ComputerUpgradeProgressCard(
                machine: machine,
                targetVersion: targetVersion,
                step: store.upgradeStep(for: machine) ?? .install
            )
            .padding(.top, 16)
        } else if store.isRestarting(machine) {
            ComputerRestartingCard(name: machine.visibleName)
                .padding(.top, 16)
        } else if let updatedVersion = store.recentlyUpdated[machine.id] {
            ComputerUpdatedBanner(version: updatedVersion)
                .padding(.top, 16)
        } else if ComputerUpdateEligibility.shouldShowFailureBanner(machine: machine, eligibility: eligibility, canControl: canControl) {
            ComputerUpgradeFailedCard(
                machine: machine,
                openWeb: { webURL = model.computerWebURL(machine.id) }
            )
            .padding(.top, 16)
        }

        if store.restartTimedOut.contains(machine.id) {
            ComputerInlineNoticeCard(
                icon: "exclamationmark.triangle.fill",
                iconColor: .raftWarning,
                title: L10n.t("ios_computer_restart_timeout_title", "Restart timed out"),
                bodyText: L10n.t("ios_computer_restart_timeout_body", "The restart timed out. Check that the computer is online, then try again.")
            )
            .padding(.top, 16)
            .accessibilityIdentifier("computer-restart-timeout-card")
        }

        if case .reinstall = eligibility {
            ComputerInlineNoticeCard(
                icon: "exclamationmark.triangle.fill",
                iconColor: .raftWarning,
                title: L10n.t("ios_computer_attn_too_old", "Too old to run Agents"),
                bodyText: L10n.t("ios_computer_version_manual", "Update it on the computer. Steps are on the web")
            )
            .padding(.top, 16)
            .accessibilityIdentifier("computer-reinstall-card")
        }

        if !machine.isOnline {
            ComputerDetailOfflineCard(machine: machine, now: now)
                .padding(.top, 16)
        }
    }

    private func memberPermissionNote(machine: ComputerMachine) -> some View {
        let text: String
        if let ownerName = machine.owner?.visibleName, !ownerName.isEmpty {
            text = L10n.f("ios_computer_member_note_owner", "Only admins and %1$@ can restart or update this computer.", ownerName)
        } else {
            text = L10n.t("ios_computer_member_note_admins", "Only admins can restart or update this computer.")
        }
        return Text(verbatim: text)
            .raftFont(.footnote)
            .foregroundStyle(Color.raftTextSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 30)
            .accessibilityIdentifier("computer-member-note")
    }

    private var removed: some View {
        EmptyStateView(title: L10n.t("ios_computer_removed_title", "This computer was removed")) {
            IllustrationSticker(systemImage: "desktopcomputer", color: .raftStone)
        } actions: {
            SecondaryButton(title: L10n.t("ios_back", "Back"), compact: true) { model.pop() }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityIdentifier("computer-removed")
    }
}

// MARK: Hero

private struct ComputerHero: View {
    let machine: ComputerMachine
    let state: ComputerVisualState
    let narrow: Bool

    var body: some View {
        VStack(spacing: 0) {
            ComputerTile(
                symbol: machine.deviceSymbol,
                state: state,
                side: 72,
                radius: 8,
                light: 15,
                lightOffset: 5,
                ringWidth: 2,
                ring: .raftCanvasWarm,
                hero: true
            )
            .opacity(state == .offline ? 0.72 : 1)
            .padding(.top, 9)

            Text(verbatim: machine.visibleName)
                .raftFont(.grotesk(RaftFont.bold, 24, relativeTo: .title2))
                .tracking(-0.24)
                .foregroundStyle(Color.raftTextPrimary)
                .lineLimit(1)
                .padding(.horizontal, narrow ? 24 : 72)
                .padding(.top, 14)
                .accessibilityAddTraits(.isHeader)

            ComputerStatusChip(state: state)
                .padding(.top, 6)
                .padding(.horizontal, 16)

            if let subtitle = machine.heroSubtitle {
                Text(verbatim: subtitle)
                    .raftFont(.monoCaption)
                    .foregroundStyle(Color.raftTextTertiary)
                    .lineLimit(1)
                    .padding(.top, 6)
                    .padding(.horizontal, 24)
            }

            if let description = machine.description?.trimmingCharacters(in: .whitespacesAndNewlines), !description.isEmpty {
                Text(verbatim: description)
                    .raftFont(.callout)
                    .foregroundStyle(Color.raftTextSecondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.top, 8)
                    .padding(.horizontal, 32)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: Action tiles (§22.3.3, §22.11)

private struct ComputerActionTiles: View {
    let machine: ComputerMachine
    let eligibility: ComputerUpdateEligibility
    let width: CGFloat
    @Binding var request: ComputerControlRequest?
    @Environment(Workspace.self) private var workspace
    @Environment(\.dynamicTypeSize) private var typeSize

    private var store: ComputersStore { workspace.computers }
    private var vertical: Bool { width < 300 || typeSize.isAccessibilitySize }

    private var updateTargetVersion: String? {
        if case .oneClick(let v) = eligibility { return v }
        return nil
    }

    var body: some View {
        let busy = store.isBusy(machine)
        let isRestarting = store.isRestarting(machine)
        let isUpdating = store.isUpdating(machine)
        let hasUpdate = updateTargetVersion != nil || isUpdating
        let horizontalSingle = !hasUpdate || vertical
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))

        layout {
            ComputerActionTile(
                title: L10n.t("ios_computer_action_restart", "Restart"),
                systemImage: "arrow.clockwise",
                horizontal: horizontalSingle,
                loading: isRestarting
            ) {
                request = ComputerControlRequest(
                    action: .restart,
                    machineId: machine.id,
                    name: machine.visibleName,
                    agentCount: machine.agentCount,
                    ownerName: machine.owner?.visibleName
                )
            }
            .disabled(busy)
            .accessibilityHint(Text(verbatim: L10n.t("ios_computer_restart_hint_a11y", "Asks to confirm before restarting")))
            .accessibilityIdentifier("computer-restart")

            if let targetVersion = updateTargetVersion {
                ComputerActionTile(
                    title: L10n.t("ios_computer_action_update", "Update"),
                    systemImage: "arrow.down.circle",
                    badgeDot: true,
                    horizontal: vertical,
                    loading: isUpdating
                ) {
                    request = ComputerControlRequest(
                        action: .update(targetVersion: targetVersion),
                        machineId: machine.id,
                        name: machine.visibleName,
                        agentCount: machine.agentCount,
                        ownerName: machine.owner?.visibleName
                    )
                }
                .disabled(busy)
                .accessibilityHint(Text(verbatim: L10n.t("ios_computer_update_hint_a11y", "Asks to confirm before updating")))
                .accessibilityIdentifier("computer-update")
            } else if isUpdating {
                ComputerActionTile(
                    title: L10n.t("ios_computer_status_updating", "Updating…"),
                    systemImage: "arrow.down.circle",
                    horizontal: vertical,
                    loading: true
                ) {}
                .disabled(true)
                .accessibilityIdentifier("computer-update")
            }
        }
    }
}

private struct ComputerActionTile: View {
    let title: String
    let systemImage: String
    var badgeDot = false
    var horizontal = false
    var loading = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Group {
                if horizontal {
                    HStack(spacing: 8) {
                        icon(20)
                        Text(verbatim: title)
                            .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, minHeight: 52)
                } else {
                    VStack(spacing: 4) {
                        icon(22)
                        Text(verbatim: title)
                            .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, minHeight: 64)
                }
            }
            .foregroundStyle(isEnabled ? Color.raftTextPrimary : Color.raftTextDisabled)
            .contentShape(Rectangle())
        }
        .buttonStyle(ComputerTileButtonStyle())
        .allowsHitTesting(!loading)
    }

    @ViewBuilder private func icon(_ size: CGFloat) -> some View {
        if loading {
            ProgressView().controlSize(.small).frame(height: size)
        } else {
            Image(systemName: systemImage)
                .font(.system(size: size, weight: .regular))
                .overlay(alignment: .topTrailing) {
                    if badgeDot && isEnabled {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(Color.raftPink)
                            .overlay(
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .strokeBorder(Color.raftInk, lineWidth: RaftLine.ink)
                            )
                            .frame(width: 8, height: 8)
                            .offset(x: 4, y: -3)
                    }
                }
        }
    }
}

private struct ComputerTileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        configuration.label
            .background {
                shape.fill(Color.raftCard)
                if configuration.isPressed {
                    shape.fill(Color.raftRowPressed)
                }
            }
    }
}

// MARK: Status / Progress / Failure / Offline cards (§22.5)

private struct ComputerUpgradeProgressCard: View {
    let machine: ComputerMachine
    let targetVersion: String
    let step: ComputerUpgradeStep
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(verbatim: L10n.f("ios_computer_updating_to", "Updating to v%1$@…", ComputerFormat.bareVersion(targetVersion)))
                    .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                    .foregroundStyle(Color.raftTextPrimary)
            }

            // 3-segment progress bar (§22.5.1, 114b): 6pt tall, r3
            HStack(spacing: 6) {
                ForEach(1...3, id: \.self) { index in
                    let active = step.index >= index
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(active
                            ? (scheme == .dark ? Color(hex: 0xFAFAF7).opacity(0.60) : Color.raftInk.opacity(0.80))
                            : Color.raftTextTertiary.opacity(0.18))
                        .frame(height: 6)
                }
            }
            .accessibilityHidden(true)

            Text(verbatim: phaseDescription)
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.raftCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier("computer-upgrade-progress-card")
    }

    private var phaseDescription: String {
        if machine.upgradeRequest?.phase?.lowercased() == "draining" {
            let count = machine.upgradeRequest?.drainingAgentIds?.count ?? machine.agentCount
            return L10n.f(
                "ios_computer_progress_draining",
                "Waiting for %1$d Agents to finish their work, then it restarts (up to 10 min). Agents reconnect by themselves.",
                max(1, count)
            )
        }
        return L10n.t("ios_computer_progress_restarting", "Restarting. It reconnects when it’s done.")
    }
}

private struct ComputerRestartingCard: View {
    let name: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ProgressView().controlSize(.small).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: L10n.t("ios_computer_status_restarting", "Restarting…"))
                    .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                    .foregroundStyle(Color.raftTextPrimary)
                Text(verbatim: L10n.f("ios_computer_restarting_body", "Agents reconnect when %1$@ is back, usually within a minute.", name))
                    .raftFont(.footnote)
                    .foregroundStyle(Color.raftTextSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.raftCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("computer-restarting-card")
    }
}

private struct ComputerUpdatedBanner: View {
    let version: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.raftLime)
            Text(verbatim: L10n.f("ios_computer_toast_updated", "Updated to v%1$@", ComputerFormat.bareVersion(version)))
                .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                .foregroundStyle(Color.raftTextPrimary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.raftCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16)
        .accessibilityIdentifier("computer-updated-banner")
    }
}

private struct ComputerUpgradeFailedCard: View {
    let machine: ComputerMachine
    let openWeb: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.raftWarning)
                Text(verbatim: L10n.t("ios_computer_update_failed_title", "Couldn’t finish the update"))
                    .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                    .foregroundStyle(Color.raftTextPrimary)
            }
            InlineCodeText(text: L10n.f(
                "ios_computer_update_failed_body",
                "Still on v%1$@. On %2$@, run `raft-computer status` to check, then tap Update to try again.",
                ComputerFormat.bareVersion(machine.displayVersion ?? "—"),
                machine.visibleName
            ))

            Button(action: openWeb) {
                HStack(spacing: 4) {
                    Text(verbatim: L10n.t("ios_computer_details_web", "Details on the web"))
                        .underline(true, color: .raftTextSecondary)
                    Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .bold))
                }
                .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                .foregroundStyle(Color.raftTextSecondary)
                .padding(.top, 2)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.raftCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16)
        .accessibilityIdentifier("computer-upgrade-failed-card")
    }
}

private struct ComputerInlineNoticeCard: View {
    let icon: String
    let iconColor: Color
    let title: String
    let bodyText: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(iconColor)
                Text(verbatim: title)
                    .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                    .foregroundStyle(Color.raftTextPrimary)
            }
            Text(verbatim: bodyText)
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextSecondary)
                .padding(.leading, 23)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.raftCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
    }
}

private struct ComputerDetailOfflineCard: View {
    let machine: ComputerMachine
    let now: Date

    var body: some View {
        let title: String
        if let date = machine.lastHeartbeatDate {
            title = L10n.f("ios_computer_offline_since", "%1$@ has been offline since %2$@", machine.visibleName, AgentFormat.absolute(date))
        } else {
            title = L10n.f("ios_computer_offline_now", "%1$@ is offline", machine.visibleName)
        }
        return ComputerInlineNoticeCard(
            icon: machine.deviceSymbol,
            iconColor: .raftTextSecondary,
            title: title,
            bodyText: L10n.t("ios_computer_offline_note", "Agents on this computer reconnect automatically when it’s back online.")
        )
        .accessibilityIdentifier("computer-offline-card")
    }
}

// MARK: Info card (§22.3.4)

private struct ComputerInfoCard: View {
    let machine: ComputerMachine
    let eligibility: ComputerUpdateEligibility
    let now: Date

    var body: some View {
        RaftGroupCard {
            VStack(spacing: 0) {
                infoRow(
                    label: L10n.t("ios_computer_info_owner", "Owner"),
                    value: ownerText
                )

                if let version = machine.displayVersion {
                    RowDivider(inset: 14)
                    versionRow(version: version)
                }

                if let os = machine.osDisplayName {
                    RowDivider(inset: 14)
                    infoRow(label: L10n.t("ios_computer_info_os", "OS"), value: os)
                }

                if let host = machine.hostname?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty {
                    RowDivider(inset: 14)
                    infoRow(label: L10n.t("ios_computer_info_hostname", "Hostname"), value: host, mono: true)
                }

                if let date = machine.lastHeartbeatDate, !machine.isOnline {
                    RowDivider(inset: 14)
                    infoRow(
                        label: L10n.t("ios_computer_info_last_seen", "Last seen"),
                        value: AgentFormat.relative(date, now: now)
                    )
                }
            }
        }
        .accessibilityIdentifier("computer-info-card")
    }

    private var ownerText: String {
        guard let owner = machine.owner else {
            return L10n.t("ios_computer_owner_public", "Public")
        }
        if let handle = owner.handle, handle.lowercased() != "@\(owner.visibleName.lowercased())" {
            return "\(owner.visibleName) \(handle)"
        }
        return owner.visibleName
    }

    private func infoRow(label: String, value: String, mono: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(verbatim: label)
                .raftFont(.callout)
                .foregroundStyle(Color.raftTextSecondary)
            Spacer(minLength: 8)
            Text(verbatim: value)
                .raftFont(mono ? .monoCaption : .callout)
                .foregroundStyle(Color.raftTextPrimary)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .accessibilityElement(children: .combine)
    }

    private func versionRow(version: String) -> some View {
        let subtitle = versionSubtitle
        let isWarning: Bool = {
            switch eligibility {
            case .oneClick, .reinstall, .manualUpgrade, .systemService: return true
            default: return false
            }
        }()

        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(verbatim: L10n.t("ios_computer_info_version", "Raft Computer"))
                    .raftFont(.callout)
                    .foregroundStyle(Color.raftTextSecondary)
                Spacer(minLength: 8)
                Text(verbatim: ComputerFormat.prefixedVersion(version))
                    .raftFont(.monoCaption)
                    .foregroundStyle(Color.raftTextPrimary)
            }
            if let subtitle {
                Text(verbatim: subtitle)
                    .raftFont(.footnote)
                    .foregroundStyle(isWarning ? Color.raftWarning : Color.raftTextTertiary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .multilineTextAlignment(.trailing)
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .accessibilityElement(children: .combine)
    }

    private var versionSubtitle: String? {
        switch eligibility {
        case .upToDate:
            return L10n.t("ios_computer_version_up_to_date", "Up to date")
        case .oneClick(let target):
            return L10n.f("ios_computer_version_available", "v%1$@ available", ComputerFormat.bareVersion(target))
        case .managedByDesktop:
            return L10n.t("ios_computer_version_desktop", "Raft Desktop keeps it updated")
        case .manualUpgrade, .systemService, .reinstall:
            return L10n.t("ios_computer_version_manual", "Update it on the computer. Steps are on the web")
        case .upgrading(let target):
            return L10n.f("ios_computer_updating_to", "Updating to v%1$@…", ComputerFormat.bareVersion(target))
        }
    }
}

// MARK: Resources card (Disk & Memory, §22.3.4)

private struct ComputerResourcesCard: View {
    let disk: ComputerResourceStatus?
    let memory: ComputerResourceStatus?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        RaftGroupCard {
            VStack(spacing: 0) {
                if let disk {
                    resourceRow(
                        label: L10n.t("ios_computer_resource_disk", "Disk"),
                        detail: L10n.f(
                            "ios_computer_resource_disk_detail",
                            "%1$@ / %2$@ · %3$d%% used",
                            ComputerFormat.bytes(disk.usedBytes),
                            ComputerFormat.bytes(disk.totalBytes),
                            disk.usedPercent
                        ),
                        fraction: disk.usedFraction,
                        warning: disk.isLowDisk
                    )
                }
                if disk != nil && memory != nil {
                    RowDivider(inset: 14)
                }
                if let memory {
                    resourceRow(
                        label: L10n.t("ios_computer_resource_memory", "Memory"),
                        detail: L10n.f(
                            "ios_computer_resource_memory_detail",
                            "%1$@ / %2$@ · %3$d%% used",
                            ComputerFormat.bytes(memory.usedBytes),
                            ComputerFormat.bytes(memory.totalBytes),
                            memory.usedPercent
                        ),
                        fraction: memory.usedFraction,
                        warning: memory.usedFraction >= 0.90
                    )
                }
            }
        }
        .accessibilityIdentifier("computer-resources-card")
    }

    private func resourceRow(label: String, detail: String, fraction: Double, warning: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: label)
                    .raftFont(.callout)
                    .foregroundStyle(Color.raftTextPrimary)
                Spacer(minLength: 8)
                    Text(verbatim: detail)
                        .raftFont(.monoCaption)
                        .foregroundStyle(warning ? Color.raftWarning : Color.raftTextSecondary)
                        .lineLimit(1)
            }
            ComputerProgressBar(fraction: fraction, warning: warning, dark: scheme == .dark)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .accessibilityElement(children: .combine)
    }
}

private struct ComputerProgressBar: View {
    let fraction: Double
    let warning: Bool
    let dark: Bool
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { proxy in
            let clamped = min(1, max(0, fraction))
            let shape = RoundedRectangle(cornerRadius: height / 2, style: .continuous)
            ZStack(alignment: .leading) {
                shape.fill(Color.raftTextTertiary.opacity(0.18))
                shape
                    .fill(warning ? Color.raftWarning : (dark ? Color(hex: 0xFAFAF7).opacity(0.60) : Color.raftInk.opacity(0.75)))
                    .frame(width: max(4, proxy.size.width * clamped))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

// MARK: Runtimes section (§22.3.5, §22.5.3)

private struct ComputerRuntimesSection: View {
    let machine: ComputerMachine
    let canControl: Bool
    let now: Date
    let openWeb: () -> Void
    @Environment(Workspace.self) private var workspace
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme

    private var store: ComputersStore { workspace.computers }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: L10n.t("ios_computer_section_runtimes", "Runtimes"))
                    .raftFont(.footnoteStrong)
                    .foregroundStyle(Color.raftTextSecondary)
                Text(verbatim: String(machine.runtimes.count))
                    .raftFont(.monoCaption)
                    .foregroundStyle(Color.raftTextTertiary)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 30)
            .accessibilityAddTraits(.isHeader)

            RaftGroupCard {
                VStack(spacing: 0) {
                    if !machine.isOnline {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: L10n.t("ios_computer_runtimes_last_known", "Last known status"))
                                .raftFont(.footnoteStrong)
                                .foregroundStyle(Color.raftTextSecondary)
                            Text(verbatim: L10n.t("ios_computer_runtimes_offline_note", "Sign-in and usage show when it’s back online."))
                                .raftFont(.footnote)
                                .foregroundStyle(Color.raftTextTertiary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 10)
                        .padding(.horizontal, 14)
                        RowDivider(inset: 14)
                    }

                    ForEach(Array(machine.runtimes.enumerated()), id: \.element) { index, runtimeId in
                        if index > 0 { RowDivider(inset: 14) }
                        runtimeRow(runtimeId: runtimeId)
                    }
                }
            }
        }
        .accessibilityIdentifier("computer-runtimes-section")
    }

    private func runtimeRow(runtimeId: String) -> some View {
        let displayName = ComputerRuntimeInfo.displayName(for: runtimeId)
        let version = machine.runtimeVersions[runtimeId]
        let authKey = ComputerRuntimeInfo.authRuntimeId(for: runtimeId) ?? runtimeId
        let authResp = store.runtimeAuth[machine.id]
        let authEntry = authResp?.statusByRuntime[authKey] ?? authResp?.statusByRuntime[runtimeId]
        let updateCheck = authResp?.runtimeUpdates[authKey] ?? authResp?.runtimeUpdates[runtimeId]
        let provider = ComputerRuntimeInfo.usageProvider(for: runtimeId)
        let usage = provider.flatMap { store.runtimeUsage[machine.id]?[$0] }
        let isUpgrading = store.runtimeUpgrading[machine.id]?.contains(runtimeId) == true
        let result = store.runtimeUpgradeResults[machine.id]?[runtimeId]

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: displayName)
                        .raftFont(.rowTitle)
                        .foregroundStyle(Color.raftTextPrimary)
                    if let versionLine = runtimeVersionLine(version: version, updateCheck: updateCheck, result: result) {
                        Text(verbatim: versionLine)
                            .raftFont(.monoCaption)
                            .foregroundStyle(updateCheck?.updateAvailable == true ? Color.raftWarning : Color.raftTextTertiary)
                    }
                }
                Spacer(minLength: 8)
                let canUpgradeRuntime = updateCheck?.updateAvailable == true
                    && (authResp?.runtimeUpgrade ?? true)
                    && (authResp?.upgradableRuntimes.isEmpty == true
                        || authResp?.upgradableRuntimes.contains(runtimeId) == true
                        || authResp?.upgradableRuntimes.contains(authKey) == true)
                if machine.isOnline && canControl && (canUpgradeRuntime || isUpgrading) {
                    runtimeUpdateButton(runtimeId: runtimeId, displayName: displayName, isUpgrading: isUpgrading)
                }
            }

            if machine.isOnline && canControl, let authEntry {
                runtimeAuthLine(authEntry)
            }

            if machine.isOnline && canControl, let accounts = usage?.snapshot?.accounts, !accounts.isEmpty {
                ForEach(Array(accounts.enumerated()), id: \.offset) { _, account in
                    ForEach(Array(account.windows.enumerated()), id: \.offset) { _, window in
                        runtimeUsageRow(window: window)
                    }
                }
            }

            if let result {
                runtimeResultLine(result: result, displayName: displayName)
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func runtimeVersionLine(version: String?, updateCheck: ComputerRuntimeUpdateCheck?, result: ComputerRuntimeUpgradeResult?) -> String? {
        if case .upgraded(_, let to) = result, let to, !to.isEmpty {
            return L10n.f("ios_computer_runtime_up_to_date", "%1$@ · Up to date", to)
        }
        if case .current(let v) = result, let v, !v.isEmpty {
            return L10n.f("ios_computer_runtime_up_to_date", "%1$@ · Up to date", v)
        }
        if let check = updateCheck, check.updateAvailable,
           let installed = check.installed ?? version, !installed.isEmpty,
           let latest = check.latest, !latest.isEmpty {
            return L10n.f("ios_computer_runtime_update_available", "%1$@ → %2$@ available", installed, latest)
        }
        if let check = updateCheck, check.kind == "ok", !check.updateAvailable,
           let installed = check.installed ?? version, !installed.isEmpty {
            return L10n.f("ios_computer_runtime_up_to_date", "%1$@ · Up to date", installed)
        }
        guard let version, !version.isEmpty else { return nil }
        return version
    }

    @ViewBuilder
    private func runtimeAuthLine(_ entry: ComputerRuntimeAuthEntry) -> some View {
        if entry.kind == "logged_in" {
            let suffix = [entry.account?.maskedLabel, entry.account?.planLabel]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Color.raftLime)
                    .overlay(RoundedRectangle(cornerRadius: 1.5, style: .continuous).strokeBorder(Color.raftInk, lineWidth: 1))
                    .frame(width: 7, height: 7)
                Text(verbatim: L10n.t("ios_computer_runtime_signed_in", "Signed in"))
                    .raftFont(.grotesk(RaftFont.medium, 13, relativeTo: .footnote))
                    .foregroundStyle(Color.raftTextPrimary)
                if !suffix.isEmpty {
                    Text(verbatim: suffix)
                        .raftFont(.monoCaption)
                        .foregroundStyle(Color.raftTextTertiary)
                        .lineLimit(1)
                }
            }
        } else {
            Button(action: openWeb) {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.raftWarning)
                    Text(verbatim: L10n.t("ios_computer_runtime_signed_out", "Signed out · sign in on the web"))
                        .raftFont(.footnote)
                        .foregroundStyle(Color.raftWarning)
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func runtimeUsageRow(window: ComputerRuntimeUsageWindow) -> some View {
        let pct = window.usedPercent ?? 0
        let fraction = Double(pct) / 100.0
        let isWarning = pct >= 85
        let label = ComputerFormat.windowLabel(window)
        let detail: String = {
            if pct >= 100, let reset = window.resetsAtDate {
                return L10n.f("ios_computer_usage_used_up", "Used up · back in %1$@", ComputerFormat.resetRemaining(until: reset, now: now))
            }
            if let reset = window.resetsAtDate {
                return L10n.f("ios_computer_usage_pct_resets", "%1$d%% · resets in %2$@", pct, ComputerFormat.resetRemaining(until: reset, now: now))
            }
            return "\(pct)%"
        }()

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                if !label.isEmpty {
                    Text(verbatim: label)
                        .raftFont(.grotesk(RaftFont.medium, 13, relativeTo: .footnote))
                        .foregroundStyle(Color.raftTextSecondary)
                }
                Spacer(minLength: 8)
                Text(verbatim: detail)
                    .raftFont(.monoCaption)
                    .foregroundStyle(isWarning ? Color.raftWarning : Color.raftTextTertiary)
            }
            ComputerProgressBar(fraction: fraction, warning: isWarning, dark: scheme == .dark, height: 4)
        }
        .padding(.top, 2)
    }

    private func runtimeUpdateButton(runtimeId: String, displayName: String, isUpgrading: Bool) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            Task {
                do {
                    _ = try await store.upgradeRuntime(machineId: machine.id, runtime: runtimeId)
                } catch {
                    let msg = ComputersStore.actionErrorToast(
                        error: error,
                        action: "update",
                        machineName: machine.visibleName,
                        ownerName: machine.owner?.visibleName
                    )
                    model.showToast(.failure(msg))
                }
            }
        } label: {
            HStack(spacing: 4) {
                if isUpgrading {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "arrow.up.circle")
                        .font(.system(size: 14, weight: .semibold))
                }
                Text(verbatim: isUpgrading
                    ? L10n.t("ios_computer_runtime_updating", "Updating…")
                    : L10n.t("ios_computer_action_update", "Update"))
                    .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
            }
            .foregroundStyle(Color.raftTextPrimary)
            .padding(.horizontal, 12)
            .frame(minHeight: 30)
            .background(Color.raftFill, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isUpgrading || store.isBusy(machine))
        .accessibilityIdentifier("computer-runtime-update-\(runtimeId)")
    }

    @ViewBuilder
    private func runtimeResultLine(result: ComputerRuntimeUpgradeResult, displayName: String) -> some View {
        switch result {
        case .upgraded(let from, let to):
            if let from, let to {
                Text(verbatim: L10n.f("ios_computer_runtime_updated_from_to", "Updated from %1$@ to %2$@", from, to))
                    .raftFont(.footnote)
                    .foregroundStyle(Color.raftTextSecondary)
            } else {
                Text(verbatim: L10n.t("ios_computer_runtime_updated", "Updated"))
                    .raftFont(.footnote)
                    .foregroundStyle(Color.raftTextSecondary)
            }
        case .current, .unchanged:
            Text(verbatim: L10n.t("ios_computer_version_up_to_date", "Up to date"))
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextTertiary)
        case .failed, .unsupported, .notInstalled, .error:
            Text(verbatim: L10n.f("ios_computer_runtime_update_failed", "Couldn’t update %1$@. Update it on the computer.", displayName))
                .raftFont(.footnote)
                .foregroundStyle(Color.raftWarning)
        }
    }
}

// MARK: Assigned Agents section (§22.3.6)

private struct ComputerAgentsSection: View {
    let machine: ComputerMachine
    let now: Date
    @Environment(Workspace.self) private var workspace
    @Environment(AppModel.self) private var model

    private var assignedAgents: [AgentListItem] {
        workspace.agents.groups
            .flatMap(\.items)
            .filter { $0.agent.machineId == machine.id }
    }

    var body: some View {
        let items = assignedAgents
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: L10n.t("ios_tab_agents", "Agents"))
                    .raftFont(.footnoteStrong)
                    .foregroundStyle(Color.raftTextSecondary)
                Text(verbatim: String(max(items.count, machine.agentCount)))
                    .raftFont(.monoCaption)
                    .foregroundStyle(Color.raftTextTertiary)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 30)
            .accessibilityAddTraits(.isHeader)

            RaftGroupCard {
                if items.isEmpty {
                    Text(verbatim: L10n.t("ios_computer_agents_empty", "No Agents on this computer yet"))
                        .raftFont(.callout)
                        .foregroundStyle(Color.raftTextSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 14)
                        .padding(.horizontal, 14)
                } else {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { RowDivider(inset: 66) }
                        Button {
                            model.push(.agent(item.agent.id))
                        } label: {
                            AgentRow(
                                item: item,
                                busyLine: workspace.agents.busyDetail(for: item.agent, at: now),
                                computer: nil
                            )
                        }
                        .buttonStyle(RowButtonStyle())
                        .accessibilityIdentifier("computer-agent-row-\(item.agent.name)")
                    }
                }
            }
        }
        .accessibilityIdentifier("computer-agents-section")
    }
}

// MARK: Manage on the web card (§22.3.7)

private struct ComputerManageWebCard: View {
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RaftGroupCard {
                Button(action: action) {
                    HStack(spacing: 12) {
                        Image(systemName: "globe")
                            .font(.system(size: 20, weight: .regular))
                            .foregroundStyle(Color.raftTextSecondary)
                        Text(verbatim: L10n.t("ios_agents_manage_web", "Manage on the web"))
                            .raftFont(.grotesk(RaftFont.medium, 16, relativeTo: .body))
                            .foregroundStyle(Color.raftTextPrimary)
                        Spacer(minLength: 8)
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.raftTextTertiary)
                    }
                    .padding(.vertical, 14)
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RowButtonStyle())
            }
            Text(verbatim: L10n.t("ios_computer_manage_web_detail", "Sign in to runtimes, rename or remove this computer, and more."))
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextSecondary)
                .padding(.horizontal, 30)
        }
        .accessibilityIdentifier("computer-manage-web")
    }
}
