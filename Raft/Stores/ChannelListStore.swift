import Foundation
import Observation

/// A row of the Home list: a channel or a direct message, with its unread state.
struct HomeRow: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case channel
        case directMessage
    }

    /// Home ordering: mentions first, then unread, then everything else.
    enum Priority: Int, Comparable, Sendable {
        case mention = 0
        case unread = 1
        case quiet = 2

        static func < (lhs: Priority, rhs: Priority) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    var id: String
    var kind: Kind
    var title: String
    /// `channel`, `private`, `joint`, `dm`, ... as the server sends it.
    var channelType: String
    /// DMs: `user` or `agent`.
    var peerType: String?
    var avatarURL: String?
    /// DMs: the last message's text and sender.
    var preview: String?
    var previewSender: String?
    var unreadCount: Int
    var hasMention: Bool
    /// Unread replies in followed threads under this conversation.
    var threadUnreadCount: Int
    var threadHasMention: Bool
    /// Activity muted: its unread alone does not lift it to the top.
    var isMuted: Bool
    var lastActivity: Date?
    var maxReadSeq: Int64?
    /// A DM with yourself.
    var isSelf = false
    /// Marked unread with nothing to count (`POST channels/{id}/unread` → `markedUnread`, no
    /// number): the row shows a dot without a number.
    var markedUnread = false

    /// Anything unread (counted, thread replies, or marked): its Read / Unread action reads.
    var hasUnread: Bool { unreadCount > 0 || threadUnreadCount > 0 || hasMention || markedUnread }

    /// What the row shows: a DM with yourself says so ("XIN (you)"). `title` stays the plain
    /// name (order, identifiers, the avatar's initials).
    var displayTitle: String { isSelf ? L10n.withYouSuffix(title) : title }

    var priority: Priority {
        if hasMention || threadHasMention { return .mention }
        if (unreadCount > 0 && !isMuted) || threadUnreadCount > 0 { return .unread }
        return .quiet
    }

    var conversationKind: ConversationKind { kind == .channel ? .channel : .directMessage }

    /// Mentions, then unread, then the most recent activity, then the title.
    static func homeOrder(_ lhs: HomeRow, _ rhs: HomeRow) -> Bool {
        if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
        switch (lhs.lastActivity, rhs.lastActivity) {
        case let (left?, right?) where left != right: return left > right
        case (.some, nil): return true
        case (nil, .some): return false
        default: break
        }
        return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
    }
}

/// Unread state of one conversation scope (channel, DM or thread).
struct ScopeUnread: Hashable, Sendable {
    var unreadCount: Int = 0
    var hasMention = false
    var readStateVersion: Int64?
    var maxReadSeq: Int64?
    /// Marked unread here or elsewhere with no count (a dot); cleared by any read.
    var markedUnread = false
}

/// Home: the selected server's channels and DMs with unread and mention counts, kept fresh by
/// socket events (`message:new`, `read_state:*`, `channel:updated`, `dm:new`) between REST reads
/// (`channels`, `channels/dm`, `channels/unread?summary=1`).
@MainActor
@Observable
final class ChannelListStore {
    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    /// Counts the times a conversation was marked read as a whole here (not by opening it): its
    /// open page takes its unread pill away.
    private(set) var readAllMarks: [String: Int] = [:]
    private(set) var channels: [Channel] = [] {
        didSet { invalidateChannelDerived() }
    }
    private(set) var directMessages: [DirectMessageChannel] = [] {
        didSet { invalidateDMDerived() }
    }
    private(set) var unread: [String: ScopeUnread] = [:] {
        didSet { invalidateRowDerived() }
    }
    private(set) var threadUnread: [String: UnreadSummary.ThreadUnread] = [:] {
        didSet { invalidateRowDerived() }
    }
    private(set) var lastLoadedAt: Date?
    /// The unread summary failed or came back stale; counts may lag.
    private(set) var unreadIsStale = false
    /// Member counts read from `channels/{id}/members` (list rows do not carry one).
    private(set) var memberCounts: [String: Int] = [:]
    /// True while showing hydrated disk-cached rows before the first live load completes.
    private(set) var isShowingCachedData = false

