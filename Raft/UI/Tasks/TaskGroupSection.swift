import SwiftUI

/// One group of a task list (§15.3): the header (title, count, and for a foldable group a
/// chevron that turns −90° when folded) over a `RaftGroupCard` of `TaskRow`s with 40-inset
/// hairlines. Folds are kept per server in `TaskListPrefs.collapsed`.
struct TaskGroupSection: View {
    let group: TaskGroup
    let context: TaskListContext
    let actions: TaskRowActions
    var showsChannel = true
    /// The space above the header (24 between groups, 0 for the first).
    var top: CGFloat = 24

    @Environment(Workspace.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var store: TaskStore { workspace.taskStore }
    private var key: String { group.collapseKey(context) }
    /// Backlog, Done and Closed fold (the old app's foldable groups); the working groups don't.
    private var foldable: Bool { TaskGroupSection.isFoldable(group) }
    private var collapsed: Bool { foldable && store.prefs.isCollapsed(key) }

    static func isFoldable(_ group: TaskGroup) -> Bool {
        guard let status = group.status else { return false }
        return status == .backlog || status == .done || status == .closed
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if !collapsed {
                let tasks = group.tasks
                let lastIndex = tasks.count - 1
                RaftGroupCard {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                            if index > 0 { RowDivider(inset: 40) }
                            row(task)
                                .environment(\.raftCardRowEdges, RaftCardRowEdges(top: index == 0, bottom: index == lastIndex))
                        }
                    }
                }
                .transition(.opacity)
            }
        }
        .padding(.top, top)
    }

    // MARK: Header

    @ViewBuilder private var header: some View {
        let label = HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: group.title)
                .raftFont(.footnoteStrong)
                .foregroundStyle(Color.raftTextSecondary)
            Text(verbatim: String(group.tasks.count))
                .raftFont(.monoCaption)
                .foregroundStyle(Color.raftTextTertiary)
            Spacer(minLength: 8)
            if foldable {
                chevron
            }
        }
        .padding(.horizontal, 30)

        if foldable {
            Button {
                let animation: Animation = reduceMotion ? .easeInOut(duration: 0.15) : .snappy(duration: 0.2)
                withAnimation(animation) { store.prefs.toggleCollapsed(key) }
            } label: {
                // A 44pt target without moving the layout.
                label
                    .padding(.vertical, 13)
                    .contentShape(Rectangle())
                    .padding(.vertical, -13)
            }
            .buttonStyle(.plain)
            .padding(.bottom, collapsed ? 0 : 8)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: TaskGroupSection.headerA11y(group, collapsed: collapsed, foldable: true)))
            .accessibilityAddTraits([.isHeader, .isButton])
            .accessibilityIdentifier("tasks-group-\(group.id)")
        } else {
            label
                .padding(.bottom, 8)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: TaskGroupSection.headerA11y(group, collapsed: false, foldable: false)))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("tasks-group-\(group.id)")
        }
    }

    @ViewBuilder private var chevron: some View {
        if reduceMotion {
            // Reduce Motion: the symbol is swapped, not turned.
            Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color.raftTextTertiary)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "chevron.down")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color.raftTextTertiary)
                .rotationEffect(.degrees(collapsed ? -90 : 0))
                .accessibilityHidden(true)
        }
    }

    /// "Done, 12 tasks, collapsed" (a foldable group) or "In progress, 3 tasks".
    static func headerA11y(_ group: TaskGroup, collapsed: Bool, foldable: Bool) -> String {
        guard foldable else {
            return L10n.f("ios_tasks_group_count_a11y", "%1$@, %2$d tasks", group.title, group.tasks.count)
        }
        let state = collapsed ? L10n.t("ios_tasks_collapsed", "collapsed") : L10n.t("ios_tasks_expanded", "expanded")
        return L10n.f("ios_tasks_group_a11y", "%1$@, %2$d tasks, %3$@", group.title, group.tasks.count, state)
    }

    // MARK: Rows

    private func row(_ task: TaskItem) -> some View {
        let showsAssignee = group.id != "assigned"
        return NavigationLink(value: AppRoute.task(TaskRef(task))) {
            TaskRow(
                task: task,
                assignee: showsAssignee ? persona(task.assignee) : nil,
                channelName: showsChannel ? channelName(task) : nil,
                showsChannel: showsChannel,
                showsAssignee: showsAssignee
            )
        }
        .buttonStyle(RowButtonStyle())
        .raftRowContextMenu { actions.menu(for: task) }
        .task(id: TaskStore.needsDetail(task) ? task.id : nil) {
            guard TaskStore.needsDetail(task) else { return }
            // Rows flung past are not read.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await store.prefetchDetail(task)
        }
    }

    private func persona(_ actor: TaskActor?) -> Persona? {
        guard let actor else { return nil }
        return workspace.directory.persona(type: actor.isAgent ? "agent" : "user", id: actor.id, name: actor.name)
    }

    private func channelName(_ task: TaskItem) -> String? {
        task.channelName ?? workspace.channelList.channel(id: task.channelId)?.name
    }
}

