import Foundation
import Testing
@testable import Raft

// The chat timeline's hot paths (the 0x8BADF00D watchdog kills in builds 3 and 4): date line ids
// without a formatter per call, timestamps parsed once, the timeline rebuilt only on new input.

struct TimelinePerfTests {
    @Test func dayKeyMatchesISO8601FullDate() throws {
        let zones = ["UTC", "Asia/Shanghai", "America/Los_Angeles", "Pacific/Kiritimati", "America/St_Johns"]
        let base = try #require(RaftDate.parse("2026-11-20T06:38:12.123Z"))
        for name in zones {
            let zone = try #require(TimeZone(identifier: name))
            for hours in stride(from: -48, through: 48, by: 7) {
                let date = base.addingTimeInterval(Double(hours) * 3600)
                let expected = ISO8601DateFormatter.string(from: date, timeZone: zone, formatOptions: [.withFullDate])
                #expect(ChatTimeline.dayKey(date, timeZone: zone) == expected)
            }
        }
    }

    @Test func dateLineIdsUseTheDayKey() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let messages = [
            makeMessage(messageJSON(id: "m1", seq: 1)),
            makeMessage(messageJSON(id: "m2", seq: 2)),
        ]
        let ids = ChatTimeline.entries(messages: messages, pending: [], currentUserId: "u-1", calendar: calendar)
            .map(\.id).filter { $0.hasPrefix("d:") }
        #expect(ids == ["d:2026-11-01", "d:2026-11-02"])
    }

    @Test func repeatedParsesReturnTheSameDates() throws {
        let texts = ["2026-11-20T06:38:12.123Z", "2026-11-20 06:38:12.123456+00", "2026-11-20 14:38:12.123+08:00", "yesterday"]
        let first = texts.map { RaftDate.parse($0) }
        let second = texts.map { RaftDate.parse($0) }
        #expect(first == second)
        #expect(first[0] != nil && first[0] == first[1] && first[1] == first[2])
        #expect(first[3] == nil)
        #expect(RaftDate.parse("") == nil)
        #expect(RaftDate.parse(nil) == nil)
    }

    @Test func parseCacheStaysBounded() {
        // Past the limit the cache empties and keeps answering correctly.
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let formatter = ISO8601DateFormatter()
        var wrong = 0
        for index in 0..<(RaftDate.cacheLimit + 10) {
            let date = start.addingTimeInterval(Double(index))
            if RaftDate.parse(formatter.string(from: date)) != date { wrong += 1 }
        }
        #expect(wrong == 0)
        #expect(RaftDate.parse(formatter.string(from: start)) == start)
    }

    @MainActor @Test func timelineMemoRebuildsOnlyOnNewInput() {
        let memo = TimelineMemo()
        let messages = [makeMessage(messageJSON(id: "m1", seq: 1)), makeMessage(messageJSON(id: "m2", seq: 2))]
        let first = memo.entries(messages: messages, pending: [], currentUserId: "u-1")
        let again = memo.entries(messages: messages, pending: [], currentUserId: "u-1")
        #expect(memo.builds == 1)
        #expect(first == again)
        #expect(first == ChatTimeline.entries(messages: messages, pending: [], currentUserId: "u-1"))

        let more = messages + [makeMessage(messageJSON(id: "m3", seq: 3))]
        let grown = memo.entries(messages: more, pending: [], currentUserId: "u-1")
        #expect(memo.builds == 2)
        #expect(grown.contains { $0.id == "m:m3" })

        _ = memo.entries(messages: more, pending: [], currentUserId: "u-2")
        #expect(memo.builds == 3)
    }
}
