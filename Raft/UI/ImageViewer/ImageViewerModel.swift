import SwiftUI
import UIKit

/// The window's size and safe area (Duo folded: the system's status column on the trailing edge,
/// where Close and Share go too), which a SwiftUI view that ignores the safe area cannot read.
struct WindowMetrics: Equatable {
    var size: CGSize = .zero
    var safeArea: UIEdgeInsets = .zero

    @MainActor
    static func currentKeyWindow() -> WindowMetrics? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let key = scenes.compactMap(\.keyWindow).first
            ?? scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        else { return nil }
        return WindowMetrics(size: key.bounds.size, safeArea: key.safeAreaInsets)
    }
}

/// Live root-host measurements kept warm by `ImageViewerOverlay` before any thumbnail is tapped,
/// so the opening flight and initial `restInsets` are ready synchronously on frame 1.
struct ImageViewerHostMetrics: Equatable {
    var screen: CGRect = .zero
    var window: WindowMetrics = WindowMetrics()
    var verticalBar = false
    /// Observed inline navigation bar height beyond `window.safeArea.top` on horizontal-bar
    /// devices once measured while visible; nil falls back to `ImageViewerFit.defaultHorizontalBarHeight`.
    var horizontalBarHeight: CGFloat?

    var isReady: Bool {
        ImageViewerFlight.isLaidOut(layer: screen, window: window.size)
    }

    var size: CGSize {
        if isReady { return screen.size }
        if window.size.width > 0, window.size.height > 0 { return window.size }
        return screen.size
    }

    var layer: CGRect {
        isReady ? screen : CGRect(origin: .zero, size: size)
    }

    /// Synchronously fills missing window metrics from the active key window if the host reader
    /// has not reported yet.
    @MainActor
    func resolved() -> ImageViewerHostMetrics {
        guard window.size == .zero, let live = WindowMetrics.currentKeyWindow() else { return self }
        var copy = self
        copy.window = live
        if copy.screen == .zero {
            copy.screen = CGRect(origin: .zero, size: live.size)
        }
        return copy
    }
}

/// The full-screen image viewer's state (31): which message's images are open, at which one,
/// where their thumbnails sit in the conversation, and the opening/closing hero flight state.
/// One per main screen, in the environment.
@MainActor
@Observable
final class ImageViewerModel {
    struct Session: Identifiable {
        let id = UUID()
        let images: [MessageAttachment]
        let start: Int
        let sender: Persona
        let date: Date?
        let attachments: AttachmentStore
    }

    enum Stage: Equatable {
        case opening
        case shown
        case closing
        /// Non-flying fade-out (zoomed, Reduce Motion, or missing thumbnail/source).
        case fadingOut
    }

    /// Open spring tuned so visual pixel convergence lands around ~0.3s (critically damped,
    /// zero bounce); chrome fades in immediately from frame 1 without delay so Close is lit
    /// and tappable from the start of the open flight.
    static let openSpring: Animation = .spring(duration: 0.21, bounce: 0)
    static let closeSpring: Animation = .spring(duration: 0.3, bounce: 0)
    static let chromeInAnimation: Animation = .easeOut(duration: 0.15)
    static let fadeAnimation: Animation = .easeOut(duration: 0.2)

    private(set) var session: Session?
    /// The page shown (its thumbnail in the conversation is hidden meanwhile).
    var current = 0

    /// The viewer's image has taken the thumbnail's place (the open has begun): only then is
    /// the thumbnail hidden, so it never blinks out before the flight starts.
    var covering = false

    /// Flight & stage state shared between the persistent Frame-1 hero/backdrop layer and the
    /// persistent warmed `NavigationStack` stage.
    private(set) var stage: Stage = .opening
    private(set) var begun = false
    private(set) var openFrom: CGRect = .zero
    private(set) var openTo: CGRect = .zero
    private(set) var openProgress: Double = 0
    private(set) var backdrop: Double = 0
    private(set) var fade: Double = 1
    private(set) var chromeIn = false
    private(set) var closeFrom: CGRect?
    private(set) var closeProgress: Double = 0
    var drag: CGSize = .zero
    private(set) var restInsets: UIEdgeInsets = .zero

    /// Loaded originals and downloaded files for the active session, started immediately on open.
    private(set) var originals: [String: UIImage] = [:]
    private(set) var files: [String: URL] = [:]
    private(set) var unavailable: Set<String> = []

