import CryptoKit
import Foundation

/// Multi-account limits shared across storage, orchestration, and UI.
enum AccountLimits {
    static let maxAccounts = 5
}

/// One signed-in (or expired-pending-reauth) account kept on this device.
/// Identity is deterministic per `(environment.sessionKey, userId)`, so signing into the same
/// account on the same host updates the existing slot instead of creating a duplicate, while the
/// same `userId` on a different host keeps an independent slot.
struct AccountRecord: Sendable, Hashable, Codable, Identifiable {
    /// Deterministic id (`acct_<32 hex>`) derived from `(environment.sessionKey, userId)`.
    var id: String
    var environment: RaftEnvironment
    var userId: String
    var email: String?
    var displayName: String?
    var name: String?
    var avatarUrl: String?
    /// Keychain key storing this account's `StoredSession` (`account.session.<id>`).
    var sessionKey: String
    /// Set when the account's refresh token was rejected; the row stays in the list as "Sign in again".
    var needsReauth: Bool
    /// When the account was added or migrated; list ordering stays stable across switches.
    var addedAt: Date
    /// Mirror of `StoredSession.selectedServerId` for quick reference without decoding the session blob.
    var lastSelectedServerId: String?

    init(
        id: String? = nil,
        environment: RaftEnvironment,
        userId: String,
        email: String? = nil,
        displayName: String? = nil,
        name: String? = nil,
        avatarUrl: String? = nil,
        sessionKey: String? = nil,
        needsReauth: Bool = false,
        addedAt: Date = Date(),
        lastSelectedServerId: String? = nil
    ) {
        let resolvedId = id ?? Self.makeId(environment: environment, userId: userId)
        self.id = resolvedId
        self.environment = environment
        self.userId = userId
        self.email = email
        self.displayName = displayName
        self.name = name
        self.avatarUrl = avatarUrl
        self.sessionKey = sessionKey ?? Self.sessionKey(for: resolvedId)
        self.needsReauth = needsReauth
        self.addedAt = addedAt
        self.lastSelectedServerId = lastSelectedServerId
    }

    init(
        environment: RaftEnvironment,
        session: StoredSession,
        addedAt: Date = Date(),
        needsReauth: Bool = false
    ) {
        self.init(
            environment: environment,
            userId: session.user.id,
            email: session.user.email,
            displayName: session.user.displayName,
            name: session.user.name,
            avatarUrl: session.user.avatarUrl,
            needsReauth: needsReauth,
            addedAt: addedAt,
            lastSelectedServerId: session.selectedServerId
        )
    }

    /// Display name, then name, then email, then userId.
    var visibleName: String {
        [displayName, name, email]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? userId
    }

    /// Short host domain shown under the account name (`app.raft.build`, `raft.acme.dev`).
    var hostDisplay: String { environment.webDisplayHost }

    /// Deterministic UUID for `WKWebsiteDataStore(forIdentifier:)`.
    var webDataStoreIdentifier: UUID {
        Self.webDataStoreIdentifier(forAccountId: id)
    }

    mutating func updateProfile(from session: StoredSession) {
        email = session.user.email ?? email
        displayName = session.user.displayName
        name = session.user.name
        avatarUrl = session.user.avatarUrl
        lastSelectedServerId = session.selectedServerId ?? lastSelectedServerId
    }

    static func makeId(environment: RaftEnvironment, userId: String) -> String {
        let input = "\(environment.sessionKey)|\(userId)"
        let digest = SHA256.hash(data: Data(input.utf8))
        let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return "acct_\(hex)"
    }

    static func sessionKey(for id: String) -> String {
        "account.session.\(id)"
    }

    /// Deterministic RFC 4122 UUID derived from `accountId` for `WKWebsiteDataStore(forIdentifier:)`.
    static func webDataStoreIdentifier(forAccountId accountId: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data("raft.wkdatastore.\(accountId)".utf8)))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}

/// The persisted list of accounts on this device and whichever one is currently active.
struct AccountRegistry: Sendable, Hashable, Codable {
    static let currentVersion = 1

    var version: Int = currentVersion
    /// Ordered by addition/migration time; switching accounts never reorders this list.
    var accounts: [AccountRecord] = []
    var activeAccountId: String?

    init(version: Int = currentVersion, accounts: [AccountRecord] = [], activeAccountId: String? = nil) {
        self.version = version
        self.accounts = accounts
        self.activeAccountId = activeAccountId
    }

    var activeAccount: AccountRecord? {
        guard let activeAccountId else { return nil }
        return accounts.first { $0.id == activeAccountId }
    }

    var isAtLimit: Bool { accounts.count >= AccountLimits.maxAccounts }

    var hasExpiredAccounts: Bool { accounts.contains(where: \.needsReauth) }

    var availableAccounts: [AccountRecord] { accounts.filter { !$0.needsReauth } }

    func account(id: String) -> AccountRecord? {
        accounts.first { $0.id == id }
    }

    func account(environment: RaftEnvironment, userId: String) -> AccountRecord? {
        let id = AccountRecord.makeId(environment: environment, userId: userId)
        return account(id: id)
    }

    /// The next non-expired account in stable list order after `excludedId` (wrapping around),
    /// or nil when no other non-expired account remains.
    func nextAvailableAccount(excluding excludedId: String) -> AccountRecord? {
        guard accounts.count > 1 else { return nil }
        if let index = accounts.firstIndex(where: { $0.id == excludedId }) {
            let tail = accounts[(index + 1)...]
            let head = accounts[..<index]
            return (Array(tail) + Array(head)).first { !$0.needsReauth }
        }
        return accounts.first { $0.id != excludedId && !$0.needsReauth }
    }

