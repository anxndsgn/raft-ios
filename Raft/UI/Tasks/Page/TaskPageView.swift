import SwiftUI
import UIKit

/// A task's page (42): resolves `ref`, then the task head over its conversation (`ChatView` with
/// a `TaskPageContext`). Without a conversation to show (read-only mode, an older task, a failed
/// request) the head stands alone; deleted (404 or a live `task:deleted`), the empty state.
struct TaskPageView: View {
    let ref: TaskRef
    @Environment(Workspace.self) private var workspace

    var body: some View {
        TaskPageScreen(ref: ref, tasks: workspace.taskStore)
    }
}

private struct TaskPageScreen: View {
    @State private var model: TaskPageModel
    @Environment(Workspace.self) private var workspace
    /// The push that shows the page has finished. Until then the page keeps the body it opened
    /// with (`TaskHeadOnlyPage`): a body swapped out while the push still runs (head only → chat
    /// once the task and its discussion are known, which a cached task is at once) left SwiftUI's
    /// navigation bar hidden on the page underneath. After Back or a swipe back Tasks had no
    /// title, filter or +, and its list sat under the status bar.
    @State private var pushSettled = false
    /// The discussion whose store is ready to open at its first messages (`rewindToOldest`):
    /// a held store showing a later window is emptied first, so the chat's first frame is the
    /// head over the first messages, not that window under it (§15.5).
    @State private var preparedDiscussion: String?

    init(ref: TaskRef, tasks: TaskStore) {
        _model = State(initialValue: TaskPageModel(ref: ref, tasks: tasks))
    }

    var body: some View {
        content
            .modifier(TaskPageDialogs(model: model))
            .sensoryFeedback(.selection, trigger: model.selectionTick)
            .sensoryFeedback(.success, trigger: model.successTick)
            .sensoryFeedback(.error, trigger: model.errorTick)
            .task { await model.load() }
            .task(id: model.taskId) { await model.loadHistoryCount() }
            .task(id: DiscussionKey(settled: pushSettled, channelId: model.conversationRef?.channelId)) {
                guard pushSettled, let conversation = model.conversationRef else { return }
                workspace.conversation(for: conversation).rewindToOldest()
                preparedDiscussion = conversation.channelId
            }
            .background {
                AppearanceSettled { pushSettled = true }
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }

    @ViewBuilder private var content: some View {
        if model.isDeleted {
            TaskDeletedView(number: model.number)
        } else if pushSettled, let conversation = model.conversationRef, model.task != nil, preparedDiscussion == conversation.channelId {
            ChatView(
                store: workspace.conversation(for: conversation),
                ref: conversation,
                task: TaskPageContext(model: model),
                composer: workspace.composer(forKey: "chat:\(conversation.channelId)")
            )
        } else {
            TaskHeadOnlyPage(model: model)
        }
    }
}

private struct DiscussionKey: Hashable {
    let settled: Bool
    let channelId: String?
}

/// Calls `settled` once the page is on screen and its transition has ended (`viewDidAppear`),
/// each time it appears (the task page; message search, which focuses its field then).
struct AppearanceSettled: UIViewControllerRepresentable {
    let settled: () -> Void

    func makeUIViewController(context: Context) -> Controller { Controller(settled: settled) }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        private let settled: () -> Void

        init(settled: @escaping () -> Void) {
            self.settled = settled
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func loadView() {
            let view = UIView()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
            self.view = view
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            settled()
        }
    }
}

// MARK: Chat integration

/// What turns `ChatView` into the task page (42): it draws `TaskGlassTitle`, `TaskMoreMenu`,
/// `TaskHeadSection` and `TaskDiscussionEmpty` in its title, toolbar, stream and empty slots, and
/// asks for the composer's stand-in. The sheets and dialogs stay on `TaskPageView`.
@MainActor
struct TaskPageContext {
    let model: TaskPageModel

    /// The task's channel (Join joins it, not the conversation).
    var channelId: String { model.task?.channelId ?? model.ref.channelId }

    /// "ship-mobile" (no #).
    var channelName: String { model.channelName }

    /// `loadedCount`: the conversation's messages, when already loaded.
    func opensAtTop(loadedCount: Int?) -> Bool { model.opensAtTop(loadedCount: loadedCount) }

