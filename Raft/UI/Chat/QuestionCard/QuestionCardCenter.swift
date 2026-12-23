import SwiftUI
import UIKit

// Question cards (qcard-spec §8): answering on this device. One session a card, kept by message id
// for the workspace's life (drafts in memory only, D9). Outside the row views on purpose: the
// message list measures a row with a fresh copy of its view (`LVKChatList.measure`), and a row
// view is dropped when it scrolls away; both read the same session, so the card is measured as
// drawn and an answer waiting out its Undo survives the scroll.

extension EnvironmentValues {
    /// The channel whose rules a card in this page follows (archived, previewed): the
    /// conversation's, or a thread's or a task's channel. Nil: the card message's own channel.
    @Entry var questionCardChannelId: String? = nil
}

/// One card's answering: the draft, the submission (Undo, sending), and whether the server said
/// this person may not answer it.
@MainActor
@Observable
final class QuestionCardSession {
    enum Phase: Equatable, Sendable {
        case editing
        /// A chip was tapped: it shows chosen for `chipSettle`, then Undo.
        case settling
        /// "Submitted · Undo" until the window ends, then the answer is sent.
        case undo
        case sending
    }

    let messageId: String
    var draft = QuestionDraft()
    fileprivate(set) var phase: Phase = .editing
    /// 403 `NOT_ADDRESSEE`: read-only on this device from now on.
    fileprivate(set) var refused = false
    /// The sheet's page (kept when it closes, with the draft).
    var page = 0
    /// Changes each time Undo comes up (VoiceOver focus goes to it).
    fileprivate(set) var undoShown = 0

    @ObservationIgnored fileprivate var timer: Task<Void, Never>?
    @ObservationIgnored fileprivate var submission: Submission?

    fileprivate struct Submission {
        var message: Message
        var values: [String: QuestionAnswerValue]
        /// Answered in the sheet: a form refusal opens it again.
        var fromSheet: Bool
        /// Undo clears the draft's choice (a chip tap).
        var clearsOnUndo: Bool
    }

    init(messageId: String) {
        self.messageId = messageId
    }

    /// Controls take taps.
    var isEditing: Bool { phase == .editing }
}

/// A card to bring above the keyboard (`QuestionCardCenter.reveal`).
struct QuestionRevealRequest: Equatable {
    let messageId: String
    let serial: Int

    /// The card's row in a stream (`ChatEntry` ids: `m:<id>` for a server message).
    var rowId: String { "m:\(messageId)" }
}

/// The card whose answers are open in the sheet (§5).
struct QuestionSheetTarget: Identifiable, Equatable {
    let id: String
    /// The message as it was when the sheet opened (the held copy is read while it is open).
    let message: Message
}

@MainActor
@Observable
final class QuestionCardCenter {
    /// Sends the answers: the workspace's `answerQuestionReporting` (DEBUG fixtures: a stub that
    /// never reaches the server). Throws `QuestionRefusal`, `StoreError` or anything else.
    typealias Execute = @MainActor (Message, [String: QuestionAnswerValue]) async throws -> QuestionCard?

    /// The sheet open now.
    var sheet: QuestionSheetTarget?
    /// The card (message id) whose own-answer field has the keyboard (the jump-to-latest
    /// button keeps down meanwhile).
    private(set) var fieldFocus: String?
    /// Asks the stream to bring a card's bottom (its field and Answer) above the keyboard and
    /// the composer (qcard-spec §4.4); a new serial each time a field takes the focus.
    private(set) var reveal: QuestionRevealRequest?

    /// A card ended by a refusal goes back to answering this long after it at the latest, if no
    /// row showed the ended card (it was off screen).
    static let endedRefusalFallback: Duration = .seconds(1)

