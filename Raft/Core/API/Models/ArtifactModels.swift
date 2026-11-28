import Foundation

// MARK: - Feature Flags

enum ArtifactFeatureFlags {
    static let workspaceArtifacts = "workspace_artifacts_v0"
    static let artifactSettled = "artifact_settled_v0"
}

struct FeatureFlagEvaluateRequest: Encodable, Sendable, Hashable {
    var serverId: String
    var keys: [String]
    var platform: String
    var os: String
    var appVersion: String
    var buildNumber: String
    var buildType: String

    init(
        serverId: String,
        keys: [String],
        platform: String = "mobile",
        os: String = "ios",
        appVersion: String,
        buildNumber: String,
        buildType: String
    ) {
        self.serverId = serverId
        self.keys = keys
        self.platform = platform
        self.os = os
        self.appVersion = appVersion
        self.buildNumber = buildNumber
        self.buildType = buildType
    }
}

struct FeatureFlagEvaluation: Codable, Sendable, Hashable {
    var key: String
    var enabled: Bool
    var reason: String?
    var variant: String?

    private enum CodingKeys: String, CodingKey {
        case key, enabled, reason, variant
    }

    init(key: String, enabled: Bool, reason: String? = nil, variant: String? = nil) {
        self.key = key
        self.enabled = enabled
        self.reason = reason
        self.variant = variant
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let key = c.lenient(.key, as: String.self), !key.isEmpty else {
            throw DecodingError.keyNotFound(CodingKeys.key, .init(codingPath: c.codingPath, debugDescription: "key"))
        }
        self.key = key
        self.enabled = c.lenient(.enabled) ?? false
        self.reason = c.lenient(.reason)
        self.variant = c.lenient(.variant)
    }
}

struct FeatureFlagEvaluateResponse: Codable, Sendable, Hashable {
    var evaluations: [FeatureFlagEvaluation]

    private enum CodingKeys: String, CodingKey {
        case evaluations
    }

    init(evaluations: [FeatureFlagEvaluation]) {
        self.evaluations = evaluations
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        evaluations = c.lenientArray(.evaluations)
    }
}

// MARK: - Artifact Wire & Card Models

enum ArtifactKind: String, Codable, Sendable, Hashable {
    case html
    case markdown
    case text
    case csv
    case image
    case pdf
    case video
    case other

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self))?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        self = ArtifactKind(rawValue: raw) ?? .other
    }
}

struct ArtifactOnBehalfOf: Codable, Sendable, Hashable {
    var id: String
    var name: String?
    var displayName: String?

    private enum CodingKeys: String, CodingKey {
        case id, name, displayName
    }

    init(id: String, name: String? = nil, displayName: String? = nil) {
        self.id = id
        self.name = name
        self.displayName = displayName
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.requiredId(.id)
        name = c.lenient(.name)
        displayName = c.lenient(.displayName)
    }
}

struct ArtifactActor: Codable, Sendable, Hashable {
    var type: String
    var id: String?
    var name: String
    var displayName: String
    var avatarUrl: String?
    var gone: Bool?
    var onBehalfOf: ArtifactOnBehalfOf?
    var count: Int?

    private enum CodingKeys: String, CodingKey {
        case type, id, name, displayName, avatarUrl, gone, onBehalfOf, count
    }

    init(
        type: String,
        id: String? = nil,
        name: String,
        displayName: String,
        avatarUrl: String? = nil,
        gone: Bool? = nil,
        onBehalfOf: ArtifactOnBehalfOf? = nil,
        count: Int? = nil
    ) {
        self.type = type
        self.id = id
        self.name = name
        self.displayName = displayName
        self.avatarUrl = avatarUrl
        self.gone = gone
        self.onBehalfOf = onBehalfOf
        self.count = count
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = c.lenient(.type) ?? "user"
        id = c.lenient(.id)
        let decodedName: String? = c.lenient(.name)
        let decodedDisplayName: String? = c.lenient(.displayName)
        name = decodedName ?? decodedDisplayName ?? ""
        displayName = decodedDisplayName ?? decodedName ?? ""
        avatarUrl = c.lenient(.avatarUrl)
        gone = c.lenient(.gone)
        onBehalfOf = c.lenient(.onBehalfOf)
        count = c.flexibleInt(.count)
    }
}