    /// The bar standing in for the composer without write access (42i), made from the chat's
    /// join bar for the task's channel; nil when the person can write.
    func composerJoin(_ join: ComposerJoin) -> ComposerJoin? {
        TaskPageContext.bar(model.access.bar, join: join)
    }

    static func bar(_ bar: TaskPageAccess.Bar, join: ComposerJoin) -> ComposerJoin? {
        var result = join
        switch bar {
        case .none:
            return nil
        case .join(let name):
            result.message = L10n.f("ios_task_join_to_work", "Join %1$@ to work on this task", name)
            result.buttonTitle = L10n.t("ios_task_join", "Join")
        case .archived:
            result.message = L10n.t("ios_task_archived", "This channel is archived.")
            result.showsButton = false
        case .legacy:
            result.message = L10n.t("ios_task_legacy", "This is an older task and can’t be changed here.")
            result.showsButton = false
        }
        return result
    }
}

// MARK: Writes with their toasts

/// Runs the page's writes and reports failures in a toast: the server's sentence, else the
/// fallback (§15.9). Haptics come from the model's ticks.
@MainActor
enum TaskPageActions {
    /// A status from the menu: Backlog asks for its reason first.
    static func pick(status: TaskStatus, model: TaskPageModel, app: AppModel) {
        guard status != model.task?.status else { return }
        if status == .backlog {
            model.askingBacklog = true
            return
        }
        Task { await setStatus(status, model: model, app: app) }
    }

    static func setStatus(_ status: TaskStatus, reason: String? = nil, model: TaskPageModel, app: AppModel) async {
        guard let result = await model.setStatus(status, reason: reason) else { return }
        if case .failure(let error) = result {
            app.showToast(.failure(error.message(fallback: TaskStrings.errorStatus)))
        }
    }

    static func claim(model: TaskPageModel, app: AppModel) async {
        guard let result = await model.claim() else { return }
        if case .failure(let error) = result {
            app.showToast(.failure(error.message(fallback: TaskStrings.errorAssignee)))
        }
    }

    /// The picker's choice. True: close the sheet (done, or nothing to send). A failure keeps it
    /// open; a 409 says someone else just changed the assignee (the ticks follow the reload).
    static func pick(_ choice: AssigneeChoice, model: TaskPageModel, app: AppModel) async -> Bool {
        guard let result = await model.pick(choice) else { return true }
        switch result {
        case .success:
            return true
        case .failure(.conflict):
            app.showToast(.failure(TaskStrings.assigneeConflict))
            return false
        case .failure(let error):
            app.showToast(.failure(error.message(fallback: TaskStrings.errorAssignee)))
            return false
        }
    }

    /// 42h: pops back and says "Deleted #12"; a failure stays with a toast.
    static func delete(model: TaskPageModel, app: AppModel) async {
        let number = model.number
        guard let result = await model.delete() else { return }
        switch result {
        case .success:
            app.pop()
            app.showToast(.success(L10n.f("ios_task_deleted_toast", "Deleted #%1$d", number)))
        case .failure(let error):
            app.showToast(.failure(error.message(fallback: L10n.t("ios_task_delete_failed", "Couldn’t delete the task. Try again."))))
        }
    }

    /// Open in channel: the channel (or DM) at the task's host message, highlighted there.
    static func openInChannel(_ task: TaskItem, focus: String?, channelName: String, app: AppModel, workspace: Workspace) {
        let channels = workspace.channelList
        let isDirectMessage = channels.isDirectMessage(task.channelId) || task.channelType?.lowercased() == "dm"
        let title = isDirectMessage ? (channels.row(id: task.channelId)?.title ?? channelName) : channelName
        app.push(.conversation(ConversationRef(
            channelId: task.channelId,
            title: title,
            kind: isDirectMessage ? .directMessage : .channel,
            focusMessageId: focus
        )))
    }

