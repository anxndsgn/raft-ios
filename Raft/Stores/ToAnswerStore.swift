import Foundation
import Observation

/// How many cards wait on this person in each conversation (the official app's
/// `ToAnswerWaitingIndex`), for the "Needs your answer" tags.
struct ToAnswerIndex: Equatable, Sendable {
    /// By the conversation's id, and a shared channel's own id too.
    private(set) var byConversation: [String: Int] = [:]
    /// By the message a thread hangs off.
    private(set) var byParentMessage: [String: Int] = [:]

    static let empty = ToAnswerIndex()

    init() {}

    init(_ items: [ToAnswerItem]) {
        for item in items {
            let conversation = item.conversation
            byConversation[conversation.id, default: 0] += 1
            if let canonical = conversation.canonicalId, !canonical.isEmpty, canonical != conversation.id {
                byConversation[canonical, default: 0] += 1
            }
            if let parent = conversation.parentMessageId, !parent.isEmpty {
                byParentMessage[parent, default: 0] += 1
            }
        }
    }

    func waiting(inConversation id: String?) -> Bool {
        guard let id else { return false }
        return byConversation[id] != nil
    }

    /// The replies under a message: by the thread's own id, else by the message.
    func waiting(inThreadOf messageId: String, threadChannelId: String?) -> Bool {
        waiting(inConversation: threadChannelId) || byParentMessage[messageId] != nil
    }

    /// A task with its own conversation is known by that alone; an older one is discussed in the
    /// thread of the message it was posted as.
    func waiting(in task: TaskItem) -> Bool {
        if let id = task.conversationChannelId, !id.isEmpty { return waiting(inConversation: id) }
        guard let host = task.hostMessageId ?? task.messageId else { return false }
        return byParentMessage[host] != nil
    }

    /// Activity rows: channels, DMs, threads and tasks (notices and Artifacts have none).
    func waiting(in item: InboxItem) -> Bool {
        guard ["channel", "dm", "thread", "task"].contains(item.kind) else { return false }
        return waiting(inConversation: item.scopeChannelId)
    }
}

/// The questions waiting on this person ("Needs your answer"): the server's list
/// (`GET actions/to-answer`), read only where the server says the team has it (`to_answer_list`),
/// kept current by `to-answer:changed`. Off or unknown: empty, and nothing is shown.
///
/// The count is always derived: the server's, less the listed cards that are being answered here
/// (`hold`) or that stopped waiting since the list was read (`end`). Each card is one entry in
/// those sets, so an answer here and its own live event take off one, not two.
@MainActor
@Observable
final class ToAnswerStore {
    private(set) var isEnabled = false
    /// The listed cards still waiting, newest first.
    private(set) var waiting: [ToAnswerItem] = []
    private(set) var count = 0
    private(set) var index = ToAnswerIndex.empty
    /// Activity shows only what waits; cleared when nothing does.
    private(set) var isFiltering = false

    @ObservationIgnored let refreshCoalescer = Coalescer(delay: .milliseconds(500))
    /// Every client gets the flag notice at once: spread out.
    @ObservationIgnored let flagCoalescer = Coalescer(delay: .milliseconds(Int.random(in: 500...3_000)))
    @ObservationIgnored var now: () -> Date = { Date() }

    @ObservationIgnored private let api: RaftAPI
    @ObservationIgnored private let serverId: String
    @ObservationIgnored private var listed = ToAnswerList(items: [])
    /// Answers waiting out their Undo or being sent.
    @ObservationIgnored private var held: Set<String> = []
    /// Cards that stopped waiting, with the read that was the latest then: only a read started
    /// after it knows about it.
    @ObservationIgnored private var ended: [String: Int] = [:]
    @ObservationIgnored private var readSerial = 0
    @ObservationIgnored private var flagSerial = 0
    @ObservationIgnored private var expiry: Task<Void, Never>?

    init(api: RaftAPI, serverId: String) {
        self.api = api
        self.serverId = serverId
    }

    // MARK: Reading

    /// Asks the server whether the team has the list, then reads it. At launch, after a reconnect
    /// (events are not replayed), back in the foreground and on `server:features-changed`.
    func refresh() async {
        flagSerial += 1
        let serial = flagSerial
        do {
            let flags = try await api.evaluateFeatureFlags(serverId: serverId, keys: [ToAnswerList.flagKey])
            guard serial == flagSerial, !Task.isCancelled else { return }
            guard flags[ToAnswerList.flagKey] == true else {
                clear()
                return
            }
            isEnabled = true
        } catch {
            // Not known: what was known stands (nothing, at first).
            guard serial == flagSerial, isEnabled else { return }
        }
        await load()
    }

    func load() async {
        guard isEnabled else { return }
        readSerial += 1
        let serial = readSerial
        do {
            let list = try await api.toAnswerList(serverId: serverId)
            guard isEnabled, serial == readSerial else { return }
            listed = list
            ended = ended.filter { $0.value >= serial }
            update()
            scheduleExpiry()
        } catch {
            // The server has no such list. Any other failure leaves the last one.
            if isEnabled, serial == readSerial, (error as? APIError)?.status == 404 { clear() }
        }
    }

    func scheduleRefresh() {
        guard isEnabled else { return }
        refreshCoalescer.schedule { [weak self] in await self?.load() }
    }

