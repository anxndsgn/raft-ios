import SwiftUI

// MARK: - Capsule (above the composer)

/// "N agents are working here": stacked avatars and one line, a glass capsule left-aligned above
/// the composer of a joined, unarchived channel. Tapping opens `WorkingHereSheet`.
struct WorkingHereCapsule: View {
    let display: WorkingHereDisplay
    let directory: DirectoryStore
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var segments: [WorkingHereSegment] { WorkingHereCopy.segments(for: display.summary) }

    private func personas(_ ids: [String]) -> [Persona] {
        ids.map { directory.persona(type: "agent", id: $0, name: nil) }
    }

    var body: some View {
        Button(action: action) {
            // Room first for the sentence: three faces, then one face and "+N", then none; only
            // the last truncates.
            ViewThatFits(in: .horizontal) {
                tier(display.avatarIds, overflow: display.overflow, truncates: false)
                if display.avatarIds.count > 1 {
                    let compact = display.compact
                    tier(compact.avatarIds, overflow: compact.overflow, truncates: false)
                }
                tier([], overflow: 0, truncates: true)
            }
            // A change of tier swaps at once (no crossfade between two layouts); the sentence
            // still fades within a tier and the faces still pop in and out (their own animations).
            .transaction { $0.animation = nil }
            .padding(.leading, 7)
            .padding(.trailing, 12)
            .frame(minHeight: 32)
            .background {
                if !reduceTransparency { Capsule().fill(.ultraThinMaterial) }
            }
            .raftGlass(Capsule(), interactive: true)
            .overlay(Capsule().strokeBorder(scheme == .dark ? Color(hex: 0xFAFAF7, alpha: 0.14) : Color.raftInk.opacity(0.09), lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(WorkingHerePressStyle())
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: WorkingHereCopy.plain(segments)))
        .accessibilityHint(Text(verbatim: WorkingHereStrings.capsuleHint))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("working-here-capsule")
    }

    @ViewBuilder
    private func tier(_ ids: [String], overflow: Int, truncates: Bool) -> some View {
        HStack(spacing: 8) {
            if !ids.isEmpty {
                WorkingHereAvatarStack(personas: personas(ids), overflow: overflow)
                    .accessibilityHidden(true)
            }
            Text(WorkingHereCapsule.attributed(segments))
                .lineLimit(1)
                .truncationMode(.tail)
                .fixedSize(horizontal: !truncates, vertical: false)
                .contentTransition(.opacity)
                .animation(.easeInOut(duration: 0.2), value: segments)
        }
    }

    /// Grotesk Medium 13 secondary; names and the count SemiBold primary.
    static func attributed(_ segments: [WorkingHereSegment]) -> AttributedString {
        var result = AttributedString()
        for segment in segments {
            var run = AttributedString(segment.text)
            run.font = .custom(segment.emphasized ? RaftFont.semibold : RaftFont.medium, size: 13, relativeTo: .footnote)
            run.foregroundColor = segment.emphasized ? Color.raftTextPrimary : Color.raftTextSecondary
            result += run
        }
        return result
    }
}

/// Up to three 19pt avatars, each overlapping the one before by 5pt inside a 1.5pt canvas cut,
/// then "+N".
struct WorkingHereAvatarStack: View {
    let personas: [Persona]
    let overflow: Int

    @Environment(\.colorScheme) private var scheme
    private static let ring: CGFloat = 1.5

    var body: some View {
        HStack(spacing: -(5 + 2 * Self.ring)) {
            ForEach(personas, id: \.id) { persona in
                cut(AvatarView(persona: persona, size: .xs), radius: AvatarSize.xs.cornerRadius)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
            if overflow > 0 {
                cut(more, radius: 3)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .animation(.streamPush, value: personas.map(\.id))
        .animation(.streamPush, value: overflow)
    }

    private var more: some View {
        Text(verbatim: "+\(overflow)")
            .font(.custom(RaftFont.mono, size: 10, relativeTo: .caption2))
            .foregroundStyle(Color.raftTextPrimary)
            .padding(.horizontal, 3)
            .frame(minWidth: 19, minHeight: 19, maxHeight: 19)
            .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.raftFill))
            .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(Color.raftInk, lineWidth: 1))
            .fixedSize()
    }

    private func cut<Content: View>(_ content: Content, radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius + Self.ring, style: .continuous)
        return content
            .padding(Self.ring)
            .background(shape.fill(Color.raftCanvas))
            .overlay {
                if scheme == .dark { shape.strokeBorder(Color(hex: 0xFAFAF7, alpha: 0.25), lineWidth: 1) }
            }
    }
}

