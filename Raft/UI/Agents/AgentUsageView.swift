import Charts
import SwiftUI
import UIKit

// MARK: 82 Agent usage (§19.3)

/// One agent's token usage over 7 or 30 UTC days: the big number with its change, a bar per
/// day (tap a bar for that day), the token kinds, context and models. Pushed from the agent
/// page's Today row.
struct AgentUsageView: View {
    let agentId: String

    @Environment(AppModel.self) private var app
    @Environment(Workspace.self) private var workspace
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: AgentUsageModel?
    @State private var showsSkeleton = false

    private var rangeStorageKey: String { "raft.usageRange.\(workspace.accountId)" }

    private func loadStoredRange() -> AgentUsageRange {
        guard let raw = UserDefaults.standard.object(forKey: rangeStorageKey) as? Int,
              let range = AgentUsageRange(rawValue: raw) else {
            return .week
        }
        return range
    }

    private func saveStoredRange(_ range: AgentUsageRange) {
        UserDefaults.standard.set(range.rawValue, forKey: rangeStorageKey)
    }

    private var agent: AgentProfile? { workspace.agents.agent(agentId) }
    private var agentName: String { agent?.visibleName ?? "" }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if let model { content(model) }
            }
            .padding(.top, 8)
            .padding(.bottom, 40)
        }
        .scrollContentBackground(.hidden)
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .raftNavigationTitle(UsageStrings.title, subtitle: agentName)
        .refreshable { await detachedRefresh { await model?.load(silent: true) } }
        .task {
            if model == nil {
                model = AgentUsageModel(agentId: agentId, range: loadStoredRange(), api: workspace.api, serverId: workspace.serverId)
            }
        }
        .task(id: TaskKey(range: model?.range, ready: model != nil)) {
            guard let model else { return }
            showsSkeleton = false
            if model.report == nil { await model.load() }
        }
        .task(id: model?.phase == .loading) {
            // §19.3.6: blank for the first second, the skeleton after that.
            guard model?.phase == .loading else { showsSkeleton = false; return }
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { showsSkeleton = true }
        }
        .task(id: scenePhase) {
            // Today's bar stays current while the page is in front.
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                await model?.load(silent: true)
            }
        }
        .onChange(of: model?.isRefused == true) { _, refused in
            guard refused else { return }
            workspace.agents.revokeUsage(agentId)
            app.pop()
        }
        .sensoryFeedback(.selection, trigger: model?.selectedKey) { _, new in new != nil }
        .accessibilityIdentifier("agent-usage")
    }

    private struct TaskKey: Hashable {
        var range: AgentUsageRange?
        var ready: Bool
    }

    @ViewBuilder private func content(_ model: AgentUsageModel) -> some View {
        let report = model.report
        if report?.unsupported == nil {
            rangePicker(model)
        }
        switch model.phase {
        case .loaded(let report):
            if let reason = report.unsupported {
                unsupported(reason, report: report)
            } else if let figures = model.figures {
                if figures.isEmpty {
                    empty(figures, report: report, range: model.range)
                } else {
                    AgentUsageFiguresView(model: model, figures: figures, report: report)
                }
            }
        case .failed:
            EmptyStateView(title: UsageStrings.loadFailed) {
                IllustrationSticker(systemImage: "chart.bar", color: .raftStone)
            } actions: {
                SecondaryButton(title: UsageStrings.retry, compact: true) {
                    Task { await model.load() }
                }
            }
            .accessibilityIdentifier("agent-usage-error")
        case .idle, .loading, .refused:
            if showsSkeleton { AgentUsageSkeleton() }
        }
    }

    private func rangePicker(_ model: AgentUsageModel) -> some View {
        Picker(UsageStrings.title, selection: Binding(get: { model.range }, set: { range in
            model.range = range
            saveStoredRange(range)
        })) {
            Text(verbatim: UsageStrings.rangeLabel(.week)).tag(AgentUsageRange.week)
            Text(verbatim: UsageStrings.rangeLabel(.month)).tag(AgentUsageRange.month)
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
        .accessibilityIdentifier("agent-usage-range")
    }

    private func empty(_ figures: AgentUsageFigures, report: AgentUsageReport, range: AgentUsageRange) -> some View {
        let detail: String
        if report.since == nil {
            detail = UsageStrings.neverRan(agentName)
        } else {
            let since = figures.lastActiveDay ?? AgentUsageFigures.date(report.from) ?? figures.days.first?.date ?? .now
            detail = UsageStrings.idleSince(agentName, UsageDates.monthDay(since))
        }
        return EmptyStateView(title: UsageStrings.emptyTitle(range), detail: detail) {
            IllustrationSticker(systemImage: "chart.bar", color: .raftCyan)
        } actions: {
            EmptyView()
        }
        .accessibilityIdentifier("agent-usage-empty")
    }

    private func unsupported(_ reason: AgentUsageUnsupported, report: AgentUsageReport) -> some View {
        let title: String
        let detail: String
        let symbol: String
        switch reason {
        case .computerTooOld:
            let computer = agent.flatMap { workspace.agents.computerName(for: $0) } ?? UsageStrings.itsComputer
            title = UsageStrings.computerTooOldTitle
            detail = UsageStrings.computerTooOld(computer)
            symbol = "desktopcomputer"
        case .runtimeNoUsage:
            let runtime = agent?.runtimeLabel ?? report.rows.last?.runtime.map(AgentProfile.runtimeDisplayName) ?? ""
            title = UsageStrings.runtimeNoUsageTitle(runtime)
            detail = UsageStrings.runtimeNoUsage(agentName, runtime)
            symbol = "chart.bar.xaxis"
        case .notRun:
            title = UsageStrings.emptyTitle(model?.range ?? .week)
            detail = UsageStrings.neverRan(agentName)
            symbol = "chart.bar"
        case .noComputer:
            title = UsageStrings.noComputerTitle
            detail = UsageStrings.noComputer(agentName)
            symbol = "cpu"
        }
        return EmptyStateView(title: title, detail: detail) {
            IllustrationSticker(systemImage: symbol, color: .raftStone)
        } actions: {
            EmptyView()
        }
        .accessibilityIdentifier("agent-usage-unsupported")
    }
}

