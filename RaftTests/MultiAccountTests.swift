import Foundation
import Testing
import UIKit
@testable import Raft

private func makeTestSession(
    userId: String,
    name: String,
    email: String,
    serverId: String = "srv-1",
    serverName: String = "Acme",
    accessToken: String = "tok-access",
    refreshToken: String = "tok-refresh"
) -> StoredSession {
    let user = AuthUser(id: userId, email: email, name: name, displayName: name, avatarUrl: nil)
    let server = AuthServer(id: serverId, name: serverName, slug: serverName.lowercased(), role: "member")
    let tokens = TokenPair(accessToken: accessToken, refreshToken: refreshToken)
    return StoredSession(
        user: user,
        tokens: tokens,
        servers: [server],
        selectedServerId: serverId,
        signedInAt: Date(timeIntervalSince1970: 1_700_000_000)
    )
}

private let acmeEnv = RaftEnvironment.custom(
    web: URL(string: "https://raft.acme.dev")!,
    api: URL(string: "https://api.raft.acme.dev")!
)

private let betaEnv = RaftEnvironment.custom(
    web: URL(string: "https://raft.beta.dev")!,
    api: URL(string: "https://api.raft.beta.dev")!
)

// MARK: AccountRecord & Registry

struct AccountRecordAndRegistryTests {
    @Test func identityScopingByHostAndUserId() {
        let prodA1 = AccountRecord.makeId(environment: .production, userId: "u-1")
        let prodA2 = AccountRecord.makeId(environment: .production, userId: "u-1")
        let prodB = AccountRecord.makeId(environment: .production, userId: "u-2")
        let acmeA = AccountRecord.makeId(environment: acmeEnv, userId: "u-1")

        #expect(prodA1 == prodA2)
        #expect(prodA1 != prodB)
        #expect(prodA1 != acmeA)
        #expect(AccountRecord.webDataStoreIdentifier(forAccountId: prodA1) == AccountRecord.webDataStoreIdentifier(forAccountId: prodA2))
        #expect(AccountRecord.webDataStoreIdentifier(forAccountId: prodA1) != AccountRecord.webDataStoreIdentifier(forAccountId: prodB))
        #expect(AccountRecord.webDataStoreIdentifier(forAccountId: prodA1) != AccountRecord.webDataStoreIdentifier(forAccountId: acmeA))
    }

    @Test func disambiguatesDuplicateVisibleNamesWithEmailAndHost() {
        let a = AccountRecord(environment: .production, session: makeTestSession(userId: "u-1", name: "Alex Chen", email: "alex@personal.me"))
        let b = AccountRecord(environment: .production, session: makeTestSession(userId: "u-2", name: "Alex Chen", email: "alex@acme.com"))
        let c = AccountRecord(environment: acmeEnv, session: makeTestSession(userId: "u-3", name: "Maya Lin", email: "maya@acme.com"))
        let registry = AccountRegistry(accounts: [a, b, c], activeAccountId: a.id)

        #expect(registry.needsEmailDisambiguation(for: a) == true)
        #expect(registry.needsEmailDisambiguation(for: b) == true)
        #expect(registry.needsEmailDisambiguation(for: c) == false)
        #expect(registry.switcherSubtitle(for: a) == "alex@personal.me · app.raft.build")
        #expect(registry.switcherSubtitle(for: b) == "alex@acme.com · app.raft.build")
        #expect(registry.switcherSubtitle(for: c) == "raft.acme.dev")
    }

    @Test func nextAvailableAccountWrapsAndSkipsExpired() {
        let a = AccountRecord(environment: .production, session: makeTestSession(userId: "u-1", name: "One", email: "1@a.com"))
        let b = AccountRecord(environment: .production, session: makeTestSession(userId: "u-2", name: "Two", email: "2@a.com"), needsReauth: true)
        let c = AccountRecord(environment: acmeEnv, session: makeTestSession(userId: "u-3", name: "Three", email: "3@a.com"))
        let registry = AccountRegistry(accounts: [a, b, c], activeAccountId: a.id)

        #expect(registry.nextAvailableAccount(excluding: a.id)?.id == c.id)
        #expect(registry.nextAvailableAccount(excluding: c.id)?.id == a.id)

        let allOthersExpired = AccountRegistry(
            accounts: [a, b, AccountRecord(environment: acmeEnv, session: makeTestSession(userId: "u-3", name: "Three", email: "3@a.com"), needsReauth: true)],
            activeAccountId: a.id
        )
        #expect(allOthersExpired.nextAvailableAccount(excluding: a.id) == nil)
    }

