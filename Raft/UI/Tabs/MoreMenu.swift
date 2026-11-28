import SwiftUI
import UIKit
import Observation

// MARK: More menu (§16.2)

/// The More menu's state: open or not, the bar it grows from (window coordinates, read from
/// UIKit when it opens) and the row under the finger while a drag that began on More goes on.
@MainActor
@Observable
final class MoreMenuController {
    /// Drawn (also while it closes).
    private(set) var isPresented = false
    /// Open, or opening: the panel's target shape.
    private(set) var isOpen = false
    /// The bar's capsule in window coordinates.
    private(set) var barRect: CGRect = .zero
    /// The bar is the vertical column (iPhone Duo folded): the menu grows sideways.
    var barIsVertical = false
    /// The row under the finger during a drag from More.
    private(set) var hovered: AppTab?
    /// Pages under More, top to bottom.
    var rows: [AppTab] = []
    /// The page on screen (its row shows the filled icon and is selected).
    var selected: AppTab?
    /// The bar's slots in order (for a tap on another slot while the menu is open).
    var slots: [TabSlot] = []
    /// Row height (48 at the default text size, grows with it).
    var rowHeight: CGFloat = 48

    @ObservationIgnored var onSelect: ((AppTab) -> Void)?
    @ObservationIgnored var onSelectSlot: ((TabSlot) -> Void)?
    @ObservationIgnored var onOpenChange: ((Bool) -> Void)?
    @ObservationIgnored weak var tabBarController: UITabBarController?
    @ObservationIgnored private let haptics = UISelectionFeedbackGenerator()
    @ObservationIgnored var reduceMotion = UIAccessibility.isReduceMotionEnabled
    @ObservationIgnored private var closing = false

    static let padding: CGFloat = 8
    static let sideWidth: CGFloat = 224
    static var openAnimation: Animation { .spring(response: 0.35, dampingFraction: 0.72) }
    static var closeAnimation: Animation { .spring(response: 0.28, dampingFraction: 0.94) }
    static var reducedAnimation: Animation { .easeInOut(duration: 0.2) }

    var cornerRadius: CGFloat { barIsVertical ? 37 : 31 }

    /// The open panel: as wide as the bar with its bottom on the bar's bottom; on the vertical
    /// bar 224 wide, grown from the bar toward the content.
    var panelRect: CGRect {
        let height = max(barIsVertical ? 0 : barRect.height, CGFloat(rows.count) * rowHeight + 2 * Self.padding)
        if barIsVertical {
            return CGRect(x: barRect.maxX - Self.sideWidth, y: barRect.maxY - height, width: Self.sideWidth, height: height)
        }
        return CGRect(x: barRect.minX, y: barRect.maxY - height, width: barRect.width, height: height)
    }

    func rowRect(_ index: Int) -> CGRect {
        let panel = panelRect
        return CGRect(x: panel.minX, y: panel.minY + Self.padding + CGFloat(index) * rowHeight, width: panel.width, height: rowHeight)
    }

    func row(at point: CGPoint) -> AppTab? {
        for (index, tab) in rows.enumerated() where rowRect(index).contains(point) { return tab }
        return nil
    }

    // MARK: Opening and closing

    func open() {
        guard !isPresented, let tbc = tabBarController, let capsule = TabBarGeometry.capsule(in: tbc) else { return }
        barRect = capsule
        barIsVertical = capsule.height > capsule.width
        hovered = nil
        isPresented = true
        haptics.selectionChanged()
        TabBarGeometry.setContentHidden(true, in: tbc)
        onOpenChange?(true)
        // Presented first at the bar's shape, then grown in the next frame.
        DispatchQueue.main.async { [self] in
            guard isPresented, !closing else { return }
            withAnimation(reduceMotion ? Self.reducedAnimation : Self.openAnimation) { isOpen = true }
        }
    }

    func close(animated: Bool = true) {
        guard isPresented else { return }
        let tbc = tabBarController
        guard animated else {
            closing = false
            hovered = nil
            isOpen = false
            isPresented = false
            if let tbc { TabBarGeometry.setContentHidden(false, in: tbc) }
            onOpenChange?(false)
            return
        }
        guard !closing else { return }
        closing = true
        hovered = nil
        onOpenChange?(false)
        withAnimation(reduceMotion ? Self.reducedAnimation : Self.closeAnimation) {
            isOpen = false
        } completion: { [self] in
            guard closing else { return }
            closing = false
            isPresented = false
            if let tbc { TabBarGeometry.setContentHidden(false, in: tbc) }
        }
    }

    /// A row was chosen: the menu closes, then the page shows.
    func choose(_ tab: AppTab) {
        guard tab.isAvailable else {
            close()
            return
        }
        close()
        onSelect?(tab)
    }

