import SwiftUI

/// §19.6.6 (85b): pick people and agents of the server to add to the channel. Opened from an
/// `channel:add_member` action card (acard design §7.2) it comes prefilled: the card's people and
/// agents not yet in the channel are picked and marked "Suggested", and the add completes the card.
struct AddMembersSheet: View {
    let channelId: String
    /// The roster as the opener holds it: those already in show "In channel". Nil: read here
    /// (a card's sheet).
    let inChannel: [ChannelMember]?
    /// Opened from this action card.
    let card: (target: ActionCardSheetTarget, action: ChannelAddMemberCardAction, center: ActionCardCenter)?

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
    /// The roster read here (a card's sheet).
    @State private var roster: [ChannelMember]?
    @State private var rosterFailed = false
    /// The card's picks were made (once the roster and the people are in).
    @State private var prefilled = false

    init(channelId: String, inChannel: [ChannelMember]) {
        self.channelId = channelId
        self.inChannel = inChannel
        card = nil
    }

    /// The prefilled sheet of an `channel:add_member` card (§7.2).
    init(target: ActionCardSheetTarget, action: ChannelAddMemberCardAction, center: ActionCardCenter) {
        channelId = action.channelId
        inChannel = nil
        card = (target, action, center)
    }

    private var channelName: String { workspace.channelList.channel(id: channelId)?.name ?? "" }

    private var members: [ChannelMember]? { inChannel ?? roster }

    private var all: (people: [AddMemberCandidate], agents: [AddMemberCandidate]) {
        AddMemberCandidate.make(members: Array(workspace.directory.members.values), agents: Array(workspace.directory.agents.values), inChannel: members ?? [])
    }

    private var shown: (people: [AddMemberCandidate], agents: [AddMemberCandidate]) {
        AddMemberCandidate.make(members: Array(workspace.directory.members.values), agents: Array(workspace.directory.agents.values), inChannel: members ?? [], query: query)
    }

    /// The card's people and agents, as candidate ids.
    private var suggestedIds: Set<String> {
        guard let action = card?.action else { return [] }
        return Set(action.humans.map { "human:\($0)" } + action.agents.map { "agent:\($0)" })
    }

