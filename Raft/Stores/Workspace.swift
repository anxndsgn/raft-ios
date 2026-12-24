import Foundation
import Observation

/// Joins and leaves per-channel socket rooms (`join:channel` / `leave:channel`).
protocol RealtimeChannelJoining: AnyObject, Sendable {
    func joinChannel(_ channelId: String) async
    func leaveChannel(_ channelId: String) async
}

/// The realtime connection as the workspace uses it (the real `RealtimeClient`, or a fake in tests).
protocol RealtimeSource: RealtimeChannelJoining {
    func events() async -> AsyncStream<RealtimeEvent>
    func statuses() async -> AsyncStream<RealtimeStatus>
    func start() async
    func stop(reason: String) async
    func reconnectNow() async
    /// Replaces a socket that died silently, and skips a reconnect wait.
    func checkConnection() async
    func subscribeAgentActivity(_ agentIds: [String]) async
    func unsubscribeAgentActivity(_ agentIds: [String]) async
}

extension RealtimeClient: RealtimeSource {}

/// One signed-in person on one server: the socket, the Home list, Activity, and the open
/// conversations and threads. Every socket event is routed from here to the stores that hold
/// what it changes. Built again when the server or the account changes.
@MainActor
@Observable
final class Workspace {
    let serverId: String
    let currentUserId: String
    /// Per-account isolation key (`AccountRecord.id`, defaulting to `currentUserId` in tests/previews).
    let accountId: String
    /// Uniquely identifies this workspace view hierarchy across both account and server switches.
    var identityKey: String { "\(accountId)|\(serverId)" }
    let channelList: ChannelListStore
    let activity: ActivityStore
    /// Every read / unread write of a conversation goes through here.
    @ObservationIgnored let readWrites = ReadWriteQueue()
    /// People and agents (loaded by the app, not by `start()`).
    let directory: DirectoryStore
    /// Channels' agent members, for the "working here" capsule (read when a channel opens).
    let channelAgentRosters: ChannelAgentRosters
    let homeExtras: HomeExtrasStore
    /// Saved messages: marks, the long-press Save item, Home's chip count, the Saved list.
    let saved: SavedStore
    /// Tasks (§15): cache, lists, writes, permissions. (`tasks` below is the workspace's own
    /// background work.)
    let taskStore: TaskStore
    /// The Agents page and agent pages (§16).
    let agents: AgentsStore
    /// Extended Agent management & observation store (§24 Batch 1).
    let agentAdvanced: AgentAdvancedStore
    /// The Computers page and computer detail pages (§22).
    let computers: ComputersStore
    /// Artifacts feature flags, batch summary cache, image cache, and Home dashboard (§17).
    let artifactFlags: ArtifactFeatureFlagStore
    /// The questions waiting on this person ("Needs your answer"), where the team has them.
    let toAnswer: ToAnswerStore
    let artifactSummaries: ArtifactSummaryStore
    let artifactImages: ArtifactImageStore
    let artifactsHome: ArtifactsHomeStore
    @ObservationIgnored let attachments: AttachmentStore
    /// §23.7: the long messages opened this run (channels, DMs and threads share it); a new
    /// workspace (another server, another account, a cold start) starts with all of them folded.
    let collapse = MessageCollapseStore()
    @ObservationIgnored let ownActivityRequests = OwnActivityRequestTracker()
    private(set) var connection: RealtimeStatus = .idle {
        didSet {
            if case .connected = connection { lastConnectedAt = Date() }
        }
    }
    /// The last time the socket was connected (the offline banner's "Updated").
    private(set) var lastConnectedAt: Date?
    /// `rooms:join_failed` until the next `rooms:joined`: channel messages may not arrive.
    private(set) var isDegraded = false
    /// Bumped per channel when its members or this person's authority there changed
    /// (`channel:members-updated`, `channel:authority-updated`, a write here): member lists reload.
    private(set) var membersRevision: [String: Int] = [:]

