import SwiftUI
import UIKit

/// Artifacts Home screen (§17.2, §17.9, §17.10).
struct ArtifactsHomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @FocusState private var searchFocused: Bool
    @State private var containerWidth: CGFloat = 390
    @State private var showsConversationPicker = false
    @State private var showsAuthorPicker = false

    private var store: ArtifactsHomeStore { workspace.artifactsHome }
    private var flags: ArtifactFeatureFlagStore { workspace.artifactFlags }
    private var images: ArtifactImageStore { workspace.artifactImages }
    private var serverName: String? { model.servers.selectedServer?.displayName }
    private var isDisabled: Bool {
        store.phase == .disabled || (flags.isEvaluated && !flags.isArtifactsEnabled)
    }

    private var hairline: CGFloat { 1 / max(displayScale, 1) }

    private var gridColumnCount: Int {
        if dynamicTypeSize >= .accessibility3 { return 1 }
        if containerWidth >= 640 { return 3 }
        return 2
    }

    private var gridCardWidth: CGFloat {
        let cols = CGFloat(gridColumnCount)
        let spacing: CGFloat = 12
        let available = max(120, containerWidth - 32 - spacing * (cols - 1))
        return available / cols
    }

    var body: some View {
        let grouping = store.grouping
        ScrollView {
            LazyVStack(spacing: 0) {
                if isDisabled {
                    disabledState
                } else {
                    searchBar
                        .padding(.top, 6)
                        .padding(.bottom, 12)

                    filterBar
                        .padding(.bottom, 12)

                    mainContent(grouping: grouping)
                }
                Color.clear.frame(height: 24)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if width > 0 { containerWidth = width }
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .raftNavigationTitle(L10n.t("artifacts_app_name", "Artifacts"))
        .toolbar {
            if !isDisabled {
                ToolbarItem(placement: .topBarLeading) {
                    layoutToggleButton
                }
                if !store.relevantOnly {
                    ToolbarItem(placement: .topBarTrailing) {
                        sortToolbarMenu
                    }
                }
            }
        }
        .refreshable {
            await detachedRefresh {
                await store.refresh()
            }
        }
        .resolvesAvatars(workspace.directory, avatarNeeds)
        .task(id: workspace.serverId) {
            if !flags.isEvaluated {
                await flags.load()
            }
            if flags.isArtifactsEnabled && store.phase == .idle {
                await store.load()
            }
        }
        .sheet(isPresented: $showsConversationPicker) {
            ArtifactsConversationPickerSheet(
                store: store,
                serverName: serverName
            )
        }
        .sheet(isPresented: $showsAuthorPicker) {
            ArtifactsAuthorPickerSheet(
                store: store,
                directory: workspace.directory
            )
        }
    }

    // MARK: - Toolbar Controls

    private var layoutToggleButton: some View {
        let listTitle = L10n.t("artifacts_dashboard_view_list", "List")
        let gridTitle = L10n.t("artifacts_dashboard_view_grid", "Grid")
        let isGrid = store.viewMode == .grid
        let currentIcon = isGrid ? "square.grid.2x2" : "list.bullet"
        let currentTitle = isGrid ? gridTitle : listTitle
        let selection = Binding<ArtifactsHomeViewMode>(
            get: { store.viewMode },
            set: { picked in
                guard picked != store.viewMode else { return }
                withAnimation(.easeInOut(duration: 0.25)) { store.viewMode = picked }
            }
        )

        return Menu {
            Picker(selection: selection) {
                Label(listTitle, systemImage: "list.bullet")
                    .tag(ArtifactsHomeViewMode.list)
                    .accessibilityIdentifier("artifacts-layout-list")
                Label(gridTitle, systemImage: "square.grid.2x2")
                    .tag(ArtifactsHomeViewMode.grid)
                    .accessibilityIdentifier("artifacts-layout-grid")
            } label: {
                EmptyView()
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: currentIcon)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(Color.raftTextPrimary)
        }
        .sensoryFeedback(.selection, trigger: store.viewMode)
        .accessibilityLabel(Text(verbatim: L10n.t("artifacts_dashboard_layout_a11y", "Layout")))
        .accessibilityValue(Text(verbatim: currentTitle))
        .accessibilityHint(Text(verbatim: L10n.t("ios_artifact_home_layout_switch_hint_a11y", "Opens layout options")))
        .raftLargeContent(systemImage: currentIcon, label: currentTitle)
        .accessibilityIdentifier("artifacts-layout-toggle")
    }

    private var sortToolbarMenu: some View {
        let sortLabel = store.sort == .opened
            ? L10n.t("artifacts_dashboard_sort_opened", "Recently opened")
            : L10n.t("artifacts_dashboard_sort_updated", "Recently updated")
        return Menu {
            Picker(selection: Bindable(store).sort) {
                Text(verbatim: L10n.t("artifacts_dashboard_sort_opened", "Recently opened"))
                    .tag(ArtifactDashboardSort.opened)
                Text(verbatim: L10n.t("artifacts_dashboard_sort_updated", "Recently updated"))
                    .tag(ArtifactDashboardSort.updated)
            } label: {
                EmptyView()
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(Color.raftTextPrimary)
        }
        .accessibilityLabel(Text(verbatim: L10n.f("artifacts_dashboard_sort_label", "Sort: %1$@", sortLabel)))
        .raftLargeContent(systemImage: "arrow.up.arrow.down", label: sortLabel)
        .accessibilityIdentifier("artifacts-sort-menu")
    }

    // MARK: - Search Bar

    private var searchBar: some View {
        ArtifactsSearchField(
            text: Bindable(store).searchText,
            focus: $searchFocused
        )
    }

    // MARK: - Filter Bar

    private var filterBar: some View {
        ArtifactsFilterBar(
            store: store,
            flags: flags,
            serverName: serverName,
            onOpenConversationPicker: { showsConversationPicker = true },
            onOpenAuthorPicker: { showsAuthorPicker = true }
        )
    }

    // MARK: - Main Content

    @ViewBuilder
    private func mainContent(grouping: ArtifactsHomeGrouping.Result) -> some View {
        switch store.phase {
        case .idle, .loading:
            if store.rows.isEmpty {
                ArtifactsHomeSkeleton(viewMode: store.viewMode, columns: gridColumnCount)
                    .transition(.opacity)
            } else {
                loadedContent(grouping: grouping)
            }

        case .failed:
            if store.rows.isEmpty {
                EmptyStateView(
                    title: L10n.t("artifacts_dashboard_failed_title", "Couldn’t load Artifacts"),
                    top: 64
                ) {
                    ArtifactStickerArt(systemImage: "wifi.exclamationmark", color: .raftFill)
                } actions: {
                    SecondaryButton(title: L10n.t("common_retry", "Try again"), compact: true) {
                        Task { await store.load() }
                    }
                    .accessibilityIdentifier("artifacts-retry")
                }
            } else {
                loadedContent(grouping: grouping)
            }

        case .loaded:
            loadedContent(grouping: grouping)

        case .disabled:
            disabledState
        }
    }

    @ViewBuilder
    private func loadedContent(grouping: ArtifactsHomeGrouping.Result) -> some View {
        if grouping.isSearchMode {
            searchContent(grouping: grouping)
        } else {
            let hasVisibleRows = !grouping.forYou.isEmpty || !grouping.dateGroups.isEmpty

            if flags.isSettledEnabled {
                settledStrip(grouping: grouping)
            }

            if !hasVisibleRows {
                emptyState(grouping: grouping)
            } else {
                if !store.relevantOnly && !grouping.forYou.isEmpty {
                    forYouSection(rows: grouping.forYou)
                        .padding(.bottom, 20)
                }

                ForEach(Array(grouping.dateGroups.enumerated()), id: \.element.id) { index, group in
                    VStack(alignment: .leading, spacing: 0) {
                        sectionHeader(
                            title: ArtifactFormatting.groupTitle(for: group.kind),
                            count: group.rows.count
                        )
                        rowsContainer(group.rows, searchQuery: "")
                    }
                    .padding(.top, index == 0 ? 0 : 20)
                }

                paginationFooter
            }
        }
    }

    @ViewBuilder
    private func searchContent(grouping: ArtifactsHomeGrouping.Result) -> some View {
        let results = grouping.searchDisplayRows
        if results.isEmpty {
            let clearTitle = store.hasActiveFilters
                ? L10n.t("artifacts_dashboard_clear_all", "Clear search and filter")
                : L10n.t("artifacts_dashboard_clear_search", "Clear search")
            EmptyStateView(
                title: L10n.t("artifacts_dashboard_no_results", "No Artifacts match your search"),
                top: 56
            ) {
                ArtifactStickerArt(systemImage: "magnifyingglass", color: .raftFill, side: 56, symbolSize: 28, radius: 11)
            } actions: {
                SecondaryButton(title: clearTitle, compact: true) {
                    if store.hasActiveFilters {
                        store.clearAllFilters()
                    } else {
                        store.searchText = ""
                    }
                }
                .accessibilityIdentifier("artifacts-search-empty-clear")
            }
        } else {
            HStack {
                Text(verbatim: L10n.f("artifacts_dashboard_search_results_count", "%1$d results", results.count))
                    .raftFont(.caption)
                    .foregroundStyle(Color.raftTextTertiary)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)

            rowsContainer(results, searchQuery: store.trimmedSearchQuery)
            paginationFooter
        }
    }

    // MARK: - Settled Strip

    @ViewBuilder
    private func settledStrip(grouping: ArtifactsHomeGrouping.Result) -> some View {
        if grouping.effectiveStatus == .unsettled && grouping.hiddenSettledCount > 0 {
            let actionTitle = L10n.t("artifacts_dashboard_settled_hidden_action", "Show")
            let fullNote = L10n.f(
                "artifacts_dashboard_settled_hidden_note",
                "%1$d settled hidden · %2$@",
                grouping.hiddenSettledCount,
                actionTitle
            )
            let leftText = stripActionSuffix(fullNote: fullNote, actionTitle: actionTitle)
            settledStripRow(
                icon: "eye.slash",
                text: leftText,
                actionTitle: actionTitle,
                hint: L10n.t("ios_artifact_settled_bar_show_hint_a11y", "Shows settled Artifacts")
            ) {
                store.statusFilter = .all
            }
        } else if grouping.effectiveStatus == .all && grouping.dimmedSettledCount > 0 {
            let actionTitle = L10n.t("artifacts_dashboard_settled_dimmed_action", "Hide")
            let fullNote = L10n.f(
                "artifacts_dashboard_settled_dimmed_note",
                "%1$d settled shown dimmed · %2$@",
                grouping.dimmedSettledCount,
                actionTitle
            )
            let leftText = stripActionSuffix(fullNote: fullNote, actionTitle: actionTitle)
            settledStripRow(
                icon: "checkmark",
                text: leftText,
                actionTitle: actionTitle,
                hint: L10n.t("ios_artifact_settled_bar_hide_hint_a11y", "Hides settled Artifacts")
            ) {
                store.statusFilter = .unsettled
            }
        }
    }

    private func stripActionSuffix(fullNote: String, actionTitle: String) -> String {
        let separator = " · \(actionTitle)"
        if fullNote.hasSuffix(separator) {
            return String(fullNote.dropLast(separator.count))
        }
        return fullNote
    }

    private func settledStripRow(
        icon: String,
        text: String,
        actionTitle: String,
        hint: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.raftTextSecondary)
                    .accessibilityHidden(true)
                Text(verbatim: text)
                    .raftFont(.grotesk(RaftFont.medium, 13, relativeTo: .footnote))
                    .foregroundStyle(Color.raftTextSecondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(verbatim: actionTitle)
                    .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                    .foregroundStyle(Color.raftTextPrimary)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .accessibilityHint(Text(verbatim: hint))
    }

    // MARK: - Sections & Rows

    private func forYouSection(rows: [ArtifactsHomeGrouping.DisplayRow]) -> some View {
        let title = L10n.t("artifacts_dashboard_group_for_you", "For you")
        let collapsed = store.forYouCollapsed
        let a11yLabel = collapsed
            ? L10n.f("ios_artifact_home_for_you_expand_a11y", "Expand %1$@", title)
            : L10n.f("ios_artifact_home_for_you_collapse_a11y", "Collapse %1$@", title)

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    store.forYouCollapsed.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Text(verbatim: title)
                        .raftFont(.grotesk(RaftFont.medium, 15, relativeTo: .subheadline))
                        .foregroundStyle(Color.raftTextSecondary)
                    Text(verbatim: "\(rows.count)")
                        .raftFont(.monoCaption)
                        .foregroundStyle(Color.raftTextTertiary)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.raftTextTertiary)
                        .rotationEffect(.degrees(collapsed ? -90 : 0))
                }
                .padding(.horizontal, 30)
                .frame(minHeight: 28)
                .padding(.bottom, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: a11yLabel))
            .accessibilityIdentifier("artifacts-for-you-header")

            if !collapsed {
                rowsContainer(rows, searchQuery: "")
            }
        }
    }

    private func sectionHeader(title: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: title)
                .raftFont(.grotesk(RaftFont.medium, 15, relativeTo: .subheadline))
                .foregroundStyle(Color.raftTextSecondary)
            Text(verbatim: "\(count)")
                .raftFont(.monoCaption)
                .foregroundStyle(Color.raftTextTertiary)
            Spacer()
        }
        .padding(.horizontal, 30)
        .frame(minHeight: 28)
        .padding(.bottom, 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func rowsContainer(_ items: [ArtifactsHomeGrouping.DisplayRow], searchQuery: String) -> some View {
        switch store.viewMode {
        case .grid:
            gridRows(items, searchQuery: searchQuery)
        case .list:
            let lastIndex = items.count - 1
            RaftGroupCard {
                LazyVStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { RowDivider(inset: 102) }
                        listRow(item, searchQuery: searchQuery)
                            .environment(\.raftCardRowEdges, RaftCardRowEdges(top: index == 0, bottom: index == lastIndex))
                    }
                }
            }
        }
    }

    private func gridRows(_ items: [ArtifactsHomeGrouping.DisplayRow], searchQuery: String) -> some View {
        let cols = gridColumnCount
        let cardWidth = gridCardWidth
        let chunked = stride(from: 0, to: items.count, by: cols).map { start in
            Array(items[start..<min(start + cols, items.count)])
        }

        return LazyVStack(spacing: 12) {
            ForEach(Array(chunked.enumerated()), id: \.offset) { _, rowItems in
                HStack(alignment: .top, spacing: 12) {
                    ForEach(rowItems) { item in
                        gridCard(item, cardWidth: cardWidth, searchQuery: searchQuery)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }
                    if rowItems.count < cols {
                        ForEach(0..<(cols - rowItems.count), id: \.self) { _ in
                            Color.clear
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
    }

    private func gridCard(
        _ item: ArtifactsHomeGrouping.DisplayRow,
        cardWidth: CGFloat,
        searchQuery: String
    ) -> some View {
        let card = item.row.card
        return ArtifactsGridCard(
            item: item,
            cardWidth: cardWidth,
            hairline: hairline,
            images: images,
            directory: workspace.directory,
            readerId: workspace.currentUserId,
            serverName: serverName,
            showsSettledBadge: flags.isSettledEnabled,
            searchQuery: searchQuery,
            onTap: { openArtifact(card) }
        )
        .contextMenu {
            cardContextMenu(card: card)
        }
        .modifier(ArtifactAccessibilityActions(
            card: card,
            settledEnabled: flags.isSettledEnabled,
            onOpen: { openArtifact(card) },
            onCopyLink: { copyLink(card) },
            onToggleFollow: { toggleFollow(card) },
            onToggleSettled: { toggleSettled(card) }
        ))
    }

    private func listRow(_ item: ArtifactsHomeGrouping.DisplayRow, searchQuery: String) -> some View {
        let card = item.row.card
        let ts = (store.sort == .opened && !store.relevantOnly) ? (item.row.openedAt ?? card.updatedAt) : card.updatedAt
        return ArtifactListRow(
            card: card,
            news: item.row.news,
            images: images,
            directory: workspace.directory,
            readerId: workspace.currentUserId,
            serverName: serverName,
            isDimmed: item.isDimmed,
            showsLocation: true,
            showsVersion: false,
            showsSettledBadge: flags.isSettledEnabled,
            searchQuery: searchQuery,
            timestampISO: ts,
            onTap: { openArtifact(card) }
        )
        .contextMenu {
            cardContextMenu(card: card)
        }
        .modifier(ArtifactAccessibilityActions(
            card: card,
            settledEnabled: flags.isSettledEnabled,
            onOpen: { openArtifact(card) },
            onCopyLink: { copyLink(card) },
            onToggleFollow: { toggleFollow(card) },
            onToggleSettled: { toggleSettled(card) }
        ))
    }

    // MARK: - Context Menu & Actions

    @ViewBuilder
    private func cardContextMenu(card: ArtifactCard) -> some View {
        Button {
            openArtifact(card)
        } label: {
            Label(L10n.t("common_open", "Open"), systemImage: "arrow.up.forward.square")
        }

        Button {
            copyLink(card)
        } label: {
            Label(L10n.t("artifacts_menu_copy_link", "Copy link"), systemImage: "link")
        }

        Divider()

        let isFollowing = card.following != false
        Button {
            toggleFollow(card)
        } label: {
            Label(
                isFollowing
                    ? L10n.t("artifacts_menu_unfollow", "Unfollow")
                    : L10n.t("artifacts_menu_follow", "Follow"),
                systemImage: isFollowing ? "bell.slash" : "bell"
            )
        }

        if flags.isSettledEnabled {
            Button {
                toggleSettled(card)
            } label: {
                Label(
                    card.isSettled
                        ? L10n.t("artifacts_settled_unsettle", "Unsettle")
                        : L10n.t("artifacts_settled_settle", "Settle"),
                    systemImage: card.isSettled ? "xmark.seal" : "checkmark.seal"
                )
            }
        }
    }

    private func openArtifact(_ card: ArtifactCard) {
        model.push(.artifactViewer(ArtifactViewerRequest(
            id: card.canonicalId,
            version: nil,
            hostConversationId: card.home.conversation?.id,
            panel: nil,
            commentId: nil,
            initialCard: card,
            titleHint: card.title
        )))
    }

    private func copyLink(_ card: ArtifactCard) {
        let url = ArtifactLinks.canonicalWebURL(
            webBaseURL: model.environment.webURL,
            id: card.canonicalId,
            version: nil
        )
        UIPasteboard.general.string = url.absoluteString
        model.showToast(.success(L10n.t("artifacts_menu_link_copied", "Link copied.")))
    }

    private func toggleFollow(_ card: ArtifactCard) {
        let nextFollowing = card.following == false
        Task {
            let ok = await store.setFollowing(artifactId: card.canonicalId, following: nextFollowing)
            if ok {
                if !nextFollowing {
                    model.showToast(RaftToastItem(
                        text: L10n.t("artifacts_follow_unfollowed", "Unfollowed"),
                        kind: .plain,
                        action: .init(title: L10n.t("artifacts_follow_undo", "Undo")) {
                            Task {
                                _ = await store.setFollowing(artifactId: card.canonicalId, following: true)
                            }
                        },
                        duration: .seconds(4)
                    ))
                }
            } else {
                model.showToast(.failure(L10n.t("artifacts_follow_failed", "Couldn’t change whether you follow this Artifact. Try again.")))
            }
        }
    }

    private func toggleSettled(_ card: ArtifactCard) {
        let nextSettled = !card.isSettled
        Task {
            let result = await store.setSettled(artifactId: card.canonicalId, settled: nextSettled)
            if case .failure(let error) = result {
                if let apiError = error as? APIError, apiError.status == 403 {
                    model.showToast(.failure(L10n.t(
                        "artifacts_settled_forbidden",
                        "Only people who can comment on it can settle or unsettle it."
                    )))
                } else {
                    model.showToast(.failure(L10n.t(
                        "artifacts_settled_failed",
                        "Couldn’t change whether it’s settled. Try again."
                    )))
                }
            }
        }
    }

    // MARK: - Pagination

    @ViewBuilder
    private var paginationFooter: some View {
        if store.nextCursor != nil {
            VStack(spacing: 8) {
                if store.isLoadingMore {
                    ProgressView()
                        .padding(.vertical, 16)
                } else if store.loadMoreFailed {
                    Button {
                        Task { await store.loadMore() }
                    } label: {
                        Text(verbatim: L10n.t("artifacts_dashboard_more_failed", "Couldn’t load more. Try again."))
                            .raftFont(.grotesk(RaftFont.semibold, 14, relativeTo: .subheadline))
                            .foregroundStyle(Color.raftDanger)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.plain)
                } else {
                    SecondaryButton(
                        title: L10n.t("artifacts_dashboard_show_more", "Load more"),
                        compact: true
                    ) {
                        Task { await store.loadMore() }
                    }
                    .padding(.top, 16)
                    .onAppear {
                        Task { await store.loadMore() }
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Empty & Disabled States

    private var disabledState: some View {
        EmptyStateView(
            title: L10n.t("artifacts_dashboard_off_title", "Artifacts aren’t on for this server"),
            top: 96
        ) {
            ArtifactStickerArt(systemImage: "doc.text", color: .raftStone)
        }
    }

    @ViewBuilder
    private func emptyState(grouping: ArtifactsHomeGrouping.Result) -> some View {
        if store.relevantOnly {
            EmptyStateView(
                title: L10n.t("artifacts_dashboard_empty_relevant_title", "Nothing here involves you yet"),
                top: 64
            ) {
                ArtifactStickerArt(systemImage: "checkmark", color: .raftLime)
            } actions: {
                SecondaryButton(title: L10n.t("artifacts_dashboard_see_all", "See all"), compact: true) {
                    store.relevantOnly = false
                }
                .accessibilityIdentifier("artifacts-relevant-see-all")
            }
        } else if flags.isSettledEnabled && grouping.effectiveStatus == .unsettled && grouping.hiddenSettledCount > 0 {
            EmptyStateView(
                title: L10n.t("artifacts_dashboard_empty_unsettled_title", "No unsettled Artifacts"),
                top: 64
            ) {
                ArtifactStickerArt(systemImage: "checkmark", color: .artifactSettledSoft)
            } actions: {
                SecondaryButton(title: L10n.t("artifacts_dashboard_show_settled", "Show settled"), compact: true) {
                    store.statusFilter = .all
                }
                .accessibilityIdentifier("artifacts-show-settled")
            }
        } else if flags.isSettledEnabled && grouping.effectiveStatus == .settled {
            EmptyStateView(
                title: L10n.t("artifacts_dashboard_empty_settled_title", "No settled Artifacts"),
                top: 64
            ) {
                ArtifactStickerArt(systemImage: "magnifyingglass", color: .raftFill, side: 56, symbolSize: 28, radius: 11)
            } actions: {
                SecondaryButton(title: L10n.t("artifacts_dashboard_clear_filters", "Clear all"), compact: true) {
                    store.clearAllFilters()
                }
            }
        } else if store.hasActiveFilters {
            EmptyStateView(
                title: L10n.t("artifacts_dashboard_empty_filtered_title", "No Artifacts here"),
                top: 64
            ) {
                ArtifactStickerArt(systemImage: "magnifyingglass", color: .raftFill, side: 56, symbolSize: 28, radius: 11)
            } actions: {
                SecondaryButton(title: L10n.t("artifacts_dashboard_clear_filters", "Clear all"), compact: true) {
                    store.clearAllFilters()
                }
                .accessibilityIdentifier("artifacts-filtered-clear-all")
            }
        } else {
            EmptyStateView(
                title: L10n.t("artifacts_dashboard_empty_title", "No Artifacts yet"),
                top: 80
            ) {
                ArtifactStickerArt(systemImage: "doc.text", color: .raftYellow)
            }
        }
    }

    // MARK: - Avatar Needs

    private var avatarNeeds: AvatarNeeds {
        var needs = AvatarNeeds()
        for row in store.rows {
            let author = row.card.author
            needs.add(type: author.type, id: author.id, avatarURL: author.avatarUrl)
            needs.add(channel: row.card.home.conversation?.id)
        }
        return needs
    }
}

// MARK: - Grid Card

private struct ArtifactsGridCard: View {
    let item: ArtifactsHomeGrouping.DisplayRow
    let cardWidth: CGFloat
    let hairline: CGFloat
    let images: ArtifactImageStore
    let directory: DirectoryStore?
    let readerId: String?
    let serverName: String?
    let showsSettledBadge: Bool
    let searchQuery: String
    let onTap: () -> Void

    private var card: ArtifactCard { item.row.card }
    private var news: ArtifactDashboardNews { item.row.news }
    private var isUnfollowed: Bool { card.following == false }
    private var displayTitle: String { card.displayTitleForHome }

    private var newsKind: ArtifactNewsBadge.Kind? {
        if news.hasMention { return .mention }
        if news.hasNewerVersion { return .updated }
        return nil
    }

    private var hasCommentBadge: Bool {
        card.commentCount > 0 || news.newComments > 0
    }

    private var hasBottomBadges: Bool {
        newsKind != nil || hasCommentBadge
    }

    /// Compact bottom-left news pill to 20×20 icon square on narrow cards when comment badge is also present (§17.2).
    private var usesCompactNewsBadge: Bool {
        guard newsKind != nil, hasCommentBadge else { return false }
        return cardWidth < 175 || (news.newComments > 0 && cardWidth < 210)
    }

    /// Estimated width of the top-right badge cluster so Markdown excerpts avoid overlapping them.
    private var topRightBadgeWidth: CGFloat {
        var width: CGFloat = 0
        var count = 0
        if isUnfollowed { width += 24; count += 1 }
        if showsSettledBadge && card.isSettled { width += 62; count += 1 }
        if card.home.kind == .public { width += 58; count += 1 }
        if count > 1 { width += CGFloat(count - 1) * 4 }
        return width
    }

    private var authorString: String { ArtifactFormatting.authorText(actor: card.author, readerId: readerId) }
    private var locationString: String {
        ArtifactFormatting.locationText(home: card.home, serverName: serverName, fromAnotherServer: card.fromAnotherServer)
    }
    private var locationIcon: String { ArtifactFormatting.locationIcon(home: card.home) }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 0) {
                coverSection
                Rectangle()
                    .fill(Color.artifactHairline)
                    .frame(height: hairline)
                bodySection
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.raftCard)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.artifactHairline, lineWidth: hairline)
            )
            .opacity(item.isDimmed ? 0.6 : 1)
        }
        .buttonStyle(ArtifactCardButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: accessibilityDescription))
        .accessibilityHint(Text(verbatim: L10n.t("ios_artifact_card_open_hint_a11y", "Opens this Artifact")))
    }

    private var coverSection: some View {
        ArtifactCoverView(
            card: card,
            images: images,
            style: .grid(
                cardWidth: cardWidth,
                topRightBadgeWidth: topRightBadgeWidth,
                hasBottomBadges: hasBottomBadges
            ),
            isUnfollowed: isUnfollowed
        )
        .aspectRatio(16 / 10, contentMode: .fit)
        .saturation(item.isDimmed ? 0 : 1)
        .overlay(alignment: .topTrailing) {
            if isUnfollowed || (showsSettledBadge && card.isSettled) || card.home.kind == .public {
                HStack(spacing: 4) {
                    if isUnfollowed { ArtifactUnfollowedBadge() }
                    if showsSettledBadge && card.isSettled { ArtifactSettledBadge() }
                    if card.home.kind == .public { ArtifactPublicBadge() }
                }
                .padding(.top, 8)
                .padding(.trailing, 8)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if let newsKind {
                ArtifactNewsBadge(kind: newsKind, compact: usesCompactNewsBadge)
                    .padding(.leading, 8)
                    .padding(.bottom, 8)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if hasCommentBadge {
                ArtifactCommentBadge(commentCount: card.commentCount, newComments: news.newComments)
                    .padding(.trailing, 8)
                    .padding(.bottom, 8)
            }
        }
    }

    private var bodySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            titleText
                .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                .foregroundStyle(isUnfollowed ? Color.raftTextTertiary : Color.raftTextPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            Spacer(minLength: 0)

            HStack(spacing: 5) {
                AvatarView(
                    persona: ArtifactFormatting.persona(for: card.author, directory: directory),
                    size: .xs
                )
                Text(verbatim: authorString)
                    .raftFont(.grotesk(RaftFont.medium, 12, relativeTo: .caption))
                    .foregroundStyle(isUnfollowed ? Color.raftTextTertiary : Color.raftTextSecondary)
                    .lineLimit(1)
                    .layoutPriority(1)
                Text(verbatim: "·")
                    .raftFont(.grotesk(RaftFont.medium, 12, relativeTo: .caption))
                    .foregroundStyle(Color.raftTextTertiary)
                HStack(spacing: 2) {
                    if card.home.kind != .conversation || locationIcon != "number" {
                        Image(systemName: locationIcon)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color.raftTextTertiary)
                    }
                    Text(verbatim: locationString)
                        .raftFont(.grotesk(RaftFont.medium, 12, relativeTo: .caption))
                        .foregroundStyle(Color.raftTextTertiary)
                        .lineLimit(1)
                }
                .layoutPriority(0)
            }
        }
        .padding(.top, 9)
        .padding(.horizontal, 12)
        .padding(.bottom, 11)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var titleText: some View {
        if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text(verbatim: displayTitle)
        } else {
            Text(ArtifactFormatting.highlightedTitle(displayTitle, query: searchQuery))
        }
    }

    private var accessibilityDescription: String {
        var parts: [String] = [displayTitle, authorString, locationString]
        if showsSettledBadge && card.isSettled { parts.append(L10n.t("artifacts_settled_tag", "Settled")) }
        if card.home.kind == .public { parts.append(L10n.t("artifacts_dashboard_public_badge", "Public")) }
        if isUnfollowed { parts.append(L10n.t("ios_artifact_card_unfollowed_a11y", "Not following")) }
        if news.hasMention { parts.append(L10n.t("artifacts_dashboard_mentioned", "Mentions you")) }
        else if news.hasNewerVersion { parts.append(L10n.t("artifacts_dashboard_new_version", "Updated")) }
        if card.commentCount > 0 { parts.append(L10n.f("artifacts_card_comments", "%1$d comments", card.commentCount)) }
        if news.newComments > 0 { parts.append(L10n.f("artifacts_dashboard_new_comments", "%1$d new comments", news.newComments)) }
        return parts.joined(separator: ", ")
    }
}

private struct ArtifactCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay {
                if configuration.isPressed {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.raftTextPrimary.opacity(0.06))
                }
            }
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

private struct ArtifactAccessibilityActions: ViewModifier {
    let card: ArtifactCard
    let settledEnabled: Bool
    let onOpen: () -> Void
    let onCopyLink: () -> Void
    let onToggleFollow: () -> Void
    let onToggleSettled: () -> Void

    func body(content: Content) -> some View {
        let base = content
            .accessibilityAction(named: Text(verbatim: L10n.t("common_open", "Open")), onOpen)
            .accessibilityAction(named: Text(verbatim: L10n.t("artifacts_menu_copy_link", "Copy link")), onCopyLink)
            .accessibilityAction(
                named: Text(verbatim: card.following != false
                    ? L10n.t("artifacts_menu_unfollow", "Unfollow")
                    : L10n.t("artifacts_menu_follow", "Follow")),
                onToggleFollow
            )
        if settledEnabled {
            base.accessibilityAction(
                named: Text(verbatim: card.isSettled
                    ? L10n.t("artifacts_settled_unsettle", "Unsettle")
                    : L10n.t("artifacts_settled_settle", "Settle")),
                onToggleSettled
            )
        } else {
            base
        }
    }
}

// MARK: - Search Field

private struct ArtifactsSearchField: View {
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    @State private var requested = false

    private var prompt: String {
        L10n.t("artifacts_dashboard_search_placeholder", "Search titles")
    }

    private var assistiveFocus: Bool {
        UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning
    }

    private func requestFocus() {
        requested = true
        focus.wrappedValue = true
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.raftTextPrimary)
                .accessibilityHidden(true)
            TextField(text: $text, prompt: Text(verbatim: prompt).foregroundStyle(Color.raftTextTertiary)) {
                Text(verbatim: prompt)
            }
            .font(.system(size: 16))
            .foregroundStyle(Color.raftTextPrimary)
            .focused(focus)
            .allowsHitTesting(focus.wrappedValue)
            .submitLabel(.search)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .accessibilityLabel(Text(verbatim: L10n.t("artifacts_dashboard_search_label", "Search Artifacts by title")))
            .accessibilityAddTraits(.isSearchField)
            .accessibilityIdentifier("artifacts-search-field")
            .onChange(of: text) { _, value in
                if value.count > ArtifactsHomeStore.maxSearchLength {
                    text = String(value.prefix(ArtifactsHomeStore.maxSearchLength))
                }
            }
            if !text.isEmpty {
                Button {
                    text = ""
                    requestFocus()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 17))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Color(uiColor: .systemBackground), Color.raftTextTertiary)
                        .frame(width: 32, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: L10n.t("artifacts_dashboard_clear_search", "Clear search")))
                .accessibilityIdentifier("artifacts-search-clear")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, text.isEmpty ? 14 : 4)
        .frame(height: 40)
        .contentShape(Capsule())
        .onTapGesture { requestFocus() }
        .onChange(of: focus.wrappedValue) { _, focused in
            if !focused {
                requested = false
            } else if !requested && !assistiveFocus {
                focus.wrappedValue = false
            }
        }
        .onDisappear {
            requested = false
            focus.wrappedValue = false
        }
        .raftGlass(Capsule(), interactive: true)
        .padding(.horizontal, 16)
    }
}

