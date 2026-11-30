import SwiftUI
import UIKit

// MARK: Sign-in page host capsule (37a / 37f)

/// `globe · Host · value ⌃⌄` (or locked `lock.fill` during re-sign-in) at the bottom of the
/// sign-in page; opens the Host sheet when unlocked.
struct HostCapsule: View {
    let environment: RaftEnvironment
    var locked = false
    let action: () -> Void

    private var isCustom: Bool { environment.kind == .custom }
    private var value: String { isCustom ? environment.webDisplayHost : L10n.t("ios_host_official", "Official") }

    var body: some View {
        Group {
            if locked {
                capsuleLabel
                    .glassEffect(.regular, in: .capsule)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(L10n.f("ios_host_locked_a11y", "Host, %1$@, locked", value)))
            } else {
                Button(action: action) {
                    capsuleLabel
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(L10n.f("ios_host_a11y_label", "Host, %1$@", value)))
                .accessibilityHint(Text(L10n.t("ios_host_a11y_hint", "Opens host settings")))
                .accessibilityAddTraits(.isButton)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: value)
        .accessibilityIdentifier("host-capsule")
    }

    private var capsuleLabel: some View {
        HStack(spacing: 7) {
            Image(systemName: "globe")
                .font(.system(size: 16))
                .foregroundStyle(Color.raftTextSecondary)
            Text(L10n.t("ios_host_title", "Host"))
                .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                .foregroundStyle(Color.raftTextSecondary)
                .fixedSize()
            Text(verbatim: "·")
                .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                .foregroundStyle(Color.raftTextTertiary)
            Group {
                if isCustom {
                    Text(verbatim: value)
                        .font(.custom(RaftFont.monoBold, size: 14, relativeTo: .subheadline))
                } else {
                    Text(verbatim: value)
                        .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                }
            }
            .foregroundStyle(Color.raftTextPrimary)
            .lineLimit(1)
            .truncationMode(.middle)
            .id(value)
            .transition(.opacity)
            Image(systemName: locked ? "lock.fill" : "chevron.up.chevron.down")
                .font(.system(size: locked ? 12 : 13))
                .foregroundStyle(Color.raftTextTertiary)
        }
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .frame(minHeight: 34)
        .contentShape(Capsule())
    }
}

// MARK: Host sheet (37b–37e, 37g)

/// Official | Custom. Official switches back (its sign-in, if any, is still there); Custom checks
/// the addresses against the server, then saves them on this device and switches.
/// When `onSelect` is provided (Add Account modal), selecting a host notifies the modal controller
/// without disturbing the currently active account's core/session.
struct HostSheet: View {
    enum Mode: Hashable {
        case official
        case custom
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode
    @State private var web: String
    @State private var api: String
    @State private var error: HostCheckError?
    @State private var busy = false
    @State private var task: Task<Void, Never>?
    @FocusState private var webFocused: Bool
    @FocusState private var apiFocused: Bool

    private let probe: HostProbe
    private let onSelect: ((RaftEnvironment) -> Void)?

    init(
        current: RaftEnvironment,
        saved: (web: URL, api: URL)?,
        probe: HostProbe = .live,
        onSelect: ((RaftEnvironment) -> Void)? = nil
    ) {
        _mode = State(initialValue: current.kind == .custom ? .custom : .official)
        if current.kind == .custom {
            _web = State(initialValue: current.webURL.absoluteString)
            _api = State(initialValue: current.customAPIAddress.absoluteString)
        } else {
            _web = State(initialValue: saved?.web.absoluteString ?? "")
            _api = State(initialValue: saved?.api.absoluteString ?? "")
        }
        self.probe = probe
        self.onSelect = onSelect
    }