    /// Live root-host metrics updated continuously by `ImageViewerOverlay` before any tap.
    private(set) var hostMetrics = ImageViewerHostMetrics()

    @ObservationIgnored var reduceMotionOverride: Bool?
    /// The wait before an original is asked for again (tests replace it).
    @ObservationIgnored var retrySleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// Injectable animation runner for deterministic unit testing of mid-flight states (defaults to
    /// `SwiftUI.withAnimation`).
    @ObservationIgnored var performAnimation: (
        Animation,
        AnimationCompletionCriteria,
        () -> Void,
        (() -> Void)?
    ) -> Void = { animation, criteria, body, completion in
        if let completion {
            withAnimation(animation, completionCriteria: criteria, body, completion: completion)
        } else {
            withAnimation(animation, body)
        }
    }
    @ObservationIgnored private var sources: [String: CGRect] = [:]
    @ObservationIgnored private var sourceOrder: [String] = []
    @ObservationIgnored private let thumbnails: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 100
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()
    @ObservationIgnored private var fallbackBeginTask: Task<Void, Never>?
    @ObservationIgnored private var originalsTask: Task<Void, Never>?

    var hiddenAttachmentId: String? {
        guard covering, let session, session.images.indices.contains(current) else { return nil }
        return session.images[current].id
    }

    /// True while the viewer can be dismissed by the Close button (from frame 1 during opening
    /// as well as once shown, until a close/fade-out has already begun).
    var canClose: Bool {
        session != nil && (stage == .opening || stage == .shown)
    }

    var currentAttachment: MessageAttachment? {
        guard let session, !session.images.isEmpty else { return nil }
        let idx = min(max(current, 0), session.images.count - 1)
        return session.images[idx]
    }

    var currentDisplayImage: UIImage? {
        guard let attachment = currentAttachment else { return nil }
        return displayImage(for: attachment)
    }

    var currentSourceFrame: CGRect? {
        guard let attachment = currentAttachment else { return nil }
        return sourceFrame(for: attachment.id)
    }

    func displayImage(for attachment: MessageAttachment) -> UIImage? {
        originals[attachment.id] ?? thumbnail(for: attachment)
    }

    func sourceFrame(for id: String) -> CGRect? {
        ImageViewerFlight.local(sources[id], in: hostMetrics.layer)
    }

    // MARK: Host metrics

    func updateHostScreen(_ frame: CGRect) {
        guard frame != hostMetrics.screen else { return }
        let oldSize = hostMetrics.screen.size
        hostMetrics.screen = frame
        if let session, !begun, hostMetrics.isReady {
            beginOpen(for: session)
        } else if session != nil, stage == .shown, oldSize != frame.size {
            let layout = ImageViewerFit.layout(host: hostMetrics, pageCount: session?.images.count ?? 1)
            applyRestInsets(layout, force: true)
        }
    }

    func updateHostWindow(_ metrics: WindowMetrics) {
        guard metrics != hostMetrics.window else { return }
        let old = hostMetrics.window
        hostMetrics.window = metrics
        if let session, !begun, hostMetrics.isReady {
            beginOpen(for: session)
        } else if session != nil, stage == .shown, old != metrics {
            let layout = ImageViewerFit.layout(host: hostMetrics, pageCount: session?.images.count ?? 1)
            applyRestInsets(layout, force: true)
        }
    }

    func updateHostVerticalBar(_ vertical: Bool) {
        guard vertical != hostMetrics.verticalBar else { return }
        hostMetrics.verticalBar = vertical
        if let session, stage == .shown {
            let layout = ImageViewerFit.layout(host: hostMetrics, pageCount: session.images.count)
            applyRestInsets(layout, force: true)
        }
    }

