#if DEBUG
import Foundation

/// `RAFT_QCARD_FIXTURES=1` (DEBUG only): sample question cards at the end of #all, one per state
/// of qcard-spec §13's shots, kept on this device. Answering one never reaches the server: the
/// stub waits, then marks it answered here (or, for the `-fails-…` cards, refuses as the server
/// would), through the same center, stores and stale guard as a real card.
@MainActor
enum QuestionCardFixtures {
    static let prefix = "qcard-fx-"

    static var enabled: Bool {
        ProcessInfo.processInfo.environment["RAFT_QCARD_FIXTURES"] == "1" || PreviewGallery.screen == Batch1PreviewGallery.question
            || Batch2AskPreviewGallery.handles(PreviewGallery.screen)
    }

    static func isFixture(_ messageId: String) -> Bool { messageId.hasPrefix(prefix) }

    /// The stub for fixture cards; real cards keep the workspace's path (Read only refuses it).
    static func install(on center: QuestionCardCenter, workspace: Workspace) {
        guard enabled else { return }
        center.execute = { [weak workspace] message, values in
            guard let workspace else { throw StoreError.notReady }
            guard isFixture(message.id) else { return try await workspace.answerQuestionReporting(message, values: values) }
            return try await answer(message, values: values, workspace: workspace)
        }
    }

    // MARK: Answering

    static func answer(_ message: Message, values: [String: QuestionAnswerValue], workspace: Workspace) async throws -> QuestionCard? {
        try await Task.sleep(for: .milliseconds(900))
        if message.id.hasSuffix("-fails-expired") {
            throw QuestionRefusal(error: .expired, message: "This question expired before your answer arrived.")
        }
        if message.id.hasSuffix("-fails-network") {
            throw APIError.transport("The Internet connection appears to be offline.")
        }
        guard let card = message.questionCard, var object = message.actionMetadata?.objectValue else { return nil }
        let now = iso(0)
        object["state"] = "executed"
        object["executedAt"] = .string(now)
        object["executedByUserId"] = .string(workspace.currentUserId)
        object.removeValue(forKey: "expiresAt")
        object["result"] = result(card, values: values, by: workspace.currentUserId, at: now)
        let metadata = JSONValue.object(object)
        workspace.applyActionMetadata(messageId: message.id, metadata: metadata)
        return QuestionCard(metadata: metadata)
    }

    private static func result(_ card: QuestionCard, values: [String: QuestionAnswerValue], by userId: String, at time: String) -> JSONValue {
        var answers: [String: JSONValue] = [:]
        for question in card.questions {
            switch values[question.id] {
            case .choice(let selected, let other)?:
                var answer: [String: JSONValue] = ["kind": "choice", "selected": .array(selected.map(JSONValue.string))]
                if let other { answer["other"] = .string(other) }
                answers[question.id] = .object(answer)
            case .text(let text)?:
                answers[question.id] = ["kind": "text", "text": .string(text)]
            case nil:
                answers[question.id] = ["kind": "skipped"]
            }
        }
        return ["kind": "question-answers", "answeredBy": ["userId": .string(userId)], "answeredAt": .string(time), "answers": .object(answers)]
    }

    // MARK: Cards

    private struct Agent {
        var id: String
        var name: String
    }

