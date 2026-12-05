import SwiftUI

// MARK: Activity (§16.4 4)

/// A step of the activity log with its presentation.
struct AgentStep: Identifiable, Equatable {
    let entry: AgentLogEntry
    let look: AgentStepPresentation

    var id: String { entry.id }

    static func steps(_ entries: [AgentLogEntry]) -> [AgentStep] {
        entries.compactMap { entry in AgentStepPresentation.make(entry).map { AgentStep(entry: entry, look: $0) } }
    }
}

/// The section header of the agent page (as the list's group headers).
struct AgentSectionHeader: View {
    let title: String

    var body: some View {
        Text(verbatim: title)
            .raftFont(.footnoteStrong)
            .foregroundStyle(Color.raftTextSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 30)
            .padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
    }
}

struct AgentActivitySection: View {
    let agent: AgentProfile
    let now: Date
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @State private var retrying = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var store: AgentsStore { workspace.agents }

    var body: some View {
        let state = store.logs[agent.id]
        if state != .unavailable {
            VStack(spacing: 0) {
                AgentSectionHeader(title: L10n.t("ios_agent_section_activity", "Activity"))
                RaftGroupCard {
                    content(state)
                }
            }
            .accessibilityIdentifier("agent-activity")
        }
    }

    @ViewBuilder private func content(_ state: AgentSectionState<[AgentLogEntry]>?) -> some View {
        switch state {
        case .loaded(let entries):
            let steps = AgentStep.steps(entries)
            if steps.isEmpty {
                AgentActivityEmpty(name: agent.visibleName)
            } else {
                let busy = store.state(of: agent).isBusy
                let shown = Array(steps.prefix(6))
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, step in
                    AgentStepRow(step: step, current: index == 0 && busy, last: index == shown.count - 1, now: now)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -8)))
                }
                RowDivider(inset: 0)
                AgentCardLinkRow(title: L10n.t("ios_agent_full_log", "Full log")) {
                    model.push(.agentLog(agent.id))
                }
                .accessibilityIdentifier("agent-full-log")
            }
        case .failed(let offline):
            if offline || workspace.isOffline {
                AgentCardNote(text: L10n.t("ios_agent_activity_offline", "Activity shows up when you’re back online."))
            } else {
                AgentInlineRetry(text: L10n.t("ios_agent_activity_load_failed", "Couldn’t load activity."), retrying: retrying) {
                    retrying = true
                    Task {
                        await store.loadLog(agent.id)
                        retrying = false
                    }
                }
            }
        default:
            if workspace.isOffline {
                AgentCardNote(text: L10n.t("ios_agent_activity_offline", "Activity shows up when you’re back online."))
            } else {
                AgentStepSkeleton()
            }
        }
    }
}

