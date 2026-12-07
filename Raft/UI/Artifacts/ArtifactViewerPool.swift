import Foundation
import UIKit
import WebKit

// MARK: - Viewer Scope

/// Identifies the isolation boundary for pooled artifact WebViews.
/// Any change in origin, deployment environment, signed-in account, active server, or appearance
/// invalidates previously pooled slots so credentials and state never bleed across contexts.
struct ArtifactViewerScope: Hashable, Sendable {
    let webOrigin: String
    let environmentId: String
    let accountId: String
    let serverId: String
    let isDark: Bool

    init(
        webOrigin: String,
        environmentId: String,
        accountId: String,
        serverId: String,
        isDark: Bool
    ) {
        self.webOrigin = webOrigin
        self.environmentId = environmentId
        self.accountId = accountId
        self.serverId = serverId
        self.isDark = isDark
    }

    init(
        webBaseURL: URL,
        environmentId: String,
        accountId: String,
        serverId: String,
        isDark: Bool
    ) {
        self.webOrigin = Self.originString(from: webBaseURL)
        self.environmentId = environmentId
        self.accountId = accountId
        self.serverId = serverId
        self.isDark = isDark
    }

    var baseKey: String {
        "artifact-viewer|\(webOrigin)|\(environmentId)|\(accountId)|\(serverId)|\(isDark ? "dark" : "light")"
    }

    func slotKey(
        canonicalId: String,
        version: Int?,
        hostConversationId: String?,
        lang: String?
    ) -> String {
        let versionPart = version.map { "v\($0)" } ?? "latest"
        let conversationPart = hostConversationId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let langPart = lang?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return "\(baseKey)|\(canonicalId)|\(versionPart)|\(conversationPart)|\(langPart)"
    }

    var warmSlotKey: String {
        "\(baseKey)|warm"
    }

    /// Deterministic UUID for `WKWebsiteDataStore(forIdentifier:)`, isolating cookies, localStorage,
    /// and IndexedDB per account.
    var websiteDataStoreIdentifier: UUID {
        AccountRecord.webDataStoreIdentifier(forAccountId: accountId)
    }

    /// Computes a browser-compatible `window.location.origin` string (`scheme://host[:port]`),
    /// omitting default HTTP/HTTPS ports.
    static func originString(from url: URL) -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let rawScheme = components.scheme?.lowercased(),
              let rawHost = components.host?.lowercased(),
              !rawScheme.isEmpty,
              !rawHost.isEmpty else {
            return url.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        if let port = components.port {
            let isDefault = (rawScheme == "https" && port == 443) || (rawScheme == "http" && port == 80)
            if !isDefault {
                return "\(rawScheme)://\(rawHost):\(port)"
            }
        }
        return "\(rawScheme)://\(rawHost)"
    }
}

// MARK: - Origin-Guarded JavaScript Builders

enum ArtifactViewerScripts {
    /// Escapes a Swift string into a safe JavaScript double-quoted string literal.
    static func jsString(_ value: String) -> String {
        var out = "\""
        out.reserveCapacity(value.count + 2)
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x22: out += "\\\""      // "
            case 0x5C: out += "\\\\"      // \
            case 0x08: out += "\\b"
            case 0x0C: out += "\\f"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x3C: out += "\\u003c"   // <
            case 0x3E: out += "\\u003e"   // >
            case 0x2028: out += "\\u2028" // JS line separator
            case 0x2029: out += "\\u2029" // JS paragraph separator
            case 0x00..<0x20:
                out += String(format: "\\u%04x", scalar.value)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
        return out
    }

    /// Wraps `body` in a strict top-frame + exact-origin guard so injected scripts
    /// never execute inside sandboxed iframes or on `raftusercontent.com`.
    static func guarded(webOrigin: String, body: String) -> String {
        "(function(){ if (window.top !== window || window.location.origin !== \(jsString(webOrigin))) return; \(body) })();"
    }

    /// Document-start auth bootstrap script. Writes host access token and binding into
    /// `localStorage` on the trusted web origin only, and removes any stale refresh token.
    static func authBootstrap(
        webOrigin: String,
        accessToken: String,
        accountId: String,
        serverId: String,
        serverSlug: String?
    ) -> String {
        var lines: [String] = [
            "try {",
            "  window.localStorage.setItem(\"slock_access_token\", \(jsString(accessToken)));",
            "  window.localStorage.setItem(\"slock_host_auth_binding\", JSON.stringify({ accountId: \(jsString(accountId)), serverId: \(jsString(serverId)), sessionGeneration: 0, webViewGeneration: 0 }));",
        ]
        if let serverSlug, !serverSlug.isEmpty {
            lines.append("  window.localStorage.setItem(\"slock_last_server_slug\", \(jsString(serverSlug)));")
        }
        lines.append("  window.localStorage.removeItem(\"slock_refresh_token\");")
        lines.append("} catch (_) {}")
        return guarded(webOrigin: webOrigin, body: lines.joined(separator: " "))
    }

    /// Pushes a refreshed access token into an already-loaded viewer without reloading the page.
    static func runtimeTokenUpdate(webOrigin: String, accessToken: String) -> String {
        let body = """
        try { \
        var t = \(jsString(accessToken)); \
        window.localStorage.setItem("slock_access_token", t); \
        window.dispatchEvent(new CustomEvent("raft:host-access-token-updated", { detail: { accessToken: t } })); \
        } catch (_) {}
        """
        return guarded(webOrigin: webOrigin, body: body)
    }

