import Foundation

/// One field validation issue in a 400 / 409 Runtime Form error (`{ code, pointer, message? }`).
struct ServerErrorIssue: Sendable, Hashable, Decodable {
    var code: String?
    var pointer: String?
    var message: String?

    private enum CodingKeys: String, CodingKey { case code, pointer, message }

    init(code: String? = nil, pointer: String? = nil, message: String? = nil) {
        self.code = code
        self.pointer = pointer
        self.message = message
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = c.lenient(.code)
        pointer = c.lenient(.pointer)
        message = c.lenient(.message)
    }
}

/// Server plan agent/seat capacity details returned with `agent_limit_reached` /
/// `agent_create_limit_reached` (§23.3.1).
struct ServerCapacityLimit: Sendable, Hashable, Decodable {
    var limitType: String?
    var limit: Int?
    var humans: Int?
    var agents: Int?
    var current: Int?

    private enum CodingKeys: String, CodingKey { case limitType, limit, humans, agents, current }

    init(limitType: String? = nil, limit: Int? = nil, humans: Int? = nil, agents: Int? = nil, current: Int? = nil) {
        self.limitType = limitType
        self.limit = limit
        self.humans = humans
        self.agents = agents
        self.current = current
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        limitType = c.lenient(.limitType)
        limit = c.flexibleInt64(.limit).map(Int.init)
        humans = c.flexibleInt64(.humans).map(Int.init)
        agents = c.flexibleInt64(.agents).map(Int.init)
        current = c.flexibleInt64(.current).map(Int.init)
    }

    /// Best available used count for display (`agents ?? current ?? 0`).
    var usedCount: Int { agents ?? current ?? 0 }
}

/// The error envelope Raft routes answer with: `{ error, code, message?, retryable?, ... }`
/// (server `routes/errorResponse.ts`). Every field is optional and leniently decoded; `code` may
/// be a non-string on some routes and is then dropped rather than failing the decode.
struct ServerErrorBody: Sendable, Hashable, Decodable {
    var error: String?
    var message: String?
    var code: String?
    /// Some routes (e.g. avatar upload) emit `errorCode` instead of `code`.
    var errorCode: String?
    var maxBytes: Int64?
    var correlationId: String?
    var retryable: Bool?
    /// `second_factor_step_up_required`: the methods the person can answer with.
    var methods: [String]?
    /// `second_factor_locked`: ISO time the lock ends.
    var lockedUntil: String?
    /// Task 409s (`PATCH tasks/:id`, `/assignee`): the revision the task is at now.
    var currentRevision: Int64?
    /// Channel create / rename 409 `archived_name_collision`: the archived channel holding the name.
    var archivedChannelId: String?
    var archivedChannelName: String?
    var canUnarchiveArchivedChannel: Bool?
    /// Runtime Form v2/v3 validation issues (`POST agents`).
    var issues: [ServerErrorIssue]?
    /// `env_var_not_allowed`: rejected environment variable names.
    var names: [String]?
    /// `agent_limit_reached` / `agent_create_limit_reached`.
    var capacityLimit: ServerCapacityLimit?
    /// Recovery hint (e.g. `"select_computer"`).
    var recovery: String?
    /// Top-level keys of the body (names only, never values) for diagnostics.
    var keys: [String]

    private enum CodingKeys: String, CodingKey {
        case error, message, code, errorCode, maxBytes, correlationId, retryable, methods, lockedUntil, currentRevision
        case archivedChannelId, archivedChannelName, canUnarchiveArchivedChannel
        case issues, names, capacityLimit, recovery
    }

