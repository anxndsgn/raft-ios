import SwiftUI
import UIKit

// MARK: 06 / 07 / 08 Home

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @State private var showsSwitcher = false
    @State private var layout: HomeLayout?
    @State private var showsBanner = false
    @State private var showsSkeleton = false
    /// New message (28), from the Direct messages header (06d).
    @State private var showsNewMessage = false
    /// The search button the search page zooms out of (06e).
    @Namespace private var searchZoom
    /// Leave channel's confirmation (80f).
    @State private var leaving: HomeRow?

    private var list: ChannelListStore { workspace.channelList }
    private var extras: HomeExtrasStore { workspace.homeExtras }
    private var server: AuthServer? { model.servers.selectedServer }

    var body: some View {
        #if RAFT_PERF
        let _ = PerfMonitor.count("home")
        #endif
        let currentSections = list.phase == .loaded ? self.sections : HomeSections(pinned: [], unread: [], channels: [], directMessages: [])
        let currentSignature = Self.signature(of: currentSections)
        let currentSelfNames = self.selfNames
        // A `List(.plain)` (§19.1.1, replaces decision 13): only List rows get the system's
        // swipe actions. The cards are drawn by each row's background.
        List {
            content(sections: currentSections, selfNames: currentSelfNames)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 1)
        .animation(.easeInOut(duration: 0.2), value: list.phase)
        .animation(.snappy, value: currentSignature)
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .confirmationDialog(
            leaving.map { L10n.f("ios_home_leave_title", "Leave #%1$@?", $0.title) } ?? "",
            isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }),
            titleVisibility: .visible,
            presenting: leaving
        ) { row in
            Button(L10n.t("ios_home_leave_confirm", "Leave"), role: .destructive) {
                Task { await leave(row) }
            }
            Button(L10n.t("common_cancel", "Cancel"), role: .cancel) {}
        } message: { _ in
            Text(L10n.t("ios_home_leave_message", "You can rejoin from Browse channels anytime."))
        }
        .background {
            HomeRailItems(pagePushed: pagePushed)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .navigationTitle(Text(L10n.t("tab_home", "Home")))
        .navigationBarTitleDisplayMode(.inline)
        // Stated, not left to `.automatic`: a popped page that hides the bar (chat, thread,
        // message search) must not leave Home without it (`floatingGlassHeader`).
        .toolbarVisibility(.visible, for: .navigationBar)
        .toolbar { toolbar }
        .safeAreaInset(edge: .top, spacing: 0) {
            if showsBanner {
                StatusBanner(updatedAt: workspace.lastConnectedAt ?? list.lastLoadedAt)
                    .padding(.vertical, 4)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(showsBanner ? .easeOut(duration: 0.25) : .easeIn(duration: 0.2), value: showsBanner)
        .refreshable {
            await detachedRefresh {
                await list.refresh()
                await extras.load()
                relayout()
            }
        }
        .onAppear {
            relayout()
            MessageSearchZoom.namespace = searchZoom
            #if RAFT_PERF
            PerfMonitor.shared.prime()
            #endif
        }
        .newMessageSheet(isPresented: $showsNewMessage)
        .onChange(of: list.phase) { relayout() }
        .onChange(of: rowIdentity) { relayout(keepUnread: true) }
        .task(id: workspace.isOffline) {
            guard workspace.isOffline else {
                showsBanner = false
                return
            }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, workspace.isOffline else { return }
            showsBanner = true
            AccessibilityNotification.Announcement(L10n.t("ios_reconnecting", "Reconnecting…")).post()
        }
        .task(id: list.phase == .loading || model.isSwitchingAccount) {
            // The skeleton only after 300ms without data (§4, multi-account §5.4).
            showsSkeleton = false
            guard list.phase == .loading || model.isSwitchingAccount else { return }
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { showsSkeleton = true }
        }
        .resolvesAvatars(workspace.directory, avatarNeeds)
        .subscribesAgentActivity(workspace, watchedAgentIds)
        .task(id: unreadSignature) {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, !unreadSignature.isEmpty else { return }
            await extras.loadPreviews()
        }
    }

    // MARK: Layout snapshot

    /// Which conversations sit in Unread vs the lists, fixed while the page is on screen (§3-06).
    private func relayout(keepUnread: Bool = false) {
        guard list.phase == .loaded else { return }
        let attention = (list.channelRows + list.directMessageRows)
            .filter { $0.priority != .quiet }
            .sorted(by: HomeRow.homeOrder)
            .map(\.id)
        if keepUnread, let layout {
            let added = attention.filter { !layout.unreadIds.contains($0) }
            self.layout = HomeLayout(unreadIds: added + layout.unreadIds)
        } else {
            layout = HomeLayout(unreadIds: attention)
        }
    }

    private var rowIdentity: [String] {
        (list.channelRows + list.directMessageRows).map(\.id).sorted()
    }

    private var unreadSignature: String {
        (list.channelRows + list.directMessageRows).filter { $0.priority != .quiet }
            .map { "\($0.id):\($0.unreadCount):\($0.threadUnreadCount)" }.joined(separator: ",")
    }

    private var sections: HomeSections {
        HomeSections.make(
            channelRows: list.channelRows,
            directMessageRows: list.directMessageRows,
            directMessages: list.directMessages,
            pinnedRefs: extras.pinned,
            hiddenDmIds: extras.hiddenDmIds,
            unreadIds: layout?.unreadIds ?? []
        )
    }

    /// Which row sits in which section: rows move between them with `.snappy` (§19.1.2).
    private static func signature(of sections: HomeSections) -> [String] {
        var result: [String] = []
        result.reserveCapacity(sections.pinned.count + sections.unread.count + sections.channels.count + sections.directMessages.count)
        for row in sections.pinned { result.append("p" + row.id) }
        for row in sections.unread { result.append("u" + row.id) }
        for row in sections.channels { result.append("c" + row.id) }
        for row in sections.directMessages { result.append("d" + row.id) }
        return result
    }

    /// Most recent activity first (the lists below Unread).
    static func recent(_ lhs: HomeRow, _ rhs: HomeRow) -> Bool { HomeSections.recent(lhs, rhs) }

    // MARK: Content

    @ViewBuilder private func content(sections: HomeSections, selfNames: Set<String>) -> some View {
        if model.isSwitchingAccount && showsSkeleton {
            HomeSkeleton()
                .homePlainRow()
        } else {
            switch list.phase {
            case .idle, .loading:
                Group {
                    if showsSkeleton { HomeSkeleton() } else { Color.clear.frame(height: 1) }
                }
                .homePlainRow()
            case .failed:
                LoadErrorView(title: L10n.t("home_error_load", "Could not load Home"), top: 72) {
                    Task { await list.refresh() }
                }
                .homePlainRow()
            case .loaded:
                loaded(sections: sections, selfNames: selfNames)
            }
        }
    }

    @ViewBuilder private func loaded(sections: HomeSections, selfNames: Set<String>) -> some View {
        chips
            .homePlainRow()
        if !sections.pinned.isEmpty {
            // Pinned (§19.1.2): channels and DMs mixed, the server's order; hidden at 0.
            SectionHeader(title: L10n.t("ios_home_section_pinned", "Pinned"), count: sections.pinned.count)
                .accessibilityAddTraits(.isHeader)
                .homePlainRow()
            cardRows(sections.pinned, pinned: true, trailingRow: false, selfNames: selfNames)
        }
        if !sections.unread.isEmpty {
            SectionHeader(title: L10n.t("activity_filter_unread", "Unread"), count: sections.unread.filter { $0.priority != .quiet }.count) {
                Button {
                    markAllRead(sections.unread)
                } label: {
                    Text(L10n.t("inbox_action_mark_all_read", "Mark all read"))
                        .raftFont(.footnoteStrong)
                        .foregroundStyle(Color.raftTextSecondary)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("mark-all-read")
            }
            .homePlainRow()
            unreadCards(sections.unread)
                .homePlainRow()
        }
        // Always shown: Browse channels is its last row, even with no channel joined (06c).
        SectionHeader(title: L10n.t("home_section_channels", "Channels"), count: sections.channels.count)
            .homePlainRow()
        cardRows(sections.channels, pinned: false, trailingRow: true, selfNames: selfNames)
        Button {
            pushOnHome(.browseChannels)
        } label: {
            BrowseEntryRow()
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityHint(Text(L10n.f("ios_browse_hint", "Find and join channels in %1$@", server?.displayName ?? "")))
        .accessibilityIdentifier("home-browse-channels")
        .homeCardRow(RaftCardRowEdges(top: sections.channels.isEmpty, bottom: true), divider: !sections.channels.isEmpty)
        // Shown without rows too: it holds the New message button (06d).
        SectionHeader(title: L10n.t("home_section_direct_messages", "Direct messages"), count: sections.directMessages.isEmpty ? nil : sections.directMessages.count) {
            NewMessageButton { showsNewMessage = true }
        }
        .homePlainRow()
        cardRows(sections.directMessages, pinned: false, trailingRow: false, selfNames: selfNames)
        Color.clear.frame(height: 24)
            .homePlainRow()
    }

    /// One card's rows: the first carries the card's top corners, the last its bottom ones (unless
    /// a row follows in the same card, `trailingRow`).
    @ViewBuilder private func cardRows(_ rows: [HomeRow], pinned: Bool, trailingRow: Bool, selfNames: Set<String>) -> some View {
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
            homeRow(row, pinned: pinned, selfNames: selfNames)
                .homeCardRow(
                    RaftCardRowEdges(top: index == 0, bottom: index == rows.count - 1 && !trailingRow),
                    divider: index > 0
                )
        }
    }

    private func homeRow(_ row: HomeRow, pinned: Bool, selfNames: Set<String>) -> some View {
        let actions = HomeRowActions.make(row: row, isPinned: pinned, channel: list.channel(id: row.id))
        let draft = workspace.drafts.preview(channelId: row.id)
        return Button {
            pushOnHome(.conversation(ref(for: row)))
        } label: {
            if row.kind == .channel {
                ChannelRowView(row: row, draft: draft)
            } else {
                DMRowView(row: row, persona: persona(for: row), selfNames: selfNames, draft: draft)
            }
        }
        .buttonStyle(RowButtonStyle())
        .raftRowContextMenu { rowMenu(row, actions: actions) }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                act(row) { try await workspace.setHomeRowRead(row.id, read: actions.markRead) }
            } label: {
                if actions.markRead {
                    Label(L10n.t("ios_home_swipe_read", "Read"), systemImage: "envelope.open")
                } else {
                    Label(L10n.t("ios_home_swipe_unread", "Unread"), systemImage: "envelope.badge")
                }
            }
            .tint(.raftSwipeRead)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            // Leave is never a swipe (§19.1.4): it cannot be undone; menu + confirmation only.
            if row.kind == .directMessage {
                closeButton(row)
            } else if actions.mute || actions.unmute {
                muteButton(row, mute: actions.mute)
            }
            pinButton(row, pin: actions.pin)
        }
        .accessibilityIdentifier("home-row-\(row.title)")
    }

    private func pinButton(_ row: HomeRow, pin: Bool) -> some View {
        Button {
            act(row) { try await workspace.setHomeRowPinned(row, pinned: pin) }
        } label: {
            if pin {
                Label(L10n.t("ios_home_pin", "Pin"), systemImage: "pin")
            } else {
                Label(L10n.t("ios_home_unpin", "Unpin"), systemImage: "pin.slash")
            }
        }
        .tint(.raftSwipePin)
    }

    private func muteButton(_ row: HomeRow, mute: Bool) -> some View {
        Button {
            act(row) { try await workspace.setHomeRowMuted(row.id, muted: mute) }
        } label: {
            if mute {
                Label(L10n.t("ios_home_mute", "Mute"), systemImage: "bell.slash")
            } else {
                Label(L10n.t("ios_home_unmute", "Unmute"), systemImage: "bell")
            }
        }
        .tint(.raftSwipeMute)
    }

    private func closeButton(_ row: HomeRow) -> some View {
        Button {
            act(row) { try await workspace.closeDirectMessage(row.id) }
        } label: {
            Label(L10n.t("ios_home_swipe_close", "Close"), systemImage: "xmark.circle")
        }
        .tint(.raftSwipeClose)
    }

    /// The long-press menu (80 / 80b): system style, no preview; hidden items, never dimmed.
    @ViewBuilder private func rowMenu(_ row: HomeRow, actions: HomeRowActions) -> some View {
        Section {
            if actions.markRead {
                Button {
                    act(row) { try await workspace.setHomeRowRead(row.id, read: true) }
                } label: {
                    Label(L10n.t("ios_mark_as_read", "Mark as read"), systemImage: "envelope.open")
                }
            } else {
                Button {
                    act(row) { try await workspace.setHomeRowRead(row.id, read: false) }
                } label: {
                    Label(L10n.t("ios_mark_as_unread", "Mark as unread"), systemImage: "envelope.badge")
                }
            }
            Button {
                act(row) { try await workspace.setHomeRowPinned(row, pinned: actions.pin) }
            } label: {
                if actions.pin {
                    Label(L10n.t("ios_home_pin", "Pin"), systemImage: "pin")
                } else {
                    Label(L10n.t("ios_home_unpin", "Unpin"), systemImage: "pin.slash")
                }
            }
            if actions.mute || actions.unmute {
                Button {
                    act(row) { try await workspace.setHomeRowMuted(row.id, muted: actions.mute) }
                } label: {
                    if actions.mute {
                        Label(L10n.t("ios_home_mute", "Mute"), systemImage: "bell.slash")
                    } else {
                        Label(L10n.t("ios_home_unmute", "Unmute"), systemImage: "bell")
                    }
                }
            }
        }
        if actions.channelInfo {
            Section {
                Button {
                    pushOnHome(.channelInfo(row.id))
                } label: {
                    Label(L10n.t("ios_home_channel_info", "Channel info"), systemImage: "info.circle")
                }
            }
        }
        if actions.leave {
            Section {
                Button(role: .destructive) {
                    leaving = row
                } label: {
                    Label(L10n.t("ios_home_leave_channel", "Leave channel"), systemImage: "rectangle.portrait.and.arrow.right")
                }
            }
        }
        if actions.close {
            Section {
                Button {
                    act(row) { try await workspace.closeDirectMessage(row.id) }
                } label: {
                    Label(L10n.t("ios_home_close_conversation", "Close conversation"), systemImage: "xmark.circle")
                }
            }
        }
    }

    /// Runs a row action (already applied optimistically by the store); on failure the store has
    /// put the row back: toast + error haptic (§19.1.5).
    private func act(_ row: HomeRow, _ work: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            do {
                try await work()
            } catch {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                model.showToast(RaftToastItem(text: HomeRowFailure.message(row, error: error, readOnly: model.preferences.readOnly), kind: .failure))
            }
        }
    }

    /// Rows are Buttons, not NavigationLinks: a List draws a chevron on a link.
    private func pushOnHome(_ route: AppRoute) {
        model.setPath(model.path(for: .home) + [route], for: .home)
    }

    private func leave(_ row: HomeRow) async {
        do {
            try await workspace.leaveChannel(row.id)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            model.showToast(RaftToastItem(text: HomeRowFailure.message(row, error: error, readOnly: model.preferences.readOnly), kind: .failure))
        }
    }

    private func ref(for row: HomeRow) -> ConversationRef {
        ConversationRef(channelId: row.id, title: row.title, kind: row.conversationKind, lastReadSeq: row.maxReadSeq)
    }

    var selfNames: Set<String> {
        let user = model.session.user
        return Set([user?.displayName, user?.name].compactMap { $0 }.filter { !$0.isEmpty })
    }

    /// The people of the DM list (each DM names its peer's photo; a peer without one is looked up).
    private var avatarNeeds: AvatarNeeds {
        var needs = AvatarNeeds()
        for dm in list.directMessages where dm.peerType != "agent" {
            needs.add(type: "user", id: dm.peerId, avatarURL: dm.peerAvatarUrl)
        }
        return needs
    }

    private var watchedAgentIds: [String] {
        list.directMessages.compactMap { dm in
            dm.peerType == "agent" && !dm.peerId.isEmpty ? dm.peerId : nil
        }
    }

    private func persona(for row: HomeRow) -> Persona {
        let dm = list.directMessage(id: row.id)
        return workspace.directory.persona(type: row.peerType == "agent" ? "agent" : "user", id: dm?.peerId ?? row.id, name: row.title, avatarURL: row.avatarURL)
    }

    // MARK: Chips

    private var chips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                Button { pushOnHome(.saved) } label: {
                    HomeChip(systemImage: "bookmark", title: L10n.t("home_nav_saved", "Saved")) {
                        // No number at 0 (30b); counts move with a save or removal (13.2).
                        if let count = extras.savedCount, count > 0 {
                            Text(verbatim: String(count)).raftFont(.monoCaption).foregroundStyle(Color.raftTextTertiary)
                                .contentTransition(.numericText(value: Double(count)))
                                .animation(.smooth(duration: 0.25), value: count)
                        }
                    }
                }
                .buttonStyle(CardButtonStyle())
                .accessibilityIdentifier("chip-saved")
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 6)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    // MARK: Unread cards

    @Environment(\.dynamicTypeSize) private var typeSize

    @ViewBuilder private func unreadCards(_ unreadRows: [HomeRow]) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: 10) {
                ForEach(unreadRows) { row in unreadCard(row, fixed: false) }
            }
            .padding(.horizontal, 16)
        } else {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 10) {
                    ForEach(unreadRows) { row in unreadCard(row, fixed: true) }
                }
                .scrollTargetLayout()
                .padding(.horizontal, 16)
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .scrollClipDisabled()
        }
    }

    private func unreadCard(_ row: HomeRow, fixed: Bool) -> some View {
        Button { pushOnHome(.conversation(ref(for: row))) } label: {
            UnreadCard(row: row, persona: row.kind == .directMessage ? persona(for: row) : nil, preview: extras.previews[row.id], selfNames: selfNames, currentUserId: workspace.currentUserId, fixed: fixed, draft: workspace.drafts.preview(channelId: row.id))
        }
        .buttonStyle(CardButtonStyle())
        .contextMenu { rowMenu(row, actions: HomeRowActions.make(row: row, isPinned: false, channel: list.channel(id: row.id))) }
        .accessibilityIdentifier("unread-card-\(row.title)")
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        // Home has no visible title (§3-06); the plain title still names the back button.
        ToolbarItem(placement: .principal) {
            Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
        }
        ToolbarItem(placement: .topBarLeading) {
            // XIN 5310 / Colo 5311: no glass capsule — avatar, name and chevron sit on the bar.
            Button {
                showsSwitcher = true
            } label: {
                HStack(spacing: 0) {
                    ServerAvatar(name: server?.name ?? "R", side: 28, cornerRadius: 7)
                    Text(verbatim: server?.displayName ?? "")
                        .font(.custom(RaftFont.bold, size: 19, relativeTo: .headline))
                        .foregroundStyle(Color.raftTextPrimary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.leading, 10)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.raftTextSecondary)
                        .padding(.leading, 6)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressDimButtonStyle())
            .accessibilityLabel(Text(L10n.f("ios_switch_server_a11y", "%1$@, switch account or server", server?.displayName ?? "")))
            .accessibilityIdentifier("server-switcher")
            #if DEBUG
            .task {
                guard PreviewGallery.screen == "06b" else { return }
                try? await Task.sleep(for: .milliseconds(600))
                showsSwitcher = true
            }
            #endif
            .popover(isPresented: $showsSwitcher, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
                ServerSwitcher(isPresented: $showsSwitcher)
                    .presentationCompactAdaptation(.popover)
            }
        }
        .sharedBackgroundVisibility(.hidden)
        // Gone as soon as a page is pushed over Home, in the same update that starts the push
        // (Colo 5653): the rail swaps to the page's back button instead of keeping Search and the
        // bell over the incoming page for a frame or two. Kept for Search, whose zoom starts
        // from its button. Hidden rather than removed: a pop shows them again as it starts
        // (`HomeRailItems`).
        if #available(iOS 26.4, *) {
            HomeSearchToolbarItems(namespace: searchZoom, serverName: server?.displayName ?? "")
                .hidden(pagePushed)
            bellItem
                .hidden(pagePushed)
        } else if !pagePushed {
            HomeSearchToolbarItems(namespace: searchZoom, serverName: server?.displayName ?? "")
            bellItem
        }
    }

    /// A page other than message search is pushed over Home (Search stays: its zoom starts from
    /// its button).
    private var pagePushed: Bool {
        guard let first = model.homePath.first else { return false }
        return first != .messageSearch
    }

    @ToolbarContentBuilder private var bellItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker(selection: Binding(
                    get: { extras.notificationLevel ?? .all },
                    set: { level in
                        Task {
                            await extras.setNotificationLevel(level)
                            if let error = extras.errorMessage {
                                model.showToast(error)
                                extras.errorMessage = nil
                            }
                        }
                    }
                )) {
                    Text(L10n.t("settings_notifications_mode_all", "All new messages")).tag(NotificationLevel.all)
                    Text(L10n.t("settings_notifications_mode_mentions", "Direct messages, mentions & followed threads")).tag(NotificationLevel.mentions)
                    Text(L10n.t("member_label_muted", "Muted")).tag(NotificationLevel.none)
                } label: {
                    EmptyView()
                }
                .pickerStyle(.inline)
            } label: {
                Image(systemName: extras.notificationLevel == NotificationLevel.none ? "bell.slash" : "bell")
            }
            .accessibilityLabel(Text(L10n.t("settings_notifications_title", "Notifications")))
            .raftLargeContent(systemImage: extras.notificationLevel == NotificationLevel.none ? "bell.slash" : "bell", label: L10n.t("settings_notifications_title", "Notifications"))
            .accessibilityIdentifier("notifications-menu")
        }
    }

    // MARK: Actions

    private func markAllRead(_ unreadRows: [HomeRow]) {
        let ids = unreadRows.filter { $0.priority != .quiet }.map(\.id)
        Task { await markRead(ids) }
    }

    private func markRead(_ ids: [String]) async {
        do {
            try await workspace.markRead(channelIds: ids)
        } catch let error as MarkReadIncomplete {
            model.showToast(ids.count > 1
                ? L10n.t("inbox_mark_all_read_partial", "Some conversations couldn’t be marked as read. Try again.")
                : ErrorText.describe(error.underlying))
        } catch {
            model.showToast(ErrorText.describe(error))
        }
    }
}