    @ObservationIgnored let api: RaftAPI
    @ObservationIgnored let preferences: AppPreferences
    /// A membership event (`server:member-*`, `server:deleted`) for this user arrived.
    @ObservationIgnored var onMembershipChange: (@MainActor () -> Void)?
    @ObservationIgnored private var dmNewListeners: [UUID: @MainActor (String) -> Void] = [:]
    @ObservationIgnored private var agentActivityListeners: [UUID: (agentId: String, handler: @MainActor (DMActivityEvent) -> Void)] = [:]
    @ObservationIgnored private var subscribedAgentCounts: [String: Int] = [:]
    @ObservationIgnored private var activitySubscriptionTask: Task<Void, Never>?
    @ObservationIgnored private let realtime: (any RealtimeSource)?
    @ObservationIgnored private var conversations: [String: ConversationStore] = [:]
    @ObservationIgnored private var conversationOrder: [String] = []
    @ObservationIgnored private var threads: [String: ThreadStore] = [:]
    @ObservationIgnored private var threadOrder: [String] = []
    @ObservationIgnored private var activeComposers: [ObjectIdentifier: WeakComposer] = [:]
    @ObservationIgnored private var savedDrafts: [String: ComposerModel] = [:]
    /// The drafts and unsent messages, saved for this account and server.
    let drafts: DraftStore
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var resyncTask: Task<Void, Never>?
    @ObservationIgnored private var roomsJoinedCount = 0
    @ObservationIgnored private var started = false
    @ObservationIgnored private var isStopped = false
    @ObservationIgnored let cacheLimit = 12

    init(
        serverId: String,
        currentUserId: String,
        accountId: String? = nil,
        api: RaftAPI,
        preferences: AppPreferences,
        realtime: (any RealtimeSource)?,
        homeListCache: HomeListCache? = nil,
        drafts: DraftStore? = nil
    ) {
        self.drafts = drafts ?? DraftStore()
        let resolvedAccountId = accountId ?? currentUserId
        self.serverId = serverId
        self.currentUserId = currentUserId
        self.accountId = resolvedAccountId
        self.api = api
        self.preferences = preferences
        self.realtime = realtime
        channelList = ChannelListStore(
            api: api,
            serverId: serverId,
            currentUserId: currentUserId,
            accountId: resolvedAccountId,
            cache: homeListCache
        )
        activity = ActivityStore(api: api, currentUserId: currentUserId)
        directory = DirectoryStore(api: api, serverId: serverId)
        channelAgentRosters = ChannelAgentRosters(api: api)
        saved = SavedStore(api: api, preferences: preferences)
        homeExtras = HomeExtrasStore(
            api: api,
            serverId: serverId,
            preferences: preferences,
            saved: saved,
            accountId: resolvedAccountId,
            cache: homeListCache
        )
        attachments = AttachmentStore(api: api)
        taskStore = TaskStore(
            api: api,
            serverId: serverId,
            currentUserId: currentUserId,
            accountId: resolvedAccountId,
            preferences: preferences,
            channelList: channelList
        )
        agents = AgentsStore(api: api, serverId: serverId, currentUserId: currentUserId, preferences: preferences)
        agentAdvanced = AgentAdvancedStore(
            api: api,
            agentsStore: agents,
            serverId: serverId,
            accountId: resolvedAccountId,
            currentUserId: currentUserId,
            preferences: preferences
        )
        computers = ComputersStore(api: api, serverId: serverId, currentUserId: currentUserId, preferences: preferences)
        toAnswer = ToAnswerStore(api: api, serverId: serverId)
        artifactFlags = ArtifactFeatureFlagStore(api: api, accountId: resolvedAccountId, serverId: serverId)
        artifactSummaries = ArtifactSummaryStore(api: api, serverId: serverId, flags: artifactFlags)
        artifactImages = ArtifactImageStore(api: api, serverId: serverId)
        artifactsHome = ArtifactsHomeStore(
            api: api,
            accountId: resolvedAccountId,
            serverId: serverId,
            preferences: preferences,
            flags: artifactFlags,
            summaries: artifactSummaries
        )
        let activityStore = activity
        artifactFlags.onArtifactsEnabledChange = { enabled in
            activityStore.isArtifactsEnabled = enabled
        }
        activity.isArtifactsEnabled = artifactFlags.isArtifactsEnabled
        let directoryStore = directory
        agents.onAgentMutated = { agent in
            directoryStore.absorbAgent(agent)
        }
        agents.onMachinesLoaded = { machines in
            directoryStore.absorbMachines(machines)
        }
    }

    var isConnected: Bool {
        if case .connected = connection { return true }
        return false
    }

    /// Lost a connection it had (not the first connect at launch).
    var isOffline: Bool {
        switch connection {
        case .connected, .idle: false
        case .connecting: lastConnectedAt != nil
        case .reconnecting, .stopped: true
        }
    }

    // MARK: Lifecycle

