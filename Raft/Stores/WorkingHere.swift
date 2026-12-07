import Foundation
import Observation

// MARK: - Working here (channel capsule above the composer and its list sheet)
//
// Who counts (aligned with the official client): the channel's members that are local, normal
// agents (not cross-server projections, external agents, app bots or deleted agents) whose main
// body is busy (working / thinking; an idle main with only sub-workers busy does not count),
// ordered by when they started working (`busySince`, oldest first). Starting to type does not
// move anyone.

/// One agent working in the channel.
struct WorkingHereAgent: Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    /// When its main body started working; nil when unknown (ordered last).
    var busySince: Date?
    /// Typing in this channel (`agent:typing`, the conversation's `typingAgentIds`).
    var isTyping: Bool
}

/// What the capsule says.
enum WorkingHereSummary: Equatable, Sendable {
    /// Nobody typing: "N agents are working here" (N = 1 too).
    case working(count: Int)
    /// Some typing, others busy: "Cindy is typing… · N more working" (N = busy, not typing).
    case typingAndWorking(firstTyping: String, typingCount: Int, othersWorking: Int)
    /// Everyone shown is typing: "Cindy is typing…". Hidden while the stream is on its end (the
    /// stream's own typing row says the same).
    case typing(first: String, count: Int)

    var isAllTyping: Bool {
        if case .typing = self { return true }
        return false
    }
}

/// The capsule's content: the summary and the avatars (the first three of everyone shown).
struct WorkingHereDisplay: Equatable, Sendable {
    static let maxAvatars = 3

    var summary: WorkingHereSummary
    var avatarIds: [String]
    /// Agents past the first three ("+N").
    var overflow: Int

    init?(agents: [WorkingHereAgent]) {
        guard let summary = WorkingHere.summary(agents) else { return nil }
        self.summary = summary
        avatarIds = agents.prefix(Self.maxAvatars).map(\.id)
        overflow = max(0, agents.count - Self.maxAvatars)
    }

    /// The narrower capsule: the first face only, everyone else in "+N".
    var compact: WorkingHereDisplay {
        let total = avatarIds.count + overflow
        return WorkingHereDisplay(summary: summary, avatarIds: Array(avatarIds.prefix(1)), overflow: max(0, total - 1))
    }

    init(summary: WorkingHereSummary, avatarIds: [String], overflow: Int) {
        self.summary = summary
        self.avatarIds = avatarIds
        self.overflow = overflow
    }
}

enum WorkingHere {
    /// A local, normal agent: one the capsule may count.
    static func isCountable(_ agent: AgentProfile) -> Bool {
        !agent.isDeleted && !agent.isExternal && !agent.isAppBot && !agent.isRemoteProfileOnly
    }

    /// The channel's working agents, oldest `busySince` first (unknown last; ties keep the
    /// roster's order). `isBusy` is the main body's state (`AgentState.isBusy`).
    static func agents(
        memberIds: [String],
        profiles: [String: AgentProfile],
        isBusy: (AgentProfile) -> Bool,
        busySince: [String: Date],
        typingIds: [String]
    ) -> [WorkingHereAgent] {
        let typing = Set(typingIds)
        var seen = Set<String>()
        var found: [(index: Int, agent: WorkingHereAgent)] = []
        for (index, id) in memberIds.enumerated() where seen.insert(id).inserted {
            guard let profile = profiles[id], isCountable(profile), isBusy(profile) else { continue }
            let since = busySince[id] ?? RaftDate.parse(profile.activityUpdatedAt)
            found.append((index, WorkingHereAgent(id: id, name: profile.visibleName, busySince: since, isTyping: typing.contains(id))))
        }
        return found.sorted { lhs, rhs in
            switch (lhs.agent.busySince, rhs.agent.busySince) {
            case let (l?, r?) where l != r: return l < r
            case (.some, nil): return true
            case (nil, .some): return false
            default: return lhs.index < rhs.index
            }
        }
        .map(\.agent)
    }

    /// The capsule's sentence for `agents` (in display order); nil when nobody works.
    static func summary(_ agents: [WorkingHereAgent]) -> WorkingHereSummary? {
        guard !agents.isEmpty else { return nil }
        let typing = agents.filter(\.isTyping)
        guard let first = typing.first else { return .working(count: agents.count) }
        if typing.count == agents.count { return .typing(first: first.name, count: typing.count) }
        return .typingAndWorking(firstTyping: first.name, typingCount: typing.count, othersWorking: agents.count - typing.count)
    }
}

