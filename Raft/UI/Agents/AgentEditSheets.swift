import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: Module A — Edit Agent Sheets (§24.3 A1′, A3–A5)

/// Which field the Edit profile sheet focuses first (§24.3 A1′ §1).
enum AgentProfileField: Hashable, Sendable {
    case name
    case description
}

/// A1′: Edit profile — the agent's name and description in one sheet, saved with one PATCH that
/// carries only what changed. Structure and field chrome follow `EditChannelSheet` (§19.5).
/// Locks `(accountId, serverId, agentId)` at open time to guard against stale cross-workspace writes.
struct EditAgentProfileSheet: View {
    let agent: AgentProfile
    let initialFocus: AgentProfileField

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss

    @State private var draft: AgentProfileDraft
    @State private var saving = false
    @State private var confirmingDiscard = false
    /// The name was left empty once (blur) or Save was tried: from then on the error is live (§4).
    @State private var nameTouched = false
    @State private var failure: AgentProfileSaveFailure?
    @State private var errorTick = 0
    @State private var authorityToken: (accountId: String, serverId: String, agentId: String)?
    @FocusState private var focus: AgentProfileField?

    init(agent: AgentProfile, initialFocus: AgentProfileField = .name) {
        self.agent = agent
        self.initialFocus = initialFocus
        _draft = State(initialValue: AgentProfileDraft(name: agent.visibleName, description: agent.description))
    }

    private var nameError: String? {
        if nameTouched, draft.nameIsEmpty {
            return L10n.t("ios_agent_edit_name_empty", "Enter a name.")
        }
        switch failure {
        case .name(let text): return text
        case .other: return L10n.t("ios_agent_edit_profile_failed", "Couldn’t update profile. Try again.")
        default: return nil
        }
    }

    /// Only a field problem paints the name box red; the generic failure line just sits under it.
    private var nameFieldInvalid: Bool {
        if nameTouched, draft.nameIsEmpty { return true }
        if case .name = failure { return true }
        return false
    }

    private var descriptionError: String? {
        if draft.descriptionTooLong {
            return L10n.t("ios_agent_create_error_desc_too_long", "Description must be 300 characters or fewer.")
        }
        if case .description(let text) = failure { return text }
        return nil
    }

    private var canSave: Bool { draft.canSave && !saving }