    @ObservationIgnored private weak var workspace: Workspace?
    @ObservationIgnored private var sessions: [String: QuestionCardSession] = [:]
    @ObservationIgnored var execute: Execute
    @ObservationIgnored var showToast: @MainActor (RaftToastItem) -> Void = { _ in }
    @ObservationIgnored var voiceOverRunning: @MainActor () -> Bool = { UIAccessibility.isVoiceOverRunning }
    /// Waits for the chip, the Undo window and the send timeout (tests shorten it).
    @ObservationIgnored var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    @ObservationIgnored var haptic: @MainActor (QuestionHaptic) -> Void = QuestionHaptic.play
    /// Agent names for toasts.
    @ObservationIgnored var agentName: @MainActor (Message, QuestionCard) -> String

    init(workspace: Workspace?, execute: Execute? = nil) {
        self.workspace = workspace
        self.execute = execute ?? { [weak workspace] message, values in
            guard let workspace else { throw StoreError.notReady }
            return try await workspace.answerQuestionReporting(message, values: values)
        }
        agentName = { [weak workspace] message, card in
            QuestionCardNames.agent(message: message, card: card, directory: workspace?.directory)
        }
    }

    /// A card's field took the focus (`true`) or let it go.
    func fieldFocusChanged(_ messageId: String, focused: Bool) {
        if focused {
            fieldFocus = messageId
            reveal = QuestionRevealRequest(messageId: messageId, serial: (reveal?.serial ?? 0) + 1)
        } else if fieldFocus == messageId {
            fieldFocus = nil
        }
    }

    func session(_ messageId: String) -> QuestionCardSession {
        if let session = sessions[messageId] { return session }
        let session = QuestionCardSession(messageId: messageId)
        sessions[messageId] = session
        return session
    }

    /// The newest copy of the message this workspace holds.
    func current(_ message: Message) -> Message {
        workspace?.heldMessage(id: message.id) ?? message
    }

    // MARK: Submitting

    /// Answers `message`'s card with `values`: Undo for its window, then sent (§8.1). `chip`: the
    /// chip shows chosen for `chipSettle` first, and Undo clears it.
    func submit(_ message: Message, values: [String: QuestionAnswerValue], chip: Bool = false, fromSheet: Bool = false) {
        let session = session(message.id)
        guard session.phase == .editing, !values.isEmpty else { return }
        session.submission = .init(message: message, values: values, fromSheet: fromSheet, clearsOnUndo: chip)
        session.phase = chip ? .settling : .undo
        // Off the "to answer" count from now; back with Undo or a refusal.
        workspace?.toAnswer.hold(message.id)
        if !chip { showUndo(session) }
        let window = QuestionCardRules.undoWindow(voiceOverRunning: voiceOverRunning())
        let sleep = sleep
        session.timer = Task { [weak self, weak session] in
            if chip {
                do { try await sleep(QuestionCardRules.chipSettle) } catch { return }
                guard let self, let session, session.phase == .settling else { return }
                session.phase = .undo
                self.showUndo(session)
            }
            do { try await sleep(window) } catch { return }
            guard let self, let session, session.phase == .undo else { return }
            await self.send(session)
        }
    }

    private func showUndo(_ session: QuestionCardSession) {
        session.undoShown += 1
        AccessibilityNotification.Announcement(L10n.t("qcard_a11y_submitted", "Submitted. Undo available.")).post()
    }

    /// Undo: back to answering, the choices kept (a chip's cleared).
    func undo(_ messageId: String) {
        guard let session = sessions[messageId], session.phase == .settling || session.phase == .undo else { return }
        session.timer?.cancel()
        session.timer = nil
        if session.submission?.clearsOnUndo == true, let card = session.submission?.message.questionCard {
            for question in card.questions { session.draft.selected[question.id] = [] }
        }
        session.submission = nil
        session.phase = .editing
        workspace?.toAnswer.release(messageId)
        haptic(.selection)
    }

    /// The page closed or the app went to the background: answers waiting out their Undo are
    /// sent now (§8.1, the web's keepalive).
    func flush() {
        for session in sessions.values where session.phase == .settling || session.phase == .undo {
            session.timer?.cancel()
            session.timer = nil
            session.phase = .undo
            Task { await self.send(session) }
        }
    }

