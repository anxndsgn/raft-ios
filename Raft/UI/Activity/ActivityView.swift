import SwiftUI

// MARK: 17 / 18 Activity

struct ActivityView: View {
    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace
    @State private var showsSpinner = false

    private var store: ActivityStore { workspace.activity }
    private var toAnswer: ToAnswerStore { workspace.toAnswer }

    /// The rows on screen: the segment's, less those with nothing waiting under "to answer".
    private var rows: [InboxItem] {
        guard toAnswer.isFiltering else { return store.items }
        return toAnswer.filtered(store.items, addingMissing: store.filter == .all)
    }

    /// Unread and Mentions under "to answer": conversations not among the loaded rows may be
    /// further down the list. (All adds its own rows for them.)
    private var searchesFurther: Bool {
        store.hasMore && store.filter != .all && !toAnswer.missing(from: store.items).isEmpty
    }

    private var filterStorageKey: String { "raft.activity.filter.\(workspace.accountId)" }

    private func loadStoredFilter() -> ActivityStore.Filter {
        let raw = UserDefaults.standard.string(forKey: filterStorageKey) ?? ActivityStore.Filter.all.rawValue
        return ActivityStore.Filter(rawValue: raw) ?? .all
    }

    private func saveStoredFilter(_ filter: ActivityStore.Filter) {
        UserDefaults.standard.set(filter.rawValue, forKey: filterStorageKey)
    }

    /// The segmented control's order (§3-17): All / Unread / Mentions.
    static let filters: [ActivityStore.Filter] = [.all, .unread, .mentions]

    private var hasUnread: Bool { store.items.contains { $0.unreadCount > 0 } }

