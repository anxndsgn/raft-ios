import SwiftUI

// The question card in a message's body (qcard-spec §4–§7, §12): the carrier message's text is
// replaced by the card (D1). What it shows is `QuestionCardRules.display`; answering goes through
// the page's `QuestionCardCenter` (Undo, sending, results).

extension RaftFont {
    /// Card header: SG SemiBold 14/18.
    static let qcardHeader = RaftFont(name: semibold, size: 14, lineHeight: 18, relativeTo: .subheadline)
    /// A question on the card: SG Bold 16/22.
    static let qcardQuestion = RaftFont(name: bold, size: 16, lineHeight: 22, relativeTo: .body)
    /// An option, an answer: 15/20.
    static let qcardOption = RaftFont(name: medium, size: 15, lineHeight: 20, relativeTo: .subheadline)
    static let qcardAnswer = RaftFont(name: semibold, size: 15, lineHeight: 20, relativeTo: .subheadline)
    /// The Answer button on the card: SG Bold 16.
    static let qcardButton = RaftFont(name: bold, size: 16, relativeTo: .body)
    /// A question in the sheet: SG Bold 20/26.
    static let qcardSheetQuestion = RaftFont(name: bold, size: 20, lineHeight: 26, relativeTo: .title3)
}

extension Color {
    /// Chip and mark rings: ink; light text at 60% in dark mode.
    static let qcardRing = Color(light: .raftInk, dark: Color(hex: 0xE5E5E2, alpha: 0.6))
}

struct QuestionCardView: View {
    let message: Message
    let card: QuestionCard
    let context: ChatContext

    @Environment(QuestionCardCenter.self) private var center: QuestionCardCenter?
    @Environment(Workspace.self) private var workspace: Workspace?
    @Environment(\.questionCardChannelId) private var scopeChannelId

    /// Drawn as a card: a state the card knows (others show the message's text, §10).
    nonisolated static func draws(_ card: QuestionCard) -> Bool {
        switch card.state {
        case .reconfirmRequired, .unknown: false
        default: true
        }
    }

    var body: some View {
        // Only tick the 60s clock when the card is open with an active deadline.
        if card.state == .prepared, card.expiresAt != nil {
            TimelineView(.periodic(from: .now, by: 60)) { timeline in
                cardContent(now: timeline.date)
            }
        } else {
            cardContent(now: Date())
        }
    }

    private func cardContent(now: Date) -> some View {
        QuestionCardContent(
            message: message,
            card: card,
            context: context,
            session: center?.session(message.id) ?? QuestionCardSession(messageId: message.id),
            center: center,
            access: access,
            now: now
        )
    }

    private var access: QuestionCardAccess {
        var access = QuestionCardAccess(currentUserId: context.currentUserId)
        guard let workspace else { return access }
        access.serverId = workspace.serverId
        access.isGuest = (workspace.taskStore.serverRole ?? "").lowercased() == "guest"
        if let channelId = scopeChannelId ?? message.channelId, let channel = workspace.channelList.channel(id: channelId) {
            access.isArchived = channel.isArchived
            if workspace.channelList.isPreview(channelId) { access.joinChannelName = channel.name }
        }
        return access
    }
}

private struct QuestionCardContent: View {
    let message: Message
    let card: QuestionCard
    let context: ChatContext
    let session: QuestionCardSession
    let center: QuestionCardCenter?
    let access: QuestionCardAccess
    let now: Date

    @AccessibilityFocusState private var undoFocused: Bool

    private var display: QuestionCardDisplay {
        QuestionCardRules.display(card, senderId: message.senderId, access: access, refused: session.refused)
    }

    private var agent: String { QuestionCardNames.agent(message: message, card: card, directory: context.directory) }
    private var count: Int { card.questions.count }
    private var forMe: Bool {
        if case .user(let userId, _) = card.addressee { return userId == context.currentUserId }
        return false
    }

    /// Asks this person and nothing is under way: yellow with an ink ring (§4.2). A tapped chip
    /// turns the card gray with "Submitted · Undo" at once, its settle included (designer,
    /// build 9: in dark mode the settle's frame read as the card not taking the tap).
    private var highlighted: Bool {
        display.canAnswer && session.phase == .editing
    }