// MARK: Figures

private struct AgentUsageFiguresView: View {
    @Bindable var model: AgentUsageModel
    let figures: AgentUsageFigures
    let report: AgentUsageReport

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AgentUsageHeadline(figures: figures, asOf: report.asOf, includeCacheReads: model.includeCacheReads)
                .padding(.horizontal, 30)
                .padding(.top, 18)
                .padding(.bottom, 14)
            RaftGroupCard {
                VStack(alignment: .trailing, spacing: 8) {
                    AgentUsageChart(figures: figures, includeCacheReads: model.includeCacheReads) { key in
                        withAnimation(.snappy) { model.toggle(key) }
                    }
                    .frame(height: 150)
                    Text(verbatim: figures.selected == nil ? "\(UsageStrings.daysInUTC) · \(UsageStrings.todaySoFar)" : UsageStrings.daysInUTC)
                        .raftFont(.caption)
                        .foregroundStyle(Color.raftTextTertiary)
                }
                .padding(14)
                RowDivider(inset: 0)
                Toggle(isOn: Binding(get: { model.includeCacheReads }, set: { on in
                    withAnimation(.snappy) { model.includeCacheReads = on }
                })) {
                    Text(verbatim: UsageStrings.includeCacheReads)
                        .raftFont(.grotesk(RaftFont.medium, 15, relativeTo: .subheadline))
                        .foregroundStyle(Color.raftTextPrimary)
                }
                .tint(.raftYellow)
                .padding(.horizontal, 14)
                .frame(minHeight: 52)
                .accessibilityIdentifier("agent-usage-cache-toggle")
            }
            AgentUsageSectionTitle(text: UsageStrings.tokenTypes)
            AgentUsageTypesCard(counts: figures.counts)
            AgentUsageSectionTitle(text: UsageStrings.context)
            AgentUsageContextCard(figures: figures, report: report)
            if !figures.models.isEmpty {
                AgentUsageSectionTitle(text: UsageStrings.models)
                AgentUsageModelsCard(models: figures.models)
            }
        }
    }
}

private struct AgentUsageSectionTitle: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .raftFont(.footnoteStrong)
            .foregroundStyle(Color.raftTextSecondary)
            .padding(.horizontal, 30)
            .padding(.top, 24)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: Headline

