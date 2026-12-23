import Foundation

/// Clears cross-account in-memory/temp caches on every account switch and purges all persistent
/// per-account data on sign-out.
enum AccountDataCleaner {
    /// Drops process-wide transient caches and temp directories so switching accounts never leaks
    /// avatars, images, diagrams, message markup, or exported files from the previous account.
    @MainActor
    static func clearTransientCaches() {
        ArtifactViewerKeepAlivePool.shared.clearAll()
        AvatarImageCache.shared.clear()
        ServerAvatar.clearCache()
        SlotAvatar.clearCache()
        MoreTabImage.clearCache()
        RaftImageCache.shared.clear()
        LocalSendImages.shared.clear()
        MermaidRenderer.shared.clear()
        MessageMarkup.clearCache()
        QuoteDisplay.clearCache()
        LitextMarkup.clearCache()
        TableTextLayout.clearCache()
        CodeTextLayout.clearCache()
        TaskPageModel.clearReadSources()
        DirectMessageOpens.cancelAll()
        AttachmentStore.cleanupTempDirectory()
        ArtifactDownloadHandler.cleanupTempDirectory()
        MermaidActions.cleanupTempDirectory()
        URLCache.shared.removeAllCachedResponses()
    }

    /// Removes persistent per-account state when an account is signed out and removed from the device.
    @MainActor
    static func purgeAccountData(accountId: String, defaults: UserDefaults = .standard) async {
        guard !accountId.isEmpty else { return }
        HomeListCache.shared.clear(accountId: accountId)
        purgeUserDefaults(accountId: accountId, defaults: defaults)
        await ArtifactViewerKeepAlivePool.removeWebsiteDataStore(forAccountId: accountId)
    }

    /// Removes all per-account keys from `defaults` without touching other accounts or global settings.
    static func purgeUserDefaults(accountId: String, defaults: UserDefaults = .standard) {
        guard !accountId.isEmpty else { return }
        let exactKeys = [
            "raft.activity.filter.\(accountId)",
            "raft.usageRange.\(accountId)",
        ]
        for key in exactKeys {
            defaults.removeObject(forKey: key)
        }
        let prefixes = [
            "computers.offlineCollapsed.\(accountId).",
            "raft.tasks.\(accountId).",
            "raft.createAgent.lastMachine.\(accountId).",
            "raft.createAgent.lastRuntime.\(accountId).",
            "raft.search.recent.\(accountId).",
            "raft.artifacts.settledObserved.\(accountId).",
            "raft.artifacts.home.prefs.\(accountId).",
        ]
        let existingKeys = Array(defaults.dictionaryRepresentation().keys)
        for key in existingKeys where prefixes.contains(where: { key.hasPrefix($0) }) {
            defaults.removeObject(forKey: key)
        }
    }
}
