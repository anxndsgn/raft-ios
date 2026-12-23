import SwiftUI
import Observation

/// Pushes inside the sign-in flow.
enum AuthRoute: Hashable {
    case totp
    case backupCode
    case servers
}

/// Modal flow for adding a new account or re-signing into an expired account.
enum AccountSheetMode: Identifiable, Equatable {
    case add
    case reauth(AccountRecord)

    var id: String {
        switch self {
        case .add: "add"
        case .reauth(let account): "reauth:\(account.id)"
        }
    }
}

/// Confirmation state for signing out a single account (active or inactive).
struct AccountSignOutConfirmation: Identifiable, Equatable {
    let id = UUID()
    let account: AccountRecord
    let isCurrent: Bool
    let nextAccount: AccountRecord?
    let remainingAllExpired: Bool
    let isLastAccount: Bool
    let hasDrafts: Bool

    var title: String {
        L10n.f("ios_accounts_signout_title", "Sign out of %1$@?", account.visibleName)
    }

    var message: String {
        if !isCurrent {
            return L10n.t("ios_accounts_signout_inactive_message", "This account will be removed from this device. Your current account stays signed in.")
        }
        if isLastAccount {
            return hasDrafts
                ? L10n.t("ios_accounts_signout_last_draft_message", "You’ll need to sign in again to see your servers on this device. Drafts that haven’t been sent will be lost.")
                : L10n.t("ios_accounts_signout_last_message", "You’ll need to sign in again to see your servers on this device.")
        }
        if let nextAccount {
            return hasDrafts
                ? L10n.f("ios_accounts_signout_current_next_draft_message", "You’ll switch to %1$@. Drafts that haven’t been sent will be lost.", nextAccount.visibleName)
                : L10n.f("ios_accounts_signout_current_next_message", "You’ll switch to %1$@.", nextAccount.visibleName)
        }
        return hasDrafts
            ? L10n.t("ios_accounts_signout_current_expired_next_draft_message", "You’ll need to sign in again to use another account. Drafts that haven’t been sent will be lost.")
            : L10n.t("ios_accounts_signout_current_expired_next_message", "You’ll need to sign in again to use another account.")
    }
}

/// Confirmation state for switching accounts when the current workspace has unsent drafts.
struct AccountSwitchDraftConfirmation: Identifiable, Equatable {
    let id = UUID()
    let target: AccountRecord

    var title: String {
        L10n.f("ios_accounts_switch_draft_title", "Switch to %1$@?", target.visibleName)
    }

    var message: String {
        L10n.t("ios_accounts_switch_draft_message", "Drafts that haven’t been sent will be lost.")
    }
}

/// The app: core services, multi-account registry, active session, selected server's workspace
/// and the navigation state of each tab.
@MainActor
@Observable
final class AppModel {
    typealias CoreFactory = @MainActor (RaftEnvironment, String?, Bool) -> CoreServices

    /// Rebuilt when the active account or sign-in host changes.
    private(set) var core: CoreServices
    private(set) var session: SessionStore
    private(set) var servers: ServerStore
    let preferences: AppPreferences
    private(set) var workspace: Workspace?

    /// Persisted list of accounts on this device (stable addition/migration order).
    private(set) var accountRegistry: AccountRegistry
    /// True while validating and switching to another account.
    private(set) var isSwitchingAccount = false
    /// Active Add Account or Re-sign-in modal sheet (presented from RootView).
    var accountSheet: AccountSheetMode?
    /// Alert when attempting to add a 6th account.
    var showsAccountLimitAlert = false
    /// Deferred until `accountSheet` finishes dismissing so SwiftUI doesn't drop the alert.
    private var pendingAccountLimitAlert = false
    /// Confirmation alert when switching accounts with unsent drafts.
    var pendingSwitchDraft: AccountSwitchDraftConfirmation?
    /// Confirmation alert when signing out an account.
    var pendingSignOut: AccountSignOutConfirmation?

    /// The page on screen (§16.1): on the bar, or in the last slot. Not saved (a cold start shows
    /// Home); a page under More that is shown becomes the slot's page (§16.2c).
    var tab: AppTab = .home {
        didSet { tabLayout.rememberSlot(tab) }
    }
    var homePath: [AppRoute] = []
    var activityPath: [AppRoute] = []
    var tasksPath: [AppRoute] = []
    var agentsPath: [AppRoute] = []
    var computersPath: [AppRoute] = []
    var artifactsPath: [AppRoute] = []
    var savedPath: [AppRoute] = []
    var settingsPath: [AppRoute] = []
    /// Which pages are on the bar and which under More (Settings › Tab bar).
    let tabLayout: TabLayoutStore
    /// The page menu is open (§16.2, §16.2c).
    var moreMenuOpen = false
    var authPath: [AuthRoute] = []
    /// The person picked "Switch server" from Home: the picker shows over the main UI.
    var showsServerPicker = false
    /// The toast at the bottom (§15.9): a plain pill ("Copied"), or a success / failure line
    /// with an optional action.
    var toast: RaftToastItem?
    /// The top of a toast that keeps the chat's end clear (`RaftToastItem.keepsListClear`), in
    /// global space; nil when none shows.
    var toastTop: CGFloat?
    /// Set the moment sign-out of the last account is confirmed: the root shows the sign-in screen
    /// at once, before anything the main screens show (tab, paths, user, server) is torn down underneath.
    private(set) var signingOut = false

