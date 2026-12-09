import SwiftUI
import UserNotifications

// MARK: 19 / 20 Settings

/// External web pages opened from Settings in an in-app Safari sheet, along with whether
/// dismissing that sheet should refresh the user's two-step verification status.
enum SettingsWebDestination: Equatable {
    case accountSettings(URL)
    case twoStepVerification(URL)
    case sourceCode

    static let sourceCodeURL = URL(string: "https://github.com/anxndsgn/raft-ios")!

    var url: URL {
        switch self {
        case .accountSettings(let url), .twoStepVerification(let url): url
        case .sourceCode: Self.sourceCodeURL
        }
    }

    var refreshesTwoStepOnDismiss: Bool {
        switch self {
        case .accountSettings, .twoStepVerification: true
        case .sourceCode: false
        }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("raft.notifications.device") private var deviceNotifications = false
    @AppStorage("raft.notifications.previews") private var showPreviews = true
    @AppStorage("raft.notifications.pausedUntil") private var pausedUntil: Double = 0
    @State private var systemDenied = false
    @State private var twoStepEnabled: Bool?
    @State private var webPage: URL?
    @State private var refreshesTwoStepOnWebDismiss = false
    @State private var twoStepRefreshTick = 0
    @State private var showsSwitcher = false
    @State private var sendingFeedback = false
    @State private var copyTick = 0
    #if DEBUG
    @State private var showsDiagnostics = false
    #endif
    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    profileCard
                        .padding(.top, 6)
                    notificationsGroup
                    appearanceGroup
                    accountGroup
                    archivedAgentsGroup
                    aboutGroup
                    RaftGroupCard {
                        DangerTextButton(
                            title: model.accounts.count > 1
                                ? L10n.t("ios_settings_sign_out_current", "Sign out of this account")
                                : L10n.t("settings_account_logout", "Sign out")
                        ) {
                            model.requestSignOut()
                        }
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .accessibilityIdentifier("settings-sign-out")
                    }
                    .padding(.top, 20)
                    #if DEBUG
                    // DEBUG builds only (not in Release/TestFlight); hidden in the preview gallery
                    // so its shots match the shipping screen.
                    if !model.isPreview { developerGroup }
                    #endif
                }
                .padding(.bottom, 16)
            }
        }
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .raftNavigationTitle(L10n.t("settings_title", "Settings"))
        .safariSheet($webPage)
        .sensoryFeedback(.success, trigger: copyTick)
        .task {
            #if DEBUG
            if PreviewGallery.screen == "20" { model.requestSignOut() }
            #endif
            await refreshNotificationStatus()
            await model.workspace?.agentAdvanced.loadArchivedAgents()
        }
        .task(id: twoStepRefreshTick) {
            await loadTwoStep()
        }
        .onChange(of: webPage) { oldValue, newValue in
            if oldValue != nil, newValue == nil, refreshesTwoStepOnWebDismiss {
                refreshesTwoStepOnWebDismiss = false
                twoStepRefreshTick += 1
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refreshNotificationStatus() } }
        }
        #if DEBUG
        .sheet(isPresented: $showsDiagnostics) { DebugCoreView() }
        #endif
    }

    // MARK: Profile

    private var me: Persona {
        let user = model.session.user
        let name = user?.displayName ?? user?.name ?? ""
        if let workspace = model.workspace {
            return workspace.directory.persona(type: "user", id: user?.id ?? "", name: name, avatarURL: user?.avatarUrl)
        }
        return .human(id: user?.id ?? "", name: name, avatarURL: user?.avatarUrl)
    }

    private var profileCard: some View {
        let user = model.session.user
        return Button {
            openWeb(.accountSettings(model.webURL("settings/account")))
        } label: {
            HStack(spacing: 14) {
                AvatarView(persona: me, size: .lg)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: me.name)
                        .raftFont(.navTitle)
                        .foregroundStyle(Color.raftTextPrimary)
                        .lineLimit(1)
                    if let email = user?.email {
                        Text(verbatim: email)
                            .raftFont(.preview)
                            .foregroundStyle(Color.raftTextTertiary)
                            .lineLimit(1)
                    }
                    if model.accounts.count > 1 || model.environment.kind == .custom {
                        Text(verbatim: model.environment.webDisplayHost)
                            .font(.custom(RaftFont.mono, size: 12, relativeTo: .caption))
                            .foregroundStyle(Color.raftTextTertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.raftTextDisabled)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .clipShape(.rect(cornerRadius: 16, style: .continuous))
        .raftCardSurface()
        .padding(.horizontal, 16)
        .accessibilityIdentifier("settings-profile")
    }

    // MARK: Notifications

    private var notificationsGroup: some View {
        VStack(spacing: 0) {
            GroupTitle(text: L10n.t("settings_notifications_title", "Notifications"))
            RaftGroupCard {
                ToggleRow(
                    systemImage: "bell",
                    title: L10n.t("ios_settings_device_notifications", "Notifications on this device"),
                    isOn: Binding(get: { deviceNotifications && !systemDenied }, set: setDeviceNotifications)
                )
                .accessibilityIdentifier("settings-device-notifications")
                RowDivider(inset: 50)
                ToggleRow(
                    systemImage: "eye",
                    title: L10n.t("settings_notifications_show_previews_title", "Show message previews"),
                    isOn: $showPreviews
                )
                .accessibilityIdentifier("settings-previews")
                RowDivider(inset: 50)
                Menu {
                    Button(L10n.t("ios_pause_1h", "1 hour")) { pause(until: Date().addingTimeInterval(3600)) }
                    Button(L10n.t("ios_pause_tomorrow", "Until tomorrow")) { pause(until: tomorrowMorning) }
                    Button(L10n.t("settings_option_off", "Off")) { pausedUntil = 0 }
                } label: {
                    SettingsRowLabel(
                        systemImage: "moon",
                        title: L10n.t("settings_notifications_pause_title", "Pause notifications"),
                        value: pauseValue
                    )
                }
                .menuIndicator(.hidden)
                .buttonStyle(RowButtonStyle())
                .accessibilityIdentifier("settings-pause")
            }
        }
    }

    private var pauseValue: String {
        let until = Date(timeIntervalSince1970: pausedUntil)
        guard pausedUntil > 0, until > .now else { return L10n.t("settings_option_off", "Off") }
        return L10n.f("ios_paused_until", "Until %1$@", RaftFormat.clock(until))
    }

    private var tomorrowMorning: Date {
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: .now)) ?? .now
        return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow
    }

    private func pause(until date: Date) {
        pausedUntil = date.timeIntervalSince1970
    }

    /// On asks iOS for permission the first time; once the system says no, the switch stays off
    /// and opens the app's notification settings instead.
    private func setDeviceNotifications(_ on: Bool) {
        guard on else {
            deviceNotifications = false
            return
        }
        guard !systemDenied else {
            openSystemSettings(notifications: true)
            return
        }
        Task {
            let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])) ?? false
            deviceNotifications = granted
            await refreshNotificationStatus()
            if !granted { openSystemSettings(notifications: true) }
        }
    }

    private func refreshNotificationStatus() async {
        guard !model.isPreview else { return }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        systemDenied = settings.authorizationStatus == .denied
    }

    // MARK: Appearance (设置 · 消息字号)

    private var appearanceGroup: some View {
        VStack(spacing: 0) {
            GroupTitle(text: L10n.t("ios_settings_appearance", "Appearance"))
            RaftGroupCard {
                MessageTextSizeCard()
            }
            // §23.1: its own card under the text size card, its footer under the card.
            RaftGroupCard {
                CollapseLongMessagesRow()
            }
            .padding(.top, 12)
            Text(L10n.t("ios_settings_collapse_long_footer", "Long messages show only their first lines. Tap Show more to read the rest."))
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
                .padding(.horizontal, 20)
                .accessibilityHidden(true)
            RaftGroupCard {
                Button {
                    model.push(.tabBarSettings)
                } label: {
                    SettingsRowLabel(
                        systemImage: "dock.rectangle",
                        title: L10n.t("ios_settings_tab_bar", "Tab bar")
                    )
                }
                .buttonStyle(RowButtonStyle())
                .accessibilityIdentifier("settings-tab-bar")
            }
            .padding(.top, 20)
        }
    }

    // MARK: Account

    private var accountGroup: some View {
        VStack(spacing: 0) {
            GroupTitle(text: L10n.t("settings_account_title", "Account"))
            RaftGroupCard {
                Button {
                    model.push(.accounts)
                } label: {
                    accountsEntryRow
                }
                .buttonStyle(RowButtonStyle())
                .accessibilityIdentifier("settings-accounts")
                RowDivider(inset: 50)
                Button {
                    showsSwitcher = true
                } label: {
                    SettingsRowLabel(
                        systemImage: "server.rack",
                        title: L10n.t("settings_server_title", "Server"),
                        value: model.servers.selectedServer?.displayName
                    )
                }
                .buttonStyle(RowButtonStyle())
                .popover(isPresented: $showsSwitcher, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
                    ServerSwitcher(isPresented: $showsSwitcher) {
                        showsSwitcher = false
                        model.push(.servers)
                    }
                    .presentationCompactAdaptation(.popover)
                }
                .accessibilityIdentifier("settings-server")
                RowDivider(inset: 50)
                Button {
                    openSystemSettings(notifications: false)
                } label: {
                    SettingsRowLabel(
                        systemImage: "translate",
                        title: L10n.t("settings_language_region_title", "Language & region"),
                        value: languageName
                    )
                }
                .buttonStyle(RowButtonStyle())
                .accessibilityIdentifier("settings-language")
                RowDivider(inset: 50)
                Button {
                    openWeb(.twoStepVerification(twoStepURL))
                } label: {
                    SettingsRowLabel(
                        systemImage: "checkmark.shield",
                        title: L10n.t("settings_account_two_step_title", "Two-step verification"),
                        value: twoStepEnabled.map { $0 ? L10n.t("settings_option_on", "On") : L10n.t("settings_option_off", "Off") }
                    )
                }
                .buttonStyle(RowButtonStyle())
                .accessibilityIdentifier("settings-two-step")
            }
        }
    }

    private var accountsEntryRow: some View {
        let count = max(model.accounts.count, model.session.phase == .signedIn ? 1 : 0)
        let hasExpired = model.hasExpiredAccounts
        return HStack(spacing: 12) {
            SettingsRowIcon(systemImage: "person.2")
            Text(L10n.t("ios_settings_accounts", "Accounts"))
                .raftFont(.rowTitleMedium)
                .foregroundStyle(Color.raftTextPrimary)
                .padding(.vertical, 4)
            Spacer(minLength: 8)
            if hasExpired {
                ExpiredAccountBadge(compact: true)
            } else {
                Text(verbatim: "\(count)/\(AccountLimits.maxAccounts)")
                    .font(.custom(RaftFont.mono, size: 13, relativeTo: .footnote))
                    .foregroundStyle(Color.raftTextTertiary)
                    .lineLimit(1)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.raftTextDisabled)
                .padding(.leading, -4)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 50)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(L10n.t("ios_settings_accounts", "Accounts")))
        .accessibilityValue(
            hasExpired
                ? Text(L10n.t("ios_accounts_status_expired", "Sign in again"))
                : Text(L10n.f("ios_accounts_quota_a11y", "%1$d of %2$d accounts", count, AccountLimits.maxAccounts))
        )
        .accessibilityAddTraits(.isButton)
    }

    /// The language the app is showing, named in that language's own words for the current locale.
    private var languageName: String {
        let code = Bundle.main.preferredLocalizations.first ?? "en"
        let name = Locale.current.localizedString(forIdentifier: code) ?? code
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// `settings/account#two-step` on the web app.
    private var twoStepURL: URL {
        let base = model.webURL("settings/account")
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        components?.fragment = "two-step"
        return components?.url ?? base
    }

    private func openWeb(_ destination: SettingsWebDestination) {
        refreshesTwoStepOnWebDismiss = destination.refreshesTwoStepOnDismiss
        webPage = destination.url
    }

    private func loadTwoStep() async {
        guard !model.isPreview else {
            twoStepEnabled = true
            return
        }
        if let value = try? await model.core.api.secondFactorEnabled() {
            twoStepEnabled = value
        }
    }

    private func openSystemSettings(notifications: Bool) {
        let string = notifications ? UIApplication.openNotificationSettingsURLString : UIApplication.openSettingsURLString
        if let url = URL(string: string) { UIApplication.shared.open(url) }
    }

    // MARK: Archived Agents (§24.4 B3)

    @ViewBuilder
    private var archivedAgentsGroup: some View {
        if let archived = model.workspace?.agentAdvanced.archivedAgents.value, !archived.isEmpty {
            RaftGroupCard {
                Button {
                    model.push(.archivedAgents)
                } label: {
                    SettingsRowLabel(
                        systemImage: "archivebox",
                        title: L10n.t("ios_settings_archived_agents", "Archived Agents"),
                        value: "\(archived.count)",
                        valueMono: true
                    )
                }
                .buttonStyle(RowButtonStyle())
                .accessibilityIdentifier("settings-archived-agents")
            }
            .padding(.top, 12)
        }
    }

    // MARK: About

    private var versionText: String {
        "\(AppInfo.current.version) (\(AppInfo.current.build))"
    }

    private var aboutGroup: some View {
        VStack(spacing: 0) {
            GroupTitle(text: L10n.t("settings_about_title", "About"))
            RaftGroupCard {
                SettingsRowLabel(
                    systemImage: "info.circle",
                    title: L10n.t("settings_about_label_version", "Version"),
                    value: versionText,
                    valueMono: true,
                    chevron: false
                )
                .onLongPressGesture(minimumDuration: 0.4) { copyVersion() }
                .accessibilityElement(children: .combine)
                .accessibilityHint(Text(L10n.t("settings_about_version_copy_hint", "Long press to copy")))
                .accessibilityAction(named: Text(L10n.t("common_copy", "Copy"))) { copyVersion() }
                .accessibilityIdentifier("settings-version")
                RowDivider(inset: 50)
                // AirFeedback: what people write (and screenshots) goes to the app's feedback inbox.
                Button {
                    sendingFeedback = true
                } label: {
                    SettingsRowLabel(
                        systemImage: "envelope",
                        title: L10n.t("ios_settings_send_feedback", "Send feedback")
                    )
                }
                .buttonStyle(RowButtonStyle())
                .accessibilityIdentifier("settings-feedback")
                RowDivider(inset: 50)
                Button {
                    openWeb(.sourceCode)
                } label: {
                    SettingsRowLabel(
                        systemImage: "chevron.left.forwardslash.chevron.right",
                        title: L10n.t("ios_settings_source_code", "Source code"),
                        value: "GitHub",
                        trailingSymbol: "arrow.up.right"
                    )
                }
                .buttonStyle(RowButtonStyle())
                .accessibilityElement(children: .combine)
                .accessibilityHint(Text(L10n.t("ios_settings_source_code_hint_a11y", "Opens the Rafto repository in a browser")))
                .accessibilityAddTraits(.isLink)
                .accessibilityIdentifier("settings-source-code")
            }
        }
        .sheet(isPresented: $sendingFeedback) { FeedbackView() }
    }

    private func copyVersion() {
        UIPasteboard.general.string = versionText
        copyTick += 1
        model.showToast(L10n.t("common_copied", "Copied"))
    }

    // MARK: Developer (DEBUG builds only)

    #if DEBUG
    private var developerGroup: some View {
        VStack(spacing: 0) {
            GroupTitle(text: "Developer")
            RaftGroupCard {
                ToggleRow(
                    systemImage: "lock.shield",
                    title: "Read-only mode",
                    isOn: Binding(get: { model.preferences.readOnly }, set: { model.preferences.readOnly = $0 })
                )
                .accessibilityIdentifier("settings-read-only")
                RowDivider(inset: 50)
                Button {
                    showsDiagnostics = true
                } label: {
                    SettingsRowLabel(systemImage: "stethoscope", title: "Core diagnostics")
                }
                .buttonStyle(RowButtonStyle())
                .accessibilityIdentifier("settings-diagnostics")
                RowDivider(inset: 50)
                // A safe place to post on a test account: its own DM (created once, server side).
                Button {
                    Task { await openSelfDM() }
                } label: {
                    SettingsRowLabel(systemImage: "person.crop.circle", title: "Open DM with yourself")
                }
                .buttonStyle(RowButtonStyle())
                .accessibilityIdentifier("settings-self-dm")
                RowDivider(inset: 50)
                // The receive test's outage: no network for 10 s, then the network-back path.
                Button {
                    model.simulateOutage(seconds: 10)
                    model.showToast("Offline for 10 s")
                } label: {
                    SettingsRowLabel(systemImage: "wifi.slash", title: "Simulate 10 s offline", chevron: false)
                }
                .buttonStyle(RowButtonStyle())
                .accessibilityIdentifier("settings-simulate-outage")
            }
        }
    }

    private func openSelfDM() async {
        guard let workspace = model.workspace else { return }
        guard !model.preferences.readOnly else {
            model.showToast(StoreError.readOnly.errorDescription ?? "Read-only")
            return
        }
        do {
            try await workspace.api.openDirectMessage(userId: workspace.currentUserId)
            await workspace.channelList.refreshDirectMessages()
            model.showToast("Self-DM ready")
        } catch {
            model.showToast(ErrorText.describe(error))
        }
    }
    #endif
}

