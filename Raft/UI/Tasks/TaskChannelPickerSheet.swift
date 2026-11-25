import SwiftUI

/// Picks channels (§15.3 "Channel…", §15.7 New task's Channel row): medium detent, a search
/// field, channel rows with a tick. `.multi` edits a filter and closes with the glass Done
/// button; `.single` picks one channel and closes.
struct TaskChannelPickerSheet: View {
    enum Mode {
        case multi(selection: Binding<[String]>)
        case single(selected: String?, onPick: (String) -> Void)
    }

    let channels: [Channel]
    let mode: Mode

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var filtered: [Channel] {
        TaskChannelPickerSheet.filter(channels, query: query)
    }

    /// By name, case-insensitively; the query matches anywhere in the name (a leading `#` is ignored).
    static func filter(_ channels: [Channel], query: String) -> [Channel] {
        var needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if needle.hasPrefix("#") { needle.removeFirst() }
        let sorted = channels.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard !needle.isEmpty else { return sorted }
        return sorted.filter { $0.name.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 0) {
                    let list = filtered
                    if list.isEmpty {
                        SearchEmptyBlock(
                            title: L10n.t("ios_task_no_channels", "No channels"),
                            detail: L10n.t("ios_tasks_nomatch_detail", "Try a different combination or clear the current selection."),
                            top: 40
                        )
                    } else {
                        RaftGroupCard {
                            ForEach(Array(list.enumerated()), id: \.element.id) { index, channel in
                                if index > 0 { RowDivider(inset: 58) }
                                row(channel)
                            }
                        }
                        .padding(.top, 8)
                    }
                    Color.clear.frame(height: 24)
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .background(Color.raftCanvasWarm.ignoresSafeArea())
            .safeAreaBar(edge: .top, spacing: 0) {
                SearchHeader(
                    text: $query,
                    prompt: L10n.t("tasks_search_channels", "Search channels"),
                    focus: $searchFocused,
                    submit: {},
                    close: {
                        query = ""
                        searchFocused = false
                    },
                    closeWhileFocused: true,
                    solid: true
                )
            }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                if case .multi = mode {
                    PrimaryButton(title: TaskListStrings.done) { dismiss() }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .accessibilityIdentifier("task-channels-done")
                }
            }
            .navigationTitle(Text(verbatim: TaskStrings.channel))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if case .single = mode {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .cancel) { dismiss() } label: {
                            Text(L10n.t("common_cancel", "Cancel"))
                        }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func isSelected(_ id: String) -> Bool {
        switch mode {
        case .multi(let selection): selection.wrappedValue.contains(id)
        case .single(let selected, _): selected == id
        }
    }

    private func row(_ channel: Channel) -> some View {
        let selected = isSelected(channel.id)
        return Button {
            switch mode {
            case .multi(let selection):
                if let index = selection.wrappedValue.firstIndex(of: channel.id) {
                    selection.wrappedValue.remove(at: index)
                } else {
                    selection.wrappedValue.append(channel.id)
                }
            case .single(_, let onPick):
                onPick(channel.id)
                dismiss()
            }
        } label: {
            HStack(spacing: 12) {
                ChannelTile(isPrivate: channel.isPrivate, row: true)
                Text(verbatim: channel.name)
                    .raftFont(.rowTitle)
                    .foregroundStyle(Color.raftTextPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.raftTextPrimary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityLabel(Text(verbatim: "#" + channel.name))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("task-channel-\(channel.name)")
    }
}
