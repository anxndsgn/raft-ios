import SwiftUI
import UIKit

// MARK: 81 Member profile (§19.2)

/// The server role on a profile (`rchip`): only the server role (channel roles are on the
/// members page, §19.6).
enum MemberServerRole: String, Equatable, Sendable {
    case owner, admin, member, guest

    init?(_ raw: String?) {
        guard let raw, let role = MemberServerRole(rawValue: raw.lowercased()) else { return nil }
        self = role
    }

    var title: String {
        switch self {
        case .owner: L10n.t("ios_role_owner", "Owner")
        case .admin: L10n.t("ios_role_admin", "Admin")
        case .member: L10n.t("ios_role_member", "Member")
        case .guest: L10n.t("ios_role_guest", "Guest")
        }
    }
}

extension ServerMember {
    /// Still on the server (`membershipStatus` active, or not said).
    var isActiveMember: Bool { (membershipStatus ?? "active") == "active" }

    var visibleName: String {
        if let displayName, !displayName.isEmpty { return displayName }
        return name
    }
}

/// One person's profile: `GET servers/{id}/members/{userId}/profile`, seeded by the member list.
@MainActor
@Observable
final class MemberProfileModel {
    enum Phase: Equatable { case loading, loaded, gone, failed }

    private(set) var phase: Phase = .loading
    private(set) var profile: ServerMember?
    private(set) var retrying = false

    func load(userId: String, workspace: Workspace) async {
        do {
            let found = try await workspace.api.memberProfile(serverId: workspace.serverId, userId: userId)
            profile = found
            // 404 (nobody the viewer may see) and a departed member both read as gone.
            phase = found?.isActiveMember == true ? .loaded : .gone
        } catch {
            // A failed refresh keeps what is shown.
            if profile == nil { phase = .failed }
        }
    }

    func retry(userId: String, workspace: Workspace) {
        guard !retrying else { return }
        retrying = true
        Task {
            await load(userId: userId, workspace: workspace)
            retrying = false
        }
    }

    /// The agents this person created: the profile's list (server-filtered), each as the
    /// directory knows it (live activity); without one, the directory's own (`creatorType` user).
    static func createdAgents(profile: ServerMember?, userId: String, directory: [String: AgentProfile]) -> [AgentProfile] {
        if let listed = profile?.createdAgents {
            return listed.map { directory[$0.id] ?? $0 }.filter { !$0.isDeleted }
        }
        return directory.values
            .filter { $0.creatorType == "user" && $0.creatorId == userId && !$0.isDeleted }
            .sorted { $0.visibleName.localizedStandardCompare($1.visibleName) == .orderedAscending }
    }
}

/// Message on a person's profile and the members page (§19.2): opens or creates the DM.
@MainActor
enum MemberActions {
    /// Pushed from this person's DM: Message goes back to it rather than stacking another chat
    /// (the agent page's rule, §16.15).
    static func returnsToDirectMessage(path: [AppRoute], userId: String, peerOf: (String) -> String?) -> Bool {
        guard path.count >= 2, case .memberProfile(let id, _) = path[path.count - 1], id == userId,
              case .conversation(let ref) = path[path.count - 2], ref.kind == .directMessage else { return false }
        return peerOf(ref.channelId) == userId
    }

