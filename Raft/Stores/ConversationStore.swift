import Foundation
import Observation

/// What the conversation knows about the thread under one of its messages.
struct ThreadInfo: Hashable, Sendable {
    var threadChannelId: String?
    var replyCount: Int
    var lastReplyAt: String?
    var unreadCount: Int?
    /// The newest replies, oldest first (at most two are shown).
    var latestReplies: [ThreadReplyPreview] = []
    var followed: Bool?
}

/// A message sent from this device that the server has not confirmed yet (or refused).
struct PendingSend: Identifiable, Hashable, Sendable {
    enum State: Hashable, Sendable {
        case sending
        case failed(String)
    }

    /// The optimistic-send key (`randomId` of `POST v2/messages`); the server echoes it on the
    /// message, which is how the confirmed copy replaces this one.
    let randomId: String
    let channelId: String
    var content: String
    var mentions: [MessageMention]
    var state: State
    let createdAt: Date
    var attachmentIds: [String] = []
    /// Local names of the files sent with it.
    var attachmentNames: [String] = []
    /// The files as this device has them (`local:` ids, images with their pixel size): the
    /// pending row draws them as the sent message will, from `LocalSendImages`.
    var attachments: [MessageAttachment] = []
    var asTask = false
    /// §24.5: the quote's optimistic target, drawn at once (`buildInlineQuoteSendArtifacts`).
    var resolvedQuotes: [String: ResolvedQuote]?

    var id: String { randomId }
}

/// The files of a message on its way out: the send waits for them, and a row whose files did not
/// all upload keeps them, for its retry.
@MainActor
protocol PendingUploads: AnyObject {
    /// Waits for every upload (with `retryingFailed`, the failed ones are started again first).
    func finish(retryingFailed: Bool) async -> PendingUploadsResult
}

enum PendingUploadsResult: Equatable, Sendable {
    /// All of them are up: the server's ids, in the order they were attached.
    case uploaded([String])
    /// At least one is not up: why (may be empty).
    case failed(String)
}

/// A row that was not sent, with its files, out of any list.
struct UnsentMessage {
    var item: PendingSend
    var files: (any PendingUploads)?
}

enum TimelineItem: Identifiable, Hashable, Sendable {
    case message(Message)
    case pending(PendingSend)

    var id: String {
        switch self {
        case .message(let message): "m:\(message.id)"
        case .pending(let pending): "p:\(pending.randomId)"
        }
    }
}

/// One conversation (channel, DM or a thread's replies): history paged by `seq`, live socket
/// messages and edits, agent typing, optimistic sends keyed by `randomId`, read receipts.
@MainActor
@Observable
final class ConversationStore {
    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    let channelId: String
    let kind: ConversationKind
    var title: String
    /// For a thread's replies: the root message (typing lines for the thread are keyed by it).
    let threadParentMessageId: String?

    private(set) var phase: Phase = .idle
    /// Ascending by `seq`.
    private(set) var messages: [Message] = [] {
        didSet { messageIndexById = nil }
    }
    @ObservationIgnored private var messageIndexById: [String: Int]?
    private(set) var pending: [PendingSend] = [] {
        didSet {
            if pending != oldValue { onPendingChange?(oldValue, pending) }
            guard !uploads.isEmpty else { return }
            let held = Set(pending.map(\.randomId))
            uploads = uploads.filter { held.contains($0.key) }
        }
    }
    /// Files not all uploaded yet, by `randomId`: the row is sent only once they are.
    @ObservationIgnored private var uploads: [String: any PendingUploads] = [:]
    /// The rows not sent yet changed (before, now): the workspace saves them (`DraftStore`).
    @ObservationIgnored var onPendingChange: (([PendingSend], [PendingSend]) -> Void)?
    /// The server took a message and says its agent will not see it now (stopped, stuck).
    @ObservationIgnored var onDeliveryWarning: (() -> Void)?
    /// A row is on its way to the server.
    var isSending: Bool { pending.contains { $0.state == .sending } }
    /// The `randomId`s of the messages sent from this store: their rows keep the pending row's
    /// identity once the server's copy replaces it (`ChatTimeline.entries`), so the row turns
    /// sent in place instead of being swapped for a new one.
    private(set) var localSendIds: Set<String> = []
    /// Threads under this conversation's messages, by parent message id.
    private(set) var threads: [String: ThreadInfo] = [:]
    private(set) var hasOlder = false
    private(set) var isLoadingOlder = false
    /// Loaded from the oldest message (`LoadStart.oldest`, the task page): newer pages follow
    /// as the list is scrolled down (`loadNewer`). Detached from the live tail until the last.
    private(set) var hasNewer = false
    private(set) var isLoadingNewer = false
    /// The plan hides older history (`historyLimited`); `hiddenHistory` says how much.
    private(set) var historyLimited = false
    private(set) var hiddenHistory: HiddenHistory?
    /// A jump (Activity → message) loaded a window away from the newest messages; live messages
    /// are not appended until `jumpToLatest()`.
    private(set) var isDetached = false
    private(set) var focusMessageId: String?
    /// Others' messages that arrived while detached: not in `messages` until the tail is loaded.
    private(set) var missedWhileDetached = 0
    /// Agents about to post here, in the order their calls started.
    private(set) var typingAgentIds: [String] = []
    /// Read point when the conversation opened: the "new messages" divider goes after it.
    private(set) var unreadMarkerSeq: Int64?
    private(set) var lastReadSeq: Int64?
    var errorMessage: String?

