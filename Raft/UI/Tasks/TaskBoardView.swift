import SwiftUI

/// The board's measures (§15.12 §2): one column a screen, the next one peeking in at the right.
enum TaskBoardLayout {
    /// Between columns.
    static let spacing: CGFloat = 10
    /// The board's own leading and trailing margin.
    static let margin: CGFloat = 16
    static let maxColumnWidth: CGFloat = 340
    /// Space under a column's last card, clear of the floating tab bar.
    static let bottomInset: CGFloat = 120

    /// `min(container − 60, 340)`: 340 on a 402pt iPhone (36pt of the next column shows); 340
    /// and as many columns as fit on a wide screen.
    static func columnWidth(_ container: CGFloat) -> CGFloat {
        max(0, min(container - 60, maxColumnWidth))
    }

    /// The board's trailing margin: 16, or more so the last stop also rests with a column at
    /// the 16pt margin (the previous one peeking its 6pt, §15.12 §2) instead of ending where
    /// the content does, with the last column further right and more of the one before it
    /// showing (Colo review). One column a screen: `container − 16 − width` (46 on a 402pt
    /// iPhone). A board that fits does not scroll and keeps 16.
    static func trailingMargin(container: CGFloat, columnWidth width: CGFloat, count: Int) -> CGFloat {
        guard count > 0, width > 0 else { return margin }
        let step = width + spacing
        let content = CGFloat(count) * width + CGFloat(count - 1) * spacing
        let overflow = content + 2 * margin - container
        guard overflow > 0.5 else { return margin }
        let stops = (overflow / step).rounded(.up)
        return max(margin, container - margin - content + stops * step)
    }
}

/// The board (45): status columns side by side, each scrolling on its own under its pinned
/// header. Sideways it stops on a column (`.viewAligned`) at the 16pt margin, the last one too;
/// `position` is the column it rests on
/// (the page keeps it for the session, so coming back from the list returns to it).
struct TaskBoardView: View {
    let columns: [TaskBoardColumn]
    let actions: TaskRowActions
    /// Off on a channel's own board.
    var showsChannel = true
    @Binding var position: String?
    /// A change (the filters) sends the board back to its first column (Colo 6077).
    var resetKey: AnyHashable = 0
    /// Pull to refresh, on each column's own vertical scroll view only. `.refreshable` set on
    /// the whole page went to the first scroll view under it, sideways ones too: the filter
    /// chips' row, where a sideways drag pulled the chips down under the column headers and
    /// reloaded (XIN, Ato 7542).
    let refresh: @Sendable () async -> Void

    var body: some View {
        GeometryReader { proxy in
            let width = TaskBoardLayout.columnWidth(proxy.size.width)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: TaskBoardLayout.spacing) {
                    ForEach(columns) { column in
                        TaskBoardColumnView(column: column, actions: actions, showsChannel: showsChannel, refresh: refresh)
                            .frame(width: width)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            // Resting on any later column, including the last, the one before it peeks 6pt at
            // the left (16 margin − 10 spacing; §15.12 §2, Colo): a hint there is more that way.
            .contentMargins(.leading, TaskBoardLayout.margin, for: .scrollContent)
            .contentMargins(.trailing, TaskBoardLayout.trailingMargin(container: proxy.size.width, columnWidth: width, count: columns.count), for: .scrollContent)
            .scrollPosition(id: $position)
        }
        // Content layer (Colo 6122): the columns run on to the screen's edge and under the Duo's
        // floating rail, as they run under the iPhone's tab bar; the rail floats over them. The
        // sideways scroll view reaches into the side safe areas by itself and adds them to its
        // content margins, so its stops are the page's (the last column too rests at 16, fully
        // left of the rail: the extra end room is the rail's width). Only the top controls (Mine
        // / All, search, the filter row) stop before the rail. No clip (8fe1af2 dropped).
        .onAppear {
            if let position, !columns.contains(where: { $0.id == position }) { self.position = columns.first?.id }
        }
        .onChange(of: resetKey) {
            position = columns.first?.id
        }
        .onChange(of: columns.map(\.id)) { _, ids in
            // The column it rested on is gone (filtered out): back to the first.
            if let position, !ids.contains(position) { self.position = ids.first }
        }
        .accessibilityIdentifier("tasks-board")
    }
}

/// One column: its cards in list order under its fixed header; an empty column shows the
/// dashed "No tasks" box. A status
/// change from a card's menu fades the card out of here and into its new column.
struct TaskBoardColumnView: View {
    let column: TaskBoardColumn
    let actions: TaskRowActions
    var showsChannel = true
    let refresh: @Sendable () async -> Void

