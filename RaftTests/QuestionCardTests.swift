import Foundation
import Testing
@testable import Raft

// MARK: Fixtures

private let sampleMessageId = "03089aa0-2157-43ed-a625-aa2e523ffd59"
private let sampleChannelId = "2904a998-b87d-49c6-a73c-c92e40860d9f"
private let addresseeId = "c072c4f9-305e-4369-b1da-b0882c381792"
private let agentId = "e03bf801-dd98-46af-b559-5ad0a4866af8"

private let beforeExpiry = QuestionCard.parseDate("2026-11-28T00:00:00Z")!
private let afterExpiry = QuestionCard.parseDate("2026-12-05T00:00:00Z")!

private func sampleObject() -> [String: JSONValue] {
    JSONValue.parse(questionCardSampleJSON)!.objectValue!
}

private func decode(_ object: [String: JSONValue]) throws -> Message {
    try RaftJSON.decode(Message.self, from: Data(JSONValue.object(object).jsonString().utf8))
}

/// The sample message with its metadata and action edited.
private func sampleMessage(_ edit: (inout [String: JSONValue], inout [String: JSONValue]) -> Void = { _, _ in }) throws -> Message {
    var object = sampleObject()
    var metadata = object["actionMetadata"]!.objectValue!
    var action = metadata["action"]!.objectValue!
    edit(&metadata, &action)
    metadata["action"] = .object(action)
    object["actionMetadata"] = .object(metadata)
    return try decode(object)
}

/// The metadata the execute route answers for the sample, answered by its addressee.
private let executedMetadataJSON = """
{"kind":"action-card","requesterAgentId":"\(agentId)","state":"executed",
 "executedAt":"2026-11-28T09:00:00.000Z","executedByUserId":"\(addresseeId)","executedByUserName":"anxanxx",
 "action":{"type":"question:ask","to":"@anxanxx","expiresInMinutes":10080,
   "questions":[{"id":"report_style","kind":"single","text":"你希望我怎么汇报进度？","required":true,
     "options":[{"value":"each_step","label":"每一步都报"},{"value":"results_only","label":"只报结果和卡点"}]}],
   "addressee":{"kind":"user","userId":"\(addresseeId)","handle":"anxanxx"},"expiresAt":"2026-12-04T20:45:20.375Z"},
 "result":{"kind":"question-answers","ref":null,"answeredBy":{"userId":"\(addresseeId)","handle":"anxanxx"},
   "answeredAt":"2026-11-28T09:00:00.000Z","answers":{"report_style":{"kind":"choice","selected":["results_only"],"other":"也报风险"}}},
 "answererCanClose":true}
"""

private var executedMetadata: JSONValue { JSONValue.parse(executedMetadataJSON)! }

private func json(_ text: String) -> JSONValue { JSONValue.parse(text)! }

/// A card with a text question and a multiple-choice one, to anyone, in two pages.
private let mixedActionJSON = """
{"type":"question:ask","to":"anyone","reason":"Planning","ref":"plan.1","expiresInMinutes":60,
 "questions":[
   {"id":"scope","kind":"multiple","text":"Which parts?","required":false,"minItems":1,"maxItems":2,
    "options":[{"value":"api","label":"API"},{"value":"ui","label":"UI"},{"value":"docs","label":"Docs"}],
    "other":{"placeholder":"Something else","maxLength":80}},
   {"id":"notes","kind":"text","text":"Anything else?","required":false,"multiline":false,"maxLength":300}
 ],
 "pages":[["scope"],["notes"]],
 "addressee":{"kind":"anyone"},"expiresAt":"2026-12-04T20:45:20.375Z"}
"""

// MARK: Decoding