    /// Built once per signed-in account and server; keyed so either change rebuilds it.
    @ObservationIgnored private var workspaceKey: String?
    @ObservationIgnored private var workspaceBootTask: Task<Void, Never>?
    @ObservationIgnored let webAuthenticator = WebAuthenticator()
    /// The host choice (Official / Custom), saved custom host history, and debug switch.
    @ObservationIgnored let environmentStore: EnvironmentStore
    @ObservationIgnored let accountVault: AccountVault
    @ObservationIgnored private let coreFactory: CoreFactory
    @ObservationIgnored private let network = NetworkMonitor()
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    /// Preview gallery: no network, no socket, no Keychain writes.
    @ObservationIgnored let isPreview: Bool

    init(
        core: CoreServices,
        preferences: AppPreferences = AppPreferences(),
        environmentStore: EnvironmentStore = EnvironmentStore(),
        tabLayout: TabLayoutStore? = nil,
        secure: (any SecureStore)? = nil,
        initialRegistry: AccountRegistry? = nil,
        coreFactory: CoreFactory? = nil,
        isPreview: Bool = false
    ) {
        let resolvedSecure: any SecureStore = secure ?? (isPreview ? InMemorySecureStore() : KeychainStore())
        let vault = AccountVault(secure: resolvedSecure)
        self.core = core
        self.tabLayout = tabLayout ?? (isPreview ? TabLayoutStore.inMemory() : TabLayoutStore())
        self.environmentStore = environmentStore
        self.accountVault = vault
        self.accountRegistry = initialRegistry ?? (isPreview ? AccountRegistry() : (vault.loadRegistry() ?? AccountRegistry()))
        self.coreFactory = coreFactory ?? { env, key, persists in
            CoreServices.make(environment: env, sessionKey: key, persistsToStore: persists, secure: resolvedSecure)
        }
        self.preferences = preferences
        self.isPreview = isPreview
        let session = SessionStore(core: core)
        self.session = session
        servers = ServerStore(sessionStore: session)
        bindSessionCallbacks(session)
    }

    static func live() -> AppModel {
        let keychain = KeychainStore()
        keychain.clearIfFreshInstall()
        let store = EnvironmentStore()
        let vault = AccountVault(secure: keychain)
        let registry = vault.migrateIfNeeded(environmentStore: store)
        #if DEBUG
        applyHostFromEnvironment(store)
        #endif
        let initialCore: CoreServices
        if let active = registry.activeAccount, !active.needsReauth {
            Self.syncEnvironmentStore(store, to: active.environment)
            initialCore = CoreServices.make(
                environment: active.environment,
                sessionKey: active.sessionKey,
                persistsToStore: true,
                secure: keychain
            )
        } else {
            initialCore = CoreServices.make(
                environment: store.current,
                sessionKey: nil,
                persistsToStore: false,
                secure: keychain
            )
        }
        return AppModel(
            core: initialCore,
            environmentStore: store,
            secure: keychain,
            initialRegistry: registry
        )
    }

    #if DEBUG
    /// `RAFT_CUSTOM_HOST=<web address>,<API address>`: start on that custom host (saved as if
    /// chosen on the Host sheet, without the check), so a check can begin on a custom host's
    /// sign-in page without signing out of the official one.
    private static func applyHostFromEnvironment(_ store: EnvironmentStore) {
        guard let raw = ProcessInfo.processInfo.environment["RAFT_CUSTOM_HOST"] else { return }
        let parts = raw.split(separator: ",").map(String.init)
        guard parts.count == 2,
              case .success(let web) = HostAddress.normalize(parts[0]),
              case .success(let api) = HostAddress.normalize(parts[1]) else { return }
        store.useCustom(web: web, api: api)
    }
    #endif

    var environment: RaftEnvironment { core.environment }
    var accounts: [AccountRecord] { accountRegistry.accounts }
    var activeAccountId: String? { accountRegistry.activeAccountId }
    var activeAccount: AccountRecord? { accountRegistry.activeAccount }
    var isAtAccountLimit: Bool { accountRegistry.isAtLimit }
    var hasExpiredAccounts: Bool { accountRegistry.hasExpiredAccounts }
    var hasUnsentDrafts: Bool { workspace?.hasUnsentDrafts ?? false }