    /// Enables or disables desktop viewport (`width=1280` without scale limits) and keeps it
    /// enforced across SPA head mutations while enabled.
    static func desktopViewport(webOrigin: String, enabled: Bool) -> String {
        if enabled {
            let body = """
            try { \
            var targetContent = "width=1280"; \
            var applyViewport = function() { \
              var head = document.head || document.getElementsByTagName("head")[0]; \
              if (!head) return; \
              var meta = head.querySelector('meta[name="viewport"]'); \
              if (!meta) { \
                meta = document.createElement("meta"); \
                meta.setAttribute("name", "viewport"); \
                head.appendChild(meta); \
              } \
              if (meta.getAttribute("content") !== targetContent) { \
                meta.setAttribute("content", targetContent); \
              } \
            }; \
            applyViewport(); \
            if (document.readyState === "loading") { \
              document.addEventListener("DOMContentLoaded", applyViewport, { once: true }); \
            } \
            if (window.__raftDesktopViewportObserver) { \
              try { window.__raftDesktopViewportObserver.disconnect(); } catch (_) {} \
            } \
            var obs = new MutationObserver(function() { applyViewport(); }); \
            var root = document.head || document.documentElement; \
            if (root) { obs.observe(root, { childList: true, subtree: true, attributes: true, attributeFilter: ["content"] }); } \
            window.__raftDesktopViewportObserver = obs; \
            } catch (_) {}
            """
            return guarded(webOrigin: webOrigin, body: body)
        } else {
            let body = """
            try { \
            if (window.__raftDesktopViewportObserver) { \
              try { window.__raftDesktopViewportObserver.disconnect(); } catch (_) {} \
              window.__raftDesktopViewportObserver = null; \
            } \
            var head = document.head || document.getElementsByTagName("head")[0]; \
            if (head) { \
              var meta = head.querySelector('meta[name="viewport"]'); \
              if (!meta) { \
                meta = document.createElement("meta"); \
                meta.setAttribute("name", "viewport"); \
                head.appendChild(meta); \
              } \
              meta.setAttribute("content", "width=device-width, initial-scale=1"); \
            } \
            } catch (_) {}
            """
            return guarded(webOrigin: webOrigin, body: body)
        }
    }

    /// Synchronizes `hostDesktop=on|off` in `location.search`, optionally clears `#host=<action>`
    /// (preserving `#host=close`), and notifies the web viewer via `raft:host-state`.
    static func syncHostDesktop(
        webOrigin: String,
        enabled: Bool,
        clearHostAction: Bool = false
    ) -> String {
        let flag = enabled ? "on" : "off"
        let clearClause = clearHostAction
            ? """
            if (u.hash && u.hash.indexOf("#host=") === 0 && u.hash !== "#host=close" && u.hash.indexOf("#host=close&") !== 0) { \
              u.hash = ""; \
            }
            """
            : ""
        let body = """
        try { \
        var u = new URL(window.location.href); \
        u.searchParams.set("hostDesktop", "\(flag)"); \
        \(clearClause) \
        window.history.replaceState(window.history.state, "", u.pathname + u.search + u.hash); \
        window.dispatchEvent(new Event("raft:host-state")); \
        } catch (_) {}
        """
        return guarded(webOrigin: webOrigin, body: body)
    }

    /// Strips `#host=close` from the current URL via `history.replaceState`, restoring `restoreHash`.
    static func clearHostClose(webOrigin: String, restoreHash: String = "") -> String {
        let normalizedRestore = normalizeHash(restoreHash)
        let body = """
        try { \
        var u = new URL(window.location.href); \
        if (u.hash === "#host=close" || u.hash.indexOf("#host=close&") === 0) { \
          u.hash = \(jsString(normalizedRestore)); \
          window.history.replaceState(window.history.state, "", u.pathname + u.search + u.hash); \
        } \
        } catch (_) {}
        """
        return guarded(webOrigin: webOrigin, body: body)
    }

    /// Strips `#host=open&to=...` from the current URL via `history.replaceState`, restoring `restoreHash`.
    static func clearHostOpen(webOrigin: String, restoreHash: String = "") -> String {
        let normalizedRestore = normalizeHash(restoreHash)
        let body = """
        try { \
        var u = new URL(window.location.href); \
        if (u.hash === "#host=open" || u.hash.indexOf("#host=open&") === 0) { \
          u.hash = \(jsString(normalizedRestore)); \
          window.history.replaceState(window.history.state, "", u.pathname + u.search + u.hash); \
        } \
        } catch (_) {}
        """
        return guarded(webOrigin: webOrigin, body: body)
    }

    /// Navigates a promoted warm slot to a specific artifact route without a full page reload.
    static func navigateInWarmSlot(webOrigin: String, relativePathAndQuery: String) -> String {
        let body = """
        try { \
        window.history.pushState(null, "", \(jsString(relativePathAndQuery))); \
        window.dispatchEvent(new PopStateEvent("popstate")); \
        } catch (_) {}
        """
        return guarded(webOrigin: webOrigin, body: body)
    }

