import SwiftUI
import UIKit

// MARK: Group & Status presentation (§22.2, §22.3)

extension ComputerGroupKind {
    var title: String {
        switch self {
        case .attention: L10n.t("ios_computer_group_attention", "Needs attention")
        case .online: L10n.t("member_label_connected", "Online")
        case .offline: L10n.t("member_label_offline", "Offline")
        }
    }
}

enum ComputerVisualState: Equatable {
    case updating
    case restarting
    case attention
    case online
    case offline

    var lightColor: Color {
        switch self {
        case .updating, .restarting: .raftYellow
        case .attention: .raftWarning
        case .online: .raftLime
        case .offline: .raftStone
        }
    }

    var chipFill: Color {
        switch self {
        case .updating, .restarting: .raftHighlight
        case .attention: .taskTodoSoft
        case .online: Color(light: Color(hex: 0xDCFAC1), dark: Color(hex: 0x167641, alpha: 0.28))
        case .offline: .taskClosedSoft
        }
    }

    var label: String {
        switch self {
        case .updating: L10n.t("ios_computer_status_updating", "Updating…")
        case .restarting: L10n.t("ios_computer_status_restarting", "Restarting…")
        case .attention: L10n.t("ios_computer_group_attention", "Needs attention")
        case .online: L10n.t("member_label_connected", "Online")
        case .offline: L10n.t("member_label_offline", "Offline")
        }
    }

    @MainActor
    static func resolve(machine: ComputerMachine, store: ComputersStore) -> ComputerVisualState {
        if store.isUpdating(machine) { return .updating }
        if store.isRestarting(machine) { return .restarting }
        if !machine.isOnline { return .offline }
        if store.needsAttention(machine) { return .attention }
        return .online
    }
}

// MARK: Device tile

/// A computer's device tile (`raftCyanSoft` + ink glyph) with status light cut out of `ring`
/// (§22.2.3: 40×40 r5, light 12; §22.3.2: 72×72 r8, light 15, hard shadow).
struct ComputerTile: View {
    let symbol: String
    let state: ComputerVisualState
    var side: CGFloat = 40
    var radius: CGFloat = 5
    var light: CGFloat = 12
    var lightOffset: CGFloat = 4
    var ringWidth: CGFloat = 1.5
    var ring: Color = .raftCard
    var hero = false

    var body: some View {
        let symbolSize: CGFloat = hero ? 34 : 18
        ZStack {
            Color.raftCyanSoft
            Image(systemName: symbol)
                .font(.system(size: symbolSize, weight: .semibold))
                .foregroundStyle(Color.raftInk)
        }
        .inkFramed(side: side, radius: radius)
        .dieCut(radius: radius)
        .modifier(HeroShadow(on: hero))
        .overlay(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(state.lightColor)
                .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous).strokeBorder(Color.raftInk, lineWidth: RaftLine.ink))
                .frame(width: light, height: light)
                .padding(ringWidth)
                .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(ring))
                .offset(x: lightOffset, y: lightOffset)
        }
        .accessibilityHidden(true)
    }

    private struct HeroShadow: ViewModifier {
        let on: Bool
        func body(content: Content) -> some View {
            if on { content.hardShadow(3) } else { content }
        }
    }
}

/// The detail hero status chip (light + state label on soft fill).
struct ComputerStatusChip: View {
    let state: ComputerVisualState
    var text: String? = nil

    var body: some View {
        let display = text ?? state.label
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(state.lightColor)
                .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous).strokeBorder(Color.raftInk, lineWidth: 1))
                .frame(width: 8, height: 8)
            Text(verbatim: display)
                .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                .foregroundStyle(Color.raftTextPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 26)
        .background(state.chipFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .frame(maxWidth: 290)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: L10n.f("ios_agent_status_a11y", "Status: %1$@", display)))
        .accessibilityIdentifier("computer-status-chip")
    }
}

// MARK: Formatting helpers

enum ComputerFormat {
    /// "No Agents" / "1 Agent" / "{n} Agents" (Camo final copy).
    static func agentCount(_ count: Int) -> String {
        if count <= 0 {
            return L10n.t("ios_computer_agents_none", "No Agents")
        }
        if count == 1 {
            return L10n.t("ios_computer_agents_one", "1 Agent")
        }
        return L10n.f("ios_computer_agents_count", "%1$d Agents", count)
    }

    /// Relative last-seen string ("Last seen 5 min ago").
    static func lastSeen(_ date: Date, now: Date = .now) -> String {
        let rel = AgentFormat.relative(date, now: now)
        return L10n.f("ios_computer_last_seen_rel", "Last seen %1$@", rel)
    }

