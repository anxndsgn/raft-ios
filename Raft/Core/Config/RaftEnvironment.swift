import Foundation

/// A Raft deployment the app talks to.
struct RaftEnvironment: Sendable, Hashable, Codable, Identifiable {
    enum Kind: String, Sendable, Codable, CaseIterable {
        case production
        case staging
        /// A self-hosted deployment the person entered on the sign-in page (Host → Custom).
        case custom

        /// The built-in deployments (the hidden debug switch).
        static let builtIn: [Kind] = [.production, .staging]
    }

    let kind: Kind
    /// REST base, ending in `/api/`; every API path is relative to it.
    let apiBaseURL: URL
    /// Socket.IO origin (`/socket.io/` is appended by the realtime client).
    let socketBaseURL: URL
    let webURL: URL

    var id: String { sessionKey }

    var displayName: String {
        switch kind {
        case .production: "Production"
        case .staging: "Staging"
        case .custom: webURL.host() ?? "Custom"
        }
    }

    /// Keychain account of this deployment's session. Each host keeps its own sign-in: the
    /// built-ins by kind (the keys sessions were always saved under), a custom host by its API
    /// base URL, so two custom hosts never share tokens either.
    var sessionKey: String {
        switch kind {
        case .production, .staging: "session.\(kind.rawValue)"
        case .custom: "session.custom.\(apiBaseURL.absoluteString.lowercased())"
        }
    }

    /// The web address shown to people (`raft.acme.dev`, `app.raft.build`): host plus a
    /// non-default port, no scheme or path.
    var webDisplayHost: String { HostAddress.displayHost(webURL) }

    static let production = RaftEnvironment(
        kind: .production,
        apiBaseURL: URL(string: "https://api.raft.build/api/")!,
        socketBaseURL: URL(string: "https://api.raft.build")!,
        webURL: URL(string: "https://app.raft.build")!
    )

    static let staging = RaftEnvironment(
        kind: .staging,
        apiBaseURL: URL(string: "https://api-aws-staging.botiverse.dev/api/")!,
        socketBaseURL: URL(string: "https://api-aws-staging.botiverse.dev")!,
        webURL: URL(string: "https://raft-app-staging.botiverse.dev")!
    )

    /// A built-in deployment (`.custom` has no fixed address: production stands in).
    static func of(_ kind: Kind) -> RaftEnvironment {
        switch kind {
        case .production, .custom: .production
        case .staging: .staging
        }
    }

    /// A self-hosted deployment from its normalized web and API addresses (`HostAddress`).
    /// The REST base is the API address + `/api/` (kept once when the address already ends in
    /// `/api`); the realtime origin is the API address's origin, which the realtime client
    /// turns into `wss://<host>/socket.io/` exactly as for production (`api.raft.build`).
    static func custom(web: URL, api: URL) -> RaftEnvironment {
        var path = api.path()
        while path.hasSuffix("/") { path.removeLast() }
        if !path.lowercased().hasSuffix("/api") { path += "/api" }
        var base = URLComponents(url: api, resolvingAgainstBaseURL: false) ?? URLComponents()
        base.path = path + "/"
        base.query = nil
        base.fragment = nil
        var origin = base
        origin.path = ""
        return RaftEnvironment(
            kind: .custom,
            apiBaseURL: base.url ?? api,
            socketBaseURL: origin.url ?? api,
            webURL: web
        )
    }

    /// `apiBaseURL` + a relative path (`channels/dm`), with query items.
    func apiURL(path: String, query: [URLQueryItem] = []) -> URL {
        let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
        let url = URL(string: trimmed, relativeTo: apiBaseURL)?.absoluteURL ?? apiBaseURL.appendingPathComponent(trimmed)
        guard !query.isEmpty, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.queryItems = (components.queryItems ?? []) + query
        // `+` is legal in a query but servers read it as a space; encode it.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url ?? url
    }
}

/// Which deployment the app talks to, saved on this device only (UserDefaults): the host the
/// person chose on the sign-in page (Official or Custom, with the custom addresses) and the
/// hidden debug switch that makes "Official" mean staging. Sessions are kept per host in the
/// Keychain (`RaftEnvironment.sessionKey`), so switching never mixes tokens across deployments
/// and switching back finds the earlier sign-in.
final class EnvironmentStore: @unchecked Sendable {
    // @unchecked: UserDefaults is thread-safe; the only state is the defaults instance.
    private let defaults: UserDefaults
    private static let key = "raft.environment"
    private static let hostKey = "raft.host"
    private static let customWebKey = "raft.host.custom.web"
    private static let customAPIKey = "raft.host.custom.api"

    enum Host: String, Sendable {
        case official
        case custom
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The official deployment: production, or staging under the hidden debug switch.
    var official: RaftEnvironment {
        let kind = defaults.string(forKey: Self.key).flatMap(RaftEnvironment.Kind.init(rawValue:)) ?? .production
        return .of(kind)
    }

    /// The saved custom addresses (also kept while Official is in use, to prefill the sheet).
    var customAddresses: (web: URL, api: URL)? {
        guard let web = defaults.string(forKey: Self.customWebKey).flatMap(URL.init(string:)),
              let api = defaults.string(forKey: Self.customAPIKey).flatMap(URL.init(string:)) else { return nil }
        return (web, api)
    }

    var host: Host {
        guard defaults.string(forKey: Self.hostKey) == Host.custom.rawValue, customAddresses != nil else { return .official }
        return .custom
    }

    var current: RaftEnvironment {
        if host == .custom, let custom = customAddresses { return .custom(web: custom.web, api: custom.api) }
        return official
    }

    /// The debug switch: "Official" becomes `kind` and is used from now on.
    func set(_ kind: RaftEnvironment.Kind) {
        guard kind != .custom else { return }
        defaults.set(kind.rawValue, forKey: Self.key)
        defaults.set(Host.official.rawValue, forKey: Self.hostKey)
    }

    func useOfficial() {
        defaults.set(Host.official.rawValue, forKey: Self.hostKey)
    }

    /// Saves the (normalized, verified) custom addresses and uses them from now on.
    func useCustom(web: URL, api: URL) {
        defaults.set(web.absoluteString, forKey: Self.customWebKey)
        defaults.set(api.absoluteString, forKey: Self.customAPIKey)
        defaults.set(Host.custom.rawValue, forKey: Self.hostKey)
    }
}
