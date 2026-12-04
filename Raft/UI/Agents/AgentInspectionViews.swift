import SwiftUI
import UIKit

// MARK: Module D2 — Skills Section (Root AgentDetailView, below AgentInfoCard)

struct AgentSkillsSection: View {
    let agent: AgentProfile

    @Environment(Workspace.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expandedIds: Set<String> = []
    @State private var retrying = false

    private var advStore: AgentAdvancedStore { workspace.agentAdvanced }

    private var hasComputer: Bool {
        !agent.isExternal && (agent.machineId != nil || agent.computerId != nil)
    }

    var body: some View {
        if !agent.isDeleted {
            VStack(spacing: 0) {
                AgentSectionHeader(title: L10n.t("ios_agent_section_skills", "Skills"))
                    .padding(.top, 20)
                content
            }
            .accessibilityIdentifier("agent-skills-section")
        }
    }

    @ViewBuilder
    private var content: some View {
        if !hasComputer {
            RaftGroupCard {
                HStack(spacing: 10) {
                    Image(systemName: "laptopcomputer.slash")
                        .font(.system(size: 16))
                        .foregroundStyle(Color.raftTextTertiary)
                        .accessibilityHidden(true)
                    Text(verbatim: L10n.t("ios_agent_skills_no_computer", "Skills aren’t available for Agents without a computer."))
                        .raftFont(.callout)
                        .foregroundStyle(Color.raftTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(14)
            }
        } else {
            switch advStore.skills[agent.id] {
            case .idle, .loading, nil:
                RaftGroupCard {
                    VStack(alignment: .leading, spacing: 10) {
                        SkeletonBlock(width: 140, height: 14)
                        SkeletonBlock(width: 210, height: 12)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            case .forbidden:
                EmptyView()
            case .unavailable:
                RaftGroupCard {
                    AgentInlineRetry(
                        text: L10n.t("ios_agent_skills_unavailable", "Skills aren’t available right now."),
                        retrying: retrying
                    ) {
                        retry()
                    }
                }
            case .failed(let offline):
                RaftGroupCard {
                    AgentInlineRetry(
                        text: offline || workspace.isOffline
                            ? L10n.f("ios_agent_skills_computer_offline", "Skills show up when %1$@ is back online.", workspace.agents.computerName(for: agent) ?? L10n.t("ios_agent_info_computer", "Computer"))
                            : L10n.t("ios_agent_skills_load_failed", "Couldn’t load skills."),
                        retrying: retrying
                    ) {
                        retry()
                    }
                }
            case .loaded(let response):
                if response.state == .machineOffline {
                    RaftGroupCard {
                        AgentInlineRetry(
                            text: L10n.f(
                                "ios_agent_skills_computer_offline",
                                "Skills show up when %1$@ is back online.",
                                workspace.agents.computerName(for: agent) ?? L10n.t("ios_agent_info_computer", "Computer")
                            ),
                            retrying: retrying
                        ) {
                            retry()
                        }
                    }
                } else if response.state == .unavailable && response.isEmpty {
                    RaftGroupCard {
                        AgentInlineRetry(
                            text: L10n.t("ios_agent_skills_unavailable", "Skills aren’t available right now."),
                            retrying: retrying
                        ) {
                            retry()
                        }
                    }
                } else if response.isEmpty {
                    RaftGroupCard {
                        AgentCardNote(text: L10n.t("ios_agent_skills_empty", "No skills installed"))
                    }
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        if response.state == .stale {
                            staleBanner
                        }
                        // Fixed order: Built-in → Global → Workspace (empty groups hidden)
                        if !response.builtin.isEmpty {
                            skillGroup(
                                title: L10n.t("ios_agent_skills_group_builtin", "Built-in"),
                                skills: response.builtin
                            )
                        }
                        if !response.global.isEmpty {
                            skillGroup(
                                title: L10n.t("ios_agent_skills_group_global", "Global"),
                                skills: response.global
                            )
                        }
                        if !response.workspace.isEmpty {
                            skillGroup(
                                title: L10n.t("ios_agent_skills_group_workspace", "Workspace"),
                                skills: response.workspace
                            )
                        }
                    }
                }
            }
        }
    }

    private var staleBanner: some View {
        let fill = Color(light: Color(hex: 0xFFF3E6), dark: Color(hex: 0xF8A16F, alpha: 0.14))
        return HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.raftWarning)
                .accessibilityHidden(true)
            Text(verbatim: L10n.t("ios_agent_skills_stale_banner", "Showing cached skills. Retry to refresh."))
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                retry()
            } label: {
                Text(verbatim: L10n.t("common_retry", "Retry"))
                    .raftFont(.grotesk(RaftFont.semibold, 12.5, relativeTo: .caption))
                    .foregroundStyle(Color.raftTextPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.raftCard, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(retrying)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 16)
        .accessibilityIdentifier("agent-skills-stale-banner")
    }

    private func skillGroup(title: String, skills: [AgentSkill]) -> some View {
        let grouped = groupBySourcePath(skills)
        return VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(grouped.enumerated()), id: \.offset) { groupIdx, bucket in
                VStack(alignment: .leading, spacing: 8) {
                    // The group title once, above the first card; each source path heads its own card.
                    let path = bucket.sourcePath.map(Self.displayPath)
                    if groupIdx == 0 || path != nil {
                        VStack(alignment: .leading, spacing: 2) {
                            if groupIdx == 0 {
                                Text(verbatim: title)
                                    .raftFont(.grotesk(RaftFont.semibold, 12, relativeTo: .caption))
                                    .foregroundStyle(Color.raftTextTertiary)
                            }
                            if let path {
                                Text(verbatim: path)
                                    .font(.custom(RaftFont.mono, size: 11, relativeTo: .caption2))
                                    .foregroundStyle(Color.raftTextTertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 30)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(verbatim: path.map {
                            L10n.f("ios_agent_skills_group_source_a11y", "%1$@, source %2$@", title, $0)
                        } ?? title))
                        .accessibilityAddTraits(.isHeader)
                    }

                    RaftGroupCard {
                        ForEach(Array(bucket.skills.enumerated()), id: \.element.id) { idx, skill in
                            if idx > 0 { RowDivider(inset: 14) }
                            skillRow(skill)
                        }
                    }
                }
            }
        }
    }

    /// A source path as people read it: the home directory shown as `~`.
    static func displayPath(_ raw: String) -> String {
        let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["/Users/", "/home/"] where path.hasPrefix(prefix) {
            let rest = path.dropFirst(prefix.count)
            guard let slash = rest.firstIndex(of: "/") else { return "~" }
            return "~" + rest[slash...]
        }
        if path == "/root" { return "~" }
        if path.hasPrefix("/root/") { return "~" + path.dropFirst(5) }
        return path
    }

    private func skillRow(_ skill: AgentSkill) -> some View {
        let expanded = expandedIds.contains(skill.id)
        let hasDescription = skill.description?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                guard hasDescription else { return }
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                    if expanded {
                        expandedIds.remove(skill.id)
                    } else {
                        expandedIds.insert(skill.id)
                    }
                }
            } label: {
                HStack(alignment: .center, spacing: 8) {
                    SkillTitleLayout {
                        Text(verbatim: skill.visibleName)
                            .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                            .foregroundStyle(Color.raftTextPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if skill.userInvocable {
                            // The command tag never wraps (Colo 7395).
                            Text(verbatim: "/\(skill.name)")
                                .font(.custom(RaftFont.monoBold, size: 11.5, relativeTo: .caption2))
                                .foregroundStyle(Color.raftInk)
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 6)
                                .frame(minHeight: 20)
                                .background(Color.raftCyanSoft, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Spacer(minLength: 4)

                    if hasDescription {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.raftTextTertiary)
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle())
            .allowsHitTesting(hasDescription)

            if expanded, let desc = skill.description?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
                Text(verbatim: desc)
                    .font(.system(size: 13.5))
                    .lineSpacing(3.5)
                    .foregroundStyle(Color.raftTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
                    .transition(.opacity)
            }
        }
    }

    private struct SourcePathBucket {
        var sourcePath: String?
        var skills: [AgentSkill]
    }

    private func groupBySourcePath(_ skills: [AgentSkill]) -> [SourcePathBucket] {
        var order: [String] = []
        var map: [String: [AgentSkill]] = [:]
        for s in skills {
            let key = s.sourcePath ?? ""
            if map[key] == nil { order.append(key) }
            map[key, default: []].append(s)
        }
        return order.map { key in
            SourcePathBucket(sourcePath: key.isEmpty ? nil : key, skills: map[key] ?? [])
        }
    }

    private func retry() {
        guard !retrying else { return }
        retrying = true
        Task {
            await advStore.loadSkills(agent.id, force: true)
            retrying = false
        }
    }
}

/// A skill's name with its command tag beside it; the tag moves under the name (4pt) when the
/// two together would take more than 60% of the row's width, so neither is squeezed (Colo 7395).
struct SkillTitleLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 4
    var inlineShare: CGFloat = 0.6

    private func stacked(_ subviews: Subviews, width: CGFloat?) -> Bool {
        guard subviews.count > 1, let width else { return false }
        let name = subviews[0].sizeThatFits(.unspecified).width
        let tag = subviews[1].sizeThatFits(.unspecified).width
        return name + spacing + tag > width * inlineShare
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let first = subviews.first else { return .zero }
        let width = proposal.width
        if subviews.count == 1 {
            return first.sizeThatFits(ProposedViewSize(width: width, height: nil))
        }
        let tag = subviews[1].sizeThatFits(.unspecified)
        if stacked(subviews, width: width) {
            let name = first.sizeThatFits(ProposedViewSize(width: width, height: nil))
            return CGSize(width: max(name.width, tag.width), height: name.height + lineSpacing + tag.height)
        }
        let name = first.sizeThatFits(.unspecified)
        return CGSize(width: name.width + spacing + tag.width, height: max(name.height, tag.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let first = subviews.first else { return }
        if subviews.count == 1 {
            first.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                        proposal: ProposedViewSize(width: bounds.width, height: nil))
            return
        }
        let tagView = subviews[1]
        let tag = tagView.sizeThatFits(.unspecified)
        // Decide with the same width sizeThatFits saw: inline bounds are only name + tag wide,
        // which would always read as "too wide" and stack the tag inside an inline-height row.
        if stacked(subviews, width: proposal.width ?? bounds.width) {
            let nameProposal = ProposedViewSize(width: bounds.width, height: nil)
            let name = first.sizeThatFits(nameProposal)
            first.place(at: CGPoint(x: bounds.minX, y: bounds.minY), anchor: .topLeading, proposal: nameProposal)
            tagView.place(at: CGPoint(x: bounds.minX, y: bounds.minY + name.height + lineSpacing), anchor: .topLeading,
                          proposal: ProposedViewSize(tag))
        } else {
            let name = first.sizeThatFits(.unspecified)
            first.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(name))
            tagView.place(at: CGPoint(x: bounds.minX + name.width + spacing, y: bounds.midY), anchor: .leading,
                          proposal: ProposedViewSize(tag))
        }
    }
}

// MARK: Module D3 — Read-Only Workspace Browser (Push Page)

struct AgentWorkspaceView: View {
    let agentId: String

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace

    @State private var expandedDirs: Set<String> = []
    @State private var copiedPath = false
    @State private var copyTick = 0
    @State private var refreshing = false

    private var advStore: AgentAdvancedStore { workspace.agentAdvanced }
    private var agent: AgentProfile? {
        workspace.agents.agent(agentId) ?? advStore.archivedFallbackProfile(for: agentId)
    }

    private var workspacePath: String? {
        guard agent?.isExternal != true else { return nil }
        let raw = agent?.workspacePath?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let raw, !raw.isEmpty { return raw }
        return "~/.slock/agents/\(agentId)/"
    }

    private var computerNameForFooter: String? {
        let name = agent.flatMap { workspace.agents.computerName(for: $0) }
            ?? agent?.runtimeMachineName
            ?? agent?.computerName
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false) ? trimmed : nil
    }

    private var rootState: AgentWorkspaceState<[AgentWorkspaceNode]> {
        advStore.workspaceDirs[agentId]?[""] ?? .idle
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let path = workspacePath, agent?.isExternal != true {
                    pathSection(path)
                }
                treeSection
                readOnlyFooter
            }
            .padding(.top, 12)
            .padding(.bottom, 40)
        }
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .raftNavigationTitle(L10n.t("ios_agent_entry_workspace", "Workspace"), subtitle: agent?.visibleName)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    refreshAll()
                } label: {
                    if refreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 16, weight: .semibold))
                    }
                }
                .disabled(refreshing)
                .accessibilityLabel(Text(verbatim: L10n.t("ios_agent_edit_runtime_refresh", "Refresh")))
                .accessibilityIdentifier("workspace-refresh")
            }
        }
        .refreshable {
            expandedDirs.removeAll()
            await advStore.loadWorkspaceDirectory(agentId, dirPath: "", force: true)
        }
        .task {
            await advStore.loadWorkspaceDirectory(agentId, dirPath: "")
        }
        .sensoryFeedback(.success, trigger: copyTick)
        .accessibilityIdentifier("agent-workspace-page")
    }

    private func pathSection(_ path: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(verbatim: L10n.t("ios_agent_entry_workspace", "Workspace"))
                    .raftFont(.footnoteStrong)
                    .foregroundStyle(Color.raftTextSecondary)
                Spacer()
                readOnlyChip
            }
            .padding(.horizontal, 20)

            RaftGroupCard {
                HStack(spacing: 10) {
                    Image(systemName: "folder")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.raftTextTertiary)
                        .accessibilityHidden(true)
                    Text(verbatim: path)
                        .font(.custom(RaftFont.mono, size: 12.5, relativeTo: .caption))
                        .foregroundStyle(Color.raftTextPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Button {
                        UIPasteboard.general.string = path
                        copyTick += 1
                        copiedPath = true
                        Task {
                            try? await Task.sleep(for: .milliseconds(1500))
                            copiedPath = false
                        }
                    } label: {
                        Image(systemName: copiedPath ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(copiedPath ? Color.raftLime : Color.raftTextSecondary)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: L10n.t("ios_agent_ws_copy_path_a11y", "Copy workspace path")))
                    .accessibilityIdentifier("workspace-copy-path")
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
            }
        }
    }

    private var readOnlyChip: some View {
        Text(verbatim: L10n.t("ios_agent_workspace_readonly_badge", "Read-only"))
            .raftFont(.grotesk(RaftFont.semibold, 11, relativeTo: .caption2))
            .foregroundStyle(Color.raftTextSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.raftFill, in: Capsule())
    }

    @ViewBuilder
    private var readOnlyFooter: some View {
        if case .loaded = rootState {
            let text: String = {
                if let comp = computerNameForFooter {
                    return L10n.f("ios_agent_workspace_footer_named", "Files are on %1$@ and can only be viewed here.", comp)
                }
                return L10n.t("ios_agent_workspace_footer_generic", "Workspace files are read-only here.")
            }()
            Text(verbatim: text)
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)
                .accessibilityIdentifier("workspace-readonly-footer")
        }
    }

    @ViewBuilder
    private var treeSection: some View {
        switch rootState {
        case .idle, .loading:
            RaftGroupCard {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(0..<4, id: \.self) { _ in
                        HStack(spacing: 10) {
                            SkeletonBlock(width: 18, height: 18)
                            SkeletonBlock(width: 170, height: 14)
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .failed(let error):
            workspaceErrorCard(error)
        case .loaded(let nodes):
            if nodes.isEmpty {
                RaftGroupCard {
                    AgentCardNote(text: L10n.t("ios_agent_workspace_empty", "This folder is empty"))
                }
            } else {
                RaftGroupCard {
                    ForEach(Array(nodes.enumerated()), id: \.element.id) { idx, node in
                        if idx > 0 {
                            let touchesMemory = node.isMemoryFile || nodes[idx - 1].isMemoryFile
                            RowDivider(inset: touchesMemory ? 0 : 14)
                        }
                        WorkspaceTreeRow(
                            agentId: agentId,
                            node: node,
                            depth: 0,
                            expandedDirs: $expandedDirs
                        )
                    }
                }
            }
        }
    }

    private func workspaceErrorCard(_ error: AgentWorkspaceError) -> some View {
        let computerName = agent.flatMap { workspace.agents.computerName(for: $0) }
            ?? agent?.runtimeMachineName
            ?? agent?.computerName
            ?? L10n.t("ios_agent_info_computer", "Computer")
        let (icon, message, canRetry): (String, String, Bool) = {
            switch error {
            case .computerOffline:
                return (
                    "laptopcomputer.slash",
                    L10n.f("ios_agent_workspace_err_offline", "%1$@ is offline. Workspace files show up when it’s back online.", computerName),
                    true
                )
            case .forbidden:
                return (
                    "lock.slash",
                    L10n.t("ios_agent_error_forbidden", "You don’t have permission to do that"),
                    false
                )
            case .notFound:
                return (
                    "folder.badge.questionmark",
                    L10n.t("ios_agent_workspace_load_failed", "Couldn’t load workspace."),
                    false
                )
            case .server(let code, _):
                switch code?.lowercased() {
                case "machine_offline", "computer_offline":
                    return (
                        "laptopcomputer.slash",
                        L10n.f("ios_agent_workspace_err_offline", "%1$@ is offline. Workspace files show up when it’s back online.", computerName),
                        true
                    )
                case "computer_access_revoked":
                    return (
                        "lock.slash",
                        L10n.f("ios_agent_workspace_err_revoked", "Access to %1$@ was revoked.", computerName),
                        false
                    )
                case "machine_unassigned":
                    return (
                        "laptopcomputer.slash",
                        L10n.t("ios_agent_workspace_err_unassigned", "This Agent isn’t assigned to a computer."),
                        false
                    )
                case "archive_workspace_unavailable":
                    return (
                        "folder.badge.questionmark",
                        L10n.t("ios_agent_workspace_err_archived_unavailable", "This archived Agent’s workspace is no longer available."),
                        false
                    )
                default:
                    return (
                        "exclamationmark.triangle",
                        L10n.t("ios_agent_workspace_load_failed", "Couldn’t load workspace."),
                        true
                    )
                }
            default:
                return (
                    "exclamationmark.triangle",
                    L10n.t("ios_agent_workspace_load_failed", "Couldn’t load workspace."),
                    true
                )
            }
        }()

        return RaftGroupCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: icon)
                        .font(.system(size: 16))
                        .foregroundStyle(Color.raftTextSecondary)
                        .padding(.top, 1)
                        .accessibilityHidden(true)
                    Text(verbatim: message)
                        .raftFont(.callout)
                        .foregroundStyle(Color.raftTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                if canRetry {
                    Button {
                        refreshAll()
                    } label: {
                        Text(verbatim: L10n.t("common_retry", "Retry"))
                            .raftFont(.grotesk(RaftFont.semibold, 14, relativeTo: .subheadline))
                            .foregroundStyle(Color.raftTextPrimary)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 34)
                            .background(Color.raftFill, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(14)
        }
    }

    private func refreshAll() {
        guard !refreshing else { return }
        refreshing = true
        expandedDirs.removeAll()
        Task {
            await advStore.loadWorkspaceDirectory(agentId, dirPath: "", force: true)
            refreshing = false
        }
    }
}

private struct WorkspaceTreeRow: View {
    let agentId: String
    let node: AgentWorkspaceNode
    let depth: Int
    @Binding var expandedDirs: Set<String>

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace

    private var advStore: AgentAdvancedStore { workspace.agentAdvanced }
    private var isExpanded: Bool { expandedDirs.contains(node.path) }
    private var childState: AgentWorkspaceState<[AgentWorkspaceNode]> {
        advStore.workspaceDirs[agentId]?[node.path] ?? .idle
    }

    private var indent: CGFloat {
        14 + CGFloat(depth) * 16
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if node.isDirectory {
                folderRow
                if isExpanded {
                    expandedChildren
                }
            } else {
                fileRow
            }
        }
    }

    private var folderRow: some View {
        Button {
            toggleFolder()
        } label: {
            HStack(spacing: 8) {
                Group {
                    if case .loading = childState, isExpanded {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.raftTextTertiary)
                    }
                }
                .frame(width: 16)
                .accessibilityHidden(true)

                Image(systemName: "folder.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(Color(light: Color.raftYellow, dark: Color(hex: 0xE0B838)))
                    .accessibilityHidden(true)

                Text(verbatim: node.name)
                    .raftFont(.grotesk(RaftFont.medium, 15, relativeTo: .subheadline))
                    .foregroundStyle(Color.raftTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 8)
            }
            .padding(.leading, indent)
            .padding(.trailing, 14)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityIdentifier("workspace-dir-\(node.path)")
    }

    @ViewBuilder
    private var expandedChildren: some View {
        switch childState {
        case .idle, .loading:
            EmptyView()
        case .failed:
            HStack(spacing: 8) {
                Text(verbatim: L10n.t("ios_agent_workspace_folder_failed", "Couldn’t open folder."))
                    .raftFont(.footnote)
                    .foregroundStyle(Color.raftDanger)
                Spacer()
                Button(L10n.t("common_retry", "Retry")) {
                    Task { await advStore.loadWorkspaceDirectory(agentId, dirPath: node.path, force: true) }
                }
                .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
            }
            .padding(.leading, indent + 24)
            .padding(.trailing, 14)
            .padding(.vertical, 10)
        case .loaded(let children):
            if children.isEmpty {
                Text(verbatim: L10n.t("ios_agent_workspace_folder_empty", "This folder is empty"))
                    .font(.system(size: 13).italic())
                    .foregroundStyle(Color.raftTextTertiary)
                    .padding(.leading, indent + 24)
                    .padding(.trailing, 14)
                    .padding(.vertical, 10)
            } else {
                ForEach(children) { child in
                    RowDivider(inset: indent + 16)
                    WorkspaceTreeRow(
                        agentId: agentId,
                        node: child,
                        depth: depth + 1,
                        expandedDirs: $expandedDirs
                    )
                }
            }
        }
    }

    private var fileRow: some View {
        let isMemory = node.isMemoryFile
        return Button {
            model.push(.agentWorkspaceFile(agentId: agentId, path: node.path, fileName: node.name))
        } label: {
            HStack(spacing: 8) {
                Image(systemName: fileIconName(node.name))
                    .font(.system(size: 16))
                    .foregroundStyle(isMemory ? Color.raftWarning : Color.raftTextSecondary)
                    .frame(width: 20)
                    .accessibilityHidden(true)

                Text(verbatim: node.name)
                    .font(isMemory
                        ? .custom(RaftFont.monoBold, size: 14, relativeTo: .subheadline)
                        : .custom(RaftFont.regular, size: 15, relativeTo: .subheadline)
                    )
                    .foregroundStyle(Color.raftTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if isMemory {
                    Text(verbatim: "MEMORY")
                        .font(.custom(RaftFont.monoBold, size: 10, relativeTo: .caption2))
                        .foregroundStyle(Color.raftWarning)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.raftHighlight, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .accessibilityLabel(Text(verbatim: L10n.t("ios_agent_ws_memory_a11y", "Memory file")))
                }

                Spacer(minLength: 8)

                if let size = node.size {
                    Text(verbatim: ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        .raftFont(.monoCaption)
                        .foregroundStyle(Color.raftTextTertiary)
                }
            }
            .padding(.leading, indent + 20)
            .padding(.trailing, 14)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .background {
                if isMemory {
                    Color.raftHighlight.opacity(0.45)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityIdentifier("workspace-file-\(node.path)")
    }

    private func toggleFolder() {
        if isExpanded {
            expandedDirs.remove(node.path)
        } else {
            expandedDirs.insert(node.path)
            Task { await advStore.loadWorkspaceDirectory(agentId, dirPath: node.path) }
        }
    }

    private func fileIconName(_ name: String) -> String {
        let lower = name.lowercased()
        if lower == "memory.md" { return "bookmark.fill" }
        if [".png", ".jpg", ".jpeg", ".gif", ".webp", ".heic", ".svg"].contains(where: { lower.hasSuffix($0) }) {
            return "photo"
        }
        if [".md", ".markdown", ".txt", ".json", ".yaml", ".yml", ".swift", ".ts", ".js", ".py", ".sh", ".toml", ".rs", ".go"].contains(where: { lower.hasSuffix($0) }) {
            return "doc.text"
        }
        return "doc"
    }
}

// MARK: Module D3 — Read-Only File Preview (Push Page)

struct WorkspaceFilePreviewView: View {
    let agentId: String
    let path: String
    let fileName: String

    @Environment(Workspace.self) private var workspace
    @State private var imageScale: CGFloat = 1

    private var advStore: AgentAdvancedStore { workspace.agentAdvanced }
    private var fileState: AgentWorkspaceState<AgentWorkspaceFileContent> {
        advStore.workspaceFiles[agentId]?[path] ?? .idle
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                content
            }
            .padding(.top, 12)
            .padding(.bottom, 40)
        }
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .raftNavigationTitle(fileName)
        .task {
            await advStore.loadWorkspaceFile(agentId, path: path)
        }
        .accessibilityIdentifier("workspace-file-preview-page")
    }

    @ViewBuilder
    private var content: some View {
        switch fileState {
        case .idle, .loading:
            RaftGroupCard {
                VStack(alignment: .leading, spacing: 10) {
                    SkeletonBlock(width: 240, height: 14)
                    SkeletonBlock(width: 200, height: 14)
                    SkeletonBlock(width: 260, height: 14)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .failed(let err):
            RaftGroupCard {
                if case .tooLarge = err {
                    AgentCardNote(text: L10n.t("ios_agent_workspace_no_preview", "Preview isn’t available for this file."))
                } else {
                    AgentInlineRetry(
                        text: L10n.t("ios_agent_workspace_file_failed", "Couldn’t load this file."),
                        retrying: false
                    ) {
                        Task { await advStore.loadWorkspaceFile(agentId, path: path, force: true) }
                    }
                }
            }
        case .loaded(let file):
            metadataBar(file)

            if file.isInlineImage,
               let base64 = file.content,
               let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters),
               let uiImage = UIImage(data: data) {
                RaftGroupCard {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(imageScale)
                        .gesture(
                            MagnifyGesture()
                                .onChanged { value in
                                    imageScale = min(max(value.magnification, 1), 4)
                                }
                                .onEnded { _ in
                                    if imageScale < 1.05 { imageScale = 1 }
                                }
                        )
                        .frame(maxWidth: .infinity)
                        .padding(12)
                        .background(Color.raftFill.opacity(0.6))
                }
            } else if file.isMarkdown, let text = file.content {
                RaftGroupCard {
                    markdownView(text)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if file.isText, let text = file.content {
                RaftGroupCard {
                    ScrollView(.horizontal, showsIndicators: true) {
                        Text(verbatim: text)
                            .font(.custom(RaftFont.mono, size: 13, relativeTo: .footnote))
                            .foregroundStyle(Color.raftTextPrimary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: true, vertical: true)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                RaftGroupCard {
                    VStack(spacing: 10) {
                        Image(systemName: "doc.questionmark")
                            .font(.system(size: 28))
                            .foregroundStyle(Color.raftTextTertiary)
                        Text(verbatim: L10n.t("ios_agent_workspace_no_preview", "Preview isn’t available for this file."))
                            .raftFont(.callout)
                            .foregroundStyle(Color.raftTextSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                    .padding(.horizontal, 16)
                }
            }
        }
    }

    private func metadataBar(_ file: AgentWorkspaceFileContent) -> some View {
        var parts = [file.path]
        if let size = file.size {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        if let date = file.modifiedDate {
            parts.append(AgentFormat.absolute(date))
        }
        let info = parts.joined(separator: " · ")
        // Word joiners keep "Read-only" from splitting at its hyphen when the line wraps.
        let readOnly = L10n.t("ios_agent_workspace_readonly_badge", "Read-only")
            .replacingOccurrences(of: "-", with: "-\u{2060}")
        let lock = Text(Image(systemName: "lock.fill")).font(.system(size: 11))
        // Read-only is plain text at the end of the info line, not a control (Colo, XIN 7378).
        // U+202F (narrow no-break space) keeps the lock and its label on the same line.
        return Text("\(Text(verbatim: info + " · "))\(lock)\(Text(verbatim: "\u{202F}" + readOnly))")
            .raftFont(.monoCaption)
            .foregroundStyle(Color.raftTextTertiary)
            .padding(.horizontal, 30)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: L10n.f("ios_agent_workspace_file_meta_a11y", "%1$@, read-only", info)))
            .accessibilityIdentifier("workspace-file-meta")
    }

    private enum MarkdownBlock {
        case heading(level: Int, text: String)
        case code(String)
        case paragraph(String)
        /// One list item: its marker ("•" or "1."), nesting level, and text (wrapped lines joined).
        case listItem(marker: String, level: Int, text: String)
    }

    /// A list item line: `- `, `* `, `+ ` or `1. ` / `1) ` after optional indentation.
    nonisolated static func listItem(_ line: String) -> (marker: String, level: Int, text: String)? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }
        let width = indent.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let rest = line.dropFirst(indent.count)
        let level = min(width / 2, 3)
        if let first = rest.first, "-*+".contains(first), rest.dropFirst().first == " " {
            let text = rest.dropFirst(2).trimmingCharacters(in: .whitespaces)
            return ("\u{2022}", level, text)
        }
        let digits = rest.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 3 {
            let after = rest.dropFirst(digits.count)
            if let p = after.first, p == "." || p == ")", after.dropFirst().first == " " {
                let text = after.dropFirst(2).trimmingCharacters(in: .whitespaces)
                return ("\(digits).", level, text)
            }
        }
        return nil
    }

    private func parseMarkdownBlocks(_ source: String) -> [MarkdownBlock] {
        var result: [MarkdownBlock] = []
        var paragraphLines: [String] = []
        var codeLines: [String] = []
        var inCodeBlock = false
        var inListItem = false

        func flushParagraph() {
            let joined = paragraphLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                result.append(.paragraph(joined))
            }
            paragraphLines.removeAll()
        }

        for line in source.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCodeBlock {
                    result.append(.code(codeLines.joined(separator: "\n")))
                    codeLines.removeAll()
                    inCodeBlock = false
                } else {
                    flushParagraph()
                    inListItem = false
                    inCodeBlock = true
                }
                continue
            }
            if inCodeBlock {
                codeLines.append(line)
                continue
            }
            if trimmed.isEmpty {
                flushParagraph()
                inListItem = false
            } else if let item = Self.listItem(line) {
                flushParagraph()
                result.append(.listItem(marker: item.marker, level: item.level, text: item.text))
                inListItem = true
            } else if inListItem, line.first == " " || line.first == "\t",
                      case .listItem(let marker, let level, let text)? = result.last {
                // An indented continuation line belongs to the item above.
                result[result.count - 1] = .listItem(marker: marker, level: level, text: text + " " + trimmed)
            } else if trimmed.hasPrefix("### ") {
                flushParagraph()
                result.append(.heading(level: 3, text: String(trimmed.dropFirst(4))))
            } else if trimmed.hasPrefix("## ") {
                flushParagraph()
                result.append(.heading(level: 2, text: String(trimmed.dropFirst(3))))
            } else if trimmed.hasPrefix("# ") {
                flushParagraph()
                result.append(.heading(level: 1, text: String(trimmed.dropFirst(2))))
            } else {
                inListItem = false
                paragraphLines.append(line)
            }
        }
        if inCodeBlock && !codeLines.isEmpty {
            result.append(.code(codeLines.joined(separator: "\n")))
        } else {
            flushParagraph()
        }
        return result
    }

    private func markdownView(_ source: String) -> some View {
        let blocks = parseMarkdownBlocks(source)
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .code(let codeText):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(verbatim: codeText)
                            .font(.custom(RaftFont.mono, size: 12.5, relativeTo: .caption))
                            .foregroundStyle(Color.raftTextPrimary)
                            .fixedSize(horizontal: true, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                case .heading(let level, let text):
                    switch level {
                    case 1:
                        Text(verbatim: text)
                            .raftFont(.grotesk(RaftFont.bold, 20, relativeTo: .title3))
                            .foregroundStyle(Color.raftTextPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    case 2:
                        Text(verbatim: text)
                            .raftFont(.grotesk(RaftFont.bold, 17, relativeTo: .headline))
                            .foregroundStyle(Color.raftTextPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    default:
                        Text(verbatim: text)
                            .raftFont(.grotesk(RaftFont.semibold, 15.5, relativeTo: .subheadline))
                            .foregroundStyle(Color.raftTextPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                case .listItem(let marker, let level, let text):
                    // Hanging indent: wrapped lines line up with the first line's text.
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: marker)
                            .font(.system(size: 15, weight: marker == "\u{2022}" ? .bold : .regular))
                            .monospacedDigit()
                            .foregroundStyle(Color.raftTextSecondary)
                            .frame(minWidth: 12, alignment: .leading)
                        inlineMarkdown(text)
                    }
                    .padding(.leading, CGFloat(level) * 18)
                case .paragraph(let text):
                    if let attributed = try? AttributedString(
                        markdown: text,
                        options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
                    ) {
                        Text(attributed)
                            .font(.system(size: 15))
                            .lineSpacing(4)
                            .foregroundStyle(Color.raftTextPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(verbatim: text)
                            .font(.system(size: 15))
                            .lineSpacing(4)
                            .foregroundStyle(Color.raftTextPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .textSelection(.enabled)
    }

    private func inlineMarkdown(_ text: String) -> some View {
        let attributed = (try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(text)
        return Text(attributed)
            .font(.system(size: 15))
            .lineSpacing(4)
            .foregroundStyle(Color.raftTextPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: Module D4 — Read-Only Chats Audit Page (Push Page)

struct AgentChatsView: View {
    let agentId: String

    @Environment(Workspace.self) private var workspace

    private var advStore: AgentAdvancedStore { workspace.agentAdvanced }
    private var agent: AgentProfile? { workspace.agents.agent(agentId) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                auditBanner
                channelsSection
                peerDMsSection
            }
            .padding(.top, 12)
            .padding(.bottom, 40)
        }
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .raftNavigationTitle(L10n.t("ios_agent_entry_chats", "Chats"), subtitle: agent?.visibleName)
        .refreshable { await advStore.loadChats(agentId, force: true) }
        .task { await advStore.loadChats(agentId) }
        .accessibilityIdentifier("agent-chats-page")
    }

    private var auditBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "eye")
                .font(.system(size: 13))
                .foregroundStyle(Color.raftTextSecondary)
                .accessibilityHidden(true)
            Text(verbatim: L10n.t("ios_agent_chats_audit_notice", "Read-only audit view. Conversations can’t be opened from here."))
                .font(.system(size: 12.5))
                .foregroundStyle(Color.raftTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 16)
        .accessibilityIdentifier("agent-chats-audit-banner")
    }

    @ViewBuilder
    private var channelsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            AgentSectionHeader(title: L10n.t("ios_agent_chats_channels_section", "Channels"))

            switch advStore.joinedChannels[agentId] {
            case .idle, .loading, nil:
                RaftGroupCard {
                    VStack(alignment: .leading, spacing: 12) {
                        SkeletonBlock(width: 150, height: 14)
                        SkeletonBlock(width: 210, height: 12)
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
                        text: L10n.t("ios_agent_chats_load_failed", "Couldn’t load chats."),
                        retrying: false
                    ) {
                        Task { await advStore.loadChats(agentId, force: true) }
                    }
                }
            case .loaded(let channels):
                let active = channels.filter { !$0.isArchived }
                if active.isEmpty {
                    RaftGroupCard {
                        AgentCardNote(text: L10n.t("ios_agent_chats_channels_empty", "Not in any channels"))
                    }
                } else {
                    RaftGroupCard {
                        ForEach(Array(active.enumerated()), id: \.element.id) { idx, ch in
                            if idx > 0 { RowDivider(inset: 54) }
                            channelAuditRow(ch)
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
        }
    }

    private func channelAuditRow(_ ch: AgentJoinedChannel) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.raftFill)
                Image(systemName: ch.isPrivate ? "lock.fill" : "number")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.raftTextPrimary)
            }
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: ch.name)
                        .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                        .foregroundStyle(Color.raftTextPrimary)
                        .lineLimit(1)
                    if ch.activityMuted {
                        HStack(spacing: 3) {
                            Image(systemName: "bell.slash.fill")
                                .font(.system(size: 10))
                            Text(verbatim: L10n.t("ios_agent_chats_muted_badge", "Muted"))
                                .raftFont(.grotesk(RaftFont.semibold, 11, relativeTo: .caption2))
                        }
                        .foregroundStyle(Color.raftTextSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.raftFill, in: Capsule())
                    }
                }
                if let desc = ch.description?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
                    Text(verbatim: desc)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.raftTextSecondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var peerDMsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            AgentSectionHeader(title: L10n.t("ios_agent_chats_dms_section", "Agent DMs"))

            switch advStore.peerDMs[agentId] {
            case .idle, .loading, nil:
                RaftGroupCard {
                    VStack(alignment: .leading, spacing: 12) {
                        SkeletonBlock(width: 150, height: 14)
                        SkeletonBlock(width: 210, height: 12)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            case .forbidden:
                EmptyView()
            case .unavailable:
                EmptyView()
            case .failed:
                RaftGroupCard {
                    AgentInlineRetry(
                        text: L10n.t("ios_agent_chats_load_failed", "Couldn’t load chats."),
                        retrying: false
                    ) {
                        Task { await advStore.loadChats(agentId, force: true) }
                    }
                }
            case .loaded(let dms):
                if dms.isEmpty {
                    RaftGroupCard {
                        AgentCardNote(text: L10n.t("ios_agent_chats_dms_empty", "No Agent DMs"))
                    }
                } else {
                    RaftGroupCard {
                        ForEach(Array(dms.enumerated()), id: \.element.id) { idx, dm in
                            if idx > 0 { RowDivider(inset: 58) }
                            peerDMAuditRow(dm)
                        }
                    }
                    .allowsHitTesting(false)

                    if dms.count >= 8 {
                        Text(verbatim: L10n.t("ios_agent_chats_dms_limit_note", "Showing the 8 most recent Agent DMs."))
                            .raftFont(.footnote)
                            .foregroundStyle(Color.raftTextTertiary)
                            .padding(.horizontal, 20)
                            .padding(.top, 8)
                    }
                }
            }
        }
    }

    private func peerDMAuditRow(_ dm: AgentPeerDM) -> some View {
        let displayName = dm.peerDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? dm.peerDisplayName!
            : dm.peerName
        let cleanSnippet = AgentSubagentLineageBuilder.stripMarkdown(dm.lastMessagePreview ?? "")

        return HStack(alignment: .top, spacing: 12) {
            peerAvatar(dm)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(verbatim: displayName)
                        .raftFont(.rowTitle)
                        .foregroundStyle(Color.raftTextPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let date = dm.lastMessageDate {
                        Text(verbatim: RaftFormat.listTime(date))
                            .raftFont(.monoCaption)
                            .foregroundStyle(Color.raftTextTertiary)
                    }
                }

                Text(verbatim: L10n.f("ios_agent_chats_dm_sub", "Agent DM · @%1$@", dm.peerName))
                    .raftFont(.monoCaption)
                    .foregroundStyle(Color.raftTextTertiary)
                    .lineLimit(1)

                if !cleanSnippet.isEmpty {
                    Text(verbatim: cleanSnippet)
                        .font(.system(size: 13.5))
                        .foregroundStyle(Color.raftTextSecondary)
                        .lineLimit(3)
                        .padding(.top, 2)
                }

                HStack {
                    Spacer()
                    Text(verbatim: L10n.t("ios_agent_chats_activity_only", "Activity only"))
                        .raftFont(.grotesk(RaftFont.semibold, 11, relativeTo: .caption2))
                        .foregroundStyle(Color.raftTextTertiary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.raftFill, in: Capsule())
                }
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func peerAvatar(_ dm: AgentPeerDM) -> some View {
        let pixelKey = dm.pixelKey
        let photoURL: URL? = pixelKey == nil
            ? Persona.httpURL(dm.peerAvatarUrl, relativeTo: workspace.api.client.transport.environment().apiBaseURL)
            : nil
        return Group {
            if let photoURL {
                AvatarImage(url: photoURL)
            } else {
                let key = AgentFace.key(pixelKey)
                ZStack {
                    AgentFace.background(key)
                    Image("Agents/\(key)")
                        .resizable()
                        .interpolation(.none)
                        .clipShape(.rect(cornerRadius: 1.5))
                        .padding(1)
                }
            }
        }
        .inkFramed(side: 32, radius: 5)
        .dieCut(radius: 5)
        .accessibilityHidden(true)
    }
}

// MARK: Module D5 — Sub-agents List & Detail (Inside AgentLogView & Push Page)

struct AgentSubagentsListContent: View {
    let agentId: String
    let runs: [AgentSubagentRun]
    let now: Date

    @Environment(AppModel.self) private var model

    private var running: [AgentSubagentRun] { runs.filter { $0.status.isRunning } }
    private var ended: [AgentSubagentRun] { runs.filter { !$0.status.isRunning } }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if runs.isEmpty {
                RaftGroupCard {
                    AgentCardNote(text: L10n.t("ios_agent_subagents_empty", "No recent sub-agents"))
                }
            } else {
                if !running.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        AgentSectionHeader(title: L10n.t("ios_agent_subagents_group_running", "Running"))
                        RaftGroupCard {
                            ForEach(Array(running.enumerated()), id: \.element.id) { idx, run in
                                if idx > 0 { RowDivider(inset: 14) }
                                subagentRow(run)
                            }
                        }
                    }
                }
                if !ended.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        AgentSectionHeader(title: L10n.t("ios_agent_subagents_group_ended", "Ended"))
                        RaftGroupCard {
                            ForEach(Array(ended.enumerated()), id: \.element.id) { idx, run in
                                if idx > 0 { RowDivider(inset: 14) }
                                subagentRow(run)
                            }
                        }
                    }
                }
            }

            Text(verbatim: L10n.t("ios_agent_subagents_scope_note", "Includes sub-agents from recently loaded activity only."))
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextTertiary)
                .padding(.horizontal, 20)
        }
        .accessibilityIdentifier("agent-subagents-list")
    }

    private func subagentRow(_ run: AgentSubagentRun) -> some View {
        Button {
            model.push(.agentSubagent(agentId: agentId, runId: run.id))
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 8) {
                    SubagentStatusChip(status: run.status)
                    Text(verbatim: run.displayTitle)
                        .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                        .foregroundStyle(Color.raftTextPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.raftTextDisabled)
                        .accessibilityHidden(true)
                }

                let meta = subagentMetaLine(run)
                if !meta.isEmpty {
                    Text(verbatim: meta)
                        .raftFont(.monoCaption)
                        .foregroundStyle(Color.raftTextTertiary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .truncationMode(.tail)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityIdentifier("subagent-row-\(run.id)")
    }

    private func subagentMetaLine(_ run: AgentSubagentRun) -> String {
        var parts: [String] = []
        if let type = run.subagentType, !type.isEmpty { parts.append(type) }
        if let model = run.model, !model.isEmpty { parts.append(model) }
        parts.append(L10n.f("ios_agent_subagent_steps_count", "%1$d steps", run.stepCount))
        if run.status.isRunning, let tool = run.lastToolName, !tool.isEmpty {
            parts.append(tool)
        } else if let dur = run.durationSeconds(now: now) {
            parts.append(formatDuration(dur))
        }
        return parts.joined(separator: " · ")
    }
}

struct AgentSubagentDetailView: View {
    let agentId: String
    let runId: String

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @State private var warningTick = 0

    private var store: AgentsStore { workspace.agents }
    private var advStore: AgentAdvancedStore { workspace.agentAdvanced }
    private var agent: AgentProfile? { store.agent(agentId) }

    private var run: AgentSubagentRun? {
        guard case .loaded(let entries) = store.logs[agentId] else { return nil }
        return AgentSubagentLineageBuilder.build(from: entries).runs.first(where: { $0.id == runId })
    }

    private var canStop: Bool {
        guard let agent, let run, !workspace.preferences.readOnly else { return false }
        let perms = AgentAdvancedPermissions.resolve(
            agent: agent,
            role: store.serverRole,
            currentUserId: workspace.currentUserId
        )
        return AgentSubagentLineageBuilder.canStop(run: run, permissions: perms)
    }

    private var isStopping: Bool {
        guard let taskId = run?.taskId else { return false }
        return advStore.isStoppingSubagent(agentId: agentId, taskId: taskId)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let run {
                        summaryCard(run, now: context.date)
                        timelineCard(run, now: context.date)
                    } else {
                        RaftGroupCard {
                            AgentCardNote(text: L10n.t("ios_agent_subagents_empty", "No recent sub-agents"))
                        }
                    }
                }
                .padding(.top, 12)
                .padding(.bottom, 40)
            }
            .background(Color.raftCanvasWarm.ignoresSafeArea())
        }
        .raftNavigationTitle(L10n.t("ios_agent_activity_subagent_pill", "Sub-agent"), subtitle: agent?.visibleName)
        .toolbar {
            if canStop, let taskId = run?.taskId {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        stopSubagent(taskId: taskId)
                    } label: {
                        HStack(spacing: 5) {
                            if isStopping {
                                ProgressView().controlSize(.mini).tint(Color.raftDanger)
                                Text(verbatim: L10n.t("ios_agent_subagent_stopping", "Stopping…"))
                            } else {
                                Image(systemName: "stop.fill")
                                    .font(.system(size: 11, weight: .bold))
                                Text(verbatim: L10n.t("ios_agent_action_stop", "Stop"))
                            }
                        }
                        .raftFont(.grotesk(RaftFont.semibold, 14, relativeTo: .subheadline))
                        .foregroundStyle(Color.raftDanger)
                    }
                    .disabled(isStopping)
                    .accessibilityLabel(Text(verbatim: L10n.t("ios_agent_subagent_stop_a11y", "Stop sub-agent")))
                    .accessibilityHint(Text(verbatim: L10n.t("ios_agent_subagent_stop_hint_a11y", "Stops this sub-agent immediately")))
                    .accessibilityIdentifier("subagent-stop-button")
                }
            }
        }
        .sensoryFeedback(.warning, trigger: warningTick)
        .accessibilityIdentifier("agent-subagent-detail-page")
    }

    private func summaryCard(_ run: AgentSubagentRun, now: Date) -> some View {
        RaftGroupCard {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    SubagentStatusChip(status: run.status)
                    Text(verbatim: run.displayTitle)
                        .raftFont(.grotesk(RaftFont.bold, 18, relativeTo: .headline))
                        .foregroundStyle(Color.raftTextPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)

                RowDivider(inset: 0)

                factRow(L10n.t("ios_agent_subagent_info_type", "Type"), value: run.subagentType ?? "—")
                RowDivider(inset: 14)
                factRow(L10n.t("ios_agent_subagent_info_model", "Model"), value: run.model ?? "—", mono: true)
                RowDivider(inset: 14)
                factRow(
                    L10n.t("ios_agent_subagent_info_started", "Started"),
                    value: run.startedAt.map { AgentFormat.absolute($0) } ?? "—"
                )
                RowDivider(inset: 14)
                factRow(
                    L10n.t("ios_agent_subagent_info_duration", "Duration"),
                    value: run.durationSeconds(now: now).map(formatDuration) ?? "—",
                    mono: true
                )
                RowDivider(inset: 14)
                factRow(
                    L10n.t("ios_agent_subagent_info_steps", "Steps"),
                    value: "\(run.stepCount)",
                    mono: true
                )
            }
        }
    }

    private func factRow(_ label: String, value: String, mono: Bool = false) -> some View {
        HStack(spacing: 12) {
            Text(verbatim: label)
                .raftFont(.grotesk(RaftFont.medium, 14.5, relativeTo: .subheadline))
                .foregroundStyle(Color.raftTextTertiary)
            Spacer(minLength: 8)
            Text(verbatim: value)
                .font(mono ? .custom(RaftFont.mono, size: 13.5, relativeTo: .subheadline) : RaftFont.callout.font)
                .foregroundStyle(Color.raftTextPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
    }

    private func timelineCard(_ run: AgentSubagentRun, now: Date) -> some View {
        let filtered = run.entries.filter { $0.kind != "freshness_hold" }
        let steps = AgentStep.steps(filtered)
        return VStack(alignment: .leading, spacing: 0) {
            AgentSectionHeader(title: L10n.t("ios_agent_section_activity", "Activity"))
            RaftGroupCard {
                if steps.isEmpty {
                    AgentCardNote(text: L10n.t("ios_agent_row_activity_none", "No recent activity"))
                } else {
                    ForEach(Array(steps.enumerated()), id: \.element.id) { idx, step in
                        AgentStepRow(
                            step: step,
                            current: idx == steps.count - 1 && run.status.isRunning,
                            last: idx == steps.count - 1,
                            now: now
                        )
                    }
                }
            }
        }
    }

    private func stopSubagent(taskId: String) {
        warningTick += 1
        let compName = agent.flatMap { store.computerName(for: $0) } ?? L10n.t("ios_agent_info_computer", "Computer")
        let agentName = agent?.visibleName ?? ""
        Task {
            do {
                let outcome = try await advStore.interruptSubagent(agentId: agentId, taskId: taskId)
                switch outcome {
                case .interrupted:
                    model.showToast(.success(L10n.t("ios_agent_subagent_toast_stopped", "Stopped sub-agent")))
                case .notRunning:
                    model.showToast(L10n.t("ios_agent_subagent_toast_not_running", "Sub-agent already finished"))
                case .unsupported:
                    model.showToast(.failure(L10n.t("ios_agent_subagent_toast_unsupported", "Stopping sub-agents isn’t supported on this version.")))
                }
            } catch {
                if let api = error as? APIError {
                    let code = api.serverCode?.lowercased()
                    if code == "computer_upgrade_required" {
                        model.showToast(.failure(L10n.f(
                            "ios_agent_subagent_toast_upgrade",
                            "Update Raft on %1$@ to stop sub-agents.",
                            compName
                        )))
                        return
                    }
                    if code == "computer_offline" || code == "machine_offline" {
                        model.showToast(.failure(L10n.f(
                            "ios_agent_error_computer_offline",
                            "%1$@’s computer is offline",
                            agentName
                        )))
                        return
                    }
                    let base = L10n.t("ios_agent_subagent_toast_failed", "Couldn’t stop sub-agent. Try again.")
                    if let trace = api.traceId, !trace.isEmpty {
                        model.showToast(.failure("\(base) (\(L10n.f("ios_agent_trace_id", "Reference: %1$@", trace)))"))
                    } else {
                        model.showToast(.failure(base))
                    }
                    return
                }
                model.showToast(.failure(L10n.t("ios_agent_subagent_toast_failed", "Couldn’t stop sub-agent. Try again.")))
            }
        }
    }
}

struct SubagentStatusChip: View {
    let status: AgentSubagentStatus

    private var fill: Color {
        switch status {
        case .running: Color.raftHighlight
        case .done: Color(light: Color(hex: 0xDCFAC1), dark: Color(hex: 0x167641, alpha: 0.28))
        case .failed: Color.raftDangerBg
        case .ceiling: Color(light: Color(hex: 0xFFF3E6), dark: Color(hex: 0xF8A16F, alpha: 0.14))
        case .stopped, .ended: Color.raftFill
        }
    }

    private var foreground: Color {
        switch status {
        case .running: Color.raftInk
        case .done: Color.raftTextPrimary
        case .failed: Color.raftDanger
        case .ceiling: Color.raftWarning
        case .stopped, .ended: Color.raftTextSecondary
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            if status == .running {
                Circle()
                    .fill(Color.raftYellow)
                    .overlay(Circle().strokeBorder(Color.raftInk, lineWidth: 1))
                    .frame(width: 6, height: 6)
            }
            Text(verbatim: status.label)
                .raftFont(.grotesk(RaftFont.semibold, 11.5, relativeTo: .caption2))
                .foregroundStyle(foreground)
        }
        .padding(.horizontal, 7)
        .frame(minHeight: 20)
        .background(fill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay {
            if status == .running {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.raftInk, lineWidth: 1)
            }
        }
    }
}

private func formatDuration(_ seconds: TimeInterval) -> String {
    let total = Int(seconds.rounded())
    if total < 60 { return "\(total)s" }
    let mins = total / 60
    let secs = total % 60
    return secs == 0 ? "\(mins)m" : "\(mins)m \(secs)s"
}
