import Foundation

// Question cards (`question:ask`): an agent's questions to one person or to anyone in the
// channel, carried on a message's `actionMetadata` (server `actionCards.ts`, v1.33.1; prod 1.38
// adds `answererCanClose`). Everything here is read from the raw `actionMetadata` JSON, leniently:
// an unknown field, state, kind or answer never fails, and a card that is not a question card (or
// is malformed) reads as nil, so it can never break the message it rides on.

/// A card's lifecycle state, as served. States are additive: one the app does not know is kept
/// as `.unknown` and treated as ended (view-only).
enum ActionCardState: Sendable, Hashable {
    case prepared
    case executed
    case expired
    case withdrawn
    case frozen
    /// Prod 1.38 (not in 1.33.1, unverified): the answerer closed the card with its ✕. Drawn as
    /// ended, like expired, with "Closed".
    case closed
    case reconfirmRequired
    case unknown(String)

    init(wire: String) {
        switch wire {
        case "prepared": self = .prepared
        case "executed": self = .executed
        // `declined` is served as `expired` (ACTION_CARD_STATES_SERVED_AS); read it so if it ever arrives.
        case "expired", "declined": self = .expired
        case "withdrawn": self = .withdrawn
        case "frozen": self = .frozen
        case "closed": self = .closed
        case "reconfirm_required": self = .reconfirmRequired
        default: self = .unknown(wire)
        }
    }

    var wire: String {
        switch self {
        case .prepared: "prepared"
        case .executed: "executed"
        case .expired: "expired"
        case .withdrawn: "withdrawn"
        case .frozen: "frozen"
        case .closed: "closed"
        case .reconfirmRequired: "reconfirm_required"
        case .unknown(let value): value
        }
    }
}

/// Who a stored question card asks (`action.addressee`, set by the server at prepare).
enum QuestionAddressee: Sendable, Hashable {
    case user(userId: String, handle: String?)
    case anyone
    case unknown(String?)

    init(_ json: JSONValue?) {
        let kind = json?["kind"]?.stringValue
        switch kind {
        case "user":
            if let id = json?["userId"]?.stringValue, !id.isEmpty {
                self = .user(userId: id, handle: json?["handle"]?.stringValue)
            } else {
                self = .unknown(kind)
            }
        case "anyone": self = .anyone
        default: self = .unknown(kind)
        }
    }
}

enum QuestionKind: Sendable, Hashable {
    case single
    case multiple
    case text
    case unknown(String)

    init(wire: String) {
        switch wire {
        case "single": self = .single
        case "multiple": self = .multiple
        case "text": self = .text
        default: self = .unknown(wire)
        }
    }

    var isChoice: Bool { self == .single || self == .multiple }
}

struct QuestionOption: Sendable, Hashable {
    var value: String
    var label: String
}

/// A choice question's Other… settings (always offered with two or more options).
struct QuestionOtherSettings: Sendable, Hashable {
    var placeholder: String?
    var maxLength: Int?
}

struct CardQuestion: Sendable, Hashable, Identifiable {
    var id: String
    var kind: QuestionKind
    var text: String
    var description: String?
    /// Server default: true.
    var required: Bool
    var options: [QuestionOption]
    /// multiple only: how many items (options, plus Other) an answer takes.
    var minItems: Int?
    var maxItems: Int?
    var other: QuestionOtherSettings?
    /// text only: a text area (default) or, false, one line.
    var multiline: Bool?
    /// text only.
    var maxLength: Int?

    init?(_ json: JSONValue) {
        guard let object = json.objectValue, let id = object["id"]?.stringValue, !id.isEmpty else { return nil }
        self.id = id
        kind = QuestionKind(wire: object["kind"]?.stringValue ?? "")
        text = object["text"]?.stringValue ?? ""
        description = object["description"]?.stringValue
        required = object["required"]?.boolValue ?? true
        options = (object["options"]?.arrayValue ?? []).compactMap { option in
            guard let value = option["value"]?.stringValue else { return nil }
            return QuestionOption(value: value, label: option["label"]?.stringValue ?? value)
        }
        minItems = object["minItems"]?.int64Value.flatMap { Int(exactly: $0) }
        maxItems = object["maxItems"]?.int64Value.flatMap { Int(exactly: $0) }
        if let other = object["other"]?.objectValue {
            self.other = QuestionOtherSettings(
                placeholder: other["placeholder"]?.stringValue,
                maxLength: other["maxLength"]?.int64Value.flatMap { Int(exactly: $0) }
            )
        }
        multiline = object["multiline"]?.boolValue
        maxLength = object["maxLength"]?.int64Value.flatMap { Int(exactly: $0) }
    }

