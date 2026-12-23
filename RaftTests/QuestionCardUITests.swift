import Foundation
import SwiftUI
import Testing
@testable import Raft

// The question card's UI rules (qcard-spec §2–§8, §10, §14): what a card shows to whom, where it
// is answered, the Undo window and sending, refusals, the stale-copy guard, and its strings.

// MARK: Fixtures

private let me = "c072c4f9-305e-4369-b1da-b0882c381792"
private let agentId = "e03bf801-dd98-46af-b559-5ad0a4866af8"
private let sampleId = "03089aa0-2157-43ed-a625-aa2e523ffd59"
private let sampleChannel = "2904a998-b87d-49c6-a73c-c92e40860d9f"
private let beforeDeadline = QuestionCard.parseDate("2026-11-28T00:00:00Z")!
private let afterDeadline = QuestionCard.parseDate("2026-12-05T00:00:00Z")!

private func uiDecode(_ object: [String: JSONValue]) -> Message {
    try! RaftJSON.decode(Message.self, from: Data(JSONValue.object(object).jsonString().utf8))
}

/// The real sample message (single choice, 2 options, `placement: inline`), edited.
private func uiSample(_ edit: (inout [String: JSONValue], inout [String: JSONValue]) -> Void = { _, _ in }, message: (inout [String: JSONValue]) -> Void = { _ in }) -> Message {
    var object = JSONValue.parse(questionCardSampleJSON)!.objectValue!
    var metadata = object["actionMetadata"]!.objectValue!
    var action = metadata["action"]!.objectValue!
    edit(&metadata, &action)
    metadata["action"] = .object(action)
    object["actionMetadata"] = .object(metadata)
    message(&object)
    return uiDecode(object)
}

private func uiQuestion(_ id: String, _ kind: String = "single", options: [String] = ["Yes", "No"], required: Bool = true, minItems: Int? = nil, maxItems: Int? = nil) -> JSONValue {
    var value: [String: JSONValue] = ["id": .string(id), "kind": .string(kind), "text": .string("Question \(id)?"), "required": .bool(required)]
    if kind != "text" {
        value["options"] = .array(options.enumerated().map { (index, label) -> JSONValue in
            .object(["value": .string("o\(index)"), "label": .string(label)])
        })
    }
    if let minItems { value["minItems"] = .number(Double(minItems)) }
    if let maxItems { value["maxItems"] = .number(Double(maxItems)) }
    return .object(value)
}

/// A card message built from parts: to me by default, no server placement.
private func uiCard(
    id: String = "m-1",
    state: String = "prepared",
    questions: [JSONValue],
    addressee: JSONValue? = nil,
    placement: String? = nil,
    pages: [[String]]? = nil,
    senderId: String = agentId,
    sourceServerId: String? = nil,
    updatedAt: String? = nil,
    extra: [String: JSONValue] = [:]
) -> Message {
    let mine: JSONValue = ["kind": "user", "userId": .string(me), "handle": "you"]
    var action: [String: JSONValue] = [
        "type": "question:ask", "to": "@you", "expiresInMinutes": 10_080,
        "questions": .array(questions),
        "addressee": addressee ?? mine,
        "expiresAt": "2026-12-04T20:45:20.375Z",
    ]
    if let pages { action["pages"] = .array(pages.map { .array($0.map(JSONValue.string)) }) }
    var metadata: [String: JSONValue] = ["kind": "action-card", "state": .string(state), "requesterAgentId": .string(agentId), "action": .object(action)]
    if let placement { metadata["presentation"] = ["card": ["forms": ["answers": ["placement": .string(placement)]]]] }
    if let sourceServerId { metadata["sourceServerId"] = .string(sourceServerId) }
    for (key, value) in extra { metadata[key] = value }
    var object: [String: JSONValue] = [
        "id": .string(id), "seq": 10, "channelId": .string(sampleChannel), "senderType": "agent", "senderId": .string(senderId),
        "senderName": "Luke", "messageType": "chat", "content": "@you, Luke asked you a question", "createdAt": "2026-11-27T20:45:20.375Z",
        "actionMetadata": .object(metadata),
    ]
    if let updatedAt { object["updatedAt"] = .string(updatedAt) }
    return uiDecode(object)
}

private func card(_ message: Message) -> QuestionCard { message.questionCard! }

private func display(_ message: Message, _ access: QuestionCardAccess = QuestionCardAccess(currentUserId: me), refused: Bool = false) -> QuestionCardDisplay {
    QuestionCardRules.display(card(message), senderId: message.senderId, access: access, refused: refused)
}

/// The string `key` in `language`'s table of the app, formatted (the catalog as built).
private func catalog(_ key: String, _ language: String, _ args: CVarArg...) throws -> String {
    let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
    let bundle = try #require(Bundle(path: path))
    let format = bundle.localizedString(forKey: key, value: "<missing>", table: nil)
    return String(format: format, locale: Locale(identifier: language), arguments: args)
}

// MARK: State (§2)

struct QuestionCardDisplayTests {
    @Test func everyStateHasItsLook() {
        let states: [(String, QuestionCardDisplay)] = [
            ("executed", .answered), ("withdrawn", .withdrawn), ("expired", .ended(.expired)), ("declined", .ended(.expired)),
            ("frozen", .ended(.frozen)), ("closed", .ended(.closed)), ("reconfirm_required", .unsupported), ("snoozed", .unsupported),
        ]
        for (state, expected) in states {
            let message = uiSample { metadata, _ in metadata["state"] = .string(state) }
            #expect(display(message) == expected, "\(state)")
            #expect(QuestionCardView.draws(card(message)) == (expected != .unsupported), "\(state)")
        }
        #expect(card(uiSample { metadata, _ in metadata["state"] = "closed" }).state == .closed)
    }

    /// Past its deadline an open card is labelled "Expired", its options
    /// still enabled for the person asked, still read-only for others.
    @Test func anOpenCardPastItsDeadlineIsStillAnswerable() {
        let message = uiSample()
        #expect(card(message).isPastDeadline(now: afterDeadline))
        #expect(!card(message).isPastDeadline(now: beforeDeadline))
        #expect(display(message).canAnswer)
        #expect(display(message, QuestionCardAccess(currentUserId: "someone-else")) == .open(block: .notAddressee))
    }

