import SwiftUI
import UIKit

// MARK: 06e entry · 29 / 29b / 29d / 29e Message search

/// The search page zooms out of Home's search button (06e).
@MainActor
enum MessageSearchZoom {
    static let sourceId = "search"
    /// Home's namespace, set while Home is on screen.
    static var namespace: Namespace.ID?
    /// A view behind the button's glyph (`SearchZoomAnchor`): SwiftUI's frames inside a bar item
    /// are in the item's own space, not the window's.
    static weak var anchor: UIView?
    /// The open zoom Home's button started, for the page to take over (`SearchOpenZoom`).
    static var run: SearchOpenZoomRun?
}

/// Home's search button left of the bell (06e), and the fixed gap that keeps the two from
/// merging into one capsule.
struct HomeSearchToolbarItems: ToolbarContent {
    let namespace: Namespace.ID
    let serverName: String
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(action: open) {
                Image(systemName: "magnifyingglass")
                    .background(SearchZoomAnchor(prewarmPage: prewarmPage))
            }
            .accessibilityLabel(Text(L10n.t("home_nav_search", "Search")))
            .raftLargeContent(systemImage: "magnifyingglass", label: L10n.t("home_nav_search", "Search"))
            .accessibilityHint(Text(L10n.f("ios_search_messages_in", "Search messages in %1$@", serverName)))
            .accessibilityIdentifier("home-search")
        }
        .matchedTransitionSource(id: MessageSearchZoom.sourceId, in: namespace)
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
    }

    /// The page as it opens, for `SearchPagePrewarm` (its own environment: it is drawn off screen,
    /// outside the stack).
    private func prewarmPage() -> AnyView {
        AnyView(
            MessageSearchView(workspace: workspace)
                .environment(model)
                .environment(workspace)
                .environment(\.searchPagePrewarm, true)
        )
    }

    /// Pushed without the system zoom, whose spring runs about 1s before it ends: our own zoom
    /// (0.35s) starts out of the button before the page is built, and the page takes it over
    /// (`SearchOpenZoomRun`). With Reduce Motion, a plain push.
    private func open() {
        #if RAFT_PERF
        PerfMonitor.shared.measureWindow("search_open")
        PerfMonitor.shared.mark("tap")
        #endif
        guard !reduceMotion, let anchor = MessageSearchZoom.anchor, let run = SearchOpenZoomRun.start(from: anchor) else {
            model.push(.messageSearch)
            return
        }
        MessageSearchZoom.run = run
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { model.push(.messageSearch) }
    }
}

/// Puts a view behind Home's search glyph so the tap can find where the button is on screen.
private struct SearchZoomAnchor: UIViewRepresentable {
    let prewarmPage: () -> AnyView

    func makeUIView(context: Context) -> UIView {
        let view = AnchorView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.prewarmPage = prewarmPage
        MessageSearchZoom.anchor = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        (view as? AnchorView)?.prewarmPage = prewarmPage
        MessageSearchZoom.anchor = view
    }

    final class AnchorView: UIView {
        var prewarmPage: (() -> AnyView)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window, let prewarmPage { SearchPagePrewarm.schedule(in: window, page: prewarmPage) }
        }
    }
}

/// The search page itself (`MessageSearchView`, as it opens: header, field, recent searches or
/// the hint) built and drawn once, off screen, while Home is idle (1s after Home first shows), so
/// the first open in a process is as light as the next ones (send-flow b6 #15). Its types, their
/// conformances and the field's text system are then known: a cold open built the page on the
/// main thread for about 170ms (a third of it finding protocol conformances of types not used
/// before), and the zoom's card had filled most of the screen, blank, by the time the page came.
/// The header and hint alone (before) covered only part of it. Drawn without the open zoom or
/// focus (`searchPagePrewarm`).
@MainActor
enum SearchPagePrewarm {
    private static var scheduled = false

    static func schedule(in window: UIWindow, page: @escaping () -> AnyView) {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak window] in
            guard let window, window.windowScene?.activationState == .foregroundActive else {
                scheduled = false
                return
            }
            let host = UIHostingController(rootView: page())
            host.view.backgroundColor = .clear
            host.view.isUserInteractionEnabled = false
            host.view.accessibilityElementsHidden = true
            // Right of the screen, the screen's size: laid out and drawn, never seen.
            host.view.frame = CGRect(x: window.bounds.width + 40, y: 0, width: window.bounds.width, height: window.bounds.height)
            window.addSubview(host.view)
            host.view.layoutIfNeeded()
            // Drawn in this turn's commit; gone after it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { host.view.removeFromSuperview() }
        }
    }
}

extension EnvironmentValues {
    /// The search page drawn off screen by `SearchPagePrewarm`: no open zoom, no focus.
    @Entry var searchPagePrewarm = false
}

/// `AppRoute.messageSearch`: the page. It opens with its own zoom out of Home's button
/// (`SearchOpenZoom`) and closes with the system zoom back into it (a plain push and pop with
/// Reduce Motion).
struct MessageSearchDestination: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let namespace = MessageSearchZoom.namespace, !reduceMotion {
            MessageSearchView(workspace: workspace)
                .navigationTransition(.zoom(sourceID: MessageSearchZoom.sourceId, in: namespace))
        } else {
            MessageSearchView(workspace: workspace)
        }
    }
}

// MARK: 29: the page

struct MessageSearchView: View {
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    @State private var store: MessageSearchStore
    @FocusState private var fieldFocused: Bool
    /// The field took focus when the page first opened (`focusOnOpen`).
    @State private var focusedOnOpen = false
    @State private var announcedCount: Int?
    @Environment(\.searchPagePrewarm) private var prewarm