    /// A tap while open: a row, another bar slot (close, then switch), or outside (close).
    func tap(at point: CGPoint) {
        if let tab = row(at: point) {
            choose(tab)
            return
        }
        if !panelRect.contains(point), let slot = slot(at: point), slot != .more {
            close()
            onSelectSlot?(slot)
            return
        }
        close()
    }

    private func slot(at point: CGPoint) -> TabSlot? {
        guard !slots.isEmpty, barRect.contains(point) else { return nil }
        let fraction = barIsVertical ? (point.y - barRect.minY) / max(barRect.height, 1) : (point.x - barRect.minX) / max(barRect.width, 1)
        let index = min(max(Int(fraction * CGFloat(slots.count)), 0), slots.count - 1)
        return slots[index]
    }

    func syncSelected(_ tab: AppTab) {
        selected = tab
        if isPresented { close() }
    }

    // MARK: Dragging from More

    /// The finger moved over the open menu: the row under it (selectable ones only).
    func hover(at point: CGPoint) {
        let next = row(at: point).flatMap { $0.isAvailable ? $0 : nil }
        guard next != hovered else { return }
        hovered = next
        if next != nil { haptics.selectionChanged() }
    }

    /// The finger lifted after a drag: the row under it, or nothing (the menu closes).
    func release(dragged: Bool) {
        if let hovered {
            choose(hovered)
        } else if dragged {
            close()
        }
    }
}

// MARK: Hook on the bar

/// Finds the tab bar controller and takes touches on the More slot before the bar does: a
/// press opens the menu at once (not on release), a drag from it selects rows (§16.2 操作 1, 2).
struct MoreSlotHook: UIViewRepresentable {
    let controller: MoreMenuController

    func makeUIView(context: Context) -> HookView {
        let view = HookView()
        view.controller = controller
        return view
    }

    func updateUIView(_ view: HookView, context: Context) {
        view.controller = controller
        view.install()
    }

    final class HookView: UIView, UIGestureRecognizerDelegate {
        weak var controller: MoreMenuController?
        private weak var host: UIView?
        private var recognizer: UILongPressGestureRecognizer?
        private var start: CGPoint = .zero
        private var dragged = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            install()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            install()
            // The bar turns into the column (and back) when the screen folds or rotates.
            DispatchQueue.main.async { [weak self] in self?.readOrientation() }
        }

        private func readOrientation() {
            guard let controller, let tbc = controller.tabBarController, !controller.isPresented,
                  let capsule = TabBarGeometry.capsule(in: tbc) else { return }
            let vertical = capsule.height > capsule.width
            if controller.barIsVertical != vertical { controller.barIsVertical = vertical }
        }

        func install() {
            guard let window, let tbc = Self.tabBarController(in: window.rootViewController) else { return }
            controller?.tabBarController = tbc
            guard let target = tbc.view, host !== target else { return }
            if let recognizer { host?.removeGestureRecognizer(recognizer) }
            let press = UILongPressGestureRecognizer(target: self, action: #selector(handle(_:)))
            press.minimumPressDuration = 0
            press.allowableMovement = .greatestFiniteMagnitude
            press.cancelsTouchesInView = true
            press.delegate = self
            target.addGestureRecognizer(press)
            recognizer = press
            host = target
            readOrientation()
        }

        private static func tabBarController(in controller: UIViewController?) -> UITabBarController? {
            guard let controller else { return nil }
            if let tbc = controller as? UITabBarController { return tbc }
            for child in controller.children {
                if let found = tabBarController(in: child) { return found }
            }
            return nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let controller, !controller.isPresented, let tbc = controller.tabBarController,
                  !tbc.isTabBarHidden, let window = tbc.view.window,
                  let slot = TabBarGeometry.lastSlotRect(in: tbc, slots: max(controller.slots.count, 1))
            else { return false }
            return slot.contains(touch.location(in: window))
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            // The bar's own press and drag wait for this one (which wins at touch-down); the
            // pages' gestures do not.
            guard let view = other.view, let tbc = controller?.tabBarController else { return false }
            return TabBarGeometry.barViews(in: tbc).contains { view.isDescendant(of: $0) }
        }

        @objc private func handle(_ press: UILongPressGestureRecognizer) {
            guard let controller, let window = press.view?.window else { return }
            let point = press.location(in: window)
            switch press.state {
            case .began:
                start = point
                dragged = false
                controller.open()
            case .changed:
                if !dragged, hypot(point.x - start.x, point.y - start.y) > 8 { dragged = true }
                if dragged { controller.hover(at: point) }
            case .ended:
                controller.release(dragged: dragged)
            case .cancelled, .failed:
                if dragged { controller.close() }
            default:
                break
            }
        }
    }
}

// MARK: Overlay