    /// Copy link: the task's reference, `#ship-mobile:#12`.
    static func copyLink(_ task: TaskItem, channelName: String, app: AppModel) {
        UIPasteboard.general.string = task.refText(channelName: channelName.isEmpty ? nil : channelName)
        app.showToast(L10n.t("common_copied", "Copied"))
    }
}

// MARK: Sheets and dialogs

/// The Backlog reason alert (42e), the assignee picker (42d), the edit sheet (42f) and the delete
/// confirmation (42h), on the page whichever body it shows.
private struct TaskPageDialogs: ViewModifier {
    @Bindable var model: TaskPageModel
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content
            .backlogReasonAlert(task: model.task, isPresented: $model.askingBacklog) { reason in
                Task { await TaskPageActions.setStatus(.backlog, reason: reason, model: model, app: app) }
            }
            .sheet(isPresented: $model.pickingAssignee) {
                AssigneePicker(
                    channelId: model.task?.channelId ?? model.ref.channelId,
                    mode: .single(current: model.task?.assignee) { choice in
                        await TaskPageActions.pick(choice, model: model, app: app)
                    }
                )
            }
            .sheet(item: $model.editing) { request in
                TaskEditSheet(request: request, model: model)
            }
            .confirmationDialog(
                Text(verbatim: L10n.f("ios_task_delete_title", "Delete task #%1$d?", model.number)),
                isPresented: $model.confirmingDelete,
                titleVisibility: .visible
            ) {
                Button(role: .destructive) {
                    Task { await TaskPageActions.delete(model: model, app: app) }
                } label: {
                    Text(verbatim: L10n.t("ios_task_delete", "Delete task"))
                }
                Button(role: .cancel) {} label: {
                    Text(verbatim: L10n.t("common_cancel", "Cancel"))
                }
            } message: {
                Text(verbatim: L10n.t("ios_task_delete_detail", "This cannot be undone. The task’s discussion is deleted with it."))
            }
    }
}

// MARK: Title and toolbar outside the chat

extension View {
    /// The task page's bars when the head shows without `ChatView`, as a chat's (main's header
    /// system): with horizontal bars the capsule, back and ⋯ float over the content
    /// (`floatingGlassHeader`, which sets `topInset` for the scroll view's top content margin);
    /// with the vertical bar (Duo folded) the capsule is a `TopTitleBlock` drawn over the page
    /// (`topTitleOverlay`) and ⋯ stays in the bar.
    func taskPageChrome(model: TaskPageModel, verticalBar: Bool, typeSize: DynamicTypeSize, topInset: Binding<CGFloat>, scrollToHead: @escaping () -> Void) -> some View {
        let showsMenu = model.task != nil && !model.isDeleted
        return self
            .navigationTitle(Text(verbatim: TaskStrings.taskNumber(model.number)))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    if verticalBar {
                        Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
                    } else {
                        TaskGlassTitle(model: model, typeSize: typeSize, action: scrollToHead)
                    }
                }
                if verticalBar, showsMenu {
                    ToolbarItem(placement: .topBarTrailing) {
                        TaskMoreMenu(model: model)
                    }
                }
            }
            .safeAreaBar(edge: .top, spacing: 0) {
                if verticalBar {
                    TopTitleBlock(bottom: 8) { TaskGlassTitle(model: model, typeSize: typeSize, action: scrollToHead) }
                }
            }
            .topTitleOverlay(verticalBar) { TaskGlassTitle(model: model, typeSize: typeSize, action: scrollToHead) }
            .floatingGlassHeader(!verticalBar, topInset: topInset) {
                TaskGlassTitle(model: model, typeSize: typeSize, action: scrollToHead)
            } trailing: {
                if showsMenu {
                    TaskMoreMenu(model: model)
                        .menuStyle(.button)
                        .buttonStyle(FloatingHeaderButtonStyle())
                }
            } accessory: {
                EmptyView()
            }
    }
}

// MARK: Head only

/// The head alone: while the task loads (the skeleton), when it could not be loaded (Retry), and
/// when there is no discussion to show (read-only mode, an older task, a failed request).
private struct TaskHeadOnlyPage: View {
    let model: TaskPageModel
    @Environment(AppModel.self) private var app
    @Environment(Workspace.self) private var workspace
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position = ScrollPosition(edge: .top)
    @State private var composer = ComposerModel()
    @State private var joinFlow = ChannelJoinFlow()
    @FocusState private var composerFocused: Bool
    /// The floating glass title's bottom + 8 (`floatingGlassHeader`): the head starts under it.
    @State private var headerInset: CGFloat = 0