    /// Updates `restInsets` from validated live stage measurements once the viewer is shown
    /// (never retargeting the opening flight mid-air, and never accepting provisional frames).
    func updateStageMeasurements(
        safeFrame: CGRect,
        capsuleFrame: CGRect?,
        counterFrame: CGRect?,
        chromeVisible: Bool,
        barsVisible: Bool
    ) {
        guard let session else { return }
        let layer = hostMetrics.layer
        if barsVisible, !hostMetrics.verticalBar,
           ImageViewerFit.isValidSafeFrame(safeFrame, in: layer),
           let localSafe = ImageViewerFlight.local(safeFrame, in: layer) {
            let measuredBar = localSafe.minY - hostMetrics.window.safeArea.top
            if measuredBar > 0, hostMetrics.horizontalBarHeight != measuredBar {
                hostMetrics.horizontalBarHeight = measuredBar
            }
        }
        guard stage == .shown, chromeVisible else { return }
        let layout = ImageViewerFit.layout(
            host: hostMetrics,
            safeFrame: safeFrame,
            capsuleFrame: capsuleFrame,
            counterFrame: counterFrame,
            pageCount: session.images.count
        )
        applyRestInsets(layout, force: false)
    }

    private func applyRestInsets(_ layout: ImageViewerFit.Layout, force: Bool) {
        guard layout.size.width > 0, layout.size.height > 0 else { return }
        if hostMetrics.window.size.width > 0, hostMetrics.window.size.height > 0,
           !ImageViewerFlight.isLaidOut(layer: CGRect(origin: .zero, size: layout.size), window: hostMetrics.window.size) {
            return
        }
        let insets = ImageViewerFit.insets(layout)
        guard force || insets != restInsets else { return }
        if insets != restInsets {
            restInsets = insets
        }
    }

    // MARK: Open / Close

    func open(images: [MessageAttachment], at index: Int, sender: Persona, date: Date?, attachments: AttachmentStore) {
        guard !images.isEmpty, session == nil else { return }
        let start = min(max(index, 0), images.count - 1)
        let next = Session(images: images, start: start, sender: sender, date: date, attachments: attachments)
        fallbackBeginTask?.cancel()
        originalsTask?.cancel()
        fallbackBeginTask = nil
        originalsTask = nil

        current = start
        covering = false
        stage = .opening
        begun = false
        openFrom = .zero
        openTo = .zero
        if openProgress != 0 { openProgress = 0 }
        if backdrop != 0 { backdrop = 0 }
        fade = 1
        chromeIn = false
        closeFrom = nil
        if closeProgress != 0 { closeProgress = 0 }
        drag = .zero
        originals = [:]
        files = [:]
        unavailable = []
        session = next

        // Start fetching signed URLs & original image on Frame 1 without waiting for NavigationStack.
        originalsTask = Task { [weak self] in
            await self?.loadOriginals(for: next)
        }

        if hostMetrics.isReady {
            beginOpen(for: next)
        } else {
            let sessionId = next.id
            fallbackBeginTask = Task { [weak self] in
                try? await Task.sleep(for: ImageViewerFlight.layoutTimeout)
                guard let self, self.session?.id == sessionId, !self.begun else { return }
                self.beginOpen(for: next)
            }
        }
    }

    /// Starts the opening flight synchronously on Frame 1 (zero provisional layout wait, zero
    /// extra `Task` hop) using real root host metrics and synchronous initial `restInsets`.
    func beginOpen(for activeSession: Session) {
        guard session?.id == activeSession.id, !begun else { return }
        fallbackBeginTask?.cancel()
        fallbackBeginTask = nil

        let resolved = hostMetrics.resolved()
        if resolved != hostMetrics { hostMetrics = resolved }

        let layout = ImageViewerFit.layout(host: resolved, pageCount: activeSession.images.count)
        let initialInsets = ImageViewerFit.insets(layout)
        let localBounds = CGRect(origin: .zero, size: layout.size)
        let startAttachment = activeSession.images[activeSession.start]
        let openingImage = displayImage(for: startAttachment)
        let localSource = ImageViewerFlight.local(sources[startAttachment.id], in: resolved.layer)
        let reduceMotion = reduceMotionOverride ?? UIAccessibility.isReduceMotionEnabled
        let canFly = !reduceMotion
            && openingImage != nil
            && localSource != nil
            && localBounds.width > 0
            && localBounds.height > 0

        restInsets = initialInsets
        begun = true
        covering = true

        let sessionId = activeSession.id
        if canFly, let openingImage, let localSource {
            let targetRect = ImageViewerDismiss.fitted(openingImage.size, in: localBounds.inset(by: initialInsets))
            openFrom = localSource
            openTo = targetRect
            openProgress = 0
            performAnimation(Self.openSpring, .logicallyComplete, {
                self.openProgress = 1
                self.backdrop = 1
            }, { [weak self] in
                self?.completeOpen(sessionId: sessionId)
            })
        } else {
            openProgress = 1
            fade = 0
            stage = .shown
            performAnimation(Self.fadeAnimation, .logicallyComplete, {
                self.fade = 1
                self.backdrop = 1
            }, nil)
        }
        performAnimation(Self.chromeInAnimation, .logicallyComplete, {
            self.chromeIn = true
        }, nil)
    }