    init(workspace: Workspace) {
        #if RAFT_PERF
        PerfMonitor.shared.measureWindow("search_open")
        #endif
        _store = State(initialValue: Self.makeStore(workspace))
    }

    private static func makeStore(_ workspace: Workspace) -> MessageSearchStore {
        #if DEBUG
        if let seeded = PreviewGallery.takeSearchStore() { return seeded }
        #endif
        return MessageSearchStore(
            api: workspace.api,
            recent: RecentSearches(serverId: workspace.serverId, userId: workspace.currentUserId, accountId: workspace.accountId),
            isOffline: { [weak workspace] in workspace?.isOffline ?? false }
        )
    }

    private var serverName: String { model.servers.selectedServer?.displayName ?? "" }

    var body: some View {
        #if RAFT_PERF
        let _ = PerfMonitor.count("search")
        #endif
        @Bindable var store = store
        ScrollView {
            LazyVStack(spacing: 0) {
                content
                Color.clear.frame(height: 24)
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        // Our own bar (not `.searchable`): the field and the × stay on one row, focused or not,
        // so the results never move when the keyboard comes or goes.
        .safeAreaBar(edge: .top, spacing: 0) {
            SearchHeader(
                text: $store.text,
                prompt: L10n.t("ios_search_messages_prompt", "Search messages"),
                focus: $fieldFocused,
                submit: { store.submit() },
                close: cancel,
                fieldIdentifier: prewarm ? "search-prewarm" : "search-field",
                top: 12
            )
        }
        .onChange(of: store.text) { store.textChanged() }
        .onChange(of: store.resultsVersion) { announceResults() }
        .resolvesAvatars(workspace.directory, avatarNeeds)
        #if RAFT_PERF
        .onAppear { PerfMonitor.shared.mark("appear") }
        #endif
        .background {
            if !prewarm {
                SearchOpenZoom { focusOnOpen() }
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    /// The field takes focus once, when the open zoom is ~90% of the way
    /// (`SearchOpenZoomRun.focusAt`, or when a push without it has ended). Not earlier: bringing
    /// the keyboard up blocks the main thread for a few hundred ms (about 450ms on the
    /// simulator), and early in the zoom that was a visible stall, with the keyboard sliding in
    /// over a page still growing. Not again when the page comes back (Back from a result).
    private func focusOnOpen() {
        #if RAFT_PERF
        PerfMonitor.shared.mark("opened")
        #endif
        guard !focusedOnOpen else { return }
        focusedOnOpen = true
        #if DEBUG
        if let screen = PreviewGallery.screen, ["29b", "29c"].contains(screen) { return }
        #endif
        #if RAFT_PERF
        PerfMonitor.shared.mark("focus")
        #endif
        fieldFocused = true
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if store.showsRecent {
            recentSearches
        } else {
            switch store.phase {
            case .idle, .loading:
                MessageResultSkeleton()
                    .padding(.top, 12)
            case .failed(let failure):
                RaftGroupCard {
                    SearchRetryRow(
                        title: failure == .offline
                            ? L10n.t("search_error_offline_detail", "Check your connection, then retry search.")
                            : L10n.t("ios_search_failed", "Couldn’t search messages."),
                        detail: failure == .timeout
                            ? L10n.t("search_error_timeout_detail", "The server took too long to respond. Try again later.")
                            : nil
                    ) { store.retry() }
                }
                .padding(.top, 12)
            case .loaded:
                if store.results.isEmpty, store.needsContinue {
                    SearchEmptyBlock(
                        title: L10n.t("search_incomplete_title", "Search isn’t finished"),
                        detail: L10n.t("search_incomplete_detail", "There’s a lot to search, and nothing has matched yet."),
                        top: 150
                    )
                    keepSearchingButton
                } else if store.results.isEmpty {
                    SearchEmptyBlock(
                        title: L10n.f("ios_search_no_match", "No messages match “%1$@”", store.query),
                        detail: store.isRelaxedSkipped
                            ? L10n.t("search_too_broad_hint", "No message contains all of these words, and too many contain one of them to check each one. Try more specific words.")
                            : L10n.t("ios_search_try_fewer", "Try fewer words."),
                        top: 150
                    )
                } else {
                    results
                }
            }
        }
    }

    // MARK: Recent searches (29)

    @ViewBuilder private var recentSearches: some View {
        let items = Array(store.recent.items.prefix(RecentSearches.shown))
        if items.isEmpty {
            Text(L10n.f("ios_search_messages_in", "Search messages in %1$@", serverName))
                .raftFont(.preview)
                .foregroundStyle(Color.raftTextTertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 32)
                .padding(.top, 150)
                .transition(.opacity)
        } else {
            VStack(spacing: 0) {
                SectionHeader(title: L10n.t("ios_search_recent_title", "Recent searches"), top: 12) {
                    Button {
                        withAnimation(.easeOut(duration: 0.2)) { store.recent.clear() }
                    } label: {
                        Text(L10n.t("search_home_clear", "Clear"))
                            .raftFont(.footnoteStrong)
                            .foregroundStyle(Color.raftTextSecondary)
                            .contentShape(Rectangle().inset(by: -13))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(L10n.t("ios_search_clear_history", "Clear search history")))
                    .accessibilityIdentifier("search-clear-history")
                }
                RaftGroupCard {
                    ForEach(Array(items.enumerated()), id: \.element) { index, query in
                        if index > 0 { RowDivider(inset: 50) }
                        RecentSearchRow(query: query) {
                            store.searchAgain(query)
                        } remove: {
                            withAnimation(.easeOut(duration: 0.2)) { store.recent.remove(query) }
                        }
                    }
                }
            }
            .transition(.opacity)
        }
    }

    // MARK: Results (29b)

    @ViewBuilder private var results: some View {
        if store.isRelevanceFallback {
            Text(L10n.t("search_relevance_fallback_note", "Too many matches to rank by relevance, so these are sorted newest first. Try more specific words."))
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextTertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 8)
        }
        RaftGroupCard {
            LazyVStack(spacing: 0) {
                ForEach(Array(store.results.enumerated()), id: \.element.id) { index, result in
                    if index > 0 { RowDivider(inset: 54) }
                    resultRow(result)
                        .onAppear {
                            if index >= store.results.count - 3 { store.loadMore() }
                        }
                }
            }
        }
        .padding(.top, store.isRelevanceFallback ? 0 : 12)
        if store.isLoadingMore {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
        } else if store.loadMoreFailed {
            Button {
                store.loadMore(retrying: true)
            } label: {
                Text(L10n.t("ios_search_load_more_failed", "Couldn’t load more. Retry"))
                    .raftFont(.footnoteStrong)
                    .foregroundStyle(Color.raftTextSecondary)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("search-load-more-retry")
        } else if store.needsContinue {
            Text(L10n.t("search_incomplete_more", "Search isn’t finished. There may be more results."))
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextTertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20)
                .padding(.top, 12)
            keepSearchingButton
        }
    }

    private var keepSearchingButton: some View {
        Button {
            store.keepSearching()
        } label: {
            Text(L10n.t("search_incomplete_continue", "Keep searching"))
                .raftFont(.footnoteStrong)
                .foregroundStyle(Color.raftTextSecondary)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("search-keep-searching")
    }

    /// The results' people (search sends no avatars): the rosters of the first few conversations,
    /// then profiles for the rest.
    private var avatarNeeds: AvatarNeeds {
        var needs = AvatarNeeds()
        for result in store.results {
            needs.add(type: result.senderType, id: result.senderId, avatarURL: result.senderAvatarUrl)
            if needs.channels.count < 3 { needs.add(channel: result.parentChannelId ?? result.channelId) }
        }
        return needs
    }

    private func resultRow(_ result: MessageSearchResult) -> some View {
        let persona = workspace.directory.persona(
            type: result.senderType == "agent" ? "agent" : "user",
            id: result.senderId,
            name: result.senderName,
            avatarURL: result.senderAvatarUrl
        )
        let row = MessageResultRow(result: result, persona: persona, query: store.query)
        return Button {
            open(result)
        } label: {
            row
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityLabel(Text(verbatim: row.accessibilityLabel))
        .accessibilityHint(Text(L10n.t("ios_search_open_hint", "Open in conversation")))
        .accessibilityIdentifier("search-result-\(result.id)")
    }

    // MARK: Actions

    private func cancel() {
        KeyboardDismissal.now()
        dismiss()
    }

    /// 29c: the conversation (or thread) at the message, which flashes there.
    private func open(_ result: MessageSearchResult) {
        KeyboardDismissal.now()
        store.noteOpened()
        model.push(route(for: result))
    }

    private func route(for result: MessageSearchResult) -> AppRoute {
        let list = workspace.channelList
        if result.isThreadReply, let parentMessageId = result.parentMessageId, let parentChannelId = result.parentChannelId {
            return .thread(ThreadRef(
                parentChannelId: parentChannelId,
                parentMessageId: parentMessageId,
                threadChannelId: result.channelId,
                title: list.row(id: parentChannelId)?.title ?? result.parentChannelName ?? "",
                focusMessageId: result.id
            ))
        }
        if result.isTask {
            return .conversation(ConversationRef(
                channelId: result.channelId,
                title: result.parentChannelName ?? result.channelName ?? "",
                kind: .task,
                focusMessageId: result.id,
                subtitle: result.taskSubtitle
            ))
        }
        let row = list.row(id: result.channelId)
        return .conversation(ConversationRef(
            channelId: result.channelId,
            title: row?.title ?? result.channelName ?? "",
            kind: result.isDirectMessage ? .directMessage : .channel,
            focusMessageId: result.id,
            lastReadSeq: row?.maxReadSeq
        ))
    }

    /// After a first page: "Results updated" when the count changed, or the no-match line.
    private func announceResults() {
        guard store.phase == .loaded else { return }
        if store.results.isEmpty {
            announcedCount = 0
            AccessibilityNotification.Announcement(store.needsContinue
                ? L10n.t("search_incomplete_title", "Search isn’t finished")
                : L10n.f("ios_search_no_match", "No messages match “%1$@”", store.query)).post()
        } else if store.results.count != announcedCount {
            announcedCount = store.results.count
            AccessibilityNotification.Announcement(L10n.t("ios_search_results_updated", "Results updated")).post()
        }
    }
}

// MARK: Recent search row (29)

struct RecentSearchRow: View {
    let query: String
    let search: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: search) {
                HStack(spacing: 12) {
                    Image(systemName: "clock")
                        .font(.system(size: 17))
                        .foregroundStyle(Color.raftTextTertiary)
                        .frame(width: 24)
                    Text(verbatim: query)
                        .raftFont(.rowTitleMedium)
                        .foregroundStyle(Color.raftTextPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 8)
                }
                .padding(.leading, 14)
                .frame(minHeight: 50)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityLabel(Text(verbatim: query))
            .accessibilityHint(Text(L10n.t("ios_search_again_hint", "Search again")))
            Button(action: remove) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.raftTextTertiary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(DimOnPressButtonStyle())
            .accessibilityLabel(Text(L10n.f("search_home_remove_history", "Remove “%1$@” from search history", query)))
        }
        .transition(.opacity)
    }
}

// MARK: MessageResultRow (29b)

/// One hit: 28 avatar (no presence), author · location · time, two lines of snippet with the
/// query's words on yellow.
struct MessageResultRow: View {
    let result: MessageSearchResult
    let persona: Persona
    let query: String

    @Environment(\.colorScheme) private var scheme

    private var author: String {
        let name = result.senderName ?? ""
        return name.isEmpty ? persona.name : name
    }

    private var time: String? {
        RaftDate.parse(result.createdAt).map { MessageSearchFormat.time($0) }
    }

    /// The snippet as one line of plain text (Markdown markers dropped, newlines as spaces).
    private var snippet: String {
        let snippet = result.snippet ?? ""
        return PlainText.preview(snippet.isEmpty ? result.content : snippet)
    }

    var accessibilityLabel: String {
        let text = result.retracted ? L10n.t("ios_search_retracted", "This message was retracted.") : snippet
        let head = [author, result.location, time].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        return "\(head). \(text)"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AvatarView(persona: persona, size: .compact, showsPresence: false, ringColor: .raftCard)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: author)
                        .raftFont(.author)
                        .foregroundStyle(Color.raftTextPrimary)
                        .lineLimit(1)
                        .layoutPriority(1)
                    Text(verbatim: result.location)
                        .raftFont(.caption)
                        .foregroundStyle(Color.raftTextSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if let time {
                        Text(verbatim: time)
                            .raftFont(.monoCaption)
                            .foregroundStyle(Color.raftTextTertiary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .frame(minHeight: 20)
                Group {
                    if result.retracted {
                        Text(L10n.t("ios_search_retracted", "This message was retracted."))
                            .foregroundStyle(Color.raftTextTertiary)
                    } else {
                        SearchHighlight.text(snippet, query: query)
                            .foregroundStyle(Color.raftTextPrimary)
                            .textRenderer(SearchHitRenderer(fill: Color.raftYellow.opacity(scheme == .dark ? 0.30 : 0.45)))
                    }
                }
                .messageFont(.snippet)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// 29e: four result-shaped rows of blocks, no shimmer.
struct MessageResultSkeleton: View {
    private static let names: [CGFloat] = [80, 64, 96, 72]
    private static let firstLines: [CGFloat] = [270, 250, 280, 240]
    private static let secondLines: [CGFloat] = [190, 210, 150, 180]

    var body: some View {
        RaftGroupCard {
            ForEach(0..<4, id: \.self) { index in
                if index > 0 { RowDivider(inset: 54) }
                HStack(alignment: .top, spacing: 12) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.raftSkeleton)
                        .frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 6) {
                            SkeletonBlock(width: Self.names[index], height: 14)
                            Spacer(minLength: 6)
                            SkeletonBlock(width: 34, height: 10)
                        }
                        .frame(height: 20)
                        line(Self.firstLines[index])
                        line(Self.secondLines[index])
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(height: 86, alignment: .top)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(L10n.t("ios_loading", "Loading")))
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier("search-skeleton")
    }

    /// A 10pt block, at most `width` (narrow phones shorten it).
    private func line(_ width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(Color.raftSkeleton)
            .frame(maxWidth: width)
            .frame(height: 10)
            .padding(.top, 6)
    }
}

// MARK: Hit highlight

/// Marks one hit of the query in a snippet (all runs of a hit share one background).
struct SearchHitAttribute: TextAttribute {
    var index: Int
}

/// Draws a rounded yellow box (radius 3, 1pt wider each side, line-high) behind each hit, then
/// the text: unlike `.backgroundColor`, the box can be rounded. Text color and weight are kept.
struct SearchHitRenderer: TextRenderer {
    var fill: Color

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            var boxes: [(index: Int, rect: CGRect)] = []
            for run in line {
                guard let hit = run[SearchHitAttribute.self] else { continue }
                let rect = run.typographicBounds.rect
                if let at = boxes.firstIndex(where: { $0.index == hit.index }) {
                    boxes[at].rect = boxes[at].rect.union(rect)
                } else {
                    boxes.append((hit.index, rect))
                }
            }
            for box in boxes {
                context.fill(Path(roundedRect: box.rect.insetBy(dx: -1, dy: 0), cornerRadius: 3, style: .continuous), with: .color(fill))
            }
            for run in line {
                context.draw(run)
            }
        }
    }
}

enum SearchHighlight {
    /// Where the query's words occur in `text` (the old client's `homeSearchHighlightRanges`):
    /// the query split on whitespace, longer words first, case ignored; overlapping or touching
    /// hits merged.
    static func ranges(of query: String, in text: String) -> [Range<String.Index>] {
        var terms: [String] = []
        for word in query.split(whereSeparator: \.isWhitespace).map(String.init)
        where !terms.contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) {
            terms.append(word)
        }
        terms.sort { $0.count > $1.count }
        var hits: [Range<String.Index>] = []
        for term in terms {
            var from = text.startIndex
            while from < text.endIndex, let hit = text.range(of: term, options: .caseInsensitive, range: from..<text.endIndex), !hit.isEmpty {
                hits.append(hit)
                from = hit.upperBound
            }
        }
        hits.sort { $0.lowerBound < $1.lowerBound }
        var merged: [Range<String.Index>] = []
        for hit in hits {
            if let last = merged.last, hit.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, hit.upperBound)
            } else {
                merged.append(hit)
            }
        }
        return merged
    }

    /// `text` with each hit marked for `SearchHitRenderer`.
    static func text(_ text: String, query: String) -> Text {
        let hits = ranges(of: query, in: text)
        guard !hits.isEmpty else { return Text(verbatim: text) }
        var parts: [Text] = []
        var cursor = text.startIndex
        for (index, hit) in hits.enumerated() {
            if cursor < hit.lowerBound {
                parts.append(Text(verbatim: String(text[cursor..<hit.lowerBound])))
            }
            parts.append(Text(verbatim: String(text[hit])).customAttribute(SearchHitAttribute(index: index)))
            cursor = hit.upperBound
        }
        if cursor < text.endIndex {
            parts.append(Text(verbatim: String(text[cursor...])))
        }
        return Text.joined(parts)
    }
}

// MARK: Formatting

enum MessageSearchFormat {
    private static let yearFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("yMMMd")
        return formatter
    }()

    /// Home's list time (today `HH:mm`, within 7 days `EEE`, else `MMM d`), with the year for an
    /// older message from another year.
    static func time(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days >= 7, calendar.component(.year, from: date) != calendar.component(.year, from: now) {
            return yearFormatter.string(from: date)
        }
        return RaftFormat.listTime(date, now: now, calendar: calendar)
    }
}

extension MessageSearchResult {
    /// "in #release" / "in #ship-mobile · thread" / "in #release · task" / "Direct message".
    var location: String {
        if isDirectMessage { return L10n.t("thread_direct_message_title", "Direct message") }
        let name = "#" + (parentChannelName ?? channelName ?? "")
        if isTask { return L10n.f("ios_search_in_task", "in %1$@ · task", name) }
        if isThreadReply { return L10n.f("ios_search_in_thread", "in %1$@ · thread", name) }
        return L10n.f("ios_search_in_channel", "in %1$@", name)
    }