    /// Formats bytes using file style (e.g. "48.2 GB").
    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, value), countStyle: .file)
    }

    /// Ensures version string has a leading `v` when non-empty.
    static func prefixedVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return trimmed.hasPrefix("v") || trimmed.hasPrefix("V") ? trimmed : "v\(trimmed)"
    }

    /// Strips a leading `v` for interpolation into `v%1$@` copy.
    static func bareVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    /// Formats a usage window reset timestamp relative to `now`.
    static func resetRemaining(until date: Date, now: Date = .now) -> String {
        ComputerAttentionResolver.formatDuration(date.timeIntervalSince(now))
    }

    /// Formats window label (`"5-hour"`, `"Weekly"`, etc.).
    static func windowLabel(_ window: ComputerRuntimeUsageWindow) -> String {
        let raw = (window.label.isEmpty ? window.id : window.label).lowercased()
        if raw.contains("5") || raw.contains("session") || raw.contains("short") {
            return L10n.t("ios_computer_usage_5h", "5-hour")
        }
        if raw.contains("7") || raw.contains("week") {
            return L10n.t("ios_computer_usage_weekly", "Weekly")
        }
        return window.label.isEmpty ? window.id : window.label
    }
}

// MARK: Web URLs (§22.12)

extension AppModel {
    /// Web Computers page (`{webOrigin}/s/{slug}/computers`) or single computer (`.../computer/{id}`).
    func computerWebURL(_ machineId: String?) -> URL {
        guard let slug = servers.selectedServer?.slug, !slug.isEmpty else { return webURL("") }
        if let machineId, !machineId.isEmpty {
            return webURL("s/\(slug)/computer/\(machineId)")
        }
        return webURL("s/\(slug)/computers")
    }
}

// MARK: Control confirmation & runner (§22.5)

struct ComputerControlRequest: Identifiable, Equatable {
    enum Action: Equatable {
        case restart
        case update(targetVersion: String)
    }

    let action: Action
    let machineId: String
    let name: String
    let agentCount: Int
    let ownerName: String?

    var id: String {
        switch action {
        case .restart: "restart|\(machineId)"
        case .update(let v): "update|\(machineId)|\(v)"
        }
    }
}

@MainActor
enum ComputerActionRunner {
    static func run(_ request: ComputerControlRequest, store: ComputersStore, model: AppModel) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        Task {
            do {
                switch request.action {
                case .restart:
                    try await store.restart(machineId: request.machineId)
                case .update(let targetVersion):
                    try await store.upgrade(machineId: request.machineId, targetVersion: targetVersion)
                }
            } catch {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                let actionKey: String
                switch request.action {
                case .restart: actionKey = "restart"
                case .update: actionKey = "update"
                }
                let message = ComputersStore.actionErrorToast(
                    error: error,
                    action: actionKey,
                    machineName: request.name,
                    ownerName: request.ownerName
                )
                model.showToast(.failure(message))
            }
        }
    }

    static func handleFeedback(_ event: ComputerFeedbackEvent, model: AppModel) {
        switch event.kind {
        case .restarted(let name):
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            let msg = L10n.f("ios_computer_toast_restarted", "%1$@ restarted", name)
            model.showToast(.success(msg))
            UIAccessibility.post(notification: .announcement, argument: msg)
        case .updated(let version):
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            let msg = L10n.f("ios_computer_toast_updated", "Updated to v%1$@", ComputerFormat.bareVersion(version))
            model.showToast(.success(msg))
            UIAccessibility.post(notification: .announcement, argument: msg)
        case .error(let message):
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            model.showToast(.failure(message))
        }
    }
}

extension View {
    func computerControlConfirmations(_ request: Binding<ComputerControlRequest?>) -> some View {
        modifier(ComputerControlConfirmations(request: request))
    }
}

private struct ComputerControlConfirmations: ViewModifier {
    @Binding var request: ComputerControlRequest?
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                titleText,
                isPresented: Binding(
                    get: { request != nil },
                    set: { if !$0 { request = nil } }
                ),
                titleVisibility: .visible,
                presenting: request
            ) { item in
                switch item.action {
                case .restart:
                    Button(L10n.t("ios_computer_action_restart", "Restart"), role: .destructive) {
                        request = nil
                        ComputerActionRunner.run(item, store: workspace.computers, model: model)
                    }
                case .update:
                    Button(L10n.t("ios_computer_action_update", "Update")) {
                        request = nil
                        ComputerActionRunner.run(item, store: workspace.computers, model: model)
                    }
                }
                Button(L10n.t("common_cancel", "Cancel"), role: .cancel) {
                    request = nil
                }
            } message: { item in
                Text(verbatim: messageText(for: item))
            }
    }

    private var titleText: String {
        guard let item = request else { return "" }
        switch item.action {
        case .restart:
            return L10n.f("ios_computer_confirm_restart_title", "Restart %1$@?", item.name)
        case .update(let version):
            return L10n.f("ios_computer_confirm_update_title", "Update %1$@ to v%2$@?", item.name, ComputerFormat.bareVersion(version))
        }
    }

    private func messageText(for item: ComputerControlRequest) -> String {
        switch item.action {
        case .restart:
            if item.agentCount <= 0 {
                return L10n.t("ios_computer_confirm_restart_body_zero", "It disconnects briefly while restarting, usually within a minute.")
            }
            return L10n.f("ios_computer_confirm_restart_body", "Its %1$d Agents disconnect until it’s back online, usually within a minute. A reply in progress stops.", item.agentCount)
        case .update(let version):
            let bare = ComputerFormat.bareVersion(version)
            if item.agentCount <= 0 {
                return L10n.f("ios_computer_confirm_update_body_zero", "It restarts into v%1$@ and reconnects when it’s done.", bare)
            }
            return L10n.f("ios_computer_confirm_update_body", "It waits for its Agents to finish their work, then restarts into v%1$@. Its %2$d Agents disconnect until it reconnects.", bare, item.agentCount)
        }
    }
}