    /// Jumps a kept-alive viewer slot to a specific panel (and optional comment) without full reload.
    static func openPanel(
        webOrigin: String,
        panel: ArtifactViewerPanel,
        commentId: String? = nil
    ) -> String {
        let commentClause: String
        if let commentId, !commentId.isEmpty {
            commentClause = "u.searchParams.set(\"comment\", \(jsString(commentId)));"
        } else {
            commentClause = "u.searchParams.delete(\"comment\");"
        }
        let body = """
        try { \
        var u = new URL(window.location.href); \
        var oldURL = u.href; \
        u.searchParams.set("panel", \(jsString(panel.rawValue))); \
        \(commentClause) \
        u.hash = "#panel=" + \(jsString(panel.rawValue)); \
        window.history.replaceState(window.history.state, "", u.pathname + u.search + u.hash); \
        window.dispatchEvent(new PopStateEvent("popstate")); \
        try { window.dispatchEvent(new HashChangeEvent("hashchange", { oldURL: oldURL, newURL: u.href })); } \
        catch (_) { window.dispatchEvent(new Event("hashchange")); } \
        } catch (_) {}
        """
        return guarded(webOrigin: webOrigin, body: body)
    }

    /// Hooks `HTMLAnchorElement.prototype.click` to capture `<a download="filename">` hints into
    /// `window.__raftDownloadNames` for `WKDownload` filename resolution.
    static func downloadNameHook(webOrigin: String) -> String {
        let body = """
        try { \
        if (window.__raftDownloadHookInstalled) return; \
        window.__raftDownloadHookInstalled = true; \
        window.__raftDownloadNames = window.__raftDownloadNames || Object.create(null); \
        var origClick = HTMLAnchorElement.prototype.click; \
        HTMLAnchorElement.prototype.click = function() { \
          try { \
            if (this.hasAttribute("download")) { \
              var dlName = this.getAttribute("download") || this.download || ""; \
              if (dlName) { \
                if (this.href) { window.__raftDownloadNames[this.href] = dlName; } \
                window.__raftLastDownloadName = { name: dlName, at: Date.now() }; \
              } \
            } \
          } catch (_) {} \
          return origClick.apply(this, arguments); \
        }; \
        } catch (_) {}
        """
        return guarded(webOrigin: webOrigin, body: body)
    }

    /// Reads and clears a recorded `<a download>` filename for the given URL if present.
    static func consumeDownloadName(webOrigin: String, urlString: String) -> String {
        let body = """
        try { \
        var map = window.__raftDownloadNames; \
        var key = \(jsString(urlString)); \
        if (map && typeof map[key] === "string" && map[key].length > 0) { \
          var found = map[key]; \
          delete map[key]; \
          return found; \
        } \
        var last = window.__raftLastDownloadName; \
        if (last && typeof last.name === "string" && last.name.length > 0 && (Date.now() - last.at) < 5000) { \
          window.__raftLastDownloadName = null; \
          return last.name; \
        } \
        } catch (_) {} \
        return null;
        """
        return "(function(){ if (window.top !== window || window.location.origin !== \(jsString(webOrigin))) return null; \(body) })();"
    }

    /// Checks that the page is no longer in `loading` state and has non-empty rendered content
    /// (used by the load watchdog to detect blank pages).
    static func contentProbe() -> String {
        """
        (function(){ \
        if (document.readyState === "loading") return false; \
        var body = document.body; \
        if (!body) return false; \
        var text = (body.innerText || body.textContent || "").trim(); \
        if (document.readyState !== "complete") return false; \
        if (document.documentElement.classList.contains("boot-off")) return text.length > 40; \
        return text.length > 0; \
        })();
        """
    }

    /// What the host needs from the page around the handoff (§17.8 b12): whether the web app's
    /// own loading splash ("Starting the page", its pixel icon) is still in the document, where
    /// the body area under the web top bar starts, and the page chrome's colour (the
    /// top bar's computed background (the nearest painted ancestor of its back button), and
    /// the `theme-color` meta). A JSON string.
    static func pageLook() -> String {
        """
        (function(){ \
        var d = document; \
        var px = null; \
        function rgb(c) { \
        if (!c) return null; \
        try { \
        if (!px) { var cv = d.createElement("canvas"); cv.width = 1; cv.height = 1; px = cv.getContext("2d", { willReadFrequently: true }); } \
        px.clearRect(0, 0, 1, 1); px.fillStyle = "rgba(0, 0, 0, 0)"; px.fillStyle = c; px.fillRect(0, 0, 1, 1); \
        var v = px.getImageData(0, 0, 1, 1).data; \
        return "rgba(" + v[0] + ", " + v[1] + ", " + v[2] + ", " + (v[3] / 255) + ")"; \
        } catch (e) { return c; } \
        } \
        var splash = d.querySelector('[data-testid="artifact-loading-splash"],[data-splash-state]'); \
        var head = null; \
        var back = d.querySelector('[data-testid="artifact-page-host-back"],[data-testid="artifact-page-back"]'); \
        for (var n = back; n && n !== d.body; n = n.parentElement) { \
        var c = getComputedStyle(n).backgroundColor; \
        if (c && c !== "transparent" && c !== "rgba(0, 0, 0, 0)") { head = n; break; } \
        } \
        if (!head) { head = d.querySelector('[data-panel-frame-header]'); } \
        var meta = d.querySelector('meta[name="theme-color"]'); \
        var body = d.body; \
        var text = body ? (body.innerText || body.textContent || "").trim().length : 0; \
        var bodyTop = null; \
        if (splash) { bodyTop = splash.getBoundingClientRect().top; } \
        else if (head) { bodyTop = head.getBoundingClientRect().bottom; } \
        var canvas = splash ? getComputedStyle(splash).backgroundColor : (body ? getComputedStyle(body).backgroundColor : null); \
        return JSON.stringify({ \
        splash: !!splash, \
        ready: d.readyState === "complete" && text > 0, \
        bodyTop: bodyTop, \
        width: window.innerWidth || 0, \
        theme: meta ? rgb(meta.content) : null, \
        bar: head ? rgb(getComputedStyle(head).backgroundColor) : null, \
        canvas: rgb(canvas) \
        }); \
        })();
        """
    }

