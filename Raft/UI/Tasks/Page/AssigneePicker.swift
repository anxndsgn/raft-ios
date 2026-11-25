import SwiftUI

/// What the single-select picker hands back (42d). The caller maps it to a write: `.me` →
/// `claim`, `.unassigned` → `unclaim` when I hold it (else `assign(nil)`), `.actor` → `assign`.
enum AssigneeChoice: Hashable, Sendable {
    case me
    case unassigned
    case actor(TaskActor)
}

/// The Assignee sheet (42d): Assign to me / Unassigned, People A–Z, Agents A–Z, search.
/// `.single` sets a task's assignee (task page); `.multi` picks filter values (WP2's Tasks filter,
/// with Unassigned as a toggle and no "Assign to me").
/// WP1 stub with the final initializer; WP3 fills it.
struct AssigneePicker: View {
    enum Mode {
        case single(current: TaskActor?, onPick: (AssigneeChoice) -> Void)
        case multi(selection: Binding<Set<AssigneeFilter>>)
    }

    /// The channel whose members are offered; nil = everyone on the server (the Tasks filter).
    let channelId: String?
    let mode: Mode

    var body: some View {
        Text(verbatim: "TODO: Assignee picker (WP3)")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .presentationDetents([.medium, .large])
    }
}