    var body: some View {
        let allCandidates = self.all
        let allList = allCandidates.people + allCandidates.agents
        let loading = members == nil
        let everyoneIn = !loading && !allList.isEmpty && allList.allSatisfy(\.inChannel)
        let byId = selected.isEmpty ? [:] : Dictionary(allList.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let selectedSet = Set(selected)
        let suggested = suggestedIds
        // M2b: every suggested person is in already, others could still be added.
        let suggestedAllIn = card != nil && !loading && !everyoneIn && !suggested.isEmpty
            && allList.filter { suggested.contains($0.id) }.allSatisfy(\.inChannel)
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    if suggestedAllIn {
                        AddMembersHint(text: L10n.f("ios_acard_addmem_suggested_already_in", "The suggested members are already in #%1$@. Select others to add.", channelName))
                            .padding(.top, 4)
                    }
                    if !selected.isEmpty { AddMemberChipsRow(selected: selected, candidatesById: byId, persona: persona, toggle: toggle).padding(.top, 2) }
                    if loading {
                        if rosterFailed {
                            Text(verbatim: L10n.t("ios_chmem_add_failed", "Couldn’t add members. Try again."))
                                .raftFont(.callout)
                                .foregroundStyle(Color.raftTextSecondary)
                                .multilineTextAlignment(.center)
                                .padding(.top, 56)
                                .padding(.horizontal, 32)
                        } else {
                            ProgressView()
                                .padding(.top, 56)
                        }
                    } else if everyoneIn {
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
                            group(groups.people, selectedSet: selectedSet, suggested: suggested)
                        }
                        if !groups.agents.isEmpty {
                            SectionHeader(title: L10n.t("ios_chmem_agents", "Agents"), top: 20)
                            group(groups.agents, selectedSet: selectedSet, suggested: suggested)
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
                VStack(spacing: 8) {
                    // A card's sheet down to none picked: what to do (§7.2).
                    if card != nil, selected.isEmpty, !loading, !everyoneIn, !suggestedAllIn {
                        Text(verbatim: L10n.t("ios_acard_addmem_select_hint", "Select at least one person or Agent to add."))
                            .raftFont(.footnote)
                            .foregroundStyle(Color.raftTextSecondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .accessibilityIdentifier("add-members-select-hint")
                    }
                    PrimaryButton(title: AddMembersStrings.cta(selected.count), isLoading: submitting) { submit() }
                        .disabled(selected.isEmpty)
                        .opacity(selected.isEmpty ? 0.5 : 1)
                }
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
            let directory = workspace.directory
            let people = Task { try? await directory.reloadPeople() }
            if inChannel == nil, roster == nil {
                do {
                    if let card {
                        roster = try await card.center.writes.channelMembers(channelId)
                    } else {
                        roster = try await workspace.channelMembers(channelId)
                    }
                } catch {
                    rosterFailed = true
                }
            }
            _ = await people.value
            loadingPeople = false
            prefill()
        }
    }

    // MARK: Pieces

    private func group(_ list: [AddMemberCandidate], selectedSet: Set<String>, suggested: Set<String>) -> some View {
        let lastIndex = list.count - 1
        return RaftGroupCard {
            LazyVStack(spacing: 0) {
                ForEach(Array(list.enumerated()), id: \.element.id) { index, candidate in
                    if index > 0 { RowDivider(inset: 58) }
                    AddMemberCandidateRow(
                        candidate: candidate,
                        isOn: selectedSet.contains(candidate.id),
                        suggested: !candidate.inChannel && suggested.contains(candidate.id),
                        persona: persona(candidate),
                        disabled: submitting,
                        toggle: { toggle(candidate) }
                    )
                    .environment(\.raftCardRowEdges, RaftCardRowEdges(top: index == 0, bottom: index == lastIndex))
                }
            }
        }
    }

    private func persona(_ candidate: AddMemberCandidate) -> Persona {
        workspace.directory.persona(type: candidate.kind == .agent ? "agent" : "user", id: candidate.memberId, name: candidate.name)
    }

    // MARK: Actions

    /// A card's sheet: its people and agents not in the channel yet, picked (§7.2).
    private func prefill() {
        guard card != nil, !prefilled, members != nil else { return }
        prefilled = true
        let both = all
        let available = Set((both.people + both.agents).filter { !$0.inChannel }.map(\.id))
        guard let action = card?.action else { return }
        let picks = (action.humans.map { "human:\($0)" } + action.agents.map { "agent:\($0)" }).filter { available.contains($0) }
        selected = picks
    }

    private func toggle(_ candidate: AddMemberCandidate) {
        guard !candidate.inChannel, !submitting else { return }
        withAnimation(.snappy(duration: 0.2)) {
            if let index = selected.firstIndex(of: candidate.id) {
                selected.remove(at: index)
            } else {
                selected.append(candidate.id)
            }
        }
        if card != nil { QuestionHaptic.play(.selection) }
    }

    private func submit() {
        guard !selected.isEmpty, !submitting else { return }
        let both = all
        let byId = Dictionary((both.people + both.agents).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let picked = selected.compactMap { byId[$0] }
        let userIds = picked.filter { $0.kind == .human }.map(\.memberId)
        let agentIds = picked.filter { $0.kind == .agent }.map(\.memberId)
        if let card {
            submitCard(card, userIds: userIds, agentIds: agentIds)
            return
        }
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

    /// The card's add: the batch with the card's fields, then mark-executed with the ids sent
    /// (the web's rule: they are all members now), then the sheet closes (§7.2, §8).
    private func submitCard(_ card: (target: ActionCardSheetTarget, action: ChannelAddMemberCardAction, center: ActionCardCenter), userIds: [String], agentIds: [String]) {
        let center = card.center
        guard center.beginSubmit(card.target) else { return }
        let context = center.writeContext(card.target)
        let name = channelName
        submitting = true
        Task {
            do {
                let request = ChannelMemberBatchRequest(
                    userIds: userIds,
                    agentIds: agentIds,
                    actionCardMessageId: context.messageId,
                    actionCardConfirmationVersion: context.confirmationVersion
                )
                let result = try await center.writes.addMembers(channelId, request)
                let toast: RaftToastItem = result.addedCount == 0
                    ? .success(L10n.f("ios_acard_addmem_already_in", "Everyone was already in #%1$@", name))
                    : .success(ChannelAddOutcome.all(result.addedCount).message(channelName: name))
                await center.finish(
                    card.target,
                    context: context,
                    outcome: .channelMembers(channelId: channelId, channelName: name, humanIds: userIds, agentIds: agentIds),
                    success: toast
                )
                submitting = false
                dismiss()
            } catch {
                submitting = false
                center.endSubmit(card.target)
                guard center.refused(error, target: card.target) == .notCard else { return }
                errorTick += 1
                if let api = error as? APIError, api.status == 409, api.serverCode == "channel_archived" {
                    archivedAlert = true
                } else if let api = error as? APIError, api.status == 403 {
                    app.showToast(.failure(name.isEmpty
                        ? L10n.t("ios_acard_err_add_members_forbidden_generic", "You don’t have permission to add members to this channel.")
                        : L10n.f("ios_acard_err_add_members_forbidden", "You don’t have permission to add members to #%1$@.", name)))
                } else if let store = error as? StoreError {
                    app.showToast(.failure(store.errorDescription ?? ErrorText.describe(store)))
                } else {
                    app.showToast(.failure(L10n.t("ios_chmem_add_failed", "Couldn’t add members. Try again.")))
                }
            }
        }
    }
}

// MARK: Shared pieces (Add members, a card's Initial members)

/// The picked people and agents above the list: tap one to drop it.
struct AddMemberChipsRow: View {
    let selected: [String]
    let candidatesById: [String: AddMemberCandidate]
    let persona: (AddMemberCandidate) -> Persona
    let toggle: (AddMemberCandidate) -> Void

    var body: some View {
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
}

/// One person or agent to pick: avatar, name, Agent tag, "Suggested" (a card's pick), and the
/// select box ("In channel" instead when already there).
struct AddMemberCandidateRow: View {
    let candidate: AddMemberCandidate
    let isOn: Bool
    var suggested = false
    let persona: Persona
    var disabled = false
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 12) {
                AvatarView(persona: persona, size: .row, showsPresence: candidate.kind == .agent, ringColor: .raftCard)
                    .opacity(candidate.inChannel ? 0.5 : 1)
                Text(verbatim: candidate.name)
                    .raftFont(.rowTitleMedium)
                    .foregroundStyle(candidate.inChannel ? Color.raftTextTertiary : Color.raftTextPrimary)
                    .lineLimit(1)
                if candidate.kind == .agent { MemberRoleTag(badge: .agent) }
                if suggested { CreateAgentTagChip(text: L10n.t("ios_acard_suggested_badge", "Suggested"), style: .suggested) }
                Spacer(minLength: 8)
                if candidate.inChannel {
                    Text(verbatim: L10n.t("ios_chmem_in_channel", "In channel"))
                        .raftFont(.footnote)
                        .foregroundStyle(Color.raftTextTertiary)
                } else {
                    AddMemberSelectBox(isOn: isOn)
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .disabled(candidate.inChannel || disabled)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spokenName))
        .accessibilityValue(Text(verbatim: candidate.inChannel ? L10n.t("ios_chmem_in_channel", "In channel") : ""))
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("add-member-\(candidate.id)")
    }

    private var spokenName: String {
        var parts = [candidate.name]
        if candidate.kind == .agent { parts.append(L10n.t("member_label_agent", "Agent")) }
        if suggested { parts.append(L10n.t("ios_acard_suggested_badge", "Suggested")) }
        return parts.joined(separator: ", ")
    }
}

/// The 22×22 r5 select box: empty with a tertiary ring, or yellow with an ink ring and a check.
struct AddMemberSelectBox: View {
    let isOn: Bool
    /// Unticked with an ink ring (a sensitive suggestion, acard §5.2).
    var strongRing = false

    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 22

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        shape
            .fill(isOn ? Color.raftYellow : Color.clear)
            .overlay(shape.strokeBorder(isOn || strongRing ? Color.raftInk : Color.raftTextTertiary, lineWidth: RaftLine.ink))
            .overlay {
                if isOn {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Color.raftInk)
                }
            }
            .frame(width: min(side, 30), height: min(side, 30))
            .accessibilityHidden(true)
    }
}

/// A note under the search field (M2b): circle-i, SF 14/19, on the card fill.
struct AddMembersHint: View {
    let text: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 15))
                .foregroundStyle(Color.raftTextTertiary)
                .accessibilityHidden(true)
            Text(verbatim: text)
                .font(.system(.subheadline))
                .foregroundStyle(Color.raftTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.raftCard, in: shape)
        .overlay(shape.strokeBorder(Color.raftInk.opacity(0.08), lineWidth: 0.5))
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("add-members-suggested-in")
    }
}