    /// Connects the socket and loads Home.
    func start() async {
        guard !started, !isStopped else { return }
        started = true
        if let realtime {
            let events = await realtime.events()
            let statuses = await realtime.statuses()
            guard !isStopped, !Task.isCancelled else { return }
            tasks.append(Task { [weak self] in
                for await event in events {
                    guard let self else { return }
                    await self.handle(event)
                }
            })
            tasks.append(Task { [weak self] in
                for await status in statuses {
                    self?.connection = status
                }
            })
            await realtime.start()
        }
        guard !isStopped, !Task.isCancelled else { return }
        tasks.append(Task { [weak self] in
            await self?.artifactFlags.load()
        })
        tasks.append(Task { [weak self] in
            await self?.toAnswer.refresh()
        })
        await channelList.load()
    }

    func stop() async {
        isStopped = true
        for task in tasks { task.cancel() }
        tasks = []
        resyncTask?.cancel()
        resyncTask = nil
        activitySubscriptionTask?.cancel()
        activitySubscriptionTask = nil
        subscribedAgentCounts = [:]
        agentActivityListeners = [:]
        started = false
        for store in conversations.values { store.isVisible = false }
        drafts.flush()
        activeComposers.removeAll()
        savedDrafts.removeAll()
        toAnswer.clear()
        artifactFlags.clear()
        artifactSummaries.clear()
        artifactImages.clear()
        artifactsHome.clear()
        attachments.invalidate()
        ownActivityRequests.clear()
        await realtime?.stop(reason: "workspace closed")
    }

    #if DEBUG
    /// `SimulatedOutage` began: drop the live socket, as a lost network would.
    func dropConnection() async {
        await realtime?.reconnectNow()
    }
    #endif

    /// The device moved to another network: the socket may belong to the old one. Reconnecting
    /// runs `resync()`, which fetches what was missed.
    func checkConnection() async {
        await realtime?.checkConnection()
    }

    /// The app came back to the foreground, or the network came back: check the socket (it can
    /// have died while the app was suspended) and refresh counts in parallel.
    func resumeForeground() async {
        async let check: Void = checkConnection()
        channelList.scheduleUnreadRefresh()
        activity.scheduleRefresh()
        let refreshAgents = agents.phase == .loaded
        let refreshComputers = computers.phase == .loaded
        async let agentsRefresh: Void = { @MainActor in
            if refreshAgents { await self.agents.refreshIfStale() }
        }()
        async let computersRefresh: Void = { @MainActor in
            if refreshComputers { await self.computers.refreshIfStale() }
        }()
        async let toAnswerRefresh: Void = toAnswer.refresh()
        _ = await (check, agentsRefresh, computersRefresh, toAnswerRefresh)
    }

    // MARK: Drafts

    private final class WeakComposer {
        weak var value: ComposerModel?
        init(_ value: ComposerModel) { self.value = value }
    }

    func registerComposer(_ composer: ComposerModel) {
        activeComposers[ObjectIdentifier(composer)] = WeakComposer(composer)
    }

    func unregisterComposer(_ composer: ComposerModel) {
        activeComposers.removeValue(forKey: ObjectIdentifier(composer))
    }

    /// The draft composer for `key` (channel or thread): the one in memory, else the one saved
    /// (`DraftStore`; the app was closed, or the account or server switched, meanwhile), else a
    /// fresh one. A draft stays until it is sent or cleared, or its account signed out.
    func composer(forKey key: String) -> ComposerModel {
        if let existing = savedDrafts[key], !existing.sent {
            return existing
        }
        let saved = savedDrafts[key] == nil ? drafts.composer(forKey: key, api: api, readOnly: preferences.readOnly) : nil
        let composer = saved ?? ComposerModel()
        savedDrafts[key] = composer
        track(composer, key: key)
        return composer
    }

    /// Saves `composer`'s draft as it changes. A page can hold a composer that was dropped here
    /// while empty (`pruneEmptyComposer`): written in again, it is the draft again.
    private func track(_ composer: ComposerModel, key: String) {
        composer.onChange = { [weak self, weak composer] in
            guard let self, let composer else { return }
            if savedDrafts[key] !== composer {
                guard composer.hasDraft else { return }
                savedDrafts[key] = composer
            }
            drafts.noteChange(composer, key: key)
        }
    }

    /// Replaces the cached draft composer for `key` (e.g. after sending replaces it with a fresh model).
    func setComposer(_ composer: ComposerModel, forKey key: String) {
        savedDrafts[key] = composer
        track(composer, key: key)
        drafts.noteChange(composer, key: key)
    }

