import SwiftUI

// MARK: Timeline (§2.6)

/// One line of a conversation: a date line, a message (or this device's pending send) with its
/// grouping, or a system notice.
struct ChatEntry: Identifiable, Hashable {
    enum Kind: Hashable {
        case date(String)
        case message(Message, continuation: Bool)
        case pending(PendingSend, continuation: Bool)
        case system(Message)
        /// A task hand-off line, drawn as its actor's message with the hand-off card (§15.8-3).
        case taskHandoff(Message, TaskHandoff)
    }

    let id: String
    let kind: Kind

    /// A message sent from this device (pending, failed, or the server's copy of it): `p:` ids.
    var isLocalSend: Bool { id.hasPrefix("p:") }

    /// The server's id of the message shown (nil: a date line, a pending send).
    var messageId: String? {
        switch kind {
        case .message(let message, _), .system(let message), .taskHandoff(let message, _): message.id
        case .date, .pending: nil
        }
    }
}

extension Array where Element == ChatEntry {
    /// The row id of a server message: `m:<id>`, or `p:<randomId>` for one sent from here.
    func entryId(forMessage messageId: String) -> String {
        for entry in self {
            switch entry.kind {
            case .message(let message, _), .system(let message), .taskHandoff(let message, _):
                if message.id == messageId { return entry.id }
            default:
                continue
            }
        }
        return "m:\(messageId)"
    }
}

enum ChatTimeline {
    /// Date lines between days; a message from the same author within 5 minutes of the previous
    /// one continues it (no avatar, no header).
    ///
    /// `localSends`: the `randomId`s sent from this device (`ConversationStore.localSendIds`).
    /// The server's copy of one keeps its pending row's id (`p:<randomId>`): the row turns sent
    /// in place (same view, its image and height kept) instead of being replaced by a new row.
    static func entries(messages: [Message], pending: [PendingSend], currentUserId: String, localSends: Set<String> = [], calendar: Calendar = .current) -> [ChatEntry] {
        var result: [ChatEntry] = []
        var previous: (sender: String, date: Date)?
        var lastDay: Date?
        let handoffs = TaskHandoffTimeline.handoffs(messages)

        func dateLine(for date: Date) {
            let day = calendar.startOfDay(for: date)
            guard lastDay != day else { return }
            lastDay = day
            previous = nil
            let key = dayKey(day, timeZone: calendar.timeZone)
            result.append(ChatEntry(id: "d:\(key)", kind: .date(RaftFormat.day(date, calendar: calendar))))
        }

        func continues(_ sender: String, _ date: Date) -> Bool {
            guard let previous else { return false }
            return previous.sender == sender && date.timeIntervalSince(previous.date) < 300 && date >= previous.date
        }

        for message in messages {
            let date = message.createdDate ?? previous?.date ?? Date()
            dateLine(for: date)
            if let handoff = handoffs[message.id] {
                result.append(ChatEntry(id: "m:\(message.id)", kind: .taskHandoff(message, handoff)))
                previous = nil
                continue
            }
            if message.senderType == "system" || message.messageType == "system" {
                result.append(ChatEntry(id: "m:\(message.id)", kind: .system(message)))
                previous = nil
                continue
            }
            let sender = "\(message.senderType):\(message.senderId)"
            let continuation = continues(sender, date) && !message.isDeleted
            let id = message.randomId.flatMap { localSends.contains($0) ? "p:\($0)" : nil } ?? "m:\(message.id)"
            result.append(ChatEntry(id: id, kind: .message(message, continuation: continuation)))
            previous = (sender, date)
        }
        let me = "user:\(currentUserId)"
        // A pending row whose server copy is already in (both for a moment): one row, the copy.
        let confirmed = Set(messages.compactMap(\.randomId))
        for item in pending where !confirmed.contains(item.randomId) {
            dateLine(for: item.createdAt)
            let continuation = continues(me, item.createdAt)
            result.append(ChatEntry(id: "p:\(item.randomId)", kind: .pending(item, continuation: continuation)))
            previous = (me, item.createdAt)
        }
        return result
    }

    private static let calendarLock = NSLock()
    nonisolated(unsafe) private static var gregorianByZone: [String: Calendar] = [:]

    /// A date line's id part: the day as `yyyy-MM-dd` (Gregorian, in `timeZone`), the text
    /// `ISO8601DateFormatter.string(from:timeZone:formatOptions: [.withFullDate])` gave. Without a
    /// formatter: that class method built a new ICU formatter on every call (one per day line,
    /// on every timeline rebuild).
    static func dayKey(_ date: Date, timeZone: TimeZone) -> String {
        let gregorian: Calendar = calendarLock.withLock {
            if let cached = gregorianByZone[timeZone.identifier] { return cached }
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = timeZone
            gregorianByZone[timeZone.identifier] = cal
            return cal
        }
        let parts = gregorian.dateComponents([.year, .month, .day], from: date)
        let year = parts.year ?? 0, month = parts.month ?? 0, day = parts.day ?? 0
        func pad(_ value: Int, _ width: Int) -> String {
            let text = String(value)
            return String(repeating: "0", count: max(0, width - text.count)) + text
        }
        return "\(pad(year, 4))-\(pad(month, 2))-\(pad(day, 2))"
    }
}

/// The last timeline built and its input: rebuilt only when the messages, the pending sends,
/// the user or the day change (a page's body is evaluated far more often than that).
@MainActor final class TimelineMemo {
    private var input: (messages: [Message], pending: [PendingSend], user: String, localSends: Set<String>, day: Date)?
    private var value: [ChatEntry] = []
    private(set) var builds = 0

    func entries(messages: [Message], pending: [PendingSend], currentUserId: String, localSends: Set<String> = []) -> [ChatEntry] {
        let day = Calendar.current.startOfDay(for: Date())
        if let input, input.day == day, input.user == currentUserId, input.messages == messages, input.pending == pending, input.localSends == localSends {
            return value
        }
        value = ChatTimeline.entries(messages: messages, pending: pending, currentUserId: currentUserId, localSends: localSends)
        input = (messages, pending, currentUserId, localSends, day)
        builds += 1
        return value
    }
}

// MARK: Row content

/// What a message row shows, from a server message or a pending send.
struct MessageRowModel: Identifiable, Equatable {
    enum State: Equatable {
        case sent
        case pending
        case failed(String)
        case deleted
    }

