import Foundation

// Agent usage page (§19.3): `GET servers/{id}/agent-usage?from=&to=&agents=` read for one agent
// over a range of UTC days, and the figures the page draws from it. Shapes follow
// `@botiverse/raft-shared` `AgentUsageResponse` (snake_case; camelCase accepted too). A count is
// nil when no turn reported it: shown as "—" and left out of sums, never taken as 0.

/// Token counts of some rows. `reasoning` is part of `output`, never added to it.
struct AgentUsageCounts: Hashable, Sendable {
    var inputNew: Int64?
    var cacheRead: Int64?
    var cacheWrite: Int64?
    var output: Int64?
    var reasoning: Int64?
    var turns: Int = 0

    static let zero = AgentUsageCounts()

    private static func add(_ a: Int64?, _ b: Int64?) -> Int64? {
        switch (a, b) {
        case (nil, nil): nil
        default: (a ?? 0) + (b ?? 0)
        }
    }

    static func + (lhs: AgentUsageCounts, rhs: AgentUsageCounts) -> AgentUsageCounts {
        AgentUsageCounts(
            inputNew: add(lhs.inputNew, rhs.inputNew),
            cacheRead: add(lhs.cacheRead, rhs.cacheRead),
            cacheWrite: add(lhs.cacheWrite, rhs.cacheWrite),
            output: add(lhs.output, rhs.output),
            reasoning: add(lhs.reasoning, rhs.reasoning),
            turns: lhs.turns + rhs.turns
        )
    }

    /// What the bars and the big number count: new input + cache write + output, plus cache
    /// reads when asked (§19.3.5); nil when none of those is reported.
    func chartTokens(includeCacheReads: Bool) -> Int64? {
        var parts = [inputNew, cacheWrite, output]
        if includeCacheReads { parts.append(cacheRead) }
        return parts.reduce(nil, Self.add)
    }

    /// Every kind (the Token types card's total; reasoning is inside output).
    var total: Int64? { [inputNew, cacheWrite, cacheRead, output].reduce(nil, Self.add) }

    /// Cache reads as a share of all input; nil when not reported or no input.
    var cacheHitRate: Double? {
        guard let cacheRead else { return nil }
        let input = (inputNew ?? 0) + (cacheWrite ?? 0) + cacheRead
        return input > 0 ? Double(cacheRead) / Double(input) : nil
    }

    var perTurn: Int64? {
        guard let total, turns > 0 else { return nil }
        return Int64((Double(total) / Double(turns)).rounded())
    }
}

/// One `rows[]` entry: one agent, UTC day and model.
struct AgentUsageDayRow: Hashable, Sendable {
    var day: String
    var runtime: String?
    var model: String
    var counts: AgentUsageCounts
}

/// Why an agent shows no usage at all (web `UsageUnreportedReason`).
enum AgentUsageUnsupported: Equatable, Sendable {
    /// Its Computer is too old to report (also an older server that does not say).
    case computerTooOld
    /// Its runtime never reports token counts.
    case runtimeNoUsage
    /// Reports, but has not finished a turn yet.
    case notRun
    /// Runs on no Computer (hosted, external, removed).
    case noComputer
}

/// The server's answer for one agent over `from...to`.
struct AgentUsageReport: Hashable, Sendable {
    var from: String
    var to: String
    var asOf: Date?
    /// First UTC day with usage for this agent (or the server, whichever is later).
    var since: String?
    var usageReported: Bool
    var computerReportsUsage: Bool??
    var runtimeReportsUsage: Bool?
    var rows: [AgentUsageDayRow]
    var contextUsed: Int64?
    var contextWindow: Int64?

    static func parse(_ data: Data, agentId: String) -> AgentUsageReport? {
        guard let root = JSONValue.parse(data), root.objectValue != nil else { return nil }
        return parse(root, agentId: agentId)
    }