    /// The conversation is on screen: live messages do not count as unread and are read.
    var isVisible = false {
        didSet {
            if isVisible && !oldValue {
                markReadFailures = 0
                scheduleMarkRead()
            }
        }
    }

    /// A channel this person has not joined, opened from Browse: shown read-only, never marked
    /// read. Joining turns it off (and reads what is on screen).
    var isPreview = false {
        didSet {
            if !isPreview && oldValue { scheduleMarkRead() }
        }
    }

    @ObservationIgnored let currentUserId: String
    @ObservationIgnored private let api: RaftAPI
    @ObservationIgnored private let preferences: AppPreferences
    @ObservationIgnored var pageSize = ConversationStore.debugPageSize ?? 50
    @ObservationIgnored var catchUpPageSize = 100
    /// Debug (LVK spike): `RAFT_PAGE_SIZE=N` pages history N at a time, to page a small channel.
    nonisolated static var debugPageSize: Int? {
        #if DEBUG
        ProcessInfo.processInfo.environment["RAFT_PAGE_SIZE"].flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
        #else
        nil
        #endif
    }
    @ObservationIgnored var now: () -> Date = { Date() }
    #if DEBUG
    /// `RAFT_QCARD_FIXTURES=1`: sample question cards kept at the end of this channel (#all),
    /// on this device only (`QuestionCardFixtures`).
    @ObservationIgnored var debugFixtures: [Message] = []
    #endif
    /// Called after a read receipt was accepted (`channelId`, `seq`).
    @ObservationIgnored var onRead: ((String, Int64) -> Void)?
    /// The workspace's, shared with its other read / unread writes.
    @ObservationIgnored var readWrites = ReadWriteQueue()
    @ObservationIgnored let markReadCoalescer = Coalescer(delay: .seconds(1))
    @ObservationIgnored private var typingEntries: [String: TypingEntry] = [:]
    @ObservationIgnored private var typingPrune: Task<Void, Never>?
    @ObservationIgnored private var updateThrottle = UpdateThrottle()
    @ObservationIgnored private var deferredUpdates: [String: Message] = [:]
    @ObservationIgnored private var markingRead = false
    /// Waits before a read receipt that failed is sent again; then it waits for the next message or
    /// visit.
    @ObservationIgnored var markReadRetryDelays: [Duration] = [.seconds(5), .seconds(20), .seconds(60)]
    @ObservationIgnored private var markReadFailures = 0
    @ObservationIgnored private var markReadRetry: Task<Void, Never>?

    private struct TypingEntry {
        var agentId: String
        var startedAt: Date
        var deadline: Date
        /// Ended (or expired): staying `typingLinger` for its reply.
        var lingering = false
    }

    init(
        channelId: String,
        kind: ConversationKind,
        title: String,
        threadParentMessageId: String? = nil,
        lastReadSeq: Int64? = nil,
        currentUserId: String,
        api: RaftAPI,
        preferences: AppPreferences
    ) {
        self.channelId = channelId
        self.kind = kind
        self.title = title
        self.threadParentMessageId = threadParentMessageId
        self.lastReadSeq = lastReadSeq
        unreadMarkerSeq = lastReadSeq
        self.currentUserId = currentUserId
        self.api = api
        self.preferences = preferences
    }

    /// Server messages then this device's pending sends.
    var timeline: [TimelineItem] {
        messages.map(TimelineItem.message) + pending.map(TimelineItem.pending)
    }

    var newestSeq: Int64? { messages.last(where: { $0.seq != nil })?.seq }
    var oldestSeq: Int64? { messages.first(where: { $0.seq != nil })?.seq }

    func message(id: String) -> Message? {
        indexOfMessage(id: id).map { messages[$0] }
    }

    private func indexOfMessage(id: String) -> Int? {
        if let last = messages.last, last.id == id { return messages.count - 1 }
        if let map = messageIndexById { return map[id] }
        var map: [String: Int] = Dictionary(minimumCapacity: messages.count)
        for (idx, msg) in messages.enumerated() { map[msg.id] = idx }
        messageIndexById = map
        return map[id]
    }

    // MARK: Loading

    /// Where a plain open loads from: the newest page (channels, DMs, threads), or the oldest
    /// (the task page: its head over the discussion's first messages, §15.5).
    enum LoadStart: Sendable {
        case newest
        case oldest
    }