    /// Deduplicated custom hosts known on this device (saved history + any signed-in custom accounts).
    private var savedCustomHosts: [SavedCustomHost] {
        var list = model.environmentStore.savedCustomHosts
        for account in model.accounts where account.environment.kind == .custom {
            let entry = SavedCustomHost(
                webURL: account.environment.webURL,
                apiURL: account.environment.customAPIAddress,
                lastUsedAt: account.addedAt
            )
            if !list.contains(where: { $0.id == entry.id }) {
                list.append(entry)
            }
        }
        return list
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker(selection: $mode) {
                    Text(L10n.t("ios_host_official", "Official")).tag(Mode.official)
                    Text(L10n.t("ios_host_custom", "Custom")).tag(Mode.custom)
                } label: {
                    Text(L10n.t("ios_host_title", "Host"))
                }
                .pickerStyle(.segmented)
                .disabled(busy)
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 18)
                .accessibilityIdentifier("host-mode")
                switch mode {
                case .official: official
                case .custom: custom
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Color.raftCanvasWarm.ignoresSafeArea())
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomButton }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("common_cancel", "Cancel")) {
                        task?.cancel()
                        dismiss()
                    }
                    .accessibilityIdentifier("host-cancel")
                }
            }
            .raftNavigationTitle(L10n.t("ios_host_title", "Host"), barButtons: true)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(38)
        .presentationBackground(Color.raftCanvasWarm)
        .interactiveDismissDisabled(busy)
        .onAppear { focusIfFirstTime() }
        .onChange(of: mode) { _, mode in
            if mode == .custom { focusIfFirstTime() } else { webFocused = false; apiFocused = false }
        }
        .onChange(of: web) { if error?.field == .web { error = nil } }
        .onChange(of: api) { if error?.field == .api { error = nil } }
        .onDisappear { task?.cancel() }
    }

    // MARK: Official

    private var official: some View {
        RaftGroupCard {
            HStack(spacing: 12) {
                Image(systemName: "globe")
                    .font(.system(size: 22))
                    .foregroundStyle(Color.raftTextPrimary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("ios_host_official", "Official"))
                        .raftFont(.rowTitle)
                        .foregroundStyle(Color.raftTextPrimary)
                    Text(verbatim: model.environmentStore.official.webDisplayHost)
                        .font(.custom(RaftFont.mono, size: 13, relativeTo: .footnote))
                        .foregroundStyle(Color.raftTextSecondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "checkmark")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.raftTextPrimary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 64)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isSelected)
        }
        .accessibilityIdentifier("host-official-row")
    }

    // MARK: Custom

    private var custom: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !savedCustomHosts.isEmpty {
                    savedHostsCard
                        .padding(.bottom, 18)
                }
                field(.web)
                field(.api).padding(.top, 14)
                VStack(alignment: .leading, spacing: 14) {
                    Text(L10n.t("ios_host_footer", "Saved on this device only. Each account keeps its own sign-in, so switching hosts won’t sign you out."))
                    Text(L10n.t("ios_host_limits", "Email sign-in works on any host. Browser sign-in needs your host to allow returning to the app."))
                }
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)
                .padding(.horizontal, 4)
            }
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
    }

    private var savedHostsCard: some View {
        let hosts = savedCustomHosts
        return VStack(alignment: .leading, spacing: 0) {
            Text(L10n.t("ios_host_saved_section", "Saved hosts"))
                .raftFont(.footnoteStrong)
                .foregroundStyle(Color.raftTextTertiary)
                .padding(.leading, 4)
                .padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                ForEach(Array(hosts.enumerated()), id: \.element.id) { index, host in
                    if index > 0 { RowDivider(inset: 14) }
                    let selected = web == host.webURL.absoluteString && api == host.apiURL.absoluteString
                    Button {
                        webFocused = false
                        apiFocused = false
                        error = nil
                        web = host.webURL.absoluteString
                        api = host.apiURL.absoluteString
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: host.displayHost)
                                    .font(.custom(RaftFont.monoBold, size: 14, relativeTo: .subheadline))
                                    .foregroundStyle(Color.raftTextPrimary)
                                    .lineLimit(1)
                                Text(verbatim: host.apiURL.absoluteString)
                                    .font(.custom(RaftFont.mono, size: 12, relativeTo: .caption))
                                    .foregroundStyle(Color.raftTextTertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer(minLength: 8)
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(Color.raftTextPrimary)
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .frame(minHeight: 54)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RowButtonStyle())
                    .disabled(busy)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                    .accessibilityIdentifier("host-saved-\(host.displayHost)")
                }
            }
            .clipShape(.rect(cornerRadius: 16, style: .continuous))
            .raftCardSurface()
        }
    }

    @ViewBuilder private func field(_ which: HostField) -> some View {
        let isWeb = which == .web
        let message = error?.field == which ? error.map(Self.message) : nil
        VStack(alignment: .leading, spacing: 0) {
            RaftField(
                label: isWeb ? L10n.t("ios_host_web_address", "Web address") : L10n.t("ios_host_api_address", "API address"),
                text: isWeb ? $web : $api,
                placeholder: isWeb ? "https://raft.example.com" : "https://api.example.com",
                error: message,
                mono: true,
                contentType: .URL,
                keyboard: .URL,
                submitLabel: isWeb ? .next : .go,
                onSubmit: { if isWeb { apiFocused = true } else { connect() } },
                focus: isWeb ? $webFocused : $apiFocused
            )
            .disabled(busy)
            .accessibilityHint(Text(isWeb ? webHint : apiHint))
            .accessibilityIdentifier(isWeb ? "host-web-field" : "host-api-field")
            if message == nil {
                Text(isWeb ? webHint : apiHint)
                    .raftFont(.footnote)
                    .foregroundStyle(Color.raftTextTertiary)
                    .padding(.top, 6)
                    .padding(.horizontal, 4)
                    .accessibilityHidden(true)
            }
        }
    }

    private var webHint: String { L10n.t("ios_host_web_address_hint", "The address you open Raft at in a browser.") }
    private var apiHint: String { L10n.t("ios_host_api_address_hint", "Where the app sends requests. Ask whoever runs your host if you’re not sure.") }

    // MARK: Button

    private var bottomButton: some View {
        Group {
            switch mode {
            case .official:
                PrimaryButton(title: L10n.t("ios_host_done", "Done"), action: useOfficial)
                    .accessibilityIdentifier("host-done")
            case .custom:
                Button(action: connect) {
                    HStack(spacing: 10) {
                        if busy { ProgressView().tint(.raftInk) }
                        Text(busy ? L10n.t("ios_host_connecting", "Connecting…") : L10n.t("ios_host_connect", "Connect and save"))
                            .raftFont(.buttonLabel)
                    }
                    .foregroundStyle(Color.raftInk)
                    .padding(.horizontal, 20)
                    .frame(maxWidth: .infinity, minHeight: PrimaryButton.height)
                }
                .buttonStyle(GlassCapsuleButtonStyle(tint: .raftPink))
                .allowsHitTesting(!busy)
                .accessibilityAddTraits(busy ? .updatesFrequently : [])
                .accessibilityIdentifier("host-connect")
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        // 42 from the screen bottom (the safe area's 34 + 8); 12 above the keyboard.
        .padding(.bottom, webFocused || apiFocused ? 12 : 8)
    }

    // MARK: Actions

    private func focusIfFirstTime() {
        guard mode == .custom, web.isEmpty, api.isEmpty, savedCustomHosts.isEmpty else { return }
        Task {
            // After the sheet's presentation, or the keyboard does not come up.
            try? await Task.sleep(for: .milliseconds(350))
            if mode == .custom && !busy { webFocused = true }
        }
    }

    private func useOfficial() {
        let official = model.environmentStore.official
        dismiss()
        if let onSelect {
            onSelect(official)
        } else {
            Task { await model.switchHost(to: official) }
        }
    }

    private func connect() {
        guard !busy else { return }
        webFocused = false
        apiFocused = false
        error = nil
        busy = true
        let web = web
        let api = api
        task = Task {
            do {
                let environment = try await probe.check(web: web, api: api)
                guard !Task.isCancelled else { return }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                busy = false
                if let onSelect {
                    model.environmentStore.recordCustomHost(web: environment.webURL, api: environment.customAPIAddress)
                    dismiss()
                    onSelect(environment)
                } else {
                    dismiss()
                    await model.switchHost(to: environment)
                }
            } catch let problem as HostCheckError {
                busy = false
                guard !Task.isCancelled else { return }
                error = problem
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                AccessibilityNotification.Announcement(Self.message(problem)).post()
            } catch {
                busy = false
            }
        }
    }

    static func message(_ error: HostCheckError) -> String {
        switch error {
        case .empty: L10n.t("ios_host_error_empty", "Enter an address.")
        case .format: L10n.t("ios_host_error_format", "That doesn’t look like a web address. Start with https://.")
        case .unreachable: L10n.t("ios_host_error_unreachable", "Couldn’t reach that address. Check the address and your connection, then try again.")
        case .notRaft: L10n.t("ios_host_error_not_raft", "That address isn’t a Raft host. Check the API address.")
        case .insecure: L10n.t("ios_host_error_tls", "Couldn’t make a secure connection to that address.")
        }
    }
}
