import SwiftUI

/// The Tasks tab's root (40 / 45): Mine / All, search, the filter bar, then the tasks as the list
/// (groups of rows; everything scrolls) or the board (status columns under a fixed header). The
/// toolbar's leading circle switches the two (kept per server); the scope and sort are kept per
/// server too, the four filters only while the app runs (`TaskListPrefs`). The search text is
/// the view's own and applies 300ms after typing stops (clearing applies at once). A change of
/// any of them loads the list again unless it is already loaded for that query.
struct TasksView: View {
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace

    @State private var search = ""
    /// The search text the list is asked for (after the debounce).
    @State private var appliedSearch = ""
    @FocusState private var searchFocused: Bool
    @State private var showsSkeleton = false
    @State private var newTask: NewTaskOrigin?
    @State private var showsChannelFilter = false
    @State private var showsAssigneeFilter = false
    @State private var showsCreatorFilter = false
    @State private var rowActions = TaskRowActions()
    /// The board's column (§15.12 §2): the first at first, then where it was left, for the
    /// session (not saved).
    @State private var boardColumn: String?

    private var store: TaskStore { workspace.taskStore }
    private var prefs: TaskListPrefs { store.prefs }
    private var scope: TaskScope { prefs.scope }
    private var mode: TaskViewMode { prefs.tabView }
    private var result: TaskListResult { scope == .mine ? store.mine : store.all }
    private var context: TaskListContext { scope == .mine ? .mine : .all }
    private var query: TaskQuery { Self.listQuery(prefs, search: appliedSearch) }
    /// Search or filters narrow the list (an empty one is "No tasks match", not "No tasks yet").
    private var isNarrowed: Bool { !TaskGrouping.parseSearch(appliedSearch).isEmpty || prefs.hasFilters }

    /// What a load is keyed on.
    private struct LoadKey: Hashable {
        var scope: TaskScope
        var query: TaskQuery
    }

    /// The choices plus the search text (trimmed, ≤ 200 characters; `#12` and `12` go as typed).
    static func listQuery(_ prefs: TaskListPrefs, search: String) -> TaskQuery {
        let parsed = TaskGrouping.parseSearch(search)
        return prefs.query(search: parsed.isEmpty ? nil : parsed.text)
    }