struct HomeLayout: Equatable {
    var unreadIds: [String]
}

/// "Couldn’t update #design. Try again." / the DM's name (§19.1.5).
enum HomeRowFailure {
    /// In read-only mode (or a `StoreError.readOnly`) the read-only line instead: nothing was sent.
    static func message(_ row: HomeRow, error: Error? = nil, readOnly: Bool = false) -> String {
        if readOnly || (error as? StoreError) == .readOnly {
            return StoreError.readOnly.errorDescription ?? ""
        }
        return L10n.f("ios_home_row_update_failed", "Couldn’t update %1$@. Try again.", row.kind == .channel ? "#\(row.title)" : row.displayTitle)
    }
}

extension View {
    /// A Home row outside the cards (chips, headers, the Unread band): canvas, no insets, no
    /// separator, no swipes.
    func homePlainRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    /// A row of a Home card (§19.1.1): inset 16, its part of the r16 card drawn as the row's
    /// background (top corners on the first row, bottom ones on the last), a 0.5 hairline from
    /// x 58 instead of the system separator.
    func homeCardRow(_ edges: RaftCardRowEdges, divider: Bool) -> some View {
        listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(HomeCardRowBackground(edges: edges, divider: divider))
            .environment(\.raftCardRowEdges, edges)
    }
}

