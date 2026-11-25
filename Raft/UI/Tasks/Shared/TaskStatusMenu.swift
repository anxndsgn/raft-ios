import SwiftUI

/// The statuses as a `Picker` (§15.5 status menu): menu order, a 14 square image each, the
/// current one ticked by the system; "Reopen to Todo" when the task is Closed. In review is not
/// offered: a task in review shows In progress ticked. Use it inside a `Menu` (`TaskStatusMenu`)
/// or directly in a row's `.contextMenu`. `onPick` gets only real changes; the caller sends
/// Backlog through `backlogReasonAlert` first.
struct TaskStatusPicker: View {
    let current: TaskStatus
    let onPick: (TaskStatus) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Picker(selection: Binding(get: { current.groupKey }, set: { picked in
            if picked != current.groupKey { onPick(picked) }
        })) {
            ForEach(TaskStatus.menuOrder, id: \.self) { status in
                Label {
                    Text(verbatim: TaskStrings.menuTitle(status, current: current))
                } icon: {
                    // A plain `Image` (menus keep only images as item icons).
                    Image(uiImage: TaskStatusSquare.image(status: status, dark: scheme == .dark, scale: displayScale))
                        .renderingMode(.original)
                }
                .tag(status)
            }
        } label: {
            Text(verbatim: TaskStrings.status)
        }
        .pickerStyle(.inline)
    }
}

/// A system `Menu` holding `TaskStatusPicker`, labelled by an editable `TaskStatusChip` unless
/// given another label (WP2 row menus, WP3 facts card).
struct TaskStatusMenu<MenuLabel: View>: View {
    let current: TaskStatus
    let onPick: (TaskStatus) -> Void
    @ViewBuilder var label: () -> MenuLabel

    init(current: TaskStatus, onPick: @escaping (TaskStatus) -> Void, @ViewBuilder label: @escaping () -> MenuLabel) {
        self.current = current
        self.onPick = onPick
        self.label = label
    }

    var body: some View {
        Menu {
            TaskStatusPicker(current: current, onPick: onPick)
        } label: {
            label()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
    }
}

extension TaskStatusMenu where MenuLabel == TaskStatusChip {
    init(current: TaskStatus, onPick: @escaping (TaskStatus) -> Void) {
        self.init(current: current, onPick: onPick) { TaskStatusChip(status: current, editable: true) }
    }
}

extension View {
    /// 42e: "Move #12 to Backlog" with an optional one-line reason (≤ 500 characters). Confirm
    /// passes the trimmed reason, or nil when it is blank.
    func backlogReasonAlert(task: TaskItem?, isPresented: Binding<Bool>, onConfirm: @escaping (String?) -> Void) -> some View {
        modifier(BacklogReasonAlert(number: task?.number, isPresented: isPresented, onConfirm: onConfirm))
    }
}

private struct BacklogReasonAlert: ViewModifier {
    let number: Int?
    @Binding var isPresented: Bool
    let onConfirm: (String?) -> Void
    @State private var reason = ""

    func body(content: Content) -> some View {
        content.alert(Text(verbatim: TaskStrings.backlogTitle(number ?? 0)), isPresented: $isPresented) {
            TextField(text: $reason) { Text(verbatim: TaskStrings.backlogPlaceholder) }
                .onChange(of: reason) { _, text in
                    if text.count > 500 { reason = String(text.prefix(500)) }
                }
            Button(role: .cancel) {
                reason = ""
            } label: {
                Text(verbatim: L10n.t("common_cancel", "Cancel"))
            }
            Button {
                let text = RaftAPI.backlogReason(reason, for: .backlog)
                reason = ""
                onConfirm(text)
            } label: {
                Text(verbatim: TaskStrings.backlogConfirm)
            }
            .keyboardShortcut(.defaultAction)
        }
    }
}