    /// Ended cards read as one element (§12.1).
    private var reads: Bool {
        if case .open = display { return false }
        return true
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            switch display {
            case .answered:
                QuestionAnsweredBody(card: card, context: context, now: now)
            case .withdrawn:
                endedBody(icon: "arrow.uturn.backward", status: L10n.t("actionCard.question.status.withdrawn", "Withdrawn"), line: withdrawnLine)
            case .ended(let ending):
                endedBody(icon: "clock", status: Self.status(ending), line: ending == .expired ? expiredLine : nil)
            case .open(let block):
                QuestionOpenBody(
                    message: message,
                    card: card,
                    session: session,
                    center: center,
                    block: block,
                    forMe: forMe,
                    agent: agent,
                    addressee: QuestionCardNames.addressee(card, directory: context.directory),
                    expiredLine: card.isPastDeadline(now: now) ? expiredLine : nil,
                    now: now,
                    undoFocused: $undoFocused
                )
            case .unsupported:
                EmptyView()
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(highlighted ? Color.raftHighlight : Color.raftTaskBlock, in: shape)
        .overlay {
            if highlighted { shape.strokeBorder(Color.raftTextPrimary, lineWidth: RaftLine.ink) }
        }
        // Back to answering (Undo) eased in; a tap's "Submitted · Undo" and gray at once (designer,
        // build 9 dark: faded over 0.2s, the first frames still read yellow and waiting).
        .animation(highlighted ? .easeOut(duration: 0.2) : nil, value: highlighted)
        // A new state (answered, ended) is drawn at once, at its own size: the list resizes the
        // row on that frame and slides the rows around it (`LVKChatContainer.slideRows`). Faded
        // over, the old card stood at its old height over the rows below (build 9 qcard review A).
        .transaction(value: card.state) { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .accessibilityElement(children: reads ? .ignore : .contain)
        .accessibilityLabel(Text(verbatim: reads ? spokenEnded : cardLabel))
        .accessibilityIdentifier("question-card-\(message.id)")
        .onChange(of: card.state) { _, state in center?.cardChanged(message.id, state: state) }
        .onChange(of: session.undoShown) { undoFocused = true }
    }

    // MARK: Ended (§7.1, §7.2)

    static func status(_ ending: QuestionCardEnding) -> String {
        switch ending {
        case .expired: L10n.t("actionCard.person.status.expired", "Expired")
        case .frozen: L10n.t("actionCard.frozen", "Frozen")
        case .closed: L10n.t("tasks_status_closed", "Closed")
        }
    }

    private var expiredLine: String {
        let duration = QuestionCardRules.waited(minutes: card.expiresInMinutes)
        if let person = QuestionCardNames.addressee(card, directory: context.directory), card.addressee != .anyone {
            return L10n.f("actionCard.question.expiredLine", "%1$@ didn’t answer within %2$@. %3$@ was told.", person, duration, agent)
        }
        return L10n.f("actionCard.question.expiredLineAnyone", "Nobody answered within %1$@. %2$@ was told.", duration, agent)
    }

    private var withdrawnLine: String {
        count == 1
            ? L10n.f("actionCard.question.withdrawnLine.one", "%1$@ withdrew this question.", agent)
            : L10n.f("actionCard.question.withdrawnLine.other", "%1$@ withdrew these questions.", agent)
    }

    @ViewBuilder private func endedBody(icon: String, status: String, line: String?) -> some View {
        QuestionCardHeader(icon: icon, title: status)
        if let line {
            Text(verbatim: line)
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
        }
        VStack(alignment: .leading, spacing: 4) {
            ForEach(card.questions) { question in
                Text(verbatim: question.text)
                    .raftFont(.footnote)
                    .foregroundStyle(Color.raftTextTertiary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 8)
    }

    // MARK: VoiceOver

    /// "Question from Luke for you" (the card as a container, §12.1).
    private var cardLabel: String {
        let count = Int64(count)
        if forMe {
            return L10n.f("qcard_a11y_card_you", "Questions from %1$@ for you", agent, count)
        }
        if card.addressee == .anyone {
            return L10n.f("qcard_a11y_card_anyone", "Questions from %1$@ for anyone here", agent, count)
        }
        let name = QuestionCardNames.addressee(card, directory: context.directory) ?? "?"
        return L10n.f("qcard_a11y_card_person", "Questions from %1$@ for %2$@", agent, name, count)
    }

    /// An ended card read at once: the status, its line, the questions (and their answers).
    private var spokenEnded: String {
        var parts: [String] = []
        switch display {
        case .answered:
            parts.append(QuestionAnsweredBody.spoken(card: card, context: context, now: now))
        case .withdrawn:
            parts.append(L10n.t("actionCard.question.status.withdrawn", "Withdrawn"))
            parts.append(withdrawnLine)
            parts += card.questions.map(\.text)
        case .ended(let ending):
            parts.append(Self.status(ending))
            if ending == .expired { parts.append(expiredLine) }
            parts += card.questions.map(\.text)
        case .open, .unsupported:
            break
        }
        return QuestionCardSpeech.join(parts)
    }
}

enum QuestionCardSpeech {
    /// Parts read with one stop between them (none added after one that ends a sentence).
    static func join(_ parts: [String]) -> String {
        parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.reduce("") { result, part in
            guard !result.isEmpty else { return part }
            return result + (".!?…。？！".contains(result.last!) ? " " : ". ") + part
        }
    }
}

// MARK: Header

struct QuestionCardHeader: View {
    let icon: String
    let title: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(Color.raftTextSecondary)
                .accessibilityHidden(true)
            Text(verbatim: title)
                .raftFont(.qcardHeader)
                .foregroundStyle(Color.raftTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: Open (§4, §5.1, §7.3)

private struct QuestionOpenBody: View {
    let message: Message
    let card: QuestionCard
    let session: QuestionCardSession
    let center: QuestionCardCenter?
    let block: QuestionCardBlock?
    /// Asks this person.
    let forMe: Bool
    let agent: String
    let addressee: String?
    /// Past its deadline: "Maya didn’t answer within 7 days. Luke was told."
    let expiredLine: String?
    let now: Date
    var undoFocused: AccessibilityFocusState<Bool>.Binding

    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var otherFocused: String?

    private var layout: QuestionCardLayout { QuestionCardRules.layout(card) }
    private var count: Int { card.questions.count }
    /// This person answers here (not read-only, and there is a page to answer through).
    private var answers: Bool { block == nil && center != nil }
    /// Controls take taps now (not during Undo or sending).
    private var editable: Bool { answers && session.isEditing }
    private var draft: QuestionDraft { session.draft }

    var body: some View {
        if let expiredLine {
            QuestionCardHeader(icon: "clock", title: L10n.t("actionCard.person.status.expired", "Expired"))
            Text(verbatim: QuestionCardRules.pastDeadlineLine(expiredLine, canAnswer: answers))
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
        } else {
            QuestionCardHeader(icon: "questionmark.bubble", title: title)
        }
        if let reason = card.reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
            QuestionReason(text: reason).padding(.top, 8)
        }
        switch layout {
        case .chips: chipsBody(card.questions[0])
        case .confirm: confirmBody(card.questions[0])
        case .list: listBody
        case .sheet: sheetBody
        }
        footer.padding(.top, 10)
            .onChange(of: otherFocused) { _, focused in
                center?.fieldFocusChanged(message.id, focused: focused != nil)
            }
            .onDisappear { center?.fieldFocusChanged(message.id, focused: false) }
    }

    private var title: String {
        let count = Int64(count)
        if forMe {
            return L10n.f("qcard_title_you", "Questions for you", count)
        }
        if card.addressee == .anyone {
            return L10n.f("qcard_title_anyone", "Questions for anyone here", count)
        }
        return L10n.f("qcard_title_person", "Questions for %1$@", addressee ?? "?", count)
    }

    // MARK: Chips (§4.3)

    @ViewBuilder private func chipsBody(_ question: CardQuestion) -> some View {
        QuestionTitle(question: question, number: nil).padding(.top, 10)
        chips(question).padding(.top, 10)
        if draft.otherOn.contains(question.id) {
            QuestionOtherField(
                question: question,
                text: otherBinding(question),
                enabled: editable,
                focus: $otherFocused
            )
            .padding(.top, 10)
            if answers { answerButton.padding(.top, 12) }
        }
    }

    @ViewBuilder private func chips(_ question: CardQuestion) -> some View {
        let items = Group {
            ForEach(question.options, id: \.value) { option in
                QuestionChip(
                    label: option.label,
                    chosen: draft.isChosen(question.id, option.value),
                    isOther: false,
                    enabled: editable,
                    fullWidth: typeSize.isAccessibilitySize,
                    hint: chipHint(other: false)
                ) {
                    tapChip(question, option.value)
                }
            }
            if question.offersOther {
                QuestionChip(
                    label: L10n.t("actionCard.question.other", "Other…"),
                    chosen: draft.otherOn.contains(question.id),
                    isOther: true,
                    enabled: editable,
                    fullWidth: typeSize.isAccessibilitySize,
                    hint: chipHint(other: true)
                ) {
                    tapOther(question)
                }
            }
        }
        if typeSize.isAccessibilitySize {
            // From accessibility1: one chip a line, the card's width (§12.4).
            VStack(alignment: .leading, spacing: 8) { items }
        } else {
            QuestionChipFlow(spacing: 8, lineSpacing: 8) { items }
        }
    }

    private func chipHint(other: Bool) -> String? {
        if block != nil { return notForYouHint }
        guard editable else { return nil }
        return other
            ? L10n.t("qcard_a11y_other_hint", "Lets you write your own answer")
            : L10n.t("qcard_a11y_chip_hint", "Submits this answer")
    }

    private func tapChip(_ question: CardQuestion, _ value: String) {
        guard editable, let center else { return }
        session.draft.choose(question.id, value)
        otherFocused = nil
        center.haptic(.selection)
        center.submit(message, values: QuestionCardRules.values(card, session.draft), chip: true)
    }

    private func tapOther(_ question: CardQuestion) {
        guard editable, let center else { return }
        let range = QuestionCardRules.itemRange(question)
        session.draft.toggleOther(question.id, single: question.kind == .single, max: range.upperBound)
        center.haptic(.selection)
        otherFocused = session.draft.otherOn.contains(question.id) ? question.id : nil
    }

    // MARK: Confirm (§4.6, Q8)

    @ViewBuilder private func confirmBody(_ question: CardQuestion) -> some View {
        QuestionTitle(question: question, number: nil).padding(.top, 10)
        if let option = question.options.first {
            Button {
                guard editable, let center else { return }
                center.haptic(.selection)
                center.submit(message, values: QuestionCardRules.confirmValues(card))
            } label: {
                Text(verbatim: option.label)
                    .raftFont(.qcardButton)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 22)
            }
            .buttonStyle(QuestionAnswerButtonStyle(height: 44, fullWidth: false))
            .disabled(!editable)
            .accessibilityHint(block != nil ? Text(verbatim: notForYouHint ?? "") : Text(verbatim: ""))
            .padding(.top, 10)
        }
    }

    // MARK: List (§4.4)

    @ViewBuilder private var listBody: some View {
        ForEach(Array(card.questions.enumerated()), id: \.element.id) { index, question in
            QuestionTitle(question: question, number: count > 1 ? index + 1 : nil)
                .padding(.top, index == 0 ? 10 : 16)
            QuestionOptionGroup(
                question: question,
                session: session,
                enabled: editable,
                hint: block != nil ? notForYouHint : nil,
                background: .raftCard,
                focus: $otherFocused,
                haptic: { center?.haptic(.selection) }
            )
            .padding(.top, 10)
        }
        if answers { answerButton.padding(.top, 12) }
    }

    private var issue: QuestionIssue? { QuestionCardRules.firstIssue(card.questions, draft) }

    private var answerButton: some View {
        Button {
            guard editable, issue == nil, let center else { return }
            otherFocused = nil
            center.submit(message, values: QuestionCardRules.values(card, session.draft))
        } label: {
            Text(verbatim: L10n.t("actionCard.question.form.submit", "Answer"))
                .raftFont(.qcardButton)
        }
        .buttonStyle(QuestionAnswerButtonStyle(height: 44, fullWidth: true))
        .disabled(!editable || issue != nil)
        .accessibilityHint(Text(verbatim: issue.map(QuestionIssueText.text) ?? ""))
        .accessibilityIdentifier("question-card-answer")
    }

    // MARK: Sheet (§5.1)

    @ViewBuilder private var sheetBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(card.questions.enumerated()), id: \.element.id) { index, question in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: "\(index + 1)")
                        .raftFont(.monoRef)
                        .foregroundStyle(Color.raftTextTertiary)
                        .accessibilityHidden(true)
                    Text(verbatim: question.text)
                        .raftFont(.qcardOption)
                        .foregroundStyle(Color.raftTextPrimary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.top, 10)
        if answers {
            Button {
                guard editable, let center else { return }
                center.openSheet(message)
            } label: {
                Text(verbatim: count == 1
                    ? L10n.t("actionCard.question.answer.one", "Answer Question")
                    : L10n.t("actionCard.question.answer.other", "Answer Questions"))
                    .raftFont(.qcardButton)
            }
            .buttonStyle(QuestionAnswerButtonStyle(height: 44, fullWidth: true))
            .disabled(!editable)
            .padding(.top, 12)
            .accessibilityIdentifier("question-card-open-sheet")
        }
    }

    // MARK: Footer (§4.2, §7.3, §8)

    @ViewBuilder private var footer: some View {
        if answers, session.phase == .undo || session.phase == .settling {
            QuestionUndoRow(focus: undoFocused) { center?.undo(message.id) }
        } else if answers, session.phase == .sending {
            QuestionSendingRow()
        } else {
            footerText
        }
    }

    private var remaining: String? {
        guard expiredLine == nil, let deadline = card.expiresAt else { return nil }
        return QuestionCardRules.remaining(until: deadline, now: now)
    }

    private var notForYouHint: String? {
        guard let block else { return nil }
        switch block {
        case .notAddressee, .jointCopy, .ownCard:
            guard let addressee else { return nil }
            return L10n.f("actionCard.question.notAddressee", "This question is for %1$@.", addressee)
        case .guest, .archived, .notMember:
            return blockedText
        }
    }

    private var blockedText: String? {
        switch block {
        case .guest?: L10n.t("actionCard.blocked.guest", "Guests can’t run channel actions.")
        case .archived?: L10n.t("actionCard.blocked.archived", "This channel is archived, so its actions can no longer be run.")
        case .notMember(let channel)?: L10n.f("actionCard.blocked.notMember", "Join #%1$@ to run this.", channel)
        default: nil
        }
    }

    @ViewBuilder private var footerText: some View {
        let lead: String? = {
            if let blockedText { return blockedText }
            // The line under "Expired" says it.
            if expiredLine != nil { return nil }
            guard let block else { return L10n.f("qcard_waiting_you", "%1$@ is waiting for your answer", agent) }
            switch block {
            case .notAddressee, .jointCopy, .ownCard:
                return card.addressee == .anyone ? nil : addressee.map { L10n.f("actionCard.question.waiting", "Waiting for %1$@ to answer.", $0) }
            default:
                return nil
            }
        }()
        let time = blockedText == nil ? remaining : nil
        if lead != nil || time != nil {
            // One line when it fits; else the time on a line of its own, without the dot.
            ViewThatFits(in: .horizontal) {
                Text(Self.footer(lead: lead, time: time))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 2) {
                    if let lead {
                        Text(Self.footer(lead: lead, time: nil))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let time {
                        Text(Self.footer(lead: nil, time: time))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .foregroundStyle(Color.raftTextTertiary)
            .lineSpacing(RaftFont.caption.lineSpacing)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("question-card-footer")
        }
    }

    /// "Luke is waiting for your answer · 7 days left": the time in Space Mono (§4.2).
    static func footer(lead: String?, time: String?) -> AttributedString {
        var text = AttributedString(lead ?? "")
        text.font = RaftFont.caption.font
        if let time {
            // The time stays on one line ("6 days left" never breaks after "6").
            let unbroken = time.replacingOccurrences(of: " ", with: "\u{00A0}")
            var tail = AttributedString((lead == nil ? "" : " ·\u{00A0}") + unbroken)
            tail.font = RaftFont.monoCaption.font
            text.append(tail)
        }
        return text
    }

    private func otherBinding(_ question: CardQuestion) -> Binding<String> {
        Binding(
            get: { session.draft.otherText[question.id] ?? "" },
            set: { session.draft.otherText[question.id] = String($0.prefix(question.otherMaxLength)) }
        )
    }
}

enum QuestionIssueText {
    static func text(_ issue: QuestionIssue) -> String {
        switch issue {
        case .chooseFirst: L10n.t("actionCard.question.chooseFirst", "Choose an option first.")
        case .writeFirst: L10n.t("actionCard.question.writeFirst", "Write your answer first.")
        }
    }
}

// MARK: Pieces

/// The reason: a 2pt rule and footnote text (§4.2-2).
struct QuestionReason: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .raftFont(.footnote)
            .foregroundStyle(Color.raftTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 10)
            .overlay(alignment: .leading) {
                Rectangle().fill(Color.raftDivider).frame(width: 2)
            }
            .accessibilityLabel(Text(verbatim: L10n.t("actionCard.reason", "Reason") + ": " + text))
    }
}

/// A question: its number (several on the card), text, "Optional", description (§4.2-3/4).
struct QuestionTitle: View {
    let question: CardQuestion
    let number: Int?
    var font: RaftFont = .qcardQuestion

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let number {
                    Text(verbatim: "\(number)")
                        .raftFont(.monoRef)
                        .foregroundStyle(Color.raftTextTertiary)
                        .accessibilityHidden(true)
                }
                Text(titleText)
                    .lineSpacing(font.lineSpacing)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let description = question.description?.trimmingCharacters(in: .whitespacesAndNewlines), !description.isEmpty {
                Text(verbatim: description)
                    .raftFont(.footnote)
                    .foregroundStyle(Color.raftTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var titleText: AttributedString {
        var text = AttributedString(question.text)
        text.font = font.font
        text.foregroundColor = .raftTextPrimary
        if !question.required {
            var optional = AttributedString("  " + L10n.t("qcard_optional", "Optional"))
            optional.font = RaftFont.footnote.font
            optional.foregroundColor = .raftTextTertiary
            text.append(optional)
        }
        return text
    }
}

/// "✓ Submitted ··· Undo" (§8.1): 20 high, Undo's target 44 × 44.
struct QuestionUndoRow: View {
    let focus: AccessibilityFocusState<Bool>.Binding
    let undo: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.raftTextPrimary)
                .accessibilityHidden(true)
            Text(verbatim: L10n.t("actionCard.question.submitted", "Submitted"))
                .raftFont(.grotesk(RaftFont.semibold, 14, relativeTo: .subheadline))
                .foregroundStyle(Color.raftTextPrimary)
            Spacer(minLength: 8)
            Button(action: undo) {
                Text(verbatim: L10n.t("actionCard.question.undo", "Undo"))
                    .raftFont(.grotesk(RaftFont.bold, 14, relativeTo: .subheadline))
                    .foregroundStyle(Color.raftTextPrimary)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(Color.raftTextPrimary).frame(height: 1).offset(y: 3)
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.vertical, -12)
            .accessibilityFocused(focus)
            .accessibilityIdentifier("question-card-undo")
        }
        .frame(minHeight: 20)
    }
}

/// "◌ Sending…" (§8.2).
struct QuestionSendingRow: View {
    var body: some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.small)
                .tint(Color.raftTextSecondary)
                .frame(width: 14, height: 14)
                .scaleEffect(0.8)
            Text(verbatim: L10n.t("qcard_sending", "Sending…"))
                .raftFont(.grotesk(RaftFont.medium, 14, relativeTo: .subheadline))
                .foregroundStyle(Color.raftTextSecondary)
        }
        .frame(minHeight: 20)
        .accessibilityElement(children: .combine)
    }
}