/// The card piece behind one Home row.
struct HomeCardRowBackground: View {
    let edges: RaftCardRowEdges
    let divider: Bool

    var body: some View {
        edges.shape
            .fill(Color.raftCard)
            .overlay(alignment: .top) {
                if divider { RowDivider(inset: 58) }
            }
            .padding(.horizontal, 16)
    }
}

// MARK: Pieces

struct HomeChip<Trailing: View>: View {
    let systemImage: String
    let title: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: systemImage)
                .font(.system(size: 18))
                .foregroundStyle(Color.raftTextSecondary)
            Text(verbatim: title)
                .raftFont(.chipLabel)
                .foregroundStyle(Color.raftTextPrimary)
                .lineLimit(1)
            trailing()
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .raftCardSurface(radius: 12)
        .accessibilityElement(children: .combine)
    }
}

/// "Draft: …" where a row or a card has its preview: the prefix in the danger colour.
struct DraftLine: View {
    let draft: DraftPreview
    let font: RaftFont

    var body: some View {
        (Text(verbatim: DraftPreview.prefix).foregroundStyle(Color.raftDanger)
            + Text(verbatim: draft.line).foregroundStyle(Color.raftTextSecondary))
            .raftFont(font)
    }
}

struct ChannelRowView: View {
    let row: HomeRow
    var draft: DraftPreview?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                // AX: the tile tops the first line; the date / stickers go under the name.
                HStack(alignment: .top, spacing: 12) {
                    ChannelTile(isPrivate: row.channelType == "private", isMuted: row.isMuted, row: true)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        name.lineLimit(3)
                        if let draft { DraftLine(draft: draft, font: .preview).lineLimit(2) }
                        trailing
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 12)
            } else if let draft {
                // Two lines, as a direct message's row.
                HStack(spacing: 12) {
                    ChannelTile(isPrivate: row.channelType == "private", isMuted: row.isMuted, row: true)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            name.lineLimit(1)
                            Spacer(minLength: 0)
                            trailing
                        }
                        DraftLine(draft: draft, font: .preview).lineLimit(1)
                    }
                }
            } else {
                HStack(spacing: 12) {
                    ChannelTile(isPrivate: row.channelType == "private", isMuted: row.isMuted, row: true)
                    name.lineLimit(1)
                    Spacer(minLength: 8)
                    trailing
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: draft == nil ? 60 : 62)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: HomeA11y.label(row, preview: draft?.spoken)))
        .accessibilityAddTraits(.isButton)
    }

    private var name: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: row.displayTitle)
                .raftFont(row.isMuted ? .rowTitleMedium : .rowTitle)
                .foregroundStyle(row.isMuted ? Color.raftTextTertiary : Color.raftTextPrimary)
            if row.isMuted {
                Image(systemName: "bell.slash")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.raftTextTertiary)
            }
        }
    }

    @ViewBuilder private var trailing: some View {
        if row.isMuted && row.unreadCount > 0 && !row.hasMention {
            MutedCount(value: row.unreadCount)
        } else if row.unreadCount > 0 || row.hasMention || row.threadUnreadCount > 0 {
            UnreadStickers(unread: row.unreadCount, mention: row.hasMention || row.threadHasMention, threadUnread: row.threadUnreadCount, muted: row.isMuted)
        } else if row.markedUnread {
            MarkedUnreadDot()
        } else if let date = row.lastActivity {
            Text(verbatim: RaftFormat.listTime(date))
                .raftFont(.monoCaption)
                .foregroundStyle(Color.raftTextTertiary)
                .lineLimit(1)
                .fixedSize()
        }
    }
}

