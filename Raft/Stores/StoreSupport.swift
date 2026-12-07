import Foundation
import os
import Observation

/// App preferences that change what the app writes to the server.
@MainActor
@Observable
final class AppPreferences {
    private static let readOnlyKey = "raft.readOnly"

    /// No sends, reactions, thread creation or read receipts reach the server. DEBUG builds start
    /// read-only (they run against real accounts while the UI is built); Release is never read-only.
    var readOnly: Bool {
        didSet { defaults.set(readOnly, forKey: Self.readOnlyKey) }
    }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        #if DEBUG
        // `RAFT_WRITES=1` at launch turns writes on (live end-to-end runs on a test account).
        if ProcessInfo.processInfo.environment["RAFT_WRITES"] == "1" {
            defaults.set(false, forKey: Self.readOnlyKey)
        }
        readOnly = defaults.object(forKey: Self.readOnlyKey) as? Bool ?? true
        #elseif RAFT_PERF
        // Scroll benchmark builds (Release + RAFT_PERF) run on real accounts: never write.
        readOnly = true
        #else
        readOnly = false
        #endif
    }

    /// A preferences object that writes nowhere (tests, previews).
    static func inMemory(readOnly: Bool) -> AppPreferences {
        let suite = "raft.preferences.\(UUID().uuidString)"
        let prefs = AppPreferences(defaults: UserDefaults(suiteName: suite) ?? .standard)
        prefs.readOnly = readOnly
        return prefs
    }
}

enum StoreError: Error, Equatable, LocalizedError {
    /// A write was asked for while `AppPreferences.readOnly` is on.
    case readOnly
    case notReady

    var errorDescription: String? {
        switch self {
        case .readOnly: "Read-only mode is on: nothing is sent to the server."
        case .notReady: "Not ready yet."
        }
    }
}

enum ErrorText {
    /// A line for the screen. Never includes request bodies or tokens (APIError carries neither).
    static func describe(_ error: Error) -> String {
        if let error = error as? APIError {
            if case .http(_, let body, _) = error, let keys = body?.keys, !keys.isEmpty {
                return "\(error.localizedDescription) [keys: \(keys.joined(separator: ","))]"
            }
            return error.localizedDescription
        }
        if let error = error as? LocalizedError, let text = error.errorDescription { return text }
        return String(describing: type(of: error))
    }
}

enum RaftDate {
    // ISO8601DateFormatter is thread-safe once configured.
    nonisolated(unsafe) private static let withFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    nonisolated(unsafe) private static let plain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    /// Parsed once per text: chat timelines and rows ask for the same `createdAt` over and over
    /// (ICU parsing was the main thread's work in the 0x8BADF00D watchdog kills). Unparseable
    /// text is remembered too. Bounded: emptied when it passes `cacheLimit` entries.
    private static let cache = OSAllocatedUnfairLock(initialState: [String: ParsedDate]())
    static let cacheLimit = 20_000

    private struct ParsedDate: Sendable {
        let date: Date?
    }

    static func parse(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        if let hit = cache.withLock({ $0[text] }) { return hit.date }
        let date = parseUncached(text)
        cache.withLock { cache in
            if cache.count >= cacheLimit { cache.removeAll(keepingCapacity: true) }
            cache[text] = ParsedDate(date: date)
        }
        return date
    }

    /// Parses either an ISO 8601 string or a Unix epoch timestamp (milliseconds or seconds) from JSON.
    static func parseTimestamp(_ value: JSONValue?) -> Date? {
        guard let value else { return nil }
        if let text = value.stringValue { return parse(text) }
        if let number = value.doubleValue, number.isFinite, number > 0 {
            let seconds = number >= 1e11 ? number / 1000 : number
            return Date(timeIntervalSince1970: seconds)
        }
        return nil
    }

    private static func parseUncached(_ text: String) -> Date? {
        if let fast = parseFastISO(text) { return fast }
        if let date = withFraction.date(from: text) ?? plain.date(from: text) { return date }
        return normalized(text).flatMap { withFraction.date(from: $0) ?? plain.date(from: $0) }
    }

    /// Zero-allocation UTF-8 parser for ISO-8601 and Postgres timestamps
    /// (`YYYY-MM-DD[T ]HH:MM:SS(.frac)?\s*(Z|±HH(:?MM)?)?`). Matches `ISO8601DateFormatter`'s
    /// millisecond precision while running ~100× faster than ICU.
    private static func parseFastISO(_ text: String) -> Date? {
        let bytes = text.utf8
        let count = bytes.count
        guard count >= 19 else { return nil }
        return bytes.withContiguousStorageIfAvailable { buf -> Date? in
            parseFastISOBuffer(buf)
        } ?? parseFastISOBuffer(Array(bytes))
    }

