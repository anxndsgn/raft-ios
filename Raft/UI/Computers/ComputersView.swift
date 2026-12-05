import SwiftUI

// MARK: 111 Computers (§22.2)

/// The server's computers in three fixed groups (Needs attention, Online, Offline), with
/// collapsible Offline group, pull-to-refresh, context actions, and web management footer.
struct ComputersView: View {
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @State private var showsSkeleton = false
    @State private var request: ComputerControlRequest?
    @State private var webURL: URL?

    private var store: ComputersStore { workspace.computers }
    private var showsOfflineBanner: Bool { workspace.isOffline && store.phase == .loaded }
    private var showsRefreshErrorBanner: Bool { !workspace.isOffline && store.refreshFailed && store.phase == .loaded }

    var body: some View {
        ScrollView {
            content
        }
        .scrollContentBackground(.hidden)
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .raftNavigationTitle(L10n.t("ios_tab_computers", "Computers"))
        .safeAreaInset(edge: .top, spacing: 0) {
            if showsOfflineBanner {
                StatusBanner(updatedAt: store.lastLoadedAt ?? workspace.lastConnectedAt)
                    .padding(.vertical, 4)
                    .transition(.move(edge: .top).combined(with: .opacity))
            } else if showsRefreshErrorBanner {
                ComputerRefreshErrorBanner {
                    Task { await store.load() }
                }
                .padding(.vertical, 4)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.25), value: showsOfflineBanner)
        .animation(.easeOut(duration: 0.25), value: showsRefreshErrorBanner)
        .refreshable { await detachedRefresh { await store.load() } }
        .task { await store.refreshIfStale() }
        .task(id: store.phase == .loading) {
            showsSkeleton = false
            guard store.phase == .loading || store.phase == .idle else { return }
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { showsSkeleton = true }
        }
        .onChange(of: store.lastFeedback?.id) { _, _ in
            if let event = store.lastFeedback {
                ComputerActionRunner.handleFeedback(event, model: model)
            }
        }
        .computerControlConfirmations($request)
        .safariSheet($webURL)
        .accessibilityIdentifier("computers-page")
    }

    @ViewBuilder private var content: some View {
        switch store.phase {
        case .idle, .loading:
            if showsSkeleton {
                ComputersSkeleton().padding(.top, 18)
            }
        case .failed:
            LoadErrorView(title: L10n.t("ios_computers_load_failed", "Couldn’t load computers")) {
                Task { await store.load() }
            }
        case .loaded:
            if store.isEmpty {
                EmptyStateView(
                    title: L10n.t("ios_computers_empty_title", "No computers yet"),
                    detail: L10n.t("ios_computers_empty_detail", "Agents run on computers that people in this server connect. Add one on the web or in Raft Desktop.")
                ) {
                    IllustrationSticker(systemImage: "desktopcomputer", color: .raftCyanSoft)
                } actions: {
                    SecondaryButton(title: L10n.t("ios_computers_add_web", "Add on the web"), systemImage: "arrow.up.right", compact: true) {
                        webURL = model.computerWebURL(nil)
                    }
                    .accessibilityIdentifier("computers-add-web")
                }
            } else {
                list
            }
        }
    }

