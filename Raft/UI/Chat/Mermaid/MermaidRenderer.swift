import Foundation
import os
import UIKit
import WebKit

/// Thread-safe memory and disk cache of measured diagram sizes (`MermaidMetrics`), shared by
/// `MermaidRenderer` and `MermaidCardHeightLayout`. Kept separate from `@MainActor MermaidRenderer`
/// so SwiftUI's async rendering thread (iOS 27+) can query cached diagram dimensions without ever
/// touching `@MainActor` isolation or initialising the renderer off the main thread.
final class MermaidMetricsCache: Sendable {
    static let shared = MermaidMetricsCache()

    private struct State: Sendable {
        var hits: [String: MermaidMetrics] = [:]
        var misses: Set<String> = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    let directory: URL

    init(directory: URL = MermaidMetricsCache.defaultDirectory()) {
        self.directory = directory
    }

    static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Mermaid-v4", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func metrics(for key: MermaidKey) -> MermaidMetrics? {
        let sizeKey = key.sizeKey
        let cached: (hit: MermaidMetrics?, missed: Bool) = lock.withLock {
            ($0.hits[sizeKey], $0.misses.contains(sizeKey))
        }
        if let hit = cached.hit { return hit }
        if cached.missed { return nil }
        let file = directory.appendingPathComponent(sizeKey + ".json")
        guard let data = try? Data(contentsOf: file),
              let value = try? JSONDecoder().decode(MermaidMetrics.self, from: data)
        else {
            lock.withLock { $0.misses.insert(sizeKey) }
            return nil
        }
        lock.withLock { $0.hits[sizeKey] = value }
        return value
    }

    func store(_ value: MermaidMetrics, for key: MermaidKey, persist: Bool = true) {
        let sizeKey = key.sizeKey
        lock.withLock {
            $0.hits[sizeKey] = value
            $0.misses.remove(sizeKey)
        }
        guard persist else { return }
        if let data = try? JSONEncoder().encode(value) {
            try? data.write(to: directory.appendingPathComponent(sizeKey + ".json"))
        }
    }

    func clear(removeDiskFiles: Bool = true) {
        lock.withLock {
            $0.hits.removeAll()
            $0.misses.removeAll()
        }
        guard removeDiskFiles else { return }
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
}

/// One shared, hidden `WKWebView` that lays out and draws every Mermaid diagram (§21.2).
///
/// Pele measures text with canvas, so layout must happen in WebKit (§21.19), not in
/// JavaScriptCore. Created on first use, kept while the app is in front, dropped on background and
/// memory warnings (the next diagram builds it again). Jobs run one at a time; a caller whose
/// task is cancelled before its turn (the row scrolled away) is skipped.
@MainActor
final class MermaidRenderer: NSObject {
    static let shared = MermaidRenderer()

    enum Outcome: Sendable {
        case drawn(MermaidMetrics, UIImage)
        case failed(MermaidFailure)
    }

    /// A job's request: one key at one theme, clipped to the card (§21.6 cap, §21.5 scale).
    struct Request {
        var source: String
        var key: MermaidKey
        var appearance: MermaidAppearance
        var maxHeight: CGFloat
    }

    // MARK: Caches

    /// Bitmaps by image key, 64 MB (cost = bytes).
    private let images: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
    private var failures: [String: MermaidFailure] = [:]
    private var directory: URL { MermaidMetricsCache.shared.directory }

    /// The layout for `key`, from memory or disk; nil before the first render.
    nonisolated func cachedMetrics(_ key: MermaidKey) -> MermaidMetrics? {
        MermaidMetricsCache.shared.metrics(for: key)
    }

    func cachedFailure(_ key: MermaidKey) -> MermaidFailure? { failures[key.sizeKey] }

    /// The bitmap from memory only (safe in a view's body).
    func cachedImage(_ key: MermaidKey, _ appearance: MermaidAppearance, clipHeight: CGFloat) -> UIImage? {
        images.object(forKey: key.imageKey(appearance, clipHeight: clipHeight) as NSString)
    }

