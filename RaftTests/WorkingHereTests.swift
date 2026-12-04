import Foundation
import Testing
@testable import Raft

@MainActor
struct WorkingHereTests {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func agent(_ id: String, _ name: String, activity: String = "working") -> AgentProfile {
        AgentProfile(id: id, name: name.lowercased(), displayName: name, avatarUrl: nil, runtime: "claude", activity: activity)
    }

    private func working(_ id: String, _ name: String, typing: Bool = false, at seconds: TimeInterval = 0) -> WorkingHereAgent {
        WorkingHereAgent(id: id, name: name, busySince: t0.addingTimeInterval(seconds), isTyping: typing)
    }

    private func list(
        members: [String],
        profiles: [AgentProfile],
        since: [String: Date],
        typing: [String] = []
    ) -> [WorkingHereAgent] {
        WorkingHere.agents(
            memberIds: members,
            profiles: Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0) }),
            isBusy: { AgentState.derive($0, machineOnline: nil).isBusy },
            busySince: since,
            typingIds: typing
        )
    }

    // MARK: Who counts

    @Test func countsOnlyLocalNormalBusyMembers() {
        var external = agent("a-ext", "Ext")
        external.external = true
        var bot = agent("a-bot", "Bot")
        bot.managedByAppInstallId = "app-1"
        var remote = agent("a-remote", "Remote")
        remote.profileProjection = "channel_summary"
        var deleted = agent("a-del", "Deleted")
        deleted.deletedAt = "2026-01-01T00:00:00Z"
        let idle = agent("a-idle", "Idle", activity: "online")
        let thinking = agent("a-think", "Thinker", activity: "thinking")
        let notMember = agent("a-out", "Outsider")
        let luke = agent("a-luke", "Luke")
        let profiles = [external, bot, remote, deleted, idle, thinking, notMember, luke]
        let since = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, t0) })
        let result = list(
            members: ["a-ext", "a-bot", "a-remote", "a-del", "a-idle", "a-think", "a-luke", "a-unknown"],
            profiles: profiles,
            since: since
        )
        #expect(result.map(\.id) == ["a-think", "a-luke"])
    }

    @Test func ordersByBusySinceAndTypingDoesNotReorder() {
        let profiles = [agent("a", "A"), agent("b", "B"), agent("c", "C"), agent("d", "D")]
        let since = ["a": t0.addingTimeInterval(30), "b": t0, "c": t0.addingTimeInterval(10)]
        let before = list(members: ["a", "b", "c", "d"], profiles: profiles, since: since)
        #expect(before.map(\.id) == ["b", "c", "a", "d"])
        let after = list(members: ["a", "b", "c", "d"], profiles: profiles, since: since, typing: ["a"])
        #expect(after.map(\.id) == ["b", "c", "a", "d"])
        #expect(after.map(\.isTyping) == [false, false, true, false])
    }

    // MARK: Summary

    @Test func summaryCases() {
        #expect(WorkingHere.summary([]) == nil)
        #expect(WorkingHere.summary([working("a", "Luke")]) == .working(count: 1))
        #expect(WorkingHere.summary([working("a", "Luke"), working("b", "Cindy")]) == .working(count: 2))
        let mixed = [working("a", "Luke"), working("b", "Cindy", typing: true), working("c", "Nova")]
        #expect(WorkingHere.summary(mixed) == .typingAndWorking(firstTyping: "Cindy", typingCount: 1, othersWorking: 2))
        let all = [working("a", "Luke", typing: true), working("b", "Cindy", typing: true)]
        let summary = WorkingHere.summary(all)
        #expect(summary == .typing(first: "Luke", count: 2))
        #expect(summary?.isAllTyping == true)
        #expect(WorkingHere.summary(mixed)?.isAllTyping == false)
    }

    @Test func displayKeepsThreeAvatarsAndOverflow() {
        let agents = (0..<5).map { working("a\($0)", "A\($0)", at: Double($0)) }
        let display = WorkingHereDisplay(agents: agents)
        #expect(display?.avatarIds == ["a0", "a1", "a2"])
        #expect(display?.overflow == 2)
        #expect(WorkingHereDisplay(agents: []) == nil)
        #expect(WorkingHereDisplay(agents: Array(agents.prefix(3)))?.overflow == 0)
        let compact = display?.compact
        #expect(compact?.avatarIds == ["a0"])
        #expect(compact?.overflow == 4)
        #expect(compact?.summary == display?.summary)
        let two = WorkingHereDisplay(agents: Array(agents.prefix(2)))?.compact
        #expect(two?.avatarIds == ["a0"])
        #expect(two?.overflow == 1)
    }

    // MARK: Copy (English from the catalog)

    private func text(_ summary: WorkingHereSummary, language: String = "en") -> (plain: String, bold: [String]) {
        let segments = WorkingHereCopy.segments(for: summary, language: language)
        return (WorkingHereCopy.plain(segments), segments.filter(\.emphasized).map(\.text))
    }

    @Test func englishCapsuleCopy() {
        #expect(text(.working(count: 1)).plain == "1 Agent working here")
        #expect(text(.working(count: 1)).bold == ["1 Agent"])
        #expect(text(.working(count: 3)).plain == "3 Agents working here")
        #expect(text(.working(count: 3)).bold == ["3 Agents"])
        #expect(text(.typing(first: "Cindy", count: 1)).plain == "Cindy is typing…")
        #expect(text(.typing(first: "Cindy", count: 1)).bold == ["Cindy"])
        #expect(text(.typing(first: "Cindy", count: 2)).plain == "Cindy & 1 more typing…")
        #expect(text(.typing(first: "Cindy", count: 2)).bold == ["Cindy & 1 more"])
        let one = text(.typingAndWorking(firstTyping: "Cindy", typingCount: 1, othersWorking: 1))
        #expect(one.plain == "Cindy is typing… · 1 other working")
        #expect(one.bold == ["Cindy"])
        let many = text(.typingAndWorking(firstTyping: "Cindy", typingCount: 3, othersWorking: 2))
        #expect(many.plain == "Cindy & 2 more typing… · 2 others working")
        #expect(many.bold == ["Cindy & 2 more"])
    }

    @Test func typingManyCountDependsOnLanguage() {
        #expect(WorkingHereStrings.typingManyCount(typingCount: 2, language: "en") == 1)
        #expect(WorkingHereStrings.typingManyCount(typingCount: 3, language: "en") == 2)
        #expect(WorkingHereStrings.typingManyCount(typingCount: 2, language: "zh-Hans") == 2)
        #expect(WorkingHereStrings.typingManyCount(typingCount: 3, language: "zh-Hans") == 3)
    }

    /// The zh-Hans catalog values, filled the way the capsule fills them.
    @Test func chineseCapsuleCopy() throws {
        let path = try #require(Bundle.main.path(forResource: "zh-Hans", ofType: "lproj"))
        let zh = try #require(Bundle(path: path))
        func value(_ key: String) -> String { zh.localizedString(forKey: key, value: nil, table: nil) }
        let locale = Locale(identifier: "zh-Hans")

        let manyTemplate = value("ios_channel_working_capsule_typing_many")
        #expect(manyTemplate == "%1$@ 等 %2$d 个正在输入…")
        let count = WorkingHereStrings.typingManyCount(typingCount: 2, language: "zh-Hans")
        let many = String(format: manyTemplate, locale: locale, "Cindy", count)
        #expect(many == "Cindy 等 2 个正在输入…")
        let manySegments = WorkingHereCopy.emphasized(many, anchor: "Cindy", number: count, unit: true)
        #expect(manySegments == [
            WorkingHereSegment(text: "Cindy 等 2 个", emphasized: true),
            WorkingHereSegment(text: "正在输入…", emphasized: false),
        ])

        let workingText = String(format: value("ios_channel_working_capsule_count"), locale: locale, 4)
        #expect(workingText == "4 个 Agent 正在这里工作")
        #expect(WorkingHereCopy.emphasized(workingText, anchor: "4", number: nil, unit: true) == [
            WorkingHereSegment(text: "4 个 Agent", emphasized: true),
            WorkingHereSegment(text: " 正在这里工作", emphasized: false),
        ])

        let typingOne = String(format: value("ios_channel_working_capsule_typing_one"), locale: locale, "Cindy")
        let others = String(format: value("ios_channel_working_capsule_others"), locale: locale, 2)
        let joined = WorkingHereCopy.fill(value("ios_channel_working_capsule_join"), [
            .segments(WorkingHereCopy.emphasized(typingOne, anchor: "Cindy", number: nil, unit: false)),
            .text(others),
        ])
        #expect(WorkingHereCopy.plain(joined) == "Cindy 正在输入… · 另外 2 个在工作")
        #expect(joined.filter(\.emphasized).map(\.text) == ["Cindy"])

        #expect(value("ios_channel_working_title") == "正在这里工作")
        #expect(value("ios_channel_working_empty_title") == "都做完了")
        #expect(String(format: value("ios_channel_working_row_a11y"), locale: locale, "Luke", "运行命令", "2分钟14秒") == "Luke，运行命令，已工作 2分钟14秒")
    }

    @Test func fillKeepsEmphasisAndOrder() {
        let segments = WorkingHereCopy.fill("%2$@ and %1$@ (%3$d%%)", [.text("A", emphasized: true), .text("B"), .number(5)])
        #expect(segments == [
            WorkingHereSegment(text: "B and ", emphasized: false),
            WorkingHereSegment(text: "A", emphasized: true),
            WorkingHereSegment(text: " (5%)", emphasized: false),
        ])
    }

    @Test func accessibilityStrings() {
        #expect(WorkingHereStrings.rowLabel(name: "Luke", action: "Running command…", elapsed: "2 minutes, 14 seconds")
            == "Luke, Running command, working for 2 minutes, 14 seconds")
        #expect(WorkingHereStrings.rowDoneLabel(name: "Luke") == "Luke, done")
        #expect(WorkingHereStrings.headerLabel(count: 3) == "Working here, 3")
        #expect(WorkingHereStrings.headerLabel(count: 0) == "Working here")
        #expect(WorkingHereStrings.rowHint == "Opens agent details")
        #expect(WorkingHereStrings.capsuleHint == "Shows Agents working here")
    }

    // MARK: Elapsed

    @Test func elapsedFormat() {
        #expect(WorkingHereFormat.elapsed(seconds: 0) == "0s")
        #expect(WorkingHereFormat.elapsed(seconds: 48.9) == "48s")
        #expect(WorkingHereFormat.elapsed(seconds: 134) == "2m 14s")
        #expect(WorkingHereFormat.elapsed(seconds: 60) == "1m 00s")
        #expect(WorkingHereFormat.elapsed(seconds: 3900) == "1h 05m")
        #expect(WorkingHereFormat.elapsed(seconds: -5) == "0s")
    }

    // MARK: Sheet rows

    @Test func rowsKeepFinishedAsDoneAndBringBackRestarted() {
        let live = [working("a", "Luke", at: 0), working("b", "Cindy", at: 10)]
        let first = WorkingHere.rows(previous: [], live: live, now: t0)
        #expect(first.map(\.id) == ["a", "b"])
        #expect(first.allSatisfy { !$0.isDone })

        let doneAt = t0.addingTimeInterval(60)
        let second = WorkingHere.rows(previous: first, live: [live[1]], now: doneAt)
        #expect(second.map(\.id) == ["a", "b"])
        #expect(second[0].isDone && second[0].doneAt == doneAt)
        #expect(!second[1].isDone)

        // Still done later: keeps its first done time.
        let third = WorkingHere.rows(previous: second, live: [live[1]], now: doneAt.addingTimeInterval(1))
        #expect(third[0].doneAt == doneAt)

        // Working again: back as working.
        let again = WorkingHere.rows(previous: third, live: live, now: doneAt.addingTimeInterval(1.5))
        #expect(again.allSatisfy { !$0.isDone })
        #expect(again.count == 2)
    }

    // MARK: Throttle

    @Test func throttleShowsAtOnceHoldsChangesAndDelaysHiding() async {
        let throttle = WorkingHereThrottle()
        var clock = ContinuousClock.now
        throttle.now = { clock }
        let one = WorkingHereDisplay(agents: [working("a", "Luke")])
        let two = WorkingHereDisplay(agents: [working("a", "Luke"), working("b", "Cindy")])

        throttle.submit(one)
        #expect(throttle.shown == one)

        // Within 650ms: held.
        clock = clock.advanced(by: .milliseconds(100))
        throttle.submit(two)
        #expect(throttle.shown == one)

        // Back to what is shown: nothing pending.
        throttle.submit(one)
        #expect(throttle.shown == one)

        // After the dwell: at once.
        clock = clock.advanced(by: .seconds(1))
        throttle.submit(two)
        #expect(throttle.shown == two)

        // Idle: not hidden at once.
        clock = clock.advanced(by: .seconds(1))
        throttle.submit(nil)
        #expect(throttle.shown == two)

        // Hidden after the idle delay.
        throttle.idleDelay = .milliseconds(10)
        throttle.submit(two)
        throttle.submit(nil)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(throttle.shown == nil)
    }
}
