import Foundation
import Testing
@testable import Raft

// Action cards (acard design): agent:create, channel:create, channel:add_member.

private let messageId = "8c0f7a2e-1d1b-4d0e-9a51-6f3f1c2b9a10"
private let channelId = "2904a998-b87d-49c6-a73c-c92e40860d9f"
private let me = "u-1"
private let agentId = "e03bf801-dd98-46af-b559-5ad0a4866af8"

private func json(_ text: String) -> JSONValue { JSONValue.parse(text)! }

private func metadata(state: String = "prepared", action: String, extra: String = "") -> JSONValue {
    json(#"{"kind":"action-card","state":"\#(state)","confirmationVersion":3,"sourceServerId":"srv-1","requesterAgentId":"\#(agentId)","expiresAt":"2027-01-01T00:00:00Z","action":\#(action)\#(extra)}"#)
}

private let agentAction = #"{"type":"agent:create","name":"  spark-coder ","description":"Reviews PRs","requiredComputer":"m-1","suggestedRuntime":"claude","suggestedEnvVars":{"HTTP_PROXY":"http://p","claude_config_dir":"/x","":"skip"},"draftHint":"Because","unknownKey":1}"#
private let channelAction = ##"{"type":"channel:create","name":"#ios-reviews","visibility":"private","initialHumans":["u-2","u-2"," "],"initialAgents":["a-1"]}"##
private let membersAction = #"{"type":"channel:add_member","channel":"c-9","humans":["u-2","u-3"],"agents":["a-1"]}"#

private func card(_ meta: JSONValue) -> ActionCard { ActionCard(metadata: meta)! }

private func messageJSON(_ meta: JSONValue, updatedAt: String) -> String {
    #"{"id":"\#(messageId)","channelId":"\#(channelId)","seq":1,"senderType":"agent","senderId":"\#(agentId)","senderName":"Ruby","content":"card","createdAt":"2026-12-01T00:00:00Z","updatedAt":"\#(updatedAt)","mentions":[],"reactions":[],"attachments":[],"actionMetadata":\#(meta.jsonString())}"#
}

private func message(_ meta: JSONValue, updatedAt: String) throws -> Message {
    try RaftJSON.decode(Message.self, from: Data(messageJSON(meta, updatedAt: updatedAt).utf8))
}

struct ActionCardDecodingTests {
    @Test func agentCreateReadsEveryField() {
        let card = card(metadata(action: agentAction))
        guard case .agentCreate(let action)? = card.action else { Issue.record("not agent:create"); return }
        #expect(action.name == "spark-coder")
        #expect(action.requiredComputer == "m-1")
        #expect(action.suggestedRuntime == "claude")
        #expect(action.suggestedModel == nil)
        #expect(action.suggestedEffort == nil)
        #expect(action.suggestedEnvVars.map(\.key) == ["HTTP_PROXY", "claude_config_dir"])
        #expect(card.draftHint == "Because")
        #expect(card.confirmationVersion == 3)
        #expect(card.state == .prepared)
    }

    @Test func agentCreateReadsTheSuggestedModelAndEffort() {
        func read(_ fields: String) -> AgentCreateCardAction? {
            guard case .agentCreate(let action)? = card(metadata(action: #"{"type":"agent:create","name":"a",\#(fields)}"#)).action else { return nil }
            return action
        }
        let action = read(#""suggestedModel":" claude-opus-4-6 ","suggestedEffort":"high""#)
        #expect(action?.suggestedModel == "claude-opus-4-6")
        #expect(action?.suggestedEffort == "high")
        // An effort this app does not know is no suggestion (the official app's rule).
        let unknown = read(#""suggestedModel":"","suggestedEffort":"galactic""#)
        #expect(unknown != nil)
        #expect(unknown?.suggestedModel == nil)
        #expect(unknown?.suggestedEffort == nil)
    }

    @Test func channelCreateStripsTheHashAndDuplicates() {
        guard case .channelCreate(let action)? = card(metadata(action: channelAction)).action else { Issue.record("not channel:create"); return }
        #expect(action.name == "ios-reviews")
        #expect(action.visibility == .private)
        #expect(action.initialHumans == ["u-2"])
        #expect(action.initialAgents == ["a-1"])
    }

    @Test func addMemberCounts() {
        guard case .addMember(let action)? = card(metadata(action: membersAction)).action else { Issue.record("not add_member"); return }
        #expect(action.channelId == "c-9")
        #expect(action.count == 3)
    }

    @Test func questionCardsAndOtherMetadataAreNotActionCards() {
        #expect(ActionCard(metadata: metadata(action: #"{"type":"question:ask","questions":[]}"#)) == nil)
        #expect(ActionCard(metadata: json(#"{"kind":"task-assignment"}"#)) == nil)
        #expect(ActionCard(metadata: nil) == nil)
    }

    @Test func unknownTypeIsAFallbackOnlyWithAPresentation() {
        let bare = card(metadata(action: #"{"type":"channel:invite_external","email":"a@b"}"#))
        #expect(bare.action == nil)
        #expect(!bare.drawsAsCard)
        let titled = card(metadata(action: #"{"type":"channel:invite_external"}"#, extra: #","presentation":{"title":"Invite","displayItems":[{"key":"Email","value":"a@b"},{"key":"Count","value":2},{"key":"","value":"x"}]}"#))
        #expect(titled.drawsAsCard)
        #expect(titled.presentationItems == [ActionCardPresentationItem(key: "Email", value: "a@b"), ActionCardPresentationItem(key: "Count", value: "2")])
        #expect(ActionCardRules.display(titled, access: ActionCardAccess(currentUserId: me)) == .fallback)
    }

    @Test func missingRequiredFieldsFallBack() {
        #expect(card(metadata(action: #"{"type":"channel:add_member","humans":["u-2"]}"#)).action == nil)
        #expect(card(metadata(action: #"{"type":"agent:create"}"#)).action == nil)
    }

    @Test func resultsRead() {
        let done = card(metadata(state: "executed", action: membersAction, extra: #","result":{"kind":"channel-members","channelId":"c-9","channelName":"design","addedHumanIds":["u-2"],"addedAgentIds":[]}"#))
        #expect(done.result?.kind == "channel-members")
        #expect(done.result?.channelName == "design")
        #expect(done.result?.addedHumanIds == ["u-2"])
    }
}

struct ActionCardDisplayTests {
    private let access = ActionCardAccess(currentUserId: me, serverId: "srv-1")
    private let before = RaftDate.parse("2026-12-01T00:00:00Z")!
    private let after = RaftDate.parse("2027-02-01T00:00:00Z")!

    @Test func statesInOrder() {
        #expect(ActionCardRules.display(card(metadata(state: "executed", action: agentAction)), access: access, now: before) == .done)
        #expect(ActionCardRules.display(card(metadata(state: "closed", action: agentAction)), access: access, now: before) == .closed)
        #expect(ActionCardRules.display(card(metadata(state: "withdrawn", action: agentAction)), access: access, now: before) == .closed)
        #expect(ActionCardRules.display(card(metadata(state: "something_new", action: agentAction)), access: access, now: before) == .closed)
        #expect(ActionCardRules.display(card(metadata(state: "frozen", action: agentAction)), access: access, now: before) == .frozen)
        #expect(ActionCardRules.display(card(metadata(state: "reconfirm_required", action: agentAction)), access: access, now: before) == .reconfirm(nil))
        #expect(ActionCardRules.display(card(metadata(action: agentAction)), access: access, now: before) == .prepared(nil))
        #expect(ActionCardRules.display(card(metadata(action: agentAction)), access: access, now: before).isActionable)
    }

    @Test func aPreparedCardPastItsDeadlineShowsExpired() {
        let prepared = card(metadata(action: membersAction))
        guard case .expired = ActionCardRules.display(prepared, access: access, now: after) else { Issue.record("expected expired"); return }
        #expect(!prepared.isOpen(now: after))
        #expect(prepared.isOpen(now: before))
        // An executed card never runs out.
        #expect(ActionCardRules.display(card(metadata(state: "executed", action: membersAction)), access: access, now: after) == .done)
    }

    @Test func blocksInTheWebsOrder() {
        let own = card(metadata(action: agentAction, extra: #","requesterUserId":"\#(me)""#))
        var all = access
        all.isArchived = true
        all.isGuest = true
        all.outsideChannelName = "design"
        all.canCreateAgents = false
        let joint = card(metadata(action: agentAction, extra: #","requesterUserId":"\#(me)""#).replacing(sourceServerId: "srv-2"))
        #expect(ActionCardRules.block(joint, access: all) == .jointCopy)
        #expect(ActionCardRules.block(own, access: all) == .archived)
        all.isArchived = false
        #expect(ActionCardRules.block(own, access: all) == .guest)
        all.isGuest = false
        #expect(ActionCardRules.block(own, access: all) == .notMember(channel: "design"))
        all.outsideChannelName = nil
        #expect(ActionCardRules.block(own, access: all) == .createAgents)
        all.canCreateAgents = true
        #expect(ActionCardRules.block(own, access: all) == .ownRequest)
        // createAgents only blocks agent:create.
        var member = access
        member.canCreateAgents = false
        #expect(ActionCardRules.block(card(metadata(action: channelAction)), access: member) == nil)
        #expect(ActionCardRules.display(own, access: all, now: before) == .prepared(.ownRequest))
    }

    @Test func rolesWithCreateAgents() {
        #expect(ActionCardRules.canCreateAgents(role: "owner"))
        #expect(ActionCardRules.canCreateAgents(role: "Admin"))
        #expect(!ActionCardRules.canCreateAgents(role: "member"))
        #expect(!ActionCardRules.canCreateAgents(role: "guest"))
        #expect(!ActionCardRules.canCreateAgents(role: nil))
    }
}

private extension JSONValue {
    func replacing(sourceServerId: String) -> JSONValue {
        var object = objectValue!
        object["sourceServerId"] = .string(sourceServerId)
        return .object(object)
    }
}

struct ChannelCreateFormTests {
    @Test func nameRules() {
        #expect(ChannelCreateNameProblem.check("  ") == .required)
        #expect(ChannelCreateNameProblem.check("ios-reviews") == nil)
        #expect(ChannelCreateNameProblem.check("设计_评审2") == nil)
        #expect(ChannelCreateNameProblem.check("1abc") == .pattern)
        #expect(ChannelCreateNameProblem.check("iOS Release Notes!") == .pattern)
        #expect(ChannelCreateNameProblem.check(" All ") == .reserved)
        #expect(ChannelCreateNameProblem.check(String(repeating: "a", count: 33)) == .tooLong)
        #expect(ChannelCreateNameProblem.check(String(repeating: "a", count: 32)) == nil)
    }

    @Test func draftTracksChanges() {
        guard case .channelCreate(let action)? = card(metadata(action: channelAction)).action else { Issue.record("not channel:create"); return }
        var draft = ChannelCreateDraft(action)
        #expect(!draft.isDirty)
        #expect(draft.canCreate)
        #expect(draft.memberCount == 2)
        draft.visibility = .public
        #expect(draft.isDirty)
        draft.description = String(repeating: "x", count: 501)
        #expect(!draft.canCreate)
    }

    @Test func requestLeavesOutAnEmptyDescription() throws {
        let request = CreateChannelRequest(name: "ios", description: nil, visibility: "public", userIds: ["u-2"], agentIds: [], actionCardMessageId: messageId, actionCardConfirmationVersion: nil)
        let body = try JSONValue.parse(RaftJSON.encoder.encode(request))
        #expect(body == json(#"{"name":"ios","visibility":"public","userIds":["u-2"],"agentIds":[],"actionCardMessageId":"\#(messageId)"}"#))
    }
}

struct SuggestedEnvVarTests {
    @Test func sensitiveKeysAreUntickedCaseInsensitively() {
        #expect(SuggestedEnvVarRules.isSensitive(" claude_config_dir "))
        #expect(SuggestedEnvVarRules.isSensitive("XDG_CONFIG_HOME"))
        #expect(!SuggestedEnvVarRules.isSensitive("HTTP_PROXY"))
        let rows = SuggestedEnvVarRules.rows([ActionCardEnvVar(key: "CODEX_HOME", value: "/c"), ActionCardEnvVar(key: "HTTP_PROXY", value: "p")])
        // Normal variables first, the sensitive ones after them.
        #expect(rows.map(\.key) == ["HTTP_PROXY", "CODEX_HOME"])
        #expect(rows.map(\.included) == [true, false])
        #expect(rows.map(\.sensitive) == [false, true])
    }

    @Test func mergeTakesTickedSuggestionsThenHandWrittenRows() {
        let suggested = [
            SuggestedEnvRow(key: "A", value: "1", included: true, sensitive: false),
            SuggestedEnvRow(key: "B", value: "2", included: false, sensitive: true),
            SuggestedEnvRow(key: "C", value: "3", included: true, sensitive: false),
        ]
        let manual = [EnvVarDraftRow(key: " C ", value: "mine"), EnvVarDraftRow(key: "", value: "x"), EnvVarDraftRow(key: "D", value: "4")]
        #expect(SuggestedEnvVarRules.merged(suggested: suggested, manual: manual) == ["A": "1", "C": "mine", "D": "4"])
    }
}

struct CreateAgentCardPrefillTests {
    private let machines = [
        AgentMachine(id: "m-1", name: "studio", status: "online", ownerUserId: me),
        AgentMachine(id: "m-2", name: "mini", status: "online"),
    ]

    private func action(_ edit: (inout AgentCreateCardAction) -> Void) -> AgentCreateCardAction {
        var action = AgentCreateCardAction(name: "a", description: nil, requiredComputer: nil, suggestedComputer: nil, suggestedRuntime: nil, suggestedEnvVars: [], hosting: nil, model: nil)
        edit(&action)
        return action
    }

    @Test func targetRules() {
        let fallback = CreateAgentTarget.computer(machineId: "m-1")
        let required = CreateAgentStore.chooseCardTarget(card: action { $0.requiredComputer = "m-off" }, onlineMachines: machines, cloudAvailable: true, fallback: fallback)
        #expect(required.target == .computer(machineId: "m-off"))
        let suggested = CreateAgentStore.chooseCardTarget(card: action { $0.suggestedComputer = "m-2" }, onlineMachines: machines, cloudAvailable: true, fallback: fallback)
        #expect(suggested.target == .computer(machineId: "m-2"))
        #expect(suggested.fromCard)
        let offline = CreateAgentStore.chooseCardTarget(card: action { $0.suggestedComputer = "m-off" }, onlineMachines: machines, cloudAvailable: true, fallback: fallback)
        #expect(offline.target == fallback)
        #expect(!offline.fromCard)
        let cloud = CreateAgentStore.chooseCardTarget(card: action { $0.hosting = "antiproton" }, onlineMachines: machines, cloudAvailable: true, fallback: fallback)
        #expect(cloud.target == .cloud)
        let noCloud = CreateAgentStore.chooseCardTarget(card: action { $0.hosting = "antiproton" }, onlineMachines: machines, cloudAvailable: false, fallback: fallback)
        #expect(noCloud.target == fallback)
    }

    @Test func runtimeOnlyWhenSelectable() {
        let options = [
            RuntimeSelectionOption(runtimeId: "claude"),
            RuntimeSelectionOption(runtimeId: "gemini", canSelectInThisContext: false),
        ]
        #expect(CreateAgentStore.cardRuntime("claude", options: options) == "claude")
        #expect(CreateAgentStore.cardRuntime("Claude", options: options) == "claude")
        #expect(CreateAgentStore.cardRuntime("gemini", options: options) == nil)
        #expect(CreateAgentStore.cardRuntime("pi", options: options) == nil)
    }

    @Test func requiredComputerNeedsUpdateFromRuntimeOptions() {
        let updating = RuntimeSelectionOption(runtimeId: "claude", capabilityStatus: "update_required", canSelectInThisContext: false)
        let fine = RuntimeSelectionOption(runtimeId: "codex")
        // The card's runtime needs a newer daemon there.
        #expect(CreateAgentStore.requiredComputerNeedsUpdate(catalog: RuntimeSelectionCatalog(options: [updating, fine]), suggestedRuntime: "claude"))
        // No card runtime: only when nothing can be picked and something needs the update.
        #expect(!CreateAgentStore.requiredComputerNeedsUpdate(catalog: RuntimeSelectionCatalog(options: [updating, fine]), suggestedRuntime: nil))
        #expect(CreateAgentStore.requiredComputerNeedsUpdate(catalog: RuntimeSelectionCatalog(options: [updating]), suggestedRuntime: nil))
        #expect(!CreateAgentStore.requiredComputerNeedsUpdate(catalog: nil, suggestedRuntime: "claude"))
    }

    @Test func requestCarriesTheCard() throws {
        let request = CreateAgentRequest.cloudHosted(name: "a", description: "", avatarKey: "k", provider: "antiproton", hostedModel: nil)
            .fromActionCard(ActionCardWriteContext(messageId: messageId, confirmationVersion: 4))
        let body = try #require(JSONValue.parse(RaftJSON.encoder.encode(request)))
        #expect(body["actionCardMessageId"]?.stringValue == messageId)
        #expect(body["actionCardConfirmationVersion"]?.int64Value == 4)
        let plain = try #require(JSONValue.parse(RaftJSON.encoder.encode(CreateAgentRequest.cloudHosted(name: "a", description: "", avatarKey: "k", provider: "antiproton", hostedModel: nil))))
        #expect(plain["actionCardMessageId"] == nil)
    }
}

struct ActionCardOutcomeTests {
    private func encoded(_ value: some Encodable) throws -> JSONValue {
        try #require(JSONValue.parse(RaftJSON.encoder.encode(value)))
    }

    @Test func markExecutedBodies() throws {
        #expect(try encoded(MarkActionExecutedBody(result: .agent(id: "a-1", name: "spark"), expectedConfirmationVersion: 3))
            == json(#"{"result":{"kind":"agent","id":"a-1","name":"spark"},"expectedConfirmationVersion":3}"#))
        #expect(try encoded(MarkActionExecutedBody(result: .channel(id: "c-1", name: "ios"), expectedConfirmationVersion: nil))
            == json(#"{"result":{"kind":"channel","id":"c-1","name":"ios"}}"#))
        #expect(try encoded(MarkActionExecutedBody(result: .channelMembers(channelId: "c-1", channelName: "design", humanIds: ["u-2"], agentIds: []), expectedConfirmationVersion: 1))
            == json(#"{"result":{"kind":"channel-members","channelId":"c-1","channelName":"design","addedHumanIds":["u-2"],"addedAgentIds":[]},"expectedConfirmationVersion":1}"#))
    }

    @Test func failuresMapByStatusAndCode() {
        #expect(ActionCardFailure.from(status: 409, code: "action_card_conversion_frozen", message: nil) == .conversionFrozen)
        #expect(ActionCardFailure.from(status: 409, code: "action_card_reconfirmation_required", message: nil) == .reconfirmRequired)
        #expect(ActionCardFailure.from(status: 409, code: "CONFIRMATION_VERSION_MISMATCH", message: nil) == .stale)
        #expect(ActionCardFailure.from(status: 409, code: "CONFIRMATION_VERSION_REQUIRED", message: nil) == .stale)
        #expect(ActionCardFailure.from(status: 409, code: "ACTION_CARD_EXPIRED", message: nil) == .expired)
        #expect(ActionCardFailure.from(status: 409, code: "REQUIRED_COMPUTER_MISMATCH", message: nil) == .computerMismatch)
        #expect(ActionCardFailure.from(status: 403, code: "OWN_REQUEST", message: nil) == .ownRequest)
        #expect(ActionCardFailure.from(status: 403, code: "MISSING_CREATE_AGENTS_CAPABILITY", message: nil) == .missingCreateAgents)
        #expect(ActionCardFailure.from(status: 403, code: "guest_other_channel", message: nil) == .guestMember)
        #expect(ActionCardFailure.from(status: 404, code: "unsupported_capability", message: nil) == .unsupported)
        #expect(ActionCardFailure.from(status: 404, code: nil, message: nil) == .unsupported)
        #expect(ActionCardFailure.from(status: 404, code: "history_limited", message: nil) == .historyLimited)
        #expect(ActionCardFailure.from(status: 404, code: "NOT_FOUND", message: nil) == .notFound)
        #expect(ActionCardFailure.from(status: 503, code: nil, message: nil) == .transient)
        #expect(ActionCardFailure.from(APIError.transport("offline")) == .transient)
        #expect(ActionCardFailure.from(status: 409, code: "weird", message: "Nope") == .other(status: 409, code: "weird", message: "Nope"))
    }
}

struct ActionCardMergeTests {
    @Test func newestMetadataWinsByUpdatedAt() throws {
        let held = try message(metadata(action: membersAction), updatedAt: "2026-12-02T00:00:00Z")
        let newer = try message(metadata(state: "frozen", action: membersAction), updatedAt: "2026-12-03T00:00:00Z")
        let older = try message(metadata(state: "frozen", action: membersAction), updatedAt: "2026-12-01T00:00:00Z")
        let same = try message(metadata(state: "frozen", action: membersAction), updatedAt: "2026-12-02T00:00:00Z")
        #expect(newer.keepingCard(of: held).actionCard?.state == .frozen)
        #expect(older.keepingCard(of: held).actionCard?.state == .prepared)
        #expect(same.keepingCard(of: held).actionCard?.state == .prepared)
    }

    @Test func anExecutedCardIsNeverReplacedByAnOpenOne() throws {
        let held = try message(metadata(state: "executed", action: membersAction), updatedAt: "2026-12-02T00:00:00Z")
        let later = try message(metadata(action: membersAction), updatedAt: "2026-12-05T00:00:00Z")
        #expect(later.keepingCard(of: held).actionCard?.state == .executed)
        let laterDone = try message(metadata(state: "executed", action: membersAction, extra: #","executedByUserName":"Leo""#), updatedAt: "2026-12-05T00:00:00Z")
        #expect(laterDone.keepingCard(of: held).actionCard?.executedByUserName == "Leo")
    }
}

@MainActor
struct ActionCardWorkspaceTests {
    private func workspace(_ core: TestCore, readOnly: Bool = false) -> Workspace {
        core.server.on("GET channels", .json(200, "[]"))
        core.server.on("GET channels/dm", .json(200, "[]"))
        core.server.on("GET channels/unread", .json(200, #"{"channels":{},"threadUnread":{}}"#))
        core.server.on("GET messages/channel/\(channelId)", .json(200, pageJSON([messageJSON(metadata(action: membersAction), updatedAt: "2026-12-01T00:00:00Z")])))
        return Workspace(serverId: "srv-1", currentUserId: me, api: core.api, preferences: .inMemory(readOnly: readOnly), realtime: FakeRealtime())
    }

    private func open(_ workspace: Workspace) async -> ConversationStore {
        let store = workspace.conversation(for: ConversationRef(channelId: channelId, title: "general", kind: .channel))
        await store.loadLatest()
        return store
    }

    @Test func markExecutedPostsTheResultAndShowsDone() async throws {
        let core = TestCore(session: sampleSession())
        let done = metadata(state: "executed", action: membersAction, extra: #","executedByUserId":"\#(me)","result":{"kind":"channel-members","channelId":"c-9","channelName":"design","addedHumanIds":["u-2"],"addedAgentIds":[]}"#)
        core.server.on("POST actions/\(messageId)/mark-executed", .json(200, #"{"messageId":"\#(messageId)","metadata":\#(done.jsonString())}"#))
        let workspace = workspace(core)
        let store = await open(workspace)
        let card = try await workspace.markActionExecuted(
            messageId: messageId,
            outcome: .channelMembers(channelId: "c-9", channelName: "design", humanIds: ["u-2"], agentIds: []),
            confirmationVersion: 3
        )
        #expect(card?.state == .executed)
        #expect(store.message(id: messageId)?.actionCard?.state == .executed)
        let request = try #require(core.server.requests("POST actions/\(messageId)/mark-executed").first)
        #expect(request.json?["expectedConfirmationVersion"]?.int64Value == 3)
        #expect(request.json?["result"]?["kind"]?.stringValue == "channel-members")
    }

    @Test func reconfirmPostsNoBody() async throws {
        let core = TestCore(session: sampleSession())
        let again = metadata(action: membersAction)
        core.server.on("POST actions/\(messageId)/reconfirm", .json(200, #"{"messageId":"\#(messageId)","metadata":\#(again.jsonString()),"confirmationVersion":4}"#))
        let workspace = workspace(core)
        _ = await open(workspace)
        let card = try await workspace.reconfirmAction(messageId: messageId)
        #expect(card?.state == .prepared)
        #expect(core.server.count("POST actions/\(messageId)/reconfirm") == 1)
    }

    @Test func createChannelJoinsAndLists() async throws {
        let core = TestCore(session: sampleSession())
        core.server.on("POST channels", .json(201, #"{"id":"c-new","name":"ios-reviews","type":"private"}"#))
        let workspace = workspace(core)
        let request = CreateChannelRequest(name: "ios-reviews", description: nil, visibility: "private", userIds: [], agentIds: [], actionCardMessageId: messageId, actionCardConfirmationVersion: 3)
        let channel = try await workspace.createChannel(request)
        #expect(channel.joined)
        #expect(workspace.channelList.channel(id: "c-new")?.joined == true)
        let sent = try #require(core.server.requests("POST channels").first)
        #expect(sent.json?["actionCardConfirmationVersion"]?.int64Value == 3)
    }

    @Test func readOnlyWritesNothing() async throws {
        let core = TestCore(session: sampleSession())
        let workspace = workspace(core, readOnly: true)
        await #expect(throws: StoreError.readOnly) {
            try await workspace.markActionExecuted(messageId: messageId, outcome: .agent(id: "a", name: "a"), confirmationVersion: nil)
        }
        #expect(core.server.count("POST actions/\(messageId)/mark-executed") == 0)
    }
}

@MainActor
struct ActionCardCenterTests {
    private func setup(state: String = "prepared") throws -> (ActionCardCenter, Message, [RaftToastItem], () -> [RaftToastItem]) {
        let center = ActionCardCenter(workspace: nil)
        var toasts: [RaftToastItem] = []
        let box = ToastBox()
        center.showToast = { box.items.append($0) }
        center.haptic = { _ in }
        center.announce = { _ in }
        center.sleep = { _ in }
        let message = try message(metadata(state: state, action: membersAction), updatedAt: "2026-12-01T00:00:00Z")
        _ = toasts
        toasts = []
        return (center, message, toasts, { box.items })
    }

    @Test func openOnlyAnOpenCard() throws {
        let (center, message, _, _) = try setup()
        center.open(message)
        #expect(center.sheet?.id == messageId)
        let (closedCenter, closed, _, _) = try setup(state: "frozen")
        closedCenter.open(closed)
        #expect(closedCenter.sheet == nil)
    }

    @Test func markExecutedRetriesOnceQuietly() async throws {
        let (center, message, _, toasts) = try setup()
        var calls = 0
        center.writes.markExecuted = { _, _, _ in
            calls += 1
            throw APIError.transport("offline")
        }
        center.writes.refetch = { _ in nil }
        center.open(message)
        let target = try #require(center.sheet)
        await center.finish(target, context: center.writeContext(target), outcome: .agent(id: "a", name: "a"), success: .success("Created"))
        #expect(calls == 2)
        // Given up quietly: the create's own toast only.
        #expect(toasts().count == 1)
    }

    @Test func a404AfterCreateSaysSoWithTheWeb() async throws {
        let (center, message, _, toasts) = try setup()
        center.writes.markExecuted = { _, _, _ in
            throw APIError.http(status: 404, body: ServerErrorBody(code: "unsupported_capability"), traceId: nil)
        }
        center.open(message)
        let target = try #require(center.sheet)
        await center.finish(target, context: center.writeContext(target), outcome: .agent(id: "a", name: "a"), success: .success("Created"))
        #expect(toasts().count == 1)
        #expect(!center.isBusy(messageId))
    }

    @Test func aStaleCreateClosesTheSheet() throws {
        let (center, message, _, toasts) = try setup()
        center.writes.refetch = { _ in nil }
        center.open(message)
        let target = try #require(center.sheet)
        let handling = center.refused(APIError.http(status: 409, body: ServerErrorBody(code: "CONFIRMATION_VERSION_MISMATCH"), traceId: nil), target: target)
        #expect(handling == .closes)
        #expect(center.sheet == nil)
        #expect(toasts().count == 1)
        // A create route's bare 404 is the sheet's own.
        center.open(message)
        let again = try #require(center.sheet)
        #expect(center.refused(APIError.http(status: 404, body: nil, traceId: nil), target: again) == .notCard)
    }

    @Test func aCardDoneElsewhereClosesItsSheet() throws {
        let (center, message, _, toasts) = try setup()
        center.open(message)
        let target = try #require(center.sheet)
        center.heldCardChanged(target, card: card(metadata(state: "executed", action: membersAction)))
        #expect(center.sheet == nil)
        #expect(toasts().count == 1)
    }
}

@MainActor
private final class ToastBox {
    var items: [RaftToastItem] = []
}