    @ObservationIgnored private var cachedChannelRows: [HomeRow]?
    @ObservationIgnored private var cachedDMRows: [HomeRow]?
    @ObservationIgnored private var cachedAllRows: [HomeRow]?
    @ObservationIgnored private var cachedMentionCount: Int?
    @ObservationIgnored private var cachedAttentionCount: Int?
    @ObservationIgnored private var cachedChannelsById: [String: Channel]?
    @ObservationIgnored private var cachedDMsById: [String: DirectMessageChannel]?
    @ObservationIgnored private var cachedDMsByPeer: [String: DirectMessageChannel]?
    @ObservationIgnored private var memberSlotWaiters: [CheckedContinuation<Void, Never>] = []

    private func invalidateChannelDerived() {
        cachedChannelRows = nil
        cachedAllRows = nil
        cachedMentionCount = nil
        cachedAttentionCount = nil
        cachedChannelsById = nil
    }

    private func invalidateDMDerived() {
        cachedDMRows = nil
        cachedAllRows = nil
        cachedMentionCount = nil
        cachedAttentionCount = nil
        cachedDMsById = nil
        cachedDMsByPeer = nil
    }

    private func invalidateRowDerived() {
        cachedChannelRows = nil
        cachedDMRows = nil
        cachedAllRows = nil
        cachedMentionCount = nil
        cachedAttentionCount = nil
    }

    @ObservationIgnored let serverId: String
    @ObservationIgnored let currentUserId: String
    @ObservationIgnored let accountId: String?
    @ObservationIgnored private let api: RaftAPI
    @ObservationIgnored private let cache: HomeListCache?
    @ObservationIgnored let unreadRefresh = Coalescer(delay: .seconds(2))
    @ObservationIgnored let dmRefresh = Coalescer(delay: .milliseconds(300))
    @ObservationIgnored private var refreshing = false
    /// The newest message seq known (live, or from the unread summary), by conversation: a read at or
    /// past it is whole.
    @ObservationIgnored private var newestSeqs: [String: Int64] = [:]
    /// Reads elsewhere without a count that this list cannot settle: asked for three times more.
    @ObservationIgnored let awaitedReads = AwaitedReads(delays: [.seconds(5), .seconds(15), .seconds(30)])
    @ObservationIgnored private var countingMembers: Set<String> = []
    @ObservationIgnored private var membersInFlight = 0

    init(
        api: RaftAPI,
        serverId: String,
        currentUserId: String,
        accountId: String? = nil,
        cache: HomeListCache? = nil
    ) {
        self.api = api
        self.serverId = serverId
        self.currentUserId = currentUserId
        self.accountId = accountId
        self.cache = cache
        if let cache, let accountId, !accountId.isEmpty,
           let snapshot = cache.load(accountId: accountId, serverId: serverId),
           (!snapshot.channels.isEmpty || !snapshot.directMessages.isEmpty) {
            channels = snapshot.channels
            directMessages = snapshot.directMessages
            seedReadVersions()
            phase = .loaded
            lastLoadedAt = snapshot.savedAt
            isShowingCachedData = true
        }
    }

    // MARK: Rows

    private var channelsById: [String: Channel] {
        _ = channels.count
        if let cached = cachedChannelsById { return cached }
        var map: [String: Channel] = Dictionary(minimumCapacity: channels.count)
        for ch in channels where map[ch.id] == nil { map[ch.id] = ch }
        cachedChannelsById = map
        return map
    }

    private var dmsById: [String: DirectMessageChannel] {
        _ = directMessages.count
        if let cached = cachedDMsById { return cached }
        var map: [String: DirectMessageChannel] = Dictionary(minimumCapacity: directMessages.count)
        for dm in directMessages where map[dm.id] == nil { map[dm.id] = dm }
        cachedDMsById = map
        return map
    }

    private var dmsByPeer: [String: DirectMessageChannel] {
        _ = directMessages.count
        if let cached = cachedDMsByPeer { return cached }
        var map: [String: DirectMessageChannel] = Dictionary(minimumCapacity: directMessages.count)
        for dm in directMessages where dm.type == "dm" && !dm.peerId.isEmpty {
            let key = "\(dm.peerType ?? "")\u{0}\(dm.peerId)"
            if map[key] == nil { map[key] = dm }
        }
        cachedDMsByPeer = map
        return map
    }