/// Message text size: title row, Small / Medium / Large, a live message preview and the footer.
private struct MessageTextSizeCard: View {
    @AppStorage(MessageTextSize.storageKey) private var level: MessageTextSize = defaultMessageTextSize
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: typeSize.isAccessibilitySize ? .top : .center, spacing: 12) {
                SettingsRowIcon(systemImage: "textformat.size")
                Text(L10n.t("ios_settings_text_size", "Message text size"))
                    .raftFont(.rowTitleMedium)
                    .foregroundStyle(Color.raftTextPrimary)
                    .padding(.vertical, 4)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 50)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            Picker(selection: $level) {
                ForEach(MessageTextSize.allCases) { size in
                    Text(verbatim: size.title).tag(size)
                }
            } label: {
                Text(L10n.t("ios_settings_text_size", "Message text size"))
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 14)
            .accessibilityIdentifier("settings-text-size")

            MessageTextSizePreview()
                .padding(.top, 10)
                .padding(.bottom, 4)
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .top) {
                    Rectangle().fill(Color.raftHairline).frame(height: 0.5)
                }
                .padding(.top, 12)
                .animation(.smooth(duration: 0.2), value: level)

            Text(L10n.t("ios_text_size_footer", "Changes the text in messages. It adds to your iPhone’s Text Size setting."))
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
        }
    }
}