    private func completeOpen(sessionId: UUID) {
        guard session?.id == sessionId, stage == .opening else { return }
        stage = .shown
    }

    func close(zoomed: Bool) {
        guard canClose, let activeSession = session else { return }
        let sessionId = activeSession.id

        // Mid-open interruptible close: reverse the live open hero flight directly from its
        // current interpolated position, size, and corner radius back into the thumbnail.
        if stage == .opening {
            guard begun else {
                dismiss()
                return
            }
            closeFrom = nil
            stage = .closing
            performAnimation(Self.closeSpring, .logicallyComplete, {
                self.openProgress = 0
                self.backdrop = 0
                self.chromeIn = false
            }, { [weak self] in
                self?.finishDismiss(sessionId: sessionId)
            })
            return
        }

        let idx = min(max(current, 0), activeSession.images.count - 1)
        let attachment = activeSession.images[idx]
        let reduceMotion = reduceMotionOverride ?? UIAccessibility.isReduceMotionEnabled
        let localBounds = CGRect(origin: .zero, size: hostMetrics.size)
        let canFly = !reduceMotion
            && !zoomed
            && sources[attachment.id] != nil
            && localBounds.width > 0
            && localBounds.height > 0

        if canFly, let image = displayImage(for: attachment) {
            let fitted = ImageViewerDismiss.fitted(image.size, in: localBounds.inset(by: restInsets))
            closeFrom = ImageViewerDismiss.draggedFrame(fitted, drag: drag, in: localBounds)
            if closeProgress != 0 { closeProgress = 0 }
            stage = .closing
            performAnimation(Self.closeSpring, .logicallyComplete, {
                self.closeProgress = 1
                self.backdrop = 0
                self.chromeIn = false
            }, { [weak self] in
                self?.finishDismiss(sessionId: sessionId)
            })
        } else {
            stage = .fadingOut
            performAnimation(Self.fadeAnimation, .logicallyComplete, {
                self.fade = 0
                self.backdrop = 0
                self.chromeIn = false
            }, { [weak self] in
                self?.finishDismiss(sessionId: sessionId)
            })
        }
    }

    private func finishDismiss(sessionId: UUID) {
        guard session?.id == sessionId else { return }
        dismiss()
    }

