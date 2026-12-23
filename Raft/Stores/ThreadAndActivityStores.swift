import Foundation
import Observation

/// A thread: its parent message and the replies (a thread is a channel of type `thread`; replies
/// load and send like any conversation). A thread with no reply has no channel yet: it is created
/// (`POST channels/{parent}/threads`) by the first reply, never by opening.
@MainActor
@Observable
final class ThreadStore {
    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    let parentChannelId: String
    let parentMessageId: String
    let title: String
    private(set) var phase: Phase = .idle
    private(set) var parent: Message?
    private(set) var threadChannelId: String?
    /// Nil until the thread exists.
    private(set) var replies: ConversationStore?
    /// The thread's page is in front (`ThreadView`). The replies follow it, also when the thread is
    /// created later, by a first reply whose files took a while.
    @ObservationIgnored var isOnScreen = false {
        didSet { replies?.isVisible = isOnScreen }
    }
    private(set) var replyCount: Int?
    private(set) var isCreatingThread = false
    /// Replies sent before the thread exists, shown at once while it is created.
    private(set) var pendingBeforeThread: [PendingSend] = [] {
        didSet { if pendingBeforeThread != oldValue { onPendingChange?(oldValue, pendingBeforeThread) } }
    }
    /// Those changed (before, now): the workspace saves them (`DraftStore`).
    @ObservationIgnored var onPendingChange: (([PendingSend], [PendingSend]) -> Void)?
    /// A reply is on its way to the server.
    var isSending: Bool { pendingBeforeThread.contains { $0.state == .sending } || replies?.isSending == true }
    /// Files of those replies that are not all uploaded, by `randomId` (`ConversationStore.deliver(_:uploads:)`).
    @ObservationIgnored private var uploadsBeforeThread: [String: any PendingUploads] = [:]
    @ObservationIgnored private var creating: Task<String?, Never>?
    /// This person follows the thread (nil until known).
    private(set) var isFollowing: Bool?
    var errorMessage: String?

    @ObservationIgnored private let api: RaftAPI
    @ObservationIgnored private let preferences: AppPreferences
    /// The reply to open at; taken by `start()`.
    @ObservationIgnored private var focusMessageId: String?
    /// Builds the replies store (the workspace registers it for live events).
    @ObservationIgnored private let makeReplies: @MainActor (_ threadChannelId: String, _ parentMessageId: String) -> ConversationStore?
    @ObservationIgnored var joiner: (any RealtimeChannelJoining)?
    @ObservationIgnored private var joinedChannelId: String?

    init(
        ref: ThreadRef,
        api: RaftAPI,
        preferences: AppPreferences,
        makeReplies: @escaping @MainActor (String, String) -> ConversationStore?
    ) {
        parentChannelId = ref.parentChannelId
        parentMessageId = ref.parentMessageId
        title = ref.title
        parent = ref.parent
        // The parent's own count until the thread's summary comes (shown with the parent while
        // the replies load, `ThreadView`).
        replyCount = ref.parent?.threadSummary?.replyCount
        threadChannelId = ref.threadChannelId
        focusMessageId = ref.focusMessageId
        self.api = api
        self.preferences = preferences
        self.makeReplies = makeReplies
    }

