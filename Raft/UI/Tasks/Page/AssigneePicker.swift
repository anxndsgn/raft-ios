import SwiftUI

/// What the single-select picker hands back (42d). The caller maps it to a write: `.me` →
/// `claim`, `.unassigned` → `unclaim` when I hold it (else `assign(nil)`), `.actor` → `assign`
/// (`TaskAssigneeWrite.make`).
enum AssigneeChoice: Hashable, Sendable {
    case me
    case unassigned
    case actor(TaskActor)
}

/// The Assignee sheet (42d): Assign to me / Unassigned, People A–Z, Agents A–Z, search.
/// `.single` sets a task's assignee (task page): a tap sends at once and the sheet closes when
/// `onPick` answers true (it stays after a 409, with the ticks refreshed). `.multi` picks the
/// filter bar's Assignee values (§15.12 §7): no "Assign to me", Unassigned first as a toggle,
/// the glass Done at the bottom closes. `.creators` picks its Creator values: people and agents
/// in one A–Z list, no Unassigned.
struct AssigneePicker: View {
    enum Mode {
        /// `onPick` sends the write; true closes the sheet.
        case single(current: TaskActor?, onPick: @MainActor (AssigneeChoice) async -> Bool)
        case multi(selection: Binding<Set<AssigneeFilter>>)
        case creators(selection: Binding<Set<AssigneeFilter>>)
    }

    /// The channel whose members are offered; nil = everyone on the server (the Tasks filter).
    let channelId: String?
    let mode: Mode

    @Environment(AppModel.self) private var app
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss

    private enum Phase: Equatable {
        case loading
        case loaded
        case failed
    }

    /// One person or agent in the list.
    struct Candidate: Identifiable, Hashable {
        var actor: TaskActor
        var name: String
        var persona: Persona
        var id: String { "\(actor.type):\(actor.id)" }
        var isAgent: Bool { actor.isAgent }
    }

    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var phase: Phase = .loading
    @State private var people: [Candidate] = []
    @State private var agents: [Candidate] = []
    @State private var isRetrying = false
    /// The row whose write is on its way (single mode): the list takes no taps meanwhile.
    @State private var sendingId: String?
    @State private var showsSkeleton = false

    private static let meId = "me"
    private static let unassignedId = "unassigned"

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isSingle: Bool { if case .single = mode { true } else { false } }
    private var isCreators: Bool { if case .creators = mode { true } else { false } }

    private var searchPrompt: String {
        switch mode {
        case .single: L10n.t("ios_task_picker_search", "Search people and agents")
        case .multi: TaskFilterStrings.searchAssignees
        case .creators: TaskFilterStrings.searchCreators
        }
    }

    private var title: String {
        isCreators ? TaskFilterKind.creator.title : L10n.t("ios_task_fact_assignee", "Assignee")
    }

    private var current: TaskActor? {
        if case .single(let current, _) = mode { return current }
        return nil
    }

    private var me: TaskActor { TaskActor(type: "user", id: workspace.currentUserId) }