    /// The newest page (or with `.oldest` the oldest page), or the window around
    /// `focusMessageId` when it is not in the newest page.
    func start(focusMessageId: String? = nil, from loadStart: LoadStart = .newest) async {
        if loadStart == .oldest, focusMessageId == nil {
            // A held store that already starts at the first message keeps what it has.
            if phase == .loaded, startsAtOldest {
                self.focusMessageId = nil
                return
            }
            await loadOldest()
            return
        }
        if phase == .loaded, focusMessageId == nil {
            // A plain open of a held store: an earlier focus (flashed then) is not shown again.
            self.focusMessageId = nil
            return
        }
        // Already on screen (a held store, live through the socket): no reload, just focus it.
        if phase == .loaded, let focusMessageId, message(id: focusMessageId) != nil {
            self.focusMessageId = focusMessageId
            return
        }
        await loadLatest()
        if let focusMessageId, message(id: focusMessageId) == nil {
            await loadAround(messageId: focusMessageId)
        } else {
            self.focusMessageId = focusMessageId
        }
    }

    func loadLatest() async {
        if messages.isEmpty { phase = .loading }
        do {
            let page = try await api.messages(channelId: channelId, limit: pageSize)
            #if DEBUG
            messages = Self.sorted(keepingCards(page.messages + debugFixtures))
            #else
            messages = Self.sorted(keepingCards(page.messages))
            #endif
            hasOlder = page.messages.count >= pageSize
            hasNewer = false
            historyLimited = page.historyLimited
            hiddenHistory = page.hiddenHistory
            threads = [:]
            absorbThreads(page.threadSummariesByParentMessageId, from: page.messages)
            isDetached = false
            missedWhileDetached = 0
            dropConfirmedPending()
            phase = .loaded
            scheduleMarkRead()
        } catch {
            fail(error)
        }
    }

    /// The oldest page (`after: 0`, oldest first on the live server): detached from the live
    /// tail while newer pages remain (`loadNewer`); live messages wait for them.
    func loadOldest() async {
        if messages.isEmpty { phase = .loading }
        do {
            let page = try await api.messages(channelId: channelId, limit: pageSize, after: 0)
            messages = Self.sorted(keepingCards(page.messages))
            hasOlder = false
            hasNewer = page.messages.count >= pageSize
            historyLimited = page.historyLimited
            hiddenHistory = page.hiddenHistory
            threads = [:]
            absorbThreads(page.threadSummariesByParentMessageId, from: page.messages)
            isDetached = hasNewer
            focusMessageId = nil
            dropConfirmedPending()
            phase = .loaded
            scheduleMarkRead()
        } catch {
            fail(error)
        }
    }

    /// The next page after the newest held (`after`), while loaded from the oldest. The last
    /// one attaches the store to the live tail again, and what came in meanwhile is caught up.
    func loadNewer() async {
        guard hasNewer, !isLoadingNewer, phase == .loaded, let newest = newestSeq else { return }
        isLoadingNewer = true
        do {
            let page = try await api.messages(channelId: channelId, limit: pageSize, after: newest)
            // Another window took its place meanwhile (a jump): this page does not join it.
            guard hasNewer, newestSeq == newest else {
                isLoadingNewer = false
                return
            }
            merge(page.messages)
            absorbThreads(page.threadSummariesByParentMessageId, from: page.messages)
            hasNewer = page.messages.count >= pageSize
            isLoadingNewer = false
            if !hasNewer {
                isDetached = false
                missedWhileDetached = 0
                dropConfirmedPending()
                await catchUp()
                scheduleMarkRead()
            }
        } catch {
            isLoadingNewer = false
            errorMessage = ErrorText.describe(error)
        }
    }

    /// A held store showing a later window (opened as a channel, or after Jump to latest) goes
    /// back to empty, so the task page loads its first messages again (`start(from: .oldest)`)
    /// instead of showing that window under the head first. Pending sends stay.
    func rewindToOldest() {
        guard phase == .loaded, !startsAtOldest else { return }
        messages = []
        threads = [:]
        hasOlder = false
        hasNewer = false
        isDetached = false
        focusMessageId = nil
        phase = .idle
    }

    /// The page opens. A held window that does not reach the newest messages is forgotten, so
    /// that `start` loads those (`keepsWindow`: the page goes to a message, maybe in it). What
    /// was missed before is in the visit's own unread count.
    func beginVisit(keepsWindow: Bool) {
        missedWhileDetached = 0
        guard !keepsWindow, phase == .loaded, isDetached else { return }
        messages = []
        threads = [:]
        hasOlder = false
        hasNewer = false
        isDetached = false
        focusMessageId = nil
        phase = .idle
    }

    /// The held messages start at the first one, and newer ones follow by `loadNewer` or live
    /// (not a jump's window, whose newer messages only Jump to latest brings).
    private var startsAtOldest: Bool { !hasOlder && (!isDetached || hasNewer) }

    /// The window around one message (`messages/context`), detached from the live tail when
    /// newer messages exist.
    func loadAround(messageId: String) async {
        do {
            let page = try await api.messageContext(messageId: messageId, channelId: channelId)
            messages = Self.sorted(keepingCards(page.messages))
            hasOlder = page.hasOlder
            hasNewer = false
            historyLimited = page.historyLimited
            absorbThreads(page.threadSummariesByParentMessageId, from: page.messages)
            isDetached = page.hasNewer
            missedWhileDetached = 0
            focusMessageId = messageId
            phase = .loaded
        } catch {
            fail(error)
        }
    }