enum ArtifactHomeKind: String, Codable, Sendable, Hashable {
    case conversation
    case server
    case `public`

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let value = ArtifactHomeKind(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown ArtifactHomeKind: \(raw)")
        }
        self = value
    }
}

struct ArtifactHomeConversation: Codable, Sendable, Hashable {
    var id: String?
    var name: String
    var type: String
    var peerDisplayName: String?
    var archived: Bool?

    private enum CodingKeys: String, CodingKey {
        case id, name, type, peerDisplayName, archived
    }

    init(id: String? = nil, name: String, type: String, peerDisplayName: String? = nil, archived: Bool? = nil) {
        self.id = id
        self.name = name
        self.type = type
        self.peerDisplayName = peerDisplayName
        self.archived = archived
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenient(.id)
        name = c.lenient(.name) ?? ""
        type = c.lenient(.type) ?? "channel"
        peerDisplayName = c.lenient(.peerDisplayName)
        archived = c.lenient(.archived)
    }
}

struct ArtifactHome: Codable, Sendable, Hashable {
    var kind: ArtifactHomeKind
    var conversation: ArtifactHomeConversation?

    private enum CodingKeys: String, CodingKey {
        case kind, conversation
    }

    init(kind: ArtifactHomeKind, conversation: ArtifactHomeConversation? = nil) {
        self.kind = kind
        self.conversation = conversation
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = c.lenient(.kind) ?? .server
        conversation = c.lenient(.conversation)
    }
}

struct ArtifactFacts: Codable, Sendable, Hashable {
    var sizeBytes: Int64
    var fileCount: Int
    var pages: Int?
    var rows: Int?
    var columns: Int?
    var columnNames: [String]?
    var lines: Int?
    var width: Int?
    var height: Int?

    private enum CodingKeys: String, CodingKey {
        case sizeBytes, fileCount, pages, rows, columns, columnNames, lines, width, height
    }

    init(
        sizeBytes: Int64,
        fileCount: Int,
        pages: Int? = nil,
        rows: Int? = nil,
        columns: Int? = nil,
        columnNames: [String]? = nil,
        lines: Int? = nil,
        width: Int? = nil,
        height: Int? = nil
    ) {
        self.sizeBytes = sizeBytes
        self.fileCount = fileCount
        self.pages = pages
        self.rows = rows
        self.columns = columns
        self.columnNames = columnNames
        self.lines = lines
        self.width = width
        self.height = height
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sizeBytes = c.flexibleInt64(.sizeBytes) ?? 0
        fileCount = c.flexibleInt(.fileCount) ?? 0
        pages = c.flexibleInt(.pages)
        rows = c.flexibleInt(.rows)
        columns = c.flexibleInt(.columns)
        columnNames = c.lenient(.columnNames)
        lines = c.flexibleInt(.lines)
        width = c.flexibleInt(.width)
        height = c.flexibleInt(.height)
    }
}

struct ArtifactUnseen: Codable, Sendable, Hashable {
    var newerVersion: Bool
    var newComments: Int
    var firstNewComment: String?

    private enum CodingKeys: String, CodingKey {
        case newerVersion, newComments, firstNewComment
    }

    init(newerVersion: Bool, newComments: Int, firstNewComment: String? = nil) {
        self.newerVersion = newerVersion
        self.newComments = newComments
        self.firstNewComment = firstNewComment
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        newerVersion = c.lenient(.newerVersion) ?? false
        newComments = c.flexibleInt(.newComments) ?? 0
        firstNewComment = c.lenient(.firstNewComment)
    }
}

