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
    /// The page on screen.
    var selected: AppTab?
    /// The page in the last slot: its row shows the filled icon and a checkmark (§16.2c).
    var slotPage: AppTab?
    /// The last slot is the selected tab: a tap on it opens the menu (§16.2c 3).
    var slotSelected = false
    /// The slot's page shows its root (no pushed page): only then does a tap open the menu.
    var slotAtRoot = true
    /// The bar's slots in order (for a tap on another slot while the menu is open).
    var slots: [TabSlot] = []
    /// Row height (48 at the default text size, grows with it).
    var rowHeight: CGFloat = 48
    /// The account avatar: Settings' icon in the rows (§16.2).
    var settingsAvatar: SlotAvatar?

    @ObservationIgnored var onSelect: ((AppTab) -> Void)?
    @ObservationIgnored var onSelectSlot: ((TabSlot) -> Void)?
    @ObservationIgnored var onOpenChange: ((Bool) -> Void)?
    @ObservationIgnored weak var tabBarController: UITabBarController?
    @ObservationIgnored private lazy var barHook: MoreBarHook = {
        let hook = MoreBarHook()
        hook.controller = self
        return hook
    }()
    @ObservationIgnored private let haptics = UISelectionFeedbackGenerator()
    @ObservationIgnored var reduceMotion = UIAccessibility.isReduceMotionEnabled
    @ObservationIgnored private var closing = false
    /// Presented at the bar's shape, waiting for the panel to be drawn before it grows.
    @ObservationIgnored private var growPending = false

    func attach(to tabBarController: UITabBarController) {
        barHook.attach(to: tabBarController)
    }

    func detach() {
        barHook.detach()
    }

    var attachedHostView: UIView? { barHook.host }
    var installedRecognizers: [UIGestureRecognizer] { barHook.installedRecognizers }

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
        // Presented first at the bar's shape, grown once that is drawn (`panelDidAppear`). Grown
        // any earlier, `withAnimation` flushes the pending update that inserts the panel and the
        // panel misses `isOpen`: it stays at the bar's shape with its rows hidden (an empty
        // capsule over a bar with no tabs). The fallback covers a panel that does not appear
        // again (closed and opened in one update).
        growPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [self] in grow() }
    }

    /// The panel at the bar's shape is on screen: it grows in the next turn, outside any update.
    func panelDidAppear() {
        DispatchQueue.main.async { [self] in grow() }
    }

    private func grow() {
        guard growPending else { return }
        growPending = false
        guard isPresented, !closing else { return }
        withAnimation(reduceMotion ? Self.reducedAnimation : Self.openAnimation) { isOpen = true }
    }

    func close(animated: Bool = true) {
        guard isPresented else { return }
        let tbc = tabBarController
        growPending = false
        // Not grown yet: nothing to animate (an animation with no change may not complete).
        guard animated, isOpen || closing else {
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

/// Anchors a `MoreMenuController` to its own enclosing `UITabBarController` via UIKit's
/// `UIViewController.tabBarController` chain. Placed inside each tab's `PageStack` so that during
/// animated workspace / account transitions (when an outgoing `MainStage` still holds an older
/// `UITabBarController` in `window.rootViewController.children`), the incoming menu always binds
/// to its own tab bar controller and never latches onto the dying one.
struct MoreTabBarAnchor: UIViewControllerRepresentable {
    let controller: MoreMenuController

    func makeUIViewController(context: Context) -> AnchorViewController {
        let vc = AnchorViewController()
        vc.controller = controller
        return vc
    }

    func updateUIViewController(_ vc: AnchorViewController, context: Context) {
        vc.controller = controller
        vc.attachIfReady()
    }

    final class AnchorViewController: UIViewController {
        weak var controller: MoreMenuController?

        override func loadView() {
            let view = UIView()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
            self.view = view
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            attachIfReady()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            attachIfReady()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            attachIfReady()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            attachIfReady()
        }

        func attachIfReady() {
            guard let tbc = tabBarController else { return }
            controller?.attach(to: tbc)
        }
    }
}

/// Cleans up the bar's gesture recognizers when `MainTabView` is torn down (for example on an
/// account or server switch).
struct MoreSlotHook: UIViewRepresentable {
    let controller: MoreMenuController

    final class Coordinator {
        weak var controller: MoreMenuController?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        context.coordinator.controller = controller
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.controller = controller
    }

    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
        coordinator.controller?.detach()
    }
}

/// Installs and owns the last slot's gestures (§16.2c) on its `UITabBarController.view`: a tap
/// on the slot while it is not selected, or selected in a pushed page, is left to the bar (it
/// switches, or goes back to the root, like any tab); a tap at the root of its page opens the
/// menu; a 0.35 s press, or a drag up of more than 12pt, opens the menu and tracks the finger
/// over its rows.
@MainActor
private final class MoreBarHook: NSObject, UIGestureRecognizerDelegate {
    static let pressDuration: TimeInterval = 0.35
    static let pressSlop: CGFloat = 10
    static let dragToOpen: CGFloat = 12

    weak var controller: MoreMenuController?
    private(set) weak var host: UIView?
    private var press: UILongPressGestureRecognizer?
    private var pan: UIPanGestureRecognizer?
    private var tap: UITapGestureRecognizer?
    /// A drag of the bar's lens that began on another tab (§16.2c 5).
    private var lens: UIPanGestureRecognizer?
    private var dwell: DispatchWorkItem?
    private var dwellStart: CGPoint?
    private var lensTracking = false
    static let dwellDuration: TimeInterval = 0.5
    static let dwellSlop: CGFloat = 8
    private var start: CGPoint = .zero
    private var dragged = false

    var installedRecognizers: [UIGestureRecognizer] {
        [press, pan, tap, lens].compactMap { $0 }
    }

    /// VoiceOver's "Switch page" on the last slot (§16.2c a11y): SwiftUI's `Tab` has no custom
    /// actions, so they go on the bar's element for it (identifier `tab-more`).
    private func installSwitchAction() {
        guard let controller, let tbc = controller.tabBarController else { return }
        func find(_ view: UIView) -> UIView? {
            if view.accessibilityIdentifier == "tab-more" { return view }
            for sub in view.subviews { if let hit = find(sub) { return hit } }
            return nil
        }
        guard let element = TabBarGeometry.barViews(in: tbc).lazy.compactMap(find).first else { return }
        let name = L10n.t("ios_tab_last_slot_switch_action_a11y", "Switch page")
        guard element.accessibilityCustomActions?.first?.name != name else { return }
        element.accessibilityCustomActions = [UIAccessibilityCustomAction(name: name) { [weak controller] _ in
            controller?.open()
            return true
        }]
    }

    private func readOrientation() {
        installSwitchAction()
        guard let controller, let tbc = controller.tabBarController, !controller.isPresented,
              let capsule = TabBarGeometry.capsule(in: tbc) else { return }
        let vertical = capsule.height > capsule.width
        if controller.barIsVertical != vertical { controller.barIsVertical = vertical }
    }

    private func removeRecognizers() {
        for recognizer in [press, pan, tap, lens] as [UIGestureRecognizer?] {
            if let recognizer { host?.removeGestureRecognizer(recognizer) }
        }
        press = nil
        pan = nil
        tap = nil
        lens = nil
        host = nil
    }

    func attach(to tbc: UITabBarController) {
        controller?.tabBarController = tbc
        guard let target = tbc.view else { return }
        if host !== target {
            removeRecognizers()
            let press = UILongPressGestureRecognizer(target: self, action: #selector(handlePress(_:)))
            press.minimumPressDuration = Self.pressDuration
            press.allowableMovement = Self.pressSlop
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.maximumNumberOfTouches = 1
            let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
            tap.require(toFail: press)
            for recognizer in [press, pan, tap] as [UIGestureRecognizer] {
                recognizer.cancelsTouchesInView = true
                recognizer.delegate = self
                target.addGestureRecognizer(recognizer)
            }
            let lens = UIPanGestureRecognizer(target: self, action: #selector(handleLens(_:)))
            lens.maximumNumberOfTouches = 1
            // Watches only: the bar's lens keeps the touch (a lift on the slot switches to it).
            lens.cancelsTouchesInView = false
            lens.delaysTouchesEnded = false
            lens.delegate = self
            target.addGestureRecognizer(lens)
            self.press = press
            self.pan = pan
            self.tap = tap
            self.lens = lens
            host = target
            readOrientation()
        }
        // The bar turns into the column (and back) when the screen folds or rotates, and its
        // geometry settles after layout finishes.
        DispatchQueue.main.async { [weak self] in self?.readOrientation() }
    }

    func detach() {
        cancelDwell()
        lensTracking = false
        dragged = false
        if let controller, controller.isPresented {
            controller.close(animated: false)
        }
        removeRecognizers()
        controller?.tabBarController = nil
    }

    private func isBarRecognizer(_ other: UIGestureRecognizer) -> Bool {
        guard let view = other.view, let tbc = controller?.tabBarController else { return false }
        return TabBarGeometry.barViews(in: tbc).contains { view.isDescendant(of: $0) }
    }

    /// The bar's own press (its lens) lets go, so lifting the finger does not also switch tabs.
    private func cancelBarGestures() {
        guard let tbc = controller?.tabBarController else { return }
        func walk(_ view: UIView) {
            for recognizer in view.gestureRecognizers ?? [] where recognizer.isEnabled && recognizer.state != .possible {
                recognizer.isEnabled = false
                recognizer.isEnabled = true
            }
            view.subviews.forEach(walk)
        }
        TabBarGeometry.barViews(in: tbc).forEach(walk)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === lens {
            // Touches that start on another tab of the bar.
            guard let controller, !controller.isPresented, let tbc = controller.tabBarController,
                  !tbc.isTabBarHidden, let window = tbc.view.window,
                  let capsule = TabBarGeometry.capsule(in: tbc),
                  let slot = TabBarGeometry.lastSlotRect(in: tbc, slots: max(controller.slots.count, 1))
            else { return false }
            let point = touch.location(in: window)
            return capsule.contains(point) && !slot.contains(point)
        }
        guard let controller, !controller.isPresented, let tbc = controller.tabBarController,
              !tbc.isTabBarHidden, let window = tbc.view.window,
              let slot = TabBarGeometry.lastSlotRect(in: tbc, slots: max(controller.slots.count, 1)),
              slot.contains(touch.location(in: window))
        else { return false }
        // Not selected: a tap is the bar's (it switches to the slot's page).
        // Selected but in a pushed page: the bar's re-select goes back to the root.
        if gestureRecognizer === tap { return controller.slotSelected && controller.slotAtRoot }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === lens { return true }
        guard gestureRecognizer === pan, let pan, let window = pan.view?.window else { return true }
        // Only a drag up (on the vertical bar: toward the content) opens the menu.
        let move = pan.translation(in: window)
        if controller?.barIsVertical == true { return move.x < 0 && abs(move.x) > abs(move.y) }
        return move.y < 0 && abs(move.y) > abs(move.x)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // The bar's lens follows the finger until ours takes over (`cancelBarGestures`).
        if gestureRecognizer === lens || other === lens { return true }
        return gestureRecognizer !== tap && isBarRecognizer(other)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        // On the selected slot a tap opens the menu instead of the bar's re-select.
        gestureRecognizer === tap && isBarRecognizer(other)
    }

    private func openTracking(at point: CGPoint) {
        guard let controller, !controller.isPresented else { return }
        cancelBarGestures()
        start = point
        // Next turn: the bar's lens lets go first, or the panel is drawn under it at the bar's shape.
        DispatchQueue.main.async { controller.open() }
    }

    @objc private func handleTap(_ tap: UITapGestureRecognizer) {
        guard tap.state == .ended, let controller, !controller.isPresented else { return }
        controller.open()
    }

    @objc private func handlePress(_ press: UILongPressGestureRecognizer) {
        guard let controller, let window = press.view?.window else { return }
        let point = press.location(in: window)
        switch press.state {
        case .began:
            dragged = false
            openTracking(at: point)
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

    /// The slot's area for a lens dragged onto it: 20pt more above the bar (40pt toward the
    /// content on the vertical bar).
    private func dwellArea() -> CGRect? {
        guard let controller, let tbc = controller.tabBarController,
              let slot = TabBarGeometry.lastSlotRect(in: tbc, slots: max(controller.slots.count, 1)) else { return nil }
        if controller.barIsVertical { return CGRect(x: slot.minX - 40, y: slot.minY, width: slot.width + 40, height: slot.height) }
        return CGRect(x: slot.minX, y: slot.minY - 20, width: slot.width, height: slot.height + 20)
    }

    private func cancelDwell() {
        dwell?.cancel()
        dwell = nil
        dwellStart = nil
    }

    /// The lens from another tab rests on the slot for 0.5 s (8pt slop): the menu opens and
    /// follows the finger. A lift before that is the bar's: it switches to the slot's page.
    @objc private func handleLens(_ lens: UIPanGestureRecognizer) {
        guard let controller, let window = lens.view?.window else { return }
        let point = lens.location(in: window)
        switch lens.state {
        case .began, .changed:
            if lensTracking {
                controller.hover(at: point)
                return
            }
            guard let area = dwellArea(), area.contains(point), !controller.isPresented else {
                cancelDwell()
                return
            }
            if let start = dwellStart, hypot(point.x - start.x, point.y - start.y) <= Self.dwellSlop { return }
            cancelDwell()
            dwellStart = point
            let work = DispatchWorkItem { [weak self] in
                guard let self, let controller = self.controller, self.lens?.state == .changed || self.lens?.state == .began,
                      !controller.isPresented else { return }
                self.dwell = nil
                self.lensTracking = true
                self.dragged = true
                self.openTracking(at: point)
            }
            dwell = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.dwellDuration, execute: work)
        case .ended:
            cancelDwell()
            if lensTracking {
                lensTracking = false
                // The row under the finger, even if it lifted without moving after the open.
                if controller.isPresented {
                    controller.hover(at: point)
                    controller.release(dragged: true)
                }
            }
        case .cancelled, .failed:
            cancelDwell()
            if lensTracking {
                lensTracking = false
                if controller.isPresented { controller.close() }
            }
        default:
            break
        }
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        guard let controller, let window = pan.view?.window else { return }
        let point = pan.location(in: window)
        let move = pan.translation(in: window)
        switch pan.state {
        case .began, .changed:
            if !controller.isPresented {
                let distance = controller.barIsVertical ? -move.x : -move.y
                guard distance > Self.dragToOpen else { return }
                dragged = true
                openTracking(at: point)
            }
            controller.hover(at: point)
        case .ended:
            if controller.isPresented { controller.release(dragged: true) }
        case .cancelled, .failed:
            if controller.isPresented { controller.close() }
        default:
            break
        }
    }
}

// MARK: Overlay

/// The open menu: the bar's glass grown into a panel of rows, over a full-screen layer that
/// closes it on a tap outside. Modal for VoiceOver; the escape gesture closes it.
struct MoreMenuOverlay: View {
    let controller: MoreMenuController
    var attention: Set<AppTab> = []
    var computersAttentionCount: Int = 0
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
                    KeyframeAnimator(initialValue: MenuMorph.rest, trigger: controller.isOpen) { morph in
                        panel(origin: origin, morph: reduceMotion ? .rest : morph)
                    } keyframes: { _ in
                        MenuMorph.keyframes(opening: controller.isOpen)
                    }
                }
                .ignoresSafeArea()
                .onAppear { controller.panelDidAppear() }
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

    private func panel(origin: CGPoint, morph: MenuMorph) -> some View {
        let open = controller.isOpen
        let rect = open ? controller.panelRect : controller.barRect
        let shape = RoundedRectangle(cornerRadius: open ? controller.cornerRadius : min(rect.width, rect.height) / 2, style: .continuous)
        return VStack(spacing: 0) {
            ForEach(Array(controller.rows.enumerated()), id: \.element) { index, tab in
                row(tab, index: index)
            }
        }
        .blur(radius: morph.blur)
        .padding(.vertical, MoreMenuController.padding)
        .frame(width: controller.panelRect.width, height: controller.panelRect.height, alignment: .top)
        .frame(width: rect.width, height: rect.height, alignment: .bottomTrailing)
        .clipShape(shape)
        .raftGlass(shape)
        .scaleEffect(x: controller.barIsVertical ? 1 : morph.width, y: controller.barIsVertical ? morph.width : 1)
        .offset(x: rect.minX - origin.x, y: rect.minY - origin.y)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { controller.close() }
    }

    @Environment(\.displayScale) private var displayScale

    @ViewBuilder private func rowIcon(_ tab: AppTab, current: Bool) -> some View {
        if tab == .settings, let avatar = controller.settingsAvatar {
            Image(uiImage: avatar.image(side: 24, scale: displayScale))
                .renderingMode(.original)
                .opacity(tab.isAvailable ? 1 : 0.4)
        } else {
            Image(systemName: tab.symbol(selected: current))
                .font(.system(size: 20, weight: .medium))
        }
    }

    private func row(_ tab: AppTab, index: Int) -> some View {
        let open = controller.isOpen
        let current = controller.slotPage == tab
        let available = tab.isAvailable
        // Rows rise bottom-up: the last one first.
        let delay = reduceMotion ? 0 : 0.045 + Double(controller.rows.count - 1 - index) * 0.032
        return Button {
            controller.choose(tab)
        } label: {
            HStack(spacing: 0) {
                rowIcon(tab, current: current)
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
                } else if current {
                    Image(systemName: "checkmark")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.raftTextSecondary)
                        .padding(.trailing, 16)
                        .accessibilityHidden(true)
                } else if tab == .computers && computersAttentionCount > 0 {
                    RaftSticker(kind: .count(computersAttentionCount))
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
        .accessibilityLabel(Text(verbatim: rowAccessibilityLabel(tab, available: available)))
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityFocused($focused, equals: tab)
    }

    private func rowAccessibilityLabel(_ tab: AppTab, available: Bool) -> String {
        if !available {
            return L10n.f("ios_tab_coming_soon_a11y", "%1$@, coming soon", tab.title)
        }
        if tab == .computers && computersAttentionCount > 0 {
            return L10n.f("ios_computers_tab_attention_a11y", "%1$@, %2$d need attention", tab.title, computersAttentionCount)
        }
        return tab.title
    }
}

/// The glass narrowing and the rows' blur while the panel changes shape (§16.2 motion): on
/// open the width dips 20% and comes back on a critically damped 0.5 s spring; on close 18%
/// over 0.36 s; the rows blur 0 → 12 → 0 with the morph. None with Reduce Motion.
struct MenuMorph {
    var width: CGFloat = 1
    var blur: CGFloat = 0

    static let rest = MenuMorph()

    @KeyframesBuilder<MenuMorph>
    static func keyframes(opening: Bool) -> some Keyframes<MenuMorph> {
        KeyframeTrack(\.width) {
            CubicKeyframe(opening ? 0.8 : 0.82, duration: opening ? 0.12 : 0.14)
            SpringKeyframe(1, duration: opening ? 0.5 : 0.22, spring: Spring(response: opening ? 0.5 : 0.22, dampingRatio: 1))
        }
        KeyframeTrack(\.blur) {
            CubicKeyframe(12, duration: opening ? 0.12 : 0.14)
            CubicKeyframe(0, duration: opening ? 0.23 : 0.14)
        }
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