    var body: some View {
        List {
            if toAnswer.count > 0 {
                ToAnswerFilterRow(count: toAnswer.count, isOn: toAnswer.isFiltering) {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { toAnswer.setFiltering(!toAnswer.isFiltering) }
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 4, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.raftCanvas)
            }
            filterPicker
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 4, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.raftCanvas)
            content
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.raftCanvas.ignoresSafeArea())
        .environment(\.defaultMinListRowHeight, 1)
        .raftNavigationTitle(L10n.t("tab_activity", "Activity"))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await markAllRead() }
                } label: {
                    Image(systemName: "checkmark.circle")
                }
                .disabled(!hasUnread)
                .accessibilityLabel(Text(L10n.t("inbox_action_mark_all_read", "Mark all read")))
                .raftLargeContent(systemImage: "checkmark.circle", label: L10n.t("inbox_action_mark_all_read", "Mark all read"))
                .accessibilityIdentifier("activity-mark-all-read")
            }
        }
        .refreshable {
            await detachedRefresh {
                async let answers: Void = toAnswer.refresh()
                await store.load()
                await answers
            }
        }
        .resolvesAvatars(workspace.directory, avatarNeeds)
        .task {
            let filter = loadStoredFilter()
            if filter != store.filter {
                await store.setFilter(filter)
            } else if store.phase == .idle {
                await store.load()
            }
        }
        .task(id: store.phase == .loading) {
            showsSpinner = false
            guard store.phase == .loading else { return }
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { showsSpinner = true }
        }
        .onChange(of: store.errorMessage) { _, message in
            guard let message else { return }
            model.showToast(message)
            store.errorMessage = nil
        }
    }

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The segmented control; at AX sizes a horizontally scrolling row of capsules instead, so no
    /// title is truncated (大字号补充 C).
    @ViewBuilder private var filterPicker: some View {
        if typeSize.isAccessibilitySize {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(Self.filters) { filter in
                        let selected = store.filter == filter
                        Button {
                            select(filter)
                        } label: {
                            Text(Self.title(filter))
                                .raftFont(.segment)
                                .foregroundStyle(Color.raftTextPrimary)
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 16)
                                .frame(minHeight: 44)
                                .background(selected ? Color.raftTextPrimary.opacity(0.1) : Color.raftFill, in: Capsule())
                                .overlay(Capsule().strokeBorder(selected ? Color.raftTextPrimary : Color.clear, lineWidth: RaftLine.ink))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
            .padding(.horizontal, -16)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(L10n.t("tab_activity", "Activity")))
            .accessibilityIdentifier("activity-filter")
        } else {
            segmentedPicker
        }
    }

    private func select(_ value: ActivityStore.Filter) {
        saveStoredFilter(value)
        Task { await store.setFilter(value) }
    }

    private var segmentedPicker: some View {
        Picker(selection: Binding(
            get: { store.filter },
            set: { value in
                saveStoredFilter(value)
                Task { await store.setFilter(value) }
            }
        )) {
            ForEach(Self.filters) { filter in
                Text(Self.title(filter)).tag(filter)
            }
        } label: {
            Text(L10n.t("tab_activity", "Activity"))
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("activity-filter")
    }

    static func title(_ filter: ActivityStore.Filter) -> String {
        switch filter {
        case .all: L10n.t("activity_filter_all", "All")
        case .unread: L10n.t("activity_filter_unread", "Unread")
        case .mentions: L10n.t("activity_filter_mentions", "Mentions")
        }
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        switch store.phase {
        case .idle, .loading:
            if showsSpinner {
                ProgressView()
                    .tint(.raftTextSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 120)
                    .plainRow()
            }
        case .failed:
            LoadErrorView(title: L10n.t("inbox_error_load_activity", "Could not load activity"), top: 72) {
                Task { await store.load() }
            }
            .plainRow()
        case .loaded:
            let rows = self.rows
            if toAnswer.isFiltering, searchesFurther, rows.isEmpty {
                furtherRows
            } else if rows.isEmpty {
                EmptyStateView(title: L10n.t("ios_activity_empty_title", "You’re all caught up"), detail: emptyDetail, top: 72) {
                    AllReadSticker()
                }
                .plainRow()
                .transition(.opacity)
            } else {
                let names = channelNames
                ForEach(groups(rows), id: \.day) { group in
                    Text(verbatim: group.title)
                        .raftFont(.footnoteStrong)
                        .foregroundStyle(Color.raftTextTertiary)
                        .accessibilityAddTraits(.isHeader)
                        .listRowInsets(EdgeInsets(top: 18, leading: 20, bottom: 6, trailing: 20))
                        .plainRow(insets: false)
                    ForEach(group.items) { item in
                        row(item, channelNames: names)
                    }
                }
                if toAnswer.isFiltering {
                    if searchesFurther { furtherRows }
                } else if store.hasMore {
                    ProgressView()
                        .tint(.raftTextSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .plainRow()
                        .onAppear { Task { await store.loadMore() } }
                }
            }
        }
    }

    /// Loads on while a waiting conversation has no row yet. Stops when a page brings nothing.
    private var furtherRows: some View {
        ProgressView()
            .tint(.raftTextSecondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .plainRow()
            .task {
                while searchesFurther, !Task.isCancelled {
                    let before = store.items.count
                    await store.loadMore()
                    if store.items.count == before { return }
                }
            }
    }

    private var emptyDetail: String {
        switch store.filter {
        case .all: L10n.t("inbox_empty_all_detail", "Channels, DMs, and followed threads stay here until they are done.")
        case .unread: L10n.t("inbox_empty_unread_detail", "Channels, DMs, and followed threads stay here until they are done.")
        case .mentions: L10n.t("inbox_empty_mentions_detail", "Channels, DMs, and threads where someone @mentions you will appear here.")
        }
    }

    private struct DayGroup {
        var day: Date
        var title: String
        var items: [InboxItem]
    }

    private func groups(_ items: [InboxItem]) -> [DayGroup] {
        var result: [DayGroup] = []
        let calendar = Calendar.current
        for item in items {
            let date = RaftDate.parse(item.activityAt) ?? .distantPast
            let day = calendar.startOfDay(for: date)
            if let last = result.indices.last, result[last].day == day {
                result[last].items.append(item)
            } else {
                result.append(DayGroup(day: day, title: date == .distantPast ? "" : RaftFormat.day(date), items: [item]))
            }
        }
        return result
    }

    private func row(_ item: InboxItem, channelNames: Set<String>) -> some View {
        let unread = item.unreadCount > 0
        let route = destination(of: item)
        let label = ActivityRow(item: item, persona: persona(for: item), currentUserId: workspace.currentUserId, channelNames: channelNames, selfDMTitle: selfDMTitle(for: item), needsAnswer: toAnswer.index.waiting(in: item), tappable: route != nil)
        // A row with nowhere to go (an app object, a notice without a conversation) is not a
        // button: no press highlight, nothing that looks tappable.
        return Group {
            if let route {
                Button {
                    if item.isArtifactObject {
                        Task { try? await workspace.markArtifactActivityRead(item: item) }
                    }
                    model.push(route)
                } label: { label }
                    .buttonStyle(RowButtonStyle())
            } else {
                label
            }
        }
        .listRowInsets(EdgeInsets())
        .plainRow(insets: false)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                Task { await setRead(item, read: unread) }
            } label: {
                if unread {
                    Label(L10n.t("ios_mark_as_read", "Mark as read"), systemImage: "checkmark.circle")
                } else {
                    Label(L10n.t("activity_swipe_layer_unread", "Unread"), systemImage: "circle.fill")
                }
            }
            .tint(Color(hex: 0x2F7FD8))
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if item.isArtifactObject {
                if item.isFollowing != false {
                    Button {
                        Task { await unfollowArtifact(item) }
                    } label: {
                        Label(L10n.t("activity_action_unfollow_artifact", "Unfollow"), systemImage: "bell.slash")
                    }
                    .tint(Color(hex: 0x6E6A66))
                }
            } else {
                Button {
                    Task { await mute(item) }
                } label: {
                    Label(L10n.t("activity_action_mute_activity", "Mute Activity"), systemImage: "bell.slash")
                }
                .tint(Color(hex: 0x6E6A66))
            }
        }
        .accessibilityIdentifier("activity-row-\(item.id)")
    }

    /// Under "to answer" a conversation opens at the question that waits.
    private func destination(of item: InboxItem) -> AppRoute? {
        guard toAnswer.isFiltering, let messageId = toAnswer.newestMessageId(in: item) else { return store.route(for: item) }
        // A row made from the question does not say the task's number: the held task does.
        if item.kind == "task", item.taskNumber == nil, let id = item.threadChannelId,
           let task = workspace.taskStore.task(conversationChannelId: id) {
            return .task(TaskRef(task))
        }
        switch store.route(for: item) {
        case .conversation(var ref):
            ref.focusMessageId = messageId
            return .conversation(ref)
        case .thread(var ref):
            ref.focusMessageId = messageId
            return .thread(ref)
        case let route:
            return route
        }
    }

    private var channelNames: Set<String> {
        Set(workspace.channelList.channels.map { $0.name.lowercased() })
    }

    /// The row's DM, or its thread's parent DM, when it is a DM with yourself: "XIN (you)".
    private func selfDMTitle(for item: InboxItem) -> String? {
        let dmId = item.isSubConversation
            ? (item.parentChannelType == "dm" ? item.parentChannelId : nil)
            : (item.kind == "dm" ? item.channelId : nil)
        guard let dmId,
              let dm = workspace.channelList.directMessage(id: dmId),
              dm.isSelf(currentUserId: workspace.currentUserId) else { return nil }
        return dm.displayTitle(currentUserId: workspace.currentUserId)
    }

    private func persona(for item: InboxItem) -> Persona {
        if item.isArtifactObject {
            let actorType = item.latestEvent?.actorType ?? item.senderType
            let actorId = item.latestEvent?.actorId ?? item.senderId
            let actorAvatar = item.latestEvent?.actorAvatarUrl ?? item.senderAvatarUrl
            if actorType == "system" || actorId == "system" {
                return .system(name: ActivityRow.senderName(item))
            }
            let type = actorType == "agent" ? "agent" : "user"
            return workspace.directory.persona(
                type: type,
                id: actorId ?? item.id,
                name: ActivityRow.senderName(item),
                avatarURL: actorAvatar
            )
        }
        if ActivityRow.isSystemSender(item) { return .system(name: ActivityRow.senderName(item)) }
        let type = item.senderType == "agent" ? "agent" : "user"
        return workspace.directory.persona(type: type, id: item.senderId ?? item.id, name: ActivityRow.senderName(item), avatarURL: item.senderAvatarUrl)
    }

    /// The rows' people (most rows carry the sender's photo; the rest are looked up).
    private var avatarNeeds: AvatarNeeds {
        var needs = AvatarNeeds()
        for item in rows where !ActivityRow.isSystemSender(item) {
            if item.isArtifactObject {
                let actorType = item.latestEvent?.actorType ?? item.senderType ?? "user"
                let actorId = item.latestEvent?.actorId ?? item.senderId
                let actorAvatar = item.latestEvent?.actorAvatarUrl ?? item.senderAvatarUrl
                if actorType != "system" && actorId != "system" {
                    needs.add(type: actorType, id: actorId, avatarURL: actorAvatar)
                }
            } else {
                needs.add(type: item.senderType ?? "user", id: item.senderId, avatarURL: item.senderAvatarUrl)
            }
        }
        return needs
    }

    // MARK: Actions

    private func markAllRead() async {
        do {
            try await workspace.markAllActivityRead { change in withAnimation(.smooth(duration: 0.25)) { change() } }
        } catch {
            model.showToast(ErrorText.describe(error))
        }
    }

    private func setRead(_ item: InboxItem, read: Bool) async {
        do {
            if item.isArtifactObject {
                if read {
                    try await workspace.markArtifactActivityDone(item: item)
                } else {
                    try await workspace.markArtifactActivityUndone(item: item)
                }
            } else {
                try await workspace.setActivityRow(item, read: read) { change in withAnimation(.smooth(duration: 0.25)) { change() } }
            }
        } catch {
            model.showToast(ErrorText.describe(error))
        }
    }

    private func unfollowArtifact(_ item: InboxItem) async {
        let ok = await workspace.unfollowArtifactFromActivity(item: item)
        if ok {
            let title = ActivityRow.artifactDisplayTitle(for: item)
            model.showToast(L10n.f("activity_unfollowed_artifact", "Unfollowed %1$@", title))
        }
    }

    private func mute(_ item: InboxItem) async {
        do {
            try await workspace.muteActivity(item)
        } catch {
            model.showToast(ErrorText.describe(error))
        }
    }
}