    /// Channels and DMs together, mentions first, then unread, then recent.
    var rows: [HomeRow] {
        _ = (channels.count, directMessages.count, unread.count, threadUnread.count)
        if let cached = cachedAllRows { return cached }
        let built = (channelRows + directMessageRows).sorted(by: HomeRow.homeOrder)
        cachedAllRows = built
        return built
    }

    /// Joined, unarchived channels in Home order.
    var channelRows: [HomeRow] {
        _ = (channels.count, unread.count, threadUnread.count)
        if let cached = cachedChannelRows { return cached }
        let built = channels
            .filter { $0.joined && !$0.isArchived && $0.type != "dm" && $0.type != "thread" }
            .map(row(for:))
            .sorted(by: HomeRow.homeOrder)
        cachedChannelRows = built
        return built
    }

    var directMessageRows: [HomeRow] {
        _ = (directMessages.count, unread.count, threadUnread.count)
        if let cached = cachedDMRows { return cached }
        let built = directMessages.map(row(for:)).sorted(by: HomeRow.homeOrder)
        cachedDMRows = built
        return built
    }

    /// Conversations with a mention (channel or its threads).
    var mentionCount: Int {
        _ = (channels.count, directMessages.count, unread.count, threadUnread.count)
        if let cached = cachedMentionCount { return cached }
        var count = 0
        for ch in channels where ch.joined && !ch.isArchived && ch.type != "dm" && ch.type != "thread" {
            if (unread[ch.id]?.hasMention ?? false) || (threadUnread[ch.id]?.hasMention ?? false) { count += 1 }
        }
        for dm in directMessages {
            if (unread[dm.id]?.hasMention ?? false) || (threadUnread[dm.id]?.hasMention ?? false) { count += 1 }
        }
        cachedMentionCount = count
        return count
    }

    /// Conversations that need attention (mention or unread).
    var attentionCount: Int {
        _ = (channels.count, directMessages.count, unread.count, threadUnread.count)
        if let cached = cachedAttentionCount { return cached }
        var count = 0
        for ch in channels where ch.joined && !ch.isArchived && ch.type != "dm" && ch.type != "thread" {
            let scope = unread[ch.id]
            let threads = threadUnread[ch.id]
            let hasMention = (scope?.hasMention ?? false) || (threads?.hasMention ?? false)
            let hasUnread = ((scope?.unreadCount ?? 0) > 0 && !ch.activityMuted) || (threads?.count ?? 0) > 0
            if hasMention || hasUnread { count += 1 }
        }
        for dm in directMessages {
            let scope = unread[dm.id]
            let threads = threadUnread[dm.id]
            let hasMention = (scope?.hasMention ?? false) || (threads?.hasMention ?? false)
            let hasUnread = ((scope?.unreadCount ?? 0) > 0 && !dm.activityMuted) || (threads?.count ?? 0) > 0
            if hasMention || hasUnread { count += 1 }
        }
        cachedAttentionCount = count
        return count
    }

    func row(id: String) -> HomeRow? {
        if let channel = channelsById[id] { return row(for: channel) }
        if let dm = dmsById[id] { return row(for: dm) }
        return nil
    }

    func directMessage(id: String) -> DirectMessageChannel? { dmsById[id] }

    func isDirectMessage(_ id: String) -> Bool { dmsById[id] != nil }

    /// Home's DM with this peer (`user` or `agent`), if the list holds one (the old app's
    /// `existingDirectMessageWith`).
    func existingDirectMessage(peerType: String, peerId: String) -> DirectMessageChannel? {
        guard !peerId.isEmpty else { return nil }
        return dmsByPeer["\(peerType)\u{0}\(peerId)"]
    }

    /// A DM just opened here (`POST channels/dm`): put on top of the list now, without a reload.
    func insertDirectMessage(_ dm: DirectMessageChannel) {
        var row = dm
        if row.lastMessageAt == nil { row.lastMessageAt = RaftJSON.isoFormatter.string(from: Date()) }
        directMessages.removeAll { $0.id == row.id }
        directMessages.insert(row, at: 0)
        seed(row.id, version: row.readStateVersion, maxReadSeq: row.maxReadSeq)
    }