    /// After the close animation (or external teardown).
    func dismiss() {
        fallbackBeginTask?.cancel()
        originalsTask?.cancel()
        fallbackBeginTask = nil
        originalsTask = nil

        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            session = nil
            covering = false
            stage = .opening
            begun = false
            openFrom = .zero
            openTo = .zero
            openProgress = 0
            backdrop = 0
            fade = 1
            chromeIn = false
            closeFrom = nil
            closeProgress = 0
            drag = .zero
            originals = [:]
            files = [:]
            unavailable = []
        }
    }

    // MARK: Originals

    private func loadOriginals(for activeSession: Session) async {
        await activeSession.attachments.prefetchURLs(for: activeSession.images.map(\.id))
        guard !Task.isCancelled, session?.id == activeSession.id else { return }
        let start = activeSession.start
        let ordered = [activeSession.images[start]]
            + activeSession.images.enumerated().filter { $0.offset != start }.map(\.element)
        for attachment in ordered {
            guard !Task.isCancelled, session?.id == activeSession.id else { return }
            await loadOriginal(attachment, in: activeSession)
        }
    }

    func retryOriginal(_ attachment: MessageAttachment) {
        guard let activeSession = session else { return }
        unavailable.remove(attachment.id)
        Task { [weak self] in
            await self?.loadOriginal(attachment, in: activeSession)
        }
    }

    private func loadOriginal(_ attachment: MessageAttachment, in activeSession: Session) async {
        do {
            let file = try await downloadOriginal(attachment, in: activeSession)
            guard !Task.isCancelled, session?.id == activeSession.id else { return }
            files[attachment.id] = file
            let path = file.path
            let decoded = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let image = UIImage(contentsOfFile: path) else { return nil }
                return await image.byPreparingForDisplay() ?? image
            }.value
            guard !Task.isCancelled, session?.id == activeSession.id else { return }
            if let decoded { originals[attachment.id] = decoded }
        } catch {
            guard !Task.isCancelled, session?.id == activeSession.id else { return }
            unavailable.insert(attachment.id)
        }
    }

    /// The original, tried again twice by itself: the store signs a new URL after every failure.
    private func downloadOriginal(_ attachment: MessageAttachment, in activeSession: Session) async throws -> URL {
        for delay in MessageImageLoader.delays {
            if let file = try? await activeSession.attachments.localFile(for: attachment) { return file }
            try await retrySleep(delay)
            guard session?.id == activeSession.id else { throw CancellationError() }
        }
        return try await activeSession.attachments.localFile(for: attachment)
    }

    // MARK: Sources & Thumbnails

    func noteSource(_ frame: CGRect, for id: String) {
        if sources[id] == nil {
            sourceOrder.append(id)
            if sourceOrder.count > 200 {
                let dropped = sourceOrder.removeFirst()
                sources.removeValue(forKey: dropped)
            }
        }
        sources[id] = frame
    }

    func source(for id: String) -> CGRect? { sources[id] }

    func noteThumbnail(_ image: UIImage, for id: String) {
        let cost = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
        thumbnails.setObject(image, forKey: id as NSString, cost: max(1, cost))
    }

    func thumbnail(for attachment: MessageAttachment) -> UIImage? {
        if let image = thumbnails.object(forKey: attachment.id as NSString) { return image }
        return MessageImageLayout.thumbnailURL(attachment).flatMap { RaftImageCache.shared.image(for: $0) }
    }
}

/// Swipe-down to close (31, the old client's `RaftImageViewerSwipeDismiss.kt`): the drag is
/// taken past the touch slop when it goes down and no more than 0.7× as far sideways.
enum ImageViewerDismiss {
    static let slope: CGFloat = 0.7
    static let distance: CGFloat = 120
    static let velocity: CGFloat = 1000

    static func claims(dx: CGFloat, dy: CGFloat) -> Bool {
        dy > 0 && abs(dx) <= slope * dy
    }

    /// 1 → 0.8 over a screen's height.
    static func scale(dy: CGFloat, height: CGFloat) -> CGFloat {
        guard height > 0 else { return 1 }
        return 1 - 0.2 * min(max(dy, 0) / height, 1)
    }

    /// Background and chrome: clear at half a screen.
    static func fade(dy: CGFloat, height: CGFloat) -> CGFloat {
        guard height > 0 else { return 1 }
        return 1 - min(max(dy, 0) / (height / 2), 1)
    }

    static func closes(dy: CGFloat, velocityY: CGFloat) -> Bool {
        dy > distance || velocityY > velocity
    }

    /// The rect a `size` image takes fitted into `bounds`, centered.
    static func fitted(_ size: CGSize, in bounds: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let fit = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: bounds.midX - fit.width / 2, y: bounds.midY - fit.height / 2, width: fit.width, height: fit.height)
    }

    /// The fitted rect shifted and shrunk by the swipe-down drag.
    static func draggedFrame(_ rect: CGRect, drag: CGSize, in local: CGRect) -> CGRect {
        let scale = scale(dy: drag.height, height: local.height)
        let width = rect.width * scale
        let height = rect.height * scale
        let midX = local.midX + (rect.midX - local.midX) * scale + drag.width
        let midY = local.midY + (rect.midY - local.midY) * scale + drag.height
        return CGRect(x: midX - width / 2, y: midY - height / 2, width: width, height: height)
    }
}

/// The open's flight out of the thumbnail (31). The persistent root host tracks the full-window
/// frame before any tap, while `NavigationStack` mounts as the interactive toolbar/pager layer
/// after frame 1; provisional frames (such as 168×60 at (−84, −30)) are rejected.
enum ImageViewerFlight {
    /// The layer covers the window (within a point), so its frame is the viewer's real space.
    static func isLaidOut(layer: CGRect, window: CGSize) -> Bool {
        guard window.width > 0, window.height > 0, layer.width > 0, layer.height > 0 else { return false }
        return abs(layer.width - window.width) < 1 && abs(layer.height - window.height) < 1
    }