    /// Loads the parent when not given, finds the thread channel, loads the newest replies and
    /// joins the thread's socket room (replies under a public parent are broadcast there).
    func start() async {
        guard phase != .loaded else {
            // Held from an earlier visit: at the reply it is opened for now, if any.
            let focus = focusMessageId
            focusMessageId = nil
            await replies?.start(focusMessageId: focus)
            return
        }
        phase = .loading
        let api = self.api
        let parentChannelId = self.parentChannelId
        let parentMessageId = self.parentMessageId
        // Run parent lookup and thread summary concurrently when parent isn't already known.
        let summaryTask = Task { try? await api.threadSummaries(channelId: parentChannelId, parentMessageIds: [parentMessageId]) }
        if parent == nil {
            do {
                let context = try await api.messageContext(messageId: parentMessageId, channelId: parentChannelId)
                parent = context.messages.first { $0.id == parentMessageId }
            } catch {
                summaryTask.cancel()
                phase = .failed(ErrorText.describe(error))
                return
            }
        }
        if threadChannelId == nil {
            threadChannelId = parent?.threadSummary?.threadChannelId
        }
        // If we already know the threadChannelId, start loading replies & joining concurrently with summary!
        if let knownChannelId = threadChannelId, let store = attachReplies(knownChannelId) {
            let focus = focusMessageId
            focusMessageId = nil
            async let repliesLoad: Void = store.start(focusMessageId: focus)
            async let roomJoin: Void = join(knownChannelId)
            let summaries = await summaryTask.value
            if let summary = summaries?[parentMessageId] {
                replyCount = summary.replyCount
                isFollowing = summary.followed
            }
            _ = await (repliesLoad, roomJoin)
            phase = .loaded
            return
        }
        let summaries = await summaryTask.value
        if let summary = summaries?[parentMessageId] {
            threadChannelId = threadChannelId ?? summary.threadChannelId
            replyCount = summary.replyCount
            isFollowing = summary.followed
        }
        if let threadChannelId, let store = attachReplies(threadChannelId) {
            let focus = focusMessageId
            focusMessageId = nil
            async let repliesLoad: Void = store.start(focusMessageId: focus)
            async let roomJoin: Void = join(threadChannelId)
            _ = await (repliesLoad, roomJoin)
        }
        phase = .loaded
    }

    /// Opening at a reply (a search result, an activity row): until `start()` has taken it.
    var opensAtReply: Bool { focusMessageId != nil }

    /// Opened again while held: at `messageId` when one is given (a search result, 29c).
    func reopen(at messageId: String?) {
        if let messageId { focusMessageId = messageId }
    }

    func stop() async {
        isOnScreen = false
        if let joinedChannelId, let joiner {
            await joiner.leaveChannel(joinedChannelId)
        }
        joinedChannelId = nil
    }

    /// Follow / unfollow (`POST channels/threads/follow|unfollow`), optimistic.
    func setFollowing(_ follow: Bool) async {
        guard !preferences.readOnly else {
            errorMessage = StoreError.readOnly.errorDescription
            return
        }
        let previous = isFollowing
        isFollowing = follow
        do {
            try await api.setThreadFollow(parentMessageId: parentMessageId, follow: follow)
        } catch {
            isFollowing = previous
            errorMessage = ErrorText.describe(error)
        }
    }

    /// Sends a reply; the first one creates the thread.
    func sendReply(_ text: String, mentions: [MessageMention] = [], attachmentIds: [String] = [], attachmentNames: [String] = []) async {
        guard let randomId = enqueueReply(text, mentions: mentions, hasAttachments: !attachmentIds.isEmpty, attachmentNames: attachmentNames) else { return }
        await deliverReply(randomId, attachmentIds: attachmentIds)
    }

    /// The reply's pending row, synchronously (on the tap). Before the thread exists it is held
    /// here (`pendingBeforeThread`); once the thread is created it moves, same `randomId`, into
    /// the replies store, which matches the server's copy to it.
    @discardableResult
    func enqueueReply(_ text: String, mentions: [MessageMention] = [], hasAttachments: Bool = false, attachmentNames: [String] = [], attachments: [MessageAttachment] = [], quote: ComposerQuote? = nil) -> String? {
        guard !preferences.readOnly else {
            errorMessage = StoreError.readOnly.errorDescription
            return nil
        }
        if let replies {
            return replies.enqueue(text, mentions: mentions, hasAttachments: hasAttachments, attachmentNames: attachmentNames, attachments: attachments, quote: quote)
        }
        var content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // §24.5: the quote first, in the web's format.
        let artifacts = quote?.sendArtifacts(body: content)
        if let artifacts { content = artifacts.content }
        guard !content.isEmpty || hasAttachments else { return nil }
        guard content.count <= SendMessageBody.maxContentLength else {
            errorMessage = "That message is too long."
            return nil
        }
        let item = PendingSend(
            randomId: ConversationStore.makeRandomId(),
            channelId: parentChannelId,
            content: content,
            mentions: mentions,
            state: .sending,
            createdAt: Date(),
            attachmentNames: attachmentNames,
            attachments: attachments,
            resolvedQuotes: artifacts?.resolved
        )
        pendingBeforeThread.append(item)
        return item.randomId
    }