/// One step: icon block on a rail, title + time, detail, plus optional Sub-agent jump pill.
struct AgentStepRow: View {
    let step: AgentStep
    let current: Bool
    let last: Bool
    let now: Date
    var subagentRunId: String? = nil
    var onOpenSubagent: ((String) -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 0) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(current ? Color.raftHighlight : Color.raftFill)
                    .overlay {
                        if current {
                            RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.raftInk, lineWidth: RaftLine.ink)
                        }
                    }
                    .overlay {
                        Image(systemName: step.look.icon)
                            .font(.system(size: 15))
                            .foregroundStyle(current ? Color.raftInk : Color.raftTextSecondary)
                    }
                    .frame(width: 22, height: 22)
                if !last {
                    Rectangle()
                        .fill(Color.raftDivider)
                        .frame(width: 1.5)
                        .frame(maxHeight: .infinity)
                        .padding(.top, 4)
                }
            }
            .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: step.look.title)
                        .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                        .foregroundStyle(Color.raftTextPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if let runId = subagentRunId, let onOpenSubagent {
                        Button {
                            onOpenSubagent(runId)
                        } label: {
                            HStack(spacing: 2) {
                                Text(verbatim: L10n.t("ios_agent_activity_subagent_pill", "Sub-agent"))
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .bold))
                            }
                            .raftFont(.grotesk(RaftFont.semibold, 11, relativeTo: .caption2))
                            .foregroundStyle(Color.raftTextSecondary)
                            .padding(.horizontal, 7)
                            .frame(minHeight: 20)
                            .background(Color.raftFill, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("step-subagent-pill-\(runId)")
                    }
                    if let date = step.entry.timestamp {
                        Text(verbatim: AgentFormat.stepTime(date, now: now))
                            .raftFont(.monoCaption)
                            .foregroundStyle(Color.raftTextTertiary)
                            .fixedSize()
                    }
                }
                if let detail = step.look.detail {
                    Text(verbatim: detail)
                        .raftFont(.monoCaption)
                        .foregroundStyle(Color.raftTextSecondary)
                        .lineLimit(1)
                }
            }
            .padding(.bottom, 10)
        }
        .padding(.top, 10)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .topLeading)
        .accessibilityElement(children: subagentRunId == nil ? .ignore : .contain)
        .accessibilityLabel(Text(verbatim: a11yLabel))
    }

    private var a11yLabel: String {
        var parts = [step.look.title]
        if let detail = step.look.detail { parts.append(detail) }
        if let date = step.entry.timestamp { parts.append(RaftFormat.spoken(date, now: now)) }
        let text = parts.joined(separator: ", ")
        return current ? L10n.f("ios_agent_step_now_a11y", "Now: %1$@", text) : text
    }
}

private struct AgentActivityEmpty: View {
    let name: String

    var body: some View {
        VStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.raftFill)
                .overlay { Image(systemName: "text.alignleft").font(.system(size: 22)).foregroundStyle(Color.raftTextSecondary) }
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)
            Text(verbatim: L10n.t("ios_agent_activity_empty_title", "No activity yet"))
                .raftFont(.grotesk(RaftFont.bold, 17, relativeTo: .headline))
                .foregroundStyle(Color.raftTextPrimary)
            Text(verbatim: L10n.f("ios_agent_activity_empty_detail", "Steps show up here while %1$@ works: messages, files it reads, tools it runs.", name))
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .accessibilityElement(children: .combine)
    }
}

private struct AgentStepSkeleton: View {
    var body: some View {
        VStack(spacing: 0) {
            ForEach([110, 70, 130, 90] as [CGFloat], id: \.self) { width in
                HStack(alignment: .top, spacing: 10) {
                    SkeletonBlock(width: 22, height: 22)
                    VStack(alignment: .leading, spacing: 6) {
                        SkeletonBlock(width: width, height: 13)
                        SkeletonBlock(width: width + 80, height: 10)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 10)
                .padding(.horizontal, 14)
                .frame(minHeight: 56, alignment: .top)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: L10n.t("ios_loading", "Loading")))
    }
}

/// "Full log" / "See all 5": 48 tall, chevron.
struct AgentCardLinkRow: View {
    let title: String
    var badge: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(verbatim: title)
                    .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                    .foregroundStyle(Color.raftTextPrimary)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.raftTextTertiary)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
    }
}

/// A centered footnote in a card (offline).
struct AgentCardNote: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .raftFont(.footnote)
            .foregroundStyle(Color.raftTextTertiary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
    }
}

/// "Couldn’t load activity." + Retry inside the card.
struct AgentInlineRetry: View {
    let text: String
    let retrying: Bool
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            Text(verbatim: text)
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextSecondary)
                .multilineTextAlignment(.center)
            Button(action: retry) {
                Group {
                    if retrying {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(verbatim: L10n.t("common_retry", "Retry"))
                            .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                            .foregroundStyle(Color.raftTextPrimary)
                    }
                }
                .frame(minWidth: 44, minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(retrying)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
    }
}

// MARK: Reminders (§16.4 4c)

struct AgentRemindersSection: View {
    let agent: AgentProfile
    let now: Date
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @State private var retrying = false

    private var store: AgentsStore { workspace.agents }

