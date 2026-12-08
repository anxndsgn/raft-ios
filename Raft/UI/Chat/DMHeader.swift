import SwiftUI

// MARK: 33a / 33b DM header: big avatar + name capsule

/// The top of a DM's content (33a): the peer's 44pt avatar with a glass name capsule pressed
/// into its bottom edge, the "Claude Code" line inside the capsule. Back and ⓘ stay in the
/// system navigation bar (which on Duo folded / unfolded landscape turns into the trailing
/// vertical bar); this block is shown in `.safeAreaBar(edge: .top)` under that bar, so messages
/// scroll under it.
///
/// Layout, from the block's top: avatar 6–50 (its centre at 28, level with the centres of the
/// bar's round buttons); the capsule from 40 (it covers the avatar's last 10pt), the name over
/// the caption inside it (build 9: the caption sat under the capsule, loose over the messages),
/// ~40–84 at the standard size.
///
/// With a horizontal navigation bar (iPhone, Duo unfolded portrait) the block moves up into the
/// bar's row, its top at the safe-area top (avatar centre at safe-area top + 28, level with back
/// and ⓘ), only as wide as the capsule, so the system's back and ⓘ stay clear. With the vertical bar (Duo folded and unfolded landscape: no top inset) it is
/// at least 8 below the screen's top (`minimumTop`). The short one-line version for low windows
/// (矮版) is not built yet: low windows get this one too. Left and right it is
/// centred in the corner-adapted safe area (`BarInsetsReader`), so neither the side safe area (the
/// Duo's status column with the vertical bar) nor a rounded display corner reaches it. The block
/// has no background or fade of its own (XIN 5497): only the system's soft scroll edge
/// (`.scrollEdgeEffectStyle(.soft, for: .top)` on the message list) fades messages under it,
/// and it ends at the caption's bottom, the block's bottom; the list's top inset follows the
/// block's real height.
struct DMHeaderBar: View {
    let peer: Persona
    /// "Ruby", or "XIN (you)" for a DM with yourself.
    let name: String
    /// "Claude Code" (agents: the runtime only, presence is the dot by the name), "Online" /
    /// "Away" (people).
    let subtitle: String?
    /// The DM info page (the same as the toolbar's ⓘ). `nil` while there is no such page (§10-2:
    /// entries without a target are hidden): then the avatar and capsule are not a button.
    var info: (() -> Void)?
    /// A DM with an agent (§16.15): the avatar and capsule open the agent's page instead; ⓘ stays
    /// the DM info page.
    var agentDetail: (() -> Void)?
    /// Held down through the bar's clear button over the avatar (`ChatView`).
    var pressed = false
    /// Live local activity tracker for an Agent DM (nil for human DMs).
    var activity: DMActivityTracker? = nil
    /// Reports the capsule's `UIWindow` frame so `DMActivityCardOverlay` anchors 6pt below it.
    var onCapsuleFrame: ((CGRect) -> Void)? = nil
    /// Shared VoiceOver focus binding so closing the card returns focus to the capsule (§7).
    var accessibilityFocus: AccessibilityFocusState<DMCapsuleFocus?>.Binding? = nil
    /// When true, renders only the interactive avatar + capsule for `TopTitleBlock` / `topTitleOverlay`.
    var asOverlay = false
    /// When false (e.g. hidden sizing placeholder inside `TopTitleBlock`), suppresses `onCapsuleFrame`.
    var reportsCapsuleFrame = true

    static let height: CGFloat = 86
    /// The avatar's top in the block: its centre 28 below the block's top, as the bar buttons'.
    static let avatarTop: CGFloat = 6
    /// The least space between the window's safe-area top and the bar.
    static let minimumTop: CGFloat = 8
    static let capsuleMinWidth: CGFloat = 112
    static let capsuleMaxWidth: CGFloat = 214
    /// 214 - 14*2 horizontal padding = 186pt max content width (§2).
    static let capsuleContentMaxWidth: CGFloat = 186

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var insets = BarInsets()
    /// The block's origin in the window (before its top padding), from SwiftUI's layout. The
    /// reader's UIView is not laid out again when only its position changes, so its `originY`
    /// went stale when the bar's top inset changed in a scroll (Duo folded: 82 → 24) and the
    /// block was pushed up off the screen.
    @State private var origin: CGFloat?
    @State private var transitionProbe = NavigationTransitionProbe()

