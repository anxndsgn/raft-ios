import Foundation

struct ArtifactLinkTarget: Hashable, Sendable {
    /// The artifact ID exactly as written in the URL (short Base58 or `pt_...`).
    let id: String
    /// Canonical `pt_<uuid>` (or `pt_...`) identifier.
    let canonicalId: String
    let version: Int?

    var ref: ArtifactSummaryRef {
        ArtifactSummaryRef(id: canonicalId, version: version)
    }
}

enum ArtifactViewerHostCommand: Equatable, Sendable {
    case close
    case desktopMode
    case copyLink
    case shareLink
    case openMessage(pathAndQuery: String)
}

struct ArtifactViewerPageSignals: Equatable, Sendable {
    let drawsHostBar: Bool
    let saysLoaded: Bool
    let shownVersion: Int?
}

enum ArtifactLinks {
    private static let artifactsPublicHost = "artifacts.raft.build"
    private static let contentRootDomain = "raftusercontent.com"

    private static let base58Lookup: [UInt8: Int] = {
        let alphabet = Array("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz".utf8)
        var map: [UInt8: Int] = [:]
        map.reserveCapacity(alphabet.count)
        for (index, byte) in alphabet.enumerated() {
            map[byte] = index
        }
        return map
    }()

    // MARK: - Base58 & ID Canonicalization

    /// Decodes a 22-character Bitcoin-alphabet Base58 short ID into canonical `pt_<uuid>` (lowercase).
    /// Returns `nil` for wrong length, invalid characters, or values overflowing `2^128 - 1`.
    static func decodeShortId(_ shortId: String) -> String? {
        let utf8 = Array(shortId.utf8)
        guard utf8.count == 22 else { return nil }

        var bytes = [UInt8](repeating: 0, count: 16)
        for byte in utf8 {
            guard let digit = base58Lookup[byte] else { return nil }
            var carry = digit
            for idx in stride(from: 15, through: 0, by: -1) {
                let acc = Int(bytes[idx]) * 58 + carry
                bytes[idx] = UInt8(acc & 0xFF)
                carry = acc >> 8
            }
            if carry != 0 { return nil }
        }

        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        let p1 = hex.prefix(8)
        let p2 = hex.dropFirst(8).prefix(4)
        let p3 = hex.dropFirst(12).prefix(4)
        let p4 = hex.dropFirst(16).prefix(4)
        let p5 = hex.dropFirst(20)
        return "pt_\(p1)-\(p2)-\(p3)-\(p4)-\(p5)"
    }

    /// Validates a raw artifact ID (`^pt_[A-Za-z0-9-]{1,64}$` or 22-char Base58 UUID) and returns its canonical form.
    static func canonicalizeId(_ rawId: String) -> String? {
        if isValidPtId(rawId) {
            return rawId
        }
        return decodeShortId(rawId)
    }