    var body: some View {
        let state = store.reminders[agent.id]
        if shows(state) {
            VStack(spacing: 0) {
                AgentSectionHeader(title: L10n.t("ios_agent_section_reminders", "Reminders"))
                RaftGroupCard {
                    content(state)
                }
            }
            .padding(.top, 20)
            .accessibilityIdentifier("agent-reminders")
        }
    }

    private func shows(_ state: AgentSectionState<[AgentReminder]>?) -> Bool {
        switch state {
        case .loaded(let list): !list.isEmpty
        case .forbidden, .unavailable: false
        default: true
        }
    }

    @ViewBuilder private func content(_ state: AgentSectionState<[AgentReminder]>?) -> some View {
        switch state {
        case .loaded(let list):
            let shown = Array(list.prefix(3))
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, reminder in
                if index > 0 { RowDivider(inset: 14) }
                ReminderRow(reminder: reminder, now: now)
            }
            if list.count > 3 {
                RowDivider(inset: 0)
                AgentCardLinkRow(title: L10n.f("ios_agent_reminders_see_all", "See all %1$d", list.count)) {
                    model.push(.agentReminders(agent.id))
                }
                .accessibilityIdentifier("agent-reminders-see-all")
            }
        case .failed(let offline):
            if offline || workspace.isOffline {
                AgentCardNote(text: L10n.t("ios_agent_reminders_offline", "Reminders show up when you’re back online."))
            } else {
                AgentInlineRetry(text: L10n.t("ios_agent_reminders_load_failed", "Couldn’t load reminders."), retrying: retrying) {
                    retrying = true
                    Task {
                        await store.loadReminders(agent.id)
                        retrying = false
                    }
                }
            }
        default:
            if workspace.isOffline {
                AgentCardNote(text: L10n.t("ios_agent_reminders_offline", "Reminders show up when you’re back online."))
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach([230, 180] as [CGFloat], id: \.self) { width in
                        VStack(alignment: .leading, spacing: 8) {
                            SkeletonBlock(width: width, height: 13)
                            SkeletonBlock(width: width - 60, height: 10)
                        }
                        .padding(.vertical, 12)
                        .padding(.horizontal, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: L10n.t("ios_loading", "Loading")))
            }
        }
    }
}

/// One scheduled reminder: what it says, when, its rule and where it posts.
struct ReminderRow: View {
    let reminder: AgentReminder
    let now: Date
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace

    private var rule: String? {
        guard let text = reminder.recurrence?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        return ReminderRecurrence.parse(text)?.text() ?? text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: reminder.title)
                    .raftFont(.activityTitle)
                    .foregroundStyle(Color.raftTextPrimary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let date = reminder.fireDate {
                    HStack(spacing: 5) {
                        Image(systemName: "clock").font(.system(size: 12))
                        Text(verbatim: "\(AgentFormat.relative(date, now: now)) · \(AgentFormat.absolute(date))")
                            .lineLimit(1)
                    }
                    .raftFont(.footnote)
                    .foregroundStyle(Color.raftTextSecondary)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: a11yLabel))
            if rule != nil || reminder.channelName != nil {
                HStack(spacing: 6) {
                    if let rule {
                        HStack(spacing: 4) {
                            Image(systemName: "repeat").font(.system(size: 11, weight: .semibold))
                            Text(verbatim: rule).lineLimit(1)
                        }
                        .raftFont(.grotesk(RaftFont.semibold, 12, relativeTo: .caption))
                        .foregroundStyle(Color.raftTextSecondary)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(Color.raftFill, in: Capsule())
                        .accessibilityHidden(true)
                    }
                    if let name = reminder.channelName {
                        channelChip(name)
                    }
                }
                .padding(.top, 8)
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("reminder-row")
    }

