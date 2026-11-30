import SwiftUI

/// Where the New task sheet was opened from (43 / 43c): the channel picker is free from the Tasks
/// tab, locked to the channel from a channel list or a message.
enum NewTaskOrigin: Hashable, Identifiable {
    case tasksTab
    case channel(String)
    /// "Create task from message" (43b): the title is prefilled and `sourceMessageId` is sent.
    case message(Message, channelId: String)

    var id: String {
        switch self {
        case .tasksTab: "tasks"
        case .channel(let channelId): "channel.\(channelId)"
        case .message(let message, let channelId): "message.\(channelId).\(message.id)"
        }
    }

    /// The channel the task goes to when it is fixed by the origin.
    var lockedChannelId: String? {
        switch self {
        case .tasksTab: nil
        case .channel(let channelId): channelId
        case .message(_, let channelId): channelId
        }
    }
}

/// The New task sheet (43). `onCreated` gets the created task; the presenter closes the sheet and
/// opens or announces it.
///
/// Title (1–4 lines, focused on open), description, then a card with the Channel row (a picker
/// of the channels the person can write in; fixed for a channel or a message) and the Status
/// row (Backlog, Todo, In progress). Create is off while the title is blank and turns into a
/// spinner while sending; a failure leaves the sheet open with a toast. From a message (43c) the
/// message shows on top, its first line is the title, selected, and its id goes with the task.
struct NewTaskSheet: View {
    let origin: NewTaskOrigin
    var onCreated: (TaskItem) -> Void

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var detail = ""
    @State private var channelId: String?
    @State private var status: TaskStatus = .todo
    @State private var sending = false
    @State private var showsChannelPicker = false
    @State private var titleSelection: TextSelection?
    @State private var successTick = 0
    @State private var errorTick = 0
    @FocusState private var titleFocused: Bool
    @FocusState private var detailFocused: Bool

    init(origin: NewTaskOrigin, onCreated: @escaping (TaskItem) -> Void) {
        self.origin = origin
        self.onCreated = onCreated
        _title = State(initialValue: Self.prefill(origin))
        _channelId = State(initialValue: origin.lockedChannelId)
    }

    private var store: TaskStore { workspace.taskStore }
    private var isLocked: Bool { origin.lockedChannelId != nil }
    private var canCreate: Bool { Self.canCreate(title: title, channelId: channelId, sending: sending) }

    // MARK: Rules (tested)

    /// The longest prefilled title.
    static let prefillLimit = 120

    /// A message's first non-empty line without markdown, at most 120 characters (43c).
    static func prefillTitle(_ content: String) -> String {
        let plain = PlainText.from(content)
        let line = plain
            .split(omittingEmptySubsequences: true, whereSeparator: \.isNewline)
            .lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        return String(line.prefix(prefillLimit))
    }

    static func prefill(_ origin: NewTaskOrigin) -> String {
        if case .message(let message, _) = origin { return prefillTitle(message.content) }
        return ""
    }

    /// The message a task is created from (sent as `sourceMessageId`).
    static func sourceMessageId(_ origin: NewTaskOrigin) -> String? {
        if case .message(let message, _) = origin { return message.id }
        return nil
    }