    var id: String
    var persona: Persona
    var isMine: Bool
    var date: Date?
    var text: String
    var mentions: [MessageMention]
    var attachments: [MessageAttachment] = []
    var pendingAttachmentNames: [String] = []
    var reactions: [MessageReaction] = []
    var thread: ThreadInfo?
    var state: State = .sent
    var message: Message?
    var pending: PendingSend?

    var isFailed: Bool {
        if case .failed = state { return true }
        return false
    }

    /// The body line: not there for an empty text, nor for the "[N attachments]" body that
    /// files sent alone carry (the files follow the name row).
    var showsBody: Bool {
        !text.isEmpty && !ConversationStore.isAttachmentsOnlyBody(text, attachmentCount: attachments.count)
    }

    /// The text Copy text puts on the pasteboard.
    var plainText: String { PlainText.from(QuoteReply.replyText(text)) }

    /// The server's quote targets (§24.1), or the optimistic ones of this device's send.
    var resolvedQuotes: [String: ResolvedQuote]? { message?.resolvedQuotes ?? pending?.resolvedQuotes }
}

/// What rows need from the conversation around them. Equal when the values are and the stores
/// are the same objects (rows read what they need from those through observation).
struct ChatContext: Equatable {
    var currentUserId: String
    var channelNames: Set<String>
    var directory: DirectoryStore
    var attachments: AttachmentStore
    /// The channel a bare `#12` belongs to (the conversation, or a task conversation's channel).
    var taskScopeChannelId: String? = nil
    /// Statuses for task chips and hand-off cards; nil: `#12` stays a plain ref chip.
    var taskStore: TaskStore? = nil
    /// Lowercased channel name → id, for `#channel:#12`.
    var channelIdsByName: [String: String] = [:]

    var taskRefs: TaskRefLookup? {
        taskStore.map { TaskRefLookup(scopeChannelId: taskScopeChannelId, channelIdsByName: channelIdsByName, store: $0) }
    }

    nonisolated static func == (lhs: ChatContext, rhs: ChatContext) -> Bool {
        lhs.directory === rhs.directory && lhs.attachments === rhs.attachments && lhs.taskStore === rhs.taskStore
            && lhs.currentUserId == rhs.currentUserId && lhs.taskScopeChannelId == rhs.taskScopeChannelId
            && lhs.channelNames == rhs.channelNames && lhs.channelIdsByName == rhs.channelIdsByName
    }
}

/// The taps a row hands back to its screen.
struct MessageRowActions {
    var toggleReaction: (String) -> Void = { _ in }
    var addReaction: () -> Void = {}
    var openThread: () -> Void = {}
    var retry: () -> Void = {}
    /// Deletes a message that was not sent (with Undo).
    var delete: () -> Void = {}
    var openAttachment: (MessageAttachment) -> Void = { _ in }
    var longPress: (CGRect) -> Void = { _ in }
    var copyText: () -> Void = {}
    var copyLink: () -> Void = {}
    var replyInThread: () -> Void = {}
    /// Save / Remove from Saved (12b); nil where it is not offered.
    var toggleSaved: (() -> Void)?
}

/// Not observed: the row's last known frame, read when it is long-pressed.
final class FrameBox {
    var frame: CGRect = .zero
}

// MARK: Message row (§2.6)

/// Equal rows skip their body when the chat page is evaluated again (a typing agent, a store
/// change elsewhere): the actions are closures and never compare equal, so they are left out.
/// They capture only the row (compared) and the page's stores, read when they run.
///
/// Compared without `MainActor.assumeIsolated` so SwiftUI async rendering (iOS 27+) never traps
/// with `EXC_BREAKPOINT` when diffing rows off the main thread.
extension MessageRowView: Equatable {
    nonisolated static func == (lhs: MessageRowView, rhs: MessageRowView) -> Bool {
        lhs.row == rhs.row && lhs.context == rhs.context && lhs.continuation == rhs.continuation
            && lhs.showsAddReaction == rhs.showsAddReaction && lhs.highlighted == rhs.highlighted
            && lhs.interactive == rhs.interactive && lhs.horizontalPadding == rhs.horizontalPadding
    }
}

struct MessageRowView: View {
    nonisolated let row: MessageRowModel
    nonisolated let context: ChatContext
    nonisolated var continuation = false
    /// The lifted copy in the actions overlay drops the add-reaction chip.
    nonisolated var showsAddReaction = true
    nonisolated var highlighted = false
    nonisolated var interactive = true
    nonisolated var horizontalPadding: CGFloat = 16
    var actions = MessageRowActions()

    @State private var frameBox = FrameBox()
    /// The avatar's Dynamic Type scale: a continued message's empty avatar column is exactly as
    /// wide as the first message's avatar, so their text lines up at every size.
    @ScaledMetric(relativeTo: .body) private var avatarScale: CGFloat = 1
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(SavedStore.self) private var savedStore: SavedStore?
    /// The conversation's long-press state: the row hides while the overlay's card stands in for
    /// it (12b-A6). Only `liftedId` is read in the body.
    @Environment(MessageInteractions.self) private var interactions: MessageInteractions?
    /// The ListViewKit stream (LVK spike): the body is Litext, and long presses are the list
    /// row's (`LVKHostRow`), not this view's: on the text a long press selects.
    @Environment(\.litextMessageBody) private var litextBody
    /// The list row hosting this one (LVK spike): its long press and the text menu lift this row.
    @Environment(\.lvkRowLift) private var rowLift
    /// The list row's reach past this row sideways (`LVKChatContainer.sideInsets`).
    @Environment(\.lvkRowSideOutset) private var rowSideOutset
    @Environment(AppModel.self) private var model: AppModel?
    @Environment(Workspace.self) private var workspace: Workspace?
    @Environment(\.questionCardChannelId) private var questionCardChannelId
    @Environment(\.openURL) private var parentOpenURL
    /// The agent's avatar or name is held down: both dim together (§16.15).
    @State private var agentPressed = false
    /// §23: Settings › Appearance › Collapse long messages.
    @AppStorage(MessageCollapse.storageKey) private var collapsesLong = false

    /// Host conversation ID for Artifact cards and links; nil in task conversations.
    private var artifactHostConversationId: String? {
        if questionCardChannelId != nil { return nil }
        if row.message?.conversationContext?.channelType == "task"
            || row.message?.conversationContext?.taskId != nil {
            return nil
        }
        return row.message?.conversationContext?.parentChannelId
            ?? row.message?.channelId
            ?? context.taskScopeChannelId
    }