    /// Drops an empty or already-sent composer from the cache when a conversation disappears so
    /// `savedDrafts` only retains active unsent drafts.
    func pruneEmptyComposer(forKey key: String) {
        drafts.flush()
        if let existing = savedDrafts[key], !existing.hasDraft {
            savedDrafts.removeValue(forKey: key)
        }
    }

    /// True when any mounted or retained composer has unsent text/attachments/quote, or any open
    /// conversation or thread has pending/failed outgoing messages.
    var hasUnsentDrafts: Bool {
        activeComposers = activeComposers.filter { $0.value.value != nil }
        if activeComposers.values.contains(where: { $0.value?.hasKeptDraft == true }) {
            return true
        }
        if savedDrafts.values.contains(where: { $0.hasKeptDraft }) || !drafts.isEmpty {
            return true
        }
        if conversations.values.contains(where: { !$0.pending.isEmpty }) {
            return true
        }
        if threads.values.contains(where: { !$0.pendingBeforeThread.isEmpty || ($0.replies?.pending.isEmpty == false) }) {
            return true
        }
        return false
    }

    // MARK: Stores

    /// The store of a channel or DM conversation (kept while it is in the recent cache).
    func conversation(for ref: ConversationRef) -> ConversationStore {
        if let store = conversations[ref.channelId] {
            touch(ref.channelId, in: &conversationOrder)
            if !ref.title.isEmpty { store.title = ref.title }
            let preview = channelList.isPreview(ref.channelId)
            if store.isPreview != preview { store.isPreview = preview }
            return store
        }
        let lastRead = ref.lastReadSeq ?? channelList.row(id: ref.channelId)?.maxReadSeq
        let store = ConversationStore(
            channelId: ref.channelId,
            kind: ref.kind,
            title: ref.title,
            lastReadSeq: lastRead,
            currentUserId: currentUserId,
            api: api,
            preferences: preferences
        )
        store.isPreview = channelList.isPreview(ref.channelId)
        #if DEBUG
        if QuestionCardFixtures.enabled, ref.kind == .channel, (channelList.channel(id: ref.channelId)?.name ?? ref.title) == "all" {
            store.debugFixtures = QuestionCardFixtures.messages(channelId: ref.channelId, serverId: serverId, currentUserId: currentUserId, directory: directory)
        }
        #endif
        register(store)
        return store
    }

    /// Loads the newest page of Home's first conversations (joined channels, then DMs) ahead of
    /// a tap, one at a time: the first push into one of them then shows its messages from the
    /// slide's first frame instead of an empty page while the page loads. Read-only requests;
    /// nothing is marked read (the stores are not visible). Stays within the store cache.
    func prefetchConversations(limit: Int = 8) async {
        let rows = Array((channelList.channelRows + channelList.directMessageRows).prefix(min(limit, cacheLimit - 2)))
        for row in rows {
            guard !Task.isCancelled, !channelList.isPreview(row.id) else { continue }
            let store = conversation(for: ConversationRef(channelId: row.id, title: row.title, kind: row.conversationKind, lastReadSeq: row.maxReadSeq))
            // Opened meanwhile (its page loads it) or already held.
            guard store.phase == .idle, !store.isVisible else { continue }
            await store.loadLatest()
        }
    }

    /// The store of a thread screen.
    func thread(for ref: ThreadRef) -> ThreadStore {
        if let store = threads[ref.parentMessageId] {
            touch(ref.parentMessageId, in: &threadOrder)
            store.reopen(at: ref.focusMessageId)
            return store
        }
        let store = ThreadStore(ref: ref, api: api, preferences: preferences) { [weak self] threadChannelId, parentMessageId in
            self?.threadReplies(threadChannelId: threadChannelId, parentMessageId: parentMessageId, title: ref.title, parentChannelId: ref.parentChannelId)
        }
        store.joiner = realtime
        let place = DraftStore.Place.newThread(parentMessageId: ref.parentMessageId)
        store.onPendingChange = { [drafts] old, new in drafts.sendsChanged(from: old, to: new, place: place) }
        restoreUnsent(place: place) { [weak store] in store?.restoreBeforeThread($0) }
        threads[ref.parentMessageId] = store
        touch(ref.parentMessageId, in: &threadOrder)
        trim(&threads, order: &threadOrder) { $0.replies?.isVisible != true && !$0.isSending }
        return store
    }

