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
        case .computers: L10n.t("ios_tab_computers", "Computers")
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
        case .computers: "desktopcomputer"
        case .artifacts: selected ? "doc.richtext.fill" : "doc.richtext"
        case .saved: selected ? "bookmark.fill" : "bookmark"
        case .settings: selected ? "gearshape.fill" : "gearshape"
        }
    }
}

/// A slot of the bar: one of the three pages on it, or the last slot (§16.2c), which stands
/// for one page under More and switches pages through the menu.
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
    @State private var avatarPhoto: UIImage?

    private var layout: TabLayout { model.tabLayout.layout }

    /// The signed-in account, for Settings' icon (§16.2: the account avatar, not a gear).
    private var me: Persona {
        let user = model.session.user
        let name = user?.displayName ?? user?.name ?? ""
        return workspace.directory.persona(type: "user", id: user?.id ?? "", name: name, avatarURL: user?.avatarUrl)
    }

    private var slotAvatar: SlotAvatar { SlotAvatar(persona: me, photo: avatarPhoto) }

    private var activityUnread: Bool {
        guard workspace.channelList.phase == .loaded else { return false }
        if workspace.activity.phase == .loaded { return workspace.activity.unreadRowCount > 0 }
        return workspace.channelList.attentionCount > 0
    }

    private var computersAttentionCount: Int {
        workspace.computers.canViewMachines ? workspace.computers.actionableAttentionCount : 0
    }

    /// Pages under More visible to this person (Guests don't have `viewMachines`, §22.1.1).
    private var visibleMoreRows: [AppTab] {
        layout.more.filter { $0 != .computers || workspace.computers.canViewMachines }
    }

    /// Pages under More that want attention (Activity's unread dot, Computers' attention count).
    private var moreAttention: [AppTab] {
        visibleMoreRows.filter {
            ($0 == .activity && activityUnread) || ($0 == .computers && computersAttentionCount > 0)
        }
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
                    menu.close(animated: false)
                    selectLastSlot()
                }
            }
        )
    }

    var body: some View {
        tabShell
            .onAppear { configureMenu() }
            .task(id: workspace.identityKey) {
                if workspace.computers.canViewMachines, workspace.computers.phase == .idle {
                    await workspace.computers.load()
                }
            }
            .task(id: me.imageURL) {
                guard let url = me.imageURL else {
                    avatarPhoto = nil
                    return
                }
                avatarPhoto = AvatarImageCache.shared.image(for: url)
                if avatarPhoto == nil { avatarPhoto = await AvatarImageCache.shared.load(url) }
            }
            .onChange(of: slotAvatar) { menu.settingsAvatar = slotAvatar }
            .onChange(of: layout) { configureMenu() }
            .onChange(of: workspace.computers.serverRole) { configureMenu() }
            .onChange(of: model.tab) {
                menu.syncSelected(model.tab)
                syncSlot()
            }
            .onChange(of: model.overflowTab) { syncSlot() }
            .onChange(of: slotAtRoot) { syncSlot() }
            .onChange(of: model.moreMenuOpen) { _, open in
                if !open, menu.isOpen { menu.close() }
            }
            .task(id: artifactPrewarmKey) {
                prewarmArtifactViewerIfNeeded()
            }
    }

    private var tabShell: some View {
        tabs
            .tint(.raftTextPrimary)
            .background {
                MoreSlotHook(controller: menu)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .overlay {
                MoreMenuOverlay(controller: menu, attention: Set(moreAttention), computersAttentionCount: computersAttentionCount)
            }
    }

    private func prewarmArtifactViewerIfNeeded() {
        guard workspace.artifactFlags.isArtifactsEnabled,
              let accessToken = model.session.session?.tokens.accessToken,
              !accessToken.isEmpty else { return }
        let scope = ArtifactViewerScope(
            webBaseURL: model.core.environment.webURL,
            environmentId: model.core.environment.id,
            accountId: workspace.accountId,
            serverId: workspace.serverId,
            isDark: scheme == .dark
        )
        ArtifactViewerKeepAlivePool.shared.prewarmIfNeeded(
            scope: scope,
            webBaseURL: model.core.environment.webURL,
            lang: Locale.current.identifier,
            accessToken: accessToken,
            serverSlug: model.servers.selectedServer?.slug
        )
    }

    private var artifactPrewarmKey: String {
        let tokenHash = (model.session.session?.tokens.accessToken).map(ArtifactViewerKeepAlivePool.tokenHash) ?? 0
        return "\(workspace.accountId)|\(workspace.serverId)|\(workspace.currentUserId)|\(workspace.artifactFlags.isArtifactsEnabled)|\(scheme == .dark)|\(model.core.environment.id)|\(tokenHash)"
    }

    private var slotAtRoot: Bool { model.path(for: model.overflowTab).isEmpty }

    private var tabs: some View {
        TabView(selection: selection) {
            ForEach(layout.bar, id: \.self) { page in
                Tab(value: TabSlot.page(page)) {
                    PageStack(page: page, menu: menu)
                } label: {
                    label(for: page)
                }
                .accessibilityIdentifier(page.identifier)
                .accessibilityValue(page == .activity && activityUnread ? Text(L10n.t("tab_activity_unread_dot", "Unread activity")) : Text(verbatim: ""))
            }
            lastSlot
        }
    }

    private var lastSlot: some TabContent<TabSlot> {
        Tab(value: TabSlot.more) {
            PageStack(page: model.overflowTab, menu: menu)
                .id(model.overflowTab)
        } label: {
            moreLabel
        }
        .accessibilityIdentifier("tab-more")
        .accessibilityLabel(Text(verbatim: model.overflowTab.title))
        .accessibilityHint(Text(verbatim: slotHint))
        .accessibilityValue(Text(verbatim: slotValue))
    }

    /// The last slot, tapped (or activated) while showing: another tab is on screen → its page;
    /// its page is on screen in a pushed page → back to the root; at the root → the menu (§16.2c 3).
    private func selectLastSlot() {
        let page = model.overflowTab
        if !model.isMoreSelected {
            model.select(page)
        } else if !model.path(for: page).isEmpty {
            model.popToRoot()
        } else {
            menu.open()
        }
    }

    private func syncSlot() {
        menu.slotPage = model.overflowTab
        menu.slotSelected = model.isMoreSelected
        menu.slotAtRoot = slotAtRoot
    }

    private var slotHint: String {
        model.isMoreSelected
            ? L10n.t("ios_tab_last_slot_hint_selected_a11y", "Switches pages")
            : L10n.t("ios_tab_last_slot_hint_unselected_a11y", "Opens this page. Touch and hold to switch pages.")
    }

    private var slotValue: String {
        guard !moreAttention.isEmpty else { return "" }
        return L10n.f("ios_tab_more_unread_a11y", "New items in %1$@", ListFormatter.localizedString(byJoining: moreAttention.map(\.title)))
    }

    private func configureMenu() {
        syncSlot()
        menu.settingsAvatar = slotAvatar
        menu.rows = visibleMoreRows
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
        } else if page == .settings {
            Label {
                Text(verbatim: page.title)
            } icon: {
                Image(uiImage: slotAvatar.image(side: 24, scale: displayScale))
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
            Text(verbatim: page.title)
        } icon: {
            Image(uiImage: MoreTabImage.image(
                symbol: page.symbol(selected: selected),
                avatar: page == .settings ? slotAvatar : nil,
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
    let menu: MoreMenuController
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack(path: Binding(get: { model.path(for: page) }, set: { model.setPath($0, for: page) })) {
            root.routeDestinations()
        }
        .background {
            MoreTabBarAnchor(controller: menu)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var root: some View {
        switch page {
        case .home: HomeView()
        case .activity: ActivityView()
        case .tasks: TasksView()
        case .agents: AgentsView()
        case .computers: ComputersView()
        case .artifacts: ArtifactsHomeView()
        case .saved: SavedView()
        case .settings: SettingsView()
        }
    }
}

/// The last slot's icon (§16.2c): the page it stands for, 3pt, then `chevron.up.chevron.down`
/// 9pt bold (on the vertical bar a chevron pointing at the content), centred on each other; the
/// pink attention square at the top right when a page under More wants attention. A bitmap like
/// `ActivityTabImage`: the bar would tint a template image and has no slot for two glyphs.
enum MoreTabImage {
    @MainActor private static var cache: [String: UIImage] = [:]

    @MainActor static func clearCache() {
        cache.removeAll()
    }

    @MainActor static func image(symbol: String, avatar: SlotAvatar? = nil, selected: Bool, vertical: Bool, dot: Bool, dark: Bool, scale: CGFloat) -> UIImage {
        let key = "\(avatar.map { "avatar:\($0.initials):\($0.photo.map { ObjectIdentifier($0).hashValue } ?? 0)" } ?? symbol)|\(selected)|\(vertical)|\(dot)|\(dark)|\(scale)"
        if let hit = cache[key] { return hit }
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        let color = selected ? UIColor(Color.raftTextPrimary).resolvedColor(with: traits) : UIColor.label.resolvedColor(with: traits)
        let config = UIImage.SymbolConfiguration(textStyle: .body, scale: .large)
            .applying(UIImage.SymbolConfiguration(weight: .medium))
        let chevronName = vertical ? "chevron.left" : "chevron.up.chevron.down"
        let pageGlyph = avatar.map { $0.image(side: 24, scale: scale) }
            ?? UIImage(systemName: symbol, withConfiguration: config)?.withTintColor(color, renderingMode: .alwaysOriginal)
        guard let glyph = pageGlyph,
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

/// The account avatar where Settings shows as a page icon (§16.2: the last slot, its menu row,
/// Settings › Tab bar): the sticker avatar drawn as a bitmap — corner 4, 1.5 ink stroke,
/// lavender with initials in SG Bold 10, or the photo.
struct SlotAvatar: Equatable {
    var initials: String
    var photo: UIImage?

    init(persona: Persona, photo: UIImage?) {
        initials = persona.initials
        self.photo = photo
    }

    static func == (lhs: SlotAvatar, rhs: SlotAvatar) -> Bool {
        lhs.initials == rhs.initials && lhs.photo === rhs.photo
    }

    @MainActor private static var cache: [String: UIImage] = [:]

    @MainActor static func clearCache() {
        cache.removeAll()
    }

    @MainActor func image(side: CGFloat, scale: CGFloat) -> UIImage {
        let key = "\(initials)|\(photo.map { ObjectIdentifier($0).hashValue } ?? 0)|\(side)|\(scale)"
        if let hit = Self.cache[key] { return hit }
        let image = render(side: side, scale: scale)
        if Self.cache.count > 32 { Self.cache.removeAll() }
        Self.cache[key] = image
        return image
    }

    @MainActor private func render(side: CGFloat, scale: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(scale, 1)
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        let light = UITraitCollection(userInterfaceStyle: .light)
        return UIGraphicsImageRenderer(size: rect.size, format: format).image { _ in
            let shape = UIBezierPath(roundedRect: rect, cornerRadius: 4)
            shape.addClip()
            UIColor(Color.raftLavender).resolvedColor(with: light).setFill()
            shape.fill()
            let ink = UIColor(Color.raftInk).resolvedColor(with: light)
            if let photo {
                let inner = rect.insetBy(dx: 1.5, dy: 1.5)
                UIGraphicsGetCurrentContext()?.saveGState()
                UIBezierPath(roundedRect: inner, cornerRadius: 1.5).addClip()
                let ratio = max(inner.width / max(photo.size.width, 1), inner.height / max(photo.size.height, 1))
                let size = CGSize(width: photo.size.width * ratio, height: photo.size.height * ratio)
                photo.draw(in: CGRect(x: inner.midX - size.width / 2, y: inner.midY - size.height / 2, width: size.width, height: size.height))
                UIGraphicsGetCurrentContext()?.restoreGState()
            } else if !initials.isEmpty {
                let font = UIFont(name: RaftFont.bold, size: 10 * side / 24) ?? .systemFont(ofSize: 10 * side / 24, weight: .bold)
                let text = NSAttributedString(string: initials, attributes: [.font: font, .foregroundColor: ink, .kern: -0.2])
                let size = text.size()
                text.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
            }
            let border = UIBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 3.25)
            border.lineWidth = 1.5
            ink.setStroke()
            border.stroke()
        }.withRenderingMode(.alwaysOriginal)
    }
}
