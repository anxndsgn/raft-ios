import Foundation

// MARK: Status (§16.9: `normalizedAgentRuntimeStatus`, AgentActivityStatusProjection.kt)

/// An agent's runtime status, from its activity and lifecycle as the old app normalizes them.
enum AgentRuntimeStatus: String, Sendable, Equatable {
    case online
    case working
    case thinking
    case idle
    case disconnected
    case offline
    case error

    /// One wire value (activity or lifecycle) → status; nil for unknown or empty values.
    static func map(_ wire: String?) -> AgentRuntimeStatus? {
        switch wire?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "online", "active", "available", "connected": .online
        case "working", "running", "busy", "compacting": .working
        case "thinking": .thinking
        case "idle", "away": .idle
        case "disconnected": .disconnected
        case "offline", "inactive", "stopped": .offline
        case "error", "failed": .error
        default: nil
        }
    }

    /// The activity first (`active` there says nothing), then the lifecycle (`active` says
    /// nothing either; `stopped` is offline, shown as Stopped).
    static func normalized(activity: String?, status: String?) -> AgentRuntimeStatus? {
        let cleanActivity = activity?.trimmingCharacters(in: .whitespaces).lowercased()
        if let cleanActivity, cleanActivity != "active", let mapped = map(cleanActivity) { return mapped }
        let lifecycle = status?.trimmingCharacters(in: .whitespaces).lowercased()
        if lifecycle == "active" { return nil }
        return map(lifecycle)
    }

    var isBusy: Bool { self == .working || self == .thinking }
}

/// What the agent rows, the light and the detail chip show (§16.3, §16.4).
enum AgentState: Sendable, Equatable {
    case working
    case thinking
    case online
    case stopped
    case computerOffline
    case offline
    case error
    case removed

    var isBusy: Bool { self == .working || self == .thinking }
    /// Online or busy: the agent is up.
    var isUp: Bool { isBusy || self == .online }

    /// The state of `agent` given its computer (nil when unknown).
    static func derive(_ agent: AgentProfile, machine: AgentMachine?) -> AgentState {
        derive(agent, machineOnline: machine?.isOnline)
    }

    /// The state of `agent` given whether its computer is online (nil when unknown).
    static func derive(_ agent: AgentProfile, machineOnline: Bool?) -> AgentState {
        if agent.isDeleted { return .removed }
        let runtime = AgentRuntimeStatus.normalized(activity: agent.activity, status: agent.status)
        if agent.isExternal {
            switch runtime {
            case .working: return .working
            case .thinking: return .thinking
            case .online, .idle: return .online
            case .error: return .error
            case nil: return agent.status?.lowercased() == "active" ? .online : .offline
            default: return .offline
            }
        }
        let lifecycle = agent.status?.lowercased()
        let computerDown = (machineOnline == false) || agent.activityDetailKind == "machine_disconnected"
        if computerDown { return .computerOffline }
        if runtime == .error { return .error }
        if lifecycle == "stopped" || lifecycle == "inactive" { return .stopped }
        switch runtime {
        case .working: return .working
        case .thinking: return .thinking
        case .online, .idle: return .online
        case .error: return .error
        case .offline, .disconnected: return .offline
        case nil: return lifecycle == "active" ? .online : .offline
        }
    }
}

// MARK: Groups (§16.3)

enum AgentGroupKind: String, Sendable, CaseIterable {
    case working
    case online
    case offline
}

struct AgentListItem: Sendable, Equatable, Identifiable {
    var agent: AgentProfile
    var machine: AgentMachine?
    var state: AgentState
    /// When it started working (for the working group's order and "· 2m").
    var busySince: Date?

    var id: String { agent.id }
}

struct AgentGroup: Sendable, Equatable, Identifiable {
    var kind: AgentGroupKind
    var items: [AgentListItem]

    var id: String { kind.rawValue }
}