    static func message(userId: String, workspace: Workspace, model: AppModel) {
        let path = model.path(for: model.tab)
        if returnsToDirectMessage(path: path, userId: userId, peerOf: { channelId in
            workspace.channelList.directMessages.first { $0.id == channelId }.flatMap { $0.peerType == "agent" ? nil : $0.peerId }
        }) {
            model.pop()
            return
        }
        Task {
            do {
                let dm = try await workspace.openDirectMessage(with: DirectMessagePeer(type: "user", id: userId))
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

struct MemberProfileView: View {
    let userId: String
    var nameHint: String?

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @State private var profile = MemberProfileModel()
    @State private var showsSkeleton = false
    @State private var showsTitle = false

    private var listed: ServerMember? { workspace.directory.members[userId] }
    private var shown: ServerMember? { profile.profile ?? listed }
    private var isSelf: Bool { userId == workspace.currentUserId }
    private var isGone: Bool { profile.phase == .gone }

    private var name: String {
        if let shown, !shown.visibleName.isEmpty { return shown.visibleName }
        if let nameHint, !nameHint.isEmpty { return nameHint }
        return workspace.directory.persona(type: "user", id: userId, name: nil).name
    }

    private var persona: Persona {
        .human(
            id: userId,
            name: name,
            avatarURL: workspace.directory.avatarURL(forUser: userId, given: shown?.avatarUrl),
            relativeTo: workspace.api.client.transport.environment().apiBaseURL
        )
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                MemberProfileHero(
                    persona: persona,
                    handle: shown.flatMap { $0.name.isEmpty ? nil : "@\($0.name)" },
                    role: isGone ? nil : MemberServerRole(shown?.role),
                    bio: isGone ? nil : shown?.description,
                    isSelf: isSelf,
                    isGone: isGone
                )
                if !isSelf, !isGone {
                    PrimaryButton(title: L10n.t("ios_mprof_message", "Message"), systemImage: "bubble.left.fill") {
                        MemberActions.message(userId: userId, workspace: workspace, model: model)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 20)
                    .accessibilityIdentifier("member-profile-message")
                }
                details
            }
            .padding(.top, 8)
            .padding(.bottom, 40)
        }
        .scrollContentBackground(.hidden)
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top > 150
        } action: { _, past in
            showsTitle = past
        }
        .navigationTitle(Text(verbatim: name))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // No title (the avatar is the title) until the hero scrolls away.
            ToolbarItem(placement: .principal) {
                Text(verbatim: name)
                    .raftFont(.navTitle)
                    .foregroundStyle(Color.raftTextPrimary)
                    .lineLimit(1)
                    .opacity(showsTitle ? 1 : 0)
                    .animation(.easeOut(duration: 0.15), value: showsTitle)
                    .accessibilityHidden(!showsTitle)
            }
        }
        .refreshable { await detachedRefresh { await profile.load(userId: userId, workspace: workspace) } }
        .task { await profile.load(userId: userId, workspace: workspace) }
        .subscribesAgentActivity(
            workspace,
            shown.map { MemberProfileModel.createdAgents(profile: $0, userId: userId, directory: workspace.directory.agents).map(\.id) } ?? []
        )
        .task(id: profile.phase == .loading) {
            showsSkeleton = false
            guard profile.phase == .loading else { return }
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { showsSkeleton = true }
        }
        .accessibilityIdentifier("member-profile")
    }

    @ViewBuilder private var details: some View {
        switch profile.phase {
        case .loading:
            if showsSkeleton {
                RaftGroupCard {
                    skeletonRow(value: 150)
                    RowDivider(inset: 14)
                    skeletonRow(value: 96)
                }
                .padding(.top, 20)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: L10n.t("ios_loading", "Loading")))
            }
        case .failed:
            RaftGroupCard {
                InlineRetryRow(title: L10n.t("ios_mprof_load_failed", "Couldn’t load profile. Try again."), retrying: profile.retrying) {
                    profile.retry(userId: userId, workspace: workspace)
                }
            }
            .padding(.top, 20)
        case .gone:
            EmptyView()
        case .loaded:
            if let shown {
                MemberProfileInfoCard(member: shown)
                createdAgents(shown)
            }
        }
    }

    @ViewBuilder private func createdAgents(_ member: ServerMember) -> some View {
        let agents = MemberProfileModel.createdAgents(profile: member, userId: userId, directory: workspace.directory.agents)
        if !agents.isEmpty {
            SectionHeader(title: L10n.t("ios_mprof_created_agents", "Created Agents"), count: agents.count)
            RaftGroupCard {
                ForEach(Array(agents.enumerated()), id: \.element.id) { index, agent in
                    if index > 0 { RowDivider(inset: 58) }
                    CreatedAgentRow(agent: agent) { model.push(.agent(agent.id)) }
                }
            }
        }
    }

    private func skeletonRow(value: CGFloat) -> some View {
        HStack(spacing: 0) {
            SkeletonBlock(width: 56, height: 12)
                .frame(width: 88, alignment: .leading)
            SkeletonBlock(width: value, height: 12)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 48)
    }
}

// MARK: Hero

private struct MemberProfileHero: View {
    let persona: Persona
    let handle: String?
    let role: MemberServerRole?
    let bio: String?
    let isSelf: Bool
    let isGone: Bool