    /// `pageLook()`'s answer.
    struct PageLook: Decodable, Equatable {
        var splash: Bool
        var ready: Bool
        var bodyTop: Double?
        var width: Double
        var theme: String?
        var bar: String?
        var canvas: String?

        static func parse(_ result: Any?) -> PageLook? {
            guard let json = result as? String, let data = json.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(PageLook.self, from: data)
        }

        /// The colour of the page's chrome: the top bar's computed background, else the
        /// theme-color meta. The bar first: Raft's dark theme-color (#0D0D0B) is darker than
        /// its top bar and comment bar (#1B1B19), and the strip must match the bars.
        var chromeColor: UIColor? {
            ArtifactViewerScripts.cssColor(bar) ?? ArtifactViewerScripts.cssColor(theme)
        }
    }

    /// A CSS colour as the page reports it: `#rgb`, `#rrggbb`, `#rrggbbaa`, `rgb(…)` or
    /// `rgba(…)`. Nil for anything else and for fully transparent colours.
    static func cssColor(_ raw: String?) -> UIColor? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else { return nil }
        var r: Double = 0, g: Double = 0, b: Double = 0, a: Double = 1
        if raw.hasPrefix("#") {
            var hex = String(raw.dropFirst())
            if hex.count == 3 || hex.count == 4 { hex = hex.map { "\($0)\($0)" }.joined() }
            guard hex.count == 6 || hex.count == 8, let value = UInt64(hex, radix: 16) else { return nil }
            if hex.count == 8 {
                r = Double((value >> 24) & 0xFF) / 255; g = Double((value >> 16) & 0xFF) / 255
                b = Double((value >> 8) & 0xFF) / 255; a = Double(value & 0xFF) / 255
            } else {
                r = Double((value >> 16) & 0xFF) / 255; g = Double((value >> 8) & 0xFF) / 255
                b = Double(value & 0xFF) / 255
            }
        } else if raw.hasPrefix("rgb"), let open = raw.firstIndex(of: "("), let close = raw.lastIndex(of: ")") {
            let parts = raw[raw.index(after: open)..<close]
                .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" })
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard parts.count >= 3 else { return nil }
            func channel(_ text: String) -> Double? {
                if text.hasSuffix("%") { return Double(text.dropLast()).map { $0 / 100 } }
                return Double(text).map { $0 / 255 }
            }
            guard let red = channel(parts[0]), let green = channel(parts[1]), let blue = channel(parts[2]) else { return nil }
            r = red; g = green; b = blue
            if parts.count >= 4 {
                let alpha = parts[3]
                guard let value = alpha.hasSuffix("%") ? Double(alpha.dropLast()).map({ $0 / 100 }) : Double(alpha) else { return nil }
                a = value
            }
        } else {
            return nil
        }
        guard a > 0.01 else { return nil }
        return UIColor(red: r, green: g, blue: b, alpha: a)
    }

    private static func normalizeHash(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return trimmed.hasPrefix("#") ? trimmed : "#\(trimmed)"
    }
}

// MARK: - Pooled WebView Slot

@MainActor
final class ArtifactPooledWebView {
    let webView: WKWebView
    var slotKey: String
    var canonicalId: String?
    let scope: ArtifactViewerScope
    var lastUsedAt: Date
    var accessTokenHash: Int
    var isWarmSlot: Bool
    var isLoaded: Bool
    var drawsHostBar: Bool
    var currentURL: URL?
    var desktopMode: Bool
    var isHealthy: Bool

    init(
        webView: WKWebView,
        slotKey: String,
        canonicalId: String?,
        scope: ArtifactViewerScope,
        lastUsedAt: Date = Date(),
        accessTokenHash: Int,
        isWarmSlot: Bool = false,
        isLoaded: Bool = false,
        drawsHostBar: Bool = false,
        currentURL: URL? = nil,
        desktopMode: Bool = false
    ) {
        self.webView = webView
        self.slotKey = slotKey
        self.canonicalId = canonicalId
        self.scope = scope
        self.lastUsedAt = lastUsedAt
        self.accessTokenHash = accessTokenHash
        self.isWarmSlot = isWarmSlot
        self.isLoaded = isLoaded
        self.drawsHostBar = drawsHostBar
        self.currentURL = currentURL
        self.desktopMode = desktopMode
        self.isHealthy = true
    }