    @Environment(Workspace.self) private var workspace

    private var store: TaskStore { workspace.taskStore }

    var body: some View {
        let now = Date()
        // The header sits above the column's scroll view, not in a `safeAreaBar`: inside the
        // board's sideways scroll view the bar's own soft edge blurred the header itself.
        VStack(spacing: 0) {
            TaskBoardColumnHeader(status: column.status, title: column.title, count: column.count)
                .background(Color.raftCanvasWarm)
                .zIndex(1)
            cards(now: now)
                .clipped()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tasks-column-\(column.id)")
    }

    private func cards(now: Date) -> some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: 8) {
                if column.tasks.isEmpty {
                    TaskBoardEmptyColumn()
                        .transition(.opacity)
                } else {
                    ForEach(column.tasks) { task in
                        card(task, now: now)
                            .transition(.opacity)
                    }
                }
            }
            .padding(.bottom, TaskBoardLayout.bottomInset)
            .animation(.easeInOut(duration: 0.2), value: column.tasks.map(\.id))
        }
        .scrollIndicators(.hidden)
        .scrollEdgeEffectHidden(true, for: .top)
        .refreshable(action: refresh)
    }

    private func card(_ task: TaskItem, now: Date) -> some View {
        NavigationLink(value: AppRoute.task(TaskRef(task))) {
            TaskBoardCard(
                task: task,
                assignee: persona(task.assignee),
                channelName: showsChannel ? channelName(task) : nil,
                now: now
            )
        }
        .buttonStyle(TaskBoardCardButtonStyle())
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: TaskBoardCard.radius, style: .continuous))
        .contextMenu { actions.menu(for: task) }
        .task(id: TaskStore.needsDetail(task) ? task.id : nil) {
            guard TaskStore.needsDetail(task) else { return }
            // Cards flung past are not read.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await store.prefetchDetail(task)
        }
    }

    private func persona(_ actor: TaskActor?) -> Persona? {
        guard let actor else { return nil }
        return workspace.directory.persona(type: actor.isAgent ? "agent" : "user", id: actor.id, name: actor.name)
    }

    private func channelName(_ task: TaskItem) -> String? {
        task.channelName ?? workspace.channelList.channel(id: task.channelId)?.name
    }
}

/// A column's header (§15.12 §3): the 14 square, the status name (SG SemiBold 15/20) and the
/// count for the filters in mono; 28 high. VoiceOver: "In progress, 3 tasks", a header.
struct TaskBoardColumnHeader: View {
    let status: TaskStatus
    let title: String
    let count: Int

    var body: some View {
        HStack(spacing: 8) {
            TaskStatusSquare(status: status, size: 14)
            Text(verbatim: title)
                .raftFont(.chipLabel)
                .foregroundStyle(Color.raftTextPrimary)
                .lineLimit(1)
            Text(verbatim: String(count))
                .raftFont(.monoCaption)
                .foregroundStyle(Color.raftTextTertiary)
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .frame(minHeight: 28)
        .padding(.bottom, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: Self.accessibilityLabel(title: title, count: count)))
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("tasks-column-header-\(status.wire)")
    }

    /// "In progress, 3 tasks" (the list's group header words, plural).
    static func accessibilityLabel(title: String, count: Int) -> String {
        L10n.f("ios_tasks_group_count_a11y", "%1$@, %2$d tasks", title, count)
    }
}

