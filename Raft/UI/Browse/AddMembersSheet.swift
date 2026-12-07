import SwiftUI

/// §19.6.6 (85b): pick people and agents of the server to add to the channel.
struct AddMembersSheet: View {
    let channelId: String
    /// The roster as the opener holds it: those already in show "In channel".
    let inChannel: [ChannelMember]

    @Environment(AppModel.self) private var app
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    /// Selected candidate ids (`kind:id`), in the order picked (the chips' order).
    @State private var selected: [String] = []
    @State private var submitting = false
    @State private var archivedAlert = false
    @State private var successTick = 0
    @State private var errorTick = 0
    @State private var loadingPeople = false

    private var channelName: String { workspace.channelList.channel(id: channelId)?.name ?? "" }

    private var all: (people: [AddMemberCandidate], agents: [AddMemberCandidate]) {
        AddMemberCandidate.make(members: Array(workspace.directory.members.values), agents: Array(workspace.directory.agents.values), inChannel: inChannel)
    }

    private var shown: (people: [AddMemberCandidate], agents: [AddMemberCandidate]) {
        AddMemberCandidate.make(members: Array(workspace.directory.members.values), agents: Array(workspace.directory.agents.values), inChannel: inChannel, query: query)
    }

    var body: some View {
        let allCandidates = self.all
        let allList = allCandidates.people + allCandidates.agents
        let everyoneIn = !allList.isEmpty && allList.allSatisfy(\.inChannel)
        let byId = selected.isEmpty ? [:] : Dictionary(allList.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let selectedSet = Set(selected)
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    if !selected.isEmpty { chips(candidatesById: byId).padding(.top, 2) }
                    if everyoneIn {
                        EmptyStateView(title: L10n.t("ios_chmem_all_added", "Everyone’s already in this channel"), top: 56) {
                            AllReadSticker()
                        }
                    } else {
                        let groups = query.isEmpty ? allCandidates : shown
                        if groups.people.isEmpty, groups.agents.isEmpty, !query.isEmpty {
                            Text(verbatim: L10n.f("ios_chmem_no_match", "No members match “%1$@”", query.trimmingCharacters(in: .whitespacesAndNewlines)))
                                .raftFont(.callout)
                                .foregroundStyle(Color.raftTextSecondary)
                                .multilineTextAlignment(.center)
                                .padding(.top, 40)
                                .padding(.horizontal, 32)
                        }
                        if !groups.people.isEmpty {
                            SectionHeader(title: L10n.t("ios_chmem_people", "People"), top: 14)
                            group(groups.people, selectedSet: selectedSet)
                        }
                        if !groups.agents.isEmpty {
                            SectionHeader(title: L10n.t("ios_chmem_agents", "Agents"), top: 20)
                            group(groups.agents, selectedSet: selectedSet)
                        }
                    }
                    Color.clear.frame(height: 120)
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .background(Color.raftCanvasWarm.ignoresSafeArea())
            .safeAreaBar(edge: .top, spacing: 0) {
                SearchHeader(
                    text: $query,
                    prompt: L10n.t("ios_chmem_add_search", "Search people and Agents"),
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
            .safeAreaInset(edge: .bottom, spacing: 0) {
                PrimaryButton(title: AddMembersStrings.cta(selected.count), isLoading: submitting) { submit() }
                    .disabled(selected.isEmpty)
                    .opacity(selected.isEmpty ? 0.5 : 1)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                    .padding(.top, 24)
                    .background(alignment: .bottom) {
                        LinearGradient(colors: [Color.raftCanvasWarm.opacity(0), Color.raftCanvasWarm], startPoint: .top, endPoint: .center)
                            .frame(height: 150)
                            .allowsHitTesting(false)
                            .ignoresSafeArea()
                    }
                    .accessibilityIdentifier("add-members-submit")
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("common_cancel", "Cancel")) { dismiss() }
                        .disabled(submitting)
                        .accessibilityIdentifier("add-members-cancel")
                }
            }
            .raftNavigationTitle(L10n.t("ios_chmem_add_title", "Add members"), barButtons: true)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.raftCanvasWarm)
        .interactiveDismissDisabled(submitting)
        .modifier(RaftToastOverlay())
        .sensoryFeedback(.success, trigger: successTick)
        .sensoryFeedback(.error, trigger: errorTick)
        .alert(
            Text(verbatim: L10n.t("ios_chedit_archived_title", "This channel is archived")),
            isPresented: $archivedAlert
        ) {
            Button(L10n.t("common_ok", "OK")) {
                Task { await workspace.refreshChannel(channelId) }
                dismiss()
            }
        } message: {
            Text(verbatim: L10n.f("ios_chedit_archived_message", "Your changes weren’t saved. Ask an admin to unarchive #%1$@ first.", channelName))
        }
        .task {
            // The server's people and agents, fresh (someone may have joined since launch).
            guard !loadingPeople else { return }
            loadingPeople = true
            try? await workspace.directory.reloadPeople()
            loadingPeople = false
        }
    }

    // MARK: Pieces