    /// The agent page this row's avatar and name open (§16.15): agents only, not when the agent
    /// is deleted or gone, not on the lifted copy.
    private var agentTarget: String? {
        guard interactive, row.persona.kind == .agent, !row.persona.id.isEmpty, model != nil, let workspace else { return nil }
        let store = workspace.agents
        if store.missing.contains(row.persona.id) || store.agent(row.persona.id)?.isDeleted == true { return nil }
        return row.persona.id
    }

    private func openAgent(_ id: String) {
        model?.push(.agent(id))
    }

    /// The profile a person's avatar and name open (§19.2): people only, not on the lifted copy.
    private var personTarget: String? {
        guard interactive, row.persona.kind == .human, !row.persona.id.isEmpty, model != nil, workspace != nil,
              row.isMine || row.message?.senderType == "user" else { return nil }
        return row.persona.id
    }

    private func openPerson(_ id: String) {
        model?.push(.memberProfile(id, name: row.persona.name))
    }

    /// 12c: a sent message this person saved.
    private var isSaved: Bool { row.state == .sent && savedStore?.isSaved(row.id) == true }

    var body: some View {
        #if RAFT_PERF
        let _ = PerfMonitor.count("row")
        #endif
        let _ = rowLift.map { $0.lift = interactive ? { lift() } : nil }
        let inListRow = rowLift != nil
        HStack(alignment: .top, spacing: 10) {
            if continuation {
                // The mark of a continued message sits in the avatar column (12c).
                let column = AvatarSize.md.scaledSide(avatarScale)
                ZStack(alignment: .topTrailing) {
                    Color.clear.frame(width: column, height: 1)
                    if isSaved { SavedMark().padding(.top, 1).transition(SavedMark.transition) }
                    // No header (no time slot): the sending mark stands here. On every own row,
                    // so it fades out (not cut) when the server's copy replaces the pending one.
                    if row.isMine {
                        PendingMark(active: row.state == .pending, since: row.pending?.createdAt ?? row.date)
                            .padding(.top, 4)
                    }
                }
                .frame(width: column, alignment: .topTrailing)
                .animation(.spring(duration: 0.25, bounce: 0.3), value: isSaved)
            } else {
                avatar
                    .padding(.top, 2)
            }
            VStack(alignment: .leading, spacing: 0) {
                if !continuation { header }
                // Not confirmed yet: the text and files at 0.55, back to 1 with S once sent; the
                // row's height never changes for it (send-flow b6 #1).
                bodyText
                    .environment(\.mermaidMessageInfo, MermaidMessageInfo(author: row.persona.name, date: row.date))
                    .environment(\.messageQuotes, MessageQuotes(messageId: row.message?.id, resolved: row.resolvedQuotes))
                    .environment(\.openURL, OpenURLAction { url in
                        if let model, MainActor.assumeIsolated({
                            model.handleArtifactURL(url, hostConversationId: artifactHostConversationId)
                        }) {
                            return .handled
                        }
                        parentOpenURL(url)
                        return .handled
                    })
                    .sendDimmed(row.state != .sent && row.state != .deleted)
                    // §23.5: the control row ends in 6 of its own room; what follows comes 6 nearer.
                    .padding(.bottom, controlShown && followsBody ? -6 : 0)
                if row.state != .deleted,
                   row.showsBody,
                   row.message?.drawsCard != true {
                    MessageArtifactCardsStack(
                        messageText: row.text,
                        hostConversationId: artifactHostConversationId
                    )
                    .sendDimmed(row.state != .sent)
                }
                // §19.4: the tasks made from this message.
                if row.state == .sent, let taskStore = context.taskStore {
                    MessageTaskChips(messageId: row.id, store: taskStore, interactive: interactive)
                }
                if !row.attachments.isEmpty {
                    attachmentList.padding(.top, 8)
                        .sendDimmed(row.state != .sent && row.state != .deleted)
                } else if !row.pendingAttachmentNames.isEmpty {
                    pendingAttachments.padding(.top, 6)
                        .sendDimmed(row.state != .sent && row.state != .deleted)
                }
                if !row.reactions.isEmpty {
                    reactionRow.padding(.top, 6)
                }
                if let thread = row.thread, thread.replyCount > 0 {
                    ThreadPreviewBox(
                        thread: thread,
                        context: context,
                        needsAnswer: workspace?.toAnswer.index.waiting(inThreadOf: row.id, threadChannelId: thread.threadChannelId) ?? false,
                        open: actions.openThread
                    )
                        .padding(.top, 8)
                }
                // Only a failure adds a line, opened with S.
                if row.isFailed {
                    FailedLine(retry: actions.retry, delete: actions.delete)
                        .padding(.top, 6)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.raftSend, value: row.isFailed)
        }
        .padding(.horizontal, horizontalPadding)
        .background {
            // The located message (29c): full width, 8pt past the row above and below; on at
            // once, faded out over 0.8s (gone at once with Reduce Motion). Ease-in: an ease-out
            // fade is all but gone after 0.4s, so the flash read as ~1.6s instead of 2.0s.
            Rectangle()
                .fill(Color.raftYellow.opacity(0.22))
                .padding(.vertical, -8)
                // In the list, on under the side safe areas it runs under (the Duo's rail).
                .padding(.leading, -rowSideOutset.leading)
                .padding(.trailing, -rowSideOutset.trailing)
                .opacity(highlighted ? 1 : 0)
                .animation(highlighted || reduceMotion ? nil : .easeIn(duration: 0.8), value: highlighted)
        }
        .contentShape(Rectangle())
        .opacity(interactive && interactions?.liftedId == row.id ? 0 : 1)
        .onGeometryChange(for: CGRect.self) { proxy in
            // In a list row (LVK spike) the row's own space: the list scrolls it in UIKit, which
            // SwiftUI's global frame does not follow; put in the window when it is read.
            inListRow ? proxy.frame(in: .named(LVKRowLift.space)) : proxy.frame(in: .global)
        } action: { frame in
            frameBox.frame = frame
            if interactive, let interactions, interactions.liftedId == row.id { interactions.liftedFrame = rowLift?.windowFrame(frame) ?? frame }
        }
        .modifier(RowLongPress(enabled: !litextBody) {
            guard interactive else { return }
            lift()
        })
        #if DEBUG
        .task {
            // Preview gallery 12b: Ruby's message in the long-press menu.
            guard (PreviewGallery.screen == "12b" && row.id == "m3") || (PreviewGallery.screen == "43b" && row.id == "k3"), interactive else { return }
            try? await Task.sleep(for: .milliseconds(700))
            lift()
        }
        #endif
        .accessibilityElement(children: .contain)
        // §23.10: Show more / Show less first among the actions.
        .accessibilityActions {
            if isFolded {
                Button(L10n.t("ios_message_show_more", "Show more")) { collapse?.toggle() }
            } else if isOpenedLong {
                Button(L10n.t("ios_message_show_less", "Show less")) { collapse?.toggle() }
            }
        }
        .accessibilityActions {
            if row.isFailed {
                Button(L10n.t("common_retry", "Retry"), action: actions.retry)
                Button(L10n.t("common_delete", "Delete"), action: actions.delete)
            }
        }
        .accessibilityAction(named: Text(L10n.t("thread_action_reply_in_thread", "Reply in thread"))) { actions.replyInThread() }
        .accessibilityActions {
            if let toggle = actions.toggleSaved {
                Button(SavedStore.actionTitle(saved: isSaved), action: toggle)
            }
        }
        .accessibilityAction(named: Text(L10n.t("thread_action_add_reaction", "Add reaction"))) { actions.addReaction() }
        .accessibilityAction(named: Text(L10n.t("file_preview_action_copy_text", "Copy text"))) { actions.copyText() }
        .accessibilityAction(named: Text(L10n.t("thread_action_copy_link", "Copy link"))) { actions.copyLink() }
    }

    /// Hands the row's frame to the screen, which lifts it into the actions overlay.
    private func lift() {
        interactions?.pressed = (row.id, continuation)
        actions.longPress(rowLift?.windowFrame(frameBox.frame) ?? frameBox.frame)
    }

    // MARK: Header

    /// Name · runtime · time on one line; from accessibility1 the name gets its own line(s) and
    /// runtime and time go under it (§0: the message header may wrap).
    @ViewBuilder private var header: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 0) {
                    authorName.lineLimit(3)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        runtimeLabel
                        timeLabel
                        savedMark
                    }
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    authorName.lineLimit(1).layoutPriority(1)
                    runtimeLabel
                    timeLabel
                    savedMark
                }
            }
        }
        .animation(.spring(duration: 0.25, bounce: 0.3), value: isSaved)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: a11yHeader))
    }

    @ViewBuilder private var avatar: some View {
        let image = AvatarView(persona: row.persona, size: .md, showsPresence: true, ringColor: .raftCanvas)
        if let target = agentTarget {
            Button { openAgent(target) } label: {
                image
                    .opacity(agentPressed ? 0.6 : 1)
                    // 44×44 to touch.
                    .contentShape(Rectangle().inset(by: -2))
            }
            .buttonStyle(PressReportingStyle(pressed: $agentPressed))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: row.persona.name))
            .accessibilityHint(Text(verbatim: L10n.t("ios_agent_open_details_hint", "Opens agent details")))
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("message-agent-\(target)")
        } else if let target = personTarget {
            Button { openPerson(target) } label: {
                image
                    .opacity(agentPressed ? 0.6 : 1)
                    .contentShape(Rectangle().inset(by: -2))
            }
            .buttonStyle(PressReportingStyle(pressed: $agentPressed))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: row.persona.name))
            .accessibilityHint(Text(verbatim: L10n.t("ios_mprof_open_hint", "Opens profile")))
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("message-person-\(target)")
        } else {
            image
        }
    }

    @ViewBuilder private var authorName: some View {
        let text = Text(verbatim: row.persona.name)
            .raftFont(.author)
            .foregroundStyle(Color.raftTextPrimary)
        if let target = agentTarget {
            Button { openAgent(target) } label: { text.opacity(agentPressed ? 0.6 : 1) }
                .buttonStyle(PressReportingStyle(pressed: $agentPressed))
        } else if let target = personTarget {
            Button { openPerson(target) } label: { text.opacity(agentPressed ? 0.6 : 1) }
                .buttonStyle(PressReportingStyle(pressed: $agentPressed))
        } else {
            text
        }
    }

    @ViewBuilder private var runtimeLabel: some View {
        if row.persona.kind == .agent, let runtime = row.persona.runtime {
            Text(verbatim: runtime)
                .raftFont(.caption)
                .foregroundStyle(Color.raftTextTertiary)
                .lineLimit(1)
        }
    }

    /// The time; while sending, a clock in its place (a spinner after 2s), the time's width kept.
    @ViewBuilder private var timeLabel: some View {
        if let date = row.date {
            let sending = row.state == .pending
            Text(verbatim: RaftFormat.clock(date))
                .raftFont(.monoCaption)
                .foregroundStyle(Color.raftTextTertiary)
                .lineLimit(1)
                .fixedSize()
                .animation(.raftSend) { $0.opacity(sending ? 0 : 1) }
                .overlay(alignment: .leading) {
                    if row.isMine {
                        PendingMark(active: sending, since: row.pending?.createdAt ?? date)
                    }
                }
        }
    }

    @ViewBuilder private var savedMark: some View {
        if isSaved {
            SavedMark()
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                .transition(SavedMark.transition)
        }
    }

    private var a11yHeader: String {
        var parts = [row.persona.name + (row.isMine ? " " + L10n.t("member_label_you_suffix", "(you)") : "")]
        if row.persona.kind == .agent {
            parts.append(L10n.t("member_label_agent", "Agent"))
            if let runtime = row.persona.runtime { parts.append(runtime) }
        }
        if let date = row.date { parts.append(RaftFormat.clock(date)) }
        if isSaved { parts.append(L10n.t("thread_label_saved", "Saved").lowercased()) }
        return parts.joined(separator: ", ")
    }

    // MARK: Collapse (§23)

    /// The key the opened set keeps (the server's message id; the workspace is the server's).
    private var collapseKey: String { row.message?.id ?? row.id }

    /// The body's fold: in the conversation streams (Litext bodies), a sent message with a body,
    /// not this device's own send this run (§23.8), the setting on.
    private var collapse: MessageCollapseContext? {
        guard collapsesLong, litextBody, let store = workspace?.collapse,
              row.state == .sent, row.showsBody, !row.id.hasPrefix("p:"),
              row.message?.drawsCard != true else { return nil }
        let key = collapseKey
        let folded = !store.isExpanded(key)
        let lift = rowLift
        let interactive = interactive
        return MessageCollapseContext(id: key, folded: folded, offersLess: true, toggle: {
            // The lifted copy (§23.8) shows the control but does not act on it.
            guard interactive else { return }
            let change = { folded ? store.expand(key) : store.collapse(key) }
            if let resize = lift?.resize { resize(folded, change) } else { change() }
        }, store: store)
    }

    /// Folded now (its body taller than the trigger, not opened): VoiceOver says so.
    private var isFolded: Bool {
        guard let collapse else { return false }
        return collapse.folded && collapse.store.isFoldable(collapse.id)
    }

    private var isOpenedLong: Bool {
        guard let collapse else { return false }
        return !collapse.folded && collapse.store.isFoldable(collapse.id)
    }

    /// The Litext body's hint: the fold's (Camo 6437), else the Artifact chips'.
    private func litextHint(chips: ArtifactLinkChips) -> Text {
        if isFolded { return Text(L10n.t("ios_message_expand_hint", "Expands the message")) }
        if isOpenedLong { return Text(L10n.t("ios_message_collapse_hint", "Collapses the message")) }
        return chips.isEmpty ? Text(verbatim: "") : Text(L10n.t("ios_artifact_card_open_hint_a11y", "Opens this Artifact"))
    }

    /// Show more or Show less stands under the body.
    private var controlShown: Bool { isFolded || isOpenedLong }

    /// Something is drawn under the body (§23.5's spacing applies to it).
    private var followsBody: Bool {
        !row.attachments.isEmpty || !row.pendingAttachmentNames.isEmpty || !row.reactions.isEmpty
            || (row.thread?.replyCount ?? 0) > 0 || row.isFailed
            || (context.taskStore?.tasks(fromMessage: row.id).isEmpty == false)
    }

    // MARK: Body

    @ViewBuilder private var bodyText: some View {
        switch row.state {
        case .deleted:
            Text(L10n.t("ios_message_deleted", "This message was deleted."))
                .messageFont()
                .foregroundStyle(Color.raftTextTertiary)
        default:
            // A question card stands in for the carrier message's text (qcard-spec D1); a state
            // the card does not know keeps the text (§10).
            if let message = row.message, let card = message.questionCard, QuestionCardView.draws(card) {
                QuestionCardView(message: message, card: card, context: context)
                    .padding(.top, 4)
                    .padding(.bottom, 2)
            } else if let message = row.message, let card = message.actionCard, card.drawsAsCard {
                // An agent's action card (acard design D1): the card stands in for the text too.
                ActionCardView(message: message, card: card, context: context)
                    .padding(.top, 4)
                    .padding(.bottom, 2)
            } else if row.showsBody, litextBody {
                let chips = artifactChips
                let byBlock = MessageMarkup.hasBlocks(row.text)
                QuotedMessageBody(
                    content: row.text,
                    mentions: row.mentions,
                    currentUserId: context.currentUserId,
                    channelNames: context.channelNames,
                    taskRefs: context.taskRefs,
                    artifactChips: chips
                )
                .environment(\.messageCollapse, collapse)
                .environment(\.readsByBlock, byBlock)
                // Headings, tables, code: read one by one, what else there is to say (files, not
                // sent) on their container. Folded, the whole text is one element.
                .modifier(BlockReading(active: byBlock && !isFolded, folded: byBlock && isFolded))
                .accessibilityLabel(Text(verbatim: byBlock && !isFolded ? a11yNotes : a11yBody(chips: chips)))
                .modifier(ArtifactChipAccessibility(chips: chips, hint: false, open: openArtifactLink))
                // §23.10: the full text is read; folded, "Collapsed" and a double-tap opens it.
                .accessibilityValue(isFolded ? Text(L10n.t("ios_message_collapsed_a11y", "Collapsed")) : Text(verbatim: ""))
                .accessibilityHint(litextHint(chips: chips))
                .accessibilityAction(.default) {
                    if isFolded { collapse?.toggle() }
                }
            } else if row.showsBody {
                let chips = artifactChips
                MessageText(
                    content: row.text,
                    mentions: row.mentions,
                    currentUserId: context.currentUserId,
                    channelNames: context.channelNames,
                    color: .raftTextPrimary,
                    taskRefs: context.taskRefs,
                    artifactChips: chips
                )
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(Text(verbatim: a11yBody(chips: chips)))
                .modifier(ArtifactChipAccessibility(chips: chips, hint: false, open: openArtifactLink))
                .accessibilityHint(chips.isEmpty ? Text(verbatim: "") : Text(L10n.t("ios_artifact_card_open_hint_a11y", "Opens this Artifact")))
            }
        }
    }

    /// §18.1: the message's bare Artifact links whose summary is in, drawn as chips; none for an
    /// external author's message.
    private var artifactChips: ArtifactLinkChips {
        guard row.state != .deleted, row.message?.externalAuthor == nil else { return [:] }
        return ArtifactLinkChipResolver.chips(for: row.text, workspace: workspace)
    }

    private func openArtifactLink(_ url: String) {
        guard let url = URL(string: url) else { return }
        _ = model?.handleArtifactURL(url, hostConversationId: artifactHostConversationId)
    }

    private func a11yBody(chips: ArtifactLinkChips) -> String {
        // §24.7: the quotes ("Quote from wenyi: …"), then the reply's own words.
        let hasQuote = row.text.contains(">") && QuoteReply.hasRef(row.text)
        var parts = hasQuote ? QuoteDisplay.spokenQuotes(row.text, resolved: row.resolvedQuotes) : []
        let reply = hasQuote ? QuoteReply.replyText(row.text) : row.text
        let spoken = chips.isEmpty ? reply : ArtifactLinkChipResolver.spoken(reply, chips: chips)
        parts.append(PlainText.from(spoken).trimmingCharacters(in: .whitespacesAndNewlines))
        return Self.sentences(parts + a11yNoteParts)
    }

    /// What the body's label says besides its text.
    private var a11yNotes: String { Self.sentences(a11yNoteParts) }

    private var a11yNoteParts: [String] {
        var parts: [String] = []
        if row.attachments.count == 1 {
            parts.append(L10n.t("ios_attachment_one_a11y", "1 attachment"))
        } else if row.attachments.count > 1 {
            parts.append(L10n.f("ios_attachments_count_a11y", "%1$d attachments", row.attachments.count))
        }
        // A continued message has no header to say it is saved.
        if continuation, isSaved { parts.append(L10n.t("thread_label_saved", "Saved")) }
        if row.isFailed { parts.append(L10n.t("ios_not_sent", "Not sent")) }
        if row.state == .pending { parts.append(L10n.t("ios_message_sending", "Sending…")) }
        return parts
    }

    /// One period between parts, not two when the text already ends a sentence.
    private static func sentences(_ parts: [String]) -> String {
        parts.filter { !$0.isEmpty }.reduce("") { result, part in
            guard !result.isEmpty else { return part }
            return result + (".!?…".contains(result.last!) ? " " : ". ") + part
        }
    }

    // MARK: Attachments (§3-13)

    private var attachmentList: some View {
        let images = row.attachments.filter(\.isImage)
        return VStack(alignment: .leading, spacing: 8) {
            if !images.isEmpty {
                MessageImageGroup(
                    images: images,
                    sender: row.persona,
                    date: row.date,
                    store: context.attachments,
                    fallbackOpen: actions.openAttachment,
                    // Not sent yet: the files are local, there is nothing to open.
                    interactive: interactive && row.state == .sent
                )
            }
            ForEach(row.attachments.filter { !$0.isImage }) { attachment in
                FileCardView(attachment: attachment) {
                    actions.openAttachment(attachment)
                }
            }
        }
    }

    private var pendingAttachments: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(row.pendingAttachmentNames, id: \.self) { name in
                Label {
                    Text(verbatim: name).lineLimit(1).truncationMode(.middle)
                } icon: {
                    Image(systemName: "paperclip")
                }
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextSecondary)
            }
        }
    }

    // MARK: Reactions (§2.7)

    private var reactionRow: some View {
        FlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach(row.reactions, id: \.emoji) { reaction in
                ReactionChip(reaction: reaction, mine: reaction.reactorIds.contains(context.currentUserId)) {
                    actions.toggleReaction(reaction.emoji)
                }
            }
            if showsAddReaction && row.state == .sent {
                AddReactionChip(action: actions.addReaction)
            }
        }
    }
}

