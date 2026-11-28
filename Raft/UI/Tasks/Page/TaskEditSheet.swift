import SwiftUI

/// 42f: edit a task's title and description. Save sends only what changed (a cleared description
/// is `clearDescription`). A 409 shows the yellow banner and "Save again" replaces the other
/// version (its `currentRevision`); other failures toast. Unsaved edits ask before closing.
struct TaskEditSheet: View {
    let request: TaskEditRequest
    let model: TaskPageModel

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var description: String
    @State private var titleError: String?
    /// 409: the revision "Save again" replaces (nil before any conflict).
    @State private var conflictRevision: Int64?
    @State private var conflicted = false
    @State private var saving = false
    @State private var confirmingDiscard = false
    @FocusState private var titleFocused: Bool
    @FocusState private var descriptionFocused: Bool

    init(request: TaskEditRequest, model: TaskPageModel) {
        self.request = request
        self.model = model
        _title = State(initialValue: request.task.title)
        _description = State(initialValue: TaskEditDiff.originalDescription(request.task) ?? "")
    }

    private var isDirty: Bool {
        TaskEditDiff.isDirty(task: request.task, title: title, description: description)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if conflicted {
                        conflictBanner
                            .padding(.bottom, 16)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    RaftField(
                        label: L10n.t("ios_task_edit_title", "Title"),
                        text: $title,
                        error: titleError,
                        submitLabel: .next,
                        onSubmit: { descriptionFocused = true },
                        focus: $titleFocused,
                        axis: .vertical,
                        lineLimit: 1...4
                    )
                    .accessibilityIdentifier("task-edit-title")
                    RaftField(
                        label: L10n.t("ios_task_edit_desc", "Description"),
                        text: $description,
                        placeholder: L10n.t("ios_task_edit_desc_ph", "Add more detail…"),
                        submitLabel: .return,
                        focus: $descriptionFocused,
                        axis: .vertical,
                        minHeight: 160
                    )
                    .padding(.top, 16)
                    .accessibilityIdentifier("task-edit-description")
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
                .animation(.smooth(duration: 0.25), value: conflicted)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.raftCanvasWarm.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("common_cancel", "Cancel")) { cancel() }
                        .accessibilityIdentifier("task-edit-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        save()
                    } label: {
                        if saving {
                            ProgressView()
                        } else {
                            Text(verbatim: L10n.t("ios_task_save", "Save"))
                        }
                    }
                    .disabled(!isDirty || saving)
                    .tint(.raftPink)
                    .accessibilityIdentifier("task-edit-save")
                }
            }
            .raftNavigationTitle(TaskStrings.taskNumber(request.task.number), barButtons: true)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.raftCanvasWarm)
        .interactiveDismissDisabled(isDirty || saving)
        .modifier(RaftToastOverlay())
        .confirmationDialog(
            Text(verbatim: L10n.t("ios_task_discard", "Discard changes?")),
            isPresented: $confirmingDiscard,
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                dismiss()
            } label: {
                Text(verbatim: L10n.t("ios_task_discard_confirm", "Discard"))
            }
            Button(role: .cancel) {} label: {
                Text(verbatim: L10n.t("ios_task_keep_editing", "Keep editing"))
            }
        }
        .onChange(of: title) {
            if titleError != nil, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { titleError = nil }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(350))
            if request.focusDescription { descriptionFocused = true } else { titleFocused = true }
        }
    }

    private var conflictBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.raftWarning)
                .accessibilityHidden(true)
            Text(verbatim: L10n.t("ios_task_edit_conflict", "Someone else changed this while you were editing. Save again to replace their version."))
                .raftFont(.grotesk(RaftFont.medium, 14, relativeTo: .subheadline))
                .foregroundStyle(Color.raftTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.raftHighlight, in: .rect(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("task-edit-conflict")
    }

    private func cancel() {
        if isDirty {
            confirmingDiscard = true
        } else {
            dismiss()
        }
    }

    private func save() {
        guard !saving else { return }
        switch TaskEditDiff.make(task: request.task, title: title, description: description) {
        case .failure(.titleRequired):
            titleError = L10n.t("ios_task_title_required", "A task needs a title.")
            titleFocused = true
        case .success(let diff):
            guard !diff.isEmpty else {
                dismiss()
                return
            }
            saving = true
            Task {
                let task = model.task ?? request.task
                let result = await diff.send(task, to: model.tasks, expectedRevision: conflicted ? conflictRevision : request.task.revision)
                saving = false
                model.edited(result)
                switch result {
                case .success:
                    dismiss()
                case .failure(.conflict(let revision)):
                    var current = revision
                    if current == nil { current = await model.tasks.reload(task)?.revision }
                    conflictRevision = current
                    conflicted = true
                    AccessibilityNotification.Announcement(L10n.t("ios_task_edit_conflict", "Someone else changed this while you were editing. Save again to replace their version.")).post()
                case .failure(let error):
                    app.showToast(.failure(error.message(fallback: L10n.t("ios_task_save_failed", "Couldn’t save your edit. Try again."))))
                }
            }
        }
    }
}