    /// The window that starts at the first unread message (`seq`: the read point), with a few
    /// messages before it. It joins what is held when the two meet; otherwise it replaces it, and
    /// the newer pages follow by `loadNewer` as the list is scrolled down.
    ///
    /// `newestAtEntry`: what is held after it arrived during the visit. `willReplace` runs right
    /// before the messages change. False when nothing was loaded (`errorMessage` says why).
    func loadFirstUnread(after seq: Int64, newestAtEntry: Int64?, willReplace: () -> Void) async -> Bool {
        let api = self.api
        let channelId = self.channelId
        let limit = pageSize
        do {
            async let earlier = api.messages(channelId: channelId, limit: FirstUnread.context, before: seq + 1)
            let page = try await api.messages(channelId: channelId, limit: limit, after: seq)
            let before = try await earlier
            guard phase == .loaded, let last = page.messages.compactMap(\.seq).max() else { return false }
            let window = before.messages + page.messages
            let reachesEnd = page.messages.count < limit
            let joins = !isDetached && last >= (oldestSeq ?? .max)
            willReplace()
            if joins {
                merge(window)
            } else {
                if !isDetached, let newestAtEntry {
                    missedWhileDetached = FirstUnread.count(messages, after: newestAtEntry, currentUserId: currentUserId)
                }
                messages = Self.sorted(keepingCards(window))
                threads = [:]
                hasNewer = !reachesEnd
                isDetached = hasNewer
                if !hasNewer { missedWhileDetached = 0 }
            }
            hasOlder = before.messages.count >= FirstUnread.context
            historyLimited = before.historyLimited || page.historyLimited
            if before.hiddenHistory != nil { hiddenHistory = before.hiddenHistory }
            absorbThreads(before.threadSummariesByParentMessageId, from: before.messages)
            absorbThreads(page.threadSummariesByParentMessageId, from: page.messages)
            focusMessageId = nil
            dropConfirmedPending()
            if !joins, reachesEnd {
                await catchUp()
                scheduleMarkRead()
            }
            return true
        } catch {
            errorMessage = ErrorText.describe(error)
            return false
        }
    }

    func jumpToLatest() async {
        focusMessageId = nil
        await loadLatest()
    }

    func loadOlder() async {
        guard hasOlder, !isLoadingOlder, let oldest = oldestSeq else { return }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        do {
            let page = try await api.messages(channelId: channelId, limit: pageSize, before: oldest)
            // Another window took its place meanwhile (a jump): this page does not join it.
            guard oldestSeq == oldest else { return }
            merge(page.messages)
            hasOlder = page.messages.count >= pageSize
            historyLimited = page.historyLimited
            if page.hiddenHistory != nil { hiddenHistory = page.hiddenHistory }
            absorbThreads(page.threadSummariesByParentMessageId, from: page.messages)
        } catch {
            errorMessage = ErrorText.describe(error)
        }
    }

    /// After a reconnect: the messages newer than the newest held (`after`), a few pages at most;
    /// past that the newest page is reloaded.
    func catchUp() async {
        guard phase == .loaded, !isDetached else { return }
        guard let newest = newestSeq else {
            await loadLatest()
            return
        }
        var cursor = newest
        for _ in 0..<5 {
            guard let page = try? await api.messages(channelId: channelId, limit: catchUpPageSize, after: cursor) else { return }
            // Away from the tail meanwhile (a jump): these do not join the window.
            guard !isDetached else { return }
            merge(page.messages)
            absorbThreads(page.threadSummariesByParentMessageId, from: page.messages)
            dropConfirmedPending()
            guard page.messages.count >= catchUpPageSize, let next = newestSeq, next > cursor else {
                scheduleMarkRead()
                return
            }
            cursor = next
        }
        await loadLatest()
    }

    private func fail(_ error: Error) {
        if messages.isEmpty {
            phase = .failed(ErrorText.describe(error))
        } else {
            errorMessage = ErrorText.describe(error)
        }
    }

    // MARK: Live

    /// `message:new` (or a resumed / thread `latestReply` message) for this channel.
    func receive(_ message: Message) {
        guard message.channelId == nil || message.channelId == channelId else { return }
        clearTyping(agentId: message.senderType == "agent" ? message.senderId : nil)
        var message = message
        if let randomId = message.randomId {
            // This device's quote send: its optimistic targets until the server's (§24.5).
            if message.resolvedQuotes == nil, let sent = pending.first(where: { $0.randomId == randomId })?.resolvedQuotes {
                message.resolvedQuotes = sent
            }
            pending.removeAll { $0.randomId == randomId }
        }
        guard !isDetached, phase == .loaded else {
            if isDetached, FirstUnread.counts(message, currentUserId: currentUserId) { missedWhileDetached += 1 }
            return
        }
        merge([message])
        absorbThreads([:], from: [message])
        scheduleMarkRead()
        hydrateQuotes(message.id)
    }

    // MARK: Quote targets (§24.4)

    /// Messages whose `resolvedQuotes` are being fetched: their quote headers are skeletons.
    private(set) var hydratingQuotes: Set<String> = []