struct ArtifactSettled: Codable, Sendable, Hashable {
    var by: ArtifactActor
    var at: String
    var version: Int

    private enum CodingKeys: String, CodingKey {
        case by, at, version
    }

    init(by: ArtifactActor, at: String, version: Int) {
        self.by = by
        self.at = at
        self.version = version
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        by = try c.decode(ArtifactActor.self, forKey: .by)
        guard let at = c.timestamp(.at) else {
            throw DecodingError.keyNotFound(CodingKeys.at, .init(codingPath: c.codingPath, debugDescription: "at"))
        }
        guard let version = c.flexibleInt(.version) else {
            throw DecodingError.keyNotFound(CodingKeys.version, .init(codingPath: c.codingPath, debugDescription: "version"))
        }
        self.at = at
        self.version = version
    }
}

struct ArtifactReopened: Codable, Sendable, Hashable {
    var version: Int
    var was: ArtifactSettled

    private enum CodingKeys: String, CodingKey {
        case version, was
    }

    init(version: Int, was: ArtifactSettled) {
        self.version = version
        self.was = was
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let version = c.flexibleInt(.version) else {
            throw DecodingError.keyNotFound(CodingKeys.version, .init(codingPath: c.codingPath, debugDescription: "version"))
        }
        self.version = version
        self.was = try c.decode(ArtifactSettled.self, forKey: .was)
    }
}

enum ArtifactExcerptBlock: Sendable, Hashable {
    case heading(level: Int, text: String)
    case paragraph(text: String)
    case quote(text: String)
    case list(ordered: Bool, items: [String])
    case code(language: String?, text: String)
    case table(headers: [String], rows: [[String]])
    case image(alt: String?)
    case images(count: Int)
    case diagram
    case rule

    fileprivate enum ParseResult {
        case block(ArtifactExcerptBlock)
        case skipUnknown
        case invalid
    }

    fileprivate static func parse(_ value: JSONValue) -> ParseResult {
        guard let obj = value.objectValue,
              let type = obj["type"]?.stringValue else {
            return .invalid
        }
        switch type {
        case "heading":
            guard let level64 = obj["level"]?.int64Value,
                  let level = Int(exactly: level64),
                  let text = obj["text"]?.stringValue else {
                return .invalid
            }
            return .block(.heading(level: level, text: text))

        case "paragraph":
            guard let text = obj["text"]?.stringValue else { return .invalid }
            return .block(.paragraph(text: text))

        case "quote":
            guard let text = obj["text"]?.stringValue else { return .invalid }
            return .block(.quote(text: text))

        case "list":
            guard let ordered = obj["ordered"]?.boolValue,
                  let rawItems = obj["items"]?.arrayValue else {
                return .invalid
            }
            var items: [String] = []
            items.reserveCapacity(rawItems.count)
            for item in rawItems {
                guard let str = item.stringValue else { return .invalid }
                items.append(str)
            }
            return .block(.list(ordered: ordered, items: items))

        case "code":
            guard let text = obj["text"]?.stringValue else { return .invalid }
            let language: String?
            if let langVal = obj["language"], !langVal.isNull {
                guard let langStr = langVal.stringValue else { return .invalid }
                language = langStr
            } else {
                language = nil
            }
            return .block(.code(language: language, text: text))

        case "table":
            guard let rawHeaders = obj["headers"]?.arrayValue,
                  let rawRows = obj["rows"]?.arrayValue else {
                return .invalid
            }
            var headers: [String] = []
            headers.reserveCapacity(rawHeaders.count)
            for h in rawHeaders {
                guard let str = h.stringValue else { return .invalid }
                headers.append(str)
            }
            var rows: [[String]] = []
            rows.reserveCapacity(rawRows.count)
            for rawRow in rawRows {
                guard let cells = rawRow.arrayValue else { return .invalid }
                var row: [String] = []
                row.reserveCapacity(cells.count)
                for cell in cells {
                    guard let str = cell.stringValue else { return .invalid }
                    row.append(str)
                }
                rows.append(row)
            }
            return .block(.table(headers: headers, rows: rows))

        case "image":
            let alt: String?
            if let altVal = obj["alt"], !altVal.isNull {
                guard let altStr = altVal.stringValue else { return .invalid }
                alt = altStr
            } else {
                alt = nil
            }
            return .block(.image(alt: alt))

        case "images":
            guard let count64 = obj["count"]?.int64Value,
                  let count = Int(exactly: count64) else {
                return .invalid
            }
            return .block(.images(count: count))

        case "diagram":
            return .block(.diagram)

        case "rule":
            return .block(.rule)

        default:
            return .skipUnknown
        }
    }