extension View {
    /// A `List(.plain)` row drawn by the app: canvas background, no separator.
    func plainRow(insets: Bool = true) -> some View {
        self
            .listRowSeparator(.hidden)
            .listRowBackground(Color.raftCanvas)
            .modifier(OptionalInsets(apply: insets))
    }
}

private struct OptionalInsets: ViewModifier {
    let apply: Bool
    func body(content: Content) -> some View {
        if apply {
            content.listRowInsets(EdgeInsets())
        } else {
            content
        }
    }
}

// MARK: Rows

/// The type badge on an Activity row's avatar.
enum ActivityBadge {
    case mention
    case thread
    case directMessage
    case artifact
}

/// The Activity row layout (§3-17), shared with Saved.
struct ActivityRowLayout<Title: View>: View {
    let persona: Persona
    var badge: ActivityBadge?
    var unread: Bool
    let time: String?
    let location: String
    let preview: Text
    /// "Needs your answer" after the location.
    var needsAnswer = false
    @ViewBuilder let title: () -> Title
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let ax = typeSize.isAccessibilitySize
        HStack(alignment: .top, spacing: 12) {
            // Stops at 44 like the list tiles (大字号补充 B.1).
            AvatarView(persona: persona, size: .md, maxSide: 44)
                .overlay(alignment: .bottomTrailing) {
                    if let badge { badgeView(badge).offset(x: 6, y: 6) }
                }
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 0) {
                if ax {
                    // AX: the title wraps on its own lines, the time goes under it.
                    title()
                        .lineLimit(4)
                    timeText
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        title()
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        timeText
                    }
                }
                if ax {
                    locationText(lines: 2)
                    if needsAnswer { NeedsAnswerTag().padding(.vertical, 2) }
                } else if needsAnswer || !location.isEmpty {
                    HStack(spacing: 8) {
                        locationText(lines: 1)
                        // The line keeps its height: tagged rows are as high as the others.
                        if needsAnswer { NeedsAnswerTag().padding(.vertical, -2) }
                    }
                }
                preview
                    .lineLimit(ax ? 2 : 1)
                    .padding(.top, 2)
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .topLeading) {
            if unread {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Color.raftPink)
                    .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous).strokeBorder(Color.raftInk, lineWidth: RaftLine.ink))
                    .frame(width: 8, height: 8)
                    .dieCut(radius: 2)
                    .offset(x: 6, y: 24)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private func locationText(lines: Int) -> some View {
        if !location.isEmpty {
            Text(verbatim: location)
                .raftFont(.footnoteMedium)
                // Read rows go quiet as a whole: title, location and preview secondary.
                .foregroundStyle(unread ? Color.raftTextTertiary : Color.raftTextSecondary)
                .lineLimit(lines)
        }
    }

    @ViewBuilder private var timeText: some View {
        if let time {
            Text(verbatim: time)
                .raftFont(.monoCaption)
                .foregroundStyle(Color.raftTextTertiary)
                .lineLimit(1)
                .fixedSize()
        }
    }

    private func badgeView(_ badge: ActivityBadge) -> some View {
        let (fill, symbol): (Color, String) = switch badge {
        case .mention: (.raftYellow, "at")
        case .thread: (.raftCyanSoft, "bubble.left.and.bubble.right")
        case .directMessage: (.raftPink, "text.bubble.fill")
        case .artifact: (.raftOrange, "doc.richtext")
        }
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        return shape.fill(fill)
            .overlay(shape.strokeBorder(Color.raftInk, lineWidth: RaftLine.ink))
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: badge == .thread ? 8 : 10, weight: .bold))
                    .foregroundStyle(Color.raftInk)
            }
            .frame(width: 19, height: 19)
            .background(RoundedRectangle(cornerRadius: 5.5, style: .continuous).fill(Color.raftCanvas).padding(-1.5))
            .accessibilityHidden(true)
    }
}