    static func isValidPtId(_ value: String) -> Bool {
        guard value.hasPrefix("pt_") else { return false }
        let suffix = value.dropFirst(3)
        guard !suffix.isEmpty, suffix.count <= 64 else { return false }
        return suffix.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39) // 0-9
                || (scalar.value >= 0x41 && scalar.value <= 0x5A) // A-Z
                || (scalar.value >= 0x61 && scalar.value <= 0x7A) // a-z
                || scalar.value == 0x2D // -
        }
    }

    static func parseVersion(_ value: String) -> Int? {
        let bytes = Array(value.utf8)
        guard (1...9).contains(bytes.count) else { return nil }
        guard bytes[0] >= UInt8(ascii: "1") && bytes[0] <= UInt8(ascii: "9") else { return nil }
        for b in bytes.dropFirst() {
            guard b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9") else { return nil }
        }
        return Int(value)
    }

    // MARK: - URL Parsing

    static func parseTarget(_ rawURL: String, appHosts: Set<String>) -> ArtifactLinkTarget? {
        guard let components = validatedHTTPComponents(rawURL),
              let rawHost = components.host else {
            return nil
        }
        let host = rawHost.lowercased()

        // 2. Content origin: a-pt-<uuid>.raftusercontent.com
        if let uuid = parseContentOriginUUID(host: host) {
            let canonical = "pt_\(uuid)"
            return ArtifactLinkTarget(id: canonical, canonicalId: canonical, version: nil)
        }

        // 3. Reject any other raftusercontent.com or *.raftusercontent.com
        if isContentDomain(host) {
            return nil
        }

        let segments = pathSegments(components.path)

        // 4. artifacts.raft.build/<id>[/v/<n>]
        if host == artifactsPublicHost {
            return parseIdAndOptionalVersion(segments: segments, startIndex: 0)
        }

        // 5. <appHost>/artifacts/<id>[/v/<n>] or <appHost>/s/<server>/artifacts/<id>[/v/<n>]
        guard matchesAppHost(host: host, port: components.port, appHosts: appHosts) else {
            return nil
        }

        if segments.count >= 2 && segments[0] == "artifacts" {
            return parseIdAndOptionalVersion(segments: segments, startIndex: 1)
        }

        if segments.count >= 4 && segments[0] == "s" && !segments[1].isEmpty && segments[2] == "artifacts" {
            return parseIdAndOptionalVersion(segments: segments, startIndex: 3)
        }

        return nil
    }

    /// Parses `<appHost>/s/<server>/artifacts?artifact=<id>[&version=<n>]`.
    static func parseOpenAddress(_ rawURL: String, appHosts: Set<String>) -> ArtifactLinkTarget? {
        guard let components = validatedHTTPComponents(rawURL),
              let rawHost = components.host else {
            return nil
        }
        let host = rawHost.lowercased()

        if isContentDomain(host) || host == artifactsPublicHost {
            return nil
        }
        guard matchesAppHost(host: host, port: components.port, appHosts: appHosts) else {
            return nil
        }

        let segments = pathSegments(components.path)
        guard segments.count == 3,
              segments[0] == "s",
              !segments[1].isEmpty,
              segments[2] == "artifacts" else {
            return nil
        }

        let queryItems = components.queryItems ?? []
        guard let rawId = queryItems.first(where: { $0.name == "artifact" })?.value,
              let canonicalId = canonicalizeId(rawId) else {
            return nil
        }

        var version: Int?
        if let versionItem = queryItems.first(where: { $0.name == "version" }) {
            guard let versionStr = versionItem.value,
                  let parsed = parseVersion(versionStr) else {
                return nil
            }
            version = parsed
        }

        return ArtifactLinkTarget(id: rawId, canonicalId: canonicalId, version: version)
    }

    nonisolated(unsafe) static let urlRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"https?://[^\s<>\[\]()\\"]+"#,
        options: []
    )

    private static let trailingPunctuation: Set<Character> = [".", ",", ";", ":", "!", "?", "'", "\""]

    /// Extracts HTTP(S) artifact targets from message markdown/text, deduplicated by `ref.cacheKey` in order.
    static func extractTargets(from text: String, appHosts: Set<String>, limit: Int = 10) -> [ArtifactLinkTarget] {
        guard limit > 0, !text.isEmpty, text.contains("://") else { return [] }
        guard let regex = Self.urlRegex else { return [] }

        let nsText = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return [] }
        let loweredHosts = Set(appHosts.map { $0.lowercased() })
        var results: [ArtifactLinkTarget] = []
        var seen: Set<String> = []

        for match in matches {
            if results.count >= limit { break }
            var candidate = nsText.substring(with: match.range)
            candidate = stripTrailingPunctuation(candidate)
            guard !candidate.isEmpty else { continue }
            guard let target = parseTarget(candidate, appHosts: loweredHosts) ?? parseOpenAddress(candidate, appHosts: loweredHosts) else {
                continue
            }
            if seen.insert(target.ref.cacheKey).inserted {
                results.append(target)
            }
        }

        return results
    }

    // MARK: - Viewer URL Construction

    static func canonicalWebURL(webBaseURL: URL, id: String, version: Int?) -> URL {
        var components = URLComponents(url: webBaseURL, resolvingAgainstBaseURL: false) ?? URLComponents()
        var basePath = components.path
        while basePath.hasSuffix("/") { basePath.removeLast() }
        var path = "\(basePath)/artifacts/\(id)"
        if let version {
            path += "/v/\(version)"
        }
        components.path = path
        components.query = nil
        components.fragment = nil
        return components.url ?? webBaseURL
    }

    static func embeddedViewerURL(
        webBaseURL: URL,
        target: ArtifactLinkTarget,
        hostConversationId: String? = nil,
        lang: String? = nil,
        panel: ArtifactViewerPanel? = nil,
        commentId: String? = nil,
        hostDesktop: Bool? = nil
    ) -> URL {
        let base = canonicalWebURL(webBaseURL: webBaseURL, id: target.canonicalId, version: target.version)
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false) ?? URLComponents()
        var query: [URLQueryItem] = [
            URLQueryItem(name: "embed", value: "raft-settings-v1"),
            URLQueryItem(name: "shell", value: "host"),
            URLQueryItem(name: "back", value: "host"),
            URLQueryItem(name: "hostMenu", value: "desktop-mode,copy-link,share-link"),
            URLQueryItem(name: "hostOpen", value: "message"),
        ]
        if let hostConversationId = validatedQueryToken(hostConversationId) {
            query.append(URLQueryItem(name: "hostConversation", value: hostConversationId))
        }
        if let lang = validatedLangToken(lang) {
            query.append(URLQueryItem(name: "lang", value: lang))
        }
        if let panel {
            query.append(URLQueryItem(name: "panel", value: panel.rawValue))
        }
        if let commentId = validatedQueryToken(commentId) {
            query.append(URLQueryItem(name: "comment", value: commentId))
        }
        if let hostDesktop {
            query.append(URLQueryItem(name: "hostDesktop", value: hostDesktop ? "on" : "off"))
        }
        components.queryItems = query
        return components.url ?? base
    }

    static func warmViewerURL(webBaseURL: URL, lang: String? = nil) -> URL {
        var components = URLComponents(url: webBaseURL, resolvingAgainstBaseURL: false) ?? URLComponents()
        var basePath = components.path
        while basePath.hasSuffix("/") { basePath.removeLast() }
        components.path = "\(basePath)/artifacts/raft-app-warm"
        var query: [URLQueryItem] = [
            URLQueryItem(name: "embed", value: "raft-settings-v1"),
            URLQueryItem(name: "shell", value: "host"),
            URLQueryItem(name: "back", value: "host"),
            URLQueryItem(name: "hostMenu", value: "desktop-mode,copy-link,share-link"),
            URLQueryItem(name: "hostOpen", value: "message"),
        ]
        if let lang = validatedLangToken(lang) {
            query.append(URLQueryItem(name: "lang", value: lang))
        }
        components.queryItems = query
        components.fragment = nil
        return components.url ?? webBaseURL
    }

    // MARK: - Host Hash Protocol & Page Signals

    static func parseHostHash(_ rawFragment: String?) -> ArtifactViewerHostCommand? {
        guard var fragment = rawFragment, !fragment.isEmpty else { return nil }
        if fragment.hasPrefix("#") {
            fragment.removeFirst()
        }
        guard !fragment.isEmpty else { return nil }

        var params: [String: String] = [:]
        for pair in fragment.split(separator: "&", omittingEmptySubsequences: false) {
            guard let eq = pair.firstIndex(of: "=") else { continue }
            let key = String(pair[..<eq])
            let value = String(pair[pair.index(after: eq)...])
            if params[key] == nil {
                params[key] = value
            }
        }

        guard let hostAction = params["host"] else { return nil }
        switch hostAction {
        case "close":
            return .close
        case "desktop-mode":
            return .desktopMode
        case "copy-link":
            return .copyLink
        case "share-link":
            return .shareLink
        case "open":
            guard let rawTo = params["to"], !rawTo.isEmpty else { return nil }
            // Reject raw &, /, ?, #, + before percent-decoding.
            if rawTo.contains(where: { $0 == "&" || $0 == "/" || $0 == "?" || $0 == "#" || $0 == "+" }) {
                return nil
            }
            guard let decoded = rawTo.removingPercentEncoding else { return nil }
            guard decoded.hasPrefix("/s/") else { return nil }
            if decoded.unicodeScalars.contains(where: { scalar in
                scalar == "#" || scalar == "\\" || scalar == " " || scalar == "@"
                    || scalar.value < 0x20 || scalar.value == 0x7F
                    || CharacterSet.whitespacesAndNewlines.contains(scalar)
            }) {
                return nil
            }
            return .openMessage(pathAndQuery: decoded)
        default:
            return nil
        }
    }

    static func parsePageSignals(from url: URL) -> ArtifactViewerPageSignals {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let drawsHostBar = items.first(where: { $0.name == "hostToolbar" })?.value == "1"
        let saysLoaded = items.first(where: { $0.name == "hostLoaded" })?.value == "1"
        let shownVersion = items.first(where: { $0.name == "shown" })?.value.flatMap(parseVersion)
        return ArtifactViewerPageSignals(
            drawsHostBar: drawsHostBar,
            saysLoaded: saysLoaded,
            shownVersion: shownVersion
        )
    }

    // MARK: - Excerpt H1 / Title Stripping

    static func withoutLeadingTitle(excerpt: ArtifactPreview, title: String) -> ArtifactPreview? {
        guard case .excerpt(let text, let blocks) = excerpt else {
            return excerpt
        }

        if let blocks, !blocks.isEmpty {
            if case .heading(level: 1, _) = blocks[0] {
                let remainingBlocks = Array(blocks.dropFirst())
                guard !remainingBlocks.isEmpty else { return nil }
                let remainingText = dropFirstLine(of: text)
                return .excerpt(text: remainingText, blocks: remainingBlocks)
            }
            return excerpt
        }

        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        guard let firstLine = lines.first else { return nil }
        let normalizedFirst = normalizeForTitleComparison(String(firstLine))
        let normalizedTitle = normalizeForTitleComparison(title)

        if !normalizedFirst.isEmpty && normalizedFirst == normalizedTitle {
            let remaining = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return remaining.isEmpty ? nil : .excerpt(text: remaining, blocks: nil)
        }

        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : excerpt
    }

    // MARK: - Helpers

    private static func validatedHTTPComponents(_ rawURL: String) -> URLComponents? {
        guard !rawURL.isEmpty else { return nil }
        guard !rawURL.contains(where: { $0.isWhitespace || $0 == "\\" || $0 == "[" }) else {
            return nil
        }
        guard let components = URLComponents(string: rawURL),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return components
    }

    private static func isContentDomain(_ host: String) -> Bool {
        host == contentRootDomain || host.hasSuffix(".\(contentRootDomain)")
    }

    private static func parseContentOriginUUID(host: String) -> String? {
        let prefix = "a-pt-"
        let suffix = ".\(contentRootDomain)"
        guard host.hasPrefix(prefix), host.hasSuffix(suffix) else { return nil }
        let uuid = String(host.dropFirst(prefix.count).dropLast(suffix.count))
        guard isLowercaseUUID(uuid) else { return nil }
        return uuid
    }

    private static func isLowercaseUUID(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 36 else { return false }
        for (idx, b) in bytes.enumerated() {
            if idx == 8 || idx == 13 || idx == 18 || idx == 23 {
                if b != UInt8(ascii: "-") { return false }
            } else {
                let isDigit = b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9")
                let isLowerHex = b >= UInt8(ascii: "a") && b <= UInt8(ascii: "f")
                if !isDigit && !isLowerHex { return false }
            }
        }
        return true
    }

    private static func matchesAppHost(host: String, port: Int?, appHosts: Set<String>) -> Bool {
        if appHosts.contains(host) { return true }
        if let port, appHosts.contains("\(host):\(port)") { return true }
        let lowered = Set(appHosts.map { $0.lowercased() })
        if lowered.contains(host) { return true }
        if let port, lowered.contains("\(host):\(port)") { return true }
        return false
    }

    private static func pathSegments(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    private static func parseIdAndOptionalVersion(segments: [String], startIndex: Int) -> ArtifactLinkTarget? {
        guard startIndex < segments.count else { return nil }
        let rawId = segments[startIndex]
        guard let canonicalId = canonicalizeId(rawId) else { return nil }

        let remainingCount = segments.count - startIndex
        if remainingCount == 1 {
            return ArtifactLinkTarget(id: rawId, canonicalId: canonicalId, version: nil)
        }
        if remainingCount == 3 && segments[startIndex + 1] == "v" {
            guard let version = parseVersion(segments[startIndex + 2]) else { return nil }
            return ArtifactLinkTarget(id: rawId, canonicalId: canonicalId, version: version)
        }
        return nil
    }

    private static func stripTrailingPunctuation(_ raw: String) -> String {
        var result = raw
        while let last = result.last, trailingPunctuation.contains(last) {
            result.removeLast()
        }
        return result
    }

    private static func validatedQueryToken(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F || CharacterSet.whitespacesAndNewlines.contains($0) }) else {
            return nil
        }
        return trimmed
    }

    private static func validatedLangToken(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.unicodeScalars.allSatisfy({ scalar in
                  (scalar.value >= 0x30 && scalar.value <= 0x39)
                      || (scalar.value >= 0x41 && scalar.value <= 0x5A)
                      || (scalar.value >= 0x61 && scalar.value <= 0x7A)
                      || scalar == "-" || scalar == "_"
              }) else {
            return nil
        }
        return trimmed
    }

    private static func dropFirstLine(of text: String) -> String {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        guard let newline = normalized.firstIndex(of: "\n") else { return "" }
        return String(normalized[normalized.index(after: newline)...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizeForTitleComparison(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .lowercased()
    }
}
