import Foundation

// Action cards (acard design §5–§9): the writes a card's sheet makes, through the workspace so
// every held copy of the card (a conversation, a thread's parent) shows the result.
extension Workspace {
    /// `POST actions/{id}/mark-executed`: the card's new metadata on every held copy.
    @discardableResult
    func markActionExecuted(messageId: String, outcome: ActionCardOutcome, confirmationVersion: Int?) async throws -> ActionCard? {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        let body = MarkActionExecutedBody(result: outcome, expectedConfirmationVersion: confirmationVersion)
        let result = try await api.markActionExecuted(messageId: messageId, body: body)
        applyActionMetadata(messageId: messageId, metadata: result.metadata)
        return ActionCard(metadata: result.metadata)
    }

    /// `POST actions/{id}/reconfirm` (§9.1): the card, open again under its next version.
    @discardableResult
    func reconfirmAction(messageId: String) async throws -> ActionCard? {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        let result = try await api.reconfirmAction(messageId: messageId)
        applyActionMetadata(messageId: messageId, metadata: result.metadata)
        return ActionCard(metadata: result.metadata)
    }

    /// `POST channels` (§6.2): the new channel in Home, its room joined.
    func createChannel(_ request: CreateChannelRequest) async throws -> Channel {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        var channel = try await api.createChannel(request)
        channel.joined = true
        channel.joinedField = true
        channelList.upsert(channel)
        await joinRoom(channel.id)
        return channel
    }

    /// `POST channels/{id}/members/batch` with a card's fields (§7.2).
    func addChannelMembers(_ channelId: String, request: ChannelMemberBatchRequest) async throws -> ChannelMemberBatchResult {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        let result = try await api.addChannelMembers(channelId: channelId, request: request)
        noteMembersChanged(channelId)
        return result
    }

    /// The card's message read again (after a 409, §9): its current card on every held copy.
    @discardableResult
    func refetchActionCard(messageId: String, channelId: String) async -> ActionCard? {
        guard let page = try? await api.messageContext(messageId: messageId, channelId: channelId),
              let fresh = page.messages.first(where: { $0.id == messageId }),
              let metadata = fresh.actionMetadata else { return nil }
        applyActionMetadata(messageId: messageId, metadata: metadata)
        return ActionCard(metadata: metadata)
    }
}