    private func store(_ image: UIImage, key: String) {
        let cost = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
        images.setObject(image, forKey: key as NSString, cost: cost)
    }

    // MARK: Rendering

    func render(_ request: Request) async -> Outcome {
        let sizeKey = request.key.sizeKey
        if request.source.count > mermaidSourceLimit { return .failed(.tooLarge) }
        if let failure = failures[sizeKey] { return .failed(failure) }

        // Disk hit: no WebView at all (read & decode off main thread).
        if let known = cachedMetrics(request.key) {
            let fit = fit(known, request)
            let imageKey = request.key.imageKey(request.appearance, clipHeight: fit.displaySize.height)
            if let hit = images.object(forKey: imageKey as NSString) { return .drawn(known, hit) }
            let file = directory.appendingPathComponent(imageKey + ".png")
            let scale = displayScale
            let diskImage = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let data = try? Data(contentsOf: file), let image = UIImage(data: data, scale: scale) else { return nil }
                return await image.byPreparingForDisplay() ?? image
            }.value
            if let image = diskImage {
                store(image, key: imageKey)
                return .drawn(known, image)
            }
        }

        await acquire()
        defer { release() }
        if Task.isCancelled { return .failed(.syntax(line: nil)) }

        do {
            let result = try await withTimeout(seconds: 3) { [self] in
                try await draw(request)
            }
            return result
        } catch is CancellationError {
            return .failed(.syntax(line: nil))
        } catch {
            // Stuck or crashed WebContent: start over with a new WebView (§21.8).
            tearDown()
            return .failed(.syntax(line: nil))
        }
    }

    private func fit(_ known: MermaidMetrics, _ request: Request) -> MermaidFit {
        MermaidFit.fit(size: CGSize(width: known.width, height: known.height), innerWidth: request.key.maxWidth, maxHeight: request.maxHeight)
    }

    private func draw(_ request: Request) async throws -> Outcome {
        let webView = try await prepareWebView()
        let answer = try await layout(request.source, key: request.key, theme: request.appearance.rawValue, in: webView)
        let known: MermaidMetrics
        switch answer {
        case .failure(let failure):
            failures[request.key.sizeKey] = failure
            return .failed(failure)
        case .success(let value):
            known = value
        }
        MermaidMetricsCache.shared.store(known, for: request.key, persist: false)
        let fit = fit(known, request)
        // Only what the card shows (§21.2): the capped part, at the card's scale.
        let rect = CGRect(x: 0, y: 0, width: fit.displaySize.width / fit.scale, height: fit.displaySize.height / fit.scale)
        let image = try await snapshot(webView, natural: CGSize(width: known.width, height: known.height), rect: rect, outputWidth: fit.displaySize.width)
        let imageKey = request.key.imageKey(request.appearance, clipHeight: fit.displaySize.height)
        store(image, key: imageKey)
        let metricsKey = request.key
        let pngFile = directory.appendingPathComponent(imageKey + ".png")
        Task.detached(priority: .utility) {
            MermaidMetricsCache.shared.store(known, for: metricsKey, persist: true)
            if let png = image.pngData() {
                try? png.write(to: pngFile)
            }
        }
        return .drawn(known, image)
    }

    /// The whole diagram on white, 24pt margin, 3× (less when the long side passes 4096px, §21.12).
    func exportPNG(source: String, key: MermaidKey) async -> Data? {
        if source.count > mermaidSourceLimit { return nil }
        await acquire()
        defer { release() }
        do {
            return try await withTimeout(seconds: 5) { [self] in
                let webView = try await prepareWebView()
                guard case .success(let known) = try await layout(source, key: key, theme: "light", in: webView) else { return nil }
                let size = CGSize(width: known.width, height: known.height)
                let scale = MermaidFit.exportScale(size: size)
                let raw = try await snapshot(webView, natural: size, rect: CGRect(origin: .zero, size: size), outputWidth: size.width * scale / displayScale)
                let margin: CGFloat = 24
                let format = UIGraphicsImageRendererFormat()
                format.scale = scale
                format.opaque = true
                let canvas = CGSize(width: size.width + 2 * margin, height: size.height + 2 * margin)
                let image = UIGraphicsImageRenderer(size: canvas, format: format).image { context in
                    UIColor.white.setFill()
                    context.fill(CGRect(origin: .zero, size: canvas))
                    raw.draw(in: CGRect(x: margin, y: margin, width: size.width, height: size.height))
                }
                return image.pngData()
            }
        } catch {
            tearDown()
            return nil
        }
    }

