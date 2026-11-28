import SwiftUI
import UIKit

// MARK: Pages as tabs (§16.1)

extension AppTab {
    var title: String {
        switch self {
        case .home: L10n.t("tab_home", "Home")
        case .activity: L10n.t("tab_activity", "Activity")
        case .tasks: L10n.t("ios_tab_tasks", "Tasks")
        case .agents: L10n.t("ios_tab_agents", "Agents")
        case .artifacts: L10n.t("ios_tab_artifacts", "Artifacts")
        case .saved: L10n.t("saved_title", "Saved")
        case .settings: L10n.t("tab_settings", "Settings")
        }
    }

    /// The SF Symbol on the bar and in the menu: outline unselected, filled selected (Activity's
    /// waveform has no fill; the bar draws it heavier).
    func symbol(selected: Bool) -> String {
        switch self {
        case .home: selected ? "house.fill" : "house"
        case .activity: "waveform.path.ecg"
        case .tasks: selected ? "checkmark.square.fill" : "checkmark.square"
        case .agents: selected ? "cpu.fill" : "cpu"
        case .artifacts: selected ? "doc.richtext.fill" : "doc.richtext"
        case .saved: selected ? "bookmark.fill" : "bookmark"
        case .settings: selected ? "gearshape.fill" : "gearshape"
        }
    }
}

/// A slot of the bar: one of the three pages on it, or More (always last).
enum TabSlot: Hashable {
    case page(AppTab)
    case more
}

/// The bar (§16.1, §16.2): the three pages of `TabLayout.bar`, then More, which shows the page
/// under More that is open (or was last) and opens the More menu. Each page has its own stack;
/// the More slot hosts the stack of the page it stands for, so the selected tab still holds
/// exactly one navigation stack (`TabBarSlide` finds it there).
struct MainTabView: View {
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale
    @State private var menu = MoreMenuController()

    private var layout: TabLayout { model.tabLayout.layout }

    private var activityUnread: Bool {
        guard workspace.channelList.phase == .loaded else { return false }
        if workspace.activity.phase == .loaded { return workspace.activity.unreadRowCount > 0 }
        return workspace.channelList.attentionCount > 0
    }

    /// Pages under More that want attention (Activity's unread dot).
    private var moreAttention: [AppTab] {
        layout.more.filter { $0 == .activity && activityUnread }
    }

    private var selection: Binding<TabSlot> {
        Binding(
            get: { model.isMoreSelected ? .more : .page(model.tab) },
            set: { slot in
                switch slot {
                case .page(let page):
                    menu.close(animated: false)
                    model.select(page)
                case .more:
                    // VoiceOver and keyboard: a touch on the More slot is taken by the hook first.
                    menu.open()
                }
            }
        )
    }

    var body: some View {
        TabView(selection: selection) {
            ForEach(layout.bar, id: \.self) { page in
                Tab(value: TabSlot.page(page)) {
                    PageStack(page: page)
                } label: {
                    label(for: page)
                }
                .accessibilityIdentifier(page.identifier)
                .accessibilityValue(page == .activity && activityUnread ? Text(L10n.t("tab_activity_unread_dot", "Unread activity")) : Text(verbatim: ""))
            }
            Tab(value: TabSlot.more) {
                PageStack(page: model.overflowTab)
                    .id(model.overflowTab)
            } label: {
                moreLabel
            }
            .accessibilityIdentifier("tab-more")
            .accessibilityLabel(Text(verbatim: L10n.f("ios_tab_more_a11y", "More, %1$@", model.overflowTab.title)))
            .accessibilityValue(moreAttention.isEmpty ? Text(verbatim: "") : Text(verbatim: L10n.f("ios_tab_more_unread_a11y", "New items in %1$@", ListFormatter.localizedString(byJoining: moreAttention.map(\.title)))))
        }
        .tint(.raftTextPrimary)
        .background {
            MoreSlotHook(controller: menu)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .overlay {
            MoreMenuOverlay(controller: menu, attention: Set(moreAttention))
        }
        .onAppear { configureMenu() }
        .onChange(of: layout) { configureMenu() }
        .onChange(of: model.tab) { menu.syncSelected(model.tab) }
        .onChange(of: model.moreMenuOpen) { _, open in
            if !open, menu.isOpen { menu.close() }
        }
    }

    private func configureMenu() {
        menu.rows = layout.more
        menu.selected = model.tab
        menu.onSelect = { [model] page in model.select(page) }
        menu.onSelectSlot = { [model] slot in
            if case .page(let page) = slot { model.select(page) }
        }
        menu.slots = layout.bar.map { TabSlot.page($0) } + [.more]
        menu.onOpenChange = { [model] open in model.moreMenuOpen = open }
    }

    @ViewBuilder
    private func label(for page: AppTab) -> some View {
        if page == .activity && activityUnread {
            Label {
                Text(verbatim: page.title)
            } icon: {
                Image(uiImage: ActivityTabImage.image(selected: model.tab == .activity, dark: scheme == .dark, scale: displayScale))
                    .renderingMode(.original)
            }
        } else {
            tabLabel(page.title, page.symbol(selected: model.tab == page))
        }
    }

    private var moreLabel: some View {
        let selected = model.isMoreSelected
        let page = model.overflowTab
        return Label {
            Text(verbatim: L10n.t("ios_tab_more", "More"))
        } icon: {
            Image(uiImage: MoreTabImage.image(
                symbol: page.symbol(selected: selected),
                selected: selected,
                vertical: menu.barIsVertical,
                dot: !moreAttention.isEmpty,
                dark: scheme == .dark,
                scale: displayScale
            ))
            .renderingMode(.original)
        }
    }

    /// The tab bar fills symbols by itself; `.none` keeps the outline for unselected tabs
    /// (only the selected one asks for `.fill`).
    private func tabLabel(_ title: String, _ symbol: String) -> some View {
        Label {
            Text(verbatim: title)
        } icon: {
            Image(systemName: symbol).environment(\.symbolVariants, .none)
        }
    }
}

/// One page's navigation stack and root screen.
private struct PageStack: View {
    let page: AppTab
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack(path: Binding(get: { model.path(for: page) }, set: { model.setPath($0, for: page) })) {
            root.routeDestinations()
        }
    }

