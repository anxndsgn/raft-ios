import Foundation

/// "Mark all read" left some conversations unread; the others are read.
struct MarkReadIncomplete: Error {
    var failedIds: [String]
    /// Why the first one failed.
    var underlying: any Error
}

/// Writes the screens ask for. Each one is refused while `AppPreferences.readOnly` is on.
extension Workspace {
    /// Read writes in flight at once: the server's own cap per person.
    static let markReadsInFlight = 4

    /// Mark as read (Home long-press, Unread "Mark all read"), `markReadsInFlight` at a time. One
    /// that fails does not stop the others: each conversation reads as read only once its own
    /// write landed, and `MarkReadIncomplete` names the rest.
    func markRead(channelIds: [String]) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        let api = self.api
        let writes = readWrites
        // In order as of now: one marked unread while its read still waits stays unread.
        var waiting = channelIds.map { writes.ask($0, read: true) }.makeIterator()
        var newest: [String: Int64] = [:]
        var failedIds: [String] = []
        var firstError: (any Error)?
        await withTaskGroup(of: (String, ReadOutcome).self) { group in
            for _ in 0..<Self.markReadsInFlight {
                guard let ticket = waiting.next() else { break }
                newest[ticket.channelId] = channelList.newestSeq(ticket.channelId)
                group.addTask { (ticket.channelId, await Self.readAll(ticket, writes: writes, api: api)) }
            }
            while let (id, outcome) = await group.next() {
                switch outcome {
                case .failed(let error):
                    failedIds.append(id)
                    firstError = firstError ?? error
                case .read:
                    channelList.noteLocallyReadAll(channelId: id, newest: newest[id])
                case .superseded:
                    break
                }
                if let next = waiting.next() {
                    newest[next.channelId] = channelList.newestSeq(next.channelId)
                    group.addTask { (next.channelId, await Self.readAll(next, writes: writes, api: api)) }
                }
            }
        }
        activity.scheduleRefresh()
        if let firstError {
            // The counts shown for the ones that failed come from the server again.
            channelList.scheduleUnreadRefresh()
            throw MarkReadIncomplete(failedIds: failedIds, underlying: firstError)
        }
    }

    private enum ReadOutcome: Sendable {
        case read
        /// Marked unread since.
        case superseded
        case failed(any Error)
    }

    /// `read-all` of one conversation.
    private nonisolated static func readAll(_ ticket: ReadWriteQueue.Ticket, writes: ReadWriteQueue, api: RaftAPI) async -> ReadOutcome {
        let channelId = ticket.channelId
        do {
            let landed: Bool? = try await writes.run(ticket) {
                try await api.markChannelReadAll(channelId: channelId)
                return true
            }
            return landed == nil ? .superseded : .read
        } catch {
            return .failed(error)
        }
    }

    /// Activity's "Mark all read": every row reads as read at once; put back if the write fails.
    /// `applying` wraps the local change (the screen animates it).
    func markAllActivityRead(applying: (() -> Void) -> Void = { $0() }) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        var undo: ActivityStore.Undo?
        applying { undo = activity.markAllLocally() }
        do {
            try await api.markInboxReadAll()
        } catch {
            if let undo { applying { activity.undo(undo) } }
            throw error
        }
        async let activityReload: Void = activity.load()
        async let unreadReload: Void = channelList.refreshUnread()
        _ = await (activityReload, unreadReload)
    }

    func setThreadFollow(parentMessageId: String, follow: Bool) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        try await api.setThreadFollow(parentMessageId: parentMessageId, follow: follow)
    }

    /// Activity's swipe: a row read (`read-all` of its conversation) or unread again.
    /// The row changes at once (`ActivityStore.markLocally`) and is put back if the write fails;
    /// the reload after it keeps the change while the inbox still answers with the old state.
    /// `applying` wraps the local change (the screen animates it).
    func setActivityRow(_ item: InboxItem, read: Bool, applying: (() -> Void) -> Void = { $0() }) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        guard let scope = item.scopeChannelId else { return }
        var undo: ActivityStore.Undo?
        applying { undo = activity.markLocally(item, read: read) }
        let newest = channelList.newestSeq(scope)
        let api = self.api
        let ticket = readWrites.ask(scope, read: read)
        do {
            let landed: Bool? = try await readWrites.run(ticket) {
                if read {
                    try await api.markChannelReadAll(channelId: scope)
                } else {
                    _ = try await api.markChannelUnread(channelId: scope)
                }
                return true
            }
            if landed != nil, read { channelList.noteLocallyReadAll(channelId: scope, newest: newest) }
        } catch {
            if let undo { applying { activity.undo(undo) } }
            throw error
        }
        await activity.load()
        channelList.scheduleUnreadRefresh()
    }

    /// Activity's "Mute Activity": a thread is unfollowed, a channel or DM muted.
    func muteActivity(_ item: InboxItem) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        if item.isSubConversation, let parent = item.parentMessageId {
            try await api.setThreadFollow(parentMessageId: parent, follow: false)
        } else if let channelId = item.channelId {
            try await api.setChannelNotificationLevel(channelId: channelId, level: .none)
        }
        await activity.load()
    }

    /// Adds or removes this person's reaction on a message held outside a conversation store
    /// (a thread's parent). The new counts arrive with `message:updated`.
    func toggleReaction(_ emoji: String, on message: Message) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        let reacted = message.reactions.contains { $0.emoji == emoji && $0.reactorIds.contains(currentUserId) }
        if reacted {
            try await api.removeReaction(messageId: message.id, emoji: emoji)
        } else {
            try await api.addReaction(messageId: message.id, emoji: emoji)
        }
    }

    // MARK: Question cards

    /// Answers a question card (`POST actions/{id}/execute`), then shows the answered card at once
    /// from the response's metadata (the `message:updated` that follows carries the same). A 409
    /// `ALREADY_EXECUTED` that carries the card's current metadata applies it too, then throws.
    /// Throws `StoreError.readOnly` or `QuestionAnswerError`.
    @discardableResult
    func answerQuestion(_ message: Message, values: [String: QuestionAnswerValue]) async throws -> QuestionCard? {
        do {
            return try await answerQuestionReporting(message, values: values)
        } catch let refusal as QuestionRefusal {
            throw refusal.error
        }
    }

    /// `answerQuestion`, throwing `QuestionRefusal` (the server's message kept for the toast)
    /// instead of `QuestionAnswerError`.
    @discardableResult
    func answerQuestionReporting(_ message: Message, values: [String: QuestionAnswerValue]) async throws -> QuestionCard? {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        let version = message.questionCard?.confirmationVersion
        do throws(QuestionRefusal) {
            let result = try await api.answerQuestionReporting(messageId: message.id, values: values, expectedConfirmationVersion: version)
            applyActionMetadata(messageId: message.id, metadata: result.metadata)
            return QuestionCard(metadata: result.metadata)
        } catch {
            if let current = error.error.currentMetadata { applyActionMetadata(messageId: message.id, metadata: current) }
            throw error
        }
    }

    // MARK: Browse channels (§11)

    /// `POST channels/{id}/join`, then the socket room; the channel moves to Home and Joined and
    /// its open preview becomes the conversation.
    /// `applying` wraps the local change (the screen animates it).
    func joinChannel(_ channelId: String, applying: (() -> Void) -> Void = { $0() }) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        try await api.joinChannel(id: channelId)
        applying {
            channelList.noteJoined(channelId)
            endPreview(channelId: channelId)
        }
        await joinRoom(channelId)
        channelList.scheduleUnreadRefresh()
    }

    /// `POST channels/{id}/leave`, then out of the socket room; gone from Home and Unread, its
    /// conversation stores (and pending sends) dropped.
    func leaveChannel(_ channelId: String) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        try await api.leaveChannel(id: channelId)
        await leaveRoom(channelId)
        channelList.noteLeft(channelId)
        forgetConversation(channelId: channelId)
        activity.scheduleRefresh()
    }

    // MARK: Home rows (§19.1)

    /// Home's Read / Unread: optimistic. When the write fails the row's unread is put back, unless
    /// something newer changed it meanwhile, and the server is asked. One that a later Read / Unread
    /// replaced leaves the row to that one.
    func setHomeRowRead(_ channelId: String, read: Bool) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        let before = channelList.unreadSnapshot(channelId)
        if read {
            channelList.noteLocallyReadAll(channelId: channelId, newest: channelList.newestSeq(channelId))
        } else {
            channelList.noteLocallyMarkedUnread(channelId: channelId)
        }
        let shown = channelList.unreadSnapshot(channelId)
        let api = self.api
        let ticket = readWrites.ask(channelId, read: read)
        do {
            if read {
                let landed: Bool? = try await readWrites.run(ticket) {
                    try await api.markChannelReadAll(channelId: channelId)
                    return true
                }
                guard landed != nil else { return }
            } else {
                let answer: MarkUnreadResult? = try await readWrites.run(ticket) {
                    try await api.markChannelUnread(channelId: channelId)
                }
                guard let result = answer else { return }
                if result.changedNothing {
                    channelList.restoreUnread(channelId, before, ifStill: shown)
                } else {
                    channelList.noteMarkedUnread(channelId: channelId, result: result)
                }
            }
        } catch {
            channelList.restoreUnread(channelId, before, ifStill: shown)
            channelList.scheduleUnreadRefresh()
            throw error
        }
        activity.scheduleRefresh()
    }

    /// Pin / Unpin a Home row: the whole pinned list written back (sidebar-order).
    func setHomeRowPinned(_ row: HomeRow, pinned: Bool) async throws {
        let next = HomeSections.toggledPins(
            homeExtras.pinned,
            row: row,
            pin: pinned,
            channelRows: channelList.channelRows,
            directMessageRows: channelList.directMessageRows,
            directMessages: channelList.directMessages
        )
        try await homeExtras.setPinned(next)
    }

    /// Mute / Unmute a Home row (channel or DM): optimistic, rolled back when refused.
    func setHomeRowMuted(_ channelId: String, muted: Bool) async throws {
        try await setChannelMuted(channelId, muted: muted)
    }

    /// Close conversation: the DM leaves Home until its next message (`hiddenDmIds`).
    func closeDirectMessage(_ channelId: String) async throws {
        try await homeExtras.closeDirectMessage(channelId)
    }

    /// Channel info's Mute toggle: optimistic, rolled back when the server refuses.
    func setChannelMuted(_ channelId: String, muted: Bool) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        let before = channelList.isMuted(channelId) ?? !muted
        channelList.setActivityMuted(channelId, muted)
        do {
            let answered = try await api.setChannelActivityMuted(channelId: channelId, muted: muted)
            channelList.setActivityMuted(channelId, answered)
        } catch {
            channelList.setActivityMuted(channelId, before)
            throw error
        }
    }

    /// The channel's members, creator first (and its member count noted).
    func channelMembers(_ channelId: String) async throws -> [ChannelMember] {
        let members = try await api.channelMembers(channelId: channelId)
        channelList.noteMemberCount(channelId, members.count)
        directory.learn(roster: members)
        return ChannelMember.ordered(members, creatorId: channelList.channel(id: channelId)?.createdById)
    }

    // MARK: Artifact Activity (§17.4)

    func markArtifactActivityRead(item: InboxItem) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        guard let objectId = item.artifactObjectId else { return }
        let requestId = ownActivityRequests.mint()
        let undo = activity.markLocally(item, read: true)
        do {
            try await api.markObjectActivityRead(serverId: serverId, objectId: objectId, requestId: requestId)
        } catch {
            activity.undo(undo)
            throw error
        }
    }

    func markArtifactActivityDone(item: InboxItem) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        guard let objectId = item.artifactObjectId else { return }
        let requestId = ownActivityRequests.mint()
        let undo = activity.markLocally(item, read: true)
        let throughSeq = item.doneFrontierSeq ?? item.latestActivitySeq.map(String.init)
        do {
            try await api.markObjectActivityDone(
                serverId: serverId,
                objectId: objectId,
                throughSeq: throughSeq,
                requestId: requestId
            )
        } catch {
            activity.undo(undo)
            throw error
        }
    }

    func markArtifactActivityUndone(item: InboxItem) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        guard let objectId = item.artifactObjectId else { return }
        let requestId = ownActivityRequests.mint()
        let undo = activity.markLocally(item, read: false)
        do {
            try await api.markObjectActivityUndone(serverId: serverId, objectId: objectId, requestId: requestId)
        } catch {
            activity.undo(undo)
            throw error
        }
    }

    @discardableResult
    func unfollowArtifactFromActivity(item: InboxItem) async -> Bool {
        guard !preferences.readOnly else { return false }
        guard let objectId = item.artifactObjectId else { return false }
        let undo = activity.removeLocally(item)
        do {
            let response = try await api.setArtifactSubscription(serverId: serverId, id: objectId, following: false)
            if var card = item.artifactSummary {
                card.following = response.following
                artifactSummaries.updateCard(card)
            }
            artifactsHome.scheduleRefresh()
            return true
        } catch {
            activity.undo(undo)
            if let apiError = error as? APIError, apiError.isArtifactsNotEnabled {
                artifactFlags.markArtifactsDisabled()
            }
            return false
        }
    }
}