    /// "#12 Fix the login" under a task conversation's title.
    var taskSubtitle: String? {
        let title = PlainText.preview(taskTitle)
        switch (taskNumber, title.isEmpty) {
        case (let number?, false): return "#\(number) \(title)"
        case (let number?, true): return "#\(number)"
        case (nil, false): return title
        case (nil, true): return nil
        }
    }
}

/// Every search field (§14, §2.13 通用列宽): a white glass capsule (magnifier, field, clear), 44
/// high, and a 44 × glass circle to its right, in the page's card column (16 inside the safe
/// area, so its edges are the cards' edges). Shown in the page's own `.safeAreaBar(edge: .top)`
/// rather than `.searchable`, whose drawer has its own margins and moves the list when focused.
///
/// 29 (message search): the × closes the page and is always there. List pages (Browse, Members,
/// New message): `closeWhileFocused`, the × shows only while typing and ends the search.
struct SearchHeader: View {
    @Binding var text: String
    let prompt: String
    var focus: FocusState<Bool>.Binding
    let submit: () -> Void
    let close: () -> Void
    var closeWhileFocused = false
    var closeLabel = L10n.t("common_cancel", "Cancel")
    var fieldIdentifier = "search-field"
    /// Space above the field: 2 under a navigation bar; 12 on message search, which has no bar
    /// (so the field is 12 below the safe-area top).
    var top: CGFloat = 2
    /// A solid white field with no shadow (Browse, Members: the field sits on the page's warm
    /// canvas, where the system glass's own shadow read as a card shadow, §1.5); glass otherwise.
    var solid = false

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Color.raftTextPrimary)
                    .accessibilityHidden(true)
                TextField(text: $text, prompt: Text(verbatim: prompt).foregroundStyle(Color.raftTextTertiary)) {
                    Text(verbatim: prompt)
                }
                .font(.system(size: 17))
                .foregroundStyle(Color.raftTextPrimary)
                .focused(focus)
                .submitLabel(.search)
                .onSubmit(submit)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityAddTraits(.isSearchField)
                .accessibilityIdentifier(fieldIdentifier)
                if !text.isEmpty {
                    Button {
                        text = ""
                        focus.wrappedValue = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 17))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(Color(uiColor: .systemBackground), Color.raftTextPrimary)
                            .frame(width: 32, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(L10n.t("search_home_clear", "Clear")))
                    .accessibilityIdentifier("search-clear")
                }
            }
            // 12: the magnifier's ink (2 inside its frame) starts at 16 + 14 = 30, the list
            // tiles' left edge (Browse, Members).
            .padding(.leading, 12)
            .padding(.trailing, text.isEmpty ? 14 : 4)
            .frame(height: 44)
            .contentShape(Capsule())
            .onTapGesture { focus.wrappedValue = true }
            .modifier(SearchFieldSurface(solid: solid))
            if !closeWhileFocused || focus.wrappedValue {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.raftTextPrimary)
                        .frame(width: 44, height: 44)
                        .raftGlass(Circle(), interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: closeLabel))
                .accessibilityIdentifier("search-cancel")
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: focus.wrappedValue)
        .padding(.horizontal, 16)
        .padding(.top, top)
        .padding(.bottom, 8)
    }
}

