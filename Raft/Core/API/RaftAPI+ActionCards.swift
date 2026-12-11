import Foundation

// Action card routes (acard design §5–§9; server `routes/actions.ts`, `routes/channels.ts`, 1.45.0).
extension RaftAPI {
    /// `POST actions/{messageId}/mark-executed { result, expectedConfirmationVersion? }`: answers
    /// the card's new metadata (`state: "executed"`, `result`).
    func markActionExecuted(messageId: String, body: MarkActionExecutedBody) async throws -> ActionExecuteResult {
        try await client.send(
            .json("POST", "actions/\(Self.segment(messageId))/mark-executed", body: body),
            as: ActionExecuteResult.self
        )
    }

    /// `POST actions/{messageId}/reconfirm` (no body): answers the card with its next
    /// `confirmationVersion`.
    func reconfirmAction(messageId: String) async throws -> ActionReconfirmResult {
        try await client.send(.post("actions/\(Self.segment(messageId))/reconfirm"), as: ActionReconfirmResult.self)
    }

    /// `POST channels { name, description, visibility, userIds, agentIds, actionCard… }`: answers
    /// the new channel's row (joined).
    func createChannel(_ request: CreateChannelRequest) async throws -> Channel {
        try await client.send(.json("POST", "channels", body: request), as: Channel.self)
    }

    /// `POST channels/{id}/members/batch` with an action card's fields.
    func addChannelMembers(channelId: String, request: ChannelMemberBatchRequest) async throws -> ChannelMemberBatchResult {
        try await client.send(
            .json("POST", "channels/\(Self.segment(channelId))/members/batch", body: request),
            as: ChannelMemberBatchResult.self
        )
    }
}