struct QuestionCardDecodingTests {
    @Test func theRealMessageDecodesAsAQuestionCard() throws {
        let message = try decode(sampleObject())
        #expect(message.id == sampleMessageId)
        #expect(message.senderType == "agent")
        let card = try #require(message.questionCard)
        #expect(card.to == "@anxanxx")
        #expect(card.reason?.hasPrefix("你让我在频道里发一张提问卡片做测试") == true)
        #expect(card.addressee == .user(userId: addresseeId, handle: "anxanxx"))
        #expect(card.expiresInMinutes == 10080)
        #expect(card.state == .prepared)
        #expect(card.requesterAgentId == agentId)
        #expect(card.answererCanClose)
        #expect(card.serverPlacement == "inline")
        #expect(card.result == nil)
        #expect(card.executedAt == nil && card.executedByUserId == nil)
        #expect(card.pages == nil)
        #expect(card.expiresAt == QuestionCard.parseDate("2026-12-04T20:45:20.375Z"))
        #expect(card.expiresAt != nil)

        #expect(card.questions.count == 1)
        let question = card.questions[0]
        #expect(question.id == "report_style")
        #expect(question.kind == .single)
        #expect(question.text == "你希望我怎么汇报进度？")
        #expect(question.description == "选完这张卡片就完成测试了；你的选择我也会照做。")
        #expect(question.required)
        #expect(question.options == [QuestionOption(value: "each_step", label: "每一步都报"), QuestionOption(value: "results_only", label: "只报结果和卡点")])
        #expect(question.other == nil)
        #expect(question.offersOther)
        #expect(question.otherMaxLength == 500)
        #expect(!question.isConfirm)
        #expect(card.question(id: "report_style") == question)
    }

    @Test func openUntilItsDeadline() throws {
        let card = try #require(try decode(sampleObject()).questionCard)
        #expect(card.isOpen(now: beforeExpiry))
        #expect(!card.isShownExpired(now: beforeExpiry))
        #expect(!card.isOpen(now: afterExpiry))
        #expect(card.isShownExpired(now: afterExpiry))
    }

