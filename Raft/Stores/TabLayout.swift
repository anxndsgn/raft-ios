import Foundation
import Observation

/// The app's pages (§16.1). Each is a tab with its own navigation stack, either on the bar or
/// under More.
enum AppTab: String, Hashable, CaseIterable, Codable, Sendable {
    case home
    case activity
    case tasks
    case agents
    case computers
    case artifacts
    case saved
    case settings

    /// All tabs are available.
    var isAvailable: Bool { true }

    /// The accessibility identifier of its bar slot or menu row.
    var identifier: String { "tab-\(rawValue)" }
}

/// Which pages sit on the bar (always 3, then More) and which under More, top to bottom
/// (§16.1). Saved on this device only, as JSON under `tabLayout`.
struct TabLayout: Equatable, Sendable {
    static let barCount = 3

    var bar: [AppTab]
    var more: [AppTab]

    static let `default` = TabLayout(bar: [.home, .activity, .tasks], more: [.agents, .computers, .artifacts, .saved, .settings])

    /// Repaired: duplicates dropped (the first place wins), missing pages added (`.computers`
    /// right after `.agents` when `.agents` is under More, others appended to the end of More),
    /// then the bar filled from the top of More up to 3; bar overflow goes to the top of More.
    func normalized() -> TabLayout {
        var seen = Set<AppTab>()
        var bar = self.bar.filter { seen.insert($0).inserted }
        var more = self.more.filter { seen.insert($0).inserted }
        for tab in AppTab.allCases where !seen.contains(tab) {
            if tab == .computers, let agentsIndex = more.firstIndex(of: .agents) {
                more.insert(.computers, at: agentsIndex + 1)
            } else {
                more.append(tab)
            }
        }
        if bar.count > Self.barCount {
            more.insert(contentsOf: bar[Self.barCount...], at: 0)
            bar = Array(bar.prefix(Self.barCount))
        }
        while bar.count < Self.barCount, !more.isEmpty { bar.append(more.removeFirst()) }
        return TabLayout(bar: bar, more: more)
    }

    var isDefault: Bool { self == .default }

    /// The page in the last slot (§16.2c): the remembered one while it is under More and can be
    /// opened; nothing remembered → Settings (the default) when it is under More; otherwise (moved
    /// onto the bar, unreadable) the first page under More that can be opened.
    func slotPage(remembered raw: String?) -> AppTab {
        if let raw {
            if let page = AppTab(rawValue: raw), more.contains(page), page.isAvailable { return page }
        } else if more.contains(.settings) {
            return .settings
        }
        return more.first(where: \.isAvailable) ?? more.first ?? .settings
    }

    func contains(onBar tab: AppTab) -> Bool { bar.contains(tab) }

    // MARK: Moves (Settings › Tab bar, §16.2b)

    enum Section: Int, Sendable { case bar = 0, more = 1 }

    struct Position: Equatable, Sendable {
        var section: Section
        var index: Int
    }

    /// What a move did besides the dragged page: a page pushed off the bar (to the top of More)
    /// or pulled onto it (from the top of More).
    enum Displacement: Equatable, Sendable {
        case none
        case pushedToMore(AppTab)
        case pulledToBar(AppTab)
    }

    func position(of tab: AppTab) -> Position? {
        if let index = bar.firstIndex(of: tab) { return Position(section: .bar, index: index) }
        if let index = more.firstIndex(of: tab) { return Position(section: .more, index: index) }
        return nil
    }

    /// The layout after the row at `from` is dropped at `to` (`to.index` counted after the row
    /// left its place, as `UITableView` reports a move). The bar keeps exactly 3:
    /// - dropped onto the bar: the bar's last page goes to the top of More (the original 3rd when
    ///   the drop was in the last slot);
    /// - dragged off the bar: the top of More (other than the dragged page) fills the 3rd slot.
    func moving(from: Position, to: Position) -> (layout: TabLayout, displaced: Displacement) {
        var bar = self.bar
        var more = self.more
        let tab: AppTab
        switch from.section {
        case .bar:
            guard bar.indices.contains(from.index) else { return (self, .none) }
            tab = bar.remove(at: from.index)
        case .more:
            guard more.indices.contains(from.index) else { return (self, .none) }
            tab = more.remove(at: from.index)
        }
        switch to.section {
        case .bar: bar.insert(tab, at: min(max(to.index, 0), bar.count))
        case .more: more.insert(tab, at: min(max(to.index, 0), more.count))
        }
        var displaced = Displacement.none
        if bar.count > Self.barCount {
            let insertedAt = bar.firstIndex(of: tab) ?? bar.count - 1
            let out = insertedAt == bar.count - 1 ? bar.remove(at: bar.count - 2) : bar.removeLast()
            more.insert(out, at: 0)
            displaced = .pushedToMore(out)
        } else if bar.count < Self.barCount {
            if let index = more.firstIndex(where: { $0 != tab }) {
                let pulled = more.remove(at: index)
                bar.append(pulled)
                displaced = .pulledToBar(pulled)
            }
        }
        return (TabLayout(bar: bar, more: more).normalized(), displaced)
    }