    /// A choice question with exactly one option: drawn as one button, no Other… (server
    /// `isQuestionAskConfirm`: any non-text kind with one option).
    var isConfirm: Bool { kind != .text && options.count == 1 }

    /// Choice questions with two or more options offer Other….
    var offersOther: Bool { kind.isChoice && options.count >= 2 }

    /// Other…'s length limit (server default and maximum 500).
    var otherMaxLength: Int { min(other?.maxLength ?? 500, 500) }

    /// A text answer's length limit (default 1000; one line at most 500).
    var textMaxLength: Int {
        let limit = maxLength ?? 1000
        return multiline == false ? min(limit, 500) : min(limit, 2000)
    }
}

/// One stored answer (`ActionCardQuestionAnswer`).
enum QuestionAnswer: Sendable, Hashable {
    case choice(selected: [String], other: String?)
    case text(String)
    case skipped
    case unknown(String?)

    init(_ json: JSONValue) {
        let kind = json["kind"]?.stringValue
        switch kind {
        case "choice":
            let selected = (json["selected"]?.arrayValue ?? []).compactMap(\.stringValue)
            self = .choice(selected: selected, other: json["other"]?.stringValue)
        case "text": self = .text(json["text"]?.stringValue ?? "")
        case "skipped": self = .skipped
        default: self = .unknown(kind)
        }
    }
}

/// `metadata.result` of an answered card (`kind: "question-answers"`).
struct QuestionAnswersResult: Sendable, Hashable {
    var ref: String?
    var answeredByUserId: String?
    var answeredByHandle: String?
    var answeredAt: String?
    /// By question id.
    var answers: [String: QuestionAnswer]

    init?(_ json: JSONValue?) {
        guard let json, json["kind"]?.stringValue == "question-answers" else { return nil }
        ref = json["ref"]?.stringValue
        answeredByUserId = json["answeredBy"]?["userId"]?.stringValue
        answeredByHandle = json["answeredBy"]?["handle"]?.stringValue
        answeredAt = json["answeredAt"]?.stringValue
        var answers: [String: QuestionAnswer] = [:]
        for (id, value) in json["answers"]?.objectValue ?? [:] { answers[id] = QuestionAnswer(value) }
        self.answers = answers
    }
}

/// A `question:ask` card read from a message's `actionMetadata`.
struct QuestionCard: Sendable, Hashable {
    /// The answers form id (`QUESTION_ASK_FORM_ID`).
    static let formId = "answers"
    /// Web inline rule: an option label at most this many columns (CJK counts as 2).
    static let inlineLabelColumns = 32
    static let inlineMaxQuestions = 3

    // action
    var to: String?
    var reason: String?
    var ref: String?
    var expiresInMinutes: Int?
    var addressee: QuestionAddressee
    var questions: [CardQuestion]
    /// Groups of question ids, one per sheet page; nil = one question a page.
    var pages: [[String]]?
    /// `action.expiresAt`: the card's own deadline.
    var actionExpiresAt: String?

    // metadata
    var state: ActionCardState
    /// `metadata.expiresAt` (served only while prepared).
    var metadataExpiresAt: String?
    var requesterAgentId: String?
    var executedAt: String?
    var executedByUserId: String?
    var executedByUserName: String?
    var withdrawnAt: String?
    var confirmationVersion: Int?
    var result: QuestionAnswersResult?
    /// Prod 1.38 (not in 1.33.1): the answerer may close the card. Its endpoint is not known yet.
    var answererCanClose: Bool
    /// `presentation.card.forms.answers.placement` as the server built it (`inline` or other).
    var serverPlacement: String?
    /// The whole metadata, as received.
    var raw: JSONValue