    /// SF 15 (line 21) for the description, SF 12.5 / 13 for the hint and error lines (§3),
    /// scaling with Dynamic Type.
    @ScaledMetric(relativeTo: .subheadline) private var bodyScale: CGFloat = 1
    @ScaledMetric(relativeTo: .caption) private var noteScale: CGFloat = 1
    @ScaledMetric(relativeTo: .footnote) private var errorScale: CGFloat = 1

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    nameField
                    descriptionField.padding(.top, 20)
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 24)
                .disabled(saving)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.raftCanvasWarm.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("common_cancel", "Cancel")) { cancel() }
                        .disabled(saving)
                        .accessibilityIdentifier("edit-agent-profile-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        save()
                    } label: {
                        if saving {
                            ProgressView()
                                .tint(Color.raftTextPrimary)
                                .frame(width: 18, height: 18)
                        } else {
                            Text(verbatim: L10n.t("ios_chedit_save", "Save"))
                                .foregroundStyle(canSave ? Color.raftInk : Color.raftTextTertiary)
                        }
                    }
                    .buttonStyle(.glassProminent)
                    .tint(canSave ? Color.raftYellow : Color.clear)
                    .disabled(!canSave)
                    .accessibilityLabel(Text(verbatim: saving ? L10n.t("ios_chedit_saving", "Saving…") : L10n.t("ios_chedit_save", "Save")))
                    .accessibilityIdentifier("edit-agent-profile-save")
                }
            }
            .raftNavigationTitle(L10n.t("ios_agent_edit_profile_title", "Edit profile"), barButtons: true)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.raftCanvasWarm)
        .interactiveDismissDisabled(draft.isDirty || saving)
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
        .onAppear {
            if authorityToken == nil {
                authorityToken = (workspace.accountId, workspace.serverId, agent.id)
            }
        }
        .onChange(of: draft.name) {
            if failure != nil, !isDescriptionFailure { failure = nil }
        }
        .onChange(of: draft.description) {
            if failure != nil, !isNameFailure { failure = nil }
        }
        .onChange(of: focus) { old, _ in
            if old == .name, focus != .name, draft.nameIsEmpty { nameTouched = true }
        }
        .onChange(of: nameError) { old, new in
            if old == nil, let new { announce(new) }
        }
        .onChange(of: descriptionError) { old, new in
            if old == nil, let new { announce(new) }
        }
        .task {
            #if DEBUG
            // Preview screens (§24.3 A1′ evidence): an edit on top of the legacy description, and
            // `RAFT_PREVIEW_NO_KEYBOARD=1` to keep the keyboard down on short screens.
            if PreviewGallery.screen == "adv-edit-profile-legacy-edited", !draft.descriptionChanged {
                draft.description += " Edited."
            }
            if ProcessInfo.processInfo.environment["RAFT_PREVIEW_NO_KEYBOARD"] == "1" { return }
            #endif
            try? await Task.sleep(for: .milliseconds(350))
            focus = initialFocus
        }
    }

    private var isNameFailure: Bool {
        if case .name = failure { return true }
        return false
    }

    private var isDescriptionFailure: Bool {
        if case .description = failure { return true }
        return false
    }

    // MARK: Fields

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: L10n.t("ios_chedit_name", "Name"))
                .raftFont(.footnoteStrong)
                .foregroundStyle(Color.raftTextSecondary)
                .padding(.bottom, 8)
                .accessibilityHidden(true)
            HStack(spacing: 4) {
                TextField(
                    text: $draft.name,
                    prompt: Text(verbatim: L10n.t("ios_agent_edit_name_placeholder", "Display name"))
                        .foregroundStyle(Color.raftTextTertiary)
                ) { Text(verbatim: "") }
                    .font(.custom(RaftFont.semibold, size: 17, relativeTo: .body))
                    .foregroundStyle(Color.raftTextPrimary)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .onSubmit { focus = .description }
                    .focused($focus, equals: .name)
                    .accessibilityLabel(Text(verbatim: L10n.t("ios_agent_edit_name_field_a11y", "Agent name")))
                    .accessibilityValue(Text(verbatim: RaftField.accessibilityValue(text: draft.name, placeholder: "", masked: false, error: nameError)))
                    .accessibilityIdentifier("edit-agent-name-field")
                // Clear button while editing a non-empty name (as in Colo's ep-03 / ep-04).
                if focus == .name, !draft.name.isEmpty, !saving {
                    Button {
                        draft.name = ""
                        focus = .name
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 17))
                            .foregroundStyle(Color.raftTextTertiary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, -10)
                    .accessibilityLabel(Text(verbatim: L10n.t("search_home_clear", "Clear")))
                    .accessibilityIdentifier("edit-agent-name-clear")
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
            .onTapGesture { focus = .name }
            .modifier(EditFieldChrome(error: nameFieldInvalid, focused: focus == .name))
            if let nameError {
                profileErrorLine(nameError)
                    .padding(.top, 6)
                    .padding(.horizontal, 4)
                    .accessibilityIdentifier("edit-agent-name-error")
            }
        }
    }

    private var descriptionField: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: L10n.t("ios_agent_edit_desc_label", "Description"))
                .raftFont(.footnoteStrong)
                .foregroundStyle(Color.raftTextSecondary)
                .padding(.bottom, 8)
                .accessibilityHidden(true)
            TextField(
                text: $draft.description,
                prompt: Text(verbatim: L10n.t("ios_agent_edit_desc_placeholder", "What does this Agent do?"))
                    .foregroundStyle(Color.raftTextTertiary),
                axis: .vertical
            ) { Text(verbatim: "") }
                .lineLimit(4...10)
                .font(.system(size: 15 * bodyScale))
                .lineSpacing(3)
                .foregroundStyle(Color.raftTextPrimary)
                .focused($focus, equals: .description)
                .accessibilityLabel(Text(verbatim: L10n.t("ios_agent_edit_desc_label", "Description")))
                .accessibilityValue(Text(verbatim: RaftField.accessibilityValue(text: draft.description, placeholder: "", masked: false, error: descriptionError)))
                .accessibilityIdentifier("edit-agent-desc-field")
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(minHeight: 120, alignment: .top)
                .contentShape(Rectangle())
                .onTapGesture { focus = .description }
                .modifier(EditFieldChrome(error: descriptionError != nil, focused: focus == .description))
            HStack(alignment: .lastTextBaseline, spacing: 12) {
                descriptionNote
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: L10n.f("ios_agent_edit_desc_counter", "%1$d/300", draft.descriptionCount))
                    .font(.custom(RaftFont.mono, size: 12, relativeTo: .caption))
                    .foregroundStyle(counterColor)
                    .fixedSize()
                    .accessibilityLabel(Text(verbatim: L10n.f("ios_agent_edit_desc_counter_a11y", "%1$d of 300 characters", draft.descriptionCount)))
                    .accessibilityIdentifier("edit-agent-desc-counter")
            }
            .padding(.top, 6)
            .padding(.horizontal, 4)
        }
    }

    @ViewBuilder
    private var descriptionNote: some View {
        if let descriptionError {
            Text(verbatim: descriptionError)
                .font(.system(size: 12.5 * noteScale))
                .foregroundStyle(Color.raftDanger)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("edit-agent-desc-error")
        } else if draft.descriptionNote == .legacyOverLimit {
            Text(verbatim: L10n.t(
                "ios_agent_edit_desc_legacy_over_limit",
                "This description is over 300 characters. You can still change the name; shorten the description to 300 characters or fewer to edit it."
            ))
            .font(.system(size: 12.5 * noteScale))
            .foregroundStyle(Color.raftWarning)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("edit-agent-desc-legacy")
        } else {
            Text(verbatim: L10n.t("ios_agent_edit_desc_hint", "Write a sentence or two about its role. Send longer instructions in chat."))
                .font(.system(size: 12.5 * noteScale))
                .foregroundStyle(Color.raftTextTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var counterColor: Color {
        if case .description = failure { return .raftDanger }
        switch draft.counterTone {
        case .normal: return .raftTextTertiary
        case .warning: return .raftWarning
        case .danger: return .raftDanger
        }
    }

    private func profileErrorLine(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 15 * errorScale))
                .accessibilityHidden(true)
            Text(verbatim: text)
                .font(.system(size: 13 * errorScale))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Color.raftDanger)
        .accessibilityElement(children: .combine)
    }

    private func announce(_ text: String) {
        errorTick += 1
        AccessibilityNotification.Announcement(text).post()
    }

    // MARK: Actions

    private func cancel() {
        if draft.isDirty { confirmingDiscard = true } else { dismiss() }
    }

    private var authorityHolds: Bool {
        guard let token = authorityToken else { return false }
        return token.accountId == workspace.accountId
            && token.serverId == workspace.serverId
            && token.agentId == agent.id
    }

    private func save() {
        guard !saving else { return }
        if draft.nameIsEmpty {
            nameTouched = true
            focus = .name
            return
        }
        guard draft.canSave, let body = draft.patch else { return }
        guard authorityHolds else {
            dismiss()
            return
        }
        saving = true
        failure = nil
        let agentId = agent.id
        Task {
            do {
                _ = try await workspace.agentAdvanced.patchAgent(agentId, body: body)
                saving = false
                guard authorityHolds else {
                    dismiss()
                    return
                }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                model.showToast(.success(L10n.t("ios_agent_edit_profile_saved", "Profile updated")))
                dismiss()
            } catch {
                saving = false
                guard authorityHolds else {
                    dismiss()
                    return
                }
                handle(error)
            }
        }
    }

    private func handle(_ error: Error) {
        let api = error as? APIError
        let classified = AgentProfileSaveFailure.classify(
            status: api?.status,
            code: api?.serverCode,
            sentence: api?.serverSentence
        )
        switch classified {
        case .forbidden:
            errorTick += 1
            let agentId = agent.id
            dismiss()
            model.showToast(.failure(L10n.t("ios_agent_error_forbidden", "You don’t have permission to do that")))
            Task { await workspace.agents.refreshAgent(agentId) }
        case .name:
            failure = classified
            focus = .name
        case .description:
            failure = classified
            focus = .description
        case .other:
            failure = .other
        }
    }
}

