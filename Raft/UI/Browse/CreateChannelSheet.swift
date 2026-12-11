import SwiftUI

/// A `channel:create` action card's sheet (acard design §6.2): the card's name, description,
/// visibility and first members, prefilled and editable. Create makes the channel, then marks
/// the card executed; the conversation stays where it is.
struct CreateChannelSheet: View {
    let target: ActionCardSheetTarget
    let center: ActionCardCenter

    @Environment(AppModel.self) private var app
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ChannelCreateDraft
    @State private var submitting = false
    @State private var confirmingDiscard = false
    @State private var picking = false
    /// A refusal shown under its field until that field changes.
    @State private var serverNameProblem: ChannelCreateNameProblem?
    @State private var serverFailure: ChannelEditFailure?
    @State private var errorTick = 0
    @FocusState private var nameFocused: Bool
    @FocusState private var descriptionFocused: Bool

    init(target: ActionCardSheetTarget, action: ChannelCreateCardAction, center: ActionCardCenter) {
        self.target = target
        self.center = center
        _draft = State(initialValue: ChannelCreateDraft(action))
    }

    /// Checked from the start: a card may hold a name the route refuses (C2b).
    private var nameError: String? {
        draft.nameProblem?.message ?? serverNameProblem?.message ?? serverFailure?.nameMessage
    }

    private var descriptionError: String? {
        if draft.descriptionTooLong { return ChannelEditStrings.descriptionTooLong }
        return serverFailure?.descriptionMessage
    }