    private func threadReplies(threadChannelId: String, parentMessageId: String, title: String, parentChannelId: String) -> ConversationStore {
        if let store = conversations[threadChannelId] {
            let preview = channelList.isPreview(parentChannelId)
            if store.isPreview != preview { store.isPreview = preview }
            return store
        }
        let store = ConversationStore(
            channelId: threadChannelId,
            kind: .thread,
            title: title,
            threadParentMessageId: parentMessageId,
            currentUserId: currentUserId,
            api: api,
            preferences: preferences
        )
        store.isPreview = channelList.isPreview(parentChannelId)
        register(store)
        return store
    }

    /// After a join: the channel's open stores (and its threads') are no longer previews.
    func endPreview(channelId: String) {
        conversations[channelId]?.isPreview = false
        for store in threads.values where store.parentChannelId == channelId {
            store.replies?.isPreview = false
        }
    }

    /// After a leave: drops the channel's conversation and thread stores (pending sends with them).
    func forgetConversation(channelId: String) {
        var dropped: Set<String> = [channelId]
        for (key, store) in threads where store.parentChannelId == channelId {
            if let replies = store.replies { dropped.insert(replies.channelId) }
            threads[key] = nil
        }
        threadOrder.removeAll { threads[$0] == nil }
        for id in dropped {
            conversations[id]?.isVisible = false
            conversations[id] = nil
        }
        conversationOrder.removeAll { dropped.contains($0) }
        drafts.dropSends(places: Set(dropped.map(DraftStore.Place.channel)))
    }

    /// A channel or DM's Artifacts list store (§17.6).
    func conversationArtifacts(channelId: String) -> ConversationArtifactsStore {
        ConversationArtifactsStore(api: api, serverId: serverId, channelId: channelId, flags: artifactFlags)
    }

    /// Joins and leaves this socket's room for a channel (after a REST join or leave).
    func joinRoom(_ channelId: String) async { await realtime?.joinChannel(channelId) }
    func leaveRoom(_ channelId: String) async { await realtime?.leaveChannel(channelId) }

    /// Whether any visible surface holds a detailed `agent:activity` subscription for `agentId`.
    func isAgentActivitySubscribed(_ agentId: String) -> Bool {
        (subscribedAgentCounts[agentId] ?? 0) > 0
    }

    /// Reference-counted subscription to detailed unthrottled `agent:activity` pushes for `agentIds`.
    /// Returns an idempotent release closure to invoke when the surface leaves or changes its set.
    func acquireAgentActivity(_ agentIds: [String]) -> @MainActor () -> Void {
        let unique = Array(Set(agentIds.filter { !$0.isEmpty })).sorted()
        guard !unique.isEmpty else { return {} }
        var added: [String] = []
        for id in unique {
            let count = subscribedAgentCounts[id] ?? 0
            subscribedAgentCounts[id] = count + 1
            if count == 0 { added.append(id) }
        }
        if !added.isEmpty {
            let idsToSubscribe = added
            enqueueAgentActivityChange { realtime in
                await realtime.subscribeAgentActivity(idsToSubscribe)
            }
        }
        var released = false
        return { [weak self] in
            guard !released else { return }
            released = true
            guard let self else { return }
            var removed: [String] = []
            for id in unique {
                guard let existing = self.subscribedAgentCounts[id] else { continue }
                let next = existing - 1
                if next <= 0 {
                    self.subscribedAgentCounts.removeValue(forKey: id)
                    removed.append(id)
                } else {
                    self.subscribedAgentCounts[id] = next
                }
            }
            if !removed.isEmpty {
                let idsToUnsubscribe = removed
                self.enqueueAgentActivityChange { realtime in
                    await realtime.unsubscribeAgentActivity(idsToUnsubscribe)
                }
            }
        }
    }

    private func enqueueAgentActivityChange(_ work: @escaping @Sendable (any RealtimeSource) async -> Void) {
        guard let realtime else { return }
        let previous = activitySubscriptionTask
        activitySubscriptionTask = Task {
            _ = await previous?.value
            guard !Task.isCancelled else { return }
            await work(realtime)
        }
    }

    private func register(_ store: ConversationStore) {
        store.readWrites = readWrites
        store.onRead = { [weak self] channelId, seq in
            self?.channelList.noteLocallyRead(channelId: channelId, seq: seq)
            self?.activity.noteLocallyRead(scopeId: channelId, seq: seq)
        }
        store.onDeliveryWarning = { [weak self, channelId = store.channelId] in
            guard let self, let dm = channelList.directMessage(id: channelId), dm.peerType == "agent" else { return }
            let agentId = dm.peerId
            Task { [weak self] in await self?.agents.refreshAgent(agentId) }
        }
        let place = DraftStore.Place.channel(store.channelId)
        store.onPendingChange = { [drafts] old, new in drafts.sendsChanged(from: old, to: new, place: place) }
        restoreUnsent(place: place) { [weak store] in store?.restore($0) }
        conversations[store.channelId] = store
        touch(store.channelId, in: &conversationOrder)
        trim(&conversations, order: &conversationOrder) { !$0.isVisible && !$0.isSending }
    }