// MARK: A3 — Server Role Picker Sheet

struct AgentServerRoleSheet: View {
    let agent: AgentProfile

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss

    @State private var selectedRole: String
    @State private var initialRole: String
    @State private var saving = false
    @State private var errorMessage: String?
    @State private var successTick = 0
    @State private var errorTick = 0

    init(agent: AgentProfile) {
        self.agent = agent
        let current = agent.normalizedServerRole ?? "member"
        _selectedRole = State(initialValue: current)
        _initialRole = State(initialValue: current)
    }

    private var canSave: Bool {
        !saving && selectedRole != initialRole
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    RaftGroupCard {
                        roleRow(
                            role: "admin",
                            title: L10n.t("ios_role_admin", "Admin"),
                            detail: L10n.t("ios_agent_role_admin_detail", "Can manage channels, members, and server settings.")
                        )
                        RowDivider(inset: 14)
                        roleRow(
                            role: "member",
                            title: L10n.t("ios_role_member", "Member"),
                            detail: L10n.t("ios_agent_role_member_detail", "Standard access to channels it joins.")
                        )
                    }

                    if let errorMessage {
                        inlineErrorRow(errorMessage)
                            .padding(.horizontal, 20)
                    }
                }
                .padding(.top, 16)
            }
            .background(Color.raftCanvasWarm.ignoresSafeArea())
            .navigationTitle(Text(verbatim: L10n.t("ios_agent_info_server_role", "Server role")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) {
                        dismiss()
                    } label: {
                        Text(L10n.t("common_cancel", "Cancel"))
                    }
                    .disabled(saving)
                    .accessibilityIdentifier("edit-agent-role-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                            .accessibilityLabel(Text(verbatim: L10n.t("ios_chedit_saving", "Saving…")))
                    } else {
                        Button(action: save) {
                            Text(verbatim: L10n.t("ios_chedit_save", "Save"))
                                .font(.custom(RaftFont.semibold, size: 17, relativeTo: .body))
                        }
                        .disabled(!canSave)
                        .accessibilityIdentifier("edit-agent-role-save")
                    }
                }
            }
        }
        .presentationDetents([.height(320), .medium])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.raftCanvasWarm)
        .interactiveDismissDisabled(saving)
        .sensoryFeedback(.success, trigger: successTick)
        .sensoryFeedback(.error, trigger: errorTick)
    }

    private func roleRow(role: String, title: String, detail: String) -> some View {
        let selected = selectedRole == role
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            selectedRole = role
            errorMessage = nil
        } label: {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title)
                        .raftFont(.rowTitle)
                        .foregroundStyle(Color.raftTextPrimary)
                    Text(verbatim: detail)
                        .raftFont(.footnote)
                        .foregroundStyle(Color.raftTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Color.raftTextPrimary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(title), \(detail)"))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("edit-agent-role-\(role)")
    }

    private func save() {
        guard canSave else { return }
        saving = true
        errorMessage = nil
        let targetRole = selectedRole
        Task {
            do {
                _ = try await workspace.agentAdvanced.patchAgent(
                    agent.id,
                    body: AgentPatchRequest(serverRole: .value(targetRole))
                )
                saving = false
                successTick += 1
                model.showToast(.success(L10n.t("ios_agent_edit_role_saved", "Role updated")))
                dismiss()
            } catch {
                saving = false
                errorTick += 1
                errorMessage = AgentAdvancedErrorText.describe(
                    error,
                    fallback: L10n.t("ios_agent_edit_role_failed", "Couldn’t update role. Try again.")
                )
            }
        }
    }
}

// MARK: A4 — Edit Avatar Sheet (Pixel 9 Categories + Upload Photo)

struct EditAgentAvatarSheet: View {
    let agent: AgentProfile

    private enum Mode: Hashable {
        case pixel
        case upload
    }

    private enum DraftSelection: Equatable {
        case unchanged
        case pixel(String)
        case photo(Data, String, String) // data, filename, mimeType
        case resetDefault
    }

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss

    @State private var mode: Mode = .pixel
    @State private var selection: DraftSelection = .unchanged
    @State private var photoPickerItem: PhotosPickerItem?
    @State private var previewImage: UIImage?
    @State private var saving = false
    @State private var errorMessage: String?
    @State private var successTick = 0
    @State private var errorTick = 0

    private var canSave: Bool {
        !saving && selection != .unchanged
    }

    private var activePixelKey: String? {
        switch selection {
        case .pixel(let key): return key
        case .resetDefault: return "robot"
        case .photo: return nil
        case .unchanged: return agent.pixelKey
        }
    }