    /// A frame in the window (`.global`) in the layer's own space; nil for one never laid out.
    static func local(_ frame: CGRect?, in layer: CGRect) -> CGRect? {
        guard let frame, frame.width > 0, frame.height > 0 else { return nil }
        return frame.offsetBy(dx: -layer.minX, dy: -layer.minY)
    }

    /// Fallback timeout when opened before the persistent host's geometry reader has reported.
    static let layoutTimeout: Duration = .milliseconds(150)
}

/// "Today 02:46" under the sender's name (Today / Yesterday / `MMM d`, then the time).
@MainActor
enum ImageViewerFormat {
    private static let monthDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter
    }()

    static func time(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let day: String
        if calendar.isDate(date, inSameDayAs: now) {
            day = L10n.t("activity_list_day_today", "Today")
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            day = L10n.t("activity_list_day_yesterday", "Yesterday")
        } else {
            day = monthDay.string(from: date)
        }
        return L10n.f("ios_image_viewer_time", "%1$@ %2$@", day, RaftFormat.clock(date))
    }
}

/// Where the image rests (31, Colo 5653): at 1× it is aspect-fitted and centred in the region
/// the controls leave free, so it never sits under Close, Share, the page counter or the info
/// capsule. Pinching in may take it under them. All rects are in the viewer's own (full-screen)
/// space; the result is physical insets from its edges.
enum ImageViewerFit {
    /// Between the region's bottom and the info capsule's top.
    static let capsuleGap: CGFloat = 12
    /// Between the page counter's bottom and the region's top.
    static let counterGap: CGFloat = 12
    /// Info capsule height in `ImageViewerView`.
    static let infoBarHeight: CGFloat = 60
    /// Multi-image counter pill height in `ImageViewerView`.
    static let counterHeight: CGFloat = 32
    /// Multi-image counter pill top padding in `ImageViewerView`.
    static let counterTopPadding: CGFloat = 6

    /// Standard inline navigation bar height beyond `window.safeArea.top` on horizontal-bar
    /// devices (Liquid Glass bars on iOS 26+ are 54pt; earlier inline bars are 44pt).
    static var defaultHorizontalBarHeight: CGFloat {
        if #available(iOS 26, *) { return 54 }
        return 44
    }

    struct Layout: Equatable {
        var size: CGSize
        /// The window's safe area (Duo folded: the system's status column on the trailing edge).
        var windowSafe: UIEdgeInsets = .zero
        /// The page's safe area under a horizontal navigation bar (top includes the bar).
        var pageSafe: UIEdgeInsets = .zero
        /// The system stacks the bars in a vertical column (Duo folded, unfolded landscape): Close
        /// and Share are in its column, which is the window's side safe area.
        var verticalBar = false
        var capsule: CGRect?
        var counter: CGRect?
    }

    /// True when `frame` (in global coordinates) lies within `layer` rather than an unmeasured
    /// `.zero` rect or a provisional `NavigationStack` layout such as `(-84.17, -30, 168.67, 60)`.
    static func isValidSubrect(_ frame: CGRect?, in layer: CGRect) -> Bool {
        guard let local = ImageViewerFlight.local(frame, in: layer),
              layer.width > 0, layer.height > 0 else { return false }
        return local.minX >= -1
            && local.minY >= -1
            && local.maxX <= layer.width + 1
            && local.maxY <= layer.height + 1
    }

    /// True when `safeFrame` is a valid full-page safe-area rect inside `layer`.
    static func isValidSafeFrame(_ safeFrame: CGRect, in layer: CGRect) -> Bool {
        guard isValidSubrect(safeFrame, in: layer),
              let local = ImageViewerFlight.local(safeFrame, in: layer) else { return false }
        return local.width >= layer.width * 0.5 && local.height >= layer.height * 0.5
    }