// MARK: - Filter Bar

private struct ArtifactsFilterBar: View {
    let store: ArtifactsHomeStore
    let flags: ArtifactFeatureFlagStore
    let serverName: String?
    let onOpenConversationPicker: () -> Void
    let onOpenAuthorPicker: () -> Void

    @Environment(\.colorScheme) private var scheme
    private static let band: CGFloat = 6

    var body: some View {
        ZStack {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    relevantChip
                    conversationChip
                    authorChip
                    if flags.isSettledEnabled {
                        statusChip
                    }
                    if store.hasActiveFilters {
                        clearAllButton
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, Self.band)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, -Self.band)
        }
        .clipShape(SidewaysClip(outset: Self.band + 8))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("artifacts-filter-bar")
    }

    private var relevantChip: some View {
        let on = store.relevantOnly
        let relevantCount = store.counts?.relevant ?? 0
        return Button {
            store.relevantOnly.toggle()
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: L10n.t("artifacts_dashboard_relevant", "Relevant to me"))
                    .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                    .foregroundStyle(on ? Color.raftCanvas : Color.raftTextPrimary)
                    .lineLimit(1)
                if relevantCount > 0 {
                    Text(verbatim: "\(relevantCount)")
                        .font(.custom(RaftFont.monoBold, size: 11, relativeTo: .caption2))
                        .foregroundStyle(on ? Color.raftCanvas : Color.raftTextSecondary)
                        .padding(.horizontal, 5)
                        .frame(height: 16)
                        .background(
                            on
                                ? (scheme == .dark ? Color.black.opacity(0.18) : Color.white.opacity(0.22))
                                : Color.raftFill,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                }
                if on {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.raftCanvas.opacity(0.85))
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .artifactHitBand(Self.band)
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .modifier(ArtifactChipSurface(solid: on))
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(Text(verbatim: on ? L10n.t("common_on", "On") : L10n.t("common_off", "Off")))
        .accessibilityHint(Text(verbatim: L10n.t("ios_artifact_home_relevant_hint_a11y", "Shows only Artifacts involving you")))
        .accessibilityIdentifier("artifacts-filter-relevant")
    }

    private var conversationChip: some View {
        let isSet = store.locationFilter != .all
        let title: String = {
            switch store.locationFilter {
            case .all:
                return L10n.t("artifacts_dashboard_conversation_label", "By conversation")
            case .publicScope:
                return L10n.f("artifacts_dashboard_conversation_applied", "Conversation: %1$@", L10n.t("artifacts_scope_public", "Anyone with the link"))
            case .serverScope:
                return L10n.f("artifacts_dashboard_conversation_applied", "Conversation: %1$@", L10n.t("artifacts_scope_server", "Whole server"))
            case .conversation(_, let name, let type):
                let formatted = (type == "dm" || type == "direct_message" || type == "private") ? name : "#\(name)"
                return L10n.f("artifacts_dashboard_conversation_applied", "Conversation: %1$@", formatted)
            }
        }()

        return HStack(spacing: 0) {
            Button(action: onOpenConversationPicker) {
                HStack(spacing: 5) {
                    Text(verbatim: title)
                        .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                        .foregroundStyle(isSet ? Color.raftCanvas : Color.raftTextPrimary)
                        .lineLimit(1)
                    if !isSet {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Color.raftTextSecondary)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, isSet ? 2 : 12)
                .frame(minHeight: 32)
                .artifactHitBand(Self.band)
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text(verbatim: L10n.t("ios_artifact_home_filter_hint_a11y", "Opens filter options")))

            if isSet {
                Button {
                    store.locationFilter = .all
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.raftCanvas.opacity(0.85))
                        .padding(.leading, 6)
                        .padding(.trailing, 10)
                        .frame(minHeight: 32)
                        .artifactHitBand(Self.band)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: L10n.t("artifacts_dashboard_conversation_clear", "Clear conversation")))
            }
        }
        .frame(minHeight: 32)
        .fixedSize(horizontal: true, vertical: false)
        .modifier(ArtifactChipSurface(solid: isSet))
        .accessibilityIdentifier("artifacts-filter-conversation")
    }

    private var authorChip: some View {
        let isSet: Bool
        let title: String
        switch store.authorFilter {
        case .all:
            isSet = false
            title = L10n.t("artifacts_dashboard_author_label", "Author")
        case .actor(_, let displayName):
            isSet = true
            title = L10n.f("artifacts_dashboard_author_applied", "Author: %1$@", displayName)
        }

        return HStack(spacing: 0) {
            Button(action: onOpenAuthorPicker) {
                HStack(spacing: 5) {
                    Text(verbatim: title)
                        .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                        .foregroundStyle(isSet ? Color.raftCanvas : Color.raftTextPrimary)
                        .lineLimit(1)
                    if !isSet {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Color.raftTextSecondary)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, isSet ? 2 : 12)
                .frame(minHeight: 32)
                .artifactHitBand(Self.band)
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text(verbatim: L10n.t("ios_artifact_home_filter_hint_a11y", "Opens filter options")))

            if isSet {
                Button {
                    store.authorFilter = .all
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.raftCanvas.opacity(0.85))
                        .padding(.leading, 6)
                        .padding(.trailing, 10)
                        .frame(minHeight: 32)
                        .artifactHitBand(Self.band)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: L10n.t("artifacts_dashboard_author_clear", "Clear author")))
            }
        }
        .frame(minHeight: 32)
        .fixedSize(horizontal: true, vertical: false)
        .modifier(ArtifactChipSurface(solid: isSet))
        .accessibilityIdentifier("artifacts-filter-author")
    }

    private var statusChip: some View {
        let isSet = store.statusFilter != .unsettled
        let currentStatusName = statusName(store.statusFilter)
        let label = L10n.f("artifacts_dashboard_status_label", "Status: %1$@", currentStatusName)

        return Menu {
            Picker(selection: Bindable(store).statusFilter) {
                ForEach(ArtifactsHomeStatusFilter.allCases, id: \.self) { option in
                    Text(verbatim: statusName(option)).tag(option)
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: label)
                    .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                    .foregroundStyle(isSet ? Color.raftCanvas : Color.raftTextPrimary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(isSet ? Color.raftCanvas.opacity(0.75) : Color.raftTextSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .artifactHitBand(Self.band)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .modifier(ArtifactChipSurface(solid: isSet))
        .accessibilityHint(Text(verbatim: L10n.t("ios_artifact_home_filter_hint_a11y", "Opens filter options")))
        .accessibilityIdentifier("artifacts-filter-status")
    }

    private func statusName(_ filter: ArtifactsHomeStatusFilter) -> String {
        switch filter {
        case .unsettled: L10n.t("artifacts_dashboard_status_unsettled", "Unsettled")
        case .all: L10n.t("artifacts_dashboard_status_all", "All")
        case .settled: L10n.t("artifacts_dashboard_status_settled", "Settled")
        }
    }

    private var clearAllButton: some View {
        Button {
            store.clearAllFilters()
        } label: {
            Text(verbatim: L10n.t("artifacts_dashboard_clear_filters", "Clear all"))
                .raftFont(.grotesk(RaftFont.semibold, 13, relativeTo: .footnote))
                .foregroundStyle(Color.raftTextSecondary)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .frame(minHeight: 32)
                .artifactHitBand(Self.band)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityHint(Text(verbatim: L10n.t("ios_artifact_home_clear_filters_hint_a11y", "Clears all filters")))
        .accessibilityIdentifier("artifacts-filter-clear-all")
    }
}

private struct ArtifactChipSurface: ViewModifier {
    let solid: Bool
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if solid {
            content.background(scheme == .dark ? Color.raftTextPrimary : Color.raftInk, in: Capsule())
        } else {
            content.raftGlass(Capsule(), interactive: true)
        }
    }
}

private extension View {
    func artifactHitBand(_ band: CGFloat) -> some View {
        padding(.vertical, band)
            .contentShape(Rectangle())
            .padding(.vertical, -band)
    }
}

// MARK: - Conversation Picker Sheet

struct ArtifactsConversationPickerSheet: View {
    let store: ArtifactsHomeStore
    let serverName: String?

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var isLoading = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 0) {
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        RaftGroupCard {
                            scopeRow(
                                icon: "tray.full",
                                title: L10n.t("artifacts_dashboard_status_all", "All"),
                                selected: store.locationFilter == .all
                            ) {
                                store.locationFilter = .all
                                dismiss()
                            }
                            RowDivider(inset: 52)
                            scopeRow(
                                icon: "building.2",
                                title: serverName.map { L10n.f("artifacts_dashboard_scope_server_named", "Everyone in %1$@", $0) }
                                    ?? L10n.t("artifacts_scope_server", "Whole server"),
                                selected: store.locationFilter == .serverScope
                            ) {
                                store.locationFilter = .serverScope
                                dismiss()
                            }
                            RowDivider(inset: 52)
                            scopeRow(
                                icon: "globe",
                                title: L10n.t("artifacts_scope_public", "Anyone with the link"),
                                selected: store.locationFilter == .publicScope
                            ) {
                                store.locationFilter = .publicScope
                                dismiss()
                            }
                        }
                        .padding(.top, 8)
                    }

                    HStack {
                        Text(verbatim: L10n.t("artifacts_dashboard_conversation_group", "Channels & DMs"))
                            .raftFont(.grotesk(RaftFont.medium, 14, relativeTo: .subheadline))
                            .foregroundStyle(Color.raftTextSecondary)
                        Spacer()
                    }
                    .padding(.horizontal, 30)
                    .padding(.top, 16)
                    .padding(.bottom, 8)

                    if isLoading && store.conversationOptions.isEmpty {
                        ProgressView()
                            .padding(.top, 24)
                    } else if store.conversationOptions.isEmpty {
                        Text(verbatim: L10n.t("artifacts_dashboard_conversation_no_match", "No conversations found"))
                            .raftFont(.callout)
                            .foregroundStyle(Color.raftTextSecondary)
                            .padding(.top, 24)
                    } else {
                        RaftGroupCard {
                            ForEach(Array(store.conversationOptions.enumerated()), id: \.element.id) { index, conv in
                                if index > 0 { RowDivider(inset: 52) }
                                conversationRow(conv)
                            }
                        }
                    }

                    Color.clear.frame(height: 24)
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .background(Color.raftCanvasWarm.ignoresSafeArea())
            .safeAreaBar(edge: .top, spacing: 0) {
                SearchHeader(
                    text: $query,
                    prompt: L10n.t("artifacts_dashboard_conversation_search_placeholder", "Search channels and DMs"),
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
            .navigationTitle(Text(verbatim: L10n.t("artifacts_dashboard_conversation_label", "By conversation")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { dismiss() } label: {
                        Text(L10n.t("common_cancel", "Cancel"))
                    }
                }
            }
            .task(id: query) {
                isLoading = true
                let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                }
                await store.loadConversations(q: trimmed.isEmpty ? nil : trimmed)
                isLoading = false
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func scopeRow(icon: String, title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.raftTextSecondary)
                    .frame(width: 24)
                Text(verbatim: title)
                    .raftFont(.rowTitle)
                    .foregroundStyle(Color.raftTextPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.raftTextPrimary)
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
    }

    private func conversationRow(_ conv: ArtifactDashboardConversation) -> some View {
        let lowerType = conv.type.lowercased()
        let isDM = lowerType == "dm" || lowerType == "direct_message" || lowerType == "direct"
        let isPrivate = lowerType == "private" || lowerType == "private_channel"
        let displayName = isDM ? (conv.peerDisplayName ?? conv.name) : conv.name
        let icon = isDM ? "bubble.left" : (isPrivate ? "lock" : "number")
        let selected: Bool = {
            if case .conversation(let id, _, _) = store.locationFilter { return id == conv.id }
            return false
        }()

        return Button {
            store.locationFilter = .conversation(id: conv.id, name: displayName, type: conv.type)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.raftTextSecondary)
                    .frame(width: 24)
                Text(verbatim: displayName)
                    .raftFont(.rowTitle)
                    .foregroundStyle(Color.raftTextPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if conv.count > 0 {
                    Text(verbatim: "\(conv.count)")
                        .raftFont(.monoCaption)
                        .foregroundStyle(Color.raftTextTertiary)
                }
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.raftTextPrimary)
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
    }
}

// MARK: - Author Picker Sheet

struct ArtifactsAuthorPickerSheet: View {
    let store: ArtifactsHomeStore
    let directory: DirectoryStore

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var isLoading = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 0) {
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        RaftGroupCard {
                            Button {
                                store.authorFilter = .all
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    Text(verbatim: L10n.t("artifacts_dashboard_status_all", "All"))
                                        .raftFont(.rowTitle)
                                        .foregroundStyle(Color.raftTextPrimary)
                                    Spacer()
                                    if store.authorFilter == .all {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 16, weight: .semibold))
                                            .foregroundStyle(Color.raftTextPrimary)
                                    }
                                }
                                .padding(.horizontal, 14)
                                .frame(minHeight: 52)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(RowButtonStyle())
                        }
                        .padding(.top, 8)
                    }

                    if isLoading && store.authorOptions.isEmpty {
                        ProgressView()
                            .padding(.top, 24)
                    } else if store.authorOptions.isEmpty {
                        Text(verbatim: L10n.t("artifacts_dashboard_author_no_match", "No one found"))
                            .raftFont(.callout)
                            .foregroundStyle(Color.raftTextSecondary)
                            .padding(.top, 24)
                    } else {
                        RaftGroupCard {
                            ForEach(Array(store.authorOptions.enumerated()), id: \.offset) { index, actor in
                                if index > 0 { RowDivider(inset: 58) }
                                authorRow(actor)
                            }
                        }
                        .padding(.top, 12)
                    }

                    Color.clear.frame(height: 24)
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .background(Color.raftCanvasWarm.ignoresSafeArea())
            .safeAreaBar(edge: .top, spacing: 0) {
                SearchHeader(
                    text: $query,
                    prompt: L10n.t("artifacts_dashboard_author_search_placeholder", "Search people or agents"),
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
            .navigationTitle(Text(verbatim: L10n.t("artifacts_dashboard_author_label", "Author")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { dismiss() } label: {
                        Text(L10n.t("common_cancel", "Cancel"))
                    }
                }
            }
            .task(id: query) {
                isLoading = true
                let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                }
                await store.loadAuthors(q: trimmed.isEmpty ? nil : trimmed)
                isLoading = false
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func authorRow(_ actor: ArtifactActor) -> some View {
        let actorKey = "\(actor.type):\(actor.id ?? actor.name)"
        let name = actor.displayName.isEmpty ? actor.name : actor.displayName
        let isAgent = actor.type == "agent"
        let selected: Bool = {
            if case .actor(let key, _) = store.authorFilter { return key == actorKey }
            return false
        }()

        return Button {
            store.authorFilter = .actor(key: actorKey, displayName: name)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                AvatarView(
                    persona: ArtifactFormatting.persona(for: actor, directory: directory),
                    size: .row
                )
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(verbatim: name)
                            .raftFont(.rowTitle)
                            .foregroundStyle(Color.raftTextPrimary)
                            .lineLimit(1)
                        if isAgent {
                            Text(verbatim: L10n.t("artifacts_dashboard_agent_tag", "Agent"))
                                .font(.custom(RaftFont.monoBold, size: 10, relativeTo: .caption2))
                                .foregroundStyle(Color.raftTextSecondary)
                                .padding(.horizontal, 5)
                                .frame(height: 18)
                                .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                    }
                }
                Spacer(minLength: 8)
                if let count = actor.count, count > 0 {
                    Text(verbatim: "\(count)")
                        .raftFont(.monoCaption)
                        .foregroundStyle(Color.raftTextTertiary)
                }
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.raftTextPrimary)
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
    }
}

// MARK: - Skeletons

struct ArtifactsHomeSkeleton: View {
    let viewMode: ArtifactsHomeViewMode
    var columns: Int = 2

    var body: some View {
        Group {
            switch viewMode {
            case .grid:
                VStack(spacing: 12) {
                    ForEach(0..<3, id: \.self) { _ in
                        HStack(spacing: 12) {
                            ForEach(0..<columns, id: \.self) { _ in
                                VStack(alignment: .leading, spacing: 0) {
                                    Rectangle()
                                        .fill(Color.raftSkeleton)
                                        .aspectRatio(16 / 10, contentMode: .fit)
                                    VStack(alignment: .leading, spacing: 8) {
                                        SkeletonBlock(width: 110, height: 14)
                                        SkeletonBlock(width: 75, height: 12)
                                        HStack(spacing: 6) {
                                            Circle()
                                                .fill(Color.raftSkeleton)
                                                .frame(width: 18, height: 18)
                                            SkeletonBlock(width: 80, height: 10)
                                        }
                                        .padding(.top, 4)
                                    }
                                    .padding(12)
                                }
                                .background(Color.raftCard)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .strokeBorder(Color.artifactHairline, lineWidth: 0.5)
                                )
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)

            case .list:
                ArtifactsListSkeleton()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(L10n.t("ios_loading", "Loading")))
        .accessibilityAddTraits(.updatesFrequently)
    }
}

struct ArtifactsListSkeleton: View {
    private static let widths: [CGFloat] = [180, 140, 210, 160]

    var body: some View {
        RaftGroupCard {
            ForEach(Array(Self.widths.enumerated()), id: \.offset) { index, width in
                if index > 0 { RowDivider(inset: 102) }
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.raftSkeleton)
                        .frame(width: 76, height: 47.5)
                    VStack(alignment: .leading, spacing: 8) {
                        SkeletonBlock(width: width, height: 14)
                        SkeletonBlock(width: 110, height: 10)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 14)
                .frame(minHeight: 72)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(L10n.t("ios_loading", "Loading")))
        .accessibilityAddTraits(.updatesFrequently)
    }
}