    private var existingPhotoURL: URL? {
        guard case .unchanged = selection, agent.pixelKey == nil else { return nil }
        return Persona.httpURL(agent.avatarUrl, relativeTo: workspace.api.client.transport.environment().apiBaseURL)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    previewHeader
                        .padding(.top, 12)

                    Picker("", selection: $mode) {
                        Text(verbatim: L10n.t("ios_agent_avatar_tab_pixel", "Pixel")).tag(Mode.pixel)
                        Text(verbatim: L10n.t("ios_agent_avatar_tab_upload", "Upload photo")).tag(Mode.upload)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .accessibilityIdentifier("edit-agent-avatar-mode")

                    if let errorMessage {
                        agentDangerBanner(errorMessage)
                            .accessibilityIdentifier("edit-agent-avatar-error")
                    }

                    switch mode {
                    case .pixel:
                        pixelCatalog
                    case .upload:
                        uploadSection
                    }

                    if agent.avatarUrl != nil || selection != .resetDefault {
                        RaftGroupCard {
                            Button {
                                UISelectionFeedbackGenerator().selectionChanged()
                                selection = .resetDefault
                                previewImage = nil
                                errorMessage = nil
                            } label: {
                                HStack {
                                    Text(verbatim: L10n.t("ios_agent_avatar_reset_default", "Use default avatar"))
                                        .raftFont(.rowTitleMedium)
                                        .foregroundStyle(Color.raftTextPrimary)
                                    Spacer()
                                    if selection == .resetDefault {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 14, weight: .bold))
                                            .foregroundStyle(Color.raftTextPrimary)
                                    }
                                }
                                .padding(.horizontal, 14)
                                .frame(minHeight: 48)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(RowButtonStyle())
                            .accessibilityIdentifier("edit-agent-avatar-reset")
                        }
                    }

                    Color.clear.frame(height: 24)
                }
            }
            .background(Color.raftCanvasWarm.ignoresSafeArea())
            .navigationTitle(Text(verbatim: L10n.t("ios_agent_edit_avatar_title", "Edit avatar")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) {
                        dismiss()
                    } label: {
                        Text(L10n.t("common_cancel", "Cancel"))
                    }
                    .disabled(saving)
                    .accessibilityIdentifier("edit-agent-avatar-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                            .accessibilityLabel(Text(verbatim: L10n.t("ios_chedit_saving", "Saving…")))
                    } else {
                        Button(action: save) {
                            Text(verbatim: L10n.t("ios_chedit_save", "Save"))
                                .font(.custom(RaftFont.semibold, size: 17, relativeTo: .body))
                        }
                        .disabled(!canSave)
                        .accessibilityIdentifier("edit-agent-avatar-save")
                    }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.raftCanvasWarm)
        .interactiveDismissDisabled(saving)
        .sensoryFeedback(.success, trigger: successTick)
        .sensoryFeedback(.error, trigger: errorTick)
        .onChange(of: photoPickerItem) { _, item in
            guard let item else { return }
            Task { await handlePhotoPick(item) }
        }
    }

    private var previewHeader: some View {
        VStack(spacing: 8) {
            Group {
                if let previewImage, case .photo = selection {
                    Image(uiImage: previewImage)
                        .resizable()
                        .scaledToFill()
                } else if let url = existingPhotoURL {
                    AvatarImage(url: url)
                } else {
                    let key = AgentFace.key(activePixelKey)
                    ZStack {
                        AgentFace.background(key)
                        Image("Agents/\(key)")
                            .resizable()
                            .interpolation(.none)
                            .clipShape(.rect(cornerRadius: 1.5))
                            .padding(max(0, 2.5 - RaftLine.ink))
                    }
                }
            }
            .inkFramed(side: 72, radius: 8)
            .dieCut(radius: 8)
            .hardShadow(3)

            Text(verbatim: agent.visibleName)
                .raftFont(.rowTitle)
                .foregroundStyle(Color.raftTextPrimary)
        }
        .frame(maxWidth: .infinity)
    }

    private var pixelCatalog: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)
        return VStack(alignment: .leading, spacing: 14) {
            ForEach(AgentPixelCategory.all) { category in
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: category.title)
                        .raftFont(.grotesk(RaftFont.bold, 13, relativeTo: .footnote))
                        .foregroundStyle(Color.raftTextTertiary)
                        .padding(.horizontal, 20)

                    RaftGroupCard {
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(category.keys, id: \.self) { key in
                                let isSelected = activePixelKey == key && selection != .resetDefault
                                Button {
                                    UISelectionFeedbackGenerator().selectionChanged()
                                    selection = .pixel(key)
                                    previewImage = nil
                                    errorMessage = nil
                                } label: {
                                    ZStack {
                                        AgentFace.background(key)
                                        Image("Agents/\(key)")
                                            .resizable()
                                            .interpolation(.none)
                                            .clipShape(.rect(cornerRadius: 1.5))
                                            .padding(2)
                                    }
                                    .inkFramed(side: 52, radius: 7)
                                    .dieCut(radius: 7)
                                    .overlay(alignment: .topTrailing) {
                                        if isSelected {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.system(size: 16, weight: .bold))
                                                .foregroundStyle(Color.raftInk)
                                                .background(Circle().fill(Color.raftYellow).padding(1))
                                                .offset(x: 5, y: -5)
                                        }
                                    }
                                    .padding(4)
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(Text(verbatim: key))
                                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                                .accessibilityIdentifier("edit-agent-pixel-\(key)")
                            }
                        }
                        .padding(12)
                    }
                }
            }
        }
    }

    private var uploadSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            RaftGroupCard {
                VStack(spacing: 12) {
                    PhotosPicker(
                        selection: $photoPickerItem,
                        matching: .images,
                        photoLibrary: .shared()
                    ) {
                        AvatarUploadButtonLabel(hasPreview: previewImage != nil)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("edit-agent-avatar-choose-photo")

                    Text(verbatim: L10n.t("ios_agent_avatar_upload_hint", "JPEG, PNG, GIF, or WebP, up to 5 MB."))
                        .raftFont(.footnote)
                        .foregroundStyle(Color.raftTextTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(14)
            }
        }
    }

    private func handlePhotoPick(_ item: PhotosPickerItem) async {
        errorMessage = nil
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                errorMessage = L10n.t("ios_agent_avatar_error_format", "Choose a JPEG, PNG, GIF, or WebP image.")
                return
            }
            let mimeType = detectImageMimeType(data: data, supportedTypes: item.supportedContentTypes)
            guard let mimeType else {
                errorMessage = L10n.t("ios_agent_avatar_error_format", "Choose a JPEG, PNG, GIF, or WebP image.")
                errorTick += 1
                return
            }
            guard data.count <= AgentBioValidation.maxAvatarBytes else {
                errorMessage = L10n.t("ios_agent_avatar_error_too_large", "Image must be 5 MB or smaller.")
                errorTick += 1
                return
            }
            guard let uiImage = UIImage(data: data) else {
                errorMessage = L10n.t("ios_agent_avatar_error_format", "Choose a JPEG, PNG, GIF, or WebP image.")
                errorTick += 1
                return
            }
            let ext: String
            switch mimeType {
            case "image/png": ext = "png"
            case "image/gif": ext = "gif"
            case "image/webp": ext = "webp"
            default: ext = "jpg"
            }
            previewImage = uiImage
            selection = .photo(data, "avatar.\(ext)", mimeType)
        } catch {
            errorMessage = L10n.t("ios_agent_avatar_failed", "Couldn’t update avatar. Try again.")
            errorTick += 1
        }
    }

    private func detectImageMimeType(data: Data, supportedTypes: [UTType]) -> String? {
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF { return "image/jpeg" }
        if bytes.count >= 8, bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 { return "image/png" }
        if bytes.count >= 6, bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46 { return "image/gif" }
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 {
            return "image/webp"
        }
        for ut in supportedTypes {
            if ut.conforms(to: .jpeg) { return "image/jpeg" }
            if ut.conforms(to: .png) { return "image/png" }
            if ut.conforms(to: .gif) { return "image/gif" }
            if ut.conforms(to: .webP) { return "image/webp" }
        }
        return nil
    }

    private func save() {
        guard canSave else { return }
        saving = true
        errorMessage = nil
        let currentSelection = selection
        Task {
            do {
                switch currentSelection {
                case .unchanged:
                    saving = false
                    return
                case .pixel(let key):
                    _ = try await workspace.agentAdvanced.patchAgent(
                        agent.id,
                        body: AgentPatchRequest(avatarUrl: .value("pixel:\(key)"))
                    )
                case .resetDefault:
                    _ = try await workspace.agentAdvanced.patchAgent(
                        agent.id,
                        body: AgentPatchRequest(avatarUrl: .null)
                    )
                case .photo(let data, let filename, let mime):
                    _ = try await workspace.agentAdvanced.uploadAvatar(
                        agent.id,
                        filename: filename,
                        mimeType: mime,
                        data: data
                    )
                }
                saving = false
                successTick += 1
                model.showToast(.success(L10n.t("ios_agent_avatar_saved", "Avatar updated")))
                dismiss()
            } catch {
                saving = false
                errorTick += 1
                if let api = error as? APIError, api.serverCode?.lowercased() == "app_bot_avatar_managed" {
                    errorMessage = L10n.t("ios_agent_avatar_managed_by_app", "This Agent’s avatar is managed by its app.")
                } else {
                    errorMessage = AgentAdvancedErrorText.describe(
                        error,
                        fallback: L10n.t("ios_agent_avatar_failed", "Couldn’t update avatar. Try again.")
                    )
                }
            }
        }
    }
}

