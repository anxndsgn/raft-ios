import SwiftUI

/// The facts card (42): Status, Assignee (with Claim), Channel, Source, Created. `raftTaskBlock`,
/// radius 16, 14 inside; rows 48 apart from 0.5 hairlines across the card; the label column 92
/// wide in tertiary SG Medium 15. At accessibility sizes the label sits over its value.
struct TaskFacts: View {
    let task: TaskItem
    let model: TaskPageModel
    let access: TaskPageAccess
    @Environment(AppModel.self) private var app
    @Environment(Workspace.self) private var workspace
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var labelWidth: CGFloat = 92

    /// On the page's model, not in view state: the head is rebuilt when the page swaps its
    /// head-only body for the chat, and a line kept here would go back to its skeleton there.
    private var source: SourceState { model.source(for: task.sourceMessageId) }

    /// The source message's first line, once read (`GET messages/:id/context`, no neighbours).
    enum SourceState: Equatable {
        case idle
        case loaded(persona: Persona, name: String, line: String, channelId: String)
        case failed
    }

    private static let valueFont = RaftFont.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline)

    var body: some View {
        VStack(spacing: 0) {
            statusRow
            hairline
            assigneeRow
            hairline
            channelRow
            if task.sourceMessageId != nil, source != .failed {
                hairline
                sourceRow
            }
            hairline
            createdRow
        }
        .padding(.horizontal, 14)
        .background(Color.raftTaskBlock, in: .rect(cornerRadius: 16, style: .continuous))
        .task(id: task.sourceMessageId) { await loadSource() }
    }

    // MARK: Rows

    private var hairline: some View {
        Rectangle()
            .fill(Color.raftHairline)
            .frame(height: 0.5)
            .padding(.horizontal, -14)
            .accessibilityHidden(true)
    }

    private var layout: AnyLayout {
        typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 12))
    }

    private func label(_ text: String) -> some View {
        Text(verbatim: text)
            .raftFont(.grotesk(RaftFont.medium, 15, relativeTo: .subheadline))
            .foregroundStyle(Color.raftTextTertiary)
            .lineLimit(1)
            .frame(width: typeSize.isAccessibilitySize ? nil : labelWidth, alignment: .leading)
    }

    private func row<Value: View>(_ title: String, @ViewBuilder value: () -> Value) -> some View {
        layout {
            label(title)
            value()
        }
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .padding(.vertical, typeSize.isAccessibilitySize ? 8 : 0)
        .contentShape(Rectangle())
    }

    private func name(_ text: String) -> Text {
        Text(verbatim: text).raftStyle(Self.valueFont).foregroundStyle(Color.raftTextPrimary)
    }

    private func avatar(_ persona: Persona) -> some View {
        AvatarView(persona: persona, size: .xs, showsPresence: persona.kind == .agent, ringColor: .raftTaskBlock)
            .accessibilityHidden(true)
    }

    // MARK: Status

    @ViewBuilder private var statusRow: some View {
        row(TaskStrings.status) {
            if access.canEdit {
                TaskStatusMenu(current: task.status) { status in
                    TaskPageActions.pick(status: status, model: model, app: app)
                }
                .accessibilityIdentifier("task-status")
            } else {
                TaskStatusChip(status: task.status)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Assignee

    private var assigneePersona: Persona? {
        guard let assignee = task.assignee else { return nil }
        return workspace.directory.persona(type: assignee.type, id: assignee.id, name: assignee.name)
    }

    private var assigneeName: Text {
        guard let persona = assigneePersona else {
            return Text(verbatim: TaskStrings.unassigned).raftStyle(Self.valueFont).foregroundStyle(Color.raftTextTertiary)
        }
        guard model.tasks.isMe(task.assignee) else { return name(persona.name) }
        let suffix = L10n.t("member_label_you_suffix", "(you)")
        let space = (suffix.unicodeScalars.first?.isASCII ?? true) ? " " : ""
        return Text.joined([name(persona.name), Text(verbatim: space + suffix).raftStyle(Self.valueFont).foregroundStyle(Color.raftTextTertiary)])
    }

    private var showsClaim: Bool { access.canAssign && task.assignee == nil }

    private var assigneeRow: some View {
        HStack(spacing: 8) {
            Button {
                model.pickingAssignee = true
            } label: {
                row(L10n.t("ios_task_fact_assignee", "Assignee")) {
                    HStack(spacing: 8) {
                        if let persona = assigneePersona { avatar(persona) }
                        assigneeName
                            .lineLimit(1)
                            .contentTransition(.opacity)
                    }
                    Spacer(minLength: 0)
                    if access.canAssign, !showsClaim {
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.raftTextDisabled)
                            .accessibilityHidden(true)
                    }
                }
            }
            .buttonStyle(DimOnPressButtonStyle())
            .disabled(!access.canAssign)
            .accessibilityElement(children: .combine)
            .accessibilityHint(access.canAssign ? Text(verbatim: TaskStrings.statusHint) : Text(verbatim: ""))
            .accessibilityIdentifier("task-assignee")
            if showsClaim {
                claimButton
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: task.assignee)
    }

    private var claimButton: some View {
        Button {
            Task { await TaskPageActions.claim(model: model, app: app) }
        } label: {
            Text(verbatim: L10n.t("ios_task_claim", "Claim"))
                .raftFont(.grotesk(RaftFont.semibold, 14, relativeTo: .subheadline))
                .foregroundStyle(Color.raftInk)
                .lineLimit(1)
                .fixedSize()
                .frame(minHeight: 20)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.capsule)
        .tint(.raftYellow)
        .accessibilityLabel(Text(verbatim: L10n.f("ios_task_claim_a11y", "Claim task #%1$d", task.number)))
        .accessibilityIdentifier("task-claim")
    }

    // MARK: Channel

    private var channelRow: some View {
        Button {
            TaskPageActions.openInChannel(task, focus: nil, channelName: model.channelName, app: app, workspace: workspace)
        } label: {
            row(TaskStrings.channel) {
                name(model.channelName.isEmpty ? "—" : "#\(model.channelName)")
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(DimOnPressButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("task-channel")
    }

    // MARK: Source

    @ViewBuilder private var sourceRow: some View {
        let title = L10n.t("ios_task_fact_source", "Source")
        if case .loaded(let persona, let sender, let line, let channelId) = source {
            Button {
                openSource(channelId: channelId)
            } label: {
                row(title) {
                    HStack(spacing: 8) {
                        avatar(persona)
                        Text.joined([
                            name(L10n.senderPrefix(sender)),
                            Text(verbatim: line).raftStyle(.callout).foregroundStyle(Color.raftTextSecondary),
                        ])
                        .lineLimit(1)
                        .truncationMode(.tail)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.forward")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.raftTextDisabled)
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(DimOnPressButtonStyle())
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("task-source")
        } else {
            row(title) {
                SkeletonBlock(width: 110, height: 12)
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
            }
        }
    }

    private func loadSource() async {
        guard let messageId = task.sourceMessageId else { return }
        if source != .idle { return }
        do {
            let page = try await workspace.api.messageContext(messageId: messageId, channelId: task.channelId, before: 0, after: 0)
            guard let message = page.messages.first(where: { $0.id == messageId }) ?? page.messages.first else {
                model.setSource(.failed, for: messageId)
                return
            }
            let persona = workspace.directory.persona(for: message)
            let line = PlainText.preview(message.content.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? "")
            model.setSource(.loaded(persona: persona, name: persona.name, line: line, channelId: message.channelId ?? task.channelId), for: messageId)
        } catch {
            if !Task.isCancelled { model.setSource(.failed, for: messageId) }
        }
    }

    private func openSource(channelId: String) {
        let channels = workspace.channelList
        let isDirectMessage = channels.isDirectMessage(channelId)
        let title = isDirectMessage ? (channels.row(id: channelId)?.title ?? model.channelName) : (channels.channel(id: channelId)?.name ?? model.channelName)
        app.push(.conversation(ConversationRef(
            channelId: channelId,
            title: title,
            kind: isDirectMessage ? .directMessage : .channel,
            focusMessageId: task.sourceMessageId
        )))
    }

    // MARK: Created

    private var createdRow: some View {
        row(L10n.t("ios_task_fact_created", "Created")) {
            HStack(spacing: 8) {
                if let creator = task.creator {
                    let persona = workspace.directory.persona(type: creator.type, id: creator.id, name: creator.name)
                    avatar(persona)
                    name(persona.name)
                        .lineLimit(1)
                }
                if let date = task.createdAt {
                    Text(verbatim: (task.creator == nil ? "" : "· ") + date.formatted(.dateTime.month(.abbreviated).day()))
                        .raftFont(.monoCaption)
                        .foregroundStyle(Color.raftTextTertiary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}