/// The row's long press (the actions menu); off in the ListViewKit stream, where the list row
/// owns it (`LVKHostRow`).
/// No look of its own: reports the press, so the avatar and the name dim together (§16.15).
struct PressReportingStyle: ButtonStyle {
    @Binding var pressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, value in pressed = value }
    }
}

private struct RowLongPress: ViewModifier {
    let enabled: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.onLongPressGesture(minimumDuration: 0.35, maximumDistance: 12, perform: action)
        } else {
            content
        }
    }
}

// MARK: Reaction chips

struct ReactionChip: View {
    let reaction: MessageReaction
    let mine: Bool
    let action: () -> Void
    @State private var bounce = 0

    var body: some View {
        Button {
            bounce += 1
            action()
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: reaction.emoji).font(.system(size: 14))
                Text(verbatim: String(reaction.count))
                    .font(.custom(mine ? RaftFont.monoBold : RaftFont.mono, size: 12, relativeTo: .caption))
                    .foregroundStyle(mine ? Color.raftMineCount : Color.raftTextSecondary)
                    .contentTransition(.numericText(value: Double(reaction.count)))
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(mine ? Color.raftMineReactionFill : Color.raftReactionFill, in: .rect(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(mine ? Color.raftYellow : Color.raftReactionRing, lineWidth: 0.5))
            .contentShape(Rectangle().inset(by: -9))
        }
        .buttonStyle(ChipPressStyle())
        .sensoryFeedback(.selection, trigger: bounce)
        .contextMenu {
            ForEach(reaction.reactorNames, id: \.self) { name in
                Text(verbatim: name)
            }
        }
        .accessibilityLabel(Text(verbatim: "\(reaction.emoji) \(reaction.count)"))
        .accessibilityValue(mine ? Text(L10n.t("ios_reaction_including_you", "including you")) : Text(verbatim: ""))
        .accessibilityAddTraits(mine ? .isSelected : [])
    }
}

