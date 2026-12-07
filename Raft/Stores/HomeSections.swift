import Foundation

/// Home's sections (§19.1): Pinned (server order), Unread (unpinned conversations needing
/// attention, fixed while the page is on screen), Channels and Direct messages (the rest, most
/// recent first). Closed DMs (`hiddenDmIds`) stay out unless they have unread again.
struct HomeSections: Equatable {
    var pinned: [HomeRow]
    var unread: [HomeRow]
    var channels: [HomeRow]
    var directMessages: [HomeRow]

    /// - Parameters:
    ///   - unreadIds: the Unread band's ids as laid out (`HomeLayout`); pinned ones are dropped.
    static func make(
        channelRows: [HomeRow],
        directMessageRows: [HomeRow],
        directMessages: [DirectMessageChannel],
        pinnedRefs: [SidebarOrder.PinnedRef],
        hiddenDmIds: [String],
        unreadIds: [String]
    ) -> HomeSections {
        let hidden = Set(hiddenDmIds)
        let dmRows = directMessageRows.filter { !hidden.contains($0.id) || $0.hasUnread }
        let pinned = pinnedRows(pinnedRefs, channelRows: channelRows, directMessageRows: dmRows, directMessages: directMessages)
        let pinnedIds = Set(pinned.map(\.id))
        let all = Dictionary((channelRows + dmRows).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let unread = unreadIds.compactMap { id -> HomeRow? in
            guard !pinnedIds.contains(id), seen.insert(id).inserted else { return nil }
            return all[id]
        }
        let unreadSet = Set(unread.map(\.id))
        let rest: (HomeRow) -> Bool = { !pinnedIds.contains($0.id) && !unreadSet.contains($0.id) }
        return HomeSections(
            pinned: pinned,
            unread: unread,
            channels: channelRows.filter(rest).sorted(by: recent),
            directMessages: dmRows.filter(rest).sorted(by: recent)
        )
    }

    /// The pinned refs as rows, in the server's order. A channel ref names the channel; an
    /// agent / human ref names the DM with that peer; a legacy id may be either (or a DM id).
    static func pinnedRows(
        _ refs: [SidebarOrder.PinnedRef],
        channelRows: [HomeRow],
        directMessageRows: [HomeRow],
        directMessages: [DirectMessageChannel]
    ) -> [HomeRow] {
        guard !refs.isEmpty else { return [] }
        let channels = Dictionary(channelRows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let dms = Dictionary(directMessageRows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var dmByTypedPeer: [String: HomeRow] = Dictionary(minimumCapacity: directMessages.count)
        var dmByAnyPeer: [String: HomeRow] = Dictionary(minimumCapacity: directMessages.count)
        for item in directMessages {
            guard let row = dms[item.id] else { continue }
            let typedKey = "\(item.peerType ?? "")\u{0}\(item.peerId)"
            if dmByTypedPeer[typedKey] == nil { dmByTypedPeer[typedKey] = row }
            if dmByAnyPeer[item.peerId] == nil { dmByAnyPeer[item.peerId] = row }
        }
        var seen = Set<String>()
        return refs.compactMap { ref -> HomeRow? in
            let row: HomeRow?
            switch ref.kind {
            case "channel": row = channels[ref.id]
            case "agent": row = dmByTypedPeer["agent\u{0}\(ref.id)"]
            case "human": row = dmByTypedPeer["user\u{0}\(ref.id)"]
            default: row = channels[ref.id] ?? dms[ref.id] ?? dmByAnyPeer[ref.id]
            }
            guard let row, seen.insert(row.id).inserted else { return nil }
            return row
        }
    }

    /// The typed ref that pins this row: the channel, or the DM's peer (`agent` / `human`).
    static func pinRef(for row: HomeRow, directMessages: [DirectMessageChannel]) -> SidebarOrder.PinnedRef {
        guard row.kind == .directMessage, let dm = directMessages.first(where: { $0.id == row.id }), !dm.peerId.isEmpty else {
            return SidebarOrder.PinnedRef(kind: "channel", id: row.id)
        }
        return SidebarOrder.PinnedRef(kind: dm.peerType == "agent" ? "agent" : "human", id: dm.peerId)
    }

    /// The pinned list with this row pinned (appended) or unpinned. Legacy refs are rewritten as
    /// typed ones so the write is in today's shape; refs Home cannot resolve are kept.
    static func toggledPins(
        _ refs: [SidebarOrder.PinnedRef],
        row: HomeRow,
        pin: Bool,
        channelRows: [HomeRow],
        directMessageRows: [HomeRow],
        directMessages: [DirectMessageChannel]
    ) -> [SidebarOrder.PinnedRef] {
        let target = pinRef(for: row, directMessages: directMessages)
        var typed: [SidebarOrder.PinnedRef] = []
        for ref in refs {
            var next = ref
            if ref.kind != "channel" && ref.kind != "agent" && ref.kind != "human" {
                if let resolved = pinnedRows([ref], channelRows: channelRows, directMessageRows: directMessageRows, directMessages: directMessages).first {
                    next = pinRef(for: resolved, directMessages: directMessages)
                } else {
                    next = SidebarOrder.PinnedRef(kind: "channel", id: ref.id)
                }
            }
            if !typed.contains(next) { typed.append(next) }
        }
        let resolvesToRow: (SidebarOrder.PinnedRef) -> Bool = { ref in
            ref == target || (ref.kind == "channel" && ref.id == row.id)
        }
        typed.removeAll(where: resolvesToRow)
        if pin { typed.append(target) }
        return typed
    }

    /// Most recent activity first (the lists below Unread).
    static func recent(_ lhs: HomeRow, _ rhs: HomeRow) -> Bool {
        switch (lhs.lastActivity, rhs.lastActivity) {
        case let (left?, right?) where left != right: return left > right
        case (.some, nil): return true
        case (nil, .some): return false
        default: return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }
}

/// What a Home row's long-press menu and swipes offer (§19.1.3 / 19.1.4). Items the person
/// cannot use are left out, not dimmed.
struct HomeRowActions: Equatable {
    var markRead: Bool
    var markUnread: Bool
    var pin: Bool
    var unpin: Bool
    var mute: Bool
    var unmute: Bool
    var channelInfo: Bool
    var leave: Bool
    var close: Bool

    static func make(row: HomeRow, isPinned: Bool, channel: Channel?, readOnly: Bool = false) -> HomeRowActions {
        let isChannel = row.kind == .channel
        // A DM with yourself has no activity to mute.
        let canMute = isChannel || !row.isSelf
        return HomeRowActions(
            markRead: row.hasUnread,
            markUnread: !row.hasUnread,
            pin: !isPinned,
            unpin: isPinned,
            mute: canMute && !row.isMuted,
            unmute: canMute && row.isMuted,
            channelInfo: isChannel,
            leave: isChannel && (channel?.canLeave ?? false) && !readOnly,
            close: !isChannel
        )
    }
}