struct DMRowView: View {
    let row: HomeRow
    let persona: Persona
    var selfNames: Set<String> = []
    var draft: DraftPreview?

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let ax = typeSize.isAccessibilitySize
        let previewText = HomeA11y.dmPreview(row, selfNames: selfNames)
        let spokenPreview = draft?.spoken ?? previewText
        HStack(alignment: ax ? .top : .center, spacing: 12) {
            AvatarView(persona: persona, size: .row, showsPresence: true, ringColor: .raftCard)
                .padding(.top, ax ? 2 : 0)
            VStack(alignment: .leading, spacing: 2) {
                if ax {
                    // AX: name on its own (wrapping), the time under it.
                    title.lineLimit(3)
                    time
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        title.lineLimit(1)
                        Spacer(minLength: 4)
                        time
                    }
                }
                HStack(spacing: 6) {
                    Group {
                        if let draft {
                            DraftLine(draft: draft, font: .preview)
                        } else {
                            Text(verbatim: previewText)
                                .raftFont(.preview)
                                .foregroundStyle(Color.raftTextTertiary)
                        }
                    }
                    .lineLimit(ax ? 2 : 1)
                    Spacer(minLength: 0)
                    UnreadStickers(unread: row.unreadCount, mention: row.hasMention, threadUnread: row.threadUnreadCount, muted: row.isMuted)
                    if row.markedUnread { MarkedUnreadDot() }
                }
            }
        }
        .padding(.vertical, ax ? 12 : 0)
        .padding(.horizontal, 14)
        .frame(minHeight: 62)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: HomeA11y.label(row, preview: spokenPreview, presence: persona.presence)))
        .accessibilityAddTraits(.isButton)
    }

    private var title: some View {
        Text(verbatim: row.displayTitle)
            .raftFont(.rowTitle)
            .foregroundStyle(Color.raftTextPrimary)
    }

    @ViewBuilder private var time: some View {
        if let date = row.lastActivity {
            Text(verbatim: RaftFormat.listTime(date))
                .raftFont(.monoCaption)
                .foregroundStyle(Color.raftTextTertiary)
                .lineLimit(1)
                .fixedSize()
        }
    }
}

