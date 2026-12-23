import SwiftUI

// MARK: First unread (batch 2 §3)

/// What was unread in a conversation as it opened: read before the page marks it read.
struct UnreadEntry: Hashable, Sendable {
    /// Home's count (the server's, plus the messages that came in since).
    var count: Int
    /// The read point: the first unread message is the first one after it.
    var lastReadSeq: Int64
}

/// The unread messages of one visit to a channel or DM: the pill's count, the line before the
/// first of them, and how many lie below the visible area. Fixed as the page opens: the read
/// receipt the page sends a second later changes none of it.
@MainActor
@Observable
final class FirstUnread {
    /// The line's row in the stream.
    nonisolated static let rowId = "lvk.unread"
    nonisolated static let headerKey = "unread"
    /// Messages above the first unread that come with the jump to it.
    nonisolated static let context = 20

    @ObservationIgnored let entry: UnreadEntry?
    /// The line was on screen, or everything was marked read: the pill is gone for this visit.
    private(set) var isDone = true
    /// The list has said what it shows: before that nobody knows whether the line is on screen,
    /// and the pill would flash.
    private(set) var isPlaced = false
    /// The jump's page is loading.
    var isJumping = false
    /// Unread messages under the visible area (jump to latest's number).
    private(set) var below = 0

    /// The first unread message once it was found: the line stays before it for the visit.
    @ObservationIgnored private(set) var messageId: String?
    @ObservationIgnored private var lastVisibleSeq: Int64?
    /// The newest message as the list first showed: later ones arrived during the visit.
    @ObservationIgnored private(set) var newestAtEntry: Int64?
    /// Read during the visit up to here (from the line on; without unread, all there was).
    @ObservationIgnored private var readThrough: Int64 = 0

    init(entry: UnreadEntry?) {
        let unread = entry.flatMap { $0.count > 0 ? $0 : nil }
        self.entry = unread
        if unread != nil { isDone = false }
        readThrough = unread?.lastReadSeq ?? 0
    }

    var showsPill: Bool { isPlaced && !isDone && !isJumping }

    /// A message that counts as unread: someone else's, not a system line, not deleted (as
    /// `ChannelListStore.noteMessage` counts).
    nonisolated static func counts(_ message: Message, currentUserId: String) -> Bool {
        let mine = message.senderType == "user" && message.senderId == currentUserId
        return !mine && !message.isDeleted && message.senderType != "system" && message.messageType != "system"
    }

    /// Unread messages after `seq`, up to `through`.
    nonisolated static func count(_ messages: [Message], after seq: Int64, through: Int64 = .max, currentUserId: String) -> Int {
        var count = 0
        for message in messages.reversed() {
            guard let value = message.seq else { continue }
            if value <= seq { break }
            if value <= through, counts(message, currentUserId: currentUserId) { count += 1 }
        }
        return count
    }

    /// The first unread message among `messages`, nil while it may be on an older page.
    nonisolated static func firstUnread(in messages: [Message], after seq: Int64, hasOlder: Bool, currentUserId: String) -> String? {
        guard let oldest = messages.first(where: { $0.seq != nil })?.seq, !hasOlder || oldest <= seq else { return nil }
        return messages.first { ($0.seq ?? 0) > seq && counts($0, currentUserId: currentUserId) }?.id
    }

    /// The message the line stands before, looked for until it is found.
    func resolve(_ store: ConversationStore) -> String? {
        guard let entry else { return nil }
        if messageId == nil {
            messageId = Self.firstUnread(in: store.messages, after: entry.lastReadSeq, hasOlder: store.hasOlder, currentUserId: store.currentUserId)
        }
        return messageId
    }

    /// What the list shows now: the last message on screen, and whether the line is.
    func shown(lastSeq: Int64?, line: Bool, store: ConversationStore) {
        if newestAtEntry == nil {
            newestAtEntry = store.newestSeq
            if entry == nil { readThrough = store.newestSeq ?? 0 }
        }
        lastVisibleSeq = lastSeq
        if line, !isDone { isDone = true }
        if !isPlaced { isPlaced = true }
        recount(store)
    }