/// The open menu: the bar's glass grown into a panel of rows, over a full-screen layer that
/// closes it on a tap outside. Modal for VoiceOver; the escape gesture closes it.
struct MoreMenuOverlay: View {
    let controller: MoreMenuController
    var attention: Set<AppTab> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .body) private var scaledRow: CGFloat = 48
    @AccessibilityFocusState private var focused: AppTab?

    var body: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .global).origin
            if controller.isPresented {
                ZStack(alignment: .topLeading) {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture(coordinateSpace: .global) { point in controller.tap(at: point) }
                        .accessibilityHidden(true)
                    panel(origin: origin)
                }
                .ignoresSafeArea()
            }
        }
        .ignoresSafeArea()
        .onAppear {
            controller.reduceMotion = reduceMotion
            controller.rowHeight = max(48, scaledRow)
        }
        .onChange(of: reduceMotion) { _, value in controller.reduceMotion = value }
        .onChange(of: scaledRow) { _, value in controller.rowHeight = max(48, value) }
        .onChange(of: controller.isOpen) { _, open in
            if open { focused = controller.rows.first(where: \.isAvailable) }
        }
    }

    private func panel(origin: CGPoint) -> some View {
        let open = controller.isOpen
        let rect = open ? controller.panelRect : controller.barRect
        let shape = RoundedRectangle(cornerRadius: open ? controller.cornerRadius : min(rect.width, rect.height) / 2, style: .continuous)
        return VStack(spacing: 0) {
            ForEach(Array(controller.rows.enumerated()), id: \.element) { index, tab in
                row(tab, index: index)
            }
        }
        .padding(.vertical, MoreMenuController.padding)
        .frame(width: controller.panelRect.width, height: controller.panelRect.height, alignment: .top)
        .frame(width: rect.width, height: rect.height, alignment: .bottomTrailing)
        .clipShape(shape)
        .raftGlass(shape)
        .offset(x: rect.minX - origin.x, y: rect.minY - origin.y)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { controller.close() }
    }

    private func row(_ tab: AppTab, index: Int) -> some View {
        let open = controller.isOpen
        let current = controller.selected == tab
        let available = tab.isAvailable
        // Rows rise bottom-up: the last one first.
        let delay = reduceMotion ? 0 : 0.045 + Double(controller.rows.count - 1 - index) * 0.032
        return Button {
            controller.choose(tab)
        } label: {
            HStack(spacing: 0) {
                Image(systemName: tab.symbol(selected: current))
                    .font(.system(size: 20, weight: .medium))
                    .frame(width: 24, height: 24)
                    .padding(.leading, 14)
                Text(verbatim: tab.title)
                    .raftFont(.body)
                    .lineLimit(1)
                    .padding(.leading, 12)
                Spacer(minLength: 8)
                if !available {
                    ComingSoonTag()
                        .padding(.trailing, 16)
                } else if attention.contains(tab) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Color.raftPink)
                        .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous).strokeBorder(Color.raftInk, lineWidth: 1))
                        .frame(width: 8, height: 8)
                        .padding(.trailing, 16)
                }
            }
            .foregroundStyle(available ? Color(uiColor: .label) : Color.raftTextDisabled)
            .frame(height: controller.rowHeight)
            .frame(maxWidth: .infinity)
            .background {
                if controller.hovered == tab {
                    SelectionCapsule(dark: scheme == .dark)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .transition(.opacity.animation(.easeOut(duration: 0.08)))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowStyle(dark: scheme == .dark))
        .disabled(!available)
        .opacity(open ? 1 : 0)
        .offset(y: open || reduceMotion ? 0 : 14)
        .animation(
            open
                ? (reduceMotion ? MoreMenuController.reducedAnimation : .spring(duration: 0.38, bounce: 0.42).delay(delay))
                : .easeOut(duration: 0.12),
            value: open
        )
        .accessibilityIdentifier(tab.identifier)
        .accessibilityLabel(Text(verbatim: available ? tab.title : L10n.f("ios_tab_coming_soon_a11y", "%1$@, coming soon", tab.title)))
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityFocused($focused, equals: tab)
    }
}

/// The capsule under the finger / the pressed row: ultra-thin material with black 5% (30% dark).
private struct SelectionCapsule: View {
    let dark: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        shape.fill(.ultraThinMaterial)
            .overlay(shape.fill(Color.black.opacity(dark ? 0.30 : 0.05)))
    }
}

private struct MenuRowStyle: ButtonStyle {
    let dark: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                if configuration.isPressed {
                    SelectionCapsule(dark: dark)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                }
            }
    }
}

/// "Coming soon": SG SemiBold 11 tertiary in a 0.5 hairline outline (Artifacts, §16.2).
struct ComingSoonTag: View {
    var body: some View {
        Text(verbatim: L10n.t("ios_tab_coming_soon", "Coming soon"))
            .raftFont(.grotesk(RaftFont.semibold, 11, relativeTo: .caption2))
            .foregroundStyle(Color.raftTextTertiary)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.raftHairline, lineWidth: 0.5))
            .fixedSize()
    }
}
