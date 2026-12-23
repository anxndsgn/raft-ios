import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// MARK: Rows from store data

@MainActor
enum ChatRows {
    static func row(_ message: Message, directory: DirectoryStore, currentUserId: String, thread: ThreadInfo?) -> MessageRowModel {
        MessageRowModel(
            id: message.id,
            persona: directory.persona(for: message),
            isMine: message.senderType == "user" && message.senderId == currentUserId,
            date: message.createdDate,
            text: message.content,
            mentions: message.mentions,
            attachments: message.isDeleted ? [] : message.attachments,
            reactions: message.isDeleted ? [] : message.reactions,
            thread: thread,
            state: message.isDeleted ? .deleted : .sent,
            message: message
        )
    }

    static func row(_ pending: PendingSend, me: Persona) -> MessageRowModel {
        let state: MessageRowModel.State = switch pending.state {
        case .sending: .pending
        case .failed(let reason): .failed(reason)
        }
        return MessageRowModel(
            id: pending.randomId,
            persona: me,
            isMine: true,
            date: pending.createdAt,
            text: pending.content,
            mentions: pending.mentions,
            // Drawn as the sent message will be (images from `LocalSendImages`, file cards);
            // names alone only for a row without them.
            attachments: pending.attachments,
            pendingAttachmentNames: pending.attachments.isEmpty ? pending.attachmentNames : [],
            state: state,
            pending: pending
        )
    }
}

/// Scroll facts the stream reacts to.
struct StreamEdges: Equatable {
    var nearTop: Bool
    var atBottom: Bool
    /// Within 600pt of the end: the next newer page loads (loaded from the oldest, the task page).
    var nearBottom = false
    /// The content is taller than the space it shows in (it can scroll).
    var overflows = true
}

/// The stream's scroll geometry, kept for landing on a message (29c). `top` is the content y at
/// the top of the visible area (under the bars); `visible` is that area's height.
struct StreamGeometry: Equatable {
    /// The visible top in the content (0: the content's top, under the top inset).
    var top: CGFloat = 0
    var visible: CGFloat = 0
    var contentHeight: CGFloat = 0
    /// `isFarFromEnd` of the same geometry.
    var far = false

    init() {}

    init(_ geometry: ScrollGeometry) {
        top = geometry.contentOffset.y + geometry.contentInsets.top
        visible = geometry.containerSize.height
        contentHeight = geometry.contentSize.height
        far = isFarFromEnd(geometry)
    }

    /// The largest visible-top content y: the content's end at the bottom of the visible area.
    var maxTop: CGFloat { max(contentHeight - visible, 0) }

    /// The visible-top content y that centres `frame`, kept inside the scrollable range.
    func centring(_ frame: CGRect) -> CGFloat {
        let wanted = frame.midY - visible / 2
        return min(max(wanted, 0), maxTop)
    }
}

/// The stream's last row end: in the content (`AnchoredLanding.space`) and on screen.
struct StreamEnd: Equatable {
    var content: CGFloat
    var screen: CGFloat
}

/// The stream's scroll facts that change on every frame of a scroll. A plain reference, not
/// observed: they are read by the scroll handlers, never by a body, so writing them does not
/// evaluate the page (and its rows) again.
@MainActor
final class StreamTrack {
    var geometry = StreamGeometry()
    var streamEnd: StreamEnd?
    var barTop: CGFloat?
    var farFromEnd = false
    var targetFrame: CGRect?
    /// Counts the user's scrolls (the phase turning to interacting).
    var touches = 0
    /// The geometry handlers' own scrolls, a few per run-loop turn (`ScrollCorrectionGate`).
    let corrections = ScrollCorrectionGate()
    /// The held end's corrections from the geometry (`EndHold`): one target, no second opinion.
    var endHold = EndHold()
    /// A send's jump to the end (§3) is in flight until then: the end marker's last report is
    /// from far up and the hold's offset from it would pull the stream back short of the end.
    var jumping = false
    /// The visible top the stream was last scrolled to by offset, until it is there
    /// (`scrollStream(toTop:)`).
    var requestedTop: CGFloat?
    /// A pinned send's lift (`SendLift`) is in flight: the stream is anchored at its top, the
    /// hold stands aside, and the lift is drawn (`followOffset`) until it is committed.
    var lifting = false
    /// The send whose lift is in flight (a later send takes it over); 0: none.
    var liftSend = 0
    /// The stream and the composer as the send was tapped (the stream does not scroll until the
    /// commit).
    var liftStart = SendLift.Start(top: 0, visible: 0, barTop: 0)
    /// The sent row is laid out (the end moved): the lift is drawn from then on.
    var liftRowIn = false
    /// The lift drawn so far.
    var lift: CGFloat = 0
    /// Counts the lift's targets: a commit waits for the last one's spring.
    var liftStep = 0
    /// Between the send's tap and its row joining (the top anchor going in): taps are ignored.
    var liftStarting = false
    /// The sent row has joined but the composer has not cleared yet: the lift waits for the
    /// clear, so they start in one transaction (send-flow b6 #13).
    var liftHeld = false
    /// A send waits for its images' previews (`ComposerModel.preparePreviews`): taps are ignored.
    var preparingSend = false
    /// The stream's scroll view, to commit a lift on it directly (`commitLift`).
    weak var scrollView: UIScrollView?
    /// The stream motion last followed (`StreamFollow`).
    var motionKey: StreamMotionKey?
    /// Draws keyboard offset changes that came without the keyboard's animation along it.
    let keyboardFollower = KeyboardScrollFollower()
    /// A `ViewportGuard` check is scheduled for the next turn.
    var viewportCheckPending = false
    /// The guard's writes this visit (`ViewportGuard.Budget`).
    var viewportBudget = ViewportGuard.Budget()
    /// This visit has not touched the list yet (no drag, no tap): the guard's first case.
    var untouched = true
    /// The keyboard move whose end is awaited (a settle once it has run).
    var keyboardMoveStart: CFTimeInterval?
    /// The keyboard's rise laid out ahead of its notification while held: the end is taken
    /// along it once the move is known (`holdAlongKeyboard`).
    var risePending = false
    /// The keyboard move a drag's release took the end back along (`backOnEndAlongKeyboard`):
    /// held through it, whatever the release's own phase change finds.
    var repinMoveStart: CFTimeInterval?
    /// Held on the end and not landing elsewhere: the end follows the keyboard.
    var followsKeyboard = false
}

/// What the chat derives from its store, kept until the inputs change: the page's body runs on
/// every store change (a typing agent, a presence update), and rebuilding the timeline, the
/// channel lookups and the avatar needs walked (and date-parsed) every loaded message each time.
@MainActor
final class ChatDerived {
    private var entriesInput: (messages: [Message], pending: [PendingSend], user: String, localSends: Set<String>, day: Date)?
    private var entriesValue: [ChatEntry] = []
    private var channelsInput: [Channel]?
    private var channelsValue: (names: Set<String>, idsByName: [String: String]) = ([], [:])
    private var needsInput: (channelId: String, messages: [Message], threads: [String: ThreadInfo])?
    private var needsValue = AvatarNeeds()
    private var idsInput: [Message]?
    private var idsValue: [String] = []

    func entries(messages: [Message], pending: [PendingSend], currentUserId: String, localSends: Set<String> = []) -> [ChatEntry] {
        // The day is part of the input: date lines read "Today" / "Yesterday".
        let day = Calendar.current.startOfDay(for: Date())
        if let input = entriesInput, input.day == day, input.user == currentUserId, input.messages == messages, input.pending == pending, input.localSends == localSends {
            return entriesValue
        }
        entriesValue = ChatTimeline.entries(messages: messages, pending: pending, currentUserId: currentUserId, localSends: localSends)
        entriesInput = (messages, pending, currentUserId, localSends, day)
        return entriesValue
    }

    func channelNames(_ channels: [Channel]) -> (names: Set<String>, idsByName: [String: String]) {
        if channelsInput == channels { return channelsValue }
        channelsValue = (
            Set(channels.map { $0.name.lowercased() }),
            Dictionary(channels.map { ($0.name.lowercased(), $0.id) }, uniquingKeysWith: { first, _ in first })
        )
        channelsInput = channels
        return channelsValue
    }

    /// The people of the loaded messages and their reply previews; the channel's roster first.
    func avatarNeeds(channelId: String, messages: [Message], threads: [String: ThreadInfo]) -> AvatarNeeds {
        if let input = needsInput, input.channelId == channelId, input.messages == messages, input.threads == threads { return needsValue }
        var needs = AvatarNeeds()
        needs.add(channel: channelId)
        for message in messages {
            needs.add(type: message.senderType, id: message.senderId, avatarURL: message.senderAvatarUrl)
        }
        for thread in threads.values {
            for reply in thread.latestReplies {
                needs.add(type: reply.senderType, id: reply.senderId, avatarURL: reply.senderAvatarUrl)
            }
        }
        needsValue = needs
        needsInput = (channelId, messages, threads)
        return needs
    }

    func ids(_ messages: [Message]) -> [String] {
        if idsInput == messages { return idsValue }
        idsValue = messages.map(\.id)
        idsInput = messages
        return idsValue
    }
}

/// Jump to latest (5595): a glass circle centred 12pt above the bottom bar, shown while the list
/// is more than a screen from its end. An overlay of the scroll view, under its bottom bar: the
/// bar insets the scroll view's safe area, so the button stands on the bar's top and moves with it
/// (the keyboard, the composer growing), and it never changes the bar's height, so the list does
/// not move. It is not drawn from the bar itself: the bar is hosted on its own, and a button
/// standing above the bar's bounds there was drawn but never hit (taps went to the list).
struct JumpToLatestButton: View {
    let isShown: Bool
    /// Messages that arrived while the stream was not pinned (build 6 §2), on a badge.
    var count = 0
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.down")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .glassEffect(.regular.interactive(), in: .circle)
                .overlay(alignment: .topLeading) {
                    if count > 0 {
                        // The unread count's sticker (Home), over the button's right edge. It
                        // starts right of the arrow whatever its digits, clear of it by 2pt or
                        // more, and grows outwards.
                        RaftSticker(kind: .count(count))
                            .offset(x: 34, y: -6)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .animation(.streamPush, value: count)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(L10n.t("ios_jump_to_latest", "Jump to latest")))
        .accessibilityValue(Text(verbatim: count > 0 ? L10n.f("ios_unread_count_a11y", "%1$d unread", count) : ""))
        .accessibilityHint(Text(L10n.t("ios_jump_to_latest_hint", "Scrolls to the newest message")))
        .accessibilityIdentifier("jump-to-latest")
        .scaleEffect(isShown ? 1 : 0.8)
        .opacity(isShown ? 1 : 0)
        .allowsHitTesting(isShown)
        .accessibilityHidden(!isShown)
        .animation(JumpToLatest.animation(shown: isShown), value: isShown)
    }
}

extension View {
    /// The jump-to-latest button over this scroll view, its bottom 12pt above the top of the
    /// bottom bar. Apply it to the scroll view before `safeAreaBar(edge: .bottom)`: the overlay
    /// keeps to the safe area, whose bottom is then the bar's top.
    /// `unread`: its count below the visible area is the number (channels and DMs); it changes as
    /// the list scrolls and is read by the button alone.
    func jumpToLatest(shown: Bool, count: Int = 0, unread: FirstUnread? = nil, action: @escaping () -> Void) -> some View {
        overlay(alignment: .bottom) {
            JumpToLatestOverlay(shown: shown, count: count, unread: unread, action: action)
        }
    }
}

/// The jump-to-latest button, kept down while a question card's field has the keyboard: the
/// card sits on the composer then, and the button would cover its field or Answer (qcard-spec
/// §4.4, build 9 qcard review).
private struct JumpToLatestOverlay: View {
    @Environment(QuestionCardCenter.self) private var questionCards: QuestionCardCenter?
    let shown: Bool
    let count: Int
    let unread: FirstUnread?
    let action: () -> Void

    var body: some View {
        JumpToLatestButton(isShown: shown && questionCards?.fieldFocus == nil, count: unread?.below ?? count, action: action)
            .padding(.bottom, 12)
    }
}

/// Bounds the scroll corrections a stream makes from its own scroll-geometry handlers (holding
/// the end, settling on the bar, re-anchoring) to a few per run-loop turn.
///
/// Those handlers run inside the layout pass that changed the geometry, and a correction is a
/// new layout pass with a new geometry. When two corrections disagree on where the end is (the
/// offset hold and the by-id re-anchor are 12pt apart, and an offset scroll was resolved again
/// 94pt past the end), each undoes the other and the passes never end: the main thread spun in
/// one Core Animation commit and the app froze (iPhone Duo folded, the composer wrapping to a
/// second line over the keyboard: a visible height of 166pt, so the 94pt overshoot read as past
/// the end). On a device that is the watchdog's 0x8BADF00D. A real correction needs one or two
/// passes; past the budget the position is left until the next turn.
@MainActor
final class ScrollCorrectionGate {
    static let perTurn = 6
    private(set) var used = 0
    /// Corrections refused because the turn's budget was spent (a fight between corrections).
    private(set) var refused = 0
    private let nextTurn: (@escaping @MainActor @Sendable () -> Void) -> Void

    init(nextTurn: @escaping (@escaping @MainActor @Sendable () -> Void) -> Void = { work in
        DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
    }) {
        self.nextTurn = nextTurn
    }

    /// Whether a correction may be made now (and counts it).
    func allow() -> Bool {
        if used == 0 {
            nextTurn { [weak self] in self?.used = 0 }
        }
        guard used < Self.perTurn else {
            refused += 1
            return false
        }
        used += 1
        return true
    }
}

/// Whether the visible area's bottom is more than a screen (the visible height) above the end.
func isFarFromEnd(_ geometry: ScrollGeometry) -> Bool {
    geometry.contentSize.height - geometry.visibleRect.maxY > geometry.containerSize.height
}

/// Opening at a message (29c). The stream stays hidden until the row is where it will stay, so it
/// lands once: centred when it can be, else as near the centre as the content allows (at the
/// top or the bottom). The last step is an offset, not "this id at the centre": an id-based
/// position is resolved again on later layout passes (the flash ending was one), and with the
/// estimated sizes of lazy rows that moved the content 60–70pt past its end and back.
///
/// The landing always ends, by `deadline` at the latest: a target that is not in the stream, or
/// whose frame is never reported, lands on the stream's resting edge instead (still as an offset).
/// Left on the id, a short stream could stay scrolled out of sight until the user scrolled.
@MainActor
enum AnchoredLanding {
    nonisolated static let space = "anchored-stream"
    /// How long the target row has to report its frame before the stream is shown anyway.
    static let deadline: Duration = .milliseconds(300)
    /// The longest a stream stays hidden (a landing, the first settle), from its messages' arrival.
    static let revealDeadline: Duration = .seconds(1)

    /// The final position.
    enum Step: Equatable {
        /// A visible-top content y.
        case offset(CGFloat)
        /// No usable geometry yet: the edge the stream rests on.
        case edge(Edge)
    }

    /// Where the stream ends up: the target centred (clamped to the content), else the resting
    /// edge as an offset. Short content (shorter than the visible area) clamps to 0.
    static func finalStep(frame: CGRect?, geometry: StreamGeometry, resting: Edge) -> Step {
        guard geometry.visible > 0 else { return .edge(resting) }
        if let frame { return .offset(geometry.centring(frame)) }
        return .offset(resting == .top ? 0 : geometry.maxTop)
    }

    static func land(
        on entryId: String,
        present: Bool,
        resting: Edge,
        position: Binding<ScrollPosition>,
        geometry: () -> StreamGeometry,
        target: () -> CGRect?
    ) async {
        func apply(_ step: Step) {
            switch step {
            case .offset(let y): position.wrappedValue.scrollTo(y: y)
            case .edge(let edge): position.wrappedValue.scrollTo(edge: edge)
            }
        }
        // Not loaded (another page, or not a row of this stream): nothing to wait for.
        guard present else {
            apply(finalStep(frame: nil, geometry: geometry(), resting: resting))
            try? await Task.sleep(for: .milliseconds(50))
            return
        }
        let clock = ContinuousClock()
        let start = clock.now
        position.wrappedValue.scrollTo(id: entryId, anchor: .center)
        // Two layout passes: the lazy rows around the target are measured.
        try? await Task.sleep(for: .milliseconds(100))
        position.wrappedValue.scrollTo(id: entryId, anchor: .center)
        try? await Task.sleep(for: .milliseconds(60))
        while target() == nil, clock.now - start < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(20))
        }
        // Always, even when already there: the position then holds an offset, not the id.
        apply(finalStep(frame: target(), geometry: geometry(), resting: resting))
        try? await Task.sleep(for: .milliseconds(50))
    }
}