    fileprivate func toJSONValue() -> JSONValue {
        switch self {
        case .heading(let level, let text):
            return ["type": "heading", "level": .number(Double(level)), "text": .string(text)]
        case .paragraph(let text):
            return ["type": "paragraph", "text": .string(text)]
        case .quote(let text):
            return ["type": "quote", "text": .string(text)]
        case .list(let ordered, let items):
            return ["type": "list", "ordered": .bool(ordered), "items": .array(items.map { .string($0) })]
        case .code(let language, let text):
            var dict: [String: JSONValue] = ["type": "code", "text": .string(text)]
            if let language { dict["language"] = .string(language) }
            return .object(dict)
        case .table(let headers, let rows):
            return [
                "type": "table",
                "headers": .array(headers.map { .string($0) }),
                "rows": .array(rows.map { row in .array(row.map { .string($0) }) }),
            ]
        case .image(let alt):
            var dict: [String: JSONValue] = ["type": "image"]
            if let alt { dict["alt"] = .string(alt) }
            return .object(dict)
        case .images(let count):
            return ["type": "images", "count": .number(Double(count))]
        case .diagram:
            return ["type": "diagram"]
        case .rule:
            return ["type": "rule"]
        }
    }
}

enum ArtifactPreview: Codable, Sendable, Hashable {
    case screenshot(desktop: String, phone: String?)
    case image(path: String)
    case excerpt(text: String, blocks: [ArtifactExcerptBlock]?)

    private enum CodingKeys: String, CodingKey {
        case kind, type, desktop, phone, path, text, blocks
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = c.lenient(.kind, as: String.self) ?? c.lenient(.type, as: String.self) ?? ""
        switch kind {
        case "screenshot":
            guard let desktop = c.lenient(.desktop, as: String.self), !desktop.isEmpty else {
                throw DecodingError.keyNotFound(CodingKeys.desktop, .init(codingPath: c.codingPath, debugDescription: "desktop"))
            }
            let phone: String? = c.lenient(.phone)
            self = .screenshot(desktop: desktop, phone: phone)

        case "image":
            guard let path = c.lenient(.path, as: String.self), !path.isEmpty else {
                throw DecodingError.keyNotFound(CodingKeys.path, .init(codingPath: c.codingPath, debugDescription: "path"))
            }
            self = .image(path: path)

        case "excerpt":
            let text = c.lenient(.text, as: String.self) ?? ""
            var parsedBlocks: [ArtifactExcerptBlock]?
            if let rawBlocksValue = c.nonNullJSON(.blocks) {
                if let rawArray = rawBlocksValue.arrayValue {
                    var validBlocks: [ArtifactExcerptBlock] = []
                    var hadInvalidKnownBlock = false
                    for rawBlock in rawArray {
                        switch ArtifactExcerptBlock.parse(rawBlock) {
                        case .block(let block):
                            validBlocks.append(block)
                        case .skipUnknown:
                            continue
                        case .invalid:
                            hadInvalidKnownBlock = true
                        }
                        if hadInvalidKnownBlock { break }
                    }
                    if !hadInvalidKnownBlock && !validBlocks.isEmpty {
                        parsedBlocks = validBlocks
                    }
                }
            }
            self = .excerpt(text: text, blocks: parsedBlocks)

        default:
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "Unknown preview kind: \(kind)"))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .screenshot(let desktop, let phone):
            try c.encode("screenshot", forKey: .kind)
            try c.encode(desktop, forKey: .desktop)
            try c.encodeIfPresent(phone, forKey: .phone)
        case .image(let path):
            try c.encode("image", forKey: .kind)
            try c.encode(path, forKey: .path)
        case .excerpt(let text, let blocks):
            try c.encode("excerpt", forKey: .kind)
            try c.encode(text, forKey: .text)
            if let blocks {
                try c.encode(blocks.map { $0.toJSONValue() }, forKey: .blocks)
            }
        }
    }
}

