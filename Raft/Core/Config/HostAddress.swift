import Foundation

/// The addresses typed on the sign-in page's Host sheet: normalization and validation.
enum HostAddress {
    enum Problem: Error, Equatable, Sendable {
        /// Nothing typed.
        case empty
        /// Not an http(s) address with a host.
        case format
    }

    /// `raft.acme.dev` → `https://raft.acme.dev`; trims spaces, lowercases scheme and host, drops a
    /// trailing slash, query and fragment. Only http and https with a host (letters, digits, `-`,
    /// `.`, or an IPv6 literal) and an optional port pass; credentials in the address do not.
    static func normalize(_ input: String) -> Result<URL, Problem> {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.empty) }
        guard !trimmed.contains(where: { $0.isWhitespace }) else { return .failure(.format) }
        let text: String
        if let range = trimmed.range(of: "://") {
            let scheme = trimmed[..<range.lowerBound].lowercased()
            guard scheme == "https" || scheme == "http" else { return .failure(.format) }
            text = scheme + trimmed[range.lowerBound...]
        } else {
            // No scheme: `host`, `host/path` or `host:8443`. A colon before the path that is not a
            // port means another scheme (`mailto:x`, `ftp:/x`).
            let hostPart = trimmed.prefix { $0 != "/" }
            if let colon = hostPart.firstIndex(of: ":") {
                let port = hostPart[hostPart.index(after: colon)...]
                guard !port.isEmpty, port.allSatisfy(\.isNumber) else { return .failure(.format) }
            }
            text = "https://" + trimmed
        }
        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = components.host, isValidHost(host),
              components.user == nil, components.password == nil else {
            return .failure(.format)
        }
        if let port = components.port, !(1...65535).contains(port) { return .failure(.format) }
        components.scheme = scheme
        components.host = host.lowercased()
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        components.path = path
        components.query = nil
        components.fragment = nil
        guard let url = components.url else { return .failure(.format) }
        return .success(url)
    }

    private static func isValidHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253 else { return false }
        if host.contains(":") {
            // An IPv6 literal (with or without its brackets).
            return host.allSatisfy { $0.isHexDigit || $0 == ":" || $0 == "." || $0 == "[" || $0 == "]" }
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        return labels.allSatisfy { label in
            !label.isEmpty && label.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "-" }
        }
    }

    /// `https://raft.acme.dev/x` → `raft.acme.dev`; a non-default port stays (`host:8443`).
    static func displayHost(_ url: URL) -> String {
        guard let host = url.host() else { return url.absoluteString }
        if let port = url.port {
            let isDefault = (url.scheme == "https" && port == 443) || (url.scheme == "http" && port == 80)
            if !isDefault { return "\(host):\(port)" }
        }
        return host
    }
}

/// Which Host sheet field a problem belongs to.
enum HostField: Sendable, Hashable {
    case web
    case api
}

/// Why "Connect and save" did not save.
enum HostCheckError: Error, Equatable, Sendable {
    case empty(HostField)
    case format(HostField)
    /// No answer (DNS, refused, timeout, offline).
    case unreachable(HostField)
    /// It answered, but not as a Raft API.
    case notRaft
    /// The secure connection failed (certificate, TLS, plain http refused by ATS).
    case insecure(HostField)

    var field: HostField {
        switch self {
        case .empty(let field), .format(let field), .unreachable(let field), .insecure(let field): field
        case .notRaft: .api
        }
    }
}

/// Checks a custom host before it is saved. Reads only, signed out:
/// - the web address: any HTTP answer counts (the page is the web app; its routes vary);
/// - the API: `GET <api>/api/version`, the server's unauthenticated build identity
///   (`{"version":"1.39.1","sha":"55da…","builtAt":…,"branch":…}` on api.raft.build). The old
///   app's self-hosted check (`SharedServerVersionGate`) reads the same endpoint. A Raft server
///   answers 2xx JSON with a `version` string or a hex `sha`, or 503 `build_identity_unavailable`
///   when the build identity is not configured; anything else (an HTML 404, another JSON) is not Raft.
struct HostProbe: Sendable {
    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    let fetch: Fetch
    var timeout: TimeInterval = 15

    static let live: HostProbe = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration)
        return HostProbe { request in try await session.data(for: request) }
    }()

    /// Normalizes both fields (errors in field order), then checks them. Returns the custom
    /// environment to save. Throws `HostCheckError`, or `CancellationError` when cancelled.
    func check(web webInput: String, api apiInput: String, appInfo: AppInfo = .current) async throws -> RaftEnvironment {
        let web: URL
        switch HostAddress.normalize(webInput) {
        case .success(let url): web = url
        case .failure(.empty): throw HostCheckError.empty(.web)
        case .failure(.format): throw HostCheckError.format(.web)
        }
        let api: URL
        switch HostAddress.normalize(apiInput) {
        case .success(let url): api = url
        case .failure(.empty): throw HostCheckError.empty(.api)
        case .failure(.format): throw HostCheckError.format(.api)
        }
        let environment = RaftEnvironment.custom(web: web, api: api)
        async let webResult = reach(web, field: .web, appInfo: appInfo)
        async let apiResult = identity(environment, appInfo: appInfo)
        let (webProblem, apiProblem) = try await (webResult, apiResult)
        if let problem = webProblem ?? apiProblem { throw problem }
        return environment
    }

    private func request(_ url: URL, appInfo: AppInfo) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.setValue(appInfo.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func reach(_ url: URL, field: HostField, appInfo: AppInfo) async throws -> HostCheckError? {
        do {
            _ = try await fetch(request(url, appInfo: appInfo))
            return nil
        } catch {
            return try Self.classify(error, field: field)
        }
    }

    private func identity(_ environment: RaftEnvironment, appInfo: AppInfo) async throws -> HostCheckError? {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await fetch(request(environment.apiURL(path: "version"), appInfo: appInfo))
        } catch {
            return try Self.classify(error, field: .api)
        }
        guard let http = response as? HTTPURLResponse else { return .notRaft }
        return Self.isRaftVersionAnswer(status: http.statusCode, body: data) ? nil : .notRaft
    }

    /// `GET api/version` as a Raft server answers it.
    static func isRaftVersionAnswer(status: Int, body: Data) -> Bool {
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return false }
        if status == 503, (object["code"] as? String) == "build_identity_unavailable" { return true }
        guard (200..<300).contains(status) else { return false }
        if let version = object["version"] as? String, !version.trimmingCharacters(in: .whitespaces).isEmpty { return true }
        if let sha = object["sha"] as? String, (7...40).contains(sha.count), sha.allSatisfy(\.isHexDigit) { return true }
        return false
    }

    /// A failed request: cancellation passes through; TLS / certificate / ATS failures are
    /// `insecure`; everything else is `unreachable`.
    static func classify(_ error: Error, field: HostField) throws -> HostCheckError {
        if error is CancellationError { throw error }
        guard let error = error as? URLError else { return .unreachable(field) }
        switch error.code {
        case .cancelled:
            throw CancellationError()
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
             .clientCertificateRequired, .appTransportSecurityRequiresSecureConnection:
            return .insecure(field)
        default:
            return .unreachable(field)
        }
    }
}