    static func make(
        slotKey: String,
        canonicalId: String?,
        scope: ArtifactViewerScope,
        url: URL,
        accessToken: String,
        accessTokenHash: Int,
        serverSlug: String?,
        desktopMode: Bool,
        isWarmSlot: Bool,
        now: Date = Date()
    ) -> ArtifactPooledWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: scope.websiteDataStoreIdentifier)
        config.ignoresViewportScaleLimits = true
        config.allowsInlineMediaPlayback = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        let userContentController = WKUserContentController()

        let authScript = WKUserScript(
            source: ArtifactViewerScripts.authBootstrap(
                webOrigin: scope.webOrigin,
                accessToken: accessToken,
                accountId: scope.accountId,
                serverId: scope.serverId,
                serverSlug: serverSlug
            ),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        userContentController.addUserScript(authScript)

        let downloadScript = WKUserScript(
            source: ArtifactViewerScripts.downloadNameHook(webOrigin: scope.webOrigin),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        userContentController.addUserScript(downloadScript)

        if desktopMode {
            let desktopScript = WKUserScript(
                source: ArtifactViewerScripts.desktopViewport(webOrigin: scope.webOrigin, enabled: true),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
            userContentController.addUserScript(desktopScript)
        }

        config.userContentController = userContentController

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.allowsBackForwardNavigationGestures = false

        return ArtifactPooledWebView(
            webView: webView,
            slotKey: slotKey,
            canonicalId: canonicalId,
            scope: scope,
            lastUsedAt: now,
            accessTokenHash: accessTokenHash,
            isWarmSlot: isWarmSlot,
            isLoaded: false,
            drawsHostBar: false,
            currentURL: url,
            desktopMode: desktopMode
        )
    }

    func touch(now: Date = Date()) {
        lastUsedAt = now
    }

    func applyRuntimeToken(_ token: String, tokenHash: Int) {
        accessTokenHash = tokenHash
        guard isHealthy else { return }
        let script = ArtifactViewerScripts.runtimeTokenUpdate(
            webOrigin: scope.webOrigin,
            accessToken: token
        )
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    func tearDown() {
        isHealthy = false
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeAllUserScripts()
        webView.removeFromSuperview()
    }
}

// MARK: - Keep-Alive Pool

@MainActor
final class ArtifactViewerKeepAlivePool {
    static let shared = ArtifactViewerKeepAlivePool()

    /// Removes the persistent `WKWebsiteDataStore` belonging to `accountId` (call on account sign-out
    /// after `clearAll()` has torn down any live `WKWebView`s for that account).
    static func removeWebsiteDataStore(forAccountId accountId: String) async {
        guard !accountId.isEmpty else { return }
        // Touch `.default()` first so WebKit initializes its website data store subsystem; calling
        // `remove(forIdentifier:)` before any `WKWebsiteDataStore` exists in-process crashes WebKit.
        _ = WKWebsiteDataStore.default()
        let identifier = AccountRecord.webDataStoreIdentifier(forAccountId: accountId)
        let existing = await WKWebsiteDataStore.allDataStoreIdentifiers
        guard existing.contains(identifier) else { return }
        try? await WKWebsiteDataStore.remove(forIdentifier: identifier)
    }

    static let maxArtifactSlots = 3
    static let ttl: TimeInterval = 600
    static let maxDownloadBytes: Int64 = 200 * 1024 * 1024
    static let prewarmDelay: TimeInterval = 3.5

    private struct WeakSlotRef {
        weak var slot: ArtifactPooledWebView?
    }

    private struct PrewarmConfig {
        var scope: ArtifactViewerScope
        var webBaseURL: URL
        var lang: String?
        var accessToken: String
        var serverSlug: String?
    }

    private let notificationCenter: NotificationCenter
    private let now: () -> Date

    private(set) var currentScope: ArtifactViewerScope?
    private var parkedSlots: [String: ArtifactPooledWebView] = [:]
    private var activeSlots: [String: WeakSlotRef] = [:]
    private var warmSlot: ArtifactPooledWebView?
    private var warmDelegate: WarmSlotNavigationDelegate?
    private var lastPrewarmConfig: PrewarmConfig?

    nonisolated(unsafe) private var prewarmTask: Task<Void, Never>?
    nonisolated(unsafe) private var memoryWarningObserver: NSObjectProtocol?
    nonisolated(unsafe) private var backgroundObserver: NSObjectProtocol?

    init(
        notificationCenter: NotificationCenter = .default,
        now: @escaping () -> Date = Date.init
    ) {
        self.notificationCenter = notificationCenter
        self.now = now
        self.memoryWarningObserver = notificationCenter.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.clearAll()
            }
        }
        self.backgroundObserver = notificationCenter.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.clearIdleSlots()
            }
        }
    }

    deinit {
        prewarmTask?.cancel()
        if let observer = memoryWarningObserver {
            notificationCenter.removeObserver(observer)
        }
        if let observer = backgroundObserver {
            notificationCenter.removeObserver(observer)
        }
    }

    var parkedCount: Int { parkedSlots.count }
    var hasWarmSlot: Bool { warmSlot != nil }
    var isWarmSlotReady: Bool { warmSlot.map { $0.isHealthy && $0.isLoaded } ?? false }

    /// Deterministic non-cryptographic 64-bit FNV-1a hash of an access token for in-memory
    /// freshness comparison without retaining the raw token string in slots.
    static func tokenHash(_ token: String) -> Int {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in token.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return Int(truncatingIfNeeded: hash)
    }

    /// Adopts `scope`; if the active scope changed (origin, environment, account, server, or theme),
    /// clears all pooled and warm slots.
    func adopt(scope: ArtifactViewerScope) {
        if let existing = currentScope, existing != scope {
            clearAll()
        }
        currentScope = scope
    }

    /// Returns a matching kept-alive slot, promotes the idle warm slot, or creates a fresh WebView.
    func takeOrCreate(
        slotKey: String,
        canonicalId: String,
        scope: ArtifactViewerScope,
        url: URL,
        accessToken: String,
        serverSlug: String?,
        desktopMode: Bool
    ) -> (slot: ArtifactPooledWebView, reused: Bool, promotedFromWarm: Bool) {
        adopt(scope: scope)
        let currentNow = now()
        let expectedTokenHash = Self.tokenHash(accessToken)
        pruneExpired(now: currentNow, expectedScope: scope, expectedTokenHash: expectedTokenHash)

        // 1) Exact parked slot match.
        if let existing = parkedSlots.removeValue(forKey: slotKey) {
            existing.touch(now: currentNow)
            existing.canonicalId = canonicalId
            activeSlots[slotKey] = WeakSlotRef(slot: existing)
            return (existing, reused: true, promotedFromWarm: false)
        }

        // 2) Promote ready idle warm slot.
        if let warm = warmSlot,
           warm.isHealthy,
           warm.isLoaded,
           warm.scope == scope,
           warm.accessTokenHash == expectedTokenHash {
            warmSlot = nil
            warmDelegate = nil
            warm.webView.navigationDelegate = nil
            warm.slotKey = slotKey
            warm.canonicalId = canonicalId
            warm.isWarmSlot = false
            warm.currentURL = url
            warm.touch(now: currentNow)

            if warm.desktopMode != desktopMode {
                warm.desktopMode = desktopMode
                let viewportScript = ArtifactViewerScripts.desktopViewport(
                    webOrigin: scope.webOrigin,
                    enabled: desktopMode
                )
                warm.webView.evaluateJavaScript(viewportScript, completionHandler: nil)
            }

            activeSlots[slotKey] = WeakSlotRef(slot: warm)
            scheduleRewarmAfterPromotion()
            return (warm, reused: false, promotedFromWarm: true)
        }

        // 3) Create a fresh WebView.
        let fresh = ArtifactPooledWebView.make(
            slotKey: slotKey,
            canonicalId: canonicalId,
            scope: scope,
            url: url,
            accessToken: accessToken,
            accessTokenHash: expectedTokenHash,
            serverSlug: serverSlug,
            desktopMode: desktopMode,
            isWarmSlot: false,
            now: currentNow
        )
        fresh.webView.load(URLRequest(url: url))
        activeSlots[slotKey] = WeakSlotRef(slot: fresh)
        return (fresh, reused: false, promotedFromWarm: false)
    }

    /// Parks an active slot back into the LRU keep-alive pool, evicting the least-recently-used
    /// slot if capacity (`maxArtifactSlots`) is exceeded.
    func park(_ slot: ArtifactPooledWebView) {
        activeSlots.removeValue(forKey: slot.slotKey)
        guard slot.isHealthy, slot.scope == currentScope else {
            slot.tearDown()
            return
        }

        slot.touch(now: now())
        slot.webView.navigationDelegate = nil
        slot.webView.uiDelegate = nil
        slot.webView.removeFromSuperview()

        parkedSlots[slot.slotKey] = slot
        evictLRUIfNeeded()
    }

    /// Drops and tears down a specific slot by `slotKey`.
    func drop(slotKey: String) {
        if let parked = parkedSlots.removeValue(forKey: slotKey) {
            parked.tearDown()
        }
        if let active = activeSlots.removeValue(forKey: slotKey)?.slot {
            active.isHealthy = false
        }
        if warmSlot?.slotKey == slotKey {
            tearDownWarmSlot()
        }
    }

    /// Evicts all slots associated with `canonicalId` (e.g., on 403/404, deletion, or crash).
    func evict(canonicalId: String) {
        let matchingKeys = parkedSlots.compactMap { key, slot in
            slot.canonicalId == canonicalId ? key : nil
        }
        for key in matchingKeys {
            parkedSlots.removeValue(forKey: key)?.tearDown()
        }

        var deadActiveKeys: [String] = []
        for (key, ref) in activeSlots {
            guard let slot = ref.slot else {
                deadActiveKeys.append(key)
                continue
            }
            if slot.canonicalId == canonicalId {
                slot.isHealthy = false
                deadActiveKeys.append(key)
            }
        }
        for key in deadActiveKeys {
            activeSlots.removeValue(forKey: key)
        }
    }

    /// Tears down parked and warm WebViews when backgrounded while leaving any visible active slot intact.
    func clearIdleSlots() {
        prewarmTask?.cancel()
        prewarmTask = nil
        for slot in parkedSlots.values {
            slot.tearDown()
        }
        parkedSlots.removeAll()
        tearDownWarmSlot()
    }

    /// Tears down all parked slots, the idle warm slot, and invalidates active slots.
    func clearAll() {
        prewarmTask?.cancel()
        prewarmTask = nil
        lastPrewarmConfig = nil

        for slot in parkedSlots.values {
            slot.tearDown()
        }
        parkedSlots.removeAll()

        tearDownWarmSlot()

        for ref in activeSlots.values {
            ref.slot?.isHealthy = false
        }
        activeSlots.removeAll()
    }

    /// Debounced (3.5s) pre-warming of a single idle `/artifacts/raft-app-warm` slot for `scope`.
    func prewarmIfNeeded(
        scope: ArtifactViewerScope,
        webBaseURL: URL,
        lang: String?,
        accessToken: String,
        serverSlug: String?
    ) {
        adopt(scope: scope)
        lastPrewarmConfig = PrewarmConfig(
            scope: scope,
            webBaseURL: webBaseURL,
            lang: lang,
            accessToken: accessToken,
            serverSlug: serverSlug
        )

        let expectedHash = Self.tokenHash(accessToken)
        if let warm = warmSlot,
           warm.isHealthy,
           warm.scope == scope,
           warm.accessTokenHash == expectedHash,
           now().timeIntervalSince(warm.lastUsedAt) <= Self.ttl {
            return
        }

        prewarmTask?.cancel()
        prewarmTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.prewarmDelay))
            guard !Task.isCancelled, let self else { return }
            self.createWarmSlotNow(
                scope: scope,
                webBaseURL: webBaseURL,
                lang: lang,
                accessToken: accessToken,
                serverSlug: serverSlug
            )
        }
    }

    /// Pushes a refreshed access token to all active, parked, and warm WebViews in the pool.
    func pushRefreshedAccessToken(_ token: String) {
        let newHash = Self.tokenHash(token)
        if var config = lastPrewarmConfig {
            config.accessToken = token
            lastPrewarmConfig = config
        }

        for slot in parkedSlots.values {
            slot.applyRuntimeToken(token, tokenHash: newHash)
        }
        warmSlot?.applyRuntimeToken(token, tokenHash: newHash)

        var deadKeys: [String] = []
        for (key, ref) in activeSlots {
            if let slot = ref.slot {
                slot.applyRuntimeToken(token, tokenHash: newHash)
            } else {
                deadKeys.append(key)
            }
        }
        for key in deadKeys {
            activeSlots.removeValue(forKey: key)
        }
    }

    // MARK: - Internal Helpers

    private func pruneExpired(
        now currentNow: Date,
        expectedScope: ArtifactViewerScope,
        expectedTokenHash: Int
    ) {
        let expiredKeys = parkedSlots.compactMap { key, slot -> String? in
            let isExpired = currentNow.timeIntervalSince(slot.lastUsedAt) > Self.ttl
            let isMismatched = slot.scope != expectedScope || slot.accessTokenHash != expectedTokenHash
            return (!slot.isHealthy || isExpired || isMismatched) ? key : nil
        }
        for key in expiredKeys {
            parkedSlots.removeValue(forKey: key)?.tearDown()
        }

        if let warm = warmSlot {
            let isExpired = currentNow.timeIntervalSince(warm.lastUsedAt) > Self.ttl
            let isMismatched = warm.scope != expectedScope || warm.accessTokenHash != expectedTokenHash
            if !warm.isHealthy || isExpired || isMismatched {
                tearDownWarmSlot()
            }
        }

        activeSlots = activeSlots.filter { $0.value.slot != nil }
    }

    private func evictLRUIfNeeded() {
        while parkedSlots.count > Self.maxArtifactSlots {
            guard let oldest = parkedSlots.min(by: { $0.value.lastUsedAt < $1.value.lastUsedAt }) else {
                break
            }
            parkedSlots.removeValue(forKey: oldest.key)?.tearDown()
        }
    }

    private func scheduleRewarmAfterPromotion() {
        guard let config = lastPrewarmConfig else { return }
        prewarmIfNeeded(
            scope: config.scope,
            webBaseURL: config.webBaseURL,
            lang: config.lang,
            accessToken: config.accessToken,
            serverSlug: config.serverSlug
        )
    }

    private func createWarmSlotNow(
        scope: ArtifactViewerScope,
        webBaseURL: URL,
        lang: String?,
        accessToken: String,
        serverSlug: String?
    ) {
        guard currentScope == scope else { return }
        let expectedHash = Self.tokenHash(accessToken)
        if let existing = warmSlot,
           existing.isHealthy,
           existing.scope == scope,
           existing.accessTokenHash == expectedHash,
           now().timeIntervalSince(existing.lastUsedAt) <= Self.ttl {
            return
        }

        tearDownWarmSlot()

        let warmURL = ArtifactLinks.warmViewerURL(webBaseURL: webBaseURL, lang: lang)
        let slot = ArtifactPooledWebView.make(
            slotKey: scope.warmSlotKey,
            canonicalId: nil,
            scope: scope,
            url: warmURL,
            accessToken: accessToken,
            accessTokenHash: expectedHash,
            serverSlug: serverSlug,
            desktopMode: false,
            isWarmSlot: true,
            now: now()
        )
        let delegate = WarmSlotNavigationDelegate(
            onFinish: { [weak self, weak slot] in
                guard let self, let slot, self.warmSlot === slot else { return }
                slot.isLoaded = true
                slot.touch(now: self.now())
            },
            onFail: { [weak self, weak slot] in
                guard let self, let slot, self.warmSlot === slot else { return }
                self.tearDownWarmSlot()
            }
        )
        slot.webView.navigationDelegate = delegate
        warmDelegate = delegate
        warmSlot = slot
        slot.webView.load(URLRequest(url: warmURL))
    }

    private func tearDownWarmSlot() {
        warmDelegate = nil
        warmSlot?.tearDown()
        warmSlot = nil
    }
}

