import SwiftUI

/// The task head (42): the first item of the page's stream, scrolling away with the discussion.
/// Title, description, the facts card, the History row, then the "Discussion" line. While the
/// task loads, the skeleton (§15.6).
struct TaskHeadSection: View {
    /// The scroll id the capsule title scrolls to.
    static let id = "task-head"

    let model: TaskPageModel
    /// The "Discussion" line under the head (not for an older task, which has none here).
    var showsDiscussionLine = true

    var body: some View {
        VerticalBarReader { vertical in body(verticalBar: vertical) }
    }

    /// The title's top edge sits 16 below the capsule's bottom with horizontal bars (the page's
    /// content starts 8 below it, `floatingGlassHeader`), 8 with the vertical bar (the capsule's
    /// `TopTitleBlock` keeps 8 under it), Colo: on first opening and after coming back alike.
    static func topPadding(verticalBar: Bool) -> CGFloat { verticalBar ? 0 : 8 }

    private func body(verticalBar: Bool) -> some View {
        VStack(spacing: 0) {
            Group {
                if let task = model.task {
                    TaskHead(task: task, model: model)
                } else {
                    TaskHeadSkeleton()
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, Self.topPadding(verticalBar: verticalBar))
            if showsDiscussionLine, model.task != nil {
                DateLine(text: L10n.t("ios_task_discussion", "Discussion"))
                    .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "No discussion in this task yet" under the Discussion line (centred, 24 below it).
struct TaskDiscussionEmpty: View {
    var body: some View {
        VStack(spacing: 4) {
            Text(verbatim: L10n.t("ios_task_no_discussion", "No discussion in this task yet"))
                .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                .foregroundStyle(Color.raftTextSecondary)
            Text(verbatim: L10n.t("ios_task_no_discussion_detail", "Write here to start the discussion."))
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextTertiary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 32)
        .padding(.top, 24)
        .accessibilityElement(children: .combine)
    }
}

/// Title, description, facts and History for a loaded task.
struct TaskHead: View {
    let task: TaskItem
    let model: TaskPageModel
    @Environment(AppModel.self) private var app

    var body: some View {
        let access = model.access
        VStack(alignment: .leading, spacing: 0) {
            title(access)
            description(access)
            TaskFacts(task: task, model: model, access: access)
                .padding(.top, 16)
            if access.assigneeLocked {
                Text(verbatim: L10n.t("ios_task_assignee_locked", "Assignee is locked while the task is Done."))
                    .raftFont(.footnote)
                    .foregroundStyle(Color.raftTextTertiary)
                    .padding(.top, 6)
            }
            if !task.isLegacy, model.discussion != .legacy {
                historyRow
                    .padding(.top, 12)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: task)
    }

    // MARK: Title

    @ViewBuilder private func title(_ access: TaskPageAccess) -> some View {
        let text = Text(verbatim: task.displayTitle)
            .raftFont(.emptyTitle)
            .foregroundStyle(Color.raftTextPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("task-head-title")
            // The capsule title scrolls back to the head only when this is not fully in view.
            .onScrollVisibilityChange(threshold: 0.99) { visible in
                if model.headInView != visible { model.headInView = visible }
            }
        if access.canEdit {
            text
                .contentShape(Rectangle())
                .onTapGesture { model.editing = TaskEditRequest(task: task) }
                .accessibilityHint(Text(verbatim: L10n.t("ios_task_edit_hint", "Edits this field")))
                .accessibilityAction { model.editing = TaskEditRequest(task: task) }
        } else {
            text
        }
    }

    // MARK: Description

    @ViewBuilder private func description(_ access: TaskPageAccess) -> some View {
        let text = task.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !text.isEmpty {
            TaskDescription(text: text, channelId: task.channelId)
                .padding(.top, 8)
        } else if task.hasDescription {
            // A summary row: the text comes with the full task.
            VStack(alignment: .leading, spacing: 8) {
                SkeletonBlock(width: nil, height: 12)
                SkeletonBlock(width: 220, height: 12)
            }
            .padding(.top, 12)
            .accessibilityHidden(true)
        } else if access.canEdit {
            Button {
                model.editing = TaskEditRequest(task: task, focusDescription: true)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .accessibilityHidden(true)
                    Text(verbatim: L10n.t("ios_task_add_description", "Add a description"))
                        .raftFont(.grotesk(RaftFont.medium, 15, relativeTo: .subheadline))
                }
                .foregroundStyle(Color.raftTextTertiary)
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(DimOnPressButtonStyle())
            .padding(.top, 4)
            .padding(.bottom, -6)
            .accessibilityIdentifier("task-add-description")
        }
    }

    // MARK: History

    private var historyRow: some View {
        Button {
            app.push(.taskHistory(TaskRef(task)))
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.raftTextTertiary)
                    .accessibilityHidden(true)
                Text(verbatim: L10n.t("ios_task_history", "History"))
                    .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                    .foregroundStyle(Color.raftTextPrimary)
                if let count = model.historyCount {
                    Text(verbatim: String(count))
                        .raftFont(.monoCaption)
                        .foregroundStyle(Color.raftTextTertiary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.raftTextDisabled)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(DimOnPressButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("task-history")
    }
}

/// The description (42): Markdown at the body size in secondary text. Past 6 lines it folds: the
/// sixth line fades out over 64pt into "… Show more"; unfolded, "Show less" follows it.
struct TaskDescription: View {
    let text: String
    var channelId: String? = nil
    @Environment(Workspace.self) private var workspace
    @State private var expanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var foldedHeight: CGFloat = 0

    static let foldedLines = 6

    private var isLong: Bool { fullHeight > foldedHeight + 1 }

    private func textView(lineLimit: Int?) -> MessageText {
        let channels = workspace.channelList.channels
        let names = Set(channels.map { $0.name.lowercased() })
        let idsByName = Dictionary(channels.map { ($0.name.lowercased(), $0.id) }, uniquingKeysWith: { first, _ in first })
        return MessageText(
            content: text,
            currentUserId: workspace.currentUserId,
            channelNames: names,
            font: .body,
            color: .raftTextSecondary,
            lineLimit: lineLimit,
            taskRefs: TaskRefLookup(scopeChannelId: channelId, channelIdsByName: idsByName, store: workspace.taskStore),
            linkColor: .raftTextPrimary
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            textView(lineLimit: expanded ? nil : Self.foldedLines)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { foldedHeight = expanded ? foldedHeight : $0 }
                .background(alignment: .top) {
                    // The whole text, unseen: it says whether the folded one is cut.
                    textView(lineLimit: nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                        .accessibilityHidden(true)
                }
                .overlay(alignment: .bottomTrailing) {
                    if isLong && !expanded {
                        showMore
                    }
                }
            if isLong && expanded {
                toggle(L10n.t("ios_task_show_less", "Show less"))
            }
        }
    }

    private var showMore: some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [Color.raftCanvas.opacity(0), Color.raftCanvas], startPoint: .leading, endPoint: .trailing)
                .frame(width: 64)
                .accessibilityHidden(true)
            toggle("… " + L10n.t("ios_task_show_more", "Show more"))
                .background(Color.raftCanvas)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func toggle(_ title: String) -> some View {
        Button {
            withAnimation(.smooth(duration: 0.25)) { expanded.toggle() }
        } label: {
            Text(verbatim: title)
                .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                .foregroundStyle(Color.raftTextPrimary)
                .contentShape(Rectangle())
        }
        .buttonStyle(DimOnPressButtonStyle())
        .accessibilityIdentifier(expanded ? "task-show-less" : "task-show-more")
    }
}

/// §15.6 loading: the title in two blocks (260 / 180 × 20), three description lines, and the
/// facts card's four rows (label 60, value 110).
struct TaskHeadSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                SkeletonBlock(width: 260, height: 20)
                SkeletonBlock(width: 180, height: 20)
            }
            VStack(alignment: .leading, spacing: 8) {
                SkeletonBlock(width: nil, height: 12)
                SkeletonBlock(width: nil, height: 12)
                SkeletonBlock(width: 200, height: 12)
            }
            .padding(.top, 16)
            VStack(spacing: 0) {
                ForEach(0..<4, id: \.self) { index in
                    if index > 0 {
                        Rectangle().fill(Color.raftHairline).frame(height: 0.5).padding(.horizontal, -14)
                    }
                    HStack(spacing: 12) {
                        SkeletonBlock(width: 60, height: 12)
                            .frame(width: 92, alignment: .leading)
                        SkeletonBlock(width: 110, height: 12)
                        Spacer(minLength: 0)
                    }
                    .frame(height: 48)
                }
            }
            .padding(.horizontal, 14)
            .background(Color.raftTaskBlock, in: .rect(cornerRadius: 16, style: .continuous))
            .padding(.top, 16)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(L10n.t("ios_loading", "Loading")))
        .accessibilityIdentifier("task-head-skeleton")
    }
}