    private enum LayoutAnswer {
        case success(MermaidMetrics)
        case failure(MermaidFailure)
    }

    /// Pele options (§21.2): the card's width, the label size, the system face, Rafto's limits,
    /// no links or images.
    static func options(key: MermaidKey) -> [String: Any] {
        [
            "maxWidth": Double(key.maxWidth),
            "fontSize": Double(key.fontSize),
            "fontFamily": "-apple-system",
            "idPrefix": "m" + key.sourceHash.prefix(10) + "-",
            "limit": mermaidSourceLimit,
            "maxEdges": 500,
            "outputLimit": 2_000_000,
            "links": false,
            "images": false,
        ]
    }

    private func layout(_ source: String, key: MermaidKey, theme: String, in webView: WKWebView) async throws -> LayoutAnswer {
        let raw = try await webView.callAsyncJavaScript(
            "return window.raftRender(source, opts, theme, 1);",
            arguments: ["source": source, "opts": Self.options(key: key), "theme": theme],
            contentWorld: .page
        )
        guard let dict = raw as? [String: Any] else { throw MermaidRenderError.badAnswer }
        if let error = dict["error"] as? [String: Any] {
            let code = error["code"] as? String ?? "syntax"
            let line = (error["line"] as? NSNumber)?.intValue ?? 0
            return .failure(MermaidFailure(code: code, line: line))
        }
        let width = (dict["width"] as? NSNumber)?.doubleValue ?? 0
        let height = (dict["height"] as? NSNumber)?.doubleValue ?? 0
        guard width > 0, height > 0 else { return .failure(.syntax(line: nil)) }
        return .success(MermaidMetrics(
            width: CGFloat(width),
            height: CGFloat(height),
            type: dict["type"] as? String ?? "",
            count: (dict["count"] as? NSNumber)?.intValue ?? 0,
            accTitle: dict["accTitle"] as? String,
            accDescr: dict["accDescr"] as? String
        ))
    }

    private func snapshot(_ webView: WKWebView, natural: CGSize, rect: CGRect, outputWidth: CGFloat) async throws -> UIImage {
        webView.frame = CGRect(x: 0, y: 0, width: max(1, ceil(natural.width)), height: max(1, ceil(rect.height)))
        webView.layoutIfNeeded()
        _ = try await webView.callAsyncJavaScript("return await window.raftFrame();", arguments: [:], contentWorld: .page)
        let config = WKSnapshotConfiguration()
        config.rect = rect
        config.snapshotWidth = NSNumber(value: Double(max(1, outputWidth)))
        config.afterScreenUpdates = true
        return try await webView.takeSnapshot(configuration: config)
    }

    // MARK: The WebView

    private var webView: WKWebView?
    private var loading: CheckedContinuation<Void, Error>?
    private var observers: [NSObjectProtocol] = []