    /// Moves the block to where the avatar's top belongs, from where SwiftUI put it. Under a
    /// horizontal navigation bar it goes up into the bar's row (avatar top = the bar's top, the
    /// status bar's bottom, between the system's back and ⓘ); with the vertical bar (no top inset) it
    /// goes down to `minimumTop`. The origin is measured before this padding, so it never feeds back.
    private func top(verticalBar: Bool) -> CGFloat {
        let wanted: CGFloat
        if !verticalBar, let barTop = insets.navigationBarTop {
            // Horizontal bar: the block's top in the bar's row, the avatar level with back and ⓘ.
            wanted = barTop
        } else {
            wanted = insets.windowTop < Self.minimumTop ? Self.minimumTop : insets.windowTop
        }
        return wanted - (origin ?? insets.originY)
    }

    var body: some View {
        if asOverlay {
            identityContent(reportCapsuleFrame: reportsCapsuleFrame)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        } else {
            VerticalBarReader { vertical in block(top: top(verticalBar: vertical)) }
        }
    }

    private func block(top: CGFloat) -> some View {
        Group {
            identityContent(reportCapsuleFrame: reportsCapsuleFrame)
            // Capsule and caption grow with Dynamic Type up to XXXL (大字号补充 A.5).
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .padding(.top, Self.avatarTop)
            // Centred in the safe area.
            .padding(.leading, 16 + insets.leading)
            .padding(.trailing, 16 + insets.trailing)
        }
        .frame(maxWidth: .infinity, minHeight: Self.height, alignment: .top)
        .padding(.top, top)
        // The padding grows the block from its origin, so this never feeds back.
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY.rounded() } action: { next in
            transitionProbe.onOriginChanged = { origin = $0 }
            transitionProbe.receiveBarOrigin(next) { origin = $0 }
        }
        .background(alignment: .top) {
            // The block's origin and its avatar band, full width: where the insets are measured.
            BarInsetsReader(transitionProbe: transitionProbe) { insets = $0 }
                .frame(height: max(Self.avatarTop + 44 + top, 1))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .ignoresSafeArea(.container, edges: .horizontal)
    }

    // MARK: Avatar + capsule

    private var isAgentDM: Bool { peer.kind == .agent }
    private var isExpanded: Bool { activity?.isExpanded == true && activity?.canExpand == true }
    private var canExpandCapsule: Bool { activity?.canExpand == true }