    private var list: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            LazyVStack(spacing: 0) {
                ForEach(Array(store.groups.enumerated()), id: \.element.id) { index, group in
                    ComputerGroupSection(
                        group: group,
                        accountId: workspace.accountId,
                        serverId: store.serverId,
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

    private var footer: some View {
        VStack(spacing: 6) {
            Text(verbatim: L10n.t("ios_computers_web_footer", "Add or remove computers on the web."))
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextTertiary)
                .multilineTextAlignment(.center)
            Button {
                webURL = model.computerWebURL(nil)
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
            .accessibilityIdentifier("computers-manage-web")
        }
        .padding(.horizontal, 32)
        .padding(.top, 30)
        .padding(.bottom, 130)
    }
}

// MARK: Group

private struct ComputerGroupSection: View {
    let group: ComputerGroup
    let accountId: String
    let serverId: String
    let now: Date
    let top: CGFloat
    @Binding var request: ComputerControlRequest?
    @AppStorage private var offlineCollapsed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(group: ComputerGroup, accountId: String, serverId: String, now: Date, top: CGFloat, request: Binding<ComputerControlRequest?>) {
        self.group = group
        self.accountId = accountId
        self.serverId = serverId
        self.now = now
        self.top = top
        self._request = request
        self._offlineCollapsed = AppStorage(wrappedValue: false, "computers.offlineCollapsed.\(accountId).\(serverId)")
    }

    private var isCollapsed: Bool {
        group.kind == .offline && offlineCollapsed
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if !isCollapsed {
                RaftGroupCard {
                    ForEach(Array(group.machines.enumerated()), id: \.element.id) { index, machine in
                        if index > 0 { RowDivider(inset: 66) }
                        ComputerRowButton(machine: machine, now: now, request: $request)
                    }
                }
                .transition(.opacity)
            }
        }
        .padding(.top, top)
    }

    @ViewBuilder private var header: some View {
        if group.kind == .offline {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    offlineCollapsed.toggle()
                }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: group.kind.title)
                        .raftFont(.footnoteStrong)
                        .foregroundStyle(Color.raftTextSecondary)
                    Text(verbatim: String(group.machines.count))
                        .raftFont(.monoCaption)
                        .foregroundStyle(Color.raftTextTertiary)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.raftTextTertiary)
                        .rotationEffect(.degrees(isCollapsed ? -90 : 0))
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isCollapsed)
                }
                .padding(.horizontal, 30)
                .padding(.bottom, 8)
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: offlineHeaderA11y))
            .accessibilityAddTraits([.isHeader, .isButton])
            .accessibilityIdentifier("computers-group-offline")
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: group.kind.title)
                    .raftFont(.footnoteStrong)
                    .foregroundStyle(Color.raftTextSecondary)
                Text(verbatim: String(group.machines.count))
                    .raftFont(.monoCaption)
                    .foregroundStyle(Color.raftTextTertiary)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 30)
            .padding(.bottom, 8)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: L10n.f("ios_computers_group_a11y", "%1$@, %2$d computers", group.kind.title, group.machines.count)))
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("computers-group-\(group.kind.rawValue)")
        }
    }

    private var offlineHeaderA11y: String {
        if isCollapsed {
            return L10n.f("ios_computers_group_offline_collapsed_a11y", "%1$@, %2$d computers, collapsed", group.kind.title, group.machines.count)
        }
        return L10n.f("ios_computers_group_offline_expanded_a11y", "%1$@, %2$d computers, expanded", group.kind.title, group.machines.count)
    }
}

// MARK: Row

private struct ComputerRowButton: View {
    let machine: ComputerMachine
    let now: Date
    @Binding var request: ComputerControlRequest?
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace

    private var store: ComputersStore { workspace.computers }