    private var a11yLabel: String {
        var parts = [reminder.title]
        if let date = reminder.fireDate {
            parts.append(AgentFormat.relative(date, now: now))
            parts.append(AgentFormat.spokenAbsolute(date))
        }
        if let rule { parts.append(L10n.f("ios_agent_reminder_repeats_a11y", "repeats %1$@", rule)) }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder private func channelChip(_ name: String) -> some View {
        let row = reminder.channelId.flatMap { workspace.channelList.row(id: $0) }
        let label = HStack(spacing: 4) {
            Image(systemName: "number")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.raftTextSecondary)
            Text(verbatim: name)
                .lineLimit(1)
                .foregroundStyle(row == nil ? Color.raftTextTertiary : Color.raftTextPrimary)
        }
        .raftFont(.grotesk(RaftFont.semibold, 12, relativeTo: .caption))
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        if let row, let id = reminder.channelId {
            Button {
                model.push(.conversation(ConversationRef(channelId: id, title: row.title, kind: .channel, lastReadSeq: row.maxReadSeq)))
            } label: {
                label
                    .padding(.vertical, 11)
                    .contentShape(Rectangle())
                    .padding(.vertical, -11)
            }
            .buttonStyle(ChipPressStyle())
            .accessibilityLabel(Text(verbatim: L10n.f("ios_agent_reminder_open_channel_a11y", "Open %1$@", "#\(name)")))
            .accessibilityIdentifier("reminder-channel-chip")
        } else {
            label
                .accessibilityLabel(Text(verbatim: "#\(name)"))
        }
    }

    private struct ChipPressStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .overlay {
                    if configuration.isPressed {
                        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.raftRowPressed)
                    }
                }
        }
    }
}

// MARK: Activity & Sub-agents (§24.6 D5 — Scheme A single-layer segmented control)

/// All 50 steps, newest first, with optional single-layer `Log | Sub-agents (n)` switcher
/// when the runtime supports sub-agents or sub-agent lineage exists in loaded entries.
struct AgentLogView: View {
    let agentId: String

    private enum Segment: Hashable {
        case log
        case subagents
    }

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @State private var scrolledDown = false
    @State private var segment: Segment = .log

    init(agentId: String) {
        self.agentId = agentId
        #if DEBUG
        if PreviewGallery.screen == "adv-04" {
            _segment = State(initialValue: .subagents)
        }
        #endif
    }

    private var store: AgentsStore { workspace.agents }