enum AgentGrouping {
    /// Working (latest start first), Online (A→Z), Offline (error, computer offline, stopped,
    /// offline; then A→Z). Removed agents are left out, and so are empty groups.
    static func groups(_ items: [AgentListItem]) -> [AgentGroup] {
        let visible = items.filter { $0.state != .removed }
        func byName(_ a: AgentListItem, _ b: AgentListItem) -> Bool {
            let order = a.agent.visibleName.localizedStandardCompare(b.agent.visibleName)
            return order == .orderedSame ? a.agent.id < b.agent.id : order == .orderedAscending
        }
        let working = visible.filter { $0.state.isBusy }.sorted { a, b in
            switch (a.busySince, b.busySince) {
            case let (x?, y?) where x != y: return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return byName(a, b)
            }
        }
        let online = visible.filter { $0.state == .online }.sorted(by: byName)
        func rank(_ state: AgentState) -> Int {
            switch state {
            case .error: 0
            case .computerOffline: 1
            case .stopped: 2
            default: 3
            }
        }
        let offline = visible.filter { !$0.state.isUp }.sorted { a, b in
            let (ra, rb) = (rank(a.state), rank(b.state))
            return ra == rb ? byName(a, b) : ra < rb
        }
        return [
            AgentGroup(kind: .working, items: working),
            AgentGroup(kind: .online, items: online),
            AgentGroup(kind: .offline, items: offline),
        ].filter { !$0.items.isEmpty }
    }
}

// MARK: Permissions (§16.5, AgentControlPermissions.kt)

struct AgentPermissions: Sendable, Equatable {
    /// Start is offered (stopped, or its computer is offline).
    var showsStart: Bool
    /// Start can be tapped (not while the computer is offline).
    var canStart: Bool
    var showsStop: Bool
    var showsInterrupt: Bool
    /// Interrupt can be tapped (only while it works).
    var canInterrupt: Bool
    /// The description and Created by (not for guests).
    var showsProfile: Bool

    /// `role`: the caller's role on the server (`owner`, `admin`, `member`, `guest`).
    static func resolve(agent: AgentProfile, state: AgentState, role: String?, currentUserId: String) -> AgentPermissions {
        let role = role?.lowercased()
        let isGuest = role == "guest"
        let isCreator = agent.creatorType?.lowercased() == "user" && agent.creatorId == currentUserId && !currentUserId.isEmpty
        let isManager = role == "owner" || role == "admin"
        let controls = (isManager || role == "member" || isCreator) && !isGuest
        let stops = (isManager || isCreator) && !isGuest
        let managed = !agent.isExternal && !agent.isDeleted
        let showsStart = managed && controls && (state == .stopped || state == .computerOffline)
        let showsStop = managed && stops && state.isUp
        let showsInterrupt = managed && controls && state.isUp
        return AgentPermissions(
            showsStart: showsStart,
            canStart: showsStart && state == .stopped,
            showsStop: showsStop,
            showsInterrupt: showsInterrupt,
            canInterrupt: showsInterrupt && state.isBusy,
            showsProfile: !isGuest
        )
    }
}

// MARK: Control feedback (§16.6)

enum AgentControlAction: String, Sendable, Equatable {
    case start
    case stop
    case interrupt
}

/// What a control did, for the toast.
enum AgentControlResult: Sendable, Equatable {
    case started
    case stopped
    case interrupt(AgentInterruptOutcome)
}

/// Thrown instead of sending a second control while one is in flight.
enum AgentControlError: Error, Equatable {
    case inFlight
}

/// The toast after a control, and what the page does next.
struct AgentControlFeedback: Sendable, Equatable {
    enum Follow: Sendable, Equatable {
        case none
        /// Read the agent and computers again (computer offline).
        case refresh
        /// Offer "Manage on the web" (computer too old).
        case manageOnWeb
        /// Read the agent again to hide what the caller may not do (403).
        case refreshPermissions
    }

    var text: String
    var success: Bool
    var follow: Follow = .none

    static func success(_ result: AgentControlResult, name: String) -> AgentControlFeedback {
        switch result {
        case .started:
            AgentControlFeedback(text: L10n.f("ios_agent_toast_started", "Started %1$@", name), success: true)
        case .stopped:
            AgentControlFeedback(text: L10n.f("ios_agent_toast_stopped", "Stopped %1$@", name), success: true)
        case .interrupt(.interrupted):
            AgentControlFeedback(text: L10n.f("ios_agent_toast_interrupted", "Interrupted %1$@’s turn", name), success: true)
        case .interrupt(.restarted):
            AgentControlFeedback(text: L10n.f("ios_agent_toast_restarted_turn", "%1$@ was restarted to stop the turn", name), success: true)
        case .interrupt(.notRunning):
            AgentControlFeedback(text: L10n.f("ios_agent_toast_not_running", "%1$@ wasn’t working on anything", name), success: true)
        }
    }

