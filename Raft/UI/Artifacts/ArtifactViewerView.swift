import QuickLook
import SwiftUI
import UIKit
import WebKit

/// In-app Artifact Viewer (§17.8): native SwiftUI shell + pooled `WKWebView` from
/// `ArtifactViewerKeepAlivePool`, zero-white-flash handoff, hash protocol (zero JS bridge),
/// 15-second background-aware watchdog, and authenticated download handling.
struct ArtifactViewerView: View {
    let request: ArtifactViewerRequest

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    private static let desktopModeDefaultsKey = "raft.artifact.desktopMode"

    private enum ViewerPhase: Equatable {
        case loading
        case ready
        case error
        case unavailable
    }

    @State private var phase: ViewerPhase = .loading
    @State private var slot: ArtifactPooledWebView?
    @State private var desktopMode: Bool = UserDefaults.standard.bool(forKey: Self.desktopModeDefaultsKey)
    @State private var drawsHostBar: Bool = false
    @State private var shownVersion: Int?
    @State private var resolvedTitle: String?

    @State private var webOpacity: Double = 0
    @State private var nativeHeaderOpacity: Double = 1
    @State private var nativeHeaderRemoved: Bool = false
    @State private var showDelayedSpinner: Bool = false
    @State private var hasConsumedInitialPanel: Bool = false
    @State private var refreshingToken: Bool = false

    @State private var watchdog = ArtifactLoadWatchdog(timeout: 15.0)
    @State private var spinnerDelayTask: Task<Void, Never>?
    @State private var didFinishFallbackTask: Task<Void, Never>?
    @State private var handoffTask: Task<Void, Never>?
    /// b12: after the handoff our spinner keeps covering the body under the web top bar until
    /// the page's own splash is gone (`ArtifactViewerScripts.pageLook`).
    @State private var pageContentShown: Bool = true
    /// Where the page's body area starts below its top bar, in points from the web view's top.
    @State private var coverTop: CGFloat = 0
    /// The page's body background, behind the cover.
    @State private var coverColor: Color?
    /// The strip beside the web view (side camera, landscape): the page's chrome colour in dark.
    @State private var stripColor: Color?
    @State private var coverTask: Task<Void, Never>?

    private var canonicalId: String {
        ArtifactLinks.canonicalizeId(request.id) ?? request.id
    }

    private var linkTarget: ArtifactLinkTarget {
        ArtifactLinkTarget(id: request.id, canonicalId: canonicalId, version: request.version)
    }

    private var currentScope: ArtifactViewerScope {
        ArtifactViewerScope(
            webBaseURL: model.core.environment.webURL,
            environmentId: model.core.environment.id,
            accountId: workspace.accountId,
            serverId: workspace.serverId,
            isDark: colorScheme == .dark
        )
    }

    private var currentSlotKey: String {
        currentScope.slotKey(
            canonicalId: canonicalId,
            version: request.version,
            hostConversationId: request.hostConversationId,
            lang: Locale.current.identifier
        )
    }

    private var embeddedURL: URL {
        ArtifactLinks.embeddedViewerURL(
            webBaseURL: model.core.environment.webURL,
            target: linkTarget,
            hostConversationId: request.hostConversationId,
            lang: Locale.current.identifier,
            panel: request.panel,
            commentId: request.commentId,
            hostDesktop: desktopMode
        )
    }

    private var canonicalShareURL: URL {
        ArtifactLinks.canonicalWebURL(
            webBaseURL: model.core.environment.webURL,
            id: canonicalId,
            version: shownVersion ?? request.version
        )
    }

    private var displayTitle: String {
        if let resolvedTitle, !resolvedTitle.isEmpty { return resolvedTitle }
        if let hint = request.titleHint, !hint.isEmpty { return hint }
        if let cardTitle = request.initialCard?.title, !cardTitle.isEmpty { return cardTitle }
        return L10n.t("ios_tab_artifacts", "Artifacts")
    }

    private var shouldShowNativeHeader: Bool {
        switch phase {
        case .error, .unavailable:
            return true
        case .loading:
            return true
        case .ready:
            return !drawsHostBar || !nativeHeaderRemoved
        }
    }

    /// One loading style (b12): the same spinner while loading and, after the web top bar takes
    /// over, until the page's content is in.
    private var showsLoadingCover: Bool {
        (phase == .loading && showDelayedSpinner) || (phase == .ready && !pageContentShown)
    }