    /// Sends the enqueued reply once all its files are up; until then nothing is created or sent.
    func deliverReply(_ randomId: String, uploads: any PendingUploads) async {
        if pendingBeforeThread.contains(where: { $0.randomId == randomId }) {
            uploadsBeforeThread[randomId] = uploads
            await uploadBeforeThread(randomId, uploads: uploads, retryingFailed: false)
        } else if let replies {
            await replies.deliver(randomId, uploads: uploads)
            noteReplied(randomId)
        }
    }

    private func uploadBeforeThread(_ randomId: String, uploads: any PendingUploads, retryingFailed: Bool) async {
        let result = await uploads.finish(retryingFailed: retryingFailed)
        guard let index = pendingBeforeThread.firstIndex(where: { $0.randomId == randomId }) else { return }
        switch result {
        case .uploaded(let ids):
            uploadsBeforeThread[randomId] = nil
            await deliverReply(randomId, attachmentIds: ids)
        case .failed(let reason):
            pendingBeforeThread[index].state = .failed(reason.isEmpty ? ConversationStore.uploadFailedText : reason)
        }
    }

    /// Creates the thread when needed, then sends the enqueued reply.
    func deliverReply(_ randomId: String, attachmentIds: [String]) async {
        if pendingBeforeThread.contains(where: { $0.randomId == randomId }) {
            let failure = await ensureThread()
            guard let index = pendingBeforeThread.firstIndex(where: { $0.randomId == randomId }) else { return }
            guard failure == nil, let replies else {
                // The row turns failed (tap to retry), as a failed send does.
                pendingBeforeThread[index].attachmentIds = attachmentIds
                pendingBeforeThread[index].state = .failed(failure ?? "")
                return
            }
            // Same turn: the row leaves this list and joins the replies store, no flicker.
            let item = pendingBeforeThread.remove(at: index)
            replies.enqueue(
                item.content,
                mentions: item.mentions,
                hasAttachments: !item.attachmentNames.isEmpty || !attachmentIds.isEmpty,
                attachmentNames: item.attachmentNames,
                attachments: item.attachments,
                randomId: item.randomId,
                createdAt: item.createdAt,
                resolvedQuotes: item.resolvedQuotes
            )
        }
        guard let replies else { return }
        await replies.deliver(randomId, attachmentIds: attachmentIds)
        noteReplied(randomId)
    }

    /// Replying follows the thread on the server. A brand-new thread has no summary yet (`nil`),
    /// so it is set whenever it is not already on.
    private func noteReplied(_ randomId: String) {
        guard let replies else { return }
        if !replies.pending.contains(where: { $0.randomId == randomId }), isFollowing != true {
            isFollowing = true
        }
    }

    /// A first reply whose thread could not be created: try again (same `randomId`).
    func retryBeforeThread(_ randomId: String) async {
        guard !preferences.readOnly else {
            errorMessage = StoreError.readOnly.errorDescription
            return
        }
        guard let index = pendingBeforeThread.firstIndex(where: { $0.randomId == randomId }), case .failed = pendingBeforeThread[index].state else { return }
        pendingBeforeThread[index].state = .sending
        if let uploads = uploadsBeforeThread[randomId] {
            await uploadBeforeThread(randomId, uploads: uploads, retryingFailed: true)
        } else {
            await deliverReply(randomId, attachmentIds: pendingBeforeThread[index].attachmentIds)
        }
    }