private struct AgentUsageHeadline: View {
    let figures: AgentUsageFigures
    let asOf: Date?
    let includeCacheReads: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .raftFont(.footnoteStrong)
                    .foregroundStyle(Color.raftTextSecondary)
                Text(verbatim: AgentUsageFormat.tokens(figures.headline))
                    .font(.custom(RaftFont.monoBold, size: 40, relativeTo: .largeTitle))
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .foregroundStyle(Color.raftTextPrimary)
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(minHeight: 48, alignment: .leading)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: spoken))
            if let change = figures.change {
                HStack(spacing: 4) {
                    Image(systemName: change >= 0 ? "arrow.up.right" : "arrow.down.right")
                        .font(.system(size: 13, weight: .semibold))
                    Text(verbatim: changeText(change))
                        .raftFont(.footnoteStrong)
                }
                .foregroundStyle(Color.raftTextPrimary)
                .padding(.horizontal, 8)
                .frame(minHeight: 24)
                .background(Color.raftFill, in: .rect(cornerRadius: 6, style: .continuous))
                .accessibilityHidden(true)
                .accessibilityIdentifier("agent-usage-change")
            }
            Text(verbatim: meta)
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextTertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var title: String {
        if let selected = figures.selected { return UsageStrings.dayTitle(UsageDates.weekdayMonthDay(selected.date)) }
        return UsageStrings.periodTitle(figures.range)
    }

    private func changeText(_ change: Double) -> String {
        let percent = AgentUsageFormat.changePercent(change)
        if let base = figures.baseDay { return UsageStrings.changeVersusDay(percent, UsageDates.weekdayMonthDay(base)) }
        return UsageStrings.changeVersusPeriod(percent, figures.range)
    }

    private var meta: String {
        var parts: [String] = []
        if figures.selected == nil, let asOf { parts.append(UsageStrings.asOf(RaftFormat.clock(asOf))) }
        parts.append(UsageStrings.turns(figures.counts.turns))
        if !includeCacheReads { parts.append(UsageStrings.excludesCacheReads) }
        return parts.joined(separator: " · ")
    }

    private var spoken: String {
        var text = "\(title), " + UsageStrings.tokensSpoken(figures.headline)
        if let change = figures.change {
            text += ", " + (change >= 0 ? UsageStrings.upSpoken : UsageStrings.downSpoken) + " " + changeText(change)
        }
        return text
    }
}

// MARK: Chart

private struct AgentUsageChart: View {
    let figures: AgentUsageFigures
    let includeCacheReads: Bool
    let pick: (String?) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale
    @State private var width: CGFloat = 340
    @State private var dragging = false

    private var ink: Color { scheme == .dark ? Color(hex: 0xFAFAF7) : .raftInk }