    var body: some View {
        ZStack {
            Color.raftCanvas.ignoresSafeArea()

            if let slot, phase == .loading || phase == .ready {
                ArtifactWebViewContainer(
                    slot: slot,
                    webOrigin: currentScope.webOrigin,
                    canonicalId: canonicalId,
                    appHosts: workspace.artifactFlags.appHosts,
                    onPageSignals: handlePageSignals(_:),
                    onHostCommand: handleHostCommand(_:),
                    onOpenArtifact: handleOpenNestedArtifact(_:),
                    onOpenExternal: handleOpenExternal(_:),
                    onDidFinish: handleDidFinish,
                    onMainFrameError: handleLoadFailure,
                    onUnavailable: handleUnavailable,
                    onProcessTerminated: handleProcessTerminated,
                    onDownloadComplete: handleDownloadResult(_:)
                )
                .ignoresSafeArea(edges: .bottom)
                .background {
                    // The web page does not inset for the side camera, so the WebView stays
                    // inside the safe area; the strip beside it takes the page's own colour.
                    // Dark: the page's theme-color (its top bar and comment bar), not WebKit's
                    // grey under-page colour; light stays as it was (white).
                    (colorScheme == .dark ? stripColor : nil)
                        .map { AnyView($0.ignoresSafeArea()) }
                        ?? AnyView(Color(uiColor: slot.webView.underPageBackgroundColor).ignoresSafeArea())
                }
                .opacity(webOpacity)
            }

            // Always in the tree and faded by opacity: removing it (an `if` with a transition)
            // cut from the spinner to the page in one frame instead of fading.
            loadingOverlay
                .background {
                    // Handed off: the page's body colour under its own top bar, so the web
                    // app's splash never shows; before, the canvas is already behind.
                    if phase == .ready {
                        (coverColor ?? Color.raftCanvas)
                            .padding(.top, coverTop)
                            .ignoresSafeArea(edges: .bottom)
                    }
                }
                .opacity(showsLoadingCover ? 1 : 0)
                .animation(.easeOut(duration: 0.2), value: pageContentShown)
                .allowsHitTesting(showsLoadingCover)
                .accessibilityHidden(!showsLoadingCover)

            if phase == .error {
                errorStateView
            }

            if phase == .unavailable {
                unavailableStateView
            }
        }
        .overlay(alignment: .top) {
            if shouldShowNativeHeader {
                nativeHeaderBar
                    .opacity(phase == .ready && drawsHostBar ? nativeHeaderOpacity : 1)
                    .allowsHitTesting(!(phase == .ready && drawsHostBar && nativeHeaderOpacity < 0.05))
            }
        }
        .background {
            ArtifactInteractivePopEnabler()
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            if slot == nil && phase != .unavailable && phase != .error {
                attachOrCreateSlot(isRetry: false)
            }
        }
        .onDisappear {
            parkActiveSlotIfNeeded()
        }
        .task(id: "\(canonicalId)|\(request.version ?? -1)") {
            await revalidateOnOpen()
        }
        .onChange(of: model.session.session?.tokens.accessToken) { _, newToken in
            guard let newToken, !newToken.isEmpty else { return }
            ArtifactViewerKeepAlivePool.shared.pushRefreshedAccessToken(newToken)
        }
    }

    // MARK: - Subviews