    /// Hands a new store the messages it did not send before the app closed. One with images
    /// joins once they are drawn (off the main thread): its row has its height from the start.
    private func restoreUnsent(place: String, into restore: @escaping @MainActor (UnsentMessage) -> Void) {
        for (item, files) in drafts.unsent(place: place, api: api) {
            guard let files, files.needsPreviews else {
                restore(UnsentMessage(item: item, files: files))
                continue
            }
            Task {
                await files.preparePreviews()
                var item = item
                item.attachments = files.localAttachments()
                restore(UnsentMessage(item: item, files: files))
            }
        }
    }

    /// Open stores (tests, diagnostics).
    var openConversationIds: [String] { conversationOrder }
    var openThreadParentIds: [String] { threadOrder }

    /// True if any open conversation or thread still has unsent/failed outgoing messages.
    var hasPendingUnsentMessages: Bool {
        conversations.values.contains { !$0.pending.isEmpty }
            || threads.values.contains { !($0.replies?.pending.isEmpty ?? true) || !$0.pendingBeforeThread.isEmpty }
    }

    private func touch(_ key: String, in order: inout [String]) {
        order.removeAll { $0 == key }
        order.append(key)
    }

    /// Drops the least recently used entries past the limit (never one still on screen).
    private func trim<Store>(_ stores: inout [String: Store], order: inout [String], evictable: (Store) -> Bool) {
        var index = 0
        while stores.count > cacheLimit, index < order.count {
            let key = order[index]
            if let store = stores[key], evictable(store) {
                stores[key] = nil
                order.remove(at: index)
            } else {
                index += 1
            }
        }
    }

    #if DEBUG
    func debugSet(connection: RealtimeStatus) {
        self.connection = connection
    }

    /// Registers a seeded store so `conversation(for:)` returns it.
    func debugRegister(_ store: ConversationStore) {
        register(store)
    }
    #endif

    // MARK: Event routing

