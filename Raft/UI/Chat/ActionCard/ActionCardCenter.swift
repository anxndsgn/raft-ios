import SwiftUI
import UIKit

// Action cards (acard design §5–§10): opening a card's sheet, Confirm again, marking the card
// executed after its sheet created the thing, and the refusals. Outside the row views (like
// `QuestionCardCenter`): the message list measures a row with a fresh copy of its view and drops
// a row that scrolls away, and both read the same state here.

/// The card whose sheet is open.
struct ActionCardSheetTarget: Identifiable, Equatable {
    /// The carrier message's id.
    let id: String
    /// The message as it was when the sheet opened (the held copy is read while it is open).
    let message: Message
    let action: ActionCardAction

    var kind: ActionCardKind { action.kind }
}

/// What the center reaches the server through: the workspace's routes, or a DEBUG fixture's stub.
@MainActor
struct ActionCardWrites {
    var markExecuted: @MainActor (_ messageId: String, _ outcome: ActionCardOutcome, _ version: Int?) async throws -> ActionCard?
    var reconfirm: @MainActor (_ messageId: String) async throws -> ActionCard?
    var refetch: @MainActor (_ message: Message) async -> ActionCard?
    var createChannel: @MainActor (CreateChannelRequest) async throws -> Channel
    var addMembers: @MainActor (_ channelId: String, ChannelMemberBatchRequest) async throws -> ChannelMemberBatchResult
    /// The channel's members (the add-members sheet's "In channel").
    var channelMembers: @MainActor (_ channelId: String) async throws -> [ChannelMember]

    static func workspace(_ workspace: Workspace?) -> ActionCardWrites {
        ActionCardWrites(
            markExecuted: { [weak workspace] messageId, outcome, version in
                guard let workspace else { throw StoreError.notReady }
                return try await workspace.markActionExecuted(messageId: messageId, outcome: outcome, confirmationVersion: version)
            },
            reconfirm: { [weak workspace] messageId in
                guard let workspace else { throw StoreError.notReady }
                return try await workspace.reconfirmAction(messageId: messageId)
            },
            refetch: { [weak workspace] message in
                guard let workspace, let channelId = message.channelId else { return nil }
                return await workspace.refetchActionCard(messageId: message.id, channelId: channelId)
            },
            createChannel: { [weak workspace] request in
                guard let workspace else { throw StoreError.notReady }
                return try await workspace.createChannel(request)
            },
            addMembers: { [weak workspace] channelId, request in
                guard let workspace else { throw StoreError.notReady }
                return try await workspace.addChannelMembers(channelId, request: request)
            },
            channelMembers: { [weak workspace] channelId in
                guard let workspace else { throw StoreError.notReady }
                return try await workspace.channelMembers(channelId)
            }
        )
    }
}

/// How a sheet goes on after its create request was refused (§9).
enum ActionCardRefusalHandling: Equatable {
    /// Not a card refusal: the sheet maps it as it would without a card.
    case notCard
    /// Shown (a toast); the sheet stays.
    case shown
    /// Shown; the sheet closes.
    case closes
}

@MainActor
@Observable
final class ActionCardCenter {
    /// The sheet open now.
    var sheet: ActionCardSheetTarget?
    /// Cards whose Confirm again is under way ("Confirming…").
    private(set) var reconfirming: Set<String> = []
    /// Cards a sheet is running (its create request, then mark-executed), and cards whose
    /// mark-executed was given up quietly: the button shows the spinner until the card changes.
    private(set) var busy: Set<String> = []

    /// mark-executed and reconfirm are given up after this long (§8).
    static let requestTimeout: Duration = .seconds(15)
    /// The quiet retry of mark-executed comes this long after the first try failed.
    static let retryDelay: Duration = .seconds(1)
    /// A mark-executed given up: the card is read again this long after.
    static let settleDelay: Duration = .seconds(4)

    @ObservationIgnored private weak var workspace: Workspace?
    @ObservationIgnored var writes: ActionCardWrites
    @ObservationIgnored var showToast: @MainActor (RaftToastItem) -> Void = { _ in }
    /// Opens a page of the web app (the card's message there).
    @ObservationIgnored var openWeb: @MainActor (URL) -> Void = { _ in }
    /// The web app's address and the server's slug, for a message's permalink.
    @ObservationIgnored var webBase: @MainActor () -> (url: URL, slug: String?)? = { nil }
    /// Pushes a route onto the current tab's stack.
    @ObservationIgnored var push: @MainActor (AppRoute) -> Void = { _ in }
    @ObservationIgnored var haptic: @MainActor (QuestionHaptic) -> Void = QuestionHaptic.play
    @ObservationIgnored var announce: @MainActor (String) -> Void = { text in
        AccessibilityNotification.Announcement(text).post()
    }
    @ObservationIgnored var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// Machines are read once when a card names one this device does not know.
    @ObservationIgnored private var machinesRequested = false

