import SwiftUI
import UIKit

/// One of the filter bar's four filters (§15.12 §7).
enum TaskFilterKind: String, CaseIterable, Sendable {
    case status
    case channel
    case assignee
    case creator

    /// The chip's name while nothing is picked: "Status", "Channel", "Assignee", "Creator".
    var title: String {
        switch self {
        case .status: L10n.t("ios_tasks_filter_chip_status", "Status")
        case .channel: L10n.t("ios_tasks_filter_chip_channel", "Channel")
        case .assignee: L10n.t("ios_tasks_filter_chip_assignee", "Assignee")
        case .creator: L10n.t("ios_tasks_filter_chip_creator", "Creator")
        }
    }

    /// The ✕ beside a set chip.
    var removeLabel: String {
        switch self {
        case .status: L10n.t("ios_tasks_remove_filter_status", "Remove status filter")
        case .channel: L10n.t("ios_tasks_remove_filter_channel", "Remove channel filter")
        case .assignee: L10n.t("ios_tasks_remove_filter_assignee", "Remove assignee filter")
        case .creator: L10n.t("ios_tasks_remove_filter_creator", "Remove creator filter")
        }
    }

    /// A set chip for VoiceOver: "Status filter: Todo, In progress".
    func accessibilityValue(_ list: String) -> String {
        switch self {
        case .status: L10n.f("ios_tasks_filter_a11y_status", "Status filter: %1$@", list)
        case .channel: L10n.f("ios_tasks_filter_a11y_channel", "Channel filter: %1$@", list)
        case .assignee: L10n.f("ios_tasks_filter_a11y_assignee", "Assignee filter: %1$@", list)
        case .creator: L10n.f("ios_tasks_filter_a11y_creator", "Creator filter: %1$@", list)
        }
    }
}

enum TaskFilterStrings {
    static var view: String { L10n.t("ios_tasks_view_menu", "View") }
    static var viewHint: String { L10n.t("ios_tasks_view_menu_hint", "Switches between list and board") }
    static var viewList: String { L10n.t("ios_tasks_view_option_list", "List") }
    static var viewBoard: String { L10n.t("ios_tasks_view_option_board", "Board") }
    static var noTasks: String { L10n.t("ios_tasks_board_empty_column", "No tasks") }
    static var searchAssignees: String { L10n.t("ios_tasks_search_assignees", "Search assignees") }
    static var searchCreators: String { L10n.t("ios_tasks_search_creators", "Search creators") }

    static func sortA11y(_ sort: TaskSort) -> String {
        L10n.f("ios_tasks_sort_a11y", "Sort: %1$@", TaskFilterLabels.sortTitle(sort))
    }

    /// The chip's words: its name when unset, the value when one is picked ("Todo",
    /// "#ship-mobile", "Ruby"), "Status 2" for several.
    static func chipTitle(_ kind: TaskFilterKind, values: [String]) -> String {
        switch values.count {
        case 0: kind.title
        case 1: values[0]
        default: L10n.f("ios_tasks_filter_chip_count", "%1$@ %2$d", kind.title, values.count)
        }
    }

    /// The chip for VoiceOver: its name when unset, else "Status filter: Todo, In progress"
    /// with the values joined by the system list format.
    static func chipA11y(_ kind: TaskFilterKind, values: [String], locale: Locale = appLocale) -> String {
        guard !values.isEmpty else { return kind.title }
        return kind.accessibilityValue(list(values, locale: locale))
    }

    /// "Todo, In progress" (en) / 「待办、进行中」: the system list format, narrow (no "and").
    static func list(_ values: [String], locale: Locale = appLocale) -> String {
        values.formatted(.list(type: .and, width: .narrow).locale(locale))
    }

    /// The language the app's strings are shown in (not the region's).
    static var appLocale: Locale {
        Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
    }
}

/// The words for the active filters: "Todo", "#ship-mobile", "Ruby". Statuses read in
/// workflow order.
struct TaskFilterLabels {
    /// Channel id → name (without `#`).
    var channelName: (String) -> String?
    /// An assignee or creator filter → a person's or agent's name.
    var actorName: (AssigneeFilter) -> String?

    func statusNames(_ statuses: Set<TaskStatus>) -> [String] {
        TaskStatus.allCases.filter { statuses.contains($0) && $0 != .unknown }.map(\.name)
    }

    /// Channel names without `#`, in the order picked (unknown ids left out).
    func channelNames(_ ids: [String]) -> [String] {
        ids.compactMap(channelName)
    }

    func actorNames(_ filters: [AssigneeFilter]) -> [String] {
        filters.map { filter in
            if case .unassigned = filter { return TaskStrings.unassigned }
            return actorName(filter) ?? "?"
        }
    }