// MARK: Inline backtick-code text

/// Renders text with paired `` `...` `` spans styled as inline code chips (`ChipAttribute.code`),
/// without running full Markdown parsing so underscores/asterisks in names stay untouched.
struct InlineCodeText: View {
    let text: String
    @Environment(\.colorScheme) private var scheme

    private static let thinSpace = "\u{2009}"
    private static let wordJoiner = "\u{2060}"
    private static let nonBreakingSpace = "\u{00A0}"

    /// Prevents short inline commands (such as `raft-computer status`) from splitting across lines
    /// at hyphens or spaces while preserving the exact monospace ASCII hyphen glyph.
    static func nonBreakingCodeSpan(_ code: String) -> String {
        guard code.count <= 32 else { return code }
        return code
            .replacingOccurrences(of: " ", with: nonBreakingSpace)
            .replacingOccurrences(of: "-", with: "\(wordJoiner)-\(wordJoiner)")
    }

    static func segments(_ text: String) -> [(text: String, isCode: Bool)] {
        var result: [(text: String, isCode: Bool)] = []
        var plainStart = text.startIndex
        var cursor = text.startIndex

        func appendPlain(_ slice: Substring) {
            guard !slice.isEmpty else { return }
            if let last = result.last, !last.isCode {
                result[result.count - 1].text += slice
            } else {
                result.append((String(slice), false))
            }
        }

        while cursor < text.endIndex {
            guard let open = text[cursor...].firstIndex(of: "`") else {
                appendPlain(text[plainStart...])
                return result
            }
            let afterOpen = text.index(after: open)
            guard afterOpen < text.endIndex,
                  let close = text[afterOpen...].firstIndex(of: "`") else {
                appendPlain(text[plainStart...])
                return result
            }
            if close == afterOpen {
                cursor = text.index(after: close)
                continue
            }
            appendPlain(text[plainStart..<open])
            result.append((String(text[afterOpen..<close]), true))
            cursor = text.index(after: close)
            plainStart = cursor
        }
        appendPlain(text[plainStart...])
        return result
    }

    var body: some View {
        composedText
            .raftFont(.footnote)
            .foregroundStyle(Color.raftTextSecondary)
            .textRenderer(ChipTextRenderer(dark: scheme == .dark))
    }

    private var composedText: Text {
        let parts = Self.segments(text)
        var chipId = 0
        var output = Text(verbatim: "")
        for part in parts {
            if part.isCode {
                let inner = Self.nonBreakingCodeSpan(part.text)
                let piece = Self.thinSpace + Self.wordJoiner + inner + Self.wordJoiner + Self.thinSpace
                output = output + Text(verbatim: piece)
                    .font(.custom(RaftFont.mono, size: 12, relativeTo: .footnote))
                    .foregroundStyle(Color.raftTextPrimary)
                    .customAttribute(ChipAttribute(kind: .code, id: chipId))
                chipId += 1
            } else {
                output = output + Text(verbatim: part.text)
            }
        }
        return output
    }
}

// MARK: Shared refresh-error banner (112c)

struct ComputerRefreshErrorBanner: View {
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.raftWarning)
            Text(verbatim: L10n.t("ios_computers_refresh_failed", "Couldn’t refresh computers"))
                .raftFont(.grotesk(RaftFont.semibold, 14, relativeTo: .subheadline))
                .foregroundStyle(Color.raftTextPrimary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button(action: retry) {
                Text(verbatim: L10n.t("common_retry", "Retry"))
                    .underline(true, color: .raftTextPrimary)
                    .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                    .foregroundStyle(Color.raftTextPrimary)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("computers-refresh-retry")
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 38)
        .raftGlass(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 16)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("computers-refresh-error-banner")
    }
}
