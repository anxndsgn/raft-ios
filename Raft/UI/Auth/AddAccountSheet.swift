import Observation
import SwiftUI

// MARK: Isolated Add Account / Re-sign-in Controller

/// Self-contained auth session for the Add Account / Re-sign-in modal sheet.
/// Never touches `AppModel.core`, `AppModel.session`, or Keychain until sign-in completes
/// and `AppModel.completeAccountFlow(...)` commits the account.
@MainActor
@Observable
final class AddAccountController {
    private(set) var environment: RaftEnvironment
    private(set) var core: CoreServices
    private(set) var session: SessionStore
    private(set) var servers: ServerStore
    var authPath: [AuthRoute] = []
    var committed = false
    @ObservationIgnored private var tornDown = false
    @ObservationIgnored private var revokedToken = false

    init(environment: RaftEnvironment) {
        self.environment = environment
        let core = CoreServices.make(environment: environment, sessionKey: nil, persistsToStore: false)
        let session = SessionStore(core: core)
        self.core = core
        self.session = session
        self.servers = ServerStore(sessionStore: session)
    }

    func start() async {
        await session.start()
    }

    func switchHost(to next: RaftEnvironment) {
        guard next != environment else { return }
        revokeUncommittedIfNeeded()
        session.stop()
        core.invalidateSession()
        environment = next
        authPath = []
        committed = false
        revokedToken = false
        let nextCore = CoreServices.make(environment: next, sessionKey: nil, persistsToStore: false)
        let nextSession = SessionStore(core: nextCore)
        core = nextCore
        session = nextSession
        servers = ServerStore(sessionStore: nextSession)
        Task { await nextSession.start() }
    }

    /// Resets back to a fresh signed-out session after the user backs out of the multi-server
    /// picker, revoking the abandoned refresh token so subsequent sign-in attempts work cleanly.
    func resetAbandonedSignIn(isPreview: Bool = false) {
        revokeUncommittedIfNeeded(isPreview: isPreview)
        session.stop()
        core.invalidateSession()
        authPath = []
        committed = false
        revokedToken = false
        let nextCore = CoreServices.make(environment: environment, sessionKey: nil, persistsToStore: false)
        let nextSession = SessionStore(core: nextCore)
        core = nextCore
        session = nextSession
        servers = ServerStore(sessionStore: nextSession)
        Task { await nextSession.start() }
    }

    func revokeUncommittedIfNeeded(isPreview: Bool = false) {
        guard !committed, !revokedToken else { return }
        guard let refreshToken = session.session?.tokens.refreshToken, !refreshToken.isEmpty else { return }
        revokedToken = true
        guard !isPreview else { return }
        let env = environment
        Task { await AuthService.revokeRefreshToken(refreshToken, environment: env) }
    }

    func webURL(_ path: String) -> URL {
        URL(string: path, relativeTo: environment.webURL)?.absoluteURL ?? environment.webURL
    }

    func tearDown(isPreview: Bool = false) {
        guard !tornDown else { return }
        tornDown = true
        revokeUncommittedIfNeeded(isPreview: isPreview)
        session.stop()
        core.invalidateSession()
    }
}

// MARK: Add Account / Re-sign-in Sheet (§4.1 & §4.2)

struct AddAccountSheet: View {
    let mode: AccountSheetMode

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var controller: AddAccountController
    @State private var email: String
    @State private var password = ""
    @State private var termsAccepted = true
    @State private var showsLegalError = false
    @State private var safariURL: URL?
    @State private var errorHaptic = 0
    @State private var showsHost = false
    @State private var completing = false
    @FocusState private var emailFocused: Bool
    @FocusState private var passwordFocused: Bool
    @State private var capsuleHeight: CGFloat = 34

    private static let capsuleGap: CGFloat = 12