    /// The cards, oldest first, from `agent` (a real agent of the team when there is one, so the
    /// avatar is real). `maya`: a made-up teammate (no such member: shown as `@maya`).
    static func messages(channelId: String, serverId: String, currentUserId: String, directory: DirectoryStore) -> [Message] {
        let real = directory.agents.values.sorted { $0.visibleName < $1.visibleName }
        let picked = real.first { $0.visibleName == "Luke" } ?? real.first
        let agent = Agent(id: picked?.id ?? "qcard-fx-agent", name: picked?.visibleName ?? "Luke")
        let me: JSONValue = ["kind": "user", "userId": .string(currentUserId), "handle": "you"]
        let maya: JSONValue = ["kind": "user", "userId": "qcard-fx-maya", "handle": "maya"]
        let anyone: JSONValue = ["kind": "anyone"]
        let inline: JSONValue = "inline"
        let sheet: JSONValue = "sheet"

        let reportStyle = question("report_style", "single", "How should I report progress?",
                                   description: "Your pick sets how often I post in this channel.",
                                   options: [("each_step", "Every step"), ("results_only", "Results and blockers only")])
        let reviewers = question("reviewers", "multiple", "Who should review the release notes?",
                                 options: [("maya", "Maya"), ("leo", "Leo"), ("ruby", "Ruby"), ("atlas", "Atlas")], maxItems: 2)
        let platforms = question("platforms", "multiple", "Which platforms ship first?",
                                 options: [("ios", "iOS"), ("android", "Android"), ("web", "Web")])
        let day = question("day", "single", "Which day works for the release?",
                           options: [("thu", "Thursday"), ("fri", "Friday")])
        let notes = question("notes", "text", "Anything I should tell the testers?", required: false, multiline: true, maxLength: 500)
        let ship = question("ship", "single", "Build 9 passed every check. Ship it to TestFlight?", options: [("yes", "Yes, ship it")])
        let style = question("style", "single", "你希望我怎么汇报进度？", description: "选完这张卡片就完成测试了；你的选择我也会照做。",
                             options: [("each_step", "每一步都报"), ("results_only", "只报结果和卡点")])

        let longOptions = question("runs", "single", "Where should the test runs go?", options: [
            ("staging", "Use the staging environment for all runs"),
            ("cjk", "这是一个很长的选项标题用来确认在手机宽度下会完整换行显示而不是被截断成一行省略号"),
        ])
        let longConfirm = question("go", "single", "Ready?", options: [("go", "这是一个很长的确认按钮标题用来确认在手机宽度下会完整换行显示而不是被截断")])

        var cards: [[String: Any]] = []
        func add(_ id: String, minutes: Double, state: String = "prepared", to: JSONValue, toText: String, reason: String? = nil,
                 questions: [JSONValue], pages: [[String]]? = nil, placement: JSONValue? = nil, expiresInMinutes: Int = 10_080,
                 extra: [String: JSONValue] = [:]) {
            var action: [String: JSONValue] = [
                "type": "question:ask",
                "to": .string(toText),
                "expiresInMinutes": .number(Double(expiresInMinutes)),
                "questions": .array(questions),
                "addressee": to,
                "expiresAt": .string(iso(minutes - Double(expiresInMinutes))),
            ]
            if let reason { action["reason"] = .string(reason) }
            if let pages { action["pages"] = .array(pages.map { .array($0.map(JSONValue.string)) }) }
            var metadata: [String: JSONValue] = [
                "kind": "action-card",
                "state": .string(state),
                "sourceServerId": .string(serverId),
                "requesterAgentId": .string(agent.id),
                "action": .object(action),
                "answererCanClose": true,
            ]
            if state == "prepared" { metadata["expiresAt"] = action["expiresAt"] }
            if let placement { metadata["presentation"] = ["card": ["forms": ["answers": ["placement": placement]]]] }
            for (key, value) in extra { metadata[key] = value }
            let text = (questions.first?["text"]?.stringValue).map { "\(toText), \(agent.name) asked you a question: \($0)" } ?? ""
            cards.append([
                "id": prefix + id, "channelId": channelId, "senderType": "agent", "senderId": agent.id,
                "senderName": agent.name, "messageType": "chat", "createdAt": iso(minutes),
                "content": text + "\nAnswer on the web: https://app.raft.build",
                "mentions": [], "reactions": [], "attachments": [],
                "actionMetadata": object(JSONValue.object(metadata)),
            ])
        }
        func answered(_ by: String, name: String?, minutes: Double, _ answers: [String: JSONValue]) -> [String: JSONValue] {
            var extra: [String: JSONValue] = [
                "executedAt": .string(iso(minutes)),
                "executedByUserId": .string(by),
                "result": ["kind": "question-answers", "answeredBy": ["userId": .string(by)], "answeredAt": .string(iso(minutes)), "answers": .object(answers)],
            ]
            if let name { extra["executedByUserName"] = .string(name) }
            return extra
        }

        // Ended and others' cards first, the ones to answer at the end (in view on open).
        add("q6-expired", minutes: 1_500, state: "expired", to: maya, toText: "@maya", questions: [day], expiresInMinutes: 1_440)
        add("q6-frozen", minutes: 300, state: "frozen", to: me, toText: "@you", questions: [platforms])
        add("q6-closed", minutes: 280, state: "closed", to: me, toText: "@you", questions: [reportStyle])
        add("q6c-withdrawn", minutes: 260, state: "withdrawn", to: me, toText: "@you", questions: [day, platforms], extra: ["withdrawnAt": .string(iso(250))])
        add("q4-answered", minutes: 240, state: "executed", to: me, toText: "@you", questions: [reportStyle], placement: inline,
            extra: answered(currentUserId, name: nil, minutes: 235, ["report_style": ["kind": "choice", "selected": ["results_only"]]]))
        add("q5-answered-other", minutes: 220, state: "executed", to: maya, toText: "@maya", questions: [reviewers], placement: inline,
            extra: answered("qcard-fx-maya", name: "Maya Chen", minutes: 200, ["reviewers": ["kind": "choice", "selected": ["leo"], "other": "Whoever is on call this week"]]))
        add("q7b-answered-multi", minutes: 180, state: "executed", to: me, toText: "@you", questions: [day, platforms, notes], placement: sheet,
            extra: answered(currentUserId, name: nil, minutes: 175, [
                "day": ["kind": "choice", "selected": ["fri"]],
                "platforms": ["kind": "choice", "selected": ["ios", "web"]],
                "notes": ["kind": "skipped"],
            ]))
        add("q6b-not-mine", minutes: 120, to: maya, toText: "@maya", reason: "Maya owns the release calendar.", questions: [day], placement: inline)
        add("anyone", minutes: 90, to: anyone, toText: "anyone", questions: [style], placement: inline)
        add("q8-confirm", minutes: 60, to: me, toText: "@you", questions: [ship], placement: inline)
        add("q9-sheet", minutes: 50, to: me, toText: "@you", reason: "I’m planning the release and need a few decisions.",
            questions: [day, platforms, reviewers, notes], pages: [["day", "platforms"], ["reviewers"], ["notes"]], placement: sheet)
        add("q7-multi", minutes: 40, to: me, toText: "@you", questions: [day, platforms], placement: inline)
        add("q2-multi-other", minutes: 30, to: me, toText: "@you", reason: "Two reviewers at most, so it ships this week.", questions: [reviewers], placement: inline)
        add("q1-fails-network", minutes: 20, to: me, toText: "@you", questions: [day], placement: inline)
        add("q1-fails-expired", minutes: 15, to: me, toText: "@you", questions: [day], placement: inline)
        // Open past its deadline: "Expired", still answerable.
        add("q1-past-deadline", minutes: 1_500, to: me, toText: "@you", questions: [day], placement: inline, expiresInMinutes: 1_440)
        // The longest labels the server takes (40 characters), drawn in full.
        add("q1-long-options", minutes: 12, to: me, toText: "@you", questions: [longOptions], placement: inline)
        add("q8-long-confirm", minutes: 11, to: me, toText: "@you", questions: [longConfirm], placement: inline)
        add("q1-open", minutes: 10, to: me, toText: "@you",
            reason: "You asked me to post updates here. I want to match how much detail you like.",
            questions: [reportStyle], placement: inline)
        return cards.map(decode)
    }