struct ArtifactCard: Codable, Sendable, Hashable, Identifiable {
    var id: String
    var url: String
    var title: String
    var kind: ArtifactKind
    var version: Int
    var pinned: Bool
    var latestVersion: Int?
    var author: ArtifactActor
    var createdAt: String
    var updatedAt: String
    var commentCount: Int
    var home: ArtifactHome
    var description: String?
    var following: Bool?
    var fromAnotherServer: Bool?
    var facts: ArtifactFacts?
    var unseen: ArtifactUnseen?
    var settled: ArtifactSettled?
    /// True when the `"settled"` key was present in the wire JSON (even if its value was `null`).
    var settledKeyPresent: Bool
    var reopened: ArtifactReopened?
    var preview: ArtifactPreview?

    private enum CodingKeys: String, CodingKey {
        case id, url, title, kind, version, pinned, latestVersion, author
        case createdAt, updatedAt, commentCount, home, description, following
        case fromAnotherServer, facts, unseen, settled, reopened, preview
    }

    init(
        id: String,
        url: String,
        title: String,
        kind: ArtifactKind,
        version: Int,
        pinned: Bool = false,
        latestVersion: Int? = nil,
        author: ArtifactActor,
        createdAt: String,
        updatedAt: String,
        commentCount: Int = 0,
        home: ArtifactHome,
        description: String? = nil,
        following: Bool? = nil,
        fromAnotherServer: Bool? = nil,
        facts: ArtifactFacts? = nil,
        unseen: ArtifactUnseen? = nil,
        settled: ArtifactSettled? = nil,
        settledKeyPresent: Bool = false,
        reopened: ArtifactReopened? = nil,
        preview: ArtifactPreview? = nil
    ) {
        self.id = id
        self.url = url
        self.title = title
        self.kind = kind
        self.version = version
        self.pinned = pinned
        self.latestVersion = latestVersion
        self.author = author
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.commentCount = commentCount
        self.home = home
        self.description = description
        self.following = following
        self.fromAnotherServer = fromAnotherServer
        self.facts = facts
        self.unseen = unseen
        self.settled = settled
        self.settledKeyPresent = settledKeyPresent || (settled != nil)
        self.reopened = reopened
        self.preview = preview
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.requiredId(.id)
        url = c.lenient(.url) ?? ""
        title = c.lenient(.title) ?? ""
        kind = c.lenient(.kind) ?? .other
        version = c.flexibleInt(.version) ?? 1
        pinned = c.lenient(.pinned) ?? false
        latestVersion = c.flexibleInt(.latestVersion)
        author = c.lenient(.author) ?? ArtifactActor(type: "user", name: "", displayName: "")
        createdAt = c.timestamp(.createdAt) ?? ""
        updatedAt = c.timestamp(.updatedAt) ?? ""
        commentCount = c.flexibleInt(.commentCount) ?? 0
        home = c.lenient(.home) ?? ArtifactHome(kind: .server)
        description = c.lenient(.description)
        following = c.lenient(.following)
        fromAnotherServer = c.lenient(.fromAnotherServer)
        facts = c.lenient(.facts)
        unseen = c.lenient(.unseen)
        settledKeyPresent = c.contains(.settled)
        settled = c.lenient(.settled)
        reopened = c.lenient(.reopened)
        preview = c.lenient(.preview)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(url, forKey: .url)
        try c.encode(title, forKey: .title)
        try c.encode(kind, forKey: .kind)
        try c.encode(version, forKey: .version)
        try c.encode(pinned, forKey: .pinned)
        try c.encodeIfPresent(latestVersion, forKey: .latestVersion)
        try c.encode(author, forKey: .author)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(commentCount, forKey: .commentCount)
        try c.encode(home, forKey: .home)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(following, forKey: .following)
        try c.encodeIfPresent(fromAnotherServer, forKey: .fromAnotherServer)
        try c.encodeIfPresent(facts, forKey: .facts)
        try c.encodeIfPresent(unseen, forKey: .unseen)
        if let settled {
            try c.encode(settled, forKey: .settled)
        } else if settledKeyPresent {
            try c.encodeNil(forKey: .settled)
        }
        try c.encodeIfPresent(reopened, forKey: .reopened)
        try c.encodeIfPresent(preview, forKey: .preview)
    }