@MainActor
private final class WarmSlotNavigationDelegate: NSObject, WKNavigationDelegate {
    private let onFinish: @MainActor () -> Void
    private let onFail: @MainActor () -> Void

    init(
        onFinish: @escaping @MainActor () -> Void,
        onFail: @escaping @MainActor () -> Void
    ) {
        self.onFinish = onFinish
        self.onFail = onFail
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onFinish()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        onFail()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        onFail()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onFail()
    }
}

// MARK: - Navigation Guard

enum ArtifactNavigationDecision: Equatable, Sendable {
    case allow
    case cancel
    case hostCommand(ArtifactViewerHostCommand)
    case openExternal(URL)
    case download
    case unavailable(statusCode: Int)
}

enum ArtifactNavigationGuard {
    private static let allowedSubframeSchemes: Set<String> = ["https", "http", "about", "blob", "data"]

    /// Decides how to handle a `WKNavigationAction` while keeping the main frame locked to `webOrigin`
    /// and intercepting `#host=<command>` actions.
    static func decideNavigation(
        url: URL?,
        isMainFrame: Bool,
        navigationType: WKNavigationType,
        webOrigin: String
    ) -> ArtifactNavigationDecision {
        guard let url else { return .cancel }
        let scheme = url.scheme?.lowercased() ?? ""

        if !isMainFrame {
            return allowedSubframeSchemes.contains(scheme) ? .allow : .cancel
        }

        let sameOrigin = ArtifactViewerScope.originString(from: url) == webOrigin
        if sameOrigin {
            if let command = ArtifactLinks.parseHostHash(url.fragment) {
                return .hostCommand(command)
            }
            return .allow
        }

        if (scheme == "https" || scheme == "http"), navigationType == .linkActivated {
            return .openExternal(url)
        }
        return .cancel
    }