    @ViewBuilder private func identityContent(reportCapsuleFrame: Bool) -> some View {
        if isAgentDM {
            splitAgentIdentity(reportCapsuleFrame: reportCapsuleFrame)
        } else if let action = info {
            Button(action: action) { avatarAndCapsule(interactive: true).opacity(pressed ? 0.6 : 1) }
                .buttonStyle(PressDimButtonStyle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: humanAccessibilityName))
                .accessibilityHint(Text(L10n.t("ios_dm_header_hint", "Shows conversation details")))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("dm-header")
        } else {
            avatarAndCapsule(interactive: false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: humanAccessibilityName))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("dm-header")
        }
    }

    /// Agent DM split hit targets (§3):
    /// - 44pt pixel avatar ALWAYS opens Agent detail (collapsing card if open).
    /// - Glass capsule toggles the floating recent-steps card when working/error/done-open
    ///   (non-guest), or opens Agent detail when idle or guest fallback.
    private func splitAgentIdentity(reportCapsuleFrame: Bool) -> some View {
        VStack(spacing: -Self.capsuleOverlap) {
            agentAvatarControl
            agentCapsuleControl(reportCapsuleFrame: reportCapsuleFrame)
                .zIndex(1)
        }
        .fixedSize()
    }

    @ViewBuilder private var agentAvatarControl: some View {
        if let openDetail = agentDetail {
            Button {
                activity?.collapse()
                openDetail()
            } label: {
                AvatarView(persona: peer, size: .header)
                    .opacity(pressed ? 0.6 : 1)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressDimButtonStyle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: L10n.f("ios_dm_activity_avatar_a11y", "%1$@, open details", name)))
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("dm-header-avatar")
        } else {
            AvatarView(persona: peer, size: .header)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private func agentCapsuleControl(reportCapsuleFrame: Bool) -> some View {
        let interactive = canExpandCapsule || agentDetail != nil
        let frameTrigger = "\(isExpanded)|\(row2TransitionKey)|\(insets.navigationBarTop ?? -1)|\(insets.windowTop)|\(origin ?? -1)"
        if interactive {
            Button {
                if let activity, activity.canExpand {
                    activity.toggleExpanded()
                } else {
                    activity?.collapse()
                    agentDetail?()
                }
            } label: {
                capsule(interactive: true)
            }
            .buttonStyle(PressDimButtonStyle())
            .onWindowFrameChange(enabled: reportCapsuleFrame && isExpanded, trigger: frameTrigger) {
                onCapsuleFrame?($0)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: agentCapsuleAccessibilityLabel))
            .accessibilityHint(Text(verbatim: agentCapsuleAccessibilityHint))
            .accessibilityValue(Text(verbatim: agentCapsuleAccessibilityValue))
            .accessibilityAddTraits([.isButton, .isHeader])
            .accessibilityIdentifier("dm-header-capsule")
            .modifier(OptionalDMCapsuleFocus(focus: accessibilityFocus, target: .capsule))
        } else {
            capsule(interactive: false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: agentCapsuleAccessibilityLabel))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("dm-header-capsule")
        }
    }

    /// "Ruby, online".
    private var humanAccessibilityName: String {
        [name, peer.presence?.label].compactMap { $0 }.joined(separator: ", ")
    }

    private var agentCapsuleAccessibilityLabel: String {
        guard let activity else { return humanAccessibilityName }
        if activity.isGuest {
            let statusWord = activity.phase == .working
                ? L10n.t("ios_presence_busy", "Working")
                : (peer.presence?.label ?? L10n.t("member_label_connected", "Online"))
            return L10n.f("ios_dm_activity_capsule_status_a11y", "%1$@, %2$@", name, statusWord)
        }
        switch activity.phase {
        case .working:
            let phrase = DMActivityMapper.stripTrailingEllipsis(
                activity.displayedStep?.activeLabel ?? L10n.t("ios_dm_activity_working_active", "Working…")
            )
            return L10n.f("ios_dm_activity_capsule_working_a11y", "%1$@, %2$@", name, phrase)
        case .doneOpen:
            return L10n.f("ios_dm_activity_capsule_done_a11y", "%1$@, done", name)
        case .error:
            return L10n.f("ios_dm_activity_capsule_error_a11y", "%1$@, error", name)
        case .idle:
            let statusWord = peer.presence?.label ?? L10n.t("member_label_connected", "Online")
            return L10n.f("ios_dm_activity_capsule_status_a11y", "%1$@, %2$@", name, statusWord)
        }
    }

    private var agentCapsuleAccessibilityHint: String {
        if canExpandCapsule {
            return L10n.t("ios_dm_activity_capsule_expand_hint", "Tap to toggle recent steps")
        }
        return L10n.t("ios_agent_open_details_hint", "Opens agent details")
    }

    private var agentCapsuleAccessibilityValue: String {
        guard canExpandCapsule else { return "" }
        return isExpanded
            ? L10n.t("ios_dm_activity_expanded", "Expanded")
            : L10n.t("ios_dm_activity_collapsed", "Collapsed")
    }

    /// The capsule pressed into the avatar's bottom edge, covering its last 10pt (human DM).
    private func avatarAndCapsule(interactive: Bool) -> some View {
        VStack(spacing: -Self.capsuleOverlap) {
            AvatarView(persona: peer, size: .header)
            capsule(interactive: interactive)
        }
        .contentShape(Rectangle())
    }

    static let capsuleOverlap: CGFloat = 10

    private var dotColor: Color? {
        if let activity {
            switch activity.phase {
            case .working: return .raftYellow
            case .doneOpen: return .raftLime
            case .error: return .raftRed
            case .idle:
                guard let presence = peer.presence else { return nil }
                return presence == .error ? .raftRed : presence.color
            }
        }
        guard let presence = peer.presence else { return nil }
        return presence == .error && isAgentDM ? .raftRed : presence.color
    }

    private var dotIsBreathing: Bool {
        if let activity { return activity.phase == .working }
        return peer.presence == .busy
    }

    private var capsuleBorderColor: Color {
        if colorScheme == .dark {
            return Color(hex: 0xFAFAF7, alpha: isExpanded ? 0.22 : 0.14)
        }
        return Color.raftInk.opacity(isExpanded ? 0.16 : 0.08)
    }

    private var showsRow2: Bool {
        if let activity, activity.phase != .idle { return true }
        return subtitle?.isEmpty == false
    }

    private var row2TransitionKey: String {
        guard let activity else { return "idle:\(subtitle ?? "")" }
        switch activity.phase {
        case .idle:
            return "idle:\(subtitle ?? "")"
        case .working:
            if activity.isGuest { return "guest:working" }
            let step = activity.displayedStep
            return "working:\(step?.id.uuidString ?? "fallback"):\(step?.activeLabel ?? "")"
        case .doneOpen:
            return "doneOpen"
        case .error:
            return "error"
        }
    }

    private var showsChevron: Bool {
        guard let activity, !activity.isGuest else { return false }
        switch activity.phase {
        case .working, .doneOpen:
            return activity.canExpand
        case .error:
            return activity.canExpand
        case .idle:
            return false
        }
    }

    /// The name over the subtitle / live activity row in one glass capsule (§2).
    private func capsule(interactive: Bool) -> some View {
        VStack(spacing: 1) {
            HStack(spacing: 6) {
                if let dotColor {
                    DMStatusDot(color: dotColor, isBreathing: dotIsBreathing)
                }
                CappedWidth(max: Self.capsuleContentMaxWidth - 14) {
                    Text(verbatim: name)
                        .raftFont(.segment)
                        .foregroundStyle(Color.raftTextPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            if showsRow2 {
                row2Slot
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 5)
        .padding(.bottom, 6)
        .frame(minWidth: isAgentDM ? Self.capsuleMinWidth : nil, minHeight: 26)
        .frame(maxWidth: Self.capsuleMaxWidth)
        // As `GlassTitle`: the thin material under the glass blurs the messages behind it.
        .background(.ultraThinMaterial, in: Capsule())
        .raftGlass(Capsule(), interactive: interactive)
        .overlay(Capsule().stroke(capsuleBorderColor, lineWidth: 0.5).padding(-0.25))
        .animation(
            reduceMotion
                ? .easeInOut(duration: 0.16)
                : .spring(response: 0.28, dampingFraction: 0.88),
            value: row2TransitionKey
        )
    }

    private var row2Slot: some View {
        CappedWidth(max: Self.capsuleContentMaxWidth) {
            HStack(spacing: 4) {
                ZStack {
                    row2Content
                        .id(row2TransitionKey)
                        .transition(row2Transition)
                }
                .frame(height: 16)
                .clipped()

                if showsChevron {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color.raftTextTertiary)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .animation(
                            reduceMotion
                                ? .easeInOut(duration: 0.16)
                                : .spring(response: 0.28, dampingFraction: 0.85),
                            value: isExpanded
                        )
                }
            }
            .frame(height: 16)
        }
    }

    private var row2Transition: AnyTransition {
        if reduceMotion {
            return .opacity.animation(.easeInOut(duration: 0.16))
        }
        return .asymmetric(
            insertion: .offset(y: 6)
                .combined(with: .opacity)
                .animation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.22)),
            removal: .offset(y: -6)
                .combined(with: .opacity)
                .animation(.easeOut(duration: 0.17))
        )
    }

    @ViewBuilder private var row2Content: some View {
        if let activity, activity.phase != .idle {
            switch activity.phase {
            case .working:
                if activity.isGuest {
                    HStack(spacing: 4) {
                        DMGuestBreathingDots()
                        Text(L10n.t("ios_dm_activity_working_active", "Working…"))
                            .raftStyle(.grotesk(RaftFont.regular, 12, relativeTo: .caption))
                            .foregroundStyle(Color.raftTextSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                } else {
                    let symbol = activity.displayedStep?.symbol ?? "sparkles"
                    let label = activity.displayedStep?.activeLabel ?? L10n.t("ios_dm_activity_working_active", "Working…")
                    HStack(spacing: 4) {
                        Image(systemName: symbol)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.raftTextSecondary)
                        Text(verbatim: label)
                            .raftStyle(.grotesk(RaftFont.regular, 12, relativeTo: .caption))
                            .foregroundStyle(Color.raftTextSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            case .doneOpen:
                HStack(spacing: 4) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.raftTextSecondary)
                    Text(L10n.t("ios_dm_activity_done", "Done"))
                        .raftStyle(.grotesk(RaftFont.regular, 12, relativeTo: .caption))
                        .foregroundStyle(Color.raftTextSecondary)
                        .lineLimit(1)
                }
            case .error:
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.raftDanger)
                    Text(L10n.t("ios_dm_activity_error", "Error"))
                        .raftStyle(.grotesk(RaftFont.medium, 12, relativeTo: .caption))
                        .foregroundStyle(Color.raftDanger)
                        .lineLimit(1)
                }
            case .idle:
                EmptyView()
            }
        } else if let subtitle, !subtitle.isEmpty {
            Text(verbatim: subtitle)
                .raftStyle(.grotesk(RaftFont.regular, 12, relativeTo: .caption))
                .foregroundStyle(Color.raftTextSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

}

// MARK: - Status Dot & Guest Breathing Dots (§2)

private struct DMStatusDot: View {
    let color: Color
    let isBreathing: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    private var shouldAnimate: Bool { isBreathing && !reduceMotion }

    var body: some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(color)
            .overlay(
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .strokeBorder(Color.raftInk, lineWidth: 1)
            )
            .frame(width: 8, height: 8)
            .scaleEffect(shouldAnimate && pulse ? 1.16 : 1.0)
            .opacity(shouldAnimate && pulse ? 0.72 : 1.0)
            .onAppear { syncPulse() }
            .onChange(of: shouldAnimate) { _, _ in syncPulse() }
    }

    private func syncPulse() {
        if shouldAnimate {
            pulse = false
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) {
                pulse = true
            }
        } else {
            withAnimation(.default) {
                pulse = false
            }
        }
    }
}

/// Guest degraded working indicator: three 3×3pt rounded squares (cornerRadius 1, spacing 2.5pt)
/// with staggered breathing pulse; static when Reduce Motion is enabled (§2).
private struct DMGuestBreathingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            HStack(spacing: 2.5) {
                ForEach(0..<3, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(Color.raftTextSecondary)
                        .frame(width: 3, height: 3)
                }
            }
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                HStack(spacing: 2.5) {
                    ForEach(0..<3, id: \.self) { index in
                        let phase = (t / 1.4 - Double(index) * 0.16) * 2 * .pi
                        let wave = (sin(phase) + 1) / 2
                        RoundedRectangle(cornerRadius: 1, style: .continuous)
                            .fill(Color.raftTextSecondary)
                            .frame(width: 3, height: 3)
                            .opacity(0.38 + 0.62 * wave)
                            .scaleEffect(0.85 + 0.2 * wave)
                    }
                }
            }
        }
    }
}

