import Foundation

/// §19.5 / §19.6 writes. Each is refused while `AppPreferences.readOnly` is on.
extension Workspace {
    /// `GET channels/{id}`: the row with this person's `channelCapabilities`, put in the list.
    @discardableResult
    func refreshChannel(_ channelId: String) async -> Channel? {
        guard let channel = try? await api.channel(id: channelId) else { return nil }
        channelList.upsert(channel)
        retitleConversation(channelId)
        return channelList.channel(id: channelId) ?? channel
    }

    /// What this person may do in the channel, from the row the list holds.
    func channelPermissions(_ channelId: String) -> ChannelPermissions {
        channelList.channel(id: channelId).map(ChannelPermissions.init(channel:)) ?? .none
    }

    /// Edit channel's Save: `PATCH channels/{id}` with what changed; the answer replaces the row
    /// at once (Channel info, the chat title, Home).
    func updateChannel(_ channelId: String, update: ChannelUpdate) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        guard !update.isEmpty else { return }
        let updated = try await api.updateChannel(id: channelId, update: update)
        // `upsert` keeps what a bare stored row does not carry (joined, capabilities).
        channelList.upsert(updated)
        retitleConversation(channelId)
    }

    /// Add members (§19.6.6).
    func addChannelMembers(_ channelId: String, userIds: [String], agentIds: [String]) async throws -> ChannelMemberBatchResult {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        let result = try await api.addChannelMembers(channelId: channelId, userIds: userIds, agentIds: agentIds)
        noteMembersChanged(channelId)
        return result
    }

    /// Remove from channel (§19.6.4).
    func removeChannelMember(_ channelId: String, member: ChannelMember) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        try await api.removeChannelMember(channelId: channelId, kind: member.kind, memberId: member.id)
        if let count = channelList.memberCount(channelId) { channelList.noteMemberCount(channelId, max(0, count - 1)) }
        noteMembersChanged(channelId)
    }

    /// Make / Remove channel admin (§19.6.5).
    func setChannelAdmin(_ channelId: String, member: ChannelMember, admin: Bool) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        try await api.setChannelMemberRole(channelId: channelId, kind: member.kind, memberId: member.id, admin: admin)
    }
}
