import SwiftUI

/// A channel's task list (41), pushed from the chat's ⋯ menu or Channel info
/// (`AppRoute.channelTasks`): the search field (client-side: `#12`, `12` or title words) and the
/// filter bar without Channel (client-side too), then the status groups with Backlog, Done and
/// Closed folded — or the board, switched by the circle beside the plus (kept per server, apart
/// from the Tasks tab's). Rows and cards leave out the channel. The filters last as long as the
/// page; the sort is the Tasks tab's. The plus opens the New task sheet locked to this channel.
struct ChannelTasksView: View {
    let channelId: String

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace

    @State private var search = ""
    @FocusState private var searchFocused: Bool
    @State private var showsSkeleton = false
    @State private var newTask: NewTaskOrigin?
    @State private var rowActions = TaskRowActions()
    @State private var filters = TaskFilters()
    @State private var showsAssigneeFilter = false
    @State private var showsCreatorFilter = false
    /// The board's column while the page is open.
    @State private var boardColumn: String?

    private var store: TaskStore { workspace.taskStore }
    private var prefs: TaskListPrefs { store.prefs }
    private var mode: TaskViewMode { prefs.channelView }
    private var result: TaskListResult { store.channel[channelId] ?? TaskListResult() }
    private var canWrite: Bool { store.canWrite(channelId: channelId) }
    private var directMessage: DirectMessageChannel? {
        workspace.channelList.directMessages.first { $0.id == channelId }
    }

    /// The channel's name without `#` (from the channel list, else from its tasks).
    private var name: String {
        if let channel = workspace.channelList.channel(id: channelId) { return channel.name }
        return store.tasks(result.ids).lazy.compactMap(\.channelName).first ?? ""
    }

    /// "#ship-mobile"; a DM's peer by name.
    private var place: String {
        if let directMessage { return directMessage.peerDisplayName ?? directMessage.peerName }
        return name.isEmpty ? "" : "#" + name
    }