    var body: some View {
        let selectedKey = figures.selected?.key
        Chart(figures.days) { day in
            let value = day.noData ? 0 : (day.counts.chartTokens(includeCacheReads: includeCacheReads) ?? 0)
            BarMark(
                x: .value("Day", day.key),
                y: .value("Tokens", value),
                width: barWidth
            )
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4, style: .continuous))
            .foregroundStyle(fill(day, selectedKey: selectedKey))
            .accessibilityLabel(Text(verbatim: UsageDates.spokenDay(day.date)))
            .accessibilityValue(Text(verbatim: day.partial ? UsageStrings.tokensSoFarSpoken(value) : UsageStrings.tokensSpoken(value)))
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(Color.raftHairline)
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(verbatim: AgentNumbers.compact(Int64(number)))
                            .font(.custom(RaftFont.mono, size: 11, relativeTo: .caption2))
                            .foregroundStyle(Color.raftTextTertiary)
                    }
                }
            }
        }
        .chartXAxis {
            // A categorical axis draws every value it is given (`values:` did not thin it): every
            // day gets a mark, only the 7-day stride (and the selected day) a label (Colo 6351).
            let shown = Set(axisKeys)
            AxisMarks(values: figures.days.map(\.key)) { value in
                AxisValueLabel(collisionResolution: .disabled) {
                    if let key = value.as(String.self), shown.contains(key) || key == selectedKey,
                       let day = figures.days.first(where: { $0.key == key }) {
                        Text(verbatim: label(day))
                            .font(.custom(key == selectedKey ? RaftFont.monoBold : RaftFont.mono, size: 11, relativeTo: .caption2))
                            .foregroundStyle(key == selectedKey ? Color.raftTextPrimary : Color.raftTextTertiary)
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                let plot = proxy.plotFrame.map { geometry[$0] } ?? .zero
                ZStack(alignment: .topLeading) {
                    if let selected = figures.selected, let x = proxy.position(forX: selected.key),
                       let top = proxy.position(forY: selected.counts.chartTokens(includeCacheReads: includeCacheReads) ?? 0),
                       let bottom = proxy.position(forY: 0) {
                        // The picked bar's 1.5 ink ring (and the die-cut ring in dark).
                        let height = max(0, bottom - top)
                        UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4, style: .continuous)
                            .strokeBorder(Color.raftInk, lineWidth: RaftLine.ink)
                            .background {
                                if scheme == .dark {
                                    UnevenRoundedRectangle(topLeadingRadius: 5, topTrailingRadius: 5, style: .continuous)
                                        .stroke(Color.raftDieCut, lineWidth: RaftLine.ink)
                                        .padding(-1.5)
                                }
                            }
                            .frame(width: renderedBarWidth, height: height)
                            .offset(x: plot.minX + x - renderedBarWidth / 2, y: plot.minY + top)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    Rectangle()
                        .fill(Color.clear)
                        .contentShape(Rectangle())
                        .frame(width: plot.width, height: geometry.size.height)
                        .offset(x: plot.minX)
                        .onTapGesture(coordinateSpace: .local) { location in
                            pick(key(at: location.x, proxy: proxy))
                        }
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 12)
                                .onChanged { drag in
                                    guard dragging || abs(drag.translation.width) > abs(drag.translation.height) else { return }
                                    dragging = true
                                    if let key = key(at: drag.location.x, proxy: proxy), key != figures.selected?.key { pick(key) }
                                }
                                .onEnded { _ in dragging = false }
                        )
                }
                .onAppear { width = geometry.size.width }
                .onChange(of: geometry.size.width) { _, new in width = new }
            }
        }
        .accessibilityIdentifier("agent-usage-chart")
    }

    private func key(at x: CGFloat, proxy: ChartProxy) -> String? {
        if let key: String = proxy.value(atX: x) { return key }
        // Between bars: the nearest one.
        let positions = figures.days.compactMap { day in proxy.position(forX: day.key).map { (day.key, $0) } }
        return positions.min { abs($0.1 - x) < abs($1.1 - x) }?.0
    }

    /// 7 days: 26pt (34 on the wide Duo layout); 30 days: 60% of the slot.
    private var barWidth: MarkDimension {
        figures.range == .week ? .fixed(renderedBarWidth) : .ratio(0.6)
    }

    private var renderedBarWidth: CGFloat {
        if figures.range == .week { return width > 420 ? 34 : 26 }
        return max(2, (width - 40) / CGFloat(max(1, figures.days.count)) * 0.6)
    }

    private var axisKeys: [String] {
        guard figures.range == .month else { return figures.days.map(\.key) }
        // Every 7 days on the 1st, 8th, 15th, 22nd, 29th (Colo 6351: Nov 1 / Nov 8 …), UTC days.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        return figures.days.filter { (utc.component(.day, from: $0.date) - 1) % 7 == 0 }.map(\.key)
    }

    private func label(_ day: AgentUsageDay) -> String {
        if figures.range == .week { return UsageDates.weekday(day.date) + (day.partial ? "*" : "") }
        return UsageDates.monthDay(day.date) + (day.partial ? "*" : "")
    }

    private func fill(_ day: AgentUsageDay, selectedKey: String?) -> AnyShapeStyle {
        if day.key == selectedKey { return AnyShapeStyle(Color.raftYellow) }
        let opacity = selectedKey == nil ? 0.55 : 0.22
        if day.partial {
            return AnyShapeStyle(ImagePaint(image: Image(uiImage: UsageStripes.image(ink: UIColor(ink), opacity: opacity, scale: displayScale)), scale: 1 / displayScale))
        }
        return AnyShapeStyle(ink.opacity(opacity))
    }
}

