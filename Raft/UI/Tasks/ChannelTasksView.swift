import SwiftUI

/// A channel's task list (41), pushed from Channel info (`AppRoute.channelTasks`): the search
/// field (client-side: `#12`, `12` or title words), then the status groups with Backlog, Done
/// and Closed folded; rows leave out the channel. No scope and no filters. The plus opens the New
/// task sheet locked to this channel.
struct ChannelTasksView: View {
    let channelId: String

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace

    @State private var search = ""
    @FocusState private var searchFocused: Bool
    @State private var showsSkeleton = false
    @State private var newTask: NewTaskOrigin?
    @State private var rowActions = TaskRowActions()

    private var store: TaskStore { workspace.taskStore }
    private var result: TaskListResult { store.channel[channelId] ?? TaskListResult() }
    private var canWrite: Bool { store.canWrite(channelId: channelId) }

    /// The channel's name without `#` (from the channel list, else from its tasks).
    private var name: String {
        if let channel = workspace.channelList.channel(id: channelId) { return channel.name }
        return store.tasks(result.ids).lazy.compactMap(\.channelName).first ?? ""
    }

    var body: some View {
        let groups = store.channelGroups(channelId, search: search)
        ScrollView {
            LazyVStack(spacing: 0) {
                TaskSearchField(text: $search, focus: $searchFocused)
                    .padding(.top, 6)
                    .padding(.bottom, 16)
                content(groups)
                Color.clear.frame(height: 24)
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .raftNavigationTitle(TaskListStrings.title, subtitle: name.isEmpty ? nil : "#" + name)
        .toolbar {
            if canWrite {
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
        .refreshable { await store.loadChannel(channelId) }
        .resolvesAvatars(workspace.directory, avatarNeeds(groups))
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
        .taskRowActions(rowActions)
    }

    @ViewBuilder private func content(_ groups: [TaskGroup]) -> some View {
        switch result.phase {
        case .idle, .loading:
            if showsSkeleton {
                TaskListSkeleton()
                    .transition(.opacity)
            }
        case .failed:
            LoadErrorView(title: TaskListStrings.loadError, top: 64) {
                Task { await store.loadChannel(channelId) }
            }
        case .loaded:
            if result.errorWhileLoaded != nil {
                TaskLoadBanner {
                    Task { await store.loadChannel(channelId) }
                }
                .padding(.bottom, 16)
            }
            if groups.isEmpty {
                if result.ids.isEmpty {
                    TaskNoneView(
                        title: TaskListStrings.channelEmpty("#" + name),
                        newTask: canWrite ? { newTask = .channel(channelId) } : nil
                    )
                } else {
                    TaskNoMatchView {
                        search = ""
                        searchFocused = false
                    }
                }
            } else {
                ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                    TaskGroupSection(group: group, context: .channel, actions: rowActions, showsChannel: false, top: index == 0 ? 0 : 24)
                }
            }
        }
    }

    private func avatarNeeds(_ groups: [TaskGroup]) -> AvatarNeeds {
        var needs = AvatarNeeds()
        needs.add(channel: channelId)
        for group in groups {
            for task in group.tasks {
                if let assignee = task.assignee { needs.add(type: assignee.type, id: assignee.id) }
            }
        }
        return needs
    }
}