    static func parse(_ root: JSONValue, agentId: String) -> AgentUsageReport {
        func field(_ object: JSONValue, _ names: String...) -> JSONValue? {
            for name in names { if let value = object[name] { return value } }
            return nil
        }
        func count(_ object: JSONValue, _ names: String...) -> Int64? {
            for name in names { if let value = object[name], !value.isNull { return value.int64Value } }
            return nil
        }
        func id(_ object: JSONValue) -> String? { field(object, "agent_id", "agentId")?.stringValue }

        let agent = root["agents"]?.arrayValue?.first { id($0) == agentId }
        let serverSince = root["since"]?.stringValue
        let agentSince = agent.flatMap { field($0, "since")?.stringValue }
        let since = [serverSince, agentSince].compactMap { $0 }.max()
        var computer: Bool?? = nil
        if let agent, let value = field(agent, "computer_reports_usage", "computerReportsUsage") {
            if value.isNull {
                computer = .some(nil)
            } else if let reports = value.boolValue {
                computer = .some(reports)
            }
        }
        let rows: [AgentUsageDayRow] = (root["rows"]?.arrayValue ?? []).compactMap { row in
            guard id(row) == agentId, let day = field(row, "day")?.stringValue else { return nil }
            let counts = AgentUsageCounts(
                inputNew: count(row, "input_new", "inputNew"),
                cacheRead: count(row, "cache_read", "cacheRead"),
                cacheWrite: count(row, "cache_write", "cacheWrite"),
                output: count(row, "output"),
                reasoning: count(row, "reasoning_output", "reasoningOutput"),
                turns: Int(count(row, "turns") ?? 0)
            )
            return AgentUsageDayRow(day: String(day.prefix(10)), runtime: field(row, "runtime")?.stringValue, model: field(row, "model")?.stringValue ?? "", counts: counts)
        }
        let reading = (root["context"]?.arrayValue ?? []).filter { id($0) == agentId }.max {
            (RaftDate.parse(field($0, "at")?.stringValue) ?? .distantPast) < (RaftDate.parse(field($1, "at")?.stringValue) ?? .distantPast)
        }
        return AgentUsageReport(
            from: field(root, "from")?.stringValue ?? "",
            to: field(root, "to")?.stringValue ?? "",
            asOf: RaftDate.parse(field(root, "as_of", "asOf")?.stringValue),
            since: since,
            usageReported: agent.flatMap { field($0, "usage_reported", "usageReported")?.boolValue } ?? (!rows.isEmpty || agentSince != nil),
            computerReportsUsage: computer,
            runtimeReportsUsage: agent.flatMap { field($0, "runtime_reports_usage", "runtimeReportsUsage")?.boolValue },
            rows: rows,
            contextUsed: reading.flatMap { count($0, "context_used", "contextUsed") },
            contextWindow: reading.flatMap { count($0, "context_window", "contextWindow") }
        )
    }

    /// Set when no turn of the agent has ever reported usage (web `usageUnreportedReason`).
    var unsupported: AgentUsageUnsupported? {
        guard !usageReported else { return nil }
        if runtimeReportsUsage == false { return .runtimeNoUsage }
        switch computerReportsUsage {
        case .some(.some(false)): return .computerTooOld
        case .some(.some(true)): return .notRun
        case .some(.none): return .noComputer
        case .none: return .computerTooOld
        }
    }
}

// MARK: Figures

/// 7 or 30 days (§19.3.3, stored as `usageRange`).
enum AgentUsageRange: Int, CaseIterable, Sendable, Identifiable {
    case week = 7
    case month = 30

    var id: Int { rawValue }
    var days: Int { rawValue }
}

/// One bar.
struct AgentUsageDay: Identifiable, Hashable, Sendable {
    /// `YYYY-MM-DD` (UTC).
    var key: String
    /// Midnight UTC of the day.
    var date: Date
    var counts: AgentUsageCounts
    /// Today, still in progress.
    var partial: Bool
    /// Before usage was recorded: no bar.
    var noData: Bool

    var id: String { key }
}

/// One Models row (top five, then Other).
struct AgentUsageModelShare: Identifiable, Hashable, Sendable {
    /// The model as the runtime names it; nil for Other.
    var model: String?
    var runtime: String?
    var tokens: Int64?
    var share: Double?
    var id: String { "\(runtime ?? "")\u{0}\(model ?? "\u{1}other")" }
}