// MARK: - Copy with emphasis

/// A run of the capsule's text; names and "N agents" are emphasized (SemiBold, primary).
struct WorkingHereSegment: Equatable, Sendable {
    var text: String
    var emphasized: Bool
}

enum WorkingHereCopy {
    /// One template argument.
    enum Argument {
        case text(String, emphasized: Bool = false)
        case number(Int)
        case segments([WorkingHereSegment])
    }

    /// Fills positional placeholders (`%1$@`, `%2$d`, `%1$lld`; `%@` / `%d` in order) with
    /// `arguments`, keeping each argument's emphasis. A template may leave arguments out (a
    /// translation that needs fewer). `%%` is a percent sign.
    static func fill(_ template: String, _ arguments: [Argument]) -> [WorkingHereSegment] {
        var segments: [WorkingHereSegment] = []
        var plain = ""
        var nextImplicit = 0
        func flush() {
            if !plain.isEmpty { segments.append(WorkingHereSegment(text: plain, emphasized: false)) }
            plain = ""
        }
        let characters = Array(template)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            guard character == "%", index + 1 < characters.count else {
                plain.append(character)
                index += 1
                continue
            }
            if characters[index + 1] == "%" {
                plain.append("%")
                index += 2
                continue
            }
            // %[n$][l|ll]{@,d,i,u}
            var cursor = index + 1
            var digits = ""
            while cursor < characters.count, characters[cursor].isNumber {
                digits.append(characters[cursor])
                cursor += 1
            }
            var position: Int?
            if !digits.isEmpty, cursor < characters.count, characters[cursor] == "$" {
                position = Int(digits).map { $0 - 1 }
                cursor += 1
            } else {
                cursor = index + 1
            }
            while cursor < characters.count, characters[cursor] == "l" { cursor += 1 }
            guard cursor < characters.count, "@diu".contains(characters[cursor]) else {
                plain.append(character)
                index += 1
                continue
            }
            let slot = position ?? nextImplicit
            if position == nil { nextImplicit += 1 }
            index = cursor + 1
            guard slot >= 0, slot < arguments.count else { continue }
            switch arguments[slot] {
            case .text(let text, let emphasized):
                if emphasized {
                    flush()
                    segments.append(WorkingHereSegment(text: text, emphasized: true))
                } else {
                    plain += text
                }
            case .number(let value):
                plain += String(value)
            case .segments(let inner):
                flush()
                segments.append(contentsOf: inner)
            }
        }
        flush()
        return merged(segments)
    }

    /// Adjacent runs with the same emphasis joined.
    static func merged(_ segments: [WorkingHereSegment]) -> [WorkingHereSegment] {
        var result: [WorkingHereSegment] = []
        for segment in segments where !segment.text.isEmpty {
            if let last = result.last, last.emphasized == segment.emphasized {
                result[result.count - 1].text += segment.text
            } else {
                result.append(segment)
            }
        }
        return result
    }

    static func plain(_ segments: [WorkingHereSegment]) -> String {
        segments.map(\.text).joined()
    }

    /// The capsule's text for `summary`: names and counts emphasized as the copy marks them
    /// ("**3 Agents** working here", "**Cindy & 1 more** typing… · 2 others working").
    static func segments(for summary: WorkingHereSummary, language: String = L10n.languageCode) -> [WorkingHereSegment] {
        switch summary {
        case .working(let count):
            return emphasized(WorkingHereStrings.capsuleCount(count), anchor: String(count), number: nil, unit: true)
        case .typing(let first, let count):
            return typing(first: first, count: count, language: language)
        case .typingAndWorking(let first, let typingCount, let others):
            return fill(WorkingHereStrings.joinTemplate, [
                .segments(typing(first: first, count: typingCount, language: language)),
                .text(WorkingHereStrings.others(others)),
            ])
        }
    }

    private static func typing(first: String, count: Int, language: String) -> [WorkingHereSegment] {
        if count <= 1 {
            return emphasized(WorkingHereStrings.typingOne(name: first), anchor: first, number: nil, unit: false)
        }
        let number = WorkingHereStrings.typingManyCount(typingCount: count, language: language)
        return emphasized(
            WorkingHereStrings.typingMany(name: first, typingCount: count, language: language),
            anchor: first,
            number: number,
            unit: true
        )
    }

    /// `text` with one emphasized run: from `anchor` (a name or a count), through `number` after
    /// it when given, plus the word that follows the number when `unit` ("Agents", "more"; in
    /// Chinese the measure word "个" and a Latin word after it, "个 Agent"). Resolved strings are
    /// used (not templates) so English plurals stay with the catalog.
    static func emphasized(_ text: String, anchor: String, number: Int?, unit: Bool) -> [WorkingHereSegment] {
        guard !anchor.isEmpty, let anchorRange = text.range(of: anchor) else {
            return [WorkingHereSegment(text: text, emphasized: false)]
        }
        var end = anchorRange.upperBound
        if let number, let numberRange = text.range(of: String(number), range: end..<text.endIndex) {
            end = numberRange.upperBound
        }
        if unit { end = unitEnd(in: text, after: end) }
        return merged([
            WorkingHereSegment(text: String(text[..<anchorRange.lowerBound]), emphasized: false),
            WorkingHereSegment(text: String(text[anchorRange.lowerBound..<end]), emphasized: true),
            WorkingHereSegment(text: String(text[end...]), emphasized: false),
        ])
    }

    private static func isHan(_ character: Character) -> Bool {
        character.unicodeScalars.first.map { (0x3400...0x9FFF).contains($0.value) } ?? false
    }

    private static func isLatinLetter(_ character: Character) -> Bool {
        character.isLetter && character.isASCII
    }

    private static func unitEnd(in text: String, after start: String.Index) -> String.Index {
        func word(from index: String.Index) -> String.Index? {
            var cursor = index
            if cursor < text.endIndex, text[cursor] == " " { cursor = text.index(after: cursor) }
            guard cursor < text.endIndex else { return nil }
            if isHan(text[cursor]) { return text.index(after: cursor) }
            guard isLatinLetter(text[cursor]) else { return nil }
            while cursor < text.endIndex, isLatinLetter(text[cursor]) { cursor = text.index(after: cursor) }
            return cursor
        }
        guard let first = word(from: start) else { return start }
        // "个 Agent": a measure word, then the Latin noun it counts.
        if isHan(text[text.index(before: first)]), first < text.endIndex, text[first] == " ",
           let next = text.index(first, offsetBy: 1, limitedBy: text.endIndex), next < text.endIndex,
           isLatinLetter(text[next]), let noun = word(from: first) {
            return noun
        }
        return first
    }
}