    /// The assignee picker hands back a set; the filter keeps the order things were picked in.
    static func mergeAssignees(_ current: [AssigneeFilter], _ selection: Set<AssigneeFilter>) -> [AssigneeFilter] {
        let kept = current.filter(selection.contains)
        let added = selection.subtracting(kept).sorted { $0.wire < $1.wire }
        return kept + added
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
        .raftNavigationTitle(TaskListStrings.title)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                TaskViewToggle(mode: Bindable(prefs).tabView)
            }
            if store.canCreateAnywhere {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        newTask = .tasksTab
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 17, weight: .semibold))
                    }
                    .accessibilityLabel(Text(verbatim: TaskStrings.newTask))
                    .raftLargeContent(systemImage: "plus", label: TaskStrings.newTask)
                    .accessibilityIdentifier("tasks-new")
                }
            }
        }
        .resolvesAvatars(workspace.directory, avatarNeeds)
        .task(id: search) {
            // Clearing applies at once; typing waits for a 300ms pause.
            let parsed = TaskGrouping.parseSearch(search)
            if parsed.isEmpty {
                appliedSearch = ""
                return
            }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            appliedSearch = parsed.text
        }
        .task(id: LoadKey(scope: scope, query: query)) {
            let current = result
            if current.isLoaded && current.query == query { return }
            await load(query)
        }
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
        .sheet(isPresented: $showsChannelFilter) {
            TaskChannelPickerSheet(channels: filterChannels, mode: .multi(selection: Bindable(prefs).channelIds))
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

    /// Mine / All, the search field and the filter bar: scrolling with the list, fixed above
    /// the board.
    @ViewBuilder private var header: some View {
        scopePicker
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 12)
        TaskSearchField(text: $search, focus: $searchFocused)
            .padding(.bottom, 12)
        TaskFilterBar(
            filters: Bindable(prefs).filters,
            sort: Bindable(prefs).sort,
            labels: TaskFilterLabels.live(workspace),
            open: openFilter
        )
        .padding(.bottom, 12)
    }

    private var scopePicker: some View {
        Picker(selection: Bindable(prefs).scope) {
            Text(verbatim: TaskListStrings.mine).tag(TaskScope.mine)
            Text(verbatim: TaskListStrings.all).tag(TaskScope.all)
        } label: {
            Text(verbatim: TaskListStrings.scopeA11y)
        }
        .pickerStyle(.segmented)
        .accessibilityLabel(Text(verbatim: TaskListStrings.scopeA11y))
        .accessibilityIdentifier("tasks-scope")
    }

    // MARK: List

    private var listPage: some View {
        let groups = scope == .mine ? store.mineGroups() : store.allGroups()
        return ScrollView {
            LazyVStack(spacing: 0) {
                header
                listContent(groups)
            }
        }
        .refreshable { await store.refresh(scope, query: query) }
    }

    @ViewBuilder private func listContent(_ groups: [TaskGroup]) -> some View {
        switch result.phase {
        case .idle, .loading:
            if showsSkeleton {
                TaskListSkeleton()
                    .transition(.opacity)
            }
        case .failed:
            LoadErrorView(title: TaskListStrings.loadError, top: 64) {
                Task { await load(query) }
            }
        case .loaded:
            banner
            if groups.isEmpty {
                empty
            } else {
                ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                    TaskGroupSection(group: group, context: context, actions: rowActions, top: index == 0 ? 0 : 24)
                }
            }
            if scope == .all {
                Text(verbatim: TaskListStrings.serverFootnote)
                    .raftFont(.footnote)
                    .foregroundStyle(Color.raftTextTertiary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 32)
                    .padding(.top, groups.isEmpty ? 32 : 16)
            }
        }
        // The tab bar's own inset is added by the scroll view; this is the space above it.
        Color.clear.frame(height: 24)
    }

    // MARK: Board

    /// 45: the header stays; below it the columns run to the bottom of the screen, under the
    /// floating tab bar. Loading, failure and an empty board scroll as the list does.
    private var boardPage: some View {
        let columns = store.boardColumns(scope)
        let isEmpty = columns.allSatisfy(\.tasks.isEmpty)
        return VStack(spacing: 0) {
            // Fixed, above the board: no pull reaches it, and nothing below draws over the chips.
            VStack(spacing: 0) { header }
                .zIndex(1)
            switch result.phase {
            case .loaded where !isEmpty:
                VStack(spacing: 0) {
                    banner
                    TaskBoardView(columns: columns, actions: rowActions, position: $boardColumn, resetKey: AnyHashable(prefs.filters)) {
                        await store.refresh(scope, query: query)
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
                            LoadErrorView(title: TaskListStrings.loadError, top: 64) {
                                Task { await load(query) }
                            }
                        } else {
                            banner
                            empty
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 24)
                }
                .refreshable { await store.refresh(scope, query: query) }
            }
        }
    }

    // MARK: States

    @ViewBuilder private var banner: some View {
        if result.errorWhileLoaded != nil {
            TaskLoadBanner {
                Task { await load(query) }
            }
            .padding(.bottom, 16)
        }
    }

    @ViewBuilder private var empty: some View {
        if isNarrowed {
            TaskNoMatchView {
                search = ""
                appliedSearch = ""
                searchFocused = false
                prefs.clearFilters()
            }
        } else if scope == .mine {
            TaskMineEmptyView {
                prefs.scope = .all
            }
        } else {
            TaskNoneView(newTask: store.canCreateAnywhere ? { newTask = .tasksTab } : nil)
        }
    }

    // MARK: Loading

    private func load(_ query: TaskQuery) async {
        switch scope {
        case .mine: await store.loadMine(query: query)
        case .all: await store.loadAll(query: query)
        }
    }

    // MARK: Filters

    private func openFilter(_ kind: TaskFilterKind) {
        searchFocused = false
        switch kind {
        case .status: break
        case .channel: showsChannelFilter = true
        case .assignee: showsAssigneeFilter = true
        case .creator: showsCreatorFilter = true
        }
    }

    /// The channels a filter can name: the regular ones in the channel list.
    private var filterChannels: [Channel] {
        workspace.channelList.channels.filter(\.isBrowsable)
    }

    /// The Assignee or Creator sheet's ticks, kept in the order they were picked.
    private func actorSelection(_ path: ReferenceWritableKeyPath<TaskListPrefs, [AssigneeFilter]>) -> Binding<Set<AssigneeFilter>> {
        let prefs = prefs
        return Binding {
            Set(prefs[keyPath: path])
        } set: { selection in
            prefs[keyPath: path] = Self.mergeAssignees(prefs[keyPath: path], selection)
        }
    }

    private var avatarNeeds: AvatarNeeds {
        var needs = AvatarNeeds()
        let tasks: [TaskItem]
        if mode == .board {
            tasks = store.boardColumns(scope).flatMap(\.tasks)
        } else {
            let groups = scope == .mine ? store.mineGroups() : store.allGroups()
            tasks = groups.filter { $0.id != "assigned" }.flatMap(\.tasks)
        }
        for task in tasks {
            if let assignee = task.assignee { needs.add(type: assignee.type, id: assignee.id) }
        }
        return needs
    }
}
