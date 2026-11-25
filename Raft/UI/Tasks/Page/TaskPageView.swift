import SwiftUI

/// A task's page (42): resolves `ref`, then the task head over its conversation.
/// WP1 stub with the final initializer; WP3 fills it.
struct TaskPageView: View {
    let ref: TaskRef

    var body: some View {
        Text(verbatim: "TODO: Task page (WP3)")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(TaskStrings.taskNumber(ref.number))
    }
}