// MARK: Row menu

/// The long-press menu of a task row and what its items do (§15.3): the status picker (Backlog
/// asks for a reason first), Assign to me / Unassign me, Open in channel. Without write access
/// only Open in channel. Writes report failures in a toast; haptics per §15.10. A list keeps
/// one as `@State` and attaches `.taskRowActions(_:)` for the alert and haptics.
@MainActor
@Observable
final class TaskRowActions {
    var backlogTask: TaskItem?
    var showsBacklog = false
    private(set) var selectionTick = 0
    private(set) var successTick = 0
    private(set) var errorTick = 0

    @ObservationIgnored private weak var store: TaskStore?
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var workspace: Workspace?

    func attach(model: AppModel, workspace: Workspace) {
        self.model = model
        self.workspace = workspace
        store = workspace.taskStore
    }

    @ViewBuilder func menu(for task: TaskItem) -> some View {
        if let store, store.canEdit(task) {
            TaskStatusPicker(current: task.status) { [weak self] status in
                self?.pick(status, for: task)
            }
            if store.canAssign(task) {
                if store.isMe(task.assignee) {
                    Button {
                        self.unclaim(task)
                    } label: {
                        Label(TaskStrings.unassignMe, systemImage: "person.crop.circle.badge.minus")
                    }
                } else {
                    Button {
                        self.claim(task)
                    } label: {
                        Label(TaskStrings.assignToMe, systemImage: "person.crop.circle.badge.checkmark")
                    }
                }
            }
        }
        Button {
            self.openInChannel(task)
        } label: {
            Label(TaskStrings.openInChannel, systemImage: "bubble.left.and.text.bubble.right")
        }
    }

    func pick(_ status: TaskStatus, for task: TaskItem) {
        if status == .backlog {
            backlogTask = task
            showsBacklog = true
            return
        }
        setStatus(task, status, reason: nil)
    }

    func confirmBacklog(reason: String?) {
        guard let task = backlogTask else { return }
        backlogTask = nil
        setStatus(task, .backlog, reason: reason)
    }

    private func setStatus(_ task: TaskItem, _ status: TaskStatus, reason: String?) {
        guard let store else { return }
        selectionTick += 1
        Task {
            let result = await store.setStatus(task, to: status, reason: reason)
            if case .failure(let error) = result { fail(error, fallback: TaskStrings.errorStatus) }
        }
    }

    private func claim(_ task: TaskItem) {
        guard let store else { return }
        Task {
            switch await store.claim(task) {
            case .success: successTick += 1
            case .failure(let error): fail(error, fallback: TaskStrings.errorAssignee)
            }
        }
    }

    private func unclaim(_ task: TaskItem) {
        guard let store else { return }
        Task {
            switch await store.unclaim(task) {
            case .success: successTick += 1
            case .failure(let error): fail(error, fallback: TaskStrings.errorAssignee)
            }
        }
    }

    private func openInChannel(_ task: TaskItem) {
        guard let model else { return }
        let list = workspace?.channelList
        let isDM = task.channelType == "dm" || list?.isDirectMessage(task.channelId) == true
        let title = task.channelName ?? list?.channel(id: task.channelId)?.name ?? ""
        model.push(.conversation(ConversationRef(
            channelId: task.channelId,
            title: title,
            kind: isDM ? .directMessage : .channel,
            focusMessageId: task.hostMessageId ?? task.messageId
        )))
    }

    private func fail(_ error: TaskActionError, fallback: String) {
        errorTick += 1
        model?.showToast(.failure(error.message(fallback: fallback)))
    }
}

extension View {
    /// The Backlog reason alert and the haptics of a list's row menus.
    func taskRowActions(_ actions: TaskRowActions) -> some View {
        modifier(TaskRowActionsModifier(actions: actions))
    }
}

private struct TaskRowActionsModifier: ViewModifier {
    @Bindable var actions: TaskRowActions
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace

    func body(content: Content) -> some View {
        content
            .backlogReasonAlert(task: actions.backlogTask, isPresented: $actions.showsBacklog) { reason in
                actions.confirmBacklog(reason: reason)
            }
            .sensoryFeedback(.selection, trigger: actions.selectionTick)
            .sensoryFeedback(.success, trigger: actions.successTick)
            .sensoryFeedback(.error, trigger: actions.errorTick)
            .onAppear { actions.attach(model: model, workspace: workspace) }
    }
}