struct UnreadCard: View {
    let row: HomeRow
    let persona: Persona?
    let preview: HomeExtrasStore.UnreadPreview?
    var selfNames: Set<String>
    var currentUserId: String
    var fixed: Bool
    var draft: DraftPreview?

    var body: some View {
        let renderedPreview = preview?.threadTitle.map { PlainText.preview($0) }
        let renderedBody = preview?.threadTitle == nil
            ? PlainText.preview(preview?.text ?? (row.kind == .directMessage ? row.preview : nil))
            : ""
        let a11yPreview: String = {
            if let draft { return draft.spoken }
            if let renderedPreview {
                return L10n.f("ios_thread_reply_preview", "%1$@ replied in “%2$@”", preview?.sender ?? "", renderedPreview)
            }
            let sender = preview?.sender ?? row.previewSender
            if let sender, !sender.isEmpty, row.kind == .channel { return L10n.senderPrefix(sender) + renderedBody }
            return renderedBody
        }()
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                if let persona {
                    AvatarView(persona: persona, size: .sm, showsPresence: true, ringColor: .raftCard)
                } else {
                    ChannelTile(isPrivate: row.channelType == "private", isMuted: false)
                }
                Spacer(minLength: 4)
                UnreadStickers(unread: row.unreadCount, mention: row.hasMention || row.threadHasMention, threadUnread: row.threadUnreadCount, muted: false)
            }
            .frame(height: 27)
            .padding(.bottom, 8)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                // The tile already shows the "#" (Colo review: no prefix on card titles).
                Text(verbatim: row.displayTitle)
                    .raftFont(.author)
                    .foregroundStyle(Color.raftTextPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let date = row.lastActivity {
                    Text(verbatim: RaftFormat.listTime(date))
                        .raftFont(.monoSmall)
                        .foregroundStyle(Color.raftTextTertiary)
                        .fixedSize()
                }
            }
            Group {
                if let draft {
                    DraftLine(draft: draft, font: .footnote)
                } else {
                    previewText(threadPreview: renderedPreview, bodyPreview: renderedBody)
                }
            }
            .lineLimit(3)
            .padding(.top, 3)
            if fixed { Spacer(minLength: 0) }
        }
        .padding(12)
        .frame(width: fixed ? 166 : nil, height: fixed ? 132 : nil, alignment: .topLeading)
        .frame(maxWidth: fixed ? nil : .infinity, alignment: .leading)
        .raftCardSurface(radius: 16)
        .contentShape(.rect(cornerRadius: 16))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: HomeA11y.label(row, preview: a11yPreview)))
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private func previewText(threadPreview: String?, bodyPreview: String) -> some View {
        if let threadPreview {
            let format = L10n.t("ios_thread_reply_preview", "%1$@ replied in “%2$@”")
            let parts = format.components(separatedBy: "%1$@")
            let rest = (parts.count > 1 ? parts[1] : "").replacingOccurrences(of: "%2$@", with: threadPreview)
            (Text(verbatim: parts.first ?? "")
                + Text(verbatim: preview?.sender ?? "").font(.custom(RaftFont.semibold, size: 13, relativeTo: .footnote)).foregroundStyle(Color.raftTextPrimary)
                + Text(verbatim: rest))
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextSecondary)
        } else {
            let sender = preview?.sender ?? row.previewSender
            let mine = sender.map { selfNames.contains($0) } ?? false
            let prefix: String? = mine ? L10n.t("activity_list_self_sender", "You") : (row.kind == .channel ? sender : nil)
            (prefix.map { Text(verbatim: L10n.senderPrefix($0)).font(.custom(RaftFont.semibold, size: 13, relativeTo: .footnote)).foregroundStyle(Color.raftTextPrimary) } ?? Text(verbatim: ""))
                + Text(verbatim: bodyPreview).raftStyle(.footnote).foregroundStyle(Color.raftTextSecondary)
        }
    }
}