extension View {
    /// The row's frame in the stream's content, reported while it is the landing target. Always
    /// attached (not `if`): switching would rebuild the row when the landing ends.
    func landingFrame(_ isTarget: Bool, _ report: @escaping (CGRect) -> Void) -> some View {
        onGeometryChange(for: CGRect?.self) { isTarget ? $0.frame(in: .named(AnchoredLanding.space)) : nil } action: { frame in
            if let frame { report(frame) }
        }
    }
}

// MARK: 09 / 10 / 11 / 12 / 13 / 14 / 15 Chat

struct ChatView: View {
    let store: ConversationStore
    let ref: ConversationRef
    /// The task page (42): the head above the discussion, its title, menu and composer.
    let task: TaskPageContext?
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    /// The clear button over the DM header's avatar is held down: the header dims (§16.15).
    @State private var dmHeaderPressed = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(QuestionCardCenter.self) private var questionCards: QuestionCardCenter?
    @State private var composer: ComposerModel
    @State private var interactions = MessageInteractions()
    @FocusState private var composerFocused: Bool
    @State private var position = ScrollPosition(edge: .bottom)
    /// The list is held on its last message (`holdBottom`): from the start, unless it opens at a
    /// message; after a scroll, when it comes to rest at the bottom.
    @State private var holdsBottom: Bool
    /// Until the first settle in `start()`: the bars' insets and the rows' real heights arrive
    /// over the first layout passes, and the list is kept on its last message through all of them.
    @State private var opening = true
    @State private var scrollIdle = true
    @State private var edges = StreamEdges(nearTop: false, atBottom: true)
    @State private var holdingForOlder = false
    @State private var showsBanner = false
    @State private var showsSpinner = false
    @State private var didFocus = false
    /// Opening at a message: the stream is hidden until it has landed there (29c).
    @State private var landing: Bool
    /// A pinned send's lift (`SendLift`): the size-change anchor is the top while it runs.
    @State private var sendLift = false
    /// The scroll facts written on every frame of a scroll (`StreamTrack`): not observed, so a
    /// scroll does not evaluate this page's body (and every visible row) again on each frame.
    @State private var track = StreamTrack()
    /// This page's registration with `KeyboardMotion`.
    @State private var keyboardListener = UUID()
    private var geometry: StreamGeometry {
        get { track.geometry }
        nonmutating set { track.geometry = newValue }
    }
    /// Where the last row really ends (`StreamEnd`) and the bottom bar's top, on screen.
    private var streamEnd: StreamEnd? {
        get { track.streamEnd }
        nonmutating set { track.streamEnd = newValue }
    }
    private var barTop: CGFloat? {
        get { track.barTop }
        nonmutating set { track.barTop = newValue }
    }
    /// Opening on the last message: the list stays hidden until both the scroll geometry and
    /// the laid-out last row agree it is there. The first passes placed it the bottom bar's height
    /// (86pt) past its end, then corrected it, which flashed.
    @State private var endSettled = false
    /// The messages were already loaded when the page was created (a held store): the list is
    /// laid out on its end in its first pass and is shown from the first frame, through the push.
    @State private var loadedAtOpen: Bool
    /// Set `AnchoredLanding.revealDeadline` after the messages are loaded: whatever the landing or
    /// the settle is doing, the stream is never left hidden past it.
    @State private var revealed = false
    /// More than a screen from the end (the scroll geometry's estimate).
    private var farFromEnd: Bool {
        get { track.farFromEnd }
        nonmutating set { track.farFromEnd = newValue }
    }
    /// `showsFarFromEnd`, kept as state that changes only when it flips: the jump-to-latest button.
    @State private var jumpShown = false
    /// `isPinnedNow`, kept as state that changes only when it flips: the button goes on the frame
    /// a jump to latest lands, with messages still counted as unseen (`JumpToLatest`).
    @State private var jumpAtEnd = false
    /// A jump to latest is running, and whether it has landed: the button stays until it has.
    @State private var jumpingToLatest = false
    @State private var jumpLanded = false
    @State private var landingTarget: String?
    private var targetFrame: CGRect? {
        get { track.targetFrame }
        nonmutating set { track.targetFrame = newValue }
    }
    /// Derived rows and lookups, rebuilt only when the store's data changes.
    @State private var derived = ChatDerived()
    /// The typing rows and the replies that take their place (build 6 §6).
    @State private var typingHandoff = TypingHandoff()
    /// The rows drawn this far below their place, going to 0 on S (`StreamFollow`).
    @State private var followOffset: CGFloat = 0
    /// The newest message's seq when the stream stopped being pinned: what came after it is the
    /// jump-to-latest count (build 6 §2).
    @State private var unpinnedAfterSeq: Int64?
    /// A drag that began pinned with the keyboard up: when it takes the keyboard down, it was a
    /// swipe to end writing, not a scroll up, and the stream goes back on its end (build 6 §2).
    @State private var dismissDrag = false
    /// VoiceOver lands on the message the conversation opened at (29c).
    @AccessibilityFocusState private var focusedEntry: String?
    /// This visit's unread messages: the pill, the line, the count below (batch 2 §3).
    @State private var unread: FirstUnread
    /// DM top capsule live activity session (Agent DMs only, strictly in-memory).
    @State private var dmActivity: DMActivityTracker?
    @State private var dmActivityAnchor = DMActivityAnchor()
    @State private var dmActivityListenerId: UUID?
    @AccessibilityFocusState private var dmCapsuleFocus: DMCapsuleFocus?
    @State private var pickingPhotos = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var takingPhoto = false
    @State private var importingFiles = false
    @State private var sendTick = 0
    @State private var joinFlow = ChannelJoinFlow()
    /// The "working here" capsule's content, held against flicker (650ms per change, 400ms
    /// before it goes), and its list sheet.
    @State private var workingHere = WorkingHereThrottle()
    @State private var showsWorkingHere = false
    /// An agent row tapped in the sheet: opened once the sheet is gone.
    @State private var workingHereOpens: String?
    /// The floating glass title's bottom + 8 (`floatingGlassHeader`): the messages start under it.
    @State private var headerInset: CGFloat = 0
    /// "Create task from message" (43b): the message the New task sheet is open for.
    @State private var newTaskFrom: Message?
    /// §24.3: after a quote's jump, the reply it came from (Back to reply).
    @State private var backToReply: QuoteReturn?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    /// A task page whose discussion is short: it opens at the top, the head in view (§15.5).
    @State private var opensAtTop: Bool
    /// The ListViewKit list's handle (`LVKSwitch`: every conversation, the task page's discussion).
    @State private var lvk = LVKChatController()
    /// The ListViewKit list's landing (search, Activity, a notification → a message): the row it
    /// opens centred on (`LVKChatContainer.landing`), set once the window around it is in.
    @State private var lvkLandOn: LVKLanding?
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(MessageTextSize.storageKey) private var messageTextSize: MessageTextSize = defaultMessageTextSize
    /// §23.7: turning it on or off measures every row again (the reading position kept).
    @AppStorage(MessageCollapse.storageKey) private var collapsesLong = false

    init(store: ConversationStore, ref: ConversationRef, task: TaskPageContext? = nil, composer: ComposerModel = ComposerModel(), unread: UnreadEntry? = nil) {
        self.store = store
        self.ref = ref
        self.task = task
        _composer = State(initialValue: composer)
        _unread = State(initialValue: FirstUnread(entry: unread))
        let top = ref.focusMessageId == nil && (task?.opensAtTop(loadedCount: store.phase == .loaded ? store.messages.count : nil) ?? false)
        _opensAtTop = State(initialValue: top)
        if top { _position = State(initialValue: ScrollPosition(edge: .top)) }
        // Also held back: a window left in the middle of the history, until the newest page is in.
        _landing = State(initialValue: ref.focusMessageId != nil || (task == nil && store.isDetached))
        _holdsBottom = State(initialValue: ref.focusMessageId == nil && !top)
        _loadedAtOpen = State(initialValue: store.phase == .loaded)
        _showsSpinner = State(initialValue: store.phase == .idle || store.phase == .loading)
    }

    /// The stream is hidden while it lands on a message (29c), and while the first page that
    /// arrives after the page opened settles on its end (its first passes place it past the end,
    /// then correct it). Never past `revealed`.
    private var isHidden: Bool {
        guard store.phase == .loaded, !revealed else { return false }
        return landing || (opening && holdsBottom && !endSettled && !loadedAtOpen)
    }

    private var isDirectMessage: Bool { store.kind == .directMessage }
    /// A task's conversation, opened from Activity: read-only, no threads or links.
    private var isTask: Bool { store.kind == .task }
    /// An unjoined channel opened from Browse (§11 26): read-only, with the Join bar.
    private var isPreview: Bool { store.kind == .channel && workspace.channelList.isPreview(store.channelId) }

    /// The "working here" capsule: joined, unarchived regular channels only (not DMs, threads,
    /// task chats, an agent's lounge or a preview).
    private var workingHereEligible: Bool {
        guard store.kind == .channel, task == nil, !isPreview,
              let channel = workspace.channelList.channel(id: store.channelId) else { return false }
        return channel.joined && !channel.isArchived && channel.isBrowsable
    }
    private var memberCount: Int? { workspace.channelList.memberCount(store.channelId) }

    private var context: ChatContext {
        let names = derived.channelNames(workspace.channelList.channels)
        return ChatContext(
            currentUserId: store.currentUserId,
            channelNames: names.names,
            directory: workspace.directory,
            attachments: workspace.attachments,
            taskScopeChannelId: taskScopeChannelId,
            taskStore: workspace.taskStore,
            channelIdsByName: names.idsByName
        )
    }

    /// A bare `#12` is a task of this channel or DM; in a task conversation, of the task's channel.
    private var taskScopeChannelId: String? {
        if let task { return task.channelId }
        guard isTask else { return store.channelId }
        return store.messages.lazy.compactMap { $0.conversationContext?.parentChannelId }.first
    }

    private var entries: [ChatEntry] {
        derived.entries(messages: store.messages, pending: store.pending, currentUserId: store.currentUserId, localSends: store.localSendIds)
    }

    private var isEmpty: Bool {
        store.phase == .loaded && store.messages.isEmpty && store.pending.isEmpty && !store.hasOlder
    }

