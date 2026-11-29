import SwiftUI
import Observation

/// Pushes inside the sign-in flow.
enum AuthRoute: Hashable {
    case totp
    case backupCode
    case servers
}

/// The app: core services, the session, the selected server's workspace and the navigation state
/// of each tab.
@MainActor
@Observable
final class AppModel {
    /// Rebuilt when the sign-in page switches hosts (`switchHost`).
    private(set) var core: CoreServices
    private(set) var session: SessionStore
    private(set) var servers: ServerStore
    let preferences: AppPreferences
    private(set) var workspace: Workspace?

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
    /// Set the moment sign-out is confirmed: the root shows the sign-in screen at once, before
    /// anything the main screens show (tab, paths, user, server) is torn down underneath.
    private(set) var signingOut = false

    /// Built once per signed-in person and server; keyed so a change rebuilds it.
    @ObservationIgnored private var workspaceKey: String?
    @ObservationIgnored let webAuthenticator = WebAuthenticator()
    /// The host choice (Official / Custom) and the debug switch, saved on this device.
    @ObservationIgnored let environmentStore: EnvironmentStore
    @ObservationIgnored private let network = NetworkMonitor()
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    /// Preview gallery: no network, no socket.
    @ObservationIgnored let isPreview: Bool

    init(
        core: CoreServices,
        preferences: AppPreferences = AppPreferences(),
        environmentStore: EnvironmentStore = EnvironmentStore(),
        tabLayout: TabLayoutStore? = nil,
        isPreview: Bool = false
    ) {
        self.core = core
        self.tabLayout = tabLayout ?? (isPreview ? TabLayoutStore.inMemory() : TabLayoutStore())
        self.environmentStore = environmentStore
        self.preferences = preferences
        self.isPreview = isPreview
        let session = SessionStore(core: core)
        self.session = session
        servers = ServerStore(sessionStore: session)
    }

    static func live() -> AppModel {
        KeychainStore().clearIfFreshInstall()
        let store = EnvironmentStore()
        #if DEBUG
        applyHostFromEnvironment(store)
        #endif
        return AppModel(core: CoreServices.make(environment: store.current), environmentStore: store)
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

    // MARK: Host

    /// Switches to `next` (the official host or a verified custom one): saves the choice, then
    /// rebuilds the core on it. That host's own session, if it has one, is restored from the
    /// Keychain, so going back to a host you were signed in to goes straight into the app; the
    /// host left keeps its session for later.
    func switchHost(to next: RaftEnvironment) async {
        if next.kind == .custom {
            environmentStore.useCustom(web: next.webURL, api: Self.customAPIAddress(of: next))
        } else {
            environmentStore.useOfficial()
        }
        guard next != core.environment, !isPreview else { return }
        ArtifactViewerKeepAlivePool.shared.clearAll()
        await workspace?.stop()
        workspace = nil
        workspaceKey = nil
        resetPaths()
        authPath = []
        tab = .home
        session.stop()
        let nextCore = CoreServices.make(environment: next)
        let nextSession = SessionStore(core: nextCore)
        // Read the Keychain before showing it: no launch-screen flash while `.restoring`.
        await nextSession.start()
        core = nextCore
        session = nextSession
        servers = ServerStore(sessionStore: nextSession)
        syncWorkspace()
    }

    /// The API address a custom environment was made from (its REST base without `/api/`).
    nonisolated static func customAPIAddress(of environment: RaftEnvironment) -> URL {
        var components = URLComponents(url: environment.apiBaseURL, resolvingAgainstBaseURL: false)
        var path = components?.path ?? ""
        while path.hasSuffix("/") { path.removeLast() }
        if path.lowercased().hasSuffix("/api") { path.removeLast(4) }
        components?.path = path
        return components?.url ?? environment.apiBaseURL
    }

    // MARK: Lifecycle

    func start() async {
        guard !isPreview else { return }
        network.onRestore = { [weak self] in
            Task { await self?.foreground() }
        }
        network.start()
        #if DEBUG
        scheduleOutageFromEnvironment()
        #endif
        await session.start()
        syncWorkspace()
    }

    #if DEBUG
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

    /// Builds, keeps or closes the workspace to match the session's person and server.
    func syncWorkspace() {
        guard !isPreview else { return }
        let user = session.phase == .signedIn ? session.user : nil
        let serverId = servers.selectedServerId
        let key = user.flatMap { user in serverId.map { "\(user.id)|\($0)" } }
        guard key != workspaceKey else { return }
        ArtifactViewerKeepAlivePool.shared.clearAll()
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
        guard let user, let serverId else {
            workspace = nil
            return
        }
        let next = Workspace(
            serverId: serverId,
            currentUserId: user.id,
            api: core.api,
            preferences: preferences,
            realtime: core.makeRealtime(serverId: serverId)
        )
        next.taskStore.serverRole = servers.selectedServer?.role
        next.agents.serverRole = servers.selectedServer?.role
        next.computers.serverRole = servers.selectedServer?.role
        #if DEBUG
        AgentFixtures.seedIfEnabled(next.agents, currentUserId: user.id)
        #endif
        next.onMembershipChange = { [weak self] in
            Task { await self?.servers.reload() }
        }
        workspace = next
        Task {
            async let started: Void = next.start()
            async let directory: Void = next.directory.load()
            async let extras: Void = next.homeExtras.load()
            _ = await (started, directory, extras)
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
        await workspace.resumeForeground()
        await workspace.directory.load()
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
        syncWorkspace()
    }

    func signOut() async {
        // Root first, with no cross-fade: a fading Home would show its state being cleared.
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { signingOut = true }
        defer { signingOut = false }
        // Let the swap reach the screen before the main screens' state changes.
        await Task.yield()
        ArtifactViewerKeepAlivePool.shared.clearAll()
        await workspace?.stop()
        workspace = nil
        workspaceKey = nil
        resetPaths()
        authPath = []
        tab = .home
        moreMenuOpen = false
        await session.signOut()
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
