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

    /// The API address a custom environment was made from (its REST base without `/api/`).
    var customAPIAddress: URL {
        var components = URLComponents(url: apiBaseURL, resolvingAgainstBaseURL: false)
        var path = components?.path ?? ""
        while path.hasSuffix("/") { path.removeLast() }
        if path.lowercased().hasSuffix("/api") { path.removeLast(4) }
        components?.path = path
        return components?.url ?? apiBaseURL
    }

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

/// A verified custom deployment address saved on this device so people can reuse multiple
/// self-hosted Raft deployments when adding or switching accounts.
struct SavedCustomHost: Sendable, Hashable, Codable, Identifiable {
    var webURL: URL
    var apiURL: URL
    var lastUsedAt: Date

    var id: String { environment.sessionKey }
    var displayHost: String { HostAddress.displayHost(webURL) }
    var environment: RaftEnvironment { .custom(web: webURL, api: apiURL) }

    init(webURL: URL, apiURL: URL, lastUsedAt: Date = Date()) {
        self.webURL = webURL
        self.apiURL = apiURL
        self.lastUsedAt = lastUsedAt
    }
}

/// Which deployment the app talks to, saved on this device only (UserDefaults): the host the
/// person chose on the sign-in page (Official or Custom, with the custom addresses), the history
/// of saved custom hosts, and the hidden debug switch that makes "Official" mean staging.
final class EnvironmentStore: @unchecked Sendable {
    // @unchecked: UserDefaults is thread-safe; the only state is the defaults instance.
    private let defaults: UserDefaults
    private static let key = "raft.environment"
    private static let hostKey = "raft.host"
    private static let customWebKey = "raft.host.custom.web"
    private static let customAPIKey = "raft.host.custom.api"
    private static let savedCustomHostsKey = "raft.host.custom.saved"
    private static let maxSavedCustomHosts = 20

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

    /// The most recently used custom addresses (also kept while Official is in use, to prefill the sheet).
    var customAddresses: (web: URL, api: URL)? {
        guard let web = defaults.string(forKey: Self.customWebKey).flatMap(URL.init(string:)),
              let api = defaults.string(forKey: Self.customAPIKey).flatMap(URL.init(string:)) else { return nil }
        return (web, api)
    }

    /// All saved custom hosts on this device, most recently used first. Includes the Build 19 single
    /// custom host if not yet recorded in the list.
    var savedCustomHosts: [SavedCustomHost] {
        var hosts: [SavedCustomHost]
        if let data = defaults.data(forKey: Self.savedCustomHostsKey),
           let decoded = try? JSONDecoder().decode([SavedCustomHost].self, from: data) {
            hosts = decoded
        } else {
            hosts = []
        }
        if let legacy = customAddresses {
            let entry = SavedCustomHost(webURL: legacy.web, apiURL: legacy.api, lastUsedAt: .distantPast)
            if !hosts.contains(where: { $0.id == entry.id }) {
                hosts.append(entry)
            }
        }
        return hosts.sorted { $0.lastUsedAt > $1.lastUsedAt }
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
        recordCustomHost(web: web, api: api)
    }

    /// Records a custom host in the device's saved-hosts history without switching the active host.
    func recordCustomHost(web: URL, api: URL, now: Date = Date()) {
        let entry = SavedCustomHost(webURL: web, apiURL: api, lastUsedAt: now)
        var hosts = savedCustomHosts.filter { $0.id != entry.id }
        hosts.insert(entry, at: 0)
        if hosts.count > Self.maxSavedCustomHosts {
            hosts = Array(hosts.prefix(Self.maxSavedCustomHosts))
        }
        if let data = try? JSONEncoder().encode(hosts) {
            defaults.set(data, forKey: Self.savedCustomHostsKey)
        }
    }

    /// Removes a saved custom host by its `id`.
    func removeCustomHost(id: String) {
        let hosts = savedCustomHosts.filter { $0.id != id }
        if let data = try? JSONEncoder().encode(hosts) {
            defaults.set(data, forKey: Self.savedCustomHostsKey)
        }
        if let legacy = customAddresses,
           SavedCustomHost(webURL: legacy.web, apiURL: legacy.api).id == id {
            if let replacement = hosts.first {
                defaults.set(replacement.webURL.absoluteString, forKey: Self.customWebKey)
                defaults.set(replacement.apiURL.absoluteString, forKey: Self.customAPIKey)
            } else {
                defaults.removeObject(forKey: Self.customWebKey)
                defaults.removeObject(forKey: Self.customAPIKey)
                if defaults.string(forKey: Self.hostKey) == Host.custom.rawValue {
                    defaults.set(Host.official.rawValue, forKey: Self.hostKey)
                }
            }
        }
    }
}