    init(
        error: String? = nil,
        message: String? = nil,
        code: String? = nil,
        errorCode: String? = nil,
        maxBytes: Int64? = nil,
        correlationId: String? = nil,
        retryable: Bool? = nil,
        methods: [String]? = nil,
        lockedUntil: String? = nil,
        currentRevision: Int64? = nil,
        archivedChannelId: String? = nil,
        archivedChannelName: String? = nil,
        canUnarchiveArchivedChannel: Bool? = nil,
        issues: [ServerErrorIssue]? = nil,
        names: [String]? = nil,
        capacityLimit: ServerCapacityLimit? = nil,
        recovery: String? = nil,
        keys: [String] = []
    ) {
        self.error = error
        self.message = message
        self.code = code
        self.errorCode = errorCode
        self.maxBytes = maxBytes
        self.correlationId = correlationId
        self.retryable = retryable
        self.methods = methods
        self.lockedUntil = lockedUntil
        self.currentRevision = currentRevision
        self.archivedChannelId = archivedChannelId
        self.archivedChannelName = archivedChannelName
        self.canUnarchiveArchivedChannel = canUnarchiveArchivedChannel
        self.issues = issues
        self.names = names
        self.capacityLimit = capacityLimit
        self.recovery = recovery
        self.keys = keys
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        error = container.lenient(.error)
        message = container.lenient(.message)
        code = container.lenient(.code)
        errorCode = container.lenient(.errorCode)
        maxBytes = container.flexibleInt64(.maxBytes)
        correlationId = container.lenient(.correlationId)
        retryable = container.lenient(.retryable)
        methods = container.lenient(.methods)
        lockedUntil = container.lenient(.lockedUntil)
        currentRevision = container.flexibleInt64(.currentRevision)
        archivedChannelId = container.lenient(.archivedChannelId)
        archivedChannelName = container.lenient(.archivedChannelName)
        canUnarchiveArchivedChannel = container.lenient(.canUnarchiveArchivedChannel)
        issues = container.lenient(.issues)
        names = container.lenient(.names)
        capacityLimit = container.lenient(.capacityLimit)
        recovery = container.lenient(.recovery)
        let any = try decoder.container(keyedBy: AnyCodingKey.self)
        keys = any.allKeys.map(\.stringValue).sorted()
    }

    static func parse(_ data: Data) -> ServerErrorBody? {
        guard !data.isEmpty else { return nil }
        return try? RaftJSON.decode(ServerErrorBody.self, from: data)
    }

    /// The person-readable sentence the server sent, if any.
    var displayMessage: String? {
        [error, message].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
    }
}

enum APIError: Error, Sendable, Equatable {
    /// No response (offline, DNS, TLS, timeout). The payload is URLError's description.
    case transport(String)
    /// A non-2xx answer.
    case http(status: Int, body: ServerErrorBody?, traceId: String?)
    /// A 2xx answer whose body did not match the expected shape.
    case decoding(path: String, detail: String, traceId: String?)
    /// The refresh token was rejected (or a retried request answered 401 again): sign in again.
    case sessionExpired
    /// The call needs a session and there is none.
    case notSignedIn
    /// The server needs the second factor before this call can proceed.
    case secondFactorRequired(SecondFactorChallenge)

    var status: Int? {
        if case .http(let status, _, _) = self { return status }
        return nil
    }

    /// `transport` payloads callers tell apart: the request got no answer in time, or the device
    /// itself has no connection.
    static let timedOutDetail = "The request timed out."
    static let offlineDetail = "The Internet connection appears to be offline."

    static func fromTransport(_ error: Error) -> APIError {
        guard let error = error as? URLError else { return .transport(String(describing: error)) }
        switch error.code {
        case .timedOut: return .transport(timedOutDetail)
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: return .transport(offlineDetail)
        default: return .transport(error.localizedDescription)
        }
    }

    /// The server (or the way to it) took too long; the device is connected.
    var isTimeout: Bool {
        if case .transport(let detail) = self { return detail == Self.timedOutDetail }
        return serverCode == "SEARCH_TIMEOUT" || status == 408 || status == 504
    }

    /// The device has no connection.
    var isDeviceOffline: Bool { self == .transport(Self.offlineDetail) }

    var serverCode: String? {
        if case .http(_, let body, _) = self { return body?.code ?? body?.errorCode }
        return nil
    }

    var traceId: String? {
        switch self {
        case .http(_, let body, let traceId): return traceId ?? body?.correlationId
        case .decoding(_, _, let traceId): return traceId
        default: return nil
        }
    }

    /// The refusal sentence the server sent with a non-2xx answer (shown as is in toasts).
    var serverSentence: String? {
        if case .http(_, let body, _) = self { return body?.displayMessage }
        return nil
    }

    /// The task's current revision from a 409 body.
    var currentRevision: Int64? {
        if case .http(_, let body, _) = self { return body?.currentRevision }
        return nil
    }

    /// The decoded server error body, if any.
    var serverBody: ServerErrorBody? {
        if case .http(_, let body, _) = self { return body }
        return nil
    }
}

extension APIError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .transport(let detail):
            return "Network error: \(detail)"
        case .http(let status, let body, let traceId):
            var text = "HTTP \(status)"
            if let code = body?.code { text += " \(code)" }
            if let message = body?.displayMessage { text += ": \(message)" }
            if let traceId { text += " (trace \(traceId))" }
            return text
        case .decoding(let path, let detail, _):
            return "Unexpected response from \(path): \(detail)"
        case .sessionExpired:
            return "Your session expired. Sign in again."
        case .notSignedIn:
            return "Not signed in."
        case .secondFactorRequired:
            return "Two-step verification required."
        }
    }
}