    /// True when another saved account has the exact same visible name (case-insensitive),
    /// so the switcher subtitle disambiguates with `{email} · {host}`.
    func needsEmailDisambiguation(for account: AccountRecord) -> Bool {
        let normalized = account.visibleName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return false }
        return accounts.filter {
            $0.visibleName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalized
        }.count > 1
    }

    /// Subtitle for the switcher row: `{host}`, or `{email} · {host}` when two accounts share a display name.
    func switcherSubtitle(for account: AccountRecord) -> String {
        if needsEmailDisambiguation(for: account),
           let email = account.email?.trimmingCharacters(in: .whitespacesAndNewlines),
           !email.isEmpty,
           email.caseInsensitiveCompare(account.visibleName) != .orderedSame {
            return "\(email) · \(account.hostDisplay)"
        }
        return account.hostDisplay
    }
}

/// Keychain-backed store for `AccountRegistry` and per-account `StoredSession`s, plus idempotent
/// Build 19 upgrade migration.
struct AccountVault: Sendable {
    static let registryKey = "accounts.registry.v1"

    let secure: any SecureStore
    let sessions: SessionVault

    init(secure: any SecureStore = KeychainStore()) {
        self.secure = secure
        self.sessions = SessionVault(secure: secure)
    }

    func loadRegistry() -> AccountRegistry? {
        guard let data = try? secure.data(for: Self.registryKey) else { return nil }
        return try? JSONDecoder().decode(AccountRegistry.self, from: data)
    }

    func saveRegistry(_ registry: AccountRegistry) throws {
        try secure.set(try JSONEncoder().encode(registry), for: Self.registryKey)
    }

    func loadSession(for account: AccountRecord) -> StoredSession? {
        sessions.load(key: account.sessionKey)
    }

    func loadSession(accountId: String) -> StoredSession? {
        sessions.load(key: AccountRecord.sessionKey(for: accountId))
    }

    func saveSession(_ session: StoredSession, for account: AccountRecord) throws {
        try sessions.save(session, key: account.sessionKey)
    }

    func clearSession(for account: AccountRecord) {
        sessions.clear(key: account.sessionKey)
    }

    func clearSession(accountId: String) {
        sessions.clear(key: AccountRecord.sessionKey(for: accountId))
    }

    /// Preserves the existing installation id across Build 19 upgrades.
    func installationId() -> String {
        sessions.installationId()
    }

    /// Migrates Build 19 per-host sessions (`session.production`, `session.staging`,
    /// `session.custom.<apiBase>`) into `AccountRegistry` on first launch after upgrade.
    ///
    /// - The Build 19 currently active host (`environmentStore.current`) is always migrated first
    ///   and becomes both index 0 and `activeAccountId`.
    /// - Any other host that held a Build 19 session (e.g. Official + Custom) is also migrated,
    ///   up to `AccountLimits.maxAccounts`.
    /// - Installation id (`installation-id`) is preserved untouched.
    /// - Idempotent: once `accounts.registry.v1` exists, returns it without re-migrating.
    @discardableResult
    func migrateIfNeeded(environmentStore: EnvironmentStore) -> AccountRegistry {
        if let existing = loadRegistry() {
            return existing
        }

        // Candidate Build 19 environments, ordered with the active deployment first.
        var candidates: [RaftEnvironment] = []
        var seenKeys: Set<String> = []
        func appendCandidate(_ env: RaftEnvironment) {
            if seenKeys.insert(env.sessionKey).inserted {
                candidates.append(env)
            }
        }

        appendCandidate(environmentStore.current)
        appendCandidate(environmentStore.official)
        appendCandidate(.production)
        appendCandidate(.staging)
        if let custom = environmentStore.customAddresses {
            appendCandidate(.custom(web: custom.web, api: custom.api))
        }
        for saved in environmentStore.savedCustomHosts {
            appendCandidate(saved.environment)
        }

        var migratedAccounts: [AccountRecord] = []
        var migratedLegacyKeys: [String] = []
        var seenAccountIds: Set<String> = []

        for env in candidates {
            guard migratedAccounts.count < AccountLimits.maxAccounts else { break }
            guard let legacySession = sessions.load(env) else { continue }
            let record = AccountRecord(
                environment: env,
                session: legacySession,
                addedAt: legacySession.signedInAt,
                needsReauth: false
            )
            guard seenAccountIds.insert(record.id).inserted else { continue }
            do {
                try saveSession(legacySession, for: record)
                migratedAccounts.append(record)
                migratedLegacyKeys.append(env.sessionKey)
                if env.kind == .custom {
                    environmentStore.recordCustomHost(web: env.webURL, api: env.customAPIAddress)
                }
            } catch {
                // Keep legacy key untouched if writing the per-account session fails.
                continue
            }
        }

        let registry = AccountRegistry(
            accounts: migratedAccounts,
            activeAccountId: migratedAccounts.first?.id
        )

        do {
            try saveRegistry(registry)
            // Only remove legacy keys once both the per-account sessions and registry are persisted.
            for legacyKey in migratedLegacyKeys {
                sessions.clear(key: legacyKey)
            }
        } catch {
            // Leave legacy keys intact so the next launch can retry cleanly.
        }

        return registry
    }
}