struct AddReactionChip: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 13))
                .foregroundStyle(Color.raftTextSecondary)
                .padding(.horizontal, 6)
                .frame(minWidth: 26, minHeight: 26)
                .background(Color.raftReactionFill, in: .rect(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.raftReactionRing, lineWidth: 0.5))
                .contentShape(Rectangle().inset(by: -9))
        }
        .buttonStyle(ChipPressStyle())
        .accessibilityLabel(Text(L10n.t("thread_message_a11y_add_reaction", "Add reaction")))
    }
}

struct ChipPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: Thread preview (§2.7)

struct ThreadPreviewBox: View {
    let thread: ThreadInfo
    let context: ChatContext
    /// A question in the thread waits on this person.
    var needsAnswer = false
    let open: () -> Void
    /// 12b-B: the leading of footnote text in the stream (one line here today).
    @ScaledMetric(relativeTo: .footnote) private var smallLeading: CGFloat = 3

    private var countText: String {
        thread.replyCount == 1
            ? L10n.t("thread_inline_reply_count_one", "1 reply")
            : L10n.f("thread_inline_reply_count_many", "%1$d replies", thread.replyCount)
    }

    private var replies: [ThreadReplyPreview] { Array(thread.latestReplies.suffix(2)) }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 0) {
                countLine
                    .padding(.bottom, replies.isEmpty ? 2 : 4)
                ForEach(replies) { reply in
                    HStack(spacing: 6) {
                        AvatarView(persona: context.directory.persona(type: reply.senderType, id: reply.senderId, name: reply.senderName, avatarURL: reply.senderAvatarUrl), size: .xs)
                        Text(verbatim: context.directory.persona(type: reply.senderType, id: reply.senderId, name: reply.senderName).name)
                            .font(.custom(RaftFont.bold, size: 13, relativeTo: .footnote))
                            .foregroundStyle(Color.raftTextPrimary)
                            .lineLimit(1)
                            .layoutPriority(1)
                        Text(verbatim: PlainText.preview(reply.preview))
                            .raftFont(.footnote)
                            .lineSpacing(smallLeading)
                            .foregroundStyle(Color.raftTextSecondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if let date = RaftDate.parse(reply.createdAt) {
                            Text(verbatim: RaftFormat.clock(date))
                                .raftFont(.monoCaption)
                                .foregroundStyle(Color.raftTextTertiary)
                                .fixedSize()
                        }
                    }
                    .frame(minHeight: 24)
                }
            }
            .padding(EdgeInsets(top: 8, leading: 10, bottom: 6, trailing: 10))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(InsetCardStyle(radius: 14))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: a11yLabel))
        .accessibilityHint(Text(L10n.t("thread_message_a11y_open_thread", "Open thread")))
        .accessibilityAddTraits(.isButton)
    }

    /// The count, and the tag beside it; under it where it does not fit.
    @ViewBuilder private var countLine: some View {
        let count = Text(verbatim: countText)
            .raftFont(.footnoteStrong)
            .foregroundStyle(Color.raftTextSecondary)
        if needsAnswer {
            ViewThatFits(in: .horizontal) {
                // As high as the count alone: the row does not move when the tag comes or goes.
                HStack(spacing: 8) {
                    count.fixedSize()
                    NeedsAnswerTag().padding(.vertical, -2)
                }
                VStack(alignment: .leading, spacing: 2) {
                    count
                    NeedsAnswerTag()
                }
            }
        } else {
            count
        }
    }

    private var a11yLabel: String {
        needsAnswer ? "\(spokenReplies), \(NeedsAnswerTag.text)" : spokenReplies
    }

    private var spokenReplies: String {
        guard let last = replies.last else { return countText }
        let name = context.directory.persona(type: last.senderType, id: last.senderId, name: last.senderName).name
        return L10n.f("ios_thread_preview_a11y", "%1$@, latest from %2$@: %3$@", countText, name, PlainText.preview(last.preview))
    }
}