private struct OptionalDMCapsuleFocus: ViewModifier {
    var focus: AccessibilityFocusState<DMCapsuleFocus?>.Binding?
    let target: DMCapsuleFocus

    @ViewBuilder func body(content: Content) -> some View {
        if let focus {
            content.accessibilityFocused(focus, equals: target)
        } else {
            content
        }
    }
}

/// The header's avatar + capsule: 0.6 opacity while pressed (33a).
private struct PressDimButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// Its child at most `max` wide, else its own width (`.frame(maxWidth:)` would grow a short name
/// to the full width).
struct CappedWidth: Layout {
    let max: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        return child.sizeThatFits(capped(proposal))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }

    private func capped(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: Swift.min(proposal.width ?? max, max), height: proposal.height)
    }
}

// MARK: Corner-adapted insets

/// The insets the bar's circles keep: the window's safe area left and right, or more where a
/// rounded display corner reaches into the band (`safeArea(cornerAdaptation: .horizontal)`);
/// and the window's top inset.
struct BarInsets: Equatable {
    var leading: CGFloat = 0
    var trailing: CGFloat = 0
    var windowTop: CGFloat = 20
    /// The top of the horizontal navigation bar in the window (the status bar's bottom), when
    /// there is one. The window's safe-area top already includes the bar itself.
    var navigationBarTop: CGFloat?
    /// The bottom of that navigation bar in the window, horizontal or not (Duo folded with the
    /// vertical bar: the empty 58pt band ends at 82). Unlike the page's top safe area it stays
    /// put while the page scrolls.
    var navigationBarBottom: CGFloat?
    /// The bar's top in the window (before its own top padding).
    var originY: CGFloat = 20
}