struct ActivityRow: View {
    let item: InboxItem
    let persona: Persona
    let currentUserId: String
    var channelNames: Set<String> = []
    /// Set for a DM with yourself ("XIN (you)"): "You sent a message" alone does not say
    /// where, so the location names it instead of "Direct message".
    var selfDMTitle: String?
    /// A question here waits on this person.
    var needsAnswer = false
    /// Opens a conversation when tapped (VoiceOver reads it as a button).
    var tappable = true

    private var unread: Bool { item.unreadCount > 0 }

    private var badge: ActivityBadge? {
        if item.isArtifactObject {
            if item.hasMention || item.latestEvent?.kind.lowercased().contains("mention") == true {
                return .mention
            }
            return .artifact
        }
        if item.hasMention { return .mention }
        if item.isSubConversation { return .thread }
        if item.kind == "dm" { return .directMessage }
        return nil
    }

    private var titleFormat: String {
        if item.isArtifactObject {
            return Self.artifactTitleFormat(for: item)
        }
        if item.hasMention { return L10n.t("push_preview_sender_only_mention", "%1$@ mentioned you") }
        if item.isSubConversation { return L10n.t("ios_activity_replied_thread", "%1$@ replied to a thread") }
        if item.kind == "dm" {
            // Your own message in a self-DM was not sent to "you".
            return isMine
                ? L10n.t("ios_activity_you_sent_message", "%1$@ sent a message")
                : L10n.t("ios_activity_sent_message", "%1$@ sent you a message")
        }
        return L10n.t("ios_activity_posted", "%1$@ posted a message")
    }

