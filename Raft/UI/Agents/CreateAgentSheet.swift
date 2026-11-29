import SwiftUI
import UIKit

// MARK: Create Agent Sheet (§23)

/// Two-tier Create Agent sheet (§23.2–§23.8):
/// 1. Identity card (random pixel avatar + name + optional description)
/// 2. Runs on card (always expanded: Computer, Runtime, dynamic Runtime Form v2/v3 basic fields or Cloud Model)
/// 3. Advanced collapsible card (optional `reasoningEffort`, `uiSchema.layout.advanced`, `envVars`)
struct CreateAgentSheet: View {
    let onCreated: (AgentProfile, [String]) -> Void

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var store: CreateAgentStore?
    @State private var showsComputerPicker = false
    @State private var showsRuntimePicker = false
    @State private var optionPickerRequest: CreateAgentOptionPickerRequest?
    @State private var webURL: URL?
    @State private var successTick = 0
    @State private var errorTick = 0
    @FocusState private var nameFocused: Bool

    var body: some View {
        NavigationStack {
            Group {
                if let store {
                    formBody(store)
                } else {
                    Color.raftCanvasWarm.ignoresSafeArea()
                }
            }
            .background(Color.raftCanvasWarm.ignoresSafeArea())
            .navigationTitle(Text(verbatim: L10n.t("ios_agent_create_new", "New Agent")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) {
                        dismiss()
                    } label: {
                        Text(L10n.t("common_cancel", "Cancel"))
                    }
                    .disabled(store?.isSubmitting == true)
                    .accessibilityIdentifier("create-agent-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    if store?.isSubmitting == true {
                        ProgressView()
                            .accessibilityLabel(Text(L10n.t("ios_loading", "Loading")))
                    } else {
                        let enabled = store?.canCreate == true
                        Button(action: submit) {
                            Text(verbatim: L10n.t("ios_task_create", "Create"))
                                .font(.custom(RaftFont.semibold, size: 17, relativeTo: .body))
                        }
                        .tint(.raftPink)
                        .foregroundStyle(enabled ? Color.raftInk : Color.raftTextDisabled)
                        .disabled(!enabled)
                        .accessibilityIdentifier("create-agent-submit")
                    }
                }
            }
            .modifier(RaftToastOverlay())
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.raftCanvasWarm)
        .interactiveDismissDisabled(store?.isSubmitting == true)
        .sensoryFeedback(.success, trigger: successTick)
        .sensoryFeedback(.error, trigger: errorTick)
        .sheet(isPresented: $showsComputerPicker) {
            if let store {
                CreateAgentComputerPickerSheet(store: store, currentUserId: workspace.currentUserId) { picked in
                    store.selectTarget(picked)
                }
            }
        }
        .sheet(isPresented: $showsRuntimePicker) {
            if let store {
                let compName = store.selectedMachine?.visibleName ?? L10n.t("ios_agent_info_computer", "Computer")
                CreateAgentRuntimePickerSheet(store: store, computerName: compName) { runtimeId in
                    store.selectRuntime(runtimeId)
                }
            }
        }
        .sheet(item: $optionPickerRequest) { req in
            if let store {
                CreateAgentOptionPickerSheet(store: store, request: req)
            }
        }
        .safariSheet($webURL)
        .task {
            let s = CreateAgentStore(workspace: workspace)
            store = s
            nameFocused = true
            await s.load()
        }
    }

    // MARK: Form Body

    private func formBody(_ store: CreateAgentStore) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let limit = store.capacityLimit {
                        warningBanner(
                            L10n.f(
                                "ios_agent_create_limit_reached",
                                "Agent limit reached (%1$d/%2$d). Add seats on the web to create more Agents.",
                                limit.usedCount,
                                limit.limit ?? 0
                            )
                        )
                        .accessibilityIdentifier("create-agent-limit-banner")
                    }

                    identitySection(store)
                    runsOnSection(store)

                    if store.showsAdvancedSection {
                        advancedSection(store)
                    }

                    Color.clear.frame(height: 24)
                }
                .padding(.top, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .disabled(store.isSubmitting)
            .onChange(of: store.scrollToFieldId) { _, fieldId in
                guard let fieldId else { return }
                withAnimation(.easeInOut(duration: 0.25)) {
                    proxy.scrollTo("field-\(fieldId)", anchor: .center)
                }
                store.scrollToFieldId = nil
            }
        }
    }

    // MARK: Warning Banner (§23.3.1, §23.4.1)

    private func warningBanner(_ text: String) -> some View {
        let fill = Color(light: Color(hex: 0xFFF3E6), dark: Color(hex: 0xF8A16F, alpha: 0.14))
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.raftWarning)
                .padding(.top, 1)
                .accessibilityHidden(true)
            Text(verbatim: text)
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 16)
    }

    // MARK: Identity Section (§23.3.2)

    private func identitySection(_ store: CreateAgentStore) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            RaftGroupCard {
                VStack(alignment: .leading, spacing: 0) {
                    // Avatar + Name row
                    HStack(spacing: 12) {
                        avatarButton(store)

                        TextField(
                            "",
                            text: Bindable(store).name,
                            prompt: Text(verbatim: L10n.t("ios_agent_create_name_placeholder", "Agent name"))
                                .foregroundStyle(Color.raftTextDisabled)
                        )
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.raftTextPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($nameFocused)
                        .accessibilityIdentifier("create-agent-name")

                        Button {
                            UISelectionFeedbackGenerator().selectionChanged()
                            store.generateRandomName()
                        } label: {
                            Image(systemName: "die.face.5")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(Color.raftTextSecondary)
                                .frame(width: 32, height: 32)
                                .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: L10n.t("ios_agent_create_random_name_a11y", "Generate random name")))
                        .accessibilityIdentifier("create-agent-random-name")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)

                    if let nameError = store.nameError {
                        inlineError(nameError)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 10)
                            .accessibilityIdentifier("create-agent-name-error")
                    }

                    RowDivider(inset: 14)

                    // Description input
                    VStack(alignment: .trailing, spacing: 4) {
                        TextField(
                            "",
                            text: Bindable(store).descriptionText,
                            prompt: Text(verbatim: L10n.t("ios_agent_create_desc_placeholder", "Description (optional)"))
                                .foregroundStyle(Color.raftTextDisabled),
                            axis: .vertical
                        )
                        .font(.system(size: 15))
                        .foregroundStyle(Color.raftTextPrimary)
                        .lineLimit(2...4)
                        .accessibilityIdentifier("create-agent-description")

                        if store.descriptionText.count >= 240 {
                            Text(verbatim: "\(store.descriptionText.count)/\(AgentNameValidator.descriptionMaxLength)")
                                .raftFont(.monoCaption)
                                .foregroundStyle(store.isDescriptionTooLong ? Color.raftDanger : Color.raftTextTertiary)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .padding(.bottom, 12)

                    if let descError = store.descriptionError {
                        inlineError(descError)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 10)
                    }
                }
            }

            Text(verbatim: L10n.t("ios_agent_create_identity_hint", "1–32 characters, starts with a letter. Tap avatar to shuffle."))
                .font(.system(size: 12.5))
                .foregroundStyle(Color.raftTextTertiary)
                .padding(.horizontal, 30)
                .padding(.top, 7)
        }
    }

    private func avatarButton(_ store: CreateAgentStore) -> some View {
        let key = AgentFace.key(store.avatarKey)
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            store.shuffleAvatar()
        } label: {
            ZStack(alignment: .bottomTrailing) {
                ZStack {
                    Color.raftCyanSoft
                    Image("Agents/\(key)")
                        .resizable()
                        .interpolation(.none)
                        .clipShape(.rect(cornerRadius: 2))
                        .padding(3)
                }
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.raftInk, lineWidth: 1.5)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(colorScheme == .dark ? Color(hex: 0xFAFAF7, alpha: 0.16) : .clear, lineWidth: 1)
                )

                ZStack {
                    Circle()
                        .fill(Color.raftCard)
                        .overlay(Circle().strokeBorder(Color.raftInk, lineWidth: 1.5))
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.raftTextPrimary)
                }
                .frame(width: 20, height: 20)
                .offset(x: 4, y: 4)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: L10n.t("ios_agent_create_avatar_a11y", "Agent avatar")))
        .accessibilityHint(Text(verbatim: L10n.t("ios_agent_create_avatar_hint_a11y", "Picks a random avatar")))
        .accessibilityIdentifier("create-agent-avatar")
    }

    // MARK: Runs On Section (§23.4)

    private func runsOnSection(_ store: CreateAgentStore) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: L10n.t("ios_agent_create_section_runs_on", "Runs on"))
                .raftFont(.footnoteStrong)
                .foregroundStyle(Color.raftTextSecondary)
                .padding(.horizontal, 30)
                .padding(.bottom, 7)
                .accessibilityAddTraits(.isHeader)

            if store.hasNoOnlineComputersBanner {
                warningBanner(
                    store.cloudAvailable
                        ? L10n.t("ios_agent_create_no_online_with_cloud", "No online computers. Bring a computer online or switch to Hosted by Raft.")
                        : L10n.t("ios_agent_create_no_online_no_cloud", "No online computers. Connect or start a computer on the web.")
                )
                .padding(.bottom, 10)
            }

            RaftGroupCard {
                if store.isInitialLoading {
                    loadingSkeletonRows
                } else {
                    computerRow(store)

                    if case .computer = store.target {
                        RowDivider(inset: 14)
                        runtimeRow(store)

                        if !store.isFormSupported {
                            RowDivider(inset: 14)
                            unsupportedRuntimeRow
                        } else if store.isLoadingRuntimeOptions || store.isLoadingForm {
                            RowDivider(inset: 14)
                            skeletonRow(labelWidth: 64, valueWidth: 120)
                        } else {
                            ForEach(store.basicFieldKeys, id: \.self) { fieldKey in
                                RowDivider(inset: 14)
                                runtimeFieldRow(store, fieldKey: fieldKey)
                            }
                        }
                    } else if case .cloud = store.target {
                        RowDivider(inset: 14)
                        hostedModelRow(store)
                    }
                }
            }
        }
    }

    private func computerRow(_ store: CreateAgentStore) -> some View {
        let valueLabel: String = {
            switch store.target {
            case .computer:
                return store.selectedMachine?.visibleName ?? store.target.machineId ?? ""
            case .cloud:
                return L10n.t("ios_agent_create_hosted_by_raft", "Hosted by Raft")
            case .none:
                return L10n.t("member_label_offline", "Offline")
            }
        }()

        return Button {
            nameFocused = false
            showsComputerPicker = true
        } label: {
            HStack(spacing: 8) {
                Text(verbatim: L10n.t("ios_agent_info_computer", "Computer"))
                    .raftFont(.rowTitleMedium)
                    .foregroundStyle(Color.raftTextPrimary)
                Spacer(minLength: 8)
                if case .computer = store.target {
                    HStack(spacing: 6) {
                        ComputerDot(online: store.selectedMachine?.isOnline == true)
                        Text(verbatim: valueLabel)
                            .font(.custom(RaftFont.monoBold, size: 13.5, relativeTo: .subheadline))
                            .foregroundStyle(Color.raftTextSecondary)
                            .lineLimit(1)
                    }
                } else if case .cloud = store.target {
                    HStack(spacing: 5) {
                        Image(systemName: "cloud.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.raftTextSecondary)
                        Text(verbatim: valueLabel)
                            .raftFont(.callout)
                            .foregroundStyle(Color.raftTextSecondary)
                            .lineLimit(1)
                    }
                } else {
                    Text(verbatim: valueLabel)
                        .raftFont(.callout)
                        .foregroundStyle(Color.raftTextTertiary)
                }
                pickerChevron
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(L10n.t("ios_agent_info_computer", "Computer")), \(valueLabel)"))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("create-agent-computer-row")
    }

    private func runtimeRow(_ store: CreateAgentStore) -> some View {
        let runtimeName = store.selectedRuntimeOption?.title ?? "—"
        let compName = store.selectedMachine?.visibleName ?? L10n.t("ios_agent_info_computer", "Computer")
        let needsSignIn = store.selectedRuntimeOption?.needsSignInAfterCreating == true

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                nameFocused = false
                showsRuntimePicker = true
            } label: {
                HStack(spacing: 8) {
                    Text(verbatim: L10n.t("ios_agent_info_runtime", "Runtime"))
                        .raftFont(.rowTitleMedium)
                        .foregroundStyle(Color.raftTextPrimary)
                    Spacer(minLength: 8)
                    if store.isLoadingRuntimeOptions {
                        SkeletonBlock(width: 90, height: 13)
                    } else {
                        Text(verbatim: runtimeName)
                            .raftFont(.callout)
                            .foregroundStyle(Color.raftTextSecondary)
                            .lineLimit(1)
                    }
                    pickerChevron
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle())
            .transformEnvironment(\.raftCardRowEdges) { edges in
                if needsSignIn {
                    edges = RaftCardRowEdges(top: false, bottom: false)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(L10n.t("ios_agent_info_runtime", "Runtime")), \(runtimeName)"))
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("create-agent-runtime-row")

            if needsSignIn {
                Text(verbatim: L10n.f("ios_agent_create_signin_after", "Sign in on %1$@ after creating", compName))
                    .raftFont(.footnote)
                    .foregroundStyle(Color.raftWarning)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var unsupportedRuntimeRow: some View {
        Button {
            webURL = model.agentWebURL(nil)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.raftWarning)
                Text(verbatim: L10n.t("ios_agent_create_runtime_on_web", "Create this runtime on the web"))
                    .raftFont(.grotesk(RaftFont.semibold, 14, relativeTo: .subheadline))
                    .foregroundStyle(Color.raftTextPrimary)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.raftTextSecondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityIdentifier("create-agent-runtime-unsupported")
    }

    @ViewBuilder
    private func hostedModelRow(_ store: CreateAgentStore) -> some View {
        let modelsView = store.hostedModels
        let locked = modelsView?.locked == true
        let displayValue: String = {
            if let picked = store.selectedHostedModel,
               let match = modelsView?.models.first(where: { $0.id == picked }) {
                return match.label
            }
            if let picked = store.selectedHostedModel { return picked }
            if let view = modelsView {
                return L10n.f("ios_agent_create_default_named", "Default (%1$@)", view.resolvedDefaultLabel)
            }
            return L10n.t("ios_agent_create_default_badge", "Default")
        }()

        let rowContent = HStack(spacing: 8) {
            Text(verbatim: L10n.t("ios_agent_create_model", "Model"))
                .raftFont(.rowTitleMedium)
                .foregroundStyle(Color.raftTextPrimary)
            Spacer(minLength: 8)
            if store.isLoadingForm {
                SkeletonBlock(width: 110, height: 13)
            } else {
                Text(verbatim: displayValue)
                    .raftFont(.callout)
                    .foregroundStyle(Color.raftTextSecondary)
                    .lineLimit(1)
            }
            if !locked {
                pickerChevron
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 48)
        .contentShape(Rectangle())

        if locked {
            rowContent
        } else {
            Button {
                nameFocused = false
                optionPickerRequest = CreateAgentOptionPickerRequest(mode: .hostedModel)
            } label: {
                rowContent
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(L10n.t("ios_agent_create_model", "Model")), \(displayValue)"))
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("create-agent-hosted-model-row")
        }
    }

    // MARK: Advanced Section (§23.5)

    private func advancedSection(_ store: CreateAgentStore) -> some View {
        RaftGroupCard {
            Button {
                withAnimation(.snappy(duration: 0.22)) {
                    store.advancedExpanded.toggle()
                }
            } label: {
                HStack {
                    Text(verbatim: L10n.t("ios_agent_create_advanced", "Advanced"))
                        .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .body))
                        .foregroundStyle(Color.raftTextPrimary)
                    Spacer(minLength: 8)
                    Image(systemName: store.advancedExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.raftTextTertiary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityIdentifier("create-agent-advanced-toggle")

            if store.advancedExpanded {
                ForEach(store.advancedFieldKeys, id: \.self) { fieldKey in
                    RowDivider(inset: 14)
                    runtimeFieldRow(store, fieldKey: fieldKey)
                }
            }
        }
    }

    // MARK: Generic Runtime Form Field Renderer (§23.7)

    @ViewBuilder
    private func runtimeFieldRow(_ store: CreateAgentStore, fieldKey: String) -> some View {
        if let def = store.formDefinition {
            let kind = RuntimeFormEngine.fieldKind(for: fieldKey, definition: def)
            let loc = def.uiSchema.localization[fieldKey]
            let prop = def.dataSchema.properties[fieldKey]
            let label = loc?.label ?? prop?.title ?? fieldKey
            let required = RuntimeFormEngine.isRequired(fieldKey: fieldKey, definition: def, values: store.formValues)
            let error = store.fieldErrors[fieldKey]
            let hasFooter = !(loc?.hint?.isEmpty ?? true) || error != nil

            VStack(alignment: .leading, spacing: 0) {
                switch kind {
                case .select(let sourceId), .dependentSelect(let sourceId, _):
                    optionFieldView(store, fieldKey: fieldKey, sourceId: sourceId, label: label, placeholder: loc?.placeholder)
                        .transformEnvironment(\.raftCardRowEdges) { edges in
                            if hasFooter {
                                edges = RaftCardRowEdges(top: false, bottom: false)
                            }
                        }

                case .secretString:
                    secretFieldView(store, fieldKey: fieldKey, label: label, placeholder: loc?.placeholder, required: required)

                case .uriString:
                    textFieldView(store, fieldKey: fieldKey, label: label, placeholder: loc?.placeholder, required: required, isURI: true, isMono: false)

                case .plainString:
                    let mono = fieldKey == "command" || fieldKey.lowercased().contains("cmd")
                    textFieldView(store, fieldKey: fieldKey, label: label, placeholder: loc?.placeholder, required: required, isURI: false, isMono: mono)

                case .boolean:
                    booleanFieldView(store, fieldKey: fieldKey, label: label)

                case .stringMap:
                    stringMapFieldView(store, fieldKey: fieldKey, label: label)

                case .unknown:
                    EmptyView()
                }

                if let hint = loc?.hint, !hint.isEmpty {
                    fieldHint(hint)
                        .padding(.horizontal, 14)
                        .padding(.bottom, error == nil ? 10 : 4)
                }

                if let error {
                    inlineError(error)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 10)
                        .accessibilityIdentifier("create-agent-field-error-\(fieldKey)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .id("field-\(fieldKey)")
        }
    }

    @ViewBuilder
    private func optionFieldView(
        _ store: CreateAgentStore,
        fieldKey: String,
        sourceId: String,
        label: String,
        placeholder: String?
    ) -> some View {
        let resolved = store.resolvedChoices(for: fieldKey)
        let currentValue = store.formValues[fieldKey]?.stringValue ?? ""
        let currentChoice = resolved.choices.first { $0.value == currentValue }
        let displayValue = currentChoice?.displayLabel ?? (currentValue.isEmpty ? "—" : currentValue)

        if resolved.isUnavailable {
            HStack(spacing: 8) {
                Text(verbatim: label)
                    .raftFont(.rowTitleMedium)
                    .foregroundStyle(Color.raftTextPrimary)
                Spacer(minLength: 8)
                Text(verbatim: L10n.t("ios_agent_create_options_load_failed", "Couldn’t load options."))
                    .raftFont(.footnote)
                    .foregroundStyle(Color.raftWarning)
                    .lineLimit(1)
                Button {
                    Task { await store.retryOptionSource(sourceId) }
                } label: {
                    Text(verbatim: L10n.t("common_retry", "Retry"))
                        .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                        .foregroundStyle(Color.raftTextPrimary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 48)
        } else if resolved.choices.isEmpty && resolved.customValueAllowed {
            // Degenerates to single-line input when customValueAllowed and no options (§23.7).
            textFieldView(store, fieldKey: fieldKey, label: label, placeholder: placeholder, required: false, isURI: false, isMono: false)
        } else if resolved.choices.count <= 6 && !resolved.customValueAllowed {
            // Short list: system Menu (§23.7).
            Menu {
                ForEach(resolved.choices) { choice in
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        store.setFieldValue(.string(choice.value), for: fieldKey)
                    } label: {
                        if choice.value == currentValue {
                            Label(choice.displayLabel, systemImage: "checkmark")
                        } else {
                            Text(verbatim: choice.displayLabel)
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(verbatim: label)
                        .raftFont(.rowTitleMedium)
                        .foregroundStyle(Color.raftTextPrimary)
                    Spacer(minLength: 8)
                    Text(verbatim: displayValue)
                        .raftFont(.callout)
                        .foregroundStyle(Color.raftTextSecondary)
                        .lineLimit(1)
                    pickerChevron
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityLabel(Text(verbatim: "\(label), \(displayValue)"))
            .accessibilityIdentifier("create-agent-field-\(fieldKey)")
        } else {
            // Long list or customValueAllowed: nested picker sheet (§23.6.3).
            Button {
                nameFocused = false
                let isModel = fieldKey.lowercased().contains("model")
                optionPickerRequest = CreateAgentOptionPickerRequest(
                    mode: .runtimeField(fieldKey: fieldKey, sourceId: sourceId, title: label, isModelField: isModel)
                )
            } label: {
                HStack(spacing: 8) {
                    Text(verbatim: label)
                        .raftFont(.rowTitleMedium)
                        .foregroundStyle(Color.raftTextPrimary)
                    Spacer(minLength: 8)
                    Text(verbatim: displayValue)
                        .raftFont(.callout)
                        .foregroundStyle(Color.raftTextSecondary)
                        .lineLimit(1)
                    pickerChevron
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(label), \(displayValue)"))
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("create-agent-field-\(fieldKey)")
        }
    }

    private func secretFieldView(
        _ store: CreateAgentStore,
        fieldKey: String,
        label: String,
        placeholder: String?,
        required: Bool
    ) -> some View {
        let binding = Binding<String>(
            get: { store.formValues[fieldKey]?.stringValue ?? "" },
            set: { store.setFieldValue(.string($0), for: fieldKey) }
        )
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(verbatim: label)
                    .raftFont(.rowTitleMedium)
                    .foregroundStyle(Color.raftTextPrimary)
                if required {
                    Text(verbatim: L10n.t("ios_agent_create_required", "Required"))
                        .raftFont(.grotesk(RaftFont.semibold, 11, relativeTo: .caption2))
                        .foregroundStyle(Color.raftWarning)
                }
                Spacer(minLength: 0)
            }
            SecureField(
                "",
                text: binding,
                prompt: Text(verbatim: placeholder ?? "").foregroundStyle(Color.raftTextDisabled)
            )
            .font(.custom(RaftFont.mono, size: 14, relativeTo: .subheadline))
            .foregroundStyle(Color.raftTextPrimary)
            .keyboardType(.asciiCapable)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .accessibilityIdentifier("create-agent-field-\(fieldKey)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func textFieldView(
        _ store: CreateAgentStore,
        fieldKey: String,
        label: String,
        placeholder: String?,
        required: Bool,
        isURI: Bool,
        isMono: Bool
    ) -> some View {
        let binding = Binding<String>(
            get: { store.formValues[fieldKey]?.stringValue ?? "" },
            set: { store.setFieldValue(.string($0), for: fieldKey) }
        )
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(verbatim: label)
                    .raftFont(.rowTitleMedium)
                    .foregroundStyle(Color.raftTextPrimary)
                if required {
                    Text(verbatim: L10n.t("ios_agent_create_required", "Required"))
                        .raftFont(.grotesk(RaftFont.semibold, 11, relativeTo: .caption2))
                        .foregroundStyle(Color.raftWarning)
                }
                Spacer(minLength: 0)
            }
            TextField(
                "",
                text: binding,
                prompt: Text(verbatim: placeholder ?? "").foregroundStyle(Color.raftTextDisabled)
            )
            .font(isMono ? .custom(RaftFont.mono, size: 14, relativeTo: .subheadline) : .system(size: 15))
            .foregroundStyle(Color.raftTextPrimary)
            .keyboardType(isURI ? .URL : .default)
            .textInputAutocapitalization(isURI || isMono ? .never : .sentences)
            .autocorrectionDisabled(isURI || isMono)
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .accessibilityIdentifier("create-agent-field-\(fieldKey)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func booleanFieldView(_ store: CreateAgentStore, fieldKey: String, label: String) -> some View {
        let binding = Binding<Bool>(
            get: { store.formValues[fieldKey]?.boolValue ?? false },
            set: { store.setFieldValue(.bool($0), for: fieldKey) }
        )
        return Toggle(isOn: binding) {
            Text(verbatim: label)
                .raftFont(.rowTitleMedium)
                .foregroundStyle(Color.raftTextPrimary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .accessibilityIdentifier("create-agent-field-\(fieldKey)")
    }

    private func stringMapFieldView(_ store: CreateAgentStore, fieldKey: String, label: String) -> some View {
        let rows = store.mapRows[fieldKey] ?? []
        return VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: label)
                .raftFont(.rowTitleMedium)
                .foregroundStyle(Color.raftTextPrimary)

            ForEach(rows) { row in
                HStack(spacing: 8) {
                    TextField(
                        "",
                        text: Binding(
                            get: { row.key },
                            set: { store.updateEnvVarRow(fieldKey: fieldKey, id: row.id, key: $0) }
                        ),
                        prompt: Text(verbatim: L10n.t("ios_agent_create_env_key_placeholder", "KEY"))
                            .foregroundStyle(Color.raftTextDisabled)
                    )
                    .font(.custom(RaftFont.mono, size: 12.5, relativeTo: .caption))
                    .foregroundStyle(Color.raftTextPrimary)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)
                    .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    TextField(
                        "",
                        text: Binding(
                            get: { row.value },
                            set: { store.updateEnvVarRow(fieldKey: fieldKey, id: row.id, value: $0) }
                        ),
                        prompt: Text(verbatim: L10n.t("ios_agent_create_env_value_placeholder", "Value"))
                            .foregroundStyle(Color.raftTextDisabled)
                    )
                    .font(.custom(RaftFont.mono, size: 12.5, relativeTo: .caption))
                    .foregroundStyle(Color.raftTextPrimary)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)
                    .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    Button {
                        store.removeEnvVarRow(fieldKey: fieldKey, id: row.id)
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(Color.raftDanger)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: L10n.t("ios_agent_create_remove_variable_a11y", "Remove variable")))
                }
            }

            Button {
                store.addEnvVarRow(for: fieldKey)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 15))
                    Text(verbatim: L10n.t("ios_agent_create_add_variable", "Add variable"))
                        .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                }
                .foregroundStyle(Color.raftTextPrimary)
                .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("create-agent-add-variable-\(fieldKey)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Small Helpers

    private var pickerChevron: some View {
        Image(systemName: "chevron.up.chevron.down")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color.raftTextTertiary)
            .accessibilityHidden(true)
    }

    private func inlineError(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 5) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(Color.raftDanger)
                .padding(.top, 1)
                .accessibilityHidden(true)
            Text(verbatim: message)
                .font(.system(size: 12.5))
                .foregroundStyle(Color.raftDanger)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func fieldHint(_ text: String) -> some View {
        if let attr = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            Text(attr)
                .font(.system(size: 12))
                .foregroundStyle(Color.raftTextTertiary)
                .tint(Color.raftTextSecondary)
        } else {
            Text(verbatim: text)
                .font(.system(size: 12))
                .foregroundStyle(Color.raftTextTertiary)
        }
    }

    private var loadingSkeletonRows: some View {
        VStack(spacing: 0) {
            skeletonRow(labelWidth: 74, valueWidth: 110)
            RowDivider(inset: 14)
            skeletonRow(labelWidth: 64, valueWidth: 96)
            RowDivider(inset: 14)
            skeletonRow(labelWidth: 52, valueWidth: 130)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: L10n.t("ios_loading", "Loading")))
    }

    private func skeletonRow(labelWidth: CGFloat, valueWidth: CGFloat) -> some View {
        HStack {
            SkeletonBlock(width: labelWidth, height: 14)
            Spacer(minLength: 12)
            SkeletonBlock(width: valueWidth, height: 13)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 48)
    }

    // MARK: Submit Action (§23.8)

    private func submit() {
        guard let store else { return }
        nameFocused = false
        Task {
            let outcome = await store.submit()
            switch outcome {
            case .created(let agent, let bufferedDMIds):
                successTick += 1
                dismiss()
                onCreated(agent, bufferedDMIds)
            case .validationFailed:
                errorTick += 1
            case .formStale:
                errorTick += 1
                model.showToast(RaftToastItem(text: L10n.t("ios_agent_create_form_stale_toast", "Options updated. Try creating again.")))
            case .failed(let message):
                errorTick += 1
                model.showToast(.failure(message))
            }
        }
    }
}

// MARK: Post-Create DM Resolution (§23.8)

@MainActor
enum CreatedAgentNavigator {
    /// Resolves the newly created agent's DM via buffered `dm:new` events, a 1.5s socket wait,
    /// and a fallback `GET direct-messages` lookup. Pushes the DM if found, else shows a toast.
    static func openDirectMessageOrToast(
        agent: AgentProfile,
        bufferedDMChannelIds: [String],
        workspace: Workspace,
        model: AppModel
    ) {
        Task {
            if let dm = await resolveDM(agentId: agent.id, bufferedDMChannelIds: bufferedDMChannelIds, workspace: workspace) {
                let row = workspace.channelList.row(id: dm.id)
                model.push(.conversation(ConversationRef(
                    channelId: dm.id,
                    title: row?.title ?? dm.peerVisibleName,
                    kind: .directMessage,
                    lastReadSeq: row?.maxReadSeq ?? dm.maxReadSeq
                )))
            } else {
                model.showToast(.success(L10n.f("ios_agent_create_created_toast", "Created %1$@", agent.visibleName)))
            }
        }
    }

    private static func resolveDM(
        agentId: String,
        bufferedDMChannelIds: [String],
        workspace: Workspace
    ) async -> DirectMessageChannel? {
        // 1. Check already-cached DMs first.
        if let existing = workspace.channelList.directMessages.first(where: { $0.peerType == "agent" && $0.peerId == agentId }) {
            return existing
        }

        // 2. If `dm:new` already arrived during POST /agents, fetch DM list immediately.
        if !bufferedDMChannelIds.isEmpty,
           let list = try? await workspace.api.directMessages(),
           let match = list.dms.first(where: { $0.peerType == "agent" && $0.peerId == agentId }) {
            return match
        }

        // 3. Wait up to 1.5s for a `dm:new` socket event, then fall back to `GET direct-messages`.
        var gotSignal = false
        let token = workspace.addDirectMessageNewListener { _ in
            gotSignal = true
        }
        defer { workspace.removeDirectMessageNewListener(token) }

        let deadline = Date().addingTimeInterval(1.5)
        while !gotSignal && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return nil }
        }

        if let list = try? await workspace.api.directMessages(),
           let match = list.dms.first(where: { $0.peerType == "agent" && $0.peerId == agentId }) {
            return match
        }
        return nil
    }
}