    /// Create needs a title that is not blank and a channel, and nothing on its way.
    static func canCreate(title: String, channelId: String?, sending: Bool) -> Bool {
        !sending && channelId != nil && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The channel picked first: the origin's; else the one last used, while it still takes
    /// tasks; else the first writable channel by name.
    static func initialChannel(_ origin: NewTaskOrigin, lastChannelId: String?, writable: [Channel]) -> String? {
        if let locked = origin.lockedChannelId { return locked }
        if let lastChannelId, writable.contains(where: { $0.id == lastChannelId }) { return lastChannelId }
        return TaskChannelPickerSheet.filter(writable, query: "").first?.id
    }

    /// The create request for what the sheet holds.
    static func create(
        _ store: TaskStore,
        origin: NewTaskOrigin,
        channelId: String,
        title: String,
        detail: String,
        status: TaskStatus
    ) async -> Result<TaskItem, TaskActionError> {
        await store.create(
            channelId: origin.lockedChannelId ?? channelId,
            title: title,
            description: detail,
            status: status,
            sourceMessageId: sourceMessageId(origin)
        )
    }

    // MARK: Body

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    if case .message(let message, _) = origin {
                        sourcePreview(message)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 16)
                    }
                    TaskSheetField(
                        placeholder: TaskListStrings.titlePlaceholder,
                        text: $title,
                        selection: $titleSelection,
                        focus: $titleFocused,
                        lineLimit: 1...4
                    )
                    .padding(.horizontal, 16)
                    .accessibilityIdentifier("new-task-title")
                    TaskSheetField(
                        placeholder: TaskListStrings.descriptionPlaceholder,
                        text: $detail,
                        focus: $detailFocused,
                        minHeight: 88
                    )
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .accessibilityIdentifier("new-task-description")
                    RaftGroupCard {
                        channelRow
                        RowDivider(inset: 50)
                        statusRow
                    }
                    .padding(.top, 20)
                    Color.clear.frame(height: 24)
                }
                .padding(.top, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(sheetBackground.ignoresSafeArea())
            .navigationTitle(Text(verbatim: TaskStrings.newTask))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) {
                        dismiss()
                    } label: {
                        Text(L10n.t("common_cancel", "Cancel"))
                    }
                    .accessibilityIdentifier("new-task-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    if sending {
                        ProgressView()
                            .accessibilityLabel(Text(L10n.t("ios_loading", "Loading")))
                    } else {
                        Button(action: submit) {
                            Text(verbatim: TaskListStrings.create)
                                .font(.custom(RaftFont.semibold, size: 17, relativeTo: .body))
                        }
                        .tint(.raftPink)
                        .foregroundStyle(canCreate ? Color.raftInk : Color.raftTextDisabled)
                        .disabled(!canCreate)
                        .accessibilityIdentifier("new-task-create")
                    }
                }
            }
            .modifier(RaftToastOverlay())
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(sheetBackground)
        .interactiveDismissDisabled(sending)
        .sensoryFeedback(.success, trigger: successTick)
        .sensoryFeedback(.error, trigger: errorTick)
        .sheet(isPresented: $showsChannelPicker) {
            TaskChannelPickerSheet(channels: store.writableChannels, mode: .single(selected: channelId, onPick: { picked in
                channelId = picked
            }))
        }
        .task {
            if channelId == nil {
                channelId = Self.initialChannel(origin, lastChannelId: store.prefs.lastChannelId, writable: store.writableChannels)
            }
            titleFocused = true
            guard !title.isEmpty else { return }
            // 43c: the prefilled title starts selected, ready to be typed over.
            try? await Task.sleep(for: .milliseconds(150))
            titleSelection = TextSelection(range: title.startIndex..<title.endIndex)
        }
    }

    /// 43c's sheet is white so the message block (`raftTaskBlock`, the warm canvas) stands out.
    private var sheetBackground: Color {
        if case .message = origin { return Color(light: .raftCard, dark: .raftCanvasWarm) }
        return .raftCanvasWarm
    }

    // MARK: Source message (43c)

    private func sourcePreview(_ message: Message) -> some View {
        let persona = workspace.directory.persona(for: message)
        let date = RaftDate.parse(message.createdAt)
        let text = PlainText.from(message.content).trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                AvatarView(persona: persona, size: .xs, showsPresence: persona.kind == .agent, ringColor: .raftTaskBlock)
                Text(verbatim: persona.name)
                    .raftFont(.author)
                    .foregroundStyle(Color.raftTextPrimary)
                    .lineLimit(1)
                if let date {
                    Text(verbatim: RaftFormat.clock(date))
                        .raftFont(.monoCaption)
                        .foregroundStyle(Color.raftTextTertiary)
                }
            }
            Text(verbatim: text)
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextSecondary)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.raftTaskBlock, in: .rect(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    // MARK: Rows

    /// "#ship-mobile", or a DM's peer.
    private var channelText: String {
        guard let channelId else { return "" }
        let list = workspace.channelList
        if let channel = list.channel(id: channelId) { return "#" + channel.name }
        if let dm = list.directMessages.first(where: { $0.id == channelId }) { return dm.peerDisplayName ?? dm.peerName }
        return ""
    }

    @ViewBuilder private var channelRow: some View {
        let label = HStack(spacing: 8) {
            Text(verbatim: TaskStrings.channel)
                .raftFont(.rowTitleMedium)
                .foregroundStyle(Color.raftTextPrimary)
            Spacer(minLength: 8)
            Text(verbatim: channelText)
                .font(RaftFont.callout.font)
                .foregroundStyle(isLocked ? Color.raftTextSecondary : Color.raftTextTertiary)
                .lineLimit(1)
            if !isLocked {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.raftTextDisabled)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 50)
        .contentShape(Rectangle())

        if isLocked {
            label
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("new-task-channel")
        } else {
            Button {
                showsChannelPicker = true
            } label: {
                label
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("new-task-channel")
        }
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    private var statusRow: some View {
        HStack(spacing: 8) {
            Text(verbatim: TaskStrings.status)
                .raftFont(.rowTitleMedium)
                .foregroundStyle(Color.raftTextPrimary)
                .accessibilityHidden(true)
            Spacer(minLength: 8)
            Menu {
                Picker(selection: $status) {
                    ForEach(TaskStatus.menuOrder.filter(TaskStatus.createOptions.contains), id: \.self) { option in
                        Label {
                            Text(verbatim: option.name)
                        } icon: {
                            Image(uiImage: TaskStatusSquare.image(status: option, dark: scheme == .dark, scale: displayScale))
                                .renderingMode(.original)
                        }
                        .tag(option)
                    }
                } label: {
                    Text(verbatim: TaskStrings.status)
                }
                .pickerStyle(.inline)
            } label: {
                TaskStatusChip(status: status, editable: true)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .accessibilityIdentifier("new-task-status")
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 50)
    }

    // MARK: Create

    private func submit() {
        guard canCreate, let channelId else { return }
        sending = true
        Task {
            let result = await Self.create(store, origin: origin, channelId: channelId, title: title, detail: detail, status: status)
            sending = false
            switch result {
            case .success(let task):
                successTick += 1
                onCreated(task)
            case .failure(let error):
                errorTick += 1
                model.showToast(.failure(error.message(fallback: TaskListStrings.createFailed)))
            }
        }
    }
}

/// The sheet's text boxes: `RaftField`'s vertical look (fill, ring, the yellow focus glow) without
/// the label above it (43 shows none; the placeholder names the field for VoiceOver), and with a
/// selection binding so a title taken from a message starts selected (43c).
private struct TaskSheetField: View {
    let placeholder: String
    @Binding var text: String
    var selection: Binding<TextSelection?>?
    var focus: FocusState<Bool>.Binding
    var lineLimit: ClosedRange<Int>?
    var minHeight: CGFloat = 52

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let focused = focus.wrappedValue
        field
            .font(RaftFont.body.font)
            .foregroundStyle(Color.raftTextPrimary)
            .textInputAutocapitalization(.sentences)
            .focused(focus)
            .padding(.horizontal, 14)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
            .contentShape(shape)
            .onTapGesture { focus.wrappedValue = true }
            .raftBorderedSurface(
                radius: 14,
                fill: Color.raftFieldFill,
                border: focused ? Color.raftTextPrimary : Color.raftFieldRing,
                lineWidth: focused ? RaftLine.ink : RaftLine.width(1)
            )
            .background {
                if focused {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.raftYellow.opacity(0.35))
                        .padding(-4)
                }
            }
    }

    @ViewBuilder private var field: some View {
        let prompt = Text(verbatim: placeholder).foregroundStyle(Color.raftTextTertiary)
        if let selection, let lineLimit {
            TextField(placeholder, text: $text, selection: selection, prompt: prompt, axis: .vertical)
                .lineLimit(lineLimit)
        } else if let selection {
            TextField(placeholder, text: $text, selection: selection, prompt: prompt, axis: .vertical)
        } else if let lineLimit {
            TextField(placeholder, text: $text, prompt: prompt, axis: .vertical)
                .lineLimit(lineLimit)
        } else {
            TextField(placeholder, text: $text, prompt: prompt, axis: .vertical)
        }
    }
}
