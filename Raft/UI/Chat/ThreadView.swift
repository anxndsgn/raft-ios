import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// MARK: 16 Thread

struct ThreadView: View {
    let store: ThreadStore
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @Environment(\.scenePhase) private var scenePhase
    @Environment(QuestionCardCenter.self) private var questionCards: QuestionCardCenter?
    @State private var composer: ComposerModel
    @State private var interactions = MessageInteractions()
    @FocusState private var composerFocused: Bool
    @State private var position = ScrollPosition(edge: .top)
    @State private var edges = StreamEdges(nearTop: true, atBottom: false)
    @State private var holdingForOlder = false
    @State private var didScroll = false
    /// The list is held on its last reply (`holdBottom`): when it opens on the newest replies;
    /// after a scroll, when it comes to rest at the bottom.
    @State private var holdsBottom = false
    /// Until `scrollToStart()` has run: the insets and the rows' real heights arrive over the first
    /// layout passes.
    @State private var opening = true
    /// Opening on the newest replies: the list is hidden until its first layout at the bottom (or
    /// the end of `scrollToStart()`). Its first layout with the replies is at the top (the
    /// alignment), and the move down came two frames later.
    @State private var reachedBottom = false
    @State private var scrollIdle = true
    /// Counts the user's scrolls (the phase turning to interacting).
    @State private var touches = 0
    /// Opening at a reply: the stream is hidden until it has landed there (29c).
    @State private var landing = false
    /// Set `AnchoredLanding.revealDeadline` after the replies arrive: the list is never left
    /// hidden past it, whatever the landing or the first settle is doing.
    @State private var revealed = false
    /// The replies' timeline, and that of the replies sent before the thread exists: rebuilt only
    /// when their messages change, not on every evaluation of this page.
    @State private var replyTimeline = TimelineMemo()
    @State private var earlyTimeline = TimelineMemo()
    @State private var channelMemo = ChatDerived()
    /// The typing rows and the replies that take their place (build 6 §6).
    @State private var typingHandoff = TypingHandoff()
    @State private var geometry = StreamGeometry()
    /// The hold's own scrolls, a few per run-loop turn (`ScrollCorrectionGate`).
    @State private var corrections = ScrollCorrectionGate()
    /// The held end's corrections (`EndHold`), by reference.
    @State private var endHold = EndHoldBox()
    /// The list followed along the keyboard's own curve (`KeyboardScrollFollower`, XIN 5902 B,
    /// as the channel's).
    @State private var keyboard = ThreadKeyboardTrack()
    /// More than a screen from the end: the jump-to-latest button shows.
    @State private var farFromEnd = false
    @State private var landingTarget: String?
    @State private var targetFrame: CGRect?
    /// VoiceOver lands on the reply the thread opened at (29c).
    @AccessibilityFocusState private var focusedEntry: String?
    /// §24.3: after a quote's jump, the reply it came from (Back to reply).
    @State private var backToReply: QuoteReturn?
    @State private var pickingPhotos = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var importingFiles = false
    @State private var sendTick = 0
    /// A send waits for its images' previews (`ComposerModel.preparePreviews`): taps are ignored.
    @State private var preparingSend = false
    @State private var joinFlow = ChannelJoinFlow()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The floating glass title's bottom + 8 (`floatingGlassHeader`): the replies start under it.
    @State private var headerInset: CGFloat = 0
    /// The ListViewKit list's handle (`LVKSwitch`: threads too, build 9).
    @State private var lvk = LVKChatController()
    /// Where the ListViewKit list opens (`opening`), decided once the replies are in; until then
    /// it shows nothing, or (`showsParentWhileLoading`) the parent at its top.
    @State private var lvkPhase: LVKOpenPhase = .pending
    @State private var lvkOpensAtTop = true
    @State private var lvkLanding: LVKLanding?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(MessageTextSize.storageKey) private var messageTextSize: MessageTextSize = defaultMessageTextSize
    /// §23.7: turning it on or off measures every row again (the reading position kept).
    @AppStorage(MessageCollapse.storageKey) private var collapsesLong = false

    init(store: ThreadStore, composer: ComposerModel = ComposerModel()) {
        self.store = store
        _composer = State(initialValue: composer)
        guard LVKSwitch.applies(.thread) else { return }
        if store.phase == .loaded, !store.opensAtReply {
            // Held from an earlier visit, its replies in, opened for no reply: the list opens
            // laid out from the first frame of the push (nothing to wait for). An earlier
            // visit's reply (flashed then) is not landed on again.
            let opening = Self.lvkOpening(replies: store.replies, focused: false)
            _lvkPhase = State(initialValue: .open)
            _lvkOpensAtTop = State(initialValue: opening != .end)
            if case .row(let landing) = opening { _lvkLanding = State(initialValue: landing) }
        } else if Self.showsParentWhileLoading(phase: store.phase, parentKnown: store.parent != nil, opensAtReply: store.opensAtReply, expectedReplies: store.parent?.threadSummary?.replyCount ?? 0) {
            _lvkPhase = State(initialValue: .early)
        }
    }

    /// The ListViewKit list's opening, as the SwiftUI thread's (`scrollToStart`).
    enum LVKOpenPhase {
        /// Not decided: no rows yet.
        case pending
        /// The parent shown at the top while the replies load (`showsParentWhileLoading`); placed
        /// once they are in (`lvkOpen`).
        case early
        case open
    }

    /// Where a thread opens (§3-16): at the reply it is opened for (search, Activity), centred
    /// and flashed; at its first unread reply when that is not the first, at the top; on its
    /// newest replies when it has more than `repliesOpeningAtTop`; else at its top, the parent.
    enum LVKOpening: Equatable {
        case top
        case end
        case row(LVKLanding)
    }

    static func lvkOpening(focusMessageId: String?, messages: [Message], unreadMarkerSeq: Int64?, entryId: (String) -> String) -> LVKOpening {
        if let focus = focusMessageId { return .row(LVKLanding(id: entryId(focus), placement: .middle)) }
        if let marker = unreadMarkerSeq, let first = messages.first(where: { ($0.seq ?? 0) > marker }), first.id != messages.first?.id {
            return .row(LVKLanding(id: entryId(first.id), placement: .top))
        }
        return messages.count > repliesOpeningAtTop ? .end : .top
    }

    private static func lvkOpening(replies: ConversationStore?, focused: Bool = true) -> LVKOpening {
        guard let replies, !replies.messages.isEmpty else { return .top }
        let entries = ChatTimeline.entries(messages: replies.messages, pending: replies.pending, currentUserId: replies.currentUserId, localSends: replies.localSendIds)
        return lvkOpening(focusMessageId: focused ? replies.focusMessageId : nil, messages: replies.messages, unreadMarkerSeq: replies.unreadMarkerSeq) { entries.entryId(forMessage: $0) }
    }

    private var usesLVK: Bool { LVKSwitch.applies(.thread) }

    private var replies: ConversationStore? { store.replies }

    private var context: ChatContext {
        let channels = channelMemo.channelNames(workspace.channelList.channels)
        return ChatContext(
            currentUserId: workspace.currentUserId,
            channelNames: channels.names,
            directory: workspace.directory,
            attachments: workspace.attachments,
            taskScopeChannelId: store.parentChannelId,
            taskStore: workspace.taskStore,
            channelIdsByName: channels.idsByName
        )
    }

    private var parentIsDirectMessage: Bool { workspace.channelList.isDirectMessage(store.parentChannelId) }
    /// A thread of a previewed channel (§11 26): read-only, Join bar instead of the composer.
    private var isPreview: Bool { workspace.channelList.isPreview(store.parentChannelId) }
    private var parentChannelName: String { workspace.channelList.channel(id: store.parentChannelId)?.name ?? store.title }

    /// A DM parent shows the person or agent. Opened from Activity or Saved, `store.title` is the
    /// server's internal DM channel name (a handle), so prefer the DM row's peer name.
    private var subtitle: String {
        guard parentIsDirectMessage else { return "#\(store.title)" }
        let dm = workspace.channelList.directMessage(id: store.parentChannelId)
        return dm?.displayTitle(currentUserId: workspace.currentUserId) ?? store.title
    }

    private var me: Persona {
        let user = model.session.user
        return workspace.directory.persona(type: "user", id: workspace.currentUserId, name: user?.displayName ?? user?.name, avatarURL: user?.avatarUrl)
    }

    private var replyCount: Int {
        max(store.replyCount ?? 0, replies?.messages.filter { !$0.isDeleted }.count ?? 0)
    }