    /// Decides how to handle a `WKNavigationResponse` (403/404 unavailable vs download vs render).
    static func decideResponse(
        statusCode: Int?,
        canShowMIMEType: Bool,
        contentDisposition: String?,
        isMainFrame: Bool
    ) -> ArtifactNavigationDecision {
        if isMainFrame, let statusCode, (statusCode == 403 || statusCode == 404) {
            return .unavailable(statusCode: statusCode)
        }
        if let contentDisposition, contentDisposition.lowercased().contains("attachment") {
            return .download
        }
        if !canShowMIMEType {
            return .download
        }
        return .allow
    }
}

// MARK: - Download Handler

@MainActor
final class ArtifactDownloadHandler: NSObject, WKDownloadDelegate {
    enum DownloadResult: Sendable {
        case finished(fileURL: URL, suggestedFilename: String)
        case failed(String)
        case tooLarge(maxBytes: Int64)
    }

    private struct ActiveDownload {
        var destinationURL: URL?
        var suggestedFilename: String
        var exceededLimit: Bool
    }

    private let maxBytes: Int64
    private let onComplete: @MainActor (DownloadResult) -> Void
    private var downloads: [ObjectIdentifier: ActiveDownload] = [:]

    init(
        maxBytes: Int64 = ArtifactViewerKeepAlivePool.maxDownloadBytes,
        onComplete: @escaping @MainActor (DownloadResult) -> Void
    ) {
        self.maxBytes = maxBytes
        self.onComplete = onComplete
    }

