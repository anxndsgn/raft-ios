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
        var waiting = channelIds.makeIterator()
        var newest: [String: Int64] = [:]
        var failedIds: [String] = []
        var firstError: (any Error)?
        await withTaskGroup(of: (String, (any Error)?).self) { group in
            for _ in 0..<Self.markReadsInFlight {
                guard let id = waiting.next() else { break }
                newest[id] = channelList.newestSeq(id)
                group.addTask { (id, await Self.readAll(id, api: api)) }
            }
            while let (id, error) = await group.next() {
                if let error {
                    failedIds.append(id)
                    firstError = firstError ?? error
                } else {
                    channelList.noteLocallyReadAll(channelId: id, newest: newest[id])
                }
                if let next = waiting.next() {
                    newest[next] = channelList.newestSeq(next)
                    group.addTask { (next, await Self.readAll(next, api: api)) }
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

    /// `read-all` of one conversation; the error when it failed.
    private nonisolated static func readAll(_ channelId: String, api: RaftAPI) async -> (any Error)? {
        do {
            try await api.markChannelReadAll(channelId: channelId)
            return nil
        } catch {
            return error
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
        do {
            if read {
                try await api.markChannelReadAll(channelId: scope)
                channelList.noteLocallyReadAll(channelId: scope, newest: newest)
            } else {
                try await api.markChannelUnread(channelId: scope)
            }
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

    /// Home's Read / Unread: optimistic, the row's unread put back when the write fails.
    func setHomeRowRead(_ channelId: String, read: Bool) async throws {
        guard !preferences.readOnly else { throw StoreError.readOnly }
        let before = channelList.unreadSnapshot(channelId)
        if read {
            channelList.noteLocallyReadAll(channelId: channelId, newest: channelList.newestSeq(channelId))
        } else {
            channelList.noteLocallyMarkedUnread(channelId: channelId)
        }
        do {
            if read {
                try await api.markChannelReadAll(channelId: channelId)
            } else {
                let result = try await api.markChannelUnread(channelId: channelId)
                if result.changedNothing {
                    channelList.restoreUnread(channelId, before)
                } else {
                    channelList.noteMarkedUnread(channelId: channelId, result: result)
                }
            }
        } catch {
            channelList.restoreUnread(channelId, before)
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
