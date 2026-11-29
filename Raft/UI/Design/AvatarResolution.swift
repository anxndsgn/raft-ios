import SwiftUI

/// The people a screen shows and what its payloads already say about their photos.
struct AvatarNeeds: Hashable {
    /// Human user ids whose avatar the screen draws.
    var people: Set<String> = []
    /// Photos the payloads carried (reply previews, Activity rows, DM peers), by user id.
    var known: [String: String] = [:]
    /// Channels whose roster is the cheapest way to learn these people (one request each).
    var channels: [String] = []

    /// Adds a human sender (agents and system senders have no photo to look up).
    mutating func add(type: String?, id: String?, avatarURL: String? = nil) {
        guard type != "agent", type != "system", let id, !id.isEmpty else { return }
        people.insert(id)
        if let avatarURL, DirectoryStore.firstAvatar([avatarURL]) != nil { known[id] = avatarURL }
    }

    mutating func add(channel id: String?) {
        guard let id, !id.isEmpty, !channels.contains(id) else { return }
        channels.append(id)
    }
}

extension View {
    /// Settles the photos of `needs.people` while the view is shown: what the payloads carried is
    /// remembered, then the directory reads the channels' rosters and, for anyone still unknown,
    /// their member profiles (servers that hide people from the member list send no avatar with
    /// messages). Rows redraw as photos arrive; a person without one keeps the initials.
    func resolvesAvatars(_ directory: DirectoryStore, _ needs: AvatarNeeds) -> some View {
        modifier(AvatarResolver(directory: directory, needs: needs))
    }

    /// Holds detailed `agent:activity:subscribe` rooms for `agentIds` while the view is on screen,
    /// releasing them cleanly on disappear or set changes without dropping shared IDs in between.
    func subscribesAgentActivity(_ workspace: Workspace, _ agentIds: [String]) -> some View {
        modifier(AgentActivitySubscriptionModifier(workspace: workspace, agentIds: agentIds))
    }
}

private struct AgentActivitySubscriptionModifier: ViewModifier {
    let workspace: Workspace
    let agentIds: [String]
    @State private var release: (@MainActor () -> Void)?
    @State private var lastKey = ""
    @State private var lastServerId = ""

    private var normalized: [String] {
        Array(Set(agentIds.filter { !$0.isEmpty })).sorted()
    }

    private var key: String {
        normalized.joined(separator: ",")
    }

    func body(content: Content) -> some View {
        content
            .onAppear { sync() }
            .onChange(of: key) { _, _ in sync() }
            .onChange(of: workspace.serverId) { _, _ in sync() }
            .onDisappear { clear() }
    }

    private func sync() {
        let nextKey = key
        let nextServer = workspace.serverId
        guard release == nil || nextKey != lastKey || nextServer != lastServerId else { return }
        // Acquire new set before releasing previous so overlapping agents never unsubscribe in between.
        let nextRelease = normalized.isEmpty ? nil : workspace.acquireAgentActivity(normalized)
        release?()
        release = nextRelease
        lastKey = nextKey
        lastServerId = nextServer
    }

    private func clear() {
        release?()
        release = nil
        lastKey = ""
        lastServerId = ""
    }
}

private struct AvatarResolver: ViewModifier {
    let directory: DirectoryStore
    let needs: AvatarNeeds

    private struct Key: Hashable {
        var needs: AvatarNeeds
        var loaded: Bool
    }

    func body(content: Content) -> some View {
        content.task(id: Key(needs: needs, loaded: directory.loaded)) {
            if !needs.known.isEmpty {
                directory.learn(avatars: needs.known.map { (id: $0.key, url: Optional($0.value)) })
            }
            guard !needs.people.isEmpty else { return }
            // Pages and live messages change the list in bursts: settle once they stop.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            await directory.resolveAvatars(userIds: needs.people.sorted(), channelIds: needs.channels)
        }
    }
}