    /// Nil unless `metadata` is an action card whose action is `question:ask` with at least one
    /// readable question.
    init?(metadata: JSONValue?) {
        guard let metadata, metadata["kind"]?.stringValue == "action-card",
              let action = metadata["action"], action["type"]?.stringValue == "question:ask" else { return nil }
        let questions = (action["questions"]?.arrayValue ?? []).compactMap(CardQuestion.init)
        guard !questions.isEmpty else { return nil }
        self.questions = questions
        to = action["to"]?.stringValue
        reason = action["reason"]?.stringValue
        ref = action["ref"]?.stringValue
        expiresInMinutes = action["expiresInMinutes"]?.int64Value.flatMap { Int(exactly: $0) }
        addressee = QuestionAddressee(action["addressee"])
        if let rawPages = action["pages"]?.arrayValue {
            pages = rawPages.map { page in (page.arrayValue ?? []).compactMap { $0.stringValue } }
        } else {
            pages = nil
        }
        actionExpiresAt = action["expiresAt"]?.stringValue
        state = ActionCardState(wire: metadata["state"]?.stringValue ?? "")
        metadataExpiresAt = metadata["expiresAt"]?.stringValue
        requesterAgentId = metadata["requesterAgentId"]?.stringValue
        executedAt = metadata["executedAt"]?.stringValue
        executedByUserId = metadata["executedByUserId"]?.stringValue
        executedByUserName = metadata["executedByUserName"]?.stringValue
        withdrawnAt = metadata["withdrawnAt"]?.stringValue
        confirmationVersion = metadata["confirmationVersion"]?.int64Value.flatMap { Int(exactly: $0) }
        result = QuestionAnswersResult(metadata["result"])
        answererCanClose = metadata["answererCanClose"]?.boolValue ?? false
        serverPlacement = metadata["presentation"]?["card"]?["forms"]?[Self.formId]?["placement"]?.stringValue
        raw = metadata
    }

    /// The card's deadline: `metadata.expiresAt`, else `action.expiresAt`. Past it an open card
    /// reads "Expired" and still takes an answer (slock #18039); only the server ends it.
    var expiresAt: Date? {
        (metadataExpiresAt.flatMap(Self.parseDate)) ?? (actionExpiresAt.flatMap(Self.parseDate))
    }

    /// Prepared and, by this device's clock, not past its deadline. Display only: the server's
    /// refusal is the authority.
    func isOpen(now: Date = Date()) -> Bool {
        guard state == .prepared else { return false }
        guard let expiresAt else { return true }
        return now <= expiresAt
    }

    /// Drawn as expired: `expired`, or `prepared` past the deadline (web `shownExpired`).
    func isShownExpired(now: Date = Date()) -> Bool {
        if state == .expired { return true }
        return state == .prepared && !isOpen(now: now)
    }

    /// Open past its deadline (web `isQuestionCardPastDeadline`): labelled "Expired", still
    /// answerable.
    func isPastDeadline(now: Date = Date()) -> Bool {
        state == .prepared && !isOpen(now: now)
    }

    /// Whether this person may answer now: the card is open (past its deadline too), they are not a server Guest, they did
    /// not send it, and it asks them (or anyone). Channel access, archived channels and joint copies
    /// are the caller's to check.
    func canAnswer(currentUserId: String, isGuest: Bool, senderId: String? = nil) -> Bool {
        guard state == .prepared, !isGuest, !currentUserId.isEmpty else { return false }
        if let senderId, senderId == currentUserId { return false }
        switch addressee {
        case .user(let userId, _): return userId == currentUserId
        case .anyone: return true
        case .unknown: return false
        }
    }

    /// One question, and it is a confirm (one option): the whole card is one button.
    var isConfirmButton: Bool { questions.count == 1 && questions[0].isConfirm }

    /// The web's inline rule: no pages, at most 3 questions, all choice questions, every option
    /// label at most 32 columns (CJK counts as 2). Otherwise the answers open in a sheet.
    var fitsInline: Bool {
        guard pages == nil, questions.count <= Self.inlineMaxQuestions else { return false }
        return questions.allSatisfy { question in
            question.kind.isChoice && question.options.allSatisfy { Self.columns($0.label) <= Self.inlineLabelColumns }
        }
    }

    /// The question ids of each sheet page: `pages` (unknown ids dropped), else one a page.
    var sheetPages: [[String]] {
        let ids = Set(questions.map(\.id))
        if let pages {
            let named = pages.map { $0.filter(ids.contains) }.filter { !$0.isEmpty }
            if !named.isEmpty { return named }
        }
        return questions.map { [$0.id] }
    }

    func question(id: String) -> CardQuestion? { questions.first { $0.id == id } }

    /// Display columns of `text`: East Asian wide and fullwidth characters (and emoji) count 2.
    static func columns(_ text: String) -> Int {
        text.reduce(0) { total, character in
            guard let scalar = character.unicodeScalars.first else { return total }
            let wide = isWide(scalar.value) || scalar.properties.isEmojiPresentation
                || character.unicodeScalars.contains { $0.value == 0xFE0F }
            return total + (wide ? 2 : 1)
        }
    }

    private static func isWide(_ v: UInt32) -> Bool {
        switch v {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
             0xA000...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60,
             0xFFE0...0xFFE6, 0x20000...0x2FFFD, 0x30000...0x3FFFD:
            return true
        default:
            return false
        }
    }

