import SwiftUI

/// One task in a list card (§15.3): the 14 status square, the title (SG Medium 16/22, two lines),
/// and a meta line: `#12` · `#channel` · comments · assignee · time. The time turns
/// `raftWarning` when an open task has had no activity for 3 days. Done and Closed titles are
/// secondary. VoiceOver reads the row as one sentence.
struct TaskRow: View {
    let task: TaskItem
    /// The assignee's avatar (nil = unassigned, or hidden).
    var assignee: Persona?
    /// "ship-mobile" (without `#`); nil hides it.
    var channelName: String?
    /// Off in a channel's own list.
    var showsChannel = true
    /// Off inside "Assigned to you".
    var showsAssignee = true
    var now = Date()

    @Environment(\.dynamicTypeSize) private var typeSize

    private var isStale: Bool { TaskGrouping.isStale(task, now: now) }
    private var replies: Int { task.conversationReplyCount }
    private var channelText: String? {
        guard showsChannel, let channelName, !channelName.isEmpty else { return nil }
        return "#" + channelName
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            TaskStatusSquare(status: task.status, size: 14)
                .padding(.top, 3)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: task.displayTitle)
                    .raftFont(.rowTitleMedium)
                    .foregroundStyle(task.status.isFinished ? Color.raftTextSecondary : Color.raftTextPrimary)
                    .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if typeSize.isAccessibilitySize {
                    // AX: the reference and channel on one line, the rest under it.
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) { reference }
                        HStack(spacing: 6) { trailing }
                    }
                } else {
                    HStack(spacing: 6) {
                        reference
                        Spacer(minLength: 8)
                        trailing
                    }
                }
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: TaskRow.accessibilityLabel(
            task: task,
            assigneeName: showsAssignee ? assignee?.name : nil,
            channelName: showsChannel ? channelName : nil,
            stale: isStale,
            now: now
        )))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("task-row-\(task.number)")
    }

    @ViewBuilder private var reference: some View {
        Text(verbatim: "#\(task.number)")
            .raftFont(.monoCaption)
            .foregroundStyle(Color.raftTextTertiary)
            .lineLimit(1)
            .fixedSize()
        if let channelText {
            // The channel name gives way first when the line is long.
            Text(verbatim: channelText)
                .raftFont(.caption)
                .foregroundStyle(Color.raftTextTertiary)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(-1)
        }
    }

    @ViewBuilder private var trailing: some View {
        if replies > 0 {
            HStack(spacing: 3) {
                Image(systemName: "bubble.left")
                    .font(.system(size: 11))
                Text(verbatim: String(replies))
                    .raftFont(.monoCaption)
            }
            .foregroundStyle(Color.raftTextTertiary)
            .fixedSize()
        }
        if showsAssignee, let assignee {
            AvatarView(persona: assignee, size: .xs, showsPresence: assignee.kind == .agent, ringColor: .raftCard)
                .padding(.trailing, assignee.kind == .agent ? 3 : 0)
        }
        if let date = task.activityDate {
            Text(verbatim: RaftFormat.listTime(date, now: now))
                .raftFont(.monoCaption)
                .foregroundStyle(isStale ? Color.raftWarning : Color.raftTextTertiary)
                .lineLimit(1)
                .fixedSize()
        }
    }

    /// "#12, Fix login crash on iPad, In progress, assigned to Ruby, ship-mobile, 3 messages,
    /// updated 2 hours ago" (+ ", no update for 3 days").
    static func accessibilityLabel(task: TaskItem, assigneeName: String?, channelName: String?, stale: Bool, now: Date = Date()) -> String {
        var parts = ["#\(task.number)", task.displayTitle, task.status.name]
        if let assigneeName, !assigneeName.isEmpty {
            parts.append(L10n.f("ios_tasks_row_assigned", "assigned to %1$@", assigneeName))
        }
        if let channelName, !channelName.isEmpty { parts.append(channelName) }
        if task.conversationReplyCount > 0 {
            parts.append(L10n.f("ios_tasks_messages_count", "%1$d messages", task.conversationReplyCount))
        }
        if let date = task.activityDate {
            parts.append(L10n.f("ios_tasks_row_updated", "updated %1$@", RaftFormat.spoken(date, now: now)))
        }
        if stale { parts.append(TaskStrings.staleA11y) }
        return parts.joined(separator: ", ")
    }
}

#if DEBUG
#Preview("Rows") {
    let base = TaskItem(id: "t1", revision: 1, number: 12, channelId: "c1", channelName: "ship-mobile", title: "Fix login crash on iPad when restoring a session", status: .inProgress)
    var done = base
    done.status = .done
    return VStack(spacing: 0) {
        TaskRow(task: base, channelName: "ship-mobile")
        TaskRow(task: done, channelName: "ship-mobile")
    }
    .background(Color.raftCard)
}
#endif