/// What the page draws for a range, a picked day and the cache switch: a pure function of the
/// report, so it is tested without the view.
struct AgentUsageFigures: Equatable, Sendable {
    var range: AgentUsageRange
    var days: [AgentUsageDay]
    var selected: AgentUsageDay?
    /// The period's (or the picked day's) counts.
    var counts: AgentUsageCounts
    /// The big number.
    var headline: Int64?
    /// The change against the period before (or the same weekday a week earlier); nil when
    /// there is nothing to compare with (base 0 or missing, or today picked).
    var change: Double?
    /// The day the picked day is compared with.
    var baseDay: Date?
    var models: [AgentUsageModelShare]
    /// No usage at all in the shown period (the empty state).
    var isEmpty: Bool
    /// The last day with usage in the whole answer, for "hasn't taken a turn since".
    var lastActiveDay: Date?

    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    static func key(_ date: Date) -> String {
        let parts = utc.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func date(_ key: String) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return utc.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// The UTC days asked for: twice the range, ending today (§19.3.5: the first half compares).
    static func requestDays(_ range: AgentUsageRange, now: Date) -> (from: String, to: String) {
        let today = utc.startOfDay(for: now)
        let first = utc.date(byAdding: .day, value: -(2 * range.days - 1), to: today) ?? today
        return (key(first), key(today))
    }

    init(report: AgentUsageReport, range: AgentUsageRange, selectedKey: String?, includeCacheReads: Bool, now: Date) {
        let calendar = Self.utc
        let todayDate = calendar.startOfDay(for: Self.date(report.to) ?? now)
        let todayKey = Self.key(todayDate)
        var byDay: [String: AgentUsageCounts] = [:]
        for row in report.rows { byDay[row.day, default: .zero] = byDay[row.day, default: .zero] + row.counts }
        func day(_ offset: Int) -> AgentUsageDay {
            let date = calendar.date(byAdding: .day, value: -offset, to: todayDate) ?? todayDate
            let key = Self.key(date)
            let noData = report.since.map { key < $0 } ?? (byDay[key] == nil)
            return AgentUsageDay(key: key, date: date, counts: byDay[key] ?? .zero, partial: key == todayKey, noData: noData && byDay[key] == nil)
        }
        self.range = range
        let days = (0..<range.days).reversed().map(day)
        self.days = days
        let prior = (range.days..<(2 * range.days)).reversed().map(day)
        let selected = selectedKey.flatMap { key in days.first { $0.key == key } }
        self.selected = selected
        let tokens: (AgentUsageCounts) -> Int64? = { $0.chartTokens(includeCacheReads: includeCacheReads) }
        isEmpty = days.allSatisfy { ($0.counts.chartTokens(includeCacheReads: true) ?? 0) == 0 && $0.counts.turns == 0 }
        lastActiveDay = byDay.filter { ($0.value.chartTokens(includeCacheReads: true) ?? 0) > 0 || $0.value.turns > 0 }.keys.max().flatMap(Self.date)

        let scopeKeys: Set<String>
        if let selected {
            counts = selected.counts
            headline = tokens(selected.counts)
            scopeKeys = [selected.key]
            let base = calendar.date(byAdding: .day, value: -7, to: selected.date)
            baseDay = base
            if !selected.partial, let base, let baseCounts = (days + prior).first(where: { $0.date == base }), !baseCounts.noData {
                change = Self.change(tokens(selected.counts), tokens(baseCounts.counts))
            } else {
                change = nil
            }
        } else {
            counts = days.reduce(.zero) { $0 + $1.counts }
            headline = tokens(counts)
            scopeKeys = Set(days.map(\.key))
            baseDay = nil
            // Like with like (web): the shown period's full days against as many days before them.
            let full = days.filter { !$0.partial }
            let all = prior + days
            let before = Array(all[(range.days - full.count)..<range.days])
            let compared = full.reduce(AgentUsageCounts.zero) { $0 + $1.counts }
            let base = before.reduce(AgentUsageCounts.zero) { $0 + $1.counts }
            change = before.allSatisfy(\.noData) ? nil : Self.change(tokens(compared), tokens(base))
        }

        var byModel: [String: (runtime: String?, model: String, counts: AgentUsageCounts)] = [:]
        for row in report.rows where scopeKeys.contains(row.day) {
            let key = "\(row.runtime ?? "")\u{0}\(row.model)"
            let held = byModel[key]?.counts ?? .zero
            byModel[key] = (row.runtime, row.model, held + row.counts)
        }
        let sorted = byModel.values
            .map { (runtime: $0.runtime, model: $0.model, tokens: tokens($0.counts)) }
            .sorted { ($0.tokens ?? 0) != ($1.tokens ?? 0) ? ($0.tokens ?? 0) > ($1.tokens ?? 0) : $0.model < $1.model }
        let sum = sorted.reduce(Int64(0)) { $0 + ($1.tokens ?? 0) }
        func share(_ value: Int64?) -> Double? {
            guard let value, sum > 0 else { return nil }
            return Double(value) / Double(sum)
        }
        var models = sorted.prefix(5).map { AgentUsageModelShare(model: $0.model, runtime: $0.runtime, tokens: $0.tokens, share: share($0.tokens)) }
        if sorted.count > 5 {
            let rest = sorted.dropFirst(5)
            let restTokens: Int64? = rest.contains { $0.tokens != nil } ? rest.reduce(Int64(0)) { $0 + ($1.tokens ?? 0) } : nil
            models.append(AgentUsageModelShare(model: nil, runtime: nil, tokens: restTokens, share: share(restTokens)))
        }
        self.models = models
    }

    /// `now / base − 1`; nil when the base is 0 or missing.
    static func change(_ now: Int64?, _ base: Int64?) -> Double? {
        guard let now, let base, base > 0 else { return nil }
        return Double(now) / Double(base) - 1
    }
}

// MARK: Formatting (§19.3.4)

enum AgentUsageFormat {
    /// `1.3M`, `470K`, `2M`; "—" when not reported.
    static func tokens(_ value: Int64?) -> String {
        guard let value else { return "—" }
        return AgentNumbers.compact(value)
    }

    /// Whole percent, `<1%` under one, "—" when unknown.
    static func percent(_ share: Double?) -> String {
        guard let share, share.isFinite else { return "—" }
        if share > 0, share < 0.005 { return "<1%" }
        return "\(Int((share * 100).rounded()))%"
    }

    /// The change label's number: whole percent, no sign (the arrow says the direction).
    static func changePercent(_ change: Double) -> String {
        let value = Int((abs(change) * 100).rounded())
        return "\(value)%"
    }
}
