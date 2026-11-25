import Foundation

/// Strings used by more than one task work package, defined once so two places never give the
/// same key different English (`gen-strings.py` reports that as CONFLICT). Status names reuse
/// the old app's `tasks_status_*`.
enum TaskStrings {
    static func statusName(_ status: TaskStatus) -> String {
        switch status {
        case .backlog: L10n.t("tasks_status_backlog", "Backlog")
        case .todo: L10n.t("tasks_status_todo", "Todo")
        case .inProgress: L10n.t("tasks_status_in_progress", "In progress")
        case .inReview: L10n.t("tasks_status_in_review", "In review")
        case .done: L10n.t("tasks_status_done", "Done")
        case .closed: L10n.t("tasks_status_closed", "Closed")
        case .unknown: L10n.t("tasks_status_unknown", "Unknown")
        }
    }

    /// The status menu's item: "Reopen to Todo" for Todo while the task is Closed.
    static func menuTitle(_ status: TaskStatus, current: TaskStatus) -> String {
        if status == .todo && current == .closed { return reopenTodo }
        return statusName(status)
    }

    /// "Task #12".
    static func taskNumber(_ number: Int) -> String { L10n.f("ios_task_number", "Task #%1$d", number) }
    /// "Task status: In progress".
    static func statusA11y(_ status: TaskStatus) -> String { L10n.f("ios_task_status_a11y", "Task status: %1$@", statusName(status)) }
    static var statusHint: String { L10n.t("ios_task_status_hint", "Changes the status") }
    static var status: String { L10n.t("ios_task_status", "Status") }
    static var channel: String { L10n.t("ios_task_channel", "Channel") }

    static var unassigned: String { L10n.t("ios_task_unassigned", "Unassigned") }
    static var assignToMe: String { L10n.t("ios_task_assign_to_me", "Assign to me") }
    static var unassignMe: String { L10n.t("ios_task_unassign_me", "Unassign me") }
    static var openInChannel: String { L10n.t("ios_task_open_in_channel", "Open in channel") }
    static var reopenTodo: String { L10n.t("ios_task_reopen_todo", "Reopen to Todo") }
    static var newTask: String { L10n.t("ios_task_new", "New task") }
    /// "Ruby (you)".
    static func you(_ name: String) -> String { L10n.withYouSuffix(name) }

    static func backlogTitle(_ number: Int) -> String { L10n.f("ios_task_backlog_title", "Move #%1$d to Backlog", number) }
    static var backlogPlaceholder: String { L10n.t("ios_task_backlog_placeholder", "What would bring it back? (optional)") }
    static var backlogConfirm: String { L10n.t("ios_task_backlog_confirm", "Move to Backlog") }

    static var errorStatus: String { L10n.t("ios_task_error_status", "Couldn’t update the status. Try again.") }
    static var errorUpdate: String { L10n.t("ios_task_error_update", "Couldn’t update the task. Try again.") }
    static var errorAssignee: String { L10n.t("ios_task_error_assignee", "Couldn’t update the assignee. Try again.") }
    static var assigneeConflict: String { L10n.t("ios_task_assignee_conflict", "Someone else just changed the assignee.") }
    static var staleA11y: String { L10n.t("ios_task_stale_a11y", "no update for 3 days") }

    /// Mine's groups (§15.3).
    static var groupAssigned: String { L10n.t("ios_tasks_group_assigned", "Assigned to you") }
    static var groupStarted: String { L10n.t("ios_tasks_group_started", "Started by you") }
}
