import Foundation

/// Signed attachment URLs (`GET attachments/{id}/url`, short-lived) and downloaded copies for
/// Quick Look and the full-screen image viewer. One per workspace, owning a reusable ephemeral
/// `URLSession` (no shared cookies/cache) invalidated when the workspace stops or deallocates.
@MainActor
final class AttachmentStore {
    private final class SessionSlot: @unchecked Sendable {
        private let lock = NSLock()
        private let factory: @Sendable () -> URLSession
        private var managed: ManagedURLSession?
        private var invalidated = false

        init(factory: @escaping @Sendable () -> URLSession) {
            self.factory = factory
        }

        func acquire() -> ManagedURLSession? {
            lock.withLock {
                guard !invalidated else { return nil }
                if let managed { return managed }
                let created = ManagedURLSession(session: factory(), ownsSession: true)
                managed = created
                return created
            }
        }

        func invalidate() {
            let existing: ManagedURLSession? = lock.withLock {
                invalidated = true
                let current = managed
                managed = nil
                return current
            }
            existing?.invalidate()
        }

        var hasActiveSession: Bool {
            lock.withLock { managed != nil && !invalidated }
        }

        var isInvalidated: Bool {
            lock.withLock { invalidated }
        }
    }

    private let api: RaftAPI?
    private let sessionSlot: SessionSlot
    private var urls: [String: (url: URL, fetchedAt: Date)] = [:]
    private var files: [String: URL] = [:]
    private var inFlight: [String: Task<URL, Error>] = [:]

    init(
        api: RaftAPI?,
        sessionFactory: @escaping @Sendable () -> URLSession = CoreServices.makeIsolatedURLSession
    ) {
        self.api = api
        self.sessionSlot = SessionSlot(factory: sessionFactory)
    }

    deinit {
        sessionSlot.invalidate()
    }

    var hasActiveDownloadSession: Bool { sessionSlot.hasActiveSession }
    var isInvalidated: Bool { sessionSlot.isInvalidated }

    /// Cancels in-flight attachment downloads and invalidates the reusable `URLSession` (called on
    /// workspace teardown, account switch, and sign-out).
    func invalidate() {
        sessionSlot.invalidate()
        for task in inFlight.values { task.cancel() }
        inFlight.removeAll()
        urls.removeAll()
        files.removeAll()
    }

    /// The original file's URL, reused for five minutes.
    func url(for id: String) async throws -> URL {
        if let cached = urls[id], Date().timeIntervalSince(cached.fetchedAt) < 300 { return cached.url }
        guard let api else { throw StoreError.notReady }
        let signed = try await api.attachmentURL(id: id)
        urls[id] = (signed.url, Date())
        return signed.url
    }

    /// Signed URLs for several attachments at once (`POST attachments/urls`, 50 ids per call;
    /// its items carry no `expiresAt`, so they are kept for the same five minutes). Ids the batch
    /// leaves out are asked one by one.
    @discardableResult
    func prefetchURLs(for ids: [String]) async -> [String: URL] {
        var result: [String: URL] = [:]
        var missing: [String] = []
        var missingSet = Set<String>()
        let now = Date()
        for id in ids {
            if let cached = urls[id], now.timeIntervalSince(cached.fetchedAt) < 300 {
                result[id] = cached.url
            } else if missingSet.insert(id).inserted {
                missing.append(id)
            }
        }
        guard let api, !missing.isEmpty else { return result }
        for start in stride(from: 0, to: missing.count, by: 50) {
            let chunk = Array(missing[start..<min(start + 50, missing.count)])
            let chunkSet = Set(chunk)
            if let batch = try? await api.attachmentURLs(ids: chunk) {
                let fetchedAt = Date()
                for item in batch {
                    guard let id = item.id, chunkSet.contains(id) else { continue }
                    urls[id] = (item.url, fetchedAt)
                    result[id] = item.url
                }
            }
        }
        let stillMissing = missing.filter { result[$0] == nil }
        if !stillMissing.isEmpty {
            await withTaskGroup(of: (String, URL?).self) { group in
                for id in stillMissing {
                    group.addTask {
                        let signed = try? await api.attachmentURL(id: id)
                        return (id, signed?.url)
                    }
                }
                let fetchedAt = Date()
                for await (id, signedURL) in group {
                    if let signedURL {
                        urls[id] = (signedURL, fetchedAt)
                        result[id] = signedURL
                    }
                }
            }
        }
        return result
    }

    nonisolated static func tempAttachmentsDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "attachments", directoryHint: .isDirectory)
    }

    nonisolated static func cleanupTempDirectory() {
        try? FileManager.default.removeItem(at: tempAttachmentsDirectory())
    }

    /// A local copy named like the attachment (Quick Look needs a file and uses its extension).
    func localFile(for attachment: MessageAttachment) async throws -> URL {
        guard !sessionSlot.isInvalidated else { throw URLError(.cancelled) }
        if let file = files[attachment.id], FileManager.default.fileExists(atPath: file.path) { return file }
        if let task = inFlight[attachment.id] { return try await task.value }
        let remote = try await url(for: attachment.id)
        guard let managed = sessionSlot.acquire() else { throw URLError(.cancelled) }
        let attachmentId = attachment.id
        let filename = attachment.filename
        let task = Task<URL, Error> {
            var request = URLRequest(url: remote)
            request.httpShouldHandleCookies = false
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (destination, _) = try await managed.download(for: request) { temporary, _ in
                let folder = Self.tempAttachmentsDirectory().appending(path: attachmentId, directoryHint: .isDirectory)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let name = filename.isEmpty ? attachmentId : filename.replacingOccurrences(of: "/", with: "_")
                let destination = folder.appending(path: name)
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: temporary, to: destination)
                return destination
            }
            return destination
        }
        inFlight[attachment.id] = task
        defer { inFlight[attachment.id] = nil }
        let file = try await task.value
        guard !sessionSlot.isInvalidated else { throw URLError(.cancelled) }
        files[attachment.id] = file
        return file
    }

    #if DEBUG
    /// Preview gallery: a local file stands in for the download.
    func debugSeed(file: URL, for id: String) {
        files[id] = file
    }
    #endif
}