    static func failure(_ error: Error, name: String) -> AgentControlFeedback {
        if let error = error as? StoreError {
            return AgentControlFeedback(text: error.errorDescription ?? ErrorText.describe(error), success: false)
        }
        guard let api = error as? APIError else {
            return AgentControlFeedback(text: L10n.t("ios_agent_error_network", "Couldn’t reach the server. Try again."), success: false)
        }
        switch api.serverCode?.lowercased() {
        case "computer_offline", "machine_offline":
            return AgentControlFeedback(text: L10n.f("ios_agent_error_computer_offline", "%1$@’s computer is offline", name), success: false, follow: .refresh)
        case "computer_upgrade_required":
            return AgentControlFeedback(text: L10n.f("ios_agent_error_upgrade_required", "Update Raft on %1$@ to control this agent from your phone", name), success: false, follow: .manageOnWeb)
        default:
            break
        }
        if api.status == 403 {
            return AgentControlFeedback(text: L10n.t("ios_agent_error_forbidden", "You don’t have permission to do that"), success: false, follow: .refreshPermissions)
        }
        if case .http = api, let sentence = api.serverSentence {
            return AgentControlFeedback(text: sentence, success: false)
        }
        return AgentControlFeedback(text: L10n.t("ios_agent_error_network", "Couldn’t reach the server. Try again."), success: false)
    }
}

// MARK: Numbers

enum AgentNumbers {
    /// 980, 12.3K, 1.4M (one decimal, trailing .0 dropped).
    static func compact(_ value: Int64) -> String {
        let absolute = abs(Double(value))
        func format(_ number: Double, _ suffix: String) -> String {
            let rounded = (number * 10).rounded() / 10
            let text = rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.1f", rounded)
            return text + suffix
        }
        if absolute >= 1_000_000_000 { return format(Double(value) / 1_000_000_000, "B") }
        if absolute >= 1_000_000 { return format(Double(value) / 1_000_000, "M") }
        if absolute >= 1_000 { return format(Double(value) / 1_000, "K") }
        return String(value)
    }

    nonisolated(unsafe) private static let utcDayFormatter: DateFormatter = {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let formatter = DateFormatter()
        formatter.calendar = utc
        formatter.timeZone = utc.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    /// The UTC days (`YYYY-MM-DD`) the device's today spans: usage rows are per UTC day.
    static func usageDays(now: Date = .now, calendar: Calendar = .current) -> [String] {
        let start = calendar.startOfDay(for: now)
        let a = utcDayFormatter.string(from: start)
        let b = utcDayFormatter.string(from: now)
        return a == b ? [a] : (a < b ? [a, b] : [b, a])
    }
}

// MARK: Reminder rules (§16.4 4c)

/// The server's English recurrence text, parsed into a rule the app can say in the system
/// language: daily, weekly on one day, or every N minutes / hours / days. Anything else
/// (monthly, several weekdays, cron, seconds) is nil and shown as the server wrote it.
enum ReminderRecurrence: Equatable, Sendable {
    enum Unit: String, Sendable { case minute, hour, day }

    case interval(Int, Unit)
    case daily(hour: Int, minute: Int, timeZone: String?)
    /// `weekday`: 1 = Sunday … 7 = Saturday (`Calendar` numbering).
    case weekly(weekday: Int, hour: Int, minute: Int, timeZone: String?)

    static func parse(_ text: String?) -> ReminderRecurrence? {
        guard let text else { return nil }
        let words = text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return nil }
        // every 30 minutes / every 2h / every 30m / every minute / every day at 09:00 TZ / every monday at 09:00 TZ
        if words[0] == "every", words.count >= 2 {
            if words.count == 2, let rule = compactInterval(words[1]) { return rule }
            if words.count == 2, let unit = unit(words[1]), !words[1].hasSuffix("s") { return .interval(1, unit) }
            if words.count == 3, let count = Int(words[1]), count > 0, let unit = unit(words[2]) {
                return .interval(count, unit)
            }
            if words.count >= 4, words[2] == "at" {
                guard let time = clock(words[3]), let zone = zone(Array(words.dropFirst(4))) else { return nil }
                if words[1] == "day" { return .daily(hour: time.hour, minute: time.minute, timeZone: zone.value) }
                if let day = weekday(words[1]) { return .weekly(weekday: day, hour: time.hour, minute: time.minute, timeZone: zone.value) }
            }
            return nil
        }
        // daily at 10:00 Asia/Shanghai
        if words[0] == "daily", words.count >= 3, words[1] == "at" {
            guard let time = clock(words[2]), let zone = zone(Array(words.dropFirst(3))) else { return nil }
            return .daily(hour: time.hour, minute: time.minute, timeZone: zone.value)
        }
        // weekly on monday at 09:00 TZ / weekly mon at 09:30 UTC
        if words[0] == "weekly" {
            var rest = Array(words.dropFirst())
            if rest.first == "on" { rest.removeFirst() }
            guard rest.count >= 3, rest[1] == "at", let day = weekday(rest[0]), let time = clock(rest[2]),
                  let zone = zone(Array(rest.dropFirst(3))) else { return nil }
            return .weekly(weekday: day, hour: time.hour, minute: time.minute, timeZone: zone.value)
        }
        return nil
    }

