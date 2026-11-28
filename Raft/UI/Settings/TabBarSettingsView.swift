import SwiftUI
import UIKit

// MARK: 53 Settings › Tab bar (§16.2b)

/// Which three pages sit on the bar and the order under More. Always editing: rows have only the
/// drag handle; dragging between the two sections keeps the bar at exactly 3 (the page pushed off
/// goes to the top of More, the top of More fills a gap). Every move is saved at once and the
/// bar below updates live. A system `UITableView`: SwiftUI's `onMove` cannot cross sections.
struct TabBarSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Settings' icon in its row: the account avatar at 22 (§16.2b).
    private var avatar: SlotAvatar {
        let user = model.session.user
        let name = user?.displayName ?? user?.name ?? ""
        let persona = model.workspace?.directory.persona(type: "user", id: user?.id ?? "", name: name, avatarURL: user?.avatarUrl)
            ?? .human(id: user?.id ?? "", name: name, avatarURL: user?.avatarUrl)
        return SlotAvatar(persona: persona, photo: persona.imageURL.flatMap { AvatarImageCache.shared.image(for: $0) })
    }

    var body: some View {
        TabBarSettingsTable(
            layout: model.tabLayout.layout,
            avatar: avatar,
            reduceMotion: reduceMotion,
            onChange: { next in apply(next) },
            onReset: reset
        )
        .ignoresSafeArea(.container, edges: .vertical)
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .raftNavigationTitle(L10n.t("ios_settings_tab_bar", "Tab bar"))
        .accessibilityIdentifier("tab-bar-settings")
    }

    private func apply(_ next: TabLayout) {
        if reduceMotion {
            model.applyTabLayout(next)
        } else {
            withAnimation(.easeInOut(duration: 0.25)) { model.applyTabLayout(next) }
        }
    }

    private func reset() {
        guard !model.tabLayout.layout.isDefault else { return }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) {
            model.applyTabLayout(.default)
        }
        model.showToast(.success(L10n.t("ios_tabbar_reset_toast", "Tab bar reset")))
    }
}

private struct TabBarSettingsTable: UIViewControllerRepresentable {
    let layout: TabLayout
    let avatar: SlotAvatar
    let reduceMotion: Bool
    let onChange: (TabLayout) -> Void
    let onReset: () -> Void

    func makeUIViewController(context: Context) -> TabBarSettingsController {
        let controller = TabBarSettingsController(layout: layout)
        controller.avatar = avatar
        controller.onChange = onChange
        controller.onReset = onReset
        return controller
    }

    func updateUIViewController(_ controller: TabBarSettingsController, context: Context) {
        controller.onChange = onChange
        controller.onReset = onReset
        controller.reduceMotion = reduceMotion
        controller.avatar = avatar
        controller.show(layout)
    }
}

final class TabBarSettingsController: UITableViewController {
    private(set) var layout: TabLayout
    var onChange: ((TabLayout) -> Void)?
    var onReset: (() -> Void)?
    var reduceMotion = false
    var avatar: SlotAvatar?

    private static let rowId = "row"
    private static let resetId = "reset"
    private static let headerId = "header"