    @Test func limitIsFiveAccounts() {
        let accounts = (1...5).map { idx in
            AccountRecord(environment: .production, session: makeTestSession(userId: "u-\(idx)", name: "User \(idx)", email: "u\(idx)@a.com"))
        }
        let four = AccountRegistry(accounts: Array(accounts.prefix(4)), activeAccountId: accounts[0].id)
        let five = AccountRegistry(accounts: accounts, activeAccountId: accounts[0].id)
        #expect(four.isAtLimit == false)
        #expect(five.isAtLimit == true)
    }
}

// MARK: Build 19 Migration & Saved Custom Hosts

struct AccountMigrationAndHostsTests {
    @Test func build19MigrationPromotesActiveHostFirstAndIsIdempotent() throws {
        let secure = InMemorySecureStore()
        let defaults = UserDefaults(suiteName: "raft.tests.migration.\(UUID().uuidString)")!
        let envStore = EnvironmentStore(defaults: defaults)
        envStore.useCustom(web: acmeEnv.webURL, api: acmeEnv.customAPIAddress)

        let legacyVault = SessionVault(secure: secure)
        let installIdBefore = legacyVault.installationId()
        let customSession = makeTestSession(userId: "u-custom", name: "Custom User", email: "c@acme.dev")
        let officialSession = makeTestSession(userId: "u-official", name: "Official User", email: "o@raft.build")
        try legacyVault.save(customSession, key: acmeEnv.sessionKey)
        try legacyVault.save(officialSession, key: RaftEnvironment.production.sessionKey)

        let vault = AccountVault(secure: secure)
        let migrated = vault.migrateIfNeeded(environmentStore: envStore)

        #expect(migrated.accounts.count == 2)
        #expect(migrated.accounts[0].userId == "u-custom")
        #expect(migrated.accounts[0].environment == acmeEnv)
        #expect(migrated.activeAccountId == migrated.accounts[0].id)
        #expect(migrated.accounts[1].userId == "u-official")
        #expect(migrated.accounts[1].environment == .production)
        #expect(vault.loadSession(for: migrated.accounts[0])?.user.id == "u-custom")
        #expect(vault.loadSession(for: migrated.accounts[1])?.user.id == "u-official")
        #expect(vault.installationId() == installIdBefore)

        // Idempotent second run does not duplicate or overwrite order.
        let second = vault.migrateIfNeeded(environmentStore: envStore)
        #expect(second == migrated)
    }

    @Test func environmentStoreRemembersMultipleCustomHosts() {
        let defaults = UserDefaults(suiteName: "raft.tests.hosts.\(UUID().uuidString)")!
        let envStore = EnvironmentStore(defaults: defaults)
        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_200)

        envStore.recordCustomHost(web: acmeEnv.webURL, api: acmeEnv.customAPIAddress, now: t1)
        envStore.recordCustomHost(web: betaEnv.webURL, api: betaEnv.customAPIAddress, now: t2)

        let saved = envStore.savedCustomHosts
        #expect(saved.count == 2)
        #expect(saved[0].displayHost == "raft.beta.dev")
        #expect(saved[1].displayHost == "raft.acme.dev")

        envStore.removeCustomHost(id: saved[0].id)
        #expect(envStore.savedCustomHosts.map(\.displayHost) == ["raft.acme.dev"])
    }
}

// MARK: Per-Account Cache & Preferences Isolation

