import SwiftUI
import UIKit

/// The Tasks tab's sort and filter menu (§15.3, 40e): Sort (three choices), Filter (Status
/// submenu with multi-select, Channel…, Assignee…), and Clear all while something is filtered.
/// The toolbar icon fills in while a filter is on.
struct TaskFilterMenu: View {
    @Bindable var prefs: TaskListPrefs
    let labels: TaskFilterLabels
    let openChannels: () -> Void
    let openAssignees: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    private var icon: String {
        prefs.hasFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease"
    }

    var body: some View {
        Menu {
            Section {
                // Checkmark toggles rather than an inline Picker: an inline Picker swallows the
                // section header, and 40e shows "Sort" above the choices.
                ForEach(TaskSort.allCases, id: \.self) { sort in
                    Toggle(isOn: sortBinding(sort)) {
                        Text(verbatim: TaskFilterLabels.sortTitle(sort))
                    }
                }
            } header: {
                Text(L10n.t("ios_tasks_sort", "Sort"))
            }
            Section {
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
                    Text(L10n.t("ios_tasks_filter_status", "Status"))
                    if let value = labels.statuses(prefs.statuses) {
                        Text(verbatim: value)
                    }
                }
                Button(action: openChannels) {
                    Text(L10n.t("ios_tasks_filter_channel", "Channel…"))
                    if let value = labels.channels(prefs.channelIds) {
                        Text(verbatim: value)
                    }
                }
                Button(action: openAssignees) {
                    Text(L10n.t("ios_tasks_filter_assignee", "Assignee…"))
                    if let value = labels.assignees(prefs.assignees) {
                        Text(verbatim: value)
                    }
                }
            } header: {
                Text(L10n.t("ios_tasks_filter", "Filter"))
            }
            if prefs.hasFilters {
                Section {
                    Button {
                        prefs.clearFilters()
                    } label: {
                        Text(verbatim: TaskListStrings.clearAll)
                    }
                }
            }
        } label: {
            Image(systemName: icon)
                .foregroundStyle(Color.raftTextPrimary)
        }
        .accessibilityLabel(Text(L10n.t("ios_tasks_filter_sort", "Filter and sort")))
        .raftLargeContent(systemImage: icon, label: L10n.t("ios_tasks_filter_sort", "Filter and sort"))
        .accessibilityIdentifier("tasks-filter")
    }

    private func sortBinding(_ sort: TaskSort) -> Binding<Bool> {
        Binding {
            prefs.sort == sort
        } set: { on in
            if on { prefs.sort = sort }
        }
    }

    private func statusBinding(_ status: TaskStatus) -> Binding<Bool> {
        Binding {
            prefs.statuses.contains(status)
        } set: { on in
            if on { prefs.statuses.insert(status) } else { prefs.statuses.remove(status) }
        }
    }
}

/// The words for the active filters (menu subtitles, the chips row): "Todo, In progress",
/// "#ship-mobile", "Ruby, Unassigned". Statuses read in workflow order.
struct TaskFilterLabels {
    /// Channel id → name (without `#`).
    var channelName: (String) -> String?
    /// An assignee filter → a person's or agent's name.
    var actorName: (AssigneeFilter) -> String?

    func statuses(_ statuses: Set<TaskStatus>) -> String? {
        let ordered = TaskStatus.allCases.filter { statuses.contains($0) && $0 != .unknown }
        guard !ordered.isEmpty else { return nil }
        return ordered.map(\.name).joined(separator: ", ")
    }

    func channels(_ ids: [String]) -> String? {
        let names = ids.compactMap { id in channelName(id).map { "#" + $0 } }
        guard !names.isEmpty else { return nil }
        return names.joined(separator: ", ")
    }

    func assignees(_ filters: [AssigneeFilter]) -> String? {
        let names = filters.map { filter -> String in
            if case .unassigned = filter { return TaskStrings.unassigned }
            return actorName(filter) ?? "?"
        }
        guard !names.isEmpty else { return nil }
        return names.joined(separator: ", ")
    }

    static func sortTitle(_ sort: TaskSort) -> String {
        switch sort {
        case .activity: L10n.t("ios_tasks_sort_recent", "Recently updated")
        case .activityAsc: L10n.t("ios_tasks_sort_least", "Least recently updated")
        case .created: L10n.t("ios_tasks_sort_created", "Recently created")
        }
    }
}

/// 40e2: one glass chip per active filter ("#ship-mobile ✕", "Todo, In progress ✕"), then
/// "Clear all". Scrolls sideways.
struct TaskFilterChips: View {
    @Bindable var prefs: TaskListPrefs
    let labels: TaskFilterLabels

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                if let text = labels.channels(prefs.channelIds) {
                    chip(text, id: "channel") { prefs.channelIds = [] }
                }
                if let text = labels.statuses(prefs.statuses) {
                    chip(text, id: "status") { prefs.statuses = [] }
                }
                if let text = labels.assignees(prefs.assignees) {
                    chip(text, id: "assignee") { prefs.assignees = [] }
                }
                Button {
                    prefs.clearFilters()
                } label: {
                    Text(verbatim: TaskListStrings.clearAll)
                        .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                        .foregroundStyle(Color.raftTextSecondary)
                        .padding(.horizontal, 6)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("tasks-chips-clear")
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .frame(minHeight: 44)
    }

    private func chip(_ text: String, id: String, remove: @escaping () -> Void) -> some View {
        Button(action: remove) {
            HStack(spacing: 6) {
                Text(verbatim: text)
                    .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                    .foregroundStyle(Color.raftTextPrimary)
                    .lineLimit(1)
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.raftTextSecondary)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .raftGlass(Capsule(), interactive: true)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: text))
        .accessibilityHint(Text(L10n.t("ios_tasks_chip_remove_hint", "Removes this filter")))
        .accessibilityIdentifier("tasks-chip-\(id)")
    }
}
