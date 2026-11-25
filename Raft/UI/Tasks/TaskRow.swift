import SwiftUI

/// One task in a list (§15.3). WP1 stub; WP2 owns it (and may change this initializer: only
/// WP2's lists use it).
struct TaskRow: View {
    let task: TaskItem
    /// Off in a channel's own list.
    var showsChannel = true
    /// Off inside "Assigned to you".
    var showsAssignee = true

    var body: some View {
        HStack(spacing: 12) {
            TaskStatusSquare(status: task.status)
            Text(verbatim: task.displayTitle)
                .raftFont(.body)
                .foregroundStyle(task.status.isFinished ? Color.raftTextSecondary : Color.raftTextPrimary)
                .lineLimit(2)
            Spacer(minLength: 0)
            Text(verbatim: "#\(task.number)")
                .raftFont(.monoCaption)
                .foregroundStyle(Color.raftTextTertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}