    var body: some View {
        let state = ComputerVisualState.resolve(machine: machine, store: store)
        let statusLine = resolvedStatusLine(state: state)
        let canAct = store.canAct(machine)
        let eligibility = store.updateEligibility(for: machine)

        Button {
            model.push(.computer(machine.id))
        } label: {
            ComputerRow(
                machine: machine,
                state: state,
                statusLine: statusLine,
                isAttentionLine: state == .attention,
                isMine: machine.controlledByCurrentUser || machine.owner?.id == store.currentUserId || machine.ownerUserId == store.currentUserId
            )
        }
        .buttonStyle(RowButtonStyle())
        .modifier(OptionalContextMenu(enabled: canAct) {
            menuItems(eligibility: eligibility)
        })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: accessibilityLabel(state: state, statusLine: statusLine)))
        .accessibilityHint(Text(verbatim: L10n.t("ios_computer_row_hint_a11y", "Opens computer details")))
        .accessibilityAddTraits(.isButton)
        .accessibilityActions {
            if canAct {
                a11yActions(eligibility: eligibility)
            }
        }
        .accessibilityIdentifier("computer-row-\(machine.id)")
    }

    private func resolvedStatusLine(state: ComputerVisualState) -> String? {
        switch state {
        case .updating:
            if let target = machine.upgradeRequest?.targetVersion, !target.isEmpty {
                return L10n.f("ios_computer_updating_to", "Updating to v%1$@…", ComputerFormat.bareVersion(target))
            }
            return L10n.t("ios_computer_status_updating", "Updating…")
        case .restarting:
            return L10n.t("ios_computer_status_restarting", "Restarting…")
        case .attention:
            return store.attentionSummary(for: machine, at: now)?.formattedLine
        case .offline:
            if let date = machine.lastHeartbeatDate {
                return ComputerFormat.lastSeen(date, now: now)
            }
            return L10n.t("member_label_offline", "Offline")
        case .online:
            return nil
        }
    }

    private func accessibilityLabel(state: ComputerVisualState, statusLine: String?) -> String {
        var parts = [machine.visibleName, state.label]
        if let statusLine, statusLine != state.label {
            parts.append(statusLine)
        }
        parts.append(ComputerFormat.agentCount(machine.agentCount))
        if let os = machine.osDisplayName {
            parts.append(os)
        }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder private func menuItems(eligibility: ComputerUpdateEligibility) -> some View {
        let busy = store.isBusy(machine)
        Button {
            request = ComputerControlRequest(
                action: .restart,
                machineId: machine.id,
                name: machine.visibleName,
                agentCount: machine.agentCount,
                ownerName: machine.owner?.visibleName
            )
        } label: {
            Label(L10n.t("ios_computer_action_restart", "Restart"), systemImage: "arrow.clockwise")
        }
        .disabled(busy)

        if case .oneClick(let targetVersion) = eligibility {
            Button {
                request = ComputerControlRequest(
                    action: .update(targetVersion: targetVersion),
                    machineId: machine.id,
                    name: machine.visibleName,
                    agentCount: machine.agentCount,
                    ownerName: machine.owner?.visibleName
                )
            } label: {
                Label(L10n.t("ios_computer_action_update", "Update"), systemImage: "arrow.down.circle")
            }
            .disabled(busy)
        }
    }

    @ViewBuilder private func a11yActions(eligibility: ComputerUpdateEligibility) -> some View {
        if !store.isBusy(machine) {
            Button(L10n.t("ios_computer_action_restart", "Restart")) {
                request = ComputerControlRequest(
                    action: .restart,
                    machineId: machine.id,
                    name: machine.visibleName,
                    agentCount: machine.agentCount,
                    ownerName: machine.owner?.visibleName
                )
            }
            if case .oneClick(let targetVersion) = eligibility {
                Button(L10n.t("ios_computer_action_update", "Update")) {
                    request = ComputerControlRequest(
                        action: .update(targetVersion: targetVersion),
                        machineId: machine.id,
                        name: machine.visibleName,
                        agentCount: machine.agentCount,
                        ownerName: machine.owner?.visibleName
                    )
                }
            }
        }
    }
}

private struct OptionalContextMenu<MenuContent: View>: ViewModifier {
    let enabled: Bool
    @ViewBuilder let menuContent: () -> MenuContent

    func body(content: Content) -> some View {
        if enabled {
            content.raftRowContextMenu { menuContent() }
        } else {
            content
        }
    }
}

struct ComputerRow: View {
    let machine: ComputerMachine
    let state: ComputerVisualState
    let statusLine: String?
    let isAttentionLine: Bool
    var isMine = false

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ComputerTile(symbol: machine.deviceSymbol, state: state)
                .opacity(state == .offline ? 0.72 : 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: machine.visibleName)
                        .font(.custom(RaftFont.monoBold, size: 15, relativeTo: .body))
                        .foregroundStyle(state == .offline ? Color.raftTextSecondary : Color.raftTextPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if isMine {
                        YouTag()
                    }
                }
                if let statusLine {
                    Text(verbatim: statusLine)
                        .raftFont(.grotesk(RaftFont.medium, 13, relativeTo: .footnote))
                        .foregroundStyle(isAttentionLine ? Color.raftWarning : Color.raftTextSecondary)
                        .lineLimit(1)
                }
                metadataLine
                    .padding(.top, 1)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.raftTextTertiary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var metadataLine: some View {
        let parts: [String] = [
            ComputerFormat.agentCount(machine.agentCount),
            machine.osDisplayName
        ].compactMap { $0 }
        return Text(verbatim: parts.joined(separator: " · "))
            .raftFont(.monoCaption)
            .foregroundStyle(Color.raftTextTertiary)
            .lineLimit(1)
    }
}

// MARK: Skeleton (112b)

private struct ComputersSkeleton: View {
    var body: some View {
        VStack(spacing: 24) {
            group(header: 110, names: [100, 86], threeLines: true)
            group(header: 64, names: [94, 74], threeLines: false)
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
                    HStack(alignment: .center, spacing: 12) {
                        SkeletonBlock(width: 40, height: 40)
                        VStack(alignment: .leading, spacing: 8) {
                            SkeletonBlock(width: width, height: 14)
                            SkeletonBlock(width: 148, height: 10)
                            if threeLines { SkeletonBlock(width: 112, height: 10) }
                        }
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
