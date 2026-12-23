import SwiftUI
import UIKit

// MARK: 83 Task chips under the source message (§19.4)

/// What the chip's long-press menu offers besides Open task.
enum MessageTaskChipAction: Equatable {
    case markDone
    case reopen

    /// Done / Closed → Reopen task; anything else → Mark as done.
    init(status: TaskStatus) {
        self = status.isFinished ? .reopen : .markDone
    }

    /// The status the action sets (reopen → Todo).
    var target: TaskStatus { self == .markDone ? .done : .todo }

    var title: String { self == .markDone ? MessageTaskChipStrings.markDone : MessageTaskChipStrings.reopen }
    var systemImage: String { self == .markDone ? "checkmark.circle" : "arrow.uturn.backward.circle" }
}

/// Marks a chip's task done or reopens it: optimistic through `TaskStore.setStatus` (rolled back
/// there on failure), with the "Marked #12 as done · Undo" toast; Undo puts back the status it
/// had before, whatever it was.
@MainActor
final class MessageTaskChipController {
    let store: TaskStore
    let toast: (RaftToastItem) -> Void
    let haptic: (UINotificationFeedbackGenerator.FeedbackType) -> Void

    init(
        store: TaskStore,
        toast: @escaping (RaftToastItem) -> Void,
        haptic: @escaping (UINotificationFeedbackGenerator.FeedbackType) -> Void = { UINotificationFeedbackGenerator().notificationOccurred($0) }
    ) {
        self.store = store
        self.toast = toast
        self.haptic = haptic
    }

    @discardableResult
    func perform(_ action: MessageTaskChipAction, on task: TaskItem) async -> Bool {
        let before = (store.task(id: task.id) ?? task).status
        let result = await store.setStatus(task, to: action.target)
        switch result {
        case .success(let updated):
            haptic(.success)
            if action == .markDone {
                toast(.success(MessageTaskChipStrings.markedDone(task.number), action: RaftToastItem.Action(title: MessageTaskChipStrings.undo) { [self] in
                    Task { await self.undo(updated, to: before) }
                }))
            }
            return true
        case .failure:
            haptic(.error)
            toast(.failure(MessageTaskChipStrings.updateFailed(task.number)))
            return false
        }
    }

    /// Undo: back to the status the task had before, whatever it was.
    func undo(_ task: TaskItem, to status: TaskStatus) async {
        let current = store.task(id: task.id) ?? task
        if case .failure = await store.setStatus(current, to: status) {
            haptic(.error)
            toast(.failure(MessageTaskChipStrings.updateFailed(task.number)))
        }
    }
}

/// The chips of the tasks made from one message: wrapped, 6 apart, under the body.
struct MessageTaskChips: View {
    let messageId: String
    let store: TaskStore
    var interactive = true

    @Environment(AppModel.self) private var app: AppModel?
    @Environment(Workspace.self) private var workspace: Workspace?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let tasks = store.tasks(fromMessage: messageId).filter { !store.isDeleted($0.id) }
        if !tasks.isEmpty {
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 6) { chips(tasks) }
                } else {
                    TaskChipFlow(spacing: 6) { chips(tasks) }
                }
            }
            .padding(.top, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.easeInOut(duration: 0.2), value: tasks.map(\.id))
            .allowsHitTesting(interactive)
            .accessibilityIdentifier("message-task-chips")
        }
    }

    @ViewBuilder private func chips(_ tasks: [TaskItem]) -> some View {
        ForEach(tasks) { task in
            MessageTaskChip(
                task: task,
                action: store.canEdit(task) && !store.preferences.readOnly ? MessageTaskChipAction(status: task.status) : nil,
                needsAnswer: workspace?.toAnswer.index.waiting(in: task) ?? false,
                open: { app?.openTask(task) },
                perform: { action in
                    guard let app else { return }
                    let controller = MessageTaskChipController(store: store, toast: { app.showToast($0) })
                    Task { await controller.perform(action, on: task) }
                }
            )
            .transition(.opacity)
        }
    }
}

/// Wraps chips like `FlowLayout`, but no chip is wider than the column: a long title is cut
/// (`83b`), not drawn past the edge.
struct TaskChipFlow: Layout {
    var spacing: CGFloat