    init(mode: AccountSheetMode, initialEnvironment: RaftEnvironment) {
        self.mode = mode
        switch mode {
        case .add:
            _controller = State(initialValue: AddAccountController(environment: initialEnvironment))
            _email = State(initialValue: "")
        case .reauth(let account):
            _controller = State(initialValue: AddAccountController(environment: account.environment))
            _email = State(initialValue: account.email ?? "")
        }
    }

    private var reauthAccount: AccountRecord? {
        if case .reauth(let account) = mode { return account }
        return nil
    }

    private var isReauth: Bool { reauthAccount != nil }

    private var emailLocked: Bool {
        guard let email = reauthAccount?.email?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return !email.isEmpty
    }

    private var session: SessionStore { controller.session }

    private var credentialsError: String? {
        session.failure == .incorrectCredentials
            ? L10n.t("auth_error_incorrect_credentials", "Incorrect email or password.")
            : nil
    }

    private var generalError: String? {
        switch session.failure {
        case .passkeyOnly: L10n.t("ios_error_passkey_only", "This account signs in with a passkey. Use Continue in browser.")
        case .offline: L10n.t("ios_error_offline", "You’re offline. Check your connection and try again.")
        case .secondFactor(let result):
            result == .codeInvalid
                ? L10n.t("settings_step_up_code_invalid", "That code didn’t work. Check the time on your phone is set automatically, then try the newest code.")
                : result.displayMessage
        case .other(let text): text
        case .incorrectCredentials, nil: nil
        }
    }

    var body: some View {
        @Bindable var controller = controller
        NavigationStack(path: $controller.authPath) {
            signInContent
                .navigationDestination(for: AuthRoute.self) { route in
                    switch route {
                    case .totp:
                        TwoFactorView(sessionOverride: controller.session) {
                            if !controller.authPath.isEmpty {
                                controller.authPath[controller.authPath.count - 1] = .backupCode
                            }
                        }
                    case .backupCode:
                        BackupCodeView(
                            sessionOverride: controller.session,
                            webURLOverride: { controller.webURL($0) }
                        ) {
                            if !controller.authPath.isEmpty {
                                controller.authPath[controller.authPath.count - 1] = .totp
                            }
                        }
                    case .servers:
                        AddAccountServerPickerView(
                            controller: controller,
                            onPick: { serverId in
                                finishSignIn(selectedServerId: serverId)
                            },
                            onCancel: {
                                controller.revokeUncommittedIfNeeded(isPreview: model.isPreview)
                                dismiss()
                            }
                        )
                    }
                }
        }
        .tint(.raftTextPrimary)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(38)
        .presentationBackground(Color.raftCanvas)
        .interactiveDismissDisabled(session.busy || completing)
        .task {
            await controller.start()
            if isReauth {
                try? await Task.sleep(for: .milliseconds(350))
                if !Task.isCancelled && !session.busy {
                    passwordFocused = true
                }
            }
        }
        .onDisappear {
            controller.tearDown(isPreview: model.isPreview)
        }
        .onChange(of: controller.session.phase) { _, phase in
            switch phase {
            case .secondFactor(let prompt):
                guard !prompt.passkeyOnly else { return }
                if controller.authPath.last != .totp && controller.authPath.last != .backupCode {
                    controller.authPath = [prompt.usableMethods.contains(.totp) ? .totp : .backupCode]
                }
            case .signedIn:
                handleSignedIn()
            case .signedOut, .restoring:
                break
            }
        }
        .onChange(of: controller.authPath) { _, path in
            if path.isEmpty {
                if case .secondFactor = controller.session.phase {
                    controller.session.cancelSecondFactor()
                } else if controller.session.phase == .signedIn, !completing, !controller.committed {
                    controller.resetAbandonedSignIn(isPreview: model.isPreview)
                }
            }
        }
    }

    // MARK: Sign-in page content