/// 45c: an empty column's dashed box, "No tasks".
struct TaskBoardEmptyColumn: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: TaskBoardCard.radius, style: .continuous)
        Text(verbatim: TaskFilterStrings.noTasks)
            .raftFont(.body)
            .foregroundStyle(Color.raftTextTertiary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 88)
            .overlay(shape.strokeBorder(Color.raftDivider, style: StrokeStyle(lineWidth: RaftLine.ink, dash: [4, 3])))
            .accessibilityIdentifier("tasks-column-empty")
    }
}

/// One task on the board (§15.12 §4): the title (SG Medium 15/20, up to three lines; `#12` when
/// it has none) over one meta line — square 10, `#12`, `#channel` (All), then replies, the
/// assignee and the time (stale → `raftWarning`). Done and Closed titles are secondary.
/// VoiceOver reads it as `TaskRow` does.
struct TaskBoardCard: View {
    static let radius: CGFloat = 14

    let task: TaskItem
    /// nil: unassigned (no avatar).
    var assignee: Persona?
    /// "ship-mobile" (without `#`); nil hides it.
    var channelName: String?
    var now = Date()

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    private var isStale: Bool { TaskGrouping.isStale(task, now: now) }
    private var replies: Int { task.conversationReplyCount }
    private var channelText: String? {
        guard let channelName, !channelName.isEmpty else { return nil }
        return "#" + channelName
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: task.displayTitle)
                .raftFont(.activityTitle)
                .foregroundStyle(task.status.isFinished ? Color.raftTextSecondary : Color.raftTextPrimary)
                .lineLimit(typeSize.isAccessibilitySize ? 5 : 3)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            if typeSize.isAccessibilitySize {
                // AX: the reference and channel on one line, the rest under it.
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) { reference }
                    HStack(spacing: 6) { trailing }
                }
            } else {
                HStack(spacing: 6) {
                    reference
                    Spacer(minLength: 8)
                    trailing
                }
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.raftCard, in: shape)
        .overlay {
            if scheme == .dark {
                shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
            }
        }
        .contentShape(shape)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: TaskRow.accessibilityLabel(
            task: task,
            assigneeName: assignee?.name,
            channelName: channelName,
            stale: isStale,
            now: now
        )))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("task-card-\(task.number)")
    }

    @ViewBuilder private var reference: some View {
        TaskStatusSquare(status: task.status, size: 10)
        Text(verbatim: "#\(task.number)")
            .raftFont(.monoCaption)
            .foregroundStyle(Color.raftTextTertiary)
            .lineLimit(1)
            .fixedSize()
        if let channelText {
            // The channel name gives way first when the line is long.
            Text(verbatim: channelText)
                .raftFont(.caption)
                .foregroundStyle(Color.raftTextTertiary)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(-1)
        }
    }

    @ViewBuilder private var trailing: some View {
        if replies > 0 {
            HStack(spacing: 3) {
                Image(systemName: "bubble.left")
                    .font(.system(size: 11))
                Text(verbatim: String(replies))
                    .raftFont(.monoCaption)
            }
            .foregroundStyle(Color.raftTextTertiary)
            .fixedSize()
        }
        if let assignee {
            AvatarView(persona: assignee, size: .xs, showsPresence: assignee.kind == .agent, ringColor: .raftCard)
                .padding(.trailing, assignee.kind == .agent ? 3 : 0)
        }
        if let date = task.activityDate {
            Text(verbatim: RaftFormat.listTime(date, now: now))
                .raftFont(.monoCaption)
                .foregroundStyle(isStale ? Color.raftWarning : Color.raftTextTertiary)
                .lineLimit(1)
                .fixedSize()
        }
    }
}

/// A pressed card: `raftTextPrimary@6%` over it and scale 0.98 (`.snappy`, 0.15s).
struct TaskBoardCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay {
                if configuration.isPressed {
                    RoundedRectangle(cornerRadius: TaskBoardCard.radius, style: .continuous)
                        .fill(Color.raftRowPressed)
                }
            }
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