    func attach(_ download: WKDownload, suggestedNameOverride: String? = nil) {
        let key = ObjectIdentifier(download)
        downloads[key] = ActiveDownload(
            destinationURL: nil,
            suggestedFilename: Self.sanitizeFilename(suggestedNameOverride ?? ""),
            exceededLimit: false
        )
        download.delegate = self
    }

    static func sanitizeFilename(_ raw: String) -> String {
        let base = (raw as NSString).lastPathComponent
        let cleaned = base
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return "artifact-download"
        }
        return cleaned
    }

    static func tempDownloadsDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("raft-artifact-downloads", isDirectory: true)
    }

    static func cleanupTempDirectory() {
        try? FileManager.default.removeItem(at: tempDownloadsDirectory())
    }

    // MARK: WKDownloadDelegate

    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String
    ) async -> URL? {
        let key = ObjectIdentifier(download)
        let expectedLength = response.expectedContentLength
        if expectedLength > 0, expectedLength > maxBytes {
            downloads[key]?.exceededLimit = true
            _ = await download.cancel()
            downloads.removeValue(forKey: key)
            onComplete(.tooLarge(maxBytes: maxBytes))
            return nil
        }

        let existingOverride = downloads[key]?.suggestedFilename
        let chosenName: String
        if let existingOverride, existingOverride != "artifact-download", !existingOverride.isEmpty {
            chosenName = existingOverride
        } else {
            chosenName = Self.sanitizeFilename(suggestedFilename)
        }

        let dir = Self.tempDownloadsDirectory().appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            downloads.removeValue(forKey: key)
            onComplete(.failed(error.localizedDescription))
            return nil
        }

        let destination = dir.appendingPathComponent(chosenName)
        downloads[key] = ActiveDownload(
            destinationURL: destination,
            suggestedFilename: chosenName,
            exceededLimit: false
        )
        return destination
    }

    func downloadDidFinish(_ download: WKDownload) {
        let key = ObjectIdentifier(download)
        guard let entry = downloads.removeValue(forKey: key),
              let fileURL = entry.destinationURL else {
            onComplete(.failed("Download destination missing."))
            return
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
           let size = attrs[.size] as? NSNumber,
           size.int64Value > maxBytes {
            try? FileManager.default.removeItem(at: fileURL)
            onComplete(.tooLarge(maxBytes: maxBytes))
            return
        }
        onComplete(.finished(fileURL: fileURL, suggestedFilename: entry.suggestedFilename))
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        let key = ObjectIdentifier(download)
        let entry = downloads.removeValue(forKey: key)
        if let url = entry?.destinationURL {
            try? FileManager.default.removeItem(at: url)
        }
        if entry?.exceededLimit == true {
            return
        }
        onComplete(.failed(error.localizedDescription))
    }
}