    static func frames(sizes: [CGSize], width: CGFloat, spacing: CGFloat) -> [CGRect] {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        for raw in sizes {
            let size = CGSize(width: min(raw.width, width), height: raw.height)
            if x > 0, x + size.width > width {
                y += lineHeight + spacing
                x = 0
                lineHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return frames
    }

    private func sizes(_ subviews: Subviews, width: CGFloat) -> [CGSize] {
        subviews.map { subview in
            let ideal = subview.sizeThatFits(.unspecified)
            guard ideal.width > width else { return ideal }
            return subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let frames = Self.frames(sizes: sizes(subviews, width: width), width: width, spacing: spacing)
        let union = frames.reduce(CGRect.null) { $0.union($1) }
        return union.isNull ? .zero : CGSize(width: union.maxX, height: union.maxY)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = Self.frames(sizes: sizes(subviews, width: bounds.width), width: bounds.width, spacing: spacing)
        for (subview, frame) in zip(subviews, frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}

/// One chip: status square, `#12`, the title on one line (§19.4.2).
struct MessageTaskChip: View {
    let task: TaskItem
    /// nil: no write rights, the menu has Open task only.
    let action: MessageTaskChipAction?
    /// A question in the task waits on this person.
    var needsAnswer = false
    let open: () -> Void
    let perform: (MessageTaskChipAction) -> Void

    @ScaledMetric(relativeTo: .subheadline) private var height: CGFloat = 28
    @ScaledMetric(relativeTo: .subheadline) private var square: CGFloat = 14
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Button(action: open) {
            HStack(spacing: 6) {
                TaskStatusSquare(status: task.status, size: square)
                    .id(task.status)
                    .transition(.opacity)
                Text(verbatim: "#\(task.number)")
                    .font(.custom(RaftFont.monoBold, size: 13, relativeTo: .footnote))
                    .foregroundStyle(Color.raftTextSecondary)
                    .fixedSize()
                Text(verbatim: task.title)
                    .raftFont(.grotesk(RaftFont.medium, 14, relativeTo: .subheadline))
                    .foregroundStyle(task.status.isFinished ? Color.raftTextSecondary : Color.raftTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                // Never cut: the title gives way.
                if needsAnswer { NeedsAnswerTag() }
            }
            .padding(.leading, 7)
            .padding(.trailing, needsAnswer ? 4 : 10)
            .frame(minHeight: height)
            .animation(.easeInOut(duration: 0.2), value: task.status)
        }
        .buttonStyle(MessageTaskChipStyle(shape: shape, dark: scheme == .dark))
        .contextMenu {
            Section(MessageTaskChipStrings.menuHeader(task.number, task.status)) {
                Button(action: open) {
                    Label(MessageTaskChipStrings.openTask, systemImage: "arrow.up.forward.square")
                }
            }
            if let action {
                Section {
                    Button { perform(action) } label: {
                        Label(action.title, systemImage: action.systemImage)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(verbatim: MessageTaskChipStrings.a11y(task, needsAnswer: needsAnswer)))
        .accessibilityHint(Text(verbatim: MessageTaskChipStrings.openHint))
        .accessibilityAction { open() }
        .accessibilityActions {
            if let action {
                Button(action.title) { perform(action) }
            }
        }
        .accessibilityIdentifier("message-task-chip-\(task.number)")
    }
}

/// White card, 1.5 ink ring (plus the die-cut ring in dark); held down: ink 6% over it.
private struct MessageTaskChipStyle: ButtonStyle {
    let shape: RoundedRectangle
    let dark: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                shape.fill(Color.raftCard)
                    .overlay(shape.fill(Color.raftInk.opacity(configuration.isPressed ? 0.06 : 0)))
            }
            .overlay(shape.strokeBorder(Color.raftInk, lineWidth: RaftLine.ink))
            .background {
                if dark {
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .stroke(Color.raftDieCut, lineWidth: RaftLine.ink)
                        .padding(-0.75)
                }
            }
            .contentShape(.contextMenuPreview, shape)
            .contentShape(shape)
    }
}

// MARK: Strings (§19.7, final copy b12-copy.md)

enum MessageTaskChipStrings {
    static var openTask: String { L10n.t("ios_task_chip_open", "Open task") }
    static var markDone: String { L10n.t("ios_task_chip_mark_done", "Mark as done") }
    static var reopen: String { L10n.t("ios_task_chip_reopen", "Reopen task") }
    static var undo: String { L10n.t("ios_task_chip_undo", "Undo") }
    static var openHint: String { L10n.t("ios_task_chip_open_hint", "Opens the task") }
    static func markedDone(_ number: Int) -> String { L10n.f("ios_task_chip_marked_done", "Marked #%1$d as done", number) }
    static func updateFailed(_ number: Int) -> String { L10n.f("ios_task_chip_update_failed", "Couldn’t update #%1$d. Try again.", number) }
    /// "#12 · In progress".
    static func menuHeader(_ number: Int, _ status: TaskStatus) -> String { "#\(number) · \(TaskStrings.statusName(status))" }
    /// "Task 12, Fix login crash on iPad, In progress".
    static func a11y(_ task: TaskItem, needsAnswer: Bool = false) -> String {
        let label = L10n.f("ios_task_chip_a11y", "Task %1$d, %2$@, %3$@", task.number, task.title, TaskStrings.statusName(task.status))
        return needsAnswer ? "\(label), \(NeedsAnswerTag.text)" : label
    }
}
