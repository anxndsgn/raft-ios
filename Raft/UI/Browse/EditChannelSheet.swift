import SwiftUI

/// §19.5: edit a channel's name and description. Save sends only what changed; refusals map to
/// inline errors, an alert (archived) or a toast (§19.5.4). Unsaved edits ask before closing.
struct EditChannelSheet: View {
    let channelId: String
    /// After a 403 / archived answer: Channel info re-reads the channel (Edit may go away).
    var onRefused: () -> Void = {}

    @Environment(AppModel.self) private var app
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ChannelEditDraft
    @State private var saving = false
    @State private var confirmingDiscard = false
    /// The name field has held an invalid value once (or Save was tried): from then on it shows
    /// its problem live (§19.5.3, no scolding on the first clear).
    @State private var nameTouched = false
    @State private var serverFailure: ChannelEditFailure?
    @State private var archivedAlert = false
    @State private var errorTick = 0
    @FocusState private var nameFocused: Bool
    @FocusState private var descriptionFocused: Bool

    init(channelId: String, name: String, description: String?, onRefused: @escaping () -> Void = {}) {
        self.channelId = channelId
        self.onRefused = onRefused
        _draft = State(initialValue: ChannelEditDraft(name: name, description: description))
    }

    private var localNameError: String? {
        guard nameTouched, let problem = draft.nameProblem else { return nil }
        return problem.message
    }

    private var nameError: String? { localNameError ?? serverFailure?.nameMessage }

    private var descriptionError: String? {
        if draft.descriptionTooLong { return ChannelEditStrings.descriptionTooLong }
        return serverFailure?.descriptionMessage
    }