    /// The card ended (a `message:updated`) while its answer waited: nothing is sent, no toast.
    func cardChanged(_ messageId: String, state: ActionCardState) {
        guard state != .prepared else { return }
        workspace?.toAnswer.end(messageId)
        guard let session = sessions[messageId] else { return }
        if session.phase == .settling || session.phase == .undo {
            session.timer?.cancel()
            session.timer = nil
            session.submission = nil
            session.phase = .editing
        } else if session.phase == .sending, session.submission == nil {
            // A refusal that ended the card here (`send`): the card shows it now.
            session.phase = .editing
        }
        if sheet?.id == messageId { sheet = nil }
    }

    func send(_ session: QuestionCardSession) async {
        guard session.phase == .undo, let submission = session.submission else { return }
        // Ended meanwhile (answered elsewhere, withdrawn, expired): nothing is sent.
        let held = current(submission.message)
        guard let card = held.questionCard, card.state == .prepared else {
            session.submission = nil
            session.phase = .editing
            workspace?.toAnswer.end(held.id)
            return
        }
        session.phase = .sending
        // Sent to its end in the background too; the timeout ends it well inside the allowance.
        let background = UIApplication.shared.beginBackgroundTask(withName: "question-answer", expirationHandler: nil)
        defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }
        let outcome = await answer(held, values: submission.values)
        session.submission = nil
        // A refusal that ends the card here (expired, closed) keeps "Sending…" until the row
        // shows the ended card (`cardChanged`): back to answering first, the open card came
        // back highlighted for a frame or more before the list took the new state, at its
        // full height over the rows that had already moved up (build 9 qcard review A).
        if case .refused(let refusal) = outcome, QuestionCardRules.failure(refusal).localState != nil, held.actionMetadata != nil {
            Task { [weak session] in
                try? await Task.sleep(for: Self.endedRefusalFallback)
                if let session, session.phase == .sending, session.submission == nil { session.phase = .editing }
            }
        } else {
            session.phase = .editing
        }
        noteOutcome(outcome, messageId: held.id)
        switch outcome {
        case .answered(let answered):
            session.draft = QuestionDraft()
            session.page = 0
            showToast(.success(L10n.f("qcard_sent_toast", "Answer sent to %1$@", agentName(held, answered ?? card))))
            haptic(.success)
        case .readOnly(let text):
            showToast(.failure(text))
            haptic(.error)
        case .refused(let refusal):
            let failure = QuestionCardRules.failure(refusal)
            if failure.refused { session.refused = true }
            if let state = failure.localState, let metadata = held.actionMetadata {
                workspace?.applyActionMetadata(messageId: held.id, metadata: QuestionCardRules.metadata(metadata, state: state))
            }
            if failure.refetch { refetch(held) }
            showToast(.failure(failure.toast))
            haptic(.error)
            if submission.fromSheet, let field = failure.reopenField {
                session.page = QuestionCardRules.page(of: field, in: card) ?? session.page
                sheet = QuestionSheetTarget(id: held.id, message: held)
            }
        }
    }

    /// The "to answer" count after the server's word: the card is done with, or waits again.
    private func noteOutcome(_ outcome: Outcome, messageId: String) {
        guard let toAnswer = workspace?.toAnswer else { return }
        switch outcome {
        case .answered:
            toAnswer.end(messageId)
        case .readOnly:
            toAnswer.release(messageId)
        case .refused(let refusal):
            switch refusal.error {
            case .alreadyExecuted, .expired, .withdrawn:
                toAnswer.end(messageId)
            default:
                toAnswer.release(messageId)
                // Refused for a reason the list may know by now.
                toAnswer.scheduleRefresh()
            }
        }
    }

    private enum Outcome {
        case answered(QuestionCard?)
        case refused(QuestionRefusal)
        case readOnly(String)
    }

    /// The request, given up after `sendTimeout` (§8.2).
    private func answer(_ message: Message, values: [String: QuestionAnswerValue]) async -> Outcome {
        let execute = execute
        let work = Task { @MainActor in try await execute(message, values) }
        let sleep = sleep
        let timeout = Task {
            try await sleep(QuestionCardRules.sendTimeout)
            work.cancel()
        }
        defer { timeout.cancel() }
        do {
            return .answered(try await work.value)
        } catch let refusal as QuestionRefusal {
            return .refused(refusal)
        } catch let error as QuestionAnswerError {
            return .refused(QuestionRefusal(error: error))
        } catch StoreError.readOnly {
            return .readOnly(ErrorText.describe(StoreError.readOnly))
        } catch {
            return .refused(QuestionRefusal(error: .other(.transport(String(describing: type(of: error))))))
        }
    }

    /// Another 409 (the card changed): the message read again, its current card shown.
    private func refetch(_ message: Message) {
        guard let workspace, let channelId = message.channelId else { return }
        let api = workspace.api
        Task { [weak workspace] in
            guard let page = try? await api.messageContext(messageId: message.id, channelId: channelId),
                  let fresh = page.messages.first(where: { $0.id == message.id }), let metadata = fresh.actionMetadata else { return }
            workspace?.applyActionMetadata(messageId: message.id, metadata: metadata)
        }
    }

    // MARK: Sheet

    func openSheet(_ message: Message) {
        guard session(message.id).isEditing else { return }
        sheet = QuestionSheetTarget(id: message.id, message: message)
    }
}

