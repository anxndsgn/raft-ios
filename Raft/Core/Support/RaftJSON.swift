import Foundation

/// JSON coding shared by REST and realtime payloads.
///
/// Decoding is tolerant by design: unknown keys are ignored (JSONDecoder's default), models
/// decode optional fields with `lenient(_:)` so a missing *or mistyped* field becomes nil
/// instead of failing the whole row, and seqs accept both numbers and decimal strings.
enum RaftJSON {
    static let decoder: JSONDecoder = JSONDecoder()

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    nonisolated(unsafe) static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    nonisolated(unsafe) static let isoFractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try decoder.decode(T.self, from: data)
    }

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        try encoder.encode(value)
    }
}

/// Zero-allocation placeholder that consumes one JSON value from an unkeyed container when
/// skipping a malformed element in a lenient array.
struct SkipDecodable: Decodable {
    init(from decoder: Decoder) throws {
        // Consumes the current element without building a JSONValue tree.
        _ = try? decoder.singleValueContainer()
    }
}

/// A key for decoding arbitrary object keys.
struct AnyCodingKey: CodingKey, Hashable {
    var stringValue: String
    var intValue: Int?

    init(_ string: String) {
        stringValue = string
        intValue = nil
    }

    init?(stringValue: String) { self.init(stringValue) }

    init?(intValue: Int) {
        stringValue = String(intValue)
        self.intValue = intValue
    }
}

extension KeyedDecodingContainer {
    /// The value at `key`, or nil when it is absent, null or of another type.
    func lenient<T: Decodable>(_ key: Key, as type: T.Type = T.self) -> T? {
        (try? decodeIfPresent(T.self, forKey: key)) ?? nil
    }

    /// An Int64 from a JSON number or decimal string at `key`.
    func flexibleInt64(_ key: Key) -> Int64? {
        guard contains(key) else { return nil }
        if let value = try? decode(Int64.self, forKey: key) { return value }
        if let text = try? decode(String.self, forKey: key) {
            return Int64(text.trimmingCharacters(in: .whitespaces))
        }
        if let number = try? decode(Double.self, forKey: key),
           number.isFinite, number.rounded() == number, abs(number) < 9.2e18 {
            return Int64(number)
        }
        return nil
    }

    /// A timestamp as ISO-8601 text: a string is kept, epoch seconds or milliseconds are converted.
    func timestamp(_ key: Key) -> String? {
        guard contains(key) else { return nil }
        if let text = try? decode(String.self, forKey: key), !text.isEmpty { return text }
        guard let number = try? decode(Double.self, forKey: key), number.isFinite else { return nil }
        let seconds = number > 100_000_000_000 ? number / 1000 : number
        return RaftJSON.isoFormatter.string(from: Date(timeIntervalSince1970: seconds))
    }

    /// An Int from a JSON number or decimal string at `key`.
    func flexibleInt(_ key: Key) -> Int? {
        flexibleInt64(key).flatMap { Int(exactly: $0) }
    }

    /// A list decoded directly element by element in a single pass: an element that does not
    /// decode is skipped, without intermediate `JSONValue` re-encoding.
    func lenientArray<T: Decodable>(_ key: Key, of type: T.Type = T.self) -> [T] {
        lenientArrayWithCount(key, of: type).elements
    }

    /// Same as `lenientArray`, also returning the raw JSON element count before skipping bad items.
    func lenientArrayWithCount<T: Decodable>(_ key: Key, of type: T.Type = T.self) -> (elements: [T], rawCount: Int) {
        guard contains(key), var unkeyed = try? nestedUnkeyedContainer(forKey: key) else { return ([], 0) }
        var result: [T] = []
        if let count = unkeyed.count { result.reserveCapacity(count) }
        var rawCount = 0
        while !unkeyed.isAtEnd {
            rawCount += 1
            if let element = try? unkeyed.decode(T.self) {
                result.append(element)
            } else {
                _ = try? unkeyed.decode(SkipDecodable.self)
            }
        }
        return (result, rawCount)
    }
}

/// A list that skips elements which fail to decode (used for top-level arrays).
struct LenientArray<Element: Decodable>: Decodable {
    var elements: [Element]

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var result: [Element] = []
        if let count = container.count { result.reserveCapacity(count) }
        while !container.isAtEnd {
            if let element = try? container.decode(Element.self) {
                result.append(element)
            } else {
                _ = try? container.decode(SkipDecodable.self)
            }
        }
        elements = result
    }
}
