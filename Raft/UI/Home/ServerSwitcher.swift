import SwiftUI
import UIKit

// MARK: Shared account UI helpers

extension AccountRecord {
    var persona: Persona {
        .human(id: userId, name: visibleName, avatarURL: avatarUrl, relativeTo: environment.apiBaseURL)
    }

    /// Secondary VoiceOver detail (`email, host` or just `host` when email is absent or already
    /// used as `visibleName`), avoiding duplicate spoken email addresses.
    var accessibilityDetail: String {
        let trimmedName = visibleName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let trimmedEmail = email?.trimmingCharacters(in: .whitespacesAndNewlines)
        let includeEmail: String? = {
            guard let trimmedEmail, !trimmedEmail.isEmpty else { return nil }
            return trimmedEmail.lowercased() == trimmedName ? nil : trimmedEmail
        }()
        return [includeEmail, hostDisplay].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// Compact danger pill (`exclamationmark.circle.fill` + "Sign in again") for expired accounts.
struct ExpiredAccountBadge: View {
    var compact = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: compact ? 11 : 12))
                .accessibilityHidden(true)
            Text(L10n.t("ios_accounts_status_expired", "Sign in again"))
                .font(.custom(RaftFont.semibold, size: compact ? 11 : 12, relativeTo: .caption))
                .lineLimit(1)
        }
        .foregroundStyle(Color.raftDanger)
        .padding(.vertical, compact ? 3 : 4)
        .padding(.horizontal, compact ? 7 : 8)
        .background(Color.raftDangerBg, in: Capsule())
        .fixedSize()
    }
}

// MARK: 06b Account & Server switcher

/// The popover under Home's server header (and Settings' Server row): signed-in accounts on top,
/// then the active account's servers and "Switch or create server" (05).
struct ServerSwitcher: View {
    @Binding var isPresented: Bool
    /// "Switch or create server": pushes the server list on the current tab.
    var onShowAll: (() -> Void)?
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var selectionTick = 0

    private var accounts: [AccountRecord] { model.accounts }