    var body: some View {
        VerticalBarReader { vertical in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if model.phase == .failed {
                        LoadErrorView(title: L10n.t("ios_task_load_failed", "Couldn’t load this task"), top: 72) {
                            Task { await model.retry() }
                        }
                    } else {
                        TaskHeadSection(model: model, showsDiscussionLine: model.discussion != .legacy)
                            .id(TaskHeadSection.id)
                        discussion
                    }
                }
                .scrollTargetLayout()
                .padding(.bottom, 24)
            }
            .contentMargins(.top, headerInset, for: .scrollContent)
            .scrollPosition($position)
            .background(Color.raftCanvas.ignoresSafeArea())
            // Soft under the status bar, and under the title's block with the vertical bar.
            .scrollEdgeEffectStyle(.soft, for: .top)
            // With the vertical bar (Duo folded) the head runs on below the bar standing in for
            // the composer: faded there, as the task page's discussion (`ChatView`).
            .scrollEdgeEffectStyle(vertical ? .soft : nil, for: .bottom)
            .scrollEdgeEffectHidden(!vertical, for: .bottom)
            .safeAreaBar(edge: .bottom) {
                if let join = bar {
                    ComposerPanel(mode: .task, model: composer, focus: $composerFocused, send: {}, join: join)
                        .composerBarInsets(focused: false)
                }
            }
            // As `composerPageBottom()`, while a bar stands in for the composer.
            .ignoresSafeArea(.container, edges: bar == nil ? [] : .bottom)
            .taskPageChrome(model: model, verticalBar: vertical, typeSize: typeSize, topInset: $headerInset) {
                withAnimation(.smooth(duration: 0.35)) { position.scrollTo(id: TaskHeadSection.id, anchor: .top) }
            }
            .taskRefLinks(taskStore: workspace.taskStore, model: app)
            .sensoryFeedback(.impact(weight: .light), trigger: joinFlow.tapTick)
            .sensoryFeedback(.success, trigger: joinFlow.successTick)
            .sensoryFeedback(.error, trigger: joinFlow.errorTick)
        }
    }

    /// Join / archived / older task; nothing while the task loads.
    private var bar: ComposerJoin? {
        guard model.task != nil else { return nil }
        let context = TaskPageContext(model: model)
        return context.composerJoin(joinFlow.bar(channelId: context.channelId, name: context.channelName, workspace: workspace, reduceMotion: reduceMotion))
    }

    @ViewBuilder private var discussion: some View {
        if model.task != nil {
            switch model.discussion {
            case .pending:
                ProgressView()
                    .tint(.raftTextSecondary)
                    .padding(.top, 24)
                    .accessibilityLabel(Text(L10n.t("ios_loading", "Loading")))
            case .unavailable:
                VStack(spacing: 12) {
                    Text(verbatim: L10n.t("ios_task_discussion_unavailable", "The discussion can’t be shown right now."))
                        .raftFont(.footnote)
                        .foregroundStyle(Color.raftTextTertiary)
                        .multilineTextAlignment(.center)
                    if !model.tasks.preferences.readOnly {
                        SecondaryButton(title: L10n.t("common_retry", "Retry"), compact: true) {
                            Task { await model.retry() }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 32)
                .padding(.top, 24)
            case .legacy, .ready:
                EmptyView()
            }
        }
    }
}

// MARK: Deleted

/// A deleted task (404, or `task:deleted` while open): the stone trash sticker, "This task was
/// deleted" and Back.
private struct TaskDeletedView: View {
    let number: Int
    @Environment(AppModel.self) private var app
    @State private var headerInset: CGFloat = 0

    var body: some View {
        ScrollView {
            EmptyStateView(title: L10n.t("ios_task_deleted_title", "This task was deleted"), top: 120) {
                IllustrationSticker(systemImage: "trash", color: .raftStone, side: 64, symbolSize: 28)
            } actions: {
                SecondaryButton(title: L10n.t("ios_back", "Back"), compact: true) { app.pop() }
                    .accessibilityIdentifier("task-deleted-back")
            }
        }
        .contentMargins(.top, headerInset, for: .scrollContent)
        .background(Color.raftCanvas.ignoresSafeArea())
        .raftNavigationTitle(TaskStrings.taskNumber(number), topInset: $headerInset) { EmptyView() }
        .accessibilityIdentifier("task-deleted")
    }
}
