import SwiftUI
import UIKit

// MARK: Computer Picker Sheet (§23.6.1)

/// Nested `.sheet` for choosing a Computer (Online / Cloud / Offline).
struct CreateAgentComputerPickerSheet: View {
    let store: CreateAgentStore
    let currentUserId: String
    let onPick: (CreateAgentTarget) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 20) {
                    if !store.onlineMachines.isEmpty {
                        machineSection(
                            title: L10n.t("member_label_connected", "Online"),
                            count: store.onlineMachines.count,
                            machines: store.onlineMachines,
                            interactive: true
                        )
                    }
                    if store.cloudAvailable {
                        cloudSection
                    }
                    if !store.offlineMachines.isEmpty {
                        machineSection(
                            title: L10n.t("member_label_offline", "Offline"),
                            count: store.offlineMachines.count,
                            machines: store.offlineMachines,
                            interactive: false
                        )
                    }
                    Color.clear.frame(height: 16)
                }
                .padding(.top, 12)
            }
            .background(Color.raftCanvasWarm.ignoresSafeArea())
            .navigationTitle(Text(verbatim: L10n.t("ios_agent_info_computer", "Computer")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { dismiss() } label: {
                        Text(L10n.t("common_cancel", "Cancel"))
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.raftCanvasWarm)
    }

    private func sectionHeader(title: String, count: Int?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: title)
                .raftFont(.footnoteStrong)
                .foregroundStyle(Color.raftTextSecondary)
            if let count {
                Text(verbatim: String(count))
                    .raftFont(.monoCaption)
                    .foregroundStyle(Color.raftTextTertiary)
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 30)
        .padding(.bottom, 8)
        .accessibilityAddTraits(.isHeader)
    }

    private func machineSection(title: String, count: Int, machines: [AgentMachine], interactive: Bool) -> some View {
        VStack(spacing: 0) {
            sectionHeader(title: title, count: count)
            RaftGroupCard {
                ForEach(Array(machines.enumerated()), id: \.element.id) { index, machine in
                    if index > 0 { RowDivider(inset: 66) }
                    if interactive {
                        Button {
                            UISelectionFeedbackGenerator().selectionChanged()
                            onPick(.computer(machineId: machine.id))
                            dismiss()
                        } label: {
                            computerRow(machine, selected: store.target == .computer(machineId: machine.id), online: true)
                        }
                        .buttonStyle(RowButtonStyle())
                        .accessibilityIdentifier("create-agent-computer-\(machine.id)")
                    } else {
                        computerRow(machine, selected: false, online: false)
                            .opacity(0.48)
                            .accessibilityIdentifier("create-agent-computer-offline-\(machine.id)")
                    }
                }
            }
        }
    }

    private var cloudSection: some View {
        let selected = store.target.isCloud
        return VStack(spacing: 0) {
            sectionHeader(title: L10n.t("ios_agent_create_group_cloud", "Cloud"), count: nil)
            RaftGroupCard {
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    onPick(.cloud)
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.raftCyanSoft)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(Color.raftInk.opacity(0.18), lineWidth: 1)
                                )
                            Image(systemName: "cloud.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(Color.raftInk)
                        }
                        .frame(width: 40, height: 40)
                        .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: L10n.t("ios_agent_create_hosted_by_raft", "Hosted by Raft"))
                                .raftFont(.rowTitleMedium)
                                .foregroundStyle(Color.raftTextPrimary)
                                .lineLimit(1)
                            Text(verbatim: L10n.t("ios_agent_create_hosted_by_raft_sub", "Runs in Raft Cloud · No computer needed"))
                                .raftFont(.footnote)
                                .foregroundStyle(Color.raftTextTertiary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 8)
                        if selected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color.raftTextPrimary)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(minHeight: 60)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RowButtonStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("create-agent-computer-cloud")
            }
        }
    }

    private func computerRow(_ machine: AgentMachine, selected: Bool, online: Bool) -> some View {
        let name = machine.visibleName ?? machine.id
        let isMine = machine.ownerUserId == currentUserId
        let count = store.agentCount(for: machine.id)
        return HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.raftFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.raftHairline, lineWidth: 1)
                    )
                    .overlay {
                        Image(systemName: "desktopcomputer")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(Color.raftTextPrimary)
                    }
                    .frame(width: 40, height: 40)
                ComputerDot(online: online)
                    .padding(2)
                    .background(Color.raftCard, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                    .offset(x: 3, y: 3)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: name)
                        .font(.custom(RaftFont.monoBold, size: 14, relativeTo: .subheadline))
                        .foregroundStyle(Color.raftTextPrimary)
                        .lineLimit(1)
                    if isMine {
                        Text(verbatim: L10n.t("channel_members_you", "You"))
                            .raftFont(.grotesk(RaftFont.semibold, 11, relativeTo: .caption2))
                            .foregroundStyle(Color.raftTextSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.raftFill, in: Capsule())
                    }
                }
                Text(verbatim: subtitle(for: machine, online: online, agentCount: count))
                    .raftFont(.footnote)
                    .foregroundStyle(Color.raftTextTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if selected {
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.raftTextPrimary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 60)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func subtitle(for machine: AgentMachine, online: Bool, agentCount: Int) -> String {
        if !online {
            if let stamp = machine.lastHeartbeat, let date = RaftDate.parse(stamp) {
                return L10n.f("ios_agent_create_offline_last_seen", "Offline · Last seen %1$@", AgentFormat.stepTime(date))
            }
            return L10n.t("member_label_offline", "Offline")
        }
        var parts: [String] = []
        if let owner = machine.ownerName, !owner.isEmpty {
            parts.append(owner)
        }
        parts.append("\(agentCount) \(L10n.t("ios_tab_agents", "Agents"))")
        return parts.joined(separator: " · ")
    }
}