    private var servers: [AuthServer] {
        model.servers.servers.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var maxPopoverHeight: CGFloat {
        let windowScenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = windowScenes.first { $0.activationState == .foregroundActive } ?? windowScenes.first
        let height = activeScene?.keyWindow?.bounds.height
            ?? activeScene?.windows.first(where: \.isKeyWindow)?.bounds.height
            ?? activeScene?.screen.bounds.height
            ?? 844
        return min(552, height * 0.72)
    }

    /// Dismisses the popover first and runs `action` once UIKit finishes tearing down the popover,
    /// so RootView sheets/alerts are never silently dropped by a concurrent popover dismissal.
    private func dismissAndPresent(_ action: @escaping @MainActor () -> Void) {
        isPresented = false
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            action()
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if !accounts.isEmpty {
                    accountsSection
                    Rectangle()
                        .fill(Color.raftHairline)
                        .frame(height: 0.5)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                }
                serversSection
            }
            .padding(8)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 330)
        .frame(maxHeight: maxPopoverHeight)
        .fixedSize(horizontal: false, vertical: true)
        .sensoryFeedback(.selection, trigger: selectionTick)
    }

    // MARK: Accounts section

    private var accountsSection: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(L10n.t("ios_switcher_section_accounts", "Accounts"))
                    .font(.custom(RaftFont.semibold, size: 12, relativeTo: .caption))
                    .foregroundStyle(Color.raftTextTertiary)
                Spacer(minLength: 8)
                Text(verbatim: "\(accounts.count)/\(AccountLimits.maxAccounts)")
                    .font(.custom(RaftFont.monoBold, size: 11, relativeTo: .caption2))
                    .foregroundStyle(model.isAtAccountLimit ? Color.raftDanger : Color.raftTextTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.top, 4)
            .padding(.bottom, 6)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(L10n.t("ios_switcher_section_accounts", "Accounts")))
            .accessibilityValue(Text(L10n.f("ios_accounts_quota_a11y", "%1$d of %2$d accounts", accounts.count, AccountLimits.maxAccounts)))
            .accessibilityAddTraits(.isHeader)

            ForEach(accounts) { account in
                Button {
                    let isCurrent = account.id == model.activeAccountId && !account.needsReauth
                    if isCurrent {
                        isPresented = false
                    } else if account.needsReauth || model.hasUnsentDrafts {
                        selectionTick += 1
                        dismissAndPresent { model.requestSwitchAccount(account) }
                    } else {
                        isPresented = false
                        selectionTick += 1
                        model.requestSwitchAccount(account)
                    }
                } label: {
                    accountRow(account)
                }
                .buttonStyle(SwitcherRowStyle(radius: 18))
                .accessibilityIdentifier("switcher-account-\(account.id)")
            }

            addAccountRow
        }
    }

    private func accountRow(_ account: AccountRecord) -> some View {
        let isCurrent = account.id == model.activeAccountId && !account.needsReauth
        let isExpired = account.needsReauth
        let disambiguated = model.accountRegistry.needsEmailDisambiguation(for: account)
        let subtitle = model.accountRegistry.switcherSubtitle(for: account)
        let ax = typeSize.isAccessibilitySize

        return HStack(alignment: ax ? .top : .center, spacing: 12) {
            AvatarView(persona: account.persona, size: .md)
                .opacity(isExpired ? 0.68 : 1)
                .padding(.top, ax ? 2 : 0)

            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: account.visibleName)
                    .font(.custom(RaftFont.semibold, size: 16, relativeTo: .body))
                    .foregroundStyle(isExpired ? Color.raftTextSecondary : Color.raftTextPrimary)
                    .lineLimit(1)
                Text(verbatim: subtitle)
                    .font(.custom(RaftFont.mono, size: 12, relativeTo: .caption))
                    .foregroundStyle(Color.raftTextTertiary)
                    .lineLimit(1)
                    .truncationMode(disambiguated ? .middle : .tail)
                if ax && isExpired {
                    ExpiredAccountBadge()
                        .padding(.top, 4)
                }
            }

            Spacer(minLength: 8)

            if isCurrent {
                Image(systemName: "checkmark")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.raftTextPrimary)
                    .padding(.trailing, 6)
                    .accessibilityHidden(true)
            } else if isExpired && !ax {
                ExpiredAccountBadge()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(minHeight: 54)
        .background {
            if isCurrent {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.raftHighlight)
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.raftHighlightStroke, lineWidth: 1))
            }
        }
        .contentShape(.rect(cornerRadius: 18))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accountAccessibilityLabel(account: account, subtitle: subtitle, isCurrent: isCurrent, isExpired: isExpired))
        .accessibilityHint(accountAccessibilityHint(isCurrent: isCurrent, isExpired: isExpired))
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
    }

    private func accountAccessibilityLabel(account: AccountRecord, subtitle: String, isCurrent: Bool, isExpired: Bool) -> Text {
        if isCurrent {
            return Text(L10n.f("ios_accounts_row_current_a11y", "%1$@, %2$@, current account", account.visibleName, subtitle))
        }
        if isExpired {
            return Text(L10n.f("ios_accounts_row_expired_a11y", "%1$@, %2$@, sign in again", account.visibleName, subtitle))
        }
        return Text(L10n.f("ios_accounts_row_a11y", "%1$@, %2$@", account.visibleName, subtitle))
    }

    private func accountAccessibilityHint(isCurrent: Bool, isExpired: Bool) -> Text {
        if isCurrent { return Text(verbatim: "") }
        if isExpired {
            return Text(L10n.t("ios_accounts_row_expired_hint_a11y", "Opens sign-in for this account"))
        }
        return Text(L10n.t("ios_accounts_row_switch_hint_a11y", "Switches to this account"))
    }

    private var addAccountRow: some View {
        let atLimit = model.isAtAccountLimit
        return Button {
            dismissAndPresent { model.requestAddAccount() }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "plus")
                    .font(.system(size: 20))
                    .foregroundStyle(atLimit ? Color.raftTextDisabled : Color.raftTextSecondary)
                    .frame(width: 35)
                Text(L10n.t("ios_accounts_add", "Add account"))
                    .raftFont(.rowTitleMedium)
                    .foregroundStyle(atLimit ? Color.raftTextDisabled : Color.raftTextPrimary)
                Spacer(minLength: 8)
                if atLimit {
                    Text(verbatim: "\(accounts.count)/\(AccountLimits.maxAccounts)")
                        .font(.custom(RaftFont.mono, size: 12, relativeTo: .caption))
                        .foregroundStyle(Color.raftTextTertiary)
                        .padding(.trailing, 4)
                }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(SwitcherRowStyle(radius: 16))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(L10n.t("ios_accounts_add", "Add account")))
        .accessibilityValue(atLimit ? Text(L10n.f("ios_accounts_quota_a11y", "%1$d of %2$d accounts", accounts.count, AccountLimits.maxAccounts)) : Text(verbatim: ""))
        .accessibilityHint(atLimit ? Text(L10n.t("ios_accounts_add_limit_hint_a11y", "Account limit reached")) : Text(verbatim: ""))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("switcher-add-account")
    }

    // MARK: Servers section

    private var serversSection: some View {
        VStack(spacing: 0) {
            if !accounts.isEmpty {
                HStack {
                    Text(L10n.t("ios_switcher_section_servers", "Servers"))
                        .font(.custom(RaftFont.semibold, size: 12, relativeTo: .caption))
                        .foregroundStyle(Color.raftTextTertiary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.top, 2)
                .padding(.bottom, 6)
                .accessibilityAddTraits(.isHeader)
            }

            ForEach(servers) { server in
                Button {
                    selectionTick += 1
                    isPresented = false
                    Task { await model.selectServer(server.id) }
                } label: {
                    serverRow(server)
                }
                .buttonStyle(SwitcherRowStyle(radius: 18))
                .accessibilityIdentifier("switcher-server-\(server.name)")
            }

            Rectangle()
                .fill(Color.raftHairline)
                .frame(height: 0.5)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)

            Button {
                isPresented = false
                if let onShowAll {
                    onShowAll()
                } else {
                    model.push(.servers)
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "plus")
                        .font(.system(size: 20))
                        .foregroundStyle(Color.raftTextSecondary)
                        .frame(width: 35)
                    Text(L10n.t("home_server_switcher_switch_or_create", "Switch or create server"))
                        .raftFont(.rowTitleMedium)
                        .foregroundStyle(Color.raftTextPrimary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 46)
                .contentShape(Rectangle())
            }
            .buttonStyle(SwitcherRowStyle(radius: 16))
            .accessibilityIdentifier("switcher-all-servers")
        }
    }

    private func serverRow(_ server: AuthServer) -> some View {
        let selected = server.id == model.servers.selectedServerId
        return HStack(spacing: 12) {
            ServerAvatar(name: server.name, side: 35)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: server.displayName)
                    .font(.custom(RaftFont.semibold, size: 16, relativeTo: .body))
                    .foregroundStyle(Color.raftTextPrimary)
                    .lineLimit(1)
                if let slug = server.slug, !slug.isEmpty {
                    Text(verbatim: "/\(slug)")
                        .raftFont(.monoCaption)
                        .foregroundStyle(Color.raftTextTertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if selected {
                // Colo 5309: a plain system-menu checkmark, 16pt from the row's right edge.
                Image(systemName: "checkmark")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.raftTextPrimary)
                    .padding(.trailing, 6)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 56)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.raftHighlight)
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.raftHighlightStroke, lineWidth: 1))
            }
        }
        .contentShape(.rect(cornerRadius: 18))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: server.displayName))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Pressed switcher rows tint like list rows, inside their rounded shape.
private struct SwitcherRowStyle: ButtonStyle {
    let radius: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(configuration.isPressed ? Color.raftTextPrimary.opacity(0.06) : Color.clear)
            )
    }
}
