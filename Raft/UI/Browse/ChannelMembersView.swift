import SwiftUI

// §19.6: the channel's member list with management (add, remove, channel admin), and the rows
// Channel info shares with it.

extension ChannelMember {
    /// People open their profile (§19.2), agents their agent page (§16).
    var route: AppRoute { kind == .agent ? .agent(id) : .memberProfile(id, name: visibleName) }

    func isSelf(_ currentUserId: String) -> Bool { kind == .human && id == currentUserId }
}

/// A member of a channel (52 high, 48 in Channel info): avatar, name (+ You), role tag, chevron.
struct ChannelMemberRow: View {
    let member: ChannelMember
    let persona: Persona
    var isSelf = false
    var height: CGFloat = 48

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(persona: persona, size: .row, showsPresence: member.kind == .agent, ringColor: .raftCard)
            if typeSize.isAccessibilitySize {
                // AX sizes: the tag goes under the name (§19.6.8).
                VStack(alignment: .leading, spacing: 4) {
                    nameLine
                    if let badge = member.badge { MemberRoleTag(badge: badge) }
                }
                Spacer(minLength: 8)
            } else {
                nameLine
                Spacer(minLength: 8)
                if let badge = member.badge { MemberRoleTag(badge: badge) }
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.raftTextTertiary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: height)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: accessibilityLabel))
        .accessibilityAddTraits(.isButton)
    }

    private var nameLine: some View {
        HStack(spacing: 8) {
            Text(verbatim: persona.name)
                .raftFont(.rowTitleMedium)
                .foregroundStyle(Color.raftTextPrimary)
                .lineLimit(1)
            if isSelf { YouTag() }
        }
    }

    /// "Leo Park, Channel admin".
    private var accessibilityLabel: String {
        var parts = [persona.name]
        if isSelf { parts.append(L10n.t("ios_activity_you", "You")) }
        if let badge = member.badge { parts.append(badge.title) }
        return parts.joined(separator: ", ")
    }
}

/// The yellow "You" tag after your own name.
struct YouTag: View {
    var body: some View {
        Text(verbatim: L10n.t("ios_activity_you", "You"))
            .raftFont(.monoYou)
            .foregroundStyle(Color.raftInk)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Color.raftYellow, in: .rect(cornerRadius: 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.raftInk, lineWidth: 1))
            .fixedSize()
            .accessibilityHidden(true)
    }
}

/// The role tag of a member row (`rtag`, §19.6.2): Mono 11, r4, 5 a side.
struct MemberRoleTag: View {
    let badge: ChannelMemberBadge
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        Text(verbatim: badge.title)
            .raftFont(.monoSmall)
            .foregroundStyle(foreground)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(fill, in: shape)
            .overlay {
                if badge == .guest || badge == .agent {
                    shape.strokeBorder(badge == .agent ? Color.raftTextTertiary : Color.raftHairline, lineWidth: 1)
                }
            }
            .fixedSize()
    }

    private var dark: Bool { scheme == .dark }

    private var fill: Color {
        switch badge {
        case .owner: dark ? Color.raftYellow.opacity(0.18) : Color(hex: 0xFFF0BD)
        case .admin: dark ? Color(hex: 0xBAB0E8).opacity(0.20) : Color(hex: 0xEFECF9)
        case .channelAdmin: dark ? Color.raftCyan.opacity(0.18) : Color.raftCyanSoft
        case .guest, .agent: .clear
        }
    }

    private var foreground: Color {
        switch badge {
        case .owner: dark ? Color.raftYellow : Color.raftInk
        case .admin: dark ? Color(hex: 0xCFC6F5) : Color.raftInk
        case .channelAdmin: dark ? Color(hex: 0x7FDDF7) : Color.raftInk
        case .guest, .agent: Color.raftTextSecondary
        }
    }
}

