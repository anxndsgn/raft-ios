import SwiftUI

/// The task page's glass capsule title (42, Colo): row 1 the status square (14, scaled with the
/// text) beside "Task #12", centred together; row 2 the channel, "#ship-mobile". The square
/// crossfades (0.2s) when the status changes. VoiceOver reads one header, "Task #12, Closed,
/// #ship-mobile". A tap brings the head back into view (the page decides whether it is already
/// there).
struct TaskGlassTitle: View {
    let model: TaskPageModel
    /// The page's text size: the bar hosts its items at its own (see `GlassTitle`).
    var typeSize: DynamicTypeSize?
    let action: () -> Void

    private var status: TaskStatus? { model.task?.status }

    private var channel: String { model.channelName.isEmpty ? "" : "#\(model.channelName)" }

    private var accessibilityText: String {
        [TaskStrings.taskNumber(model.number), status?.name ?? "", channel].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                CappedWidth(max: GlassTitle.lineWidth) {
                    HStack(alignment: .center, spacing: 6) {
                        if let status {
                            CapsuleStatusSquare(status: status)
                                .id(status)
                                .transition(.opacity)
                        }
                        Text(Self.numberText(model.number))
                            .raftStyle(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                            .foregroundStyle(Color.raftTextPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                if !channel.isEmpty {
                    CappedWidth(max: GlassTitle.lineWidth) {
                        Text(verbatim: channel)
                            .raftStyle(.grotesk(RaftFont.regular, 12, relativeTo: .caption))
                            .foregroundStyle(Color.raftTextSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }
            .animation(.easeInOut(duration: 0.2), value: status)
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
            .frame(minHeight: 36)
            .background(.ultraThinMaterial, in: Capsule())
            .raftGlass(Capsule())
            .contentShape(Capsule())
            .dynamicTypeSize(...min(typeSize ?? .xLarge, .xLarge))
        }
        .buttonStyle(HeaderTitleButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: accessibilityText))
        .accessibilityAddTraits(.isHeader)
        .accessibilityShowsLargeContentViewer {
            Text(verbatim: TaskStrings.taskNumber(model.number))
        }
        .accessibilityIdentifier("task-title")
    }
}

extension TaskGlassTitle {
    /// "Task #12" / 「任务 #12」 with its "#" in `raftTextTertiary` (the capsule's row 1, XIN 5770); the
    /// rest takes the view's primary colour.
    static func numberText(_ number: Int) -> AttributedString {
        var text = AttributedString(TaskStrings.taskNumber(number))
        if let range = text.range(of: "#\(number)") {
            let hash = range.lowerBound..<text.characters.index(after: range.lowerBound)
            text[hash].foregroundColor = Color.raftTextTertiary
        }
        return text
    }
}

/// The capsule's status square: 14 at the standard size, scaled with the title's text (inside
/// the capsule's Dynamic Type cap, so it grows no further than the text).
private struct CapsuleStatusSquare: View {
    let status: TaskStatus
    @ScaledMetric(relativeTo: .subheadline) private var side: CGFloat = 14

    var body: some View {
        TaskStatusSquare(status: status, size: side)
    }
}

/// The ⋯ glass button's menu (42): Edit, Open in channel, Copy link, and Delete task for its
/// creator or an admin. Without write access only Open in channel and Copy link remain.
struct TaskMoreMenu: View {
    let model: TaskPageModel
    @Environment(AppModel.self) private var app
    @Environment(Workspace.self) private var workspace

    private var label: String { L10n.t("ios_task_more", "More options") }

    var body: some View {
        let access = model.access
        Menu {
            if let task = model.task {
                if access.canEdit {
                    Button {
                        model.editing = TaskEditRequest(task: task)
                    } label: {
                        Label(L10n.t("ios_task_edit", "Edit"), systemImage: "pencil")
                    }
                }
                Button {
                    TaskPageActions.openInChannel(task, focus: task.hostMessageId, channelName: model.channelName, app: app, workspace: workspace)
                } label: {
                    Label(TaskStrings.openInChannel, systemImage: "number")
                }
                Button {
                    TaskPageActions.copyLink(task, channelName: model.channelName, app: app)
                } label: {
                    Label(L10n.t("thread_action_copy_link", "Copy link"), systemImage: "link")
                }
                if access.canDelete {
                    Divider()
                    Button(role: .destructive) {
                        model.confirmingDelete = true
                    } label: {
                        Label(L10n.t("ios_task_delete", "Delete task"), systemImage: "trash")
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel(Text(verbatim: label))
        .raftLargeContent(systemImage: "ellipsis", label: label)
        .accessibilityIdentifier("task-more")
    }
}