/// Today's bar: 135° stripes, ink at the bar's opacity over ink at 30% of it, 3pt each.
private enum UsageStripes {
    @MainActor private static var cache: [String: UIImage] = [:]

    @MainActor static func image(ink: UIColor, opacity: Double, scale: CGFloat) -> UIImage {
        let key = "\(ink.description)|\(opacity)|\(scale)"
        if let held = cache[key] { return held }
        let side: CGFloat = 6 * 2.squareRoot()
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            let cg = context.cgContext
            ink.withAlphaComponent(opacity * 0.55).setFill()
            cg.fill(CGRect(x: 0, y: 0, width: side, height: side))
            ink.withAlphaComponent(opacity).setStroke()
            cg.setLineWidth(3)
            for offset in [-side, 0, side] {
                cg.move(to: CGPoint(x: offset, y: 0))
                cg.addLine(to: CGPoint(x: offset + side, y: side))
            }
            cg.strokePath()
        }
        cache[key] = image
        return image
    }
}

// MARK: Token types

private enum UsageKind: CaseIterable {
    case inputNew, cacheWrite, cacheRead, output

    var color: Color {
        switch self {
        case .inputNew: Color(hex: 0x27CCF3)
        case .cacheWrite: .raftLavender
        case .cacheRead: Color(hex: 0xC0B9B1)
        case .output: Color(hex: 0xFF99C3)
        }
    }

    var name: String {
        switch self {
        case .inputNew: UsageStrings.newInput
        case .cacheWrite: UsageStrings.cacheWrite
        case .cacheRead: UsageStrings.cacheRead
        case .output: UsageStrings.output
        }
    }

    func value(_ counts: AgentUsageCounts) -> Int64? {
        switch self {
        case .inputNew: counts.inputNew
        case .cacheWrite: counts.cacheWrite
        case .cacheRead: counts.cacheRead
        case .output: counts.output
        }
    }
}

private struct AgentUsageTypesCard: View {
    let counts: AgentUsageCounts
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let total = counts.total
        RaftGroupCard {
            segments(total: total)
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 4)
                .accessibilityHidden(true)
            ForEach(Array(UsageKind.allCases.enumerated()), id: \.offset) { index, kind in
                if index > 0 { RowDivider(inset: 14) }
                row(kind, total: total)
            }
            RowDivider(inset: 14)
            HStack {
                Text(verbatim: UsageStrings.totalTokens)
                    .raftFont(.grotesk(RaftFont.bold, 15, relativeTo: .subheadline))
                Spacer(minLength: 8)
                Text(verbatim: AgentUsageFormat.tokens(total))
                    .font(.custom(RaftFont.monoBold, size: 14, relativeTo: .subheadline))
                    .contentTransition(.numericText())
            }
            .foregroundStyle(Color.raftTextPrimary)
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .accessibilityElement(children: .combine)
        }
    }

    private func segments(total: Int64?) -> some View {
        GeometryReader { geometry in
            let parts = UsageKind.allCases.compactMap { kind -> (UsageKind, Int64)? in
                guard let value = kind.value(counts), value > 0 else { return nil }
                return (kind, value)
            }
            let gaps = CGFloat(max(0, parts.count - 1)) * 2
            let sum = max(1, parts.reduce(Int64(0)) { $0 + $1.1 })
            HStack(spacing: 2) {
                ForEach(parts, id: \.0) { part in
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(part.0.color)
                        .frame(width: max(2, (geometry.size.width - gaps) * CGFloat(part.1) / CGFloat(sum)))
                }
            }
        }
        .frame(height: 8)
    }

    @ViewBuilder private func row(_ kind: UsageKind, total: Int64?) -> some View {
        let value = kind.value(counts)
        let share: Double? = value.flatMap { value in total.flatMap { $0 > 0 ? Double(value) / Double($0) : nil } }
        let swatch = RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(kind.color)
            .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(Color.raftInk, lineWidth: RaftLine.ink))
            .frame(width: 12, height: 12)
            .accessibilityHidden(true)
        let name = VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: kind.name)
                .raftFont(.grotesk(RaftFont.medium, 15, relativeTo: .subheadline))
                .foregroundStyle(Color.raftTextPrimary)
            if kind == .output, let reasoning = counts.reasoning, reasoning > 0 {
                Text(verbatim: UsageStrings.includesReasoning(AgentUsageFormat.tokens(reasoning)))
                    .raftFont(.caption)
                    .foregroundStyle(Color.raftTextTertiary)
            }
        }
        let numbers = HStack(spacing: 8) {
            Text(verbatim: AgentUsageFormat.tokens(value))
                .font(.custom(RaftFont.monoBold, size: 14, relativeTo: .subheadline))
                .foregroundStyle(Color.raftTextPrimary)
                .contentTransition(.numericText())
            Text(verbatim: AgentUsageFormat.percent(share))
                .font(.custom(RaftFont.mono, size: 12, relativeTo: .caption))
                .foregroundStyle(Color.raftTextTertiary)
                .frame(minWidth: 36, alignment: .trailing)
        }
        Group {
            if typeSize.isAccessibilitySize {
                HStack(alignment: .top, spacing: 10) {
                    swatch.padding(.top, 4)
                    VStack(alignment: .leading, spacing: 4) { name; numbers }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 10)
            } else {
                HStack(spacing: 10) {
                    swatch
                    name
                    Spacer(minLength: 8)
                    numbers
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 48)
        .accessibilityElement(children: .combine)
    }
}

