import Foundation

// Question cards (qcard-spec): what a card shows, how it is answered and what an answer sends.
// Pure: no views, no stores, so every rule here is unit-tested (`QuestionCardUITests`).

/// Who is looking at the card, and from where (spec §2.2). The card's own rules (state, deadline,
/// addressee, sender) are `QuestionCard.canAnswer`'s; these are the conversation's.
struct QuestionCardAccess: Equatable, Sendable {
    var currentUserId: String
    /// A server Guest: never answers, not even "anyone" cards.
    var isGuest = false
    /// The channel is archived.
    var isArchived = false
    /// An unjoined public channel being previewed: its name ("Join #name to run this.").
    var joinChannelName: String?
    /// The current server; a card whose `sourceServerId` differs is a joint channel's copy.
    var serverId: String?
}

/// Why a person who sees an open card cannot answer it (§2.2, §7.3).
enum QuestionCardBlock: Equatable, Sendable {
    case guest
    case archived
    case notMember(channel: String)
    /// Asks someone else (or this person was refused as not the addressee).
    case notAddressee
    /// Another server's copy of a joint channel.
    case jointCopy
    /// The person sent it (never happens: only agents send cards).
    case ownCard
}

/// How an ended card reads (§7.1, §15.1).
enum QuestionCardEnding: Equatable, Sendable {
    case expired
    case frozen
    case closed
}

/// What the card shows (§2.1), in the order the spec decides it.
enum QuestionCardDisplay: Equatable, Sendable {
    case answered
    case withdrawn
    case ended(QuestionCardEnding)
    /// Prepared: answerable (`block` nil) or read-only. Past its deadline too: the card is then
    /// labelled "Expired" (`QuestionCard.isPastDeadline`) and stays answerable.
    case open(block: QuestionCardBlock?)
    /// Not drawn as a card: the message's text shows instead (§10).
    case unsupported

    var canAnswer: Bool { self == .open(block: nil) }
}

/// How an answerable card is answered (§3, §4.1).
enum QuestionCardLayout: Equatable, Sendable {
    /// One single-choice question: option chips, a tap answers.
    case chips
    /// One question with one option: one button.
    case confirm
    /// Choice questions as rows, with an Answer button.
    case list
    /// The questions listed on the card; answered in a sheet.
    case sheet
}

/// What a refused answer does to the card and the draft (§8.3); the draft is always kept.
struct QuestionFailure: Equatable, Sendable {
    var toast: String
    /// Shown at once (`expired`, `withdrawn`); the `message:updated` that follows confirms it.
    var localState: String?
    /// 403: read-only here from now on.
    var refused = false
    /// The card changed: read it again.
    var refetch = false
    /// `FORM_INVALID`: the question the server named (a sheet answer opens its page again).
    var reopenField: String?
}

/// One question's answer problem, for the Answer button and its VoiceOver hint (§4.6).
enum QuestionIssue: Equatable, Sendable {
    case chooseFirst
    case writeFirst
}

/// What the person has picked or written so far, by question id (kept in memory, §D9).
struct QuestionDraft: Equatable, Sendable {
    /// Chosen option values, in the order chosen.
    var selected: [String: [String]] = [:]
    /// Questions with Other… chosen.
    var otherOn: Set<String> = []
    var otherText: [String: String] = [:]
    /// Text answers.
    var text: [String: String] = [:]

    var isEmpty: Bool {
        selected.values.allSatisfy(\.isEmpty) && otherOn.isEmpty
            && otherText.values.allSatisfy { $0.isEmpty } && text.values.allSatisfy { $0.isEmpty }
    }

    func choices(_ id: String) -> [String] { selected[id] ?? [] }
    func isChosen(_ id: String, _ value: String) -> Bool { choices(id).contains(value) }

    /// A single-choice question: only `value` chosen (Other… off).
    mutating func choose(_ id: String, _ value: String) {
        selected[id] = [value]
        otherOn.remove(id)
    }

    /// A multiple-choice question: `value` in or out (at most `max` items, Other… counting one).
    mutating func toggle(_ id: String, _ value: String, max: Int) {
        var values = choices(id)
        if let index = values.firstIndex(of: value) {
            values.remove(at: index)
        } else {
            guard values.count + (otherOn.contains(id) ? 1 : 0) < max else { return }
            values.append(value)
        }
        selected[id] = values
    }

    /// Other… on or off. A single-choice question drops its option when Other… comes on.
    mutating func toggleOther(_ id: String, single: Bool, max: Int) {
        if otherOn.contains(id) {
            otherOn.remove(id)
        } else {
            if single {
                selected[id] = []
            } else if choices(id).count >= max {
                return
            }
            otherOn.insert(id)
        }
    }

