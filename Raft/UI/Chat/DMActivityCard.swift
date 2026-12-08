import SwiftUI

/// VoiceOver focus targets shared between `DMHeaderBar` and `DMActivityCardOverlay` (§7).
enum DMCapsuleFocus: Hashable {
    case capsule
    case cardHeader
}

/// Isolated observable box holding the DM capsule's `UIWindow` frame so updating it never
/// invalidates `ChatView.body` or the message list; only `DMActivityCardOverlay` reads it while
/// expanded.
@MainActor @Observable
final class DMActivityAnchor {
    private(set) var capsuleFrame: CGRect = .zero

    func updateCapsuleFrame(_ frame: CGRect) {
        guard frame != capsuleFrame else { return }
        capsuleFrame = frame
    }

    func invalidate() {
        guard capsuleFrame != .zero else { return }
        capsuleFrame = .zero
    }
}

/// Measures a SwiftUI view's frame in true `UIWindow` coordinates (`convert(bounds, to: window)`).
///
/// On iOS 26/27, `.safeAreaBar(edge: .top)` hosts its content in a separate container whose
/// SwiftUI `.frame(in: .global)` is relative to the bar container rather than the `UIWindow`.
/// Measuring both the DM capsule and `DMActivityCardOverlay` through `UIWindow` guarantees both
/// rectangles share the exact same coordinate space across horizontal bars (`.safeAreaBar`) and
/// vertical bars (`.topTitleOverlay`).
struct WindowFrameReader: ViewModifier {
    let enabled: Bool
    let measureTrigger: AnyHashable
    let onChange: (CGRect) -> Void

    static func rounded(_ raw: CGRect) -> CGRect {
        CGRect(
            x: (raw.origin.x * 2).rounded() / 2,
            y: (raw.origin.y * 2).rounded() / 2,
            width: (raw.size.width * 2).rounded() / 2,
            height: (raw.size.height * 2).rounded() / 2
        )
    }

    /// Returns a normalized window frame if measurement is valid and settled, or `nil` when empty,
    /// mid-navigation transition, or horizontally displaced off-screen (e.g. interactive swipe-back).
    static func measuredFrame(
        raw: CGRect,
        windowBounds: CGRect,
        isInTransition: Bool
    ) -> CGRect? {
        guard !isInTransition, raw.width > 0, raw.height > 0 else { return nil }
        guard !BarInsetsCalculator.isHorizontallyDisplaced(inWindow: raw, windowBounds: windowBounds) else {
            return nil
        }
        return rounded(raw)
    }

    func body(content: Content) -> some View {
        // Keep `content` outside the `if enabled` branch so toggling measurement on/off preserves
        // `content`'s structural identity and animations (chevron rotation, dot pulse, card spring).
        content.background {
            if enabled {
                WindowFrameReaderBridge(
                    measureTrigger: measureTrigger,
                    onChange: onChange
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

private struct WindowFrameReaderBridge: View {
    let measureTrigger: AnyHashable
    let onChange: (CGRect) -> Void

    @State private var swiftUIFrame: CGRect = .zero

    var body: some View {
        WindowFrameReaderView(
            swiftUIFrame: swiftUIFrame,
            measureTrigger: measureTrigger,
            onChange: onChange
        )
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { swiftUIFrame = $0 }
    }
}

extension View {
    func onWindowFrameChange(
        enabled: Bool = true,
        trigger: AnyHashable = 0,
        perform action: @escaping (CGRect) -> Void
    ) -> some View {
        modifier(WindowFrameReader(enabled: enabled, measureTrigger: trigger, onChange: action))
    }
}

private struct WindowFrameReaderView: UIViewRepresentable {
    let swiftUIFrame: CGRect
    let measureTrigger: AnyHashable
    let onChange: (CGRect) -> Void

    func makeUIView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.onChange = onChange
        return view
    }

    func updateUIView(_ view: ReaderView, context: Context) {
        view.onChange = onChange
        view.scheduleMeasure()
    }

    final class ReaderView: UIView {
        var onChange: ((CGRect) -> Void)?
        private var lastReported: CGRect = .zero
        private weak var observedCoordinator: AnyObject?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            scheduleMeasure()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            scheduleMeasure()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            measure()
            DispatchQueue.main.async { [weak self] in self?.measure() }
        }

        func scheduleMeasure() {
            measure()
            DispatchQueue.main.async { [weak self] in self?.measure() }
        }

        private func observeTransition(_ coordinator: UIViewControllerTransitionCoordinator) {
            guard observedCoordinator !== coordinator else { return }
            observedCoordinator = coordinator
            coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.observedCoordinator = nil
                    self.scheduleMeasure()
                }
            }
        }

        private func measure() {
            guard let window, bounds.width > 0, bounds.height > 0 else { return }
            if let coordinator = activeTransitionCoordinator {
                observeTransition(coordinator)
                return
            }
            let raw = convert(bounds, to: window)
            guard let rounded = WindowFrameReader.measuredFrame(
                raw: raw,
                windowBounds: window.bounds,
                isInTransition: false
            ) else { return }
            guard rounded != lastReported else { return }
            lastReported = rounded
            let callback = onChange
            DispatchQueue.main.async {
                callback?(rounded)
            }
        }
    }
}

/// Full-page overlay that hosts the transparent dismiss layer (strictly below the top bar so
/// back and trailing toolbar buttons are never blocked) and the floating Liquid Glass recent-steps
/// card anchored 6pt below the capsule.
struct DMActivityCardOverlay: View {
    let tracker: DMActivityTracker
    /// Isolated capsule frame anchor in `UIWindow` coordinates; only read while expanded.
    let anchor: DMActivityAnchor
    let onDismiss: () -> Void
    let onOpenAgentDetail: () -> Void
    var focus: AccessibilityFocusState<DMCapsuleFocus?>.Binding

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Overlay ZStack frame in `UIWindow` coordinates so `(0, 0)` of `.offset(x:, y:)` aligns
    /// exactly with `overlayFrame.origin`.
    @State private var overlayFrame: CGRect = .zero
    @State private var allowFallback = false

