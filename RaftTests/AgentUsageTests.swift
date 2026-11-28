import Foundation
import Testing
@testable import Raft

// MARK: Agent usage page (§19.3)

private let utc = AgentUsageFigures.utc
/// 2026-11-28 14:20 UTC (a Saturday).
private let now = utc.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 14, minute: 20))!

private func row(_ day: String, agent: String = "a1", model: String = "claude-sonnet", runtime: String = "claude",
                 input: Int? = 100, cacheRead: Int? = 1000, cacheWrite: Int? = 10, output: Int? = 50, reasoning: Int? = nil, turns: Int = 2) -> String {
    func n(_ value: Int?) -> String { value.map(String.init) ?? "null" }
    return #"{"day":"\#(day)","agent_id":"\#(agent)","runtime":"\#(runtime)","model":"\#(model)","input_new":\#(n(input)),"cache_read":\#(n(cacheRead)),"cache_write":\#(n(cacheWrite)),"output":\#(n(output)),"reasoning_output":\#(n(reasoning)),"turns":\#(turns)}"#
}

private func body(rows: [String], from: String = "2026-11-15", to: String = "2026-11-28", since: String? = "2026-10-01",
                  agent: String = #"{"agent_id":"a1","since":"2026-10-01","usage_reported":true,"computer_reports_usage":true,"runtime_reports_usage":true}"#,
                  context: String = #"[{"agent_id":"a1","context_used":124000,"context_window":200000,"at":"2026-11-28T10:00:00Z"}]"#) -> String {
    let sinceJSON = since.map { #""\#($0)""# } ?? "null"
    return #"{"from":"\#(from)","to":"\#(to)","as_of":"2026-11-28T14:20:00.000Z","since":\#(sinceJSON),"visible_agents":1,"agents":[\#(agent)],"rows":[\#(rows.joined(separator: ","))],"context":\#(context)}"#
}

private func report(_ json: String, agent: String = "a1") -> AgentUsageReport {
    AgentUsageReport.parse(Data(json.utf8), agentId: agent)!
}

struct AgentUsageReportTests {
    @Test func parsesRowsContextAndAgentFlags() {
        let parsed = report(body(rows: [row("2026-11-28"), row("2026-11-27", reasoning: 20), row("2026-11-27", agent: "a2")]))
        #expect(parsed.rows.count == 2)
        #expect(parsed.rows[1].counts.reasoning == 20)
        #expect(parsed.since == "2026-10-01")
        #expect(parsed.usageReported)
        #expect(parsed.unsupported == nil)
        #expect(parsed.contextUsed == 124_000 && parsed.contextWindow == 200_000)
        #expect(parsed.asOf != nil)
        #expect(parsed.to == "2026-11-28")
    }

    @Test func nullCountsStayUnknown() {
        let parsed = report(body(rows: [row("2026-11-28", cacheRead: nil, reasoning: nil)]))
        let counts = parsed.rows[0].counts
        #expect(counts.cacheRead == nil)
        #expect(counts.cacheHitRate == nil)
        #expect(counts.chartTokens(includeCacheReads: true) == 160)
        #expect(AgentUsageCounts().chartTokens(includeCacheReads: false) == nil)
        #expect(AgentUsageFormat.tokens(nil) == "—")
        #expect(AgentUsageFormat.percent(nil) == "—")
    }

    @Test func unsupportedReasonsFollowTheWeb() {
        func reason(_ agent: String) -> AgentUsageUnsupported? {
            report(body(rows: [], since: nil, agent: agent)).unsupported
        }
        #expect(reason(#"{"agent_id":"a1","since":null,"usage_reported":false,"computer_reports_usage":false,"runtime_reports_usage":true}"#) == .computerTooOld)
        #expect(reason(#"{"agent_id":"a1","since":null,"usage_reported":false,"computer_reports_usage":true,"runtime_reports_usage":false}"#) == .runtimeNoUsage)
        #expect(reason(#"{"agent_id":"a1","since":null,"usage_reported":false,"computer_reports_usage":true,"runtime_reports_usage":true}"#) == .notRun)
        #expect(reason(#"{"agent_id":"a1","since":null,"usage_reported":false,"computer_reports_usage":null,"runtime_reports_usage":true}"#) == .noComputer)
        // An older server that does not say: as before, "update".
        #expect(reason(#"{"agent_id":"a1","since":null,"usage_reported":false}"#) == .computerTooOld)
    }

    @Test func requestsTwiceTheRange() {
        let week = AgentUsageFigures.requestDays(.week, now: now)
        #expect(week.from == "2026-11-15" && week.to == "2026-11-28")
        let month = AgentUsageFigures.requestDays(.month, now: now)
        #expect(month.from == "2026-09-30" && month.to == "2026-11-28")
    }
}

struct AgentUsageFiguresTests {
    @Test func periodHeadlineExcludesCacheReadsAndComparesFullDays() {
        // Prior full days (Nov 16–21): 160 each; shown full days (Nov 22–27): 320 each; today 160.
        var rows = (16...21).map { row(String(format: "2026-11-%02d", $0)) }
        rows += (22...27).map { row(String(format: "2026-11-%02d", $0), input: 200, cacheWrite: 20, output: 100) }
        rows.append(row("2026-11-28"))
        let figures = AgentUsageFigures(report: report(body(rows: rows)), range: .week, selectedKey: nil, includeCacheReads: false, now: now)
        #expect(figures.days.count == 7)
        #expect(figures.days.first?.key == "2026-11-22")
        #expect(figures.days.last?.partial == true)
        #expect(figures.headline == Int64(320 * 6 + 160))
        #expect(figures.change == 1.0)
        #expect(figures.counts.turns == 14)
        #expect(!figures.isEmpty)
        let withCache = AgentUsageFigures(report: report(body(rows: rows)), range: .week, selectedKey: nil, includeCacheReads: true, now: now)
        #expect(withCache.headline == Int64((320 + 1000) * 6 + 1160))
    }

    @Test func noComparisonWithoutABase() {
        let rows = [row("2026-11-25")]
        let figures = AgentUsageFigures(report: report(body(rows: rows, since: "2026-11-25", agent: #"{"agent_id":"a1","since":"2026-11-25","usage_reported":true}"#)), range: .week, selectedKey: nil, includeCacheReads: false, now: now)
        #expect(figures.change == nil)
        #expect(figures.days.filter(\.noData).map(\.key) == ["2026-11-22", "2026-11-23", "2026-11-24"])
    }

    @Test func aPickedDayComparesWithAWeekEarlier() {
        let rows = [row("2026-11-18", input: 100, cacheWrite: 0, output: 0), row("2026-11-25", input: 150, cacheWrite: 0, output: 0)]
        let figures = AgentUsageFigures(report: report(body(rows: rows)), range: .week, selectedKey: "2026-11-25", includeCacheReads: false, now: now)
        #expect(figures.selected?.key == "2026-11-25")
        #expect(figures.headline == 150)
        #expect(figures.change == 0.5)
        #expect(figures.baseDay.map(AgentUsageFigures.key) == "2026-11-18")
        #expect(figures.counts.turns == 2)
        // Today, still running, is not compared.
        let today = AgentUsageFigures(report: report(body(rows: rows)), range: .week, selectedKey: "2026-11-28", includeCacheReads: false, now: now)
        #expect(today.change == nil)
    }

    @Test func emptyPeriodKnowsTheLastActiveDay() {
        let figures = AgentUsageFigures(report: report(body(rows: [row("2026-11-19")])), range: .week, selectedKey: nil, includeCacheReads: false, now: now)
        #expect(figures.isEmpty)
        #expect(figures.lastActiveDay.map(AgentUsageFigures.key) == "2026-11-19")
    }

    @Test func modelsBeyondFiveFoldIntoOther() {
        let rows = (1...7).map { index in row("2026-11-27", model: "m\(index)", input: index * 100, cacheWrite: 0, output: 0) }
        let figures = AgentUsageFigures(report: report(body(rows: rows)), range: .week, selectedKey: nil, includeCacheReads: false, now: now)
        #expect(figures.models.map(\.model) == ["m7", "m6", "m5", "m4", "m3", nil])
        #expect(figures.models.last?.tokens == 300)
        #expect(figures.models.first?.share == 700.0 / 2800.0)
    }

    @Test func cacheHitRatePerTurnAndFormats() {
        let counts = AgentUsageCounts(inputNew: 100, cacheRead: 300, cacheWrite: 100, output: 500, reasoning: 50, turns: 4)
        #expect(counts.cacheHitRate == 0.6)
        #expect(counts.total == 1000)
        #expect(counts.perTurn == 250)
        #expect(AgentUsageFormat.percent(0.004) == "<1%")
        #expect(AgentUsageFormat.percent(0.172) == "17%")
        #expect(AgentUsageFormat.changePercent(-0.124) == "12%")
        #expect(AgentUsageFormat.tokens(1_300_000) == "1.3M")
        #expect(AgentUsageFormat.tokens(2_000_000) == "2M")
        #expect(AgentUsageFormat.tokens(470_000) == "470K")
    }
}

@MainActor
struct AgentUsageModelTests {
    @Test func loadsTwiceTheRangeAndSwitchesWithoutLosingTheOther() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET servers/srv-1/agent-usage", .json(200, body(rows: [row("2026-11-27")])))
        let model = AgentUsageModel(agentId: "a1", range: .week, api: core.api, serverId: "srv-1")
        model.now = { now }
        await model.load()
        #expect(model.report != nil)
        let request = core.server.requests("GET servers/srv-1/agent-usage").first
        #expect(request?.query["from"] == "2026-11-15")
        #expect(request?.query["to"] == "2026-11-28")
        #expect(request?.query["agents"] == "a1")
        model.toggle("2026-11-27")
        #expect(model.selectedKey == "2026-11-27")
        model.toggle("2026-11-27")
        #expect(model.selectedKey == nil)
        model.toggle("2026-11-27")
        model.range = .month
        #expect(model.selectedKey == nil)
        #expect(model.phase == .idle)
        model.range = .week
        #expect(model.report != nil)
    }

    @Test func refusedOn404And403() async {
        for status in [404, 403] {
            let core = TestCore(session: sampleSession())
            core.server.on("GET servers/srv-1/agent-usage", .json(status, #"{"error":"no"}"#))
            let model = AgentUsageModel(agentId: "a1", range: .week, api: core.api, serverId: "srv-1")
            await model.load()
            #expect(model.isRefused)
        }
    }

    @Test func aSilentRefreshKeepsTheAnswerOnFailure() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET servers/srv-1/agent-usage", replies: [.json(200, body(rows: [row("2026-11-27")])), .json(500, #"{"error":"x"}"#)])
        let model = AgentUsageModel(agentId: "a1", range: .week, api: core.api, serverId: "srv-1")
        model.now = { now }
        await model.load()
        await model.load(silent: true)
        #expect(model.report != nil)
        await model.load()
        #expect(model.phase == .failed)
    }

    @Test func revokeHidesTheTodayRow() async {
        let core = TestCore(session: sampleSession())
        let store = AgentsStore(api: core.api, serverId: "srv-1", currentUserId: "u-1", preferences: .inMemory(readOnly: true))
        store.revokeUsage("a1")
        #expect(store.usage["a1"] == .unavailable)
    }
}