/// The card's haptics (§12.2), played by the controller: the row's views come and go with the
/// list (and the list measures copies of them), so triggers on them would fire twice or not at all.
enum QuestionHaptic: Sendable {
    case selection
    case success
    case error

    @MainActor static func play(_ haptic: QuestionHaptic) {
        switch haptic {
        case .selection: UISelectionFeedbackGenerator().selectionChanged()
        case .success: UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .error: UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }
}

/// Names on a card: the agent who asks, the person asked, the person who answered.
@MainActor
enum QuestionCardNames {
    /// `requesterAgentId`'s name, else the message's sender.
    static func agent(message: Message, card: QuestionCard, directory: DirectoryStore?) -> String {
        if let id = card.requesterAgentId, let agent = directory?.agent(id) { return agent.visibleName }
        if let directory, message.senderType == "agent" { return directory.persona(for: message).name }
        return message.senderName ?? L10n.t("thread_agent_typing_agent_fallback", "Agent")
    }

    /// The addressee's display name, else `@handle`.
    static func addressee(_ card: QuestionCard, directory: DirectoryStore?) -> String? {
        switch card.addressee {
        case .user(let userId, let handle):
            let member = directory?.members[userId]
            return addresseeName(displayName: member?.displayName, name: member?.name, handle: handle, to: card.to)
        case .anyone:
            return nil
        case .unknown:
            return card.to
        }
    }

    /// A person's name for the header: the member's display name, else their name, else
    /// `@handle` (no such member), else the card's `to`.
    nonisolated static func addresseeName(displayName: String?, name: String?, handle: String?, to: String?) -> String? {
        if let name = [displayName, name].compactMap({ $0 }).first(where: { !$0.isEmpty }) { return name }
        if let handle, !handle.isEmpty { return "@" + handle }
        return to
    }

    /// Who answered: `executedByUserName`, else the result's handle, else the member's name.
    static func answerer(_ card: QuestionCard, directory: DirectoryStore?) -> String {
        if let name = card.executedByUserName, !name.isEmpty { return name }
        if let handle = card.result?.answeredByHandle, !handle.isEmpty { return handle }
        if let id = card.executedByUserId ?? card.result?.answeredByUserId, let member = directory?.members[id] {
            return member.displayName ?? member.name
        }
        return "?"
    }
}
