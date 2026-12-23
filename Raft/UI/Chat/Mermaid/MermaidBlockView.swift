import SwiftUI
import UIKit

// MARK: - The diagram card in a message (§21.4–21.8, 21.11, 21.14)

/// Who wrote the message a diagram is in, for the viewer's title capsule and export file names.
struct MermaidMessageInfo: Equatable {
    var author: String
    var date: Date?
}

extension EnvironmentValues {
    @Entry var mermaidMessageInfo: MermaidMessageInfo?
}

/// What opens the viewer: the diagram, and whether it starts in source mode (21.11 View source).
struct MermaidViewerItem: Identifiable {
    let id = UUID()
    var source: String
    var key: MermaidKey
    var kind: MermaidKind
    var info: MermaidMessageInfo?
    var metrics: MermaidMetrics?
    var placeholder: UIImage?
    var showsSource: Bool
}

/// The actions the long-press menu, the viewer and VoiceOver share.
@MainActor
enum MermaidActions {
    enum SaveOutcome { case saved, failed, denied, restricted, declined }

    static func copy(_ source: String) {
        UIPasteboard.general.string = source
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    nonisolated(unsafe) private static let exportDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmm"
        return formatter
    }()

    /// `flowchart-20261128-0912.png` (type in English, the message's time).
    static func fileName(kind: MermaidKind, date: Date?) -> String {
        "\(kind.fileStem)-\(exportDateFormatter.string(from: date ?? Date())).png"
    }

    static func exportFile(source: String, key: MermaidKey, kind: MermaidKind, date: Date?) async -> URL? {
        guard let png = await MermaidRenderer.shared.exportPNG(source: source, key: key) else { return nil }
        let dir = tempExportDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(fileName(kind: kind, date: date))
        do { try png.write(to: url) } catch { return nil }
        return url
    }

    static func tempExportDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("mermaid-export", isDirectory: true)
    }

    static func cleanupTempDirectory() {
        try? FileManager.default.removeItem(at: tempExportDirectory())
    }

    /// Save image (§21.12 → §31c add-only).
    static func save(source: String, key: MermaidKey, kind: MermaidKind, date: Date?) async -> SaveOutcome {
        switch await PhotoSaver.authorize() {
        case .denied?: return .denied
        case .restricted?: return .restricted
        case .some: return .declined
        case nil: break
        }
        guard let file = await exportFile(source: source, key: key, kind: kind, date: date) else { return .failed }
        return await PhotoSaver.save(file: file, filename: file.lastPathComponent) == .saved ? .saved : .failed
    }

    static func saveText(_ outcome: SaveOutcome) -> String? {
        switch outcome {
        case .saved: L10n.t("thread_image_preview_saved_to_photos", "Saved to Photos")
        case .failed: L10n.t("thread_image_preview_photos_save_failed", "Couldn’t save this image to Photos. Try again.")
        case .restricted: L10n.t("thread_image_preview_photos_permission_restricted", "Photos access is restricted on this device.")
        case .denied: L10n.t("thread_image_preview_photos_permission_denied", "Allow Photos access in Settings, then try again.")
        case .declined: nil
        }
    }

    /// Share… (§21.12): the PNG and the source as a second item.
    static func share(source: String, key: MermaidKey, kind: MermaidKind, date: Date?) async {
        guard let file = await exportFile(source: source, key: key, kind: kind, date: date) else { return }
        let controller = UIActivityViewController(activityItems: [file, source], applicationActivities: nil)
        guard var top = MermaidRenderer.keyWindow?.rootViewController else { return }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        controller.popoverPresentationController?.sourceView = top.view
        top.present(controller, animated: true)
    }
}

struct MermaidBlockView: View {
    let source: String
    /// The message body's font: the labels follow its size level and Dynamic Type (§21.14).
    let font: RaftFont