// MARK: Runtime Picker Sheet (§23.6.2)

/// Nested `.sheet` for picking a runtime on the selected computer, with Rescan.
struct CreateAgentRuntimePickerSheet: View {
    let store: CreateAgentStore
    let computerName: String
    let onPick: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 20) {
                    if !store.installedRuntimes.isEmpty {
                        VStack(spacing: 0) {
                            sectionHeader(L10n.f("ios_agent_create_installed_on", "Installed on %1$@", computerName))
                            RaftGroupCard {
                                ForEach(Array(store.installedRuntimes.enumerated()), id: \.element.id) { index, option in
                                    if index > 0 { RowDivider(inset: 14) }
                                    installedRow(option)
                                }
                            }
                        }
                    }

                    if !store.notInstalledRuntimes.isEmpty {
                        VStack(spacing: 0) {
                            sectionHeader(L10n.t("ios_agent_create_not_installed", "Not installed"))
                            RaftGroupCard {
                                ForEach(Array(store.notInstalledRuntimes.enumerated()), id: \.element.id) { index, option in
                                    if index > 0 { RowDivider(inset: 14) }
                                    notInstalledRow(option)
                                }
                            }
                        }
                    }
                    Color.clear.frame(height: 16)
                }
                .padding(.top, 12)
            }
            .background(Color.raftCanvasWarm.ignoresSafeArea())
            .navigationTitle(Text(verbatim: L10n.t("ios_agent_info_runtime", "Runtime")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { dismiss() } label: {
                        Text(L10n.t("common_cancel", "Cancel"))
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if store.rescanning {
                        ProgressView()
                            .accessibilityLabel(Text(L10n.t("ios_loading", "Loading")))
                    } else {
                        Button {
                            Task { await store.rescanRuntimes() }
                        } label: {
                            Text(verbatim: L10n.t("ios_agent_create_rescan", "Rescan"))
                        }
                        .accessibilityIdentifier("create-agent-runtime-rescan")
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.raftCanvasWarm)
    }

    private func sectionHeader(_ text: String) -> some View {
        HStack {
            Text(verbatim: text)
                .raftFont(.footnoteStrong)
                .foregroundStyle(Color.raftTextSecondary)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 30)
        .padding(.bottom, 8)
        .accessibilityAddTraits(.isHeader)
    }

    private func installedRow(_ option: RuntimeSelectionOption) -> some View {
        let selected = store.selectedRuntimeId == option.runtimeId
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            onPick(option.runtimeId)
            dismiss()
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(verbatim: option.title)
                            .raftFont(.rowTitleMedium)
                            .foregroundStyle(Color.raftTextPrimary)
                            .lineLimit(1)
                        if option.recommended {
                            Text(verbatim: L10n.t("ios_agent_create_recommended", "Recommended"))
                                .raftFont(.grotesk(RaftFont.semibold, 11, relativeTo: .caption2))
                                .foregroundStyle(Color.raftInk)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.taskDoneSoft, in: Capsule())
                        }
                    }
                    if option.needsSignInAfterCreating {
                        Text(verbatim: L10n.f("ios_agent_create_signin_after", "Sign in on %1$@ after creating", computerName))
                            .raftFont(.footnote)
                            .foregroundStyle(Color.raftWarning)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.raftTextPrimary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("create-agent-runtime-\(option.runtimeId)")
    }

    private func notInstalledRow(_ option: RuntimeSelectionOption) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: option.title)
                .raftFont(.rowTitleMedium)
                .foregroundStyle(Color.raftTextPrimary)
                .lineLimit(1)
            if let reason = option.admissionReason, !reason.isEmpty {
                Text(verbatim: reason)
                    .raftFont(.footnote)
                    .foregroundStyle(Color.raftTextTertiary)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 50)
        .opacity(0.48)
    }
}