// MARK: A5 — Edit Runtime Configuration Sheet (Runtime Form v3)

struct EditAgentRuntimeSheet: View {
    let agent: AgentProfile

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss

    @State private var values: [String: JSONValue] = [:]
    @State private var initialValues: [String: JSONValue] = [:]
    @State private var mapRows: [String: [EnvVarDraftRow]] = [:]
    @State private var fieldErrors: [String: String] = [:]
    @State private var staleBanner = false
    @State private var submitError: String?
    @State private var saving = false
    @State private var advancedExpanded = false
    @State private var successTick = 0
    @State private var errorTick = 0
    @State private var webURL: URL?

    private var advStore: AgentAdvancedStore { workspace.agentAdvanced }
    private var formState: AgentSectionState<AgentEditRuntimeForm>? { advStore.runtimeForms[agent.id] }
    private var optionSources: [String: RuntimeFormOptionSource] { advStore.optionSources[agent.id] ?? [:] }

    private var form: AgentEditRuntimeForm? { formState?.value }

    private var basicKeys: [String] {
        guard let def = form?.definition else { return [] }
        return RuntimeFormEngine.orderedFieldKeys(definition: def).filter { key in
            RuntimeFormEngine.isVisible(fieldKey: key, definition: def, values: values)
                && !RuntimeFormEngine.isAdvanced(fieldKey: key, definition: def, values: values)
                && RuntimeFormEngine.fieldKind(for: key, definition: def) != .unknown
        }
    }

    private var advancedKeys: [String] {
        guard let def = form?.definition else { return [] }
        return RuntimeFormEngine.orderedFieldKeys(definition: def).filter { key in
            RuntimeFormEngine.isVisible(fieldKey: key, definition: def, values: values)
                && RuntimeFormEngine.isAdvanced(fieldKey: key, definition: def, values: values)
                && RuntimeFormEngine.fieldKind(for: key, definition: def) != .unknown
        }
    }