    @discardableResult
    func discardBeforeThread(_ randomId: String) -> UnsentMessage? {
        guard let index = pendingBeforeThread.firstIndex(where: { $0.randomId == randomId }) else { return nil }
        let removed = UnsentMessage(item: pendingBeforeThread[index], files: uploadsBeforeThread[randomId])
        pendingBeforeThread.remove(at: index)
        uploadsBeforeThread[randomId] = nil
        return removed
    }

    /// As `ConversationStore.restore`, for a reply whose thread did not exist.
    func restoreBeforeThread(_ message: UnsentMessage) {
        let item = message.item
        guard !pendingBeforeThread.contains(where: { $0.randomId == item.randomId }) else { return }
        let index = pendingBeforeThread.firstIndex { $0.createdAt > item.createdAt } ?? pendingBeforeThread.endIndex
        pendingBeforeThread.insert(item, at: index)
        uploadsBeforeThread[item.randomId] = message.files
    }

    /// One `POST channels/{parent}/threads` however many replies wait for it. Nil when the
    /// thread exists, else why it could not be created.
    private func ensureThread() async -> String? {
        if replies != nil { return nil }
        if let creating { return await creating.value }
        let task = Task { @MainActor [weak self] () -> String? in
            guard let self else { return "" }
            isCreatingThread = true
            defer { isCreatingThread = false }
            do {
                let created = try await api.createThread(channelId: parentChannelId, parentMessageId: parentMessageId)
                threadChannelId = created.threadChannelId
                await attachReplies(created.threadChannelId)?.loadLatest()
                await join(created.threadChannelId)
                return replies != nil ? nil : ""
            } catch {
                return ErrorText.describe(error)
            }
        }
        creating = task
        let failure = await task.value
        creating = nil
        return failure
    }

    // MARK: Live

    /// `thread:updated` for this parent: the count, and the thread channel when another person's
    /// reply created it while this screen was open.
    func applyThreadUpdate(_ update: ThreadUpdate) {
        guard update.parentMessageId == parentMessageId else { return }
        replyCount = update.replyCount
        if replies == nil, let id = update.threadChannelId, let store = attachReplies(id) {
            threadChannelId = id
            Task { [weak self] in
                await store.loadLatest()
                await self?.join(id)
            }
        }
    }

    /// `message:updated` of the parent.
    func applyParentUpdate(_ message: Message) {
        guard message.id == parentMessageId else { return }
        parent = message.keepingCard(of: parent)
    }

    /// The parent's new card metadata (`ConversationStore.applyActionMetadata`).
    func applyParentActionMetadata(messageId: String, metadata: JSONValue) {
        guard messageId == parentMessageId, parent != nil else { return }
        parent?.actionMetadata = metadata
    }

    #if DEBUG
    func debugSeed(parent: Message, replies: ConversationStore?, following: Bool? = true) {
        self.parent = parent
        self.replies = replies
        if isOnScreen { replies?.isVisible = true }
        isFollowing = following
        replyCount = replies?.messages.count
        threadChannelId = replies?.channelId
        phase = .loaded
    }
    #endif

    @discardableResult
    private func attachReplies(_ threadChannelId: String) -> ConversationStore? {
        if let replies, replies.channelId == threadChannelId { return replies }
        guard let store = makeReplies(threadChannelId, parentMessageId) else { return nil }
        replies = store
        if isOnScreen { store.isVisible = true }
        return store
    }

    private func join(_ channelId: String) async {
        guard joinedChannelId != channelId, let joiner else { return }
        await joiner.joinChannel(channelId)
        joinedChannelId = channelId
    }
}

