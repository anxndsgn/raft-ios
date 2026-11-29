import SwiftUI

/// The members of one channel as a screen loads them (Channel info and the full list).
@MainActor
@Observable
final class ChannelMembersModel {
    enum Phase: Equatable {
        case idle
        case loading
        case loaded([ChannelMember])
        case failed
    }

    private(set) var phase: Phase = .idle
    private(set) var retrying = false
    /// The `membersRevision` last read (a change reads again).
    @ObservationIgnored private var revision: Int?

    var members: [ChannelMember] {
        if case .loaded(let list) = phase { return list }
        return []
    }

    func load(_ channelId: String, workspace: Workspace) async {
        if case .loaded = phase { return }
        revision = workspace.membersRevision[channelId]
        await read(channelId, workspace: workspace)
    }

    /// Reads again without the skeleton when the channel's members changed since the last read.
    func refreshIfChanged(_ channelId: String, workspace: Workspace) async {
        let current = workspace.membersRevision[channelId]
        guard current != revision else { return }
        revision = current
        guard case .loaded = phase, let list = try? await workspace.channelMembers(channelId) else { return }
        phase = .loaded(list)
    }

    func retry(_ channelId: String, workspace: Workspace) {
        guard !retrying else { return }
        retrying = true
        Task {
            await read(channelId, workspace: workspace)
            retrying = false
        }
    }

    /// Optimistic edits (remove, role change); `restore` puts the list back.
    func replace(_ list: [ChannelMember]) {
        phase = .loaded(list)
    }

    func remove(_ member: ChannelMember) {
        replace(members.filter { !($0.id == member.id && $0.kind == member.kind) })
    }

    func update(_ member: ChannelMember) {
        replace(members.map { $0.id == member.id && $0.kind == member.kind ? member : $0 })
    }

    private func read(_ channelId: String, workspace: Workspace) async {
        if !retrying { phase = .loading }
        do {
            phase = .loaded(try await workspace.channelMembers(channelId))
        } catch {
            phase = .failed
        }
    }
}

// MARK: 27 Channel info

struct ChannelInfoView: View {
    let channelId: String
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @State private var members = ChannelMembersModel()
    @State private var topicExpanded = false
    @State private var confirmingLeave = false
    @State private var leaving = false
    @State private var showsMembersSkeleton = false
    @State private var successTick = 0
    @State private var errorTick = 0
    /// Open tasks (Todo, In progress, In review) for the Tasks row (41b); nil until known.
    @State private var openTaskCount: Int?
    @State private var editing = false
    @State private var addingMembers = false
    private var channel: Channel? { workspace.channelList.channel(id: channelId) }
    private var name: String { channel?.name ?? "" }
    private var isPreview: Bool { workspace.channelList.isPreview(channelId) }
    private var permissions: ChannelPermissions { workspace.channelPermissions(channelId) }
    private var memberCount: Int? {
        if case .loaded(let list) = members.phase { return list.count }
        return workspace.channelList.memberCount(channelId)
    }

