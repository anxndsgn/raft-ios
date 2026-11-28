import Foundation

// §19.5 / §19.6 routes (server `routes/channels.ts`).
extension RaftAPI {
    /// `PATCH channels/{id} { name?, description? }`: answers the updated channel row.
    func updateChannel(id: String, update: ChannelUpdate) async throws -> Channel {
        try await client.send(.json("PATCH", "channels/\(Self.segment(id))", body: update), as: Channel.self)
    }

    /// `POST channels/{id}/members/batch { userIds, agentIds }`.
    func addChannelMembers(channelId: String, userIds: [String], agentIds: [String]) async throws -> ChannelMemberBatchResult {
        struct Body: Encodable { let userIds: [String]; let agentIds: [String] }
        return try await client.send(
            .json("POST", "channels/\(Self.segment(channelId))/members/batch", body: Body(userIds: userIds, agentIds: agentIds)),
            as: ChannelMemberBatchResult.self
        )
    }

    /// `DELETE channels/{id}/members/user/{userId}` or `/members/agent/{agentId}`.
    func removeChannelMember(channelId: String, kind: ChannelMember.Kind, memberId: String) async throws {
        let type = kind == .agent ? "agent" : "user"
        try await client.send(.delete("channels/\(Self.segment(channelId))/members/\(type)/\(Self.segment(memberId))"))
    }

    /// `PATCH channels/{id}/members/{user|agent}/{memberId}/role { role: admin | member }`.
    func setChannelMemberRole(channelId: String, kind: ChannelMember.Kind, memberId: String, admin: Bool) async throws {
        let type = kind == .agent ? "agent" : "user"
        try await client.send(.json(
            "PATCH",
            "channels/\(Self.segment(channelId))/members/\(type)/\(Self.segment(memberId))/role",
            body: ["role": admin ? "admin" : "member"]
        ))
    }
}