// MARK: Context

private struct AgentUsageContextCard: View {
    let figures: AgentUsageFigures
    let report: AgentUsageReport

    var body: some View {
        RaftGroupCard {
            row(UsageStrings.cacheHitRate) {
                value(AgentUsageFormat.percent(figures.counts.cacheHitRate))
                unit(UsageStrings.ofInput)
            }
            RowDivider(inset: 14)
            row(UsageStrings.perTurn) {
                value(AgentUsageFormat.tokens(figures.counts.perTurn))
                unit("· " + UsageStrings.turns(figures.counts.turns))
            }
            if figures.selected == nil, let used = report.contextUsed, let window = report.contextWindow, window > 0 {
                RowDivider(inset: 14)
                let fraction = min(1, max(0, Double(used) / Double(window)))
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        label(UsageStrings.contextWindow)
                        Spacer(minLength: 8)
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.raftFill)
                            Capsule()
                                .fill(fraction >= 0.85 ? Color.raftWarning : Color.raftTextPrimary.opacity(0.55))
                                .frame(width: 88 * fraction)
                        }
                        .frame(width: 88, height: 6)
                        .accessibilityHidden(true)
                        value(AgentUsageFormat.percent(fraction))
                    }
                    Text(verbatim: UsageStrings.contextUsed(AgentNumbers.compact(used), AgentNumbers.compact(window)))
                        .raftFont(.caption)
                        .foregroundStyle(Color.raftTextTertiary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(minHeight: 56)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 6) {
            label(title)
            Spacer(minLength: 8)
            content()
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 48)
        .accessibilityElement(children: .combine)
    }

    private func label(_ text: String) -> some View {
        Text(verbatim: text)
            .raftFont(.grotesk(RaftFont.medium, 15, relativeTo: .subheadline))
            .foregroundStyle(Color.raftTextPrimary)
    }

    private func value(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.custom(RaftFont.monoBold, size: 14, relativeTo: .subheadline))
            .foregroundStyle(Color.raftTextPrimary)
            .contentTransition(.numericText())
    }

    private func unit(_ text: String) -> some View {
        Text(verbatim: text)
            .raftFont(.caption)
            .foregroundStyle(Color.raftTextTertiary)
            .lineLimit(1)
    }
}

// MARK: Models

private struct AgentUsageModelsCard: View {
    let models: [AgentUsageModelShare]