    /// Routes one socket event to the stores it changes.
    func handle(_ event: RealtimeEvent) async {
        switch event {
        case .roomsJoined:
            isDegraded = false
            roomsJoinedCount += 1
            if roomsJoinedCount > 1 {
                resyncTask?.cancel()
                resyncTask = Task { [weak self] in
                    await self?.resync()
                }
            }
        case .roomsJoinFailed:
            isDegraded = true
        case .messageNew(let message):
            receive(message)
        case .syncResume(let response):
            for message in response.messages {
                if let channelId = message.channelId { conversations[channelId]?.receive(message) }
            }
            if !response.messages.isEmpty {
                channelList.scheduleUnreadRefresh()
                channelList.scheduleDirectMessageRefresh()
                activity.scheduleRefresh()
            }
        case .messageUpdated(let message), .threadReplyUpdated(let message):
            if let channelId = message.channelId, let target = conversations[channelId] {
                target.applyUpdate(message)
            } else {
                for store in conversations.values { store.applyUpdate(message) }
            }
            threads[message.id]?.applyParentUpdate(message)
        case .threadUpdated(let update):
            for store in conversations.values { store.applyThreadUpdate(update) }
            threads[update.parentMessageId]?.applyThreadUpdate(update)
            channelList.scheduleUnreadRefresh()
            activity.scheduleRefresh()
        case .readStateUpdated(let update):
            applyReadState(update)
        case .readStateUpdatedBulk(let updates):
            for update in updates { applyReadState(update) }
        case .channelUpdated(let channelId, let raw):
            if raw["channel"] != nil {
                await channelList.applyChannelUpdate(channelId: channelId, raw: raw)
                if let channelId {
                    retitleConversation(channelId)
                    noteMembersChanged(channelId)
                }
            } else {
                Task { [weak self] in
                    guard let self else { return }
                    await self.channelList.applyChannelUpdate(channelId: channelId, raw: raw)
                    if let channelId {
                        self.retitleConversation(channelId)
                        self.noteMembersChanged(channelId)
                    }
                }
            }
        case .channelMembersUpdated(let channelId):
            if let channelId { noteMembersChanged(channelId) }
        case .directMessageNew(let channelId):
            // Not in the DM's room yet (rooms are joined at connect): join, then re-read DMs.
            await realtime?.joinChannel(channelId)
            channelList.scheduleDirectMessageRefresh()
            for listener in dmNewListeners.values {
                listener(channelId)
            }
        case .activityChanged(let eventServerId, let source, _, _, _, let requestId):
            if eventServerId.isEmpty || eventServerId == serverId {
                if let requestId, ownActivityRequests.contains(requestId) {
                    break
                }
                activity.scheduleRefresh()
                if source == "object" {
                    artifactsHome.scheduleRefresh()
                }
            }
        case .agentTyping(let typing):
            guard typing.serverId == serverId else { return }
            if typing.parentMessageId == nil, let target = conversations[typing.channelId] {
                target.applyTyping(typing)
            } else {
                for store in conversations.values { store.applyTyping(typing) }
            }
        case .taskCreated(let task):
            taskStore.apply(created: task)
        case .taskUpdated(let task):
            taskStore.apply(updated: task)
        case .taskDeleted(let id, let channelId):
            taskStore.apply(deleted: id, channelId: channelId)
        case .serverMembership(_, let eventServerId, let userId):
            if (eventServerId == nil || eventServerId == serverId) && (userId == nil || userId == currentUserId) {
                onMembershipChange?()
            }
        case .other(let name, let args):
            let payload = args.first ?? .null
            if let eventServerId = payload["serverId"]?.stringValue, eventServerId != serverId { return }
            if name == "channel:authority-updated", let channelId = payload["channelId"]?.stringValue {
                // This person's role here changed: re-read the channel's capabilities.
                Task { await refreshChannel(channelId) }
                noteMembersChanged(channelId)
            }
            if name == SocketEventName.agentCreated || name == SocketEventName.agentUpdated || name == SocketEventName.agentDeleted {
                directory.scheduleAgentsRefresh(updatedAgentId: payload["agentId"]?.stringValue)
                channelList.scheduleDirectMessageRefresh()
            }
            let isSubscribed: (String) -> Bool = { [weak self] id in
                self?.isAgentActivitySubscribed(id) ?? false
            }
            directory.handle(name: name, payload: payload, isSubscribed: isSubscribed)
            agents.handle(name: name, payload: payload, isSubscribed: isSubscribed)
            agentAdvanced.handle(name: name, payload: payload)
            computers.handle(name: name, payload: payload)
            toAnswer.handle(name: name, payload: payload)
            dispatchDMActivityEvent(name: name, payload: payload)
        default:
            break
        }
    }

    /// The channel's agents working now (the "working here" capsule and list), oldest first.
    func workingHereAgents(channelId: String, typingIds: [String]) -> [WorkingHereAgent] {
        let directory = self.directory
        return WorkingHere.agents(
            memberIds: channelAgentRosters.agentIds[channelId] ?? [],
            profiles: directory.agents,
            isBusy: { directory.presence(for: $0) == .busy },
            busySince: directory.busySince,
            typingIds: typingIds
        )
    }

    /// An open conversation of the channel takes the Home row's title (after a rename).
    func retitleConversation(_ channelId: String) {
        if let store = conversations[channelId], let row = channelList.row(id: channelId), !row.title.isEmpty {
            store.title = row.title
        }
    }

    func noteMembersChanged(_ channelId: String) {
        membersRevision[channelId, default: 0] += 1
    }

    /// Registers a listener for incoming `dm:new` socket events (used by Create Agent §23.8).
    func addDirectMessageNewListener(_ listener: @escaping @MainActor (String) -> Void) -> UUID {
        let token = UUID()
        dmNewListeners[token] = listener
        return token
    }

    func removeDirectMessageNewListener(_ token: UUID) {
        dmNewListeners.removeValue(forKey: token)
    }

    /// Registers a listener for live `agent:activity` / `agent:activity_state` events for one agent
    /// (used by the DM top capsule live activity session tracker).
    func addAgentActivityListener(agentId: String, _ listener: @escaping @MainActor (DMActivityEvent) -> Void) -> UUID {
        let token = UUID()
        agentActivityListeners[token] = (agentId: agentId, handler: listener)
        return token
    }

    func removeAgentActivityListener(_ token: UUID) {
        agentActivityListeners.removeValue(forKey: token)
    }