    private var signInContent: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    if let account = reauthAccount {
                        reauthBanner(for: account)
                            .padding(.top, 8)
                            .padding(.bottom, 18)
                    } else {
                        Image("RaftMark")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 48, height: 44)
                            .padding(.top, 12)
                            .padding(.bottom, 20)
                            .accessibilityLabel(Text(verbatim: "Raft"))
                            .accessibilityAddTraits(.isImage)
                    }
                    form
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
                .frame(maxWidth: horizontalSizeClass == .regular ? 500 : .infinity)
                .frame(maxWidth: .infinity)
                .disabled(session.busy || completing)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)

            Color.clear
                .frame(height: emailFocused || passwordFocused ? 0 : capsuleHeight + Self.capsuleGap)
                .accessibilityHidden(true)
        }
        .background(Color.raftCanvas.ignoresSafeArea())
        .overlay(alignment: .bottom) {
            HostCapsule(environment: controller.environment, locked: isReauth) {
                showsHost = true
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { capsuleHeight = $0 }
            .padding(.horizontal, 24)
            .padding(.bottom, 8)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .disabled(session.busy || completing)
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(L10n.t("common_cancel", "Cancel")) {
                    dismiss()
                }
                .disabled(session.busy || completing)
                .accessibilityIdentifier("add-account-cancel")
            }
        }
        .raftNavigationTitle(
            isReauth
                ? L10n.t("ios_accounts_resignin_title", "Sign in again")
                : L10n.t("ios_accounts_add_title", "Add account"),
            barButtons: true
        )
        .safariSheet($safariURL)
        .sheet(isPresented: $showsHost) {
            HostSheet(
                current: controller.environment,
                saved: model.environmentStore.customAddresses,
                onSelect: { next in
                    controller.switchHost(to: next)
                }
            )
        }
        .sensoryFeedback(.error, trigger: errorHaptic)
        .onChange(of: session.failure) { _, failure in
            guard let failure else { return }
            errorHaptic += 1
            if failure == .incorrectCredentials {
                emailFocused = false
                passwordFocused = false
                AccessibilityNotification.Announcement(L10n.t("auth_error_incorrect_credentials", "Incorrect email or password.")).post()
            }
        }
        .onChange(of: email) { clearError() }
        .onChange(of: password) { clearError() }
    }

    private func reauthBanner(for account: AccountRecord) -> some View {
        let name = account.visibleName.trimmingCharacters(in: .whitespacesAndNewlines)
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 17))
                .foregroundStyle(Color.raftDanger)
                .padding(.top, 1)
                .accessibilityHidden(true)
            Group {
                if name.isEmpty {
                    Text(L10n.t("ios_accounts_resignin_banner_generic", "Your session expired. Sign in again to continue."))
                        .raftStyle(.footnote)
                } else {
                    Text.emphasized(
                        L10n.t("ios_accounts_resignin_banner", "Your session for %1$@ expired. Sign in again to continue."),
                        name,
                        base: .footnote,
                        strongFont: RaftFont.semibold,
                        strongColor: .raftTextPrimary
                    )
                }
            }
            .foregroundStyle(Color.raftTextPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .background(Color.raftDangerBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.raftRed.opacity(0.34), lineWidth: 1)
        )
        .accessibilityIdentifier("reauth-banner")
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 0) {
            if emailLocked {
                lockedEmailField
            } else {
                RaftField(
                    label: L10n.t("settings_account_email", "Email"),
                    text: $email,
                    contentType: .username,
                    keyboard: .emailAddress,
                    submitLabel: .next,
                    onSubmit: { passwordFocused = true },
                    focus: $emailFocused
                )
                .accessibilityIdentifier("add-account-email")
            }

            RaftField(
                label: L10n.t("ios_password", "Password"),
                text: $password,
                isSecure: true,
                error: credentialsError,
                contentType: .password,
                submitLabel: .go,
                onSubmit: submit,
                focus: $passwordFocused
            )
            .padding(.top, 14)
            .accessibilityIdentifier("add-account-password")

            HStack {
                Spacer()
                Button {
                    safariURL = controller.webURL("forgot-password")
                } label: {
                    Text(L10n.t("ios_forgot_password", "Forgot password?"))
                        .raftFont(.errorText)
                        .foregroundStyle(Color.raftTextSecondary)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 4)
            }
            .padding(.top, 4)

            if !isReauth {
                termsRow
                    .padding(.top, 10)
                    .padding(.horizontal, 4)
                if showsLegalError {
                    ErrorLine(text: L10n.t("auth_error_legal_acceptance_required", "Review and accept Raft’s Terms of Service and Privacy Policy to continue."))
                        .padding(.top, 8)
                }
            }

            if let generalError {
                ErrorLine(text: generalError)
                    .padding(.top, 8)
                    .accessibilityIdentifier("add-account-error")
            }

            PrimaryButton(
                title: L10n.t("auth_action_sign_in", "Sign in"),
                isLoading: session.busy || completing,
                action: submit
            )
            .padding(.top, 14)
            .accessibilityIdentifier("add-account-sign-in")

            orDivider.padding(.vertical, 14)

            SecondaryButton(
                title: L10n.t("settings_step_up_web_continue", "Continue in browser"),
                systemImage: "safari"
            ) {
                Task {
                    // Always ephemeral so Safari cookies from the active account never auto-login the wrong account.
                    await session.signInWithBrowser(using: model.webAuthenticator, ephemeral: true)
                }
            }
            .accessibilityIdentifier("add-account-browser-sign-in")

            Text(L10n.f("ios_browser_hint", "Opens %1$@ in a secure browser sheet", controller.environment.webDisplayHost))
                .raftFont(.caption)
                .foregroundStyle(Color.raftTextTertiary)
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
                .padding(.top, 8)
        }
    }

    private var lockedEmailField: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.t("settings_account_email", "Email"))
                .raftFont(.footnoteStrong)
                .foregroundStyle(Color.raftTextSecondary)
                .padding(.leading, 4)
                .padding(.bottom, 6)
                .accessibilityHidden(true)
            HStack(spacing: 8) {
                Text(verbatim: email)
                    .raftFont(.body)
                    .foregroundStyle(Color.raftTextSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Image(systemName: "lock.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.raftTextTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
            .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.raftHairline, lineWidth: 1)
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(L10n.t("settings_account_email", "Email")))
            .accessibilityValue(Text(verbatim: email))
            .accessibilityIdentifier("reauth-email-locked")
        }
    }

    private var termsRow: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                termsAccepted.toggle()
                if termsAccepted { showsLegalError = false }
            } label: {
                RaftCheckbox(isOn: termsAccepted)
                    .padding(13)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(-13)
            .padding(.top, 1)
            Text(termsText)
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextSecondary)
                .tint(Color.raftTextPrimary)
                .environment(\.openURL, OpenURLAction { url in
                    safariURL = url
                    return .handled
                })
        }
        .accessibilityElement(children: .ignore)
        .accessibilityRepresentation {
            Toggle(isOn: $termsAccepted) { Text(String(termsText.characters)) }
        }
        .accessibilityAction(named: Text(L10n.t("auth_link_terms_of_service", "Terms of Service"))) { safariURL = AppModel.termsURL }
        .accessibilityAction(named: Text(L10n.t("auth_link_privacy_policy", "Privacy Policy"))) { safariURL = AppModel.privacyURL }
        .accessibilityIdentifier("add-account-terms")
    }

    private var termsText: AttributedString {
        func link(_ text: String, _ url: URL) -> AttributedString {
            var value = AttributedString(text)
            value.link = url
            value.foregroundColor = .raftTextPrimary
            value.underlineStyle = .single
            value.font = .custom(RaftFont.semibold, size: 13, relativeTo: .footnote)
            return value
        }
        var result = AttributedString(L10n.t("auth_terms_agreement_prefix", "I agree to the "))
        result += link(L10n.t("auth_link_terms_of_service", "Terms of Service"), AppModel.termsURL)
        result += AttributedString(L10n.t("auth_terms_agreement_connector", " and ") + L10n.t("auth_terms_agreement_acknowledgement", "acknowledge the "))
        result += link(L10n.t("auth_link_privacy_policy", "Privacy Policy"), AppModel.privacyURL)
        result += AttributedString(".")
        return result
    }

    private var orDivider: some View {
        HStack(spacing: 12) {
            Rectangle().fill(Color.raftFieldRing).frame(height: 0.5)
            Text(verbatim: L10n.t("auth_social_divider_or", "or").lowercased())
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextTertiary)
            Rectangle().fill(Color.raftFieldRing).frame(height: 0.5)
        }
        .accessibilityHidden(true)
    }

    // MARK: Actions

    private func clearError() {
        if session.failure != nil { session.clearFailure() }
    }

    private func submit() {
        if !isReauth && !termsAccepted {
            showsLegalError = true
            errorHaptic += 1
            AccessibilityNotification.Announcement(L10n.t("auth_error_legal_acceptance_required", "Review and accept Raft’s Terms of Service and Privacy Policy to continue.")).post()
            return
        }
        emailFocused = false
        passwordFocused = false
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = password
        Task { await session.signIn(email: trimmedEmail, password: secret) }
    }

    private func handleSignedIn() {
        guard !completing, let stored = controller.session.session else { return }
        let existing = model.accountRegistry.account(environment: controller.environment, userId: stored.user.id)

        // Check the 5-account cap before pushing a server picker (e.g. browser re-auth returned a
        // brand-new 6th account while already at limit).
        if existing == nil && model.isAtAccountLimit {
            finishSignIn(selectedServerId: nil)
            return
        }

        // Existing account with a still-valid last server (re-auth or duplicate add): switch directly.
        if let existing,
           let lastServerId = existing.lastSelectedServerId,
           stored.servers.contains(where: { $0.id == lastServerId }) {
            finishSignIn(selectedServerId: lastServerId)
            return
        }

        // Brand-new account with multiple servers: let the person choose a server inside the sheet.
        if stored.servers.count > 1 {
            if controller.authPath.last != .servers {
                controller.authPath.append(.servers)
            }
            return
        }

        finishSignIn(selectedServerId: stored.servers.first?.id)
    }

    private func finishSignIn(selectedServerId: String?) {
        guard !completing, var stored = controller.session.session else { return }
        completing = true
        controller.committed = true
        stored.selectedServerId = selectedServerId
        let env = controller.environment
        let targetId = reauthAccount?.id
        Task {
            await model.completeAccountFlow(environment: env, session: stored, reauthTargetId: targetId)
            completing = false
            dismiss()
        }
    }
}