private struct SearchFieldSurface: ViewModifier {
    let solid: Bool

    func body(content: Content) -> some View {
        if solid {
            content.background(Color.raftCard, in: Capsule())
        } else {
            content.raftGlass(Capsule(), interactive: true)
        }
    }
}

// MARK: Open zoom

/// The open zoom out of Home's search button, run by Core Animation (a busy main thread does not
/// stop it). One rect starts as the button (44×44, corner radius 22) and grows to the screen, its
/// frame and corner radius on one spring (0.35s, no bounce): its top-right corner runs straight
/// from the button's to the screen's, ending on the screen's corner radius. The button is hidden
/// from the first frame.
/// - Home's button starts it on the tap, as a card before the page is built (that takes a few
///   frames). The card starts looking like the button (its fill, a soft shadow and rim) and turns
///   into the page's canvas on the same spring: in the canvas color all along it could not be told
///   from Home's own canvas around the button, and only showed once it reached the list's rows.
/// - The page, once in the stack, takes it over (`take(pageView:opened:)`): the card's own
///   animations, copied, carry on in a mask on the page and in a card under it, over a snapshot of
///   Home; the page's content (the field, the placeholder) fades in over the last 40% of the way
///   (by the spring's progress, not its time: the spring has covered most of the way by mid-time,
///   and a fade on the clock left the full-screen card blank for a few frames).
@MainActor
final class SearchOpenZoomRun {
    static let duration: TimeInterval = 0.35
    /// The card stands as the button this long before it grows (send-flow b6 #15): a spring begun
    /// on the tap's commit was already 5–20% of the way in the first frame drawn (on the render
    /// server's next frame, or a recording's), so the zoom seemed to start bigger than the button.
    /// Delayed on the render server (Core Animation's begin time), not by the main thread.
    static let startDelay: TimeInterval = 0.03
    /// Where in the zoom (a fraction of the way) the page's content starts to fade in.
    static let fadeFrom = 0.6
    /// When the field takes focus, after the zoom's start (s): ~90% of the way (the card moves
    /// under 10pt a frame after it). The keyboard's bring-up (a few hundred ms on the main thread
    /// on the simulator) then falls on the zoom's nearly still tail, not its motion; at the zoom's
    /// end it came 0.35–1.1s after the page (build7-final2 #8).
    static let focusAt: TimeInterval = 0.15
    /// The card's look at the start, the button's: its glass fill, shadow and rim.
    private static let buttonFill = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.19, alpha: 1) : .white }
    private static let buttonShadowOpacity: Float = 0.14
    private static let buttonRim = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.12) : UIColor(white: 0, alpha: 0.08) }
    /// The card's look at the end, the page's.
    private static let pageFill = UIColor(Color.raftCanvasWarm)

    private let animator: UIViewPropertyAnimator
    private let card: UIView
    private let host: UIView
    private let endRadius: CGFloat
    /// When the zoom started (media time).
    private let begin: CFTimeInterval
    #if RAFT_PERF
    private var probe: SearchZoomProbe?
    #endif

    private init(animator: UIViewPropertyAnimator, card: UIView, host: UIView, endRadius: CGFloat, begin: CFTimeInterval) {
        self.animator = animator
        self.card = card
        self.host = host
        self.endRadius = endRadius
        self.begin = begin
    }

    /// The card grows out of the button behind `anchor`, on screen from the next frame.
    static func start(from anchor: UIView) -> SearchOpenZoomRun? {
        guard let window = anchor.window, let host = navigationController(of: anchor)?.view else { return nil }
        // The button: its glass circle around the glyph, or a 44pt one when it cannot be found.
        weak var button = buttonView(around: anchor)
        let glyph = anchor.convert(anchor.bounds, to: host)
        let start = button.map { $0.convert($0.bounds, to: host) }
            ?? CGRect(x: glyph.midX - 22, y: glyph.midY - 22, width: 44, height: 44)
        let card = UIView(frame: start)
        card.isUserInteractionEnabled = false
        card.layer.cornerCurve = .continuous
        card.layer.cornerRadius = min(start.width, start.height) / 2
        lookLikeButton(card, traits: anchor.traitCollection)
        host.addSubview(card)
        // The card is the button from here on (back when the zoom ends, under the page by then;
        // on Duo folded the button's rail is above the stack).
        let buttonAlpha = button?.alpha ?? 1
        button?.alpha = 0
        // Ends on the screen's own corners (square on a Home-button iPhone).
        let endRadius: CGFloat = window.safeAreaInsets.bottom > 0 ? 55 : 0
        let animator = UIViewPropertyAnimator(duration: duration, timingParameters: UISpringTimingParameters(dampingRatio: 1))
        animator.addAnimations {
            card.frame = host.bounds
            card.layer.cornerRadius = endRadius
            card.backgroundColor = pageFill
        }
        animator.addCompletion { _ in
            card.removeFromSuperview()
            button?.alpha = buttonAlpha
        }
        let begin = CACurrentMediaTime() + startDelay
        animator.startAnimation(afterDelay: startDelay)
        // The shadow and the rim go on the same spring (UIKit does not animate them).
        fadeButtonEdges(of: card)
        // Committed now: the zoom runs while the push builds the page.
        CATransaction.flush()
        let run = SearchOpenZoomRun(animator: animator, card: card, host: host, endRadius: endRadius, begin: begin)
        #if RAFT_PERF
        PerfMonitor.shared.mark("zoom_start")
        let first = host.convert(start, to: nil)
        let hidden = button.map { "\(type(of: $0)) \($0.bounds.width)x\($0.bounds.height)" } ?? "none"
        PerfMonitor.shared.mark(String(format: "zoom_button x=%.1f y=%.1f w=%.1f h=%.1f r=%.1f", first.minX, first.minY, first.width, first.height, min(first.width, first.height) / 2) + " hidden=" + hidden)
        run.probe = SearchZoomProbe { [weak card] in
            guard let card, card.superview != nil, card.alpha > 0, let layer = card.layer.presentation() else { return nil }
            return (card.superview!.convert(layer.frame, to: nil), layer.cornerRadius, 0)
        }
        animator.addCompletion { [weak run] _ in run?.probe?.stop() }
        #endif
        return run
    }

    private static func navigationController(of view: UIView) -> UINavigationController? {
        var responder: UIResponder? = view
        while let current = responder {
            if let nav = current as? UINavigationController { return nav }
            responder = current.next
        }
        // The bar can sit outside the stack's own views (Duo folded: the trailing rail): the
        // navigation controller on screen.
        return visibleNavigationController(in: view.window?.rootViewController)
    }

    private static func visibleNavigationController(in controller: UIViewController?) -> UINavigationController? {
        guard let controller, controller.viewIfLoaded?.window != nil else { return nil }
        for child in controller.children {
            if let nav = visibleNavigationController(in: child) { return nav }
        }
        return controller as? UINavigationController
    }

    /// The button's look on `view` (the card at its start).
    private static func lookLikeButton(_ view: UIView, traits: UITraitCollection) {
        view.backgroundColor = buttonFill
        view.layer.shadowColor = UIColor.black.cgColor
        view.layer.shadowOpacity = buttonShadowOpacity
        view.layer.shadowRadius = 6
        view.layer.shadowOffset = CGSize(width: 0, height: 2)
        view.layer.borderWidth = 0.5
        view.layer.borderColor = buttonRim.resolvedColor(with: traits).cgColor
    }

    /// The shadow and rim of `view` fade on the spring its frame runs on (same begin time).
    private static func fadeButtonEdges(of view: UIView) {
        let layer = view.layer
        let clear = UIColor.clear.cgColor
        var edges: [(String, Any, Any)] = [("shadowOpacity", layer.shadowOpacity, Float(0))]
        if let rim = layer.borderColor { edges.append(("borderColor", rim, clear)) }
        layer.shadowOpacity = 0
        layer.borderColor = clear
        for (keyPath, fromValue, toValue) in edges {
            guard let animation = spring(of: layer)?.copy() as? CABasicAnimation else { continue }
            animation.keyPath = keyPath
            animation.isAdditive = false
            animation.fromValue = fromValue
            animation.toValue = toValue
            animation.byValue = nil
            // The button's edges until the spring starts (`startDelay`).
            animation.fillMode = .backwards
            layer.add(animation, forKey: "searchOpen." + keyPath)
        }
    }

    /// The spring the zoom runs on, as UIKit added it to `layer` (its position's).
    private static func spring(of layer: CALayer) -> CASpringAnimation? {
        for key in ["position", "bounds", "bounds.size", "cornerRadius"] {
            if let spring = layer.animation(forKey: key) as? CASpringAnimation { return spring }
        }
        return (layer.animationKeys() ?? []).lazy.compactMap { layer.animation(forKey: $0) as? CASpringAnimation }.first
    }

    /// The page's content fading in over the last part of the way (`fadeFrom` on): keyframes on
    /// the spring's progress. Nil when the spring is not one it can follow (no bounce).
    private static func contentFade(following spring: CASpringAnimation?, begin: CFTimeInterval) -> CAAnimation? {
        guard let spring, spring.mass > 0, spring.stiffness > 0 else { return nil }
        let omega = (spring.stiffness / spring.mass).squareRoot()
        let ratio = spring.damping / (2 * (spring.stiffness * spring.mass).squareRoot())
        guard abs(ratio - 1) < 0.05 else { return nil }
        // Critically damped from rest: progress 1 − (1 + ωt)·e^(−ωt), t in the spring's own time.
        let speed = Double(spring.speed == 0 ? 1 : spring.speed)
        let steps = 48
        var values: [NSNumber] = []
        var times: [NSNumber] = []
        for step in 0...steps {
            let fraction = Double(step) / Double(steps)
            let t = fraction * duration * speed
            let progress = 1 - (1 + omega * t) * exp(-omega * t)
            let opacity = step == steps ? 1 : min(max((progress - fadeFrom) / (1 - fadeFrom), 0), 1)
            values.append(NSNumber(value: opacity))
            times.append(NSNumber(value: fraction))
        }
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = values
        fade.keyTimes = times
        fade.calculationMode = .linear
        fade.beginTime = spring.beginTime == 0 ? begin : spring.beginTime
        fade.duration = duration
        fade.fillMode = .backwards
        return fade
    }

    /// The button's glass circle around the glyph: its outermost ancestor about a bar button's
    /// size (40–64pt, square).
    private static func buttonView(around anchor: UIView) -> UIView? {
        var found: UIView?
        var view = anchor.superview
        while let current = view, !(current is UINavigationBar) {
            let size = current.bounds.size
            if size.width > 64 || size.height > 64 { break }
            if size.width >= 40, abs(size.width - size.height) < 1 { found = current }
            view = current.superview
        }
        return found
    }

    /// How long until the field takes focus (`focusAt`), from now.
    var untilFocus: TimeInterval { max(0, begin + Self.focusAt - CACurrentMediaTime()) }

    /// The page in the stack takes over the zoom; `opened` runs in its completion. False when the
    /// zoom has already ended (the page shows as it is).
    func take(pageView: UIView, opened: @escaping () -> Void) -> Bool {
        guard animator.isRunning, let window = host.window, let container = pageView.superview,
              let home = window.snapshotView(afterScreenUpdates: false)
        else { return false }
        let presentation = card.layer.presentation()
        let current = presentation?.frame ?? card.frame
        let radius = presentation?.cornerRadius ?? card.layer.cornerRadius
        let pageEnd = pageView.convert(host.bounds, from: host)
        let backingEnd = container.convert(host.bounds, from: host)

        // Home as on screen now, card included (the mask covers it from here on).
        home.frame = container.convert(window.bounds, from: window)
        home.isUserInteractionEnabled = false
        container.insertSubview(home, belowSubview: pageView)
        // The card again, under the page: the page's content fades in over it, and glass inside the
        // masked page (the field) shows what is behind the page, which would otherwise be Home.
        let backing = UIView(frame: container.convert(current, from: host))
        backing.isUserInteractionEnabled = false
        backing.layer.cornerCurve = .continuous
        backing.layer.cornerRadius = radius
        Self.lookLikeButton(backing, traits: pageView.traitCollection)
        container.insertSubview(backing, belowSubview: pageView)
        let mask = UIView(frame: pageView.convert(current, from: host))
        mask.backgroundColor = .black
        mask.layer.cornerCurve = .continuous
        mask.layer.cornerRadius = radius
        pageView.mask = mask

        // The card's own animations, where they are: one curve from the button to the screen. They
        // fit the mask and the backing as they are when those end where the card ends (the page
        // fills the navigation controller's view, as it does).
        let spring = Self.spring(of: card.layer)
        let keys = card.layer.animationKeys() ?? []
        if !keys.isEmpty, pageEnd.origin == .zero, backingEnd.origin == .zero, pageEnd.size == host.bounds.size {
            for (view, end) in [(mask, pageEnd), (backing, backingEnd)] {
                view.frame = end
                view.layer.cornerRadius = endRadius
                if view === backing {
                    backing.backgroundColor = Self.pageFill
                    backing.layer.shadowOpacity = 0
                    backing.layer.borderColor = UIColor.clear.cgColor
                }
                for key in keys {
                    // The mask only needs the shape.
                    if view === mask, key == "backgroundColor" || key.hasPrefix("searchOpen.") { continue }
                    guard let animation = card.layer.animation(forKey: key)?.copy() as? CAAnimation else { continue }
                    if animation.beginTime == 0 { animation.beginTime = begin }
                    view.layer.add(animation, forKey: key)
                }
            }
            // Out of sight, still running: the animator ends with it.
            card.alpha = 0
        } else {
            // Otherwise from where the card is, on the time left.
            backing.layer.backgroundColor = card.layer.presentation()?.backgroundColor ?? card.layer.backgroundColor
            card.removeFromSuperview()
            backing.layer.shadowOpacity = 0
            backing.layer.borderWidth = 0
            let enabled = UIView.areAnimationsEnabled
            UIView.setAnimationsEnabled(true)
            animator.addAnimations { [endRadius] in
                for (view, end) in [(mask, pageEnd), (backing, backingEnd)] {
                    view.frame = end
                    view.layer.cornerRadius = endRadius
                }
                backing.backgroundColor = Self.pageFill
            }
            UIView.setAnimationsEnabled(enabled)
        }

        // The page's content fades in over the last 40% of the way (partway in already when the
        // page came late); on the clock when the spring is not one it can follow.
        let fade = Self.contentFade(following: spring, begin: begin) ?? {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.beginTime = begin + Self.duration * Self.fadeFrom
            fade.duration = Self.duration * (1 - Self.fadeFrom)
            fade.fillMode = .backwards
            return fade
        }()
        pageView.layer.add(fade, forKey: "searchOpenFade")

        #if RAFT_PERF
        probe?.target = { [weak backing, weak container, weak pageView] in
            guard let backing, let container, let layer = backing.layer.presentation() else { return nil }
            return (container.convert(layer.frame, to: nil), layer.cornerRadius, pageView?.layer.presentation()?.opacity ?? 1)
        }
        #endif
        #if RAFT_PERF
        let probe = probe
        #endif
        animator.addCompletion { [weak pageView] _ in
            pageView?.mask = nil
            pageView?.layer.removeAnimation(forKey: "searchOpenFade")
            backing.removeFromSuperview()
            home.removeFromSuperview()
            #if RAFT_PERF
            probe?.stop()
            PerfMonitor.shared.mark("zoom_end")
            #endif
            opened()
        }
        return true
    }

    /// Ends the zoom at once, where it was going (the page leaves before it ended): its
    /// completions run now.
    func finish() {
        guard animator.state == .active else { return }
        animator.stopAnimation(false)
        animator.finishAnimation(at: .end)
    }
}