    private func row(for channel: Channel) -> HomeRow {
        let scope = unread[channel.id] ?? ScopeUnread()
        let threads = threadUnread[channel.id]
        return HomeRow(
            id: channel.id,
            kind: .channel,
            title: channel.name,
            channelType: channel.type,
            peerType: nil,
            avatarURL: nil,
            preview: nil,
            previewSender: nil,
            unreadCount: scope.unreadCount,
            hasMention: scope.hasMention,
            threadUnreadCount: threads?.count ?? 0,
            threadHasMention: threads?.hasMention ?? false,
            isMuted: channel.activityMuted,
            lastActivity: RaftDate.parse(channel.lastMessageAt),
            maxReadSeq: scope.maxReadSeq ?? channel.maxReadSeq,
            markedUnread: scope.markedUnread && scope.unreadCount == 0
        )
    }

    private func row(for dm: DirectMessageChannel) -> HomeRow {
        let scope = unread[dm.id] ?? ScopeUnread()
        let threads = threadUnread[dm.id]
        return HomeRow(
            id: dm.id,
            kind: .directMessage,
            title: dm.peerVisibleName,
            channelType: dm.type,
            peerType: dm.peerType,
            avatarURL: dm.peerAvatarUrl,
            preview: dm.lastMessagePreview,
            previewSender: dm.lastMessageSenderName,
            unreadCount: scope.unreadCount,
            hasMention: scope.hasMention,
            threadUnreadCount: threads?.count ?? 0,
            threadHasMention: threads?.hasMention ?? false,
            isMuted: dm.activityMuted,
            lastActivity: RaftDate.parse(dm.lastMessageAt),
            maxReadSeq: scope.maxReadSeq ?? dm.maxReadSeq,
            isSelf: dm.isSelf(currentUserId: currentUserId),
            markedUnread: scope.markedUnread && scope.unreadCount == 0
        )
    }

    // MARK: Loading

    /// Channels, DMs and the unread summary in parallel. The lists are required; a failed unread
    /// read leaves the previous counts (marked stale).
    func load() async {
        if channels.isEmpty && directMessages.isEmpty { phase = .loading }
        let api = self.api
        async let channelsResult = captureResult { try await api.channels() }
        async let dmsResult = captureResult { try await api.directMessages() }
        async let unreadResult = captureResult { try await api.unreadSummary() }
        let (loadedChannels, loadedDMs, loadedUnread) = await (channelsResult, dmsResult, unreadResult)

        switch (loadedChannels, loadedDMs) {
        case (.success(let channels), .success(let dms)):
            self.channels = channels
            self.directMessages = dms.dms
            seedReadVersions()
            phase = .loaded
            lastLoadedAt = Date()
            isShowingCachedData = false
            persistCache()
        case (.failure(let error), _), (_, .failure(let error)):
            if channels.isEmpty && directMessages.isEmpty {
                phase = .failed(ErrorText.describe(error))
            }
        }
        switch loadedUnread {
        case .success(let summary): applySummary(summary)
        case .failure: noteSummaryFailed()
        }
    }

    private func noteSummaryFailed() {
        unreadIsStale = true
        noteAnswer { _, _ in false }
    }

    private func noteAnswer(_ isCurrent: (String, Int64) -> Bool) {
        awaitedReads.answered(ask: { [weak self] in await self?.refreshUnread() }, isCurrent: isCurrent)
    }