    var canonicalId: String {
        ArtifactLinks.canonicalizeId(id) ?? id
    }

    var isSettled: Bool {
        settled != nil
    }

    var hasUnseen: Bool {
        guard let unseen else { return false }
        return unseen.newerVersion || unseen.newComments > 0
    }

    /// Strips a trailing `.md` or `.html` extension (case-insensitively) when non-empty text remains.
    var displayTitleForHome: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.hasSuffix(".html"), trimmed.count > 5 {
            return String(trimmed.dropLast(5))
        }
        if lower.hasSuffix(".md"), trimmed.count > 3 {
            return String(trimmed.dropLast(3))
        }
        return trimmed
    }
}

// MARK: - Batch Summaries

struct ArtifactSummaryRef: Hashable, Sendable, Codable {
    var id: String
    var version: Int?

    private enum CodingKeys: String, CodingKey {
        case id, version
    }

    init(id: String, version: Int? = nil) {
        self.id = id
        self.version = version
    }

    var cacheKey: String {
        version.map { "\(id);version=\($0)" } ?? id
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(version, forKey: .version)
    }
}

struct ArtifactDeletedInfo: Sendable, Hashable, Codable {
    var title: String
    var deletedByName: String?
    var deletedAt: String?

    private enum CodingKeys: String, CodingKey {
        case title, deletedByName, deletedAt
    }

    init(title: String, deletedByName: String? = nil, deletedAt: String? = nil) {
        self.title = title
        self.deletedByName = deletedByName
        self.deletedAt = deletedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = c.lenient(.title) ?? ""
        deletedByName = c.lenient(.deletedByName)
        deletedAt = c.timestamp(.deletedAt)
    }
}

enum ArtifactSummaryAnswer: Sendable, Hashable {
    case ok(ArtifactCard)
    case deleted(ArtifactDeletedInfo)
    case unavailable
}

// MARK: - Dashboard & Conversation Artifacts

struct ArtifactDashboardNews: Codable, Sendable, Hashable {
    var mentions: Int
    var versions: Int
    var comments: Int

    private enum CodingKeys: String, CodingKey {
        case mentions, versions, comments
    }

    init(mentions: Int = 0, versions: Int = 0, comments: Int = 0) {
        self.mentions = mentions
        self.versions = versions
        self.comments = comments
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mentions = c.flexibleInt(.mentions) ?? 0
        versions = c.flexibleInt(.versions) ?? 0
        comments = c.flexibleInt(.comments) ?? 0
    }

    var hasAny: Bool { mentions > 0 || versions > 0 || comments > 0 }
    var hasMention: Bool { mentions > 0 }
    var hasNewerVersion: Bool { versions > 0 }
    var newComments: Int { comments }
}