    /// "You can still answer." only for the person who can.
    @Test func aCardPastItsDeadlineSaysItStillTakesAnAnswer() throws {
        let line = "Maya didn’t answer within 7 days. Luke was told."
        #expect(QuestionCardRules.pastDeadlineLine(line, canAnswer: false) == line)
        let mine = QuestionCardRules.pastDeadlineLine(line, canAnswer: true)
        #expect(mine.hasPrefix(line))
        #expect(mine.count > line.count)
        #expect(try catalog("actionCard.question.expired.canAnswer", "en") == "You can still answer.")
        #expect(try catalog("actionCard.question.expired.canAnswer", "zh-Hans") == "你仍可回答。")
    }

    @Test func onlyTheAddresseeAnswers() {
        let mine = uiSample()
        #expect(display(mine).canAnswer)
        #expect(display(mine, QuestionCardAccess(currentUserId: "someone-else")) == .open(block: .notAddressee))
        let anyone = uiCard(questions: [uiQuestion("a")], addressee: ["kind": "anyone"])
        #expect(display(anyone, QuestionCardAccess(currentUserId: "someone-else")) == .open(block: nil))
        let unknown = uiCard(questions: [uiQuestion("a")], addressee: ["kind": "team"])
        #expect(display(unknown) == .open(block: .notAddressee))
        // Told by the server (403) that this person is not the addressee: read-only from then on.
        #expect(display(mine, refused: true) == .open(block: .notAddressee))
    }

    @Test func theChannelAndTheServerCanBlockAnswering() {
        let message = uiCard(questions: [uiQuestion("a")], addressee: ["kind": "anyone"])
        var access = QuestionCardAccess(currentUserId: me)
        access.isGuest = true
        #expect(display(message, access) == .open(block: .guest))
        access = QuestionCardAccess(currentUserId: me, isArchived: true)
        #expect(display(message, access) == .open(block: .archived))
        access = QuestionCardAccess(currentUserId: me, joinChannelName: "general")
        #expect(display(message, access) == .open(block: .notMember(channel: "general")))
        // A card the sender (this person) posted, e.g. through an agent acting for them.
        let own = uiCard(questions: [uiQuestion("a")], addressee: ["kind": "anyone"], senderId: me)
        #expect(display(own) == .open(block: .ownCard))
        // A joint channel's copy from another server: answered there.
        let joint = uiCard(questions: [uiQuestion("a")], sourceServerId: "srv-other")
        #expect(display(joint, QuestionCardAccess(currentUserId: me, serverId: "srv-1")) == .open(block: .jointCopy))
        let local = uiCard(questions: [uiQuestion("a")], sourceServerId: "srv-1")
        #expect(display(local, QuestionCardAccess(currentUserId: me, serverId: "srv-1")) == .open(block: nil))
    }
}

// MARK: Placement (§3)

struct QuestionCardPlacementTests {
    @Test func theSampleIsAnsweredWithChips() {
        let sample = card(uiSample())
        #expect(sample.serverPlacement == "inline")
        #expect(QuestionCardRules.answersInline(sample))
        #expect(QuestionCardRules.layout(sample) == .chips)
    }

    @Test func theServersPlacementWinsOverTheLocalRule() {
        // Fits the card by the local rule, but the server says sheet.
        let small = card(uiCard(questions: [uiQuestion("a")], placement: "sheet"))
        #expect(small.fitsInline)
        #expect(QuestionCardRules.layout(small) == .sheet)
        // Four questions would open a sheet locally; the server says inline.
        let four = card(uiCard(questions: ["a", "b", "c", "d"].map { uiQuestion($0) }, placement: "inline"))
        #expect(!four.fitsInline)
        #expect(QuestionCardRules.layout(four) == .list)
    }

    @Test func aTextQuestionAlwaysOpensTheSheet() {
        let text = card(uiCard(questions: [uiQuestion("a"), uiQuestion("t", "text")], placement: "inline"))
        #expect(QuestionCardRules.layout(text) == .sheet)
    }

    @Test func withoutAPlacementTheWebsRuleDecides() {
        #expect(QuestionCardRules.layout(card(uiCard(questions: [uiQuestion("a")]))) == .chips)
        #expect(QuestionCardRules.layout(card(uiCard(questions: [uiQuestion("a", "multiple", options: ["A", "B", "C"])]))) == .list)
        #expect(QuestionCardRules.layout(card(uiCard(questions: [uiQuestion("a"), uiQuestion("b")]))) == .list)
        #expect(QuestionCardRules.layout(card(uiCard(questions: ["a", "b", "c", "d"].map { uiQuestion($0) }))) == .sheet)
        let long = String(repeating: "x", count: 33)
        #expect(QuestionCardRules.layout(card(uiCard(questions: [uiQuestion("a", options: [long, "No"])]))) == .sheet)
        // 16 CJK characters are 32 columns: still on the card; 17 are not.
        #expect(QuestionCardRules.layout(card(uiCard(questions: [uiQuestion("a", options: [String(repeating: "问", count: 16), "否"])]))) == .chips)
        #expect(QuestionCardRules.layout(card(uiCard(questions: [uiQuestion("a", options: [String(repeating: "问", count: 17), "否"])]))) == .sheet)
        #expect(QuestionCardRules.layout(card(uiCard(questions: [uiQuestion("a"), uiQuestion("b")], pages: [["a"], ["b"]]))) == .sheet)
    }

    @Test func oneOptionIsOneButton() {
        let confirm = card(uiCard(questions: [uiQuestion("ship", options: ["Yes, ship it"])], placement: "inline"))
        #expect(QuestionCardRules.layout(confirm) == .confirm)
        #expect(QuestionCardRules.confirmValues(confirm) == ["ship": .choice(selected: ["o0"])])
    }