/// A made-up message drawn by the real `MessageRowView`: a mention, a channel chip and inline
/// code, at the chosen level. Not tappable, not long-pressable; VoiceOver reads "Preview" + text.
private struct MessageTextSizePreview: View {
    @State private var directory = DirectoryStore(api: nil, serverId: "text-size-preview")
    @State private var attachments = AttachmentStore(api: nil)

    private static let text = L10n.t("ios_text_size_preview", "@Joy #proj-uiux The new design looks great — trying it locally with `git pull`.")

    private var row: MessageRowModel {
        let date = Calendar.current.date(bySettingHour: 9, minute: 14, second: 0, of: .now)
        return MessageRowModel(
            id: "text-size-preview",
            persona: .human(id: "text-size-preview-joy", name: "Joy Lin"),
            isMine: false,
            date: date,
            text: Self.text,
            mentions: [MessageMention(type: "user", id: "text-size-preview-joy", name: "Joy")]
        )
    }

    var body: some View {
        MessageRowView(
            row: row,
            context: ChatContext(
                currentUserId: "text-size-preview-me",
                channelNames: ["proj-uiux"],
                directory: directory,
                attachments: attachments
            ),
            showsAddReaction: false,
            interactive: false,
            horizontalPadding: 0
        )
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: L10n.t("ios_channel_preview_label", "Preview") + ", " + PlainText.from(Self.text)))
    }
}

