import SwiftUI

/// The status chip (§15.1): 24 high, padding 8, radius 6, soft fill; a 10 square and SG SemiBold
/// 13 name; editable adds a 9pt bold `chevron.down`. The tap area reaches 44 high without
/// changing the look. Read as "Task status: In progress" (+ "Double-tap to change").
struct TaskStatusChip: View {
    let status: TaskStatus
    var editable = false

    @ScaledMetric(relativeTo: .footnote) private var height: CGFloat = 24

    var body: some View {
        HStack(spacing: 6) {
            TaskStatusSquare(status: status, size: 10)
            Text(verbatim: status.name)
                .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                .foregroundStyle(Color.raftTextPrimary)
                .lineLimit(1)
            if editable {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.raftTextSecondary)
                    .padding(.leading, -2)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 8)
        .frame(minHeight: height)
        .background(status.softFill, in: .rect(cornerRadius: 6, style: .continuous))
        .padding(.vertical, max(0, (44 - height) / 2))
        .contentShape(Rectangle())
        .padding(.vertical, -max(0, (44 - height) / 2))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: TaskStrings.statusA11y(status)))
        .accessibilityHint(editable ? Text(verbatim: TaskStrings.statusHint) : Text(verbatim: ""))
    }
}

#if DEBUG
#Preview("Chips") {
    VStack(alignment: .leading, spacing: 8) {
        ForEach(TaskStatus.allCases, id: \.self) { status in
            HStack {
                TaskStatusChip(status: status)
                TaskStatusChip(status: status, editable: true)
            }
        }
    }
    .padding()
}
#endif