    private var countText: String {
        replyCount == 1
            ? L10n.t("thread_inline_reply_count_one", "1 reply")
            : L10n.f("thread_inline_reply_count_many", "%1$d replies", replyCount)
    }

    private var mentionCandidates: [MentionCandidate] {
        guard let query = composer.mentionQuery else { return [] }
        return workspace.directory.mentionMatches(query, excluding: workspace.currentUserId)
    }

    /// The parent's and the replies' people; the parent channel's roster first (a thread's
    /// people are the channel's), then the thread's own.
    private var avatarNeeds: AvatarNeeds {
        var needs = AvatarNeeds()
        guard store.phase == .loaded else { return needs }
        needs.add(channel: store.parentChannelId)
        needs.add(channel: store.threadChannelId)
        if let parent = store.parent {
            needs.add(type: parent.senderType, id: parent.senderId, avatarURL: parent.senderAvatarUrl)
        }
        for message in replies?.messages ?? [] {
            needs.add(type: message.senderType, id: message.senderId, avatarURL: message.senderAvatarUrl)
        }
        return needs
    }

    private var watchedAgentIds: [String] {
        var ids: [String] = []
        if let parent = store.parent, parent.senderType == "agent", !parent.senderId.isEmpty {
            ids.append(parent.senderId)
        }
        for message in replies?.messages ?? [] where message.senderType == "agent" && !message.senderId.isEmpty {
            ids.append(message.senderId)
        }
        ids.append(contentsOf: replies?.typingAgentIds ?? [])
        return ids
    }

    private var uploadChannelId: String { store.threadChannelId ?? store.parentChannelId }

    private var followButton: some View {
        let following = store.isFollowing == true
        return Button {
            Task { await store.setFollowing(!following) }
        } label: {
            Image(systemName: following ? "bell.fill" : "bell")
        }
        .accessibilityLabel(Text(following ? L10n.t("thread_action_unfollow_thread", "Unfollow thread") : L10n.t("thread_action_follow_thread", "Follow thread")))
        .raftLargeContent(systemImage: following ? "bell.fill" : "bell", label: following ? L10n.t("thread_action_unfollow_thread", "Unfollow thread") : L10n.t("thread_action_follow_thread", "Follow thread"))
        .accessibilityIdentifier("thread-follow")
    }

    /// The replies' stream: the ListViewKit list (`LVKSwitch`), or with `RAFT_LVK=0` (Debug) the
    /// SwiftUI scroll view.
    @ViewBuilder private var stream: some View {
        if usesLVK {
            lvkStream
        } else {
            scrollStream
        }
    }