enum BarInsetsCalculator {
    struct Input {
        let bounds: CGRect
        let guideFrame: CGRect
        let inWindow: CGRect
        let windowBounds: CGRect
        let windowSafeArea: UIEdgeInsets
        let isRTL: Bool
        let navigationBarFrame: CGRect?
        let isInTransition: Bool
        let previous: BarInsets?
    }

    /// True when the view extends horizontally outside the window (e.g. during an interactive
    /// swipe-back or navigation slide).
    static func isHorizontallyDisplaced(
        inWindow: CGRect,
        windowBounds: CGRect,
        tolerance: CGFloat = 1
    ) -> Bool {
        inWindow.minX < windowBounds.minX - tolerance
            || inWindow.maxX > windowBounds.maxX + tolerance
    }

    /// Computes horizontal side insets from the corner guide and the window's side safe areas
    /// without misinterpreting off-screen horizontal displacement as safe-area padding.
    static func sideInsets(
        bounds: CGRect,
        guideFrame: CGRect,
        inWindow: CGRect,
        windowBounds: CGRect,
        windowSafeArea: UIEdgeInsets
    ) -> (left: CGFloat, right: CGFloat) {
        let guideLeft = guideFrame.width > 0 ? max(0, guideFrame.minX - bounds.minX) : 0
        let guideRight = guideFrame.width > 0 ? max(0, bounds.maxX - guideFrame.maxX) : 0

        let distFromWindowLeft = max(0, inWindow.minX - windowBounds.minX)
        let distFromWindowRight = max(0, windowBounds.maxX - inWindow.maxX)

        let safeLeft = max(0, windowSafeArea.left - distFromWindowLeft)
        let safeRight = max(0, windowSafeArea.right - distFromWindowRight)

        return (max(guideLeft, safeLeft), max(guideRight, safeRight))
    }