    private static func parseFastISOBuffer<C: RandomAccessCollection>(_ b: C) -> Date? where C.Element == UInt8, C.Index == Int {
        let n = b.count
        guard n >= 19 else { return nil }
        @inline(__always) func digit(_ i: Int) -> Int? {
            let v = Int(b[i]) - 48
            return (v >= 0 && v <= 9) ? v : nil
        }
        guard b[4] == 45, b[7] == 45, // '-'
              (b[10] == 84 || b[10] == 32), // 'T' or ' '
              b[13] == 58, b[16] == 58 // ':'
        else { return nil }
        guard let y0 = digit(0), let y1 = digit(1), let y2 = digit(2), let y3 = digit(3),
              let m0 = digit(5), let m1 = digit(6),
              let d0 = digit(8), let d1 = digit(9),
              let h0 = digit(11), let h1 = digit(12),
              let mi0 = digit(14), let mi1 = digit(15),
              let s0 = digit(17), let s1 = digit(18)
        else { return nil }

        let year = y0 * 1000 + y1 * 100 + y2 * 10 + y3
        let month = m0 * 10 + m1
        let day = d0 * 10 + d1
        let hour = h0 * 10 + h1
        let minute = mi0 * 10 + mi1
        let second = s0 * 10 + s1

        guard month >= 1 && month <= 12, day >= 1,
              hour <= 23, minute <= 59, second <= 59
        else { return nil }

        let maxDay: Int
        switch month {
        case 2:
            let leap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            maxDay = leap ? 29 : 28
        case 4, 6, 9, 11:
            maxDay = 30
        default:
            maxDay = 31
        }
        guard day <= maxDay else { return nil }

        var idx = 19
        var millis = 0
        if idx < n, b[idx] == 46 { // '.'
            idx += 1
            var fracDigits = 0
            while idx < n, let d = digit(idx) {
                if fracDigits == 0 { millis += d * 100 }
                else if fracDigits == 1 { millis += d * 10 }
                else if fracDigits == 2 { millis += d }
                fracDigits += 1
                idx += 1
            }
            guard fracDigits > 0 else { return nil }
        }

        // Optional whitespace before timezone (Postgres style).
        while idx < n, b[idx] == 32 || b[idx] == 9 { idx += 1 }

        var tzOffsetSeconds = 0
        if idx < n {
            let tz = b[idx]
            if tz == 90 || tz == 122 { // 'Z' or 'z'
                idx += 1
            } else if tz == 43 || tz == 45 { // '+' or '-'
                let sign = tz == 43 ? 1 : -1
                idx += 1
                guard idx + 1 < n, let th0 = digit(idx), let th1 = digit(idx + 1) else { return nil }
                let tzHour = th0 * 10 + th1
                idx += 2
                var tzMin = 0
                if idx < n {
                    if b[idx] == 58 { idx += 1 } // optional ':'
                    guard idx + 1 < n, let tm0 = digit(idx), let tm1 = digit(idx + 1) else { return nil }
                    tzMin = tm0 * 10 + tm1
                    idx += 2
                }
                guard tzHour <= 23, tzMin <= 59 else { return nil }
                tzOffsetSeconds = sign * (tzHour * 3600 + tzMin * 60)
            } else {
                return nil
            }
        }
        guard idx == n else { return nil }

        // Howard Hinnant's exact civil-to-days algorithm (days since 1970-01-01).
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = Int64(era) * 146_097 + Int64(doe) - 719_468

        let wholeSeconds = days * 86_400 + Int64(hour * 3600 + minute * 60 + second - tzOffsetSeconds)
        return Date(timeIntervalSince1970: Double(wholeSeconds) + Double(millis) / 1000.0)
    }

    /// Compiled once (it was compiled on every fallback parse).
    nonisolated(unsafe) private static let postgresStyle: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^(\d{4}-\d{2}-\d{2})[T ](\d{2}:\d{2}:\d{2})(?:\.(\d+))?\s*(Z|[+-]\d{2}(?::?\d{2})?)?$"#
    )

    /// Postgres-style text (`2026-11-20 06:38:12.123456+00`) as ISO 8601: `T`, millisecond
    /// fraction, `+00:00` offset.
    private static func normalized(_ text: String) -> String? {
        guard let regex = postgresStyle,
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        func group(_ index: Int) -> String? {
            Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
        guard let day = group(1), let time = group(2) else { return nil }
        var result = "\(day)T\(time)"
        if let fraction = group(3) {
            result += "." + String((fraction + "000").prefix(3))
        }
        var zone = group(4) ?? "Z"
        if zone != "Z" {
            let digits = zone.dropFirst().replacingOccurrences(of: ":", with: "")
            let padded = digits.count == 2 ? digits + "00" : digits
            zone = String(zone.prefix(1)) + padded.prefix(2) + ":" + padded.suffix(2)
        }
        return result + zone
    }
}

/// Coalesces repeated requests for the same work: the first `schedule` runs `action` after
/// `delay`; calls made while it waits are merged into that run. Unlike a trailing debounce it
/// still fires under a steady stream of calls (a busy channel). A zero delay runs on the next
/// main-actor turn.
@MainActor
final class Coalescer {
    var delay: Duration
    private var task: Task<Void, Never>?

    init(delay: Duration) {
        self.delay = delay
    }

    var isPending: Bool { task != nil }

    func schedule(_ action: @escaping @MainActor () async -> Void) {
        guard task == nil else { return }
        let delay = delay
        task = Task { @MainActor [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            } else {
                await Task.yield()
            }
            guard !Task.isCancelled else { return }
            self?.task = nil
            await action()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}

extension Message {
    /// The message mentions this user directly.
    func mentionsUser(_ userId: String) -> Bool {
        mentions.contains { $0.type == "user" && $0.id == userId }
    }

    /// A reply in a thread (its channel is the thread's channel).
    var isThreadReply: Bool { conversationContext?.channelType == "thread" }

    var createdDate: Date? { RaftDate.parse(createdAt) }
}

/// `work`'s value or error, for `async let` fan-outs where each part may fail alone.
func captureResult<T: Sendable>(_ work: () async throws -> T) async -> Result<T, Error> {
    do { return .success(try await work()) } catch { return .failure(error) }
}