    private static func question(_ id: String, _ kind: String, _ text: String, description: String? = nil, required: Bool = true,
                                 options: [(String, String)] = [], maxItems: Int? = nil, multiline: Bool? = nil, maxLength: Int? = nil) -> JSONValue {
        var value: [String: JSONValue] = ["id": .string(id), "kind": .string(kind), "text": .string(text), "required": .bool(required)]
        if let description { value["description"] = .string(description) }
        if !options.isEmpty { value["options"] = .array(options.map { option -> JSONValue in ["value": .string(option.0), "label": .string(option.1)] }) }
        if let maxItems { value["maxItems"] = .number(Double(maxItems)) }
        if let multiline { value["multiline"] = .bool(multiline) }
        if let maxLength { value["maxLength"] = .number(Double(maxLength)) }
        return .object(value)
    }

    private static func object(_ value: JSONValue) -> Any {
        (try? JSONSerialization.jsonObject(with: RaftJSON.encoder.encode(value))) ?? [:]
    }

    private static func iso(_ minutesAgo: Double) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date().addingTimeInterval(-minutesAgo * 60))
    }

    private static func decode(_ object: [String: Any]) -> Message {
        do {
            return try RaftJSON.decode(Message.self, from: JSONSerialization.data(withJSONObject: object))
        } catch {
            fatalError("Question card fixture does not decode: \(error)")
        }
    }
}
#endif