/// The solid inset card (thread preview, file card): pressed fill darkens 4%. No ring (§1.5).
struct InsetCardStyle: ButtonStyle {
    let radius: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        configuration.label
            .background(Color.raftInsetCard, in: shape)
            .overlay {
                if configuration.isPressed { shape.fill(Color.raftInk.opacity(0.04)) }
            }
            .contentShape(shape)
    }
}

// MARK: Attachments (§3-13)

struct FileCardView: View {
    let attachment: MessageAttachment
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                FileTypeTile(filename: attachment.filename, mimeType: attachment.mimeType)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: attachment.filename)
                        .raftFont(.chipLabel)
                        .foregroundStyle(Color.raftTextPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(verbatim: "\(RaftFormat.bytes(attachment.sizeBytes)) · \(FileTypeTile.label(filename: attachment.filename, mimeType: attachment.mimeType))")
                        .raftFont(.monoCaption)
                        .foregroundStyle(Color.raftTextTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "arrow.down.to.line")
                    .font(.system(size: 20))
                    .foregroundStyle(Color.raftTextSecondary)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .frame(maxWidth: 300, alignment: .leading)
        }
        .buttonStyle(InsetCardStyle(radius: 14))
        .frame(maxWidth: 300, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(attachment.filename), \(RaftFormat.bytes(attachment.sizeBytes))"))
        .accessibilityAddTraits(.isButton)
    }
}