    /// `load()` unless one is running (pull to refresh, reconnect).
    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        await load()
    }

    func refreshUnread() async {
        do {
            applySummary(try await api.unreadSummary())
        } catch {
            noteSummaryFailed()
        }
    }

    func scheduleUnreadRefresh() {
        unreadRefresh.schedule { [weak self] in await self?.refreshUnread() }
    }

    func refreshDirectMessages() async {
        guard let list = try? await api.directMessages() else { return }
        directMessages = list.dms
        seedReadVersions()
        persistCache()
    }

    private func persistCache() {
        guard let cache, let accountId, !accountId.isEmpty else { return }
        let snapshot = HomeListSnapshot(channels: channels, directMessages: directMessages, savedAt: Date())
        let serverId = self.serverId
        Task.detached(priority: .utility) {
            cache.save(snapshot, accountId: accountId, serverId: serverId)
        }
    }

    func scheduleDirectMessageRefresh() {
        dmRefresh.schedule { [weak self] in await self?.refreshDirectMessages() }
    }

    private func applySummary(_ summary: UnreadSummary) {
        var next: [String: ScopeUnread] = [:]
        for (scopeId, entry) in summary.channels {
            if let seq = entry.readState?["latestActivity"]?["seq"]?.int64Value { noteNewest(scopeId, seq) }
            if let held = unread[scopeId], let heldVersion = held.readStateVersion,
               let version = entry.readState?["readStateVersion"]?.int64Value, version < heldVersion {
                // Computed before a read this list already knows about.
                next[scopeId] = held
                continue
            }
            var scope = ScopeUnread(unreadCount: entry.unreadCount, hasMention: entry.hasMention)
            scope.markedUnread = unread[scopeId]?.markedUnread ?? false
            scope.readStateVersion = entry.readState?["readStateVersion"]?.int64Value ?? unread[scopeId]?.readStateVersion
            scope.maxReadSeq = entry.readState?["maxReadSeq"]?.int64Value ?? unread[scopeId]?.maxReadSeq
            next[scopeId] = scope
        }
        // Scopes the summary leaves out are read.
        for (scopeId, scope) in unread where next[scopeId] == nil {
            next[scopeId] = ScopeUnread(readStateVersion: scope.readStateVersion, maxReadSeq: scope.maxReadSeq, markedUnread: scope.markedUnread)
        }
        unread = next
        threadUnread = summary.threadUnread
        unreadIsStale = summary.stale
        noteAnswer { scopeId, version in
            // Scopes left out are read.
            guard let entry = summary.channels[scopeId] else { return true }
            return (entry.readState?["readStateVersion"]?.int64Value ?? 0) >= version
        }
    }

    private func noteNewest(_ channelId: String, _ seq: Int64) {
        newestSeqs[channelId] = max(newestSeqs[channelId] ?? 0, seq)
    }

    private func seedReadVersions() {
        for channel in channels {
            seed(channel.id, version: channel.readStateVersion, maxReadSeq: channel.maxReadSeq)
        }
        for dm in directMessages {
            seed(dm.id, version: dm.readStateVersion, maxReadSeq: dm.maxReadSeq)
        }
    }

    private func seed(_ id: String, version: Int64?, maxReadSeq: Int64?) {
        var scope = unread[id] ?? ScopeUnread()
        if let version, version > (scope.readStateVersion ?? -1) {
            scope.readStateVersion = version
            scope.maxReadSeq = maxReadSeq
        } else if scope.maxReadSeq == nil {
            scope.maxReadSeq = maxReadSeq
        }
        unread[id] = scope
    }

    #if DEBUG
    /// Preview gallery: a list state without a server round trip.
    func debugSetUnread(_ id: String, _ value: ScopeUnread) { unread[id] = value }

    func debugSeed(phase: Phase, channels: [Channel] = [], directMessages: [DirectMessageChannel] = [], unread: [String: ScopeUnread] = [:], threadUnread: [String: UnreadSummary.ThreadUnread] = [:]) {
        self.phase = phase
        self.channels = channels
        self.directMessages = directMessages
        self.unread = unread
        self.threadUnread = threadUnread
        lastLoadedAt = Date()
    }
    #endif

    // MARK: Live updates

    /// `message:new` (or a resumed message). `viewing`: the conversation is on screen, so its
    /// unread does not grow.
    func noteMessage(_ message: Message, viewing: Bool) {
        guard let channelId = message.channelId else { return }
        if message.isThreadReply {
            // Thread unread is per followed thread; the summary knows which ones count.
            scheduleUnreadRefresh()
            return
        }
        if let seq = message.seq { noteNewest(channelId, seq) }
        let mine = message.senderType == "user" && message.senderId == currentUserId
        if let index = channels.firstIndex(where: { $0.id == channelId }) {
            if let createdAt = message.createdAt { channels[index].lastMessageAt = createdAt }
        } else if let index = directMessages.firstIndex(where: { $0.id == channelId }) {
            if let createdAt = message.createdAt { directMessages[index].lastMessageAt = createdAt }
            directMessages[index].lastMessagePreview = message.content
            directMessages[index].lastMessageSenderName = message.senderName
        } else {
            // A conversation the list does not hold yet: a new DM, or a channel just joined.
            scheduleDirectMessageRefresh()
            return
        }
        guard !mine, !message.isDeleted, message.messageType != "system" else { return }
        var scope = unread[channelId] ?? ScopeUnread()
        if let seq = message.seq, let read = scope.maxReadSeq, seq <= read { return }
        if viewing { return }
        scope.unreadCount += 1
        if message.mentionsUser(currentUserId) { scope.hasMention = true }
        unread[channelId] = scope
    }

    /// `read_state:updated` / `_bulk`: version-gated (an older version than the one held is
    /// dropped, as the web's `consumeReadStateUpdate`).
    func applyReadState(_ update: ReadStateUpdate) {
        if let serverId = update.serverId, serverId != self.serverId { return }
        var scope = unread[update.scopeId] ?? ScopeUnread()
        if let incoming = update.readStateVersion, let held = scope.readStateVersion, incoming <= held { return }
        scope.readStateVersion = update.readStateVersion ?? scope.readStateVersion
        scope.maxReadSeq = update.maxReadSeq ?? scope.maxReadSeq
        let known = channels.contains { $0.id == update.scopeId } || directMessages.contains { $0.id == update.scopeId }
        if let count = update.unreadCount {
            scope.unreadCount = count
            if count == 0 { scope.hasMention = false }
            scope.markedUnread = update.markedUnread == true
        } else if update.markedUnread == true {
            // Marked unread with no count: a dot without a number (§19.1.5).
            scope.markedUnread = true
        } else if let read = update.maxReadSeq, let newest = newestSeqs[update.scopeId], read >= newest {
            scope.unreadCount = 0
            scope.hasMention = false
            scope.markedUnread = false
        } else {
            // Read elsewhere up to somewhere, with no count: it may have stopped part way, so the
            // count stays until the server's answer (below) instead of reading as zero.
            scope.markedUnread = false
            if known, scope.unreadCount > 0 || scope.hasMention {
                awaitedReads.expect(update.scopeId, version: update.readStateVersion)
            }
        }
        if update.unreadCount != nil || (scope.unreadCount == 0 && !scope.hasMention) { awaitedReads.settle(update.scopeId) }
        unread[update.scopeId] = scope
        if !known || update.unreadCount == nil || scope.hasMention {
            // A thread scope (counted per parent), a count the event did not carry, or a mention
            // that a partial read may have covered.
            scheduleUnreadRefresh()
        }
    }

    /// The newest message seq known in the conversation (nil: none seen yet).
    func newestSeq(_ channelId: String) -> Int64? { newestSeqs[channelId] }

    /// The conversation was read here up to `seq` (after `POST channels/{id}/read`). A message that
    /// came in while the write was on its way is not covered: the count stays for the server's.
    func noteLocallyRead(channelId: String, seq: Int64) {
        var scope = unread[channelId] ?? ScopeUnread()
        if let newest = newestSeqs[channelId], newest > seq {
            scheduleUnreadRefresh()
        } else {
            scope.unreadCount = 0
            scope.hasMention = false
        }
        scope.markedUnread = false
        scope.maxReadSeq = max(scope.maxReadSeq ?? 0, seq)
        unread[channelId] = scope
    }

    /// The conversation was read entirely here (`POST channels/{id}/read-all`). `newest`: its
    /// `newestSeq` when that was asked; a message after it keeps the count for the server's.
    func noteLocallyReadAll(channelId: String, newest: Int64?) {
        readAllMarks[channelId, default: 0] += 1
        if let current = newestSeqs[channelId], current > (newest ?? 0) {
            scheduleUnreadRefresh()
            return
        }
        var scope = unread[channelId] ?? ScopeUnread()
        scope.unreadCount = 0
        scope.hasMention = false
        scope.markedUnread = false
        unread[channelId] = scope
        threadUnread[channelId] = nil
    }

    /// The conversation marked unread here (`POST channels/{id}/unread`'s answer). Version-gated
    /// like a read-state event; `outcome == "nothing"` changes nothing.
    func noteMarkedUnread(channelId: String, result: MarkUnreadResult) {
        guard !result.changedNothing else { return }
        var scope = unread[channelId] ?? ScopeUnread()
        if let incoming = result.readStateVersion, let held = scope.readStateVersion, incoming < held { return }
        scope.readStateVersion = result.readStateVersion ?? scope.readStateVersion
        scope.maxReadSeq = result.maxReadSeq ?? scope.maxReadSeq
        if let count = result.unreadCount { scope.unreadCount = count }
        scope.markedUnread = result.markedUnread ?? (scope.unreadCount == 0)
        unread[channelId] = scope
    }

    /// The unread state of a conversation as held, to put back when a write fails.
    func unreadSnapshot(_ channelId: String) -> (ScopeUnread?, UnreadSummary.ThreadUnread?) {
        (unread[channelId], threadUnread[channelId])
    }

    /// Puts `snapshot` back if the state is still `shown` (what the write showed meanwhile); an
    /// event or a refresh that changed it since is newer and stays.
    func restoreUnread(_ channelId: String, _ snapshot: (ScopeUnread?, UnreadSummary.ThreadUnread?), ifStill shown: (ScopeUnread?, UnreadSummary.ThreadUnread?)) {
        guard unread[channelId] == shown.0, threadUnread[channelId] == shown.1 else { return }
        unread[channelId] = snapshot.0
        threadUnread[channelId] = snapshot.1
    }

    /// Optimistic Mark as unread: a dot until the server answers.
    func noteLocallyMarkedUnread(channelId: String) {
        var scope = unread[channelId] ?? ScopeUnread()
        if scope.unreadCount == 0 { scope.markedUnread = true }
        unread[channelId] = scope
    }

    /// `channel:updated`: `{ channel }` with the full row (upserted), or an id only (re-read it).
    /// Rows of another server (the event can reach the user's room) are ignored.
    func applyChannelUpdate(channelId: String?, raw: JSONValue) async {
        if let value = raw["channel"], let channel = try? value.decode(Channel.self) {
            upsert(channel)
            return
        }
        if let channelId {
            if let channel = try? await api.channel(id: channelId) { upsert(channel) }
            return
        }
        await refresh()
    }

    func upsert(_ channel: Channel) {
        if let serverId = channel.serverId, serverId != self.serverId { return }
        if channel.type == "dm" {
            scheduleDirectMessageRefresh()
            return
        }
        var channel = channel
        if let index = channels.firstIndex(where: { $0.id == channel.id }) {
            // `channel:updated` carries the stored row: no `joined`, no counts. Keep what is known.
            let held = channels[index]
            if channel.joinedField == nil { channel.joined = held.joined }
            channel.memberCount = channel.memberCount ?? held.memberCount
            channel.createdById = channel.createdById ?? held.createdById
            channel.createdByName = channel.createdByName ?? held.createdByName
            channel.createdAt = channel.createdAt ?? held.createdAt
            if channel.channelCapabilities == nil {
                channel.channelCapabilities = held.channelCapabilities
                channel.channelRole = channel.channelRole ?? held.channelRole
                channel.channelAdminBasis = channel.channelAdminBasis ?? held.channelAdminBasis
            }
            channels[index] = channel
        } else {
            // A row the list did not hold and that does not say it is joined is not shown in Home.
            if channel.joinedField == nil { channel.joined = false }
            channels.append(channel)
        }
        seed(channel.id, version: channel.readStateVersion, maxReadSeq: channel.maxReadSeq)
    }

    // MARK: Browse channels (§11)

    func channel(id: String) -> Channel? { channelsById[id] }

    /// An unjoined channel opened from Browse: the conversation is a read-only preview.
    func isPreview(_ channelId: String) -> Bool {
        guard let channel = channel(id: channelId) else { return false }
        return !channel.joined && channel.isBrowsable
    }

    /// The count `channels/{id}/members` answered, else the row's own.
    func memberCount(_ channelId: String) -> Int? {
        memberCounts[channelId] ?? channel(id: channelId)?.memberCount
    }

    func noteMemberCount(_ channelId: String, _ count: Int) {
        memberCounts[channelId] = count
    }

    /// Reads the member count of a channel once (Browse rows, the preview title).
    func loadMemberCount(_ channelId: String) async {
        guard memberCount(channelId) == nil, !countingMembers.contains(channelId) else { return }
        countingMembers.insert(channelId)
        defer { countingMembers.remove(channelId) }
        // A few at a time: a long Browse list asks for each row's count.
        while membersInFlight >= 4 {
            if Task.isCancelled { return }
            await withCheckedContinuation { continuation in
                memberSlotWaiters.append(continuation)
            }
        }
        if Task.isCancelled { return }
        membersInFlight += 1
        defer {
            membersInFlight -= 1
            if !memberSlotWaiters.isEmpty {
                memberSlotWaiters.removeFirst().resume()
            }
        }
        if let members = try? await api.channelMembers(channelId: channelId) {
            memberCounts[channelId] = members.count
        }
    }

    /// Joined here (after `POST channels/{id}/join`): the channel moves to Home and to Joined.
    func noteJoined(_ channelId: String) {
        guard let index = channels.firstIndex(where: { $0.id == channelId }) else { return }
        guard !channels[index].joined else { return }
        channels[index].joined = true
        channels[index].joinedField = true
        if let count = memberCounts[channelId] ?? channels[index].memberCount { memberCounts[channelId] = count + 1 }
    }

    /// Left here (after `POST channels/{id}/leave`): gone from Home and Unread; a public channel
    /// goes back to Not joined, a private one disappears.
    func noteLeft(_ channelId: String) {
        guard let index = channels.firstIndex(where: { $0.id == channelId }) else { return }
        if channels[index].isPrivate {
            channels.remove(at: index)
            memberCounts[channelId] = nil
        } else {
            channels[index].joined = false
            channels[index].joinedField = false
            if let count = memberCounts[channelId] ?? channels[index].memberCount { memberCounts[channelId] = max(0, count - 1) }
        }
        unread[channelId] = ScopeUnread(readStateVersion: unread[channelId]?.readStateVersion)
        threadUnread[channelId] = nil
    }

    /// Activity mute (a channel or a DM), set here (optimistic) or rolled back.
    func setActivityMuted(_ channelId: String, _ muted: Bool) {
        if let index = channels.firstIndex(where: { $0.id == channelId }) {
            channels[index].activityMuted = muted
        } else if let index = directMessages.firstIndex(where: { $0.id == channelId }) {
            directMessages[index].activityMuted = muted
        }
    }

    func isMuted(_ channelId: String) -> Bool? {
        channelsById[channelId]?.activityMuted ?? dmsById[channelId]?.activityMuted
    }

    /// Left here, put back when the leave failed (the row as it was).
    func restoreChannel(_ channel: Channel) {
        if let index = channels.firstIndex(where: { $0.id == channel.id }) {
            channels[index] = channel
        } else {
            channels.append(channel)
        }
    }

    /// Browse's two groups for `query`.
    func browseGroups(query: String) -> BrowseGroups {
        BrowseGroups.make(channels, query: query)
    }
}