    private var topic: String? {
        let text = workspace.channelList.channel(id: store.channelId)?.description
        return text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : PlainText.preview($0) }
    }

    private var me: Persona {
        let user = model.session.user
        return workspace.directory.persona(type: "user", id: store.currentUserId, name: user?.displayName ?? user?.name, avatarURL: user?.avatarUrl)
    }

    private var peer: Persona? {
        guard isDirectMessage, let dm = workspace.channelList.directMessage(id: store.channelId) else { return nil }
        return workspace.directory.persona(type: dm.peerType == "agent" ? "agent" : "user", id: dm.peerId, name: dm.peerDisplayName ?? dm.peerName, avatarURL: dm.peerAvatarUrl)
    }

    /// The peer the DM header (33a) shows; `nil` in channels and tasks, and in a DM whose row has
    /// not loaded yet (the system title shows the name until then).
    private var dmHeaderPeer: Persona? { isDirectMessage ? peer : nil }

    private var dmAgentPeerId: String? {
        guard let peer = dmHeaderPeer, peer.kind == .agent, !peer.id.isEmpty else { return nil }
        return peer.id
    }

    private var isGuestRole: Bool {
        let role = workspace.agents.serverRole ?? workspace.taskStore.serverRole ?? ""
        return role.lowercased() == "guest"
    }

    /// Opens the DM info page from ⓘ and the header. `nil`: there is no such page yet, and
    /// §10-2 hides entries without a target, so neither is shown as a button.
    private var dmInfo: (() -> Void)? { nil }

    /// A DM with an agent: its header opens the agent's page (§16.15); not for a deleted or
    /// gone agent.
    private func dmAgentDetail(_ peer: Persona) -> (() -> Void)? {
        guard peer.kind == .agent, !peer.id.isEmpty else { return nil }
        let store = workspace.agents
        if store.missing.contains(peer.id) || store.agent(peer.id)?.isDeleted == true { return nil }
        return { [model] in model.push(.agent(peer.id)) }
    }

    /// The DM's name in the title: "XIN (you)" for a DM with yourself.
    private var peerTitle: String? {
        guard let peer else { return nil }
        let dm = workspace.channelList.directMessage(id: store.channelId)
        return dm?.isSelf(currentUserId: store.currentUserId) == true ? L10n.withYouSuffix(peer.name) : peer.name
    }

    private var mentionCandidates: [MentionCandidate] {
        guard let query = composer.mentionQuery else { return [] }
        return workspace.directory.mentionMatches(query, excluding: store.currentUserId)
    }

    var body: some View {
        #if RAFT_PERF
        let _ = PerfMonitor.count("chat")
        #endif
        VerticalBarReader { vertical in
            page(verticalBar: vertical)
                .overlay { dmActivityOverlay }
                .onChange(of: dmAgentPeerId) { _, _ in attachDMActivityIfNeeded() }
                .onChange(of: workspace.directory.loaded) { _, loaded in
                    if loaded { seedDMActivityIfNeeded() }
                }
                .onChange(of: workspace.agents.serverRole) { _, _ in
                    dmActivity?.isGuest = isGuestRole
                }
                .onChange(of: store.typingAgentIds) { _, typingIds in
                    guard let peerId = dmAgentPeerId else { return }
                    dmActivity?.setGuestTyping(typingIds.contains(peerId))
                }
        }
    }

    @ViewBuilder private var dmActivityOverlay: some View {
        if let peer = dmHeaderPeer, peer.kind == .agent, let dmActivity {
            DMActivityCardOverlay(
                tracker: dmActivity,
                anchor: dmActivityAnchor,
                onDismiss: { dmActivity.collapse() },
                onOpenAgentDetail: {
                    dmActivity.collapse()
                    dmAgentDetail(peer)?()
                },
                focus: $dmCapsuleFocus
            )
        }
    }

    /// `verticalBar`: the system stacks the bars on the trailing edge (Duo folded, unfolded
    /// landscape). The title then sits at the top of the content (大字号补充 A.4) instead of
    /// floating over the messages.
    private func page(verticalBar: Bool) -> some View {
        stream(verticalBar: verticalBar)
            .background(Color.raftCanvas.ignoresSafeArea())
            .navigationTitle(Text(verbatim: task.map { TaskStrings.taskNumber($0.model.number) } ?? peerTitle ?? store.title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if dmHeaderPeer == nil {
                    ToolbarItem(placement: .principal) {
                        if verticalBar {
                            Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
                        } else {
                            title
                        }
                    }
                    // The task page's ⋯ (42): in the bar with the vertical bar; floating beside
                    // the capsule otherwise (`taskMenu`, the bar is hidden then).
                    if verticalBar, let task, task.model.task != nil {
                        ToolbarItem(placement: .topBarTrailing) {
                            TaskMoreMenu(model: task.model)
                        }
                    }
                    // The chat's ⋯ (§15.13): in the bar with the vertical bar, else floating.
                    if verticalBar, showsMoreMenu {
                        ToolbarItem(placement: .topBarTrailing) {
                            moreMenu
                        }
                    }
                } else {
                    // A DM shows its peer under the bar (33a); the bar keeps only back and ⓘ
                    // (vertical on Duo folded / unfolded landscape), and the title stays for
                    // VoiceOver and the back menu.
                    if !verticalBar, let peer = dmHeaderPeer, let open = dmAgentDetail(peer) {
                        // The header's avatar sits in the bar's row, where the bar takes the
                        // touches: a clear button over it opens the agent's page (§16.15).
                        ToolbarItem(placement: .principal) {
                            Button {
                                dmActivity?.collapse()
                                open()
                            } label: {
                                Color.clear.frame(width: 52, height: 40).contentShape(Rectangle())
                            }
                            .buttonStyle(PressReportingStyle(pressed: $dmHeaderPressed))
                            .accessibilityHidden(true)
                        }
                        .sharedBackgroundVisibility(.hidden)
                    } else {
                        ToolbarItem(placement: .principal) {
                            Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
                        }
                    }
                    if showsMoreMenu {
                        ToolbarItem(placement: .topBarTrailing) {
                            moreMenu
                        }
                    }
                    if let dmInfo {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(action: dmInfo) {
                                Label(L10n.t("ios_dm_info", "Conversation info"), systemImage: "info.circle")
                            }
                            .raftLargeContent(systemImage: "info.circle", label: L10n.t("ios_dm_info", "Conversation info"))
                            .accessibilityIdentifier("dm-info")
                        }
                    }
                }
            }
            .safeAreaBar(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    if let peer = dmHeaderPeer {
                        if verticalBar {
                            TopTitleBlock(bottom: 6) {
                                DMHeaderBar(
                                    peer: peer,
                                    name: peerTitle ?? peer.name,
                                    subtitle: dmSubtitle(peer),
                                    info: dmInfo,
                                    agentDetail: dmAgentDetail(peer),
                                    pressed: dmHeaderPressed,
                                    activity: peer.kind == .agent ? dmActivity : nil,
                                    accessibilityFocus: $dmCapsuleFocus,
                                    asOverlay: true,
                                    reportsCapsuleFrame: false
                                )
                            }
                        } else {
                            DMHeaderBar(
                                peer: peer,
                                name: peerTitle ?? peer.name,
                                subtitle: dmSubtitle(peer),
                                info: dmInfo,
                                agentDetail: dmAgentDetail(peer),
                                pressed: dmHeaderPressed,
                                activity: peer.kind == .agent ? dmActivity : nil,
                                onCapsuleFrame: { dmActivityAnchor.updateCapsuleFrame($0) },
                                accessibilityFocus: $dmCapsuleFocus
                            )
                        }
                    } else if verticalBar {
                        TopTitleBlock(bottom: 8) { title }
                    }
                    if !floatsHeader(verticalBar: verticalBar) { banner }
                }
            }
            // A channel's glass title (or DM header) with the vertical bar: its block in
            // `.safeAreaBar` holds the space while the interactive control is drawn in the page
            // overlay (Duo folded, Colo) so touches in the nav-bar band reach the avatar and
            // capsule instead of being swallowed by the empty UINavigationBar.
            .topTitleOverlay(verticalBar) {
                if let peer = dmHeaderPeer {
                    DMHeaderBar(
                        peer: peer,
                        name: peerTitle ?? peer.name,
                        subtitle: dmSubtitle(peer),
                        info: dmInfo,
                        agentDetail: dmAgentDetail(peer),
                        pressed: dmHeaderPressed,
                        activity: peer.kind == .agent ? dmActivity : nil,
                        onCapsuleFrame: { dmActivityAnchor.updateCapsuleFrame($0) },
                        accessibilityFocus: $dmCapsuleFocus,
                        asOverlay: true,
                        reportsCapsuleFrame: true
                    )
                } else {
                    title
                }
            }
            .floatingGlassHeader(floatsHeader(verticalBar: verticalBar), topInset: $headerInset, title: { title }, trailing: { taskMenu }, accessory: { banner })
            .messageInteractions(interactions) { messageId, emoji in react(messageId, emoji) }
            // The lifted card's quote blocks: their authors' stickers, as in the list (§24).
            .environment(\.quoteActions, quoteActions)
            // A task discussion's cards follow the task's channel (archived, previewed).
            .environment(\.questionCardChannelId, isTask ? taskScopeChannelId : nil)
            .taskChat(newTaskFrom: $newTaskFrom, channelId: store.channelId, taskStore: workspace.taskStore, model: model)
            .photosPicker(isPresented: $pickingPhotos, selection: $photoItems, maxSelectionCount: 10, matching: .images)
            .onChange(of: photoItems) { _, items in
                guard !items.isEmpty else { return }
                photoItems = []
                Task { addFiles(await AttachmentImport.load(items)) }
            }
            .fullScreenCover(isPresented: $takingPhoto) {
                CameraPicker { image in
                    if let file = AttachmentImport.load(image) { addFiles([file]) }
                }
                .ignoresSafeArea()
            }
            .fileImporter(isPresented: $importingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { addFiles(AttachmentImport.load(urls)) }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: sendTick)
            .sensoryFeedback(.impact(weight: .light), trigger: joinFlow.tapTick)
            .sensoryFeedback(.success, trigger: joinFlow.successTick)
            .sensoryFeedback(.error, trigger: joinFlow.errorTick)
            .task(id: isPreview) {
                if isPreview { await workspace.channelList.loadMemberCount(store.channelId) }
            }
            .task(id: store.channelId) {
                // §19.4: the channel's tasks, for the chips under their source messages.
                guard !isTask, !isPreview, workspace.taskStore.channel[store.channelId]?.isLoaded != true else { return }
                await workspace.taskStore.loadChannel(store.channelId)
            }
            .animation(showsBanner ? .easeOut(duration: 0.25) : .easeIn(duration: 0.2), value: showsBanner)
            // Pinned, the keyboard and the composer's height are followed as they change (the
            // bottom size-change anchor, `holdBottom`), not re-pinned once they are done (build 6 §2).
            .onChange(of: composerFocused) { _, focused in
                if focused { dmActivity?.collapse() }
                // The keyboard went with the drag's release (`dismissDrag`).
                if !focused, dismissDrag, !scrollIdle { backOnEndAfterDismiss() }
            }
            .onChange(of: holdsBottom) { _, held in
                unpinnedAfterSeq = held ? nil : store.messages.last?.seq
                track.followsKeyboard = held && !landing
            }
            .onChange(of: landing) { _, landing in track.followsKeyboard = holdsBottom && !landing }
            .onChange(of: isHidden) { _, hidden in slog("hidden → \(hidden)") }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                guard StreamLog.enabled else { return }
                let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
                let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0
                slog("keyboard will change → minY \(f(end.minY)) h \(f(end.height)) dur \(duration)")
            }
            .onChange(of: store.hasNewer) { _, newer in
                if !newer, task != nil { countArrivalsFromHere() }
            }
            .task { await start() }
            .task(id: store.phase == .loaded) {
                guard store.phase == .loaded, !revealed else { return }
                try? await Task.sleep(for: AnchoredLanding.revealDeadline)
                revealed = true
            }
            .savedChecks(workspace.saved, ids: derived.ids(store.messages), page: store.phase == .loaded ? store.messages.first?.id : nil)
            .resolvesAvatars(workspace.directory, avatarNeeds)
            .subscribesAgentActivity(workspace, watchedAgentIds)
            .task(id: workspace.isOffline) {
                guard workspace.isOffline else {
                    showsBanner = false
                    return
                }
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, workspace.isOffline else { return }
                showsBanner = true
            }
            .task(id: store.phase == .loading) {
                // Not loaded yet when the page opened (a first push): the loading state shows from
                // the slide's first frame, never an empty page. A reload later waits 300ms first.
                guard store.phase == .loading || store.phase == .idle else {
                    showsSpinner = false
                    return
                }
                guard !showsSpinner else { return }
                try? await Task.sleep(for: .milliseconds(300))
                if !Task.isCancelled { showsSpinner = true }
            }
            .onAppear {
                track.untouched = true
                track.viewportBudget = ViewportGuard.Budget()
                // Back from a thread: the follower watches again.
                if let scrollView = track.scrollView, !track.keyboardFollower.isAttached { track.keyboardFollower.attach(scrollView) }
                track.followsKeyboard = holdsBottom && !landing
                KeyboardMotion.shared.listen(keyboardListener) { move in keyboardMoveBegan(move) }
                store.isVisible = scenePhase == .active
                #if RAFT_PERF
                PerfMonitor.shared.reset(store.title)
                #endif
                #if DEBUG
                if let draft = PreviewGallery.takeDraft(for: store.channelId) { composer = draft }
                if PreviewGallery.opensWorkingHere {
                    PreviewGallery.opensWorkingHere = false
                    Task {
                        try? await Task.sleep(for: .milliseconds(900))
                        showsWorkingHere = true
                    }
                }
                #endif
                attachDMActivityIfNeeded()
            }
            .onDisappear {
                store.isVisible = false
                KeyboardMotion.shared.stopListening(keyboardListener)
                track.keyboardFollower.detach()
                detachDMActivity()
                workspace.pruneEmptyComposer(forKey: draftKey)
                // Answers waiting out their Undo go now (qcard-spec §8.1).
                questionCards?.flush()
            }
            .onChange(of: scenePhase) { _, phase in store.isVisible = phase == .active }
            .onChange(of: store.errorMessage) { _, message in
                guard let message else { return }
                model.showToast(message)
                store.errorMessage = nil
            }
            .onChange(of: mentionCandidates.count) { old, new in
                if new > 0 && old == 0 {
                    AccessibilityNotification.Announcement(L10n.f("ios_mention_suggestions", "%1$d suggestions", new)).post()
                }
            }
            .background {
                WorkingHereFeed(workspace: workspace, store: store, eligible: workingHereEligible, throttle: workingHere)
            }
            .sheet(isPresented: $showsWorkingHere, onDismiss: {
                guard let id = workingHereOpens else { return }
                workingHereOpens = nil
                model.push(.agent(id))
            }) {
                WorkingHereSheet(store: store, channelName: store.title) { id in
                    workingHereOpens = id
                    showsWorkingHere = false
                }
                .environment(workspace)
            }
            .onChange(of: workingHereEligible) { _, eligible in
                if !eligible { showsWorkingHere = false }
            }
    }

    private func start() async {
        slog("start phase \(store.phase) loadedAtOpen \(loadedAtOpen)")
        // The task page starts at its head over the discussion's first messages (§15.5).
        // Opened again after a visit that ended in the middle of the history (the first unread, a
        // message gone to): on the newest messages. Not when a page over it goes: the place stays.
        if !didFocus, task == nil { store.beginVisit(keepsWindow: ref.focusMessageId != nil) }
        await store.start(focusMessageId: ref.focusMessageId, from: task != nil ? .oldest : .newest)
        slog("started phase \(store.phase) messages \(store.messages.count)")
        if usesLVK {
            // The ListViewKit list opens on its end by itself, at its top (the task page), or (a
            // focused message) centred on it as the SwiftUI stream lands (`AnchoredLanding`): its
            // rows are held back while `landing` (the newest page comes in before the window
            // around the message), then laid out once, on the message (`LVKChatContainer.land`),
            // which is then flashed.
            if !didFocus, let focus = store.focusMessageId {
                // §23.9: the message gone to is opened first (what is looked for may be folded).
                workspace.collapse.expand(focus)
                lvkLandOn = LVKLanding(id: entries.entryId(forMessage: focus))
            }
            didFocus = true
            opening = false
            landing = false
            // Opened at the top with the live tail loaded: what arrives from now on is counted
            // on the jump to latest (while newer pages are still to load, from the last of them).
            if task != nil { countArrivalsFromHere() }
            return
        }
        // Opened at the top with the live tail loaded: what arrives from now on is counted on
        // the jump to latest (while newer pages are still to load, from the last of them).
        if task != nil { countArrivalsFromHere() }
        guard !didFocus, let focus = store.focusMessageId else {
            landing = false
            // Lazy rows are measured as they appear; settle on the real bottom once they are.
            if !didFocus {
                didFocus = true
                try? await Task.sleep(for: .milliseconds(150))
                if holdsBottom { settleOnEnd(force: true) }
                // On a slow first layout (cold start) the last row is often not measured yet at
                // 150ms: the end marker had not reported, or reported an estimate, and the list
                // was shown where the first pass left it (a screen from the end on an 18 Pro Max
                // after sign-in). Keep it hidden and re-anchored for up to a second, until the
                // end is really on the bar.
                for _ in 0..<6 where holdsBottom && !endSettled {
                    try? await Task.sleep(for: .milliseconds(150))
                    reanchor()
                }
                opening = false
                slog("opening done")
                reanchor()
                scheduleViewportCheck()
            }
            return
        }
        didFocus = true
        let id = entries.entryId(forMessage: focus)
        landing = true
        targetFrame = nil
        landingTarget = id
        await AnchoredLanding.land(
            on: id,
            present: entries.contains { $0.id == id },
            resting: .bottom,
            position: $position,
            geometry: { geometry },
            target: { targetFrame }
        )
        landingTarget = nil
        // Shown with the highlight on: the 1.2s hold counts from here, when the row is on screen.
        landing = false
        interactions.flash(id)
        focusedEntry = id
    }

    // MARK: Title (§2.12, 10)

    /// The glass title floats over the messages (`floatingGlassHeader`): horizontal bars, not a
    /// DM with its header.
    private func floatsHeader(verticalBar: Bool) -> Bool { dmHeaderPeer == nil && !verticalBar }

    @ViewBuilder private var banner: some View {
        if showsBanner {
            StatusBanner(updatedAt: workspace.lastConnectedAt)
                .padding(.vertical, 4)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    @ViewBuilder private var title: some View {
        // A DM with its peer loaded shows it under the bar (`DMHeaderBar`).
        if let task {
            TaskGlassTitle(model: task.model, typeSize: typeSize) { scrollToTaskHead(task) }
        } else if isTask || isDirectMessage {
            GlassTitle(title: store.title, hashPrefix: !isDirectMessage, subtitle: isDirectMessage ? nil : (ref.subtitle ?? topic), typeSize: typeSize)
        } else {
            // A channel: the title opens Channel info (§11 27).
            Button {
                model.push(.channelInfo(store.channelId))
            } label: {
                GlassTitle(title: store.title, hashPrefix: true, subtitle: channelSubtitle, typeSize: typeSize)
                    .contentTransition(.numericText())
            }
            .buttonStyle(HeaderTitleButtonStyle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "# \(store.title), " + L10n.t("ios_channel_info_title", "Channel info")))
            .accessibilityHint(Text(L10n.t("ios_channel_info_hint", "Shows channel details")))
            .accessibilityAddTraits([.isButton, .isHeader])
            .accessibilityIdentifier("chat-title")
        }
    }

    /// The task page's ⋯ (or a chat's, §15.13) as a glass circle beside the floating capsule
    /// (`floatingGlassHeader`).
    @ViewBuilder private var taskMenu: some View {
        if let task, task.model.task != nil {
            TaskMoreMenu(model: task.model)
                .menuStyle(.button)
                .buttonStyle(FloatingHeaderButtonStyle())
        } else if showsMoreMenu {
            moreMenu
                .menuStyle(.button)
                .buttonStyle(FloatingHeaderButtonStyle())
        }
    }

    /// Channels and DMs have the ⋯ menu (Tasks, Channel info / Profile); task pages have their
    /// own, task conversations none.
    private var showsMoreMenu: Bool {
        task == nil && (store.kind == .channel || store.kind == .directMessage)
    }

    private var moreMenu: ChatMoreMenu {
        ChatMoreMenu(channelId: store.channelId, isDirectMessage: isDirectMessage, profile: dmInfo)
    }

    /// The task page's title tap: back to the head. Not skipped while the head reads as in view:
    /// under the floating capsule (`floatingGlassHeader`) its title can be covered and still count
    /// as visible; the head is the first row, so at the top this scroll is a no-op.
    private func scrollToTaskHead(_ task: TaskPageContext) {
        holdsBottom = false
        if usesLVK {
            lvk.scrollToTop(animated: true)
            return
        }
        withAnimation(.smooth(duration: 0.35)) { position.scrollTo(id: TaskHeadSection.id, anchor: .top) }
    }

    /// Preview: "Preview · 18 members"; just joined here: "19 members"; else the topic.
    private var channelSubtitle: String? {
        if isPreview {
            guard let memberCount else { return L10n.t("ios_channel_preview_label", "Preview") }
            return L10n.f("ios_channel_preview_subtitle", "Preview · %1$d members", memberCount)
        }
        if joinFlow.joinedHere, let memberCount { return MemberCountText.text(memberCount) }
        return ref.subtitle ?? topic ?? memberCount.map(MemberCountText.text)
    }

    /// An agent: its runtime only ("Claude Code"); the dot by its name already shows presence
    /// (5577). A person: the presence word ("Online").
    private func dmSubtitle(_ peer: Persona) -> String? {
        if peer.kind == .agent { return peer.runtime }
        return peer.presence?.label
    }

    // MARK: DM Capsule Live Activity

    private func attachDMActivityIfNeeded() {
        guard let peerId = dmAgentPeerId else {
            detachDMActivity()
            dmActivity = nil
            return
        }

        let tracker: DMActivityTracker
        var appliedPreview = false
        if let existing = dmActivity, existing.agentId == peerId {
            tracker = existing
            tracker.isGuest = isGuestRole
        } else {
            detachDMActivity()
            tracker = DMActivityTracker(agentId: peerId, isGuest: isGuestRole)
            dmActivity = tracker
            #if DEBUG
            appliedPreview = DMCapsulePreview.applyIfNeeded(to: tracker, channelId: store.channelId)
            #endif
        }

        if !appliedPreview {
            if let agent = workspace.directory.agent(peerId) ?? workspace.agents.agent(peerId) {
                let state = AgentState.derive(agent, machineOnline: workspace.directory.machineIsOnline(for: agent))
                tracker.syncStateOnAppear(state)
            }
            seedDMActivityIfNeeded()
            tracker.setGuestTyping(store.typingAgentIds.contains(peerId))
        }

        if dmActivityListenerId == nil {
            dmActivityListenerId = workspace.addAgentActivityListener(agentId: peerId) { [weak tracker] event in
                tracker?.receive(event)
            }
        }
    }

    private func seedDMActivityIfNeeded() {
        guard let peerId = dmAgentPeerId, let tracker = dmActivity, tracker.agentId == peerId else { return }
        #if DEBUG
        if DMCapsulePreview.isActive { return }
        #endif
        if let agent = workspace.directory.agent(peerId) ?? workspace.agents.agent(peerId) {
            let state = AgentState.derive(agent, machineOnline: workspace.directory.machineIsOnline(for: agent))
            tracker.seedIfNeeded(agent: agent, state: state)
        }
    }

    private func detachDMActivity() {
        if let id = dmActivityListenerId {
            workspace.removeAgentActivityListener(id)
            dmActivityListenerId = nil
        }
        dmActivity?.stop()
    }

    // MARK: Stream (§2.6)

    /// `softBottom`: the task page with the vertical bar (Duo folded). Its head and discussion
    /// run on under the floating composer and below it to the screen's edge (it opens at the
    /// top, not on the end), where they stood sharp: the soft edge fades them there.
    @ViewBuilder private func stream(verticalBar: Bool) -> some View {
        if usesLVK {
            lvkStream(verticalBar: verticalBar)
        } else {
            scrollStream(softBottom: task != nil && verticalBar)
        }
    }

    private func scrollStream(softBottom: Bool) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                streamContent
                // The end of the last row, as laid out: the scroll geometry's content height is an
                // estimate of the lazy rows and was not always reported again once they were
                // measured (a DM opened 86pt past its end, below an empty band).
                Color.clear.frame(height: 0)
                    .background(WindowAttachObserver(onAttach: attachedToWindow, onScrollView: { attachScrollView($0) }).frame(width: 1, height: 1))
                    .onGeometryChange(for: StreamEnd.self) { g in
                        StreamEnd(content: g.frame(in: .named(AnchoredLanding.space)).maxY, screen: g.frame(in: .global).maxY)
                    } action: { old, new in
                        streamEnd = new
                        slog("end content \(f(old.content))→\(f(new.content)) screen \(f(old.screen))→\(f(new.screen))")
                        if track.jumping { landJump() }
                        // A pinned send's row is laid out (or it grew: an image, a reply): lift.
                        if track.lifting, track.liftSend != 0, new.content != old.content {
                            track.liftRowIn = true
                            if !track.liftHeld { liftOnSend() }
                        }
                        followGrowth(old: old.content, new: new.content)
                        if new.content != old.content || opening { settleOnEnd(force: false) }
                        checkEndSettled()
                        updateJumpShown()
                    }
                // The 12pt below the end, as the stream's last view: a jump to the end asks for
                // it by id (`BottomPin.tailID`) and lands on the hold's target at once.
                Color.clear.frame(height: BottomPin.gap)
                    .id(BottomPin.tailID)
            }
            .scrollTargetLayout()
            .coordinateSpace(name: AnchoredLanding.space)
            // Typing rows, others' messages and a streamed reply's growth push in on S; pinned,
            // the stream follows them on it (the bottom size-change anchor, drawn on S by
            // `followOffset`) (build 6 §2, §6).
            .animation(.streamPush, value: StreamMotionKey(slots: typingHandoff.slots, messages: store.messages, currentUserId: store.currentUserId))
            // Drawn only: the layout and the scroll geometry stay where they are.
            .visualEffect { [followOffset] content, _ in content.offset(y: followOffset) }
            .opacity(isHidden ? 0 : 1)
        }
        .contentMargins(.top, headerInset, for: .scrollContent)
        // A tap on the messages ends writing. On the scroll view itself, inside the bottom bar:
        // over the whole page it also saw taps in the composer (As task, +, send) and dropped the
        // keyboard on each.
        .simultaneousGesture(TapGesture().onEnded {
            // Touched: the viewport guard stands aside for the rest of the visit.
            track.untouched = false
            dmActivity?.collapse()
            if composer.mentionQuery != nil { composer.dismissedQuery = composer.mentionQuery }
            composerFocused = false
        })
        .overlay(alignment: .top) { pinnedEmptyState }
        .jumpToLatest(
            shown: JumpToLatest.isShown(farFromEnd: jumpShown, detached: store.isDetached, unseen: unseenCount, atEnd: jumpAtEnd, landing: landing, loaded: store.phase == .loaded, jumping: jumpingToLatest, landed: jumpLanded),
            count: unseenCount,
            action: scrollToLatest
        )
        // The composer (and the join bar) is the scroll view's own bottom bar (it insets the
        // content); its edge effect is hidden below.
        .safeAreaBar(edge: .bottom) {
            composerBar
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: {
                    barTop = $0
                    slog("barTop \(f($0))")
                    // The composer's final top moved after a send's row came in: lift to it.
                    if track.lifting, track.liftSend != 0, track.liftRowIn, !track.liftHeld { liftOnSend() }
                }
        }
        .composerPageBottom()
        .scrollPosition($position)
        .defaultScrollAnchor(opensAtTop ? .top : .bottom, for: .initialOffset)
        .defaultScrollAnchor((isEmpty || opensAtTop || store.isLoadingOlder || store.phase != .loaded) ? .top : .bottom, for: .alignment)
        // Pinned: the end stays on the composer as the content or the visible height changes (an
        // arrival, the keyboard, the composer's height); not pinned, arrivals do not move it.
        .defaultScrollAnchor((holdsBottom || holdingForOlder) && !sendLift ? .bottom : .top, for: .sizeChanges)
        .scrollDismissesKeyboard(.interactively)
        // The top scroll edge is soft. None at the bottom (messages pass under the composer's
        // glass), except on the task page with the vertical bar (`softBottom`).
        .scrollEdgeEffectStyle(.soft, for: .top)
        .scrollEdgeEffectStyle(softBottom ? .soft : nil, for: .bottom)
        .scrollEdgeEffectHidden(!softBottom, for: .bottom)
        .onScrollGeometryChange(for: StreamEdges.self) { geometry in
            StreamEdges(
                nearTop: geometry.visibleRect.minY < 600,
                atBottom: geometry.visibleRect.maxY >= geometry.contentSize.height - 60,
                nearBottom: geometry.visibleRect.maxY >= geometry.contentSize.height - 600
            )
        } action: { _, value in
            edges = value
        }
        .onScrollGeometryChange(for: StreamGeometry.self) { StreamGeometry($0) } action: { old, value in
            geometry = value
            // The far flag's own handler (below) can be dropped: while the lazy rows' estimates
            // swing during a landing SwiftUI reports "Geometry action is cycling between duplicate
            // values" and stops calling it, and `farFromEnd` stayed false a screen and more from
            // the end. A scroll then came to rest "pinned" on the end marker's stale report and
            // the hold pulled the stream thousands of points up (Luke's cheatsheet, Duo folded).
            if value.far != farFromEnd {
                slog("far \(farFromEnd)→\(value.far) (from the geometry)")
                farFromEnd = value.far
                if value.far { reanchor() }
            }
            slog("geo top \(f(old.top))→\(f(value.top)) vis \(f(old.visible))→\(f(value.visible)) h \(f(old.contentHeight))→\(f(value.contentHeight)) maxTop \(f(value.maxTop))")
            releaseLandedPosition()
            holdBottom(old: old, new: value)
            // Resting past the end (an empty screen over the composer) while held: re-anchor.
            if value.visible > 0, value.top > value.maxTop + value.visible / 2 { reanchor() }
            checkEndSettled()
            updateJumpShown()
            if scrollIdle { scheduleViewportCheck() }
        }
        .onScrollGeometryChange(for: Bool.self, of: isFarFromEnd) { _, far in
            farFromEnd = far
            // Held at the bottom yet a screen from the end: the hold followed a stale end.
            if far { reanchor() }
            updateJumpShown()
        }
        .onScrollPhaseChange { old, phase in
            scrollIdle = phase == .idle
            slog("phase \(old)→\(phase)")
            #if RAFT_PERF
            PerfMonitor.shared.setScrolling(phase != .idle)
            #endif
            if phase == .interacting {
                dmActivity?.collapse()
                // A touch during a send's lift: it is committed first (the stream where it is drawn).
                if track.lifting, track.liftSend != 0 { commitLift(tick: track.liftSend) }
                track.touches += 1
                track.untouched = false
                track.keyboardFollower.cancel()
                track.endHold.reset()
                dismissDrag = holdsBottom && composerFocused
                holdsBottom = false
                opening = false
            } else if old == .interacting, dismissDrag, !composerFocused {
                backOnEndAfterDismiss()
            } else if phase == .idle, old == .interacting || old == .decelerating || old == .animating {
                // A scroll came to rest: held again when it rests pinned (build 6 §2).
                // Not on the end of a window loaded from the oldest: newer pages still follow.
                // Taken back along the keyboard by the release: held (its geometry may not be in yet).
                let repinned = track.repinMoveStart != nil && track.repinMoveStart == KeyboardMotion.shared.move?.start && KeyboardMotion.shared.isMoving()
                holdsBottom = repinned || (isPinnedNow && !landing && !store.hasNewer)
                scheduleViewportCheck()
            }
        }
        .onChange(of: edges.nearTop) { loadOlderIfNeeded() }
        .onChange(of: store.isLoadingOlder) { loadOlderIfNeeded() }
        .onChange(of: store.phase) {
            loadOlderIfNeeded()
            loadNewerIfNeeded()
        }
        .onChange(of: edges.nearBottom) { loadNewerIfNeeded() }
        .onChange(of: store.isLoadingNewer) { loadNewerIfNeeded() }
    }

    /// The stream's scroll view, once it is in a window: kept, followed along the keyboard.
    private func attachScrollView(_ scrollView: UIScrollView) {
        track.scrollView = scrollView
        StreamFrameSampler.shared.watch(scrollView)
        let track = track
        track.keyboardFollower.allowed = { [weak track] in
            guard let track else { return false }
            return !track.jumping && !track.lifting && track.followsKeyboard
        }
        track.keyboardFollower.onRelease = { releasedDuringRepin() }
        track.keyboardFollower.attach(scrollView)
    }

    /// Asks for the stream's end by id (the tail, `BottomPin.tailID`). A position that already
    /// holds this request is let go first: set again to an equal value, it is no new request and
    /// the scroll view does not move (the attach's request was such a repeat: the observer joins
    /// the window twice in a push). The check that follows makes sure it landed.
    private func requestTail() {
        if position.viewID != nil || position.edge != nil {
            var still = Transaction(animation: nil)
            still.disablesAnimations = true
            withTransaction(still) { position = ScrollPosition() }
        }
        track.requestedTop = nil
        position.scrollTo(id: BottomPin.tailID, anchor: .bottom)
        scheduleViewportCheck()
    }

    /// Runs `verifyViewport` once on the next turn (after this layout pass).
    private func scheduleViewportCheck() {
        // Opt-in per page: the chat's, not the task page's (`ViewportGuard.Page`).
        guard task == nil, !track.viewportCheckPending else { return }
        track.viewportCheckPending = true
        DispatchQueue.main.async {
            track.viewportCheckPending = false
            verifyViewport()
        }
    }

    /// The last check of the held stream (`ViewportGuard`): its end laid out on the composer,
    /// measured on the scroll view itself, after the corrections of a layout have run.
    private func verifyViewport() {
        guard store.phase == .loaded, !isEmpty, !entries.isEmpty,
              let scrollView = track.scrollView, scrollView.window != nil else { return }
        let inset = scrollView.adjustedContentInset
        let viewport = StreamViewport(
            offset: scrollView.contentOffset.y,
            insetTop: inset.top,
            insetBottom: inset.bottom,
            height: scrollView.bounds.height,
            contentHeight: scrollView.contentSize.height,
            // The frame's top on screen (its bounds begin at the offset).
            screenY: scrollView.convert(CGPoint(x: 0, y: scrollView.bounds.minY), to: nil).y
        )
        // The stream's own motions: a scroll, a landing, a far jump or jump to latest, a send's
        // lift, the keyboard, older pages loading above, an arrival's drawn push-in.
        let busy = !scrollIdle || landing || track.jumping || track.lifting || sendLift || KeyboardMotion.shared.isMoving()
            || holdingForOlder || store.isLoadingOlder || followOffset != 0
            || scrollView.isTracking || scrollView.isDecelerating
        let parked = ViewportGuard.isParkedInEmptySpace(viewport, end: streamEnd)
        guard ViewportGuard.mayAct(page: task == nil ? .chat : .task, untouched: track.untouched, held: holdsBottom, busy: busy, parkedInEmptySpace: parked) else { return }
        let verdict = ViewportGuard.verdict(viewport, end: streamEnd)
        guard verdict != .fine else { return }
        guard track.viewportBudget.allow(now: CACurrentMediaTime()) else {
            slog("viewport guard out of budget \(verdict)")
            return
        }
        slog("viewport guard \(verdict) write \(track.viewportBudget.used) parked \(parked) untouched \(track.untouched)")
        switch verdict {
        case .fine:
            return
        case .settle(let y), .snap(let y):
            // On the scroll view itself: SwiftUI's position may hold a request it would not
            // repeat. Let go of it, so it is not resolved again over this.
            if position.viewID != nil || position.edge != nil || track.requestedTop != nil {
                var still = Transaction(animation: nil)
                still.disablesAnimations = true
                withTransaction(still) { position = ScrollPosition() }
                track.requestedTop = nil
            }
            // The hold's "asked from here" memory (the Duo freeze fix) is kept, but after a snap
            // the end is laid out anew and asked for from there.
            if case .snap = verdict { track.endHold.reset() }
            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: y), animated: false)
        }
        // Until it is fine (a snap lays the end out; the next check settles it on the bar).
        scheduleViewportCheck()
    }

    /// A keyboard move begins (`KeyboardMotion`, before SwiftUI lays it out): the bottom
    /// size-change anchor alone moves the held end with it. A position still holding a request
    /// is let go (resolved again on the new insets, it put the list back where the request was
    /// for a frame: the reverse flash on close, XIN 5902 B).
    private func keyboardMoveBegan(_ move: KeyboardMotion.Move) {
        if usesLVK {
            // A swipe on the list took the keyboard: the focus goes with it, on the keyboard's
            // animation (UIKit drops it only once the keyboard is gone, and the composer's
            // focused row then folded away unanimated). The list follows by itself.
            if !move.rises, composerFocused, lvk.draggedRecently { dropFocusAlongKeyboard(move) }
            return
        }
        // A drag that began pinned let the keyboard go: the end is taken back along the
        // keyboard's last move (`backOnEndAlongKeyboard`), then held as for any move.
        // Still focused: the drag took it (a tap close drops the focus first).
        if dismissDrag, composerFocused, !move.rises, let scrollView = track.scrollView, !KeyboardPresence.fingerDown(on: scrollView),
           !track.jumping, !track.lifting, !landing {
            backOnEndAlongKeyboard(move, scrollView: scrollView)
            dropFocusAlongKeyboard(move)
        }
        guard holdsBottom, !track.jumping, !track.lifting, !landing else {
            track.risePending = false
            return
        }
        if track.risePending, move.rises {
            holdAlongKeyboard(move, geometry: geometry)
        }
        track.risePending = false
        if position.viewID != nil || position.edge != nil || track.requestedTop != nil {
            var still = Transaction(animation: nil)
            still.disablesAnimations = true
            withTransaction(still) { position = ScrollPosition() }
            track.requestedTop = nil
        }
        track.endHold.reset()
        track.keyboardMoveStart = move.start
        let start = move.start
        DispatchQueue.main.asyncAfter(deadline: .now() + move.duration + KeyboardMotion.settleMargin + 0.02) {
            guard track.keyboardMoveStart == start else { return }
            track.keyboardMoveStart = nil
            // What the anchor left, if anything (`settleOnEnd` acts only on a real gap), drawn
            // along a short ease: the rows laid out after a release's re-pin moved the end, and
            // put on it at once the list jumped 79–99pt in one frame 0.45s after the release
            // (b7 final3, Duo, Luke DM).
            settleOnEnd(force: false, along: move)
            scheduleViewportCheck()
        }
    }

    /// The keyboard rises under the held stream: its end is put on the bar for the new visible
    /// height at once and drawn from where it was along the keyboard (`KeyboardScrollFollower.move`).
    /// The hold's position request did it before (b7 final3): resolved off by the top inset ahead
    /// of the keyboard, the list jumped 245pt up for a frame and 120pt back on every open.
    private func holdAlongKeyboard(_ move: KeyboardMotion.Move, geometry: StreamGeometry) {
        track.risePending = false
        if position.viewID != nil || position.edge != nil || track.requestedTop != nil {
            var still = Transaction(animation: nil)
            still.disablesAnimations = true
            withTransaction(still) { position = ScrollPosition() }
            track.requestedTop = nil
        }
        // After the layout of the keyboard's insets (made in its turn, SwiftUI set the offset
        // back from its own as it laid the insets out).
        DispatchQueue.main.async {
            guard holdsBottom, KeyboardMotion.shared.move?.start == move.start,
                  let target = endTop(visible: self.geometry.visible).map({ min($0, self.geometry.maxTop) }) else { return }
            let delta = target - self.geometry.top
            slog("hold along the keyboard delta \(f(delta))")
            track.keyboardFollower.move(by: delta, along: move)
        }
    }

    /// A debug log line with the stream's state (`StreamLog`, `RAFT_STREAM_LOG=1`).
    private func slog(_ what: @autoclosure () -> String) {
        guard StreamLog.enabled else { return }
        StreamLog.note("\(store.title) \(what()) | hold \(holdsBottom) open \(opening) settled \(endSettled) hidden \(isHidden) idle \(scrollIdle) jump \(track.jumping) lift \(track.lifting) kbd \(composerFocused) \(StreamLog.describe(track.scrollView))")
    }

    private func f(_ value: CGFloat) -> String { String(format: "%.1f", value) }

    /// Scrolls the stream so its visible top (`StreamGeometry.top`) is `top`, by offset.
    private func scrollStream(toTop top: CGFloat) {
        slog("scrollStream toTop \(f(top))")
        track.requestedTop = top
        position.scrollTo(y: top)
    }

    /// An offset scroll has landed: the position lets go of it. SwiftUI resolves a held position
    /// again whenever the content's or the bars' size changes (a send's row, the composer's
    /// collapse, a delivered row, the keyboard), and resolved again an offset lands the scroll
    /// view's top inset (94pt under a DM header) further down: past the end, where the scroll
    /// view clamped it back in another pass. After a send the list jumped up ~90–150pt for a
    /// frame or more, dipped, and the hold's corrections fought it (build 6 §1). Let go, the
    /// position holds nothing to resolve; the size-change anchor and the hold keep the stream.
    private func releaseLandedPosition() {
        guard let requested = track.requestedTop else { return }
        // A later request by id or edge replaced the offset: that one is the position's own.
        guard position.viewID == nil, position.edge == nil else {
            track.requestedTop = nil
            return
        }
        guard abs(geometry.top - requested) < 0.5 else { return }
        track.requestedTop = nil
        slog("release landed position at \(f(requested))")
        var still = Transaction(animation: nil)
        still.disablesAnimations = true
        withTransaction(still) { position = ScrollPosition() }
    }

    /// More than a screen from the end as laid out, for the jump-to-latest button. The scroll
    /// geometry's content height (`farFromEnd`) is the lazy rows' estimate: on a narrow screen
    /// (Duo folded, tall thread cards) it stayed more than a screen past the last row's real
    /// end, so the button showed at the end on a fresh open and after its own scroll to the end.
    /// Once the last row has been laid out, its measured end decides.
    private var showsFarFromEnd: Bool {
        guard farFromEnd else { return false }
        guard let target = endTop(visible: geometry.visible) else { return true }
        return target - geometry.top > geometry.visible
    }

    /// How far the visible top is above the one that puts the end on the composer: the last
    /// row's laid-out end, or (a screen or more away, where it is not laid out) the estimate.
    private var distanceToEnd: CGFloat {
        let end = farFromEnd ? geometry.maxTop : (endTop(visible: geometry.visible) ?? geometry.maxTop)
        return end - geometry.top
    }

    /// The stream rests pinned to the bottom (build 6 §2), from the current geometry.
    private var isPinnedNow: Bool {
        guard geometry.visible > 0 else { return edges.atBottom }
        return BottomPin.isPinned(top: 0, endTop: distanceToEnd, overflows: geometry.contentHeight > geometry.visible)
    }

    /// Others' messages that arrived while the stream was not pinned (build 6 §2).
    private var unseenCount: Int {
        guard !holdsBottom else { return 0 }
        return NewArrivals.count(store.messages, after: unpinnedAfterSeq, currentUserId: store.currentUserId)
    }

    /// Written only when it changes: the page's body reads `jumpShown`, not the geometry.
    private func updateJumpShown() {
        let shown = showsFarFromEnd
        if jumpShown != shown { jumpShown = shown }
        if jumpingToLatest {
            let landed = !store.isDetached && JumpToLatest.hasLanded(distanceToEnd: distanceToEnd)
            if jumpLanded != landed { jumpLanded = landed }
        }
        // Read only while not held (unseen messages count then): not written in a send's frames.
        guard !holdsBottom else { return }
        let atEnd = isPinnedNow
        if jumpAtEnd != atEnd { jumpAtEnd = atEnd }
    }

    /// Keeps the last message at the bottom while the list is held there: while it opens and
    /// whenever the content's height changes under it (an image loads, a message arrives). By
    /// offset, not by the bottom edge: an edge position (the initial one, `scrollTo(edge:)`, the
    /// bottom size-change anchor) is resolved again on later layout passes and lands the bottom
    /// bar's height (86pt) past the end, with the top inset still missing in the first pass; the
    /// list then jumped down when the settle in `start()` corrected it.
    private func holdBottom(old: StreamGeometry, new: StreamGeometry) {
        // Older messages loading above keep the bottom too (the size-change anchor is the bottom then).
        guard holdsBottom, scrollIdle, !landing, !track.jumping, !track.lifting, store.phase == .loaded,
              new.visible > 0, new.contentHeight > new.visible else { return }
        // The keyboard moves the end with the bottom size-change anchor, on its own curve
        // (`KeyboardFollow`); a correction made in its frames was a second writer (XIN 5902 B).
        // The keyboard's rise (its safe area, laid out just before or after its notification):
        // the end is taken along the keyboard (`holdAlongKeyboard`), not by a position request
        // (`KeyboardFollow.awaitsMove`).
        if KeyboardFollow.awaitsMove(visibleChange: new.visible - old.visible, keyboardInvolved: composerFocused || KeyboardPresence.shared.up, moving: false) {
            if let move = KeyboardMotion.shared.move, move.rises, move.isMoving(at: CACurrentMediaTime()) {
                holdAlongKeyboard(move, geometry: new)
            } else {
                slog("holdBottom waits for the keyboard's move (visible \(f(old.visible))→\(f(new.visible)))")
                track.risePending = true
                DispatchQueue.main.asyncAfter(deadline: .now() + KeyboardScrollFollower.notificationLag + 0.02) {
                    guard track.risePending else { return }
                    track.risePending = false
                    holdBottom(old: geometry, new: geometry)
                }
            }
            return
        }
        guard !KeyboardMotion.shared.isMoving(), !StreamLog.muted else { return }
        // Still taller than the screen after a dismissal: the follower keeps the end on the bar
        // as the height comes back (`KeyboardScrollFollower.outgrown`).
        guard !track.keyboardFollower.outgrown else { return }
        // A change of the visible height alone (the keyboard, the composer's height, back from a
        // thread with the vertical bar) is held too: the bottom size-change anchor moves the end
        // with it, and this only corrects what the anchor left (build 6 §2: no re-pin afterwards).
        // The end's offset (the estimate until the end is laid out), through `EndHold`.
        let target = holdTarget(old: old, new: new)
        guard let correction = track.endHold.correction(top: new.top, target: target) else { return }
        guard track.corrections.allow() else {
            slog("holdBottom REFUSED by gate \(correction) top \(f(new.top)) target \(f(target))")
            // Refused, it was never asked again: nothing else ran until a drag (XIN 5902 A).
            scheduleViewportCheck()
            return
        }
        slog("holdBottom \(correction) top \(f(new.top)) target \(f(target))")
        switch correction {
        case .offset(let y): scrollStream(toTop: y)
        case .lastRow: if !entries.isEmpty { requestTail() }
        }
    }

    /// The end grew under the pinned stream by a stream motion (a typing row, a reply, its
    /// streamed text): the anchor moved the stream in one frame; it is drawn where it was and
    /// goes up on S (`StreamFollow`).
    private func followGrowth(old: CGFloat, new: CGFloat) {
        let key = StreamMotionKey(slots: typingHandoff.slots, messages: store.messages, currentUserId: store.currentUserId)
        let motion = track.motionKey != nil && track.motionKey != key
        track.motionKey = key
        let pinned = holdsBottom && scrollIdle && !landing && !opening && store.phase == .loaded
            && !store.isLoadingOlder && !holdingForOlder && !track.lifting
        guard let grew = StreamFollow.growth(old: old, new: new, visible: geometry.visible, motion: motion, pinned: pinned) else { return }
        var still = Transaction(animation: nil)
        still.disablesAnimations = true
        withTransaction(still) { followOffset += grew }
        Task { @MainActor in
            withAnimation(.streamPush) { followOffset = 0 }
        }
    }

    /// Where `holdBottom` holds the visible top: the end's offset. The content's height is
    /// reported before the end marker's new place: when it changed (an arrival, a reply growing
    /// in place) and the marker stood at the old end, the marker's last report is stale and the
    /// end is now at the content's end (the marker's offset would pull the stream back to the old
    /// end and leave the reply under the composer, build 6 §6).
    private func holdTarget(old: StreamGeometry, new: StreamGeometry) -> CGFloat {
        guard let target = endTop(visible: new.visible), let streamEnd else { return new.maxTop }
        if new.contentHeight != old.contentHeight, abs(streamEnd.content + 12 - old.contentHeight) < 1 { return new.maxTop }
        return target
    }

    /// The visible-top content y that puts the last row's end (and the list's 12pt bottom
    /// padding) at the bottom bar's top; nil before the end is laid out.
    private func endTop(visible: CGFloat) -> CGFloat? {
        guard let streamEnd, visible > 0 else { return nil }
        return BottomPin.endTop(endContent: streamEnd.content, visible: visible)
    }

    private func checkEndSettled() {
        guard opening, !endSettled, let streamEnd, let barTop, let target = endTop(visible: geometry.visible) else { return }
        // Short content (it cannot reach the bar) shows where it lies.
        if streamEnd.content + 12 <= geometry.visible || (abs(barTop - (streamEnd.screen + 12)) < 0.5 && abs(geometry.top - target) < 0.5) {
            endSettled = true
        }
    }

    /// Puts the last row's end on the bottom bar's top when it is not, measured on screen: that
    /// holds whatever the scroll geometry last reported. `force`: the settle in `start()`;
    /// otherwise only while held. Content shorter than the visible area is left where it is.
    private func settleOnEnd(force: Bool, along move: KeyboardMotion.Move? = nil) {
        guard holdsBottom, force || scrollIdle, !landing, !track.jumping, !track.lifting, store.phase == .loaded,
              !KeyboardMotion.shared.isMoving(), !StreamLog.muted, !track.keyboardFollower.outgrown,
              let streamEnd, let barTop, let target = endTop(visible: geometry.visible),
              streamEnd.content + 12 > geometry.visible else { return }
        let gap = barTop - (streamEnd.screen + 12)
        guard abs(gap) >= 0.5, track.endHold.mayRequest(top: geometry.top, target: target) else { return }
        guard track.corrections.allow() else {
            slog("settleOnEnd REFUSED by gate gap \(f(gap)) target \(f(target))")
            scheduleViewportCheck()
            return
        }
        slog("settleOnEnd force \(force) gap \(f(gap)) top \(f(geometry.top)) → \(f(target))")
        let delta = target - geometry.top
        if let move, abs(delta) > KeyboardFollow.maxFrameStep, abs(delta) < geometry.visible, track.scrollView != nil {
            releasePosition()
            track.keyboardFollower.shift(by: delta, along: move)
            return
        }
        scrollStream(toTop: target)
    }

    /// Lets go of any request the position holds (resolved again on a later layout, it would
    /// undo an offset set on the scroll view).
    private func releasePosition() {
        guard position.viewID != nil || position.edge != nil || track.requestedTop != nil else { return }
        var still = Transaction(animation: nil)
        still.disablesAnimations = true
        withTransaction(still) { position = ScrollPosition() }
        track.requestedTop = nil
    }

    /// Puts the end back on the bar while the list is held at the bottom and not touched. The
    /// end marker reports only while the lazy stack lays it out: when the list rests a screen or
    /// more from it (`farFromEnd`), or past it, its last report is stale and the offset from it
    /// holds the wrong place. By id the stack lays the last row out again (the marker then
    /// reports and `settleOnEnd` fixes the bar's height left by the bottom-edge anchor).
    private func reanchor() {
        guard holdsBottom, scrollIdle, !landing, !track.jumping, !track.lifting, store.phase == .loaded, !isEmpty,
              !KeyboardMotion.shared.isMoving(), !StreamLog.muted else { return }
        // By id only while the end is not laid out (a screen or more away, or not yet): a laid
        // out end is held by its offset, the same target as `holdBottom` (past the end too). A
        // by-id scroll to the last row landed 12pt lower than that target, and the two undid
        // each other in every layout pass (the Duo composer freeze); by id it is the tail now
        // (`BottomPin.tailID`), which lands on the target.
        if farFromEnd || streamEnd == nil, !entries.isEmpty {
            guard track.corrections.allow() else {
                slog("reanchor REFUSED by gate")
                scheduleViewportCheck()
                return
            }
            slog("reanchor by id (far \(farFromEnd) end \(streamEnd == nil ? "nil" : "set"))")
            requestTail()
        } else {
            settleOnEnd(force: true)
        }
    }

    /// The stream's scroll view joined the window (a push starts). A page whose messages were
    /// already loaded is laid out once off screen first: its bottom anchor lands on the lazy
    /// rows' estimated height (hundreds of points past the end) and the settle that follows
    /// moves only SwiftUI's position: the `UIScrollView` kept the estimate, so the page slid in
    /// and stayed with the last message under the title and a blank screen below it, until
    /// dragged, while every reading said it was on the end. Scrolled again now, by id (a new
    /// request reaches the scroll view), then onto the bar by offset; before the slide's first
    /// frame.
    private func attachedToWindow() {
        slog("attached to window")
        #if DEBUG
        if let inject = StreamLog.injectPastEnd, let scrollView = track.scrollView {
            // Debug: put the scroll view past its content as the device left it (XIN 5902 A).
            Task {
                try? await Task.sleep(for: .milliseconds(inject))
                let y = scrollView.contentSize.height + 300
                slog("INJECT past end → \(f(y))\(StreamLog.injectMutes ? " (corrections muted)" : "")")
                StreamLog.muted = StreamLog.injectMutes
                scrollView.setContentOffset(CGPoint(x: 0, y: y), animated: false)
            }
        }
        #endif
        guard holdsBottom, !landing, store.phase == .loaded, !isEmpty, !entries.isEmpty else { return }
        requestTail()
        Task {
            try? await Task.sleep(for: .milliseconds(16))
            settleOnEnd(force: true)
            scheduleViewportCheck()
        }
    }

    private func loadOlderIfNeeded() {
        guard edges.nearTop, store.phase == .loaded, store.hasOlder, !store.isLoadingOlder, !holdingForOlder else { return }
        holdingForOlder = true
        slog("older page requested (messages \(store.messages.count))")
        Task {
            await store.loadOlder()
            slog("older page merged (messages \(store.messages.count) hasOlder \(store.hasOlder))")
            // Rows came in above: the end marker's report (from where it was last laid out) no
            // longer says where the end is. Not held, nothing needs it until it reports again.
            if !holdsBottom { streamEnd = nil }
            try? await Task.sleep(for: .milliseconds(250))
            holdingForOlder = false
        }
    }

    /// The task page, not held on the end and attached to the live tail: messages after the
    /// newest held are new arrivals (the jump-to-latest count, build 6 §2).
    private func countArrivalsFromHere() {
        guard !holdsBottom, !store.hasNewer, unpinnedAfterSeq == nil, store.phase == .loaded else { return }
        unpinnedAfterSeq = store.messages.last?.seq
    }

    /// Loaded from the oldest (the task page): the next page goes on below as the end nears. It
    /// joins below the visible rows (the size-change anchor is the top: the list does not move).
    private func loadNewerIfNeeded() {
        guard edges.nearBottom, store.phase == .loaded, store.hasNewer, !store.isLoadingNewer else { return }
        Task { await store.loadNewer() }
    }

    /// The people of the loaded messages and their reply previews; the channel's roster first.
    private var avatarNeeds: AvatarNeeds {
        guard store.phase == .loaded else { return AvatarNeeds() }
        return derived.avatarNeeds(channelId: store.channelId, messages: store.messages, threads: store.threads)
    }

    @ViewBuilder private var streamContent: some View {
        if let task {
            // The task head (42) scrolls away with the discussion under it.
            TaskHeadSection(model: task.model)
                .id(TaskHeadSection.id)
        }
        switch store.phase {
        case .idle, .loading:
            if showsSpinner {
                ProgressView()
                    .tint(.raftTextSecondary)
                    .padding(.top, task == nil ? 120 : 24)
                    .accessibilityLabel(Text(L10n.t("ios_loading", "Loading")))
            }
        case .failed:
            LoadErrorView(title: L10n.t("ios_chat_error_load", "Could not load messages"), top: 72) {
                Task { await store.loadLatest() }
            }
        case .loaded:
            if isEmpty {
                // A conversation's empty state is pinned above the stream (`pinnedEmptyState`).
                if task != nil { TaskDiscussionEmpty() }
            } else {
                if store.isLoadingOlder { LoadingOlderRow() }
                ForEach(streamItems) { item in
                    if TypingHandoff.isTypingId(item.id) {
                        typingItem(item)
                    } else if let entry = item.entry {
                        entryView(entry)
                    }
                }
                if joinFlow.joinedHere {
                    JoinedSystemLine(name: store.title)
                        .padding(.top, 16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            if isEmpty && joinFlow.joinedHere && task != nil {
                JoinedSystemLine(name: store.title)
                    .padding(.top, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    /// The entries and the typing rows, the replies under their typing row's id (`TypingHandoff`).
    private var streamItems: [StreamItem] {
        let tail = store.messages.suffix(8).map { (entryId: "m:\($0.id)", agentId: $0.senderType == "agent" ? Optional($0.senderId) : nil) }
        typingHandoff.update(typing: store.typingAgentIds, messages: Array(tail))
        return StreamItem.items(entries, handoff: typingHandoff)
    }

    /// A typing row, or the reply that replaced it (build 6 §6): pushed in on S; the reply in
    /// its place, the avatar and name where they were.
    @ViewBuilder private func typingItem(_ item: StreamItem) -> some View {
        // Adopted by its reply: the reply's agent and grouping (the avatar and name stay drawn).
        let replyAgent: (id: String, continuation: Bool)? = {
            guard case .message(let message, let continuation)? = item.entry?.kind, message.senderType == "agent" else { return nil }
            return (message.senderId, continuation)
        }()
        let agentId = item.slot?.agentId ?? replyAgent?.id
        TypingSlotItem(
            slot: item.slot,
            persona: agentId.map { workspace.directory.persona(type: "agent", id: $0, name: nil) },
            continuation: replyAgent?.continuation ?? (agentId.map { typingContinues($0) } ?? false),
            reply: { if let entry = item.entry { entryView(entry) } },
            hasReply: item.entry != nil
        )
    }

    /// The agent's reply would continue its last message (as `ChatTimeline` decides it).
    private func typingContinues(_ agentId: String) -> Bool {
        guard case .message(let message, _)? = entries.last?.kind, message.senderType == "agent", message.senderId == agentId,
              let date = message.createdDate else { return false }
        let age = Date().timeIntervalSince(date)
        return age >= 0 && age < 300 && Calendar.current.isDateInToday(date)
    }

    /// The empty conversation's art and line (14), with the joined line under it. Not a row of
    /// the stream: an empty scroll view is positioned by its anchors, and the bottom anchors
    /// (initial offset, size changes) with the keyboard's inset put it centred, then at the top,
    /// then centred again, a frame or two after the keyboard. Pinned to the top of the visible
    /// area instead, under the header, whatever the keyboard does.
    @ViewBuilder private var pinnedEmptyState: some View {
        if isEmpty && task == nil {
            VStack(spacing: 0) {
                emptyState
                if joinFlow.joinedHere {
                    JoinedSystemLine(name: store.title)
                        .padding(.top, 16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.top, headerInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea(.keyboard)
            // Taps reach the scroll view under it (a tap ends writing).
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder private func entryView(_ entry: ChatEntry) -> some View {
        // A message or this device's pending send: one view for both (not two branches), so the
        // server's copy of a send (same entry id, `ChatTimeline.entries`) turns the same row sent
        // in place: its opacity, its image and its height carry over.
        if let item = messageRow(entry) {
            MessageRowView(
                row: item.row,
                context: context,
                continuation: item.continuation,
                showsAddReaction: !isPreview,
                highlighted: interactions.highlightedId == entry.id,
                interactive: !item.deleted,
                actions: actions(for: item.row)
            )
            .equatable()
            .accessibilityFocused($focusedEntry, equals: entry.id)
            .landingFrame(landingTarget == entry.id) { targetFrame = $0 }
            .padding(.top, item.continuation ? 6 : 16)
            .sentRowPushIn(item.row.pending?.createdAt)
        } else {
            switch entry.kind {
            case .date(let text):
                DateLine(text: text).padding(.top, 16)
            case .system(let message):
                SystemMessageRow(message: message, context: context)
                    .landingFrame(landingTarget == entry.id) { targetFrame = $0 }
                    .padding(.top, 16)
            case .taskHandoff(let message, let handoff):
                TaskHandoffRow(message: message, handoff: handoff, context: context) { model.openTaskRef($0, store: workspace.taskStore) }
                    .landingFrame(landingTarget == entry.id) { targetFrame = $0 }
                    .padding(.top, 16)
            case .message, .pending:
                EmptyView()
            }
        }
    }

    /// The row of a message or pending entry: (row, continuation, deleted).
    private func messageRow(_ entry: ChatEntry) -> (row: MessageRowModel, continuation: Bool, deleted: Bool)? {
        switch entry.kind {
        case .message(let message, let continuation):
            (ChatRows.row(message, directory: workspace.directory, currentUserId: store.currentUserId, thread: store.threads[message.id]), continuation, message.isDeleted)
        case .pending(let pending, let continuation):
            (ChatRows.row(pending, me: me), continuation, false)
        default:
            nil
        }
    }

    // MARK: ListViewKit stream

    /// Every conversation and the task page's discussion (`LVKSwitch`): the stream is the
    /// ListViewKit list (`LVKChatStream`).
    private var usesLVK: Bool { LVKSwitch.applies(task != nil ? .taskPage : .conversation(store.kind)) }

    /// The stream as a ListViewKit list, the composer its bottom bar as for the scroll view:
    /// the list's frame ends on the composer and moves with the keyboard's safe area. The task
    /// page's head is its first row; the page opens at its top there (`opensAtTop`), and newer
    /// pages of its discussion load as its end nears (`hasNewer`).
    private func lvkStream(verticalBar: Bool) -> some View {
        LVKChatStream(
            items: lvkItems,
            topInset: headerInset,
            hasOlder: store.phase == .loaded && store.hasOlder,
            hasNewer: store.phase == .loaded && store.hasNewer,
            styleKey: "\(colorScheme)|\(typeSize)|\(messageTextSize.rawValue)|\(verticalBar)|\(collapsesLong)",
            controller: lvk,
            landOn: lvkLandOn,
            opensAtTop: opensAtTop,
            render: { lvkRow($0) },
            onNearTop: { lvkLoadOlder() },
            onNearBottom: { lvkLoadNewer() },
            onTap: {
                dmActivity?.collapse()
                if composer.mentionQuery != nil { composer.dismissedQuery = composer.mentionQuery }
                composerFocused = false
            },
            onBeginDragging: {
                dmActivity?.collapse()
            },
            onPinned: { pinned in
                // Not on the end of a window loaded from the oldest: newer pages still follow.
                let held = pinned && !store.hasNewer
                if holdsBottom != held { holdsBottom = held }
            },
            onFarFromEnd: { far in if jumpShown != far { jumpShown = far } },
            onLanded: { id in
                // Shown with the highlight on, as the SwiftUI stream's landing.
                guard let id else { return }
                interactions.flash(id)
                focusedEntry = id
            },
            watchedRow: FirstUnread.rowId,
            onShown: { [unread, store] seq, line in unread.shown(lastSeq: seq, line: line, store: store) }
        )
        .environment(\.quoteActions, quoteActions)
        .modifier(FirstUnreadOverlay(unread: unread, store: store, topInset: headerInset, action: jumpToFirstUnread))
        .overlay(alignment: .bottom) { backToReplyOverlay }
        .overlay(alignment: .top) { if task == nil { lvkPhaseState } }
        .overlay(alignment: .top) { pinnedEmptyState }
        .jumpToLatest(
            shown: backToReply == nil && JumpToLatest.isShown(farFromEnd: jumpShown, detached: store.isDetached, unseen: unseenCount, atEnd: holdsBottom, landing: false, loaded: store.phase == .loaded),
            count: unseenCount,
            unread: task == nil && !isTask ? unread : nil,
            action: {
                Task {
                    if store.isDetached {
                        // The newest page replaces the window: on its end once it is in.
                        await store.jumpToLatest()
                        lvk.nextUpdate = .end(animated: false)
                    } else {
                        lvk.scrollToBottom(animated: true)
                    }
                }
            }
        )
        .safeAreaBar(edge: .bottom) {
            composerBar
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { barTop = $0 }
        }
        .composerPageBottom()
        .onChange(of: questionCards?.reveal) { _, request in
            if let request { revealQuestionCard(request) }
        }
    }

    /// A question card's field took the focus: its bottom over the composer, along the
    /// keyboard's rise (qcard-spec §4.4, `LVKChatContainer.revealBottom`).
    private func revealQuestionCard(_ request: QuestionRevealRequest) {
        lvk.revealBottom(of: request.rowId)
    }

    /// The rows: the entries and typing rows (`streamItems`), the older page's spinner on top.
    /// The task page's head first, from the first frame, with its discussion's loading, error
    /// and empty states under it (a conversation's are drawn over the list: `lvkPhaseState`,
    /// `pinnedEmptyState`).
    private var lvkItems: [LVKChatItem] {
        // Landing on a message: nothing until the window around it is in (`start`).
        guard !landing else { return [] }
        var items: [LVKChatItem] = []
        if task != nil {
            items.append(LVKChatItem(id: TaskHeadSection.id, kind: .header("task.head")))
            switch store.phase {
            case .idle, .loading:
                if showsSpinner { items.append(LVKChatItem(id: "lvk.phase", kind: .header("phase.loading"))) }
                return items
            case .failed:
                items.append(LVKChatItem(id: "lvk.phase", kind: .header("phase.failed")))
                return items
            case .loaded:
                if isEmpty {
                    items.append(LVKChatItem(id: "lvk.empty", kind: .header("task.empty")))
                    if joinFlow.joinedHere { items.append(LVKChatItem(id: "lvk.joined", kind: .header("joined|\(store.title)"))) }
                    return items
                }
            }
        } else {
            guard store.phase == .loaded, !isEmpty else { return [] }
        }
        if store.isLoadingOlder { items.append(LVKChatItem(id: "lvk.older", kind: .loadingOlder)) }
        let firstUnread = task == nil ? unread.resolve(store) : nil
        for var item in streamItems {
            if let firstUnread, let entry = item.entry, entry.messageId == firstUnread {
                items.append(LVKChatItem(id: FirstUnread.rowId, kind: .header(FirstUnread.headerKey)))
                // Under the line the message has its name row again.
                if case .message(let message, true) = entry.kind {
                    item.entry = ChatEntry(id: entry.id, kind: .message(message, continuation: false))
                }
            }
            if TypingHandoff.isTypingId(item.id) {
                let typingPresence = item.slot.map { workspace.directory.presence(forAgent: $0.agentId) }
                items.append(LVKChatItem(id: item.id, kind: .typing(agentId: item.slot?.agentId, presence: typingPresence, entry: item.entry), row: item.entry.flatMap { messageRow($0)?.row }))
            } else if let entry = item.entry {
                items.append(LVKChatItem(id: item.id, kind: .entry(entry), row: messageRow(entry)?.row, highlighted: interactions.highlightedId == entry.id))
            }
        }
        if joinFlow.joinedHere { items.append(LVKChatItem(id: "lvk.joined", kind: .header("joined|\(store.title)"))) }
        return items
    }

    /// Agents whose live status dots are visible in this conversation (DM peer, message senders, typing agents).
    private var watchedAgentIds: [String] {
        var ids: [String] = []
        if isDirectMessage,
           let dm = workspace.channelList.directMessage(id: store.channelId),
           dm.peerType == "agent", !dm.peerId.isEmpty {
            ids.append(dm.peerId)
        }
        for message in store.messages where message.senderType == "agent" && !message.senderId.isEmpty {
            ids.append(message.senderId)
        }
        ids.append(contentsOf: store.typingAgentIds)
        return ids
    }

    private func lvkRow(_ item: LVKChatItem) -> AnyView {
        switch item.kind {
        case .entry(let entry):
            AnyView(entryView(entry))
        case .typing(let agentId, _, let entry):
            AnyView(typingItem(StreamItem(id: item.id, entry: entry, slot: agentId.map { TypingHandoff.Slot(agentId: $0, id: item.id) })))
        case .loadingOlder:
            AnyView(LoadingOlderRow())
        case .header(let key):
            lvkHeader(key)
        }
    }

    /// The page's own rows (`LVKChatItem.Kind.header`), as the SwiftUI stream draws them
    /// (`streamContent`).
    private func lvkHeader(_ key: String) -> AnyView {
        switch key {
        case "task.head":
            if let task { return AnyView(TaskHeadSection(model: task.model)) }
            return AnyView(EmptyView())
        case "task.empty":
            return AnyView(TaskDiscussionEmpty())
        case FirstUnread.headerKey:
            return AnyView(UnreadLine().accessibilityFocused($focusedEntry, equals: FirstUnread.rowId))
        case "phase.loading":
            return AnyView(
                ProgressView()
                    .tint(.raftTextSecondary)
                    .padding(.top, 24)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(Text(L10n.t("ios_loading", "Loading")))
            )
        case "phase.failed":
            return AnyView(
                LoadErrorView(title: L10n.t("ios_chat_error_load", "Could not load messages"), top: 72) {
                    Task { await store.loadLatest() }
                }
            )
        default:
            // "joined|name": joined from the preview's Join bar.
            return AnyView(JoinedSystemLine(name: store.title).padding(.top, 16))
        }
    }

    /// Loading, or the load failed: over the (empty) list.
    @ViewBuilder private var lvkPhaseState: some View {
        switch store.phase {
        case .idle, .loading:
            if showsSpinner {
                ProgressView()
                    .tint(.raftTextSecondary)
                    .padding(.top, 120 + headerInset)
                    .accessibilityLabel(Text(L10n.t("ios_loading", "Loading")))
            }
        case .failed:
            LoadErrorView(title: L10n.t("ios_chat_error_load", "Could not load messages"), top: 72 + headerInset) {
                Task { await store.loadLatest() }
            }
        case .loaded:
            EmptyView()
        }
    }

    /// Near the top: the older page (the list keeps the reading position as it comes in).
    private func lvkLoadOlder() {
        guard store.phase == .loaded, store.hasOlder, !store.isLoadingOlder, !holdingForOlder else { return }
        holdingForOlder = true
        Task {
            await store.loadOlder()
            try? await Task.sleep(for: .milliseconds(250))
            holdingForOlder = false
        }
    }

    /// Loaded from the oldest (the task page): the next page joins below as the end nears; the
    /// list does not move (appended rows, its end not held while newer pages remain).
    private func lvkLoadNewer() {
        guard store.phase == .loaded, store.hasNewer, !store.isLoadingNewer else { return }
        Task { await store.loadNewer() }
    }

    // MARK: 14 Empty

    @ViewBuilder private var emptyState: some View {
        if isDirectMessage {
            EmptyStateView(
                title: L10n.f("ios_dm_empty_title", "This is the start of your conversation with %1$@", peer?.name ?? store.title),
                top: 24,
                horizontal: 24
            ) {
                if let peer { AvatarView(persona: peer, size: .lg) }
            }
        } else {
            EmptyStateView(
                title: L10n.f("ios_channel_empty_title", "This is the start of #%1$@", store.title.replacingOccurrences(of: "-", with: "\u{2011}")),
                detail: topic ?? L10n.t("ios_channel_empty_detail", "Share updates, files and questions with people and agents here."),
                top: 24,
                horizontal: 24
            ) {
                ChannelTile(large: true)
            }
        }
    }

    // MARK: Composer (§2.8)

    /// Isolated into its own child view so reading `@Observable composer` properties on every
    /// keystroke never invalidates `ChatView.body` or rebuilds `lvkItems`.
    private var composerBar: some View {
        ChatComposerBarView(
            composer: composer,
            dmAgentId: dmAgentPeerId,
            directory: workspace.directory,
            currentUserId: store.currentUserId,
            workingHere: workingHere,
            holdsBottom: holdsBottom,
            showsPanel: !isTask || task != nil,
            mode: task != nil ? .task : isDirectMessage ? .directMessage(peer?.name ?? store.title) : .channel(store.title),
            focus: $composerFocused,
            send: send,
            pickPhotos: { pickingPhotos = true },
            takePhoto: { takingPhoto = true },
            pickFiles: { importingFiles = true },
            isPickingAttachment: pickingPhotos || takingPhoto || importingFiles,
            retryUpload: { id in
                composer.retryUpload(id, channelId: store.channelId, api: workspace.api, readOnly: model.preferences.readOnly)
            },
            join: composerJoin,
            openQuote: { if let quote = composer.quote { jumpToQuoted(quote.messageId, from: nil) } },
            openWorkingHere: {
                composerFocused = false
                showsWorkingHere = true
            }
        )
    }

    /// Whether the capsule is on screen (drives its appear / leave animation).
    private var workingHereVisible: Bool {
        guard let shown = workingHere.shown else { return false }
        return !(shown.summary.isAllTyping && holdsBottom)
    }

    /// The Join bar while previewing; on a task page, its stand-in without write access (42i).
    private var composerJoin: ComposerJoin? {
        if let task {
            return task.composerJoin(joinFlow.bar(channelId: task.channelId, name: task.channelName, workspace: workspace, reduceMotion: reduceMotion))
        }
        return isPreview ? joinFlow.bar(channelId: store.channelId, name: store.title, workspace: workspace, reduceMotion: reduceMotion) : nil
    }

    /// Scrolls to the newest message, animated, and holds the list there. Detached (opened at
    /// an older message), the newest page is loaded first.
    ///
    /// - The list first moves, without animation, to a few rows above the end, and the animation
    ///   runs over that last stretch: animated from far away, it passed through lazy rows not laid
    ///   out yet and showed an empty list for a few frames.
    /// - Held, and settled on the last row's laid-out end, once the animation has run. Not from
    ///   `withAnimation`'s completion: a scroll position change has nothing it waits for, so that
    ///   ran at once and its unanimated settle cut the animation to a jump. Not held while it runs
    ///   either: its first frame (the phase still idle, a screen from the end) re-pinned the list.
    private func scrollToLatest() {
        guard !jumpingToLatest else { return }
        jumpingToLatest = true
        jumpLanded = false
        Task {
            defer { jumpingToLatest = false }
            if store.isDetached { await store.jumpToLatest() }
            holdsBottom = false
            let entries = entries
            guard !entries.isEmpty else { return }
            // Within 1.5 screens: straight there on S. The approach below starts a few rows above
            // the end, which from this close was above where the list stood (build 6 §3).
            if !store.isDetached, distanceToEnd <= geometry.visible * SendScroll.smoothReach {
                await scrollToEndSmoothly()
                return
            }
            if entries.count > Self.jumpApproachRows {
                let startTop = geometry.top
                position.scrollTo(id: entries[entries.count - 1 - Self.jumpApproachRows].id, anchor: .bottom)
                // Until the move is laid out (the rows there are then measured), at most 0.2s.
                for _ in 0..<12 {
                    try? await Task.sleep(for: .milliseconds(17))
                    if abs(geometry.top - startTop) >= 0.5 { break }
                }
                try? await Task.sleep(for: .milliseconds(17))
            }
            let touches = track.touches
            withAnimation(.smooth(duration: Self.jumpDuration)) {
                position.scrollTo(id: BottomPin.tailID, anchor: .bottom)
            }
            try? await Task.sleep(for: .seconds(Self.jumpDuration))
            for _ in 0..<20 where !scrollIdle { try? await Task.sleep(for: .milliseconds(17)) }
            // The user took the list meanwhile: it is theirs.
            guard track.touches == touches, scrollIdle else { return }
            holdsBottom = true
            settleOnEnd(force: true)
        }
    }

    /// How many rows above the end the jump to latest starts its animation from, and its length.
    private static let jumpApproachRows = 6
    private static let jumpDuration = 0.35

    private func addFiles(_ files: [UploadFile]) {
        guard !files.isEmpty else { return }
        composer.add(files, channelId: store.channelId, api: workspace.api, readOnly: model.preferences.readOnly)
    }

    private func send() {
        guard composer.canSend, !track.liftStarting, !track.preparingSend else { return }
        guard !model.preferences.readOnly else {
            model.showToast(StoreError.readOnly.errorDescription ?? "")
            return
        }
        let draft = composer
        guard !draft.hasFailedUploads else {
            model.showToast(.above(draft.top, ComposerModel.failedUploadNotice))
            return
        }
        // Refused before anything is cleared: the draft stays.
        guard !draft.isTooLong else {
            model.showToast(.above(draft.top, ComposerModel.tooLongNotice))
            return
        }
        // An image's preview (its row's bitmap) not made yet: made off the main thread first,
        // then sent. Never decoded on the main thread as the row joins (send-flow b6 #12).
        if draft.needsPreviews {
            track.preparingSend = true
            Task { @MainActor in
                await draft.preparePreviews()
                track.preparingSend = false
                if composer === draft { send() }
            }
            return
        }
        let files = draft.localAttachments()
        dmActivity?.noteUserSentMessage()
        sendTick += 1
        // The row shows on the tap, marked as sending; uploads and the request follow. One S
        // transaction (send-flow b6 #5): the composer collapses, its tray goes at once, the row
        // pushes in from 12pt below.
        var sent: String?
        let enqueue = {
            sent = store.enqueue(
                draft.text,
                mentions: draft.resolvedMentions,
                hasAttachments: !draft.attachments.isEmpty,
                attachmentNames: draft.attachments.map(\.filename),
                attachments: files,
                asTask: draft.asTask,
                quote: draft.quote
            )
        }
        if usesLVK {
            // The ListViewKit stream: the row is appended (`ListView.append`) and the list
            // springs to its end; the composer collapses on S meanwhile. Away from the newest
            // messages (a landing's window, the task page's discussion loaded from the oldest),
            // the newest page comes in first and the list is put on its end at once (§3).
            let away = store.hasNewer || store.isDetached
            if !away { lvk.revealsNextUpdate = true }
            var still = Transaction(animation: nil)
            still.disablesAnimations = true
            withTransaction(still) { enqueue() }
            withAnimation(.raftSend) { draft.sent = true }
            retire(draft)
            guard let randomId = sent else {
                lvk.nextUpdate = nil
                return
            }
            Task {
                if away {
                    await store.jumpToLatest()
                    lvk.nextUpdate = .end(animated: false)
                }
                await store.deliver(randomId, uploads: draft)
            }
            return
        }
        // Newer pages not loaded yet (the task page): the end is the newest page's, far below.
        let reveal = store.hasNewer ? .jump : sendScroll
        if reveal == .hold, !store.isDetached, liftable {
            // Pinned (build 6 §1, §5): the composer collapses on S and the stream goes up on S by
            // what the row adds beyond what the composer gives back (`SendLift`); rows already
            // there move only by that lift. The bottom size-change anchor moved the stream with
            // the stack's height as it ran from its estimate for the new row (a dip of up to
            // 140pt) and with the composer's live height; anchored at its top, the stream stays
            // put until the lift.
            //
            // The row joins first, on its own (still, drawn transparent: `SentRowPushIn`, below
            // the composer); the composer clears and collapses, and the stream lifts, together in
            // the next transaction, once that layout is done (send-flow b6 #13). In one with the
            // row, the row's layout held the transaction's first frame on screen for 2-3 frames:
            // the field and tray emptied with the panel still at its full height.
            beginLift()
            Task { @MainActor in
                // The top anchor is in before the row joins (one frame).
                try? await Task.sleep(for: .milliseconds(20))
                track.liftStarting = false
                track.liftStart = SendLift.Start(top: geometry.top, visible: geometry.visible, barTop: barTop ?? 0)
                track.lift = 0
                track.liftRowIn = false
                track.liftHeld = true
                track.liftSend = sendTick
                // The row joins laid out at once (it pushes in itself, `SentRowPushIn`): laid out
                // on S, the stack's height ran from its estimate and fell below the stream's
                // offset, which the scroll view then pulled down (44pt).
                var still = Transaction(animation: nil)
                still.disablesAnimations = true
                let sentId: String? = withTransaction(still) {
                    store.enqueue(
                        draft.text,
                        mentions: draft.resolvedMentions,
                        hasAttachments: !draft.attachments.isEmpty,
                        attachmentNames: draft.attachments.map(\.filename),
                        attachments: files,
                        asTask: draft.asTask
                    )
                }
                let tick = track.liftSend
                guard let randomId = sentId else {
                    track.liftHeld = false
                    withAnimation(.raftSend) { draft.sent = true }
                    retire(draft)
                    endLift(tick: tick)
                    return
                }
                // The row's layout is done (its end reported), at most 3 frames; then a turn of
                // the run loop, so that frame is committed before the clear's.
                for _ in 0..<SendLift.rowWaits where !track.liftRowIn && track.liftSend == tick {
                    try? await Task.sleep(for: .milliseconds(SendLift.rowWait))
                }
                await Task.yield()
                track.liftHeld = false
                withAnimation(.raftSend) { draft.sent = true }
                // The lift is aimed once the collapse is laid out: the composer's final top
                // (`barTop`) is known then, and its change lifts the stream in that layout. Aimed
                // here, at the composer's full height, an image's lift was ~90pt too far (241
                // for 151) until retargeted a frame later, its spring already running fast.
                // A composer that keeps its height reports nothing: lifted a frame later.
                if track.liftSend == tick, track.liftRowIn {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(SendLift.rowWait))
                        if track.liftSend == tick, track.liftStep == 0 { liftOnSend() }
                    }
                }
                retire(draft)
                Task {
                    // The row never laid out: the hold takes over again.
                    try? await Task.sleep(for: .milliseconds(800))
                    if track.liftSend == tick, !track.liftRowIn { endLift(tick: tick) }
                }
                await store.deliver(randomId, uploads: draft)
            }
            return
        } else if reveal == .jump, !store.isDetached {
            // Far up (§3): the row joins the stream and the stream is put on its end in one
            // still transaction (`jumpToEnd`); only the composer collapses on S.
            withAnimation(.raftSend) { draft.sent = true }
            var still = Transaction(animation: nil)
            still.disablesAnimations = true
            withTransaction(still) {
                enqueue()
                if sent != nil { jumpToEnd() }
            }
            retire(draft)
        } else {
            withAnimation(.raftSend) {
                draft.sent = true
                enqueue()
            }
            retire(draft)
        }
        guard let randomId = sent else { return }
        Task {
            await store.deliver(randomId, uploads: draft)
        }
        if reveal != .jump || store.isDetached { revealSent(reveal) }
    }

    /// The sent draft (drawn empty, `ComposerModel.sent`) gives way to a new model once the
    /// collapse has run (`retiresAfterCommit`): still, as the panel is already at that height
    /// (send-flow b6 #13).
    private var draftKey: String { "chat:\(store.channelId)" }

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

    /// A pinned send lifts the stream (`SendLift`) when the end is laid out and the content
    /// overflows; short content shows where it lies.
    private var liftable: Bool {
        guard let streamEnd, geometry.visible > 0 else { return false }
        return streamEnd.content + 12 > geometry.visible
    }

    private func beginLift() {
        track.liftStarting = true
        track.lifting = true
        track.liftSend = 0
        track.liftStep = 0
        var still = Transaction(animation: nil)
        still.disablesAnimations = true
        withTransaction(still) { sendLift = true }
    }

    /// The sent row is laid out (the end moved), it grew (an image, a reply), or the composer's
    /// final top moved: the stream is drawn up on S to put the end 12pt above the composer's
    /// final top (`SendLift`), on the composer's own spring; committed once it has run.
    private func liftOnSend() {
        guard let streamEnd, let barTop else { return }
        let lift = SendLift.lift(endContent: streamEnd.content, barTop: barTop, from: track.liftStart)
        guard track.liftStep == 0 || abs(lift - track.lift) >= 0.5 else { return }
        track.liftStep += 1
        track.lift = lift
        // A tall row (an image) rises no faster than `SendLift.topSpeed`; the composer still
        // closes on S.
        withAnimation(SendLift.animation(lift: lift)) { followOffset = -lift }
        let tick = track.liftSend, step = track.liftStep
        Task {
            try? await Task.sleep(for: .seconds(SendLift.commitDelay(lift: lift)))
            var waits = 0
            while track.liftSend == tick, track.liftStep == step, waits < SendLift.settleWaits,
                  let barTop = self.barTop,
                  !SendLift.barSettled(visible: geometry.visible, barTop: barTop, from: track.liftStart) {
                try? await Task.sleep(for: .seconds(SendLift.settleWait))
                waits += 1
            }
            if track.liftSend == tick, track.liftStep == step { commitLift(tick: tick) }
        }
    }

    /// The lift has run: the stream is scrolled by it as its drawn offset goes, in one frame;
    /// then held on the end again. On the scroll view itself: a position request lands a frame
    /// or two after the drawn offset has gone (the stream showed unlifted in between).
    private func commitLift(tick: Int) {
        guard track.lifting, track.liftSend == tick else { return }
        let lift = track.lift
        if abs(lift) >= 0.5 {
            if let scrollView = track.scrollView {
                let offset = scrollView.contentOffset
                scrollView.setContentOffset(CGPoint(x: offset.x, y: offset.y + lift), animated: false)
            } else {
                scrollStream(toTop: geometry.top + lift)
            }
        }
        endLift(tick: tick)
    }

    /// Back to the hold: the drawn lift goes (in the commit's frame), the size-change anchor is
    /// the bottom again, and the end is settled on the composer.
    private func endLift(tick: Int) {
        guard track.lifting, track.liftSend == tick else { return }
        track.lifting = false
        track.liftSend = 0
        track.lift = 0
        track.liftRowIn = false
        var still = Transaction(animation: nil)
        still.disablesAnimations = true
        withTransaction(still) {
            followOffset = 0
            sendLift = false
        }
        holdsBottom = true
        track.endHold.reset()
        Task {
            await Task.yield()
            settleOnEnd(force: true)
        }
    }

    /// What a send now does to the stream (§3), decided before its row joins it.
    private var sendScroll: SendScroll {
        let pinned = holdsBottom || isPinnedNow
        return SendScroll.action(pinned: pinned, distance: distanceToEnd, visible: geometry.visible, overflows: geometry.contentHeight > geometry.visible || pinned)
    }

    /// The sent row at the bottom. At the end already: held there, and the hold puts the row on
    /// the bar by offset as it is laid out (`holdBottom`, `settleOnEnd`), with the size-change
    /// anchor at the bottom in between, so the list never moves away. Not an animated
    /// `scrollTo(edge: .bottom)`: the edge was resolved on the lazy rows' estimated height, past
    /// the end (a blank list for a few frames, or the end a screen up), and the hold's settle
    /// then pulled it back down. Further up: the jump to latest.
    ///
    /// Scrolled up (build 6 §3): within 1.5 screens, scrolled to the end on S; further, put on
    /// the end at once (no animation: an animated scroll from there passed through older rows),
    /// then held, so the new row pushes in where it lands.
    private func revealSent(_ action: SendScroll) {
        switch action {
        case .hold:
            holdsBottom = true
            Task {
                await Task.yield()
                settleOnEnd(force: true)
            }
        case .smooth:
            holdsBottom = false
            Task { await scrollToEndSmoothly() }
        case .jump:
            if store.hasNewer {
                // Loaded from the oldest (the task page): the newest page, then on its end at
                // once, as a far send in a channel (§3).
                Task {
                    await store.jumpToLatest()
                    var still = Transaction(animation: nil)
                    still.disablesAnimations = true
                    withTransaction(still) { jumpToEnd() }
                }
                return
            }
            if store.isDetached {
                scrollToLatest()
                return
            }
            var still = Transaction(animation: nil)
            still.disablesAnimations = true
            withTransaction(still) { jumpToEnd() }
        case .none:
            break
        }
    }

    /// Puts the stream on its end at once (§3, a send far up): the last row by id (the lazy stack
    /// lays the end out there), the hold standing aside until the end marker reports from there
    /// (its last report is from far up: the hold's offset from it pulled the stream back short of
    /// the end, ~230pt), then onto the composer by offset; then held.
    private func jumpToEnd() {
        holdsBottom = true
        track.endHold.reset()
        // The marker's last report is from where it was last laid out: not the end's place now.
        streamEnd = nil
        track.jumping = true
        if !entries.isEmpty { requestTail() }
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            // Never laid out there (a request lost): the hold's own way back to the end.
            if track.jumping { landJump() }
        }
    }

    /// The jump's request reached the end: the marker is laid out (it reports again). From here
    /// the hold keeps the end on the composer by offset (what the marker's bottom by id left).
    private func landJump() {
        track.jumping = false
        if streamEnd == nil { reanchor() } else { settleOnEnd(force: true) }
        scheduleViewportCheck()
    }

    /// A swipe that began pinned let the keyboard go (`dismissDrag`), at the keyboard's release
    /// move: the end is put back on the bar (what the drag scrolled under it; the
    /// momentum stops) and held, and the change is animated over the rest of the keyboard's move
    /// on its curve (`KeyboardScrollFollower.shift`).
    /// The bar rides the keyboard down from where the drag left it, the held end with it (the
    /// bottom size-change anchor). Back on S once the keyboard was down, the list snapped up
    /// 84pt after the release, or wobbled ±10pt, the reply hidden under the composer until then
    /// (b7 acceptance).
    private func backOnEndAlongKeyboard(_ move: KeyboardMotion.Move, scrollView: UIScrollView) {
        dismissDrag = false
        track.repinMoveStart = move.start
        holdsBottom = true
        let end = endTop(visible: geometry.visible).map { max($0, geometry.maxTop) } ?? geometry.maxTop
        let delta = end - geometry.top
        slog("back on end along the keyboard delta \(f(delta))")
        if position.viewID != nil || position.edge != nil || track.requestedTop != nil {
            var still = Transaction(animation: nil)
            still.disablesAnimations = true
            withTransaction(still) { position = ScrollPosition() }
            track.requestedTop = nil
        }
        // Set even when it is there: that stops the drag's momentum.
        track.keyboardFollower.shift(by: delta, along: move)
        let start = move.start
        DispatchQueue.main.asyncAfter(deadline: .now() + move.remaining(at: CACurrentMediaTime()) + KeyboardMotion.settleMargin + 0.02) {
            guard track.repinMoveStart == start else { return }
            track.repinMoveStart = nil
            settleOnEnd(force: false)
            scheduleViewportCheck()
        }
    }

    /// The finger let go while a release re-pins the end (`backOnEndAlongKeyboard`). The
    /// keyboard's release notification comes before the pan's end (the simulator's trace:
    /// 80–110ms before), and the pan's end then began the drag's deceleration over the re-pin:
    /// the list flung on 180–390pt past the end, and on 775pt in a DM, after the keyboard had
    /// gone (b7 round 2). The momentum is stopped and the end taken back along the rest of the
    /// keyboard's move.
    private func releasedDuringRepin() {
        guard let start = track.repinMoveStart, let move = KeyboardMotion.shared.move, move.start == start,
              let end = track.keyboardFollower.endOffset, let offset = track.keyboardFollower.offset else { return }
        slog("released during the re-pin: back on end delta \(f(end - offset))")
        track.keyboardFollower.shift(by: end - offset, along: move)
    }

    /// The focus goes with a drag's dismissal at its release, on the keyboard's animation, as a
    /// tap close drops it before its move: UIKit dropped it only once the keyboard was gone, and
    /// the composer's focused row then folded away with no animation, the held list stepping
    /// 22pt down after the keyboard had stopped.
    private func dropFocusAlongKeyboard(_ move: KeyboardMotion.Move) {
        withAnimation(KeyboardPresence.animation(move.timing, duration: move.duration)) { composerFocused = false }
    }

    /// A swipe that began pinned took the keyboard down (`dismissDrag`), with no release move
    /// seen (`backOnEndAlongKeyboard`): back on the end on S, from where the drag let go (its
    /// momentum stops), and held, so what arrives next (the reply, its typing row) shows above
    /// the composer.
    private func backOnEndAfterDismiss() {
        if let move = KeyboardMotion.shared.move, !move.rises, move.isMoving(at: CACurrentMediaTime()),
           let scrollView = track.scrollView, !scrollView.isTracking, !track.jumping, !track.lifting, !landing {
            backOnEndAlongKeyboard(move, scrollView: scrollView)
            return
        }
        dismissDrag = false
        Task { await scrollToEndSmoothly(waitsForRow: false) }
    }

    /// To the end on S, by offset (the rows on the way are laid out: they are within a screen
    /// and a half), then held there.
    private func scrollToEndSmoothly(waitsForRow: Bool = true) async {
        let startHeight = geometry.contentHeight
        // The new row joins the layout (the content height changes), at most 3 frames.
        for _ in 0..<3 where waitsForRow && geometry.contentHeight == startHeight {
            try? await Task.sleep(for: .milliseconds(17))
        }
        let touches = track.touches
        let target = endTop(visible: geometry.visible).map { max($0, geometry.maxTop) } ?? geometry.maxTop
        withAnimation(.streamPush) { scrollStream(toTop: target) }
        try? await Task.sleep(for: .milliseconds(320))
        for _ in 0..<10 where !scrollIdle { try? await Task.sleep(for: .milliseconds(17)) }
        guard track.touches == touches else { return }
        holdsBottom = true
        settleOnEnd(force: true)
    }

    // MARK: Actions (§3-12, §3-15)

    private func react(_ messageId: String, _ emoji: String) {
        Task { await store.toggleReaction(emoji, on: messageId) }
    }

    private func actions(for row: MessageRowModel) -> MessageRowActions {
        var actions = MessageRowActions()
        if let message = row.message, isPreview {
            // Preview (§11 26): read-only. Chips do nothing; long press offers Copy text / link.
            actions.openThread = { openThread(message) }
            actions.copyLink = { copyLink(message) }
            actions.openAttachment = { open($0) }
            actions.copyText = { copy(row.plainText) }
            actions.longPress = { frame in lift(row, message: message, frame: frame) }
        } else if let message = row.message {
            actions.toggleReaction = { emoji in react(message.id, emoji) }
            actions.addReaction = { interactions.pickEmoji(for: message.id) }
            if !isTask {
                actions.openThread = { openThread(message) }
                actions.replyInThread = { openThread(message) }
                actions.copyLink = { copyLink(message) }
            }
            actions.toggleSaved = workspace.saved.toggleAction(for: message)
            actions.openAttachment = { open($0) }
            actions.copyText = { copy(row.plainText) }
            actions.longPress = { frame in lift(row, message: message, frame: frame) }
        } else if let pending = row.pending {
            actions.retry = { Task { await store.retry(pending.randomId) } }
            actions.delete = { deleteUnsent(pending.randomId) }
            actions.copyText = { copy(row.plainText) }
            actions.longPress = { frame in liftPending(row, pending: pending, frame: frame) }
        }
        return actions
    }

    private func lift(_ row: MessageRowModel, message: Message, frame: CGRect) {
        composerFocused = false
        var items = [
            MessageMenuItem(id: "reply", title: L10n.t("thread_action_reply_in_thread", "Reply in thread"), systemImage: "text.bubble") { openThread(message) },
            MessageMenuItem(id: "copy", title: L10n.t("file_preview_action_copy_text", "Copy text"), systemImage: "doc.on.doc") { copy(row.plainText) },
            MessageMenuItem(id: "link", title: L10n.t("thread_action_copy_link", "Copy link"), systemImage: "link") { copyLink(message) },
        ]
        if isTask { items.removeAll { $0.id == "reply" || $0.id == "link" } }
        if isPreview { items.removeAll { $0.id == "reply" } }
        // §24.5: Quote after Reply in thread (first where there is none).
        if !isPreview, QuoteReply.canQuote(message), !LVKRowLift.pressStartedOnQuote {
            let quote = MessageMenuItem(id: "quote", title: L10n.t("ios_quote_action", "Quote"), systemImage: "text.quote") { [interactions] in
                presentAfterOverlay(interactions) { startQuote(message) }
            }
            items.insert(quote, at: items.first?.id == "reply" ? 1 : 0)
        }
        QuestionCardMenu.insert(into: &items, message: message) { copy($0) }
        TaskMessageMenu.insert(
            into: &items,
            offered: TaskMessageMenu.offersCreateTask(kind: store.kind, isPreview: isPreview, canWrite: workspace.taskStore.canWrite(channelId: store.channelId), message: message)
        ) { [interactions] in presentAfterOverlay(interactions) { newTaskFrom = message } }
        if !isPreview, let save = workspace.saved.menuItem(for: message) {
            let after = items.prefix(2).filter { $0.id == "reply" || $0.id == "quote" }.count
            items.insert(save, at: after)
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

    /// The rows' quote taps, faces and the selection's Quote.
    private var quoteActions: QuoteActions {
        var actions = QuoteActions()
        actions.jump = { (quote: ResolvedQuote, from: String) in jumpToQuoted(quote.messageId, from: from) }
        actions.persona = { (quote: ResolvedQuote) -> Persona in quotePersona(quote) }
        actions.attachmentSuffix = { (quote: ResolvedQuote) -> String? in
            guard let original = store.message(id: quote.messageId) else { return nil }
            return QuoteDisplay.attachmentSuffix(original.attachments)
        }
        if !isPreview {
            actions.quoteSelection = { (messageId: String, text: String) in
                guard let message = store.message(id: messageId) else { return }
                startQuote(message, selection: text)
            }
        }
        actions.isHydrating = { (id: String) -> Bool in store.hydratingQuotes.contains(id) }
        return actions
    }

    private func quotePersona(_ quote: ResolvedQuote) -> Persona {
        if let original = store.message(id: quote.messageId) { return workspace.directory.persona(for: original) }
        return workspace.directory.persona(type: quote.author.type, id: "", name: quote.author.name)
    }

    /// The composer quotes `message` (or the passage `selection` of it) and takes the focus.
    private func startQuote(_ message: Message, selection: String? = nil) {
        let name = workspace.directory.persona(for: message).name
        guard let quote = ComposerQuote.make(message: message, authorName: name, selection: selection) else { return }
        withAnimation(.raftSend) { composer.quote = quote }
        composerFocused = true
    }

    /// §24.3: to the quoted message. In the window: scrolled to its middle and flashed, and Back
    /// to reply offered; otherwise the conversation opens at it, or "isn't available".
    private func jumpToQuoted(_ messageId: String, from sourceId: String?) {
        let target = entries.entryId(forMessage: messageId)
        if store.message(id: messageId) != nil, lvk.scrollToRow(target) {
            interactions.flash(target)
            focusedEntry = target
            if let sourceId { offerBackToReply(entries.entryId(forMessage: sourceId)) }
            return
        }
        Task {
            do {
                _ = try await workspace.api.messageContext(messageId: messageId, channelId: store.channelId, before: 0, after: 0)
                var focused = ref
                focused.focusMessageId = messageId
                model.push(.conversation(focused))
            } catch {
                model.showToast(L10n.t("ios_quote_unavailable", "Original message isn’t available"))
            }
        }
    }

    /// The pill: the line at the top of the visible area, its message under it. Not loaded yet:
    /// the page around the read point first (`loadFirstUnread`).
    private func jumpToFirstUnread() {
        guard !unread.isJumping, let entry = unread.entry else { return }
        composerFocused = false
        if unread.resolve(store) != nil, lvk.bringToTop(FirstUnread.rowId, animated: !reduceMotion) {
            focusUnreadLine()
            return
        }
        unread.isJumping = true
        Task {
            defer { unread.isJumping = false }
            let loaded = await store.loadFirstUnread(after: entry.lastReadSeq, newestAtEntry: unread.newestAtEntry) {
                lvk.nextUpdate = .jump(LVKLanding(id: FirstUnread.rowId, placement: .top))
            }
            guard loaded else { return }
            // Deleted or hidden since: there is no first unread to go to.
            guard unread.resolve(store) != nil else {
                unread.markedAllRead(store)
                return
            }
            focusUnreadLine()
        }
    }

    /// VoiceOver goes to the line once it is in place.
    private func focusUnreadLine() {
        guard UIAccessibility.isVoiceOverRunning else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            focusedEntry = FirstUnread.rowId
        }
    }

    private func offerBackToReply(_ entryId: String) {
        Task { @MainActor in
            // Once the jump's scroll has run: only when the reply left the screen.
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

    /// Deletes a message that was not sent; Undo puts it back, still not sent.
    private func deleteUnsent(_ randomId: String) {
        guard let removed = withAnimation(.raftSend, { store.discard(randomId) }) else { return }
        model.showToast(.unsentDeleted(over: composer.top) { [store] in
            withAnimation(.raftSend) { store.restore(removed) }
        })
    }

    private func liftPending(_ row: MessageRowModel, pending: PendingSend, frame: CGRect) {
        composerFocused = false
        var items: [MessageMenuItem] = []
        if case .failed(let reason) = pending.state {
            items.append(MessageMenuItem(id: "retry", title: L10n.t("thread_send_failure_retry", "Retry"), systemImage: "arrow.clockwise") {
                Task { await store.retry(pending.randomId) }
            })
            items.append(MessageMenuItem(id: "copy", title: L10n.t("file_preview_action_copy_text", "Copy text"), systemImage: "doc.on.doc") { copy(row.plainText) })
            items.append(MessageMenuItem(id: "delete", title: L10n.t("common_delete", "Delete"), systemImage: "trash", destructive: true) {
                deleteUnsent(pending.randomId)
            })
            items.append(MessageMenuItem(id: "details", title: L10n.t("thread_send_failure_details", "Details"), systemImage: "info.circle") {
                interactions.showFailure(reason)
            })
        } else {
            items.append(MessageMenuItem(id: "copy", title: L10n.t("file_preview_action_copy_text", "Copy text"), systemImage: "doc.on.doc") { copy(row.plainText) })
        }
        interactions.present(MessageActionTarget(row: row, frame: frame, context: context, reactionsEnabled: false, items: items, react: { _ in }, moreReactions: {}))
    }

    private func openThread(_ message: Message) {
        let info = store.threads[message.id]
        model.push(.thread(ThreadRef(
            parentChannelId: store.channelId,
            parentMessageId: message.id,
            threadChannelId: info?.threadChannelId ?? message.threadSummary?.threadChannelId,
            title: store.title,
            parent: message
        )))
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

    private func copyLink(_ message: Message) {
        let url = Permalink.message(
            base: model.environment.webURL,
            serverSlug: model.servers.selectedServer?.slug,
            channelId: store.channelId,
            isDirectMessage: isDirectMessage,
            messageId: message.id
        )
        UIPasteboard.general.url = url
        model.showToast(L10n.t("common_copied", "Copied"))
    }
}

/// Calls `onAttach` whenever its view joins a window (the page goes on screen), and hands over
/// the scroll view it is in (`onScrollView`).
struct WindowAttachObserver: UIViewRepresentable {
    let onAttach: () -> Void
    var onScrollView: ((UIScrollView) -> Void)?

    func makeUIView(context: Context) -> Observer {
        let view = Observer()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: Observer, context: Context) {
        view.onAttach = onAttach
        view.onScrollView = onScrollView
    }

    final class Observer: UIView {
        var onAttach: (() -> Void)?
        var onScrollView: ((UIScrollView) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var view = superview
            while let candidate = view, !(candidate is UIScrollView) { view = candidate.superview }
            if let scrollView = view as? UIScrollView { onScrollView?(scrollView) }
            onAttach?()
        }
    }
}

/// Isolated composer bar for `ChatView`: observes `@Observable composer` and `workingHere`
/// without invalidating the parent chat stream on every keystroke or working-here transition.
private struct ChatComposerBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @State private var agentReminder = DMAgentReminderModel()
    /// A restart waiting for its confirmation (the agent page's): an agent that has not
    /// responded may still be at work.
    @State private var restartRequest: AgentResetRequest?
    let composer: ComposerModel
    /// The agent of a DM.
    let dmAgentId: String?
    let directory: DirectoryStore
    let currentUserId: String
    let workingHere: WorkingHereThrottle
    let holdsBottom: Bool
    let showsPanel: Bool
    let mode: ComposerPanel.Mode
    var focus: FocusState<Bool>.Binding
    let send: () -> Void
    let pickPhotos: () -> Void
    let takePhoto: () -> Void
    let pickFiles: () -> Void
    let isPickingAttachment: Bool
    let retryUpload: (UUID) -> Void
    let join: ComposerJoin?
    let openQuote: () -> Void
    let openWorkingHere: () -> Void

    private var mentionCandidates: [MentionCandidate] {
        guard let query = composer.mentionQuery else { return [] }
        return directory.mentionMatches(query, excluding: currentUserId)
    }

    private var workingHereVisible: Bool {
        guard let shown = workingHere.shown else { return false }
        return !(shown.summary.isAllTyping && holdsBottom)
    }

    private var reminderBar: DMAgentReminderBar? {
        guard let dmAgentId, let reminder = agentReminder.reminder(agentId: dmAgentId, workspace: workspace) else { return nil }
        let name = DMAgentReminderModel.agent(dmAgentId, in: workspace)?.visibleName ?? ""
        return DMAgentReminderBar(reminder: reminder, name: name) { action in
            switch action {
            case .start:
                agentReminder.perform(.start, agentId: dmAgentId, workspace: workspace, model: model)
            case .restart:
                restartRequest = AgentResetRequest(mode: .restart, agentId: dmAgentId, agentName: name)
            }
        }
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
            if composer.mentionQuery == nil || candidates.isEmpty, let shown = workingHere.shown,
               !(shown.summary.isAllTyping && holdsBottom) {
                HStack(spacing: 0) {
                    WorkingHereCapsule(display: shown, directory: directory, action: openWorkingHere)
                    Spacer(minLength: 0)
                }
                .transition(.opacity.combined(with: .offset(y: 8)))
            }
            if showsPanel {
                ComposerPanel(
                    mode: mode,
                    model: composer,
                    focus: focus,
                    candidates: candidates,
                    send: send,
                    pickPhotos: pickPhotos,
                    takePhoto: takePhoto,
                    pickFiles: pickFiles,
                    isPickingAttachment: isPickingAttachment,
                    retryUpload: retryUpload,
                    join: join,
                    openQuote: openQuote,
                    reminder: reminderBar
                )
            }
        }
        .task(id: DMAgentReminderModel.refreshKey(agentId: dmAgentId, workspace: workspace)) {
            // What the lists say can be minutes old.
            guard let dmAgentId, !model.isPreview else { return }
            await workspace.agents.refreshAgent(dmAgentId)
        }
        .task(id: reminderBar?.reminder.spokenKey) { await agentReminder.announce(reminderBar) }
        .agentResetConfirmations($restartRequest) { request in
            agentReminder.perform(.restart, agentId: request.agentId, workspace: workspace, model: model)
        }
        .composerBarInsets(focused: focus.wrappedValue)
        .animation(.smooth(duration: 0.2), value: candidates.isEmpty)
        .animation(.streamPush, value: workingHereVisible)
    }
}
