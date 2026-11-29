import Foundation
import Testing
import UIKit
@testable import Raft

// A server like Raft Community: `hideHumansFromMembers` lists only the caller in
// `servers/{id}/members`, messages carry no avatar, and people's photos come from channel rosters
// and member profiles.

private let chrisAvatar = "https://cdn.example.invalid/avatars/users/chris.webp"
private let wenyiAvatar = "https://cdn.example.invalid/avatars/users/wenyi.webp"
private let meAvatar = "https://cdn.example.invalid/avatars/users/me.webp"

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try RaftJSON.decode(T.self, from: Data(json.utf8))
}

private func message(id: String, sender: String, type: String = "user", avatar: String? = nil) throws -> Message {
    let avatarField = avatar.map { #","senderAvatarUrl":"\#($0)""# } ?? ""
    return try decode(Message.self, #"{"id":"\#(id)","senderType":"\#(type)","senderId":"\#(sender)","senderName":"\#(sender)","content":"hi"\#(avatarField)}"#)
}

/// A core whose server hides people: the member list is only `u-1` (the caller).
private func hiddenPeopleCore() -> TestCore {
    let core = TestCore(session: sampleSession())
    core.server.on("GET agents", .json(200, #"[{"id":"a-1","name":"ruby","avatarUrl":"pixel:robot"}]"#))
    core.server.on("GET servers/srv-1/members", .json(200, #"[{"userId":"u-1","name":"me","displayName":"Me","avatarUrl":"\#(meAvatar)"}]"#))
    return core
}

@MainActor
private func loadedDirectory(_ core: TestCore) async -> DirectoryStore {
    let directory = DirectoryStore(api: core.api, serverId: "srv-1")
    await directory.load()
    return directory
}

struct AvatarURLTests {
    @Test func onlyHTTPURLsArePhotos() {
        #expect(Persona.httpURL("https://cdn.raft.build/avatars/users/a.webp") != nil)
        #expect(Persona.httpURL("http://example.invalid/a.png") != nil)
        #expect(Persona.httpURL(nil) == nil)
        #expect(Persona.httpURL("") == nil)
        #expect(Persona.httpURL("pixel:robot") == nil)
        #expect(Persona.httpURL("/avatars/users/a.webp") == nil)
    }

    @Test func firstAvatarSkipsMissingAndNonPhotoCandidates() {
        #expect(DirectoryStore.firstAvatar([nil, "", "pixel:fox", chrisAvatar, wenyiAvatar]) == chrisAvatar)
        #expect(DirectoryStore.firstAvatar([nil, ""]) == nil)
        #expect(DirectoryStore.firstAvatar([]) == nil)
    }

    @Test func messageAndInboxDecodeSenderAvatar() throws {
        #expect(try message(id: "m1", sender: "u-2", avatar: chrisAvatar).senderAvatarUrl == chrisAvatar)
        #expect(try message(id: "m2", sender: "u-2").senderAvatarUrl == nil)
        let item = try decode(InboxItem.self, #"{"kind":"channel","channelId":"c1","lastMessageSenderType":"user","lastMessageSenderId":"u-2","senderAvatarUrl":"\#(chrisAvatar)"}"#)
        #expect(item.senderAvatarUrl == chrisAvatar)
    }

    @Test func avatarNeedsKeepsHumansAndTheirPhotos() {
        var needs = AvatarNeeds()
        needs.add(type: "user", id: "u-2", avatarURL: chrisAvatar)
        needs.add(type: "user", id: "u-3", avatarURL: nil)
        needs.add(type: "agent", id: "a-1", avatarURL: "pixel:robot")
        needs.add(type: "system", id: "system")
        needs.add(type: "user", id: "")
        needs.add(channel: "c1")
        needs.add(channel: "c1")
        needs.add(channel: nil)
        #expect(needs.people == ["u-2", "u-3"])
        #expect(needs.known == ["u-2": chrisAvatar])
        #expect(needs.channels == ["c1"])
    }
}

@MainActor
struct DirectoryAvatarTests {
    @Test func messageRowUsesTheDirectoryLikeTheReplyPreview() async throws {
        let core = hiddenPeopleCore()
        let directory = await loadedDirectory(core)
        let chris = try message(id: "m1", sender: "u-chris")
        // Not in the member list and no avatar in the message: the initials, as the bug showed.
        #expect(directory.persona(for: chris).imageURL == nil)
        // The reply preview's avatar, once seen, also serves the main row.
        let reply = ThreadReplyPreview(messageId: "r1", seq: 1, preview: "hi", senderId: "u-chris", senderType: "user", senderName: "Chris", senderAvatarUrl: chrisAvatar, createdAt: nil)
        directory.learn(replies: [reply])
        #expect(directory.persona(for: chris).imageURL?.absoluteString == chrisAvatar)
        #expect(directory.persona(type: "user", id: "u-chris", name: "Chris").imageURL?.absoluteString == chrisAvatar)
    }

    @Test func resolvesFromTheChannelRosterThenProfiles() async throws {
        let core = hiddenPeopleCore()
        core.server.on("GET channels/c1/members", .json(200, #"""
        {"humans":[{"id":"u-chris","name":"lichenkai","displayName":"Chris","avatarUrl":"\#(chrisAvatar)"},
                   {"id":"u-plain","name":"plain","avatarUrl":null}],
         "agents":[{"id":"a-1","name":"ruby","avatarUrl":"pixel:robot"}],"externalMembers":[]}
        """#))
        core.server.on("GET servers/srv-1/members/u-wenyi/profile", .json(200, #"{"userId":"u-wenyi","name":"huxijin","displayName":"wenyi","avatarUrl":"\#(wenyiAvatar)"}"#))
        core.server.on("GET servers/srv-1/members/u-none/profile", .json(200, #"{"userId":"u-none","name":"none","avatarUrl":null}"#))
        core.server.on("GET servers/srv-1/members/u-gone/profile", .json(404, #"{"error":"Not found","code":"not_found"}"#))
        let directory = await loadedDirectory(core)

        let people = ["u-1", "u-chris", "u-plain", "u-wenyi", "u-none", "u-gone"]
        await directory.resolveAvatars(userIds: people, channelIds: ["c1"])

        #expect(core.server.count("GET channels/c1/members") == 1)
        let profiles = core.server.requests.filter { $0.path.hasSuffix("/profile") }.map(\.path).sorted()
        #expect(profiles == ["servers/srv-1/members/u-gone/profile", "servers/srv-1/members/u-none/profile", "servers/srv-1/members/u-wenyi/profile"],
                "the caller (member list) and the roster's people are not asked for")
        #expect(core.server.requests("GET servers/srv-1/members/u-wenyi/profile").first?.header("X-Server-Id") == "srv-1")

        func image(_ id: String) -> String? { directory.persona(type: "user", id: id, name: id).imageURL?.absoluteString }
        #expect(image("u-1") == meAvatar)
        #expect(image("u-chris") == chrisAvatar)
        #expect(image("u-wenyi") == wenyiAvatar)
        // Truly without a photo: the initials stay.
        #expect(image("u-plain") == nil)
        #expect(image("u-none") == nil)
        #expect(image("u-gone") == nil)

        // Settled: asking again sends nothing.
        let before = core.server.requests.count
        await directory.resolveAvatars(userIds: people, channelIds: ["c1"])
        #expect(core.server.requests.count == before)
    }

    @Test func rosterIsSkippedWhenEveryoneIsKnown() async throws {
        let core = hiddenPeopleCore()
        let directory = await loadedDirectory(core)
        directory.learn(avatars: [(id: "u-chris", url: chrisAvatar)])
        await directory.resolveAvatars(userIds: ["u-1", "u-chris"], channelIds: ["c1"])
        #expect(core.server.count("GET channels/c1/members") == 0)
        #expect(!core.server.requests.contains { $0.path.hasSuffix("/profile") })
    }

    @Test func failedRequestsAreAskedAgain() async throws {
        let core = hiddenPeopleCore()
        core.server.on("GET channels/c1/members", replies: [.json(500, #"{"error":"boom"}"#), .json(200, #"{"humans":[{"id":"u-chris","name":"c","avatarUrl":"\#(chrisAvatar)"}]}"#)])
        core.server.on("GET servers/srv-1/members/u-chris/profile", replies: [.json(500, #"{"error":"boom"}"#), .json(200, #"{"userId":"u-chris","name":"c","avatarUrl":null}"#)])
        let directory = await loadedDirectory(core)

        await directory.resolveAvatars(userIds: ["u-chris"], channelIds: ["c1"])
        #expect(directory.persona(type: "user", id: "u-chris", name: "Chris").imageURL == nil)

        await directory.resolveAvatars(userIds: ["u-chris"], channelIds: ["c1"])
        #expect(core.server.count("GET channels/c1/members") == 2)
        #expect(directory.persona(type: "user", id: "u-chris", name: "Chris").imageURL?.absoluteString == chrisAvatar)
    }

    @Test func nothingIsAskedBeforeTheDirectoryLoads() async throws {
        let core = hiddenPeopleCore()
        let directory = DirectoryStore(api: core.api, serverId: "srv-1")
        await directory.resolveAvatars(userIds: ["u-chris"], channelIds: ["c1"])
        #expect(core.server.requests.isEmpty)
    }

    @Test func payloadAvatarWinsAndEmptyOneFallsBack() async throws {
        let core = hiddenPeopleCore()
        let directory = await loadedDirectory(core)
        directory.learn(avatars: [(id: "u-chris", url: chrisAvatar)])
        #expect(directory.persona(type: "user", id: "u-chris", name: "Chris", avatarURL: wenyiAvatar).imageURL?.absoluteString == wenyiAvatar)
        // Search sends null / empty avatars: the learned photo still shows.
        #expect(directory.persona(type: "user", id: "u-chris", name: "Chris", avatarURL: "").imageURL?.absoluteString == chrisAvatar)
        #expect(directory.persona(type: "user", id: "u-chris", name: "Chris", avatarURL: nil).imageURL?.absoluteString == chrisAvatar)
        // A payload's null never erases a learned photo.
        directory.learn(avatars: [(id: "u-chris", url: nil)])
        #expect(directory.avatarURL(forUser: "u-chris") == chrisAvatar)
    }

    @Test func agentsKeepTheirPixelFaces() async throws {
        let core = hiddenPeopleCore()
        let directory = await loadedDirectory(core)
        let persona = directory.persona(for: try message(id: "m1", sender: "a-1", type: "agent"))
        #expect(persona.kind == .agent)
        #expect(persona.pixelKey == "robot")
        #expect(persona.imageURL == nil)
    }

    @Test func agentsUseUploadedPhotoURLsAndRelativePaths() async throws {
        let photoURL = "https://cdn.example.invalid/avatars/srv-1/deadbeef.webp"
        let relativePath = "/api/avatars/srv-1/cafebabe.webp"
        let core = TestCore(session: sampleSession())
        core.server.on("GET agents", .json(200, """
        [
            {"id":"a-photo","name":"nova","displayName":"Nova","avatarUrl":"\(photoURL)"},
            {"id":"a-rel","name":"pico","displayName":"Pico","avatarUrl":"\(relativePath)"},
            {"id":"a-pixel","name":"ruby","displayName":"Ruby","avatarUrl":"pixel:fox"}
        ]
        """))
        core.server.on("GET servers/srv-1/members", .json(200, "[]"))
        let directory = await loadedDirectory(core)

        // Uploaded CDN photo overrides a stale pixel avatar on an older message.
        let stalePixelMsg = try message(id: "m1", sender: "a-photo", type: "agent", avatar: "pixel:robot")
        let photoPersona = directory.persona(for: stalePixelMsg)
        #expect(photoPersona.kind == .agent)
        #expect(photoPersona.imageURL?.absoluteString == photoURL)
        #expect(photoPersona.pixelKey == nil)

        // Relative /api/avatars/... path resolves against the environment's API origin.
        let relPersona = directory.persona(type: "agent", id: "a-rel", name: "Pico")
        #expect(relPersona.imageURL?.path == relativePath)
        #expect(relPersona.imageURL?.scheme == "https")
        #expect(relPersona.pixelKey == nil)

        // Pixel face overrides a stale photo URL on an older message once switched back on web.
        let stalePhotoMsg = try message(id: "m2", sender: "a-pixel", type: "agent", avatar: photoURL)
        let pixelPersona = directory.persona(for: stalePhotoMsg)
        #expect(pixelPersona.pixelKey == "fox")
        #expect(pixelPersona.imageURL == nil)

        // Mention candidates carry the agent's uploaded photo URL too.
        let novaMention = directory.mentionCandidates.first { $0.id == "a-photo" }
        #expect(novaMention?.persona.imageURL?.absoluteString == photoURL)
    }

    @Test func relativeURLHelperRejectsProtocolRelativeAndNonHTTP() {
        let base = URL(string: "https://raft.example.invalid/api")!
        #expect(Persona.httpURL("/api/avatars/srv-1/abc.webp", relativeTo: base)?.absoluteString == "https://raft.example.invalid/api/avatars/srv-1/abc.webp")
        #expect(Persona.httpURL("//evil.example.invalid/a.webp", relativeTo: base) == nil)
        #expect(Persona.httpURL("pixel:robot", relativeTo: base) == nil)
        #expect(Persona.httpURL("/api/avatars/srv-1/abc.webp", relativeTo: nil) == nil)
    }

    @Test func agentUpdatedRefreshesDirectoryAndInvalidatesAvatarCache() async throws {
        let oldPhoto = "https://cdn.example.invalid/avatars/srv-1/old.webp"
        let newPhoto = "https://cdn.example.invalid/avatars/srv-1/new.webp"
        let core = TestCore(session: sampleSession())
        core.server.on("GET agents", replies: [
            .json(200, #"[{"id":"a-1","name":"ruby","displayName":"Ruby","avatarUrl":"\#(oldPhoto)"}]"#),
            .json(200, #"[{"id":"a-1","name":"ruby","displayName":"Ruby","avatarUrl":"\#(newPhoto)"}]"#),
        ])
        core.server.on("GET servers/srv-1/members", .json(200, "[]"))
        let directory = await loadedDirectory(core)
        #expect(directory.persona(type: "agent", id: "a-1", name: "Ruby").imageURL?.absoluteString == oldPhoto)

        let oldURL = URL(string: oldPhoto)!
        let newURL = URL(string: newPhoto)!
        let oldBefore = AvatarImageCache.shared.version(for: oldURL)
        let newBefore = AvatarImageCache.shared.version(for: newURL)

        await directory.refreshAgents(updatedAgentId: "a-1")

        #expect(directory.persona(type: "agent", id: "a-1", name: "Ruby").imageURL?.absoluteString == newPhoto)
        #expect(AvatarImageCache.shared.version(for: oldURL) > oldBefore)
        #expect(AvatarImageCache.shared.version(for: newURL) > newBefore)
    }

    @Test func avatarImageCacheInvalidateClearsCacheAndBypassesURLCache() async throws {
        let cache = AvatarImageCache()
        let url = URL(string: "https://cdn.example.invalid/avatars/srv-1/same.webp")!
        let png = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).pngData { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        let policies = LockedPolicies()
        cache.fetch = { request in
            policies.append(request.cachePolicy)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (png, response)
        }

        let first = await cache.load(url)
        #expect(first != nil)
        #expect(cache.image(for: url) != nil)
        #expect(policies.values == [.useProtocolCachePolicy])

        // Cache hit does not fetch again.
        let hit = await cache.load(url)
        #expect(hit != nil)
        #expect(policies.values.count == 1)

        // Invalidate drops memory cache, bumps version, and forces reload ignoring local URLCache.
        let v0 = cache.version(for: url)
        cache.invalidate(url)
        #expect(cache.image(for: url) == nil)
        #expect(cache.version(for: url) == v0 + 1)

        let reloaded = await cache.load(url)
        #expect(reloaded != nil)
        #expect(policies.values == [.useProtocolCachePolicy, .reloadIgnoringLocalCacheData])
    }
}

private final class LockedPolicies: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [URLRequest.CachePolicy] = []

    var values: [URLRequest.CachePolicy] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func append(_ policy: URLRequest.CachePolicy) {
        lock.lock()
        storage.append(policy)
        lock.unlock()
    }
}