    var body: some View {
        RaftGroupCard {
            ForEach(Array(models.enumerated()), id: \.element.id) { index, model in
                if index > 0 { RowDivider(inset: 14) }
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: model.model.map { $0.isEmpty ? "—" : $0 } ?? UsageStrings.other)
                            .font(.custom(RaftFont.monoBold, size: 13, relativeTo: .footnote))
                            .foregroundStyle(Color.raftTextPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if let runtime = model.runtime, !runtime.isEmpty {
                            Text(verbatim: AgentProfile.runtimeDisplayName(runtime))
                                .raftFont(.caption)
                                .foregroundStyle(Color.raftTextTertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    Text(verbatim: AgentUsageFormat.tokens(model.tokens))
                        .font(.custom(RaftFont.monoBold, size: 14, relativeTo: .subheadline))
                        .foregroundStyle(Color.raftTextPrimary)
                        .contentTransition(.numericText())
                    Text(verbatim: AgentUsageFormat.percent(model.share))
                        .font(.custom(RaftFont.mono, size: 12, relativeTo: .caption))
                        .foregroundStyle(Color.raftTextTertiary)
                        .frame(minWidth: 36, alignment: .trailing)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 56)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

// MARK: Skeleton (§19.3.6, 82c)

private struct AgentUsageSkeleton: View {
    private static let heights: [CGFloat] = [0.55, 0.8, 0.4, 0.95, 0.3, 0.65, 0.5]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                SkeletonBlock(width: 140, height: 12)
                SkeletonBlock(width: 120, height: 40)
                SkeletonBlock(width: 200, height: 12)
            }
            .padding(.horizontal, 30)
            .padding(.top, 18)
            .padding(.bottom, 14)
            RaftGroupCard {
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(Array(Self.heights.enumerated()), id: \.offset) { _, height in
                        UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4, style: .continuous)
                            .fill(Color.raftSkeleton)
                            .frame(width: 26, height: 150 * height)
                            .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 150, alignment: .bottom)
                .padding(14)
            }
            RaftGroupCard {
                ForEach(0..<3, id: \.self) { index in
                    if index > 0 { RowDivider(inset: 14) }
                    HStack {
                        SkeletonBlock(width: 120, height: 12)
                        Spacer()
                        SkeletonBlock(width: 48, height: 12)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 48)
                }
            }
            .padding(.top, 24)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: L10n.t("ios_loading", "Loading")))
        .accessibilityIdentifier("agent-usage-loading")
    }
}

// MARK: Dates (UTC days)

enum UsageDates {
    private static func formatter(_ template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.locale = .current
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }

    private static let weekdayFormatter = formatter("EEE")
    private static let monthDayFormatter = formatter("MMMd")
    private static let weekdayMonthDayFormatter = formatter("EEEMMMd")
    private static let spokenFormatter = formatter("EEEEMMMMd")

    /// "Wed".
    static func weekday(_ date: Date) -> String { weekdayFormatter.string(from: date) }
    /// "Nov 21".
    static func monthDay(_ date: Date) -> String { monthDayFormatter.string(from: date) }
    /// "Wed, Nov 25".
    static func weekdayMonthDay(_ date: Date) -> String { weekdayMonthDayFormatter.string(from: date) }
    /// "Wednesday, November 25".
    static func spokenDay(_ date: Date) -> String { spokenFormatter.string(from: date) }
}

// MARK: Strings (§19.7, final copy b12-copy.md)