    private var topic: String? {
        guard let text = channel?.description?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return PlainText.preview(text)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                header
                settingsCard
                membersSection
                if let channel, channel.canLeave, !isPreview {
                    leaveCard.padding(.top, 20)
                }
                Color.clear.frame(height: 24)
            }
        }
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .raftNavigationTitle(L10n.t("ios_channel_info_title", "Channel info"), barButtons: true)
        .toolbar {
            // §19.5.1: only with `editChannelMetadata` (hidden otherwise, never greyed).
            if permissions.canEditMetadata, !isPreview {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("ios_chedit_edit", "Edit")) { editing = true }
                        .accessibilityIdentifier("channel-info-edit")
                }
            }
        }
        .sheet(isPresented: $editing) {
            EditChannelSheet(channelId: channelId, name: name, description: channel?.description) {
                Task { await workspace.refreshChannel(channelId) }
            }
        }
        .sheet(isPresented: $addingMembers) {
            AddMembersSheet(channelId: channelId, inChannel: members.members)
        }
        .confirmationDialog(
            L10n.f("ios_leave_confirm_title", "Leave %1$@?", "#\(name)"),
            isPresented: $confirmingLeave,
            titleVisibility: .visible
        ) {
            Button(L10n.t("channel_settings_leave", "Leave channel"), role: .destructive) { leave() }
            Button(L10n.t("common_cancel", "Cancel"), role: .cancel) {}
        } message: {
            Text(channel?.isPrivate == true
                ? L10n.t("ios_leave_confirm_private", "You’ll need an invite to rejoin this private channel.")
                : L10n.t("ios_leave_confirm_public", "You can rejoin from Browse channels anytime."))
        }
        .sensoryFeedback(.success, trigger: successTick)
        .sensoryFeedback(.error, trigger: errorTick)
        .task { await members.load(channelId, workspace: workspace) }
        .task { await workspace.refreshChannel(channelId) }
        .subscribesAgentActivity(workspace, members.members.filter { $0.kind == .agent }.map(\.id))
        .task(id: workspace.membersRevision[channelId]) { await members.refreshIfChanged(channelId, workspace: workspace) }
        .task { openTaskCount = await workspace.taskStore.openCount(channelId: channelId) }
        .task(id: members.phase == .loading) {
            showsMembersSkeleton = false
            guard members.phase == .loading else { return }
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { showsMembersSkeleton = true }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 0) {
            ChannelTile(isPrivate: channel?.isPrivate ?? false, large: true)
                .padding(.bottom, 14)
            Text("\(Text(verbatim: "# ").foregroundStyle(Color.raftTextTertiary))\(Text(verbatim: name).foregroundStyle(Color.raftTextPrimary))")
                .font(.custom(RaftFont.semibold, size: 22, relativeTo: .title2))
                .lineSpacing(28 - 22 * 1.276)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            if let topic {
                Text(verbatim: topic)
                    .raftFont(.preview)
                    .foregroundStyle(Color.raftTextSecondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(topicExpanded ? nil : 3)
                    .padding(.top, 6)
                    .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { topicExpanded.toggle() } }
            }
            if let created = createdLine {
                Text(verbatim: created)
                    .raftFont(.caption)
                    .foregroundStyle(Color.raftTextTertiary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 10)
        .padding(.horizontal, 32)
        .padding(.bottom, 20)
    }

    /// "Created by XIN · Mar 4" (", 2025" in another year): only when the row names a creator.
    private var createdLine: String? {
        guard let channel, let creator = channel.createdByName, !creator.isEmpty,
              let date = RaftDate.parse(channel.createdAt) else { return nil }
        return L10n.f("ios_channel_info_created", "Created by %1$@ · %2$@", creator, Self.createdDate(date))
    }

    static func createdDate(_ date: Date, now: Date = Date()) -> String {
        let sameYear = Calendar.current.isDate(date, equalTo: now, toGranularity: .year)
        return sameYear
            ? date.formatted(.dateTime.month(.abbreviated).day())
            : date.formatted(.dateTime.month(.abbreviated).day().year())
    }

    // MARK: Settings

    private var settingsCard: some View {
        RaftGroupCard {
            if !isPreview {
                HStack(spacing: 12) {
                    Image(systemName: "bell.slash")
                        .font(.system(size: 17, weight: .regular))
                        .foregroundStyle(Color.raftTextSecondary)
                        .frame(width: 24)
                        .accessibilityHidden(true)
                    Toggle(isOn: muteBinding) {
                        Text(L10n.t("ios_channel_info_mute", "Mute channel"))
                            .raftFont(.rowTitleMedium)
                            .foregroundStyle(Color.raftTextPrimary)
                    }
                    .tint(.raftYellow)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 50)
                .accessibilityIdentifier("channel-info-mute")
                RowDivider(inset: 50)
            }
            NavigationLink(value: AppRoute.channelTasks(channelId)) {
                SettingsRowLabel(systemImage: "checkmark.square", title: L10n.t("ios_channel_info_tasks", "Tasks"), value: openTaskCount.map(String.init), valueMono: true)
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityIdentifier("channel-info-tasks")
            RowDivider(inset: 50)
            NavigationLink(value: AppRoute.channelMembers(channelId)) {
                SettingsRowLabel(systemImage: "person.2", title: L10n.t("channel_settings_members", "Members"), value: memberCount.map(String.init), valueMono: true)
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityIdentifier("channel-info-members")
        }
    }

    private var muteBinding: Binding<Bool> {
        Binding {
            channel?.activityMuted ?? false
        } set: { muted in
            Task {
                do {
                    try await workspace.setChannelMuted(channelId, muted: muted)
                } catch {
                    model.showToast(ErrorText.describe(error))
                }
            }
        }
    }

    // MARK: Members

    @ViewBuilder private var membersSection: some View {
        SectionHeader(title: L10n.t("channel_settings_members", "Members"), count: memberCount, top: 18)
        switch members.phase {
        case .idle, .loading:
            if showsMembersSkeleton { MembersSkeleton() }
        case .failed:
            RaftGroupCard {
                InlineRetryRow(title: L10n.t("ios_channel_info_members_failed", "Couldn’t load members."), retrying: members.retrying) {
                    members.retry(channelId, workspace: workspace)
                }
            }
        case .loaded(let list):
            let shown = ChannelMemberGroups.sorted(list, currentUserId: workspace.currentUserId)
            if !list.isEmpty || permissions.canAddMembers {
                RaftGroupCard {
                    if permissions.canAddMembers {
                        AddMembersRow { addingMembers = true }
                        if !list.isEmpty { RowDivider(inset: 58) }
                    }
                    ForEach(Array(shown.prefix(5).enumerated()), id: \.element.id) { index, member in
                        if index > 0 { RowDivider(inset: 58) }
                        NavigationLink(value: member.route) {
                            ChannelMemberRow(member: member, persona: persona(member), isSelf: member.isSelf(workspace.currentUserId))
                        }
                        .buttonStyle(RowButtonStyle())
                        .accessibilityIdentifier("channel-info-member-\(member.id)")
                    }
                    // Past five rows, or whenever the members page has actions for this person
                    // (remove, channel admin: §19.6.3), so a small channel's are reachable too.
                    if list.count > 5 || permissions.canRemoveMembers || permissions.canChangeRoles {
                        RowDivider(inset: 14)
                        NavigationLink(value: AppRoute.channelMembers(channelId)) {
                            HStack {
                                Text(L10n.f("ios_channel_info_see_all", "See all %1$d", list.count))
                                    .font(.custom(RaftFont.semibold, size: 15, relativeTo: .subheadline))
                                    .underline(true, color: Color.raftTextPrimary)
                                    .foregroundStyle(Color.raftTextPrimary)
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Color.raftTextDisabled)
                                    .accessibilityHidden(true)
                            }
                            .padding(.horizontal, 14)
                            .frame(minHeight: 48)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(RowButtonStyle())
                        .accessibilityIdentifier("channel-info-see-all")
                    }
                }
            }
        }
    }

    private func persona(_ member: ChannelMember) -> Persona {
        workspace.directory.persona(type: member.kind == .agent ? "agent" : "user", id: member.id, name: member.visibleName, avatarURL: member.avatarUrl)
    }

    // MARK: Leave

    private var leaveCard: some View {
        RaftGroupCard {
            Button {
                confirmingLeave = true
            } label: {
                ZStack {
                    if leaving {
                        ProgressView().controlSize(.small).frame(width: 16, height: 16)
                    } else {
                        Text(L10n.t("channel_settings_leave", "Leave channel"))
                            .font(.custom(RaftFont.semibold, size: 16, relativeTo: .body))
                            .foregroundStyle(Color.raftDanger)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 50)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle())
            .disabled(leaving)
            .accessibilityLabel(Text(L10n.t("channel_settings_leave", "Leave channel")))
            .accessibilityIdentifier("channel-info-leave")
        }
    }

    private func leave() {
        guard !leaving else { return }
        leaving = true
        Task {
            do {
                try await workspace.leaveChannel(channelId)
                leaving = false
                successTick += 1
                model.popToRoot()
            } catch {
                leaving = false
                errorTick += 1
                model.showToast(L10n.t("ios_leave_failed", "Couldn’t leave. Try again."))
            }
        }
    }
}

/// Five member rows while the list loads.
struct MembersSkeleton: View {
    var body: some View {
        RaftGroupCard {
            ForEach(Array([90, 70, 110, 84, 60].enumerated()), id: \.offset) { index, width in
                if index > 0 { RowDivider(inset: 58) }
                HStack(spacing: 12) {
                    SkeletonBlock(width: 32, height: 32)
                    SkeletonBlock(width: CGFloat(width), height: 14)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .frame(height: 48)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(L10n.t("ios_loading", "Loading")))
        .accessibilityAddTraits(.updatesFrequently)
    }
}