    private var canSave: Bool { draft.canSave && !saving }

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
                        .accessibilityIdentifier("edit-channel-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        save()
                    } label: {
                        if saving {
                            ProgressView().tint(Color.raftTextPrimary)
                        } else {
                            Text(verbatim: L10n.t("ios_chedit_save", "Save"))
                                .foregroundStyle(canSave ? Color.raftInk : Color.raftTextTertiary)
                        }
                    }
                    .buttonStyle(.glassProminent)
                    .tint(canSave ? Color.raftYellow : Color.clear)
                    .disabled(!canSave)
                    .accessibilityLabel(Text(verbatim: saving ? L10n.t("ios_chedit_saving", "Saving…") : L10n.t("ios_chedit_save", "Save")))
                    .accessibilityIdentifier("edit-channel-save")
                }
            }
            .raftNavigationTitle(L10n.t("ios_chedit_title", "Edit channel"), barButtons: true)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.raftCanvasWarm)
        .interactiveDismissDisabled(draft.isDirty || saving)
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
        .alert(
            Text(verbatim: L10n.t("ios_chedit_archived_title", "This channel is archived")),
            isPresented: $archivedAlert
        ) {
            Button(L10n.t("common_ok", "OK")) {
                onRefused()
                dismiss()
            }
        } message: {
            Text(verbatim: L10n.f("ios_chedit_archived_message", "Your changes weren’t saved. Ask an admin to unarchive #%1$@ first.", draft.originalName))
        }
        .onChange(of: draft.name) {
            if serverFailure?.nameMessage != nil { serverFailure = nil }
            // A non-empty bad value marks the field; clearing it alone waits for blur / Save.
            if draft.nameProblem != nil, draft.nameProblem != .required { nameTouched = true }
        }
        .onChange(of: localNameError) { old, new in
            // Valid → invalid: one error haptic and VoiceOver reads it.
            if old == nil, let new { announce(new) }
        }
        .onChange(of: draft.description) {
            if serverFailure?.descriptionMessage != nil { serverFailure = nil }
        }
        .onChange(of: nameFocused) {
            if !nameFocused, draft.nameProblem != nil { nameTouched = true }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(350))
            nameFocused = true
        }
    }

    // MARK: Fields

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: L10n.t("ios_chedit_name", "Name"))
                .raftFont(.footnoteStrong)
                .foregroundStyle(Color.raftTextSecondary)
                .padding(.bottom, 8)
                .accessibilityHidden(true)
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
                    .accessibilityIdentifier("edit-channel-name")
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
                    Text(verbatim: L10n.t("ios_chedit_name_hint", "Letters, numbers, - and _"))
                        .raftFont(.footnote)
                        .foregroundStyle(Color.raftTextTertiary)
                }
                Spacer(minLength: 8)
                if draft.showsNameCounter {
                    Text(verbatim: "\(draft.nameLength)/\(ChannelNameProblem.maxLength)")
                        .font(.custom(RaftFont.mono, size: 12, relativeTo: .caption))
                        .foregroundStyle(draft.nameLength > ChannelNameProblem.maxLength ? Color.raftDanger : Color.raftTextTertiary)
                        .accessibilityLabel(Text(verbatim: counterLabel(draft.nameLength, ChannelNameProblem.maxLength)))
                }
            }
            .padding(.top, 6)
            .padding(.horizontal, 4)
        }
    }

    private var descriptionField: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: L10n.t("ios_chedit_description", "Description"))
                .raftFont(.footnoteStrong)
                .foregroundStyle(Color.raftTextSecondary)
                .padding(.bottom, 8)
                .accessibilityHidden(true)
            TextField(text: $draft.description, axis: .vertical) { Text(verbatim: "") }
                .lineLimit(4...10)
                .font(RaftFont.body.font)
                .foregroundStyle(Color.raftTextPrimary)
                .focused($descriptionFocused)
                .accessibilityLabel(Text(verbatim: L10n.t("ios_chedit_description", "Description")))
                .accessibilityValue(Text(verbatim: RaftField.accessibilityValue(text: draft.description, placeholder: "", masked: false, error: descriptionError)))
                .accessibilityIdentifier("edit-channel-description")
                .padding(.horizontal, 14)
                .padding(.vertical, 14)
                .frame(minHeight: 120, alignment: .top)
                .contentShape(Rectangle())
                .onTapGesture { descriptionFocused = true }
                .modifier(EditFieldChrome(error: descriptionError != nil, focused: descriptionFocused))
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let descriptionError { ErrorLine(text: descriptionError).padding(.leading, -4) }
                Spacer(minLength: 8)
                Text(verbatim: "\(draft.descriptionLength)/\(ChannelEditDraft.descriptionLimit)")
                    .font(.custom(RaftFont.mono, size: 12, relativeTo: .caption))
                    .foregroundStyle(draft.descriptionTooLong ? Color.raftDanger : Color.raftTextTertiary)
                    .accessibilityLabel(Text(verbatim: counterLabel(draft.descriptionLength, ChannelEditDraft.descriptionLimit)))
            }
            .padding(.top, 6)
            .padding(.horizontal, 4)
        }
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

    private func save() {
        guard !saving else { return }
        if draft.nameProblem != nil {
            nameTouched = true
            nameFocused = true
            return
        }
        guard draft.canSave else { return }
        saving = true
        let update = draft.update
        let attempted = draft.trimmedName
        Task {
            do {
                try await workspace.updateChannel(channelId, update: update)
                saving = false
                dismiss()
                app.showToast(.success(L10n.t("ios_chedit_saved", "Changes saved")))
            } catch {
                saving = false
                handle(ChannelEditFailure.from(error, attemptedName: attempted), error: error)
            }
        }
    }

    private func handle(_ failure: ChannelEditFailure, error: Error) {
        switch failure {
        case .nameInvalid, .nameTaken, .archivedNameHeld:
            serverFailure = failure
            if let text = failure.nameMessage { announce(text) }
            nameFocused = true
        case .descriptionInvalid:
            serverFailure = failure
            if let text = failure.descriptionMessage { announce(text) }
            descriptionFocused = true
        case .channelArchived:
            errorTick += 1
            archivedAlert = true
        case .forbidden:
            errorTick += 1
            onRefused()
            dismiss()
            app.showToast(.failure(L10n.t("ios_chedit_forbidden", "You no longer have permission to edit this channel.")))
        case .other:
            errorTick += 1
            if let store = error as? StoreError {
                app.showToast(.failure(store.errorDescription ?? ErrorText.describe(store)))
            } else {
                app.showToast(.failure(L10n.t("ios_chedit_failed", "Couldn’t save changes. Try again.")))
            }
        }
    }
}

/// §2.19 field chrome (shared with Edit Agent profile): white (dark #242422) box r14, 1pt ring; focused ink + 4pt yellow glow;
/// error danger + 4pt red glow on `raftErrorFieldBG`.
struct EditFieldChrome: ViewModifier {
    let error: Bool
    let focused: Bool
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .raftBorderedSurface(
                radius: 14,
                fill: error ? Color.raftErrorFieldBG : Color.raftFieldFill,
                border: error ? Color.raftDanger : (focused ? Color.raftTextPrimary : Color.raftFieldRing),
                lineWidth: error || focused ? RaftLine.ink : RaftLine.width(1),
                fillIsTranslucent: error && scheme == .dark
            )
            .background {
                if error || focused {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(error ? Color.raftRed.opacity(0.14) : Color.raftYellow.opacity(0.25))
                        .padding(-4)
                }
            }
    }
}