enum HomeA11y {
    static func dmPreview(_ row: HomeRow, selfNames: Set<String>) -> String {
        let text = PlainText.preview(row.preview)
        if let sender = row.previewSender, selfNames.contains(sender) {
            return L10n.senderPrefix(L10n.t("activity_list_self_sender", "You")) + text
        }
        return text
    }

    static func label(_ row: HomeRow, preview: String? = nil, presence: Presence? = nil) -> String {
        var parts = [row.displayTitle]
        if row.peerType == "agent" {
            parts.append(L10n.t("member_label_agent", "Agent"))
            if let presence { parts.append(presence.label) }
        }
        if row.isMuted { parts.append(L10n.t("member_label_muted", "Muted")) }
        if row.unreadCount > 0 { parts.append(L10n.f("ios_unread_count_a11y", "%1$d unread", row.unreadCount)) }
        if row.hasMention || row.threadHasMention { parts.append(L10n.t("ios_mentions_you_a11y", "mentions you")) }
        if row.markedUnread { parts.append(L10n.t("ios_home_unread_dot_a11y", "Unread")) }
        if row.threadUnreadCount > 0 { parts.append(L10n.f("ios_thread_unread_a11y", "%1$d thread replies", row.threadUnreadCount)) }
        var label = parts.joined(separator: ", ")
        if let preview, !preview.isEmpty { label += ". \(preview)" }
        if let date = row.lastActivity { label += ". \(RaftFormat.listTime(date))" }
        return label
    }
}

