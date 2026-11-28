import SwiftUI
import UIKit
import WebKit

// MARK: - Full-screen diagram viewer (§21.9, 21.10)

struct MermaidViewer: View {
    let item: MermaidViewerItem

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsSource: Bool
    @State private var chromeVisible = true
    @State private var vectorReady = false
    @State private var zoomText: String?
    @State private var zoomSerial = 0
    @State private var toast: String?
    @State private var toastSerial = 0
    @State private var showsDeniedAlert = false
    @State private var drag: CGSize = .zero
    @State private var closing = false
    @StateObject private var web = MermaidViewerWeb()

    init(item: MermaidViewerItem) {
        self.item = item
        _showsSource = State(initialValue: item.showsSource)
    }

    /// The top bar's lower edge in screen points (y 62 + 44, §21.9).
    static let barBottom: CGFloat = 62 + 44

    private var subtitle: String? {
        guard let info = item.info else { return nil }
        guard let date = info.date else { return info.author }
        return info.author + " · " + ImageViewerFormat.time(date)
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.raftCanvas
                    .ignoresSafeArea()
                    .opacity(ImageViewerDismiss.fade(dy: drag.height, height: max(proxy.size.height, 1)))
                diagram(proxy)
                    .scaleEffect(ImageViewerDismiss.scale(dy: drag.height, height: proxy.size.height))
                    .offset(drag)
                    .opacity(showsSource ? 0 : 1)
                    .accessibilityHidden(showsSource)
                if showsSource {
                    MermaidSourceView(source: item.source, topInset: Self.barBottom - proxy.safeAreaInsets.top + 16)
                        .transition(.opacity)
                }
                chrome(proxy)
                    .opacity(dragFade(proxy) > 0.8 ? 1 : 0)
                    .animation(.easeOut(duration: 0.15), value: dragFade(proxy) > 0.8)
                zoomCapsule
                toastLayer
            }
        }
        .animation(.easeInOut(duration: 0.2), value: showsSource)
        .statusBarHidden(!chromeVisible)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { dismiss() }
        .alert(L10n.t("ios_photos_denied_title", "Allow Raft to save photos?"), isPresented: $showsDeniedAlert) {
            Button(L10n.t("common_cancel", "Cancel"), role: .cancel) {}
            Button(L10n.t("common_open_settings", "Open Settings")) {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
        } message: {
            Text(L10n.t("thread_image_preview_photos_permission_denied", "Allow Photos access in Settings, then try again."))
        }
        // Clear so the conversation shows through while the viewer is dragged down (canvas above).
        .presentationBackground(.clear)
        .onChange(of: showsSource) { _, on in web.dismissEnabled = !on }
    }

    // MARK: Diagram

    @ViewBuilder private func diagram(_ proxy: GeometryProxy) -> some View {
        let top = Self.barBottom - proxy.safeAreaInsets.top
        ZStack {
            // The card's bitmap first, swapped for the vector once WebKit has drawn it.
            if let placeholder = item.placeholder, !vectorReady, let metrics = item.metrics {
                let fit = initialFit(proxy, metrics: metrics)
                Image(uiImage: placeholder)
                    .resizable()
                    .scaledToFit()
                    .frame(width: metrics.width * fit, height: placeholder.size.height / max(1, placeholder.size.width) * metrics.width * fit)
                    .position(x: proxy.size.width / 2, y: top + availableHeight(proxy) / 2)
            }
            MermaidViewerWebView(web: web)
                .ignoresSafeArea()
                .opacity(vectorReady ? 1 : 0.001)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: item.kind.accessibilityLabel(count: item.metrics?.count, accTitle: item.metrics?.accTitle)))
        .accessibilityHint(Text(L10n.t("ios_mermaid_viewer_hint_a11y", "Turn on View source to read the diagram as text")))
        .accessibilityIdentifier("mermaid-viewer-diagram")
        .task(id: "\(proxy.size.width)x\(proxy.size.height)-\(scheme == .dark)") {
            web.onZoom = { scale in showZoom(scale) }
            web.onDismissDrag = { translation, velocity, ended in dismissDrag(translation, velocity: velocity, ended: ended, height: proxy.size.height) }
            web.onTap = { withAnimation(.easeInOut(duration: 0.2)) { chromeVisible.toggle() } }
            let ok = await web.show(
                source: item.source,
                key: item.key,
                theme: scheme == .dark ? "dark" : "light",
                viewport: CGSize(width: proxy.size.width, height: proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom),
                insets: UIEdgeInsets(top: Self.barBottom, left: 16, bottom: proxy.safeAreaInsets.bottom + 16, right: 16)
            )
            withAnimation(.easeOut(duration: 0.15)) { vectorReady = ok }
        }
    }

    private func dragFade(_ proxy: GeometryProxy) -> CGFloat {
        ImageViewerDismiss.fade(dy: drag.height, height: max(proxy.size.height, 1))
    }

    /// Same rule as the image viewer: follow the finger; past 120 pt or flicked → slide out and fade,
    /// otherwise spring back.
    private func dismissDrag(_ translation: CGSize, velocity: CGPoint, ended: Bool, height: CGFloat) {
        guard !closing, !showsSource else { return }
        if !ended {
            drag = translation
        } else if ImageViewerDismiss.closes(dy: translation.height, velocityY: velocity.y) {
            closing = true
            withAnimation(.easeOut(duration: 0.2)) {
                drag = CGSize(width: translation.width, height: max(translation.height, 0) + height)
            } completion: {
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) { dismiss() }
            }
        } else {
            withAnimation(.spring(duration: 0.3, bounce: 0.15)) { drag = .zero }
        }
    }

    private func availableHeight(_ proxy: GeometryProxy) -> CGFloat {
        proxy.size.height - (Self.barBottom - proxy.safeAreaInsets.top) - 16
    }

    private func initialFit(_ proxy: GeometryProxy, metrics: MermaidMetrics) -> CGFloat {
        min((proxy.size.width - 32) / max(1, metrics.width), availableHeight(proxy) / max(1, metrics.height), 2)
    }

    // MARK: Chrome (§21.9 top bar)

    @ViewBuilder private func chrome(_ proxy: GeometryProxy) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.raftTextPrimary)
                        .frame(width: 44, height: 44)
                        .raftGlass(Circle(), interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(L10n.t("common_close", "Close")))
                .accessibilityIdentifier("mermaid-viewer-close")
                Spacer(minLength: 0)
                VStack(spacing: 1) {
                    Text(verbatim: item.kind.title)
                        .font(.custom(RaftFont.semibold, size: 15, relativeTo: .subheadline))
                        .foregroundStyle(Color.raftTextPrimary)
                    if let subtitle {
                        Text(verbatim: subtitle)
                            .font(.custom(RaftFont.medium, size: 12, relativeTo: .caption))
                            .foregroundStyle(Color.raftTextTertiary)
                    }
                }
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 18)
                .frame(maxWidth: 220, minHeight: 44)
                .raftGlass(Capsule())
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    Button { showsSource.toggle() } label: {
                        Image(systemName: "chevron.left.forwardslash.chevron.right")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(showsSource ? (scheme == .dark ? Color.raftInk : .white) : Color.raftTextPrimary)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(showsSource ? Color(light: .raftInk, dark: Color(hex: 0xE5E5E2)) : .clear))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(showsSource ? L10n.t("ios_mermaid_view_diagram", "View diagram") : L10n.t("ios_mermaid_view_source", "View source")))
                    .accessibilityAddTraits(.isToggle)
                    .accessibilityIdentifier("mermaid-viewer-source-toggle")
                    Button { share() } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(Color.raftTextPrimary)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(L10n.t("ios_mermaid_share", "Share")))
                }
                .padding(.horizontal, 4)
                .raftGlass(Capsule(), interactive: true)
            }
            .padding(.horizontal, 16)
            .padding(.top, max(0, 62 - proxy.safeAreaInsets.top))
            Spacer(minLength: 0)
            if showsSource {
                Button(action: copySource) {
                    HStack(spacing: 8) {
                        Image(systemName: "doc.on.doc").font(.system(size: 17))
                        Text(L10n.t("ios_mermaid_copy_source", "Copy source"))
                            .font(.custom(RaftFont.semibold, size: 15, relativeTo: .subheadline))
                    }
                    .foregroundStyle(Color.raftTextPrimary)
                    .padding(.horizontal, 20)
                    .frame(height: 48)
                    .raftGlass(Capsule(), interactive: true)
                }
                .buttonStyle(.plain)
                .padding(.bottom, 10)
                .transition(.opacity)
                .accessibilityIdentifier("mermaid-viewer-copy-source")
            }
        }
        .opacity(chromeVisible || showsSource ? 1 : 0)
        .allowsHitTesting(chromeVisible || showsSource)
    }

    private var zoomCapsule: some View {
        VStack {
            Spacer()
            if let zoomText, !showsSource {
                Text(verbatim: zoomText)
                    .font(.custom(RaftFont.mono, size: 13))
                    .foregroundStyle(Color.raftTextPrimary)
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    .raftGlass(Capsule())
                    .padding(.bottom, 10)
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func showZoom(_ scale: CGFloat) {
        zoomText = "\(Int((scale * 100).rounded()))%"
        zoomSerial += 1
        let serial = zoomSerial
        Task {
            try? await Task.sleep(for: .seconds(0.8))
            guard serial == zoomSerial else { return }
            #if DEBUG
            if ProcessInfo.processInfo.environment["RAFT_MERMAID_ZOOM"] != nil { return }
            #endif
            withAnimation(.easeOut(duration: 0.2)) { zoomText = nil }
        }
    }

    // MARK: Toast

    private var toastLayer: some View {
        VStack {
            if let toast {
                Text(verbatim: toast)
                    .font(.custom(RaftFont.medium, size: 14, relativeTo: .subheadline))
                    .foregroundStyle(Color.raftTextPrimary)
                    .padding(.horizontal, 16)
                    .frame(height: 40)
                    .raftGlass(Capsule())
                    .padding(.top, 120)
                    .transition(.opacity)
                    .id(toastSerial)
            }
            Spacer()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func post(_ text: String) {
        toastSerial += 1
        let serial = toastSerial
        withAnimation(.easeOut(duration: 0.2)) { toast = text }
        AccessibilityNotification.Announcement(text).post()
        Task {
            try? await Task.sleep(for: .seconds(2))
            guard serial == toastSerial else { return }
            withAnimation(.easeIn(duration: 0.25)) { toast = nil }
        }
    }

    // MARK: Actions

    private func copySource() {
        MermaidActions.copy(item.source)
        post(L10n.t("ios_mermaid_source_copied", "Source copied"))
    }

    private func share() {
        let item = item
        Task { await MermaidActions.share(source: item.source, key: item.key, kind: item.kind, date: item.info?.date) }
    }
}

// MARK: - Source (§21.10)

struct MermaidSourceView: View {
    let source: String
    let topInset: CGFloat

    @AppStorage(MessageTextSize.storageKey) private var level: MessageTextSize = defaultMessageTextSize

    private var size: CGFloat { 13 + (level.bodySize - 15) }

    var body: some View {
        let lines = source.components(separatedBy: "\n")
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(verbatim: "\(index + 1)")
                            .foregroundStyle(Color.raftTextTertiary)
                            .frame(width: 24, alignment: .trailing)
                            .accessibilityHidden(true)
                        Text(verbatim: line.isEmpty ? " " : line)
                            .foregroundStyle(Color.raftTextPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.custom(RaftFont.mono, size: size, relativeTo: .body))
                    .lineSpacing(size * 20 / 13 - size * 1.481 > 0 ? size * 20 / 13 - size * 1.481 : 0)
                }
            }
            .textSelection(.enabled)
            .padding(.horizontal, 16)
            .padding(.top, topInset)
            .padding(.bottom, 90)
        }
        .accessibilityIdentifier("mermaid-viewer-source")
    }
}

// MARK: - The visible WebView (vector, pinch zoom 100–400%)

@MainActor
final class MermaidViewerWeb: NSObject, ObservableObject, UIScrollViewDelegate, WKNavigationDelegate, UIGestureRecognizerDelegate {
    let webView: WKWebView
    var onZoom: ((CGFloat) -> Void)?
    var onTap: (() -> Void)?
    /// Swipe down to close (same rule and feel as the image viewer, `ImageViewerDismiss`).
    var onDismissDrag: ((CGSize, CGPoint, Bool) -> Void)?
    var dismissEnabled = true
    private let dismissPan = UIPanGestureRecognizer()
    private var loaded: CheckedContinuation<Void, Never>?
    private var isLoaded = false
    private var zoomObservation: NSKeyValueObservation?

    override init() {
        webView = MermaidRenderer.makeWebView(viewer: true)
        super.init()
        webView.navigationDelegate = self
        let scroll = webView.scrollView
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 4
        scroll.bouncesZoom = true
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        zoomObservation = scroll.observe(\.zoomScale, options: [.new]) { [weak self] scroll, _ in
            let scale = scroll.zoomScale
            let tracking = scroll.isZooming || scroll.isZoomBouncing
            MainActor.assumeIsolated {
                if tracking { self?.onZoom?(scale) }
            }
        }
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = self
        webView.addGestureRecognizer(doubleTap)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.require(toFail: doubleTap)
        tap.delegate = self
        webView.addGestureRecognizer(tap)
        dismissPan.addTarget(self, action: #selector(panned(_:)))
        dismissPan.delegate = self
        webView.addGestureRecognizer(dismissPan)
        if let url = MermaidRenderer.pageURL {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
    }

    @objc private func tapped() { onTap?() }

    /// Double tap: 100% ↔ 200% around the tap.
    @objc private func doubleTapped(_ recognizer: UITapGestureRecognizer) {
        let scroll = webView.scrollView
        if scroll.zoomScale > 1.01 {
            scroll.setZoomScale(1, animated: true)
        } else {
            let point = recognizer.location(in: scroll.subviews.first ?? scroll)
            let size = CGSize(width: scroll.bounds.width / 2, height: scroll.bounds.height / 2)
            scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }
        onZoom?(scroll.zoomScale > 1.01 ? 1 : 2)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    /// The swipe-down starts only at 1×, going down and at most 0.7× as far sideways.
    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === dismissPan else { return true }
        guard dismissEnabled, webView.scrollView.zoomScale <= 1.01 else { return false }
        let velocity = dismissPan.velocity(in: webView)
        return ImageViewerDismiss.claims(dx: velocity.x, dy: velocity.y)
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: webView.window)
        let velocity = gesture.velocity(in: webView.window)
        switch gesture.state {
        case .changed:
            onDismissDrag?(CGSize(width: translation.x, height: translation.y), velocity, false)
        case .ended, .cancelled, .failed:
            onDismissDrag?(CGSize(width: translation.x, height: translation.y), gesture.state == .ended ? velocity : .zero, true)
        default:
            break
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoaded = true
        loaded?.resume()
        loaded = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        navigationAction.request.url?.isFileURL == true ? .allow : .cancel
    }

    /// Lays the diagram out exactly as in the card (same key), drawn at the fit scale and centred
    /// in the free area; the WebView's own zoom then goes 1–4×.
    func show(source: String, key: MermaidKey, theme: String, viewport: CGSize, insets: UIEdgeInsets) async -> Bool {
        if !isLoaded { await withCheckedContinuation { loaded = $0 } }
        webView.scrollView.setZoomScale(1, animated: false)
        do {
            let raw = try await webView.callAsyncJavaScript(
                """
                const m = window.raftRender(source, opts, theme + ' viewer', 1);
                if (m.error) return m;
                const availW = vw - insets[1] - insets[3];
                const availH = vh - insets[0] - insets[2];
                const s = Math.min(availW / m.width, availH / m.height, 2);
                window.raftRender(source, opts, theme + ' viewer', s);
                const w = m.width * s, h = m.height * s;
                const stage = document.getElementById('stage');
                stage.style.left = Math.max(insets[1], (vw - w) / 2) + 'px';
                stage.style.top = (insets[0] + Math.max(0, (availH - h) / 2)) + 'px';
                document.body.style.width = vw + 'px';
                document.body.style.height = vh + 'px';
                const vp = document.getElementById('vp');
                vp.setAttribute('content', 'width=' + vw + ', initial-scale=1, minimum-scale=1, maximum-scale=4, user-scalable=yes');
                return m;
                """,
                arguments: [
                    "source": source, "opts": MermaidRenderer.options(key: key), "theme": theme,
                    "vw": Double(viewport.width), "vh": Double(viewport.height),
                    "insets": [Double(insets.top), Double(insets.left), Double(insets.bottom), Double(insets.right)],
                ],
                contentWorld: .page
            )
            if let dict = raw as? [String: Any], dict["error"] == nil {
                #if DEBUG
                // Screenshot evidence only: the Simulator cannot pinch (RAFT_MERMAID_ZOOM=2).
                if let zoom = ProcessInfo.processInfo.environment["RAFT_MERMAID_ZOOM"].flatMap(Double.init) {
                    try? await Task.sleep(for: .milliseconds(300))
                    let scroll = webView.scrollView
                    let center = CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY)
                    let size = CGSize(width: scroll.bounds.width / zoom, height: scroll.bounds.height / zoom)
                    scroll.zoom(to: CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height), animated: false)
                    onZoom?(CGFloat(zoom))
                }
                #endif
                return true
            }
            return false
        } catch {
            return false
        }
    }
}

struct MermaidViewerWebView: UIViewRepresentable {
    @ObservedObject var web: MermaidViewerWeb

    func makeUIView(context: Context) -> WKWebView { web.webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
