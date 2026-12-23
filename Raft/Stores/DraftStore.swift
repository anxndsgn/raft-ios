import Foundation
import Observation

/// What Home says of a conversation's draft: its text on one line, or how many files it has.
struct DraftPreview: Equatable, Sendable {
    var text: String
    var attachments: Int

    /// The line after "Draft: ".
    var line: String {
        text.isEmpty ? L10n.f("home_draft_attachments", "%1$lld attachments", attachments) : text
    }

    /// "Draft: …", as VoiceOver reads it.
    var spoken: String { Self.prefix + line }

    static var prefix: String { L10n.t("home_draft_prefix", "Draft: ") }

    /// `text` on one line, cut well past what a row can show.
    static func oneLine(_ text: String) -> String {
        text.prefix(400).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// A draft's or an unsent message's file: its data is in the store's folder, under `id`.
struct SavedFile: Codable, Equatable, Sendable {
    var id: UUID
    var filename: String
    var mimeType: String
}

struct SavedDraft: Codable, Equatable, Sendable {
    var text: String
    var quote: ComposerQuote?
    var mentions: [MessageMention]
    var asTask: Bool
    var files: [SavedFile]
    /// The channel its files are uploaded to.
    var uploadChannelId: String?

    var preview: DraftPreview {
        var line = DraftPreview.oneLine(text)
        if line.isEmpty, files.isEmpty, let quote { line = DraftPreview.oneLine(quote.excerpt) }
        return DraftPreview(text: line, attachments: files.count)
    }
}

/// A message sent from here that the server has not confirmed: kept with its client id, so a
/// Retry after a relaunch is the same message to the server.
struct SavedSend: Codable, Equatable, Sendable {
    /// Where its row is drawn (`DraftStore.Place`).
    var place: String
    var randomId: String
    var channelId: String
    var content: String
    var mentions: [MessageMention]
    var createdAt: Date
    var attachmentIds: [String]
    var attachmentNames: [String]
    var files: [SavedFile]
    var asTask: Bool
    var resolvedQuotes: [String: ResolvedQuote]?
}

private struct SavedState: Codable, Equatable, Sendable {
    var drafts: [String: SavedDraft] = [:]
    var sends: [SavedSend] = []

    var fileIds: Set<UUID> {
        Set(drafts.values.flatMap { $0.files.map(\.id) } + sends.flatMap { $0.files.map(\.id) })
    }
}

/// The folder of one account on one server. Everything runs in order on one queue, so what a
/// store reads is what the one before it wrote.
private struct DraftFolder: Sendable {
    let url: URL

    static let queue = DispatchQueue(label: "raft.drafts", qos: .userInitiated)
    /// Readable after the first unlock: a draft may be saved just as the phone is locked.
    private static let writing: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]

    private var stateURL: URL { url.appendingPathComponent("state.json") }
    private var filesURL: URL { url.appendingPathComponent("files", isDirectory: true) }
    func fileURL(_ id: UUID) -> URL { filesURL.appendingPathComponent(id.uuidString.lowercased()) }

    private func makeFolders() throws {
        try FileManager.default.createDirectory(
            at: filesURL,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
    }

    /// Nil when nothing was ever saved. Throws when it is there and cannot be read now.
    func read() throws -> SavedState? {
        guard FileManager.default.fileExists(atPath: stateURL.path) else { return nil }
        let data = try Data(contentsOf: stateURL)
        // A file no version of this app can read is no draft: start again.
        return try? JSONDecoder().decode(SavedState.self, from: data)
    }

    func write(_ state: SavedState) throws {
        try makeFolders()
        try JSONEncoder().encode(state).write(to: stateURL, options: Self.writing)
    }

    func write(_ data: Data, id: UUID) throws {
        try makeFolders()
        try data.write(to: fileURL(id), options: Self.writing)
    }

    func removeFiles(except kept: Set<UUID>) {
        let names = Set(kept.map { $0.uuidString.lowercased() })
        let found = (try? FileManager.default.contentsOfDirectory(at: filesURL, includingPropertiesForKeys: nil)) ?? []
        for file in found where !names.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

/// The drafts and the unsent messages of one account on one server, in memory and on disk
/// (Application Support). The composers and the pending rows stay the truth while the app runs;
/// a write that fails is tried again with the next one and never touches them.
@MainActor
@Observable
final class DraftStore {
    /// Where an unsent message's row is drawn.
    enum Place {
        static func channel(_ id: String) -> String { "c:\(id)" }
        /// Replies whose thread did not exist yet.
        static func newThread(parentMessageId: String) -> String { "t:\(parentMessageId)" }
    }

    /// The drafts by composer key (`chat:<channelId>`, `thread:<parentMessageId>`), for Home.
    private(set) var previews: [String: DraftPreview] = [:]

    @ObservationIgnored private var state = SavedState()
    /// What the folder has (or was asked to have).
    @ObservationIgnored private var saved = SavedState()
    @ObservationIgnored private let folder: DraftFolder?
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private var isClosed = false
    /// Composers changed since the last save.
    @ObservationIgnored private var changed: [String: ComposerModel] = [:]
    @ObservationIgnored private var changedSince: Date?
    /// Files the folder has (or was asked to have), and the ones it still needs.
    @ObservationIgnored private var written: Set<UUID> = []
    @ObservationIgnored private var unwritten: [UUID: Data] = [:]
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var cleanTask: Task<Void, Never>?

    /// How long typing has stopped when the draft is saved, and the longest it waits while it
    /// goes on.
    static let saveDelay: TimeInterval = 0.5
    static let longestWait: TimeInterval = 3
    /// Files nothing uses go after this long: longer than a deleted message's Undo.
    static let cleanDelay: Duration = .seconds(15)

    /// Nil: in memory alone (previews, tests).
    init(folder url: URL? = nil) {
        folder = url.map(DraftFolder.init(url:))
        if folder == nil { isLoaded = true }
        load()
        clean(after: .seconds(2))
    }

    /// Something not sent is held here.
    var isEmpty: Bool { state.drafts.isEmpty && state.sends.isEmpty && changed.values.allSatisfy { !$0.hasKeptDraft } }

    /// Home's line for a conversation; nil without a draft.
    func preview(channelId: String) -> DraftPreview? { previews["chat:\(channelId)"] }

    // MARK: Disk

    /// Reads the folder. Before the phone's first unlock it cannot be read: tried again by the
    /// next save, which then adds to what is there instead of replacing it.
    private func load() {
        guard !isLoaded, let folder else { return }
        let result = DraftFolder.queue.sync { Result { try folder.read() } }
        guard case .success(let found) = result else { return }
        isLoaded = true
        guard let found else { return }
        saved = found
        written.formUnion(found.fileIds)
        state.drafts = found.drafts.merging(state.drafts) { _, mine in mine }
        let mine = Set(state.sends.map(\.randomId))
        state.sends = found.sends.filter { !mine.contains($0.randomId) } + state.sends
        publish()
    }

    private func publish() {
        let next = state.drafts.mapValues(\.preview)
        if next != previews { previews = next }
    }

    /// Saves everything now; `wait` holds until it is on disk (the app is leaving the screen).
    func flush(wait: Bool = false) {
        saveTask?.cancel()
        saveTask = nil
        collect()
        save()
        if wait, folder != nil { DraftFolder.queue.sync {} }
    }

    /// The changed composers' drafts, taken as they are now.
    private func collect() {
        guard !isClosed, !changed.isEmpty else { return }
        for (key, composer) in changed {
            state.drafts[key] = Self.draft(of: composer)
        }
        changed = [:]
        changedSince = nil
        publish()
    }

    private static func draft(of composer: ComposerModel) -> SavedDraft? {
        guard composer.hasKeptDraft else { return nil }
        return SavedDraft(
            text: composer.text,
            quote: composer.quote,
            mentions: composer.resolvedMentions,
            asTask: composer.asTask,
            files: composer.attachments.map { SavedFile(id: $0.id, filename: $0.filename, mimeType: $0.mimeType) },
            uploadChannelId: composer.uploadChannelId
        )
    }

    private func save() {
        guard !isClosed, let folder else { return }
        load()
        guard isLoaded else { return }
        for (id, data) in unwritten {
            unwritten[id] = nil
            written.insert(id)
            DraftFolder.queue.async { [weak self] in
                do { try folder.write(data, id: id) } catch {
                    Task { @MainActor [weak self] in self?.fileFailed(id, data: data) }
                }
            }
        }
        guard state != saved else { return }
        let next = state
        saved = next
        DraftFolder.queue.async { [weak self] in
            do { try folder.write(next) } catch {
                Task { @MainActor [weak self] in self?.stateFailed(next) }
            }
        }
        clean(after: Self.cleanDelay)
    }

    private func fileFailed(_ id: UUID, data: Data) {
        guard !isClosed, state.fileIds.contains(id) else { return }
        written.remove(id)
        unwritten[id] = data
    }

    /// Not on disk after all: the next change or flush writes it again.
    private func stateFailed(_ failed: SavedState) {
        if saved == failed { saved = SavedState() }
    }

    /// Removes the files no draft and no unsent message uses.
    private func clean(after delay: Duration) {
        guard folder != nil else { return }
        cleanTask?.cancel()
        cleanTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.cleanNow()
        }
    }

    func cleanNow() {
        guard isLoaded, !isClosed, let folder else { return }
        collect()
        let kept = state.fileIds
        written.formIntersection(kept)
        DraftFolder.queue.async { folder.removeFiles(except: kept) }
    }

    /// The account was signed out: nothing is kept, and nothing is written from now on.
    func close() {
        isClosed = true
        saveTask?.cancel()
        cleanTask?.cancel()
        changed = [:]
        unwritten = [:]
        state = SavedState()
        publish()
    }

    // MARK: Drafts

    /// `composer` (the one of `key`) changed: saved once typing stops; a sent or emptied one, and
    /// a file added or removed, at once.
    func noteChange(_ composer: ComposerModel, key: String) {
        guard !isClosed else { return }
        changed[key] = composer
        let held = state.drafts[key]
        if composer.hasKeptDraft { keepFiles(of: composer) }
        if composer.hasKeptDraft != (held != nil) || composer.attachments.map(\.id) != (held?.files.map(\.id) ?? []) {
            collect()
            scheduleSave(after: 0)
            return
        }
        let since = changedSince ?? Date()
        changedSince = since
        let left = Self.longestWait - Date().timeIntervalSince(since)
        scheduleSave(after: max(0, min(Self.saveDelay, left)))
    }

    private func keepFiles(of composer: ComposerModel) {
        guard folder != nil else { return }
        for item in composer.attachments where !written.contains(item.id) && unwritten[item.id] == nil {
            unwritten[item.id] = item.data
        }
    }

    private func scheduleSave(after delay: TimeInterval) {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// The composer of a draft saved before, its files uploading again; nil without one.
    func composer(forKey key: String, api: RaftAPI, readOnly: Bool) -> ComposerModel? {
        guard let draft = state.drafts[key] else { return nil }
        let composer = ComposerModel()
        composer.text = draft.text
        composer.quote = draft.quote
        composer.mentions = draft.mentions
        composer.asTask = draft.asTask
        composer.restore(files(draft.files), channelId: draft.uploadChannelId, api: api, readOnly: readOnly, uploads: true)
        return composer
    }

    /// The files' data, mapped rather than read; a file that is not there is left out.
    private func files(_ list: [SavedFile]) -> [(id: UUID, file: UploadFile)] {
        guard let folder, !list.isEmpty else { return [] }
        DraftFolder.queue.sync {}
        return list.compactMap { item in
            let data = unwritten[item.id] ?? (try? Data(contentsOf: folder.fileURL(item.id), options: .mappedIfSafe))
            return data.map { (item.id, UploadFile(filename: item.filename, mimeType: item.mimeType, data: $0)) }
        }
    }

    // MARK: Unsent messages

    /// A list of pending rows changed: its new and changed rows are kept, the ones it no longer
    /// has (sent, or deleted) are dropped.
    func sendsChanged(from old: [PendingSend], to new: [PendingSend], place: String) {
        guard !isClosed else { return }
        let left = Set(new.map(\.randomId))
        let gone = Set(old.map(\.randomId)).subtracting(left)
        // A first reply moves to its new thread's list: the row dropped here is only this place's.
        state.sends.removeAll { $0.place == place && gone.contains($0.randomId) }
        for item in new {
            let next = Self.send(item, place: place)
            if let index = state.sends.firstIndex(where: { $0.randomId == item.randomId }) {
                state.sends[index] = next
            } else {
                state.sends.append(next)
            }
        }
        scheduleSave(after: 0)
    }

    private static func send(_ item: PendingSend, place: String) -> SavedSend {
        SavedSend(
            place: place,
            randomId: item.randomId,
            channelId: item.channelId,
            content: item.content,
            mentions: item.mentions,
            createdAt: item.createdAt,
            attachmentIds: item.attachmentIds,
            attachmentNames: item.attachmentNames,
            files: item.attachments.compactMap { file in
                LocalSendImages.fileId(file.id).map { SavedFile(id: $0, filename: file.filename, mimeType: file.mimeType) }
            },
            asTask: item.asTask,
            resolvedQuotes: item.resolvedQuotes
        )
    }

    /// The unsent messages of `place`, all "Not sent": the ones on their way when the app closed
    /// may or may not have arrived, and only the person sends them again. With their files, which
    /// a Retry uploads again.
    func unsent(place: String, api: RaftAPI) -> [(item: PendingSend, files: ComposerModel?)] {
        state.sends.filter { $0.place == place }.map { saved in
            var item = PendingSend(
                randomId: saved.randomId,
                channelId: saved.channelId,
                content: saved.content,
                mentions: saved.mentions,
                state: .failed(L10n.t("ios_not_sent", "Not sent")),
                createdAt: saved.createdAt,
                attachmentIds: saved.attachmentIds,
                attachmentNames: saved.attachmentNames,
                asTask: saved.asTask,
                resolvedQuotes: saved.resolvedQuotes
            )
            let found = files(saved.files)
            guard !found.isEmpty else { return (item, nil) }
            let composer = ComposerModel()
            composer.restore(found, channelId: saved.channelId, api: api, readOnly: false, uploads: false)
            item.attachments = composer.localAttachments()
            return (item, composer)
        }
    }

    /// The conversations are gone (the person left the channel).
    func dropSends(places: Set<String>) {
        guard state.sends.contains(where: { places.contains($0.place) }) else { return }
        state.sends.removeAll { places.contains($0.place) }
        scheduleSave(after: 0)
    }
}

/// Every account's drafts on this device, one folder per account and server. A store lives as
/// long as the app: a switch back finds what the last workspace's sends changed meanwhile.
@MainActor
final class DraftVault {
    static let standard = DraftVault(root: URL.applicationSupportDirectory.appendingPathComponent("Drafts", isDirectory: true))

    private let root: URL?
    private var stores: [String: [String: DraftStore]] = [:]

    /// Nil: in memory alone.
    init(root: URL?) { self.root = root }

    func store(accountId: String, serverId: String) -> DraftStore {
        if let store = stores[accountId]?[serverId] { return store }
        let store = DraftStore(folder: folder(accountId)?.appendingPathComponent(Self.name(serverId), isDirectory: true))
        stores[accountId, default: [:]][serverId] = store
        return store
    }

    func flush(wait: Bool) {
        for store in stores.values.flatMap(\.values) { store.flush() }
        if wait { DraftFolder.queue.sync {} }
    }

    /// Sign-out: the account's drafts and unsent messages go, on every server.
    func purge(accountId: String) {
        guard !accountId.isEmpty else { return }
        for store in (stores.removeValue(forKey: accountId) ?? [:]).values { store.close() }
        guard let folder = folder(accountId) else { return }
        DraftFolder.queue.async { try? FileManager.default.removeItem(at: folder) }
    }

    private func folder(_ accountId: String) -> URL? {
        root?.appendingPathComponent(Self.name(accountId), isDirectory: true)
    }

    /// An id as a folder's name.
    private static func name(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "_"
    }
}