struct FileTypeTile: View {
    let filename: String
    let mimeType: String
    var small = false

    static func label(filename: String, mimeType: String) -> String {
        let ext = (filename as NSString).pathExtension.uppercased()
        if !ext.isEmpty { return String(ext.prefix(4)) }
        return String((mimeType.split(separator: "/").last ?? "FILE").prefix(4)).uppercased()
    }

    private var color: Color {
        let label = Self.label(filename: filename, mimeType: mimeType)
        if label == "PDF" { return .raftOrange }
        if ["FIG", "SKET", "PSD", "AI", "SVG", "XD"].contains(label) { return .raftLavender }
        return .raftStone
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        shape.fill(color)
            .overlay(shape.strokeBorder(Color.raftInk, lineWidth: RaftLine.ink))
            .overlay(alignment: .bottom) {
                Text(verbatim: Self.label(filename: filename, mimeType: mimeType))
                    .font(.custom(RaftFont.monoBold, size: small ? 8 : 10))
                    .foregroundStyle(Color.raftInk)
                    .padding(.bottom, small ? 3 : 4)
            }
            .frame(width: small ? 27 : 35, height: small ? 34 : 44)
            .dieCut()
            .accessibilityHidden(true)
    }
}

// MARK: Failed send (§3-15)

/// Under a message that was not sent: "Not sent", Retry and Delete. The buttons go to a second
/// line when the text size leaves them no room.
struct FailedLine: View {
    let retry: () -> Void
    let delete: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                status
                buttons.padding(.leading, 12)
            }
            VStack(alignment: .leading, spacing: 0) {
                status
                buttons.padding(.leading, -8)
            }
        }
        // The line is 18pt high; the buttons' 44pt reach over the space above it, and into the
        // row's own padding below (outside the row nothing is tapped).
        .padding(.top, -13)
        .padding(.bottom, -6)
    }

    private var status: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle").font(.system(size: 14))
            Text(L10n.t("ios_not_sent", "Not sent"))
                .font(.custom(RaftFont.semibold, size: 13, relativeTo: .footnote))
                .lineLimit(1)
        }
        .foregroundStyle(Color.raftDanger)
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }

    private var buttons: some View {
        HStack(spacing: 0) {
            button(L10n.t("common_retry", "Retry"), id: "send-failed-retry", action: retry)
            button(L10n.t("common_delete", "Delete"), id: "send-failed-delete", action: delete)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func button(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.custom(RaftFont.semibold, size: 13, relativeTo: .footnote))
                .foregroundStyle(Color.raftTextPrimary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

extension RaftToastItem {
    /// "Deleted · Undo" (5 s) for a message that was not sent, 8pt over the composer's top.
    @MainActor
    static func unsentDeleted(over composerTop: CGFloat?, undo: @escaping @MainActor () -> Void) -> RaftToastItem {
        var item = success(
            L10n.t("message_unsent_deleted_toast", "Deleted"),
            action: Action(title: L10n.t("ios_task_chip_undo", "Undo"), perform: undo)
        )
        item.floor = composerTop
        return item
    }
}

/// A message this device has sent and the server has not confirmed yet: a 12pt clock in the
/// time's place, a small spinner once it has taken more than 2s (send-flow b6 #1). No line of
/// its own: the row's height is the sent row's. Fades out with S when the row turns sent.
struct PendingMark: View {
    var active: Bool
    var since: Date?

    @State private var slow = false

    /// How long a send runs before its clock turns into a spinner.
    static let spinnerDelay: TimeInterval = 2

    /// The wait before the spinner shows, for a send started at `since` (nil: the full delay).
    static func spinnerWait(since: Date?, now: Date = Date()) -> TimeInterval {
        guard let since else { return spinnerDelay }
        return max(0, spinnerDelay - now.timeIntervalSince(since))
    }

    var body: some View {
        ZStack {
            if slow {
                ProgressView()
                    .scaleEffect(0.6)
                    .frame(width: 12, height: 12)
            } else {
                Image(systemName: "clock")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.raftTextTertiary)
            }
        }
        .frame(width: 12, height: 12)
        .animation(.raftSend) { $0.opacity(active ? 1 : 0) }
        .accessibilityHidden(true)
        .accessibilityIdentifier(active ? "message-sending" : "")
        .task(id: active) {
            guard active else {
                slow = false
                return
            }
            let wait = Self.spinnerWait(since: since)
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            if !Task.isCancelled { slow = true }
        }
    }
}

/// A row just sent from here pushes in (send-flow b6 #5): opacity 0 → 1 and 12pt below → in
/// place, with S. Run when the row first appears, not as an insertion transition: the row is
/// added below the visible end, and the lazy stack creates it only once the list's hold scrolls
/// it into view, outside the send's transaction, so a transition never ran. Only for a pending
/// row created within `window` (a row scrolled back into view does not push in again); the
/// state lives with the row, which stays the same view when the server's copy replaces it.
struct SentRowPushIn: ViewModifier {
    let createdAt: Date?
    @State private var shown: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let window: TimeInterval = 0.6

    static func pushesIn(createdAt: Date?, now: Date = Date()) -> Bool {
        guard let createdAt else { return false }
        let age = now.timeIntervalSince(createdAt)
        return age >= 0 && age < window
    }

    init(createdAt: Date?) {
        self.createdAt = createdAt
        _shown = State(initialValue: !Self.pushesIn(createdAt: createdAt))
    }

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 12)
            .onAppear {
                guard !shown else { return }
                withAnimation(.raftSend) { shown = true }
            }
    }
}