    /// One place up within its section (accessibility "Move up").
    func movingUp(_ tab: AppTab) -> TabLayout? {
        guard let position = position(of: tab), position.index > 0 else { return nil }
        return moving(from: position, to: Position(section: position.section, index: position.index - 1)).layout
    }

    /// One place down within its section (accessibility "Move down").
    func movingDown(_ tab: AppTab) -> TabLayout? {
        guard let position = position(of: tab) else { return nil }
        let count = position.section == .bar ? bar.count : more.count
        guard position.index < count - 1 else { return nil }
        return moving(from: position, to: Position(section: position.section, index: position.index + 1)).layout
    }

    /// Onto the bar's last slot ("Move to tab bar"): the bar's 3rd page goes to the top of More.
    func movingToBar(_ tab: AppTab) -> (layout: TabLayout, displaced: Displacement)? {
        guard let position = position(of: tab), position.section == .more else { return nil }
        return moving(from: position, to: Position(section: .bar, index: bar.count))
    }

    /// To the top of More ("Move to More"): the top of More takes its place on the bar.
    func movingToMore(_ tab: AppTab) -> (layout: TabLayout, displaced: Displacement)? {
        guard let position = position(of: tab), position.section == .bar else { return nil }
        return moving(from: position, to: Position(section: .more, index: 0))
    }
}

extension TabLayout: Codable {
    private enum CodingKeys: String, CodingKey { case bar, more }

    /// Unknown page names are dropped (a newer build's page read by an older one).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bar = (c.lenient(.bar, as: [String].self) ?? []).compactMap(AppTab.init(rawValue:))
        more = (c.lenient(.more, as: [String].self) ?? []).compactMap(AppTab.init(rawValue:))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(bar.map(\.rawValue), forKey: .bar)
        try c.encode(more.map(\.rawValue), forKey: .more)
    }

    /// The saved JSON text, normalized; the default when missing or unreadable.
    static func decode(_ text: String?) -> TabLayout {
        guard let text, let data = text.data(using: .utf8),
              let layout = try? JSONDecoder().decode(TabLayout.self, from: data) else { return .default }
        return layout.normalized()
    }

    var jsonText: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// The saved tab layout (`@AppStorage("tabLayout")`, JSON text). Every change is written at once.
@MainActor
@Observable
final class TabLayoutStore {
    static let key = "tabLayout"

    /// The last slot's page, saved on this device (§16.2c).
    static let slotKey = "lastSlotTab"

    private(set) var layout: TabLayout
    private var rememberedSlot: String?
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        layout = TabLayout.decode(defaults.string(forKey: Self.key))
        rememberedSlot = defaults.string(forKey: Self.slotKey)
    }

    /// The page the last slot stands for (survives a cold start).
    var slotPage: AppTab { layout.slotPage(remembered: rememberedSlot) }

    /// `page` was opened from the menu (or otherwise shown under More): the slot keeps it.
    func rememberSlot(_ page: AppTab) {
        guard layout.more.contains(page), page.isAvailable, rememberedSlot != page.rawValue else { return }
        rememberedSlot = page.rawValue
        defaults.set(page.rawValue, forKey: Self.slotKey)
    }

    func set(_ next: TabLayout) {
        let normalized = next.normalized()
        guard normalized != layout else { return }
        layout = normalized
        defaults.set(normalized.jsonText, forKey: Self.key)
    }

    /// Back to the default. False when it already was.
    @discardableResult
    func reset() -> Bool {
        guard !layout.isDefault else { return false }
        set(.default)
        return true
    }

    /// Kept in memory only (tests, previews).
    static func inMemory(_ layout: TabLayout = .default) -> TabLayoutStore {
        let suite = "raft.tabLayout.\(UUID().uuidString)"
        let store = TabLayoutStore(defaults: UserDefaults(suiteName: suite) ?? .standard)
        store.set(layout)
        return store
    }
}