    @Environment(\.colorScheme) private var scheme
    @Environment(\.mermaidMessageInfo) private var info
    @Environment(AppModel.self) private var model: AppModel?

    @State private var cardWidth: CGFloat = 0
    @State private var image: UIImage?
    @State private var shownKey: String?
    @State private var metrics: MermaidMetrics?
    @State private var failure: MermaidFailure?
    @State private var showsSkeleton = false
    @State private var viewer: MermaidViewerItem?
    @ScaledMetric(relativeTo: .caption) private var captionScale: CGFloat = 1

    private var kind: MermaidKind { MermaidKind.detect(source) }
    private var appearance: MermaidAppearance { scheme == .dark ? .dark : .light }
    private var innerWidth: CGFloat { max(0, cardWidth - 24) }
    private var maxHeight: CGFloat { MermaidFit.maxHeight(windowHeight: MermaidRenderer.keyWindow?.bounds.height ?? 874) }
    private var fontSize: CGFloat { MermaidFit.fontSize(bodySize: font.size, dynamicTypeScale: font.systemScale ?? 1) }
    private var key: MermaidKey { MermaidKey(source: source, fontSize: fontSize, maxWidth: innerWidth) }

    /// Known layout for the current width: from state, else the size cache (no jump, §21.7).
    private var known: MermaidMetrics? {
        guard innerWidth > 0 else { return nil }
        return MermaidRenderer.shared.cachedMetrics(key)
    }

    private var fit: MermaidFit? {
        guard let known else { return nil }
        return MermaidFit.fit(size: CGSize(width: known.width, height: known.height), innerWidth: innerWidth, maxHeight: maxHeight)
    }

    private var taskKey: String {
        guard innerWidth > 0 else { return "" }
        return key.sizeKey + "-" + appearance.rawValue + "-\(Int(maxHeight))"
    }

    var body: some View {
        Group {
            if let failure = failure ?? (source.count > mermaidSourceLimit ? .tooLarge : nil) {
                fallback(failure)
            } else {
                // The card's height from the width offered, not from `cardWidth` read back a
                // pass later: the row's sizer (a fresh view, `cardWidth` 0) measured the estimate
                // while the row drew the fit — rows laid out at one height and drawn at another,
                // and the fold's cut planned on the wrong card height (build 14, b13 review).
                // Snapshot `source`, `fontSize` and `maxHeight` on `@MainActor` here so the
                // `@Sendable` layout closure never touches `self` or `MermaidRenderer.keyWindow`
                // on SwiftUI's async rendering thread (iOS 27+).
                let source = self.source
                let fontSize = self.fontSize
                let maxHeight = self.maxHeight
                MermaidCardHeightLayout(height: { width in
                    Self.cardHeight(source: source, fontSize: fontSize, width: width, maxHeight: maxHeight)
                }) {
                    card
                }
            }
        }
        // Whole points only: the width settled to sub-point jitter (305 ↔ 305.000…1) in a message with a
        // diagram and a fallback, and every report re-laid the row out — a main-thread loop that
        // froze the chat (Colo 6433 screenshots).
        .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { width in
            if abs(width - cardWidth) >= 1 { cardWidth = width }
        }
        .task(id: taskKey) { await load() }
        .fullScreenCover(item: $viewer) { item in
            MermaidViewer(item: item)
        }
    }

    // MARK: Fallback (§21.8)