    init(workspace: Workspace?) {
        self.workspace = workspace
        writes = .workspace(workspace)
    }

    /// The newest copy of the message this workspace holds.
    func current(_ message: Message) -> Message {
        workspace?.heldMessage(id: message.id) ?? message
    }

    /// What a sheet sends with its create request: the message and the card's version now.
    func writeContext(_ target: ActionCardSheetTarget) -> ActionCardWriteContext {
        ActionCardWriteContext(messageId: target.id, confirmationVersion: current(target.message).actionCard?.confirmationVersion)
    }

    func isBusy(_ messageId: String) -> Bool { busy.contains(messageId) || reconfirming.contains(messageId) }

    // MARK: Opening

    /// The card's button: its sheet, prefilled (§5.2, §6.2, §7.2).
    func open(_ message: Message) {
        let held = current(message)
        guard sheet == nil, !isBusy(message.id), let card = held.actionCard, let action = card.action, card.isOpen() else { return }
        sheet = ActionCardSheetTarget(id: message.id, message: held, action: action)
    }

    /// A card names a computer this device does not hold yet: the machines, read once.
    func needMachines() {
        guard !machinesRequested, let workspace else { return }
        machinesRequested = true
        Task { await workspace.agents.refreshMachines() }
    }

    // MARK: Confirm again (§9.1)

    func reconfirm(_ message: Message) {
        let id = message.id
        guard !reconfirming.contains(id), !busy.contains(id) else { return }
        reconfirming.insert(id)
        Task {
            defer { reconfirming.remove(id) }
            do {
                let writes = writes
                _ = try await timed { try await writes.reconfirm(id) }
                announce(L10n.t("ios_acard_a11y_reconfirmed_announced", "Card confirmed. Ready to run."))
                haptic(.success)
            } catch StoreError.readOnly {
                showToast(.failure(ErrorText.describe(StoreError.readOnly)))
                haptic(.error)
            } catch {
                if ActionCardFailure.from(error) == .expired {
                    markLocally(message, state: "expired")
                    showToast(.failure(L10n.t("ios_acard_err_expired", "This card has expired.")))
                } else {
                    showToast(.failure(L10n.t("ios_acard_reconfirm_failed", "Couldn’t confirm this card. Try again.")))
                }
                haptic(.error)
            }
        }
    }

    // MARK: Sheet life

    /// The sheet is about to send its create request: false (and the sheet closed, with why) when
    /// the card ended meanwhile.
    func beginSubmit(_ target: ActionCardSheetTarget) -> Bool {
        let card = current(target.message).actionCard
        guard let card, card.isOpen() else {
            sheet = nil
            if let card { showToast(.failure(Self.endedText(card))) }
            haptic(.error)
            return false
        }
        busy.insert(target.id)
        return true
    }

    /// The create request failed: the card goes back to its button (`refused` maps it).
    func endSubmit(_ target: ActionCardSheetTarget) {
        busy.remove(target.id)
    }

    /// A refused create request (§9): the card refusals are handled here; anything else is the
    /// sheet's own to show.
    func refused(_ error: Error, target: ActionCardSheetTarget) -> ActionCardRefusalHandling {
        let failure = ActionCardFailure.from(error)
        switch failure {
        case .conversionFrozen:
            close(target)
            Task {
                let card = await writes.refetch(current(target.message))
                if card?.state != .executed {
                    showToast(.failure(L10n.t("ios_acard_err_converting", "This channel is being updated. Try again in a moment.")))
                }
            }
        case .reconfirmRequired:
            close(target)
            refetch(target.message)
            showToast(.failure(L10n.t("ios_acard_err_reconfirm", "This card needs to be confirmed again first.")))
        case .stale:
            close(target)
            refetch(target.message)
            showToast(.failure(L10n.t("ios_acard_err_stale", "This card was updated. Review it and try again.")))
        case .expired:
            close(target)
            markLocally(target.message, state: "expired")
            showToast(.failure(L10n.t("ios_acard_err_expired", "This card has expired.")))
        case .ownRequest:
            close(target)
            showToast(.failure(L10n.t("ios_acard_blocked_own_request", "You can’t run an action card you prepared yourself.")))
        case .missingCreateAgents:
            close(target)
            showToast(.failure(L10n.t("ios_acard_blocked_create_agent", "You don’t have permission to create Agents.")))
        case .unsupported:
            // Only the server's own "no such route": a create route's bare 404 is its target
            // gone (the batch's channel), the sheet's to say.
            guard (error as? APIError)?.serverCode?.lowercased() == "unsupported_capability" else { return .notCard }
            close(target)
            showToast(webToast(L10n.t("ios_acard_err_unsupported_server", "This server doesn’t support running this card in the app. Open it on the web."), message: target.message))
        case .historyLimited:
            showToast(.failure(L10n.t("ios_acard_err_history_limited", "This card is outside your server’s history limit and can’t be updated.")))
            haptic(.error)
            return .shown
        default:
            return .notCard
        }
        haptic(.error)
        return .closes
    }