    private var nativeHeaderBar: some View {
        ZStack {
            Text(verbatim: displayTitle)
                .raftFont(.grotesk(RaftFont.semibold, 17, relativeTo: .headline))
                .foregroundStyle(Color.raftTextPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 56)

            HStack(spacing: 0) {
                Button {
                    closeViewer()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(FloatingHeaderButtonStyle())
                .accessibilityLabel(Text(L10n.t("common_back", "Back")))
                .accessibilityIdentifier("artifact-viewer-back")

                Spacer(minLength: 0)

                if phase == .loading || phase == .ready {
                    Menu {
                        Button {
                            toggleDesktopMode(clearHostAction: false)
                        } label: {
                            Label(
                                desktopMode
                                    ? L10n.t("artifacts_viewer_mobile_mode", "Mobile mode")
                                    : L10n.t("artifacts_viewer_desktop_mode", "Desktop mode"),
                                systemImage: desktopMode ? "iphone" : "desktopcomputer"
                            )
                        }

                        Button {
                            copyCanonicalLink(clearHostAction: false)
                        } label: {
                            Label(
                                L10n.t("artifacts_menu_copy_link", "Copy link"),
                                systemImage: "doc.on.doc"
                            )
                        }

                        Button {
                            shareCanonicalLink(clearHostAction: false)
                        } label: {
                            Label(
                                L10n.t("common_share", "Share"),
                                systemImage: "square.and.arrow.up"
                            )
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .buttonStyle(FloatingHeaderButtonStyle())
                    .accessibilityLabel(Text(L10n.t("artifacts_viewer_more", "More")))
                    .accessibilityIdentifier("artifact-viewer-more")
                }
            }
            .padding(.horizontal, 16)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 5)
    }

    private var loadingOverlay: some View {
        VStack(spacing: 10) {
            ProgressView()
                .controlSize(.regular)
            Text(verbatim: L10n.t("artifacts_viewer_getting_page", "Getting the page"))
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(L10n.t("artifacts_viewer_loading_a11y", "Loading Artifact")))
    }

    private var errorStateView: some View {
        ScrollView {
            LoadErrorView(
                title: L10n.t("settings_webview_error_title", "Couldn’t load this page"),
                detail: L10n.t("settings_webview_error_body", "Check your connection and try again."),
                top: 160
            ) {
                retryLoad()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var unavailableStateView: some View {
        ScrollView {
            EmptyStateView(
                title: L10n.t("artifacts_viewer_unavailable_title", "Can’t open this Artifact"),
                detail: L10n.t("artifacts_viewer_unavailable_body", "It doesn’t exist, or you don’t have access to it."),
                top: 160
            ) {
                IllustrationSticker(systemImage: "doc.richtext", color: .raftStone, side: 64, symbolSize: 28)
            } actions: {
                SecondaryButton(title: L10n.t("common_close", "Close"), compact: true) {
                    closeViewer()
                }
                .accessibilityIdentifier("artifact-viewer-unavailable-close")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Slot Lifecycle

    private func attachOrCreateSlot(isRetry: Bool) {
        cancelTimers()

        guard let accessToken = model.session.session?.tokens.accessToken, !accessToken.isEmpty else {
            phase = .error
            return
        }

        // The page boots with this token and has no refresh token of its own: an expired one
        // makes the web app sign out and show its login form. Refresh first when it is close.
        if Self.tokenExpiresSoon(accessToken), !refreshingToken {
            refreshingToken = true
            phase = .loading
            startColdLoadTimers(slotKey: currentSlotKey)
            Task { @MainActor in
                _ = try? await model.core.session.refreshAccessToken(rejected: accessToken)
                refreshingToken = false
                guard phase == .loading, slot == nil else { return }
                attachOrCreateSlot(isRetry: isRetry)
            }
            return
        }

        let scope = currentScope
        let key = currentSlotKey
        let url = embeddedURL
        let serverSlug = model.servers.selectedServer?.slug

        if isRetry {
            ArtifactViewerKeepAlivePool.shared.drop(slotKey: key)
        }

        let acquired = ArtifactViewerKeepAlivePool.shared.takeOrCreate(
            slotKey: key,
            canonicalId: canonicalId,
            scope: scope,
            url: url,
            accessToken: accessToken,
            serverSlug: serverSlug,
            desktopMode: desktopMode
        )

        let pooled = acquired.slot
        self.slot = pooled

        if acquired.reused {
            let clearCloseScript = ArtifactViewerScripts.clearHostClose(webOrigin: scope.webOrigin)
            pooled.webView.evaluateJavaScript(clearCloseScript, completionHandler: nil)

            if pooled.desktopMode != desktopMode {
                pooled.desktopMode = desktopMode
                pooled.webView.evaluateJavaScript(
                    ArtifactViewerScripts.syncHostDesktop(webOrigin: scope.webOrigin, enabled: desktopMode),
                    completionHandler: nil
                )
                pooled.webView.evaluateJavaScript(
                    ArtifactViewerScripts.desktopViewport(webOrigin: scope.webOrigin, enabled: desktopMode),
                    completionHandler: nil
                )
            }

            if !hasConsumedInitialPanel, let panel = request.panel {
                hasConsumedInitialPanel = true
                pooled.webView.evaluateJavaScript(
                    ArtifactViewerScripts.openPanel(
                        webOrigin: scope.webOrigin,
                        panel: panel,
                        commentId: request.commentId
                    ),
                    completionHandler: nil
                )
            }

            if let existingURL = pooled.webView.url ?? pooled.currentURL {
                let signals = ArtifactLinks.parsePageSignals(from: existingURL)
                if signals.drawsHostBar {
                    pooled.drawsHostBar = true
                }
                if let shown = signals.shownVersion {
                    shownVersion = shown
                }
            }

            drawsHostBar = pooled.drawsHostBar

            if pooled.isLoaded {
                phase = .ready
                webOpacity = 1
                showDelayedSpinner = false
                pageContentShown = true
                refreshPageLook(in: pooled.webView)
                if drawsHostBar {
                    nativeHeaderOpacity = 0
                    nativeHeaderRemoved = true
                } else {
                    nativeHeaderOpacity = 1
                    nativeHeaderRemoved = false
                }
                return
            }
        } else if acquired.promotedFromWarm {
            hasConsumedInitialPanel = true
            let relative = relativePathAndQuery(from: url)
            // A real load, not an in-page route change: the warm page's own `hostLoaded`
            // signal must not count as this Artifact being ready (it showed a blank page).
            _ = relative
            pooled.isLoaded = false
            pooled.drawsHostBar = false
            pooled.webView.load(URLRequest(url: url))
        } else {
            hasConsumedInitialPanel = true
        }

        // Cold load or promoted warm slot awaiting page ready.
        phase = .loading
        webOpacity = 0
        pageContentShown = false
        coverTop = 0
        coverColor = nil
        nativeHeaderOpacity = 1
        nativeHeaderRemoved = false
        showDelayedSpinner = false

        startColdLoadTimers(slotKey: key)
    }

    /// True when the JWT access token expires within 60 s (or cannot be read).
    static func tokenExpiresSoon(_ token: String, now: Date = Date()) -> Bool {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return false }
        var b64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = (obj["exp"] as? NSNumber)?.doubleValue else { return false }
        return exp - 60 <= now.timeIntervalSince1970
    }

    private func startColdLoadTimers(slotKey: String) {
        spinnerDelayTask?.cancel()
        spinnerDelayTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, phase == .loading else { return }
            withAnimation(.easeOut(duration: 0.15)) {
                showDelayedSpinner = true
            }
        }

        watchdog.start {
            guard phase == .loading else { return }
            dropCurrentSlotAndShowError(slotKey: slotKey)
        }
    }

    private func parkActiveSlotIfNeeded() {
        cancelTimers()
        guard let activeSlot = slot else { return }
        slot = nil

        if phase == .unavailable || phase == .error || !activeSlot.isHealthy {
            activeSlot.tearDown()
            return
        }

        let clearScript = ArtifactViewerScripts.clearHostClose(webOrigin: activeSlot.scope.webOrigin)
        activeSlot.webView.evaluateJavaScript(clearScript, completionHandler: nil)
        ArtifactViewerKeepAlivePool.shared.park(activeSlot)
    }

    private func closeViewer() {
        parkActiveSlotIfNeeded()
        dismiss()
    }

    private func retryLoad() {
        phase = .loading
        drawsHostBar = false
        attachOrCreateSlot(isRetry: true)
    }

    private func cancelTimers() {
        watchdog.cancel()
        spinnerDelayTask?.cancel()
        spinnerDelayTask = nil
        didFinishFallbackTask?.cancel()
        didFinishFallbackTask = nil
        handoffTask?.cancel()
        handoffTask = nil
        coverTask?.cancel()
        coverTask = nil
    }

    // MARK: - Revalidation

    private func revalidateOnOpen() async {
        let ref = ArtifactSummaryRef(id: canonicalId, version: request.version)
        let answer = await workspace.artifactSummaries.refresh(ref)
        guard !Task.isCancelled else { return }
        switch answer {
        case .ok(let card):
            if !card.title.isEmpty {
                resolvedTitle = card.title
            }
        case .deleted, .unavailable:
            handleUnavailable()
        }
    }

    // MARK: - Page Signals & Handoff

    private func handlePageSignals(_ signals: ArtifactViewerPageSignals) {
        if let shown = signals.shownVersion {
            shownVersion = shown
        }
        if signals.drawsHostBar != drawsHostBar {
            drawsHostBar = signals.drawsHostBar
            slot?.drawsHostBar = signals.drawsHostBar
            if phase == .ready && drawsHostBar && !nativeHeaderRemoved {
                fadeOutNativeHeader()
            }
        }
        if signals.saysLoaded {
            slot?.isLoaded = true
            completeHandoffIfNeeded()
        }
    }

    private func handleDidFinish() {
        guard phase == .loading else { return }

        // If the page already signaled `hostLoaded=1`, complete immediately.
        if let url = slot?.webView.url, ArtifactLinks.parsePageSignals(from: url).saysLoaded {
            slot?.isLoaded = true
            completeHandoffIfNeeded()
            return
        }

        // Otherwise wait up to 300ms for `hostLoaded=1`, then probe content and hand off.
        didFinishFallbackTask?.cancel()
        didFinishFallbackTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, phase == .loading, let webView = slot?.webView else { return }

            // Keep probing until real content shows; the 15 s watchdog owns the failure path.
            while !Task.isCancelled, phase == .loading {
                if await probeContent(in: webView) {
                    guard !Task.isCancelled, phase == .loading else { return }
                    slot?.isLoaded = true
                    completeHandoffIfNeeded()
                    return
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    private func probeContent(in webView: WKWebView) async -> Bool {
        await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(ArtifactViewerScripts.contentProbe()) { result, _ in
                if let boolVal = result as? Bool {
                    continuation.resume(returning: boolVal)
                } else if let numVal = result as? NSNumber {
                    continuation.resume(returning: numVal.boolValue)
                } else {
                    continuation.resume(returning: false)
                }
            }
        }
    }

    private func completeHandoffIfNeeded() {
        guard phase == .loading, coverTask == nil else { return }

        watchdog.succeed()
        didFinishFallbackTask?.cancel()
        didFinishFallbackTask = nil

        // Read the page first, so the cover starts right under the web top bar and in the
        // page's colour from the first frame of the handoff.
        coverTask = Task { @MainActor in
            let first = await pageLook()
            guard !Task.isCancelled, phase == .loading else { return }
            if let first { apply(first) }
            spinnerDelayTask?.cancel()
            spinnerDelayTask = nil

            let splashUp = first.map { $0.splash || !$0.ready } ?? false
            pageContentShown = !splashUp
            phase = .ready
            showDelayedSpinner = false

            withAnimation(.easeOut(duration: 0.12)) {
                webOpacity = 1
            }

            if drawsHostBar {
                fadeOutNativeHeader()
            }

            guard splashUp else { coverTask = nil; return }
            // Keep our spinner over the body until the page's own splash is gone (at most 10 s:
            // the content is then whatever the page shows).
            let deadline = Date().addingTimeInterval(10)
            while !Task.isCancelled, phase == .ready, Date() < deadline {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { return }
                guard let look = await pageLook() else { continue }
                apply(look)
                if !look.splash && look.ready { break }
            }
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                pageContentShown = true
            }
            coverTask = nil
        }
    }

    private func pageLook() async -> ArtifactViewerScripts.PageLook? {
        guard let webView = slot?.webView else { return nil }
        return await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(ArtifactViewerScripts.pageLook()) { result, _ in
                continuation.resume(returning: ArtifactViewerScripts.PageLook.parse(result))
            }
        }
    }

    /// The cover's top and colour and the side strip's colour from the page.
    private func apply(_ look: ArtifactViewerScripts.PageLook) {
        if let top = look.bodyTop, top >= 0, let webView = slot?.webView {
            // CSS px to points (desktop mode lays the page out wider than the view).
            let scale = look.width > 0 ? webView.bounds.width / look.width : 1
            coverTop = CGFloat(top) * scale
        }
        if let canvas = ArtifactViewerScripts.cssColor(look.canvas), canvas.cgColor.alpha > 0.99 {
            coverColor = Color(uiColor: canvas)
        }
        if let chrome = look.chromeColor {
            stripColor = Color(uiColor: chrome)
        }
    }

    private func refreshPageLook(in webView: WKWebView) {
        Task { @MainActor in
            if let look = await pageLook() { apply(look) }
        }
    }

    private func fadeOutNativeHeader() {
        handoffTask?.cancel()
        handoffTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(30))
            guard !Task.isCancelled, phase == .ready, drawsHostBar else { return }
            withAnimation(.easeOut(duration: 0.15)) {
                nativeHeaderOpacity = 0
            }
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled, phase == .ready, drawsHostBar else { return }
            nativeHeaderRemoved = true
        }
    }

    // MARK: - Error / Unavailable Handling

    private func handleLoadFailure() {
        guard phase != .unavailable else { return }
        dropCurrentSlotAndShowError(slotKey: currentSlotKey)
    }

    private func handleProcessTerminated() {
        guard phase != .unavailable else { return }
        ArtifactViewerKeepAlivePool.shared.evict(canonicalId: canonicalId)
        dropCurrentSlotAndShowError(slotKey: currentSlotKey)
    }

    private func dropCurrentSlotAndShowError(slotKey: String) {
        cancelTimers()
        if let active = slot {
            active.isHealthy = false
            active.tearDown()
            slot = nil
        }
        ArtifactViewerKeepAlivePool.shared.drop(slotKey: slotKey)
        showDelayedSpinner = false
        phase = .error
        nativeHeaderOpacity = 1
        nativeHeaderRemoved = false
    }

    private func handleUnavailable() {
        cancelTimers()
        if let active = slot {
            active.isHealthy = false
            active.tearDown()
            slot = nil
        }
        ArtifactViewerKeepAlivePool.shared.evict(canonicalId: canonicalId)
        workspace.artifactSummaries.evict(canonicalId: canonicalId)
        showDelayedSpinner = false
        phase = .unavailable
        nativeHeaderOpacity = 1
        nativeHeaderRemoved = false
    }

    // MARK: - Host Commands & Actions

    private func handleHostCommand(_ command: ArtifactViewerHostCommand) {
        switch command {
        case .close:
            closeViewer()

        case .desktopMode:
            toggleDesktopMode(clearHostAction: true)

        case .copyLink:
            copyCanonicalLink(clearHostAction: true)

        case .shareLink:
            shareCanonicalLink(clearHostAction: true)

        case .openMessage(let pathAndQuery):
            if let active = slot {
                active.webView.evaluateJavaScript(
                    ArtifactViewerScripts.clearHostOpen(webOrigin: active.scope.webOrigin),
                    completionHandler: nil
                )
            }
            navigateToHostMessage(pathAndQuery: pathAndQuery)
        }
    }

    private func toggleDesktopMode(clearHostAction: Bool) {
        desktopMode.toggle()
        UserDefaults.standard.set(desktopMode, forKey: Self.desktopModeDefaultsKey)

        guard let active = slot else { return }
        active.desktopMode = desktopMode
        let origin = active.scope.webOrigin
        active.webView.evaluateJavaScript(
            ArtifactViewerScripts.syncHostDesktop(
                webOrigin: origin,
                enabled: desktopMode,
                clearHostAction: clearHostAction
            ),
            completionHandler: nil
        )
        active.webView.evaluateJavaScript(
            ArtifactViewerScripts.desktopViewport(webOrigin: origin, enabled: desktopMode),
            completionHandler: nil
        )
    }

    private func copyCanonicalLink(clearHostAction: Bool) {
        if clearHostAction, let active = slot {
            active.webView.evaluateJavaScript(
                ArtifactViewerScripts.syncHostDesktop(
                    webOrigin: active.scope.webOrigin,
                    enabled: desktopMode,
                    clearHostAction: true
                ),
                completionHandler: nil
            )
        }
        UIPasteboard.general.string = canonicalShareURL.absoluteString
        model.showToast(L10n.t("artifacts_menu_link_copied", "Link copied"))
    }

    private func shareCanonicalLink(clearHostAction: Bool) {
        if clearHostAction, let active = slot {
            active.webView.evaluateJavaScript(
                ArtifactViewerScripts.syncHostDesktop(
                    webOrigin: active.scope.webOrigin,
                    enabled: desktopMode,
                    clearHostAction: true
                ),
                completionHandler: nil
            )
        }
        ArtifactSharePresenter.present(items: [canonicalShareURL])
    }

    private func handleOpenNestedArtifact(_ target: ArtifactLinkTarget) {
        model.openArtifact(
            ArtifactViewerRequest(
                id: target.canonicalId,
                version: target.version,
                hostConversationId: request.hostConversationId
            )
        )
    }

    private func handleOpenExternal(_ url: URL) {
        UIApplication.shared.open(url)
    }

    private func navigateToHostMessage(pathAndQuery: String) {
        guard let components = URLComponents(string: pathAndQuery) else { return }
        let segments = components.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let queryItems = components.queryItems ?? []

        let msgId = queryItems.first(where: { $0.name == "msg" })?.value
        let threadId = queryItems.first(where: { $0.name == "thread" })?.value
        let taskParam = queryItems.first(where: { $0.name == "task" })?.value

        // Parse `/s/<slug>/channel/<id>` or `/s/<slug>/dm/<id>` (or `/channel/<id>`, `/dm/<id>`).
        var kindToken: String?
        var targetId: String?
        if segments.count >= 4, segments[0] == "s" {
            kindToken = segments[2]
            targetId = segments[3]
        } else if segments.count >= 2 {
            kindToken = segments[0]
            targetId = segments[1]
        }

        // Task route: `task=<channelId>:task:<taskId>` or `task=<taskId>`.
        if let taskParam, !taskParam.isEmpty {
            let parts = taskParam.components(separatedBy: ":task:")
            let taskId = parts.count == 2 ? parts[1] : taskParam
            if let existingTask = workspace.taskStore.task(id: taskId) {
                model.push(.task(TaskRef(existingTask)))
                return
            }
            if let conversationId = targetId, !conversationId.isEmpty {
                let title = workspace.channelList.row(id: conversationId)?.title
                    ?? workspace.channelList.channel(id: conversationId)?.name
                    ?? ""
                model.push(.conversation(ConversationRef(
                    channelId: conversationId,
                    title: title,
                    kind: .task,
                    focusMessageId: msgId,
                    lastReadSeq: nil,
                    subtitle: nil
                )))
                return
            }
        }

        guard let targetId, !targetId.isEmpty, let kindToken else { return }

        let isDM = kindToken == "dm"
        let title = workspace.channelList.row(id: targetId)?.title
            ?? workspace.channelList.channel(id: targetId)?.name
            ?? ""

        if let threadId, !threadId.isEmpty {
            model.push(.thread(ThreadRef(
                parentChannelId: targetId,
                parentMessageId: threadId,
                threadChannelId: nil,
                title: title,
                focusMessageId: msgId,
                parent: nil
            )))
            return
        }

        if kindToken == "channel" || kindToken == "dm" {
            model.push(.conversation(ConversationRef(
                channelId: targetId,
                title: title,
                kind: isDM ? .directMessage : .channel,
                focusMessageId: msgId,
                lastReadSeq: nil,
                subtitle: nil
            )))
        }
    }

    // MARK: - Downloads

    private func handleDownloadResult(_ result: ArtifactDownloadHandler.DownloadResult) {
        switch result {
        case .finished(let tempFileURL, let suggestedFilename):
            let cleanName = ArtifactDownloadHandler.sanitizeFilename(suggestedFilename)
            Task { @MainActor in
                do {
                    let savedURL = try await Task.detached(priority: .userInitiated) {
                        try Self.saveDownloadedFileToDocuments(
                            from: tempFileURL,
                            cleanName: cleanName
                        )
                    }.value
                    model.showToast(
                        RaftToastItem.success(
                            L10n.t("file_preview_export_saved", "Saved to Files"),
                            action: RaftToastItem.Action(
                                title: L10n.t("file_preview_action_open", "Open"),
                                perform: {
                                    ArtifactQuickLookPresenter.present(url: savedURL)
                                }
                            )
                        )
                    )
                } catch {
                    model.showToast(
                        RaftToastItem.failure(
                            L10n.t("file_preview_download_failed", "Couldn’t download file. Try again.")
                        )
                    )
                }
            }

        case .failed, .tooLarge:
            model.showToast(
                RaftToastItem.failure(
                    L10n.t("file_preview_download_failed", "Couldn’t download file. Try again.")
                )
            )
        }
    }

    private nonisolated static func saveDownloadedFileToDocuments(from tempURL: URL, cleanName: String) throws -> URL {
        let fm = FileManager.default
        guard let docsDir = fm.urls(for: .documentDirectory, in: .userDomainMask).first else {
            throw CocoaError(.fileWriteNoPermission)
        }

        let nsName = cleanName as NSString
        let baseName = nsName.deletingPathExtension
        let ext = nsName.pathExtension

        var candidate = docsDir.appendingPathComponent(cleanName)
        var suffix = 1
        while fm.fileExists(atPath: candidate.path) {
            let nextName = ext.isEmpty ? "\(baseName) (\(suffix))" : "\(baseName) (\(suffix)).\(ext)"
            candidate = docsDir.appendingPathComponent(nextName)
            suffix += 1
        }

        try fm.copyItem(at: tempURL, to: candidate)
        try? fm.removeItem(at: tempURL)
        return candidate
    }

    private func relativePathAndQuery(from url: URL) -> String {
        var path = url.path.isEmpty ? "/" : url.path
        if let query = url.query, !query.isEmpty {
            path += "?\(query)"
        }
        return path
    }
}

// MARK: - Pooled WKWebView Container

private struct ArtifactWebViewContainer: UIViewRepresentable {
    let slot: ArtifactPooledWebView
    let webOrigin: String
    let canonicalId: String
    let appHosts: Set<String>
    let onPageSignals: @MainActor (ArtifactViewerPageSignals) -> Void
    let onHostCommand: @MainActor (ArtifactViewerHostCommand) -> Void
    let onOpenArtifact: @MainActor (ArtifactLinkTarget) -> Void
    let onOpenExternal: @MainActor (URL) -> Void
    let onDidFinish: @MainActor () -> Void
    let onMainFrameError: @MainActor () -> Void
    let onUnavailable: @MainActor () -> Void
    let onProcessTerminated: @MainActor () -> Void
    let onDownloadComplete: @MainActor (ArtifactDownloadHandler.DownloadResult) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> ContainerView {
        let container = ContainerView()
        container.backgroundColor = .clear
        container.isOpaque = false
        attach(slot.webView, to: container, coordinator: context.coordinator)
        return container
    }

    func updateUIView(_ container: ContainerView, context: Context) {
        context.coordinator.parent = self
        if container.hostedWebView !== slot.webView {
            attach(slot.webView, to: container, coordinator: context.coordinator)
        }
    }

    static func dismantleUIView(_ container: ContainerView, coordinator: Coordinator) {
        coordinator.detach()
        container.detachWebView()
    }

    private func attach(_ webView: WKWebView, to container: ContainerView, coordinator: Coordinator) {
        container.attach(webView)
        coordinator.attach(to: webView)
    }

    final class ContainerView: UIView {
        weak var hostedWebView: WKWebView?

        func attach(_ webView: WKWebView) {
            if hostedWebView === webView, webView.superview === self {
                return
            }
            hostedWebView?.removeFromSuperview()
            webView.removeFromSuperview()
            webView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(webView)
            NSLayoutConstraint.activate([
                webView.leadingAnchor.constraint(equalTo: leadingAnchor),
                webView.trailingAnchor.constraint(equalTo: trailingAnchor),
                webView.topAnchor.constraint(equalTo: topAnchor),
                webView.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            hostedWebView = webView
        }

        func detachWebView() {
            hostedWebView?.removeFromSuperview()
            hostedWebView = nil
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: ArtifactWebViewContainer
        private weak var observedWebView: WKWebView?
        private var urlObservation: NSKeyValueObservation?
        private var lastHandledHostFragment: String?
        private lazy var downloadHandler: ArtifactDownloadHandler = ArtifactDownloadHandler { [weak self] result in
            self?.parent.onDownloadComplete(result)
        }

        init(parent: ArtifactWebViewContainer) {
            self.parent = parent
            super.init()
        }

        func attach(to webView: WKWebView) {
            if observedWebView === webView {
                webView.navigationDelegate = self
                return
            }
            detach()
            observedWebView = webView
            webView.navigationDelegate = self
            urlObservation = webView.observe(\.url, options: [.new]) { [weak self] webView, _ in
                let newURL = webView.url
                Task { @MainActor [weak self] in
                    guard let self, let url = newURL else { return }
                    self.processObservedURL(url)
                }
            }
            if let currentURL = webView.url {
                processObservedURL(currentURL)
            }
        }

        func detach() {
            urlObservation?.invalidate()
            urlObservation = nil
            if observedWebView?.navigationDelegate === self {
                observedWebView?.navigationDelegate = nil
            }
            observedWebView = nil
            lastHandledHostFragment = nil
        }

        private func processObservedURL(_ url: URL) {
            guard ArtifactViewerScope.originString(from: url) == parent.webOrigin else { return }
            parent.slot.currentURL = url

            let signals = ArtifactLinks.parsePageSignals(from: url)
            parent.onPageSignals(signals)

            let fragment = url.fragment ?? ""
            if fragment.isEmpty {
                lastHandledHostFragment = nil
                return
            }
            if let command = ArtifactLinks.parseHostHash(fragment) {
                guard lastHandledHostFragment != fragment else { return }
                lastHandledHostFragment = fragment
                parent.onHostCommand(command)
            } else {
                lastHandledHostFragment = nil
            }
        }

        // MARK: WKNavigationDelegate

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            let url = navigationAction.request.url
            let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
            let decision = ArtifactNavigationGuard.decideNavigation(
                url: url,
                isMainFrame: isMainFrame,
                navigationType: navigationAction.navigationType,
                webOrigin: parent.webOrigin
            )

            switch decision {
            case .hostCommand(let command):
                let fragment = url?.fragment ?? ""
                if lastHandledHostFragment != fragment {
                    lastHandledHostFragment = fragment
                    parent.onHostCommand(command)
                }
                return .cancel

            case .openExternal(let externalURL):
                if let nestedTarget = parseNestedArtifactTarget(for: externalURL) {
                    parent.onOpenArtifact(nestedTarget)
                } else {
                    parent.onOpenExternal(externalURL)
                }
                return .cancel

            case .allow:
                if isMainFrame,
                   navigationAction.navigationType == .linkActivated,
                   let url,
                   let nestedTarget = parseNestedArtifactTarget(for: url),
                   nestedTarget.canonicalId != parent.canonicalId {
                    parent.onOpenArtifact(nestedTarget)
                    return .cancel
                }
                return .allow

            case .download:
                return .download

            case .cancel, .unavailable:
                return .cancel
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse
        ) async -> WKNavigationResponsePolicy {
            let httpResponse = navigationResponse.response as? HTTPURLResponse
            let statusCode = httpResponse?.statusCode
            let contentDisposition = httpResponse?.value(forHTTPHeaderField: "Content-Disposition")
            let decision = ArtifactNavigationGuard.decideResponse(
                statusCode: statusCode,
                canShowMIMEType: navigationResponse.canShowMIMEType,
                contentDisposition: contentDisposition,
                isMainFrame: navigationResponse.isForMainFrame
            )

            switch decision {
            case .unavailable:
                parent.onUnavailable()
                return .cancel
            case .download:
                return .download
            case .allow:
                return .allow
            case .cancel, .hostCommand, .openExternal:
                return .cancel
            }
        }

        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            downloadHandler.attach(download)
        }

        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            downloadHandler.attach(download)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if let url = webView.url {
                processObservedURL(url)
            }
            parent.onDidFinish()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            guard !Self.isBenignNavigationError(error) else { return }
            parent.onMainFrameError()
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            guard !Self.isBenignNavigationError(error) else { return }
            parent.onMainFrameError()
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            parent.onProcessTerminated()
        }

        private func parseNestedArtifactTarget(for url: URL) -> ArtifactLinkTarget? {
            let raw = url.absoluteString
            return ArtifactLinks.parseTarget(raw, appHosts: parent.appHosts)
                ?? ArtifactLinks.parseOpenAddress(raw, appHosts: parent.appHosts)
        }

        private static func isBenignNavigationError(_ error: Error) -> Bool {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                return true
            }
            // WebKit frame load interrupted by policy change (e.g., download or cancelled hash nav).
            if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 {
                return true
            }
            return false
        }
    }
}

// MARK: - Interactive Pop Gesture Preservation

/// Preserves the native interactive edge swipe-back gesture while the navigation bar is hidden.
private struct ArtifactInteractivePopEnabler: UIViewRepresentable {
    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {}

    @MainActor
    final class ProbeView: UIView, UIGestureRecognizerDelegate {
        private weak var navigationController: UINavigationController?
        private weak var previousDelegate: UIGestureRecognizerDelegate?
        private var didInstall = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                installIfNeeded()
            } else {
                restoreIfNeeded()
            }
        }

        private func installIfNeeded() {
            guard !didInstall, let nav = findNavigationController() else { return }
            navigationController = nav
            if let pop = nav.interactivePopGestureRecognizer {
                previousDelegate = pop.delegate
                pop.isEnabled = true
                pop.delegate = self
                didInstall = true
            }
        }

        private func restoreIfNeeded() {
            guard didInstall else { return }
            if let pop = navigationController?.interactivePopGestureRecognizer, pop.delegate === self {
                pop.delegate = previousDelegate
            }
            navigationController = nil
            previousDelegate = nil
            didInstall = false
        }

        private func findNavigationController() -> UINavigationController? {
            var responder: UIResponder? = self
            while let current = responder {
                if let vc = current as? UIViewController, let nav = vc.navigationController {
                    return nav
                }
                responder = current.next
            }
            return nil
        }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let nav = navigationController else { return false }
            return nav.viewControllers.count > 1 && nav.transitionCoordinator == nil
        }
    }
}

// MARK: - Share Sheet & QuickLook Presenters

@MainActor
private enum ArtifactSharePresenter {
    static func present(items: [Any]) {
        guard let presenter = topViewController() else { return }
        let activity = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(
                x: presenter.view.bounds.midX,
                y: presenter.view.safeAreaInsets.top + 44,
                width: 1,
                height: 1
            )
            popover.permittedArrowDirections = []
        }
        presenter.present(activity, animated: true)
    }

    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let keyWindow = scenes
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
            ?? scenes.first?.windows.first
        var top = keyWindow?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}

@MainActor
private final class ArtifactQuickLookPresenter: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
    private static var activePresenter: ArtifactQuickLookPresenter?
    private let fileURL: URL

    private init(fileURL: URL) {
        self.fileURL = fileURL
        super.init()
    }

    static func present(url: URL) {
        guard let presenter = ArtifactSharePresenter.topViewController() else { return }
        let handler = ArtifactQuickLookPresenter(fileURL: url)
        activePresenter = handler
        let controller = QLPreviewController()
        controller.dataSource = handler
        controller.delegate = handler
        presenter.present(controller, animated: true)
    }

    nonisolated func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
        1
    }

    nonisolated func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
        fileURL as NSURL
    }

    nonisolated func previewControllerDidDismiss(_ controller: QLPreviewController) {
        MainActor.assumeIsolated {
            if Self.activePresenter === self {
                Self.activePresenter = nil
            }
        }
    }
}