    private func fallback(_ failure: MermaidFailure) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            MessageCodeBlock(code: source, language: "mermaid", font: font, color: .raftTextPrimary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 12))
                    .accessibilityHidden(true)
                Text(verbatim: failure.note)
                    .font(.system(size: 12))
                    .lineSpacing(2)
            }
            .foregroundStyle(Color.raftTextTertiary)
            .accessibilityIdentifier("mermaid-error-note")
        }
    }

    // MARK: Card (§21.4)

    private var card: some View {
        Button { open(source: false) } label: {
            VStack(spacing: 0) {
                header
                diagramArea
                    .padding(.top, 2)
                    .padding(.horizontal, 12)
                    .padding(.bottom, wideBand ? 0 : 12)
                    // §21.6: bottom 72 pt of the card fades to the card fill (solid from 78%), drawn
                    // above the diagram so node strokes and dark rings are covered too.
                    .overlay(alignment: .bottom) {
                        if image != nil, fit?.clipsBottom == true {
                            ZStack(alignment: .bottom) {
                                VStack(spacing: 0) {
                                    LinearGradient(stops: Self.capFadeStops, startPoint: .top, endPoint: .bottom)
                                        .frame(height: 56)
                                    Color.raftCard.frame(height: 46)
                                }
                                .allowsHitTesting(false)
                                capsule.padding(.bottom, 6)
                            }
                        }
                    }
                if wideBand {
                    // §21.5: wide but not tall: a 44 pt band under the diagram holds the capsule.
                    ZStack {
                        if image != nil { capsule }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity)
            .background(Color.raftCard)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.artifactHairline, lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(MermaidCardPressStyle())
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contextMenu {
            menuItems
        } preview: {
            menuPreview
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(verbatim: accessibilityLabel))
        .accessibilityValue(Text(verbatim: metrics?.accDescr ?? ""))
        .accessibilityHint(Text(L10n.t("ios_mermaid_open_hint_a11y", "Opens the diagram viewer")))
        .accessibilityAction { open(source: false) }
        .accessibilityAction(named: Text(L10n.t("ios_mermaid_copy_source", "Copy source"))) { copySource() }
        .accessibilityAction(named: Text(L10n.t("ios_mermaid_save_image", "Save image"))) { saveImage() }
        .accessibilityAction(named: Text(L10n.t("ios_mermaid_share", "Share"))) { share() }
        .accessibilityAction(named: Text(L10n.t("ios_mermaid_view_source", "View source"))) { open(source: true) }
        .accessibilityIdentifier("mermaid-card")
    }

    private var accessibilityLabel: String {
        if image == nil, failure == nil { return L10n.t("ios_mermaid_loading_a11y", "Loading diagram") }
        let m = metrics ?? known
        return kind.accessibilityLabel(count: m?.count, accTitle: m?.accTitle)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: kind.symbol)
                .font(.system(size: 13 * min(captionScale, 1.6), weight: .medium))
                .foregroundStyle(Color.raftTextSecondary)
            Text(verbatim: kind.title)
                .font(.custom(RaftFont.semibold, size: 12, relativeTo: .caption))
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .foregroundStyle(Color.raftTextSecondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 13 * min(captionScale, 1.6)))
                .foregroundStyle(Color.raftTextTertiary)
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
    }

    @ViewBuilder private var diagramArea: some View {
        let fit = self.fit
        let height = fit?.displaySize.height ?? MermaidFit.estimatedHeight(source: source, maxHeight: maxHeight)
        ZStack(alignment: .top) {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: fit?.displaySize.width ?? image.size.width, height: fit?.displaySize.height ?? image.size.height)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: fit?.clipsRight == true ? .leading : .center)
                    .transition(.opacity)
                    .id(shownKey)
                    .accessibilityHidden(true)
            } else if showsSkeleton {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.raftSkeleton)
                    .frame(width: fit?.displaySize.width ?? innerWidth, height: height)
                    .frame(maxWidth: .infinity)
                    .transition(.opacity)
            }
        }
        .frame(height: height, alignment: .top)
        // `minWidth: 0`: the area takes the width offered, never its image's. Build 14 (b13
        // review, Pro Max): drawn before the card's width was known (no fit yet), a wide
        // diagram's natural width made the card 506pt on a 440pt screen, and that width, read
        // back as the card's, kept it there.
        .frame(minWidth: 0, maxWidth: .infinity)
        // Nothing of the image may spill past the diagram area (an overflowing stroke left a 1 px
        // seam just past the right fade).
        .clipped()
        // §21.5: right 40 pt fades into the card fill, above the diagram. The solid tail runs 2 pt
        // past the edge so pixel rounding can't leave an unfaded column.
        .overlay(alignment: .trailing) {
            if image != nil, fit?.clipsRight == true {
                HStack(spacing: 0) {
                    // Solid for the last 6 pt: a node stroke 1 pt from the edge showed through the
                    // ~97% end of a plain linear ramp as a faint 1 px line.
                    LinearGradient(stops: [.init(color: Color.raftCard.opacity(0), location: 0),
                                           .init(color: Color.raftCard, location: 0.85),
                                           .init(color: Color.raftCard, location: 1)],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: 40)
                    Color.raftCard.frame(width: 2)
                }
                .padding(.trailing, -2)
                .allowsHitTesting(false)
            }
        }
    }

    /// §21.6: top 56 pt of the cap fade, card fill 0% → 100% top to bottom, ease-in going up
    /// from the solid 46 pt base (opacity = 1 − (1 − t)²).
    private static let capFadeStops: [Gradient.Stop] = (0...8).map { i in
        let t = Double(i) / 8
        return .init(color: Color.raftCard.opacity(1 - (1 - t) * (1 - t)), location: t)
    }

    /// The card's height at `width` (its outer width): the header, the diagram area as fitted
    /// from the size cache (else the estimate) and its bottom (the wide band or 12).
    nonisolated static func cardHeight(
        source: String,
        fontSize: CGFloat,
        width: CGFloat,
        maxHeight: CGFloat,
        cache: MermaidMetricsCache = .shared
    ) -> CGFloat {
        let inner = max(0, width - 24)
        var area = MermaidFit.estimatedHeight(source: source, maxHeight: maxHeight)
        var band = false
        if inner > 0, let known = cache.metrics(for: MermaidKey(source: source, fontSize: fontSize, maxWidth: inner)) {
            let fit = MermaidFit.fit(size: CGSize(width: known.width, height: known.height), innerWidth: inner, maxHeight: maxHeight)
            area = fit.displaySize.height
            band = fit.clipsRight && !fit.clipsBottom
        }
        return 30 + 2 + area + (band ? 44 : 12)
    }

    private var wideBand: Bool {
        guard let fit else { return false }
        return fit.clipsRight && !fit.clipsBottom
    }

    /// §21.6: fade + "View full diagram".
    private var capsule: some View {
        ZStack {
            // Part of the card's button: a tap here is a tap on the card.
            Group {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 12, weight: .semibold))
                    Text(L10n.t("ios_mermaid_view_full", "View full diagram"))
                        .font(.custom(RaftFont.semibold, size: 13, relativeTo: .footnote))
                        .lineLimit(1)
                }
                .foregroundStyle(Color.raftTextPrimary)
                .padding(.leading, 12)
                .padding(.trailing, 14)
                .frame(height: 32)
                .background(Capsule().fill(Color.raftCard))
                .overlay(Capsule().strokeBorder(Color.raftInk, lineWidth: RaftLine.ink))
                .background(Capsule().fill(Color.raftDieCut).padding(-RaftLine.ink))
            }
            .accessibilityHidden(true)
        }
    }

    // MARK: Long press (§21.11)

    @ViewBuilder private var menuItems: some View {
        Button { copySource() } label: {
            Label(L10n.t("ios_mermaid_copy_source", "Copy source"), systemImage: "doc.on.doc")
        }
        Button { saveImage() } label: {
            Label(L10n.t("ios_mermaid_save_image", "Save image"), systemImage: "square.and.arrow.down")
        }
        Button { share() } label: {
            Label(L10n.t("ios_mermaid_share", "Share"), systemImage: "square.and.arrow.up")
        }
        Button { open(source: true) } label: {
            Label(L10n.t("ios_mermaid_view_source", "View source"), systemImage: "chevron.left.forwardslash.chevron.right")
        }
    }

    /// The diagram (the card's image) on raftCard, 16 padding, at most screen − 32 × 55% high.
    private var menuPreview: some View {
        let screen = MermaidRenderer.keyWindow?.bounds.size ?? CGSize(width: 402, height: 874)
        let maxSize = CGSize(width: screen.width - 32 - 32, height: screen.height * 0.55 - 32)
        let size = image?.size ?? CGSize(width: innerWidth, height: 120)
        let scale = min(1, maxSize.width / max(1, size.width), maxSize.height / max(1, size.height))
        return Group {
            if let image {
                Image(uiImage: image).resizable().interpolation(.high)
                    .frame(width: size.width * scale, height: size.height * scale)
            } else {
                Text(verbatim: kind.title).font(.headline)
            }
        }
        .padding(16)
        .background(Color.raftCard)
    }

    // MARK: Actions

    private func open(source showsSource: Bool) {
        viewer = MermaidViewerItem(
            source: source, key: key, kind: kind, info: info,
            metrics: metrics ?? known, placeholder: image, showsSource: showsSource
        )
    }

    private func copySource() {
        MermaidActions.copy(source)
        model?.showToast(.success(L10n.t("ios_mermaid_source_copied", "Source copied")))
    }

    private func saveImage() {
        let (source, key, kind, date) = (source, key, kind, info?.date)
        Task {
            let outcome = await MermaidActions.save(source: source, key: key, kind: kind, date: date)
            guard let text = MermaidActions.saveText(outcome) else { return }
            model?.showToast(outcome == .saved ? .success(text) : .failure(text))
        }
    }

    private func share() {
        let (source, key, kind, date) = (source, key, kind, info?.date)
        Task { await MermaidActions.share(source: source, key: key, kind: kind, date: date) }
    }

    // MARK: Loading (§21.7)

    private func load() async {
        guard innerWidth > 0 else { return }
        let key = self.key
        let request = MermaidRenderer.Request(source: source, key: key, appearance: appearance, maxHeight: maxHeight)
        if let known = MermaidRenderer.shared.cachedMetrics(key) {
            let fit = MermaidFit.fit(size: CGSize(width: known.width, height: known.height), innerWidth: innerWidth, maxHeight: maxHeight)
            if let hit = MermaidRenderer.shared.cachedImage(key, appearance, clipHeight: fit.displaySize.height) {
                metrics = known
                image = hit
                shownKey = taskKey
                return
            }
        }
        // The skeleton waits 0.3 s (§2.14), so a fast answer never flashes it.
        let skeleton = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled, image == nil { withAnimation(.easeOut(duration: 0.15)) { showsSkeleton = true } }
        }
        defer { skeleton.cancel() }
        let outcome = await MermaidRenderer.shared.render(request)
        guard !Task.isCancelled else { return }
        switch outcome {
        case .drawn(let value, let drawn):
            withAnimation(.easeInOut(duration: 0.15)) {
                metrics = value
                image = drawn
                shownKey = taskKey
                failure = nil
            }
        case .failed(let reason):
            failure = reason
        }
    }
}

/// §21.4: pressed, the whole card under ink 6% (white 6% in dark); no scaling.
private struct MermaidCardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay {
                if configuration.isPressed {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(light: Color.raftInk.opacity(0.06), dark: Color.white.opacity(0.06)))
                        .allowsHitTesting(false)
                }
            }
    }
}


/// Its child offered the width given and the height `height(width)` — the card's size never
/// taken from what it drew before.
struct MermaidCardHeightLayout: Layout {
    var height: @Sendable (CGFloat) -> CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        guard let width = proposal.width, width.isFinite, width > 0 else {
            return child.sizeThatFits(proposal)
        }
        return CGSize(width: width, height: ceil(height(width)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}