struct ArtifactDashboardRow: Codable, Sendable, Hashable, Identifiable {
    var card: ArtifactCard
    var openedAt: String?
    var news: ArtifactDashboardNews

    var id: String { card.id }

    private enum CodingKeys: String, CodingKey {
        case card, openedAt, news
    }

    init(card: ArtifactCard, openedAt: String? = nil, news: ArtifactDashboardNews = ArtifactDashboardNews()) {
        self.card = card
        self.openedAt = openedAt
        self.news = news
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        card = try c.decode(ArtifactCard.self, forKey: .card)
        openedAt = c.timestamp(.openedAt)
        news = c.lenient(.news) ?? ArtifactDashboardNews()
    }
}

struct ArtifactDashboardCounts: Codable, Sendable, Hashable {
    var total: Int
    var filtered: Int
    var relevant: Int

    private enum CodingKeys: String, CodingKey {
        case total, filtered, relevant
    }

    init(total: Int, filtered: Int, relevant: Int) {
        self.total = total
        self.filtered = filtered
        self.relevant = relevant
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        total = c.flexibleInt(.total) ?? 0
        filtered = c.flexibleInt(.filtered) ?? 0
        relevant = c.flexibleInt(.relevant) ?? 0
    }
}

struct ArtifactDashboardResponse: Codable, Sendable, Hashable {
    var rows: [ArtifactDashboardRow]
    var nextCursor: String?
    var counts: ArtifactDashboardCounts?

    private enum CodingKeys: String, CodingKey {
        case rows, nextCursor, counts
    }

    init(rows: [ArtifactDashboardRow], nextCursor: String? = nil, counts: ArtifactDashboardCounts? = nil) {
        self.rows = rows
        self.nextCursor = nextCursor
        self.counts = counts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rows = c.lenientArray(.rows)
        nextCursor = c.lenient(.nextCursor)
        counts = c.lenient(.counts)
    }
}

struct ArtifactDashboardConversation: Codable, Sendable, Hashable, Identifiable {
    var id: String
    var name: String
    var type: String
    var peerDisplayName: String?
    var count: Int
    var updatedAt: String?
    var archived: Bool?
    var peer: ArtifactActor?

    private enum CodingKeys: String, CodingKey {
        case id, name, type, peerDisplayName, count, updatedAt, archived, peer
    }

    init(
        id: String,
        name: String,
        type: String,
        peerDisplayName: String? = nil,
        count: Int = 0,
        updatedAt: String? = nil,
        archived: Bool? = nil,
        peer: ArtifactActor? = nil
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.peerDisplayName = peerDisplayName
        self.count = count
        self.updatedAt = updatedAt
        self.archived = archived
        self.peer = peer
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.requiredId(.id)
        name = c.lenient(.name) ?? ""
        type = c.lenient(.type) ?? "channel"
        peerDisplayName = c.lenient(.peerDisplayName)
        count = c.flexibleInt(.count) ?? 0
        updatedAt = c.timestamp(.updatedAt)
        archived = c.lenient(.archived)
        peer = c.lenient(.peer)
    }
}

enum ArtifactDashboardSort: String, Sendable, Hashable, Codable {
    case opened
    case updated
}

struct ArtifactDashboardQuery: Sendable, Hashable {
    var home: String?
    var conversation: String?
    var author: String?
    var q: String?
    var relevant: Bool
    var sort: ArtifactDashboardSort
    var cursor: String?

    init(
        home: String? = nil,
        conversation: String? = nil,
        author: String? = nil,
        q: String? = nil,
        relevant: Bool = false,
        sort: ArtifactDashboardSort = .updated,
        cursor: String? = nil
    ) {
        self.home = home
        self.conversation = conversation
        self.author = author
        self.q = q
        self.relevant = relevant
        self.sort = sort
        self.cursor = cursor
    }