    func trimmedOther(_ id: String) -> String {
        (otherText[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func trimmedText(_ id: String) -> String {
        (text[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum QuestionCardRules {
    /// A chip shows chosen this long before the Undo line takes over (web: 150 ms).
    static let chipSettle: Duration = .milliseconds(150)
    /// The execute request gives up after this (§8.2, unverified: the web has none of its own).
    static let sendTimeout: Duration = .seconds(15)
    /// Answers are truncated to this many characters on the answered card (§6).
    static let answerLimit = 50

    /// How long "Submitted · Undo" waits before the answer is sent (§8.1): 4 s (batch 2
    /// design; the web's `QUESTION_SUBMIT_UNDO_MS` is 1.5 s); 5 s while VoiceOver runs, to reach Undo.
    static func undoWindow(voiceOverRunning: Bool) -> Duration {
        voiceOverRunning ? .seconds(5) : .seconds(4)
    }

    // MARK: State

    /// What the card shows to this person now (§2.1, §2.2). `refused`: the server said this
    /// person is not the addressee (403), so the card stays read-only here.
    static func display(_ card: QuestionCard, senderId: String?, access: QuestionCardAccess, refused: Bool = false) -> QuestionCardDisplay {
        switch card.state {
        case .executed: return .answered
        case .withdrawn: return .withdrawn
        case .expired: return .ended(.expired)
        case .frozen: return .ended(.frozen)
        case .closed: return .ended(.closed)
        case .reconfirmRequired, .unknown: return .unsupported
        case .prepared:
            return .open(block: block(card, senderId: senderId, access: access, refused: refused))
        }
    }

    /// Why this person cannot answer an open card; nil when they can.
    static func block(_ card: QuestionCard, senderId: String?, access: QuestionCardAccess, refused: Bool) -> QuestionCardBlock? {
        if let senderId, senderId == access.currentUserId { return .ownCard }
        if case .user(let userId, _) = card.addressee, userId != access.currentUserId { return .notAddressee }
        if case .unknown = card.addressee { return .notAddressee }
        if refused { return .notAddressee }
        if let source = card.raw["sourceServerId"]?.stringValue, let serverId = access.serverId, !source.isEmpty, source != serverId {
            return .jointCopy
        }
        if access.isGuest { return .guest }
        if access.isArchived { return .archived }
        if let name = access.joinChannelName { return .notMember(channel: name) }
        return nil
    }

    // MARK: Placement

    /// Answered on the card or in a sheet (§3): the server's `placement` when it sent one
    /// (`inline` = on the card), else the web's rule (`fitsInline`). A card with a text question
    /// always opens the sheet: the card has no text field for it.
    static func answersInline(_ card: QuestionCard) -> Bool {
        guard card.questions.allSatisfy({ $0.kind.isChoice }) else { return false }
        if let placement = card.serverPlacement { return placement == "inline" }
        return card.fitsInline
    }

    static func layout(_ card: QuestionCard) -> QuestionCardLayout {
        guard answersInline(card) else { return .sheet }
        if card.isConfirmButton { return .confirm }
        if card.questions.count == 1, card.questions[0].kind == .single { return .chips }
        return .list
    }

    /// The sheet's pages (§5.2): `pages`, else one question a page.
    static func pages(_ card: QuestionCard) -> [[CardQuestion]] {
        card.sheetPages.map { ids in ids.compactMap { card.question(id: $0) } }
    }

    /// Whether the sheet shows "Question n of total" over a page: only with more than one page,
    /// each of one question (design, build 9 qcard review: a page of several questions made the
    /// count read wrong; Back/Next stay).
    static func showsPageCounter(_ pages: [[CardQuestion]]) -> Bool {
        pages.count > 1 && pages.allSatisfy { $0.count == 1 }
    }

    // MARK: Answers

    /// How many items a multiple-choice answer may take (Other… counts one): `minItems…maxItems`,
    /// else 1…options+1.
    static func itemRange(_ question: CardQuestion) -> ClosedRange<Int> {
        let upper = max(1, question.maxItems ?? (question.options.count + (question.offersOther ? 1 : 0)))
        let lower = min(max(question.minItems ?? 1, 1), upper)
        return lower...upper
    }

    /// What keeps `question` from being answered as drafted; nil when it is fine (§4.6).
    static func issue(_ question: CardQuestion, _ draft: QuestionDraft) -> QuestionIssue? {
        switch question.kind {
        case .text:
            return question.required && draft.trimmedText(question.id).isEmpty ? .writeFirst : nil
        case .single, .multiple:
            let other = draft.otherOn.contains(question.id)
            if other, draft.trimmedOther(question.id).isEmpty { return .writeFirst }
            let count = draft.choices(question.id).count + (other ? 1 : 0)
            if count == 0 { return question.required ? .chooseFirst : nil }
            if question.kind == .multiple, !itemRange(question).contains(count) { return .chooseFirst }
            return nil
        case .unknown:
            return nil
        }
    }

    /// The first problem among `questions`; nil when they can be sent.
    static func firstIssue(_ questions: [CardQuestion], _ draft: QuestionDraft) -> QuestionIssue? {
        questions.lazy.compactMap { issue($0, draft) }.first
    }

    /// The form values (§9): chosen values (and Other…'s trimmed text) per choice question, the
    /// trimmed text per text question; a question left empty is left out (skipped).
    static func values(_ card: QuestionCard, _ draft: QuestionDraft) -> [String: QuestionAnswerValue] {
        var values: [String: QuestionAnswerValue] = [:]
        for question in card.questions {
            switch question.kind {
            case .single, .multiple:
                let known = Set(question.options.map(\.value))
                var chosen = draft.choices(question.id).filter(known.contains)
                if question.kind == .single { chosen = Array(chosen.prefix(1)) }
                let other = draft.otherOn.contains(question.id) && question.offersOther ? draft.trimmedOther(question.id) : ""
                if question.kind == .single, !other.isEmpty { chosen = [] }
                guard !chosen.isEmpty || !other.isEmpty else { continue }
                values[question.id] = .choice(selected: chosen, other: other.isEmpty ? nil : String(other.prefix(question.otherMaxLength)))
            case .text:
                let text = draft.trimmedText(question.id)
                guard !text.isEmpty else { continue }
                values[question.id] = .text(String(text.prefix(question.textMaxLength)))
            case .unknown:
                continue
            }
        }
        return values
    }

    /// A one-option card's answer: that option.
    static func confirmValues(_ card: QuestionCard) -> [String: QuestionAnswerValue] {
        guard let question = card.questions.first, let option = question.options.first else { return [:] }
        return [question.id: .choice(selected: [option.value])]
    }

    /// The sheet page holding `questionId`.
    static func page(of questionId: String, in card: QuestionCard) -> Int? {
        card.sheetPages.firstIndex { $0.contains(questionId) }
    }

    // MARK: Refusals

    /// What a refused answer does (§8.3). The toast is the server's own sentence when it sent one.
    static func failure(_ refusal: QuestionRefusal) -> QuestionFailure {
        let failed = L10n.t("qcard_send_failed", "Couldn’t send your answer. Try again.")
        let changed = L10n.t("actionCard.question.notSent", "Not sent: the card changed. Answer again.")
        let said = refusal.message
        switch refusal.error {
        case .alreadyExecuted(let metadata):
            return QuestionFailure(toast: said ?? changed, refetch: metadata == nil)
        case .expired:
            return QuestionFailure(toast: said ?? changed, localState: "expired")
        case .withdrawn:
            return QuestionFailure(toast: said ?? changed, localState: "withdrawn")
        case .notAddressee:
            return QuestionFailure(toast: said ?? failed, refused: true)
        case .formInvalid(let issues):
            let field = issues.first?.field.map(questionId(fromField:))
            return QuestionFailure(toast: said ?? failed, reopenField: field ?? "")
        case .formRequired, .rateLimited, .notFound:
            return QuestionFailure(toast: said ?? failed)
        case .cancelled:
            return QuestionFailure(toast: failed)
        case .other(let error):
            guard let status = error.status else { return QuestionFailure(toast: failed) }
            if status == 409 { return QuestionFailure(toast: said ?? changed, refetch: true) }
            if (400..<500).contains(status) { return QuestionFailure(toast: said ?? failed) }
            return QuestionFailure(toast: failed)
        }
    }

    /// `values.report_style` / `form.values.report_style` / `report_style` → `report_style`.
    static func questionId(fromField field: String) -> String {
        let parts = field.split(whereSeparator: { $0 == "." || $0 == "/" })
        return parts.last.map(String.init) ?? field
    }

    // MARK: Text

    /// "7 days left" / "5 hours left" / "12 min left" (§4.2): rounded down, at least 1.
    static func remaining(until deadline: Date, now: Date = Date()) -> String {
        let seconds = max(0, deadline.timeIntervalSince(now))
        if seconds >= 86_400 {
            return L10n.f("qcard_left_days", "%lld days left", Int64(seconds / 86_400))
        }
        if seconds >= 3_600 {
            return L10n.f("qcard_left_hours", "%lld hours left", Int64(seconds / 3_600))
        }
        return L10n.f("qcard_left_min", "%lld min left", Int64(max(1, seconds / 60)))
    }

    /// The line under "Expired" on a card still open past its deadline: who did not answer, and,
    /// for a person who can, that they still can.
    static func pastDeadlineLine(_ expiredLine: String, canAnswer: Bool) -> String {
        guard canAnswer else { return expiredLine }
        let still = L10n.t("actionCard.question.expired.canAnswer", "You can still answer.")
        return expiredLine + (still.first?.isASCII == true ? " " : "") + still
    }

    private static let waitedFormatterLock = NSLock()
    nonisolated(unsafe) private static var waitedFormatters: [String: DateComponentsFormatter] = [:]

    /// How long the card waited (§7.1): whole days, else whole hours, else minutes, as the
    /// locale writes them ("7 days", "7 天": a space the system leaves out). Cards without it waited the default 7 days.
    static func waited(minutes: Int?, locale: Locale = .current) -> String {
        let minutes = (minutes ?? 0) > 0 ? minutes! : 10_080
        let unitKey: String
        let allowedUnits: NSCalendar.Unit
        var parts = DateComponents()
        if minutes % 1_440 == 0 {
            unitKey = "d"
            allowedUnits = [.day]
            parts.day = minutes / 1_440
        } else if minutes % 60 == 0 {
            unitKey = "h"
            allowedUnits = [.hour]
            parts.hour = minutes / 60
        } else {
            unitKey = "m"
            allowedUnits = [.minute]
            parts.minute = minutes
        }
        let key = "\(locale.identifier)|\(unitKey)"
        let formatter: DateComponentsFormatter = waitedFormatterLock.withLock {
            if let existing = waitedFormatters[key] { return existing }
            var calendar = Calendar.current
            calendar.locale = locale
            let created = DateComponentsFormatter()
            created.calendar = calendar
            created.unitsStyle = .full
            created.maximumUnitCount = 1
            created.allowedUnits = allowedUnits
            waitedFormatters[key] = created
            return created
        }
        let text = formatter.string(from: parts) ?? "\(minutes)"
        return text.replacing(/([0-9])(\p{Han})/) { "\($0.output.1) \($0.output.2)" }
    }

    /// One answer as the answered card shows it (§6): option labels joined by ", " (the value
    /// when a label is gone), with the own answer; nil for a skipped one ("No answer").
    static func answerText(_ answer: QuestionAnswer?, question: CardQuestion?, limit: Int? = answerLimit) -> String? {
        let text: String
        switch answer {
        case .choice(let selected, let other)?:
            let labels = selected.map { value in question?.options.first { $0.value == value }?.label ?? value }
            let joined = labels.joined(separator: ", ")
            let own = (other ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if own.isEmpty {
                text = joined
            } else if joined.isEmpty {
                text = L10n.f("actionCard.question.ownAnswer", "Own answer: %1$@", own)
            } else {
                text = L10n.f("actionCard.question.choicesAndOwnAnswer", "%1$@, own answer: %2$@", joined, own)
            }
        case .text(let value)?:
            text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        case .skipped?, .unknown?, nil:
            return nil
        }
        guard !text.isEmpty else { return nil }
        return limit.map { truncated(text, to: $0) } ?? text
    }

    /// At most `limit` characters, "…" after a cut.
    static func truncated(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "…"
    }

    private static let answeredFormatterLock = NSLock()
    nonisolated(unsafe) private static var answeredFormatters: [String: DateFormatter] = [:]

    /// When a card was answered (§6): today `HH:mm`, yesterday "Yesterday HH:mm", else `MMM d`.
    static func answeredTime(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return RaftFormat.clock(date) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return L10n.t("activity_list_day_yesterday", "Yesterday") + " " + RaftFormat.clock(date)
        }
        let key = "\(calendar.identifier)|\(calendar.locale?.identifier ?? "")|\(calendar.timeZone.identifier)"
        let formatter: DateFormatter = answeredFormatterLock.withLock {
            if let existing = answeredFormatters[key] { return existing }
            let created = DateFormatter()
            created.calendar = calendar
            created.setLocalizedDateFormatFromTemplate("MMMd")
            answeredFormatters[key] = created
            return created
        }
        return formatter.string(from: date)
    }

    /// The answers in full, for Copy answers: "question\nanswer" pairs.
    static func copyText(_ card: QuestionCard) -> String {
        card.questions.map { question in
            let answer = answerText(card.result?.answers[question.id], question: question, limit: nil)
                ?? L10n.t("actionCard.question.skipped", "No answer")
            return "\(question.text)\n\(answer)"
        }.joined(separator: "\n\n")
    }

    /// The card's metadata with another state (a refusal says the card ended before the
    /// `message:updated` that confirms it arrives).
    static func metadata(_ metadata: JSONValue, state: String) -> JSONValue {
        guard var object = metadata.objectValue else { return metadata }
        object["state"] = .string(state)
        return .object(object)
    }
}
