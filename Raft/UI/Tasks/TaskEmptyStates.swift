import SwiftUI

/// The task lists' illustration (§15.3): a sticker square with a heavy symbol, 1.5 ink edge and
/// the 3pt hard shadow, but with the task spec's corner radius (12 / 11, `IllustrationSticker`
/// draws 4).
struct TaskEmptyArt: View {
    let systemImage: String
    var color: Color
    var side: CGFloat = 64
    var symbolSize: CGFloat = 30
    var radius: CGFloat = 12

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape
            .fill(color)
            .overlay(shape.strokeBorder(Color.raftInk, lineWidth: 1.5))
            .overlay {
                Image(systemName: systemImage)
                    .font(.system(size: symbolSize, weight: .heavy))
                    .foregroundStyle(Color.raftInk)
            }
            .frame(width: side, height: side)
            .dieCut(radius: radius)
            .hardShadow(3)
            .accessibilityHidden(true)
    }

    /// 40d: the green Done square with a check.
    static var mine: TaskEmptyArt { TaskEmptyArt(systemImage: "checkmark", color: .taskDone) }
    /// All / a channel with no tasks: the Todo square with a plus.
    static var none: TaskEmptyArt { TaskEmptyArt(systemImage: "plus", color: .taskTodo) }
    /// 40f: the magnifier on `raftFill`, 56 square, radius 11.
    static var noMatch: TaskEmptyArt { TaskEmptyArt(systemImage: "magnifyingglass", color: .raftFill, side: 56, symbolSize: 28, radius: 11) }
}

enum TaskListStrings {
    static var mine: String { L10n.t("ios_tasks_mine", "Mine") }
    static var all: String { L10n.t("ios_tasks_all", "All") }
    static var scopeA11y: String { L10n.t("ios_tasks_scope_a11y", "Show your tasks or all tasks") }
    static var title: String { L10n.t("ios_tab_tasks", "Tasks") }
    static var mineEmptyTitle: String { L10n.t("ios_tasks_mine_empty_title", "Nothing on your plate") }
    static var mineEmptyDetail: String { L10n.t("ios_tasks_mine_empty_detail", "Tasks assigned to you or started by you show up here.") }
    static var seeAll: String { L10n.t("ios_tasks_see_all", "See all tasks") }
    static var emptyTitle: String { L10n.t("ios_tasks_empty_title", "No tasks yet") }
    static var emptyDetail: String { L10n.t("ios_tasks_empty_detail", "Create one with the New task button.") }
    static var noMatchTitle: String { L10n.t("ios_tasks_nomatch_title", "No tasks match") }
    static var noMatchDetail: String { L10n.t("ios_tasks_nomatch_detail", "Try a different combination or clear the current selection.") }
    static var loadError: String { L10n.t("ios_tasks_load_error", "Could not load tasks") }
    static var serverFootnote: String { L10n.t("ios_tasks_server_footnote", "DM and agent task boards are intentionally excluded from this server-wide view.") }
    static var clearAll: String { L10n.t("ios_tasks_clear_all", "Clear all") }
    static func channelEmpty(_ name: String) -> String { L10n.f("ios_tasks_channel_empty", "No tasks in %1$@", name) }
    static var titlePlaceholder: String { L10n.t("ios_task_field_title_ph", "Task title") }
    static var descriptionPlaceholder: String { L10n.t("ios_task_field_desc_ph", "Description (optional)") }
    static var create: String { L10n.t("ios_task_create", "Create") }
    static var createFailed: String { L10n.t("ios_task_create_failed", "Failed to create task") }
    static var done: String { L10n.t("ios_common_done", "Done") }
}

/// 40d: Mine is empty.
struct TaskMineEmptyView: View {
    let seeAll: () -> Void

    var body: some View {
        EmptyStateView(title: TaskListStrings.mineEmptyTitle, detail: TaskListStrings.mineEmptyDetail, top: 64) {
            TaskEmptyArt.mine
        } actions: {
            SecondaryButton(title: TaskListStrings.seeAll, compact: true, action: seeAll)
                .accessibilityIdentifier("tasks-see-all")
        }
    }
}

/// All, or a channel, has no task yet. The New task button (and the line pointing to it) only
/// with somewhere to create one.
struct TaskNoneView: View {
    var title = TaskListStrings.emptyTitle
    var newTask: (() -> Void)?

    var body: some View {
        EmptyStateView(title: title, detail: newTask == nil ? nil : TaskListStrings.emptyDetail, top: 64) {
            TaskEmptyArt.none
        } actions: {
            if let newTask {
                SecondaryButton(title: TaskStrings.newTask, compact: true, action: newTask)
                    .accessibilityIdentifier("tasks-empty-new")
            }
        }
    }
}

/// 40f: search or filters match nothing; Clear all drops both.
struct TaskNoMatchView: View {
    let clearAll: () -> Void

    var body: some View {
        EmptyStateView(title: TaskListStrings.noMatchTitle, detail: TaskListStrings.noMatchDetail, top: 40) {
            TaskEmptyArt.noMatch
        } actions: {
            SecondaryButton(title: TaskListStrings.clearAll, compact: true, action: clearAll)
                .accessibilityIdentifier("tasks-nomatch-clear")
        }
    }
}

/// A reload failed while the list stays on screen (§2.15 banner): "Could not load tasks" and a
/// Retry text button, on glass above the groups.
struct TaskLoadBanner: View {
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 15))
                .foregroundStyle(Color.raftDanger)
                .accessibilityHidden(true)
            Text(verbatim: TaskListStrings.loadError)
                .raftFont(.grotesk(RaftFont.semibold, 14, relativeTo: .subheadline))
                .foregroundStyle(Color.raftTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(action: retry) {
                Text(L10n.t("common_retry", "Retry"))
                    .raftFont(.grotesk(RaftFont.semibold, 14, relativeTo: .subheadline))
                    .underline(true, color: Color.raftTextPrimary)
                    .foregroundStyle(Color.raftTextPrimary)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("tasks-banner-retry")
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
        .raftGlass(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 16)
        .accessibilityElement(children: .contain)
    }
}

/// 40c: two groups of four rows while a list loads (§2.14).
struct TaskListSkeleton: View {
    private static let titles: [CGFloat] = [200, 150, 230, 170]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<2, id: \.self) { group in
                HStack {
                    SkeletonBlock(width: 90, height: 12)
                    Spacer()
                }
                .padding(.horizontal, 30)
                .padding(.top, group == 0 ? 0 : 24)
                .padding(.bottom, 8)
                RaftGroupCard {
                    ForEach(Array(Self.titles.enumerated()), id: \.offset) { index, width in
                        if index > 0 { RowDivider(inset: 40) }
                        HStack(alignment: .top, spacing: 12) {
                            SkeletonBlock(width: 14, height: 14)
                                .padding(.top, 3)
                            VStack(alignment: .leading, spacing: 10) {
                                SkeletonBlock(width: width, height: 14)
                                SkeletonBlock(width: 120, height: 10)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 14)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 64)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(L10n.t("ios_loading", "Loading")))
        .accessibilityAddTraits(.updatesFrequently)
    }
}