    private var scrollStream: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                content
            }
            .scrollTargetLayout()
            .background(alignment: .top) {
                WindowAttachObserver(onAttach: {}, onScrollView: { attachScrollView($0) }).frame(width: 1, height: 1)
            }
            .coordinateSpace(name: AnchoredLanding.space)
            .padding(.bottom, 12)
            // Typing rows, others' replies and a streamed reply's growth push in on S (build 6 §6).
            .animation(.streamPush, value: StreamMotionKey(slots: typingHandoff.slots, messages: replies?.messages ?? [], currentUserId: workspace.currentUserId))
            // Never hidden past `revealed` (`AnchoredLanding.revealDeadline` after the replies arrive).
            .opacity((landing || (opening && startsAtBottom && !reachedBottom)) && !revealed ? 0 : 1)
        }
        .contentMargins(.top, headerInset, for: .scrollContent)
        // A tap on the messages ends writing. On the scroll view itself, inside the bottom bar:
        // over the whole page it also saw taps in the composer (As task, +, send) and dropped the
        // keyboard on each.
        .simultaneousGesture(TapGesture().onEnded {
            if composer.mentionQuery != nil { composer.dismissedQuery = composer.mentionQuery }
            composerFocused = false
        })
        .jumpToLatest(shown: farFromEnd && !landing && store.phase == .loaded, action: scrollToLatest)
        // The composer is the scroll view's own bottom bar (it insets the replies). No bottom
        // scroll edge: replies run under the composer's glass. The top edge follows the title
        // (`raftNavigationTitle`): soft under the status bar only.
        .safeAreaBar(edge: .bottom) {
            composerBar
        }
        .composerPageBottom()
        .scrollEdgeEffectStyle(.soft, for: .top)
        .scrollEdgeEffectHidden(true, for: .bottom)
        .scrollPosition($position)
        .defaultScrollAnchor(.top, for: .alignment)
        // Short content sits at the top (alignment): kept there as it grows. Pinning its bottom
        // instead pushed the parent up out of sight for a few frames when a reply was added.
        // While writing, a held thread keeps its end on the composer as the keyboard comes, short
        // or not (`holdWhileWriting`), as the channel does.
        .defaultScrollAnchor(((holdsBottom && (edges.overflows || composerFocused)) || holdingForOlder) ? .bottom : .top, for: .sizeChanges)
        .scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: StreamEdges.self) { geometry in
            StreamEdges(
                nearTop: geometry.visibleRect.minY < 600,
                atBottom: geometry.visibleRect.maxY >= geometry.contentSize.height - 60,
                overflows: geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom > geometry.containerSize.height
            )
        } action: { _, value in
            edges = value
        }
        .onScrollGeometryChange(for: StreamGeometry.self) { StreamGeometry($0) } action: { old, value in
            geometry = value
            if opening, startsAtBottom, !holdsBottom { holdsBottom = true }
            holdBottom(old: old, new: value)
            if opening, holdsBottom, !reachedBottom, store.phase == .loaded, value.visible > 0,
               value.contentHeight > value.visible, abs(value.top - value.maxTop) < 0.5 {
                reachedBottom = true
            }
        }
        .onScrollGeometryChange(for: Bool.self, of: isFarFromEnd) { _, far in farFromEnd = far }
        .onScrollPhaseChange { old, phase in
            scrollIdle = phase == .idle
            if phase == .interacting {
                touches += 1
                keyboard.follower.cancel()
                endHold.hold.reset()
                keyboard.dismissDrag = holdsBottom && composerFocused
                holdsBottom = false
                opening = false
            } else if phase == .idle, old == .interacting || old == .decelerating || old == .animating {
                // A scroll came to rest: held again when it rests pinned (build 6 §2), or taken
                // back along the keyboard by the release (its geometry may not be in yet).
                let repinned = keyboard.repinMoveStart != nil && keyboard.repinMoveStart == KeyboardMotion.shared.move?.start && KeyboardMotion.shared.isMoving()
                // Writing's own move to the end (`holdWhileWriting`), cut short by the keyboard's
                // rise, which takes the end on: still held (judged mid-move, the hold was dropped
                // and a swipe from the end then let the keyboard go with no re-pin).
                let writing = old == .animating && holdsBottom && KeyboardMotion.shared.isMoving()
                holdsBottom = repinned || writing || (edges.overflows && !landing && BottomPin.isPinned(top: geometry.top, endTop: geometry.maxTop, overflows: true))
            }
        }
        .onChange(of: edges.nearTop) { loadOlderIfNeeded() }
    }

    // MARK: ListViewKit stream

    /// The replies as a ListViewKit list (`LVKChatStream`), the composer its bottom bar as for
    /// the scroll view. The parent and the reply count are its first rows; it opens at its top
    /// there, on its newest replies, or on a reply (`LVKOpening`), once the replies are in.
    private var lvkStream: some View {
        LVKChatStream(
            items: lvkItems,
            topInset: headerInset,
            hasOlder: store.phase == .loaded && replies?.phase == .loaded && replies?.hasOlder == true,
            styleKey: "\(colorScheme)|\(typeSize)|\(messageTextSize.rawValue)|\(collapsesLong)",
            controller: lvk,
            landOn: lvkLanding,
            opensAtTop: lvkOpensAtTop,
            render: { lvkRow($0) },
            onNearTop: { lvkLoadOlder() },
            onTap: {
                if composer.mentionQuery != nil { composer.dismissedQuery = composer.mentionQuery }
                composerFocused = false
            },
            onPinned: { pinned in if holdsBottom != pinned { holdsBottom = pinned } },
            onFarFromEnd: { far in if farFromEnd != far { farFromEnd = far } },
            onLanded: { id in
                // Opened for a reply (search, Activity): shown with the highlight on, as the
                // SwiftUI thread's landing. Not the first unread reply (scrolled to, as before).
                guard let id, lvkLanding?.placement == .middle else { return }
                interactions.flash(id)
                focusedEntry = id
            }
        )
        .environment(\.quoteActions, quoteActions)
        .overlay(alignment: .bottom) { backToReplyOverlay }
        .overlay(alignment: .top) { lvkPhaseState }
        .jumpToLatest(shown: backToReply == nil && (farFromEnd || replies?.isDetached == true) && store.phase == .loaded) {
            Task {
                if let replies, replies.isDetached {
                    // A reply's window away from the newest (opened at it): the newest page
                    // replaces it, on its end once it is in.
                    await replies.jumpToLatest()
                    lvk.nextUpdate = .end(animated: false)
                } else {
                    lvk.scrollToBottom(animated: true)
                }
            }
        }
        .safeAreaBar(edge: .bottom) {
            composerBar
        }
        .composerPageBottom()
        .onChange(of: questionCards?.reveal) { _, request in
            if let request { revealQuestionCard(request) }
        }
    }

    /// A question card's field took the focus: its bottom over the composer, along the
    /// keyboard's rise (qcard-spec §4.4, `LVKChatContainer.revealBottom`).
    private func revealQuestionCard(_ request: QuestionRevealRequest) {
        // The thread's parent is its own row (`lvkParentId`), not `m:<id>`.
        lvk.revealBottom(of: request.messageId == store.parentMessageId ? Self.lvkParentId : request.rowId)
    }

    /// The parent's row id in the list.
    static let lvkParentId = "thread.parent"

    /// The rows: the parent and its reply count (headers), a spinner while the replies load, the
    /// older page's spinner, the replies and typing rows (`streamItems`), then the replies sent
    /// while the thread is created. None until the opening is decided (`lvkPhase`) but the
    /// parent shown while the replies load (`showsParentWhileLoading`).
    private var lvkItems: [LVKChatItem] {
        guard lvkPhase != .pending else { return [] }
        if case .failed = store.phase { return [] }
        var items: [LVKChatItem] = []
        if let parent = store.parent {
            let row = ChatRows.row(parent, directory: workspace.directory, currentUserId: workspace.currentUserId, thread: nil)
            items.append(LVKChatItem(id: Self.lvkParentId, kind: .header("parent"), row: row))
        }
        items.append(LVKChatItem(id: "thread.count", kind: .header("count|\(countText)")))
        if store.phase != .loaded || lvkPhase == .early {
            // Shown early: the replies join with the opening's placement (`lvkOpen`).
            items.append(LVKChatItem(id: "thread.loading", kind: .header("loading")))
        } else if let replies {
            if replies.isLoadingOlder { items.append(LVKChatItem(id: "lvk.older", kind: .loadingOlder)) }
            let entries = replyEntries(messages: replies.messages, pending: replies.pending)
            let firstId = entries.first?.id
            for item in streamItems(entries, replies: replies) {
                if TypingHandoff.isTypingId(item.id) {
                    let typingPresence = item.slot.map { workspace.directory.presence(forAgent: $0.agentId) }
                    items.append(LVKChatItem(id: item.id, kind: .typing(agentId: item.slot?.agentId, presence: typingPresence, entry: item.entry), row: item.entry.flatMap { replyRow($0)?.row }, first: item.entry?.id == firstId))
                } else if let entry = item.entry {
                    items.append(LVKChatItem(id: item.id, kind: .entry(entry), row: replyRow(entry)?.row, highlighted: interactions.highlightedId == entry.id, first: entry.id == firstId))
                }
            }
        }
        // Replies sent while the thread is being created (it has no store yet).
        if !store.pendingBeforeThread.isEmpty {
            let entries = replyEntries(messages: [], pending: store.pendingBeforeThread, early: true)
            for entry in entries {
                items.append(LVKChatItem(id: entry.id, kind: .entry(entry), row: replyRow(entry)?.row, first: entry.id == entries.first?.id))
            }
        }
        return items
    }

    private func lvkRow(_ item: LVKChatItem) -> AnyView {
        switch item.kind {
        case .entry(let entry):
            AnyView(entryView(entry, first: item.first))
        case .typing(let agentId, _, let entry):
            AnyView(typingItem(
                StreamItem(id: item.id, entry: entry, slot: agentId.map { TypingHandoff.Slot(agentId: $0, id: item.id) }),
                entries: replies.map { replyEntries(messages: $0.messages, pending: $0.pending) } ?? []
            ))
        case .loadingOlder:
            AnyView(LoadingOlderRow())
        case .header(let key):
            lvkHeader(key)
        }
    }

    /// The parent, the reply count and the replies' spinner, as the SwiftUI stream draws them
    /// (`content`).
    private func lvkHeader(_ key: String) -> AnyView {
        if key == "parent" {
            guard let parent = store.parent else { return AnyView(EmptyView()) }
            let row = ChatRows.row(parent, directory: workspace.directory, currentUserId: workspace.currentUserId, thread: nil)
            return AnyView(
                MessageRowView(row: row, context: context, showsAddReaction: !isPreview, interactive: !parent.isDeleted, actions: parentActions(row, parent))
                    .padding(.top, 12)
            )
        }
        if key == "loading" {
            return AnyView(
                ProgressView()
                    .tint(.raftTextSecondary)
                    .padding(.top, 8)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(Text(L10n.t("ios_loading", "Loading")))
            )
        }
        // "count|N replies".
        return AnyView(
            DateLine(text: countText, strong: true)
                .padding(.vertical, 16)
                .contentTransition(.numericText())
        )
    }

    /// Loading with nothing to show yet, or the load failed: over the (empty) list.
    @ViewBuilder private var lvkPhaseState: some View {
        switch store.phase {
        case .idle, .loading:
            if lvkPhase == .pending {
                ProgressView()
                    .tint(.raftTextSecondary)
                    .padding(.top, 120 + headerInset)
                    .accessibilityLabel(Text(L10n.t("ios_loading", "Loading")))
            }
        case .failed:
            LoadErrorView(title: L10n.t("ios_thread_error_load", "Could not load this thread"), top: 72 + headerInset) {
                Task { await store.start() }
            }
        case .loaded:
            EmptyView()
        }
    }

    /// Near the top: the older page (the list keeps the replies on screen as it comes in).
    private func lvkLoadOlder() {
        guard let replies, replies.phase == .loaded, replies.hasOlder, !replies.isLoadingOlder, !holdingForOlder else { return }
        holdingForOlder = true
        Task {
            await replies.loadOlder()
            try? await Task.sleep(for: .milliseconds(250))
            holdingForOlder = false
        }
    }

    /// The replies are in (`start()` has run): the list opens where `lvkOpening` says. Shown
    /// early at its top (the parent while they loaded), it is put there with the replies'
    /// rows, unless a finger has moved it since (`LVKChatController.Settle.row`).
    private func lvkOpen() {
        guard store.phase == .loaded, lvkPhase != .open else { return }
        let opening = Self.lvkOpening(replies: replies)
        if let focus = replies?.focusMessageId { workspace.collapse.expand(focus) }
        StreamLog.note("thread lvk opening \(opening) (phase \(lvkPhase), \(replies?.messages.count ?? 0) replies)")
        switch lvkPhase {
        case .open:
            return
        case .early:
            switch opening {
            case .top:
                break
            case .end:
                lvkOpensAtTop = false
                lvk.nextUpdate = .end(animated: false)
            case .row(let landing):
                lvk.nextUpdate = .row(landing)
            }
        case .pending:
            lvkOpensAtTop = opening != .end
            if case .row(let landing) = opening { lvkLanding = landing }
        }
        lvkPhase = .open
    }

    var body: some View {
        stream
        .background(Color.raftCanvas.ignoresSafeArea())
        .raftNavigationTitle(L10n.t("thread_reply_title", "Thread"), subtitle: subtitle, topInset: $headerInset) {
            if !isPreview { followButton.buttonStyle(FloatingHeaderButtonStyle()) }
        }
        .toolbar {
            if !isPreview {
            ToolbarItem(placement: .topBarTrailing) {
                followButton
            }
            }
        }
        .messageInteractions(interactions) { messageId, emoji in react(messageId, emoji) }
        // The lifted card's quote blocks: their authors' stickers, as in the list (§24).
        .environment(\.quoteActions, quoteActions)
        // Cards here follow the parent's channel (archived, previewed).
        .environment(\.questionCardChannelId, store.parentChannelId)
        .taskRefLinks(taskStore: workspace.taskStore, model: model)
        .photosPicker(isPresented: $pickingPhotos, selection: $photoItems, maxSelectionCount: 10, matching: .images)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            Task { addFiles(await AttachmentImport.load(items)) }
        }
        .fileImporter(isPresented: $importingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { addFiles(AttachmentImport.load(urls)) }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: sendTick)
        .sensoryFeedback(.impact(weight: .light), trigger: joinFlow.tapTick)
        .sensoryFeedback(.success, trigger: joinFlow.successTick)
        .sensoryFeedback(.error, trigger: joinFlow.errorTick)
        .task {
            await store.start()
            // The page before this one (same thread) can have gone after this one came.
            if !Task.isCancelled { store.isOnScreen = scenePhase == .active }
            if usesLVK {
                lvkOpen()
            } else {
                await scrollToStart()
            }
        }
        .onChange(of: store.phase) { _, phase in
            // Loaded after a failed load's retry (the first `start()` is followed by `.task`).
            if usesLVK, phase == .loaded { lvkOpen() }
        }
        .task(id: replies?.messages.isEmpty == false) {
            guard replies?.messages.isEmpty == false, !revealed else { return }
            try? await Task.sleep(for: AnchoredLanding.revealDeadline)
            revealed = true
        }
        .savedChecks(workspace.saved, ids: [store.parentMessageId] + (replies?.messages.map(\.id) ?? []), page: store.phase == .loaded ? (replies?.messages.first?.id ?? store.parentMessageId) : nil)
        .resolvesAvatars(workspace.directory, avatarNeeds)
        .subscribesAgentActivity(workspace, watchedAgentIds)
        .onAppear {
            store.isOnScreen = scenePhase == .active
            keyboard.follows = holdsBottom && !landing
            KeyboardMotion.shared.listen(keyboard.listener) { move in
                if usesLVK {
                    // A swipe on the list took the keyboard: the focus goes with it, on the
                    // keyboard's animation (as the channel's). The list follows by itself.
                    if !move.rises, composerFocused, lvk.draggedRecently {
                        withAnimation(KeyboardPresence.animation(move.timing, duration: move.duration)) { composerFocused = false }
                    }
                    return
                }
                keyboardMoveBegan(move)
            }
            if let scrollView = keyboard.scrollView, !keyboard.follower.isAttached { keyboard.follower.attach(scrollView) }
        }
        .onDisappear {
            store.isOnScreen = false
            KeyboardMotion.shared.stopListening(keyboard.listener)
            keyboard.follower.detach()
            workspace.pruneEmptyComposer(forKey: draftKey)
            // Answers waiting out their Undo go now (qcard-spec §8.1).
            questionCards?.flush()
        }
        .onChange(of: holdsBottom && !landing) { _, follows in keyboard.follows = follows }
        .onChange(of: composerFocused) { _, focused in
            if usesLVK {
                // Writing begins: the end held when it is in view or nearly (`holdEndForWriting`),
                // carried up with the composer inside the keyboard's resize. A thread opened at
                // its top is never moved ahead of the keyboard (b7 final4: 215–257pt in a frame).
                if focused { lvk.holdEndForWriting(reach: Self.writingReach) }
                return
            }
            if focused { holdWhileWriting() } else { keyboard.awaitsRise = false }
        }
        .onChange(of: scenePhase) { _, phase in store.isOnScreen = phase == .active }
        .onChange(of: store.errorMessage) { _, message in
            guard let message else { return }
            model.showToast(message)
            store.errorMessage = nil
        }
        .onChange(of: replies?.errorMessage) { _, message in
            guard let message else { return }
            model.showToast(message)
            replies?.errorMessage = nil
        }
    }

    /// Opens on the newest replies (`scrollToStart()`): many replies, none focused, no unread
    /// reply after the first. Known as soon as the replies are, so the list is held at the bottom
    /// from the first layout that has them instead of being moved there afterwards.
    private var startsAtBottom: Bool {
        guard let replies, replies.focusMessageId == nil, replies.messages.count > Self.repliesOpeningAtTop else { return false }
        if let marker = replies.unreadMarkerSeq, let first = replies.messages.first(where: { ($0.seq ?? 0) > marker }), first.id != replies.messages.first?.id {
            return false
        }
        return true
    }

    /// Keeps the last reply at the bottom while the list is held there: while it opens and
    /// whenever the content's height changes under it. By offset, not by the bottom edge (an
    /// edge position is resolved again on later layout passes and overshoots the end by the
    /// bottom bar's height).
    private func holdBottom(old: StreamGeometry, new: StreamGeometry) {
        // Older messages loading above keep the bottom too (the size-change anchor is the bottom then).
        guard holdsBottom, scrollIdle, !landing, store.phase == .loaded,
              new.visible > 0, new.contentHeight > new.visible else { return }
        // Writing began short of the end: put there by UIKit, carried by the anchor
        // (`holdWhileWriting`); the hold's request before the keyboard put it ~470pt down in one
        // frame and back.
        guard !keyboard.awaitsRise else { return }
        // The keyboard moves the end with the bottom size-change anchor, on its own curve; a
        // correction in its frames was a second writer (XIN 5902 B).
        guard !KeyboardMotion.shared.isMoving(), !keyboard.follower.outgrown else { return }
        // The keyboard's safe area laid out ahead of its notification (`KeyboardFollow.awaitsMove`).
        if KeyboardFollow.awaitsMove(visibleChange: new.visible - old.visible, keyboardInvolved: composerFocused || KeyboardPresence.shared.up, moving: false) {
            DispatchQueue.main.asyncAfter(deadline: .now() + KeyboardScrollFollower.notificationLag + 0.02) {
                guard !KeyboardMotion.shared.isMoving() else { return }
                holdBottom(old: geometry, new: geometry)
            }
            return
        }
        // A change of the visible height alone (the keyboard, the composer's height) is held too:
        // the bottom size-change anchor moves the end with it, and this only corrects what it left.
        guard case .offset(let target)? = endHold.hold.correction(top: new.top, target: new.maxTop), corrections.allow() else { return }
        position.scrollTo(y: target)
    }

    /// The replies' scroll view, once in a window: followed along the keyboard while held.
    private func attachScrollView(_ scrollView: UIScrollView) {
        keyboard.scrollView = scrollView
        StreamFrameSampler.shared.watch(scrollView)
        let keyboard = keyboard
        keyboard.follower.allowed = { [weak keyboard] in keyboard?.follows ?? false }
        keyboard.follower.holdsEnd = { [weak keyboard] in keyboard.map { $0.follows && !$0.awaitsRise } ?? false }
        keyboard.follower.onRelease = { releasedDuringRepin() }
        keyboard.follower.attach(scrollView)
    }

    /// Writing begins (the focus comes before the keyboard's layout): a thread whose last reply
    /// is in view, or a little short of it (a thread of a few replies opens on its parent), is
    /// held on its end, short or not, so the keyboard carries the replies up with the composer as
    /// in a channel (b7 round 2: the thread stayed at its top, the keyboard over its last
    /// replies). Short of it, it eases onto its end on the bar as the keyboard sets off (the
    /// bottom anchor carries only a list on its end: short of it, the list stayed put and the
    /// hold put it on the end in one frame after the keyboard), and at the keyboard's rise it is
    /// put on the end for the keyboard's insets and let go (`keyboardMoveBegan`, `awaitsRise`):
    /// the anchor then carries it along the rise. No correction runs until the rise
    /// (`holdBottom`): the hold's request before the keyboard put the list ~470pt down for a frame.
    private func holdWhileWriting() {
        guard !holdsBottom, !landing, scrollIdle, store.phase == .loaded, geometry.visible > 0,
              geometry.top >= geometry.maxTop - Self.writingReach else { return }
        if geometry.top < geometry.maxTop - 2, let end = keyboard.follower.endOffset {
            keyboard.awaitsRise = true
            withAnimation(.easeOut(duration: 0.2)) { position.scrollTo(y: end) }
        }
        holdsBottom = true
        keyboard.follows = true
    }

    /// How far short of its end a thread may be for writing to hold it (put there in one step).
    static let writingReach: CGFloat = 120

    /// The finger let go while a release re-pins the end (as the channel's
    /// `releasedDuringRepin`): the momentum the pan's end began, or a short thread's pull past
    /// its top, is stopped and the end taken back along the rest of the keyboard's move.
    private func releasedDuringRepin() {
        guard let start = keyboard.repinMoveStart, let move = KeyboardMotion.shared.move, move.start == start,
              CACurrentMediaTime() < move.start + move.duration + KeyboardMotion.settleMargin,
              let end = keyboard.follower.endOffset, let offset = keyboard.follower.offset else { return }
        keyboard.follower.shift(by: end - offset, along: move)
    }

    /// A keyboard move begins: the bottom size-change anchor alone moves the held end with it. A
    /// position still holding a request is let go (resolved again on the new insets, it put the
    /// list back for a frame). What the anchor left is corrected once the move has run.
    private func keyboardMoveBegan(_ move: KeyboardMotion.Move) {
        // A drag that began held let the keyboard go (still focused: a tap close drops the focus
        // first): the end is put back on the bar over the keyboard's last move, on its curve,
        // and held (as the channel's `backOnEndAlongKeyboard`).
        if keyboard.dismissDrag, composerFocused, !move.rises, let scrollView = keyboard.scrollView, !KeyboardPresence.fingerDown(on: scrollView), !landing {
            keyboard.dismissDrag = false
            keyboard.repinMoveStart = move.start
            holdsBottom = true
            if position.viewID != nil || position.edge != nil {
                var still = Transaction(animation: nil)
                still.disablesAnimations = true
                withTransaction(still) { position = ScrollPosition() }
            }
            // From UIKit's offset and insets: a short thread pulled past its top is taken back
            // along the keyboard too (by the new insets in one frame, it snapped 66–90pt).
            let end = keyboard.follower.endOffset ?? scrollView.contentOffset.y
            keyboard.follower.shift(by: end - scrollView.contentOffset.y, along: move)
            // The focus goes with it, on the keyboard's animation (as the channel's
            // `dropFocusAlongKeyboard`): dropped by UIKit once the keyboard was gone, the composer's
            // focused row folded away with no animation after it.
            withAnimation(KeyboardPresence.animation(move.timing, duration: move.duration)) { composerFocused = false }
        } else if move.rises {
            keyboard.dismissDrag = false
        }
        let wasAwaiting = keyboard.awaitsRise
        if move.rises { keyboard.awaitsRise = false }
        guard holdsBottom, !landing else { return }
        if wasAwaiting, move.rises, let end = keyboard.follower.endOffset {
            position.scrollTo(y: end)
            let start = move.start
            DispatchQueue.main.asyncAfter(deadline: .now() + move.duration + KeyboardMotion.settleMargin) {
                guard KeyboardMotion.shared.move?.start == start, position.y != nil else { return }
                var still = Transaction(animation: nil)
                still.disablesAnimations = true
                withTransaction(still) { position = ScrollPosition() }
            }
            return
        }
        // The hold's own request for the end too: resolved again on the keyboard's insets, it
        // drew the list ~340pt low for a frame as the keyboard came and stepped ~90pt at its end.
        if position.viewID != nil || position.edge != nil || position.y != nil {
            var still = Transaction(animation: nil)
            still.disablesAnimations = true
            withTransaction(still) { position = ScrollPosition() }
        }
        endHold.hold.reset()
        let start = move.start
        // The rise takes the held end along (as the channel's `holdAlongKeyboard`): the bottom
        // anchor does not move the offset for the keyboard's insets, and the hold's correction
        // after the move put a thread that fit the screen on its end in one 174pt frame (b7
        // final3: 216–270pt). After the layout of the keyboard's insets (in its turn, SwiftUI set
        // the offset back from its own).
        if move.rises {
            DispatchQueue.main.async {
                guard holdsBottom, !landing, KeyboardMotion.shared.move?.start == start,
                      let end = keyboard.follower.endOffset, let offset = keyboard.follower.offset else { return }
                keyboard.follower.move(by: end - offset, along: move)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + move.duration + KeyboardMotion.settleMargin + 0.02) {
            guard KeyboardMotion.shared.move?.start == start else { return }
            holdBottom(old: geometry, new: geometry)
        }
    }

    /// Many replies: the newest, or the focused / first unread one (§3-16).
    private func scrollToStart() async {
        guard !didScroll, let replies, !replies.messages.isEmpty else { return }
        defer { opening = false }
        didScroll = true
        if let focus = replies.focusMessageId {
            // 29c: hidden until it has landed, then shown with the highlight on (as ChatView).
            let id = replyEntries(messages: replies.messages, pending: replies.pending).entryId(forMessage: focus)
            landing = true
            targetFrame = nil
            landingTarget = id
            await AnchoredLanding.land(
                on: id,
                present: replyEntries(messages: replies.messages, pending: replies.pending).contains { $0.id == id },
                resting: .top,
                position: $position,
                geometry: { geometry },
                target: { targetFrame }
            )
            landingTarget = nil
            landing = false
            interactions.flash(id)
            focusedEntry = id
            return
        }
        try? await Task.sleep(for: .milliseconds(120))
        if let marker = replies.unreadMarkerSeq, let first = replies.messages.first(where: { ($0.seq ?? 0) > marker }), first.id != replies.messages.first?.id {
            position.scrollTo(id: replyEntries(messages: replies.messages, pending: replies.pending).entryId(forMessage: first.id), anchor: .top)
        } else if replies.messages.count > Self.repliesOpeningAtTop {
            holdsBottom = true
            if geometry.contentHeight > geometry.visible { position.scrollTo(y: geometry.maxTop) }
        }
    }

    private func loadOlderIfNeeded() {
        guard edges.nearTop, let replies, replies.phase == .loaded, replies.hasOlder, !replies.isLoadingOlder, !holdingForOlder else { return }
        holdingForOlder = true
        Task {
            await replies.loadOlder()
            try? await Task.sleep(for: .milliseconds(250))
            holdingForOlder = false
        }
    }

    // MARK: Content

    /// Up to this many replies, a thread opens at its top (the parent); more, on its newest
    /// replies (`startsAtBottom`).
    static let repliesOpeningAtTop = 4

    /// Opened for the first time (nothing held yet), the parent the opener holds is shown at
    /// once, with its reply count and a spinner where the replies come, instead of a blank page
    /// and a spinner until they have loaded (b7 acceptance: ~220ms on the Duo). Only when the
    /// thread opens at its top: one opening at a reply, or on its newest replies, is hidden until
    /// it is laid out there.
    static func showsParentWhileLoading(phase: ThreadStore.Phase, parentKnown: Bool, opensAtReply: Bool, expectedReplies: Int) -> Bool {
        guard phase == .idle || phase == .loading, parentKnown, !opensAtReply else { return false }
        return expectedReplies <= repliesOpeningAtTop
    }

    @ViewBuilder private var content: some View {
        let early = Self.showsParentWhileLoading(phase: store.phase, parentKnown: store.parent != nil, opensAtReply: store.opensAtReply, expectedReplies: store.parent?.threadSummary?.replyCount ?? 0)
        switch store.phase {
        case .idle where !early, .loading where !early:
            ProgressView()
                .tint(.raftTextSecondary)
                .padding(.top, 120)
                .accessibilityLabel(Text(L10n.t("ios_loading", "Loading")))
        case .failed:
            LoadErrorView(title: L10n.t("ios_thread_error_load", "Could not load this thread"), top: 72) {
                Task { await store.start() }
            }
        case .idle, .loading, .loaded:
            if let parent = store.parent {
                let row = ChatRows.row(parent, directory: workspace.directory, currentUserId: workspace.currentUserId, thread: nil)
                MessageRowView(row: row, context: context, showsAddReaction: !isPreview, interactive: !parent.isDeleted, actions: parentActions(row, parent))
                    .padding(.top, 12)
            }
            DateLine(text: countText, strong: true)
                .padding(.vertical, 16)
                .contentTransition(.numericText())
            if store.phase != .loaded {
                ProgressView()
                    .tint(.raftTextSecondary)
                    .padding(.top, 8)
                    .accessibilityLabel(Text(L10n.t("ios_loading", "Loading")))
            } else if let replies {
                if replies.isLoadingOlder { LoadingOlderRow() }
                let entries = replyEntries(messages: replies.messages, pending: replies.pending)
                ForEach(streamItems(entries, replies: replies)) { item in
                    if TypingHandoff.isTypingId(item.id) {
                        typingItem(item, entries: entries)
                    } else if let entry = item.entry {
                        entryView(entry, first: entry.id == entries.first?.id)
                    }
                }
            }
            // Replies sent while the thread is being created (it has no store yet).
            if !store.pendingBeforeThread.isEmpty {
                let entries = replyEntries(messages: [], pending: store.pendingBeforeThread, early: true)
                ForEach(entries) { entry in
                    entryView(entry, first: entry.id == entries.first?.id)
                }
            }
        }
    }

    /// The replies and the typing rows, a reply under its typing row's id (`TypingHandoff`).
    private func streamItems(_ entries: [ChatEntry], replies: ConversationStore) -> [StreamItem] {
        let tail = replies.messages.suffix(8).map { (entryId: "m:\($0.id)", agentId: $0.senderType == "agent" ? Optional($0.senderId) : nil) }
        typingHandoff.update(typing: replies.typingAgentIds, messages: Array(tail))
        return StreamItem.items(entries, handoff: typingHandoff)
    }

    @ViewBuilder private func typingItem(_ item: StreamItem, entries: [ChatEntry]) -> some View {
        // Adopted by its reply: the reply's agent and grouping (the avatar and name stay drawn).
        let replyAgent: (id: String, continuation: Bool)? = {
            guard case .message(let message, let continuation)? = item.entry?.kind, message.senderType == "agent" else { return nil }
            return (message.senderId, continuation)
        }()
        let agentId = item.slot?.agentId ?? replyAgent?.id
        TypingSlotItem(
            slot: item.slot,
            persona: agentId.map { workspace.directory.persona(type: "agent", id: $0, name: nil) },
            continuation: replyAgent?.continuation ?? (agentId.map { typingContinues($0, entries: entries) } ?? false),
            reply: { if let entry = item.entry { entryView(entry, first: entry.id == entries.first?.id) } },
            hasReply: item.entry != nil
        )
    }

    private func typingContinues(_ agentId: String, entries: [ChatEntry]) -> Bool {
        guard case .message(let message, _)? = entries.last?.kind, message.senderType == "agent", message.senderId == agentId,
              let date = message.createdDate else { return false }
        let age = Date().timeIntervalSince(date)
        return age >= 0 && age < 300 && Calendar.current.isDateInToday(date)
    }

    @ViewBuilder private func entryView(_ entry: ChatEntry, first: Bool) -> some View {
        // One view for a reply and this device's pending one (as `ChatView.entryView`): the
        // server's copy of a send keeps the entry id and turns the same row sent in place.
        if let item = replyRow(entry) {
            MessageRowView(
                row: item.row,
                context: context,
                continuation: item.continuation,
                showsAddReaction: !isPreview,
                highlighted: interactions.highlightedId == entry.id,
                interactive: !item.deleted,
                actions: item.actions
            )
            .accessibilityFocused($focusedEntry, equals: entry.id)
            .landingFrame(landingTarget == entry.id) { targetFrame = $0 }
            .padding(.top, first ? 0 : (item.continuation ? 6 : 16))
            .sentRowPushIn(item.row.pending?.createdAt)
        } else {
            switch entry.kind {
            case .date(let text):
                DateLine(text: text).padding(.top, first ? 0 : 16)
            case .system(let message), .taskHandoff(let message, _):
                SystemMessageRow(message: message)
                    .landingFrame(landingTarget == entry.id) { targetFrame = $0 }
                    .padding(.top, first ? 0 : 16)
            case .message, .pending:
                EmptyView()
            }
        }
    }

    private func replyRow(_ entry: ChatEntry) -> (row: MessageRowModel, continuation: Bool, deleted: Bool, actions: MessageRowActions)? {
        switch entry.kind {
        case .message(let message, let continuation):
            let row = ChatRows.row(message, directory: workspace.directory, currentUserId: workspace.currentUserId, thread: nil)
            return (row, continuation, message.isDeleted, replyActions(row, message))
        case .pending(let pending, let continuation):
            let row = ChatRows.row(pending, me: me)
            return (row, continuation, false, pendingActions(row, pending))
        default:
            return nil
        }
    }

    /// Replies with their date lines; the first line goes when it is the parent's day (the
    /// "N replies" line already separates them).
    private func replyEntries(messages: [Message], pending: [PendingSend], early: Bool = false) -> [ChatEntry] {
        var list = (early ? earlyTimeline : replyTimeline).entries(messages: messages, pending: pending, currentUserId: workspace.currentUserId, localSends: early ? [] : (replies?.localSendIds ?? []))
        if let first = list.first, case .date = first.kind,
           let parentDate = store.parent?.createdDate,
           let firstDate = messages.first?.createdDate ?? pending.first?.createdAt,
           Calendar.current.isDate(firstDate, inSameDayAs: parentDate) {
            list.removeFirst()
        }
        return list
    }

    // MARK: Composer

    /// Isolated into its own child view so composer keystrokes never invalidate `ThreadView.body`.
    private var composerBar: some View {
        ThreadComposerBarView(
            composer: composer,
            directory: workspace.directory,
            currentUserId: workspace.currentUserId,
            focus: $composerFocused,
            send: send,
            pickPhotos: { pickingPhotos = true },
            pickFiles: { importingFiles = true },
            isPickingAttachment: pickingPhotos || importingFiles,
            retryUpload: { id in
                composer.retryUpload(id, channelId: uploadChannelId, api: workspace.api, readOnly: model.preferences.readOnly)
            },
            join: isPreview ? joinFlow.bar(channelId: store.parentChannelId, name: parentChannelName, workspace: workspace, reduceMotion: reduceMotion) : nil,
            openQuote: { if let quote = composer.quote { jumpToQuoted(quote.messageId, from: nil) } },
            disabled: store.phase != .loaded && !isPreview
        )
    }

    private func addFiles(_ files: [UploadFile]) {
        guard !files.isEmpty else { return }
        composer.add(files, channelId: uploadChannelId, api: workspace.api, readOnly: model.preferences.readOnly)
    }

    private func send() {
        guard composer.canSend, !preparingSend else { return }
        guard !model.preferences.readOnly else {
            model.showToast(StoreError.readOnly.errorDescription ?? "")
            return
        }
        let draft = composer
        guard !draft.hasFailedUploads else {
            model.showToast(.above(draft.top, ComposerModel.failedUploadNotice))
            return
        }
        guard !draft.isTooLong else {
            model.showToast(.above(draft.top, ComposerModel.tooLongNotice))
            return
        }
        // As `ChatView.send`: images' previews are made off the main thread before the row joins.
        if draft.needsPreviews {
            preparingSend = true
            Task { @MainActor in
                await draft.preparePreviews()
                preparingSend = false
                if composer === draft { send() }
            }
            return
        }
        let files = draft.localAttachments()
        sendTick += 1
        if usesLVK {
            // The ListViewKit list: the row is appended (`ListView.append`) and the list springs
            // to its end; the composer collapses on S meanwhile (as `ChatView.send`). Away from
            // the newest replies (opened at one, a window around it), the newest page comes in
            // first and the list is put on its end at once.
            let away = replies?.isDetached == true
            if !away { lvk.revealsNextUpdate = true }
            var sent: String?
            var still = Transaction(animation: nil)
            still.disablesAnimations = true
            withTransaction(still) {
                sent = store.enqueueReply(
                    draft.text,
                    mentions: draft.resolvedMentions,
                    hasAttachments: !draft.attachments.isEmpty,
                    attachmentNames: draft.attachments.map(\.filename),
                    attachments: files,
                    quote: draft.quote
                )
            }
            withAnimation(.raftSend) { draft.sent = true }
            retire(draft)
            guard let randomId = sent else {
                lvk.nextUpdate = nil
                return
            }
            Task {
                if away, let replies {
                    await replies.jumpToLatest()
                    lvk.nextUpdate = .end(animated: false)
                }
                await store.deliverReply(randomId, uploads: draft)
            }
            return
        }
        // The row shows on the tap, marked as sending; thread creation, uploads and the request
        // follow. One S transaction (send-flow b6 #5), as in `ChatView.send`.
        var sent: String?
        withAnimation(.raftSend) {
            draft.sent = true
            sent = store.enqueueReply(
                draft.text,
                mentions: draft.resolvedMentions,
                hasAttachments: !draft.attachments.isEmpty,
                attachmentNames: draft.attachments.map(\.filename),
                attachments: files,
                quote: draft.quote
            )
        }
        retire(draft)
        guard let randomId = sent else { return }
        Task {
            await revealLatest()
            await store.deliverReply(randomId, uploads: draft)
            await revealLatest()
        }
    }

    private var draftKey: String { "thread:\(store.parentMessageId)" }

    /// As `ChatView.retire`: a new model once the collapse has run (#13).
    private func retire(_ draft: ComposerModel) {
        Task { @MainActor in
            let text = draft.text
            try? await Task.sleep(for: ComposerModel.retiresAfterCommit)
            guard composer === draft else { return }
            let next = draft.successor(sentText: text)
            workspace.setComposer(next, forKey: draftKey)
            var still = Transaction(animation: nil)
            still.disablesAnimations = true
            withTransaction(still) { composer = next }
        }
    }

    /// Animated to the newest reply, then held there. As the channel's (`ChatView.scrollToLatest`):
    /// from a few rows above the end (no frames of rows not laid out yet), held and settled once
    /// the animation has run (the completion of `withAnimation` runs at once for a scroll, and
    /// its settle cut the animation to a jump).
    private func scrollToLatest() {
        // By id: `scrollTo(edge:)` is a no-op here once the position has read as "bottom".
        guard let ids = replies.map({ replyEntries(messages: $0.messages, pending: $0.pending).map(\.id) }),
              let last = ids.last else { return }
        holdsBottom = false
        Task {
            if ids.count > Self.jumpApproachRows {
                let startTop = geometry.top
                position.scrollTo(id: ids[ids.count - 1 - Self.jumpApproachRows], anchor: .bottom)
                for _ in 0..<12 {
                    try? await Task.sleep(for: .milliseconds(17))
                    if abs(geometry.top - startTop) >= 0.5 { break }
                }
                try? await Task.sleep(for: .milliseconds(17))
            }
            let touches = touches
            withAnimation(.smooth(duration: 0.35)) {
                position.scrollTo(id: last, anchor: .bottom)
            }
            try? await Task.sleep(for: .seconds(0.35))
            for _ in 0..<20 where !scrollIdle { try? await Task.sleep(for: .milliseconds(17)) }
            guard self.touches == touches, scrollIdle else { return }
            holdsBottom = true
            // The animation ends where the lazy rows' estimates put the end.
            if geometry.contentHeight > geometry.visible, abs(geometry.top - geometry.maxTop) >= 0.5 {
                position.scrollTo(y: geometry.maxTop)
            }
        }
    }

    private static let jumpApproachRows = 6

    /// The newest reply at the bottom once its row is laid out, only when the thread is taller
    /// than the screen (short content needs no scroll; asking for the bottom edge then pushed the
    /// parent up out of sight for a few frames). At the end already: held there, by offset (the
    /// hold follows the content's height). Not an animated `scrollTo(edge: .bottom)`: the edge
    /// was resolved on the lazy rows' estimated height, past the end, and the list blanked or
    /// stood a screen up before coming back down. Scrolled up: within 1.5 screens on S, further
    /// put on the end at once (build 6 §3).
    private func revealLatest() async {
        await Task.yield()
        let distance = geometry.maxTop - geometry.top
        let pinned = holdsBottom || BottomPin.isPinned(top: geometry.top, endTop: geometry.maxTop, overflows: true)
        switch SendScroll.action(pinned: pinned, distance: distance, visible: geometry.visible, overflows: edges.overflows) {
        case .smooth:
            holdsBottom = false
            let touches = touches
            withAnimation(.streamPush) { position.scrollTo(y: geometry.maxTop) }
            try? await Task.sleep(for: .milliseconds(320))
            guard self.touches == touches else { return }
            holdsBottom = true
            if geometry.contentHeight > geometry.visible, abs(geometry.top - geometry.maxTop) >= 0.5 {
                position.scrollTo(y: geometry.maxTop)
            }
        case .hold:
            holdsBottom = true
            if scrollIdle, geometry.contentHeight > geometry.visible, abs(geometry.top - geometry.maxTop) >= 0.5 {
                position.scrollTo(y: geometry.maxTop)
            }
        case .jump:
            // Far up: on the end at once, no older replies passing by (build 6 §3), then held.
            guard let last = replies.flatMap({ replyEntries(messages: $0.messages, pending: $0.pending).last?.id }) else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { position.scrollTo(id: last, anchor: .bottom) }
            holdsBottom = true
            try? await Task.sleep(for: .milliseconds(34))
            if scrollIdle, geometry.contentHeight > geometry.visible, abs(geometry.top - geometry.maxTop) >= 0.5 {
                position.scrollTo(y: geometry.maxTop)
            }
        case .none:
            break
        }
    }

    // MARK: Actions

    private func react(_ messageId: String, _ emoji: String) {
        if messageId == store.parentMessageId, let parent = store.parent {
            Task {
                do {
                    try await workspace.toggleReaction(emoji, on: parent)
                } catch {
                    model.showToast(ErrorText.describe(error))
                }
            }
        } else {
            Task { await replies?.toggleReaction(emoji, on: messageId) }
        }
    }

    /// Preview: chips do nothing, long press offers Copy text / Copy link.
    private func previewActions(_ row: MessageRowModel, _ message: Message, isReply: Bool) -> MessageRowActions {
        var actions = MessageRowActions()
        actions.openAttachment = { open($0) }
        actions.copyText = { copy(row.plainText) }
        actions.copyLink = { copyLink(message, isReply: isReply) }
        actions.longPress = { frame in lift(row, message, frame: frame, isReply: isReply) }
        return actions
    }

    private func parentActions(_ row: MessageRowModel, _ message: Message) -> MessageRowActions {
        if isPreview { return previewActions(row, message, isReply: false) }
        var actions = MessageRowActions()
        actions.toggleReaction = { emoji in react(message.id, emoji) }
        actions.addReaction = { interactions.pickEmoji(for: message.id) }
        actions.openAttachment = { open($0) }
        actions.copyText = { copy(row.plainText) }
        actions.copyLink = { copyLink(message, isReply: false) }
        actions.replyInThread = { composerFocused = true }
        actions.toggleSaved = workspace.saved.toggleAction(for: message)
        actions.longPress = { frame in lift(row, message, frame: frame, isReply: false) }
        return actions
    }

    private func replyActions(_ row: MessageRowModel, _ message: Message) -> MessageRowActions {
        if isPreview { return previewActions(row, message, isReply: true) }
        var actions = MessageRowActions()
        actions.toggleReaction = { emoji in react(message.id, emoji) }
        actions.addReaction = { interactions.pickEmoji(for: message.id) }
        actions.openAttachment = { open($0) }
        actions.copyText = { copy(row.plainText) }
        actions.copyLink = { copyLink(message, isReply: true) }
        actions.replyInThread = { composerFocused = true }
        actions.toggleSaved = workspace.saved.toggleAction(for: message)
        actions.longPress = { frame in lift(row, message, frame: frame, isReply: true) }
        return actions
    }

    /// A failed reply: in the replies store, or the first reply whose thread was not created.
    private func retry(_ randomId: String) {
        Task {
            if store.pendingBeforeThread.contains(where: { $0.randomId == randomId }) {
                await store.retryBeforeThread(randomId)
            } else {
                await replies?.retry(randomId)
            }
        }
    }

    /// As `ChatView.deleteUnsent`: from the replies, or from before the thread existed.
    private func deleteUnsent(_ randomId: String) {
        let early = store.pendingBeforeThread.contains { $0.randomId == randomId }
        let replies = store.replies
        let taken = withAnimation(.raftSend) {
            early ? store.discardBeforeThread(randomId) : replies?.discard(randomId)
        }
        guard let removed = taken else { return }
        model.showToast(.unsentDeleted(over: composer.top) { [store] in
            withAnimation(.raftSend) {
                guard !early else { return store.restoreBeforeThread(removed) }
                replies?.restore(removed)
            }
        })
    }

    private func pendingActions(_ row: MessageRowModel, _ pending: PendingSend) -> MessageRowActions {
        var actions = MessageRowActions()
        actions.retry = { retry(pending.randomId) }
        actions.delete = { deleteUnsent(pending.randomId) }
        actions.copyText = { copy(row.plainText) }
        actions.longPress = { frame in
            composerFocused = false
            var items = [MessageMenuItem(id: "copy", title: L10n.t("file_preview_action_copy_text", "Copy text"), systemImage: "doc.on.doc") { copy(row.plainText) }]
            if case .failed(let reason) = pending.state {
                items.insert(MessageMenuItem(id: "retry", title: L10n.t("thread_send_failure_retry", "Retry"), systemImage: "arrow.clockwise") {
                    retry(pending.randomId)
                }, at: 0)
                items.append(MessageMenuItem(id: "delete", title: L10n.t("common_delete", "Delete"), systemImage: "trash", destructive: true) {
                    deleteUnsent(pending.randomId)
                })
                items.append(MessageMenuItem(id: "details", title: L10n.t("thread_send_failure_details", "Details"), systemImage: "info.circle") {
                    interactions.showFailure(reason)
                })
            }
            interactions.present(MessageActionTarget(row: row, frame: frame, context: context, reactionsEnabled: false, items: items, react: { _ in }, moreReactions: {}))
        }
        return actions
    }

    private func lift(_ row: MessageRowModel, _ message: Message, frame: CGRect, isReply: Bool) {
        composerFocused = false
        var items = [
            MessageMenuItem(id: "copy", title: L10n.t("file_preview_action_copy_text", "Copy text"), systemImage: "doc.on.doc") { copy(row.plainText) },
            MessageMenuItem(id: "link", title: L10n.t("thread_action_copy_link", "Copy link"), systemImage: "link") { copyLink(message, isReply: isReply) },
        ]
        QuestionCardMenu.insert(into: &items, message: message) { copy($0) }
        if !isPreview, let save = workspace.saved.menuItem(for: message) { items.insert(save, at: 0) }
        // §24.5: Quote first in a thread (no Reply in thread here).
        if !isPreview, QuoteReply.canQuote(message), !LVKRowLift.pressStartedOnQuote {
            items.insert(MessageMenuItem(id: "quote", title: L10n.t("ios_quote_action", "Quote"), systemImage: "text.quote") { [interactions] in
                presentAfterOverlay(interactions) { startQuote(message) }
            }, at: 0)
        }
        interactions.present(MessageActionTarget(
            row: row,
            frame: frame,
            context: context,
            reactionsEnabled: !isPreview,
            items: items,
            react: { emoji in react(message.id, emoji) },
            moreReactions: { interactions.pickEmoji(for: message.id) }
        ))
    }

    // MARK: Quotes (§24)

    /// A message of this thread (its parent or a reply).
    private func threadMessage(_ id: String) -> Message? {
        if store.parent?.id == id { return store.parent }
        return replies?.message(id: id)
    }

    private func quoteRowId(_ messageId: String) -> String {
        if store.parent?.id == messageId { return Self.lvkParentId }
        return replyEntries(messages: replies?.messages ?? [], pending: replies?.pending ?? []).entryId(forMessage: messageId)
    }

    private var quoteActions: QuoteActions {
        var actions = QuoteActions()
        actions.jump = { (quote: ResolvedQuote, from: String) in jumpToQuoted(quote.messageId, from: from) }
        actions.persona = { (quote: ResolvedQuote) -> Persona in
            if let original = threadMessage(quote.messageId) { return workspace.directory.persona(for: original) }
            return workspace.directory.persona(type: quote.author.type, id: "", name: quote.author.name)
        }
        actions.attachmentSuffix = { (quote: ResolvedQuote) -> String? in
            guard let original = threadMessage(quote.messageId) else { return nil }
            return QuoteDisplay.attachmentSuffix(original.attachments)
        }
        if !isPreview {
            actions.quoteSelection = { (messageId: String, text: String) in
                guard let message = threadMessage(messageId) else { return }
                startQuote(message, selection: text)
            }
        }
        actions.isHydrating = { (id: String) -> Bool in replies?.hydratingQuotes.contains(id) ?? false }
        return actions
    }

    private func startQuote(_ message: Message, selection: String? = nil) {
        let name = workspace.directory.persona(for: message).name
        guard let quote = ComposerQuote.make(message: message, authorName: name, selection: selection) else { return }
        withAnimation(.raftSend) { composer.quote = quote }
        composerFocused = true
    }

    /// §24.3: in the thread, scrolled to and flashed (Back to reply offered); otherwise the
    /// thread opens at it, or "isn't available".
    private func jumpToQuoted(_ messageId: String, from sourceId: String?) {
        let target = quoteRowId(messageId)
        if threadMessage(messageId) != nil, lvk.scrollToRow(target) {
            interactions.flash(target)
            focusedEntry = target
            if let sourceId { offerBackToReply(quoteRowId(sourceId)) }
            return
        }
        Task {
            do {
                guard let channelId = store.threadChannelId else { throw CancellationError() }
                _ = try await workspace.api.messageContext(messageId: messageId, channelId: channelId, before: 0, after: 0)
                model.push(.thread(ThreadRef(
                    parentChannelId: store.parentChannelId,
                    parentMessageId: store.parentMessageId,
                    threadChannelId: channelId,
                    title: store.title,
                    focusMessageId: messageId,
                    parent: store.parent
                )))
            } catch {
                model.showToast(L10n.t("ios_quote_unavailable", "Original message isn’t available"))
            }
        }
    }

    private func offerBackToReply(_ entryId: String) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            guard !lvk.isRowVisible(entryId) else { return }
            let back = QuoteReturn(entryId: entryId)
            withAnimation(JumpToLatest.animation(shown: true)) { backToReply = back }
            await QuoteReturn.waitOut(lvk, reply: entryId)
            if backToReply == back { withAnimation(JumpToLatest.animation(shown: false)) { backToReply = nil } }
        }
    }

    @ViewBuilder private var backToReplyOverlay: some View {
        if let back = backToReply {
            BackToReplyButton {
                withAnimation(JumpToLatest.animation(shown: false)) { backToReply = nil }
                if lvk.scrollToRow(back.entryId) { interactions.flash(back.entryId) }
                focusedEntry = back.entryId
            }
            .padding(.bottom, 12)
            .transition(.scale(scale: 0.8).combined(with: .opacity))
        }
    }

    private func open(_ attachment: MessageAttachment) {
        Task {
            do {
                interactions.previewURL = try await workspace.attachments.localFile(for: attachment)
            } catch {
                model.showToast(L10n.t("file_preview_download_failed", "Couldn’t download file. Try again."))
            }
        }
    }

    private func copy(_ text: String) {
        UIPasteboard.general.string = text
        model.showToast(L10n.t("common_copied", "Copied"))
    }

    private func copyLink(_ message: Message, isReply: Bool) {
        let thread = isReply ? store.threadChannelId.map { (channelId: $0, parentId: store.parentMessageId) } : nil
        let url = Permalink.message(
            base: model.environment.webURL,
            serverSlug: model.servers.selectedServer?.slug,
            channelId: store.parentChannelId,
            isDirectMessage: parentIsDirectMessage,
            messageId: message.id,
            thread: thread
        )
        UIPasteboard.general.url = url
        model.showToast(L10n.t("common_copied", "Copied"))
    }
}