    var body: some View {
        let agent = store.agent(agentId)
        let entries = store.logs[agentId]?.value ?? []
        let aggregation = AgentSubagentLineageBuilder.build(from: entries)
        let showsSubagentsTab: Bool = {
            if let agent {
                return AgentAdvancedPermissions.showsSubagentsSection(agent: agent, subagentCount: aggregation.runs.count)
            }
            return !aggregation.runs.isEmpty
        }()

        TimelineView(.periodic(from: .now, by: 60)) { context in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 14) {
                        Color.clear.frame(height: 1).id("top")

                        if showsSubagentsTab {
                            Picker("", selection: $segment) {
                                Text(verbatim: L10n.t("ios_agent_activity_seg_log", "Log"))
                                    .tag(Segment.log)
                                Text(verbatim: aggregation.runs.isEmpty
                                    ? L10n.t("ios_agent_activity_seg_subagents", "Sub-agents")
                                    : L10n.f("ios_agent_activity_seg_subagents_count", "Sub-agents (%1$d)", aggregation.runs.count)
                                )
                                .tag(Segment.subagents)
                            }
                            .pickerStyle(.segmented)
                            .padding(.horizontal, 16)
                            .accessibilityIdentifier("agent-activity-segment")
                        }

                        if showsSubagentsTab && segment == .subagents {
                            AgentSubagentsListContent(
                                agentId: agentId,
                                runs: aggregation.runs,
                                now: context.date
                            )
                        } else {
                            content(agent: agent, aggregation: aggregation, now: context.date)
                        }
                    }
                    .padding(.top, 12)
                    .padding(.bottom, 40)
                }
                .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 80 } action: { _, down in
                    scrolledDown = down
                    if !down { store.clearNewSteps(agentId) }
                }
                .overlay(alignment: .top) {
                    let count = store.newSteps[agentId] ?? 0
                    if count > 0, scrolledDown, segment == .log {
                        Button {
                            withAnimation(.snappy(duration: 0.3)) { proxy.scrollTo("top", anchor: .top) }
                            store.clearNewSteps(agentId)
                        } label: {
                            Text(verbatim: L10n.f("ios_agent_new_steps", "%1$d new steps", count))
                                .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                                .foregroundStyle(Color.raftTextPrimary)
                                .padding(.horizontal, 14)
                                .frame(height: 32)
                                .raftGlass(Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .accessibilityIdentifier("agent-log-new-steps")
                    }
                }
            }
        }
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .raftNavigationTitle(L10n.t("ios_agent_section_activity", "Activity"), subtitle: agent?.visibleName)
        .refreshable { await detachedRefresh { await store.loadLog(agentId) } }
        .task { await store.loadLog(agentId) }
        .accessibilityIdentifier("agent-log")
    }

    @ViewBuilder private func content(
        agent: AgentProfile?,
        aggregation: AgentSubagentLineageBuilder.Aggregation,
        now: Date
    ) -> some View {
        switch store.logs[agentId] {
        case .loaded(let entries):
            let steps = AgentStep.steps(entries)
            if steps.isEmpty {
                RaftGroupCard { AgentActivityEmpty(name: agent?.visibleName ?? "") }
            } else {
                let busy = agent.map { store.state(of: $0).isBusy } ?? false
                RaftGroupCard {
                    ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                        let linkedRunId = aggregation.runIdByEntryId[step.entry.id]
                            ?? step.entry.callId.flatMap { aggregation.runIdByCallId[$0] }
                        AgentStepRow(
                            step: step,
                            current: index == 0 && busy,
                            last: index == steps.count - 1,
                            now: now,
                            subagentRunId: linkedRunId,
                            onOpenSubagent: { runId in
                                model.push(.agentSubagent(agentId: agentId, runId: runId))
                            }
                        )
                    }
                }
            }
        case .failed(let offline):
            RaftGroupCard {
                if offline || workspace.isOffline {
                    AgentCardNote(text: L10n.t("ios_agent_activity_offline", "Activity shows up when you’re back online."))
                } else {
                    AgentInlineRetry(text: L10n.t("ios_agent_activity_load_failed", "Couldn’t load activity."), retrying: false) {
                        Task { await store.loadLog(agentId) }
                    }
                }
            }
        case .forbidden:
            Text(verbatim: L10n.f("ios_agent_activity_permission_note", "Only admins and %1$@’s creator can see its activity, usage, and reminders.", agent?.visibleName ?? ""))
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 30)
        default:
            RaftGroupCard { AgentStepSkeleton() }
        }
    }
}

// MARK: All reminders (51g)

struct AgentRemindersView: View {
    let agentId: String
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @State private var hadReminders = false

    private var store: AgentsStore { workspace.agents }

    var body: some View {
        let list = store.reminders[agentId]?.value ?? []
        TimelineView(.periodic(from: .now, by: 60)) { context in
            ScrollView {
                RaftGroupCard {
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, reminder in
                        if index > 0 { RowDivider(inset: 14) }
                        ReminderRow(reminder: reminder, now: context.date)
                    }
                }
                .padding(.top, 12)
                .padding(.bottom, 40)
            }
        }
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .raftNavigationTitle(L10n.t("ios_agent_section_reminders", "Reminders"), subtitle: store.agent(agentId)?.visibleName)
        .refreshable { await detachedRefresh { await store.loadReminders(agentId) } }
        .task { await store.loadReminders(agentId) }
        .onChange(of: list.count, initial: true) { _, count in
            if count > 0 { hadReminders = true }
            if count == 0, hadReminders, store.reminders[agentId]?.value != nil {
                hadReminders = false
                model.pop()
            }
        }
        .accessibilityIdentifier("agent-reminders-page")
    }
}