/// 45e: the first two columns while the board loads — a header (square + 80 block) over three
/// cards of two title bars (260 / 200) and a 110 line (§2.14).
struct TaskBoardSkeleton: View {
    var body: some View {
        GeometryReader { proxy in
            let width = TaskBoardLayout.columnWidth(proxy.size.width)
            HStack(alignment: .top, spacing: TaskBoardLayout.spacing) {
                ForEach(0..<2, id: \.self) { _ in
                    column
                        .frame(width: width)
                }
            }
            .padding(.leading, TaskBoardLayout.margin)
            .frame(width: proxy.size.width, alignment: .leading)
            .clipped()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(L10n.t("ios_loading", "Loading")))
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                SkeletonBlock(width: 14, height: 14)
                SkeletonBlock(width: 80, height: 12)
            }
            .padding(.horizontal, 4)
            .frame(height: 28)
            .padding(.bottom, 8)
            VStack(spacing: 8) {
                ForEach(0..<3, id: \.self) { _ in
                    card
                }
            }
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            SkeletonBlock(width: 260, height: 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            SkeletonBlock(width: 200, height: 14)
                .padding(.top, 12)
            SkeletonBlock(width: 110, height: 10)
                .padding(.top, 20)
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.raftCard, in: RoundedRectangle(cornerRadius: TaskBoardCard.radius, style: .continuous))
        .clipped()
    }
}

/// The list / board switch (§15.12 §1, XIN 6082/6085, Colo 6086): a toolbar glass circle showing
/// the CURRENT view (`list.bullet` / `rectangle.split.3x1`). A tap opens a native menu holding one
/// inline picker, List and Board, the current row with the system check; no title, no other items.
/// Picking the other view closes the menu and crossfades the views (0.2s, the same with Reduce
/// Motion) with a selection tick; picking the current one does nothing.
struct TaskViewToggle: View {
    @Binding var mode: TaskViewMode
    var identifier = "tasks-view-toggle"

    static let modes: [TaskViewMode] = [.list, .board]

    static func symbol(_ mode: TaskViewMode) -> String {
        mode == .list ? "list.bullet" : "rectangle.split.3x1"
    }

    static func title(_ mode: TaskViewMode) -> String {
        mode == .list ? TaskFilterStrings.viewList : TaskFilterStrings.viewBoard
    }

    /// Writes only a different view, animated; the current one is left alone.
    private var selection: Binding<TaskViewMode> {
        Binding(
            get: { mode },
            set: { picked in
                guard picked != mode else { return }
                withAnimation(.easeInOut(duration: 0.2)) { mode = picked }
            }
        )
    }

    var body: some View {
        Menu {
            Picker(selection: selection) {
                ForEach(Self.modes, id: \.self) { option in
                    Label(Self.title(option), systemImage: Self.symbol(option))
                        .tag(option)
                        .accessibilityIdentifier("\(identifier)-\(option.rawValue)")
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: Self.symbol(mode))
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(Color.raftTextPrimary)
        }
        .accessibilityLabel(Text(verbatim: TaskFilterStrings.view))
        .accessibilityValue(Text(verbatim: Self.title(mode)))
        .accessibilityHint(Text(verbatim: TaskFilterStrings.viewHint))
        .raftLargeContent(systemImage: Self.symbol(mode), label: TaskFilterStrings.view)
        .sensoryFeedback(.selection, trigger: mode)
        .accessibilityIdentifier(identifier)
    }
}

#if DEBUG
#Preview("Card") {
    let base = TaskItem(id: "t1", revision: 1, number: 12, channelId: "c1", channelName: "ship-mobile", title: "Fix login crash on iPad when restoring a session", status: .inProgress)
    var done = base
    done.status = .done
    return VStack(spacing: 8) {
        TaskBoardCard(task: base, channelName: "ship-mobile")
        TaskBoardCard(task: done, channelName: "ship-mobile")
        TaskBoardEmptyColumn()
    }
    .padding(16)
    .background(Color.raftCanvasWarm)
}
#endif