    private var isMine: Bool {
        let sender = item.isArtifactObject ? (item.latestEvent?.actorId ?? item.senderId) : item.senderId
        let senderType = item.isArtifactObject ? (item.latestEvent?.actorType ?? item.senderType) : item.senderType
        guard let sender, !sender.isEmpty, !Self.isSystemSender(item) else { return false }
        return sender == currentUserId && senderType != "agent"
    }

    /// Server notices: `senderType` "system", or (channel, DM and task broadcasts) a "user"
    /// sender whose id is "system". The web client reads both the same way.
    static func isSystemSender(_ item: InboxItem) -> Bool {
        if item.isArtifactObject {
            let type = item.latestEvent?.actorType ?? item.senderType
            let id = item.latestEvent?.actorId ?? item.senderId
            return type == "system" || id == "system"
        }
        return item.senderType == "system" || item.senderId == "system"
    }

    private var name: String {
        if isMine { return L10n.t("ios_activity_you", "You") }
        let value = persona.name
        return value == "?" ? Self.senderName(item) : value
    }

    /// The sender's name; server notices are "System" (localized first: their raw name, if
    /// any, is English), an unnamed sender is "Someone".
    static func senderName(_ item: InboxItem) -> String {
        if isSystemSender(item) { return L10n.t("ios_activity_system_sender", "System") }
        if item.isArtifactObject {
            if let display = item.latestEvent?.actorDisplayName, !display.isEmpty { return display }
            if let raw = item.latestEvent?.actorName, !raw.isEmpty { return raw }
            if let name = item.senderName, !name.isEmpty { return name }
            return L10n.t("artifacts_activity_someone", "Someone")
        }
        if let name = item.senderName, !name.isEmpty { return name }
        return L10n.t("ios_activity_someone", "Someone")
    }