enum UsageStrings {
    static var title: String { L10n.t("ios_usage_title", "Usage") }
    static func rangeLabel(_ range: AgentUsageRange) -> String {
        range == .week ? L10n.t("ios_usage_range_7", "7 days") : L10n.t("ios_usage_range_30", "30 days")
    }
    static func periodTitle(_ range: AgentUsageRange) -> String {
        L10n.f("ios_usage_period_title", "Last %1$d days · Tokens", range.days)
    }
    static func dayTitle(_ day: String) -> String { L10n.f("ios_usage_day_title", "%1$@ · Tokens", day) }
    static func changeVersusPeriod(_ percent: String, _ range: AgentUsageRange) -> String {
        L10n.f("ios_usage_change_period", "%1$@ vs previous %2$d days", percent, range.days)
    }
    static func changeVersusDay(_ percent: String, _ day: String) -> String {
        L10n.f("ios_usage_change_day", "%1$@ vs %2$@", percent, day)
    }
    static func asOf(_ time: String) -> String { L10n.f("ios_usage_as_of", "As of %1$@", time) }
    static func turns(_ count: Int) -> String { L10n.f("ios_usage_turns", "%1$d turns", count) }
    static var excludesCacheReads: String { L10n.t("ios_usage_excludes_cache_reads", "Excludes cache reads") }
    static var daysInUTC: String { L10n.t("ios_usage_days_utc", "Days in UTC") }
    static var todaySoFar: String { L10n.t("ios_usage_today_so_far", "*Today so far") }
    static var includeCacheReads: String { L10n.t("ios_usage_include_cache_reads", "Include cache reads") }
    static var tokenTypes: String { L10n.t("ios_usage_token_types", "Token types") }
    static var newInput: String { L10n.t("ios_usage_new_input", "New input") }
    static var cacheWrite: String { L10n.t("ios_usage_cache_write", "Cache write") }
    static var cacheRead: String { L10n.t("ios_usage_cache_read", "Cache read") }
    static var output: String { L10n.t("ios_usage_output", "Output") }
    static var totalTokens: String { L10n.t("ios_usage_total_tokens", "Total tokens") }
    static func includesReasoning(_ amount: String) -> String { L10n.f("ios_usage_includes_reasoning", "Includes %1$@ reasoning", amount) }
    static var context: String { L10n.t("ios_usage_context", "Context") }
    static var cacheHitRate: String { L10n.t("ios_usage_cache_hit_rate", "Cache hit rate") }
    static var ofInput: String { L10n.t("ios_usage_of_input", "of input") }
    static var perTurn: String { L10n.t("ios_usage_per_turn", "Per turn") }
    static var contextWindow: String { L10n.t("ios_usage_context_window", "Context window") }
    static func contextUsed(_ used: String, _ max: String) -> String {
        L10n.f("ios_usage_context_used", "%1$@ of %2$@ used · latest turn", used, max)
    }
    static var models: String { L10n.t("ios_usage_models", "Models") }
    static var other: String { L10n.t("ios_usage_other", "Other") }
    static func emptyTitle(_ range: AgentUsageRange) -> String {
        L10n.f("ios_usage_empty_title", "No usage in the last %1$d days", range.days)
    }
    static func idleSince(_ agent: String, _ day: String) -> String {
        L10n.f("ios_usage_empty_since", "%1$@ hasn’t taken a turn since %2$@. Usage shows up here after its next turn.", agent, day)
    }
    static func neverRan(_ agent: String) -> String {
        L10n.f("ios_usage_empty_never", "%1$@ hasn’t run yet. Usage shows up here after its first turn.", agent)
    }
    static var computerTooOldTitle: String { L10n.t("ios_usage_computer_old_title", "Update Raft Computer to see usage") }
    static func computerTooOld(_ computer: String) -> String {
        L10n.f("ios_usage_computer_old", "%1$@ runs a version of Raft Computer that doesn’t report token usage. Usage shows up after it’s updated.", computer)
    }
    static var itsComputer: String { L10n.t("ios_usage_its_computer", "Its computer") }
    static func runtimeNoUsageTitle(_ runtime: String) -> String {
        L10n.f("ios_usage_runtime_title", "%1$@ doesn’t report usage", runtime)
    }
    static func runtimeNoUsage(_ agent: String, _ runtime: String) -> String {
        L10n.f("ios_usage_runtime", "%1$@ runs on %2$@, which doesn’t report token usage to Raft, so there’s none to show.", agent, runtime)
    }
    static var noComputerTitle: String { L10n.t("ios_usage_no_computer_title", "No computer connected") }
    static func noComputer(_ agent: String) -> String {
        L10n.f("ios_usage_no_computer", "Usage is reported by the computer %1$@ runs on. Connect one to start tracking.", agent)
    }
    static var loadFailed: String { L10n.t("ios_usage_load_failed", "Couldn’t load usage. Try again.") }
    static var retry: String { L10n.t("ios_usage_retry", "Try again") }
    static func tokensSpoken(_ value: Int64?) -> String {
        guard let value else { return "—" }
        return L10n.f("ios_usage_tokens_a11y", "%1$@ tokens", value.formatted(.number.notation(.compactName)))
    }
    static func tokensSoFarSpoken(_ value: Int64) -> String {
        L10n.f("ios_usage_tokens_so_far_a11y", "%1$@ tokens so far", value.formatted(.number.notation(.compactName)))
    }
    static var upSpoken: String { L10n.t("ios_usage_up_a11y", "up") }
    static var downSpoken: String { L10n.t("ios_usage_down_a11y", "down") }
}
