import CryptoKit
import Foundation

/// Lightweight snapshot of a server's Home list (channels + DMs) persisted per `(accountId, serverId)`
/// so switching accounts renders the destination Home list immediately while live data refreshes.
struct HomeListSnapshot: Codable, Sendable, Equatable {
    static let currentVersion = 1

    var version: Int = currentVersion
    var channels: [Channel]
    var directMessages: [DirectMessageChannel]
    var savedAt: Date

    init(
        channels: [Channel],
        directMessages: [DirectMessageChannel],
        savedAt: Date = Date()
    ) {
        self.version = Self.currentVersion
        self.channels = channels
        self.directMessages = directMessages
        self.savedAt = savedAt
    }
}

/// Disk cache for Home lists, strictly partitioned by `(accountId, serverId)` under Caches.
/// Signing out an account removes that account's entire directory.
final class HomeListCache: Sendable {
    static let shared = HomeListCache()

    let baseDirectory: URL

    init(directory: URL = HomeListCache.defaultDirectory()) {
        self.baseDirectory = directory
    }

    static func defaultDirectory() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("raft-home-list-v1", isDirectory: true)
    }

    func load(accountId: String, serverId: String) -> HomeListSnapshot? {
        guard !accountId.isEmpty, !serverId.isEmpty else { return nil }
        let file = fileURL(accountId: accountId, serverId: serverId)
        guard let data = try? Data(contentsOf: file),
              let snapshot = try? JSONDecoder().decode(HomeListSnapshot.self, from: data),
              snapshot.version == HomeListSnapshot.currentVersion else {
            return nil
        }
        return snapshot
    }

    func save(_ snapshot: HomeListSnapshot, accountId: String, serverId: String) {
        guard !accountId.isEmpty, !serverId.isEmpty else { return }
        let dir = accountDirectory(accountId: accountId)
        let file = fileURL(accountId: accountId, serverId: serverId)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(snapshot)
            try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            // Cache writes are best effort.
        }
    }

    /// What was pinned and closed on Home, kept beside the list so its first frame is already in order.
    func loadOrder(accountId: String, serverId: String) -> SidebarOrder? {
        guard !accountId.isEmpty, !serverId.isEmpty,
              let data = try? Data(contentsOf: orderURL(accountId: accountId, serverId: serverId)) else { return nil }
        return try? JSONDecoder().decode(SidebarOrder.self, from: data)
    }

    func saveOrder(_ order: SidebarOrder, accountId: String, serverId: String) {
        guard !accountId.isEmpty, !serverId.isEmpty else { return }
        do {
            try FileManager.default.createDirectory(at: accountDirectory(accountId: accountId), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(order)
            try data.write(
                to: orderURL(accountId: accountId, serverId: serverId),
                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            )
        } catch {
            // Cache writes are best effort.
        }
    }

    /// Removes all cached Home lists for a single account (called on sign-out).
    func clear(accountId: String) {
        guard !accountId.isEmpty else { return }
        try? FileManager.default.removeItem(at: accountDirectory(accountId: accountId))
    }

    /// Removes all cached Home lists across all accounts.
    func clearAll() {
        try? FileManager.default.removeItem(at: baseDirectory)
    }

    private func accountDirectory(accountId: String) -> URL {
        baseDirectory.appendingPathComponent(Self.safeComponent(accountId), isDirectory: true)
    }

    private func fileURL(accountId: String, serverId: String) -> URL {
        accountDirectory(accountId: accountId)
            .appendingPathComponent(Self.safeComponent(serverId) + ".json")
    }

    private func orderURL(accountId: String, serverId: String) -> URL {
        accountDirectory(accountId: accountId)
            .appendingPathComponent(Self.safeComponent(serverId) + "-order.json")
    }

    private static func safeComponent(_ raw: String) -> String {
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