    static func artifactDisplayTitle(for item: InboxItem) -> String {
        let raw = item.artifactSummary?.title ?? item.objectPreview?.title ?? item.title
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? L10n.t("artifacts_activity_untitled", "Untitled Artifact") : trimmed
    }

    private static func artifactTitleFormat(for item: InboxItem) -> String {
        let rawKind = item.latestEvent?.kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if item.hasMention || rawKind == "mention" || rawKind == "mentioned" {
            return L10n.t("artifacts_activity_mentioned_you", "%1$@ mentioned you")
        }
        switch item.latestEvent?.verb ?? .updated {
        case .comment:
            return L10n.t("artifacts_activity_commented", "%1$@ commented")
        case .commentEdited:
            return L10n.t("artifacts_activity_edited_comment", "%1$@ edited a comment")
        case .commentDeleted:
            return L10n.t("artifacts_activity_deleted_comment", "%1$@ deleted a comment")
        case .commentResolved:
            return L10n.t("artifacts_activity_comment_resolved", "%1$@ resolved a comment")
        case .commentReopened:
            return L10n.t("artifacts_activity_comment_reopened", "%1$@ reopened a comment")
        case .review:
            return L10n.t("artifacts_activity_reviewed", "%1$@ submitted a review")
        case .version:
            let version = item.latestEvent?.version
                ?? item.objectTarget?.version
                ?? item.artifactSummary?.latestVersion
                ?? item.artifactSummary?.version
            let wasSettled = item.artifactSummary?.reopened != nil
            if let version {
                if wasSettled {
                    return L10n.t(
                        "artifacts_activity_published_version_since_settled",
                        "%1$@ published v%2$d, a new version since it was settled"
                    ).replacingOccurrences(of: "%2$d", with: "\(version)")
                }
                return L10n.t(
                    "artifacts_activity_published_version",
                    "%1$@ published v%2$d"
                ).replacingOccurrences(of: "%2$d", with: "\(version)")
            }
            return L10n.t("artifacts_activity_published", "%1$@ published a new version")
        case .renamed:
            return L10n.t("artifacts_activity_renamed", "%1$@ renamed it")
        case .moved:
            return L10n.t("artifacts_activity_moved", "%1$@ moved it")
        case .deleted:
            return L10n.t("artifacts_activity_deleted", "%1$@ deleted it")
        case .settled:
            return L10n.t("artifacts_activity_settled", "%1$@ settled it")
        case .unsettled:
            return L10n.t("artifacts_activity_unsettled", "%1$@ unsettled it")
        case .updated:
            return L10n.t("artifacts_activity_updated", "%1$@ updated it")
        }
    }

    private static func artifactLocation(for item: InboxItem) -> String {
        let title = artifactDisplayTitle(for: item)
        let homeLabel: String? = {
            if let home = item.objectHome {
                switch home.kind.lowercased() {
                case "conversation":
                    if home.conversationType == "dm" {
                        if let peer = home.peerDisplayName, !peer.isEmpty {
                            return L10n.f("artifacts_home_dm", "Direct message with %1$@", peer)
                        }
                        return L10n.t("thread_direct_message_title", "Direct message")
                    }
                    if let name = home.conversationName, !name.isEmpty {
                        return "#\(name)"
                    }
                    return nil
                case "public":
                    return L10n.t("artifacts_scope_public", "Anyone with the link")
                case "server":
                    return L10n.t("artifacts_scope_server", "Whole server")
                default:
                    return nil
                }
            }
            if let home = item.artifactSummary?.home {
                switch home.kind {
                case .conversation:
                    if let conv = home.conversation {
                        if conv.type == "dm" {
                            if let peer = conv.peerDisplayName, !peer.isEmpty {
                                return L10n.f("artifacts_home_dm", "Direct message with %1$@", peer)
                            }
                            return L10n.t("thread_direct_message_title", "Direct message")
                        }
                        if !conv.name.isEmpty { return "#\(conv.name)" }
                    }
                    return nil
                case .public:
                    return L10n.t("artifacts_scope_public", "Anyone with the link")
                case .server:
                    return L10n.t("artifacts_scope_server", "Whole server")
                }
            }
            return nil
        }()
        guard let homeLabel, !homeLabel.isEmpty else { return title }
        return "\(title) · \(homeLabel)"
    }