/// "Add members": a 32 dashed tile with `person.badge.plus` + the title (§19.6.2).
struct AddMembersRow: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.raftTextTertiary, style: StrokeStyle(lineWidth: RaftLine.ink, dash: [3, 3]))
                    .frame(width: 32, height: 32)
                    .overlay {
                        Image(systemName: "person.badge.plus")
                            .font(.system(size: 15, weight: .regular))
                            .foregroundStyle(Color.raftTextPrimary)
                    }
                    .accessibilityHidden(true)
                Text(verbatim: L10n.t("ios_chmem_add_title", "Add members"))
                    .raftFont(.rowTitle)
                    .foregroundStyle(Color.raftTextPrimary)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityIdentifier("channel-add-members")
    }
}

// MARK: Members page (85)

struct ChannelMembersView: View {
    let channelId: String
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @State private var members = ChannelMembersModel()
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var showsSkeleton = false
    @State private var adding = false
    @State private var removing: ChannelMember?
    @State private var protectedAlert: ChannelMember?
    @State private var successTick = 0
    @State private var errorTick = 0

    private var channel: Channel? { workspace.channelList.channel(id: channelId) }
    private var channelName: String { channel?.name ?? "" }
    private var permissions: ChannelPermissions { workspace.channelPermissions(channelId) }
    private var me: String { workspace.currentUserId }

    private var subtitle: String? {
        guard let channel else { return nil }
        if case .loaded(let list) = members.phase { return "#\(channel.name) · \(list.count)" }
        return "#\(channel.name)"
    }

    var body: some View {
        content
            .scrollDismissesKeyboard(.immediately)
            .background(Color.raftCanvasWarm.ignoresSafeArea())
            .safeAreaBar(edge: .top, spacing: 0) {
                SearchHeader(
                    text: $query,
                    prompt: L10n.t("ios_members_search", "Search members"),
                    focus: $searchFocused,
                    submit: {},
                    close: {
                        query = ""
                        searchFocused = false
                    },
                    closeWhileFocused: true,
                    solid: true
                )
            }
            // After the search bar: with the vertical bar the title block goes above it.
            .raftNavigationTitle(L10n.t("channel_settings_members", "Members"), subtitle: subtitle)
            .sheet(isPresented: $adding) {
                AddMembersSheet(channelId: channelId, inChannel: members.members)
            }
            .confirmationDialog(
                removing.map { L10n.f("ios_chmem_remove_title", "Remove %1$@ from #%2$@?", persona($0).name, channelName) } ?? "",
                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                titleVisibility: .visible,
                presenting: removing
            ) { member in
                Button(L10n.t("ios_chmem_remove_confirm", "Remove"), role: .destructive) { remove(member) }
                Button(L10n.t("common_cancel", "Cancel"), role: .cancel) {}
            } message: { _ in
                Text(verbatim: channel?.isPrivate == true
                    ? L10n.t("ios_chmem_remove_private", "They’ll need to be added again to rejoin.")
                    : L10n.t("ios_chmem_remove_public", "They can rejoin from Browse channels anytime."))
            }
            .alert(
                Text(verbatim: L10n.t("ios_chmem_protected_title", "Can’t change a server admin’s role")),
                isPresented: Binding(get: { protectedAlert != nil }, set: { if !$0 { protectedAlert = nil } }),
                presenting: protectedAlert
            ) { _ in
                Button(L10n.t("common_ok", "OK"), role: .cancel) {}
            } message: { member in
                Text(verbatim: L10n.f("ios_chmem_protected_message", "%1$@ is a server owner or admin. Change their server role in server settings first.", persona(member).name))
            }
            .sensoryFeedback(.success, trigger: successTick)
            .sensoryFeedback(.error, trigger: errorTick)
            .task { await members.load(channelId, workspace: workspace) }
            .task { await workspace.refreshChannel(channelId) }
            .subscribesAgentActivity(workspace, members.members.filter { $0.kind == .agent }.map(\.id))
            .task(id: workspace.membersRevision[channelId]) { await members.refreshIfChanged(channelId, workspace: workspace) }
            .task(id: members.phase == .loading) {
                showsSkeleton = false
                guard members.phase == .loading else { return }
                try? await Task.sleep(for: .milliseconds(300))
                if !Task.isCancelled { showsSkeleton = true }
            }
    }