    /// Shows the full-screen account chooser fallback when signed out but saved accounts remain
    /// (for example: active account expired and the user cancelled re-sign-in, or all remaining
    /// accounts after sign-out are expired).
    var showsAccountChooserFallback: Bool {
        guard !signingOut && !isSwitchingAccount else { return false }
        return session.phase == .signedOut && !accountRegistry.accounts.isEmpty
    }

    // MARK: Host (used on the signed-out full-screen LoginView)

    /// Switches the signed-out sign-in page to `next` (official or custom host).
    func switchHost(to next: RaftEnvironment) async {
        Self.syncEnvironmentStore(environmentStore, to: next)
        guard next != core.environment, !isPreview else { return }
        AccountDataCleaner.clearTransientCaches()
        await workspace?.stop()
        workspace = nil
        workspaceKey = nil
        resetPaths()
        authPath = []
        tab = .home
        session.stop()
        core.invalidateSession()
        let nextCore = coreFactory(next, nil, false)
        let nextSession = SessionStore(core: nextCore)
        bindSessionCallbacks(nextSession)
        await nextSession.start()
        core = nextCore
        session = nextSession
        servers = ServerStore(sessionStore: nextSession)
        syncWorkspace()
    }

    /// The API address a custom environment was made from (its REST base without `/api/`).
    nonisolated static func customAPIAddress(of environment: RaftEnvironment) -> URL {
        environment.customAPIAddress
    }

    private static func syncEnvironmentStore(_ store: EnvironmentStore, to env: RaftEnvironment) {
        if env.kind == .custom {
            store.useCustom(web: env.webURL, api: env.customAPIAddress)
        } else {
            store.useOfficial()
        }
    }

    // MARK: Lifecycle

    func start() async {
        guard !isPreview else { return }
        network.onRestore = { [weak self] in
            Task { await self?.foreground() }
        }
        network.onChange = { [weak self] in
            Task { await self?.workspace?.checkConnection() }
        }
        network.start()
        #if DEBUG
        scheduleOutageFromEnvironment()
        #endif

        accountRegistry = accountVault.migrateIfNeeded(environmentStore: environmentStore)

        if let active = accountRegistry.activeAccount {
            if active.needsReauth {
                session.apply(nil)
                return
            }
            if core.environment != active.environment {
                let nextCore = coreFactory(active.environment, active.sessionKey, true)
                let nextSession = SessionStore(core: nextCore)
                bindSessionCallbacks(nextSession)
                core.invalidateSession()
                core = nextCore
                session = nextSession
                servers = ServerStore(sessionStore: nextSession)
            }
            await session.start()
            if session.phase == .signedIn, let stored = session.session {
                handleActiveSessionUpdated(stored)
                syncWorkspace()
            } else {
                markAccountNeedsReauth(id: active.id)
            }
            return
        }

        if let available = accountRegistry.availableAccounts.first {
            await switchAccount(to: available.id, announceToast: false)
            return
        }

        await session.start()
        syncWorkspace()
    }

    // MARK: Multi-account actions

    /// Opens the Add Account sheet, or presents the 5-account limit alert when full.
    func requestAddAccount() {
        guard !isSwitchingAccount else { return }
        if isAtAccountLimit {
            showsAccountLimitAlert = true
        } else {
            accountSheet = .add
        }
    }

    /// Presents a deferred 5-account limit alert once the Add/Re-auth sheet finishes dismissing.
    func flushPendingAccountLimitAlert() {
        guard pendingAccountLimitAlert else { return }
        pendingAccountLimitAlert = false
        showsAccountLimitAlert = true
    }

    /// Opens the Re-sign-in sheet for an expired account (always allowed, even at 5/5).
    func requestReauth(for account: AccountRecord) {
        guard !isSwitchingAccount else { return }
        accountSheet = .reauth(account)
    }

    /// Requests switching to `account`: opens re-auth if expired, asks before discarding drafts
    /// if unsent drafts exist, or switches immediately.
    func requestSwitchAccount(_ account: AccountRecord) {
        guard !isSwitchingAccount else { return }
        if account.id == activeAccountId && session.phase == .signedIn {
            return
        }
        if account.needsReauth {
            accountSheet = .reauth(account)
            return
        }
        if hasUnsentDrafts {
            pendingSwitchDraft = AccountSwitchDraftConfirmation(target: account)
            return
        }
        Task { await switchAccount(to: account.id) }
    }

    /// Confirms switching after the unsent-drafts alert.
    func confirmSwitchWithDraftLoss() {
        guard let confirmation = pendingSwitchDraft else { return }
        pendingSwitchDraft = nil
        Task { await switchAccount(to: confirmation.target.id) }
    }

