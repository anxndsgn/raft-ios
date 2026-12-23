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

    /// Forgets the cached URL, so the next `url(for:)` signs a new one (the old one was refused).
    func forgetURL(for id: String) {
        urls[id] = nil
    }

    /// The storage answered, but not with the file (an expired signature answers 403 with an XML
    /// error body, which must never be kept as the file).
    struct DownloadRefused: Error, Equatable {
        var status: Int
    }

    /// A local copy named like the attachment (Quick Look needs a file and uses its extension).
    /// Only a 2xx download is kept. A refused one is asked for once more with a newly signed URL;
    /// after any failure the next call signs a new one too.
    func localFile(for attachment: MessageAttachment) async throws -> URL {
        guard !sessionSlot.isInvalidated else { throw URLError(.cancelled) }
        let id = attachment.id
        if let file = files[id], FileManager.default.fileExists(atPath: file.path) { return file }
        if let task = inFlight[id] { return try await task.value }
        let filename = attachment.filename
        let task = Task<URL, Error> {
            do {
                return try await self.download(id: id, filename: filename)
            } catch is DownloadRefused {
                try Task.checkCancellation()
                self.forgetURL(for: id)
                return try await self.download(id: id, filename: filename)
            }
        }
        inFlight[id] = task
        defer { inFlight[id] = nil }
        do {
            let file = try await task.value
            guard !sessionSlot.isInvalidated else { throw URLError(.cancelled) }
            files[id] = file
            return file
        } catch {
            forgetURL(for: id)
            throw error
        }
    }

    private func download(id: String, filename: String) async throws -> URL {
        let remote = try await url(for: id)
        guard let managed = sessionSlot.acquire() else { throw URLError(.cancelled) }
        var request = URLRequest(url: remote)
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (destination, _) = try await managed.download(for: request) { temporary, response in
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw DownloadRefused(status: http.statusCode)
            }
            let folder = Self.tempAttachmentsDirectory().appending(path: id, directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let name = filename.isEmpty ? id : filename.replacingOccurrences(of: "/", with: "_")
            let destination = folder.appending(path: name)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: temporary, to: destination)
            return destination
        }
        return destination
    }

    #if DEBUG
    /// Preview gallery: a local file stands in for the download.
    func debugSeed(file: URL, for id: String) {
        files[id] = file
    }
    #endif
}