    @Test func metadataExpiresAtWinsOverTheActions() throws {
        let card = try #require(try sampleMessage { metadata, _ in metadata["expiresAt"] = "2026-11-27T21:00:00Z" }.questionCard)
        #expect(!card.isOpen(now: beforeExpiry))
        // Without either deadline the card stays open while prepared.
        let open = try #require(try sampleMessage { metadata, action in
            metadata["expiresAt"] = nil
            action["expiresAt"] = nil
        }.questionCard)
        #expect(open.expiresAt == nil)
        #expect(open.isOpen(now: afterExpiry))
    }

    @Test func onlyTheAddresseeAnswersAUserCard() throws {
        let message = try decode(sampleObject())
        let card = try #require(message.questionCard)
        #expect(card.canAnswer(currentUserId: addresseeId, isGuest: false))
        #expect(message.canAnswerQuestion(currentUserId: addresseeId, isGuest: false))
        #expect(!card.canAnswer(currentUserId: "someone-else", isGuest: false))
        #expect(!card.canAnswer(currentUserId: addresseeId, isGuest: true))
        #expect(!card.canAnswer(currentUserId: "", isGuest: false))
        // The sender never answers their own card.
        #expect(!card.canAnswer(currentUserId: addresseeId, isGuest: false, senderId: addresseeId))
    }

    /// A question card's expiry is soft (slock #18039): past its deadline it reads "Expired" and
    /// still takes an answer, until the server ends it.
    @Test func anOpenCardPastItsDeadlineStillTakesAnAnswer() throws {
        let card = try #require(try decode(sampleObject()).questionCard)
        #expect(!card.isPastDeadline(now: beforeExpiry))
        #expect(card.isPastDeadline(now: afterExpiry))
        #expect(card.isShownExpired(now: afterExpiry))
        #expect(card.canAnswer(currentUserId: addresseeId, isGuest: false))

        let ended = try #require(try sampleMessage { metadata, _ in metadata["state"] = "expired" }.questionCard)
        #expect(!ended.isPastDeadline(now: afterExpiry))
        #expect(!ended.canAnswer(currentUserId: addresseeId, isGuest: false))
    }

    @Test func theSampleFitsInlineLikeTheServerSays() throws {
        let card = try #require(try decode(sampleObject()).questionCard)
        #expect(card.fitsInline)
        #expect(!card.isConfirmButton)
        #expect(card.sheetPages == [["report_style"]])
    }

    @Test func anExecutedCardCarriesItsAnswers() throws {
        let message = try sampleMessage { metadata, _ in
            metadata = executedMetadata.objectValue!
        }
        let card = try #require(message.questionCard)
        #expect(card.state == .executed)
        #expect(card.executedByUserId == addresseeId)
        #expect(card.executedByUserName == "anxanxx")
        #expect(card.executedAt == "2026-11-28T09:00:00.000Z")
        let result = try #require(card.result)
        #expect(result.ref == nil)
        #expect(result.answeredByUserId == addresseeId)
        #expect(result.answeredByHandle == "anxanxx")
        #expect(result.answeredAt == "2026-11-28T09:00:00.000Z")
        #expect(result.answers == ["report_style": .choice(selected: ["results_only"], other: "也报风险")])
        #expect(!card.isOpen(now: beforeExpiry))
        #expect(!card.isShownExpired(now: afterExpiry))
        #expect(!card.canAnswer(currentUserId: addresseeId, isGuest: false))
    }

    @Test func expiredDeclinedAndWithdrawnCardsAreClosed() throws {
        let expired = try #require(try sampleMessage { metadata, _ in metadata["state"] = "expired" }.questionCard)
        #expect(expired.state == .expired)
        #expect(expired.isShownExpired(now: beforeExpiry))
        #expect(!expired.isOpen(now: beforeExpiry))
        #expect(!expired.canAnswer(currentUserId: addresseeId, isGuest: false))

        let declined = try #require(try sampleMessage { metadata, _ in metadata["state"] = "declined" }.questionCard)
        #expect(declined.state == .expired)

        let withdrawn = try #require(try sampleMessage { metadata, _ in
            metadata["state"] = "withdrawn"
            metadata["withdrawnAt"] = "2026-11-28T01:00:00.000Z"
        }.questionCard)
        #expect(withdrawn.state == .withdrawn)
        #expect(withdrawn.withdrawnAt == "2026-11-28T01:00:00.000Z")
        #expect(!withdrawn.isOpen(now: beforeExpiry))
        #expect(!withdrawn.isShownExpired(now: beforeExpiry))
        #expect(!withdrawn.canAnswer(currentUserId: addresseeId, isGuest: false))
    }

    @Test func anUnknownStateIsKeptAndViewOnly() throws {
        let card = try #require(try sampleMessage { metadata, _ in metadata["state"] = "snoozed" }.questionCard)
        #expect(card.state == .unknown("snoozed"))
        #expect(card.state.wire == "snoozed")
        #expect(!card.isOpen(now: beforeExpiry))
        #expect(!card.canAnswer(currentUserId: addresseeId, isGuest: false))
        let frozen = try #require(try sampleMessage { metadata, _ in metadata["state"] = "frozen" }.questionCard)
        #expect(frozen.state == .frozen)
        let missing = try #require(try sampleMessage { metadata, _ in metadata["state"] = nil }.questionCard)
        #expect(missing.state == .unknown(""))
    }

    @Test func textAndMultipleQuestionsToAnyone() throws {
        let message = try sampleMessage { _, action in action = JSONValue.parse(mixedActionJSON)!.objectValue! }
        let card = try #require(message.questionCard)
        #expect(card.addressee == .anyone)
        #expect(card.ref == "plan.1")
        #expect(card.pages == [["scope"], ["notes"]])
        #expect(card.sheetPages == [["scope"], ["notes"]])

        let scope = try #require(card.question(id: "scope"))
        #expect(scope.kind == .multiple)
        #expect(!scope.required)
        #expect(scope.minItems == 1 && scope.maxItems == 2)
        #expect(scope.options.map(\.value) == ["api", "ui", "docs"])
        #expect(scope.other == QuestionOtherSettings(placeholder: "Something else", maxLength: 80))
        #expect(scope.otherMaxLength == 80)
        #expect(scope.offersOther && !scope.isConfirm)

        let notes = try #require(card.question(id: "notes"))
        #expect(notes.kind == .text)
        #expect(notes.multiline == false)
        #expect(notes.maxLength == 300)
        #expect(notes.textMaxLength == 300)
        #expect(notes.options.isEmpty && !notes.offersOther && !notes.isConfirm)

        // Text question and pages: the sheet, not inline.
        #expect(!card.fitsInline)
        #expect(!card.isConfirmButton)

        // Anyone but a Guest (and the sender) may answer.
        #expect(card.canAnswer(currentUserId: "u-anyone", isGuest: false))
        #expect(!card.canAnswer(currentUserId: "u-anyone", isGuest: true))
        #expect(!message.canAnswerQuestion(currentUserId: agentId, isGuest: false))
    }

    @Test func answersOfEveryKind() throws {
        let message = try sampleMessage { metadata, action in
            action = JSONValue.parse(mixedActionJSON)!.objectValue!
            metadata["state"] = "executed"
            metadata["result"] = JSONValue.parse("""
            {"kind":"question-answers","ref":"plan.1","answeredBy":{"userId":"u-9","handle":"nine"},"answeredAt":"2026-11-28T10:00:00Z",
             "answers":{"scope":{"kind":"choice","selected":["api","ui"]},"notes":{"kind":"text","text":"ship it"},
                        "extra":{"kind":"skipped"},"future":{"kind":"rating","stars":5}}}
            """)
        }
        let result = try #require(message.questionCard?.result)
        #expect(result.ref == "plan.1")
        #expect(result.answers["scope"] == .choice(selected: ["api", "ui"], other: nil))
        #expect(result.answers["notes"] == .text("ship it"))
        #expect(result.answers["extra"] == .skipped)
        #expect(result.answers["future"] == .unknown("rating"))
    }

    @Test func anotherResultKindIsNotQuestionAnswers() throws {
        let card = try #require(try sampleMessage { metadata, _ in
            metadata["state"] = "executed"
            metadata["result"] = json(#"{"kind":"prepared-request","outcome":"declined"}"#)
        }.questionCard)
        #expect(card.result == nil)
    }

    @Test func confirmCards() throws {
        let single = try #require(try sampleMessage { _, action in
            action["questions"] = json(#"[{"id":"go","kind":"single","text":"Ship?","options":[{"value":"yes","label":"Ship it"}]}]"#)
        }.questionCard)
        #expect(single.isConfirmButton)
        #expect(single.questions[0].isConfirm && !single.questions[0].offersOther)
        #expect(single.fitsInline)
        // Server rule: any choice kind with one option is a confirm.
        let multiple = try #require(try sampleMessage { _, action in
            action["questions"] = json(#"[{"id":"go","kind":"multiple","text":"Ship?","options":[{"value":"yes","label":"Ship it"}]}]"#)
        }.questionCard)
        #expect(multiple.isConfirmButton)
        // Two questions, one a confirm: the card is not one button.
        let two = try #require(try sampleMessage { _, action in
            action["questions"] = json(#"""
            [{"id":"go","kind":"single","text":"Ship?","options":[{"value":"yes","label":"Ship it"}]},
             {"id":"why","kind":"single","text":"Why?","options":[{"value":"a","label":"A"},{"value":"b","label":"B"}]}]
            """#)
        }.questionCard)
        #expect(!two.isConfirmButton)
        #expect(two.questions[0].isConfirm)
    }

    @Test func theInlineRule() throws {
        func card(questions: [JSONValue], pages: JSONValue? = nil) throws -> QuestionCard {
            try #require(try sampleMessage { _, action in
                action["questions"] = .array(questions)
                if let pages { action["pages"] = pages }
            }.questionCard)
        }
        func choice(_ id: String, labels: [String]) -> JSONValue {
            var options: [JSONValue] = []
            for (index, label) in labels.enumerated() {
                options.append(.object(["value": .string("v\(index)"), "label": .string(label)]))
            }
            return .object(["id": .string(id), "kind": .string("single"), "text": .string("Q"), "options": .array(options)])
        }
        let three = try card(questions: [choice("a", labels: ["x", "y"]), choice("b", labels: ["x", "y"]), choice("c", labels: ["x", "y"])])
        #expect(three.fitsInline)
        let four = try card(questions: [choice("a", labels: ["x"]), choice("b", labels: ["x"]), choice("c", labels: ["x"]), choice("d", labels: ["x"])])
        #expect(!four.fitsInline)
        let paged = try card(questions: [choice("a", labels: ["x", "y"])], pages: json(#"[["a"]]"#))
        #expect(!paged.fitsInline)
        // 32 columns fit; 33 do not. CJK counts 2: 16 fit, 17 do not.
        #expect(try card(questions: [choice("a", labels: [String(repeating: "a", count: 32), "b"])]).fitsInline)
        #expect(!(try card(questions: [choice("a", labels: [String(repeating: "a", count: 33), "b"])]).fitsInline))
        #expect(try card(questions: [choice("a", labels: [String(repeating: "报", count: 16), "b"])]).fitsInline)
        #expect(!(try card(questions: [choice("a", labels: [String(repeating: "报", count: 17), "b"])]).fitsInline))
    }

    @Test func columns() {
        #expect(QuestionCard.columns("") == 0)
        #expect(QuestionCard.columns("abc") == 3)
        #expect(QuestionCard.columns("每一步都报") == 10)
        #expect(QuestionCard.columns("질문") == 4)
        #expect(QuestionCard.columns("ｶﾀｶﾅ") == 4)
        #expect(QuestionCard.columns("ＡＢ") == 4)
        #expect(QuestionCard.columns("Ship 🚀") == 7)
        #expect(QuestionCard.columns("é") == 1)
    }

    @Test func otherCardsAndJunkNeverBreakTheMessage() throws {
        // Another card type.
        let seats = try sampleMessage { _, action in action = json(#"{"type":"seats:add","seats":3}"#).objectValue! }
        #expect(seats.questionCard == nil)
        #expect(seats.actionMetadata != nil)
        // Not an action card at all (a task hand-off line).
        var object = sampleObject()
        object["actionMetadata"] = json(#"{"kind":"task-assignment","taskNumber":3}"#)
        #expect(try decode(object).questionCard == nil)
        // Wrong shapes.
        let junks = [#""text""#, "[1,2]", #"{"kind":"action-card"}"#, #"{"kind":"action-card","action":"question:ask"}"#, "null"].map(json)
        for junk in junks {
            object["actionMetadata"] = junk
            let message = try decode(object)
            #expect(message.id == sampleMessageId)
            #expect(message.questionCard == nil)
        }
        object["actionMetadata"] = nil
        #expect(try decode(object).questionCard == nil)
        // No readable question: not a card.
        #expect(try sampleMessage { _, action in action["questions"] = "many" }.questionCard == nil)
        #expect(try sampleMessage { _, action in action["questions"] = json(#"[{"kind":"single"}]"#) }.questionCard == nil)
    }

    @Test func mistypedAndUnknownFieldsAreTolerated() throws {
        let card = try #require(try sampleMessage { metadata, action in
            metadata["futureField"] = json(#"{"nested":[1,2,3]}"#)
            metadata["answererCanClose"] = "yes"
            metadata["confirmationVersion"] = 4
            action["addressee"] = json(#"{"kind":"team","teamId":"t1"}"#)
            action["expiresInMinutes"] = "soon"
            action["questions"] = json(#"""
            [{"id":"a","kind":"rating","text":"Stars?","required":"yes","minItems":"two","options":[{"label":"no value"},{"value":"ok"}]},
             {"id":"b","kind":"single","text":"Q","options":[{"value":"x","label":"X"},{"value":"y","label":"Y"}],"newKey":true},
             "not a question"]
            """#)
        }.questionCard)
        #expect(!card.answererCanClose)
        #expect(card.confirmationVersion == 4)
        #expect(card.addressee == .unknown("team"))
        #expect(!card.canAnswer(currentUserId: addresseeId, isGuest: false))
        #expect(card.expiresInMinutes == nil)
        #expect(card.questions.map(\.id) == ["a", "b"])
        let a = card.questions[0]
        #expect(a.kind == .unknown("rating"))
        #expect(a.required)
        #expect(a.minItems == nil)
        // An option without a value is dropped; one without a label shows its value.
        #expect(a.options == [QuestionOption(value: "ok", label: "ok")])
        // An unknown kind is not a choice question: the sheet.
        #expect(!card.fitsInline)
    }

    @Test func aUserAddresseeWithoutAnIdIsUnknown() throws {
        let card = try #require(try sampleMessage { _, action in action["addressee"] = json(#"{"kind":"user","handle":"x"}"#) }.questionCard)
        #expect(card.addressee == .unknown("user"))
    }

    @Test func messageUpdatedCarriesTheCard() throws {
        let sample = JSONValue.parse(questionCardSampleJSON)!
        let wrapped: JSONValue = .object(["message": sample])
        for args in [[sample], [wrapped]] {
            guard case .messageUpdated(let message) = RealtimeEvent.decode(name: SocketEventName.messageUpdated, args: args) else {
                Issue.record("not a message:updated")
                continue
            }
            #expect(message.questionCard?.questions.first?.id == "report_style")
            #expect(message.actionMetadata == sample["actionMetadata"])
        }
    }
}

// MARK: Request bodies

struct QuestionExecuteBodyTests {
    private func encoded(_ body: QuestionExecuteBody) throws -> JSONValue {
        try #require(JSONValue.parse(try RaftJSON.encode(body)))
    }

    @Test func aSingleChoice() throws {
        let body = QuestionExecuteBody(values: ["report_style": .choice(selected: ["results_only"])])
        let sent = try encoded(body)
        #expect(sent == json(#"{"expectedState":"prepared","form":{"id":"answers","values":{"report_style":{"selected":["results_only"]}}}}"#))
        // No `other` key and no confirmation version when there is none.
        #expect(sent["form"]?["values"]?["report_style"]?["other"] == nil)
        #expect(sent["expectedConfirmationVersion"] == nil)
    }

    @Test func otherTextMultipleAndTextAnswers() throws {
        let body = QuestionExecuteBody(
            values: [
                "report_style": .choice(selected: [], other: "每周一次"),
                "scope": .choice(selected: ["api", "ui"], other: "infra"),
                "notes": .text("ship it\n\"now\""),
            ],
            expectedConfirmationVersion: 3
        )
        let sent = try encoded(body)
        #expect(sent == json(#"""
        {"expectedState":"prepared","expectedConfirmationVersion":3,
         "form":{"id":"answers","values":{
           "report_style":{"selected":[],"other":"每周一次"},
           "scope":{"selected":["api","ui"],"other":"infra"},
           "notes":"ship it\n\"now\""}}}
        """#))
        #expect(sent["form"]?["values"]?["notes"]?.stringValue == "ship it\n\"now\"")
        // `form` has exactly `id` and `values` (anything else is 400 INVALID_FORM_SUBMISSION).
        #expect(Set(sent["form"]?.objectValue?.keys.map { $0 } ?? []) == ["id", "values"])
    }

    @Test func noValuesIsAnEmptyObject() throws {
        let sent = try encoded(QuestionExecuteBody(values: [:]))
        #expect(sent["form"]?["values"] == .object([:]))
    }
}

// MARK: API

struct QuestionAnswerAPITests {
    private static let route = "POST actions/\(sampleMessageId)/execute"
    private static var okBody: String { #"{"messageId":"\#(sampleMessageId)","metadata":\#(executedMetadataJSON)}"# }

    @Test func postsTheAnswersWithTheAppsHeaders() async throws {
        let core = TestCore(session: sampleSession())
        core.server.on(Self.route, .json(200, Self.okBody))
        let result = try await core.api.answerQuestion(
            messageId: sampleMessageId,
            values: ["report_style": .choice(selected: ["results_only"], other: "也报风险")]
        )
        #expect(result.messageId == sampleMessageId)
        #expect(QuestionCard(metadata: result.metadata)?.state == .executed)
        let request = try #require(core.server.requests(Self.route).first)
        #expect(request.header("Authorization") == "Bearer access-1")
        #expect(request.header("X-Server-Id") == "srv-1")
        #expect(request.header("Content-Type") == "application/json")
        #expect(request.header("X-Raft-Client-Platform") != nil)
        #expect(request.json == json(#"{"expectedState":"prepared","form":{"id":"answers","values":{"report_style":{"selected":["results_only"],"other":"也报风险"}}}}"#))
    }

    private func refusal(_ reply: FakeServer.Reply) async -> QuestionAnswerError? {
        let core = TestCore(session: sampleSession())
        core.server.on(Self.route, reply)
        do throws(QuestionAnswerError) {
            _ = try await core.api.answerQuestion(messageId: sampleMessageId, values: [:])
            return nil
        } catch {
            return error
        }
    }

    private func body(_ status: Int, _ code: String, _ extra: String = "") -> FakeServer.Reply {
        .json(status, #"{"error":"refused","errorCode":"\#(code)"\#(extra)}"#)
    }

    @Test func refusalsAreTyped() async {
        #expect(await refusal(body(403, "NOT_ADDRESSEE")) == .notAddressee)
        #expect(await refusal(body(409, "ALREADY_EXECUTED")) == .alreadyExecuted(metadata: nil))
        #expect(await refusal(body(409, "ALREADY_EXECUTED", #","metadata":\#(executedMetadataJSON)"#)) == .alreadyExecuted(metadata: executedMetadata))
        #expect(await refusal(body(409, "ALREADY_ANSWERED")) == .alreadyExecuted(metadata: nil))
        #expect(await refusal(body(409, "QUESTION_EXPIRED")) == .expired)
        #expect(await refusal(body(409, "ACTION_CARD_EXPIRED")) == .expired)
        #expect(await refusal(body(409, "QUESTION_WITHDRAWN")) == .withdrawn)
        #expect(await refusal(body(422, "FORM_REQUIRED")) == .formRequired)
        #expect(await refusal(body(422, "FORM_INVALID", #","issues":[{"field":"report_style","code":"invalid_option"},{"field":"notes","code":"too_long","message":"Too long"}]"#))
            == .formInvalid(issues: [
                QuestionFormIssue(field: "report_style", code: "invalid_option", message: nil),
                QuestionFormIssue(field: "notes", code: "too_long", message: "Too long"),
            ]))
        // `code` is read when `errorCode` is absent.
        #expect(await refusal(.json(403, #"{"code":"NOT_ADDRESSEE"}"#)) == .notAddressee)
    }

    @Test func rateLimitNotFoundAndOthers() async {
        #expect(await refusal(.json(429, #"{"error":"Too many requests"}"#, headers: ["Retry-After": "30"])) == .rateLimited(retryAfter: 30))
        #expect(await refusal(.json(429, "")) == .rateLimited(retryAfter: nil))
        #expect(await refusal(.json(404, #"{"historyLimited":true}"#)) == .notFound)
        guard case .other(let error)? = await refusal(.json(500, #"{"error":"boom","code":"internal"}"#)) else {
            Issue.record("expected .other")
            return
        }
        #expect(error.status == 500)
        #expect(error.serverCode == "internal")
        guard case .other(.transport)? = await refusal(.transportFailure()) else {
            Issue.record("expected a transport error")
            return
        }
    }

    @Test func aBodyWithoutMetadataIsADecodingError() async {
        guard case .other(.decoding)? = await refusal(.json(200, #"{"messageId":"\#(sampleMessageId)"}"#)) else {
            Issue.record("expected a decoding error")
            return
        }
    }
}

// MARK: Store

@MainActor
struct QuestionCardStoreTests {
    private func workspace(_ core: TestCore, readOnly: Bool = false) -> Workspace {
        core.server.on("GET channels", .json(200, "[]"))
        core.server.on("GET channels/dm", .json(200, "[]"))
        core.server.on("GET channels/unread", .json(200, #"{"channels":{},"threadUnread":{}}"#))
        core.server.on("GET messages/channel/\(sampleChannelId)", .json(200, pageJSON([questionCardSampleJSON])))
        return Workspace(serverId: "srv-1", currentUserId: addresseeId, api: core.api, preferences: .inMemory(readOnly: readOnly), realtime: FakeRealtime())
    }

    private func openStore(_ workspace: Workspace) async -> ConversationStore {
        let store = workspace.conversation(for: ConversationRef(channelId: sampleChannelId, title: "general", kind: .channel))
        await store.loadLatest()
        return store
    }

    @Test func anAnswerShowsAtOnce() async throws {
        let core = TestCore(session: sampleSession())
        core.server.on("POST actions/\(sampleMessageId)/execute", .json(200, #"{"messageId":"\#(sampleMessageId)","metadata":\#(executedMetadataJSON)}"#))
        let workspace = workspace(core)
        let store = await openStore(workspace)
        let message = try #require(store.message(id: sampleMessageId))
        #expect(message.questionCard?.state == .prepared)
        let card = try await workspace.answerQuestion(message, values: ["report_style": .choice(selected: ["results_only"])])
        #expect(card?.state == .executed)
        let held = try #require(store.message(id: sampleMessageId))
        #expect(held.questionCard?.state == .executed)
        #expect(held.questionCard?.result?.answers["report_style"] == .choice(selected: ["results_only"], other: "也报风险"))
        // The rest of the message is untouched.
        #expect(held.content == message.content)
        #expect(held.seq == message.seq)
    }

    @Test func alreadyAnsweredAppliesTheCurrentCardAndThrows() async throws {
        let core = TestCore(session: sampleSession())
        core.server.on("POST actions/\(sampleMessageId)/execute", .json(409, #"{"error":"Already answered","errorCode":"ALREADY_EXECUTED","metadata":\#(executedMetadataJSON)}"#))
        let workspace = workspace(core)
        let store = await openStore(workspace)
        let message = try #require(store.message(id: sampleMessageId))
        await #expect(throws: QuestionAnswerError.alreadyExecuted(metadata: executedMetadata)) {
            try await workspace.answerQuestion(message, values: ["report_style": .choice(selected: ["each_step"])])
        }
        #expect(store.message(id: sampleMessageId)?.questionCard?.state == .executed)
    }

    @Test func aRefusalLeavesTheCard() async throws {
        let core = TestCore(session: sampleSession())
        core.server.on("POST actions/\(sampleMessageId)/execute", .json(403, #"{"errorCode":"NOT_ADDRESSEE"}"#))
        let workspace = workspace(core)
        let store = await openStore(workspace)
        let message = try #require(store.message(id: sampleMessageId))
        await #expect(throws: QuestionAnswerError.notAddressee) {
            try await workspace.answerQuestion(message, values: [:])
        }
        #expect(store.message(id: sampleMessageId)?.questionCard?.state == .prepared)
    }

    @Test func readOnlySendsNothing() async throws {
        let core = TestCore(session: sampleSession())
        let workspace = workspace(core, readOnly: true)
        let store = await openStore(workspace)
        let message = try #require(store.message(id: sampleMessageId))
        await #expect(throws: StoreError.readOnly) {
            try await workspace.answerQuestion(message, values: [:])
        }
        #expect(core.server.count("POST actions/\(sampleMessageId)/execute") == 0)
    }

    @Test func messageUpdatedReplacesTheCard() async throws {
        let core = TestCore(session: sampleSession())
        let workspace = workspace(core)
        let store = await openStore(workspace)
        var object = sampleObject()
        object["actionMetadata"] = executedMetadata
        object["updatedAt"] = "2026-11-28T09:00:01.000Z"
        let updated = try decode(object)
        await workspace.handle(.messageUpdated(updated))
        let held = try #require(store.message(id: sampleMessageId))
        #expect(held.actionMetadata == executedMetadata)
        #expect(held.questionCard?.state == .executed)
        // A later withdrawn / expired copy replaces it the same way.
        object["actionMetadata"] = sampleObject()["actionMetadata"].map { meta -> JSONValue in
            var m = meta.objectValue!
            m["state"] = "withdrawn"
            return .object(m)
        }
        await workspace.handle(.messageUpdated(try decode(object)))
        #expect(store.message(id: sampleMessageId)?.questionCard?.state == .withdrawn)
    }

    @Test func applyingMetadataToAMessageNotHeldIsANoOp() async {
        let core = TestCore(session: sampleSession())
        let workspace = workspace(core)
        let store = await openStore(workspace)
        #expect(!store.applyActionMetadata(messageId: "nope", metadata: executedMetadata))
        workspace.applyActionMetadata(messageId: "nope", metadata: executedMetadata)
        #expect(store.message(id: sampleMessageId)?.questionCard?.state == .prepared)
    }
}