/// Activity: the server's Inbox rows (mentions, followed-thread replies, unread channels and
/// DMs), refreshed on `activity:changed` and live messages, read state applied in place.
@MainActor
@Observable
final class ActivityStore {
    enum Filter: String, CaseIterable, Identifiable, Sendable {
        case all
        case mentions
        case unread

        var id: String { rawValue }
    }

    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    private(set) var filter: Filter = .all
    private(set) var phase: Phase = .idle
    private(set) var items: [InboxItem] = []
    /// Visible rows respecting `isArtifactsEnabled`.
    var visibleItems: [InboxItem] { items }
    var isArtifactsEnabled: Bool = false {
        didSet {
            if isArtifactsEnabled != oldValue {
                syncVisibleItems()
            }
        }
    }
    private(set) var hasMore = false
    private(set) var isLoadingMore = false
    private(set) var totalUnreadCount: Int?
    var errorMessage: String?

    @ObservationIgnored let currentUserId: String
    @ObservationIgnored private let api: RaftAPI
    @ObservationIgnored private var rawItems: [InboxItem] = []
    @ObservationIgnored var pageSize = 30
    @ObservationIgnored let refreshCoalescer = Coalescer(delay: .seconds(3))
    @ObservationIgnored private var loadGeneration = 0
    /// Reads elsewhere without a count that this list cannot settle: re-read twice more, later.
    @ObservationIgnored let awaitedReads = AwaitedReads(delays: [.seconds(10), .seconds(30)])
    @ObservationIgnored var now: () -> Date = { Date() }

    /// A row read (or made unread) here, by row id: how it was set and the row's latest activity
    /// then. The inbox can answer with the old state for a while after the write (the card came
    /// back unread on the reload that followed Mark as read, until a manual refresh), so a page
    /// that still disagrees is corrected, unless the row has newer activity (that is real) or
    /// `localStateHold` has passed. Dropped once the server agrees.
    struct LocalState: Equatable {
        var read: Bool
        var activitySeq: Int64?
        var activityAt: String?
        var since: Date
    }
    @ObservationIgnored private(set) var localStates: [String: LocalState] = [:]
    static let localStateHold: TimeInterval = 60

    /// What a local change replaced, to put back if the write fails.
    struct Undo {
        fileprivate var rows: [(index: Int, item: InboxItem)]
        fileprivate var states: [String: LocalState?]
        fileprivate var totalUnreadCount: Int?
    }

    init(api: RaftAPI, currentUserId: String) {
        self.api = api
        self.currentUserId = currentUserId
    }

    /// Rows with something unread (the tab badge).
    var unreadRowCount: Int { items.filter { $0.unreadCount > 0 }.count }

    func setFilter(_ value: Filter) async {
        guard value != filter else { return }
        filter = value
        rawItems = []
        items = []
        hasMore = false
        await load()
    }

    func load() async {
        loadGeneration += 1
        let generation = loadGeneration
        if rawItems.isEmpty { phase = .loading }
        do {
            let page = try await api.inbox(filter: filter.rawValue, limit: pageSize, offset: 0)
            guard generation == loadGeneration else { return }
            rawItems = reconciled(page.items)
            syncVisibleItems()
            hasMore = page.hasMore
            totalUnreadCount = page.totalUnreadCount
            phase = .loaded
            errorMessage = nil
            // A row that is not in the page has nothing left to correct.
            noteAnswer { scopeId, version in
                guard let row = page.items.first(where: { $0.scopeChannelId == scopeId }) else { return true }
                return (row.readStateVersion ?? 0) >= version
            }
        } catch {
            guard generation == loadGeneration else { return }
            if rawItems.isEmpty {
                phase = .failed(ErrorText.describe(error))
            } else {
                errorMessage = ErrorText.describe(error)
            }
            noteAnswer { _, _ in false }
        }
    }

