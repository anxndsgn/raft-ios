import SwiftUI

// MARK: Settings › Accounts

struct AccountsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var accounts: [AccountRecord] { model.accounts }

    var body: some View {
        ZStack {
            Color.raftCanvasWarm.ignoresSafeArea()
            List {
                signedInHeader
                    .homePlainRow()

                ForEach(Array(accounts.enumerated()), id: \.element.id) { index, account in
                    let edges = RaftCardRowEdges(top: index == 0, bottom: index == accounts.count - 1)
                    accountRow(account)
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(AccountCardRowBackground(edges: edges, divider: index > 0))
                        .environment(\.raftCardRowEdges, edges)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                model.requestSignOut(account: account)
                            } label: {
                                Label(
                                    L10n.t("settings_account_logout", "Sign out"),
                                    systemImage: "rectangle.portrait.and.arrow.right"
                                )
                            }
                            .tint(Color.raftSwipeRemove)
                            .accessibilityLabel(Text(L10n.f("ios_accounts_signout_a11y", "Sign out of %1$@", account.visibleName)))
                        }
                }

                addAccountSection
                    .homePlainRow()
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 1)
            .animation(.snappy, value: accounts.map(\.id))
            .frame(maxWidth: horizontalSizeClass == .regular ? 560 : .infinity)
        }
        .raftNavigationTitle(L10n.t("ios_settings_accounts", "Accounts"))
    }

    // MARK: Section 1: Signed-in accounts

    private var signedInHeader: some View {
        HStack(spacing: 8) {
            Text(L10n.t("ios_accounts_section_signed_in", "Signed-in accounts"))
                .raftFont(.footnoteStrong)
                .foregroundStyle(Color.raftTextTertiary)
            Spacer(minLength: 8)
            Text(verbatim: "\(accounts.count)/\(AccountLimits.maxAccounts)")
                .font(.custom(RaftFont.monoBold, size: 11, relativeTo: .caption2))
                .foregroundStyle(model.isAtAccountLimit ? Color.raftDanger : Color.raftTextTertiary)
        }
        .padding(.top, 14)
        .padding(.horizontal, 30)
        .padding(.bottom, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(L10n.t("ios_accounts_section_signed_in", "Signed-in accounts")))
        .accessibilityValue(Text(L10n.f("ios_accounts_quota_a11y", "%1$d of %2$d accounts", accounts.count, AccountLimits.maxAccounts)))
        .accessibilityAddTraits(.isHeader)
    }

    private func accountRow(_ account: AccountRecord) -> some View {
        let isCurrent = account.id == model.activeAccountId && !account.needsReauth
        let isExpired = account.needsReauth
        let ax = typeSize.isAccessibilitySize

        return HStack(alignment: ax ? .top : .center, spacing: 8) {
            Button {
                if !isCurrent {
                    model.requestSwitchAccount(account)
                }
            } label: {
                HStack(alignment: ax ? .top : .center, spacing: 12) {
                    AvatarView(persona: account.persona, size: .md)
                        .opacity(isExpired ? 0.68 : 1)
                        .padding(.top, ax ? 2 : 0)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(verbatim: account.visibleName)
                                .font(.custom(RaftFont.semibold, size: 16, relativeTo: .body))
                                .foregroundStyle(isExpired ? Color.raftTextSecondary : Color.raftTextPrimary)
                                .lineLimit(1)
                            if isCurrent {
                                CurrentAccountBadge()
                            }
                        }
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
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(rowAccessibilityLabel(account: account, isCurrent: isCurrent, isExpired: isExpired))
            .accessibilityHint(rowAccessibilityHint(isCurrent: isCurrent, isExpired: isExpired))
            .accessibilityAddTraits(isCurrent ? .isSelected : .isButton)
            .accessibilityAction(named: Text(L10n.f("ios_accounts_signout_a11y", "Sign out of %1$@", account.visibleName))) {
                model.requestSignOut(account: account)
            }
            .modifier(ExpiredAccessibilityAction(isExpired: isExpired) {
                model.requestReauth(for: account)
            })
            .accessibilityIdentifier("accounts-row-\(account.id)")

            Menu {
                if isCurrent {
                    Button(role: .destructive) {
                        model.requestSignOut(account: account)
                    } label: {
                        Label(
                            L10n.t("settings_account_logout", "Sign out"),
                            systemImage: "rectangle.portrait.and.arrow.right"
                        )
                    }
                } else if isExpired {
                    Button {
                        model.requestReauth(for: account)
                    } label: {
                        Label(
                            L10n.t("ios_accounts_action_sign_in_again", "Sign in again"),
                            systemImage: "arrow.clockwise"
                        )
                    }
                    Button(role: .destructive) {
                        model.requestSignOut(account: account)
                    } label: {
                        Label(
                            L10n.t("settings_account_logout", "Sign out"),
                            systemImage: "rectangle.portrait.and.arrow.right"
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
                    Button(role: .destructive) {
                        model.requestSignOut(account: account)
                    } label: {
                        Label(
                            L10n.t("settings_account_logout", "Sign out"),
                            systemImage: "rectangle.portrait.and.arrow.right"
                        )
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(Color.raftTextSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(L10n.f("ios_accounts_more_a11y", "More options for %1$@", account.visibleName)))
            .accessibilityIdentifier("accounts-more-\(account.id)")
        }
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .frame(minHeight: 70)
    }

    private func rowAccessibilityLabel(account: AccountRecord, isCurrent: Bool, isExpired: Bool) -> Text {
        let detail = account.accessibilityDetail
        if isCurrent {
            return Text(L10n.f("ios_accounts_row_current_a11y", "%1$@, %2$@, current account", account.visibleName, detail))
        }
        if isExpired {
            return Text(L10n.f("ios_accounts_row_expired_a11y", "%1$@, %2$@, sign in again", account.visibleName, detail))
        }
        return Text(L10n.f("ios_accounts_row_a11y", "%1$@, %2$@", account.visibleName, detail))
    }

    private func rowAccessibilityHint(isCurrent: Bool, isExpired: Bool) -> Text {
        if isCurrent { return Text(verbatim: "") }
        if isExpired {
            return Text(L10n.t("ios_accounts_row_expired_hint_a11y", "Opens sign-in for this account"))
        }
        return Text(L10n.t("ios_accounts_row_switch_hint_a11y", "Switches to this account"))
    }

    // MARK: Section 2: Add account + quota footer

    private var addAccountSection: some View {
        let atLimit = model.isAtAccountLimit
        return VStack(alignment: .leading, spacing: 0) {
            RaftGroupCard {
                Button {
                    model.requestAddAccount()
                } label: {
                    HStack(spacing: 12) {
                        SettingsRowIcon(systemImage: "plus.circle", tint: atLimit ? .raftTextDisabled : .raftTextSecondary)
                        Text(L10n.t("ios_accounts_add", "Add account"))
                            .raftFont(.rowTitleMedium)
                            .foregroundStyle(atLimit ? Color.raftTextDisabled : Color.raftTextPrimary)
                            .padding(.vertical, 4)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 50)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RowButtonStyle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(L10n.t("ios_accounts_add", "Add account")))
                .accessibilityValue(atLimit ? Text(L10n.f("ios_accounts_quota_a11y", "%1$d of %2$d accounts", accounts.count, AccountLimits.maxAccounts)) : Text(verbatim: ""))
                .accessibilityHint(atLimit ? Text(L10n.t("ios_accounts_add_limit_hint_a11y", "Account limit reached")) : Text(verbatim: ""))
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("accounts-add-account")
            }
            .padding(.top, 16)

            Group {
                if atLimit {
                    Text(L10n.f("ios_accounts_limit_reached_inline", "You’ve reached the %1$d-account limit. Sign out of one to add another.", AccountLimits.maxAccounts))
                        .foregroundStyle(Color.raftTextSecondary)
                } else {
                    Text(L10n.f("ios_accounts_limit_footer", "Up to %1$d accounts can be signed in on this device.", AccountLimits.maxAccounts))
                        .foregroundStyle(Color.raftTextTertiary)
                }
            }
            .raftFont(.footnote)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10)
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
    }
}

/// Sticker badge for the currently active account (`Current` / `当前`).
struct CurrentAccountBadge: View {
    var body: some View {
        Text(L10n.t("ios_accounts_current_badge", "Current"))
            .font(.custom(RaftFont.semibold, size: 11, relativeTo: .caption2))
            .foregroundStyle(Color.raftTextPrimary)
            .padding(.horizontal, 6)
            .frame(minHeight: 19)
            .background(Color.raftHighlight, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.raftHighlightStroke, lineWidth: 1)
            )
            .fixedSize()
    }
}

private struct AccountCardRowBackground: View {
    let edges: RaftCardRowEdges
    let divider: Bool

    var body: some View {
        edges.shape
            .fill(Color.raftCard)
            .overlay(alignment: .top) {
                if divider { RowDivider(inset: 61) }
            }
            .padding(.horizontal, 16)
    }
}

private struct ExpiredAccessibilityAction: ViewModifier {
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