private struct WorkingHerePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(duration: 0.2, bounce: 0), value: configuration.isPressed)
    }
}

/// Feeds the capsule: the channel's working agents (directory × roster × typing) into the
/// throttle, and reads the roster when the channel opens or its membership changes. Kept out of
/// `ChatView`'s body so agent activity does not redraw the whole page.
struct WorkingHereFeed: View {
    let workspace: Workspace
    let store: ConversationStore
    let eligible: Bool
    let throttle: WorkingHereThrottle

    private var revision: Int { workspace.membersRevision[store.channelId] ?? 0 }

    var body: some View {
        let target = eligible ? WorkingHereDisplay(agents: workspace.workingHereAgents(channelId: store.channelId, typingIds: store.typingAgentIds)) : nil
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: target, initial: true) { _, next in throttle.submit(next) }
            .task(id: "\(store.channelId)|\(revision)|\(eligible)") {
                guard eligible else { return }
                await workspace.channelAgentRosters.refresh(channelId: store.channelId, revision: revision)
            }
    }
}

// MARK: - Sheet

/// "Working here": the channel's working agents with what each is doing and for how long.
/// Finished ones read "Done" for 2s and fold away; when everyone is done the empty state stays
/// (the sheet does not close by itself). A row closes the sheet, then opens the agent's page.
struct WorkingHereSheet: View {
    let store: ConversationStore
    let channelName: String
    let onOpenAgent: (String) -> Void

    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var rows: [WorkingHereRow] = []
    @State private var seeded = false
    @AccessibilityFocusState private var titleFocused: Bool

    private var live: [WorkingHereAgent] {
        workspace.workingHereAgents(channelId: store.channelId, typingIds: store.typingAgentIds)
    }

    private var workingCount: Int { rows.filter { !$0.isDone }.count }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                if seeded && rows.isEmpty {
                    empty
                } else {
                    card
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .subscribesAgentActivity(workspace, rows.filter { !$0.isDone }.map(\.id))
        .onAppear {
            rows = WorkingHere.rows(previous: [], live: live, now: .now)
            seeded = true
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                titleFocused = true
            }
        }
        .onChange(of: live) { _, next in update(next) }
    }

    private func update(_ next: [WorkingHereAgent]) {
        let before = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let merged = WorkingHere.rows(previous: rows, live: next, now: .now)
        withAnimation(.streamPush) { rows = merged }
        for row in merged where row.isDone && before[row.id]?.isDone != true {
            let doneAt = row.doneAt
            Task { @MainActor in
                try? await Task.sleep(for: WorkingHere.doneHold)
                withAnimation(.easeOut(duration: 0.25)) {
                    rows.removeAll { $0.id == row.id && $0.doneAt == doneAt }
                }
            }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: WorkingHereStrings.sheetTitle)
                        .font(.custom(RaftFont.bold, size: 17, relativeTo: .headline))
                        .foregroundStyle(Color.raftTextPrimary)
                        .accessibilityLabel(Text(verbatim: WorkingHereStrings.headerLabel(count: workingCount)))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityFocused($titleFocused)
                    if workingCount > 0 {
                        Text(verbatim: "\(workingCount)")
                            .font(.custom(RaftFont.mono, size: 12, relativeTo: .caption))
                            .foregroundStyle(Color.raftTextTertiary)
                            .contentTransition(.numericText())
                            .accessibilityHidden(true)
                    }
                }
                Spacer(minLength: 8)
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.raftTextPrimary)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.raftFill))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: WorkingHereStrings.close))
                .accessibilityIdentifier("working-here-close")
            }
            Text(verbatim: "#" + channelName.trimmingPrefix("#"))
                .font(.custom(RaftFont.regular, size: 13, relativeTo: .footnote))
                .foregroundStyle(Color.raftTextTertiary)
                .lineLimit(1)
        }
        .padding(.top, 14)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    // MARK: Rows

    private var cardFill: Color { scheme == .dark ? Color(hex: 0x2C2C29) : Color(hex: 0xF7F5F2) }

    private var card: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    VStack(spacing: 0) {
                        if index > 0 { RowDivider(inset: 58) }
                        WorkingHereRowView(
                            row: row,
                            persona: workspace.directory.persona(type: "agent", id: row.id, name: row.name),
                            action: action(for: row),
                            now: context.date
                        ) {
                            onOpenAgent(row.id)
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .background(cardFill, in: .rect(cornerRadius: 16, style: .continuous))
            .clipShape(.rect(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
    }

    /// The second line: typing, the agent's current action (`DMActivityMapper`'s table), or
    /// Thinking / Working without a detail.
    private func action(for row: WorkingHereRow) -> WorkingHereAction {
        if row.isDone { return WorkingHereAction(symbol: "checkmark", label: WorkingHereStrings.done, isDone: true) }
        if store.typingAgentIds.contains(row.id) {
            return WorkingHereAction(symbol: "ellipsis.bubble", label: WorkingHereStrings.actionTyping)
        }
        guard let agent = workspace.directory.agent(row.id) else {
            return WorkingHereAction(symbol: "sparkles", label: WorkingHereStrings.actionWorking)
        }
        let thinking = AgentRuntimeStatus.normalized(activity: agent.activity, status: agent.status) == .thinking
        let fallback = WorkingHereAction(symbol: "sparkles", label: thinking ? WorkingHereStrings.actionThinking : WorkingHereStrings.actionWorking)
        let detail = agent.activityDetail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let kind = agent.activityDetailKind?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !detail.isEmpty || !kind.isEmpty else { return fallback }
        let presentation = DMActivityMapper.resolve(activity: agent.activity, detail: agent.activityDetail, detailKind: agent.activityDetailKind)
        if presentation.isStatusOnly || presentation.key == "thinking" || presentation.key == "error" { return fallback }
        return WorkingHereAction(symbol: presentation.symbol, label: presentation.activeLabel)
    }

    // MARK: Empty

    /// The empty state's square: the spec's warm fill (`raftFill`'s #F3F3F3 reads white on the
    /// sheet's glass), `raftFill` in dark.
    private static let emptyFill = Color(light: Color(hex: 0xEFEDE9), dark: Color(hex: 0x32322F))

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Color.raftTextPrimary)
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Self.emptyFill))
                .accessibilityHidden(true)
                .padding(.bottom, 4)
            Text(verbatim: WorkingHereStrings.emptyTitle)
                .raftFont(.rowTitle)
                .foregroundStyle(Color.raftTextPrimary)
            Text(verbatim: WorkingHereStrings.emptyDetail)
                .font(.system(size: 14))
                .foregroundStyle(Color.raftTextTertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.top, 34)
        .padding(.bottom, 40)
        .accessibilityElement(children: .combine)
        .transition(.opacity)
    }
}