    private func noteAnswer(_ isCurrent: (String, Int64) -> Bool) {
        awaitedReads.answered(ask: { [weak self] in await self?.load() }, isCurrent: isCurrent)
    }

    func loadMore() async {
        guard hasMore, !isLoadingMore, phase == .loaded else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let generation = loadGeneration
        do {
            let page = try await api.inbox(filter: filter.rawValue, limit: pageSize, offset: rawItems.count)
            guard generation == loadGeneration else { return }
            let known = Set(rawItems.map(\.id))
            rawItems += reconciled(page.items.filter { !known.contains($0.id) })
            syncVisibleItems()
            hasMore = page.hasMore
        } catch {
            errorMessage = ErrorText.describe(error)
        }
    }

    // MARK: Local read state

    /// Mark as read / unread on one row, at once: it loses (or gets) its unread look, the tab's
    /// dot follows, and under Unread a read row leaves the list. `undo(_:)` puts it back.
    @discardableResult
    func markLocally(_ item: InboxItem, read: Bool) -> Undo {
        var undo = Undo(rows: [], states: [:], totalUnreadCount: totalUnreadCount)
        undo.states[item.id] = .some(localStates[item.id])
        localStates[item.id] = LocalState(read: read, activitySeq: item.latestActivitySeq, activityAt: item.activityAt, since: now())
        if let index = rawItems.firstIndex(where: { $0.id == item.id }) {
            let held = rawItems[index]
            undo.rows.append((index, held))
            if read, let total = totalUnreadCount { totalUnreadCount = max(total - held.unreadCount, 0) }
            if let changed = Self.applying(read: read, to: held, filter: filter) {
                rawItems[index] = changed
            } else {
                rawItems.remove(at: index)
            }
            syncVisibleItems()
        }
        return undo
    }

    /// Removes one row locally (e.g. unfollowing an Artifact from Activity); `undo(_:)` puts it back.
    @discardableResult
    func removeLocally(_ item: InboxItem) -> Undo {
        var undo = Undo(rows: [], states: [:], totalUnreadCount: totalUnreadCount)
        if let index = rawItems.firstIndex(where: { $0.id == item.id }) {
            let held = rawItems.remove(at: index)
            undo.rows.append((index, held))
            if let total = totalUnreadCount { totalUnreadCount = max(total - held.unreadCount, 0) }
            syncVisibleItems()
        }
        return undo
    }

    /// Mark all read, at once: every row read (Unread empties).
    @discardableResult
    func markAllLocally() -> Undo {
        var undo = Undo(rows: [], states: [:], totalUnreadCount: totalUnreadCount)
        let stamp = now()
        for (index, item) in rawItems.enumerated() where item.unreadCount > 0 || item.hasMention {
            undo.rows.append((index, item))
            undo.states[item.id] = .some(localStates[item.id])
            localStates[item.id] = LocalState(read: true, activitySeq: item.latestActivitySeq, activityAt: item.activityAt, since: stamp)
        }
        rawItems = rawItems.compactMap { Self.applying(read: true, to: $0, filter: filter) }
        syncVisibleItems()
        totalUnreadCount = 0
        return undo
    }

    /// The write failed: the rows as they were (back in their places), and their local states.
    func undo(_ undo: Undo) {
        for (id, state) in undo.states {
            localStates[id] = state
        }
        for (index, original) in undo.rows {
            if let current = rawItems.firstIndex(where: { $0.id == original.id }) {
                rawItems[current] = original
            } else {
                rawItems.insert(original, at: min(index, rawItems.count))
            }
        }
        syncVisibleItems()
        totalUnreadCount = undo.totalUnreadCount
    }

    private func syncVisibleItems() {
        if isArtifactsEnabled {
            items = rawItems
        } else {
            items = rawItems.filter { !$0.isArtifactObject }
        }
    }

