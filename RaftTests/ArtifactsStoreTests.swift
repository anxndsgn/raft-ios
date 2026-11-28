import Foundation
import Testing
@testable import Raft

struct ArtifactsStoreTests {
    private static let utcCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }()

    private static var isoFormatter: ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }

    /// Fixed reference date: Thursday 2026-11-12 15:00:00 UTC.
    /// Monday of this week = 2026-11-09 00:00:00 UTC.
    /// Monday of last week = 2026-11-02 00:00:00 UTC.
    private static func makeDate(
        year: Int = 2026,
        month: Int = 11,
        day: Int,
        hour: Int = 12,
        minute: Int = 0
    ) -> Date {
        let comps = DateComponents(
            calendar: utcCalendar,
            timeZone: utcCalendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        )
        return comps.date!
    }

    private static func makeRow(
        id: String,
        title: String = "Doc",
        updatedAt: Date,
        openedAt: Date? = nil,
        settled: Bool = false,
        news: ArtifactDashboardNews = ArtifactDashboardNews()
    ) -> ArtifactDashboardRow {
        let actor = ArtifactActor(type: "user", id: "u_1", name: "remy", displayName: "Remy")
        let updatedStr = isoFormatter.string(from: updatedAt)
        let settledInfo = settled ? ArtifactSettled(by: actor, at: updatedStr, version: 1) : nil
        let card = ArtifactCard(
            id: id,
            url: "https://app.raft.build/artifacts/\(id)",
            title: title,
            kind: .markdown,
            version: 1,
            author: actor,
            createdAt: updatedStr,
            updatedAt: updatedStr,
            home: ArtifactHome(kind: .server),
            settled: settledInfo,
            settledKeyPresent: true
        )
        return ArtifactDashboardRow(
            card: card,
            openedAt: openedAt.map { isoFormatter.string(from: $0) },
            news: news
        )
    }

    // MARK: - Settled Filter

    @Test func unsettledFilterKeepsMentionedAndNewCommentSettledRows() {
        let now = Self.makeDate(day: 12, hour: 15)
        let active = Self.makeRow(id: "pt_active", updatedAt: Self.makeDate(day: 12, hour: 14))
        let settledPlain = Self.makeRow(id: "pt_settled_plain", updatedAt: Self.makeDate(day: 12, hour: 13), settled: true)
        let settledMention = Self.makeRow(
            id: "pt_settled_mention",
            updatedAt: Self.makeDate(day: 12, hour: 12),
            settled: true,
            news: ArtifactDashboardNews(mentions: 1)
        )
        let settledComments = Self.makeRow(
            id: "pt_settled_comments",
            updatedAt: Self.makeDate(day: 12, hour: 11),
            settled: true,
            news: ArtifactDashboardNews(comments: 2)
        )
        let settledVersionOnly = Self.makeRow(
            id: "pt_settled_version",
            updatedAt: Self.makeDate(day: 12, hour: 10),
            settled: true,
            news: ArtifactDashboardNews(versions: 1)
        )

        let result = ArtifactsHomeGrouping.group(
            rows: [active, settledPlain, settledMention, settledComments, settledVersionOnly],
            viewMode: .list,
            searchText: "",
            statusFilter: .unsettled,
            settledEnabled: true,
            relevantOnly: false,
            sort: .updated,
            now: now,
            calendar: Self.utcCalendar
        )

        #expect(result.effectiveStatus == .unsettled)
        #expect(result.hiddenSettledCount == 2) // settledPlain + settledVersionOnly
        #expect(result.dimmedSettledCount == 0)
        #expect(result.forYou.map(\.id) == ["pt_settled_mention", "pt_settled_comments"])
        #expect(result.forYou.allSatisfy { !$0.isDimmed })
        let remainingIds = result.dateGroups.flatMap { $0.rows.map(\.id) }
        #expect(remainingIds == ["pt_active"])
    }

    @Test func allFilterDimsSettledRowsWhenEnabled() {
        let now = Self.makeDate(day: 12, hour: 15)
        let active = Self.makeRow(id: "pt_1", updatedAt: Self.makeDate(day: 12, hour: 14), settled: false)
        let settled = Self.makeRow(id: "pt_2", updatedAt: Self.makeDate(day: 12, hour: 13), settled: true)

        let result = ArtifactsHomeGrouping.group(
            rows: [active, settled],
            viewMode: .list,
            searchText: "",
            statusFilter: .all,
            settledEnabled: true,
            relevantOnly: false,
            sort: .updated,
            now: now,
            calendar: Self.utcCalendar
        )

        #expect(result.effectiveStatus == .all)
        #expect(result.hiddenSettledCount == 0)
        #expect(result.dimmedSettledCount == 1)
        let allRows = result.dateGroups.flatMap(\.rows)
        #expect(allRows.count == 2)
        #expect(allRows.first(where: { $0.id == "pt_1" })?.isDimmed == false)
        #expect(allRows.first(where: { $0.id == "pt_2" })?.isDimmed == true)
    }

    @Test func settledFilterKeepsOnlySettledRows() {
        let now = Self.makeDate(day: 12, hour: 15)
        let active = Self.makeRow(id: "pt_1", updatedAt: Self.makeDate(day: 12, hour: 14), settled: false)
        let settled = Self.makeRow(id: "pt_2", updatedAt: Self.makeDate(day: 12, hour: 13), settled: true)

        let result = ArtifactsHomeGrouping.group(
            rows: [active, settled],
            viewMode: .list,
            searchText: "",
            statusFilter: .settled,
            settledEnabled: true,
            relevantOnly: false,
            sort: .updated,
            now: now,
            calendar: Self.utcCalendar
        )

        #expect(result.effectiveStatus == .settled)
        let allRows = result.dateGroups.flatMap(\.rows)
        #expect(allRows.map(\.id) == ["pt_2"])
        #expect(allRows.allSatisfy { !$0.isDimmed })
    }

    @Test func settledDisabledForcesEffectiveStatusAllWithoutDimming() {
        let now = Self.makeDate(day: 12, hour: 15)
        let active = Self.makeRow(id: "pt_1", updatedAt: Self.makeDate(day: 12, hour: 14), settled: false)
        let settled = Self.makeRow(id: "pt_2", updatedAt: Self.makeDate(day: 12, hour: 13), settled: true)

        let result = ArtifactsHomeGrouping.group(
            rows: [active, settled],
            viewMode: .list,
            searchText: "",
            statusFilter: .unsettled,
            settledEnabled: false,
            relevantOnly: false,
            sort: .updated,
            now: now,
            calendar: Self.utcCalendar
        )

        #expect(result.effectiveStatus == .all)
        #expect(result.hiddenSettledCount == 0)
        #expect(result.dimmedSettledCount == 0)
        let allRows = result.dateGroups.flatMap(\.rows)
        #expect(allRows.map(\.id) == ["pt_1", "pt_2"])
        #expect(allRows.allSatisfy { !$0.isDimmed })
    }

    // MARK: - For You Extraction

    @Test func forYouExtractsNewsRowsWithoutDuplicationInDateGroups() {
        let now = Self.makeDate(day: 12, hour: 15)
        let mentioned = Self.makeRow(id: "pt_mention", updatedAt: Self.makeDate(day: 12, hour: 14), news: ArtifactDashboardNews(mentions: 1))
        let newVersion = Self.makeRow(id: "pt_ver", updatedAt: Self.makeDate(day: 12, hour: 13), news: ArtifactDashboardNews(versions: 1))
        let plain = Self.makeRow(id: "pt_plain", updatedAt: Self.makeDate(day: 12, hour: 12))

        let result = ArtifactsHomeGrouping.group(
            rows: [mentioned, newVersion, plain],
            viewMode: .grid,
            searchText: "",
            statusFilter: .unsettled,
            settledEnabled: true,
            relevantOnly: false,
            sort: .updated,
            now: now,
            calendar: Self.utcCalendar
        )

        #expect(result.forYou.map(\.id) == ["pt_mention", "pt_ver"])
        let groupIds = Set(result.dateGroups.flatMap { $0.rows.map(\.id) })
        #expect(groupIds == ["pt_plain"])
        #expect(groupIds.isDisjoint(with: Set(result.forYou.map(\.id))))

        // When relevantOnly is true, forYou is suppressed and all rows appear in dateGroups
        let relevantResult = ArtifactsHomeGrouping.group(
            rows: [mentioned, newVersion, plain],
            viewMode: .grid,
            searchText: "",
            statusFilter: .unsettled,
            settledEnabled: true,
            relevantOnly: true,
            sort: .opened,
            now: now,
            calendar: Self.utcCalendar
        )
        #expect(relevantResult.forYou.isEmpty)
        #expect(relevantResult.dateGroups.flatMap { $0.rows.map(\.id) } == ["pt_mention", "pt_ver", "pt_plain"])
    }

    // MARK: - Search Mode

    @Test func searchModeProducesFlatListWithSettledFilterApplied() {
        let now = Self.makeDate(day: 12, hour: 15)
        let withNews = Self.makeRow(id: "pt_1", title: "Q4 Plan", updatedAt: Self.makeDate(day: 12, hour: 14), news: ArtifactDashboardNews(mentions: 1))
        let settledHidden = Self.makeRow(id: "pt_2", title: "Q4 Archive", updatedAt: Self.makeDate(day: 10, hour: 10), settled: true)
        let plain = Self.makeRow(id: "pt_3", title: "Q4 Notes", updatedAt: Self.makeDate(day: 9, hour: 10))

        let result = ArtifactsHomeGrouping.group(
            rows: [withNews, settledHidden, plain],
            viewMode: .grid,
            searchText: "  Q4  ",
            statusFilter: .unsettled,
            settledEnabled: true,
            relevantOnly: false,
            sort: .opened,
            now: now,
            calendar: Self.utcCalendar
        )

        #expect(result.isSearchMode == true)
        #expect(result.forYou.isEmpty)
        #expect(result.dateGroups.isEmpty)
        #expect(result.searchResults.map(\.id) == ["pt_1", "pt_3"])
        #expect(result.hiddenSettledCount == 1)
    }

    // MARK: - Grid Mode Monday Weeks & Adaptive Split

    @Test func gridModeUsesMondayWeeksBelowThreshold() {
        // Thursday 2026-11-12: this week = Mon Nov 9..Thu Nov 12, last week = Mon Nov 2..Sun Nov 8, earlier < Nov 2
        let now = Self.makeDate(day: 12, hour: 15)
        let monThisWeek = Self.makeRow(id: "pt_mon_this", updatedAt: Self.makeDate(day: 9, hour: 8))
        let sunLastWeek = Self.makeRow(id: "pt_sun_last", updatedAt: Self.makeDate(day: 8, hour: 23))
        let monLastWeek = Self.makeRow(id: "pt_mon_last", updatedAt: Self.makeDate(day: 2, hour: 0))
        let sunTwoWeeksAgo = Self.makeRow(id: "pt_earlier", updatedAt: Self.makeDate(day: 1, hour: 23))

        let result = ArtifactsHomeGrouping.group(
            rows: [sunTwoWeeksAgo, monLastWeek, monThisWeek, sunLastWeek],
            viewMode: .grid,
            searchText: "",
            statusFilter: .all,
            settledEnabled: false,
            relevantOnly: false,
            sort: .updated,
            now: now,
            calendar: Self.utcCalendar
        )

        #expect(result.dateGroups.map(\.kind) == [.thisWeek, .lastWeek, .earlier])
        #expect(result.dateGroups[0].rows.map(\.id) == ["pt_mon_this"])
        #expect(result.dateGroups[1].rows.map(\.id) == ["pt_sun_last", "pt_mon_last"])
        #expect(result.dateGroups[2].rows.map(\.id) == ["pt_earlier"])
    }

    @Test func gridModeAdaptivelySplitsWeekIntoDaysAtEightOrMoreItems() {
        // Thursday 2026-11-12: put 8 items in thisWeek across Today (12), Yesterday (11), Tuesday (10),
        // and 2 items in lastWeek (should stay as .lastWeek).
        let now = Self.makeDate(day: 12, hour: 15)
        var rows: [ArtifactDashboardRow] = [
            Self.makeRow(id: "pt_t1", updatedAt: Self.makeDate(day: 12, hour: 14)),
            Self.makeRow(id: "pt_t2", updatedAt: Self.makeDate(day: 12, hour: 13)),
            Self.makeRow(id: "pt_t3", updatedAt: Self.makeDate(day: 12, hour: 12)),
            Self.makeRow(id: "pt_y1", updatedAt: Self.makeDate(day: 11, hour: 16)),
            Self.makeRow(id: "pt_y2", updatedAt: Self.makeDate(day: 11, hour: 15)),
            Self.makeRow(id: "pt_y3", updatedAt: Self.makeDate(day: 11, hour: 14)),
            Self.makeRow(id: "pt_w1", updatedAt: Self.makeDate(day: 10, hour: 11)),
            Self.makeRow(id: "pt_w2", updatedAt: Self.makeDate(day: 10, hour: 10)),
            // Last week (only 2 items -> stays grouped as .lastWeek)
            Self.makeRow(id: "pt_lw1", updatedAt: Self.makeDate(day: 7, hour: 12)),
            Self.makeRow(id: "pt_lw2", updatedAt: Self.makeDate(day: 5, hour: 12)),
        ]
        // Shuffle order to verify sorting newest-first
        rows.reverse()

        let result = ArtifactsHomeGrouping.group(
            rows: rows,
            viewMode: .grid,
            searchText: "",
            statusFilter: .all,
            settledEnabled: false,
            relevantOnly: false,
            sort: .updated,
            now: now,
            calendar: Self.utcCalendar
        )

        let tueStart = Self.utcCalendar.startOfDay(for: Self.makeDate(day: 10, hour: 10))
        #expect(result.dateGroups.map(\.kind) == [.today, .yesterday, .weekdayDate(tueStart), .lastWeek])
        #expect(result.dateGroups[0].rows.map(\.id) == ["pt_t1", "pt_t2", "pt_t3"])
        #expect(result.dateGroups[1].rows.map(\.id) == ["pt_y1", "pt_y2", "pt_y3"])
        #expect(result.dateGroups[2].rows.map(\.id) == ["pt_w1", "pt_w2"])
        #expect(result.dateGroups[3].rows.map(\.id) == ["pt_lw1", "pt_lw2"])
    }

    // MARK: - List Mode Calendar Day Grouping & Sort Date

    @Test func listModeGroupsByLocalCalendarDayAndUsesOpenedAtForOpenedSort() {
        let now = Self.makeDate(day: 12, hour: 15)
        // Updated 10 days ago, but opened today -> should land in Today when sort == .opened
        let openedToday = Self.makeRow(
            id: "pt_opened_today",
            updatedAt: Self.makeDate(day: 2, hour: 10),
            openedAt: Self.makeDate(day: 12, hour: 14)
        )
        let yesterday = Self.makeRow(id: "pt_yesterday", updatedAt: Self.makeDate(day: 11, hour: 18))
        let threeDaysAgo = Self.makeRow(id: "pt_three_days", updatedAt: Self.makeDate(day: 9, hour: 10))
        let earlier = Self.makeRow(id: "pt_earlier", updatedAt: Self.makeDate(day: 1, hour: 10))

        let result = ArtifactsHomeGrouping.group(
            rows: [earlier, threeDaysAgo, yesterday, openedToday],
            viewMode: .list,
            searchText: "",
            statusFilter: .all,
            settledEnabled: false,
            relevantOnly: false,
            sort: .opened,
            now: now,
            calendar: Self.utcCalendar
        )

        let nov9Start = Self.utcCalendar.startOfDay(for: Self.makeDate(day: 9, hour: 10))
        #expect(result.dateGroups.map(\.kind) == [.today, .yesterday, .weekdayDate(nov9Start), .earlier])
        #expect(result.dateGroups[0].rows.map(\.id) == ["pt_opened_today"])
        #expect(result.dateGroups[1].rows.map(\.id) == ["pt_yesterday"])
        #expect(result.dateGroups[2].rows.map(\.id) == ["pt_three_days"])
        #expect(result.dateGroups[3].rows.map(\.id) == ["pt_earlier"])
    }
}