struct WorkingHereAction: Equatable {
    var symbol: String
    var label: String
    var isDone = false
}

private struct WorkingHereRowView: View {
    let row: WorkingHereRow
    let persona: Persona
    let action: WorkingHereAction
    let now: Date
    let open: () -> Void

    @Environment(\.colorScheme) private var scheme

    private var elapsed: TimeInterval? {
        guard !row.isDone, let since = row.busySince else { return nil }
        return now.timeIntervalSince(since)
    }

    private var doneColor: Color { scheme == .dark ? .raftLime : Color(hex: 0x4F7A1F) }

    var body: some View {
        Button(action: open) {
            HStack(alignment: .center, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    AvatarView(persona: persona, size: .row)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(verbatim: row.name)
                                .raftFont(.rowTitle)
                                .foregroundStyle(Color.raftTextPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            if let elapsed {
                                Text(verbatim: WorkingHereFormat.elapsed(seconds: elapsed))
                                    .font(.custom(RaftFont.mono, size: 11, relativeTo: .caption2))
                                    .monospacedDigit()
                                    .foregroundStyle(Color.raftTextTertiary)
                            }
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Image(systemName: action.symbol)
                                .font(.system(size: 11, weight: .medium))
                            Text(verbatim: action.label)
                                .font(.custom(RaftFont.medium, size: 13, relativeTo: .footnote))
                                .lineSpacing(18 - 13 * 1.276)
                                .lineLimit(2)
                                .truncationMode(.tail)
                                .multilineTextAlignment(.leading)
                        }
                        .foregroundStyle(action.isDone ? doneColor : Color.raftTextSecondary)
                    }
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.raftTextTertiary)
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 14)
            .frame(minHeight: 64)
            .opacity(row.isDone ? 0.45 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkingHereRowPressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityHint(Text(verbatim: WorkingHereStrings.rowHint))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("working-here-row-\(row.id)")
    }

    private var label: String {
        if row.isDone { return WorkingHereStrings.rowDoneLabel(name: row.name) }
        let spoken = elapsed.map { WorkingHereFormat.spokenElapsed(seconds: $0) } ?? ""
        return WorkingHereStrings.rowLabel(name: row.name, action: action.label, elapsed: spoken)
    }
}

private struct WorkingHereRowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color.raftRowPress : Color.clear)
    }
}