    /// How long a quote header waits for its target before it degrades (§24.4).
    static let quoteHydrationLimit: Duration = .seconds(3)

    /// A socket message with a quote and no targets: fetched once
    /// (`GET messages/{id}/resolved-quotes`, the web's `resolvedQuotesHydrationStore`).
    func hydrateQuotes(_ messageId: String) {
        guard let message = message(id: messageId), message.resolvedQuotes == nil,
              message.content.contains(">"),
              QuoteReply.hasRef(message.content), !hydratingQuotes.contains(messageId) else { return }
        hydratingQuotes.insert(messageId)
        let content = message.content
        Task { [weak self] in
            try? await Task.sleep(for: Self.quoteHydrationLimit)
            self?.hydratingQuotes.remove(messageId)
        }
        Task { [weak self, api] in
            let resolved = (try? await api.resolvedQuotes(messageId: messageId)) ?? [:]
            guard let self else { return }
            if let index = self.messages.firstIndex(where: { $0.id == messageId }),
               self.messages[index].content == content, self.messages[index].resolvedQuotes == nil {
                self.messages[index].resolvedQuotes = resolved
            }
            self.hydratingQuotes.remove(messageId)
        }
    }

    /// `message:updated` / `thread:reply_updated`: the new copy replaces the held one (edits,
    /// reactions, retractions — a deleted message keeps its row with `deletedAt`).
    ///
    /// A message whose text keeps changing (a streamed reply) is applied at most 10 times a second
    /// (`UpdateThrottle`); the latest copy waits for its turn, an update of anything else goes at once.
    func applyUpdate(_ message: Message) {
        guard let index = indexOfMessage(id: message.id) else { return }
        let streamed = message.content != messages[index].content && !message.isDeleted
        if streamed, let wait = updateThrottle.admit(message.id, at: now()) {
            let scheduled = deferredUpdates[message.id] != nil
            deferredUpdates[message.id] = message
            guard !scheduled else { return }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard let self, let latest = self.deferredUpdates.removeValue(forKey: message.id) else { return }
                self.applyUpdate(latest)
            }
            return
        }
        deferredUpdates[message.id] = nil
        var updated = message.keepingCard(of: messages[index])
        if updated.channelId == nil { updated.channelId = messages[index].channelId }
        if updated.seq == nil { updated.seq = messages[index].seq }
        if updated.resolvedQuotes == nil, updated.content == messages[index].content {
            updated.resolvedQuotes = messages[index].resolvedQuotes
        }
        messages[index] = updated
        absorbThreads([:], from: [updated])
        hydrateQuotes(updated.id)
    }

    /// A card's new `actionMetadata` (the execute response of a question card this person
    /// answered): applied to the held message at once; the `message:updated` that follows replaces
    /// the whole message as usual. A throttled copy still waiting gets it too, so it cannot bring the
    /// old state back. Returns whether the message is held here.
    @discardableResult
    func applyActionMetadata(messageId: String, metadata: JSONValue) -> Bool {
        if deferredUpdates[messageId] != nil { deferredUpdates[messageId]?.actionMetadata = metadata }
        guard let index = indexOfMessage(id: messageId) else { return false }
        messages[index].actionMetadata = metadata
        return true
    }

    /// `thread:updated`: the reply count under a parent held here; the newest reply when this
    /// store is that thread.
    func applyThreadUpdate(_ update: ThreadUpdate) {
        if message(id: update.parentMessageId) != nil {
            var info = threads[update.parentMessageId] ?? ThreadInfo(replyCount: 0)
            info.threadChannelId = update.threadChannelId ?? info.threadChannelId
            info.replyCount = update.replyCount
            info.lastReplyAt = update.lastReplyAt ?? info.lastReplyAt
            info.unreadCount = update.unreadCount ?? info.unreadCount
            if let reply = update.latestReply, !info.latestReplies.contains(where: { $0.messageId == reply.id }) {
                info.latestReplies = Array((info.latestReplies + [ThreadReplyPreview(reply)]).suffix(2))
            }
            threads[update.parentMessageId] = info
        }
        if kind == .thread, update.threadChannelId == channelId, let reply = update.latestReply {
            receive(reply)
        }
    }

    // MARK: Agent typing

    /// `agent:typing`: a channel line (`parentMessageId` nil) here, or this thread's line.
    func applyTyping(_ typing: AgentTyping) {
        let matches: Bool
        if let parent = typing.parentMessageId {
            matches = parent == threadParentMessageId
        } else {
            matches = kind != .thread && typing.channelId == channelId
        }
        guard matches else { return }
        let key = "\(typing.agentId)\u{0}\(typing.callId)"
        let current = now()
        if typing.isStart {
            let startedAt = typingEntries[key]?.startedAt ?? current
            typingEntries[key] = TypingEntry(agentId: typing.agentId, startedAt: startedAt, deadline: typing.deadline(now: current))
        } else if let entry = typingEntries[key] {
            // The reply usually follows the end of its call: the line stays a moment for it to
            // take its place (`TypingHandoff`), unless another call of the agent still shows it.
            if typingEntries.contains(where: { $0.key != key && $0.value.agentId == entry.agentId }) {
                typingEntries[key] = nil
            } else {
                typingEntries[key]?.deadline = min(entry.deadline, current.addingTimeInterval(Self.typingLinger))
                typingEntries[key]?.lingering = true
            }
        }
        publishTyping()
    }

    /// How long an ended typing line stays for the reply to replace it.
    static let typingLinger: TimeInterval = 2

    /// Drops lines past their deadline. A line that expired without its end (the agent's last
    /// keep-alive was a while before its reply) stays `typingLinger` too, like an ended one: else
    /// the row went a moment before the reply and the reply came in as a new row (live, Luke).
    func pruneTyping() {
        let current = now()
        for (key, entry) in typingEntries where entry.deadline <= current && !entry.lingering {
            typingEntries[key]?.deadline = current.addingTimeInterval(Self.typingLinger)
            typingEntries[key]?.lingering = true
        }
        typingEntries = typingEntries.filter { $0.value.deadline > current }
        publishTyping()
    }

    private func clearTyping(agentId: String?) {
        guard let agentId else { return }
        let before = typingEntries.count
        typingEntries = typingEntries.filter { $0.value.agentId != agentId }
        if typingEntries.count != before { publishTyping() }
    }

    private func publishTyping() {
        var seen = Set<String>()
        let ordered = typingEntries.values.sorted { $0.startedAt < $1.startedAt }.map(\.agentId)
        let next = ordered.filter { seen.insert($0).inserted }
        if next != typingAgentIds { typingAgentIds = next }
        typingPrune?.cancel()
        guard let earliest = typingEntries.values.map(\.deadline).min() else { return }
        let wait = max(0.05, earliest.timeIntervalSince(now()))
        typingPrune = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.pruneTyping()
        }
    }

    // MARK: Sending

    /// Optimistic send: a pending row at once, replaced by the server's copy (matched by
    /// `randomId`, from the answer or `message:new`, whichever lands first).
    func send(_ text: String, mentions: [MessageMention] = [], attachmentIds: [String] = [], attachmentNames: [String] = [], asTask: Bool = false) async {
        guard let randomId = enqueue(text, mentions: mentions, hasAttachments: !attachmentIds.isEmpty, attachmentNames: attachmentNames, asTask: asTask) else { return }
        await deliver(randomId, attachmentIds: attachmentIds)
    }

    /// The pending row alone, synchronously (the screen calls this on the tap, before any
    /// upload or network wait); `deliver` sends it. Nil when nothing is to be sent.
    @discardableResult
    func enqueue(_ text: String, mentions: [MessageMention] = [], hasAttachments: Bool = false, attachmentNames: [String] = [], attachments: [MessageAttachment] = [], asTask: Bool = false, randomId: String? = nil, createdAt: Date? = nil, quote: ComposerQuote? = nil, resolvedQuotes: [String: ResolvedQuote]? = nil) -> String? {
        guard !preferences.readOnly else {
            errorMessage = StoreError.readOnly.errorDescription
            return nil
        }
        var content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // §24.5: the quote goes first, in the web's format; the reply may be empty.
        let artifacts = quote?.sendArtifacts(body: content)
        if let artifacts { content = artifacts.content }
        guard !content.isEmpty || hasAttachments else { return nil }
        guard content.count <= SendMessageBody.maxContentLength else {
            errorMessage = "That message is too long."
            return nil
        }
        let item = PendingSend(
            randomId: randomId ?? Self.makeRandomId(),
            channelId: channelId,
            content: content,
            mentions: mentions,
            state: .sending,
            createdAt: createdAt ?? now(),
            attachmentNames: attachmentNames,
            attachments: attachments,
            asTask: asTask,
            resolvedQuotes: artifacts?.resolved ?? resolvedQuotes
        )
        pending.append(item)
        localSendIds.insert(item.randomId)
        return item.randomId
    }

    /// Sends an enqueued row with its uploaded files (ids known only after the uploads).
    func deliver(_ randomId: String, attachmentIds: [String]) async {
        guard let index = pending.firstIndex(where: { $0.randomId == randomId }) else { return }
        pending[index].attachmentIds = attachmentIds
        if pending[index].content.isEmpty && attachmentIds.isEmpty {
            // Only files, and none is up: the row stays, failed.
            pending[index].state = .failed(Self.uploadFailedText)
            return
        }
        await deliver(randomId)
    }

    static var uploadFailedText: String { L10n.t("thread_composer_attachment_upload_failed", "Upload failed") }

    /// Sends an enqueued row once all its files are up. When one is not, nothing is sent: the
    /// row turns failed with its text and files, and `retry` uploads what is missing first.
    func deliver(_ randomId: String, uploads files: any PendingUploads) async {
        guard pending.contains(where: { $0.randomId == randomId }) else { return }
        uploads[randomId] = files
        await uploadAndDeliver(randomId, files: files, retryingFailed: false)
    }

    private func uploadAndDeliver(_ randomId: String, files: any PendingUploads, retryingFailed: Bool) async {
        let result = await files.finish(retryingFailed: retryingFailed)
        guard let index = pending.firstIndex(where: { $0.randomId == randomId }) else { return }
        switch result {
        case .uploaded(let ids):
            uploads[randomId] = nil
            await deliver(randomId, attachmentIds: ids)
        case .failed(let reason):
            pending[index].state = .failed(reason.isEmpty ? Self.uploadFailedText : reason)
        }
    }

    /// Sends a failed message again with the same `randomId`.
    func retry(_ randomId: String) async {
        guard !preferences.readOnly else {
            errorMessage = StoreError.readOnly.errorDescription
            return
        }
        guard let index = pending.firstIndex(where: { $0.randomId == randomId }), case .failed = pending[index].state else { return }
        pending[index].state = .sending
        if let files = uploads[randomId] {
            await uploadAndDeliver(randomId, files: files, retryingFailed: true)
        } else {
            await deliver(randomId)
        }
    }

    /// Deletes a row the server does not have; what is returned puts it back (`restore`).
    @discardableResult
    func discard(_ randomId: String) -> UnsentMessage? {
        guard let index = pending.firstIndex(where: { $0.randomId == randomId }) else { return nil }
        let removed = UnsentMessage(item: pending[index], files: uploads[randomId])
        pending.remove(at: index)
        return removed
    }

    /// Puts back a deleted row, or one saved before the app closed: in its order, still failed.
    /// Nothing is sent. Not one the server turned out to have.
    func restore(_ message: UnsentMessage) {
        let item = message.item
        guard !pending.contains(where: { $0.randomId == item.randomId }),
              !messages.contains(where: { $0.randomId == item.randomId }) else { return }
        localSendIds.insert(item.randomId)
        let index = pending.firstIndex { $0.createdAt > item.createdAt } ?? pending.endIndex
        pending.insert(item, at: index)
        uploads[item.randomId] = message.files
    }

    private func deliver(_ randomId: String) async {
        guard let item = pending.first(where: { $0.randomId == randomId }) else { return }
        let body = SendMessageBody(
            channelId: item.channelId,
            content: Self.wireContent(item.content, attachmentCount: item.attachmentIds.count),
            attachmentIds: item.attachmentIds,
            asTask: item.asTask,
            randomId: item.randomId,
            mentions: item.mentions.isEmpty ? nil : item.mentions
        )
        do {
            let result = try await api.sendMessage(body)
            if result.deliveryWarnings != nil { onDeliveryWarning?() }
            // Detached (a jump, or the task page before its newer pages): the newest page first,
            // the row staying until the server's copy takes its place on it.
            if isDetached { await jumpToLatest() }
            pending.removeAll { $0.randomId == randomId }
            if phase == .loaded { merge([result.message]) }
        } catch {
            if let index = pending.firstIndex(where: { $0.randomId == randomId }) {
                pending[index].state = .failed(ErrorText.describe(error))
            }
        }
    }

    /// The `content` sent for a row. The server refuses a blank one (`content_required`, also
    /// for a message that only carries files), so files alone go as "[1 attachment]" /
    /// "[2 attachments]" ("[1 个附件]"), the body the web client sends
    /// (`message.composer.attachmentsOnlyBody`).
    static func wireContent(_ content: String, attachmentCount: Int) -> String {
        guard content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, attachmentCount > 0 else { return content }
        return L10n.f("ios_attachments_only_body", "[%1$d attachments]", attachmentCount)
    }

    /// Whether `content` is only the body sent for files alone (`wireContent` here, the web's
    /// `message.composer.attachmentsOnlyBody`: "[1 attachment]", "[2 attachments]",
    /// "[2 个附件]") for a message that has that many files. Rows don't show it: the files follow
    /// the name row.
    nonisolated static func isAttachmentsOnlyBody(_ content: String, attachmentCount: Int) -> Bool {
        attachmentCount > 0 && PlainText.attachmentsOnlyCount(content) == attachmentCount
    }

    /// The server's copy arrived (page or event): its pending row goes.
    private func dropConfirmedPending() {
        let confirmed = Set(messages.compactMap(\.randomId))
        pending.removeAll { confirmed.contains($0.randomId) }
    }

    static func makeRandomId() -> String { "ios-\(UUID().uuidString.lowercased())" }

    // MARK: Reactions

    /// Adds the reaction, or removes it when this person already reacted with it. The new
    /// counts arrive with `message:updated`.
    func toggleReaction(_ emoji: String, on messageId: String) async {
        guard !preferences.readOnly else {
            errorMessage = StoreError.readOnly.errorDescription
            return
        }
        let reacted = message(id: messageId)?.reactions.contains { $0.emoji == emoji && $0.reactorIds.contains(currentUserId) } ?? false
        do {
            if reacted {
                try await api.removeReaction(messageId: messageId, emoji: emoji)
            } else {
                try await api.addReaction(messageId: messageId, emoji: emoji)
            }
        } catch {
            errorMessage = ErrorText.describe(error)
        }
    }

    // MARK: Read receipts

    func scheduleMarkRead() {
        guard isVisible, !isPreview, !preferences.readOnly else { return }
        markReadCoalescer.schedule { [weak self] in await self?.markReadIfNeeded() }
    }

    /// `POST channels/{id}/read { seq }` up to the newest message, when visible, attached to the
    /// live tail and not read-only.
    func markReadIfNeeded() async {
        guard isVisible, !isPreview, !preferences.readOnly, !isDetached, !markingRead else { return }
        guard let newest = newestSeq, newest > (lastReadSeq ?? 0) else { return }
        markingRead = true
        markReadRetry?.cancel()
        let api = self.api
        let channelId = self.channelId
        let ticket = readWrites.ask(channelId, read: true)
        do {
            let landed: Bool? = try await readWrites.run(ticket) {
                try await api.markRead(channelId: channelId, seq: newest)
                return true
            }
            markingRead = false
            markReadFailures = 0
            // Marked unread since: it stays so until the next message or visit.
            guard landed != nil else { return }
            lastReadSeq = newest
            onRead?(channelId, newest)
            // A message that came in meanwhile (the write can wait a while when the server is busy)
            // found this one running and was not read.
            if let latest = newestSeq, latest > newest { scheduleMarkRead() }
        } catch {
            markingRead = false
            retryMarkReadLater()
        }
    }

    private func retryMarkReadLater() {
        guard markReadFailures < markReadRetryDelays.count else { return }
        let delay = markReadRetryDelays[markReadFailures]
        markReadFailures += 1
        markReadRetry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.scheduleMarkRead()
        }
    }

    #if DEBUG
    /// Preview gallery: a conversation state without a server round trip.
    func debugSeed(phase: Phase, messages: [Message], pending: [PendingSend] = [], hasOlder: Bool = false, loadingOlder: Bool = false, typingAgentIds: [String] = [], threads: [String: ThreadSummary] = [:]) {
        self.phase = phase
        self.messages = Self.sorted(messages)
        self.pending = pending
        self.hasOlder = hasOlder
        isLoadingOlder = loadingOlder
        self.typingAgentIds = typingAgentIds
        absorbThreads(threads, from: messages)
    }
    #endif

    // MARK: Helpers

    /// A page read again: a card held here that wins over the page's copy stays
    /// (`Message.keepingCard`: a question card's rule, or an action card's).
    private func keepingCards(_ incoming: [Message]) -> [Message] {
        guard messages.contains(where: { $0.actionMetadata != nil }) else { return incoming }
        let held = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        return incoming.map { $0.keepingCard(of: held[$0.id]) }
    }

    private func merge(_ incoming: [Message]) {
        guard !incoming.isEmpty else { return }
        // O(1) fast path for the common live message:new append at the tail.
        if incoming.count == 1, let only = incoming.first,
           only.channelId == nil || only.channelId == channelId {
            if let existingIdx = indexOfMessage(id: only.id) {
                let held = messages[existingIdx]
                var updated = only.keepingCard(of: held)
                if updated.resolvedQuotes == nil, held.content == updated.content {
                    updated.resolvedQuotes = held.resolvedQuotes
                }
                if updated.seq == held.seq {
                    messages[existingIdx] = updated
                    return
                }
            } else if let seq = only.seq,
                      let last = messages.last,
                      let lastSeq = last.seq,
                      seq > lastSeq {
                messages.append(only)
                return
            } else if messages.isEmpty {
                messages.append(only)
                return
            }
        }
        var byId = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        for message in incoming where message.channelId == nil || message.channelId == channelId {
            var message = message.keepingCard(of: byId[message.id])
            // A socket copy (no quote targets) after the page's or the send's: the targets stay.
            if message.resolvedQuotes == nil, let held = byId[message.id], held.content == message.content {
                message.resolvedQuotes = held.resolvedQuotes
            }
            byId[message.id] = message
        }
        messages = Self.sorted(Array(byId.values))
    }

    private func absorbThreads(_ summaries: [String: ThreadSummary], from messages: [Message]) {
        for (parentId, summary) in summaries {
            threads[parentId] = ThreadInfo(
                threadChannelId: summary.threadChannelId,
                replyCount: summary.replyCount,
                lastReplyAt: summary.lastReplyAt,
                unreadCount: summary.unreadCount,
                latestReplies: summary.latestReplies,
                followed: summary.followed
            )
        }
        for message in messages {
            if let summary = message.threadSummary, threads[message.id] == nil {
                threads[message.id] = ThreadInfo(
                    threadChannelId: summary.threadChannelId,
                    replyCount: summary.replyCount,
                    unreadCount: summary.unreadCount
                )
            }
        }
    }

    /// By `seq`, then creation time, then id (rows without a seq go last).
    static func sorted(_ messages: [Message]) -> [Message] {
        messages.sorted { lhs, rhs in
            switch (lhs.seq, rhs.seq) {
            case let (left?, right?) where left != right: return left < right
            case (.some, nil): return true
            case (nil, .some): return false
            default: return (lhs.createdAt ?? "", lhs.id) < (rhs.createdAt ?? "", rhs.id)
            }
        }
    }
}