    private var isPresented: Bool {
        tracker.isExpanded && tracker.canExpand
    }

    var body: some View {
        GeometryReader { proxy in
            // Only observe `anchor.capsuleFrame` while presented so collapsed state never tracks it.
            let capsuleFrame = isPresented ? anchor.capsuleFrame : .zero
            let hasMeasured = capsuleFrame.height > 0 && overlayFrame.height > 0
            let showsCard = isPresented && (hasMeasured || allowFallback)

            ZStack(alignment: .topLeading) {
                if showsCard {
                    let safeWidth = max(0, proxy.size.width - proxy.safeAreaInsets.leading - proxy.safeAreaInsets.trailing)
                    let cardWidth = min(282, max(200, safeWidth - 32))
                    let topAnchorY: CGFloat = {
                        if capsuleFrame.height > 0, overlayFrame.height > 0 {
                            return max(0, capsuleFrame.maxY - overlayFrame.minY)
                        }
                        return proxy.safeAreaInsets.top + DMHeaderBar.avatarTop + 44 - DMHeaderBar.capsuleOverlap + 44
                    }()
                    let centerX: CGFloat = {
                        if capsuleFrame.width > 0, overlayFrame.width > 0 {
                            let raw = capsuleFrame.midX - overlayFrame.minX
                            let minCenter = proxy.safeAreaInsets.leading + 16 + cardWidth / 2
                            let maxCenter = proxy.size.width - proxy.safeAreaInsets.trailing - 16 - cardWidth / 2
                            if minCenter <= maxCenter {
                                return min(max(raw, minCenter), maxCenter)
                            }
                        }
                        return proxy.size.width / 2
                    }()

                    // Transparent dismiss backdrop starting strictly below `topAnchorY` (the
                    // capsule's bottom edge) so top-left Back, top-right ⋯/ⓘ, the 44pt avatar,
                    // and the capsule itself stay completely unobstructed (§3).
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { onDismiss() }
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 6).onChanged { _ in onDismiss() }
                        )
                        .accessibilityHidden(true)
                        .accessibilityIdentifier("dm-activity-dismiss-backdrop")
                        .padding(.top, topAnchorY)

                    DMActivityCardView(
                        tracker: tracker,
                        width: cardWidth,
                        onOpenAgentDetail: onOpenAgentDetail,
                        focus: focus
                    )
                    .offset(x: centerX - cardWidth / 2, y: topAnchorY + 6)
                    .transition(cardTransition)
                    .zIndex(1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onWindowFrameChange(enabled: isPresented, trigger: isPresented) { overlayFrame = $0 }
            .onChange(of: proxy.size) { _, _ in
                if !isPresented {
                    anchor.invalidate()
                    overlayFrame = .zero
                }
            }
            .animation(cardAnimation, value: showsCard)
        }
        .ignoresSafeArea()
        .allowsHitTesting(isPresented)
        .task(id: isPresented) {
            guard isPresented else {
                allowFallback = false
                return
            }
            // WindowFrameReader measures within the same frame (<1ms); keep a short fallback so
            // windowless hosts can still render the card.
            try? await Task.sleep(for: .milliseconds(50))
            if !Task.isCancelled {
                allowFallback = true
            }
        }
        .onChange(of: isPresented) { wasPresented, nowPresented in
            if nowPresented && !wasPresented {
                DispatchQueue.main.async {
                    focus.wrappedValue = .cardHeader
                }
            } else if !nowPresented && wasPresented {
                DispatchQueue.main.async {
                    focus.wrappedValue = .capsule
                }
            }
        }
    }

    private var cardTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .scale(scale: 0.94, anchor: .top)
                .combined(with: .offset(y: -8))
                .combined(with: .opacity),
            removal: .scale(scale: 0.94, anchor: .top)
                .combined(with: .offset(y: -8))
                .combined(with: .opacity)
        )
    }