    /// Returns updated `BarInsets`, or `nil` when measurement should be skipped (e.g. during a
    /// navigation transition or horizontal off-screen displacement after initial layout).
    static func measure(_ input: Input) -> BarInsets? {
        guard input.bounds.width > 0 else { return nil }
        guard input.inWindow.minY.isFinite, input.inWindow.minY >= -1 else { return nil }
        let displaced = isHorizontallyDisplaced(inWindow: input.inWindow, windowBounds: input.windowBounds)

        if input.previous != nil, input.isInTransition || displaced {
            return nil
        }

        let left: CGFloat
        let right: CGFloat
        if displaced {
            let guideLeft = input.guideFrame.width > 0 ? max(0, input.guideFrame.minX - input.bounds.minX) : 0
            let guideRight = input.guideFrame.width > 0 ? max(0, input.bounds.maxX - input.guideFrame.maxX) : 0
            let fullWidth = abs(input.bounds.width - input.windowBounds.width) <= 1
            left = max(guideLeft, fullWidth ? input.windowSafeArea.left : 0)
            right = max(guideRight, fullWidth ? input.windowSafeArea.right : 0)
        } else {
            let sides = sideInsets(
                bounds: input.bounds,
                guideFrame: input.guideFrame,
                inWindow: input.inWindow,
                windowBounds: input.windowBounds,
                windowSafeArea: input.windowSafeArea
            )
            left = sides.left
            right = sides.right
        }

        return BarInsets(
            leading: (input.isRTL ? right : left).rounded(),
            trailing: (input.isRTL ? left : right).rounded(),
            windowTop: input.windowSafeArea.top,
            navigationBarTop: input.navigationBarFrame.map { $0.minY.rounded() },
            navigationBarBottom: input.navigationBarFrame.map { $0.maxY.rounded() },
            originY: max(0, input.inWindow.minY.rounded())
        )
    }
}