#if RAFT_PERF
/// Logs the zoom's rect (window points) and corner radius on every frame the main thread draws.
@MainActor
final class SearchZoomProbe: NSObject {
    /// The rect (window points), its corner radius, and the page content's opacity.
    var target: () -> (CGRect, CGFloat, Float)?
    private var link: CADisplayLink?

    init(target: @escaping () -> (CGRect, CGFloat, Float)?) {
        self.target = target
        super.init()
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
        tick()
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick() {
        guard let (rect, radius, content) = target() else { return }
        PerfMonitor.shared.mark(String(format: "zoom_rect x=%.1f y=%.1f w=%.1f h=%.1f r=%.1f a=%.2f", rect.minX, rect.minY, rect.width, rect.height, radius, content))
    }
}
#endif

/// Takes over the open zoom when the page comes on screen after Home's button, and calls `opened`
/// in its completion; or once the page has appeared when it opened any other way (a plain push,
/// a pop back to it).
private struct SearchOpenZoom: UIViewControllerRepresentable {
    let opened: () -> Void

    func makeUIViewController(context: Context) -> Controller { Controller(opened: opened) }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.opened = opened }

    final class Controller: UIViewController {
        var opened: () -> Void
        /// The open zoom this page took over, until it ends.
        private var zoom: SearchOpenZoomRun?

