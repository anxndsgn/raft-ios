import Foundation
import Testing
@testable import Raft

// §19.2 member profile, §19.5 Edit channel, §19.6 channel member management.

// MARK: Fixtures

private let allCapabilities = #"{"editChannelMetadata":true,"archiveChannels":true,"deleteChannels":false,"changeChannelVisibility":true,"manageVisitorAccess":false,"federateChannels":false,"addChannelMembers":true,"removeChannelMembers":true,"changeChannelMemberRoles":true}"#

/// c1 general (joined, full capabilities, 5 members), c2 research (joined, no capabilities field).
private let managedChannelsJSON = #"""
[{"id":"c1","name":"general","type":"channel","joined":true,"memberCount":5,"channelRole":"admin","channelAdminBasis":"channel_role","channelCapabilities":\#(allCapabilities)},
 {"id":"c2","name":"research","type":"channel","joined":true}]
"""#

private func decodeChannel(_ json: String) -> Channel {
    try! RaftJSON.decode(Channel.self, from: Data(json.utf8))
}

private func roster(_ json: String) -> [ChannelMember] {
    try! RaftJSON.decode(ChannelRoster.self, from: Data(json.utf8)).members
}

private func httpError(_ status: Int, _ body: String) -> APIError {
    .http(status: status, body: try? RaftJSON.decode(ServerErrorBody.self, from: Data(body.utf8)), traceId: nil)
}

private func human(_ id: String, _ name: String, server: String? = "member", channel: String? = "member", basis: String? = nil, canChange: Bool? = nil) -> ChannelMember {
    ChannelMember(id: id, kind: .human, name: name, serverRole: server, channelRole: channel, effectiveChannelRole: channel, channelAdminBasis: basis, canChangeChannelRole: canChange)
}

private func agent(_ id: String, _ name: String) -> ChannelMember {
    ChannelMember(id: id, kind: .agent, name: name)
}

@MainActor
private func managedWorkspace(_ core: TestCore, readOnly: Bool = false) async -> Workspace {
    core.server.on("GET channels", .json(200, managedChannelsJSON))
    core.server.on("GET channels/dm", .json(200, "[]"))
    core.server.on("GET channels/unread", .json(200, #"{"channels":{},"threadUnread":{}}"#))
    let workspace = Workspace(serverId: "srv-1", currentUserId: "u-1", api: core.api, preferences: .inMemory(readOnly: readOnly), realtime: FakeRealtime())
    await workspace.channelList.load()
    return workspace
}

// MARK: §19.5 name rule and draft

struct ChannelNameRuleTests {
    @Test func acceptsLettersOfAnyScriptThenLettersNumbersDashUnderscore() {
        #expect(ChannelNameProblem.check("general") == nil)
        #expect(ChannelNameProblem.check("设计-2026_v2") == nil)
        #expect(ChannelNameProblem.check("Équipe") == nil)
        #expect(ChannelNameProblem.check("a") == nil)
        // Trimmed first.
        #expect(ChannelNameProblem.check("  design  ") == nil)
    }

    @Test func refusesEmptyDigitFirstSpacesAndSymbols() {
        #expect(ChannelNameProblem.check("") == .required)
        #expect(ChannelNameProblem.check("   ") == .required)
        #expect(ChannelNameProblem.check("2026-plans") == .pattern)
        #expect(ChannelNameProblem.check("-design") == .pattern)
        #expect(ChannelNameProblem.check("_design") == .pattern)
        #expect(ChannelNameProblem.check("my channel") == .pattern)
        #expect(ChannelNameProblem.check("design!") == .pattern)
        #expect(ChannelNameProblem.check("design.v2") == .pattern)
    }

    @Test func countsUTF16UnitsLikeTheServerUpToThirtyTwo() {
        #expect(ChannelNameProblem.check("a" + String(repeating: "b", count: 31)) == nil)
        #expect(ChannelNameProblem.check("a" + String(repeating: "b", count: 32)) == .tooLong)
        // 16 astral letters are 32 UTF-16 units (JS length): allowed; one more is not.
        let astral = String(repeating: "𝒜", count: 16)
        #expect(ChannelNameProblem.check(astral) == nil)
        #expect(ChannelNameProblem.check(astral + "a") == .tooLong)
    }
}

struct ChannelEditDraftTests {
    @Test func startsCleanAndStripsTheHash() {
        let draft = ChannelEditDraft(name: "#general", description: nil)
        #expect(draft.name == "general")
        #expect(draft.description == "")
        #expect(!draft.isDirty)
        #expect(!draft.canSave)
        #expect(draft.update.isEmpty)
    }

    @Test func sendsOnlyWhatChanged() {
        var draft = ChannelEditDraft(name: "general", description: "Team chat")
        draft.description = "Team chat and notes"
        #expect(draft.canSave)
        #expect(draft.update == ChannelUpdate(name: nil, description: "Team chat and notes"))

        draft = ChannelEditDraft(name: "general", description: "Team chat")
        draft.name = "  general-2  "
        #expect(draft.update == ChannelUpdate(name: "general-2", description: nil))

        // Only whitespace around the same name: nothing changed.
        draft = ChannelEditDraft(name: "general", description: nil)
        draft.name = " general "
        #expect(!draft.isDirty)

        // A cleared description is sent as "".
        draft = ChannelEditDraft(name: "general", description: "Team chat")
        draft.description = ""
        #expect(draft.update == ChannelUpdate(name: nil, description: ""))
    }

    @Test func blocksSaveOnABadNameOrALongDescription() {
        var draft = ChannelEditDraft(name: "general", description: nil)
        draft.name = "1st"
        #expect(draft.nameProblem == .pattern)
        #expect(!draft.canSave)

        draft = ChannelEditDraft(name: "general", description: nil)
        draft.description = String(repeating: "x", count: 500)
        #expect(draft.canSave)
        draft.description += "x"
        #expect(draft.descriptionTooLong)
        #expect(!draft.canSave)
    }

    @Test func showsTheNameCounterFromTwentyFive() {
        var draft = ChannelEditDraft(name: "general", description: nil)
        draft.name = "a" + String(repeating: "b", count: 23)
        #expect(!draft.showsNameCounter)
        draft.name += "c"
        #expect(draft.nameLength == 25)
        #expect(draft.showsNameCounter)
    }

    @Test func updateBodyLeavesOutUnchangedFields() throws {
        let data = try JSONEncoder().encode(ChannelUpdate(name: "renamed", description: nil))
        let json = try #require(JSONValue.parse(data))
        #expect(json["name"]?.stringValue == "renamed")
        #expect(json["description"] == nil)
    }
}

struct ChannelEditFailureTests {
    @Test func mapsServerRefusals() {
        #expect(ChannelEditFailure.from(httpError(400, #"{"code":"channel_name_invalid","error":"bad"}"#), attemptedName: "x") == .nameInvalid)
        #expect(ChannelEditFailure.from(httpError(400, #"{"code":"channel_description_invalid","error":"long"}"#), attemptedName: "x") == .descriptionInvalid)
        #expect(ChannelEditFailure.from(httpError(409, #"{"error":"Channel name already taken"}"#), attemptedName: "design") == .nameTaken("design"))
        #expect(ChannelEditFailure.from(httpError(409, #"{"code":"channel_archived","error":"archived"}"#), attemptedName: "x") == .channelArchived)
        #expect(ChannelEditFailure.from(httpError(403, #"{"code":"CHANNEL_METADATA_EDIT_FORBIDDEN","error":"no"}"#), attemptedName: "x") == .forbidden)
        #expect(ChannelEditFailure.from(httpError(403, #"{"code":"channel_update_capability_required","error":"no"}"#), attemptedName: "x") == .forbidden)
        #expect(ChannelEditFailure.from(httpError(500, #"{"error":"boom"}"#), attemptedName: "x") == .other)
        #expect(ChannelEditFailure.from(APIError.transport("offline"), attemptedName: "x") == .other)
        #expect(ChannelEditFailure.from(StoreError.readOnly, attemptedName: "x") == .other)
    }

    @Test func archivedCollisionCarriesTheHoldersNameAndWhatToDo() throws {
        let body = #"{"code":"archived_name_collision","error":"held","archivedChannelId":"c9","archivedChannelName":"design","archivedChannelType":"channel","canUnarchiveArchivedChannel":true}"#
        let failure = ChannelEditFailure.from(httpError(409, body), attemptedName: "Design")
        #expect(failure == .archivedNameHeld(name: "design", canUnarchive: true))
        let message = try #require(failure.nameMessage)
        #expect(message.contains("#design"))
        let cannot = ChannelEditFailure.from(httpError(409, #"{"code":"archived_name_collision","archivedChannelId":"c9"}"#), attemptedName: "design")
        #expect(cannot == .archivedNameHeld(name: "design", canUnarchive: false))
        #expect(cannot.nameMessage != message)
    }

    @Test func onlyFieldFailuresHaveInlineMessages() {
        #expect(ChannelEditFailure.nameTaken("x").nameMessage?.contains("#x") == true)
        #expect(ChannelEditFailure.nameInvalid.nameMessage != nil)
        #expect(ChannelEditFailure.descriptionInvalid.descriptionMessage != nil)
        #expect(ChannelEditFailure.forbidden.nameMessage == nil)
        #expect(ChannelEditFailure.channelArchived.nameMessage == nil)
        #expect(ChannelEditFailure.other.descriptionMessage == nil)
    }
}

// MARK: Capabilities and permissions

struct ChannelPermissionTests {
    @Test func decodesCapabilitiesAndChannelRole() {
        let row = decodeChannel(#"{"id":"c1","name":"general","type":"channel","channelRole":"admin","channelAdminBasis":"both","channelCapabilities":\#(allCapabilities)}"#)
        #expect(row.channelCapabilities?["editChannelMetadata"] == true)
        #expect(row.channelCapabilities?["deleteChannels"] == false)
        #expect(row.channelRole == "admin")
        #expect(row.channelAdminBasis == "both")
        #expect(decodeChannel(#"{"id":"c1","name":"general","type":"channel"}"#).channelCapabilities == nil)
    }

    @Test func showsActionsOnlyWithTheCapability() {
        let full = ChannelPermissions(channel: decodeChannel(#"{"id":"c1","name":"general","type":"channel","channelCapabilities":\#(allCapabilities)}"#))
        #expect(full.canEditMetadata && full.canAddMembers && full.canRemoveMembers && full.canChangeRoles)
        let member = ChannelPermissions(channel: decodeChannel(#"{"id":"c1","name":"general","type":"channel","channelCapabilities":{"addChannelMembers":true}}"#))
        #expect(member.canAddMembers)
        #expect(!member.canEditMetadata && !member.canRemoveMembers && !member.canChangeRoles)
        // No map at all: nothing.
        let bare = ChannelPermissions(channel: decodeChannel(#"{"id":"c1","name":"general","type":"channel"}"#))
        #expect(!bare.canEditMetadata && !bare.canAddMembers)
        #expect(!ChannelPermissions.none.canAddMembers)
    }

    @Test func archivedAllDMsAndLoungesAreNeverManaged() {
        func permissions(_ fields: String) -> ChannelPermissions {
            ChannelPermissions(channel: decodeChannel(#"{"id":"x",\#(fields),"channelCapabilities":\#(allCapabilities)}"#))
        }
        #expect(permissions(#""name":"design","type":"private""#).canEditMetadata)
        #expect(permissions(#""name":"shared","type":"joint""#).canEditMetadata)
        #expect(!permissions(#""name":"old","type":"channel","archivedAt":"2026-01-01T00:00:00Z""#).canEditMetadata)
        #expect(!permissions(#""name":"all","type":"channel""#).canEditMetadata)
        #expect(!permissions(##""name":"#All","type":"channel""##).canAddMembers)
        #expect(!permissions(#""name":"dm-1","type":"dm""#).canAddMembers)
        #expect(!permissions(#""name":"t","type":"thread""#).canRemoveMembers)
        #expect(!permissions(#""name":"lounge","type":"channel","loungeAgentId":"a1""#).canChangeRoles)
    }

    @Test func removeNeverOffersYourselfOrTheOwnerAndFollowsTheRowOnJointChannels() {
        let permissions = ChannelPermissions(capabilities: ["removeChannelMembers": true], channelType: "channel", channelName: "general", isArchived: false)
        #expect(permissions.canRemove(human("u-2", "leo"), currentUserId: "u-1"))
        #expect(permissions.canRemove(agent("a1", "nova"), currentUserId: "u-1"))
        #expect(!permissions.canRemove(human("u-1", "me"), currentUserId: "u-1"))
        #expect(!permissions.canRemove(human("u-3", "boss", server: "owner"), currentUserId: "u-1"))
        var explicit = human("u-4", "peer")
        explicit.canRemoveFromChannel = false
        #expect(!permissions.canRemove(explicit, currentUserId: "u-1"))
        let none = ChannelPermissions(capabilities: [:], channelType: "joint", channelName: "shared", isArchived: false)
        explicit.canRemoveFromChannel = true
        #expect(none.canRemove(explicit, currentUserId: "u-1"))
        #expect(!none.canRemove(human("u-2", "leo"), currentUserId: "u-1"))
    }

    @Test func adminToggleNeedsTheCapabilityAndTheRowsWord() {
        let permissions = ChannelPermissions(capabilities: ["changeChannelMemberRoles": true], channelType: "channel", channelName: "general", isArchived: false)
        #expect(permissions.canToggleAdmin(human("u-2", "leo", canChange: true), currentUserId: "u-1"))
        #expect(!permissions.canToggleAdmin(human("u-2", "leo", canChange: false), currentUserId: "u-1"))
        #expect(!permissions.canToggleAdmin(human("u-2", "leo"), currentUserId: "u-1"))
        #expect(!permissions.canToggleAdmin(human("u-1", "me", canChange: true), currentUserId: "u-1"))
        var bot = agent("a1", "nova")
        bot.canChangeChannelRole = true
        #expect(!permissions.canToggleAdmin(bot, currentUserId: "u-1"))
        let without = ChannelPermissions(capabilities: [:], channelType: "channel", channelName: "general", isArchived: false)
        #expect(!without.canToggleAdmin(human("u-2", "leo", canChange: true), currentUserId: "u-1"))
    }
}

// MARK: Roster, badges and order

struct ChannelMemberRosterTests {
    private let rosterJSON = #"""
    {"humans":[
      {"id":"u-5","name":"zoe","role":"member","serverRole":"member","channelRole":"member","effectiveChannelRole":"member","channelAdminBasis":null,"canChangeChannelRole":true},
      {"id":"u-2","name":"leo","displayName":"Leo Park","role":"member","serverRole":"member","channelRole":"admin","effectiveChannelRole":"admin","channelAdminBasis":"channel_role","canChangeChannelRole":true},
      {"id":"u-3","name":"maya","role":"owner","serverRole":"owner","channelRole":"member","effectiveChannelRole":"owner","channelAdminBasis":"server_role","canChangeChannelRole":false},
      {"id":"u-4","name":"ann","role":"admin","serverRole":"admin","channelRole":"member","effectiveChannelRole":"admin","channelAdminBasis":"server_role","canChangeChannelRole":false},
      {"id":"u-6","name":"gus","role":"guest","serverRole":"guest","channelRole":"member","effectiveChannelRole":"guest","channelAdminBasis":null,"canChangeChannelRole":false},
      {"id":"u-1","name":"me","role":"member","serverRole":"member","channelRole":"member","effectiveChannelRole":"member","channelAdminBasis":null,"canChangeChannelRole":false}
    ],"agents":[{"id":"a2","name":"ruby","serverRole":"member","channelRole":"member"},{"id":"a1","name":"nova","channelRole":"member"}],"externalMembers":[]}
    """#

    @Test func decodesRolesAndWhatTheViewerMayChange() {
        let members = roster(rosterJSON)
        let leo = members.first { $0.id == "u-2" }!
        #expect(leo.serverRole == "member")
        #expect(leo.channelRole == "admin")
        #expect(leo.channelAdminBasis == "channel_role")
        #expect(leo.canChangeChannelRole == true)
        #expect(leo.canRemoveFromChannel == nil)
        #expect(leo.isChannelAdmin)
        #expect(members.first { $0.id == "u-3" }?.canChangeChannelRole == false)
    }

    @Test func badgesFollowServerRoleThenChannelRole() {
        let members = Dictionary(uniqueKeysWithValues: roster(rosterJSON).map { ($0.id, $0) })
        #expect(members["u-3"]?.badge == .owner)
        #expect(members["u-4"]?.badge == .admin)
        #expect(members["u-2"]?.badge == .channelAdmin)
        #expect(members["u-6"]?.badge == .guest)
        #expect(members["u-5"]?.badge == nil)
        #expect(members["a1"]?.badge == .agent)
        // A server admin who is also channel admin shows Admin.
        #expect(human("u-9", "x", server: "admin", channel: "admin", basis: "both").badge == .admin)
    }

    @Test func groupsSortYourselfThenOwnerAdminChannelAdminThenByName() {
        let groups = ChannelMemberGroups.make(roster(rosterJSON), currentUserId: "u-1")
        #expect(groups.people.map(\.id) == ["u-1", "u-3", "u-4", "u-2", "u-6", "u-5"])
        #expect(groups.agents.map(\.id) == ["a1", "a2"])
        #expect(groups.count == 8)
    }

    @Test func searchMatchesNameOrHandle() {
        let members = roster(rosterJSON)
        #expect(ChannelMemberGroups.make(members, currentUserId: "u-1", query: "park").people.map(\.id) == ["u-2"])
        #expect(ChannelMemberGroups.make(members, currentUserId: "u-1", query: " LEO ").people.map(\.id) == ["u-2"])
        #expect(ChannelMemberGroups.make(members, currentUserId: "u-1", query: "nov").agents.map(\.id) == ["a1"])
        #expect(ChannelMemberGroups.make(members, currentUserId: "u-1", query: "nobody").isEmpty)
    }

    @Test func optimisticRoleChangeFlipsTheBadge() {
        let plain = human("u-5", "zoe")
        let promoted = plain.withChannelRole(admin: true)
        #expect(promoted.badge == .channelAdmin)
        #expect(promoted.isChannelAdmin)
        let demoted = promoted.withChannelRole(admin: false)
        #expect(demoted.badge == nil)
        #expect(!demoted.isChannelAdmin)
    }
}

// MARK: Add members

struct AddMembersModelTests {
    @Test func decodesTheBatchAnswer() throws {
        let json = #"{"ok":true,"added":{"userIds":["u-2","u-3"],"agentIds":["a1"]},"alreadyMembers":{"userIds":["u-4"],"agentIds":[]}}"#
        let result = try RaftJSON.decode(ChannelMemberBatchResult.self, from: Data(json.utf8))
        #expect(result.addedUserIds == ["u-2", "u-3"])
        #expect(result.addedAgentIds == ["a1"])
        #expect(result.alreadyUserIds == ["u-4"])
        #expect(result.addedCount == 3)
        let empty = try RaftJSON.decode(ChannelMemberBatchResult.self, from: Data(#"{"ok":true}"#.utf8))
        #expect(empty.addedCount == 0)
    }

    @Test func outcomeIsAllSomeOrNone() {
        #expect(ChannelAddOutcome(added: 3, requested: 3) == .all(3))
        #expect(ChannelAddOutcome(added: 2, requested: 3) == .some(added: 2, total: 3))
        #expect(ChannelAddOutcome(added: 0, requested: 3) == .none)
        #expect(ChannelAddOutcome(added: 1, requested: 1).message(channelName: "design").contains("#design"))
        #expect(ChannelAddOutcome(added: 4, requested: 4).message(channelName: "design").contains("4"))
        let some = ChannelAddOutcome(added: 2, requested: 5).message(channelName: "design")
        #expect(some.contains("2") && some.contains("5"))
    }

    @Test func candidatesPutThoseAlreadyInLastAndSkipTheGone() throws {
        let members = try RaftJSON.decode(LenientArray<ServerMember>.self, from: Data(#"""
        [{"userId":"u-1","name":"me"},{"userId":"u-2","name":"leo","displayName":"Leo"},{"userId":"u-3","name":"ann","displayName":"Ann"},
         {"userId":"u-4","name":"old","membershipStatus":"left"}]
        """#.utf8)).elements
        let agents = [
            AgentProfile(id: "a1", name: "nova"),
            AgentProfile(id: "a2", name: "atlas"),
            AgentProfile(id: "a3", name: "gone", deletedAt: "2026-01-01T00:00:00Z"),
        ]
        let inChannel = [human("u-1", "me"), human("u-3", "ann"), agent("a2", "atlas")]
        let groups = AddMemberCandidate.make(members: members, agents: agents, inChannel: inChannel)
        #expect(groups.people.map(\.memberId) == ["u-2", "u-3", "u-1"])
        #expect(groups.people.map(\.inChannel) == [false, true, true])
        #expect(groups.agents.map(\.memberId) == ["a1", "a2"])
        #expect(groups.agents.last?.inChannel == true)
        #expect(AddMemberCandidate.make(members: members, agents: agents, inChannel: inChannel, query: "le").people.map(\.memberId) == ["u-2"])
        #expect(groups.people.first?.id == "human:u-2")
    }

    @Test func ctaCountsTheSelection() {
        #expect(AddMembersStrings.cta(1) != AddMembersStrings.cta(2))
        #expect(AddMembersStrings.cta(3).contains("3"))
    }
}

// MARK: Role refusals

struct ChannelRoleFailureTests {
    @Test func mapsRefusals() {
        #expect(ChannelRoleFailure.from(httpError(403, #"{"code":"protected_server_role"}"#)) == .protectedServerRole)
        #expect(ChannelRoleFailure.from(httpError(403, #"{"code":"channel_capability_required"}"#)) == .noPermission)
        #expect(ChannelRoleFailure.from(httpError(500, #"{"error":"x"}"#)) == .other)
        #expect(ChannelRoleFailure.from(APIError.transport("offline")) == .other)
    }
}

// MARK: Workspace writes

@MainActor
struct ChannelManagementStoreTests {
    @Test func listRowsCarryCapabilitiesAndAnUpdateWithoutThemKeepsThem() async {
        let core = TestCore(session: sampleSession())
        let workspace = await managedWorkspace(core)
        #expect(workspace.channelPermissions("c1").canEditMetadata)
        #expect(!workspace.channelPermissions("c2").canEditMetadata)
        #expect(!workspace.channelPermissions("nope").canAddMembers)
        // A `channel:updated` row has no capabilities: the held ones stay.
        workspace.channelList.upsert(decodeChannel(#"{"id":"c1","name":"general-2","type":"channel","joined":true}"#))
        #expect(workspace.channelList.channel(id: "c1")?.name == "general-2")
        #expect(workspace.channelPermissions("c1").canEditMetadata)
        #expect(workspace.channelList.channel(id: "c1")?.channelRole == "admin")
    }

    @Test func refreshChannelReadsCapabilities() async {
        let core = TestCore(session: sampleSession())
        let workspace = await managedWorkspace(core)
        core.server.on("GET channels/c2", .json(200, #"{"id":"c2","name":"research","type":"channel","joined":true,"channelCapabilities":{"editChannelMetadata":true,"addChannelMembers":true}}"#))
        await workspace.refreshChannel("c2")
        #expect(core.server.count("GET channels/c2") == 1)
        #expect(workspace.channelPermissions("c2").canEditMetadata)
        #expect(workspace.channelPermissions("c2").canAddMembers)
        #expect(!workspace.channelPermissions("c2").canRemoveMembers)
    }

    @Test func saveSendsOnlyChangedFieldsAndUpdatesTheRow() async throws {
        let core = TestCore(session: sampleSession())
        let workspace = await managedWorkspace(core)
        core.server.on("PATCH channels/c1", .json(200, #"{"id":"c1","name":"design","type":"channel","description":"Team chat"}"#))
        var draft = ChannelEditDraft(name: "general", description: "Team chat")
        draft.name = "design"
        try await workspace.updateChannel("c1", update: draft.update)
        let request = try #require(core.server.requests("PATCH channels/c1").first)
        #expect(request.json?["name"]?.stringValue == "design")
        #expect(request.json?["description"] == nil)
        let row = workspace.channelList.channel(id: "c1")
        #expect(row?.name == "design")
        #expect(row?.joined == true)
        #expect(workspace.channelPermissions("c1").canEditMetadata)
        #expect(workspace.channelList.row(id: "c1")?.title.contains("design") == true)
    }

    @Test func refusedSaveMapsToTheSheetsFailure() async {
        let core = TestCore(session: sampleSession())
        let workspace = await managedWorkspace(core)
        core.server.on("PATCH channels/c1", .json(409, #"{"error":"Channel name already taken"}"#))
        do {
            try await workspace.updateChannel("c1", update: ChannelUpdate(name: "random", description: nil))
            Issue.record("expected a refusal")
        } catch {
            #expect(ChannelEditFailure.from(error, attemptedName: "random") == .nameTaken("random"))
        }
        #expect(workspace.channelList.channel(id: "c1")?.name == "general")
    }

    @Test func addPostsTheBatchAndBumpsTheMembersRevision() async throws {
        let core = TestCore(session: sampleSession())
        let workspace = await managedWorkspace(core)
        core.server.on("POST channels/c1/members/batch", .json(200, #"{"ok":true,"added":{"userIds":["u-2"],"agentIds":["a1"]},"alreadyMembers":{"userIds":[],"agentIds":[]}}"#))
        let before = workspace.membersRevision["c1"] ?? 0
        let result = try await workspace.addChannelMembers("c1", userIds: ["u-2", "u-3"], agentIds: ["a1"])
        #expect(result.addedCount == 2)
        let body = try #require(core.server.requests("POST channels/c1/members/batch").first?.json)
        #expect(body["userIds"] == .array([.string("u-2"), .string("u-3")]))
        #expect(body["agentIds"] == .array([.string("a1")]))
        #expect(workspace.membersRevision["c1"] == before + 1)
    }

    @Test func removeDeletesByKindAndLowersTheCount() async throws {
        let core = TestCore(session: sampleSession())
        let workspace = await managedWorkspace(core)
        core.server.on("DELETE channels/c1/members/user/u-2", .json(200, #"{"ok":true}"#))
        core.server.on("DELETE channels/c1/members/agent/a1", .json(200, #"{"ok":true}"#))
        try await workspace.removeChannelMember("c1", member: human("u-2", "leo"))
        try await workspace.removeChannelMember("c1", member: agent("a1", "nova"))
        #expect(core.server.count("DELETE channels/c1/members/user/u-2") == 1)
        #expect(core.server.count("DELETE channels/c1/members/agent/a1") == 1)
        #expect(workspace.channelList.memberCount("c1") == 3)
        #expect((workspace.membersRevision["c1"] ?? 0) >= 2)
    }

    @Test func roleChangePatchesTheMembersRole() async throws {
        let core = TestCore(session: sampleSession())
        let workspace = await managedWorkspace(core)
        core.server.on("PATCH channels/c1/members/user/u-2/role", .json(200, #"{"ok":true}"#))
        try await workspace.setChannelAdmin("c1", member: human("u-2", "leo"), admin: true)
        try await workspace.setChannelAdmin("c1", member: human("u-2", "leo"), admin: false)
        let roles = core.server.requests("PATCH channels/c1/members/user/u-2/role").map { $0.json?["role"]?.stringValue }
        #expect(roles == ["admin", "member"])
    }

    @Test func roleRefusalIsDecoded() async {
        let core = TestCore(session: sampleSession())
        let workspace = await managedWorkspace(core)
        core.server.on("PATCH channels/c1/members/user/u-3/role", .json(403, #"{"code":"protected_server_role","error":"Server owners and admins keep admin access"}"#))
        do {
            try await workspace.setChannelAdmin("c1", member: human("u-3", "maya", server: "owner"), admin: false)
            Issue.record("expected a refusal")
        } catch {
            #expect(ChannelRoleFailure.from(error) == .protectedServerRole)
        }
    }

    @Test func readOnlySendsNothing() async {
        let core = TestCore(session: sampleSession())
        let workspace = await managedWorkspace(core, readOnly: true)
        await #expect(throws: StoreError.readOnly) {
            try await workspace.updateChannel("c1", update: ChannelUpdate(name: "x", description: nil))
        }
        await #expect(throws: StoreError.readOnly) {
            _ = try await workspace.addChannelMembers("c1", userIds: ["u-2"], agentIds: [])
        }
        await #expect(throws: StoreError.readOnly) {
            try await workspace.removeChannelMember("c1", member: human("u-2", "leo"))
        }
        await #expect(throws: StoreError.readOnly) {
            try await workspace.setChannelAdmin("c1", member: human("u-2", "leo"), admin: true)
        }
        #expect(core.server.requests.filter { $0.method != "GET" }.isEmpty)
    }

    @Test func membersEventsBumpTheRevision() async {
        let core = TestCore(session: sampleSession())
        let workspace = await managedWorkspace(core)
        core.server.on("GET channels/c1", .json(200, #"{"id":"c1","name":"general","type":"channel","joined":true,"channelCapabilities":{"addChannelMembers":true}}"#))
        await workspace.handle(.channelMembersUpdated(channelId: "c1"))
        #expect(workspace.membersRevision["c1"] == 1)
        await workspace.handle(.channelMembersUpdated(channelId: nil))
        #expect(workspace.membersRevision["c1"] == 1)
        // Your own authority changed: the members reload and the channel's capabilities are re-read.
        await workspace.handle(.other(name: "channel:authority-updated", args: [.object(["channelId": .string("c1"), "serverId": .string("srv-1")])]))
        #expect(workspace.membersRevision["c1"] == 2)
        #expect(await eventually { await MainActor.run { core.server.count("GET channels/c1") == 1 } })
        #expect(await eventually { await MainActor.run { !workspace.channelPermissions("c1").canEditMetadata } })
        // Another server's event is ignored.
        await workspace.handle(.other(name: "channel:authority-updated", args: [.object(["channelId": .string("c1"), "serverId": .string("srv-2")])]))
        #expect(workspace.membersRevision["c1"] == 2)
    }
}

// MARK: §19.2 Member profile

@MainActor
struct MemberProfileTests {
    private let profileJSON = #"""
    {"userId":"u-2","serverId":"srv-1","name":"maya","displayName":"Maya Chen","description":"Design lead.","avatarUrl":null,
     "email":"maya@raft.build","role":"admin","joinedAt":"2026-03-04T10:00:00.000Z","membershipStatus":"active",
     "createdAgents":[{"id":"a1","name":"nova","displayName":"Nova","avatarUrl":"pixel:fox","runtime":"claude","status":"active"},
                      {"id":"a2","name":"ruby","displayName":null,"avatarUrl":null,"runtime":"codex","status":"active"}]}
    """#

    @Test func decodesTheProfileWithJoinedDateAndCreatedAgents() throws {
        let profile = try RaftJSON.decode(ServerMember.self, from: Data(profileJSON.utf8))
        #expect(profile.visibleName == "Maya Chen")
        #expect(profile.joinedAt == "2026-03-04T10:00:00.000Z")
        #expect(RaftDate.parse(profile.joinedAt) != nil)
        #expect(profile.createdAgents?.map(\.id) == ["a1", "a2"])
        #expect(profile.createdAgents?.first?.runtimeName == "Claude Code")
        #expect(profile.isActiveMember)
        #expect(MemberServerRole(profile.role) == .admin)
        // The member list has neither.
        let listed = try RaftJSON.decode(ServerMember.self, from: Data(#"{"userId":"u-2","name":"maya"}"#.utf8))
        #expect(listed.joinedAt == nil)
        #expect(listed.createdAgents == nil)
    }

    @Test func serverRolesMapToTheChip() {
        #expect(MemberServerRole("Owner") == .owner)
        #expect(MemberServerRole("member") == .member)
        #expect(MemberServerRole("guest") == .guest)
        #expect(MemberServerRole(nil) == nil)
        #expect(MemberServerRole("robot") == nil)
    }

    @Test func createdAgentsComeFromTheProfileElseTheDirectory() throws {
        let profile = try RaftJSON.decode(ServerMember.self, from: Data(profileJSON.utf8))
        let live = AgentProfile(id: "a1", name: "nova", displayName: "Nova", activity: "working", creatorType: "user", creatorId: "u-2")
        let fromProfile = MemberProfileModel.createdAgents(profile: profile, userId: "u-2", directory: ["a1": live])
        #expect(fromProfile.map(\.id) == ["a1", "a2"])
        #expect(fromProfile.first?.activity == "working")
        let directory = [
            "a1": live,
            "a3": AgentProfile(id: "a3", name: "atlas", creatorType: "user", creatorId: "u-2"),
            "a4": AgentProfile(id: "a4", name: "other", creatorType: "user", creatorId: "u-9"),
            "a5": AgentProfile(id: "a5", name: "bot", creatorType: "agent", creatorId: "u-2"),
            "a6": AgentProfile(id: "a6", name: "old", deletedAt: "2026-01-01T00:00:00Z", creatorType: "user", creatorId: "u-2"),
        ]
        let fallback = MemberProfileModel.createdAgents(profile: nil, userId: "u-2", directory: directory)
        #expect(fallback.map(\.id) == ["a3", "a1"])
    }

    @Test func loadsTheProfile() async {
        let core = TestCore(session: sampleSession())
        let workspace = await managedWorkspace(core)
        core.server.on("GET servers/srv-1/members/u-2/profile", .json(200, profileJSON))
        let model = MemberProfileModel()
        #expect(model.phase == .loading)
        await model.load(userId: "u-2", workspace: workspace)
        #expect(model.phase == .loaded)
        #expect(model.profile?.email == "maya@raft.build")
    }

    @Test func someoneWhoLeftIsGone() async {
        let core = TestCore(session: sampleSession())
        let workspace = await managedWorkspace(core)
        core.server.on("GET servers/srv-1/members/u-7/profile", .json(200, #"{"userId":"u-7","name":"old","role":null,"joinedAt":null,"membershipStatus":"left","createdAgents":[]}"#))
        core.server.on("GET servers/srv-1/members/u-8/profile", .json(404, #"{"code":"user_not_found","error":"User not found"}"#))
        let left = MemberProfileModel()
        await left.load(userId: "u-7", workspace: workspace)
        #expect(left.phase == .gone)
        let missing = MemberProfileModel()
        await missing.load(userId: "u-8", workspace: workspace)
        #expect(missing.phase == .gone)
    }

    @Test func aFailedLoadOffersRetryAndARefreshKeepsWhatIsShown() async {
        let core = TestCore(session: sampleSession())
        let workspace = await managedWorkspace(core)
        core.server.on("GET servers/srv-1/members/u-2/profile", replies: [
            .transportFailure(),
            .json(200, profileJSON),
            .transportFailure(),
        ])
        let model = MemberProfileModel()
        await model.load(userId: "u-2", workspace: workspace)
        #expect(model.phase == .failed)
        await model.load(userId: "u-2", workspace: workspace)
        #expect(model.phase == .loaded)
        await model.load(userId: "u-2", workspace: workspace)
        #expect(model.phase == .loaded)
        #expect(model.profile?.visibleName == "Maya Chen")
    }

    @Test func messageFromTheirOwnDMGoesBack() {
        func dm(_ id: String) -> AppRoute { .conversation(ConversationRef(channelId: id, title: "Maya", kind: .directMessage)) }
        let peers = ["dm-maya": "u-2", "dm-leo": "u-3"]
        let lookup: (String) -> String? = { peers[$0] }
        #expect(MemberActions.returnsToDirectMessage(path: [dm("dm-maya"), .memberProfile("u-2", name: "Maya")], userId: "u-2", peerOf: lookup))
        #expect(MemberActions.returnsToDirectMessage(path: [dm("dm-maya"), .memberProfile("u-2")], userId: "u-2", peerOf: lookup))
        #expect(!MemberActions.returnsToDirectMessage(path: [dm("dm-leo"), .memberProfile("u-2")], userId: "u-2", peerOf: lookup))
        #expect(!MemberActions.returnsToDirectMessage(path: [.channelMembers("c1"), .memberProfile("u-2")], userId: "u-2", peerOf: lookup))
        #expect(!MemberActions.returnsToDirectMessage(path: [.memberProfile("u-2")], userId: "u-2", peerOf: lookup))
        #expect(!MemberActions.returnsToDirectMessage(path: [dm("dm-maya"), .memberProfile("u-2"), .agent("a1")], userId: "u-2", peerOf: lookup))
    }

    @Test func membersOpenProfilesAndAgentsTheirPage() {
        #expect(human("u-2", "leo").route == .memberProfile("u-2", name: "leo"))
        #expect(agent("a1", "nova").route == .agent("a1"))
        #expect(human("u-1", "me").isSelf("u-1"))
        #expect(!agent("u-1", "x").isSelf("u-1"))
    }
}