struct AccountIsolationTests {
    @Test func userDefaultsPurgeRemovesOnlyTargetAccountKeys() {
        let defaults = UserDefaults(suiteName: "raft.tests.purge.\(UUID().uuidString)")!
        let acctA = "acct_aaaa"
        let acctB = "acct_bbbb"

        defaults.set("mentions", forKey: "raft.activity.filter.\(acctA)")
        defaults.set("all", forKey: "raft.activity.filter.\(acctB)")
        defaults.set(true, forKey: "computers.offlineCollapsed.\(acctA).srv-1")
        defaults.set(true, forKey: "computers.offlineCollapsed.\(acctB).srv-1")
        defaults.set("30d", forKey: "raft.usageRange.\(acctA)")
        defaults.set("7d", forKey: "raft.usageRange.\(acctB)")
        defaults.set("group", forKey: "raft.tasks.\(acctA).srv-1.group")
        defaults.set("m-1", forKey: "raft.createAgent.lastMachine.\(acctA).srv-1")
        defaults.set(["hello"], forKey: "raft.search.recent.\(acctA).srv-1")
        defaults.set(true, forKey: "raft.termsAccepted")

        AccountDataCleaner.purgeUserDefaults(accountId: acctA, defaults: defaults)

        #expect(defaults.object(forKey: "raft.activity.filter.\(acctA)") == nil)
        #expect(defaults.object(forKey: "computers.offlineCollapsed.\(acctA).srv-1") == nil)
        #expect(defaults.object(forKey: "raft.usageRange.\(acctA)") == nil)
        #expect(defaults.object(forKey: "raft.tasks.\(acctA).srv-1.group") == nil)
        #expect(defaults.object(forKey: "raft.createAgent.lastMachine.\(acctA).srv-1") == nil)
        #expect(defaults.object(forKey: "raft.search.recent.\(acctA).srv-1") == nil)

        // Other account and global preferences remain untouched.
        #expect(defaults.string(forKey: "raft.activity.filter.\(acctB)") == "all")
        #expect(defaults.bool(forKey: "computers.offlineCollapsed.\(acctB).srv-1") == true)
        #expect(defaults.string(forKey: "raft.usageRange.\(acctB)") == "7d")
        #expect(defaults.bool(forKey: "raft.termsAccepted") == true)
    }