    /// `30m`, `2h`, `1d` (the server's short form). Seconds are not a rule the app says.
    private static func compactInterval(_ word: String) -> ReminderRecurrence? {
        guard let last = word.last, let count = Int(word.dropLast()), count > 0 else { return nil }
        switch last {
        case "m": return .interval(count, .minute)
        case "h": return .interval(count, .hour)
        case "d": return .interval(count, .day)
        default: return nil
        }
    }

    private static func unit(_ word: String) -> Unit? {
        switch word {
        case "minute", "minutes", "min", "mins": .minute
        case "hour", "hours", "hr", "hrs": .hour
        case "day", "days": .day
        default: nil
        }
    }

    private static func clock(_ word: String) -> (hour: Int, minute: Int)? {
        let parts = word.split(separator: ":")
        guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]),
              (0..<24).contains(hour), (0..<60).contains(minute), parts[1].count == 2 else { return nil }
        return (hour, minute)
    }

    /// A trailing time zone: none (value nil), or one IANA name / abbreviation the system
    /// knows (value: its identifier); nil when the words are not a zone.
    private struct Zone { var value: String? }

    private static let lowercasedTimeZoneIds: [String: String] = {
        var map: [String: String] = Dictionary(minimumCapacity: TimeZone.knownTimeZoneIdentifiers.count)
        for id in TimeZone.knownTimeZoneIdentifiers {
            map[id.lowercased()] = id
        }
        return map
    }()

    private static func zone(_ words: [String]) -> Zone? {
        if words.isEmpty { return Zone(value: nil) }
        guard words.count == 1 else { return nil }
        let word = words[0]
        if word == "utc" || word == "gmt" || word == "z" { return Zone(value: "UTC") }
        if let match = lowercasedTimeZoneIds[word] { return Zone(value: match) }
        if let zone = TimeZone(abbreviation: word.uppercased()) { return Zone(value: zone.identifier) }
        return nil
    }

    private static func weekday(_ word: String) -> Int? {
        let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        if word.contains(",") { return nil }
        for (index, name) in names.enumerated() where word == name || (word.count >= 3 && name.hasPrefix(word) && word.count <= name.count) {
            return index + 1
        }
        return nil
    }

    // MARK: Saying it

    /// The rule in the system language: "Daily at 10:00", "Every Monday at 09:00 GMT+8",
    /// "Every 30 minutes". The time zone is added when it is not the device's.
    func text(locale: Locale = .current, deviceTimeZone: TimeZone = .current) -> String {
        switch self {
        case .interval(let count, let unit):
            switch unit {
            case .minute: return L10n.f("ios_agent_reminder_recurrence_minutes", "Every %1$d minutes", count)
            case .hour: return L10n.f("ios_agent_reminder_recurrence_hours", "Every %1$d hours", count)
            case .day: return L10n.f("ios_agent_reminder_recurrence_days", "Every %1$d days", count)
            }
        case .daily(let hour, let minute, let zone):
            return L10n.f("ios_agent_reminder_recurrence_daily", "Daily at %1$@", Self.time(hour, minute, zone, locale: locale, device: deviceTimeZone))
        case .weekly(let weekday, let hour, let minute, let zone):
            var calendar = Calendar.current
            calendar.locale = locale
            let names = calendar.weekdaySymbols
            let name = names.indices.contains(weekday - 1) ? names[weekday - 1] : ""
            return L10n.f("ios_agent_reminder_recurrence_weekly", "Every %1$@ at %2$@", name, Self.time(hour, minute, zone, locale: locale, device: deviceTimeZone))
        }
    }

    private static let timeFormatterLock = NSLock()
    nonisolated(unsafe) private static var timeFormatters: [String: DateFormatter] = [:]

    /// The rule's wall-clock time in the system's 12/24-hour style, plus the zone's short name
    /// when it differs from the device's.
    static func time(_ hour: Int, _ minute: Int, _ zoneId: String?, locale: Locale, device: TimeZone) -> String {
        let zone = zoneId.flatMap(TimeZone.init(identifier:)) ?? device
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let date = calendar.date(from: DateComponents(year: 2026, month: 1, day: 5, hour: hour, minute: minute)) ?? .now
        let key = "\(locale.identifier)|\(zone.identifier)"
        let formatter: DateFormatter = timeFormatterLock.withLock {
            if let existing = timeFormatters[key] { return existing }
            let created = DateFormatter()
            created.locale = locale
            created.timeZone = zone
            created.setLocalizedDateFormatFromTemplate("jmm")
            timeFormatters[key] = created
            return created
        }
        var text = formatter.string(from: date)
        if zoneId != nil, zone.identifier != device.identifier, zone.secondsFromGMT(for: .now) != device.secondsFromGMT(for: .now) {
            text += " " + (zone.abbreviation(for: .now) ?? zone.identifier)
        }
        return text
    }
}