    static func parseDate(_ text: String) -> Date? {
        RaftDate.parse(text)
    }
}

extension Message {
    /// The question card this message carries, nil for any other message or card.
    var questionCard: QuestionCard? { QuestionCard(metadata: actionMetadata) }

    /// `QuestionCard.canAnswer`, with this message's sender (a sender never answers their own card).
    func canAnswerQuestion(currentUserId: String, isGuest: Bool) -> Bool {
        questionCard?.canAnswer(currentUserId: currentUserId, isGuest: isGuest, senderId: senderId) ?? false
    }
}

// MARK: Stale copies

extension QuestionCard {
    /// Whether the held copy of a card message keeps its card over an incoming copy (a
    /// `message:updated`, a page loaded again): an ended card (answered, withdrawn, expired...)
    /// never goes back to open — an out-of-order `message:updated`, or a page read before the
    /// answer, cannot bring an answered card back — and an older copy (by `updatedAt`) never
    /// replaces a newer one. A copy without any metadata (an update that left it out) keeps the
    /// held card too.
    static func keepsHeld(_ held: Message, over incoming: Message) -> Bool {
        guard let heldCard = held.questionCard else { return false }
        guard let incomingCard = incoming.questionCard else { return incoming.actionMetadata == nil }
        if heldCard.state != .prepared, incomingCard.state == .prepared { return true }
        if let heldAt = held.updatedAt.flatMap(parseDate), let incomingAt = incoming.updatedAt.flatMap(parseDate), incomingAt < heldAt {
            return true
        }
        return false
    }
}

extension Message {
    /// This copy, with the held copy's card when that one is newer (`QuestionCard.keepsHeld`).
    func keepingQuestionCard(of held: Message?) -> Message {
        guard let held, QuestionCard.keepsHeld(held, over: self) else { return self }
        var copy = self
        copy.actionMetadata = held.actionMetadata
        return copy
    }
}

// MARK: Answering

/// One answer as the execute form sends it (`ActionCardFormValue`). A question left out of the
/// values is skipped (allowed only when not required).
enum QuestionAnswerValue: Sendable, Hashable, Encodable {
    /// single / multiple / confirm: `{ selected, other? }`.
    case choice(selected: [String], other: String? = nil)
    /// text: the string itself.
    case text(String)

    private enum CodingKeys: String, CodingKey { case selected, other }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .choice(let selected, let other):
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(selected, forKey: .selected)
            try c.encodeIfPresent(other, forKey: .other)
        case .text(let text):
            var c = encoder.singleValueContainer()
            try c.encode(text)
        }
    }
}

/// `POST actions/{messageId}/execute` body for a question card.
struct QuestionExecuteBody: Sendable, Hashable, Encodable {
    struct Form: Sendable, Hashable, Encodable {
        var id: String = QuestionCard.formId
        var values: [String: QuestionAnswerValue]
    }

    var expectedState = "prepared"
    /// `metadata.confirmationVersion` when the card has one; omitted otherwise.
    var expectedConfirmationVersion: Int?
    var form: Form

    init(values: [String: QuestionAnswerValue], expectedConfirmationVersion: Int? = nil) {
        form = Form(values: values)
        self.expectedConfirmationVersion = expectedConfirmationVersion
    }
}

/// `200 { messageId, metadata }`: the card's new metadata (`state: "executed"`, `result`).
struct ActionExecuteResult: Sendable, Hashable, Decodable {
    var messageId: String
    var metadata: JSONValue

    private enum CodingKeys: String, CodingKey { case messageId, metadata }

    init(messageId: String, metadata: JSONValue) {
        self.messageId = messageId
        self.metadata = metadata
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        messageId = try c.requiredId(.messageId)
        guard let metadata = c.nonNullJSON(.metadata), metadata.objectValue != nil else {
            throw DecodingError.keyNotFound(CodingKeys.metadata, .init(codingPath: c.codingPath, debugDescription: "metadata"))
        }
        self.metadata = metadata
    }
}

/// One `FORM_INVALID` issue: `{ field, code }` (`invalid_format`, `invalid_option`, `too_many`, ...).
struct QuestionFormIssue: Sendable, Hashable {
    var field: String?
    var code: String?
    var message: String?
}