/// The thread's keyboard follower and what it may do, by reference (read from UIKit callbacks).
@MainActor
final class ThreadKeyboardTrack {
    let follower = KeyboardScrollFollower()
    let listener = UUID()
    weak var scrollView: UIScrollView?
    var follows = false
    /// A drag that began held on the end with the keyboard up (it may take the keyboard down).
    var dismissDrag = false
    /// The keyboard move a drag's release took the end back along (as the channel's).
    var repinMoveStart: CFTimeInterval?
    /// Writing began short of the end (`holdWhileWriting`): no correction until the keyboard rises.
    var awaitsRise = false
}

/// Isolated composer bar for `ThreadView`: keeps keystroke observation out of `ThreadView.body`.
private struct ThreadComposerBarView: View {
    let composer: ComposerModel
    let directory: DirectoryStore
    let currentUserId: String
    var focus: FocusState<Bool>.Binding
    let send: () -> Void
    let pickPhotos: () -> Void
    let pickFiles: () -> Void
    let isPickingAttachment: Bool
    let retryUpload: (UUID) -> Void
    let join: ComposerJoin?
    let openQuote: () -> Void
    let disabled: Bool

    private var mentionCandidates: [MentionCandidate] {
        guard let query = composer.mentionQuery else { return [] }
        return directory.mentionMatches(query, excluding: currentUserId)
    }

    var body: some View {
        let candidates = mentionCandidates
        VStack(spacing: 8) {
            if let query = composer.mentionQuery, !candidates.isEmpty {
                MentionPicker(query: query, candidates: candidates, highlighted: min(composer.highlightedMention, candidates.count - 1)) { candidate in
                    composer.pick(candidate)
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            ComposerPanel(
                mode: .thread,
                model: composer,
                focus: focus,
                candidates: candidates,
                send: send,
                pickPhotos: pickPhotos,
                pickFiles: pickFiles,
                isPickingAttachment: isPickingAttachment,
                retryUpload: retryUpload,
                join: join,
                openQuote: openQuote
            )
            .disabled(disabled)
        }
        .composerBarInsets(focused: focus.wrappedValue)
        .animation(.smooth(duration: 0.2), value: candidates.isEmpty)
    }
}