    private var canCreate: Bool { draft.canCreate && !submitting }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    nameField
                    descriptionField.padding(.top, 20)
                    visibilityField.padding(.top, 20)
                    membersField.padding(.top, 20)
                }
                .padding(.top, 16)
                .padding(.bottom, 32)
                .disabled(submitting)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.raftCanvas.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("common_cancel", "Cancel")) { cancel() }
                        .disabled(submitting)
                        .accessibilityIdentifier("create-channel-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    if submitting {
                        ProgressView()
                            .tint(Color.raftInk)
                            .accessibilityLabel(Text(verbatim: L10n.t("ios_chcreate_creating", "Creating…")))
                    } else {
                        Button(action: submit) {
                            Text(verbatim: L10n.t("ios_task_create", "Create"))
                                .font(.custom(RaftFont.semibold, size: 17, relativeTo: .body))
                                .foregroundStyle(canCreate ? Color.raftInk : Color.raftTextDisabled)
                        }
                        .modifier(CardCreateButtonChrome(fromCard: true, enabled: canCreate))
                        .foregroundStyle(canCreate ? Color.raftInk : Color.raftTextDisabled)
                        .disabled(!canCreate)
                        .accessibilityIdentifier("create-channel-create")
                    }
                }
            }
            .raftNavigationTitle(L10n.t("ios_chcreate_title", "Create channel"), barButtons: true)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.raftCanvas)
        .interactiveDismissDisabled(draft.isDirty || submitting)
        .modifier(RaftToastOverlay())
        .sensoryFeedback(.error, trigger: errorTick)
        .confirmationDialog(
            Text(verbatim: L10n.t("ios_task_discard", "Discard changes?")),
            isPresented: $confirmingDiscard,
            titleVisibility: .visible
        ) {
            Button(role: .destructive) { dismiss() } label: {
                Text(verbatim: L10n.t("ios_task_discard_confirm", "Discard"))
            }
            Button(role: .cancel) {} label: {
                Text(verbatim: L10n.t("ios_task_keep_editing", "Keep editing"))
            }
        }
        .sheet(isPresented: $picking) {
            InitialMembersPicker(userIds: $draft.userIds, agentIds: $draft.agentIds)
        }
        .onChange(of: draft.name) {
            serverNameProblem = nil
            if serverFailure?.nameMessage != nil { serverFailure = nil }
        }
        .onChange(of: draft.nameProblem) { old, new in
            // Valid → invalid: one error haptic, and VoiceOver reads it.
            if old == nil, let new { announce(new.message) }
        }
        .onChange(of: draft.description) {
            if serverFailure?.descriptionMessage != nil { serverFailure = nil }
        }
    }

    // MARK: Fields

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 0) {
            fieldLabel(L10n.t("ios_chedit_name", "Name"))
            HStack(spacing: 6) {
                Text(verbatim: "#")
                    .font(.custom(RaftFont.monoBold, size: 17, relativeTo: .body))
                    .foregroundStyle(Color.raftTextTertiary)
                    .accessibilityHidden(true)
                TextField(text: $draft.name) { Text(verbatim: "") }
                    .font(RaftFont.body.font)
                    .foregroundStyle(Color.raftTextPrimary)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .onSubmit { descriptionFocused = true }
                    .focused($nameFocused)
                    .accessibilityLabel(Text(verbatim: L10n.t("ios_chedit_name_a11y", "Channel name")))
                    .accessibilityValue(Text(verbatim: RaftField.accessibilityValue(text: draft.name, placeholder: "", masked: false, error: nameError)))
                    .accessibilityIdentifier("create-channel-name")
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
            .onTapGesture { nameFocused = true }
            .modifier(EditFieldChrome(error: nameError != nil, focused: nameFocused))
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let nameError {
                    ErrorLine(text: nameError).padding(.leading, -4)
                } else {
                    Text(verbatim: L10n.t("ios_chcreate_name_hint", "Up to 32 characters — letters, numbers, - or _"))
                        .raftFont(.footnote)
                        .foregroundStyle(Color.raftTextTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Text(verbatim: "\(draft.nameLength)/\(ChannelCreateNameProblem.maxLength)")
                    .font(.custom(RaftFont.mono, size: 12, relativeTo: .caption))
                    .foregroundStyle(draft.nameLength > ChannelCreateNameProblem.maxLength ? Color.raftDanger : Color.raftTextTertiary)
                    .accessibilityLabel(Text(verbatim: counterLabel(draft.nameLength, ChannelCreateNameProblem.maxLength)))
                    .accessibilityValue(Text(verbatim: nameError ?? ""))
            }
            .padding(.top, 6)
            .padding(.horizontal, 4)
        }
        .padding(.horizontal, 16)
    }

    private var descriptionField: some View {
        VStack(alignment: .leading, spacing: 0) {
            fieldLabel(L10n.t("ios_chedit_description", "Description"))
            TextField(text: $draft.description, axis: .vertical) {
                Text(verbatim: L10n.t("ios_chcreate_desc_placeholder", "Description (optional)"))
                    .foregroundStyle(Color.raftTextTertiary)
            }
            .lineLimit(3...10)
            .font(RaftFont.body.font)
            .foregroundStyle(Color.raftTextPrimary)
            .focused($descriptionFocused)
            .accessibilityLabel(Text(verbatim: L10n.t("ios_chedit_description", "Description")))
            .accessibilityValue(Text(verbatim: RaftField.accessibilityValue(text: draft.description, placeholder: "", masked: false, error: descriptionError)))
            .accessibilityIdentifier("create-channel-description")
            .padding(.horizontal, 14)
            .padding(.vertical, 14)
            .frame(minHeight: 96, alignment: .top)
            .contentShape(Rectangle())
            .onTapGesture { descriptionFocused = true }
            .modifier(EditFieldChrome(error: descriptionError != nil, focused: descriptionFocused))
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let descriptionError { ErrorLine(text: descriptionError).padding(.leading, -4) }
                Spacer(minLength: 8)
                Text(verbatim: "\(draft.descriptionLength)/\(ChannelCreateDraft.descriptionLimit)")
                    .font(.custom(RaftFont.mono, size: 12, relativeTo: .caption))
                    .foregroundStyle(draft.descriptionTooLong ? Color.raftDanger : Color.raftTextTertiary)
                    .accessibilityLabel(Text(verbatim: counterLabel(draft.descriptionLength, ChannelCreateDraft.descriptionLimit)))
            }
            .padding(.top, 6)
            .padding(.horizontal, 4)
        }
        .padding(.horizontal, 16)
    }

    private var visibilityField: some View {
        VStack(alignment: .leading, spacing: 0) {
            fieldLabel(L10n.t("ios_chcreate_visibility", "Visibility"))
                .padding(.horizontal, 16)
            RaftGroupCard {
                visibilityRow(.public, title: L10n.t("ios_chcreate_visibility_public", "Public"), detail: L10n.t("ios_chcreate_visibility_public_desc", "Anyone on this server can find and join."))
                RowDivider(inset: 48)
                visibilityRow(.private, title: L10n.t("ios_chcreate_visibility_private", "Private"), detail: L10n.t("ios_chcreate_visibility_private_desc", "Only invited members can see and join."))
            }
        }
    }

    private func visibilityRow(_ value: ChannelVisibility, title: String, detail: String) -> some View {
        let on = draft.visibility == value
        return Button {
            guard draft.visibility != value else { return }
            draft.visibility = value
            QuestionHaptic.play(.selection)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                ChannelVisibilityRadio(isOn: on)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: title)
                        .font(.custom(RaftFont.semibold, size: 16, relativeTo: .body))
                        .foregroundStyle(Color.raftTextPrimary)
                    Text(verbatim: detail)
                        .raftFont(.footnote)
                        .foregroundStyle(Color.raftTextTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title + ", " + detail))
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("create-channel-visibility-\(value.rawValue)")
    }

    private var membersField: some View {
        VStack(alignment: .leading, spacing: 0) {
            fieldLabel(L10n.t("ios_chcreate_members_section", "Initial members"))
                .padding(.horizontal, 16)
            RaftGroupCard {
                Button {
                    picking = true
                } label: {
                    HStack(spacing: 10) {
                        avatarStrip
                        Spacer(minLength: 8)
                        Text(verbatim: membersSummary)
                            .raftFont(.callout)
                            .foregroundStyle(Color.raftTextSecondary)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.raftTextDisabled)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RowButtonStyle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: L10n.t("ios_chcreate_members_section", "Initial members")))
                .accessibilityValue(Text(verbatim: membersSummary))
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("create-channel-members")
            }
        }
    }

    private var membersSummary: String {
        draft.memberCount == 0
            ? L10n.t("ios_chcreate_members_none", "None")
            : L10n.f("ios_chcreate_members_count", "%1$lld selected", Int64(draft.memberCount))
    }

    /// Up to five faces, then "+N" (§6.2).
    private var avatarStrip: some View {
        let personas = draft.userIds.map { id in
            workspace.directory.persona(type: "user", id: id, name: workspace.directory.members[id].map { $0.displayName ?? $0.name })
        } + draft.agentIds.map { id in
            workspace.directory.persona(type: "agent", id: id, name: workspace.directory.agent(id)?.visibleName)
        }
        let more = personas.count - 5
        return HStack(spacing: 4) {
            ForEach(Array(personas.prefix(5).enumerated()), id: \.offset) { _, persona in
                AvatarView(persona: persona, size: .mini)
            }
            if more > 0 {
                Text(verbatim: "+\(more)")
                    .font(.custom(RaftFont.mono, size: 11, relativeTo: .caption2))
                    .foregroundStyle(Color.raftTextSecondary)
                    .frame(minWidth: 24, minHeight: 24)
                    .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .accessibilityHidden(true)
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(verbatim: text)
            .raftFont(.footnoteStrong)
            .foregroundStyle(Color.raftTextSecondary)
            .padding(.bottom, 8)
            .accessibilityHidden(true)
    }

    private func counterLabel(_ count: Int, _ limit: Int) -> String {
        L10n.f("ios_chedit_counter_a11y", "%1$d of %2$d characters", count, limit)
    }

    private func announce(_ text: String) {
        errorTick += 1
        AccessibilityNotification.Announcement(text).post()
    }

    // MARK: Actions

    private func cancel() {
        if draft.isDirty { confirmingDiscard = true } else { dismiss() }
    }

    private func submit() {
        guard canCreate else {
            if draft.nameProblem != nil { nameFocused = true }
            return
        }
        guard center.beginSubmit(target) else { return }
        let context = center.writeContext(target)
        let description = draft.description.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = CreateChannelRequest(
            name: draft.trimmedName,
            description: description.isEmpty ? nil : description,
            visibility: draft.visibility.rawValue,
            userIds: draft.userIds,
            agentIds: draft.agentIds,
            actionCardMessageId: context.messageId,
            actionCardConfirmationVersion: context.confirmationVersion
        )
        let visibility = draft.visibility
        let attempted = draft.trimmedName
        nameFocused = false
        descriptionFocused = false
        submitting = true
        Task {
            do {
                let channel = try await center.writes.createChannel(request)
                await center.finish(
                    target,
                    context: context,
                    outcome: .channel(id: channel.id, name: channel.name),
                    success: .success(L10n.f("ios_chcreate_created_toast", "Created #%1$@", channel.name))
                )
                submitting = false
                dismiss()
            } catch {
                submitting = false
                center.endSubmit(target)
                guard center.refused(error, target: target) == .notCard else { return }
                handle(error, visibility: visibility, attempted: attempted)
            }
        }
    }

    /// §9's rows for `POST channels`: the name and description inline, permission as a toast.
    private func handle(_ error: Error, visibility: ChannelVisibility, attempted: String) {
        guard let api = error as? APIError, let status = api.status else {
            errorTick += 1
            if let store = error as? StoreError {
                app.showToast(.failure(store.errorDescription ?? ErrorText.describe(store)))
            } else {
                app.showToast(.failure(L10n.t("ios_chcreate_failed", "Couldn’t create channel. Try again.")))
            }
            return
        }
        let code = api.serverCode
        switch status {
        case 400 where code == "channel_name_reserved":
            serverNameProblem = .reserved
            announce(ChannelCreateNameProblem.reserved.message)
        case 400 where code == "channel_name_invalid":
            serverNameProblem = .pattern
            announce(ChannelCreateNameProblem.pattern.message)
        case 400 where code == "channel_description_invalid":
            serverFailure = .descriptionInvalid
            announce(ChannelEditStrings.descriptionTooLong)
        case 403 where code == "channel_create_forbidden":
            errorTick += 1
            app.showToast(.failure(visibility == .private
                ? L10n.t("ios_chcreate_forbidden_private", "You don’t have permission to create private channels.")
                : L10n.t("ios_chcreate_forbidden_public", "You don’t have permission to create public channels.")))
        case 403 where code == "guest_other_channel" || code == "GUEST_OTHER_CHANNEL_CODE":
            errorTick += 1
            app.showToast(.failure(L10n.t("ios_chcreate_err_guest_member", "Guests can’t be added to new channels.")))
        case 403:
            // A refusal with no key here (the plan's channel limit, …): the server's sentence.
            errorTick += 1
            app.showToast(.failure(api.serverSentence ?? L10n.t("ios_chcreate_forbidden", "You don’t have permission to create this channel.")))
        case 409:
            let failure = ChannelEditFailure.from(error, attemptedName: attempted)
            if let text = failure.nameMessage {
                serverFailure = failure
                announce(text)
                nameFocused = true
            } else {
                errorTick += 1
                app.showToast(.failure(api.serverSentence ?? L10n.t("ios_chcreate_failed", "Couldn’t create channel. Try again.")))
            }
        default:
            errorTick += 1
            app.showToast(.failure(L10n.t("ios_chcreate_failed", "Couldn’t create channel. Try again.")))
        }
    }
}

/// The visibility radio: 22, an ink ring on the card; pink with an 8pt ink dot when chosen.
private struct ChannelVisibilityRadio: View {
    let isOn: Bool

    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 22

    var body: some View {
        Circle()
            .fill(isOn ? Color.raftPink : Color.raftCard)
            .overlay(Circle().strokeBorder(Color.raftInk, lineWidth: RaftLine.ink))
            .overlay {
                if isOn { Circle().fill(Color.raftInk).frame(width: side * 8 / 22, height: side * 8 / 22) }
            }
            .frame(width: side, height: side)
            .accessibilityHidden(true)
    }
}

/// The new channel's first members (§6.3): the Add members rows, picked from the card; no
/// "In channel" rows and no Guests (the route refuses them). Cancel drops this round's changes.
struct InitialMembersPicker: View {
    @Binding var userIds: [String]
    @Binding var agentIds: [String]

    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    /// Candidate ids (`kind:id`) in the order picked.
    @State private var selected: [String] = []
    @State private var started = false

    private var people: [ServerMember] {
        workspace.directory.members.values.filter { member in
            (member.role ?? "").lowercased() != "guest" && member.userId != workspace.currentUserId
        }
    }

    private func candidates(_ query: String = "") -> (people: [AddMemberCandidate], agents: [AddMemberCandidate]) {
        AddMemberCandidate.make(members: people, agents: Array(workspace.directory.agents.values), inChannel: [], query: query)
    }

    var body: some View {
        let all = candidates()
        let groups = query.isEmpty ? all : candidates(query)
        let byId = Dictionary((all.people + all.agents).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let selectedSet = Set(selected)
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    if !selected.isEmpty {
                        AddMemberChipsRow(selected: selected, candidatesById: byId, persona: persona, toggle: toggle).padding(.top, 2)
                    }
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
                    Color.clear.frame(height: 40)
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
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("common_cancel", "Cancel")) { dismiss() }
                        .accessibilityIdentifier("initial-members-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: confirm) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(Color.raftInk)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(.raftPink)
                    .accessibilityLabel(Text(verbatim: L10n.t("ios_common_done", "Done")))
                    .accessibilityIdentifier("initial-members-confirm")
                }
            }
            .raftNavigationTitle(L10n.t("ios_chcreate_members_section", "Initial members"), barButtons: true)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.raftCanvasWarm)
        .onAppear {
            guard !started else { return }
            started = true
            selected = userIds.map { "human:\($0)" } + agentIds.map { "agent:\($0)" }
        }
    }

    private func group(_ list: [AddMemberCandidate], selectedSet: Set<String>) -> some View {
        let lastIndex = list.count - 1
        return RaftGroupCard {
            LazyVStack(spacing: 0) {
                ForEach(Array(list.enumerated()), id: \.element.id) { index, candidate in
                    if index > 0 { RowDivider(inset: 58) }
                    AddMemberCandidateRow(
                        candidate: candidate,
                        isOn: selectedSet.contains(candidate.id),
                        persona: persona(candidate),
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

    private func toggle(_ candidate: AddMemberCandidate) {
        withAnimation(.snappy(duration: 0.2)) {
            if let index = selected.firstIndex(of: candidate.id) {
                selected.remove(at: index)
            } else {
                selected.append(candidate.id)
            }
        }
        QuestionHaptic.play(.selection)
    }

    /// The list as picked here: a card's id that is not on this server's lists (nor a Guest)
    /// goes, since it could only be refused.
    private func confirm() {
        let known = Set((candidates().people + candidates().agents).map(\.id))
        let picked = selected.filter { known.contains($0) }
        userIds = picked.filter { $0.hasPrefix("human:") }.map { String($0.dropFirst("human:".count)) }
        agentIds = picked.filter { $0.hasPrefix("agent:") }.map { String($0.dropFirst("agent:".count)) }
        dismiss()
    }
}