extension View {
    /// `SentRowPushIn` for a pending row (nil: never).
    func sentRowPushIn(_ createdAt: Date?) -> some View {
        modifier(SentRowPushIn(createdAt: createdAt))
    }
}

extension View {
    /// A row's text or files while it is not confirmed (sending, failed): 0.55, back to 1 with S.
    func sendDimmed(_ dimmed: Bool) -> some View {
        animation(.raftSend) { $0.opacity(dimmed ? 0.55 : 1) }
    }
}

// MARK: Other rows

struct SystemMessageRow: View {
    let message: Message
    /// With task refs: `#5` in "1 new task created: #5" is a task chip that opens it (§15.8-2).
    var context: ChatContext?

    var body: some View {
        Group {
            if let taskRefs = context?.taskRefs {
                MessageText(
                    content: message.content.replacingOccurrences(of: "\n", with: " "),
                    font: .footnote,
                    color: .raftTextTertiary,
                    taskRefs: taskRefs,
                    linkColor: .raftTextPrimary
                )
            } else {
                Text(verbatim: PlainText.preview(message.content))
                    .raftFont(.footnote)
            }
        }
        .foregroundStyle(Color.raftTextTertiary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 32)
    }
}

/// "Ruby is typing" + three dots, under the last message (§3-10).
struct TypingRow: View {
    let personas: [Persona]

    private var fullText: String {
        guard let first = personas.first?.name else { return "" }
        switch personas.count {
        case 1:
            return L10n.t("thread_agent_typing_one", "{first} is typing…").replacingOccurrences(of: "{first}", with: first)
        case 2:
            return L10n.t("thread_agent_typing_two", "{first} and {second} are typing…")
                .replacingOccurrences(of: "{first}", with: first)
                .replacingOccurrences(of: "{second}", with: personas[1].name)
        default:
            let others = String(personas.count - 2)
            return L10n.t("thread_agent_typing_many", "{first}, {second} and {others} other agents are typing…")
                .replacingOccurrences(of: "{first}", with: first)
                .replacingOccurrences(of: "{second}", with: personas[1].name)
                .replacingOccurrences(of: "{others}", with: others)
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            if let first = personas.first {
                AvatarView(persona: first, size: .xs)
            }
            Text(verbatim: fullText.hasSuffix("…") ? String(fullText.dropLast()) : fullText)
                .raftFont(.caption)
                .foregroundStyle(Color.raftTextTertiary)
                .lineLimit(1)
            TypingDots()
        }
        .padding(.leading, 61)
        .padding(.trailing, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: fullText))
    }
}

/// "Loading older messages…" at the top of the stream (§3-15).
struct LoadingOlderRow: View {
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).tint(.raftTextSecondary)
            Text(L10n.t("thread_state_loading_older", "Loading older messages…"))
                .font(.custom(RaftFont.medium, size: 13, relativeTo: .footnote))
                .foregroundStyle(Color.raftTextTertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
        .padding(.bottom, 24)
        .accessibilityElement(children: .combine)
    }
}

// MARK: Flow layout

/// Wraps its children onto lines (reaction chips), caching child measurements between
/// `sizeThatFits` and `placeSubviews`.
struct FlowLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    struct Cache {
        var sizes: [CGSize] = []
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache(sizes: subviews.map { $0.sizeThatFits(.unspecified) })
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.sizes = subviews.map { $0.sizeThatFits(.unspecified) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        if cache.sizes.count != subviews.count { cache.sizes = subviews.map { $0.sizeThatFits(.unspecified) } }
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var maxX: CGFloat = 0
        for size in cache.sizes {
            if x > 0, x + size.width > width {
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: min(maxX, width), height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        if cache.sizes.count != subviews.count { cache.sizes = subviews.map { $0.sizeThatFits(.unspecified) } }
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0
        for (subview, size) in zip(subviews, cache.sizes) {
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += lineHeight + lineSpacing
                x = bounds.minX
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}


/// A body with headings, tables or code for VoiceOver: its blocks one by one, or (folded) one
/// element. Other bodies as they are.
private struct BlockReading: ViewModifier {
    let active: Bool
    let folded: Bool

    func body(content: Content) -> some View {
        if active || folded {
            content.accessibilityElement(children: folded ? .ignore : .contain)
        } else {
            content
        }
    }
}

/// §18.4: each Artifact chip is a VoiceOver action, "Artifact, <full title>", that opens the
/// viewer; the message's hint says what it does.
private struct ArtifactChipAccessibility: ViewModifier {
    let chips: ArtifactLinkChips
    var hint = true
    let open: (String) -> Void

    func body(content: Content) -> some View {
        if chips.isEmpty {
            content
        } else {
            content
                .accessibilityHint(hint ? Text(L10n.t("ios_artifact_card_open_hint_a11y", "Opens this Artifact")) : Text(verbatim: ""))
                .accessibilityActions {
                    ForEach(chips.sorted(by: { $0.key < $1.key }), id: \.key) { url, chip in
                        Button(chip.accessibilityLabel) { open(url) }
                    }
                }
        }
    }
}