// MARK: In-sheet Server Picker for newly added multi-server accounts

private struct AddAccountServerPickerView: View {
    let controller: AddAccountController
    let onPick: (String) -> Void
    let onCancel: () -> Void

    private var servers: [AuthServer] {
        controller.servers.servers.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                let email = controller.session.user?.email ?? controller.session.user?.visibleName ?? ""
                Text.emphasized(
                    L10n.t("auth_server_signed_in_as", "Signed in as %1$@"),
                    email,
                    base: .preview,
                    strongFont: RaftFont.semibold,
                    strongColor: .raftTextPrimary
                )
                .foregroundStyle(Color.raftTextSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 12)

                RaftGroupCard {
                    ForEach(Array(servers.enumerated()), id: \.element.id) { index, server in
                        if index > 0 { RowDivider(inset: 61) }
                        Button {
                            onPick(server.id)
                        } label: {
                            ServerRow(server: server, selected: false)
                        }
                        .buttonStyle(RowButtonStyle())
                        .accessibilityIdentifier("add-account-server-\(index)")
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .raftNavigationTitle(L10n.t("auth_server_title_choose", "Choose server"), barButtons: true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(L10n.t("common_cancel", "Cancel")) {
                    onCancel()
                }
                .accessibilityIdentifier("add-account-server-cancel")
            }
        }
    }
}

// MARK: Fallback Account Chooser (active expired + cancel, or all remaining expired after sign-out)

struct AccountChooserView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var accounts: [AccountRecord] { model.accounts }