    /// `item` read or unread; nil when it leaves the list (read, under Unread).
    private static func applying(read: Bool, to item: InboxItem, filter: Filter) -> InboxItem? {
        var item = item
        if read {
            if filter == .unread { return nil }
            item.unreadCount = 0
            item.hasMention = false
        } else {
            item.unreadCount = max(item.unreadCount, 1)
        }
        return item
    }

    /// A page from the server with this device's recent read changes kept (`LocalState`).
    private func reconciled(_ page: [InboxItem]) -> [InboxItem] {
        guard !localStates.isEmpty else { return page }
        let stamp = now()
        return page.compactMap { item in
            guard let state = localStates[item.id] else { return item }
            var newer = (item.latestActivitySeq ?? 0) > (state.activitySeq ?? 0)
            if let at = item.activityAt, let then = state.activityAt,
               let date = RaftDate.parse(at), let before = RaftDate.parse(then), date > before {
                newer = true
            }
            let agrees = state.read ? item.unreadCount == 0 : item.unreadCount > 0
            if newer || agrees || stamp.timeIntervalSince(state.since) > Self.localStateHold {
                localStates[item.id] = nil
                return item
            }
            return Self.applying(read: state.read, to: item, filter: filter)
        }
    }

    /// Re-reads the first page soon (coalesced); only once Activity has been loaded.
    func scheduleRefresh() {
        guard phase == .loaded else { return }
        refreshCoalescer.schedule { [weak self] in await self?.load() }
    }

    /// A live message from someone else changes some row (its unread, a mention, a reply).
    func noteMessage(_ message: Message) {
        guard !(message.senderType == "user" && message.senderId == currentUserId) else { return }
        scheduleRefresh()
    }

    /// The conversation was read here up to `seq` (`ConversationStore.onRead`): its row is read when
    /// that covers it, else the server is asked what is left.
    func noteLocallyRead(scopeId: String, seq: Int64) {
        let rows = rawItems.filter { $0.scopeChannelId == scopeId && ($0.unreadCount > 0 || $0.hasMention) }
        for row in rows {
            if row.isCovered(byReadThrough: seq) {
                markLocally(row, read: true)
            } else {
                scheduleRefresh()
            }
        }
    }

    /// `read_state:updated`: rows about that scope take the new count. Without one, a read past
    /// the row's latest activity leaves nothing unread; any other may have stopped part way, so the
    /// count stays until the re-read.
    func applyReadState(_ update: ReadStateUpdate) {
        var changed = false
        var needsReread = false
        for index in rawItems.indices where rawItems[index].scopeChannelId == update.scopeId {
            if let incoming = update.readStateVersion, let held = rawItems[index].readStateVersion, incoming <= held { continue }
            rawItems[index].readStateVersion = update.readStateVersion ?? rawItems[index].readStateVersion
            let row = rawItems[index]
            let held = row.unreadCount
            var count = held
            var isKnown = true
            if let unread = update.unreadCount {
                count = unread
            } else if update.markedUnread == true {
                count = max(1, held)
                needsReread = true
            } else if let read = update.maxReadSeq, row.isCovered(byReadThrough: read) {
                count = 0
            } else {
                isKnown = false
                needsReread = true
            }
            if isKnown {
                awaitedReads.settle(update.scopeId)
                // An inbox answer computed before this read does not bring the count back.
                if count == 0 {
                    localStates[row.id] = LocalState(read: true, activitySeq: row.latestActivitySeq, activityAt: row.activityAt, since: now())
                } else if localStates[row.id]?.read == true {
                    localStates[row.id] = nil
                }
            } else {
                awaitedReads.expect(update.scopeId, version: update.readStateVersion)
            }
            if count > 0 && row.hasMention { needsReread = true }
            if let total = totalUnreadCount { totalUnreadCount = max(total + count - held, 0) }
            rawItems[index].unreadCount = count
            if count == 0 { rawItems[index].hasMention = false }
            changed = true
        }
        if changed { syncVisibleItems() }
        if needsReread { scheduleRefresh() }
    }