/// Why an answer was refused.
enum QuestionAnswerError: Error, Sendable, Equatable {
    /// 403: the card asks someone else, or the caller is a server Guest.
    case notAddressee
    /// 409: someone already answered. The body's current metadata, when it carried one.
    case alreadyExecuted(metadata: JSONValue?)
    /// 409: past the deadline (the server ends the card as expired).
    case expired
    /// 409: the agent withdrew it.
    case withdrawn
    /// 422: the answers do not fit the questions.
    case formInvalid(issues: [QuestionFormIssue])
    /// 422: no form was sent.
    case formRequired
    /// 429: more than 120 answers an hour.
    case rateLimited(retryAfter: Double?)
    /// 404: the message is behind the server's history window (or gone).
    case notFound
    /// The calling task was cancelled; nothing may have been sent.
    case cancelled
    /// Anything else (transport, session, other statuses).
    case other(APIError)

    /// The card's current metadata the refusal carried, to apply locally.
    var currentMetadata: JSONValue? {
        if case .alreadyExecuted(let metadata) = self { return metadata }
        return nil
    }

    /// Maps a non-2xx answer of the execute route.
    static func from(response: HTTPResponse, path: String) -> QuestionAnswerError {
        let body = JSONValue.parse(response.data)
        let code = body?["errorCode"]?.stringValue ?? body?["code"]?.stringValue
        switch code {
        case "NOT_ADDRESSEE": return .notAddressee
        case "ALREADY_EXECUTED", "ALREADY_ANSWERED":
            let metadata: JSONValue? = body?["metadata"]
            return .alreadyExecuted(metadata: metadata?.objectValue != nil ? metadata : nil)
        case "QUESTION_EXPIRED", "ACTION_CARD_EXPIRED": return .expired
        case "QUESTION_WITHDRAWN": return .withdrawn
        case "FORM_INVALID":
            let issues = (body?["issues"]?.arrayValue ?? []).map {
                QuestionFormIssue(field: $0["field"]?.stringValue, code: $0["code"]?.stringValue, message: $0["message"]?.stringValue)
            }
            return .formInvalid(issues: issues)
        case "FORM_REQUIRED": return .formRequired
        default: break
        }
        switch response.status {
        case 429: return .rateLimited(retryAfter: response.retryAfterSeconds())
        case 404: return .notFound
        default: return .other(RaftHTTPClient.error(for: response, path: path))
        }
    }
}

/// A refused answer with the server's own words (`error`, or the first form issue's message),
/// which the card's toast shows as they are.
struct QuestionRefusal: Error, Sendable, Equatable {
    var error: QuestionAnswerError
    var message: String?

    static func from(response: HTTPResponse, path: String) -> QuestionRefusal {
        let error = QuestionAnswerError.from(response: response, path: path)
        let body = JSONValue.parse(response.data)
        var message = body?["error"]?.stringValue ?? body?["message"]?.stringValue
        if case .formInvalid(let issues) = error, let first = issues.first?.message, !first.isEmpty { message = first }
        if let text = message?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return QuestionRefusal(error: error, message: text)
        }
        return QuestionRefusal(error: error, message: nil)
    }
}

extension RaftAPI {
    /// `POST actions/{messageId}/execute` with the answers form. `messageId` is the carrier
    /// message's id. Throws `QuestionAnswerError`.
    func answerQuestion(
        messageId: String,
        values: [String: QuestionAnswerValue],
        expectedConfirmationVersion: Int? = nil
    ) async throws(QuestionAnswerError) -> ActionExecuteResult {
        do throws(QuestionRefusal) {
            return try await answerQuestionReporting(messageId: messageId, values: values, expectedConfirmationVersion: expectedConfirmationVersion)
        } catch {
            throw error.error
        }
    }

    /// `answerQuestion`, keeping the server's message of a refusal.
    func answerQuestionReporting(
        messageId: String,
        values: [String: QuestionAnswerValue],
        expectedConfirmationVersion: Int? = nil
    ) async throws(QuestionRefusal) -> ActionExecuteResult {
        let path = "actions/\(Self.segment(messageId))/execute"
        let body = QuestionExecuteBody(values: values, expectedConfirmationVersion: expectedConfirmationVersion)
        let response: HTTPResponse
        do {
            response = try await client.response(for: .json("POST", path, body: body))
        } catch let error as APIError {
            throw QuestionRefusal(error: .other(error))
        } catch is CancellationError {
            throw QuestionRefusal(error: .cancelled)
        } catch {
            throw QuestionRefusal(error: .other(.transport(String(describing: error))))
        }
        guard response.isSuccess else { throw QuestionRefusal.from(response: response, path: path) }
        do {
            return try RaftJSON.decode(ActionExecuteResult.self, from: response.data)
        } catch {
            throw QuestionRefusal(error: .other(.decoding(path: path, detail: RaftHTTPClient.describe(error), traceId: response.traceId)))
        }
    }
}