    func statuses(_ statuses: Set<TaskStatus>) -> String? {
        let names = statusNames(statuses)
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    func channels(_ ids: [String]) -> String? {
        let names = channelNames(ids).map { "#" + $0 }
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    func assignees(_ filters: [AssigneeFilter]) -> String? {
        let names = actorNames(filters)
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    static func sortTitle(_ sort: TaskSort) -> String {
        switch sort {
        case .activity: L10n.t("ios_tasks_sort_recent", "Recently updated")
        case .activityAsc: L10n.t("ios_tasks_sort_least", "Least recently updated")
        case .created: L10n.t("ios_tasks_sort_created", "Recently created")
        }
    }

    /// Names from the channel list, the directory, and the tasks held (assignees and creators).
    @MainActor static func live(_ workspace: Workspace) -> TaskFilterLabels {
        let list = workspace.channelList
        let store = workspace.taskStore
        let directory = workspace.directory
        return TaskFilterLabels(
            channelName: { id in
                list.channel(id: id)?.name ?? store.items.values.first { $0.channelId == id }?.channelName
            },
            actorName: { filter in
                let type: String
                let id: String
                switch filter {
                case .unassigned: return TaskStrings.unassigned
                case .user(let value): (type, id) = ("user", value)
                case .agent(let value): (type, id) = ("agent", value)
                }
                let known = store.items.values.lazy
                    .flatMap { [$0.assignee, $0.creator] }
                    .compactMap { $0 }
                    .first { $0.type == type && $0.id == id }?.name
                let name = directory.persona(type: type, id: id, name: known).name
                return name == "?" ? known : name
            }
        )
    }
}

/// The filter bar (§15.12 §7, 45 / 45h / 45i): Status · Channel · Assignee · Creator · sort ·
/// Clear all, one row that scrolls sideways under the search field. An unset chip is a glass
/// capsule with a chevron; a set one is solid ink with its value and a ✕ that clears it (the
/// rest of the chip opens the picker again). Status and sort are system menus; Channel,
/// Assignee and Creator open their sheets (`open`). The sort chip turns solid away from the
/// default, without a ✕. Clear all drops the four filters, not the search or the sort.
struct TaskFilterBar: View {
    @Binding var filters: TaskFilters
    @Binding var sort: TaskSort
    let labels: TaskFilterLabels
    /// Off on a channel's own list (41).
    var showsChannel = true
    let open: (TaskFilterKind) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    /// The chips' 32pt capsules sit in 44pt hit rows: 6 above and below, outside the layout.
    private static let band: CGFloat = 6

    // The row ends at the page's own edges: a sideways scroll view reaches out into the
    // leading/trailing safe areas, so on the Duo folded the last chip ran on under the rail and
    // its list/board button (review). The ZStack's frame stays inside the safe area (the scroll
    // view reaches past it, the stack does not); clipping the stack cuts the row sideways only,
    // leaving the 44pt hit band and the glass above and below alone.
    var body: some View {
        ZStack { row }
            .clipShape(SidewaysClip(outset: Self.band + 8))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("tasks-filter-bar")
    }

    private var row: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                statusChip
                if showsChannel {
                    sheetChip(.channel, values: labels.channelNames(filters.channelIds).map { "#" + $0 }, spoken: labels.channelNames(filters.channelIds)) {
                        filters.channelIds = []
                    }
                }
                sheetChip(.assignee, values: labels.actorNames(filters.assignees)) {
                    filters.assignees = []
                }
                sheetChip(.creator, values: labels.actorNames(filters.creators)) {
                    filters.creators = []
                }
                sortChip
                if !filters.isEmpty {
                    clearAll
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, Self.band)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, -Self.band)
    }

    // MARK: Chips

    private var statusChip: some View {
        let values = labels.statusNames(filters.statuses)
        return chip(.status, values: values, spoken: values) {
            Menu {
                ForEach(TaskStatus.menuOrder, id: \.self) { status in
                    Toggle(isOn: statusBinding(status)) {
                        Label {
                            Text(verbatim: status.name)
                        } icon: {
                            Image(uiImage: TaskStatusSquare.image(status: status, dark: scheme == .dark, scale: displayScale))
                                .renderingMode(.original)
                        }
                    }
                    .menuActionDismissBehavior(.disabled)
                }
            } label: {
                chipLabel(.status, values: values)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
        }
    }

    /// Channel, Assignee, Creator: a tap opens the sheet.
    private func sheetChip(_ kind: TaskFilterKind, values: [String], spoken: [String]? = nil, clear: @escaping () -> Void) -> some View {
        chip(kind, values: values, spoken: spoken ?? values, clear: clear) {
            Button {
                open(kind)
            } label: {
                chipLabel(kind, values: values)
            }
            .buttonStyle(.plain)
        }
    }

    /// A chip: its opener (menu or button) and, when set, the ✕ beside it, on one capsule.
    private func chip<Opener: View>(
        _ kind: TaskFilterKind,
        values: [String],
        spoken: [String],
        clear: (() -> Void)? = nil,
        @ViewBuilder opener: () -> Opener
    ) -> some View {
        let set = !values.isEmpty
        let clear = clear ?? { clearFilter(kind) }
        return HStack(spacing: 0) {
            opener()
                .accessibilityLabel(Text(verbatim: TaskFilterStrings.chipA11y(kind, values: spoken)))
                .accessibilityIdentifier("tasks-filter-\(kind.rawValue)")
            if set {
                Button(action: clear) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.raftCanvas.opacity(0.7))
                        .padding(.leading, 4)
                        .padding(.trailing, 12)
                        .frame(minHeight: 32)
                        .hitBand(Self.band)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: kind.removeLabel))
                .accessibilityIdentifier("tasks-filter-\(kind.rawValue)-clear")
            }
        }
        .frame(minHeight: 32)
        .fixedSize(horizontal: true, vertical: false)
        .modifier(ChipSurface(solid: set))
    }

    private func chipLabel(_ kind: TaskFilterKind, values: [String]) -> some View {
        let set = !values.isEmpty
        return HStack(spacing: 5) {
            Text(verbatim: TaskFilterStrings.chipTitle(kind, values: values))
                .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                .foregroundStyle(set ? Color.raftCanvas : Color.raftTextPrimary)
                .lineLimit(1)
            if !set {
                chevron(solid: false)
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, set ? 2 : 12)
        .frame(minHeight: 32)
        .hitBand(Self.band)
    }

    private func chevron(solid: Bool) -> some View {
        Image(systemName: "chevron.down")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(solid ? Color.raftCanvas.opacity(0.7) : Color.raftTextSecondary)
            .accessibilityHidden(true)
    }

    private var sortChip: some View {
        let solid = sort != .activity
        let title = TaskFilterLabels.sortTitle(sort)
        return Menu {
            Picker(selection: $sort) {
                ForEach(TaskSort.allCases, id: \.self) { option in
                    Text(verbatim: TaskFilterLabels.sortTitle(option)).tag(option)
                }
            } label: {
                Text(L10n.t("ios_tasks_sort", "Sort"))
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 13, weight: .regular))
                    .accessibilityHidden(true)
                Text(verbatim: title)
                    .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                    .lineLimit(1)
                chevron(solid: solid)
            }
            .foregroundStyle(solid ? Color.raftCanvas : Color.raftTextPrimary)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .hitBand(Self.band)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .modifier(ChipSurface(solid: solid))
        .accessibilityLabel(Text(verbatim: TaskFilterStrings.sortA11y(sort)))
        .accessibilityIdentifier("tasks-filter-sort")
    }

    private var clearAll: some View {
        Button {
            filters.clear()
        } label: {
            Text(verbatim: TaskListStrings.clearAll)
                .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                .foregroundStyle(Color.raftTextSecondary)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .frame(minHeight: 32)
                .hitBand(Self.band)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityIdentifier("tasks-filter-clear-all")
    }

    // MARK: Values

    private func clearFilter(_ kind: TaskFilterKind) {
        switch kind {
        case .status: filters.statuses = []
        case .channel: filters.channelIds = []
        case .assignee: filters.assignees = []
        case .creator: filters.creators = []
        }
    }

    private func statusBinding(_ status: TaskStatus) -> Binding<Bool> {
        Binding {
            filters.statuses.contains(status)
        } set: { on in
            if on { filters.statuses.insert(status) } else { filters.statuses.remove(status) }
        }
    }
}

/// An unset chip on glass; a set one solid: `raftInk` (light) or `raftTextPrimary` (dark).
private struct ChipSurface: ViewModifier {
    let solid: Bool
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if solid {
            content.background(scheme == .dark ? Color.raftTextPrimary : Color.raftInk, in: Capsule())
        } else {
            content.raftGlass(Capsule(), interactive: true)
        }
    }
}

private extension View {
    /// A 44pt-high tap target around a 32pt chip without changing the layout.
    func hitBand(_ band: CGFloat) -> some View {
        padding(.vertical, band)
            .contentShape(Rectangle())
            .padding(.vertical, -band)
    }
}

/// Clips sideways at a view's edges (the filter row: a top control, it stops before the Duo's
/// rail; the content below runs under it); above and below it reaches `outset` further.
struct SidewaysClip: Shape {
    var outset: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: 0, dy: -outset))
    }
}