    init(layout: TabLayout) {
        self.layout = layout
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = .clear
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: Self.rowId)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: Self.resetId)
        tableView.register(UITableViewHeaderFooterView.self, forHeaderFooterViewReuseIdentifier: Self.headerId)
        tableView.isEditing = true
        tableView.allowsSelectionDuringEditing = true
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 50
        tableView.separatorInset = UIEdgeInsets(top: 0, left: 50, bottom: 0, right: 0)
        tableView.separatorColor = UIColor(Color.raftHairline)
        tableView.sectionHeaderTopPadding = 0
        tableView.accessibilityIdentifier = "tab-bar-table"
    }

    /// A new layout from outside (Reset, or another screen): reload what changed.
    func show(_ next: TabLayout) {
        guard next != layout else { return }
        let previous = layout
        layout = next
        guard isViewLoaded, tableView.window != nil else {
            if isViewLoaded { tableView.reloadData() }
            return
        }
        animateRows(from: previous, to: next)
    }

    /// Moves each row from its place in `previous` to its place in `next`.
    private func animateRows(from previous: TabLayout, to next: TabLayout) {
        guard !reduceMotion else {
            tableView.reloadData()
            return
        }
        tableView.performBatchUpdates {
            for tab in AppTab.allCases {
                guard let old = indexPath(of: tab, in: previous), let new = indexPath(of: tab, in: next), old != new else { continue }
                tableView.moveRow(at: old, to: new)
            }
        } completion: { [weak self] _ in
            self?.refreshVisibleCells()
        }
    }

    private func indexPath(of tab: AppTab, in layout: TabLayout) -> IndexPath? {
        guard let position = layout.position(of: tab) else { return nil }
        return IndexPath(row: position.index, section: position.section.rawValue)
    }

    private func tab(at indexPath: IndexPath) -> AppTab? {
        switch indexPath.section {
        case 0: layout.bar.indices.contains(indexPath.row) ? layout.bar[indexPath.row] : nil
        case 1: layout.more.indices.contains(indexPath.row) ? layout.more[indexPath.row] : nil
        default: nil
        }
    }

    private func refreshVisibleCells() {
        for indexPath in tableView.indexPathsForVisibleRows ?? [] where indexPath.section < 2 {
            if let cell = tableView.cellForRow(at: indexPath) { configure(cell, at: indexPath) }
        }
    }

    // MARK: Data

    override func numberOfSections(in tableView: UITableView) -> Int { 3 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: layout.bar.count
        case 1: layout.more.count
        default: 1
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 2 {
            let cell = tableView.dequeueReusableCell(withIdentifier: Self.resetId, for: indexPath)
            cell.contentConfiguration = UIHostingConfiguration {
                Text(verbatim: L10n.t("ios_tabbar_reset", "Reset to default"))
                    .raftFont(.grotesk(RaftFont.semibold, 16, relativeTo: .body))
                    .foregroundStyle(Color.raftTextPrimary)
                    .frame(maxWidth: .infinity, minHeight: 50)
            }
            .margins(.vertical, 0)
            cell.backgroundConfiguration = Self.cardBackground()
            cell.accessibilityTraits = .button
            cell.accessibilityLabel = L10n.t("ios_tabbar_reset", "Reset to default")
            cell.accessibilityIdentifier = "tab-bar-reset"
            return cell
        }
        let cell = tableView.dequeueReusableCell(withIdentifier: Self.rowId, for: indexPath)
        configure(cell, at: indexPath)
        return cell
    }

    private func configure(_ cell: UITableViewCell, at indexPath: IndexPath) {
        guard let tab = tab(at: indexPath) else { return }
        cell.contentConfiguration = UIHostingConfiguration {
            TabBarSettingsRow(tab: tab, avatar: avatar)
        }
        .margins(.vertical, 0)
        .margins(.horizontal, 14)
        cell.backgroundConfiguration = Self.cardBackground()
        cell.contentView.alpha = indexPath == displacedRow ? Self.displacedAlpha : 1
        cell.selectionStyle = .none
        cell.showsReorderControl = true
        cell.isAccessibilityElement = true
        let onBar = indexPath.section == 0
        let count = onBar ? layout.bar.count : layout.more.count
        cell.accessibilityLabel = onBar
            ? L10n.f("ios_tabbar_row_bar_a11y", "%1$@, on the tab bar, %2$d of %3$d", tab.title, indexPath.row + 1, count)
            : L10n.f("ios_tabbar_row_more_a11y", "%1$@, in other pages, %2$d of %3$d", tab.title, indexPath.row + 1, count)
        cell.accessibilityCustomActions = accessibilityActions(for: tab)
        cell.accessibilityIdentifier = "tab-bar-row-\(tab.rawValue)"
    }

    private static func cardBackground() -> UIBackgroundConfiguration {
        var background = UIBackgroundConfiguration.listGroupedCell()
        background.backgroundColor = UIColor(Color.raftCard)
        return background
    }

    // MARK: Headers and footers

    override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard section < 2 else { return nil }
        let view = tableView.dequeueReusableHeaderFooterView(withIdentifier: Self.headerId)
        let title = section == 0
            ? L10n.t("ios_tabbar_section_bar", "On the tab bar")
            : L10n.t("ios_tabbar_section_more", "Other pages")
        view?.contentConfiguration = UIHostingConfiguration {
            Text(verbatim: title)
                .raftFont(.footnoteStrong)
                .foregroundStyle(Color.raftTextSecondary)
                .textCase(nil)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 14)
                .padding(.bottom, 8)
                .padding(.top, section == 0 ? 18 : 26)
                .accessibilityAddTraits(.isHeader)
        }
        .margins(.all, 0)
        return view
    }

    override func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
        guard section == 0 else { return nil }
        let view = UITableViewHeaderFooterView(reuseIdentifier: nil)
        view.contentConfiguration = UIHostingConfiguration {
            Text(verbatim: L10n.t("ios_tabbar_footer", "Up to 3. Switch between the rest from the last tab."))
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextTertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 14)
                .padding(.top, 8)
        }
        .margins(.all, 0)
        return view
    }

    override func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        section == 0 ? UITableView.automaticDimension : (section == 1 ? 24 : 130)
    }

    override func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        section < 2 ? UITableView.automaticDimension : 0.01
    }

    override func tableView(_ tableView: UITableView, estimatedHeightForHeaderInSection section: Int) -> CGFloat {
        section == 0 ? 44 : (section == 1 ? 52 : 0.01)
    }

    override func tableView(_ tableView: UITableView, estimatedHeightForFooterInSection section: Int) -> CGFloat {
        section == 0 ? 34 : (section == 1 ? 24 : 130)
    }

    // MARK: Editing

    override func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle { .none }

    override func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool { false }

    override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool { indexPath.section < 2 }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool { indexPath.section == 2 }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 2 { onReset?() }
    }

    override func tableView(_ tableView: UITableView, targetIndexPathForMoveFromRowAt source: IndexPath, toProposedIndexPath proposed: IndexPath) -> IndexPath {
        var target = proposed
        if proposed.section >= 2 {
            let lastMore = layout.more.count - (source.section == 1 ? 1 : 0)
            target = IndexPath(row: max(0, lastMore), section: 1)
        }
        markDisplaced(dragging: source, to: target)
        return target
    }

    /// The row a drop here would push off the bar (or pull onto it) shows at 0.55 while the drag
    /// goes on: it is about to move (§16.2b rule 2).
    private var displacedRow: IndexPath?
    private static let displacedAlpha: CGFloat = 0.55

    private func markDisplaced(dragging source: IndexPath, to target: IndexPath) {
        var next: IndexPath?
        if let from = TabLayout.Section(rawValue: source.section), let to = TabLayout.Section(rawValue: target.section) {
            switch layout.moving(from: .init(section: from, index: source.row), to: .init(section: to, index: target.row)).displaced {
            case .pushedToMore(let tab), .pulledToBar(let tab): next = indexPath(of: tab, in: layout)
            case .none: next = nil
            }
        }
        guard next != displacedRow else { return }
        if let old = displacedRow { setAlpha(1, at: old, duration: 0.15) }
        if let next { setAlpha(Self.displacedAlpha, at: next, duration: 0.15) }
        displacedRow = next
    }

    private func setAlpha(_ alpha: CGFloat, at indexPath: IndexPath, duration: TimeInterval) {
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        if reduceMotion {
            cell.contentView.alpha = alpha
        } else {
            UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                cell.contentView.alpha = alpha
            }
        }
    }

    /// The finger lifted: the dimmed row (now in its new place) comes back to 1 over 0.25 s.
    private func clearDisplaced() {
        displacedRow = nil
        let cells = tableView.visibleCells.filter { $0.contentView.alpha < 1 }
        guard !cells.isEmpty else { return }
        if reduceMotion {
            cells.forEach { $0.contentView.alpha = 1 }
        } else {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                cells.forEach { $0.contentView.alpha = 1 }
            }
        }
    }

    override func tableView(_ tableView: UITableView, moveRowAt source: IndexPath, to destination: IndexPath) {
        guard let from = TabLayout.Section(rawValue: source.section), let to = TabLayout.Section(rawValue: destination.section),
              let dragged = tab(at: source) else { return }
        let result = layout.moving(from: .init(section: from, index: source.row), to: .init(section: to, index: destination.row))
        // The table now shows the dragged row moved; the layout also moved the displaced one.
        var shown = layout
        switch from {
        case .bar: shown.bar.remove(at: source.row)
        case .more: shown.more.remove(at: source.row)
        }
        switch to {
        case .bar: shown.bar.insert(dragged, at: min(destination.row, shown.bar.count))
        case .more: shown.more.insert(dragged, at: min(destination.row, shown.more.count))
        }
        layout = result.layout
        onChange?(result.layout)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.animateRows(from: shown, to: result.layout)
            self.clearDisplaced()
        }
    }

    // MARK: VoiceOver

    private func accessibilityActions(for tab: AppTab) -> [UIAccessibilityCustomAction] {
        var actions: [UIAccessibilityCustomAction] = []
        if let up = layout.movingUp(tab) {
            actions.append(UIAccessibilityCustomAction(name: L10n.t("ios_tabbar_move_up", "Move up")) { [weak self] _ in
                self?.applyAction(up, announce: nil)
                return true
            })
        }
        if let down = layout.movingDown(tab) {
            actions.append(UIAccessibilityCustomAction(name: L10n.t("ios_tabbar_move_down", "Move down")) { [weak self] _ in
                self?.applyAction(down, announce: nil)
                return true
            })
        }
        if let toBar = layout.movingToBar(tab) {
            actions.append(UIAccessibilityCustomAction(name: L10n.t("ios_tabbar_move_to_bar", "Move to tab bar")) { [weak self] _ in
                var text = L10n.f("ios_tabbar_moved_to_bar_a11y", "%1$@ moved to the tab bar", tab.title)
                if case .pushedToMore(let out) = toBar.displaced {
                    text += " " + L10n.f("ios_tabbar_moved_to_more_a11y", "%1$@ removed from the tab bar", out.title)
                }
                self?.applyAction(toBar.layout, announce: text)
                return true
            })
        }
        if let toMore = layout.movingToMore(tab) {
            actions.append(UIAccessibilityCustomAction(name: L10n.t("ios_tabbar_move_to_more", "Remove from tab bar")) { [weak self] _ in
                var text = L10n.f("ios_tabbar_moved_to_more_a11y", "%1$@ removed from the tab bar", tab.title)
                if case .pulledToBar(let pulled) = toMore.displaced {
                    text += " " + L10n.f("ios_tabbar_moved_to_bar_a11y", "%1$@ moved to the tab bar", pulled.title)
                }
                self?.applyAction(toMore.layout, announce: text)
                return true
            })
        }
        return actions
    }

    private func applyAction(_ next: TabLayout, announce: String?) {
        let previous = layout
        layout = next
        onChange?(next)
        animateRows(from: previous, to: next)
        if let announce {
            UIAccessibility.post(notification: .announcement, argument: announce)
        }
    }
}

/// A page's row: its bar icon in a 24 frame, its name, "Coming soon" on Artifacts.
private struct TabBarSettingsRow: View {
    let tab: AppTab
    var avatar: SlotAvatar?
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 22
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        HStack(spacing: 12) {
            icon
                .frame(width: 24)
            HStack(spacing: 4) {
                Text(verbatim: tab.title)
                    .raftFont(.rowTitleMedium)
                    .foregroundStyle(Color.raftTextPrimary)
                if !tab.isAvailable {
                    ComingSoonTag()
                }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 50)
    }

    @ViewBuilder private var icon: some View {
        if tab == .settings, let avatar {
            Image(uiImage: avatar.image(side: 22, scale: displayScale))
                .renderingMode(.original)
                .accessibilityHidden(true)
        } else {
            Image(systemName: tab.symbol(selected: false))
                .font(.system(size: min(iconSize, 33)))
                .foregroundStyle(Color.raftTextSecondary)
        }
    }
}