// MARK: - Elapsed time

enum WorkingHereFormat {
    /// "48s", "2m 14s", "1h 05m".
    static func elapsed(seconds raw: TimeInterval) -> String {
        let seconds = max(0, Int(raw.rounded(.down)))
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return "\(seconds / 60)m \(String(format: "%02d", seconds % 60))s" }
        return "\(seconds / 3600)h \(String(format: "%02d", (seconds % 3600) / 60))m"
    }

    private static let formatterLock = NSLock()
    nonisolated(unsafe) private static var cachedFormatters: [String: DateComponentsFormatter] = [:]

    /// "2 minutes, 14 seconds" for VoiceOver, in the app's language.
    static func spokenElapsed(seconds raw: TimeInterval) -> String {
        let hoursMode = raw >= 3600
        let locale = L10n.locale
        let key = "\(locale.identifier)|\(hoursMode ? "hm" : "ms")"
        let formatter: DateComponentsFormatter = formatterLock.withLock {
            if let existing = cachedFormatters[key] { return existing }
            let created = DateComponentsFormatter()
            created.unitsStyle = .full
            created.allowedUnits = hoursMode ? [.hour, .minute] : [.minute, .second]
            var calendar = Calendar.current
            calendar.locale = locale
            created.calendar = calendar
            cachedFormatters[key] = created
            return created
        }
        return formatter.string(from: max(0, raw.rounded(.down))) ?? elapsed(seconds: raw)
    }
}

// MARK: - The list sheet's rows

/// A row of the working-here sheet: working, or done (shown "Done" for 2s, then removed).
struct WorkingHereRow: Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var busySince: Date?
    var doneAt: Date?

    var isDone: Bool { doneAt != nil }
}

extension WorkingHere {
    /// How long a finished row stays ("Done") before it folds away.
    static let doneHold: Duration = .seconds(2)