// MARK: Answered (§6)

struct QuestionAnsweredBody: View {
    let card: QuestionCard
    let context: ChatContext
    let now: Date

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            QuestionDoneBadge()
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            Text(verbatim: Self.title(card: card, context: context))
                .raftFont(.qcardHeader)
                .foregroundStyle(Color.raftTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if let time = Self.time(card: card, now: now) {
                Text(verbatim: "· " + time)
                    .raftFont(.monoCaption)
                    .foregroundStyle(Color.raftTextTertiary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        ForEach(card.questions) { question in
            Text(verbatim: question.text)
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextSecondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.raftTextTertiary)
                if let answer = QuestionCardRules.answerText(card.result?.answers[question.id], question: question) {
                    Text(verbatim: answer)
                        .raftFont(.qcardAnswer)
                        .foregroundStyle(Color.raftTextPrimary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(verbatim: L10n.t("actionCard.question.skipped", "No answer"))
                        .raftFont(.grotesk(RaftFont.regular, 15, relativeTo: .subheadline))
                        .foregroundStyle(Color.raftTextTertiary)
                }
            }
            .padding(.top, 3)
        }
    }

    static func answeredByMe(_ card: QuestionCard, context: ChatContext) -> Bool {
        guard let id = card.executedByUserId ?? card.result?.answeredByUserId else { return false }
        return id == context.currentUserId
    }

    static func title(card: QuestionCard, context: ChatContext) -> String {
        if answeredByMe(card, context: context) { return L10n.t("qcard_answered_you", "You answered") }
        return L10n.f("qcard_answered_person", "%1$@ answered", QuestionCardNames.answerer(card, directory: context.directory))
    }

    static func time(card: QuestionCard, now: Date) -> String? {
        guard let date = RaftDate.parse(card.executedAt ?? card.result?.answeredAt) else { return nil }
        return QuestionCardRules.answeredTime(date, now: now)
    }

    /// "You answered · 04:47. Question. Answer." (§12.1).
    static func spoken(card: QuestionCard, context: ChatContext, now: Date) -> String {
        var parts = [title(card: card, context: context) + (time(card: card, now: now).map { " · " + $0 } ?? "")]
        for question in card.questions {
            parts.append(question.text)
            parts.append(QuestionCardRules.answerText(card.result?.answers[question.id], question: question, limit: nil)
                ?? L10n.t("actionCard.question.skipped", "No answer"))
        }
        return QuestionCardSpeech.join(parts)
    }
}

/// The success check: lime disc, ink ring and tick (§6, as RaftToast's).
struct QuestionDoneBadge: View {
    @ScaledMetric(relativeTo: .subheadline) private var side: CGFloat = 16

    var body: some View {
        ZStack {
            Circle().fill(Color.taskDone)
            Circle().strokeBorder(Color.raftInk, lineWidth: RaftLine.ink)
            Image(systemName: "checkmark")
                .font(.system(size: side * 0.5, weight: .heavy))
                .foregroundStyle(Color.raftInk)
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

// MARK: Long press

@MainActor
enum QuestionCardMenu {
    /// An answered card's long-press menu: "Copy answers" after Copy text (§6).
    static func insert(into items: inout [MessageMenuItem], message: Message, copy: @escaping (String) -> Void) {
        guard let card = message.questionCard, card.state == .executed else { return }
        let text = QuestionCardRules.copyText(card)
        let item = MessageMenuItem(id: "copy-answers", title: L10n.t("qcard_copy_answers", "Copy answers"), systemImage: "checklist") { copy(text) }
        let index = items.firstIndex { $0.id == "copy" }.map { $0 + 1 } ?? items.count
        items.insert(item, at: index)
    }
}