    /// The team does not have it (any more), or the workspace closed.
    func clear() {
        flagSerial += 1
        readSerial += 1
        refreshCoalescer.cancel()
        flagCoalescer.cancel()
        expiry?.cancel()
        expiry = nil
        isEnabled = false
        listed = ToAnswerList(items: [])
        ended = [:]
        update()
    }

    // MARK: Answering

    /// An answer was given here: its card is off the count at once, while Undo is offered and
    /// while it is sent.
    func hold(_ messageId: String) {
        held.insert(messageId)
        update()
    }

    /// Undo, or the answer was not taken: the card waits again.
    func release(_ messageId: String) {
        guard held.remove(messageId) != nil else { return }
        update()
    }

    /// The card stopped waiting (answered here or elsewhere, withdrawn, expired).
    func end(_ messageId: String) {
        held.remove(messageId)
        guard isEnabled else { return }
        ended[messageId] = readSerial
        // One past the listed hundred: the server's count has it, this list does not.
        if !listed.items.contains(where: { $0.messageId == messageId }), listed.count > listed.items.count { scheduleRefresh() }
        update()
    }

    // MARK: Filter

    func setFiltering(_ on: Bool) {
        let value = on && count > 0
        if isFiltering != value { isFiltering = value }
    }

    /// Activity's rows under the filter: those of `rows` with a card waiting. `addingMissing`
    /// (All): also a row for each waiting conversation that is not among them (further down the
    /// list, marked done, or a thread this person does not follow), so what is counted can be
    /// reached. Newest first.
    func filtered(_ rows: [InboxItem], addingMissing: Bool) -> [InboxItem] {
        var result = rows.filter { index.waiting(in: $0) }
        guard addingMissing else { return result }
        let added = missing(from: result)
        guard !added.isEmpty else { return result }
        result += added.map(InboxItem.init(toAnswer:))
        return result
            .map { (row: $0, date: RaftDate.parse($0.activityAt) ?? .distantPast) }
            .sorted { $0.date > $1.date }
            .map(\.row)
    }

    /// The newest waiting card of each conversation without a row in `rows`.
    func missing(from rows: [InboxItem]) -> [ToAnswerItem] {
        var seen = Set(rows.compactMap(\.scopeChannelId))
        return waiting.filter { seen.insert($0.conversation.id).inserted }
    }

    /// The newest card waiting in the row's conversation.
    func newestMessageId(in item: InboxItem) -> String? {
        guard let id = item.scopeChannelId else { return nil }
        return waiting.first { $0.conversation.id == id }?.messageId
    }

    // MARK: Live

    func handle(name: String, payload: JSONValue) {
        switch name {
        case SocketEventName.toAnswerChanged:
            switch payload["change"]?.stringValue {
            case "opened":
                scheduleRefresh()
            case "ended":
                if let id = payload["messageId"]?.stringValue, !id.isEmpty { end(id) }
            default:
                break
            }
        case SocketEventName.serverFeaturesChanged:
            flagCoalescer.schedule { [weak self] in await self?.refresh() }
        default:
            break
        }
    }

    // MARK: Private

    private func update() {
        let left = listed.items.filter { !held.contains($0.messageId) && ended[$0.messageId] == nil }
        let total = max(0, listed.count - (listed.items.count - left.count))
        if waiting != left {
            waiting = left
            let next = ToAnswerIndex(left)
            if index != next { index = next }
        }
        if count != total { count = total }
        if total == 0, isFiltering { isFiltering = false }
    }

    /// A request card is over at its deadline (the server sends nothing then). Questions stay
    /// answerable past theirs until the server ends them.
    private func scheduleExpiry() {
        expiry?.cancel()
        expiry = nil
        let stamp = now()
        var next: Date?
        for item in waiting where item.kind == "request" {
            guard let date = RaftDate.parse(item.expiresAt) else { continue }
            if date <= stamp {
                ended[item.messageId] = readSerial
            } else {
                next = min(next ?? date, date)
            }
        }
        update()
        guard let next else { return }
        let delay = next.timeIntervalSince(stamp)
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.scheduleExpiry()
        }
    }

    #if DEBUG
    func debugSeed(_ items: [ToAnswerItem], filtering: Bool = false) {
        isEnabled = true
        listed = ToAnswerList(items: items)
        update()
        setFiltering(filtering)
    }
    #endif
}

extension InboxItem {
    /// A row for a waiting card whose conversation has none in the list.
    init(toAnswer item: ToAnswerItem) {
        let conversation = item.conversation
        switch conversation.type {
        case "thread", "task":
            kind = conversation.type
            threadChannelId = conversation.id
            parentMessageId = conversation.parentMessageId
            parentChannelId = conversation.parent?.id
            parentChannelName = conversation.parent?.name
            parentChannelType = conversation.parent?.type
        default:
            kind = conversation.type == "dm" ? "dm" : "channel"
            channelId = conversation.id
            channelName = conversation.name
            channelType = conversation.type
        }
        preview = item.text
        senderName = item.requester?.name
        senderType = item.requester?.type ?? "agent"
        senderId = item.requester?.id
        latestMessageId = item.messageId
        activityAt = item.createdAt
        unreadCount = 0
        hasMention = false
    }
}