    var body: some View {
        let atLimit = model.isAtAccountLimit
        ScrollView {
            VStack(spacing: 0) {
                Image("RaftMark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 56, height: 51)
                    .padding(.top, 44)
                    .padding(.bottom, 16)
                    .accessibilityLabel(Text(verbatim: "Raft"))
                    .accessibilityAddTraits(.isImage)

                Text(L10n.t("ios_settings_accounts", "Accounts"))
                    .raftFont(.authTitle)
                    .foregroundStyle(Color.raftTextPrimary)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)

                if accounts.allSatisfy(\.needsReauth) {
                    Text(L10n.t("ios_accounts_resignin_banner_generic", "Your session expired. Sign in again to continue."))
                        .raftStyle(.footnote)
                        .foregroundStyle(Color.raftTextSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                        .padding(.top, 8)
                }

                HStack(spacing: 8) {
                    Text(L10n.t("ios_accounts_section_signed_in", "Signed-in accounts"))
                        .raftFont(.footnoteStrong)
                        .foregroundStyle(Color.raftTextTertiary)
                    Spacer(minLength: 8)
                    Text(verbatim: "\(accounts.count)/\(AccountLimits.maxAccounts)")
                        .font(.custom(RaftFont.monoBold, size: 11, relativeTo: .caption2))
                        .foregroundStyle(atLimit ? Color.raftDanger : Color.raftTextTertiary)
                }
                .padding(.top, 24)
                .padding(.horizontal, 30)
                .padding(.bottom, 8)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(L10n.t("ios_accounts_section_signed_in", "Signed-in accounts")))
                .accessibilityValue(Text(L10n.f("ios_accounts_quota_a11y", "%1$d of %2$d accounts", accounts.count, AccountLimits.maxAccounts)))
                .accessibilityAddTraits(.isHeader)

                RaftGroupCard {
                    ForEach(Array(accounts.enumerated()), id: \.element.id) { index, account in
                        if index > 0 { RowDivider(inset: 61) }
                        chooserRow(account)
                    }
                }

                RaftGroupCard {
                    Button {
                        model.requestAddAccount()
                    } label: {
                        HStack(spacing: 12) {
                            SettingsRowIcon(systemImage: "plus.circle", tint: atLimit ? .raftTextDisabled : .raftTextSecondary)
                            Text(L10n.t("ios_accounts_add", "Add account"))
                                .raftFont(.rowTitleMedium)
                                .foregroundStyle(atLimit ? Color.raftTextDisabled : Color.raftTextPrimary)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 50)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RowButtonStyle())
                    .disabled(model.isSwitchingAccount)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(L10n.t("ios_accounts_add", "Add account")))
                    .accessibilityValue(atLimit ? Text(L10n.f("ios_accounts_quota_a11y", "%1$d of %2$d accounts", accounts.count, AccountLimits.maxAccounts)) : Text(verbatim: ""))
                    .accessibilityHint(atLimit ? Text(L10n.t("ios_accounts_add_limit_hint_a11y", "Account limit reached")) : Text(verbatim: ""))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("chooser-add-account")
                }
                .padding(.top, 16)
            }
            .frame(maxWidth: horizontalSizeClass == .regular ? 560 : .infinity)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 32)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }

    private func chooserRow(_ account: AccountRecord) -> some View {
        let isExpired = account.needsReauth
        let ax = typeSize.isAccessibilitySize

        return HStack(alignment: ax ? .top : .center, spacing: 8) {
            Button {
                model.requestSwitchAccount(account)
            } label: {
                HStack(alignment: ax ? .top : .center, spacing: 12) {
                    AvatarView(persona: account.persona, size: .md)
                        .opacity(isExpired ? 0.68 : 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: account.visibleName)
                            .font(.custom(RaftFont.semibold, size: 16, relativeTo: .body))
                            .foregroundStyle(isExpired ? Color.raftTextSecondary : Color.raftTextPrimary)
                            .lineLimit(1)
                        if let email = account.email, !email.isEmpty {
                            Text(verbatim: email)
                                .raftFont(.footnote)
                                .foregroundStyle(Color.raftTextSecondary)
                                .lineLimit(1)
                        }
                        Text(verbatim: account.hostDisplay)
                            .font(.custom(RaftFont.mono, size: 12, relativeTo: .caption))
                            .foregroundStyle(Color.raftTextTertiary)
                            .lineLimit(1)
                        if ax && isExpired {
                            ExpiredAccountBadge()
                                .padding(.top, 4)
                        }
                    }
                    Spacer(minLength: 4)
                    if isExpired && !ax {
                        ExpiredAccountBadge()
                    }
                }
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.isSwitchingAccount)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(chooserRowAccessibilityLabel(account: account, isExpired: isExpired))
            .accessibilityHint(chooserRowAccessibilityHint(isExpired: isExpired))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: Text(L10n.f("ios_accounts_signout_a11y", "Sign out of %1$@", account.visibleName))) {
                model.requestSignOut(account: account)
            }
            .modifier(ChooserExpiredAccessibilityAction(isExpired: isExpired) {
                model.requestReauth(for: account)
            })
            .accessibilityIdentifier("chooser-account-\(account.id)")

            Menu {
                if isExpired {
                    Button {
                        model.requestReauth(for: account)
                    } label: {
                        Label(
                            L10n.t("ios_accounts_action_sign_in_again", "Sign in again"),
                            systemImage: "arrow.clockwise"
                        )
                    }
                } else {
                    Button {
                        model.requestSwitchAccount(account)
                    } label: {
                        Label(
                            L10n.t("ios_accounts_action_switch", "Switch to this account"),
                            systemImage: "arrow.left.arrow.right"
                        )
                    }
                }
                Button(role: .destructive) {
                    model.requestSignOut(account: account)
                } label: {
                    Label(
                        L10n.t("settings_account_logout", "Sign out"),
                        systemImage: "rectangle.portrait.and.arrow.right"
                    )
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(Color.raftTextSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.isSwitchingAccount)
            .accessibilityLabel(Text(L10n.f("ios_accounts_more_a11y", "More options for %1$@", account.visibleName)))
        }
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .frame(minHeight: 70)
    }

    private func chooserRowAccessibilityLabel(account: AccountRecord, isExpired: Bool) -> Text {
        let detail = account.accessibilityDetail
        if isExpired {
            return Text(L10n.f("ios_accounts_row_expired_a11y", "%1$@, %2$@, sign in again", account.visibleName, detail))
        }
        return Text(L10n.f("ios_accounts_row_a11y", "%1$@, %2$@", account.visibleName, detail))
    }

    private func chooserRowAccessibilityHint(isExpired: Bool) -> Text {
        if isExpired {
            return Text(L10n.t("ios_accounts_row_expired_hint_a11y", "Opens sign-in for this account"))
        }
        return Text(L10n.t("ios_accounts_row_switch_hint_a11y", "Switches to this account"))
    }
}

private struct ChooserExpiredAccessibilityAction: ViewModifier {
    let isExpired: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        if isExpired {
            content.accessibilityAction(named: Text(L10n.t("ios_accounts_action_sign_in_again", "Sign in again")), action)
        } else {
            content
        }
    }
}
