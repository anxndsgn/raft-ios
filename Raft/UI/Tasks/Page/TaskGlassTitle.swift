import SwiftUI

/// The task page's glass capsule title (42): "Task #12" over a 10 square, the status and
/// " · #ship-mobile". The second line follows live changes with a 0.2s crossfade. A tap brings
/// the head back into view (the page decides whether it is already there).
struct TaskGlassTitle: View {
    let model: TaskPageModel
    /// The page's text size: the bar hosts its items at its own (see `GlassTitle`).
    var typeSize: DynamicTypeSize?
    let action: () -> Void

    private var status: TaskStatus? { model.task?.status }

    private var subtitle: String {
        let channel = model.channelName.isEmpty ? "" : "#\(model.channelName)"
        guard let status else { return channel }
        return channel.isEmpty ? status.name : "\(status.name) · \(channel)"
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                CappedWidth(max: GlassTitle.lineWidth) {
                    Text(verbatim: TaskStrings.taskNumber(model.number))
                        .raftStyle(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                        .foregroundStyle(Color.raftTextPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                if !subtitle.isEmpty {
                    CappedWidth(max: GlassTitle.lineWidth) {
                        HStack(spacing: 4) {
                            if let status {
                                TaskStatusSquare(status: status, size: 10)
                            }
                            Text(verbatim: subtitle)
                                .raftStyle(.grotesk(RaftFont.regular, 12, relativeTo: .caption))
                                .foregroundStyle(Color.raftTextSecondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .id(status)
                        .transition(.opacity)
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
        .accessibilityLabel(Text(verbatim: [TaskStrings.taskNumber(model.number), subtitle].filter { !$0.isEmpty }.joined(separator: ", ")))
        .accessibilityAddTraits(.isHeader)
        .accessibilityShowsLargeContentViewer {
            Text(verbatim: TaskStrings.taskNumber(model.number))
        }
        .accessibilityIdentifier("task-title")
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