    /// Where it happened: the channel or DM, and for a thread or task its root, unless the
    /// preview line already says the same (a task notice's preview is the task's title).
    private var location: String {
        if item.isArtifactObject {
            return Self.artifactLocation(for: item)
        }
        let dm = selfDMTitle ?? L10n.t("thread_direct_message_title", "Direct message")
        if item.isSubConversation {
            let parent = item.parentChannelType == "dm" ? dm : "#\(item.parentChannelName ?? "")"
            let root = PlainText.preview(item.parentMessagePreview ?? item.taskTitle)
            return root.isEmpty || Self.repeats(root, previewText) ? parent : "\(parent) · \(root)"
        }
        if item.kind == "dm" { return dm }
        return "#\(item.channelName ?? "")"
    }

    private var date: Date? { RaftDate.parse(item.activityAt) }

    /// Two lines say the same thing: equal once whitespace is folded, or one is the other cut
    /// short by the server (ends in "…" or "...").
    static func repeats(_ a: String, _ b: String) -> Bool {
        func fold(_ text: String) -> (text: String, cut: Bool) {
            var value = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            var cut = false
            for marker in ["…", "..."] where value.hasSuffix(marker) {
                value.removeLast(marker.count)
                cut = true
            }
            return (value.trimmingCharacters(in: .whitespaces), cut)
        }
        let x = fold(a), y = fold(b)
        guard !x.text.isEmpty, !y.text.isEmpty else { return false }
        if x.text == y.text { return true }
        return (x.cut && y.text.hasPrefix(x.text)) || (y.cut && x.text.hasPrefix(y.text))
    }

    /// Set for a server notice: its own title and preview, read from the notice text.
    private var notice: SystemNotice? {
        guard !item.isArtifactObject else { return nil }
        return Self.isSystemSender(item) ? SystemNotice.parse(item.preview) : nil
    }

    /// A task notice's preview is the task's title: the row's own field when the server sent it
    /// (never cut short), else the title read from the notice.
    private var previewText: String {
        if item.isArtifactObject {
            if let text = item.objectPreview?.text {
                let cleaned = PlainText.preview(text)
                if !cleaned.isEmpty { return cleaned }
            }
            return PlainText.preview(item.preview)
        }
        if let notice {
            if case .taskStatus = notice, let title = item.taskTitle.map({ PlainText.preview($0) }), !title.isEmpty { return title }
            return notice.preview
        }
        return PlainText.preview(item.preview)
    }

    private var strongFont: String { unread ? RaftFont.bold : RaftFont.semibold }
    private var strongColor: Color { unread ? .raftTextPrimary : .raftTextSecondary }

    @ViewBuilder
    private var titleView: some View {
        if let notice {
            if let mover = notice.mover {
                Text.emphasized(notice.moverFormat, mover, base: .activityTitle, strongFont: strongFont, strongColor: strongColor)
            } else {
                Text(verbatim: notice.title).raftStyle(.activityTitle)
            }
        } else {
            Text.emphasized(titleFormat, name, base: .activityTitle, strongFont: strongFont, strongColor: strongColor)
        }
    }

    private var titleString: String {
        notice?.title ?? titleFormat.replacingOccurrences(of: "%1$@", with: name)
    }

    var body: some View {
        ActivityRowLayout(
            persona: persona,
            badge: badge,
            unread: unread,
            time: date.map { RaftFormat.relative($0) },
            location: location,
            preview: MessageTextBuilder(
                content: previewText,
                mentions: [],
                currentUserId: currentUserId,
                channelNames: channelNames,
                font: .preview,
                color: unread ? .raftTextPrimary : .raftTextSecondary,
                pills: false
            ).text,
            needsAnswer: needsAnswer
        ) {
            titleView
                .foregroundStyle(unread ? Color.raftTextPrimary : Color.raftTextSecondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: a11yLabel))
        .accessibilityAddTraits(tappable ? .isButton : [])
    }