    #if DEBUG
    func debugSeed(phase: Phase, items: [InboxItem], filter: Filter = .all) {
        self.phase = phase
        self.rawItems = items
        self.filter = filter
        syncVisibleItems()
    }
    #endif

    /// Where a row leads: the conversation at its first mention / unread / latest message, the
    /// thread, a task's page, or an Artifact viewer (when Artifacts are enabled).
    func route(for item: InboxItem) -> AppRoute? {
        if item.isArtifactObject {
            guard isArtifactsEnabled, let objectId = item.artifactObjectId else { return nil }
            let verb = item.latestEvent?.kind.lowercased() ?? ""
            let opensComments = item.objectTarget?.panel?.lowercased() == "comments"
                || verb.contains("comment")
                || verb.contains("mention")
                || verb.contains("review")
                || verb.contains("resolved")
                || verb.contains("reopened")
            let panel: ArtifactViewerPanel? = opensComments
                ? .comments
                : item.objectTarget?.panel.flatMap(ArtifactViewerPanel.init(rawValue:))
            let commentId = opensComments ? (item.objectTarget?.commentId ?? item.latestEvent?.commentId) : nil
            let version = item.objectTarget?.version ?? item.latestEvent?.version
            let titleHint = item.artifactSummary?.title ?? (item.title.isEmpty ? nil : item.title)
            return .artifactViewer(ArtifactViewerRequest(
                id: objectId,
                version: version,
                panel: panel,
                commentId: commentId,
                initialCard: item.artifactSummary,
                titleHint: titleHint
            ))
        }

        let focus = item.firstMentionMessageId ?? item.firstUnreadMessageId ?? item.latestMessageId
        switch item.kind {
        case "channel", "dm":
            guard let channelId = item.channelId else { return nil }
            return .conversation(ConversationRef(
                channelId: channelId,
                title: item.channelName ?? "",
                kind: item.kind == "dm" ? .directMessage : .channel,
                focusMessageId: focus
            ))
        case "thread":
            guard let parentChannelId = item.parentChannelId, let parentMessageId = item.parentMessageId else { return nil }
            return .thread(ThreadRef(
                parentChannelId: parentChannelId,
                parentMessageId: parentMessageId,
                threadChannelId: item.threadChannelId,
                title: item.parentChannelName ?? "",
                focusMessageId: focus
            ))
        case "task":
            // The task page (§15.8-4), found by its channel and number.
            if let number = item.taskNumber, let channelId = item.parentChannelId {
                return .task(TaskRef(
                    channelId: channelId,
                    number: number,
                    conversationChannelId: item.threadChannelId,
                    channelName: item.parentChannelName
                ))
            }
            // Without a number: the task's own conversation, where its status notices are posted.
            guard let conversationId = item.threadChannelId else { return nil }
            return .conversation(ConversationRef(
                channelId: conversationId,
                title: item.parentChannelName ?? "",
                kind: .task,
                focusMessageId: focus,
                subtitle: item.taskSubtitle
            ))
        default:
            return nil
        }
    }
}

extension InboxItem {
    /// Canonical artifact object ID for an Artifact Activity row.
    var artifactObjectId: String? {
        guard isArtifactObject else { return nil }
        let raw = objectTarget?.id ?? objectId ?? artifactSummary?.id
        guard let raw, !raw.isEmpty else { return nil }
        return ArtifactLinks.canonicalizeId(raw) ?? raw
    }

    /// "#1 Fix the login" for a task row.
    var taskSubtitle: String? {
        guard kind == "task" else { return nil }
        let title = PlainText.preview(taskTitle)
        switch (taskNumber, title.isEmpty) {
        case (let number?, false): return "#\(number) \(title)"
        case (let number?, true): return "#\(number)"
        case (nil, false): return title
        case (nil, true): return nil
        }
    }
}