    /// Switches to `accountId`. Keeps the current account intact on network failure; marks the
    /// target `needsReauth` and opens re-sign-in if its session was rejected/missing.
    func switchAccount(to accountId: String, announceToast: Bool = true) async {
        guard !isSwitchingAccount else { return }
        guard let target = accountRegistry.account(id: accountId) else { return }
        if target.id == activeAccountId && session.phase == .signedIn { return }
        if target.needsReauth {
            accountSheet = .reauth(target)
            return
        }
        guard accountVault.loadSession(for: target) != nil else {
            markAccountNeedsReauth(id: target.id)
            if let updated = accountRegistry.account(id: target.id) {
                accountSheet = .reauth(updated)
            }
            return
        }

        isSwitchingAccount = true
        defer { isSwitchingAccount = false }

        let announceTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            AccessibilityNotification.Announcement(
                L10n.f("ios_accounts_switching_a11y", "Switching to %1$@…", target.visibleName)
            ).post()
        }
        defer { announceTask.cancel() }

        let nextCore = coreFactory(target.environment, target.sessionKey, true)
        do {
            _ = try await nextCore.auth.reloadAccount()
        } catch let error as APIError where error == .sessionExpired {
            nextCore.invalidateSession()
            markAccountNeedsReauth(id: target.id)
            if let updated = accountRegistry.account(id: target.id) {
                accountSheet = .reauth(updated)
            }
            return
        } catch {
            nextCore.invalidateSession()
            showToast(.failure(L10n.t("ios_accounts_switch_failed", "Couldn’t switch account. Try again.")))
            return
        }