    @Test func sheetPages() {
        let paged = card(uiCard(questions: ["a", "b", "c"].map { uiQuestion($0) }, pages: [["a", "b"], ["zz"], ["c"]]))
        #expect(QuestionCardRules.pages(paged).map { $0.map(\.id) } == [["a", "b"], ["c"]])
        #expect(QuestionCardRules.page(of: "c", in: paged) == 1)
        #expect(QuestionCardRules.page(of: "nope", in: paged) == nil)
        let plain = card(uiCard(questions: ["a", "b"].map { uiQuestion($0) }))
        #expect(QuestionCardRules.pages(plain).map { $0.map(\.id) } == [["a"], ["b"]])
    }

    /// Design (build 9 qcard review): "Question n of total" only when every page holds one
    /// question; a page of several hides it (Back/Next stay), one page never shows it.
    @Test func thePageCounterOnlyCountsOneQuestionPages() {
        let grouped = card(uiCard(questions: ["a", "b", "c"].map { uiQuestion($0) }, pages: [["a", "b"], ["c"]]))
        #expect(!QuestionCardRules.showsPageCounter(QuestionCardRules.pages(grouped)))
        let single = card(uiCard(questions: ["a", "b", "c"].map { uiQuestion($0) }, pages: [["a"], ["b"], ["c"]]))
        #expect(QuestionCardRules.showsPageCounter(QuestionCardRules.pages(single)))
        let plain = card(uiCard(questions: ["a", "b"].map { uiQuestion($0) }))
        #expect(QuestionCardRules.showsPageCounter(QuestionCardRules.pages(plain)))
        let onePage = card(uiCard(questions: ["a", "b"].map { uiQuestion($0) }, pages: [["a", "b"]]))
        #expect(!QuestionCardRules.showsPageCounter(QuestionCardRules.pages(onePage)))
        let oneQuestion = card(uiCard(questions: [uiQuestion("a")]))
        #expect(!QuestionCardRules.showsPageCounter(QuestionCardRules.pages(oneQuestion)))
    }
}

// MARK: Answers (§4, §9)

struct QuestionCardAnswerTests {
    @Test func itemRanges() {
        let q = card(uiCard(questions: [
            uiQuestion("m", "multiple", options: ["A", "B", "C"]),
            uiQuestion("n", "multiple", options: ["A", "B", "C"], minItems: 2, maxItems: 2),
        ])).questions
        #expect(QuestionCardRules.itemRange(q[0]) == 1...4)
        #expect(QuestionCardRules.itemRange(q[1]) == 2...2)
    }

    @Test func theDraftKeepsToItsLimits() {
        var draft = QuestionDraft()
        draft.toggle("m", "a", max: 2)
        draft.toggle("m", "b", max: 2)
        draft.toggle("m", "c", max: 2)
        #expect(draft.choices("m") == ["a", "b"])
        draft.toggleOther("m", single: false, max: 2)
        #expect(!draft.otherOn.contains("m"))
        draft.toggle("m", "b", max: 2)
        draft.toggleOther("m", single: false, max: 2)
        #expect(draft.otherOn.contains("m"))
        // Single choice: Other… replaces the option, an option replaces Other….
        draft.choose("s", "x")
        draft.toggleOther("s", single: true, max: 1)
        #expect(draft.choices("s").isEmpty && draft.otherOn.contains("s"))
        draft.choose("s", "y")
        #expect(draft.choices("s") == ["y"] && !draft.otherOn.contains("s"))
    }

    @Test func issuesAndValues() {
        let c = card(uiCard(questions: [
            uiQuestion("s"),
            uiQuestion("m", "multiple", options: ["A", "B", "C"], minItems: 2),
            uiQuestion("t", "text", required: false),
        ]))
        var draft = QuestionDraft()
        #expect(QuestionCardRules.firstIssue(c.questions, draft) == .chooseFirst)
        draft.choose("s", "o1")
        draft.toggle("m", "o0", max: 4)
        #expect(QuestionCardRules.issue(c.questions[1], draft) == .chooseFirst)
        draft.toggleOther("m", single: false, max: 4)
        #expect(QuestionCardRules.issue(c.questions[1], draft) == .writeFirst)
        draft.otherText["m"] = "  Both  "
        #expect(QuestionCardRules.firstIssue(c.questions, draft) == nil)
        // The optional text left empty is skipped (left out).
        #expect(QuestionCardRules.values(c, draft) == [
            "s": .choice(selected: ["o1"]),
            "m": .choice(selected: ["o0"], other: "Both"),
        ])
        draft.text["t"] = " notes "
        #expect(QuestionCardRules.values(c, draft)["t"] == .text("notes"))
        let required = card(uiCard(questions: [uiQuestion("t", "text")]))
        #expect(QuestionCardRules.firstIssue(required.questions, QuestionDraft()) == .writeFirst)
    }

    @Test func aSingleChoiceOtherSendsOnlyItsText() {
        let c = card(uiSample())
        var draft = QuestionDraft()
        draft.toggleOther("report_style", single: true, max: 1)
        draft.otherText["report_style"] = "也报风险"
        #expect(QuestionCardRules.values(c, draft) == ["report_style": .choice(selected: [], other: "也报风险")])
    }
}

// MARK: Text (§4.2, §6, §7, §14)

struct QuestionCardTextTests {
    @Test func remainingTimeIsRoundedDown() throws {
        let now = beforeDeadline
        #expect(QuestionCardRules.remaining(until: now.addingTimeInterval(7 * 86_400 - 1), now: now) == L10n.f("qcard_left_days", "%lld days left", Int64(6)))
        #expect(QuestionCardRules.remaining(until: now.addingTimeInterval(5 * 3_600 + 59), now: now) == L10n.f("qcard_left_hours", "%lld hours left", Int64(5)))
        #expect(QuestionCardRules.remaining(until: now.addingTimeInterval(30), now: now) == L10n.f("qcard_left_min", "%lld min left", Int64(1)))
        #expect(try catalog("qcard_left_days", "en", Int64(1)) == "1 day left")
        #expect(try catalog("qcard_left_days", "en", Int64(6)) == "6 days left")
        #expect(try catalog("qcard_left_hours", "en", Int64(1)) == "1 hour left")
        #expect(try catalog("qcard_left_min", "en", Int64(12)) == "12 min left")
        #expect(try catalog("qcard_left_days", "zh-Hans", Int64(6)) == "还剩 6 天")
    }