    @Test func homeListCachePartitionsByAccountAndServer() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("raft-home-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = HomeListCache(directory: dir)

        let chA = try RaftJSON.decode(Channel.self, from: Data(#"{"id":"c-1","name":"general","type":"public"}"#.utf8))
        let chB = try RaftJSON.decode(Channel.self, from: Data(#"{"id":"c-2","name":"secret","type":"private"}"#.utf8))

        cache.save(HomeListSnapshot(channels: [chA], directMessages: []), accountId: "acct_1", serverId: "srv-same")
        cache.save(HomeListSnapshot(channels: [chB], directMessages: []), accountId: "acct_2", serverId: "srv-same")

        #expect(cache.load(accountId: "acct_1", serverId: "srv-same")?.channels.map(\.id) == ["c-1"])
        #expect(cache.load(accountId: "acct_2", serverId: "srv-same")?.channels.map(\.id) == ["c-2"])

        cache.clear(accountId: "acct_1")
        #expect(cache.load(accountId: "acct_1", serverId: "srv-same") == nil)
        #expect(cache.load(accountId: "acct_2", serverId: "srv-same")?.channels.map(\.id) == ["c-2"])
    }

    @Test func managedURLSessionInvalidationPreventsPostInvalidationCrash() async {
        let managed = ManagedURLSession(session: CoreServices.makeIsolatedURLSession(), ownsSession: true)
        managed.invalidate()

        let request = URLRequest(url: URL(string: "https://app.raft.build/socket.io/")!)
        #expect(managed.makeWebSocketTask(with: request) == nil)

        do {
            _ = try await managed.data(for: request)
            Issue.record("Expected cancelled error after URLSession invalidation")
        } catch let error as URLError {
            #expect(error.code == .cancelled)
        } catch {
            Issue.record("Unexpected error after URLSession invalidation: \(error)")
        }
    }
}

// MARK: AppModel Multi-Account State Machine

@MainActor
struct AppModelMultiAccountTests {
    private func makeModel(
        accounts: [(RaftEnvironment, StoredSession, Bool)],
        activeIndex: Int = 0,
        transportHandler: (@Sendable (RaftEnvironment, URLRequest) async throws -> (Data, URLResponse))? = nil
    ) throws -> (AppModel, InMemorySecureStore, AccountVault) {
        let secure = InMemorySecureStore()
        let vault = AccountVault(secure: secure)
        let defaults = UserDefaults(suiteName: "raft.tests.appmodel.\(UUID().uuidString)")!
        let envStore = EnvironmentStore(defaults: defaults)

        var records: [AccountRecord] = []
        var sessionsByToken: [String: StoredSession] = [:]
        for (env, stored, needsReauth) in accounts {
            let record = AccountRecord(environment: env, session: stored, needsReauth: needsReauth)
            records.append(record)
            sessionsByToken[stored.tokens.accessToken] = stored
            try vault.saveSession(stored, for: record)
        }
        let activeId = records.indices.contains(activeIndex) ? records[activeIndex].id : nil
        let registry = AccountRegistry(accounts: records, activeAccountId: activeId)
        try vault.saveRegistry(registry)
        let tokenMap = sessionsByToken

        let makeCore: AppModel.CoreFactory = { env, key, persists in
            let transport = HTTPTransport(appInfo: testAppInfo, environment: { env }) { request in
                if let transportHandler {
                    return try await transportHandler(env, request)
                }
                let url = request.url ?? env.apiBaseURL
                let authHeader = request.value(forHTTPHeaderField: "Authorization") ?? ""
                let token = authHeader.hasPrefix("Bearer ") ? String(authHeader.dropFirst(7)) : ""
                let matched = tokenMap[token]
                let path = url.path
                let body: String
                if path.hasSuffix("/auth/me"), let user = matched?.user {
                    body = """
                    {"id":"\(user.id)","email":"\(user.email ?? "")","name":"\(user.name ?? "")","displayName":"\(user.displayName ?? "")"}
                    """
                } else if path.hasSuffix("/servers"), let servers = matched?.servers {
                    let items = servers.map { srv in
                        """
                        {"id":"\(srv.id)","name":"\(srv.name)","slug":"\(srv.slug ?? "")","role":"\(srv.role ?? "member")"}
                        """
                    }.joined(separator: ",")
                    body = "[\(items)]"
                } else {
                    body = "{}"
                }
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                return (Data(body.utf8), response)
            }
            return CoreServices.make(
                environment: env,
                sessionKey: key,
                persistsToStore: persists,
                appInfo: testAppInfo,
                secure: secure,
                transport: transport
            )
        }

        let activeRecord = registry.activeAccount
        let initialCore = makeCore(activeRecord?.environment ?? .production, activeRecord?.sessionKey, activeRecord != nil)
        let model = AppModel(
            core: initialCore,
            preferences: AppPreferences(defaults: defaults),
            environmentStore: envStore,
            tabLayout: TabLayoutStore.inMemory(),
            secure: secure,
            initialRegistry: registry,
            coreFactory: makeCore,
            draftVault: DraftVault(root: URL.temporaryDirectory.appendingPathComponent("raft-drafts-\(UUID().uuidString)", isDirectory: true))
        )
        return (model, secure, vault)
    }

    @Test func sameServerTwoAccountsSwitchRebuildsWorkspaceIdentityKey() async throws {
        let s1 = makeTestSession(userId: "u-1", name: "Alice", email: "alice@acme.com", serverId: "srv-shared", accessToken: "tok-1")
        let s2 = makeTestSession(userId: "u-2", name: "Bob", email: "bob@acme.com", serverId: "srv-shared", accessToken: "tok-2")
        let (model, _, _) = try makeModel(accounts: [(.production, s1, false), (.production, s2, false)], activeIndex: 0)

        await model.start()
        let firstKey = model.workspace?.identityKey
        #expect(model.activeAccount?.userId == "u-1")
        #expect(firstKey == "\(model.accounts[0].id)|srv-shared")

        await model.switchAccount(to: model.accounts[1].id)
        let secondKey = model.workspace?.identityKey
        #expect(model.activeAccount?.userId == "u-2")
        #expect(secondKey == "\(model.accounts[1].id)|srv-shared")
        #expect(firstKey != secondKey)
    }

    @Test func switchToRevokedAccountMarksNeedsReauthAndKeepsActiveIntact() async throws {
        let s1 = makeTestSession(userId: "u-1", name: "Alice", email: "alice@acme.com", accessToken: "tok-1", refreshToken: "ref-1")
        let s2 = makeTestSession(userId: "u-2", name: "Bob", email: "bob@acme.com", accessToken: "tok-expired", refreshToken: "ref-expired")
        let (model, _, _) = try makeModel(accounts: [(.production, s1, false), (acmeEnv, s2, false)], activeIndex: 0) { env, request in
            let url = request.url ?? env.apiBaseURL
            if env == acmeEnv {
                let response = HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                return (Data(#"{"code":"AUTH_TOKEN_EXPIRED"}"#.utf8), response)
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (Data("{}".utf8), response)
        }
        await model.start()

        await model.switchAccount(to: model.accounts[1].id)
        #expect(model.activeAccount?.userId == "u-1")
        #expect(model.accounts[1].needsReauth == true)
        #expect(model.accountSheet == .reauth(model.accounts[1]))
    }

    @Test func switchNetworkFailureKeepsActiveIntactAndShowsFailureToast() async throws {
        let s1 = makeTestSession(userId: "u-1", name: "Alice", email: "alice@acme.com", accessToken: "tok-1")
        let s2 = makeTestSession(userId: "u-2", name: "Bob", email: "bob@acme.com", accessToken: "tok-2")
        let (model, _, _) = try makeModel(accounts: [(.production, s1, false), (acmeEnv, s2, false)], activeIndex: 0) { env, request in
            if env == acmeEnv {
                throw URLError(.notConnectedToInternet)
            }
            let url = request.url ?? env.apiBaseURL
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (Data("{}".utf8), response)
        }
        await model.start()

        await model.switchAccount(to: model.accounts[1].id)
        #expect(model.activeAccount?.userId == "u-1")
        #expect(model.accounts[1].needsReauth == false)
        #expect(model.accountSheet == nil)
        #expect(model.toast?.kind == .failure)
    }

    /// A switch asks nothing; the draft is back when the person returns.
    @Test func switchKeepsDrafts() async throws {
        let s1 = makeTestSession(userId: "u-1", name: "Alice", email: "alice@acme.com", accessToken: "tok-1")
        let s2 = makeTestSession(userId: "u-2", name: "Bob", email: "bob@acme.com", accessToken: "tok-2")
        let (model, _, _) = try makeModel(accounts: [(.production, s1, false), (.production, s2, false)], activeIndex: 0)
        await model.start()

        let ws = try #require(model.workspace)
        let draft = ws.composer(forKey: "chat:c-general")
        draft.text = "half typed message"
        ws.pruneEmptyComposer(forKey: "chat:c-general")
        #expect(model.hasUnsentDrafts == true)
        #expect(ws.composer(forKey: "chat:c-general") === draft)

        await model.switchAccount(to: model.accounts[1].id)
        #expect(model.activeAccount?.userId == "u-2")
        #expect(model.hasUnsentDrafts == false)
        #expect(model.workspace?.composer(forKey: "chat:c-general").text == "")

        await model.switchAccount(to: model.accounts[0].id)
        let back = try #require(model.workspace)
        #expect(back.drafts.preview(channelId: "c-general")?.line == "half typed message")
        let again = back.composer(forKey: "chat:c-general")
        #expect(again.text == "half typed message")
        again.text = ""
        back.pruneEmptyComposer(forKey: "chat:c-general")
        #expect(model.hasUnsentDrafts == false)
    }

    @Test func signOutDeletesOnlyThatAccountsDrafts() async throws {
        let s1 = makeTestSession(userId: "u-1", name: "Alice", email: "alice@acme.com", accessToken: "tok-1")
        let s2 = makeTestSession(userId: "u-2", name: "Bob", email: "bob@acme.com", accessToken: "tok-2")
        let (model, _, _) = try makeModel(accounts: [(.production, s1, false), (.production, s2, false)], activeIndex: 0)
        await model.start()
        let ids = model.accounts.map(\.id)
        let server = try #require(model.workspace?.serverId)
        model.workspace?.composer(forKey: "chat:c-general").text = "from Alice"
        await model.switchAccount(to: ids[1])
        model.workspace?.composer(forKey: "chat:c-general").text = "from Bob"

        await model.signOutAccount(id: ids[1])
        #expect(model.draftVault.store(accountId: ids[1], serverId: server).isEmpty)
        #expect(model.draftVault.store(accountId: ids[0], serverId: server).preview(channelId: "c-general")?.line == "from Alice")
    }

    @Test func accountLimitBlocksAddButAllowsReauth() async throws {
        let items = (1...5).map { idx in
            (RaftEnvironment.production, makeTestSession(userId: "u-\(idx)", name: "User \(idx)", email: "u\(idx)@acme.com", accessToken: "tok-\(idx)"), idx == 5)
        }
        let (model, _, _) = try makeModel(accounts: items, activeIndex: 0)

        model.requestAddAccount()
        #expect(model.showsAccountLimitAlert == true)
        #expect(model.accountSheet == nil)

        model.requestReauth(for: model.accounts[4])
        #expect(model.accountSheet == .reauth(model.accounts[4]))
    }

    @Test func duplicateAddUpdatesSlotWithoutDuplicating() async throws {
        let s1 = makeTestSession(userId: "u-1", name: "Alice", email: "alice@acme.com", accessToken: "tok-1")
        let (model, _, _) = try makeModel(accounts: [(.production, s1, false)], activeIndex: 0)
        await model.start()

        let refreshed = makeTestSession(userId: "u-1", name: "Alice Updated", email: "alice@acme.com", accessToken: "tok-new")
        await model.completeAccountFlow(environment: .production, session: refreshed, reauthTargetId: nil)

        #expect(model.accounts.count == 1)
        #expect(model.accounts[0].displayName == "Alice Updated")
        #expect(model.toast?.text.contains("Alice Updated") == true)
    }

    @Test func signOutInactiveLeavesActiveAccountIntact() async throws {
        let s1 = makeTestSession(userId: "u-1", name: "Alice", email: "alice@acme.com", accessToken: "tok-1")
        let s2 = makeTestSession(userId: "u-2", name: "Bob", email: "bob@acme.com", accessToken: "tok-2")
        let (model, _, vault) = try makeModel(accounts: [(.production, s1, false), (acmeEnv, s2, false)], activeIndex: 0)
        await model.start()

        let bob = model.accounts[1]
        await model.signOutAccount(id: bob.id)

        #expect(model.accounts.count == 1)
        #expect(model.activeAccount?.userId == "u-1")
        #expect(vault.loadSession(for: bob) == nil)
    }

    @Test func signOutActiveSwitchesToNextHealthyOrFallbackChooser() async throws {
        let s1 = makeTestSession(userId: "u-1", name: "Alice", email: "alice@acme.com", accessToken: "tok-1")
        let s2 = makeTestSession(userId: "u-2", name: "Bob", email: "bob@acme.com", accessToken: "tok-2")
        let (model, _, _) = try makeModel(accounts: [(.production, s1, false), (acmeEnv, s2, false)], activeIndex: 0)
        await model.start()

        await model.signOutAccount(id: model.accounts[0].id)
        #expect(model.accounts.count == 1)
        #expect(model.activeAccount?.userId == "u-2")
        #expect(model.session.phase == .signedIn)

        // When only expired accounts remain, falls back cleanly to account chooser.
        let s3 = makeTestSession(userId: "u-3", name: "Cara", email: "cara@acme.com", accessToken: "tok-3")
        let s4 = makeTestSession(userId: "u-4", name: "Dan", email: "dan@acme.com", accessToken: "tok-4")
        let (model2, _, _) = try makeModel(accounts: [(.production, s3, false), (acmeEnv, s4, true)], activeIndex: 0)
        await model2.start()

        await model2.signOutAccount(id: model2.accounts[0].id)
        #expect(model2.accounts.count == 1)
        #expect(model2.accounts[0].userId == "u-4")
        #expect(model2.showsAccountChooserFallback == true)
    }

    @Test func signOutConfirmationMessagesReflectDraftsAndRemainingAccounts() {
        let a = AccountRecord(environment: .production, session: makeTestSession(userId: "u-1", name: "Alice", email: "a@x.com"))
        let b = AccountRecord(environment: acmeEnv, session: makeTestSession(userId: "u-2", name: "Bob", email: "b@x.com"))

        let activeNextNoDraft = AccountSignOutConfirmation(account: a, isCurrent: true, nextAccount: b, remainingAllExpired: false, isLastAccount: false, hasDrafts: false)
        let activeNextDraft = AccountSignOutConfirmation(account: a, isCurrent: true, nextAccount: b, remainingAllExpired: false, isLastAccount: false, hasDrafts: true)
        let activeExpiredNoDraft = AccountSignOutConfirmation(account: a, isCurrent: true, nextAccount: nil, remainingAllExpired: true, isLastAccount: false, hasDrafts: false)
        let activeExpiredDraft = AccountSignOutConfirmation(account: a, isCurrent: true, nextAccount: nil, remainingAllExpired: true, isLastAccount: false, hasDrafts: true)
        let lastNoDraft = AccountSignOutConfirmation(account: a, isCurrent: true, nextAccount: nil, remainingAllExpired: false, isLastAccount: true, hasDrafts: false)
        let lastDraft = AccountSignOutConfirmation(account: a, isCurrent: true, nextAccount: nil, remainingAllExpired: false, isLastAccount: true, hasDrafts: true)
        let inactive = AccountSignOutConfirmation(account: b, isCurrent: false, nextAccount: nil, remainingAllExpired: false, isLastAccount: false, hasDrafts: false)

        #expect(activeNextNoDraft.message != activeNextDraft.message)
        #expect(activeExpiredNoDraft.message != activeExpiredDraft.message)
        #expect(lastNoDraft.message != lastDraft.message)
        #expect(!inactive.message.isEmpty)
    }

    @Test func reauthIntoSixthAccountAtLimitDefersLimitAlertUntilSheetDismisses() async throws {
        let items = (1...5).map { idx in
            (RaftEnvironment.production, makeTestSession(userId: "u-\(idx)", name: "User \(idx)", email: "u\(idx)@acme.com", accessToken: "tok-\(idx)"), idx == 5)
        }
        let (model, _, _) = try makeModel(accounts: items, activeIndex: 0)
        await model.start()

        model.requestReauth(for: model.accounts[4])
        #expect(model.accountSheet == .reauth(model.accounts[4]))

        let sixth = makeTestSession(userId: "u-6", name: "User 6", email: "u6@acme.com", accessToken: "tok-6", refreshToken: "ref-6")
        await model.completeAccountFlow(environment: .production, session: sixth, reauthTargetId: model.accounts[4].id)

        #expect(model.accounts.count == 5)
        #expect(model.accountSheet == nil)
        #expect(model.showsAccountLimitAlert == false)

        model.flushPendingAccountLimitAlert()
        #expect(model.showsAccountLimitAlert == true)
    }

    @Test func reauthIntoDifferentExistingAccountPreservesExpiredSlotAndUsesDuplicateToast() async throws {
        let s1 = makeTestSession(userId: "u-1", name: "Alice", email: "alice@acme.com", accessToken: "tok-1")
        let s2 = makeTestSession(userId: "u-2", name: "Bob", email: "bob@acme.com", accessToken: "tok-2")
        let (model, _, _) = try makeModel(accounts: [(.production, s1, false), (.production, s2, true)], activeIndex: 0)
        await model.start()

        let bobId = model.accounts[1].id
        let refreshedAlice = makeTestSession(userId: "u-1", name: "Alice", email: "alice@acme.com", accessToken: "tok-1-new")
        await model.completeAccountFlow(environment: .production, session: refreshedAlice, reauthTargetId: bobId)

        #expect(model.accounts.count == 2)
        #expect(model.accounts.first(where: { $0.id == bobId })?.needsReauth == true)
        #expect(model.activeAccount?.userId == "u-1")
        #expect(model.toast?.text == L10n.f("ios_accounts_already_signed_in_toast", "Already signed in — switched to %1$@", "Alice"))
    }

    @Test func signOutCaseA1DoesNotFlashAccountChooserWhileProbingNextAccount() async throws {
        let s1 = makeTestSession(userId: "u-1", name: "Alice", email: "alice@acme.com", accessToken: "tok-1")
        let s2 = makeTestSession(userId: "u-2", name: "Bob", email: "bob@acme.com", accessToken: "tok-2")
        let probeStarted = AsyncStream<Void>.makeStream()
        let releaseProbe = AsyncStream<Void>.makeStream()

        let (model, _, _) = try makeModel(accounts: [(.production, s1, false), (acmeEnv, s2, false)], activeIndex: 0) { env, request in
            let url = request.url ?? env.apiBaseURL
            if env == acmeEnv && url.path.hasSuffix("/auth/me") {
                probeStarted.continuation.yield(())
                for await _ in releaseProbe.stream { break }
            }
            let body: String
            if url.path.hasSuffix("/auth/me") {
                let user = (env == acmeEnv) ? s2.user : s1.user
                body = #"{"id":"\#(user.id)","email":"\#(user.email ?? "")","name":"\#(user.name ?? "")","displayName":"\#(user.displayName ?? "")"}"#
            } else if url.path.hasSuffix("/servers") {
                body = #"[{"id":"srv-1","name":"Acme","slug":"acme","role":"member"}]"#
            } else {
                body = "{}"
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (Data(body.utf8), response)
        }
        await model.start()

        let signOutTask = Task { await model.signOutAccount(id: model.accounts[0].id) }
        for await _ in probeStarted.stream { break }

        // While probing the next candidate, AccountChooserView must NOT flash and concurrent requests are gated.
        #expect(model.isSwitchingAccount == true)
        #expect(model.showsAccountChooserFallback == false)
        model.requestAddAccount()
        #expect(model.accountSheet == nil)

        releaseProbe.continuation.yield(())
        releaseProbe.continuation.finish()
        await signOutTask.value

        #expect(model.isSwitchingAccount == false)
        #expect(model.activeAccount?.userId == "u-2")
        #expect(model.showsAccountChooserFallback == false)
    }

    @Test func accessibilityDetailDeduplicatesEmailWhenUsedAsVisibleName() {
        let user = AuthUser(id: "u-no-name", email: "solo@acme.com", name: nil, displayName: nil, avatarUrl: nil)
        let session = StoredSession(
            user: user,
            tokens: TokenPair(accessToken: "t", refreshToken: "r"),
            servers: [],
            selectedServerId: nil,
            signedInAt: Date()
        )
        let record = AccountRecord(environment: .production, session: session)
        #expect(record.visibleName == "solo@acme.com")
        #expect(record.accessibilityDetail == "app.raft.build")
    }
}

// MARK: More Menu Tab Bar Attachment Regression (Build 20)

@MainActor
struct MoreMenuTabBarAttachmentTests {
    @Test func overlappingTabBarControllersBindEachMenuToItsOwnTabBarController() {
        let root = UIViewController()
        let oldTBC = UITabBarController()
        let newTBC = UITabBarController()

        let oldTab = UIViewController()
        let newTab = UIViewController()
        oldTBC.viewControllers = [oldTab]
        newTBC.viewControllers = [newTab]

        // Simulate RootView's 0.25s cross-fade: outgoing oldTBC is still first in root.children
        // when the incoming newTBC mounts after an account switch.
        root.addChild(oldTBC)
        root.view.addSubview(oldTBC.view)
        oldTBC.didMove(toParent: root)

        root.addChild(newTBC)
        root.view.addSubview(newTBC.view)
        newTBC.didMove(toParent: root)

        let oldMenu = MoreMenuController()
        let newMenu = MoreMenuController()

        let oldAnchor = MoreTabBarAnchor.AnchorViewController()
        oldAnchor.controller = oldMenu
        oldTab.addChild(oldAnchor)
        oldTab.view.addSubview(oldAnchor.view)
        oldAnchor.didMove(toParent: oldTab)

        let newAnchor = MoreTabBarAnchor.AnchorViewController()
        newAnchor.controller = newMenu
        newTab.addChild(newAnchor)
        newTab.view.addSubview(newAnchor.view)
        newAnchor.didMove(toParent: newTab)

        #expect(oldMenu.tabBarController === oldTBC)
        #expect(newMenu.tabBarController === newTBC)
        #expect(newMenu.attachedHostView === newTBC.view)
        #expect(newMenu.installedRecognizers.count == 4)
        for recognizer in newMenu.installedRecognizers {
            #expect(newTBC.view.gestureRecognizers?.contains(recognizer) == true)
            #expect(oldTBC.view.gestureRecognizers?.contains(recognizer) != true)
        }

        // Simulate old MainStage finishing its fade-out and dismantling.
        oldMenu.detach()
        oldTBC.willMove(toParent: nil)
        oldTBC.view.removeFromSuperview()
        oldTBC.removeFromParent()

        #expect(oldMenu.tabBarController == nil)
        #expect(oldMenu.installedRecognizers.isEmpty)
        #expect(newMenu.tabBarController === newTBC)
        #expect(newMenu.attachedHostView === newTBC.view)
        #expect(newMenu.installedRecognizers.count == 4)
        for recognizer in newMenu.installedRecognizers {
            #expect(newTBC.view.gestureRecognizers?.contains(recognizer) == true)
        }
    }

    @Test func repeatedAttachToSameTabBarControllerDoesNotDuplicateRecognizers() {
        let tbc = UITabBarController()
        let tabA = UIViewController()
        let tabB = UIViewController()
        tbc.viewControllers = [tabA, tabB]

        let menu = MoreMenuController()

        let anchorA = MoreTabBarAnchor.AnchorViewController()
        anchorA.controller = menu
        tabA.addChild(anchorA)
        tabA.view.addSubview(anchorA.view)
        anchorA.didMove(toParent: tabA)

        let firstRecognizers = menu.installedRecognizers
        #expect(firstRecognizers.count == 4)

        let anchorB = MoreTabBarAnchor.AnchorViewController()
        anchorB.controller = menu
        tabB.addChild(anchorB)
        tabB.view.addSubview(anchorB.view)
        anchorB.didMove(toParent: tabB)

        #expect(menu.installedRecognizers.count == 4)
        #expect(zip(firstRecognizers, menu.installedRecognizers).allSatisfy { $0 === $1 })
        let attachedCount = tbc.view.gestureRecognizers?.filter { candidate in
            firstRecognizers.contains { $0 === candidate }
        }.count
        #expect(attachedCount == 4)
    }
}