struct BarInsetsReader: UIViewRepresentable {
    var transitionProbe: NavigationTransitionProbe? = nil
    let report: (BarInsets) -> Void

    func makeUIView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.report = report
        view.transitionProbe = transitionProbe
        transitionProbe?.view = view
        return view
    }

    func updateUIView(_ view: ReaderView, context: Context) {
        view.report = report
        view.transitionProbe = transitionProbe
        transitionProbe?.view = view
    }

    final class ReaderView: UIView {
        var report: ((BarInsets) -> Void)?
        weak var transitionProbe: NavigationTransitionProbe?
        private var last: BarInsets?
        private weak var observedCoordinator: AnyObject?
        private lazy var guide = layoutGuide(for: .safeArea(cornerAdaptation: .horizontal))

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            setNeedsLayout()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            measure()
            // The guide settles in the same pass; read it again once it has.
            DispatchQueue.main.async { [weak self] in self?.measure() }
        }

        /// The navigation bar's frame in the window, if this view is under a shown navigation bar.
        private func navigationBarFrame(in window: UIWindow) -> CGRect? {
            var responder: UIResponder? = self
            while let r = responder {
                if let vc = r as? UIViewController, let nav = vc.navigationController {
                    let bar = nav.navigationBar
                    guard !nav.isNavigationBarHidden, !bar.isHidden, bar.bounds.height > 0 else { return nil }
                    return bar.convert(bar.bounds, to: window)
                }
                responder = r.next
            }
            return nil
        }

        private func observeTransition(_ coordinator: UIViewControllerTransitionCoordinator) {
            guard observedCoordinator !== coordinator else { return }
            observedCoordinator = coordinator
            coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.observedCoordinator = nil
                    self.measure()
                }
            }
        }

        private func measure() {
            guard let window, bounds.width > 0 else { return }
            let coordinator = activeTransitionCoordinator
            if let coordinator {
                observeTransition(coordinator)
            }
            // SwiftUI gives a hosted UIView no safe area of its own, so the guide here only
            // carries the corner adaptation; the window's safe area (Duo folded: the status
            // column on the right) is added from the window, for the part this view overlaps.
            let input = BarInsetsCalculator.Input(
                bounds: bounds,
                guideFrame: guide.layoutFrame,
                inWindow: convert(bounds, to: window),
                windowBounds: window.bounds,
                windowSafeArea: window.safeAreaInsets,
                isRTL: effectiveUserInterfaceLayoutDirection == .rightToLeft,
                navigationBarFrame: navigationBarFrame(in: window),
                isInTransition: coordinator != nil,
                previous: last
            )
            guard let value = BarInsetsCalculator.measure(input) else { return }
            if !input.isInTransition,
               !BarInsetsCalculator.isHorizontallyDisplaced(inWindow: input.inWindow, windowBounds: input.windowBounds) {
                transitionProbe?.flushPendingOriginIfSettled()
            }
            guard value != last else { return }
            last = value
            report?(value)
        }
    }
}