    var queryItems: [URLQueryItem] {
        var items: [URLQueryItem] = []
        if let home, !home.isEmpty {
            items.append(URLQueryItem(name: "home", value: home))
        } else if let conversation, !conversation.isEmpty {
            items.append(URLQueryItem(name: "conversation", value: conversation))
        }
        if let author, !author.isEmpty { items.append(URLQueryItem(name: "author", value: author)) }
        if let q, !q.isEmpty { items.append(URLQueryItem(name: "q", value: q)) }
        if relevant {
            items.append(URLQueryItem(name: "relevant", value: "1"))
        } else if sort == .opened {
            items.append(URLQueryItem(name: "sort", value: "opened"))
        }
        if let cursor, !cursor.isEmpty { items.append(URLQueryItem(name: "cursor", value: cursor)) }
        return items
    }
}

struct ConversationArtifactsResponse: Codable, Sendable, Hashable {
    var rows: [ArtifactCard]
    var nextCursor: String?

    private enum CodingKeys: String, CodingKey {
        case rows, nextCursor
    }

    private struct RowWrapper: Codable {
        var card: ArtifactCard
    }

    init(rows: [ArtifactCard], nextCursor: String? = nil) {
        self.rows = rows
        self.nextCursor = nextCursor
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawRows = c.lenient(.rows, as: [JSONValue].self) ?? []
        var decoded: [ArtifactCard] = []
        decoded.reserveCapacity(rawRows.count)
        for item in rawRows {
            if let wrapped = try? item.decode(RowWrapper.self) {
                decoded.append(wrapped.card)
            } else if let direct = try? item.decode(ArtifactCard.self) {
                decoded.append(direct)
            }
        }
        rows = decoded
        nextCursor = c.lenient(.nextCursor)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(rows.map { RowWrapper(card: $0) }, forKey: .rows)
        try c.encodeIfPresent(nextCursor, forKey: .nextCursor)
    }
}

struct ArtifactSubscriptionResponse: Codable, Sendable, Hashable {
    var following: Bool

    private enum CodingKeys: String, CodingKey {
        case following
    }

    init(following: Bool) {
        self.following = following
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let following = c.lenient(.following, as: Bool.self) else {
            throw DecodingError.keyNotFound(CodingKeys.following, .init(codingPath: c.codingPath, debugDescription: "following"))
        }
        self.following = following
    }
}

struct ArtifactSettlementResponse: Codable, Sendable, Hashable {
    var settled: ArtifactSettled?
    var changed: Bool

    private enum CodingKeys: String, CodingKey {
        case settled, changed
    }

    init(settled: ArtifactSettled?, changed: Bool) {
        self.settled = settled
        self.changed = changed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard c.contains(.settled) else {
            throw DecodingError.keyNotFound(CodingKeys.settled, .init(codingPath: c.codingPath, debugDescription: "settled key required"))
        }
        settled = try c.decodeIfPresent(ArtifactSettled.self, forKey: .settled)
        changed = c.lenient(.changed) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if let settled {
            try c.encode(settled, forKey: .settled)
        } else {
            try c.encodeNil(forKey: .settled)
        }
        try c.encode(changed, forKey: .changed)
    }
}

// MARK: - Viewer Navigation Request

enum ArtifactViewerPanel: String, Hashable, Sendable, Codable {
    case comments
    case versions
    case files
}

struct ArtifactViewerRequest: Hashable, Sendable {
    var id: String
    var version: Int?
    var hostConversationId: String?
    var panel: ArtifactViewerPanel?
    var commentId: String?
    var initialCard: ArtifactCard?
    var titleHint: String?

    init(
        id: String,
        version: Int? = nil,
        hostConversationId: String? = nil,
        panel: ArtifactViewerPanel? = nil,
        commentId: String? = nil,
        initialCard: ArtifactCard? = nil,
        titleHint: String? = nil
    ) {
        self.id = id
        self.version = version
        self.hostConversationId = hostConversationId
        self.panel = panel
        self.commentId = commentId
        self.initialCard = initialCard
        self.titleHint = titleHint
    }
}