    @ViewBuilder private var root: some View {
        switch page {
        case .home: HomeView()
        case .activity: ActivityView()
        case .tasks: TasksView()
        case .agents: AgentsView()
        case .artifacts: ArtifactsPlaceholderView()
        case .saved: SavedView()
        case .settings: SettingsView()
        }
    }
}

/// Artifacts is not built yet (§16.0): the page says so if it is put on the bar.
struct ArtifactsPlaceholderView: View {
    var body: some View {
        ScrollView {
            EmptyStateView(title: L10n.t("ios_tab_artifacts", "Artifacts"), detail: L10n.t("ios_tab_coming_soon", "Coming soon"), top: 160) {
                IllustrationSticker(systemImage: "doc.richtext", color: .raftStone, side: 64, symbolSize: 28)
            }
        }
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .raftNavigationTitle(L10n.t("ios_tab_artifacts", "Artifacts"))
    }
}

/// The More slot's icon (§16.2, 52z): the page it stands for, 3pt, then `chevron.up.chevron.down`
/// 9pt bold (on the vertical bar a chevron pointing at the content), centred on each other; the
/// pink attention square at the top right when a page under More wants attention. A bitmap like
/// `ActivityTabImage`: the bar would tint a template image and has no slot for two glyphs.
enum MoreTabImage {
    @MainActor private static var cache: [String: UIImage] = [:]

    @MainActor static func image(symbol: String, selected: Bool, vertical: Bool, dot: Bool, dark: Bool, scale: CGFloat) -> UIImage {
        let key = "\(symbol)|\(selected)|\(vertical)|\(dot)|\(dark)|\(scale)"
        if let hit = cache[key] { return hit }
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        let color = selected ? UIColor(Color.raftTextPrimary).resolvedColor(with: traits) : UIColor.label.resolvedColor(with: traits)
        let config = UIImage.SymbolConfiguration(textStyle: .body, scale: .large)
            .applying(UIImage.SymbolConfiguration(weight: .medium))
        let chevronName = vertical ? "chevron.left" : "chevron.up.chevron.down"
        guard let glyph = UIImage(systemName: symbol, withConfiguration: config)?.withTintColor(color, renderingMode: .alwaysOriginal),
              let chevron = UIImage(systemName: chevronName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .bold))?
                .withTintColor(color, renderingMode: .alwaysOriginal)
        else { return UIImage() }
        let spacing: CGFloat = 3
        let overhang: CGFloat = 4
        let content = CGSize(width: glyph.size.width + spacing + chevron.size.width, height: max(glyph.size.height, chevron.size.height))
        // Padded on both sides by the chevron's width so the page icon stays where a plain icon would be.
        let canvas = CGSize(width: content.width + chevron.size.width + spacing + overhang * 2, height: content.height + overhang * 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(scale, 1)
        let image = UIGraphicsImageRenderer(size: canvas, format: format).image { _ in
            let originX = (canvas.width - glyph.size.width) / 2
            let midY = canvas.height / 2
            glyph.draw(in: CGRect(x: originX, y: midY - glyph.size.height / 2, width: glyph.size.width, height: glyph.size.height))
            let chevronX = originX + glyph.size.width + spacing
            chevron.draw(in: CGRect(x: chevronX, y: midY - chevron.size.height / 2, width: chevron.size.width, height: chevron.size.height))
            if dot {
                let side: CGFloat = 8
                let rect = CGRect(x: min(chevronX + chevron.size.width - 2, canvas.width - side - 0.5), y: 0.5, width: side, height: side)
                let square = UIBezierPath(roundedRect: rect, cornerRadius: 2)
                UIColor(Color.raftPink).setFill()
                square.fill()
                square.lineWidth = 1
                UIColor(Color.raftInk).setStroke()
                square.stroke()
            }
        }.withRenderingMode(.alwaysOriginal)
        cache[key] = image
        return image
    }
}