    /// The sheet's rows after the live list changed: everyone working (new ones in their place
    /// by `busySince`), and rows that stopped kept as done from `now` (until `removingDone`).
    /// One that starts again comes back as working.
    static func rows(previous: [WorkingHereRow], live: [WorkingHereAgent], now: Date) -> [WorkingHereRow] {
        let liveIds = Set(live.map(\.id))
        var result: [(order: Int, row: WorkingHereRow)] = []
        for (index, agent) in live.enumerated() {
            result.append((index, WorkingHereRow(id: agent.id, name: agent.name, busySince: agent.busySince, doneAt: nil)))
        }
        for (index, row) in previous.enumerated() where !liveIds.contains(row.id) {
            var done = row
            if done.doneAt == nil { done.doneAt = now }
            result.append((live.count + index, done))
        }
        return result.sorted { lhs, rhs in
            switch (lhs.row.busySince, rhs.row.busySince) {
            case let (l?, r?) where l != r: return l < r
            case (.some, nil): return true
            case (nil, .some): return false
            default: return lhs.order < rhs.order
            }
        }
        .map(\.row)
    }
}

// MARK: - Channel agent rosters

/// The agent members of channels (`GET channels/{id}/members`, kind = agent), cached per channel
/// for the workspace and read again when the channel's membership changes
/// (`Workspace.membersRevision`).
@MainActor
@Observable
final class ChannelAgentRosters {
    private(set) var agentIds: [String: [String]] = [:]

    @ObservationIgnored private var loadedRevision: [String: Int] = [:]
    @ObservationIgnored private var inFlight: [String: Int] = [:]
    @ObservationIgnored private let loader: @MainActor (String) async throws -> [ChannelMember]

    init(loader: @escaping @MainActor (String) async throws -> [ChannelMember]) {
        self.loader = loader
    }

    convenience init(api: RaftAPI?) {
        self.init { channelId in
            guard let api else { return [] }
            return try await api.channelMembers(channelId: channelId)
        }
    }

    /// Reads the channel's roster unless it was read at `revision` (or is being read).
    func refresh(channelId: String, revision: Int) async {
        if loadedRevision[channelId] == revision, agentIds[channelId] != nil { return }
        if inFlight[channelId] == revision { return }
        inFlight[channelId] = revision
        defer { if inFlight[channelId] == revision { inFlight[channelId] = nil } }
        guard let members = try? await loader(channelId) else { return }
        loadedRevision[channelId] = revision
        let ids = members.filter { $0.kind == .agent }.map(\.id)
        if agentIds[channelId] != ids { agentIds[channelId] = ids }
    }

    #if DEBUG
    func debugSeed(channelId: String, agentIds ids: [String]) {
        agentIds[channelId] = ids
        loadedRevision[channelId] = 0
    }
    #endif
}

// MARK: - Anti-flicker

/// The capsule's shown content, changed at most every 650ms (the latest change wins) and hidden
/// 400ms after the last agent went idle, as the DM capsule (`DMActivityTracker`).
@MainActor
@Observable
final class WorkingHereThrottle {
    private(set) var shown: WorkingHereDisplay?

    @ObservationIgnored var minDwell: Duration = .milliseconds(650)
    @ObservationIgnored var idleDelay: Duration = .milliseconds(400)
    @ObservationIgnored var now: () -> ContinuousClock.Instant = { ContinuousClock.now }
    @ObservationIgnored private var lastChange: ContinuousClock.Instant?
    @ObservationIgnored private var target: WorkingHereDisplay?
    @ObservationIgnored private var task: Task<Void, Never>?

    /// The content the capsule should reach.
    func submit(_ next: WorkingHereDisplay?) {
        target = next
        if next == shown {
            task?.cancel()
            task = nil
            return
        }
        let remaining: Duration = {
            guard let lastChange else { return .zero }
            let left = minDwell - (now() - lastChange)
            return left > .zero ? left : .zero
        }()
        let wait: Duration
        if next == nil {
            wait = max(idleDelay, remaining)
        } else if shown == nil {
            wait = .zero
        } else {
            wait = remaining
        }
        if wait == .zero {
            task?.cancel()
            task = nil
            apply()
            return
        }
        // A wait already running ends on the latest target.
        guard task == nil || next == nil else { return }
        task?.cancel()
        task = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let self else { return }
            self.task = nil
            self.apply()
        }
    }

    /// Shown at once (no throttle), e.g. when the page opens.
    func reset(_ value: WorkingHereDisplay?) {
        task?.cancel()
        task = nil
        target = value
        shown = value
        lastChange = value == nil ? nil : now()
    }

    private func apply() {
        guard shown != target else { return }
        shown = target
        lastChange = now()
        // A change that arrived while this one waited is due after its own dwell.
    }
}