/// Browse channels (§11 25): unjoined public channels and joined ones, each by name, filtered
/// by a case-insensitive substring of the name.
struct BrowseGroups: Equatable, Sendable {
    var notJoined: [Channel]
    var joined: [Channel]

    var isEmpty: Bool { notJoined.isEmpty && joined.isEmpty }

    static func make(_ channels: [Channel], query: String) -> BrowseGroups {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let listed = channels
            .filter { $0.isBrowsable && !$0.isArchived }
            .filter { needle.isEmpty || matchRange(in: $0.name, query: needle) != nil }
            .sorted { lhs, rhs in
                let order = lhs.name.caseInsensitiveCompare(rhs.name)
                return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
            }
        return BrowseGroups(
            notJoined: listed.filter { !$0.joined && !$0.isPrivate },
            joined: listed.filter(\.joined)
        )
    }

    /// Where `query` matches in `name` (case-insensitive), nil for no match or an empty query.
    static func matchRange(in name: String, query: String) -> Range<String.Index>? {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return nil }
        return name.range(of: needle, options: [.caseInsensitive])
    }
}

extension DirectMessageChannel {
    /// A DM with yourself: the server lists it as a user DM whose peer is you.
    func isSelf(currentUserId: String) -> Bool {
        peerType == "user" && !currentUserId.isEmpty && peerId == currentUserId
    }

    /// The DM's name wherever it shows: the peer's, with "(you)" for a DM with yourself.
    func displayTitle(currentUserId: String) -> String {
        isSelf(currentUserId: currentUserId) ? L10n.withYouSuffix(peerVisibleName) : peerVisibleName
    }
}