    @Test func titlesArePluralisedByQuestionCount() throws {
        #expect(try catalog("qcard_title_you", "en", Int64(1)) == "Question for you")
        #expect(try catalog("qcard_title_you", "en", Int64(3)) == "Questions for you")
        #expect(try catalog("qcard_title_person", "en", "Maya", Int64(1)) == "Question for Maya")
        #expect(try catalog("qcard_title_person", "en", "Maya", Int64(2)) == "Questions for Maya")
        #expect(try catalog("qcard_title_anyone", "en", Int64(1)) == "Question for anyone here")
        #expect(try catalog("qcard_a11y_card_person", "en", "Luke", "Maya", Int64(2)) == "Questions from Luke for Maya")
        #expect(try catalog("qcard_a11y_card_you", "en", "Luke", Int64(1)) == "Question from Luke for you")
        #expect(try catalog("qcard_title_person", "zh-Hans", "Maya", Int64(2)) == "给 Maya 的问题")
        #expect(try catalog("qcard_a11y_card_person", "zh-Hans", "Luke", "Maya", Int64(1)) == "Luke 给 Maya 的问题")
        #expect(try catalog("actionCard.question.page", "zh-Hans", Int64(2), Int64(3)) == "第 2 题，共 3 题")
        #expect(try catalog("qcard_send_failed", "en") == "Couldn’t send your answer. Try again.")
    }

    @Test func howLongItWaited() {
        let en = Locale(identifier: "en_US")
        #expect(QuestionCardRules.waited(minutes: 10_080, locale: en) == "7 days")
        #expect(QuestionCardRules.waited(minutes: nil, locale: en) == "7 days")
        #expect(QuestionCardRules.waited(minutes: 120, locale: en) == "2 hours")
        #expect(QuestionCardRules.waited(minutes: 90, locale: en) == "90 minutes")
        let zh = Locale(identifier: "zh_CN")
        #expect(QuestionCardRules.waited(minutes: 1_440, locale: zh) == "1 天")
        #expect(QuestionCardRules.waited(minutes: 120, locale: zh) == "2 小时")
        #expect(QuestionCardRules.waited(minutes: 90, locale: zh) == "90 分钟")
    }

    @Test func answersAsTheAnsweredCardShowsThem() {
        let question = card(uiCard(questions: [uiQuestion("m", "multiple", options: ["Maya", "Leo"])])).questions[0]
        #expect(QuestionCardRules.answerText(.choice(selected: ["o1", "o0"], other: nil), question: question) == "Leo, Maya")
        #expect(QuestionCardRules.answerText(.choice(selected: ["gone"], other: nil), question: question) == "gone")
        #expect(QuestionCardRules.answerText(.choice(selected: [], other: " me "), question: question)
            == L10n.f("actionCard.question.ownAnswer", "Own answer: %1$@", "me"))
        #expect(QuestionCardRules.answerText(.choice(selected: ["o1"], other: "me"), question: question)
            == L10n.f("actionCard.question.choicesAndOwnAnswer", "%1$@, own answer: %2$@", "Leo", "me"))
        #expect(QuestionCardRules.answerText(.skipped, question: question) == nil)
        #expect(QuestionCardRules.answerText(nil, question: question) == nil)
        let long = String(repeating: "a", count: 60)
        #expect(QuestionCardRules.answerText(.text(long), question: nil) == String(repeating: "a", count: 50) + "…")
        #expect(QuestionCardRules.answerText(.text(long), question: nil, limit: nil) == long)
    }

    @Test func whenItWasAnswered() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = QuestionCard.parseDate("2026-11-28T12:00:00Z")!
        let today = QuestionCard.parseDate("2026-11-28T04:47:00Z")!
        let yesterday = QuestionCard.parseDate("2026-11-27T20:00:00Z")!
        let older = QuestionCard.parseDate("2026-11-20T20:00:00Z")!
        #expect(QuestionCardRules.answeredTime(today, now: now, calendar: calendar) == RaftFormat.clock(today))
        #expect(QuestionCardRules.answeredTime(yesterday, now: now, calendar: calendar).hasPrefix(L10n.t("activity_list_day_yesterday", "Yesterday") + " "))
        #expect(!QuestionCardRules.answeredTime(older, now: now, calendar: calendar).contains(":"))
    }

    @Test func copyAnswers() {
        let answered = card(uiSample { metadata, _ in
            metadata["state"] = "executed"
            metadata["result"] = ["kind": "question-answers", "answers": ["report_style": ["kind": "choice", "selected": ["results_only"]]]]
        })
        #expect(QuestionCardRules.copyText(answered) == "你希望我怎么汇报进度？\n只报结果和卡点")
    }
}

// MARK: Refusals (§8.3)

struct QuestionCardRefusalTests {
    private static let route = "POST actions/\(sampleId)/execute"

    private func refusal(_ reply: FakeServer.Reply) async -> QuestionRefusal? {
        let core = TestCore(session: sampleSession())
        core.server.on(Self.route, reply)
        do throws(QuestionRefusal) {
            _ = try await core.api.answerQuestionReporting(messageId: sampleId, values: [:])
            return nil
        } catch {
            return error
        }
    }