/// Marked unread with no count (§19.1.5): an 8pt pink dot where the sticker sits.
struct MarkedUnreadDot: View {
    var body: some View {
        Circle()
            .fill(Color.raftPink)
            .frame(width: 8, height: 8)
            .dieCut(radius: 4)
            .accessibilityHidden(true)
    }
}

// MARK: 07 Skeleton

struct HomeSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                ForEach([64, 120, 52], id: \.self) { width in
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.raftCard)
                        .frame(width: CGFloat(width) + 24, height: 40)
                        .overlay(SkeletonBlock(width: CGFloat(width), height: 12))
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            SkeletonBlock(width: 70, height: 12).padding(.leading, 20).padding(.top, 26).padding(.bottom, 10)
            // The card row is wider than the screen; host it in an overlay so it
            // cannot widen (and re-centre) the whole skeleton.
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: 132)
                .overlay(alignment: .leading) {
                    HStack(spacing: 10) {
                        ForEach(0..<3, id: \.self) { _ in
                            VStack(alignment: .leading, spacing: 8) {
                                SkeletonBlock(width: 27, height: 27)
                                SkeletonBlock(width: 90, height: 14)
                                SkeletonBlock(width: 130, height: 10)
                                SkeletonBlock(width: 110, height: 10)
                            }
                            .padding(12)
                            .frame(width: 166, height: 132, alignment: .topLeading)
                            .background(Color.raftCard, in: .rect(cornerRadius: 16, style: .continuous))
                        }
                    }
                    .fixedSize()
                    .padding(.leading, 16)
                }
                .clipped()
            SkeletonBlock(width: 80, height: 12).padding(.leading, 20).padding(.top, 26).padding(.bottom, 10)
            RaftGroupCard {
                ForEach(Array([90, 70, 110, 84].enumerated()), id: \.offset) { index, width in
                    if index > 0 { RowDivider(inset: 58) }
                    HStack(spacing: 12) {
                        SkeletonBlock(width: 32, height: 32)
                        SkeletonBlock(width: CGFloat(width), height: 14)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 60)
                }
            }
            SkeletonBlock(width: 110, height: 12).padding(.leading, 20).padding(.top, 26).padding(.bottom, 10)
            RaftGroupCard {
                ForEach(Array([60, 90, 70, 80].enumerated()), id: \.offset) { index, width in
                    if index > 0 { RowDivider(inset: 58) }
                    HStack(spacing: 12) {
                        SkeletonBlock(width: 32, height: 32)
                        VStack(alignment: .leading, spacing: 8) {
                            SkeletonBlock(width: CGFloat(width), height: 14)
                            SkeletonBlock(width: CGFloat(width + 90), height: 10)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 62)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(L10n.t("ios_loading", "Loading")))
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier("home-skeleton")
    }
}