    private var canSave: Bool {
        guard !saving, let form else { return false }
        guard RuntimeFormEngine.isSupported(definition: form.definition, values: values) else { return false }
        return values != initialValues
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if staleBanner {
                        staleWarningBanner
                            .accessibilityIdentifier("edit-runtime-stale-banner")
                    }

                    if let submitError {
                        agentDangerBanner(submitError)
                            .accessibilityIdentifier("edit-runtime-error-banner")
                    }

                    content
                }
                .padding(.top, 16)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.raftCanvasWarm.ignoresSafeArea())
            .navigationTitle(Text(verbatim: L10n.t("ios_agent_edit_runtime_title", "Runtime config")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) {
                        dismiss()
                    } label: {
                        Text(L10n.t("common_cancel", "Cancel"))
                    }
                    .disabled(saving)
                    .accessibilityIdentifier("edit-runtime-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                            .accessibilityLabel(Text(verbatim: L10n.t("ios_chedit_saving", "Saving…")))
                    } else {
                        Button(action: save) {
                            Text(verbatim: L10n.t("ios_chedit_save", "Save"))
                                .font(.custom(RaftFont.semibold, size: 17, relativeTo: .body))
                        }
                        .disabled(!canSave)
                        .accessibilityIdentifier("edit-runtime-save")
                    }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.raftCanvasWarm)
        .interactiveDismissDisabled(saving)
        .sensoryFeedback(.success, trigger: successTick)
        .sensoryFeedback(.error, trigger: errorTick)
        .safariSheet($webURL)
        .task { await loadForm(force: true) }
    }

    private var staleWarningBanner: some View {
        let fill = Color(light: Color(hex: 0xFFF3E6), dark: Color(hex: 0xF8A16F, alpha: 0.14))
        return HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.raftWarning)
                .accessibilityHidden(true)
            Text(verbatim: L10n.t("ios_agent_edit_runtime_stale", "Options updated. Refresh and try saving again."))
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                Task { await loadForm(force: true) }
            } label: {
                Text(verbatim: L10n.t("ios_agent_edit_runtime_refresh", "Refresh"))
                    .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                    .foregroundStyle(Color.raftTextPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.raftCard, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("edit-runtime-refresh")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private var content: some View {
        switch formState {
        case .idle, .loading, nil:
            RaftGroupCard {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(0..<3, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 6) {
                            SkeletonBlock(width: 110, height: 12)
                            SkeletonBlock(width: 240, height: 16)
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .unavailable:
            RaftGroupCard {
                AgentCardNote(text: L10n.t("ios_agent_edit_runtime_unavailable", "This runtime can’t be configured here."))
            }
        case .forbidden:
            RaftGroupCard {
                AgentCardNote(text: L10n.t("ios_agent_error_forbidden", "You don’t have permission to do that"))
            }
        case .failed:
            RaftGroupCard {
                AgentInlineRetry(
                    text: L10n.t("ios_agent_edit_runtime_load_failed", "Couldn’t load runtime configuration."),
                    retrying: false
                ) {
                    Task { await loadForm(force: true) }
                }
            }
        case .loaded(let editForm):
            if !RuntimeFormEngine.isSupported(definition: editForm.definition, values: values) {
                RaftGroupCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(verbatim: L10n.t("ios_agent_edit_runtime_unavailable", "This runtime can’t be configured here."))
                            .raftFont(.callout)
                            .foregroundStyle(Color.raftTextSecondary)
                        Button {
                            webURL = model.agentWebURL(agent.id)
                        } label: {
                            HStack(spacing: 4) {
                                Text(verbatim: L10n.t("ios_open_web", "Open on the web"))
                                    .raftFont(.grotesk(RaftFont.semibold, 14, relativeTo: .subheadline))
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 11, weight: .bold))
                            }
                            .foregroundStyle(Color.raftTextPrimary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                if !basicKeys.isEmpty {
                    RaftGroupCard {
                        ForEach(Array(basicKeys.enumerated()), id: \.element) { idx, key in
                            if idx > 0 { RowDivider(inset: 14) }
                            fieldRow(definition: editForm.definition, fieldKey: key)
                        }
                    }
                }

                if !advancedKeys.isEmpty {
                    RaftGroupCard {
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                advancedExpanded.toggle()
                            }
                        } label: {
                            HStack {
                                Text(verbatim: L10n.t("ios_agent_create_advanced", "Advanced"))
                                    .raftFont(.rowTitleMedium)
                                    .foregroundStyle(Color.raftTextPrimary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Color.raftTextTertiary)
                                    .rotationEffect(.degrees(advancedExpanded ? 90 : 0))
                            }
                            .padding(.horizontal, 14)
                            .frame(minHeight: 48)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(RowButtonStyle())

                        if advancedExpanded {
                            ForEach(advancedKeys, id: \.self) { key in
                                RowDivider(inset: 14)
                                fieldRow(definition: editForm.definition, fieldKey: key)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func fieldRow(definition: RuntimeFormDefinition, fieldKey: String) -> some View {
        let kind = RuntimeFormEngine.fieldKind(for: fieldKey, definition: definition)
        let loc = definition.uiSchema.localization[fieldKey]
        let label = loc?.label ?? fieldKey
        let isSecret = kind == .secretString || (definition.dataSchema.properties[fieldKey]?.writeOnly == true)
        let error = fieldErrors[fieldKey]

        VStack(alignment: .leading, spacing: 0) {
            switch kind {
            case .select, .dependentSelect:
                let resolved = RuntimeFormEngine.resolvedChoices(
                    for: fieldKey,
                    definition: definition,
                    optionSources: optionSources,
                    values: values
                )
                let current = values[fieldKey]?.stringValue ?? ""
                let display = resolved.choices.first { $0.value == current }?.displayLabel ?? (current.isEmpty ? "—" : current)
                if resolved.choices.isEmpty && resolved.customValueAllowed {
                    plainTextField(fieldKey: fieldKey, label: label, placeholder: loc?.placeholder, isURI: false, isMono: false)
                } else {
                    Menu {
                        ForEach(resolved.choices) { choice in
                            Button {
                                UISelectionFeedbackGenerator().selectionChanged()
                                setValue(.string(choice.value), for: fieldKey, definition: definition)
                            } label: {
                                if choice.value == current {
                                    Label(choice.displayLabel, systemImage: "checkmark")
                                } else {
                                    Text(verbatim: choice.displayLabel)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Text(verbatim: label)
                                .raftFont(.rowTitleMedium)
                                .foregroundStyle(Color.raftTextPrimary)
                            Spacer(minLength: 8)
                            Text(verbatim: display)
                                .raftFont(.callout)
                                .foregroundStyle(Color.raftTextSecondary)
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color.raftTextTertiary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RowButtonStyle())
                    .accessibilityIdentifier("edit-runtime-field-\(fieldKey)")
                }

            case .secretString:
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: label)
                        .raftFont(.rowTitleMedium)
                        .foregroundStyle(Color.raftTextPrimary)
                    SecureField(
                        "",
                        text: Binding(
                            get: { values[fieldKey]?.stringValue ?? "" },
                            set: { setValue(.string($0), for: fieldKey, definition: definition) }
                        ),
                        prompt: Text(verbatim: loc?.placeholder ?? L10n.t("ios_agent_edit_runtime_secret_hint", "Leave blank to keep the current value."))
                            .foregroundStyle(Color.raftTextDisabled)
                    )
                    .font(.custom(RaftFont.mono, size: 14, relativeTo: .subheadline))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .accessibilityIdentifier("edit-runtime-field-\(fieldKey)")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

            case .uriString:
                plainTextField(fieldKey: fieldKey, label: label, placeholder: loc?.placeholder, isURI: true, isMono: false)

            case .plainString:
                let mono = fieldKey == "command" || fieldKey.lowercased().contains("cmd")
                plainTextField(fieldKey: fieldKey, label: label, placeholder: loc?.placeholder, isURI: false, isMono: mono)

            case .boolean:
                Toggle(
                    isOn: Binding(
                        get: { values[fieldKey]?.boolValue ?? false },
                        set: { setValue(.bool($0), for: fieldKey, definition: definition) }
                    )
                ) {
                    Text(verbatim: label)
                        .raftFont(.rowTitleMedium)
                        .foregroundStyle(Color.raftTextPrimary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .frame(minHeight: 48)
                .accessibilityIdentifier("edit-runtime-field-\(fieldKey)")

            case .stringMap:
                envMapField(fieldKey: fieldKey, label: label, definition: definition)

            case .unknown:
                EmptyView()
            }

            if isSecret {
                Text(verbatim: L10n.t("ios_agent_edit_runtime_secret_hint", "Leave blank to keep the current value."))
                    .font(.system(size: 12))
                    .foregroundStyle(Color.raftTextTertiary)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
            } else if let hint = loc?.hint, !hint.isEmpty {
                Text(verbatim: hint)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.raftTextTertiary)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
            }

            if let error {
                inlineErrorRow(error)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            }
        }
    }

    private func plainTextField(
        fieldKey: String,
        label: String,
        placeholder: String?,
        isURI: Bool,
        isMono: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: label)
                .raftFont(.rowTitleMedium)
                .foregroundStyle(Color.raftTextPrimary)
            TextField(
                "",
                text: Binding(
                    get: { values[fieldKey]?.stringValue ?? "" },
                    set: {
                        if let def = form?.definition {
                            setValue(.string($0), for: fieldKey, definition: def)
                        }
                    }
                ),
                prompt: Text(verbatim: placeholder ?? "").foregroundStyle(Color.raftTextDisabled)
            )
            .font(isMono ? .custom(RaftFont.mono, size: 14, relativeTo: .subheadline) : .system(size: 15))
            .keyboardType(isURI ? .URL : .default)
            .textInputAutocapitalization(isURI || isMono ? .never : .sentences)
            .autocorrectionDisabled(isURI || isMono)
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .accessibilityIdentifier("edit-runtime-field-\(fieldKey)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func envMapField(fieldKey: String, label: String, definition: RuntimeFormDefinition) -> some View {
        let rows = mapRows[fieldKey] ?? []
        return VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: label)
                .raftFont(.rowTitleMedium)
                .foregroundStyle(Color.raftTextPrimary)

            ForEach(rows) { row in
                HStack(spacing: 8) {
                    TextField(
                        "",
                        text: Binding(
                            get: { row.key },
                            set: { updateMapRow(fieldKey: fieldKey, id: row.id, key: $0, value: nil, definition: definition) }
                        ),
                        prompt: Text(verbatim: L10n.t("ios_agent_create_env_key_placeholder", "KEY"))
                            .foregroundStyle(Color.raftTextDisabled)
                    )
                    .font(.custom(RaftFont.mono, size: 14, relativeTo: .subheadline))
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity)
                    .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                    TextField(
                        "",
                        text: Binding(
                            get: { row.value },
                            set: { updateMapRow(fieldKey: fieldKey, id: row.id, key: nil, value: $0, definition: definition) }
                        ),
                        prompt: Text(verbatim: L10n.t("ios_agent_create_env_value_placeholder", "Value"))
                            .foregroundStyle(Color.raftTextDisabled)
                    )
                    .font(.custom(RaftFont.mono, size: 14, relativeTo: .subheadline))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity)
                    .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                    Button {
                        removeMapRow(fieldKey: fieldKey, id: row.id, definition: definition)
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(Color.raftDanger)
                            // 44pt tap area; the icon's trailing edge sits on the row's 14pt inset.
                            .frame(width: 44, height: 44, alignment: .trailing)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(width: 18, height: 44, alignment: .trailing)
                    .accessibilityLabel(Text(verbatim: L10n.t("ios_agent_create_remove_variable_a11y", "Remove variable")))
                }
            }

            Button {
                var current = mapRows[fieldKey] ?? []
                current.append(EnvVarDraftRow(key: "", value: ""))
                mapRows[fieldKey] = current
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 15))
                    Text(verbatim: L10n.t("ios_agent_create_add_variable", "Add variable"))
                        .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                }
                .foregroundStyle(Color.raftTextPrimary)
                .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func updateMapRow(
        fieldKey: String,
        id: UUID,
        key: String?,
        value: String?,
        definition: RuntimeFormDefinition
    ) {
        var rows = mapRows[fieldKey] ?? []
        guard let idx = rows.firstIndex(where: { $0.id == id }) else { return }
        if let key { rows[idx].key = key }
        if let value { rows[idx].value = value }
        mapRows[fieldKey] = rows
        syncMapRowsToValues(fieldKey: fieldKey, definition: definition)
    }

    private func removeMapRow(fieldKey: String, id: UUID, definition: RuntimeFormDefinition) {
        var rows = mapRows[fieldKey] ?? []
        rows.removeAll { $0.id == id }
        mapRows[fieldKey] = rows
        syncMapRowsToValues(fieldKey: fieldKey, definition: definition)
    }

    private func syncMapRowsToValues(fieldKey: String, definition: RuntimeFormDefinition) {
        var obj: [String: JSONValue] = [:]
        for row in mapRows[fieldKey] ?? [] {
            let k = row.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !k.isEmpty else { continue }
            obj[k] = .string(row.value)
        }
        setValue(.object(obj), for: fieldKey, definition: definition)
    }

    private func setValue(_ value: JSONValue, for fieldKey: String, definition: RuntimeFormDefinition) {
        fieldErrors[fieldKey] = nil
        submitError = nil
        values = RuntimeFormEngine.applyChange(
            fieldKey: fieldKey,
            newValue: value,
            values: values,
            definition: definition,
            optionSources: optionSources
        )
    }

    private func loadForm(force: Bool) async {
        staleBanner = false
        submitError = nil
        fieldErrors = [:]
        await advStore.loadRuntimeForm(agent.id, force: force)
        guard let editForm = advStore.runtimeForms[agent.id]?.value else { return }

        // Fetch any external option sources in parallel when machineId + runtimeId are available.
        if let machineId = agent.machineId ?? agent.computerId {
            let runtimeId = editForm.definition.runtimeId.isEmpty ? (agent.runtime ?? "") : editForm.definition.runtimeId
            if !runtimeId.isEmpty {
                let sourceIds = Array(editForm.definition.optionSources.keys)
                await withTaskGroup(of: Void.self) { group in
                    for sid in sourceIds {
                        group.addTask {
                            await advStore.loadOptionSource(
                                agentId: agent.id,
                                machineId: machineId,
                                runtimeId: runtimeId,
                                sourceId: sid,
                                formRevision: editForm.definition.revision,
                                refresh: force
                            )
                        }
                    }
                }
            }
        }

        let seeded = editForm.values.isEmpty
            ? RuntimeFormEngine.initialValues(definition: editForm.definition, optionSources: advStore.optionSources[agent.id] ?? [:])
            : editForm.values
        values = seeded
        initialValues = seeded

        // Hydrate stringMap draft rows.
        var rowsMap: [String: [EnvVarDraftRow]] = [:]
        for key in RuntimeFormEngine.orderedFieldKeys(definition: editForm.definition) {
            if RuntimeFormEngine.fieldKind(for: key, definition: editForm.definition) == .stringMap,
               case .object(let obj) = seeded[key] {
                rowsMap[key] = obj.keys.sorted().map { k in
                    EnvVarDraftRow(key: k, value: obj[k]?.stringValue ?? "")
                }
            }
        }
        mapRows = rowsMap
        if RuntimeFormEngine.hasNonEmptyAdvancedValue(definition: editForm.definition, values: seeded) {
            advancedExpanded = true
        }
    }

    private func save() {
        guard canSave, let editForm = form else { return }
        saving = true
        submitError = nil
        staleBanner = false
        fieldErrors = [:]

        var submission = RuntimeFormEngine.submissionValues(
            definition: editForm.definition,
            values: values
        )
        // Omit blank writeOnly secret fields so the server preserves existing secrets.
        for (key, prop) in editForm.definition.dataSchema.properties where prop.writeOnly {
            if let str = submission[key]?.stringValue, str.isEmpty {
                submission.removeValue(forKey: key)
            }
        }

        let formRef: RuntimeFormRef? = {
            let rid = editForm.definition.runtimeId.isEmpty ? agent.runtime : editForm.definition.runtimeId
            return RuntimeFormRef(
                protocolVersion: editForm.definition.protocolVersion,
                runtimeId: rid,
                schemaVersion: editForm.definition.schemaVersion,
                revision: editForm.definition.revision
            )
        }()

        // Running agent omits restartMode; stopped agent switching runtime sends `.session`.
        let restartMode: AgentResetMode? = {
            let state = workspace.agents.state(of: agent)
            if state == .stopped,
               let newRuntime = values["runtime"]?.stringValue,
               newRuntime != agent.runtime {
                return .session
            }
            return nil
        }()

        let body = AgentPatchRequest(
            restartMode: restartMode,
            formDefinitionRef: formRef,
            formValues: submission
        )

        Task {
            do {
                let response = try await advStore.patchAgent(
                    agent.id,
                    body: body,
                    includeRuntimeFormCapabilities: true
                )
                saving = false
                successTick += 1
                let toastInfo = AgentEditFeedback.configApplyToast(
                    configApply: response.configApply,
                    newSession: response.configApplyNewSession || restartMode == .session
                )
                model.showToast(.success(toastInfo.title, subtitle: toastInfo.subtitle, duration: toastInfo.duration))
                dismiss()
            } catch {
                saving = false
                errorTick += 1
                if AgentEditFeedback.isStaleFormSchemaError(error) {
                    staleBanner = true
                    return
                }
                if let api = error as? APIError,
                   let issues = api.serverBody?.issues,
                   !issues.isEmpty {
                    for issue in issues {
                        if let ptr = issue.pointer, let key = RuntimeFormEngine.fieldKey(fromPointer: ptr), let msg = issue.message {
                            fieldErrors[key] = msg
                        }
                    }
                    if fieldErrors.isEmpty {
                        submitError = issues.first?.message ?? L10n.t("ios_agent_edit_runtime_save_failed", "Couldn’t save configuration. Try again.")
                    }
                    return
                }
                submitError = AgentAdvancedErrorText.describe(
                    error,
                    fallback: L10n.t("ios_agent_edit_runtime_save_failed", "Couldn’t save configuration. Try again.")
                )
            }
        }
    }
}

// MARK: Shared Inline Banners & Error Helper

@MainActor
func inlineErrorRow(_ message: String) -> some View {
    HStack(alignment: .top, spacing: 6) {
        Image(systemName: "exclamationmark.circle.fill")
            .font(.system(size: 13))
            .foregroundStyle(Color.raftDanger)
            .padding(.top, 1)
            .accessibilityHidden(true)
        Text(verbatim: message)
            .font(.system(size: 12.5))
            .foregroundStyle(Color.raftDanger)
            .fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor
func agentWarningBanner(_ text: String, icon: String = "exclamationmark.triangle.fill") -> some View {
    let fill = Color(light: Color(hex: 0xFFF3E6), dark: Color(hex: 0xF8A16F, alpha: 0.14))
    return HStack(alignment: .top, spacing: 10) {
        Image(systemName: icon)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Color.raftWarning)
            .padding(.top, 1)
            .accessibilityHidden(true)
        Text(verbatim: text)
            .raftFont(.footnote)
            .foregroundStyle(Color.raftTextPrimary)
            .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
    .background(fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .padding(.horizontal, 16)
}

@MainActor
func agentDangerBanner(_ text: String) -> some View {
    HStack(alignment: .top, spacing: 10) {
        Image(systemName: "exclamationmark.triangle.fill")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Color.raftDanger)
            .padding(.top, 1)
            .accessibilityHidden(true)
        Text(verbatim: text)
            .raftFont(.footnote)
            .foregroundStyle(Color.raftDanger)
            .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
    .background(Color.raftDangerBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .padding(.horizontal, 16)
}

enum AgentAdvancedErrorText {
    static func describe(_ error: Error, fallback: String) -> String {
        if let storeErr = error as? StoreError, let msg = storeErr.errorDescription {
            return msg
        }
        if let api = error as? APIError {
            if api.status == 403 {
                return L10n.t("ios_agent_error_forbidden", "You don’t have permission to do that")
            }
            if case .transport = api {
                return L10n.t("ios_agent_error_network", "Couldn’t reach the server. Try again.")
            }
            if let sentence = api.serverSentence, !sentence.isEmpty {
                return sentence
            }
        }
        if error is URLError {
            return L10n.t("ios_agent_error_network", "Couldn’t reach the server. Try again.")
        }
        return fallback
    }
}

private struct AvatarUploadButtonLabel: View {
    let hasPreview: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "photo.on.rectangle")
                .font(.system(size: 16, weight: .semibold))
            Text(verbatim: hasPreview
                ? L10n.t("ios_agent_avatar_replace_photo", "Choose another photo")
                : L10n.t("ios_agent_avatar_choose_photo", "Choose from Photos")
            )
            .raftFont(.buttonLabelSmall)
        }
        .foregroundStyle(Color.raftTextPrimary)
        .frame(maxWidth: .infinity, minHeight: 48)
        .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