    private var a11yLabel: String {
        var parts: [String] = []
        if unread { parts.append(L10n.t("activity_filter_unread", "Unread")) }
        parts.append(titleString + ", " + location)
        let preview = previewText
        if !preview.isEmpty { parts.append(preview) }
        if let date { parts.append(RaftFormat.spoken(date)) }
        if needsAnswer { parts.append(NeedsAnswerTag.text) }
        return parts.joined(separator: ". ")
    }
}

/// A server notice in Activity, read from its text. Task status changes arrive as
/// `🚫 XIN moved #1 "Fix the login" to Closed`; anything else is a plain "Update".
enum SystemNotice: Equatable {
    /// `mover` is nil when the notice names nobody.
    case taskStatus(mover: String?, task: String, status: String)
    case other(preview: String)

    private static let pattern = try! NSRegularExpression(
        pattern: #"^(?:(.*?)\s+)?moved\s+#\d+\s+["“](.*)["”]\s+to\s+(.+?)[.。]?$"#,
        options: [.dotMatchesLineSeparators]
    )

    static func parse(_ preview: String?) -> SystemNotice {
        let text = stripLeadingSymbols(PlainText.preview(preview))
        let range = NSRange(text.startIndex..., in: text)
        guard let match = pattern.firstMatch(in: text, range: range),
              let taskRange = Range(match.range(at: 2), in: text),
              let statusRange = Range(match.range(at: 3), in: text) else {
            return .other(preview: text)
        }
        let status = text[statusRange].trimmingCharacters(in: .whitespaces)
        guard !status.isEmpty else { return .other(preview: text) }
        var mover: String?
        if let moverRange = Range(match.range(at: 1), in: text) {
            let name = stripLeadingSymbols(String(text[moverRange])).trimmingCharacters(in: .whitespaces)
            if name.contains(where: { $0.isLetter || $0.isNumber }) { mover = name }
        }
        return .taskStatus(mover: mover, task: String(text[taskRange]).trimmingCharacters(in: .whitespaces), status: status)
    }

    /// Drops the status emoji (and any other leading symbols) before the text.
    private static func stripLeadingSymbols(_ text: String) -> String {
        String(text.drop { !($0.isLetter || $0.isNumber || "\"“#@".contains($0)) })
    }

    var mover: String? {
        if case .taskStatus(let mover, _, _) = self { return mover }
        return nil
    }

    /// The title with the mover left as `%1$@` (bolded by the row), status filled in.
    var moverFormat: String {
        guard case .taskStatus(_, _, let status) = self else { return title }
        return L10n.t("ios_activity_task_moved_by", "%1$@ moved a task to %2$@")
            .replacingOccurrences(of: "%2$@", with: Self.statusName(status))
    }

    /// The whole title, as read aloud and shown when nobody is named.
    var title: String {
        switch self {
        case .taskStatus(let mover, _, let status):
            if let mover { return moverFormat.replacingOccurrences(of: "%1$@", with: mover) }
            return L10n.t("ios_activity_task_moved", "A task was moved to %1$@")
                .replacingOccurrences(of: "%1$@", with: Self.statusName(status))
        case .other:
            return L10n.t("ios_activity_system_update", "Update")
        }
    }

    /// The preview line: the task's title, or the notice as sent.
    var preview: String {
        switch self {
        case .taskStatus(_, let task, _): task
        case .other(let preview): preview
        }
    }

    /// The task statuses the app knows, translated; any other is shown as the server wrote it.
    static func statusName(_ raw: String) -> String {
        let key = raw.lowercased().filter { $0.isLetter }
        switch key {
        case "backlog": return L10n.t("tasks_status_backlog", "Backlog")
        case "todo": return L10n.t("tasks_status_todo", "Todo")
        case "inprogress": return L10n.t("tasks_status_in_progress", "In progress")
        case "inreview": return L10n.t("tasks_status_in_review", "In review")
        case "done": return L10n.t("tasks_status_done", "Done")
        case "closed": return L10n.t("tasks_status_closed", "Closed")
        default: return raw
        }
    }
}