// MARK: Model / Option Source Picker Sheet (§23.6.3)

struct CreateAgentOptionPickerRequest: Identifiable, Hashable {
    enum Mode: Hashable {
        case runtimeField(fieldKey: String, sourceId: String, title: String, isModelField: Bool)
        case hostedModel
    }
    let mode: Mode
    var id: String {
        switch mode {
        case .runtimeField(let fieldKey, _, _, _): "field.\(fieldKey)"
        case .hostedModel: "hostedModel"
        }
    }
}

/// Generic searchable `.sheet` for Model or any long/custom-value `x-optionSource` field (§23.6.3).
struct CreateAgentOptionPickerSheet: View {
    let store: CreateAgentStore
    let request: CreateAgentOptionPickerRequest

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var detent: PresentationDetent = Self.halfSheet
    @FocusState private var searchFocused: Bool

    private static let halfSheet = PresentationDetent.height(452)

    private var title: String {
        switch request.mode {
        case .runtimeField(_, _, let title, _): title
        case .hostedModel: L10n.t("ios_agent_create_model", "Model")
        }
    }

    private var searchPrompt: String {
        switch request.mode {
        case .runtimeField(_, _, _, let isModel):
            isModel
                ? L10n.t("ios_agent_create_search_model", "Search or enter model ID")
                : L10n.t("ios_agent_create_search_value", "Search or enter a value")
        case .hostedModel:
            L10n.t("ios_agent_create_search_model", "Search or enter model ID")
        }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 12) {
                    switch request.mode {
                    case .runtimeField(let fieldKey, let sourceId, _, _):
                        runtimeFieldContent(fieldKey: fieldKey, sourceId: sourceId)
                    case .hostedModel:
                        hostedModelContent
                    }
                    Color.clear.frame(height: 16)
                }
                .padding(.top, 8)
            }
            .scrollDismissesKeyboard(.immediately)
            .background(Color.raftCanvasWarm.ignoresSafeArea())
            .safeAreaBar(edge: .top, spacing: 0) {
                SearchHeader(
                    text: $query,
                    prompt: searchPrompt,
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
            .navigationTitle(Text(verbatim: title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { dismiss() } label: {
                        Text(L10n.t("common_cancel", "Cancel"))
                    }
                }
            }
        }
        .presentationDetents([Self.halfSheet, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.raftCanvasWarm)
        .onChange(of: searchFocused) { _, focused in
            if focused { detent = .large }
        }
        #if DEBUG
        .onAppear { query = ActionCardPreviewGallery.modelQuery }
        #endif
    }

    @ViewBuilder
    private func runtimeFieldContent(fieldKey: String, sourceId: String) -> some View {
        let resolved = store.resolvedChoices(for: fieldKey)
        let selectedValue = store.formValues[fieldKey]?.stringValue ?? ""

        if resolved.isUnavailable {
            unavailableCard(sourceId: sourceId)
        } else {
            let filtered = filterChoices(resolved.choices)
            let exactMatch = resolved.choices.contains { $0.value.caseInsensitiveCompare(trimmedQuery) == .orderedSame }
            let showsCustomRow = resolved.customValueAllowed && !trimmedQuery.isEmpty && !exactMatch

            if showsCustomRow {
                RaftGroupCard {
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        store.setFieldValue(.string(trimmedQuery), for: fieldKey)
                        dismiss()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(Color.raftTextPrimary)
                            Text(verbatim: L10n.f("ios_agent_create_use_custom", "Use “%1$@”", trimmedQuery))
                                .raftFont(.rowTitleMedium)
                                .foregroundStyle(Color.raftTextPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 50)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RowButtonStyle())
                    .accessibilityIdentifier("create-agent-option-use-custom")
                }
            }

            if !filtered.isEmpty {
                RaftGroupCard {
                    ForEach(Array(filtered.enumerated()), id: \.element.id) { index, choice in
                        if index > 0 { RowDivider(inset: 14) }
                        choiceRow(
                            label: choice.displayLabel,
                            subtitle: subtitle(for: choice, isModel: fieldKey == RuntimeFormEngine.modelKey),
                            subtitleMono: fieldKey == RuntimeFormEngine.modelKey || choice.description == nil,
                            isDefault: choice.value == resolved.defaultValue,
                            selected: choice.value == selectedValue
                        ) {
                            UISelectionFeedbackGenerator().selectionChanged()
                            store.setFieldValue(.string(choice.value), for: fieldKey)
                            dismiss()
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var hostedModelContent: some View {
        let view = store.hostedModels ?? HostedRuntimeModelsView()
        let defaultName = L10n.f("ios_agent_create_default_named", "Default (%1$@)", view.resolvedDefaultLabel)
        let filteredModels = view.models.filter { item in
            guard !trimmedQuery.isEmpty else { return true }
            return item.label.localizedCaseInsensitiveContains(trimmedQuery)
                || item.id.localizedCaseInsensitiveContains(trimmedQuery)
        }

        RaftGroupCard {
            if trimmedQuery.isEmpty {
                choiceRow(
                    label: defaultName,
                    subtitle: nil,
                    subtitleMono: false,
                    isDefault: false,
                    selected: store.selectedHostedModel == nil
                ) {
                    UISelectionFeedbackGenerator().selectionChanged()
                    store.selectedHostedModel = nil
                    dismiss()
                }
            }
            ForEach(Array(filteredModels.enumerated()), id: \.element.id) { index, model in
                if index > 0 || trimmedQuery.isEmpty { RowDivider(inset: 14) }
                choiceRow(
                    label: model.label,
                    subtitle: model.label != model.id ? model.id : nil,
                    subtitleMono: true,
                    isDefault: model.id == view.defaultModel,
                    selected: store.selectedHostedModel == model.id
                ) {
                    UISelectionFeedbackGenerator().selectionChanged()
                    store.selectedHostedModel = model.id
                    dismiss()
                }
            }
        }
    }

    private func filterChoices(_ choices: [RuntimeFormOptionChoice]) -> [RuntimeFormOptionChoice] {
        guard !trimmedQuery.isEmpty else { return choices }
        return choices.filter { choice in
            choice.displayLabel.localizedCaseInsensitiveContains(trimmedQuery)
                || choice.value.localizedCaseInsensitiveContains(trimmedQuery)
                || (choice.description?.localizedCaseInsensitiveContains(trimmedQuery) ?? false)
        }
    }

    /// A model by its ID; other values by the server's words for them.
    private func subtitle(for choice: RuntimeFormOptionChoice, isModel: Bool) -> String? {
        let value = choice.displayLabel != choice.value ? choice.value : nil
        return isModel ? value : choice.description ?? value
    }

    private static let idFont = RaftFont(name: RaftFont.mono, size: 12, lineHeight: 16, relativeTo: .caption)

    private func choiceRow(
        label: String,
        subtitle: String?,
        subtitleMono: Bool,
        isDefault: Bool,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(verbatim: label)
                            .raftFont(.rowTitleMedium)
                            .foregroundStyle(Color.raftTextPrimary)
                            .lineLimit(1)
                        if isDefault {
                            Text(verbatim: L10n.t("ios_agent_create_default_badge", "Default"))
                                .raftFont(.grotesk(RaftFont.semibold, 11, relativeTo: .caption2))
                                .foregroundStyle(Color.raftInk)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.taskDoneSoft, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                    }
                    if let subtitle, !subtitle.isEmpty {
                        Text(verbatim: subtitle)
                            .raftFont(subtitleMono ? Self.idFont : .footnote)
                            .foregroundStyle(Color.raftTextTertiary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.raftTextPrimary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(minHeight: 58)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func unavailableCard(sourceId: String) -> some View {
        RaftGroupCard {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.raftWarning)
                    .accessibilityHidden(true)
                Text(verbatim: L10n.t("ios_agent_create_options_load_failed", "Couldn’t load options."))
                    .raftFont(.footnote)
                    .foregroundStyle(Color.raftTextSecondary)
                Spacer(minLength: 8)
                Button {
                    Task { await store.retryOptionSource(sourceId) }
                } label: {
                    Text(verbatim: L10n.t("common_retry", "Retry"))
                        .raftFont(.grotesk(RaftFont.semibold, 14, relativeTo: .subheadline))
                        .foregroundStyle(Color.raftTextPrimary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
    }
}