    var body: some View {
        ZStack {
            if mode == .board {
                boardPage
                    .transition(.opacity)
            } else {
                listPage
                    .transition(.opacity)
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .raftNavigationTitle(TaskListStrings.title, subtitle: place.isEmpty ? nil : place)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                TaskViewToggle(mode: Bindable(prefs).channelView, identifier: "channel-tasks-view-toggle")
            }
            if canWrite {
                // Two glass circles, not one shared capsule.
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        newTask = .channel(channelId)
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 17, weight: .semibold))
                    }
                    .accessibilityLabel(Text(verbatim: TaskStrings.newTask))
                    .raftLargeContent(systemImage: "plus", label: TaskStrings.newTask)
                    .accessibilityIdentifier("channel-tasks-new")
                }
            }
        }
        .resolvesAvatars(workspace.directory, avatarNeeds)
        .task { await store.loadChannel(channelId) }
        .task(id: result.phase == .loading) {
            showsSkeleton = false
            guard result.phase == .loading else { return }
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { showsSkeleton = true }
        }
        .sheet(item: $newTask) { origin in
            NewTaskSheet(origin: origin) { task in
                newTask = nil
                model.openTask(task)
            }
        }
        .sheet(isPresented: $showsAssigneeFilter) {
            AssigneePicker(channelId: nil, mode: .multi(selection: actorSelection(\.assignees)))
        }
        .sheet(isPresented: $showsCreatorFilter) {
            AssigneePicker(channelId: nil, mode: .creators(selection: actorSelection(\.creators)))
        }
        .taskRowActions(rowActions)
    }

    // MARK: Header

    @ViewBuilder private var header: some View {
        TaskSearchField(text: $search, focus: $searchFocused)
            .padding(.top, 6)
            .padding(.bottom, 12)
        TaskFilterBar(
            filters: $filters,
            sort: Bindable(prefs).sort,
            labels: TaskFilterLabels.live(workspace),
            showsChannel: false,
            open: openFilter
        )
        .padding(.bottom, 12)
    }

    // MARK: List

    private var listPage: some View {
        let groups = store.channelGroups(channelId, search: search, filters: filters)
        return ScrollView {
            LazyVStack(spacing: 0) {
                header
                listContent(groups)
                Color.clear.frame(height: 24)
            }
        }
        .refreshable { await store.refreshChannel(channelId) }
    }

    @ViewBuilder private func listContent(_ groups: [TaskGroup]) -> some View {
        switch result.phase {
        case .idle, .loading:
            if showsSkeleton {
                TaskListSkeleton()
                    .transition(.opacity)
            }
        case .failed:
            failure
        case .loaded:
            banner
            if groups.isEmpty {
                empty
            } else {
                ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                    TaskGroupSection(group: group, context: .channel, actions: rowActions, showsChannel: false, top: index == 0 ? 0 : 24)
                }
            }
        }
    }

    // MARK: Board

    private var boardPage: some View {
        let columns = store.channelBoardColumns(channelId, search: search, filters: filters)
        let isEmpty = columns.allSatisfy(\.tasks.isEmpty)
        return VStack(spacing: 0) {
            // Fixed, above the board: no pull reaches it, and nothing below draws over the chips.
            VStack(spacing: 0) { header }
                .zIndex(1)
            switch result.phase {
            case .loaded where !isEmpty:
                VStack(spacing: 0) {
                    banner
                    TaskBoardView(columns: columns, actions: rowActions, showsChannel: false, position: $boardColumn, resetKey: AnyHashable(filters)) {
                        await store.refreshChannel(channelId)
                    }
                }
                .ignoresSafeArea(.container, edges: .bottom)
            case .idle, .loading:
                if showsSkeleton {
                    TaskBoardSkeleton()
                        .transition(.opacity)
                        .ignoresSafeArea(.container, edges: .bottom)
                } else {
                    Color.clear
                }
            default:
                ScrollView {
                    VStack(spacing: 0) {
                        if case .failed = result.phase {
                            failure
                        } else {
                            banner
                            empty
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 24)
                }
                .refreshable { await store.refreshChannel(channelId) }
            }
        }
    }

    // MARK: States

    private var failure: some View {
        LoadErrorView(title: TaskListStrings.loadError, top: 64) {
            Task { await store.loadChannel(channelId) }
        }
    }

    @ViewBuilder private var banner: some View {
        if result.errorWhileLoaded != nil {
            TaskLoadBanner {
                Task { await store.loadChannel(channelId) }
            }
            .padding(.bottom, 16)
        }
    }

    @ViewBuilder private var empty: some View {
        if result.ids.isEmpty {
            TaskNoneView(
                title: TaskListStrings.channelEmpty(place),
                newTask: canWrite ? { newTask = .channel(channelId) } : nil
            )
        } else {
            TaskNoMatchView {
                search = ""
                searchFocused = false
                filters.clear()
            }
        }
    }

    // MARK: Filters

    private func openFilter(_ kind: TaskFilterKind) {
        searchFocused = false
        switch kind {
        case .status, .channel: break
        case .assignee: showsAssigneeFilter = true
        case .creator: showsCreatorFilter = true
        }
    }

    private func actorSelection(_ path: WritableKeyPath<TaskFilters, [AssigneeFilter]>) -> Binding<Set<AssigneeFilter>> {
        Binding {
            Set(filters[keyPath: path])
        } set: { selection in
            filters[keyPath: path] = TasksView.mergeAssignees(filters[keyPath: path], selection)
        }
    }

    private var avatarNeeds: AvatarNeeds {
        var needs = AvatarNeeds()
        needs.add(channel: channelId)
        for task in store.channelTasks(channelId, search: search, filters: filters) {
            if let assignee = task.assignee { needs.add(type: assignee.type, id: assignee.id) }
        }
        return needs
    }
}