    var body: some View {
        VStack(spacing: 0) {
            AvatarView(persona: persona, size: .profile, ringColor: .raftCanvasWarm)
                .hardShadow(3)
                .opacity(isGone ? 0.5 : 1)
            HStack(alignment: .center, spacing: 8) {
                Text(verbatim: persona.name)
                    .raftFont(.grotesk(RaftFont.bold, 24, relativeTo: .title2))
                    .tracking(-0.24)
                    .foregroundStyle(Color.raftTextPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                if isSelf { YouTag() }
            }
            .padding(.horizontal, 24)
            .padding(.top, 14)
            if let handle {
                Text(verbatim: handle)
                    .raftFont(.monoCode)
                    .foregroundStyle(Color.raftTextSecondary)
                    .lineLimit(1)
                    .padding(.horizontal, 24)
                    .padding(.top, 2)
            }
            if isGone {
                Text(verbatim: L10n.t("ios_mprof_gone", "No longer on this server"))
                    .raftFont(.footnote)
                    .foregroundStyle(Color.raftTextTertiary)
                    .padding(.horizontal, 24)
                    .padding(.top, 6)
                    .accessibilityIdentifier("member-profile-gone")
            } else if let role {
                MemberServerRoleChip(role: role)
                    .padding(.top, 10)
            }
            if let bio = bio?.trimmingCharacters(in: .whitespacesAndNewlines), !bio.isEmpty {
                Text(verbatim: bio)
                    .raftFont(.callout)
                    .lineSpacing(3)
                    .foregroundStyle(Color.raftTextSecondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .padding(.horizontal, 32)
                    .padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: accessibilityLabel))
        .accessibilityAddTraits(.isHeader)
    }

    /// "Maya Chen, You, @maya, Owner" (VoiceOver reads @ as "at"), then the bio.
    private var accessibilityLabel: String {
        var parts = [persona.name]
        if isSelf { parts.append(L10n.t("ios_activity_you", "You")) }
        if let handle { parts.append(handle) }
        if isGone {
            parts.append(L10n.t("ios_mprof_gone", "No longer on this server"))
        } else if let role {
            parts.append(role.title)
        }
        if let bio = bio?.trimmingCharacters(in: .whitespacesAndNewlines), !bio.isEmpty { parts.append(bio) }
        return parts.joined(separator: ", ")
    }
}

/// The server role chip (`rchip`): 24 high, r6, SG 600 13, 1.5 ink edge; light fills in both
/// modes (black text, the die-cut ring in dark).
struct MemberServerRoleChip: View {
    let role: MemberServerRole
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Text(verbatim: role.title)
            .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
            .foregroundStyle(Color.raftInk)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(minHeight: 24)
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(Color.raftInk, lineWidth: RaftLine.ink))
            .dieCut(radius: 6)
            .fixedSize()
    }

    private var fill: Color {
        switch role {
        case .owner: .raftYellow
        case .admin: scheme == .dark ? .raftLavender : Color(hex: 0xEFECF9)
        case .member: Color(hex: 0xF3F3F3)
        case .guest: Color(hex: 0xE0DCD7)
        }
    }
}

// MARK: Info card

private struct MemberProfileInfoCard: View {
    let member: ServerMember
    @Environment(AppModel.self) private var model

    private var email: String? {
        guard let email = member.email?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty else { return nil }
        return email
    }

    private var joined: Date? { RaftDate.parse(member.joinedAt) }

    var body: some View {
        if email != nil || joined != nil {
            RaftGroupCard {
                if let email {
                    Button {
                        UIPasteboard.general.string = email
                        model.showToast(.success(L10n.t("ios_mprof_email_copied", "Email copied")))
                    } label: {
                        row(L10n.t("ios_mprof_email", "Email"), value: email)
                    }
                    .buttonStyle(RowButtonStyle())
                    .accessibilityHint(Text(verbatim: L10n.t("common_copy", "Copy")))
                    .accessibilityIdentifier("member-profile-email")
                }
                if let joined {
                    if email != nil { RowDivider(inset: 14) }
                    row(L10n.t("ios_mprof_joined", "Joined"), value: joined.formatted(date: .abbreviated, time: .omitted))
                        .accessibilityIdentifier("member-profile-joined")
                }
            }
            .padding(.top, 20)
        }
    }

    /// Key / value at 48; stacked when the pair no longer fits on a line (AX sizes).
    private func row(_ key: String, value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                keyText(key).frame(width: 88, alignment: .leading)
                valueText(value)
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 2) {
                keyText(key)
                valueText(value)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func keyText(_ text: String) -> some View {
        Text(verbatim: text)
            .raftFont(.callout)
            .foregroundStyle(Color.raftTextSecondary)
            .lineLimit(1)
            .fixedSize()
    }

    private func valueText(_ text: String) -> some View {
        Text(verbatim: text)
            .raftFont(.grotesk(RaftFont.medium, 15, relativeTo: .subheadline))
            .foregroundStyle(Color.raftTextPrimary)
            .lineLimit(1)
            .truncationMode(.middle)
            .fixedSize()
    }
}

// MARK: Created agents

private struct CreatedAgentRow: View {
    let agent: AgentProfile
    let open: () -> Void
    @Environment(Workspace.self) private var workspace: Workspace?

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                AvatarView(
                    persona: .agent(
                        id: agent.id,
                        name: agent.visibleName,
                        avatarURL: agent.avatarUrl,
                        presence: workspace?.directory.presence(for: agent) ?? Presence(activity: agent.activity),
                        runtime: agent.runtimeName,
                        relativeTo: workspace?.api.client.transport.environment().apiBaseURL
                    ),
                    size: .row,
                    showsPresence: true,
                    ringColor: .raftCard
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: agent.visibleName)
                        .raftFont(.rowTitle)
                        .foregroundStyle(Color.raftTextPrimary)
                        .lineLimit(1)
                    Text(verbatim: [agent.handle, agent.runtimeName].compactMap { $0 }.joined(separator: " · "))
                        .raftFont(.monoCaption)
                        .foregroundStyle(Color.raftTextTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.raftTextTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("member-profile-agent-\(agent.id)")
    }
}
