import Foundation

/// The cards waiting on this person's answer in one server (server `shared/toAnswer.ts`,
/// `GET actions/to-answer`): open question, confirm and request cards asked of them or of anyone,
/// newest first.
struct ToAnswerList: Sendable, Hashable, Decodable {
    /// The server feature flag of the list; off or unknown: nothing of it is shown.
    static let flagKey = "to_answer_list"

    /// At most 100, the newest.
    var items: [ToAnswerItem]
    /// How many wait in all (can be more than `items`).
    var count: Int

    private enum CodingKeys: String, CodingKey { case items, count }

    init(items: [ToAnswerItem], count: Int? = nil) {
        self.items = items
        self.count = count ?? items.count
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = c.lenientArray(.items)
        count = max(0, c.flexibleInt(.count) ?? items.count)
    }
}

struct ToAnswerItem: Sendable, Hashable, Decodable, Identifiable {
    struct Parent: Sendable, Hashable, Decodable {
        var id: String
        var type: String
        var name: String

        private enum CodingKeys: String, CodingKey { case id, type, name }

        init(id: String, type: String, name: String) {
            self.id = id
            self.type = type
            self.name = name
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.requiredId(.id)
            type = c.lenient(.type) ?? ""
            name = c.lenient(.name) ?? ""
        }
    }

    /// Where the card is: a channel, a DM, a thread or a task's conversation.
    struct Conversation: Sendable, Hashable, Decodable {
        var id: String
        var type: String
        var name: String
        /// A thread's or a task's channel.
        var parent: Parent?
        /// A thread's parent message (a task's conversation has none).
        var parentMessageId: String?
        /// A shared channel's own id, where it differs from `id`: a task names its conversation by it.
        var canonicalId: String?

        private enum CodingKeys: String, CodingKey { case id, type, name, parent, parentMessageId, canonicalId }

        init(id: String, type: String, name: String, parent: Parent? = nil, parentMessageId: String? = nil, canonicalId: String? = nil) {
            self.id = id
            self.type = type
            self.name = name
            self.parent = parent
            self.parentMessageId = parentMessageId
            self.canonicalId = canonicalId
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.requiredId(.id)
            type = c.lenient(.type) ?? ""
            name = c.lenient(.name) ?? ""
            parent = c.lenient(.parent)
            parentMessageId = c.lenient(.parentMessageId)
            canonicalId = c.lenient(.canonicalId)
        }
    }

    struct Requester: Sendable, Hashable, Decodable {
        var type: String
        var id: String
        var name: String
    }

    /// The card's message.
    var messageId: String
    /// `question`, `confirm` or `request`.
    var kind: String
    var conversation: Conversation
    var requester: Requester?
    /// A question card's first question; a request card's note.
    var text: String?
    var createdAt: String?
    var expiresAt: String?

    var id: String { messageId }

    private enum CodingKeys: String, CodingKey { case messageId, kind, conversation, requester, text, createdAt, expiresAt }

    init(
        messageId: String,
        kind: String = "question",
        conversation: Conversation,
        requester: Requester? = nil,
        text: String? = nil,
        createdAt: String? = nil,
        expiresAt: String? = nil
    ) {
        self.messageId = messageId
        self.kind = kind
        self.conversation = conversation
        self.requester = requester
        self.text = text
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        messageId = try c.requiredId(.messageId)
        kind = c.lenient(.kind) ?? ""
        conversation = try c.decode(Conversation.self, forKey: .conversation)
        requester = c.lenient(.requester)
        text = c.lenient(.text)
        createdAt = c.timestamp(.createdAt)
        expiresAt = c.timestamp(.expiresAt)
    }
}

extension RaftAPI {
    /// `GET actions/to-answer`. 404 where the server does not have it.
    func toAnswerList(serverId: String) async throws -> ToAnswerList {
        var request = APIRequest.get("actions/to-answer")
        request.serverScope = .explicit(serverId)
        return try await client.send(request, as: ToAnswerList.self)
    }
}