        init(opened: @escaping () -> Void) {
            self.opened = opened
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func loadView() {
            let view = UIView()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
            self.view = view
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            guard let run = MessageSearchZoom.run else { return }
            MessageSearchZoom.run = nil
            guard let page, let nav = page.navigationController, nav.transitionCoordinator == nil,
                  let pageView = page.view
            else { return }
            nav.view.layoutIfNeeded()
            zoom = run
            let took = run.take(pageView: pageView) { [weak self] in
                // Not when the page left first (`viewWillDisappear`).
                guard let self, self.zoom != nil else { return }
                self.zoom = nil
                self.opened()
            }
            if !took {
                zoom = nil
                return
            }
            // Focused near the zoom's end (`SearchOpenZoomRun.focusAt`); `opened` is once only.
            DispatchQueue.main.asyncAfter(deadline: .now() + run.untilFocus) { [weak self] in
                guard let self, self.zoom != nil else { return }
                self.opened()
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            if zoom == nil { opened() }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            guard let zoom else { return }
            self.zoom = nil
            zoom.finish()
        }

        /// The page's own controller in the stack (SwiftUI's hosting controller).
        private var page: UIViewController? {
            var controller: UIViewController? = self
            while let current = controller {
                if current.parent is UINavigationController { return current }
                controller = current.parent
            }
            return nil
        }
    }
}
