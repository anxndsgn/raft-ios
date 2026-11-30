import SwiftUI
import UIKit

// MARK: 31 Image viewer

/// The viewer layer at the root (above the tabs, the navigation bars and the composer).
/// Keeps lightweight root geometry / safe-area / vertical-bar measurements, the hero flight
/// nodes, and (once lazily warmed after launch) the dormant `NavigationStack` shell ready so
/// tapping any thumbnail — even the very first cold open — starts the hero spring on Frame 1
/// with zero `NavigationStack` cold-mount stall or provisional layout pass.
struct ImageViewerOverlay: View {
    @Environment(ImageViewerModel.self) private var viewer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var stageWarmed = false

    var body: some View {
        ZStack {
            hostMeasurements
            ImageViewerBackdrop()
            ImageViewerHeroLayer()
            if stageWarmed || viewer.session != nil {
                ImageViewerView()
            }
        }
        .task {
            guard !stageWarmed else { return }
            try? await Task.sleep(for: .milliseconds(350))
            stageWarmed = true
        }
    }

    private var hostMeasurements: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                viewer.updateHostScreen(frame)
            }
            .ignoresSafeArea()
            .background {
                WindowSafeAreaReader { metrics in
                    viewer.updateHostWindow(metrics)
                }
                .allowsHitTesting(false)
            }
            .overlay {
                VerticalBarReader { vertical in
                    Color.clear.onChange(of: vertical, initial: true) { _, value in
                        viewer.updateHostVerticalBar(value)
                    }
                }
            }
            .onChange(of: reduceMotion, initial: true) { _, value in
                viewer.reduceMotionOverride = value
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Persistent full-screen backdrop layer driven directly by `ImageViewerModel` on Frame 1.
/// Splits `viewer.backdrop` (animated by `openSpring` / `closeSpring` / `fadeAnimation`) from
/// `viewer.drag` (live 1:1 swipe-down dimming) into separate observation scopes so a non-animated
/// gesture update on release never suppresses the close spring fade.
private struct ImageViewerBackdrop: View {
    @Environment(ImageViewerModel.self) private var viewer

    var body: some View {
        let height = max(viewer.hostMetrics.size.height, 1)
        let dragFade = ImageViewerDismiss.fade(dy: viewer.drag.height, height: height)

        ImageViewerBackdropFill()
            .opacity(max(min(dragFade, 1), 0))
            .allowsHitTesting(viewer.session != nil)
            .accessibilityHidden(true)
    }
}

private struct ImageViewerBackdropFill: View {
    @Environment(ImageViewerModel.self) private var viewer

    var body: some View {
        Color.black
            .ignoresSafeArea()
            .opacity(max(min(viewer.backdrop, 1), 0))
    }
}

/// Persistent open & close hero flight layers (separate `Animatable` nodes so open starts at
/// `openProgress = 0 → 1` and close starts at `closeProgress = 0 → 1` on their very first frame).
private struct ImageViewerHeroLayer: View {
    @Environment(ImageViewerModel.self) private var viewer

    var body: some View {
        let showOpen = viewer.session != nil
            && viewer.begun
            && (viewer.stage == .opening || (viewer.stage == .closing && viewer.closeFrom == nil))
        let showClose = viewer.session != nil && viewer.stage == .closing && viewer.closeFrom != nil
        let currentImage = viewer.currentDisplayImage
        let closeFrom = viewer.closeFrom ?? .zero
        let closeTo = viewer.currentSourceFrame ?? closeFrom

        ZStack {
            heroImage(showOpen ? currentImage : nil)
                .modifier(HeroFlight(
                    from: viewer.openFrom,
                    to: viewer.openTo,
                    fromRadius: 10,
                    toRadius: 0,
                    isVisible: showOpen,
                    progress: viewer.openProgress
                ))
                .opacity(viewer.fade)

            heroImage(showClose ? currentImage : nil)
                .modifier(HeroFlight(
                    from: closeFrom,
                    to: closeTo,
                    fromRadius: 0,
                    toRadius: 10,
                    isVisible: showClose,
                    progress: viewer.closeProgress
                ))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func heroImage(_ image: UIImage?) -> some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            Color.clear
        }
    }
}

/// One message's images, full screen on black: zoom, page, swipe down to close, Share and Save to
/// Photos. Kept warm as a dormant, transparent, hit-test-disabled `NavigationStack` shell once
/// launched so cold and warm taps both open with native toolbar placement (top bar on iPhone,
/// right-edge vertical bar on iPhone Duo) and exact `chromeIn` fade timing without stalling Frame 1.
struct ImageViewerView: View {
    @Environment(ImageViewerModel.self) private var viewer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    /// The app's own appearance (the viewer itself is dark when active).
    @Environment(\.colorScheme) private var appScheme

    private struct ViewerToast: Equatable {
        enum Kind { case saved, failed, restricted }
        let serial: Int
        let kind: Kind
    }

    @State private var chromeHidden = false
    @State private var page: Int?
    @State private var zoomed = false
    @State private var saving = false
    @State private var toast: ViewerToast?
    @State private var toastSerial = 0
    @State private var showsDeniedAlert = false
    @State private var successTick = 0
    @State private var errorTick = 0
    /// The status bar's (light-on-dark) style; it goes back to the app's as the close begins.
    @State private var darkStatusBar = true
    /// Live measurements from inside the `NavigationStack` (validated before updating `restInsets`).
    @State private var safeFrame: CGRect = .zero
    @State private var capsuleFrame: CGRect?
    @State private var counterFrame: CGRect?

    private var isActive: Bool { viewer.session != nil }

    private func activeIndex(in session: ImageViewerModel.Session) -> Int {
        min(max(viewer.current, 0), session.images.count - 1)
    }

    private var dragFade: Double {
        ImageViewerDismiss.fade(dy: viewer.drag.height, height: max(viewer.hostMetrics.size.height, 1))
    }

    private var chromeVisible: Bool { isActive && viewer.chromeIn && (!chromeHidden || voiceOver) }

    /// The system bar (Close, Share) shows with the chrome and goes once a swipe-down is under way.
    private var barsVisible: Bool { chromeVisible && dragFade > 0.8 }

    /// The status bar goes only while a tap has hidden the controls on the open viewer, and never
    /// where the bars are vertical (iPhone Duo). It stays through the open and the close (and
    /// comes back as a close begins). On the Duo it is part of the system column the conversation
    /// under the viewer shares: hiding it reflows that column, which showed as the time and Wi-Fi
    /// dropping out and the conversation's back button jumping while the viewer faded away.
    private var statusBarHidden: Bool {
        isActive && !viewer.hostMetrics.verticalBar && viewer.stage == .shown && viewer.chromeIn && chromeHidden && !voiceOver
    }

    var body: some View {
        // Close and Share are system toolbar items, so the system places them: across the top on
        // iPhone, in the vertical bar (with the status bar) on iPhone Duo.
        NavigationStack {
            ZStack {
                measurements
                GeometryReader { proxy in
                    if let session = viewer.session,
                       viewer.stage == .shown || viewer.stage == .fadingOut || (viewer.stage == .closing && viewer.closeFrom != nil) {
                        pager(session: session, size: proxy.size)
                            .id(session.id)
                            .scaleEffect(ImageViewerDismiss.scale(dy: viewer.drag.height, height: proxy.size.height))
                            .offset(viewer.drag)
                            .opacity(viewer.stage == .shown || viewer.stage == .fadingOut ? 1 : 0)
                            .transaction(value: viewer.stage) { $0.animation = nil }
                            .opacity(viewer.fade)
                    }
                }
                .ignoresSafeArea()
                chrome
                    .opacity(chromeVisible ? dragFade : 0)
                    .allowsHitTesting(chromeVisible && viewer.canClose)
                toastLayer
            }
            .toolbar { toolbarItems }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbarColorScheme(isActive && darkStatusBar ? .dark : appScheme, for: .navigationBar)
            .toolbarVisibility(barsVisible ? .visible : .hidden, for: .navigationBar)
            .containerBackground(.clear, for: .navigation)
        }
        .environment(\.colorScheme, isActive ? .dark : appScheme)
        .statusBarHidden(statusBarHidden)
        .allowsHitTesting(isActive)
        .accessibilityHidden(!isActive)
        .accessibilityAddTraits(isActive ? .isModal : [])
        .accessibilityAction(.escape) { if isActive { close() } }
        .sensoryFeedback(.success, trigger: successTick)
        .sensoryFeedback(.error, trigger: errorTick)
        // 31d: the system alert, dark like the viewer under it. A SwiftUI `.alert` here takes the
        // window's (light) style, since the viewer is a layer of the root view, not its own
        // presentation; this one is presented with a dark style of its own.
        .background {
            if showsDeniedAlert {
                DarkAlertPresenter(
                    isPresented: $showsDeniedAlert,
                    title: L10n.t("ios_photos_denied_title", "Allow Raft to save photos?"),
                    message: L10n.t("thread_image_preview_photos_permission_denied", "Allow Photos access in Settings, then try again."),
                    cancel: L10n.t("common_cancel", "Cancel"),
                    action: L10n.t("common_open_settings", "Open Settings")
                ) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            }
        }
        .onChange(of: viewer.session?.id, initial: true) { _, _ in onSessionChange() }
        .onChange(of: safeFrame) { syncMeasurements() }
        .onChange(of: capsuleFrame) { syncMeasurements() }
        .onChange(of: counterFrame) { syncMeasurements() }
        .onChange(of: chromeVisible) { syncMeasurements() }
        .onChange(of: barsVisible) { syncMeasurements() }
        .onChange(of: viewer.stage) { syncMeasurements() }
        .onChange(of: page) { _, value in
            if let value, viewer.session != nil { viewer.current = value }
        }
    }

    // MARK: Measurements

    private var measurements: some View {
        Color.clear
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { safeFrame = $0 }
            .overlay {
                VerticalBarReader { vertical in
                    Color.clear.onChange(of: vertical, initial: true) { _, value in
                        viewer.updateHostVerticalBar(value)
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func onSessionChange() {
        chromeHidden = false
        zoomed = false
        saving = false
        toast = nil
        showsDeniedAlert = false
        darkStatusBar = true
        capsuleFrame = nil
        counterFrame = nil
        if let session = viewer.session {
            page = session.start
            #if DEBUG
            if PreviewGallery.screen == "31c" { postToast(.saved) }
            if PreviewGallery.screen == "31d" { showsDeniedAlert = true }
            #endif
            syncMeasurements()
        } else {
            page = nil
        }
    }

    private func syncMeasurements() {
        guard isActive else { return }
        viewer.updateStageMeasurements(
            safeFrame: safeFrame,
            capsuleFrame: capsuleFrame,
            counterFrame: counterFrame,
            chromeVisible: chromeVisible,
            barsVisible: barsVisible
        )
    }

    // MARK: Pager

    private func pager(session: ImageViewerModel.Session, size: CGSize) -> some View {
        let count = session.images.count
        return ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(Array(session.images.enumerated()), id: \.element.id) { offset, attachment in
                    pageView(attachment, offset: offset, in: session)
                        .frame(height: size.height)
                        .containerRelativeFrame(.horizontal)
                        .id(offset)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $page)
        .scrollIndicators(.hidden)
        .scrollDisabled(zoomed || count < 2)
    }

    private func pageView(_ attachment: MessageAttachment, offset: Int, in session: ImageViewerModel.Session) -> some View {
        let index = activeIndex(in: session)
        let count = session.images.count
        return ZoomableImageView(
            image: viewer.displayImage(for: attachment),
            isCurrent: offset == index,
            fitInsets: viewer.restInsets,
            reduceMotion: reduceMotion,
            onZoomChange: { zoomed = $0 },
            onSingleTap: toggleChrome,
            onDismissDrag: dismissDrag
        )
        .overlay {
            if viewer.unavailable.contains(attachment.id) {
                Button {
                    viewer.retryOriginal(attachment)
                } label: {
                    Text(L10n.t("thread_image_preview_unavailable", "Image unavailable"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .frame(height: 40)
                        .raftGlass(Capsule(), interactive: true)
                }
                .buttonStyle(.plain)
                .offset(y: 120)
                .accessibilityHint(Text(L10n.t("common_retry", "Retry")))
            }
        }
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: attachment.filename.isEmpty ? L10n.t("ios_image", "Image") : attachment.filename))
        .accessibilityValue(Text(verbatim: L10n.f("image_lightbox_counter", "%1$d of %2$d", offset + 1, count)))
        .accessibilityAddTraits(.isImage)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: go(by: 1)
            case .decrement: go(by: -1)
            @unknown default: break
            }
        }
        .accessibilityAction(named: Text(L10n.t("image_lightbox_next", "Next image"))) { go(by: 1) }
        .accessibilityAction(named: Text(L10n.t("image_lightbox_previous", "Previous image"))) { go(by: -1) }
    }

    // MARK: Actions

    private func close() {
        guard viewer.canClose else { return }
        restoreStatusBarStyle()
        viewer.close(zoomed: zoomed)
    }

    /// The status bar's style goes back to the app's as the close begins: the system takes a few
    /// frames to apply it and then cross-fades the time and Wi-Fi (dimming them as it goes), which
    /// so runs while the backdrop is still fading. Left until the viewer had gone, the light text
    /// faded out over the light conversation and dropped out for a frame or two.
    private func restoreStatusBarStyle() {
        guard appScheme != .dark else { return }
        darkStatusBar = false
    }

    private func dismissDrag(_ translation: CGSize, velocity: CGPoint, ended: Bool) {
        guard isActive, viewer.stage == .shown, !zoomed else { return }
        if !ended {
            viewer.drag = translation
        } else if ImageViewerDismiss.closes(dy: translation.height, velocityY: velocity.y) {
            viewer.drag = translation
            close()
        } else {
            withAnimation(.spring(duration: 0.3, bounce: 0.15)) { viewer.drag = .zero }
        }
    }

    private func toggleChrome() {
        guard isActive, !voiceOver else { return }
        withAnimation(.easeInOut(duration: 0.2)) { chromeHidden.toggle() }
    }

    private func go(by delta: Int) {
        guard let session = viewer.session else { return }
        let index = activeIndex(in: session)
        let count = session.images.count
        let next = min(max(index + delta, 0), count - 1)
        guard next != index else { return }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { page = next }
    }

    // MARK: Chrome

    @ToolbarContentBuilder private var toolbarItems: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(action: close) {
                Label(L10n.t("common_close", "Close"), systemImage: "xmark")
            }
            .disabled(!viewer.canClose)
        }
        ToolbarItem(placement: .primaryAction) {
            shareButton
        }
    }

    private var chrome: some View {
        VStack(spacing: 0) {
            if let session = viewer.session {
                let index = activeIndex(in: session)
                let count = session.images.count
                if count >= 2 {
                    Text(verbatim: L10n.f("ios_image_viewer_page", "%1$d / %2$d", index + 1, count))
                        .font(.custom(RaftFont.mono, size: 13, relativeTo: .footnote))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .frame(height: ImageViewerFit.counterHeight)
                        .raftGlass(Capsule())
                        .contentTransition(.numericText())
                        .accessibilityLabel(Text(verbatim: L10n.f("image_lightbox_counter", "%1$d of %2$d", index + 1, count)))
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { counterFrame = $0 }
                        .padding(.top, ImageViewerFit.counterTopPadding)
                }
                Spacer(minLength: 0)
                infoBar(session: session)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { capsuleFrame = $0 }
                    .padding(.horizontal, 16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var shareButton: some View {
        let title = L10n.t("common_share", "Share")
        if let current = viewer.currentAttachment, let file = viewer.files[current.id] {
            ShareLink(item: file) {
                Label(title, systemImage: "square.and.arrow.up")
            }
        } else {
            // Not downloaded yet (or unavailable): the same item, disabled, so the bar keeps its shape.
            Button {} label: {
                Label(title, systemImage: "square.and.arrow.up")
            }
            .disabled(true)
            .accessibilityValue(
                viewer.currentAttachment.map { viewer.unavailable.contains($0.id) } == true
                    ? Text(L10n.t("thread_image_preview_unavailable", "Image unavailable"))
                    : Text(L10n.t("ios_loading", "Loading"))
            )
        }
    }

    private func infoBar(session: ImageViewerModel.Session) -> some View {
        let current = session.images[activeIndex(in: session)]
        return HStack(spacing: 10) {
            AvatarView(persona: session.sender, size: .mini, showsPresence: false)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: session.sender.name)
                    .font(.custom(RaftFont.bold, size: 15, relativeTo: .subheadline))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let date = session.date {
                    Text(verbatim: ImageViewerFormat.time(date))
                        .raftFont(.monoCaption)
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            saveButton(for: current, in: session)
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(height: ImageViewerFit.infoBarHeight)
        .raftGlass(Capsule())
    }

    private func canSave(_ attachment: MessageAttachment) -> Bool {
        MessageImageLayout.isDecodable(attachment.mimeType) && !viewer.unavailable.contains(attachment.id)
    }

    private func saveButton(for attachment: MessageAttachment, in session: ImageViewerModel.Session) -> some View {
        let enabled = canSave(attachment)
        return Button { save(attachment, in: session) } label: {
            HStack(spacing: 6) {
                if saving {
                    ProgressView().controlSize(.small).tint(.white).frame(width: 16, height: 16)
                } else {
                    Image(systemName: "arrow.down.to.line").font(.system(size: 17, weight: .semibold))
                }
                Text(L10n.t("ios_image_viewer_save", "Save"))
                    .font(.custom(RaftFont.semibold, size: 15, relativeTo: .subheadline))
            }
            .foregroundStyle(.white.opacity(enabled ? 1 : 0.4))
            .padding(.leading, 13)
            .padding(.trailing, 16)
            .frame(height: 44)
            .background(Color.white.opacity(0.14), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(saving || !enabled)
        .accessibilityLabel(Text(L10n.t("thread_image_preview_save_to_photos", "Save to Photos")))
        .accessibilityValue(saving ? Text(L10n.t("thread_image_preview_saving_to_photos", "Saving to Photos…")) : Text(verbatim: ""))
        .accessibilityHint(MessageImageLayout.isDecodable(attachment.mimeType) ? Text(verbatim: "") : Text(L10n.t("thread_image_preview_photos_unsupported", "This attachment is not a supported image.")))
    }

    // MARK: Save to Photos (31c, 31d)

    private func save(_ attachment: MessageAttachment, in session: ImageViewerModel.Session) {
        let store = session.attachments
        saving = true
        Task {
            defer { saving = false }
            switch await PhotoSaver.authorize() {
            case .denied?:
                showsDeniedAlert = true
                return
            case .restricted?:
                postToast(.restricted)
                return
            case .some:
                return
            case nil:
                break
            }
            guard let file = try? await store.localFile(for: attachment) else {
                postToast(.failed)
                return
            }
            postToast(await PhotoSaver.save(file: file, filename: attachment.filename) == .saved ? .saved : .failed)
        }
    }

    /// The viewer's own (dark glass) toast, 31c: saved, failed, or Photos restricted.
    private func postToast(_ kind: ViewerToast.Kind) {
        toastSerial += 1
        withAnimation(.easeOut(duration: 0.2)) { toast = ViewerToast(serial: toastSerial, kind: kind) }
        switch kind {
        case .saved: successTick += 1
        case .failed: errorTick += 1
        case .restricted: break
        }
        AccessibilityNotification.Announcement(Self.toastText(kind)).post()
    }

    private static func toastText(_ kind: ViewerToast.Kind) -> String {
        switch kind {
        case .saved: L10n.t("thread_image_preview_saved_to_photos", "Saved to Photos")
        case .failed: L10n.t("thread_image_preview_photos_save_failed", "Couldn’t save this image to Photos. Try again.")
        case .restricted: L10n.t("thread_image_preview_photos_permission_restricted", "Photos access is restricted on this device.")
        }
    }

    private var toastLayer: some View {
        VStack {
            if let toast {
                HStack(spacing: 8) {
                    Image(systemName: toast.kind == .saved ? "checkmark" : "exclamationmark.circle")
                        .font(.system(size: 15, weight: .bold))
                    Text(verbatim: Self.toastText(toast.kind))
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(.leading, 12)
                .padding(.trailing, 16)
                .frame(height: 40)
                .raftGlass(Capsule())
                .padding(.top, 62)
                .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: -8)), removal: .opacity))
                .id(toast.serial)
            }
            Spacer(minLength: 0)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: toast?.serial) {
            guard toast != nil else { return }
            #if DEBUG
            if PreviewGallery.screen == "31c" { return }
            #endif
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.25)) { toast = nil }
        }
    }
}

/// Open and close hero flight (31): interpolates the image between `from` and `to` (and corner
/// radius between `fromRadius` and `toRadius`) via a single animated `progress`. Inner layout
/// suppresses secondary animations so endpoint updates follow instantaneously without retargeting.
private struct HeroFlight: ViewModifier, Animatable {
    var from: CGRect
    var to: CGRect
    var fromRadius: CGFloat
    var toRadius: CGFloat
    var isVisible: Bool
    nonisolated var progress: Double

    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let t = CGFloat(progress)
        let rect = CGRect(
            x: from.minX + (to.minX - from.minX) * t,
            y: from.minY + (to.minY - from.minY) * t,
            width: from.width + (to.width - from.width) * t,
            height: from.height + (to.height - from.height) * t
        )
        let radius = max(fromRadius + (toRadius - fromRadius) * t, 0)
        content
            .frame(width: max(rect.width, 0), height: max(rect.height, 0))
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .position(x: rect.midX, y: rect.midY)
            .opacity(isVisible ? 1 : 0)
            .transaction { $0.animation = nil }
    }
}

/// A system alert with a dark style of its own (31d), presented from the view's place in the
/// hierarchy: the rest of the app keeps its appearance.
struct DarkAlertPresenter: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let title: String
    let message: String
    let cancel: String
    let action: String
    let perform: () -> Void

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.backgroundColor = .clear
        controller.view.isUserInteractionEnabled = false
        return controller
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        context.coordinator.parent = self
        guard isPresented, context.coordinator.alert == nil else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.overrideUserInterfaceStyle = .dark
        alert.addAction(UIAlertAction(title: cancel, style: .cancel) { _ in context.coordinator.finish() })
        alert.addAction(UIAlertAction(title: action, style: .default) { _ in
            context.coordinator.finish()
            context.coordinator.parent.perform()
        })
        context.coordinator.alert = alert
        DispatchQueue.main.async {
            guard controller.view.window != nil else {
                context.coordinator.finish()
                return
            }
            var presenter: UIViewController = controller
            while let next = presenter.presentedViewController { presenter = next }
            presenter.present(alert, animated: true)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor
    final class Coordinator {
        var parent: DarkAlertPresenter
        var alert: UIAlertController?

        init(parent: DarkAlertPresenter) { self.parent = parent }

        func finish() {
            alert = nil
            parent.isPresented = false
        }
    }

    static func dismantleUIViewController(_ controller: UIViewController, coordinator: Coordinator) {
        coordinator.alert?.dismiss(animated: false)
    }
}

/// Reads the window's size and safe area continuously from the root overlay so metrics are ready
/// synchronously before any thumbnail is tapped.
private struct WindowSafeAreaReader: UIViewRepresentable {
    let report: (WindowMetrics) -> Void

    func makeUIView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.isUserInteractionEnabled = false
        view.report = report
        return view
    }

    func updateUIView(_ view: ReaderView, context: Context) {
        view.report = report
    }

    final class ReaderView: UIView {
        var report: ((WindowMetrics) -> Void)?
        private var last: WindowMetrics?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            measure()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            measure()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            measure()
        }

        private func measure() {
            guard let window else { return }
            let metrics = WindowMetrics(size: window.bounds.size, safeArea: window.safeAreaInsets)
            guard metrics != last else { return }
            last = metrics
            DispatchQueue.main.async { [weak self] in self?.report?(metrics) }
        }
    }
}