    /// The sheet created the thing: the card is marked executed (one quiet retry, §8), then the
    /// sheet may close. `success`: the toast of the create itself.
    func finish(_ target: ActionCardSheetTarget, context: ActionCardWriteContext, outcome: ActionCardOutcome, success: RaftToastItem?) async {
        let id = target.id
        busy.insert(id)
        var failure: ActionCardFailure?
        var serverText: String?
        for attempt in 0..<2 {
            do {
                let writes = writes
                _ = try await timed { try await writes.markExecuted(id, outcome, context.confirmationVersion) }
                failure = nil
                break
            } catch {
                failure = ActionCardFailure.from(error)
                serverText = (error as? APIError)?.serverSentence
                guard failure == .transient, attempt == 0 else { break }
                try? await sleep(Self.retryDelay)
            }
        }
        guard let failure else {
            busy.remove(id)
            succeeded(success)
            return
        }
        switch failure {
        case .transient:
            // Given up quietly: the thing exists. The card keeps its spinner until it changes,
            // and is read again in a moment.
            succeeded(success)
            Task {
                try? await sleep(Self.settleDelay)
                _ = await writes.refetch(current(target.message))
                busy.remove(id)
            }
        case .conversionFrozen:
            let card = await writes.refetch(current(target.message))
            busy.remove(id)
            if card?.state == .executed {
                succeeded(success)
            } else {
                failed(L10n.t("ios_acard_err_converting", "This channel is being updated. Try again in a moment."))
            }
        case .reconfirmRequired:
            busy.remove(id)
            refetch(target.message)
            failed(L10n.t("ios_acard_err_reconfirm", "This card needs to be confirmed again first."))
        case .stale:
            busy.remove(id)
            refetch(target.message)
            failed(L10n.t("ios_acard_err_stale", "This card was updated. Review it and try again."))
        case .computerMismatch:
            busy.remove(id)
            failed(L10n.f("ios_acard_err_computer_mismatch", "This card requires %1$@. Choose that computer and try again.", requiredComputerName(target)))
        case .ownRequest:
            busy.remove(id)
            failed(L10n.t("ios_acard_blocked_own_request", "You can’t run an action card you prepared yourself."))
        case .missingCreateAgents:
            busy.remove(id)
            failed(L10n.t("ios_acard_blocked_create_agent", "You don’t have permission to create Agents."))
        case .unsupported:
            busy.remove(id)
            showToast(webToast(L10n.t("ios_acard_err_unsupported_after_create", "Done, but this server doesn’t support updating the card from the app. Check it on the web."), message: target.message))
            haptic(.error)
        case .historyLimited:
            busy.remove(id)
            failed(L10n.t("ios_acard_err_history_limited", "This card is outside your server’s history limit and can’t be updated."))
        case .expired:
            busy.remove(id)
            failed(L10n.t("ios_acard_err_expired", "This card has expired."))
        case .other, .forbidden, .channelCreateForbidden, .guestMember, .notFound:
            // A refusal the design names no key for: the server's own sentence (§9).
            busy.remove(id)
            failed(serverText ?? L10n.t("ios_acard_err_stale", "This card was updated. Review it and try again."))
        }
    }

    private func succeeded(_ toast: RaftToastItem?) {
        announce(L10n.t("ios_acard_a11y_done_announced", "Action completed"))
        haptic(.success)
        if let toast { showToast(toast) }
    }

    private func failed(_ text: String) {
        showToast(.failure(text))
        haptic(.error)
    }

    // MARK: Changes from elsewhere (§10)

    /// The held card changed while its sheet is open: a card that is no longer open closes the
    /// sheet, with why. This device's own run (busy) is not "from elsewhere".
    func heldCardChanged(_ target: ActionCardSheetTarget, card: ActionCard?) {
        guard sheet?.id == target.id, !busy.contains(target.id), let card, !card.isOpen() else { return }
        sheet = nil
        showToast(.failure(Self.endedText(card)))
        haptic(.error)
    }

    /// Why a card can no longer run (a toast).
    static func endedText(_ card: ActionCard, now: Date = Date()) -> String {
        switch card.state {
        case .executed: return L10n.t("ios_acard_err_already_done", "This card was already completed.")
        case .frozen: return L10n.t("ios_acard_err_frozen", "This card is frozen and can’t be run.")
        case .reconfirmRequired:
            if card.isShownExpired(now: now) { return L10n.t("ios_acard_err_expired", "This card has expired.") }
            return L10n.t("ios_acard_err_reconfirm", "This card needs to be confirmed again first.")
        case .expired, .prepared: return L10n.t("ios_acard_err_expired", "This card has expired.")
        case .closed, .withdrawn, .unknown: return L10n.t("ios_acard_closed_note", "This card is closed and can’t be run.")
        }
    }