    private var displayScale: CGFloat {
        (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.scale ?? 3
    }

    private override init() {
        super.init()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MermaidRenderer.shared.tearDown() }
        })
        observers.append(center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                MermaidRenderer.shared.tearDown()
                MermaidRenderer.shared.images.removeAllObjects()
            }
        })
    }

    /// The local render page (Pele + sticker CSS), read-only access to the bundle, no network.
    static func makeWebView(viewer: Bool = false) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.suppressesIncrementalRendering = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        if let rules = MermaidRenderer.blockRules { config.userContentController.add(rules) }
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 320), configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        // Build 14 (b13 review, iOS 27.2): the web view's own scroll edge effects blurred the
        // diagram's top band — baked into the card's snapshot (the first node blurred in every
        // card) and drawn live in the viewer. A diagram has no bar over it: none at any edge.
        for edge in [webView.scrollView.topEdgeEffect, webView.scrollView.bottomEdgeEffect,
                     webView.scrollView.leftEdgeEffect, webView.scrollView.rightEdgeEffect] {
            edge.isHidden = true
        }
        webView.allowsLinkPreview = false
        if !viewer {
            webView.isOpaque = true
            webView.isUserInteractionEnabled = false
            webView.accessibilityElementsHidden = true
        }
        return webView
    }

    static var pageURL: URL? { Bundle.main.url(forResource: "mermaid", withExtension: "html") }

    /// Blocks every non-file load (`WKContentRuleList`), compiled once at first use.
    static var blockRules: WKContentRuleList?
    private static var compiling = false

    static func compileRules() async {
        guard blockRules == nil, !compiling else { return }
        compiling = true
        let json = #"[{"trigger":{"url-filter":"^(https?|wss?|ftp):"},"action":{"type":"block"}}]"#
        blockRules = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "raft-mermaid-offline", encodedContentRuleList: json)
        compiling = false
    }

    private func prepareWebView() async throws -> WKWebView {
        if let webView, loading == nil { return webView }
        await Self.compileRules()
        guard let url = Self.pageURL else { throw MermaidRenderError.missingPage }
        let webView = Self.makeWebView()
        webView.navigationDelegate = self
        // Kept in the key window, behind the app's root view (WebKit draws snapshots only for a
        // WebView in a window); never visible, never hit.
        if let window = Self.keyWindow {
            window.insertSubview(webView, at: 0)
        }
        self.webView = webView
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            loading = continuation
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        return webView
    }

    static var keyWindow: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first
    }

    /// Drops the WebView (background, memory warning, timeout, crash); the next job rebuilds it.
    func tearDown() {
        loading?.resume(throwing: MermaidRenderError.torn)
        loading = nil
        webView?.navigationDelegate = nil
        webView?.stopLoading()
        webView?.removeFromSuperview()
        webView = nil
    }

    /// Drops cached rendered diagrams (memory + disk) and tears down the hidden WebView.
    func clear() {
        images.removeAllObjects()
        failures.removeAll()
        tearDown()
        MermaidMetricsCache.shared.clear()
    }

    // MARK: One at a time

    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    /// `body`, or `MermaidRenderError.timeout` after `seconds` (the work is cancelled and left
    /// to finish on its own: a hung WebView is torn down by the caller, which ends it).
    private func withTimeout<T: Sendable>(seconds: Double, _ body: @escaping @MainActor () async throws -> T) async throws -> T {
        let gate = OnceGate()
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            let work = Task { @MainActor in
                do {
                    let value = try await body()
                    if gate.open() { continuation.resume(returning: value) }
                } catch {
                    if gate.open() { continuation.resume(throwing: error) }
                }
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(seconds))
                if gate.open() {
                    work.cancel()
                    continuation.resume(throwing: MermaidRenderError.timeout)
                }
            }
        }
    }
}

@MainActor
private final class OnceGate {
    private var used = false
    /// True the first time only.
    func open() -> Bool {
        if used { return false }
        used = true
        return true
    }
}

enum MermaidRenderError: Error {
    case missingPage, badAnswer, timeout, torn, loadFailed
}

extension MermaidRenderer: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading?.resume()
        loading = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loading?.resume(throwing: error)
        loading = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loading?.resume(throwing: error)
        loading = nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        tearDown()
    }

    /// Only the local page loads; anything else (a link in the SVG) is refused.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        navigationAction.request.url?.isFileURL == true ? .allow : .cancel
    }
}