// MARK: Activity steps (§16.4 4)

/// How a log entry reads as a step: title, icon and detail line.
struct AgentStepPresentation: Equatable, Sendable {
    var title: String
    var icon: String
    var detail: String?

    /// Nil for entries that are not shown (`turn_summary`).
    static func make(_ entry: AgentLogEntry) -> AgentStepPresentation? {
        func clean(_ text: String?) -> String? {
            guard let text else { return nil }
            let line = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            return line.isEmpty ? nil : line
        }
        switch entry.kind {
        case "turn_summary":
            return nil
        case "thinking":
            return AgentStepPresentation(title: L10n.t("ios_agent_log_thinking", "Thinking"), icon: "ellipsis.bubble", detail: clean(entry.text ?? entry.summary))
        case "tool_start":
            let tool = toolLabel(entry.toolName)
            return AgentStepPresentation(title: tool.title, icon: tool.icon, detail: clean(entry.toolTarget))
        case "text":
            return AgentStepPresentation(title: L10n.t("ios_agent_log_output", "Output"), icon: "text.alignleft", detail: clean(entry.text))
        case "slock_action":
            return AgentStepPresentation(title: L10n.t("ios_agent_log_raft_action", "Raft action"), icon: "bubble.left", detail: clean(entry.title ?? entry.text ?? entry.detail))
        case "compaction_started", "compaction_finished":
            return AgentStepPresentation(title: L10n.t("ios_agent_log_compacted", "Context compacted"), icon: "arrow.down.right.and.arrow.up.left", detail: clean(entry.summary ?? entry.text ?? entry.detail))
        default:
            // system / status / agent_status and anything newer.
            let kind = (entry.detailKind ?? entry.activity ?? "").lowercased()
            let title: String
            if kind.contains("interrupt") {
                title = L10n.t("ios_agent_log_interrupted", "Turn interrupted")
            } else if kind.contains("stop") {
                title = L10n.t("ios_agents_status_stopped", "Stopped")
            } else if kind.contains("start") {
                title = L10n.t("ios_agent_log_started", "Started")
            } else if let given = clean(entry.title) {
                title = given
            } else {
                title = L10n.t("ios_activity_system_sender", "System")
            }
            var detail = clean(entry.detail ?? entry.text ?? entry.summary)
            if detail == nil, kind.contains("interrupt"), let actor = entry.actor {
                detail = L10n.f("ios_agent_log_interrupted_by", "Interrupted by %1$@", actor)
            }
            return AgentStepPresentation(title: title, icon: "info.circle", detail: detail)
        }
    }

    /// Tool names → a label (`Read`, `Edit`, `Bash`, `Grep`, ...); unknown names as they are.
    static func toolLabel(_ name: String?) -> (title: String, icon: String) {
        let raw = name ?? ""
        let key = raw.lowercased().replacingOccurrences(of: "_", with: "")
        switch key {
        case "read", "readfile", "view", "notebookread":
            return (L10n.t("ios_agent_tool_read_file", "Read file"), "doc.text")
        case "edit", "multiedit", "write", "writefile", "editfile", "notebookedit", "applypatch", "strreplacebasededittool":
            return (L10n.t("ios_agent_tool_edit_file", "Edit file"), "pencil")
        case "bash", "shell", "runcommand", "exec", "execcommand", "localshell":
            return (L10n.t("ios_agent_tool_run_command", "Run command"), "terminal")
        case "grep", "glob", "search", "websearch", "find", "ls":
            return (L10n.t("ios_agent_tool_search", "Search"), "magnifyingglass")
        default:
            return (raw.isEmpty ? L10n.t("ios_activity_system_sender", "System") : raw, "wrench.adjustable")
        }
    }
}