    // MARK: Done card (§4.1)

    /// The done card's result row: the agent's DM or the channel. Nothing when it is gone.
    func openResult(_ card: ActionCard) {
        guard let workspace else { return }
        switch card.kind {
        case .agentCreate?:
            guard let agentId = card.result?.id else { return }
            if let dm = workspace.channelList.directMessages.first(where: { $0.peerType == "agent" && $0.peerId == agentId }) {
                pushDirectMessage(dm, workspace: workspace)
                return
            }
            let api = workspace.api
            Task { [weak self, weak workspace] in
                guard let list = try? await api.directMessages(),
                      let dm = list.dms.first(where: { $0.peerType == "agent" && $0.peerId == agentId }),
                      let self, let workspace else { return }
                self.pushDirectMessage(dm, workspace: workspace)
            }
        case .channelCreate?, .channelAddMember?:
            guard let channelId = Self.resultChannelId(card), let channel = workspace.channelList.channel(id: channelId) else { return }
            push(.conversation(ConversationRef(channelId: channel.id, title: channel.name, kind: .channel)))
        case nil:
            return
        }
    }

    private func pushDirectMessage(_ dm: DirectMessageChannel, workspace: Workspace) {
        let row = workspace.channelList.row(id: dm.id)
        push(.conversation(ConversationRef(
            channelId: dm.id,
            title: row?.title ?? dm.peerVisibleName,
            kind: .directMessage,
            lastReadSeq: row?.maxReadSeq ?? dm.maxReadSeq
        )))
    }

    /// The channel a done channel card leads to.
    static func resultChannelId(_ card: ActionCard) -> String? {
        switch card.action {
        case .channelCreate?: return card.result?.id
        case .addMember(let action)?: return card.result?.channelId ?? action.channelId
        default: return nil
        }
    }

    // MARK: Web

    /// The message's page in the web app.
    func webURL(for message: Message) -> URL? {
        guard let workspace, let base = webBase(), let channelId = message.channelId else { return nil }
        if let parent = workspace.threadParent(ofReplies: channelId) {
            return Permalink.message(
                base: base.url,
                serverSlug: base.slug,
                channelId: parent.channelId,
                isDirectMessage: workspace.channelList.directMessage(id: parent.channelId) != nil,
                messageId: message.id,
                thread: (channelId: channelId, parentId: parent.messageId)
            )
        }
        return Permalink.message(
            base: base.url,
            serverSlug: base.slug,
            channelId: channelId,
            isDirectMessage: workspace.channelList.directMessage(id: channelId) != nil,
            messageId: message.id
        )
    }

    func openOnWeb(_ message: Message) {
        guard let url = webURL(for: message) else { return }
        openWeb(url)
    }

    /// A failure toast with "Open on the web" (E2 / E2b): 5 seconds.
    private func webToast(_ text: String, message: Message) -> RaftToastItem {
        let action = webURL(for: message).map { url in
            RaftToastItem.Action(title: L10n.t("ios_open_web", "Open on the web")) { [weak self] in self?.openWeb(url) }
        }
        var toast = RaftToastItem.failure(text, action: action, duration: .seconds(5))
        toast.stacksAction = true
        return toast
    }

    // MARK: Helpers

    private func close(_ target: ActionCardSheetTarget) {
        busy.remove(target.id)
        if sheet?.id == target.id { sheet = nil }
    }

    private func refetch(_ message: Message) {
        let writes = writes
        let held = current(message)
        Task { _ = await writes.refetch(held) }
    }

    /// The card drawn in another state here at once (the server said so).
    private func markLocally(_ message: Message, state: String) {
        guard let workspace, let metadata = current(message).actionMetadata, var object = metadata.objectValue else { return }
        object["state"] = .string(state)
        workspace.applyActionMetadata(messageId: message.id, metadata: .object(object))
    }

    private func requiredComputerName(_ target: ActionCardSheetTarget) -> String {
        guard case .agentCreate(let action) = target.action, let id = action.requiredComputer else { return "—" }
        return workspace?.agents.machines[id]?.visibleName ?? L10n.t("ios_agents_computer_unknown", "Unknown computer")
    }

    /// `work`, cancelled after `requestTimeout`.
    private func timed<T: Sendable>(_ work: @escaping @MainActor () async throws -> T) async throws -> T {
        let task = Task { @MainActor in try await work() }
        let sleep = sleep
        let timer = Task {
            try await sleep(Self.requestTimeout)
            task.cancel()
        }
        defer { timer.cancel() }
        return try await task.value
    }
}