    private func chips(candidatesById: [String: AddMemberCandidate]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(selected, id: \.self) { id in
                    if let candidate = candidatesById[id] {
                        Button {
                            toggle(candidate)
                        } label: {
                            HStack(spacing: 6) {
                                AvatarView(persona: persona(candidate), size: .xs)
                                Text(verbatim: candidate.name)
                                    .font(.custom(RaftFont.medium, size: 14, relativeTo: .subheadline))
                                    .foregroundStyle(Color.raftTextPrimary)
                                    .lineLimit(1)
                                Image(systemName: "xmark")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color.raftTextSecondary)
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 32)
                            .background(Color.raftCard, in: .rect(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.raftHairline, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: L10n.f("ios_chmem_deselect_a11y", "Deselect %1$@", candidate.name)))
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
        .scrollIndicators(.hidden)
    }

    private func group(_ list: [AddMemberCandidate], selectedSet: Set<String>) -> some View {
        let lastIndex = list.count - 1
        return RaftGroupCard {
            LazyVStack(spacing: 0) {
                ForEach(Array(list.enumerated()), id: \.element.id) { index, candidate in
                    if index > 0 { RowDivider(inset: 58) }
                    candidateRow(candidate, isOn: selectedSet.contains(candidate.id))
                        .environment(\.raftCardRowEdges, RaftCardRowEdges(top: index == 0, bottom: index == lastIndex))
                }
            }
        }
    }

    private func candidateRow(_ candidate: AddMemberCandidate, isOn: Bool) -> some View {
        Button {
            toggle(candidate)
        } label: {
            HStack(spacing: 12) {
                AvatarView(persona: persona(candidate), size: .row, showsPresence: candidate.kind == .agent, ringColor: .raftCard)
                    .opacity(candidate.inChannel ? 0.5 : 1)
                Text(verbatim: candidate.name)
                    .raftFont(.rowTitleMedium)
                    .foregroundStyle(candidate.inChannel ? Color.raftTextTertiary : Color.raftTextPrimary)
                    .lineLimit(1)
                if candidate.kind == .agent { MemberRoleTag(badge: .agent) }
                Spacer(minLength: 8)
                if candidate.inChannel {
                    Text(verbatim: L10n.t("ios_chmem_in_channel", "In channel"))
                        .raftFont(.footnote)
                        .foregroundStyle(Color.raftTextTertiary)
                } else {
                    SelectBox(isOn: isOn)
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .disabled(candidate.inChannel || submitting)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: candidate.kind == .agent ? "\(candidate.name), \(L10n.t("member_label_agent", "Agent"))" : candidate.name))
        .accessibilityValue(Text(verbatim: candidate.inChannel ? L10n.t("ios_chmem_in_channel", "In channel") : ""))
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("add-member-\(candidate.id)")
    }

    private func persona(_ candidate: AddMemberCandidate) -> Persona {
        workspace.directory.persona(type: candidate.kind == .agent ? "agent" : "user", id: candidate.memberId, name: candidate.name)
    }

    // MARK: Actions

    private func toggle(_ candidate: AddMemberCandidate) {
        guard !candidate.inChannel, !submitting else { return }
        withAnimation(.snappy(duration: 0.2)) {
            if let index = selected.firstIndex(of: candidate.id) {
                selected.remove(at: index)
            } else {
                selected.append(candidate.id)
            }
        }
    }

    private func submit() {
        guard !selected.isEmpty, !submitting else { return }
        let both = all
        let byId = Dictionary((both.people + both.agents).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let picked = selected.compactMap { byId[$0] }
        let userIds = picked.filter { $0.kind == .human }.map(\.memberId)
        let agentIds = picked.filter { $0.kind == .agent }.map(\.memberId)
        submitting = true
        Task {
            do {
                let result = try await workspace.addChannelMembers(channelId, userIds: userIds, agentIds: agentIds)
                submitting = false
                let outcome = ChannelAddOutcome(added: result.addedCount, requested: picked.count)
                switch outcome {
                case .none:
                    errorTick += 1
                    app.showToast(.failure(outcome.message(channelName: channelName)))
                case .all:
                    successTick += 1
                    dismiss()
                    app.showToast(.success(outcome.message(channelName: channelName)))
                case .some:
                    dismiss()
                    app.showToast(.failure(outcome.message(channelName: channelName)))
                }
            } catch {
                submitting = false
                errorTick += 1
                if let api = error as? APIError, api.status == 409, api.serverCode == "channel_archived" {
                    archivedAlert = true
                } else {
                    app.showToast(.failure(L10n.t("ios_chmem_add_failed", "Couldn’t add members. Try again.")))
                }
            }
        }
    }
}

/// The 22×22 r5 select box: empty with a tertiary ring, or yellow with an ink ring and a check.
private struct SelectBox: View {
    let isOn: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        shape
            .fill(isOn ? Color.raftYellow : Color.clear)
            .overlay(shape.strokeBorder(isOn ? Color.raftInk : Color.raftTextTertiary, lineWidth: RaftLine.ink))
            .overlay {
                if isOn {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Color.raftInk)
                }
            }
            .frame(width: 22, height: 22)
            .accessibilityHidden(true)
    }
}