/// §23.1: Settings › Appearance › Collapse long messages (this device only, off by default).
private struct CollapseLongMessagesRow: View {
    @AppStorage(MessageCollapse.storageKey) private var isOn = false

    var body: some View {
        ToggleRow(
            systemImage: "rectangle.compress.vertical",
            title: L10n.t("ios_settings_collapse_long", "Collapse long messages"),
            isOn: $isOn
        )
        .accessibilityHint(Text(L10n.t("ios_settings_collapse_long_hint", "Long messages show only their first lines. Tap Show more to read the rest")))
        .accessibilityIdentifier("settings-collapse-long")
    }
}

/// A settings group's title above its card (§3-19).
private struct GroupTitle: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .raftFont(.footnoteStrong)
            .foregroundStyle(Color.raftTextTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 18)
            // Aligned with the icons inside the card (card 16 + row 14, §2.13 通用列宽).
            .padding(.horizontal, 30)
            .padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Icon, title and the system switch (§2.16: native Toggle, brand yellow tint).
private struct ToggleRow: View {
    let systemImage: String
    let title: String
    @Binding var isOn: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(alignment: typeSize.isAccessibilitySize ? .top : .center, spacing: 12) {
                SettingsRowIcon(systemImage: systemImage)
                Text(verbatim: title)
                    .raftFont(.rowTitleMedium)
                    .foregroundStyle(Color.raftTextPrimary)
                    .padding(.vertical, 4)
            }
        }
        .tint(Color.raftYellow)
        .padding(.horizontal, 14)
        .padding(.vertical, typeSize.isAccessibilitySize ? 12 : 0)
        .frame(minHeight: 50)
    }
}