        await commitActiveAccount(target, core: nextCore)
        if announceToast {
            showToast(.success(L10n.f("ios_accounts_switched_toast", "Switched to %1$@", target.visibleName)))
        }
    }

    /// Commits a completed Add Account or Re-sign-in sheet flow.
    ///
    /// - Re-signing into an existing `(environment, userId)` updates that slot without duplicating.
    /// - If browser sign-in during `.reauth` authenticated a *different* user, the original expired
    ///   slot is preserved untouched and the returned identity is handled on its own slot.
    func completeAccountFlow(
        environment: RaftEnvironment,
        session stored: StoredSession,
        reauthTargetId: String?
    ) async {
        let resolvedId = AccountRecord.makeId(environment: environment, userId: stored.user.id)
        let existingIndex = accountRegistry.accounts.firstIndex { $0.id == resolvedId }

        // Guard against exceeding 5 accounts if browser re-auth returned a brand-new 6th account.
        if existingIndex == nil && accountRegistry.isAtLimit {
            if !isPreview, !stored.tokens.refreshToken.isEmpty {
                let refreshToken = stored.tokens.refreshToken
                Task { await AuthService.revokeRefreshToken(refreshToken, environment: environment) }
            }
            if accountSheet != nil {
                pendingAccountLimitAlert = true
                accountSheet = nil
            } else {
                showsAccountLimitAlert = true
            }
            return
        }

        var finalStored = stored
        if let idx = existingIndex,
           let previousServerId = accountRegistry.accounts[idx].lastSelectedServerId,
           finalStored.servers.contains(where: { $0.id == previousServerId }),
           (reauthTargetId != nil || finalStored.selectedServerId == nil) {
            finalStored.selectedServerId = previousServerId
        }

        let record: AccountRecord
        let wasDuplicateAdd: Bool
        if let idx = existingIndex {
            accountRegistry.accounts[idx].environment = environment
            accountRegistry.accounts[idx].updateProfile(from: finalStored)
            accountRegistry.accounts[idx].needsReauth = false
            record = accountRegistry.accounts[idx]
            wasDuplicateAdd = (reauthTargetId != record.id)
        } else {
            let created = AccountRecord(
                environment: environment,
                session: finalStored,
                addedAt: Date(),
                needsReauth: false
            )
            accountRegistry.accounts.append(created)
            record = created
            wasDuplicateAdd = false
        }

        try? accountVault.saveSession(finalStored, for: record)
        if environment.kind == .custom {
            environmentStore.recordCustomHost(web: environment.webURL, api: environment.customAPIAddress)
        }
        accountRegistry.activeAccountId = record.id
        persistRegistry()

        accountSheet = nil
        let nextCore = coreFactory(environment, record.sessionKey, true)
        await commitActiveAccount(record, core: nextCore)

        if wasDuplicateAdd {
            showToast(.success(L10n.f("ios_accounts_already_signed_in_toast", "Already signed in — switched to %1$@", record.visibleName)))
        } else {
            showToast(.success(L10n.f("ios_accounts_switched_toast", "Switched to %1$@", record.visibleName)))
        }
    }

    /// Requests sign-out confirmation for `account` (defaults to active account).
    func requestSignOut(account: AccountRecord? = nil) {
        guard !isSwitchingAccount else { return }
        guard let target = account ?? activeAccount else {
            Task { await signOut() }
            return
        }
        let isCurrent = (target.id == activeAccountId)
        let isLast = accountRegistry.accounts.count <= 1
        let next = isCurrent ? accountRegistry.nextAvailableAccount(excluding: target.id) : nil
        let remainingAllExpired = isCurrent && !isLast && next == nil
        pendingSignOut = AccountSignOutConfirmation(
            account: target,
            isCurrent: isCurrent,
            nextAccount: next,
            remainingAllExpired: remainingAllExpired,
            isLastAccount: isLast,
            hasDrafts: isCurrent && hasUnsentDrafts
        )
    }

    /// Runs the confirmed sign-out.
    func confirmPendingSignOut() {
        guard let confirmation = pendingSignOut else { return }
        pendingSignOut = nil
        Task { await signOutAccount(id: confirmation.account.id) }
    }

    /// Signs out a single account (active or inactive) and cleans up all of its local data.
    func signOutAccount(id accountId: String) async {
        guard !isSwitchingAccount else { return }
        guard let target = accountRegistry.account(id: accountId) else {
            await signOut()
            return
        }
        let isCurrent = (target.id == activeAccountId)

        // Inactive account: revoke refresh token in the background, purge local data, keep current active.
        if !isCurrent {
            let refreshToken = accountVault.loadSession(for: target)?.tokens.refreshToken
            accountVault.clearSession(for: target)
            accountRegistry.accounts.removeAll { $0.id == target.id }
            persistRegistry()
            await AccountDataCleaner.purgeAccountData(accountId: target.id)
            if let refreshToken, !isPreview {
                let env = target.environment
                Task { await AuthService.revokeRefreshToken(refreshToken, environment: env) }
            }
            showToast(.success(L10n.f("ios_accounts_signed_out_toast", "Signed out of %1$@", target.visibleName)))
            return
        }

        // Active account: determine candidate order before removing from registry.
        let candidates = orderedAvailableCandidates(excluding: target.id)
        accountRegistry.accounts.removeAll { $0.id == target.id }
        let remaining = accountRegistry.accounts

        // Last account on device: instant swap to full LoginView.
        if remaining.isEmpty {
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { signingOut = true }
            defer { signingOut = false }
            await Task.yield()

            await tearDownWorkspaceAndCaches()
            await session.signOut()
            accountVault.clearSession(for: target)
            await AccountDataCleaner.purgeAccountData(accountId: target.id)
            accountRegistry.activeAccountId = nil
            persistRegistry()

            resetPaths()
            authPath = []
            tab = .home
            moreMenuOpen = false
            showsServerPicker = false
            installSignedOutCore(on: target.environment)
            return
        }

        // Other accounts remain: probe the next valid candidate while holding `isSwitchingAccount`
        // so `AccountChooserView` never flashes mid-flight and concurrent switches are gated.
        isSwitchingAccount = true
        defer { isSwitchingAccount = false }

        let targetRefreshToken = accountVault.loadSession(for: target)?.tokens.refreshToken
        accountVault.clearSession(for: target)
        persistRegistry()
        await AccountDataCleaner.purgeAccountData(accountId: target.id)
        if let targetRefreshToken, !targetRefreshToken.isEmpty, !isPreview {
            let env = target.environment
            Task { await AuthService.revokeRefreshToken(targetRefreshToken, environment: env) }
        }

        for candidate in candidates {
            guard accountVault.loadSession(for: candidate) != nil else {
                markAccountNeedsReauth(id: candidate.id)
                continue
            }
            let nextCore = coreFactory(candidate.environment, candidate.sessionKey, true)
            do {
                _ = try await nextCore.auth.reloadAccount()
                await commitActiveAccount(candidate, core: nextCore)
                showToast(.success(L10n.f(
                    "ios_accounts_signed_out_switched_toast",
                    "Signed out of %1$@ — switched to %2$@",
                    target.visibleName,
                    candidate.visibleName
                )))
                return
            } catch let error as APIError where error == .sessionExpired {
                nextCore.invalidateSession()
                markAccountNeedsReauth(id: candidate.id)
            } catch {
                nextCore.invalidateSession()
            }
        }

        // No remaining account could be activated (all expired or unreachable): tear down the old
        // workspace and fall back cleanly to the account chooser so the user never hits a blank screen.
        await tearDownWorkspaceAndCaches()
        session.stop()
        core.invalidateSession()
        accountRegistry.activeAccountId = nil
        persistRegistry()
        resetPaths()
        authPath = []
        tab = .home
        moreMenuOpen = false
        showsServerPicker = false
        installSignedOutCore(on: remaining.first?.environment ?? target.environment)
        showToast(.success(L10n.f("ios_accounts_signed_out_toast", "Signed out of %1$@", target.visibleName)))
    }

    /// Signs out the active account (used by ServerPickerView / legacy callers).
    func signOut() async {
        if let activeId = activeAccountId {
            await signOutAccount(id: activeId)
            return
        }
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { signingOut = true }
        defer { signingOut = false }
        await Task.yield()
        await tearDownWorkspaceAndCaches()
        resetPaths()
        authPath = []
        tab = .home
        moreMenuOpen = false
        await session.signOut()
    }

    // MARK: Internal multi-account plumbing

    private func bindSessionCallbacks(_ targetSession: SessionStore) {
        targetSession.onSignedIn = { [weak self] stored in
            self?.handleRootSignIn(stored)
        }
        targetSession.onUpdated = { [weak self] stored in
            self?.handleActiveSessionUpdated(stored)
        }
        targetSession.onExpired = { [weak self] in
            Task { await self?.handleActiveSessionExpired() }
        }
    }

    private func handleRootSignIn(_ stored: StoredSession) {
        guard !isPreview else { return }
        let env = core.environment
        let resolvedId = AccountRecord.makeId(environment: env, userId: stored.user.id)
        let record: AccountRecord
        if let idx = accountRegistry.accounts.firstIndex(where: { $0.id == resolvedId }) {
            accountRegistry.accounts[idx].environment = env
            accountRegistry.accounts[idx].updateProfile(from: stored)
            accountRegistry.accounts[idx].needsReauth = false
            record = accountRegistry.accounts[idx]
        } else {
            let created = AccountRecord(environment: env, session: stored, addedAt: stored.signedInAt, needsReauth: false)
            accountRegistry.accounts.append(created)
            record = created
        }
        try? accountVault.saveSession(stored, for: record)
        if env.kind == .custom {
            environmentStore.recordCustomHost(web: env.webURL, api: env.customAPIAddress)
        }
        accountRegistry.activeAccountId = record.id
        persistRegistry()
        let sessionManager = core.session
        let sessionKey = record.sessionKey
        Task { await sessionManager.bind(sessionKey: sessionKey) }
    }

    private func handleActiveSessionUpdated(_ stored: StoredSession) {
        guard !isPreview,
              let activeId = accountRegistry.activeAccountId,
              let idx = accountRegistry.accounts.firstIndex(where: { $0.id == activeId }) else { return }
        var updated = accountRegistry.accounts[idx]
        updated.updateProfile(from: stored)
        updated.needsReauth = false
        if updated != accountRegistry.accounts[idx] {
            accountRegistry.accounts[idx] = updated
            persistRegistry()
        }
    }

    private func handleActiveSessionExpired() async {
        guard !isPreview else { return }
        await tearDownWorkspaceAndCaches()
        resetPaths()
        tab = .home
        moreMenuOpen = false
        showsServerPicker = false

        if accountRegistry.accounts.count > 1,
           let activeId = accountRegistry.activeAccountId,
           let idx = accountRegistry.accounts.firstIndex(where: { $0.id == activeId }) {
            accountRegistry.accounts[idx].needsReauth = true
            persistRegistry()
            accountSheet = .reauth(accountRegistry.accounts[idx])
        } else if let activeId = accountRegistry.activeAccountId {
            // Solo account: purge local per-account data and fall back to full LoginView with the
            // existing "session expired" banner.
            if let removed = accountRegistry.account(id: activeId) {
                accountVault.clearSession(for: removed)
            }
            accountRegistry.accounts.removeAll { $0.id == activeId }
            accountRegistry.activeAccountId = nil
            persistRegistry()
            await AccountDataCleaner.purgeAccountData(accountId: activeId)
        }
    }

    private func commitActiveAccount(_ record: AccountRecord, core nextCore: CoreServices) async {
        await tearDownWorkspaceAndCaches()
        session.stop()
        core.invalidateSession()
        resetPaths()
        authPath = []
        tab = .home
        moreMenuOpen = false
        showsServerPicker = false

        Self.syncEnvironmentStore(environmentStore, to: record.environment)
        accountRegistry.activeAccountId = record.id
        persistRegistry()

        let nextSession = SessionStore(core: nextCore)
        bindSessionCallbacks(nextSession)
        await nextSession.start()
        core = nextCore
        session = nextSession
        servers = ServerStore(sessionStore: nextSession)
        if let stored = nextSession.session {
            handleActiveSessionUpdated(stored)
        }
        syncWorkspace()
    }

    private func installSignedOutCore(on env: RaftEnvironment) {
        session.stop()
        core.invalidateSession()
        let nextCore = coreFactory(env, nil, false)
        let nextSession = SessionStore(core: nextCore)
        bindSessionCallbacks(nextSession)
        nextSession.apply(nil)
        core = nextCore
        session = nextSession
        servers = ServerStore(sessionStore: nextSession)
    }

    private func tearDownWorkspaceAndCaches() async {
        workspaceBootTask?.cancel()
        workspaceBootTask = nil
        let old = workspace
        workspace = nil
        workspaceKey = nil
        if let old { await old.stop() }
        AccountDataCleaner.clearTransientCaches()
    }

    private func markAccountNeedsReauth(id accountId: String) {
        guard let idx = accountRegistry.accounts.firstIndex(where: { $0.id == accountId }) else { return }
        if !accountRegistry.accounts[idx].needsReauth {
            accountRegistry.accounts[idx].needsReauth = true
            persistRegistry()
        }
    }

    private func orderedAvailableCandidates(excluding excludedId: String) -> [AccountRecord] {
        let accounts = accountRegistry.accounts
        guard accounts.count > 1 else { return [] }
        if let idx = accounts.firstIndex(where: { $0.id == excludedId }) {
            let tail = accounts[(idx + 1)...]
            let head = accounts[..<idx]
            return (Array(tail) + Array(head)).filter { !$0.needsReauth }
        }
        return accounts.filter { $0.id != excludedId && !$0.needsReauth }
    }

    private func persistRegistry() {
        guard !isPreview else { return }
        try? accountVault.saveRegistry(accountRegistry)
    }

    #if DEBUG
    /// Preview gallery: seed multiple accounts without touching Keychain.
    func debugSetAccountRegistry(_ registry: AccountRegistry) {
        accountRegistry = registry
    }

    /// Developer menu: no network for `seconds`, then the network-restored path.
    func simulateOutage(seconds: Double) {
        SimulatedOutage.begin(seconds: seconds)
        Task {
            await workspace?.dropConnection()
            try? await Task.sleep(for: .seconds(seconds))
            network.update(satisfied: false)
            network.update(satisfied: true)
        }
    }

    /// `RAFT_SIMULATE_OUTAGE=<unix time>,<seconds>`: the outage starts at that time with no tap,
    /// so a recording can stay on the conversation.
    private func scheduleOutageFromEnvironment() {
        guard let raw = ProcessInfo.processInfo.environment["RAFT_SIMULATE_OUTAGE"] else { return }
        let parts = raw.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2 else { return }
        let start = Date(timeIntervalSince1970: parts[0])
        let seconds = parts[1]
        Task { [weak self] in
            let wait = start.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            self?.simulateOutage(seconds: seconds)
        }
    }
    #endif

    /// Builds, keeps or closes the workspace to match the session's account and server.
    func syncWorkspace() {
        guard !isPreview else { return }
        let user = session.phase == .signedIn ? session.user : nil
        let serverId = servers.selectedServerId
        let resolvedAccountId = activeAccountId ?? user?.id
        let key = user.flatMap { _ in
            resolvedAccountId.flatMap { accountId in
                serverId.map { "\(accountId)|\($0)" }
            }
        }
        guard key != workspaceKey else { return }
        ArtifactViewerKeepAlivePool.shared.clearAll()
        workspaceBootTask?.cancel()
        workspaceBootTask = nil
        workspaceKey = key
        let old = workspace
        if let old { Task { await old.stop() } }
        homePath = []
        activityPath = []
        tasksPath = []
        agentsPath = []
        computersPath = []
        artifactsPath = []
        savedPath = []
        guard let user, let serverId, let resolvedAccountId else {
            workspace = nil
            return
        }
        let next = Workspace(
            serverId: serverId,
            currentUserId: user.id,
            accountId: resolvedAccountId,
            api: core.api,
            preferences: preferences,
            realtime: core.makeRealtime(serverId: serverId),
            homeListCache: .shared
        )
        next.taskStore.serverRole = servers.selectedServer?.role
        next.agents.serverRole = servers.selectedServer?.role
        next.agents.hideHumansFromMembers = servers.selectedServer?.hideHumansFromMembers == true
        next.computers.serverRole = servers.selectedServer?.role
        #if DEBUG
        AgentFixtures.seedIfEnabled(next.agents, currentUserId: user.id)
        #endif
        next.onMembershipChange = { [weak self] in
            Task { await self?.servers.reload() }
        }
        workspace = next
        workspaceBootTask = Task {
            async let started: Void = next.start()
            async let directory: Void = next.directory.load()
            async let extras: Void = next.homeExtras.load()
            _ = await (started, directory, extras)
            guard !Task.isCancelled else { return }
            // The first push of the session then shows messages from its first frame.
            await next.prefetchConversations()
        }
    }

    /// Preview gallery: shows a prepared workspace.
    func installPreview(workspace: Workspace) {
        self.workspace = workspace
    }

    func foreground() async {
        guard !isPreview, let workspace else { return }
        async let resume: Void = workspace.resumeForeground()
        async let directory: Void = workspace.directory.load()
        _ = await (resume, directory)
    }

    // MARK: Actions

    /// A page's navigation stack.
    func path(for tab: AppTab) -> [AppRoute] {
        switch tab {
        case .home: homePath
        case .activity: activityPath
        case .tasks: tasksPath
        case .agents: agentsPath
        case .computers: computersPath
        case .artifacts: artifactsPath
        case .saved: savedPath
        case .settings: settingsPath
        }
    }

    func setPath(_ path: [AppRoute], for tab: AppTab) {
        switch tab {
        case .home: homePath = path
        case .activity: activityPath = path
        case .tasks: tasksPath = path
        case .agents: agentsPath = path
        case .computers: computersPath = path
        case .artifacts: artifactsPath = path
        case .saved: savedPath = path
        case .settings: settingsPath = path
        }
    }

    private func resetPaths() {
        for tab in AppTab.allCases { setPath([], for: tab) }
    }

    /// Pushes onto the current tab's stack.
    func push(_ route: AppRoute) {
        setPath(path(for: tab) + [route], for: tab)
    }

    /// One page back on the current tab's stack (after deleting the task on screen).
    func pop() {
        var current = path(for: tab)
        guard !current.isEmpty else { return }
        current.removeLast()
        setPath(current, for: tab)
    }

    /// Back to the current tab's root (after leaving a channel).
    func popToRoot() {
        setPath([], for: tab)
    }

    /// Pushes an Artifact viewer onto the current tab's navigation stack.
    func openArtifact(_ request: ArtifactViewerRequest) {
        push(.artifactViewer(request))
    }

    /// Parses an Artifact URL (canonical, public, content origin, or open-address) and opens the
    /// viewer if Artifacts are enabled on the active workspace.
    @discardableResult
    func handleArtifactURL(_ url: URL, hostConversationId: String? = nil) -> Bool {
        guard let workspace, workspace.artifactFlags.isArtifactsEnabled else { return false }
        let raw = url.absoluteString
        let appHosts = workspace.artifactFlags.appHosts
        guard let target = ArtifactLinks.parseTarget(raw, appHosts: appHosts)
            ?? ArtifactLinks.parseOpenAddress(raw, appHosts: appHosts) else {
            return false
        }
        // A link whose summary is in (a message chip, §18.3) opens with its card: the viewer's
        // title and loading state show at once.
        var card: ArtifactCard?
        if case .ok(let known)? = workspace.artifactSummaries.answer(for: target.ref) { card = known }
        openArtifact(ArtifactViewerRequest(
            id: target.canonicalId,
            version: target.version,
            hostConversationId: hostConversationId,
            initialCard: card,
            titleHint: card.map(\.title)
        ))
        return true
    }

    // MARK: Tabs (§16.1, §16.2)

    /// The page the last slot stands for (§16.2c): the selected page when it is under More, else
    /// the remembered one (Settings by default).
    var overflowTab: AppTab {
        if tabLayout.layout.more.contains(tab) { return tab }
        return tabLayout.slotPage
    }

    /// The selected page is under More (the last slot is selected).
    var isMoreSelected: Bool { !tabLayout.layout.bar.contains(tab) }

    /// Shows `page` (a bar slot or a menu row); the page on screen again goes back to its root,
    /// and so does the slot's own page picked from the menu.
    func select(_ page: AppTab) {
        moreMenuOpen = false
        guard page.isAvailable || tabLayout.layout.bar.contains(page) else { return }
        if page == tab {
            popToRoot()
        } else {
            if tabLayout.layout.more.contains(page), page == tabLayout.slotPage { setPath([], for: page) }
            tab = page
        }
    }

    /// Settings › Tab bar changed the layout: saved at once; the selection follows its page.
    func applyTabLayout(_ layout: TabLayout) {
        tabLayout.set(layout)
        tabLayout.rememberSlot(tab)
    }

    func selectServer(_ id: String) async {
        guard id != servers.selectedServerId else {
            servers.sessionStore.acknowledgeServerChoice()
            return
        }
        ArtifactViewerKeepAlivePool.shared.clearAll()
        await servers.select(id)
        if let activeId = activeAccountId,
           let idx = accountRegistry.accounts.firstIndex(where: { $0.id == activeId }),
           accountRegistry.accounts[idx].lastSelectedServerId != id {
            accountRegistry.accounts[idx].lastSelectedServerId = id
            persistRegistry()
        }
        syncWorkspace()
    }

    /// A plain pill ("Copied"), as before §15.9.
    func showToast(_ text: String, duration: Duration = .seconds(2)) {
        showToast(RaftToastItem(text: text, kind: .plain, duration: duration))
    }

    /// Shows `item` for its duration (3 s, 5 s with an action), replacing the one on screen.
    func showToast(_ item: RaftToastItem) {
        if !item.keepsListClear { toastTop = nil }
        toast = item
        toastTask?.cancel()
        let duration = item.duration
        let id = item.id
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.dismissToast(id: id)
        }
    }

    /// Hides the toast (swiped down, its action ran, or its time is up).
    func dismissToast(id: UUID? = nil) {
        guard let toast, id == nil || toast.id == id else { return }
        toastTask?.cancel()
        toastTask = nil
        toastTop = nil
        withAnimation(.easeIn(duration: 0.2)) { self.toast = nil }
    }

    // MARK: Web pages

    func webURL(_ path: String) -> URL {
        core.environment.webURL.appending(path: path)
    }

    static let termsURL = URL(string: "https://raft.build/terms")!
    static let privacyURL = URL(string: "https://raft.build/privacy")!
}