/// The bare server switcher dims as a whole while pressed (Colo 5311).
private struct PressDimButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// Search and the bell on Home's trailing bar items, hidden while a page (other than message
/// search) is pushed over Home.
///
/// Hidden in the update that starts the push (Colo 5653): the rail swaps to the page's back
/// button instead of keeping them over the incoming page for a frame or two. Shown again as soon
/// as a pop to Home starts (back button or swipe), so they come in with the transition. Done on
/// the bar items themselves: SwiftUI applies a toolbar change to a page coming back on screen
/// only once the pop has finished, so items removed from `.toolbar` came back about 0.4s after
/// the pop (Duo folded, the trailing rail).
private struct HomeRailItems: UIViewControllerRepresentable {
    let pagePushed: Bool

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.update(pagePushed: pagePushed) }

    final class Controller: UIViewController {
        private var pagePushed = false

        /// In the SwiftUI update that adds the page to the path, before the push starts. Only
        /// on the change: an update during the pop (the path still holds the page) leaves the
        /// items as the pop has set them.
        func update(pagePushed: Bool) {
            guard pagePushed != self.pagePushed else { return }
            self.pagePushed = pagePushed
            if pagePushed { setHidden(true) }
        }

        override func loadView() {
            let view = UIView()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
            self.view = view
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            setHidden(false)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            // A cancelled swipe back: the page stays on top.
            if pagePushed { setHidden(true) }
        }

        /// Home's own controller in the stack (SwiftUI's hosting controller).
        private var page: UIViewController? {
            var controller: UIViewController? = self
            while let current = controller {
                if current.parent is UINavigationController { return current }
                controller = current.parent
            }
            return nil
        }

        private func setHidden(_ hidden: Bool) {
            guard let item = page?.navigationItem else { return }
            let items = (item.rightBarButtonItems ?? []) + item.trailingItemGroups.flatMap(\.barButtonItems)
            for barItem in items where barItem.isHidden != hidden {
                barItem.isHidden = hidden
            }
        }
    }
}