    @Test func theServersSentenceIsKept() async {
        let expired = await refusal(.json(409, #"{"error":"This question has expired.","errorCode":"QUESTION_EXPIRED"}"#))
        #expect(expired == QuestionRefusal(error: .expired, message: "This question has expired."))
        let form = await refusal(.json(422, #"{"error":"Invalid form","errorCode":"FORM_INVALID","issues":[{"field":"values.notes","code":"too_long","message":"Too long"}]}"#))
        #expect(form?.message == "Too long")
        let bare = await refusal(.json(403, #"{"errorCode":"NOT_ADDRESSEE","error":"  "}"#))
        #expect(bare == QuestionRefusal(error: .notAddressee, message: nil))
    }

    @Test func whatEachRefusalDoes() {
        let failed = L10n.t("qcard_send_failed", "Couldn’t send your answer. Try again.")
        let changed = L10n.t("actionCard.question.notSent", "Not sent: the card changed. Answer again.")
        func failure(_ error: QuestionAnswerError, _ message: String? = nil) -> QuestionFailure {
            QuestionCardRules.failure(QuestionRefusal(error: error, message: message))
        }
        #expect(failure(.alreadyExecuted(metadata: ["state": "executed"])) == QuestionFailure(toast: changed))
        #expect(failure(.alreadyExecuted(metadata: nil)) == QuestionFailure(toast: changed, refetch: true))
        #expect(failure(.expired, "Expired.") == QuestionFailure(toast: "Expired.", localState: "expired"))
        #expect(failure(.withdrawn) == QuestionFailure(toast: changed, localState: "withdrawn"))
        #expect(failure(.notAddressee, "Not for you.") == QuestionFailure(toast: "Not for you.", refused: true))
        #expect(failure(.formInvalid(issues: [QuestionFormIssue(field: "values.notes", code: nil, message: "Too long")]), "Too long")
            == QuestionFailure(toast: "Too long", reopenField: "notes"))
        #expect(failure(.rateLimited(retryAfter: 3)) == QuestionFailure(toast: failed))
        #expect(failure(.cancelled, "ignored") == QuestionFailure(toast: failed))
        #expect(failure(.other(.transport("offline"))) == QuestionFailure(toast: failed))
        #expect(failure(.other(.http(status: 500, body: nil, traceId: nil)), "boom") == QuestionFailure(toast: failed))
        #expect(failure(.other(.http(status: 409, body: nil, traceId: nil))) == QuestionFailure(toast: changed, refetch: true))
        #expect(failure(.other(.http(status: 400, body: nil, traceId: nil)), "Bad") == QuestionFailure(toast: "Bad"))
    }

    @Test func fieldsNameTheirQuestion() {
        #expect(QuestionCardRules.questionId(fromField: "values.report_style") == "report_style")
        #expect(QuestionCardRules.questionId(fromField: "form.values.notes") == "notes")
        #expect(QuestionCardRules.questionId(fromField: "/values/notes") == "notes")
        #expect(QuestionCardRules.questionId(fromField: "notes") == "notes")
    }
}

// MARK: Stale copies (§10)

@MainActor
struct QuestionCardStaleGuardTests {
    private var executed: JSONValue {
        var metadata = uiSample().actionMetadata!.objectValue!
        metadata["state"] = "executed"
        metadata["result"] = ["kind": "question-answers", "answers": ["report_style": ["kind": "choice", "selected": ["each_step"]]]]
        return .object(metadata)
    }

    @Test func anEndedCardNeverOpensAgain() {
        let answered = uiSample { metadata, _ in metadata["state"] = "executed" }
        let open = uiSample()
        #expect(QuestionCard.keepsHeld(answered, over: open))
        #expect(open.keepingQuestionCard(of: answered).questionCard?.state == .executed)
        // Ended to ended goes through (answered, then withdrawn).
        let withdrawn = uiSample { metadata, _ in metadata["state"] = "withdrawn" }
        #expect(!QuestionCard.keepsHeld(answered, over: withdrawn))
        // Open to answered goes through.
        #expect(!QuestionCard.keepsHeld(open, over: answered))
    }

    @Test func anOlderCopyLoses() {
        let newer = uiSample(message: { $0["updatedAt"] = "2026-11-28T10:00:00.000Z" })
        let older = uiSample({ metadata, _ in metadata["state"] = "withdrawn" }, message: { $0["updatedAt"] = "2026-11-28T09:00:00.000Z" })
        #expect(QuestionCard.keepsHeld(newer, over: older))
        let later = uiSample({ metadata, _ in metadata["state"] = "withdrawn" }, message: { $0["updatedAt"] = "2026-11-28T11:00:00.000Z" })
        #expect(!QuestionCard.keepsHeld(newer, over: later))
    }

    @Test func aCopyWithoutMetadataKeepsTheCard() {
        let held = uiSample()
        let bare = uiSample(message: { $0.removeValue(forKey: "actionMetadata") })
        #expect(QuestionCard.keepsHeld(held, over: bare))
        #expect(bare.keepingQuestionCard(of: held).questionCard != nil)
        // Not a question card any more (other metadata): the new copy wins.
        let other = uiSample(message: { $0["actionMetadata"] = ["kind": "task-assignment"] })
        #expect(!QuestionCard.keepsHeld(held, over: other))
        // Nothing held: the copy as it came.
        #expect(bare.keepingQuestionCard(of: nil).questionCard == nil)
    }

    private func workspace(_ core: TestCore) -> Workspace {
        core.server.on("GET channels", .json(200, "[]"))
        core.server.on("GET channels/dm", .json(200, "[]"))
        core.server.on("GET channels/unread", .json(200, #"{"channels":{},"threadUnread":{}}"#))
        core.server.on("GET messages/channel/\(sampleChannel)", .json(200, pageJSON([questionCardSampleJSON])))
        return Workspace(serverId: "srv-1", currentUserId: me, api: core.api, preferences: .inMemory(readOnly: false), realtime: FakeRealtime())
    }

    @Test func anAnsweredCardSurvivesStaleUpdatesAndReloads() async {
        let core = TestCore(session: sampleSession())
        let workspace = workspace(core)
        let store = workspace.conversation(for: ConversationRef(channelId: sampleChannel, title: "general", kind: .channel))
        await store.loadLatest()
        workspace.applyActionMetadata(messageId: sampleId, metadata: executed)
        #expect(store.message(id: sampleId)?.questionCard?.state == .executed)
        // A `message:updated` sent before the answer, arriving after it.
        await workspace.handle(.messageUpdated(uiSample()))
        #expect(store.message(id: sampleId)?.questionCard?.state == .executed)
        // The page read again (a cached or lagging copy).
        await store.loadLatest()
        #expect(store.message(id: sampleId)?.questionCard?.state == .executed)
        #expect(store.message(id: sampleId)?.questionCard?.result?.answers["report_style"] == .choice(selected: ["each_step"], other: nil))
        // A later state still comes through.
        await workspace.handle(.messageUpdated(uiSample { metadata, _ in metadata["state"] = "withdrawn" }))
        #expect(store.message(id: sampleId)?.questionCard?.state == .withdrawn)
    }

    @Test func aThreadsParentKeepsItsAnsweredCard() {
        let core = TestCore(session: sampleSession())
        let workspace = workspace(core)
        let parent = uiSample()
        let thread = workspace.thread(for: ThreadRef(parentChannelId: sampleChannel, parentMessageId: sampleId, threadChannelId: nil, title: "general", parent: parent))
        #expect(thread.parent?.questionCard?.state == .prepared)
        workspace.applyActionMetadata(messageId: sampleId, metadata: executed)
        #expect(thread.parent?.questionCard?.state == .executed)
        #expect(workspace.heldMessage(id: sampleId)?.questionCard?.state == .executed)
        thread.applyParentUpdate(uiSample())
        #expect(thread.parent?.questionCard?.state == .executed)
    }
}

// MARK: Undo and sending (§8)

/// Durations the center waited for, the windows answered at once and the send timeout held.
private final class Waits: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Duration] = []
    /// Waits that return at once; the rest hold until cancelled.
    let quick: Set<Duration>

    init(quick: Set<Duration>) { self.quick = quick }

    var asked: [Duration] { lock.withLock { values } }

    func sleep(_ duration: Duration) async throws {
        lock.withLock { values.append(duration) }
        if quick.contains(duration) { return }
        try await Task.sleep(for: .seconds(60))
    }
}

@MainActor
private final class Calls {
    var executed: [[String: QuestionAnswerValue]] = []
    var toasts: [RaftToastItem] = []
    var haptics: [QuestionHaptic] = []
}

@MainActor
private func until(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<400 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

@MainActor
struct QuestionCardCenterTests {
    private let undo = QuestionCardRules.undoWindow(voiceOverRunning: false)

    private func makeCenter(
        waits: Waits,
        calls: Calls,
        voiceOver: Bool = false,
        execute: QuestionCardCenter.Execute? = nil
    ) -> QuestionCardCenter {
        let answered: QuestionCardCenter.Execute = { [calls] message, values in
            calls.executed.append(values)
            var metadata = message.actionMetadata?.objectValue ?? [:]
            metadata["state"] = "executed"
            return QuestionCard(metadata: .object(metadata))
        }
        let center = QuestionCardCenter(workspace: nil, execute: execute ?? answered)
        center.sleep = { try await waits.sleep($0) }
        center.voiceOverRunning = { voiceOver }
        center.haptic = { [calls] in calls.haptics.append($0) }
        center.showToast = { [calls] in calls.toasts.append($0) }
        center.agentName = { _, _ in "Luke" }
        return center
    }

    @Test func theUndoWindow() {
        #expect(QuestionCardRules.undoWindow(voiceOverRunning: false) == .milliseconds(1500))
        #expect(QuestionCardRules.undoWindow(voiceOverRunning: true) == .seconds(5))
        #expect(QuestionCardRules.chipSettle == .milliseconds(150))
    }

    @Test func aChipShowsChosenThenUndoThenSends() async {
        let waits = Waits(quick: [QuestionCardRules.chipSettle, undo])
        let calls = Calls()
        let center = makeCenter(waits: waits, calls: calls)
        let message = uiSample()
        let session = center.session(message.id)
        session.draft.choose("report_style", "each_step")
        center.submit(message, values: ["report_style": .choice(selected: ["each_step"])], chip: true)
        #expect(session.phase == .settling)
        #expect(!session.isEditing)
        #expect(await until { calls.executed.count == 1 && session.phase == .editing })
        #expect(Array(waits.asked.prefix(2)) == [QuestionCardRules.chipSettle, undo])
        #expect(calls.executed == [["report_style": .choice(selected: ["each_step"])]])
        #expect(calls.toasts.map(\.text) == [L10n.f("qcard_sent_toast", "Answer sent to %1$@", "Luke")])
        #expect(calls.toasts.first?.kind == .success)
        #expect(calls.haptics == [.success])
        #expect(session.draft == QuestionDraft())
        #expect(session.undoShown == 1)
    }

    @Test func undoInTheWindowSendsNothing() async {
        let waits = Waits(quick: [QuestionCardRules.chipSettle])
        let calls = Calls()
        let center = makeCenter(waits: waits, calls: calls)
        let message = uiSample()
        let session = center.session(message.id)
        session.draft.choose("report_style", "each_step")
        center.submit(message, values: ["report_style": .choice(selected: ["each_step"])], chip: true)
        #expect(await until { session.phase == .undo })
        center.undo(message.id)
        #expect(session.phase == .editing)
        // A chip's choice goes with Undo; a second tap submits again.
        #expect(session.draft.choices("report_style").isEmpty)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(calls.executed.isEmpty)
        #expect(calls.haptics == [.selection])
        center.submit(message, values: ["report_style": .choice(selected: ["results_only"])])
        #expect(session.phase == .undo)
        #expect(session.undoShown == 2)
        center.undo(message.id)
        #expect(session.phase == .editing)
    }

    @Test func anAnswerButtonsUndoKeepsTheDraft() async {
        let waits = Waits(quick: [])
        let calls = Calls()
        let center = makeCenter(waits: waits, calls: calls)
        let message = uiSample()
        let session = center.session(message.id)
        session.draft.toggleOther("report_style", single: true, max: 1)
        session.draft.otherText["report_style"] = "Weekly"
        center.submit(message, values: ["report_style": .choice(selected: [], other: "Weekly")])
        #expect(session.phase == .undo)
        center.undo(message.id)
        #expect(session.draft.otherText["report_style"] == "Weekly")
        #expect(session.draft.otherOn.contains("report_style"))
    }

    @Test func voiceOverGetsFiveSeconds() async {
        let waits = Waits(quick: [])
        let calls = Calls()
        let center = makeCenter(waits: waits, calls: calls, voiceOver: true)
        let message = uiSample()
        center.submit(message, values: ["report_style": .choice(selected: ["each_step"])])
        #expect(await until { waits.asked.count == 1 })
        #expect(waits.asked == [.seconds(5)])
        center.undo(message.id)
    }

    @Test func leavingThePageSendsWhatWaits() async {
        let waits = Waits(quick: [])
        let calls = Calls()
        let center = makeCenter(waits: waits, calls: calls)
        let message = uiSample()
        center.submit(message, values: ["report_style": .choice(selected: ["each_step"])])
        #expect(center.session(message.id).phase == .undo)
        center.flush()
        #expect(await until { calls.executed.count == 1 })
        #expect(await until { center.session(message.id).phase == .editing })
    }

    @Test func aCardThatEndsMeanwhileSendsNothing() async {
        let waits = Waits(quick: [])
        let calls = Calls()
        let center = makeCenter(waits: waits, calls: calls)
        let message = uiSample()
        center.submit(message, values: ["report_style": .choice(selected: ["each_step"])])
        center.sheet = QuestionSheetTarget(id: message.id, message: message)
        center.cardChanged(message.id, state: .executed)
        #expect(center.session(message.id).phase == .editing)
        #expect(center.sheet == nil)
        center.flush()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(calls.executed.isEmpty)
        #expect(calls.toasts.isEmpty)
    }

    @Test func aRefusalSaysWhyAndMakesTheCardReadOnly() async {
        let waits = Waits(quick: [undo])
        let calls = Calls()
        let center = makeCenter(waits: waits, calls: calls) { _, _ in
            throw QuestionRefusal(error: .notAddressee, message: "This question is for Maya.")
        }
        let message = uiSample()
        center.submit(message, values: ["report_style": .choice(selected: ["each_step"])])
        #expect(await until { calls.toasts.count == 1 })
        #expect(calls.toasts.first?.text == "This question is for Maya.")
        #expect(calls.toasts.first?.kind == .failure)
        #expect(calls.haptics == [.error])
        #expect(center.session(message.id).refused)
        #expect(center.session(message.id).phase == .editing)
    }

    @Test func aFormRefusalOpensTheSheetOnItsPage() async {
        let waits = Waits(quick: [undo])
        let calls = Calls()
        let center = makeCenter(waits: waits, calls: calls) { _, _ in
            throw QuestionRefusal(error: .formInvalid(issues: [QuestionFormIssue(field: "values.c", code: "too_long", message: "Too long")]), message: "Too long")
        }
        let message = uiCard(questions: ["a", "b", "c"].map { uiQuestion($0) }, pages: [["a", "b"], ["c"]])
        center.submit(message, values: ["a": .choice(selected: ["o0"])], fromSheet: true)
        #expect(await until { center.sheet != nil })
        #expect(center.sheet?.id == message.id)
        #expect(center.session(message.id).page == 1)
        #expect(calls.toasts.map(\.text) == ["Too long"])
    }

    @Test func theRequestGivesUpAfterItsTimeout() async {
        let waits = Waits(quick: [undo, QuestionCardRules.sendTimeout])
        let calls = Calls()
        let center = makeCenter(waits: waits, calls: calls) { _, _ in
            try await Task.sleep(for: .seconds(60))
            return nil
        }
        let message = uiSample()
        center.submit(message, values: ["report_style": .choice(selected: ["each_step"])])
        #expect(await until { calls.toasts.count == 1 })
        #expect(calls.toasts.first?.text == L10n.t("qcard_send_failed", "Couldn’t send your answer. Try again."))
        #expect(waits.asked.contains(QuestionCardRules.sendTimeout))
        #expect(center.session(message.id).phase == .editing)
    }

    @Test func readOnlyIsSaid() async {
        let waits = Waits(quick: [undo])
        let calls = Calls()
        let center = makeCenter(waits: waits, calls: calls) { _, _ in throw StoreError.readOnly }
        let message = uiSample()
        center.submit(message, values: ["report_style": .choice(selected: ["each_step"])])
        #expect(await until { calls.toasts.count == 1 })
        #expect(calls.toasts.first?.text == ErrorText.describe(StoreError.readOnly))
    }

    @Test func nothingToSendIsNotSubmitted() {
        let calls = Calls()
        let center = makeCenter(waits: Waits(quick: []), calls: calls)
        let message = uiSample()
        center.submit(message, values: [:])
        #expect(center.session(message.id).phase == .editing)
    }

    @Test func anExpiredRefusalEndsTheCardHere() async throws {
        let core = TestCore(session: sampleSession())
        core.server.on("GET channels", .json(200, "[]"))
        core.server.on("GET channels/dm", .json(200, "[]"))
        core.server.on("GET channels/unread", .json(200, #"{"channels":{},"threadUnread":{}}"#))
        core.server.on("GET messages/channel/\(sampleChannel)", .json(200, pageJSON([questionCardSampleJSON])))
        core.server.on("POST actions/\(sampleId)/execute", .json(409, #"{"error":"This question has expired.","errorCode":"QUESTION_EXPIRED"}"#))
        let workspace = Workspace(serverId: "srv-1", currentUserId: me, api: core.api, preferences: .inMemory(readOnly: false), realtime: FakeRealtime())
        let store = workspace.conversation(for: ConversationRef(channelId: sampleChannel, title: "general", kind: .channel))
        await store.loadLatest()
        let message = try #require(store.message(id: sampleId))
        let calls = Calls()
        let center = QuestionCardCenter(workspace: workspace)
        center.sleep = { try await Waits(quick: [QuestionCardRules.undoWindow(voiceOverRunning: false)]).sleep($0) }
        center.voiceOverRunning = { false }
        center.haptic = { [calls] in calls.haptics.append($0) }
        center.showToast = { [calls] in calls.toasts.append($0) }
        center.submit(message, values: ["report_style": .choice(selected: ["each_step"])])
        #expect(await until { calls.toasts.count == 1 })
        #expect(calls.toasts.first?.text == "This question has expired.")
        #expect(store.message(id: sampleId)?.questionCard?.state == .expired)
        #expect(core.server.count("POST actions/\(sampleId)/execute") == 1)
        // Review A: "Sending…" until the row shows the ended card, never the open card again.
        #expect(center.session(message.id).phase == .sending)
        center.cardChanged(message.id, state: .expired)
        #expect(center.session(message.id).phase == .editing)
    }

    @Test func anEndedRefusalGoesBackToAnsweringIfNoRowShowsIt() async {
        let waits = Waits(quick: [undo])
        let calls = Calls()
        let center = makeCenter(waits: waits, calls: calls) { _, _ in
            throw QuestionRefusal(error: .expired, message: "This question expired before your answer arrived.")
        }
        let message = uiSample()
        center.submit(message, values: ["report_style": .choice(selected: ["each_step"])])
        #expect(await until { calls.toasts.count == 1 })
        #expect(center.session(message.id).phase == .sending)
        #expect(await until { center.session(message.id).phase == .editing })
    }

    @Test func aNetworkFailureIsBackToAnsweringAtOnce() async {
        let waits = Waits(quick: [undo])
        let calls = Calls()
        let center = makeCenter(waits: waits, calls: calls) { _, _ in throw APIError.transport("offline") }
        let message = uiSample()
        center.submit(message, values: ["report_style": .choice(selected: ["each_step"])])
        #expect(await until { calls.toasts.count == 1 })
        #expect(center.session(message.id).phase == .editing)
    }

    @Test func readOnlyNeverReachesTheServer() async throws {
        let core = TestCore(session: sampleSession())
        core.server.on("GET channels", .json(200, "[]"))
        core.server.on("GET channels/dm", .json(200, "[]"))
        core.server.on("GET channels/unread", .json(200, #"{"channels":{},"threadUnread":{}}"#))
        core.server.on("GET messages/channel/\(sampleChannel)", .json(200, pageJSON([questionCardSampleJSON])))
        let workspace = Workspace(serverId: "srv-1", currentUserId: me, api: core.api, preferences: .inMemory(readOnly: true), realtime: FakeRealtime())
        let store = workspace.conversation(for: ConversationRef(channelId: sampleChannel, title: "general", kind: .channel))
        await store.loadLatest()
        let message = try #require(store.message(id: sampleId))
        let calls = Calls()
        let center = QuestionCardCenter(workspace: workspace)
        center.sleep = { try await Waits(quick: [QuestionCardRules.undoWindow(voiceOverRunning: false)]).sleep($0) }
        center.voiceOverRunning = { false }
        center.haptic = { _ in }
        center.showToast = { [calls] in calls.toasts.append($0) }
        center.submit(message, values: ["report_style": .choice(selected: ["each_step"])])
        #expect(await until { calls.toasts.count == 1 })
        #expect(core.server.count("POST actions/\(sampleId)/execute") == 0)
        #expect(store.message(id: sampleId)?.questionCard?.state == .prepared)
    }
}

struct QuestionCardAddresseeNameTests {
    @Test func theDisplayNameComesBeforeTheHandle() {
        // A member with a display name: "Question for Maya Chen", not "@maya".
        #expect(QuestionCardNames.addresseeName(displayName: "Maya Chen", name: "maya", handle: "maya", to: "@maya") == "Maya Chen")
        // No display name: the member's name.
        #expect(QuestionCardNames.addresseeName(displayName: nil, name: "maya", handle: "maya", to: "@maya") == "maya")
        #expect(QuestionCardNames.addresseeName(displayName: "", name: "maya", handle: "maya", to: "@maya") == "maya")
        // No such member: the handle.
        #expect(QuestionCardNames.addresseeName(displayName: nil, name: nil, handle: "maya", to: "@maya") == "@maya")
        // Nothing else: the card's `to`.
        #expect(QuestionCardNames.addresseeName(displayName: nil, name: nil, handle: nil, to: "someone") == "someone")
    }
}

// MARK: Long options

/// A label of the server's longest (40 characters) is never cut: the control grows with it.
@MainActor
struct QuestionCardLongOptionTests {
    private static let long = "这是一个很长的选项标题用来确认在手机宽度下会完整换行显示而不是被截断成一行省略号"

    private func height(_ view: some View, width: CGFloat) -> CGFloat {
        let host = UIHostingController(rootView: view.environment(\.dynamicTypeSize, .large))
        host.sizingOptions = []
        return host.sizeThatFits(in: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)).height
    }

    @Test(arguments: [false, true])
    func aLongChipShowsEveryLine(fullWidth: Bool) {
        func chip(_ label: String) -> some View {
            QuestionChip(label: label, chosen: false, isOther: false, enabled: true, fullWidth: fullWidth) {}
        }
        // 172pt for the label: about 11 characters a line, so at least four lines of 20. Text heights round to
        // thirds of a point (95.33 on the device scale).
        #expect(height(chip("好"), width: 200) <= 37)
        #expect(height(chip(Self.long), width: 200) >= 95)
    }

    @Test func aLongConfirmShowsEveryLine() {
        func view(_ label: String) -> some View {
            let message = uiCard(questions: [uiQuestion("a", options: [label])], placement: "inline")
            let directory = DirectoryStore(api: nil, serverId: "long-options")
            let context = ChatContext(currentUserId: me, channelNames: [], directory: directory, attachments: AttachmentStore(api: nil))
            return QuestionCardView(message: message, card: card(message), context: context)
        }
        // 132pt for the label: at least four lines, one of which the 44pt button already has.
        #expect(height(view(Self.long), width: 200) - height(view("好"), width: 200) >= 40)
    }

    @Test func theOutlineIsACapsuleUpToTwoLines() {
        let shape = QuestionButtonShape(radius: QuestionButtonShape.maxRadius)
        let two = CGRect(x: 0, y: 0, width: 200, height: 56)
        #expect(shape.path(in: two) == Capsule().path(in: two))
        // Taller: the corners stay at 28, so a point a capsule would cut is inside.
        let five = CGRect(x: 0, y: 0, width: 200, height: 116)
        #expect(!Capsule().path(in: five).contains(CGPoint(x: 14, y: 14)))
        #expect(shape.path(in: five).contains(CGPoint(x: 14, y: 14)))
    }
}