    @ViewBuilder private var content: some View {
        switch members.phase {
        case .idle, .loading:
            ScrollView {
                if showsSkeleton { MembersSkeleton().padding(.top, 16) }
            }
        case .failed:
            ScrollView {
                RaftGroupCard {
                    InlineRetryRow(title: L10n.t("ios_channel_info_members_failed", "Couldn’t load members."), retrying: members.retrying) {
                        members.retry(channelId, workspace: workspace)
                    }
                }
                .padding(.top, 16)
            }
        case .loaded(let list):
            let groups = ChannelMemberGroups.make(list, currentUserId: me, query: query)
            List {
                if permissions.canAddMembers, query.isEmpty {
                    Section {
                        AddMembersRow { adding = true }
                            .memberListRow(RaftCardRowEdges(top: true, bottom: true))
                    }
                }
                if groups.isEmpty, !query.isEmpty {
                    Section {
                        Text(verbatim: L10n.f("ios_chmem_no_match", "No members match “%1$@”", query.trimmingCharacters(in: .whitespacesAndNewlines)))
                            .raftFont(.callout)
                            .foregroundStyle(Color.raftTextSecondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 40)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                }
                if !groups.people.isEmpty {
                    Section {
                        ForEach(Array(groups.people.enumerated()), id: \.element.id) { index, member in
                            row(member).memberListRow(RaftCardRowEdges(top: index == 0, bottom: index == groups.people.count - 1))
                        }
                    } header: {
                        groupHeader(L10n.t("ios_chmem_people", "People"), count: groups.people.count)
                    }
                }
                if !groups.agents.isEmpty {
                    Section {
                        ForEach(Array(groups.agents.enumerated()), id: \.element.id) { index, member in
                            row(member).memberListRow(RaftCardRowEdges(top: index == 0, bottom: index == groups.agents.count - 1))
                        }
                    } header: {
                        groupHeader(L10n.t("ios_chmem_agents", "Agents"), count: groups.agents.count)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .listSectionSpacing(14)
            .contentMargins(.top, 12, for: .scrollContent)
            .animation(.smooth(duration: 0.25), value: list)
        }
    }

    private func groupHeader(_ title: String, count: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: title)
                .raftFont(.footnoteStrong)
                .foregroundStyle(Color.raftTextTertiary)
            Text(verbatim: String(count))
                .raftFont(.monoCaption)
                .foregroundStyle(Color.raftTextTertiary)
                .contentTransition(.numericText())
        }
        .textCase(nil)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func row(_ member: ChannelMember) -> some View {
        let canRemove = permissions.canRemove(member, currentUserId: me)
        let canToggle = permissions.canToggleAdmin(member, currentUserId: me)
        let name = persona(member).name
        return Button {
            model.push(member.route)
        } label: {
            ChannelMemberRow(member: member, persona: persona(member), isSelf: member.isSelf(me), height: 52)
        }
        .buttonStyle(RowButtonStyle())
        .raftRowContextMenu {
            Section {
                Button { model.push(member.route) } label: {
                    Label(L10n.t("ios_chmem_view_profile", "View profile"), systemImage: "person.crop.circle")
                }
                if !member.isSelf(me) {
                    Button { message(member) } label: {
                        Label(L10n.t("ios_mprof_message", "Message"), systemImage: "bubble.left")
                    }
                }
            }
            if canToggle {
                Section {
                    if member.isChannelAdmin {
                        Button { setAdmin(member, false) } label: {
                            Label(L10n.t("ios_chmem_remove_admin", "Remove channel admin"), systemImage: "shield.slash")
                        }
                    } else {
                        Button { setAdmin(member, true) } label: {
                            Label(L10n.t("ios_chmem_make_admin", "Make channel admin"), systemImage: "checkmark.shield")
                        }
                    }
                }
            }
            if canRemove {
                Section {
                    Button(role: .destructive) { removing = member } label: {
                        Label(L10n.t("ios_chmem_remove_from_channel", "Remove from channel"), systemImage: "person.badge.minus")
                    }
                }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if canRemove {
                Button { removing = member } label: {
                    Label(L10n.t("ios_chmem_remove_short", "Remove"), systemImage: "person.badge.minus")
                }
                .tint(Color(hex: 0xC23A2B))
            }
        }
        .accessibilityAction(named: Text(verbatim: L10n.t("ios_chmem_view_profile", "View profile"))) { model.push(member.route) }
        .accessibilityActions {
            if !member.isSelf(me) {
                Button(L10n.t("ios_mprof_message", "Message")) { message(member) }
            }
            if canToggle {
                if member.isChannelAdmin {
                    Button(L10n.f("ios_chmem_remove_admin_a11y", "Remove %1$@ as channel admin", name)) { setAdmin(member, false) }
                } else {
                    Button(L10n.f("ios_chmem_make_admin_a11y", "Make %1$@ a channel admin", name)) { setAdmin(member, true) }
                }
            }
            if canRemove {
                Button(L10n.f("ios_chmem_remove_a11y", "Remove %1$@", name)) { removing = member }
            }
        }
        .accessibilityIdentifier("channel-member-\(member.id)")
    }

    private func persona(_ member: ChannelMember) -> Persona {
        workspace.directory.persona(type: member.kind == .agent ? "agent" : "user", id: member.id, name: member.visibleName, avatarURL: member.avatarUrl)
    }

    // MARK: Actions

    private func message(_ member: ChannelMember) {
        if member.kind == .agent {
            AgentControlRunner.message(agentId: member.id, workspace: workspace, model: model)
        } else {
            MemberActions.message(userId: member.id, workspace: workspace, model: model)
        }
    }

    private func remove(_ member: ChannelMember) {
        let before = members.members
        let name = persona(member).name
        withAnimation(.smooth(duration: 0.25)) { members.remove(member) }
        Task {
            do {
                try await workspace.removeChannelMember(channelId, member: member)
                successTick += 1
            } catch {
                withAnimation(.smooth(duration: 0.25)) { members.replace(before) }
                errorTick += 1
                model.showToast(.failure(L10n.f("ios_chmem_remove_failed", "Couldn’t remove %1$@. Try again.", name)))
            }
        }
    }

    private func setAdmin(_ member: ChannelMember, _ admin: Bool) {
        let name = persona(member).name
        withAnimation(.easeInOut(duration: 0.2)) { members.update(member.withChannelRole(admin: admin)) }
        Task {
            do {
                try await workspace.setChannelAdmin(channelId, member: member, admin: admin)
                successTick += 1
                model.showToast(.success(admin
                    ? L10n.f("ios_chmem_now_admin", "%1$@ is now a channel admin", name)
                    : L10n.f("ios_chmem_no_longer_admin", "%1$@ is no longer a channel admin", name)))
            } catch {
                withAnimation(.easeInOut(duration: 0.2)) { members.update(member) }
                errorTick += 1
                switch ChannelRoleFailure.from(error) {
                case .protectedServerRole:
                    protectedAlert = member
                case .noPermission:
                    model.showToast(.failure(L10n.t("ios_chmem_role_forbidden", "You no longer have permission to change roles.")))
                    await workspace.refreshChannel(channelId)
                case .other:
                    model.showToast(.failure(L10n.t("ios_chmem_role_failed", "Couldn’t update this member’s channel role. Try again.")))
                }
            }
        }
    }
}

private extension View {
    /// A row of the members list: card background, no insets, the separator from x=58.
    /// `edges`: the row's place in its section, for the card corners its background, pressed
    /// fill and long-press lift share (16, as Home).
    func memberListRow(_ edges: RaftCardRowEdges) -> some View {
        listRowInsets(EdgeInsets())
            .listRowBackground(edges.shape.fill(Color.raftCard))
            .environment(\.raftCardRowEdges, edges)
            .listRowSeparatorTint(Color.raftDivider)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 58 }
    }
}