    /// Computes the resting-region `Layout` synchronously from the persistent root host metrics
    /// plus any validated live measurements (`safeFrame`, `capsuleFrame`, `counterFrame`).
    /// Rejects provisional frames and hidden-bar safe-area collapse so frame 1 targets the exact
    /// same resting rect as the settled viewer (zero mid-flight retarget).
    static func layout(
        host: ImageViewerHostMetrics,
        safeFrame: CGRect = .zero,
        capsuleFrame: CGRect? = nil,
        counterFrame: CGRect? = nil,
        pageCount: Int = 1,
        expectedHorizontalBarHeight: CGFloat? = nil
    ) -> Layout {
        let size = host.size
        let layer = host.layer
        let barHeight = expectedHorizontalBarHeight ?? host.horizontalBarHeight ?? defaultHorizontalBarHeight

        var page = UIEdgeInsets(
            top: host.verticalBar ? host.window.safeArea.top : host.window.safeArea.top + barHeight,
            left: host.window.safeArea.left,
            bottom: host.window.safeArea.bottom,
            right: host.window.safeArea.right
        )
        if isValidSafeFrame(safeFrame, in: layer), let safe = ImageViewerFlight.local(safeFrame, in: layer) {
            let measuredTop = max(safe.minY, 0)
            page = UIEdgeInsets(
                top: host.verticalBar ? measuredTop : max(measuredTop, host.window.safeArea.top + barHeight),
                left: max(safe.minX, 0),
                bottom: max(size.height - safe.maxY, 0),
                right: max(size.width - safe.maxX, 0)
            )
        }

        let bottom = max(page.bottom, host.window.safeArea.bottom)
        let validCapsule: CGRect? = {
            guard let capsuleFrame,
                  isValidSubrect(capsuleFrame, in: layer),
                  let local = ImageViewerFlight.local(capsuleFrame, in: layer),
                  local.minY > size.height * 0.5 else { return nil }
            return local
        }()
        let capsule = validCapsule
            ?? CGRect(x: 0, y: size.height - bottom - infoBarHeight, width: size.width, height: infoBarHeight)

        let counter: CGRect?
        if pageCount >= 2 {
            let validCounter: CGRect? = {
                guard let counterFrame,
                      isValidSubrect(counterFrame, in: layer),
                      let local = ImageViewerFlight.local(counterFrame, in: layer),
                      local.maxY < size.height * 0.5 else { return nil }
                return local
            }()
            let topEdge = host.verticalBar ? max(host.window.safeArea.top, page.top) : page.top
            counter = validCounter
                ?? CGRect(x: 0, y: topEdge + counterTopPadding, width: size.width, height: counterHeight)
        } else {
            counter = nil
        }

        return Layout(
            size: size,
            windowSafe: host.window.safeArea,
            pageSafe: page,
            verticalBar: host.verticalBar,
            capsule: capsule,
            counter: counter
        )
    }

    static func insets(_ layout: Layout) -> UIEdgeInsets {
        let width = layout.size.width
        let height = layout.size.height
        let window = layout.windowSafe
        var insets = UIEdgeInsets(
            top: window.top,
            left: max(window.left, layout.pageSafe.left),
            bottom: window.bottom,
            right: max(window.right, layout.pageSafe.right)
        )
        if !layout.verticalBar {
            // The navigation bar (Close, Share) is in the page's top safe area.
            insets.top = max(insets.top, layout.pageSafe.top)
        }
        if let counter = layout.counter, counter.height > 0 {
            insets.top = max(insets.top, counter.maxY + counterGap)
        }
        if let capsule = layout.capsule, capsule.height > 0 {
            insets.bottom = max(insets.bottom, height - (capsule.minY - capsuleGap))
        }
        // Never less than a sliver of region.
        insets.top = min(max(insets.top, 0), max(height - insets.bottom - 1, 0))
        insets.left = min(max(insets.left, 0), max(width - insets.right - 1, 0))
        return insets
    }

    /// The scroll view's content insets that centre `content` in `bounds` inset by `fit`; content
    /// larger than that region (zoomed in) can be scrolled until its edges reach the region's.
    static func centering(content: CGSize, bounds: CGSize, fit: UIEdgeInsets) -> UIEdgeInsets {
        func axis(_ content: CGFloat, _ length: CGFloat, _ lead: CGFloat, _ trail: CGFloat) -> (CGFloat, CGFloat) {
            let region = length - lead - trail
            guard content < region else { return (lead, trail) }
            let start = lead + (region - content) / 2
            return (start, length - start - content)
        }
        let h = axis(content.width, bounds.width, fit.left, fit.right)
        let v = axis(content.height, bounds.height, fit.top, fit.bottom)
        return UIEdgeInsets(top: v.0, left: h.0, bottom: v.1, right: h.1)
    }
}