    private var cardAnimation: Animation {
        reduceMotion
            ? .easeInOut(duration: 0.16)
            : .spring(response: 0.32, dampingFraction: 0.84)
    }
}

/// Floating Liquid Glass card showing up to 6 local in-memory steps for the current DM Agent run (§5).
struct DMActivityCardView: View {
    let tracker: DMActivityTracker
    let width: CGFloat
    let onOpenAgentDetail: () -> Void
    var focus: AccessibilityFocusState<DMCapsuleFocus?>.Binding

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private let cornerRadius: CGFloat = 22

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        VStack(spacing: 0) {
            header
            timelineSection
            Rectangle()
                .fill(Color.raftHairline)
                .frame(height: 0.5)
            footerButton
        }
        .frame(width: width)
        .clipShape(shape)
        .background(cardFill, in: shape)
        .background(.ultraThinMaterial, in: shape)
        .raftGlass(shape, interactive: false)
        .overlay(shape.stroke(cardStroke, lineWidth: 0.5))
        .shadow(
            color: colorScheme == .dark ? Color.black.opacity(0.45) : Color.raftInk.opacity(0.11),
            radius: colorScheme == .dark ? 17 : 14,
            x: 0,
            y: colorScheme == .dark ? 12 : 8
        )
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dm-activity-card")
    }

    private var cardFill: Color {
        if reduceTransparency {
            return colorScheme == .dark ? Color(hex: 0x242422) : Color.white
        }
        return colorScheme == .dark
            ? Color(hex: 0x242422, alpha: 0.86)
            : Color.white.opacity(0.84)
    }

    private var cardStroke: Color {
        colorScheme == .dark
            ? Color(hex: 0xFAFAF7, alpha: 0.14)
            : Color.raftInk.opacity(0.09)
    }

    // MARK: 1. Header

    private var header: some View {
        HStack(spacing: 8) {
            Text(L10n.t("ios_dm_activity_card_title", "This run"))
                .raftFont(.grotesk(RaftFont.semibold, 12, relativeTo: .caption))
                .foregroundStyle(Color.raftTextTertiary)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused(focus, equals: .cardHeader)
                .accessibilityIdentifier("dm-activity-card-title")
            Spacer(minLength: 8)
            statusBadge
        }
        .padding(.top, 12)
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    private var statusBadge: some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(statusDotColor)
                .overlay(
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .strokeBorder(Color.raftInk, lineWidth: 1)
                )
                .frame(width: 6, height: 6)
            Text(verbatim: statusBadgeText)
                .raftFont(.monoSmall)
                .monospacedDigit()
                .foregroundStyle(tracker.phase == .error ? Color.raftDanger : Color.raftTextSecondary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("dm-activity-card-badge")
    }

    private var statusDotColor: Color {
        switch tracker.phase {
        case .working: .raftYellow
        case .doneOpen: .raftLime
        case .error: .raftRed
        case .idle: .raftLime
        }
    }

    private var statusBadgeText: String {
        switch tracker.phase {
        case .working:
            return L10n.t("ios_dm_activity_status_running", "In progress")
        case .doneOpen:
            return DMActivityFormat.doneBadge(stepCount: max(tracker.totalStepCount, tracker.steps.count))
        case .error:
            return L10n.t("ios_dm_activity_status_interrupted", "Interrupted")
        case .idle:
            return ""
        }
    }

    // MARK: 2. Steps Timeline

    @ViewBuilder
    private var timelineSection: some View {
        if tracker.phase == .working {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                stepsList(now: context.date)
            }
        } else {
            stepsList(now: tracker.now())
        }
    }

    private func stepsList(now: Date) -> some View {
        let visibleSteps = Array(tracker.steps.prefix(DMActivityTracker.maxSteps))
        return VStack(spacing: 0) {
            ForEach(Array(visibleSteps.enumerated()), id: \.element.id) { index, step in
                DMActivityStepRow(
                    step: step,
                    isTop: index == 0,
                    isLast: index == visibleSteps.count - 1,
                    phase: tracker.phase,
                    now: now
                )
            }
        }
        .padding(.top, 2)
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    // MARK: 3. Footer Button

    private var footerButton: some View {
        Button(action: onOpenAgentDetail) {
            HStack(spacing: 8) {
                Image(systemName: "person.crop.square")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.raftTextPrimary)
                Text(L10n.t("ios_dm_activity_view_agent_detail", "View Agent details"))
                    .raftFont(.grotesk(RaftFont.medium, 14, relativeTo: .subheadline))
                    .foregroundStyle(Color.raftTextPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.raftTextTertiary)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(DMActivityFooterButtonStyle())
        .accessibilityIdentifier("dm-activity-footer-detail")
    }
}

// MARK: - Timeline Step Row

private struct DMActivityStepRow: View {
    let step: DMActivityStep
    let isTop: Bool
    let isLast: Bool
    let phase: DMActivityPhase
    let now: Date

    private enum TileStyle {
        case active
        case doneTop
        case errorTop
        case history
    }

    private var tileStyle: TileStyle {
        guard isTop else { return .history }
        switch phase {
        case .working: return .active
        case .doneOpen: return .doneTop
        case .error: return step.isError ? .errorTop : .history
        case .idle: return .history
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            // Left 22pt rail column: 22x22 sticker tile + 1.5pt vertical rail (hidden on last row)
            VStack(spacing: 0) {
                iconTile
                if !isLast {
                    Rectangle()
                        .fill(Color.raftDivider)
                        .frame(width: 1.5)
                        .frame(minHeight: 8, maxHeight: .infinity)
                        .padding(.vertical, 2)
                }
            }
            .frame(width: 22)

            // Right label + monospaced time
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: labelText)
                    .raftFont(labelFont)
                    .foregroundStyle(labelColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Text(verbatim: timeText)
                    .raftFont(.monoSmall)
                    .monospacedDigit()
                    .foregroundStyle(Color.raftTextTertiary)
                    .lineLimit(1)
            }
            .padding(.top, 2)
            .padding(.bottom, isLast ? 2 : 11)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private var iconTile: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let w = RaftLine.ink
        return ZStack {
            if let stroke = tileStroke {
                shape.inset(by: w / 2).fill(tileBackground)
                shape.strokeBorder(stroke, lineWidth: w)
            } else {
                shape.fill(tileBackground)
            }
            Image(systemName: tileSymbol)
                .font(.system(size: 12, weight: tileStyle == .doneTop ? .semibold : .medium))
                .foregroundStyle(tileIconColor)
        }
        .frame(width: 22, height: 22)
    }

    private var tileBackground: Color {
        switch tileStyle {
        case .active: .raftHighlight
        case .doneTop: Color.raftLime.opacity(0.26)
        case .errorTop: .raftDangerBg
        case .history: .raftFill
        }
    }

    private var tileStroke: Color? {
        switch tileStyle {
        case .active: .raftActivityActiveStroke
        case .doneTop: .raftActivityDoneStroke
        case .errorTop: .raftRed
        case .history: nil
        }
    }

    private var tileSymbol: String {
        switch tileStyle {
        case .doneTop: "checkmark"
        case .errorTop: "exclamationmark.triangle"
        case .active, .history: step.symbol
        }
    }

    private var tileIconColor: Color {
        switch tileStyle {
        case .active: .raftActivityActiveStroke
        case .doneTop: .raftActivityDoneStroke
        case .errorTop: .raftDanger
        case .history: .raftTextSecondary
        }
    }

    private var labelText: String {
        switch tileStyle {
        case .active: step.activeLabel
        case .errorTop: step.activeLabel
        case .doneTop, .history: step.completedLabel
        }
    }

    private var labelFont: RaftFont {
        switch tileStyle {
        case .active, .doneTop, .errorTop:
            return .grotesk(RaftFont.semibold, 14, relativeTo: .subheadline)
        case .history:
            return .grotesk(RaftFont.regular, 14, relativeTo: .subheadline)
        }
    }

    private var labelColor: Color {
        switch tileStyle {
        case .errorTop: .raftDanger
        case .active, .doneTop: .raftTextPrimary
        case .history: .raftTextSecondary
        }
    }

    private var timeText: String {
        switch tileStyle {
        case .active:
            return DMActivityFormat.elapsed(from: step.startedAt, to: now)
        case .doneTop, .errorTop:
            return DMActivityFormat.justNow
        case .history:
            return DMActivityFormat.relative(from: step.endedAt ?? step.startedAt, to: now)
        }
    }
}

private struct DMActivityFooterButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color.raftRowPress : Color.clear)
    }
}
