import Foundation

/// Read and unread writes, in the order they were asked: one at a time per conversation, and one
/// that is still waiting is dropped once the opposite is asked after it. A read that waits (the
/// server is busy, or others go first) would otherwise undo a later Mark as unread.
@MainActor
final class ReadWriteQueue {
    /// A write's place in the order, taken when it is asked.
    struct Ticket: Sendable {
        let channelId: String
        let read: Bool
        fileprivate let number: Int
    }

    private var count = 0
    private var lastRead: [String: Int] = [:]
    private var lastUnread: [String: Int] = [:]
    private var running: Set<String> = []
    private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]

    func ask(_ channelId: String, read: Bool) -> Ticket {
        count += 1
        if read { lastRead[channelId] = count } else { lastUnread[channelId] = count }
        return Ticket(channelId: channelId, read: read, number: count)
    }

    /// Sends the write when its turn comes. Nil: the opposite was asked since, so it was not sent,
    /// or how it ended no longer matters.
    func run<T: Sendable>(_ ticket: Ticket, _ write: @Sendable () async throws -> T) async throws -> T? {
        await takeTurn(ticket.channelId)
        defer { endTurn(ticket.channelId) }
        guard !isSuperseded(ticket) else { return nil }
        do {
            let value = try await write()
            return isSuperseded(ticket) ? nil : value
        } catch {
            if isSuperseded(ticket) { return nil }
            throw error
        }
    }

    private func isSuperseded(_ ticket: Ticket) -> Bool {
        let opposite = ticket.read ? lastUnread[ticket.channelId] : lastRead[ticket.channelId]
        return (opposite ?? 0) > ticket.number
    }

    private func takeTurn(_ channelId: String) async {
        if running.insert(channelId).inserted { return }
        await withCheckedContinuation { waiting[channelId, default: []].append($0) }
    }

    /// The turn goes straight to the next one waiting (`running` stays set).
    private func endTurn(_ channelId: String) {
        guard var queue = waiting[channelId], !queue.isEmpty else {
            running.remove(channelId)
            return
        }
        let next = queue.removeFirst()
        waiting[channelId] = queue.isEmpty ? nil : queue
        next.resume()
    }
}