    private func matches(_ candidate: Candidate) -> Bool {
        trimmed.isEmpty || candidate.name.localizedStandardContains(trimmed)
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        content
                        Color.clear.frame(height: 24)
                    }
                }
                .scrollDismissesKeyboard(.immediately)
                .onChange(of: phase) { _, phase in
                    guard phase == .loaded, let target = currentRowId else { return }
                    Task {
                        try? await Task.sleep(for: .milliseconds(100))
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
            }
            .allowsHitTesting(sendingId == nil)
            .background(Color.raftCanvasWarm.ignoresSafeArea())
            .toolbar {
                if isSingle {
                    ToolbarItem(placement: .confirmationAction) {
                        Button {
                            dismiss()
                        } label: {
                            Label(L10n.t("ios_common_done", "Done"), systemImage: "checkmark")
                        }
                        .tint(.raftPink)
                        .accessibilityIdentifier("assignee-done")
                    }
                }
            }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                // A filter sheet closes with the glass Done at the bottom (as Channel's).
                if !isSingle {
                    PrimaryButton(title: TaskListStrings.done) { dismiss() }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .accessibilityIdentifier("assignee-done")
                }
            }
            .safeAreaBar(edge: .top, spacing: 0) {
                SearchHeader(
                    text: $query,
                    prompt: searchPrompt,
                    focus: $searchFocused,
                    submit: {},
                    close: {
                        query = ""
                        searchFocused = false
                    },
                    closeWhileFocused: true
                )
                .padding(.bottom, 12)
            }
            .raftNavigationTitle(title, barButtons: true)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.raftCanvasWarm)
        .modifier(RaftToastOverlay())
        .task { await load() }
        .task(id: phase) {
            showsSkeleton = false
            guard phase == .loading else { return }
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { showsSkeleton = true }
        }
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        let shownPeople = people.filter(matches)
        let shownAgents = agents.filter(matches)
        let showsFixed = trimmed.isEmpty && !isCreators
        if showsFixed {
            RaftGroupCard {
                if isSingle, !TaskAssigneeWrite.same(current, me) {
                    fixedRow(id: Self.meId, title: TaskStrings.assignToMe, choice: .me) {
                        AvatarView(persona: myPersona, size: .row, ringColor: .raftCard)
                    }
                    RowDivider(inset: 58)
                }
                fixedRow(id: Self.unassignedId, title: TaskStrings.unassigned, choice: .unassigned) {
                    Image(systemName: "person.crop.circle.badge.xmark")
                        .font(.system(size: 20))
                        .foregroundStyle(Color.raftTextTertiary)
                        .frame(width: 32, height: 32)
                }
            }
            .padding(.top, 4)
        }
        switch phase {
        case .loading:
            if showsSkeleton {
                SectionHeader(title: L10n.t("ios_task_picker_people", "People"), top: 20)
                RaftGroupCard { PersonSkeletonRows() }
            }
        case .failed:
            RaftGroupCard {
                SearchRetryRow(title: L10n.t("ios_new_message_load_failed", "Couldn’t load people."), isRetrying: isRetrying) { retry() }
            }
            .padding(.top, 20)
        case .loaded:
            if shownPeople.isEmpty && shownAgents.isEmpty && !showsFixed {
                Text(verbatim: L10n.t("ios_task_no_matches", "No matches"))
                    .raftFont(.callout)
                    .foregroundStyle(Color.raftTextTertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 32)
                    .accessibilityIdentifier("assignee-no-matches")
            }
            if isCreators {
                // Creators: people and agents together, A–Z.
                let everyone = Self.sorted(shownPeople + shownAgents)
                if !everyone.isEmpty {
                    group(everyone)
                        .padding(.top, 4)
                }
            } else {
                if !shownPeople.isEmpty {
                    SectionHeader(title: L10n.t("ios_task_picker_people", "People"), count: shownPeople.count, top: showsFixed ? 20 : 4)
                    group(shownPeople)
                }
                if !shownAgents.isEmpty {
                    SectionHeader(title: L10n.t("ios_task_picker_agents", "Agents"), count: shownAgents.count, top: 20)
                    group(shownAgents)
                }
            }
        }
    }

    private func group(_ list: [Candidate]) -> some View {
        RaftGroupCard {
            LazyVStack(spacing: 0) {
                ForEach(Array(list.enumerated()), id: \.element.id) { index, candidate in
                    if index > 0 { RowDivider(inset: 58) }
                    candidateRow(candidate)
                }
            }
        }
    }

    private var myPersona: Persona {
        let user = app.session.user
        return workspace.directory.persona(type: "user", id: workspace.currentUserId, name: user?.displayName ?? user?.name, avatarURL: user?.avatarUrl)
    }

    // MARK: Rows

    private func fixedRow<Icon: View>(id: String, title: String, choice: AssigneeChoice, @ViewBuilder icon: () -> Icon) -> some View {
        let selected = isSelected(fixed: choice)
        let tile = icon()
        return Button {
            tap(choice, rowId: id)
        } label: {
            PickerRow(selected: selected, sending: sendingId == id) {
                tile
            } title: {
                Text(verbatim: title)
                    .raftFont(.rowTitle)
                    .foregroundStyle(Color.raftTextPrimary)
            }
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("assignee-\(id)")
        .id(id)
    }

    private func candidateRow(_ candidate: Candidate) -> some View {
        let selected = isSelected(candidate)
        let isMe = !candidate.isAgent && candidate.actor.id == workspace.currentUserId
        return Button {
            tap(isMe && isSingle ? .me : .actor(candidate.actor), rowId: candidate.id, candidate: candidate)
        } label: {
            PickerRow(selected: selected, sending: sendingId == candidate.id) {
                AvatarView(persona: candidate.persona, size: .row, showsPresence: candidate.isAgent, ringColor: selected ? .raftHighlight : .raftCard)
            } title: {
                HStack(spacing: 6) {
                    Text(verbatim: isMe ? L10n.withYouSuffix(candidate.name) : candidate.name)
                        .raftFont(.rowTitle)
                        .foregroundStyle(Color.raftTextPrimary)
                        .lineLimit(1)
                    if candidate.isAgent { PersonAgentTag() }
                }
            }
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("assignee-\(candidate.id)")
        .id(candidate.id)
    }

    // MARK: Selection

    private func isSelected(fixed choice: AssigneeChoice) -> Bool {
        switch mode {
        case .single(let current, _):
            if case .unassigned = choice { return current == nil }
            return false
        case .multi(let selection), .creators(let selection):
            if case .unassigned = choice { return selection.wrappedValue.contains(.unassigned) }
            return false
        }
    }

    private func isSelected(_ candidate: Candidate) -> Bool {
        switch mode {
        case .single(let current, _):
            return TaskAssigneeWrite.same(current, candidate.actor)
        case .multi(let selection), .creators(let selection):
            return selection.wrappedValue.contains(Self.filter(candidate.actor))
        }
    }

    /// The row the list opens on: the current assignee (single), else the first selected.
    private var currentRowId: String? {
        switch mode {
        case .single(let current, _):
            guard let current else { return Self.unassignedId }
            return "\(current.isAgent ? "agent" : "user"):\(current.id)"
        case .multi(let selection), .creators(let selection):
            let all = isCreators ? Self.sorted(people + agents) : people + agents
            return all.first { selection.wrappedValue.contains(Self.filter($0.actor)) }?.id
        }
    }

    static func filter(_ actor: TaskActor) -> AssigneeFilter {
        actor.isAgent ? .agent(actor.id) : .user(actor.id)
    }

    private func tap(_ choice: AssigneeChoice, rowId: String, candidate: Candidate? = nil) {
        switch mode {
        case .single(_, let onPick):
            guard sendingId == nil else { return }
            searchFocused = false
            sendingId = rowId
            Task {
                let close = await onPick(choice)
                sendingId = nil
                if close { dismiss() }
            }
        case .multi(let selection), .creators(let selection):
            let value: AssigneeFilter
            switch choice {
            case .unassigned: value = .unassigned
            case .me: value = .user(workspace.currentUserId)
            case .actor(let actor): value = Self.filter(actor)
            }
            if selection.wrappedValue.contains(value) {
                selection.wrappedValue.remove(value)
            } else {
                selection.wrappedValue.insert(value)
            }
        }
    }

    // MARK: Loading

    /// The channel's roster (`GET channels/:id/members`, as Members uses), or everyone on the
    /// server from the directory when there is no channel.
    private func load() async {
        if let channelId {
            do {
                let members = try await workspace.channelMembers(channelId)
                apply(members: members)
                phase = .loaded
            } catch {
                phase = .failed
            }
        } else {
            if workspace.directory.hasPeople { applyDirectory(); phase = .loaded }
            do {
                try await workspace.directory.reloadPeople()
                applyDirectory()
                phase = .loaded
            } catch {
                if !workspace.directory.hasPeople { phase = .failed }
            }
        }
    }

    private func retry() {
        guard !isRetrying else { return }
        isRetrying = true
        Task {
            await load()
            isRetrying = false
        }
    }

    private func apply(members: [ChannelMember]) {
        let directory = workspace.directory
        var humans: [Candidate] = []
        var bots: [Candidate] = []
        for member in members {
            if member.kind == .agent {
                let persona = directory.persona(type: "agent", id: member.id, name: member.visibleName, avatarURL: member.avatarUrl)
                bots.append(Candidate(actor: TaskActor(type: "agent", id: member.id, name: persona.name), name: persona.name, persona: persona))
            } else {
                let persona = directory.persona(type: "user", id: member.id, name: member.visibleName, avatarURL: member.avatarUrl)
                humans.append(Candidate(actor: TaskActor(type: "user", id: member.id, name: persona.name), name: persona.name, persona: persona))
            }
        }
        people = Self.sorted(humans)
        agents = Self.sorted(bots)
    }

    private func applyDirectory() {
        let directory = workspace.directory
        people = Self.sorted(directory.members.values.map { member in
            let persona = directory.persona(type: "user", id: member.userId, name: member.displayName ?? member.name, avatarURL: member.avatarUrl)
            return Candidate(actor: TaskActor(type: "user", id: member.userId, name: persona.name), name: persona.name, persona: persona)
        })
        agents = Self.sorted(directory.agents.values.filter { !$0.isDeleted }.map { agent in
            let persona = directory.persona(type: "agent", id: agent.id, name: agent.visibleName)
            return Candidate(actor: TaskActor(type: "agent", id: agent.id, name: persona.name), name: persona.name, persona: persona)
        })
    }

    /// A–Z by name (case and diacritics folded), duplicates dropped.
    static func sorted(_ list: [Candidate]) -> [Candidate] {
        var seen: Set<String> = []
        return list
            .filter { seen.insert($0.id).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// A picker row (§2.13): 32 tile, name in rowTitle, 56 high; the selected one on `raftHighlight`
/// with a 17pt semibold check; a spinner while its write is on its way.
private struct PickerRow<Icon: View, Title: View>: View {
    let selected: Bool
    var sending = false
    @ViewBuilder var icon: () -> Icon
    @ViewBuilder var title: () -> Title

    var body: some View {
        HStack(spacing: 12) {
            icon()
                .accessibilityHidden(true)
            title()
            Spacer(minLength: 8)
            if sending {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 17, height: 17)
            } else if selected {
                Image(systemName: "checkmark")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.raftTextPrimary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minHeight: 56)
        .background(selected ? Color.raftHighlight : Color.clear)
        .contentShape(Rectangle())
    }
}