    private func dispatchDMActivityEvent(name: String, payload: JSONValue) {
        guard !agentActivityListeners.isEmpty else { return }
        switch name {
        case SocketEventName.agentActivity:
            guard let id = payload["agentId"]?.stringValue else { return }
            let event = DMActivityEvent(
                agentId: id,
                activity: payload["activity"]?.stringValue,
                detail: payload["detail"]?.stringValue,
                detailKind: payload["detailKind"]?.stringValue,
                activityKind: payload["activityKind"]?.stringValue,
                timestamp: RaftDate.parseTimestamp(payload["timestamp"]),
                serverSeq: payload["serverSeq"]?.int64Value,
                isHeartbeat: payload["isHeartbeat"]?.boolValue == true,
                isCoarseState: false
            )
            for entry in agentActivityListeners.values where entry.agentId == id {
                entry.handler(event)
            }
        case SocketEventName.agentActivityState:
            guard let id = payload["agentId"]?.stringValue else { return }
            let state = payload["state"]?.stringValue?.lowercased()
            let activity = payload["activity"]?.stringValue ?? {
                switch state {
                case "busy": return "working"
                case "online": return "online"
                case "error": return "error"
                case "offline": return "offline"
                default: return nil
                }
            }()
            let event = DMActivityEvent(
                agentId: id,
                activity: activity,
                detail: nil,
                detailKind: nil,
                activityKind: nil,
                timestamp: RaftDate.parseTimestamp(payload["timestamp"]),
                serverSeq: payload["serverSeq"]?.int64Value,
                isHeartbeat: false,
                isCoarseState: true
            )
            for entry in agentActivityListeners.values where entry.agentId == id {
                entry.handler(event)
            }
        default:
            break
        }
    }

    /// The copy of a message this workspace holds (an open conversation, or a thread's parent),
    /// the newest it has.
    func heldMessage(id: String) -> Message? {
        for store in conversations.values {
            if let message = store.message(id: id) { return message }
        }
        for store in threads.values where store.parentMessageId == id {
            if let parent = store.parent { return parent }
        }
        return nil
    }

    /// The thread whose replies are `threadChannelId`: its parent's channel and message.
    func threadParent(ofReplies threadChannelId: String) -> (channelId: String, messageId: String)? {
        for store in threads.values where store.threadChannelId == threadChannelId {
            return (store.parentChannelId, store.parentMessageId)
        }
        return nil
    }

    /// A card's new `actionMetadata` (a question card's execute answer) on every held copy of the
    /// message: open conversations, thread replies and thread parents.
    func applyActionMetadata(messageId: String, metadata: JSONValue) {
        for store in conversations.values { store.applyActionMetadata(messageId: messageId, metadata: metadata) }
        for store in threads.values { store.applyParentActionMetadata(messageId: messageId, metadata: metadata) }
    }

    private func receive(_ message: Message) {
        let store = message.channelId.flatMap { conversations[$0] }
        let viewing = (store?.isVisible ?? false) && !preferences.readOnly
        channelList.noteMessage(message, viewing: viewing)
        // A closed DM comes back with the person's own next message there (the server drops it
        // from `hiddenDmIds` too); others' messages bring it back through its unread.
        if let channelId = message.channelId, message.senderType == "user", message.senderId == currentUserId {
            homeExtras.noteDirectMessageReopened(channelId)
        }
        store?.receive(message)
        activity.noteMessage(message)
    }

    private func applyReadState(_ update: ReadStateUpdate) {
        if let eventServerId = update.serverId, eventServerId != serverId { return }
        channelList.applyReadState(update)
        activity.applyReadState(update)
    }

    /// After a reconnect: what changed while the socket was down, fetched in parallel so live
    /// socket delivery is never stalled.
    private func resync() async {
        activity.scheduleRefresh()
        let loadedConversations = conversations.values.filter { $0.phase == .loaded }
        let shouldReloadAgents = agents.phase == .loaded
        let shouldReloadArchived = agentAdvanced.archivedAgents != .idle
        let shouldReloadComputers = computers.phase == .loaded

        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.channelList.refresh() }
            for store in loadedConversations {
                group.addTask { await store.catchUp() }
            }
            group.addTask { await self.taskStore.refreshLoaded() }
            group.addTask { await self.directory.load() }
            group.addTask { await self.toAnswer.refresh() }
            if shouldReloadAgents {
                group.addTask { await self.agents.load() }
            }
            if shouldReloadArchived {
                group.addTask { await self.agentAdvanced.loadArchivedAgents(force: true) }
            }
            if shouldReloadComputers {
                group.addTask { await self.computers.load() }
            }
        }
    }
}
