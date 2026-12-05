import SwiftUI

/// A task's history (42g): oldest to newest, as the server sends it, on a timeline. Each step is
/// a 14 square (the status it moved to, else a plain stone one) joined to the next by a 1.5pt
/// line; its title, "Ruby · Nov 24, 14:02", and the detail (status chips, the backlog reason,
/// "Assigned to …", or "Title: old → new").
struct TaskHistoryView: View {
    let ref: TaskRef
    @Environment(Workspace.self) private var workspace
    @Environment(AppModel.self) private var app

    private enum Phase: Equatable {
        case loading
        case loaded([TaskHistoryLine])
        case failed
    }

    @State private var phase: Phase = .loading
    @State private var showsSpinner = false
    /// The floating glass title's bottom + 8 (`floatingGlassHeader`): the timeline starts under it.
    @State private var headerInset: CGFloat = 0

    var body: some View {
        ScrollView {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentMargins(.top, headerInset, for: .scrollContent)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(Color.raftCanvas.ignoresSafeArea())
        .raftNavigationTitle(L10n.t("ios_task_history", "History"), subtitle: TaskStrings.taskNumber(ref.number), topInset: $headerInset) { EmptyView() }
        .task { await load() }
        .task(id: phase == .loading) {
            showsSpinner = false
            guard phase == .loading else { return }
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { showsSpinner = true }
        }
        .refreshable { await detachedRefresh { await load() } }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .loading:
            if showsSpinner {
                ProgressView()
                    .tint(.raftTextSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 120)
                    .accessibilityLabel(Text(L10n.t("ios_loading", "Loading")))
            }
        case .failed:
            LoadErrorView(title: L10n.t("ios_task_hist_error", "Couldn’t load the history."), top: 72) {
                phase = .loading
                Task { await load() }
            }
        case .loaded(let lines) where lines.isEmpty:
            Text(verbatim: L10n.t("ios_task_hist_empty", "No history yet"))
                .raftFont(.callout)
                .foregroundStyle(Color.raftTextTertiary)
                .frame(maxWidth: .infinity)
                .padding(.top, 72)
                .accessibilityIdentifier("task-history-empty")
        case .loaded(let lines):
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                    TaskHistoryRow(line: line, isLast: index == lines.count - 1, openMessage: openMessage)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .accessibilityIdentifier("task-history-list")
        }
    }

    /// A linked message: opened in the task's channel at that message, as Open in channel does.
    private func openMessage(_ messageId: String) {
        let tasks = workspace.taskStore
        guard let task = tasks.cachedTask(channelId: ref.channelId, number: ref.number) else { return }
        let name = workspace.channelList.channel(id: task.channelId)?.name ?? task.channelName ?? ""
        TaskPageActions.openInChannel(task, focus: messageId, channelName: name, app: app, workspace: workspace)
    }

    private func load() async {
        let tasks = workspace.taskStore
        var taskId = ref.taskId ?? tasks.cachedTask(channelId: ref.channelId, number: ref.number)?.id
        if taskId == nil { taskId = await tasks.task(channelId: ref.channelId, number: ref.number)?.id }
        guard let taskId else {
            phase = .failed
            return
        }
        do {
            let events = try await tasks.api.taskHistory(id: taskId)
            let directory = workspace.directory
            let lines = events.map { event in
                TaskHistoryLine.make(event) { actor in
                    if let name = actor.name, !name.isEmpty { return name }
                    let persona = directory.persona(type: actor.type, id: actor.id, name: nil)
                    return persona.name == "?" ? actor.id : persona.name
                }
            }
            phase = .loaded(lines)
        } catch {
            if case .loaded = phase { return }
            phase = .failed
        }
    }
}

/// One step: the rail (square + line to the next) and the text column.
private struct TaskHistoryRow: View {
    let line: TaskHistoryLine
    let isLast: Bool
    var openMessage: (String) -> Void = { _ in }

    private var stamp: String {
        let who = line.actor
        guard let date = line.date else { return who }
        let when = "\(date.formatted(.dateTime.month(.abbreviated).day())), \(RaftFormat.clock(date))"
        return who.isEmpty ? when : "\(who) · \(when)"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            rail
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: line.title)
                    .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                    .foregroundStyle(Color.raftTextPrimary)
                Text(verbatim: stamp)
                    .raftFont(.monoCaption)
                    .foregroundStyle(Color.raftTextTertiary)
                detail
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 20)
        }
        .accessibilityElement(children: .combine)
    }

    /// 14 wide: the square at the title's first line, the line down to the next step.
    private var rail: some View {
        VStack(spacing: 4) {
            Group {
                if let status = line.marker {
                    TaskStatusSquare(status: status, size: 14)
                } else {
                    RoundedRectangle(cornerRadius: 14 * 0.2, style: .continuous)
                        .fill(Color.raftStone)
                        .overlay(RoundedRectangle(cornerRadius: 14 * 0.2, style: .continuous).strokeBorder(Color.raftInk, lineWidth: RaftLine.ink))
                        .frame(width: 14, height: 14)
                }
            }
            .padding(.top, 3)
            if !isLast {
                Rectangle()
                    .fill(Color.raftDivider)
                    .frame(width: 1.5)
                    .frame(maxHeight: .infinity)
            }
        }
        .frame(width: 14)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var detail: some View {
        switch line.detail {
        case .none:
            EmptyView()
        case .text(let text):
            Text(verbatim: text)
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextSecondary)
                .padding(.top, 2)
        case .fields(let lines):
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, text in
                    Text(verbatim: text)
                        .raftFont(.footnote)
                        .foregroundStyle(Color.raftTextSecondary)
                        .lineLimit(2)
                }
            }
            .padding(.top, 2)
        case .message(let sender, let excerpt, let messageId):
            let quote = Text(verbatim: [sender, excerpt].compactMap { $0 }.joined(separator: ": "))
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextSecondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if let messageId {
                Button { openMessage(messageId) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        quote
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.raftTextDisabled)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
                .accessibilityIdentifier("task-history-open-message")
            } else if sender != nil || excerpt != nil {
                quote.padding(.top, 2)
            }
        case .status(let from, let to, let reason):
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    TaskStatusChip(status: from)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.raftTextTertiary)
                    TaskStatusChip(status: to)
                }
                .padding(.top, 6)
                if let reason {
                    Text(verbatim: reason)
                        .raftFont(.footnote)
                        .foregroundStyle(Color.raftTextSecondary)
                        .padding(.top, 4)
                }
            }
        }
    }
}