    /// Everything was marked read elsewhere in the app.
    func markedAllRead(_ store: ConversationStore) {
        isDone = true
        readThrough = max(readThrough, store.newestSeq ?? 0)
        recount(store)
    }

    /// Called as the list moves by a message and as messages arrive.
    func recount(_ store: ConversationStore) {
        guard let last = lastVisibleSeq else { return }
        if isDone { readThrough = max(readThrough, last) }
        let value = remaining(below: max(readThrough, last), store: store)
        if below != value { below = value }
    }

    private func remaining(below floor: Int64, store: ConversationStore) -> Int {
        let me = store.currentUserId
        guard store.isDetached else { return Self.count(store.messages, after: floor, currentUserId: me) }
        // Newer messages are not loaded: what there was, less what was passed.
        guard let entry else { return store.missedWhileDetached }
        let total = entry.count + store.missedWhileDetached
        if floor <= entry.lastReadSeq { return total }
        guard let oldest = store.oldestSeq, !store.hasOlder || oldest <= entry.lastReadSeq else { return 0 }
        return max(0, total - Self.count(store.messages, after: entry.lastReadSeq, through: floor, currentUserId: me))
    }
}

extension Workspace {
    /// What is unread in a conversation now, to open it with.
    func unreadEntry(for ref: ConversationRef) -> UnreadEntry? {
        guard ref.kind == .channel || ref.kind == .directMessage, !channelList.isPreview(ref.channelId),
              let scope = channelList.unread[ref.channelId], scope.unreadCount > 0 else { return nil }
        let read = scope.maxReadSeq ?? ref.lastReadSeq ?? channelList.row(id: ref.channelId)?.maxReadSeq
        return UnreadEntry(count: scope.unreadCount, lastReadSeq: read ?? 0)
    }
}

/// "28 unread" under the title: to the first of them.
struct FirstUnreadPill: View {
    let unread: FirstUnread
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if unread.showsPill, let count = unread.entry?.count {
                button(count)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -8)))
            }
        }
        .animation(JumpToLatest.animation(shown: unread.showsPill), value: unread.showsPill)
    }

    private func button(_ count: Int) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 13, weight: .semibold))
                Text(verbatim: L10n.f("ios_unread_count_a11y", "%1$d unread", count))
                    .font(.custom(RaftFont.semibold, size: 14, relativeTo: .subheadline))
            }
            .foregroundStyle(Color.raftTextPrimary)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(minHeight: 36)
            .glassEffect(.regular.interactive(), in: .capsule)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text(L10n.t("chat_first_unread_hint_a11y", "Jumps to the first unread message")))
        .accessibilityIdentifier("first-unread-pill")
    }
}

/// The line before the first unread message.
struct UnreadLine: View {
    var body: some View {
        HStack(spacing: 10) {
            Text(L10n.t("chat_unread_divider", "Unread messages"))
                .raftFont(.grotesk(RaftFont.semibold, 12, relativeTo: .caption))
                .foregroundStyle(Color.raftUnreadText)
                .fixedSize()
            Rectangle()
                .fill(Color.raftPink)
                .frame(height: 1)
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("unread-line")
    }
}

/// The pill over the stream, 8pt under the title, and the counts kept up with the messages.
struct FirstUnreadOverlay: ViewModifier {
    let unread: FirstUnread
    let store: ConversationStore
    let topInset: CGFloat
    let action: () -> Void
    @Environment(Workspace.self) private var workspace

    func body(content: Content) -> some View {
        content
            .onChange(of: store.newestSeq) { unread.recount(store) }
            .onChange(of: store.missedWhileDetached) { unread.recount(store) }
            .onChange(of: workspace.channelList.readAllMarks[store.channelId]) { unread.markedAllRead(store) }
            .overlay(alignment: .top) {
                if store.phase == .loaded {
                    // The tap area reaches 4pt past the capsule.
                    FirstUnreadPill(unread: unread, action: action)
                        .padding(.top, max(topInset - 4, 0))
                }
            }
    }
}
