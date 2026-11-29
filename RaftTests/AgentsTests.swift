import Foundation
import Testing
@testable import Raft

// MARK: Tab layout (§16.2b)

struct TabLayoutTests {
    @Test func defaultBarIsHomeActivityTasksAndMoreHoldsTheRest() {
        let layout = TabLayout.default
        #expect(layout.bar == [.home, .activity, .tasks])
        #expect(layout.more == [.agents, .computers, .artifacts, .saved, .settings])
        #expect(layout.isDefault)
        #expect(layout.normalized() == layout)
    }

    @Test func normalizedDropsDuplicatesAndAppendsMissingPages() {
        let layout = TabLayout(bar: [.home, .home, .agents], more: [.agents, .saved]).normalized()
        #expect(layout.bar == [.home, .agents, .saved])
        #expect(layout.more == [.activity, .tasks, .computers, .artifacts, .settings])
        #expect(Set(layout.bar + layout.more) == Set(AppTab.allCases))
        #expect(layout.bar.count + layout.more.count == AppTab.allCases.count)
    }

    @Test func normalizedKeepsTheBarAtThree() {
        let over = TabLayout(bar: [.settings, .home, .activity, .tasks], more: [.agents, .artifacts, .saved]).normalized()
        #expect(over.bar == [.settings, .home, .activity])
        #expect(over.more == [.tasks, .agents, .computers, .artifacts, .saved])
        let under = TabLayout(bar: [.saved], more: [.agents, .home, .activity, .tasks, .artifacts, .settings]).normalized()
        #expect(under.bar == [.saved, .agents, .computers])
        #expect(under.more.first == .home)
        let empty = TabLayout(bar: [], more: []).normalized()
        #expect(empty.bar.count == 3)
        #expect(empty.more.count == 5)
    }

    @Test func dragFromMoreOntoTheBarPushesTheLastBarPageToTheTopOfMore() {
        // 53b: Agents dropped under Activity; Tasks goes to the top of In More.
        let result = TabLayout.default.moving(from: .init(section: .more, index: 0), to: .init(section: .bar, index: 2))
        #expect(result.layout.bar == [.home, .activity, .agents])
        #expect(result.layout.more == [.tasks, .computers, .artifacts, .saved, .settings])
        #expect(result.displaced == .pushedToMore(.tasks))
    }

    @Test func dropInTheLastBarSlotPushesTheOriginalThird() {
        let result = TabLayout.default.moving(from: .init(section: .more, index: 3), to: .init(section: .bar, index: 3))
        #expect(result.layout.bar == [.home, .activity, .saved])
        #expect(result.layout.more == [.tasks, .agents, .computers, .artifacts, .settings])
        #expect(result.displaced == .pushedToMore(.tasks))
    }

    @Test func dragOffTheBarPullsTheTopOfMoreOn() {
        let result = TabLayout.default.moving(from: .init(section: .bar, index: 0), to: .init(section: .more, index: 2))
        #expect(result.layout.bar == [.activity, .tasks, .agents])
        #expect(result.layout.more == [.computers, .home, .artifacts, .saved, .settings])
        #expect(result.displaced == .pulledToBar(.agents))
        #expect(result.layout.bar.count == 3)
    }

    @Test func dragOffTheBarToTheTopOfMoreDoesNotPullItselfBack() {
        let result = TabLayout.default.moving(from: .init(section: .bar, index: 2), to: .init(section: .more, index: 0))
        #expect(result.layout.bar == [.home, .activity, .agents])
        #expect(result.layout.more == [.tasks, .computers, .artifacts, .saved, .settings])
    }

    @Test func reorderWithinASectionOnlyChangesOrder() {
        let bar = TabLayout.default.moving(from: .init(section: .bar, index: 0), to: .init(section: .bar, index: 2))
        #expect(bar.layout.bar == [.activity, .tasks, .home])
        #expect(bar.layout.more == TabLayout.default.more)
        #expect(bar.displaced == .none)
        let more = TabLayout.default.moving(from: .init(section: .more, index: 4), to: .init(section: .more, index: 0))
        #expect(more.layout.more == [.settings, .agents, .computers, .artifacts, .saved])
        #expect(more.layout.bar == TabLayout.default.bar)
    }

    @Test func accessibilityMovesAreOfferedOnlyWhereValid() {
        let layout = TabLayout.default
        #expect(layout.movingUp(.home) == nil)
        #expect(layout.movingDown(.tasks) == nil)
        #expect(layout.movingUp(.agents) == nil)
        #expect(layout.movingDown(.settings) == nil)
        #expect(layout.movingToBar(.home) == nil)
        #expect(layout.movingToMore(.agents) == nil)
        #expect(layout.movingUp(.activity)?.bar == [.activity, .home, .tasks])
        #expect(layout.movingDown(.agents)?.more == [.computers, .agents, .artifacts, .saved, .settings])
        let toBar = layout.movingToBar(.saved)
        #expect(toBar?.layout.bar == [.home, .activity, .saved])
        #expect(toBar?.displaced == .pushedToMore(.tasks))
        let toMore = layout.movingToMore(.home)
        #expect(toMore?.layout.bar == [.activity, .tasks, .agents])
        #expect(toMore?.layout.more.first == .home)
        #expect(toMore?.displaced == .pulledToBar(.agents))
    }

    @Test func decodeIsLenient() {
        #expect(TabLayout.decode(nil) == .default)
        #expect(TabLayout.decode("not json") == .default)
        let decoded = TabLayout.decode(#"{"bar":["agents","hologram","home"],"more":["settings"]}"#)
        #expect(decoded.bar == [.agents, .home, .settings])
        #expect(decoded.more == [.activity, .tasks, .computers, .artifacts, .saved])
        #expect(TabLayout.decode(TabLayout.default.jsonText) == .default)
    }
}

@MainActor
struct TabLayoutStoreTests {
    private func defaults() -> UserDefaults {
        UserDefaults(suiteName: "raft.tests.tabLayout.\(UUID().uuidString)")!
    }

    @Test func everyChangeIsSavedAndReadBack() {
        let suite = defaults()
        let store = TabLayoutStore(defaults: suite)
        #expect(store.layout == .default)
        let next = TabLayout.default.moving(from: .init(section: .more, index: 0), to: .init(section: .bar, index: 2)).layout
        store.set(next)
        #expect(suite.string(forKey: TabLayoutStore.key) == next.jsonText)
        #expect(TabLayoutStore(defaults: suite).layout == next)
    }

    @Test func savedLayoutIsNormalizedOnRead() {
        let suite = defaults()
        suite.set(#"{"bar":["saved","saved"],"more":[]}"#, forKey: TabLayoutStore.key)
        let store = TabLayoutStore(defaults: suite)
        #expect(store.layout.bar.count == 3)
        #expect(store.layout.bar.first == .saved)
        #expect(Set(store.layout.bar + store.layout.more) == Set(AppTab.allCases))
    }

    @Test func resetIsANoOpWhenAlreadyDefault() {
        let suite = defaults()
        let store = TabLayoutStore(defaults: suite)
        #expect(store.reset() == false)
        #expect(suite.string(forKey: TabLayoutStore.key) == nil)
        store.set(TabLayout(bar: [.agents, .home, .activity], more: [.tasks, .artifacts, .saved, .settings]))
        #expect(store.reset() == true)
        #expect(store.layout == .default)
        #expect(TabLayoutStore(defaults: suite).layout == .default)
    }

    private func model(_ store: TabLayoutStore = .inMemory()) -> AppModel {
        let core = CoreServices.make(environment: .production, appInfo: .current, secure: InMemorySecureStore(), urlSession: URLSession(configuration: .ephemeral))
        return AppModel(core: core, preferences: .inMemory(readOnly: true), tabLayout: store, isPreview: true)
    }

    @Test func appModelFollowsTheSelectedPageIntoMore() {
        let model = model()
        model.select(.tasks)
        #expect(!model.isMoreSelected)
        model.applyTabLayout(TabLayout.default.movingToMore(.tasks)!.layout)
        #expect(model.isMoreSelected)
        #expect(model.overflowTab == .tasks)
        #expect(model.tab == .tasks)
        #expect(model.tabLayout.slotPage == .tasks)
    }

    // §16.2c: the last slot remembers its page.

    @Test func lastSlotDefaultsToSettings() {
        let store = TabLayoutStore(defaults: defaults())
        #expect(store.slotPage == .settings)
        #expect(model(store).overflowTab == .settings)
    }

    @Test func lastSlotSurvivesAColdStart() {
        let suite = defaults()
        let first = model(TabLayoutStore(defaults: suite))
        first.select(.agents)
        first.select(.home)
        #expect(first.overflowTab == .agents)
        #expect(suite.string(forKey: TabLayoutStore.slotKey) == "agents")
        let cold = model(TabLayoutStore(defaults: suite))
        #expect(cold.tab == .home)
        #expect(cold.overflowTab == .agents)
    }

    @Test func lastSlotFallsBackWhenItsPageIsOnTheBarOrUnreadable() {
        let suite = defaults()
        suite.set("agents", forKey: TabLayoutStore.slotKey)
        let store = TabLayoutStore(defaults: suite)
        store.set(TabLayout(bar: [.home, .agents, .tasks], more: [.activity, .artifacts, .saved, .settings]))
        #expect(store.slotPage == .activity)
        suite.set("nonsense", forKey: TabLayoutStore.slotKey)
        #expect(TabLayoutStore(defaults: suite).slotPage == .activity)
        // Artifacts is now available and remembered when selected.
        #expect(TabLayout(bar: [.home, .activity, .tasks], more: [.artifacts, .saved, .agents, .settings]).slotPage(remembered: "artifacts") == .artifacts)
    }

    @Test func pickingTheSlotsPageFromTheMenuGoesToItsRoot() {
        let model = model()
        model.select(.agents)
        model.setPath([.servers], for: .agents)
        model.select(.home)
        model.select(.agents)
        #expect(model.tab == .agents)
        #expect(model.path(for: .agents).isEmpty)
        model.setPath([.servers], for: .agents)
        model.select(.agents)
        #expect(model.path(for: .agents).isEmpty)
    }

    @Test func pickingAnotherPageSwapsTheSlot() {
        let model = model()
        #expect(model.overflowTab == .settings)
        model.select(.saved)
        #expect(model.overflowTab == .saved)
        model.select(.artifacts)
        #expect(model.tab == .artifacts)
        #expect(model.overflowTab == .artifacts)
    }
}

// MARK: Agent status (§16.3, §16.9)

private func agent(
    _ id: String = "a1",
    name: String = "nova",
    activity: String? = "online",
    status: String? = "active",
    machineId: String? = "m1",
    detailKind: String? = nil,
    runtime: String? = "claude",
    creatorId: String? = nil,
    deletedAt: String? = nil,
    external: Bool? = nil
) -> AgentProfile {
    AgentProfile(
        id: id, name: name, displayName: name.capitalized, runtime: runtime, activity: activity, status: status, deletedAt: deletedAt,
        activityDetailKind: detailKind, machineId: machineId, creatorType: creatorId == nil ? nil : "user", creatorId: creatorId, external: external
    )
}

private let onlineMachine = AgentMachine(id: "m1", name: "mac-studio", status: "online")
private let offlineMachine = AgentMachine(id: "m1", name: "mac-studio", status: "offline", lastHeartbeat: "2026-11-27T10:42:00Z")

struct AgentStatusTests {
    @Test func runtimeStatusNormalizesActivityThenLifecycle() {
        #expect(AgentRuntimeStatus.normalized(activity: "Working", status: "active") == .working)
        #expect(AgentRuntimeStatus.normalized(activity: "compacting", status: nil) == .working)
        #expect(AgentRuntimeStatus.normalized(activity: "thinking", status: "active") == .thinking)
        #expect(AgentRuntimeStatus.normalized(activity: "active", status: "stopped") == .offline)
        #expect(AgentRuntimeStatus.normalized(activity: nil, status: "active") == nil)
        #expect(AgentRuntimeStatus.normalized(activity: "idle", status: "active") == .idle)
        #expect(AgentRuntimeStatus.normalized(activity: "failed", status: nil) == .error)
        #expect(AgentRuntimeStatus.normalized(activity: "mystery", status: "inactive") == .offline)
    }

    @Test func deriveOrdersRemovedComputerErrorStoppedRuntime() {
        #expect(AgentState.derive(agent(deletedAt: "2026-11-01T00:00:00Z"), machine: onlineMachine) == .removed)
        #expect(AgentState.derive(agent(activity: "working", status: "stopped"), machine: offlineMachine) == .computerOffline)
        #expect(AgentState.derive(agent(activity: "offline", detailKind: "machine_disconnected"), machine: nil) == .computerOffline)
        #expect(AgentState.derive(agent(activity: "error", status: "stopped"), machine: onlineMachine) == .error)
        #expect(AgentState.derive(agent(activity: "offline", status: "stopped"), machine: onlineMachine) == .stopped)
        #expect(AgentState.derive(agent(activity: "working"), machine: onlineMachine) == .working)
        #expect(AgentState.derive(agent(activity: "thinking"), machine: onlineMachine) == .thinking)
        #expect(AgentState.derive(agent(activity: "idle"), machine: onlineMachine) == .online)
        #expect(AgentState.derive(agent(activity: nil, status: "active"), machine: nil) == .online)
        #expect(AgentState.derive(agent(activity: "disconnected"), machine: onlineMachine) == .offline)
    }

    @Test func externalAgentsIgnoreComputersAndLifecycle() {
        let external = agent(activity: "online", machineId: nil, runtime: "external")
        #expect(external.isExternal)
        #expect(AgentState.derive(external, machine: offlineMachine) == .online)
        #expect(AgentState.derive(agent(activity: "offline", runtime: "external"), machine: nil) == .offline)
        #expect(AgentState.derive(agent(activity: "working", external: true), machine: offlineMachine) == .working)
    }

    @Test func groupsSortWorkingByStartOnlineByNameOfflineByCause() {
        func item(_ name: String, _ state: AgentState, since: Date? = nil) -> AgentListItem {
            AgentListItem(agent: agent(name, name: name), machine: nil, state: state, busySince: since)
        }
        let groups = AgentGrouping.groups([
            item("rune", .stopped), item("pico", .online), item("nova", .working, since: Date(timeIntervalSince1970: 200)),
            item("cindy", .computerOffline), item("atlas", .online), item("ruby", .thinking, since: Date(timeIntervalSince1970: 100)),
            item("zed", .error), item("old", .removed), item("bob", .offline),
        ])
        #expect(groups.map(\.kind) == [.working, .online, .offline])
        #expect(groups[0].items.map(\.agent.name) == ["nova", "ruby"])
        #expect(groups[1].items.map(\.agent.name) == ["atlas", "pico"])
        #expect(groups[2].items.map(\.agent.name) == ["zed", "cindy", "rune", "bob"])
        #expect(AgentGrouping.groups([item("old", .removed)]).isEmpty)
    }

    @Test func permissionsFollowRoleCreatorAndState() {
        let up = agent(activity: "working", creatorId: "u-other")
        let member = AgentPermissions.resolve(agent: up, state: .working, role: "member", currentUserId: "u-me")
        #expect(member.showsInterrupt && member.canInterrupt)
        #expect(!member.showsStop)
        #expect(!member.showsStart)

        let creator = AgentPermissions.resolve(agent: agent(activity: "online", creatorId: "u-me"), state: .online, role: "member", currentUserId: "u-me")
        #expect(creator.showsStop)
        #expect(creator.showsInterrupt && !creator.canInterrupt)

        let admin = AgentPermissions.resolve(agent: up, state: .working, role: "Admin", currentUserId: "u-me")
        #expect(admin.showsStop && admin.showsInterrupt)

        let guest = AgentPermissions.resolve(agent: agent(creatorId: "u-me"), state: .online, role: "guest", currentUserId: "u-me")
        #expect(!guest.showsStop && !guest.showsInterrupt && !guest.showsStart && !guest.showsProfile)

        let stopped = AgentPermissions.resolve(agent: agent(status: "stopped"), state: .stopped, role: "member", currentUserId: "u-me")
        #expect(stopped.showsStart && stopped.canStart && !stopped.showsStop && !stopped.showsInterrupt)

        let computerDown = AgentPermissions.resolve(agent: agent(), state: .computerOffline, role: "owner", currentUserId: "u-me")
        #expect(computerDown.showsStart && !computerDown.canStart)

        let external = AgentPermissions.resolve(agent: agent(runtime: "external"), state: .online, role: "owner", currentUserId: "u-me")
        #expect(!external.showsStop && !external.showsInterrupt && !external.showsStart)
    }

    @Test func compactNumbersAndUsageDays() {
        #expect(AgentNumbers.compact(980) == "980")
        #expect(AgentNumbers.compact(1_400_000) == "1.4M")
        #expect(AgentNumbers.compact(124_000) == "124K")
        #expect(AgentNumbers.compact(12_345) == "12.3K")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        // 2026-11-28 09:00 in Shanghai = 01:00 UTC; the local day began 2026-11-27 16:00 UTC.
        let now = ISO8601DateFormatter().date(from: "2026-11-28T01:00:00Z")!
        #expect(AgentNumbers.usageDays(now: now, calendar: calendar) == ["2026-11-27", "2026-11-28"])
    }

    @Test func usageSumsTokenKindsForTheAgentAndDays() {
        let body = #"""
        {"agents":[{"agent_id":"a1","computer_reports_usage":true,"runtime_reports_usage":true},{"agent_id":"a2","computer_reports_usage":false}],
         "rows":[{"agent_id":"a1","day":"2026-11-28","turns":30,"input_new":1000,"cache_read":2000,"cache_write":300,"output":400,"reasoning_output":50},
                 {"agent_id":"a1","day":"2026-11-27","turns":8,"input_new":10},
                 {"agent_id":"a1","day":"2026-11-20","turns":99},
                 {"agent_id":"a2","day":"2026-11-28","turns":5}],
         "context":[{"agent_id":"a1","at":"2026-11-28T01:00:00Z","context_used":100,"context_window":200},
                    {"agent_id":"a1","at":"2026-11-28T02:00:00Z","context_used":124000,"context_window":200000}]}
        """#
        let summary = AgentUsageSummary.parse(Data(body.utf8), agentId: "a1", days: ["2026-11-27", "2026-11-28"])
        #expect(summary.reported)
        #expect(summary.turns == 38)
        #expect(summary.tokens == 1710)
        #expect(summary.contextUsed == 124_000)
        #expect(summary.contextWindow == 200_000)
        #expect(!AgentUsageSummary.parse(Data(body.utf8), agentId: "a2", days: ["2026-11-28"]).reported)
    }

    @Test func stepPresentationsMapKinds() {
        let read = AgentLogEntry(json: .object(["timestamp": .string("2026-11-28T01:00:00Z"), "entry": .object(["kind": .string("tool_start"), "toolName": .string("Read"), "toolInput": .object(["file_path": .string("a.swift")])])]), index: 0)
        #expect(read.flatMap(AgentStepPresentation.make)?.title == "Read file")
        #expect(read.flatMap(AgentStepPresentation.make)?.detail == "a.swift")
        #expect(read?.timestamp != nil)
        let summary = AgentLogEntry(id: "s", timestamp: nil, kind: "turn_summary")
        #expect(AgentStepPresentation.make(summary) == nil)
        #expect(AgentStepPresentation.toolLabel("mcp_custom").title == "mcp_custom")
        let interrupted = AgentLogEntry(id: "i", timestamp: nil, kind: "status", detailKind: "turn_interrupted", actor: "Maya")
        #expect(AgentStepPresentation.make(interrupted)?.title == "Turn interrupted")
        #expect(AgentStepPresentation.make(interrupted)?.detail == "Interrupted by Maya")
    }
}

// MARK: Controls (§16.5, §16.6)

@MainActor
struct AgentControlTests {
    private func store(_ core: TestCore, readOnly: Bool = false, agents: [AgentProfile]? = nil) -> AgentsStore {
        let store = AgentsStore(api: core.api, serverId: "srv-1", currentUserId: "u-1", preferences: .inMemory(readOnly: readOnly))
        store.debugSeed(agents: agents ?? [agent(activity: "working"), agent("a2", name: "rune", activity: "offline", status: "stopped")], machines: [onlineMachine])
        return store
    }

    @Test func readOnlyRefusesEveryControlWithoutARequest() async {
        let core = TestCore(session: sampleSession())
        let store = store(core, readOnly: true)
        for action in [AgentControlAction.start, .stop, .interrupt] {
            await #expect(throws: StoreError.readOnly) {
                _ = try await store.perform(action, agentId: "a1")
            }
        }
        #expect(core.server.requests.isEmpty)
        #expect(store.inFlight.isEmpty)
        let feedback = AgentControlFeedback.failure(StoreError.readOnly, name: "Nova")
        #expect(feedback.text == "Read-only mode is on: nothing is sent to the server.")
        #expect(!feedback.success)
    }

    @Test func startAndStopPostWithoutABody() async throws {
        let core = TestCore(session: sampleSession())
        core.server.on("POST agents/a2/start", .json(200, "{}"))
        core.server.on("POST agents/a1/stop", .json(200, "{}"))
        let store = store(core)
        #expect(try await store.perform(.start, agentId: "a2") == .started)
        #expect(store.state(of: store.agent("a2")!) == .online)
        #expect(try await store.perform(.stop, agentId: "a1") == .stopped)
        #expect(store.state(of: store.agent("a1")!) == .stopped)
        let start = core.server.requests("POST agents/a2/start")
        let stop = core.server.requests("POST agents/a1/stop")
        #expect(start.count == 1 && stop.count == 1)
        #expect(start[0].body?.isEmpty ?? true)
        #expect(stop[0].body?.isEmpty ?? true)
        #expect(store.inFlight.isEmpty)
    }

    @Test func interruptPostsAnEmptyObjectAndReadsTheOutcome() async throws {
        let core = TestCore(session: sampleSession())
        core.server.on("POST agents/a1/interrupt-turn", replies: [
            .json(200, #"{"outcome":"interrupted"}"#),
            .json(200, #"{"outcome":"restarted"}"#),
            .json(200, #"{"outcome":"not_running"}"#),
        ])
        let store = store(core)
        #expect(try await store.perform(.interrupt, agentId: "a1") == .interrupt(.interrupted))
        #expect(store.state(of: store.agent("a1")!) == .online)
        #expect(try await store.perform(.interrupt, agentId: "a1") == .interrupt(.restarted))
        #expect(try await store.perform(.interrupt, agentId: "a1") == .interrupt(.notRunning))
        let sent = core.server.requests("POST agents/a1/interrupt-turn")
        #expect(sent.count == 3)
        #expect(sent[0].json == .object([:]))
        #expect(sent[0].header("Content-Type")?.contains("application/json") == true)
        #expect(AgentControlFeedback.success(.interrupt(.restarted), name: "Nova").text == "Nova was restarted to stop the turn")
        #expect(AgentControlFeedback.success(.interrupt(.notRunning), name: "Nova").text == "Nova wasn’t working on anything")
    }

    @Test func oneControlAtATimePerAgent() async throws {
        let core = TestCore(session: sampleSession())
        core.server.latency = 0.3
        core.server.on("POST agents/a1/stop", .json(200, "{}"))
        core.server.on("POST agents/a2/start", .json(200, "{}"))
        let store = store(core)
        let first = Task { try await store.perform(.stop, agentId: "a1") }
        #expect(await eventually { await MainActor.run { store.inFlight["a1"] == .stop } })
        await #expect(throws: AgentControlError.inFlight) {
            _ = try await store.perform(.interrupt, agentId: "a1")
        }
        // Another agent is not blocked.
        #expect(try await store.perform(.start, agentId: "a2") == .started)
        #expect(try await first.value == .stopped)
        #expect(store.inFlight.isEmpty)
        #expect(core.server.count("POST agents/a1/stop") == 1)
        #expect(core.server.count("POST agents/a1/interrupt-turn") == 0)
    }

    @Test func failedControlLeavesTheStateAndClearsInFlight() async {
        let core = TestCore(session: sampleSession())
        core.server.on("POST agents/a1/stop", .json(403, #"{"error":"Forbidden"}"#))
        let store = store(core)
        await #expect(throws: APIError.self) {
            _ = try await store.perform(.stop, agentId: "a1")
        }
        #expect(store.state(of: store.agent("a1")!) == .working)
        #expect(store.inFlight.isEmpty)
    }

    @Test func failuresMapToTheirToasts() {
        func http(_ status: Int, _ code: String?, _ error: String? = nil) -> APIError {
            var fields: [String] = []
            if let code { fields.append(#""code":"\#(code)""#) }
            if let error { fields.append(#""error":"\#(error)""#) }
            return .http(status: status, body: ServerErrorBody.parse(Data("{\(fields.joined(separator: ","))}".utf8)), traceId: nil)
        }
        let offline = AgentControlFeedback.failure(http(409, "computer_offline", "Computer is offline"), name: "Cindy")
        #expect(offline.text == "Cindy’s computer is offline")
        #expect(offline.follow == .refresh)
        let upgrade = AgentControlFeedback.failure(http(409, "computer_upgrade_required"), name: "Nova")
        #expect(upgrade.text == "Update Raft on Nova to control this agent from your phone")
        #expect(upgrade.follow == .manageOnWeb)
        let forbidden = AgentControlFeedback.failure(http(403, nil, "Forbidden"), name: "Nova")
        #expect(forbidden.text == "You don’t have permission to do that")
        #expect(forbidden.follow == .refreshPermissions)
        let other = AgentControlFeedback.failure(http(400, nil, "Agent is busy"), name: "Nova")
        #expect(other.text == "Agent is busy")
        let network = AgentControlFeedback.failure(APIError.transport("offline"), name: "Nova")
        #expect(network.text == "Couldn’t reach the server. Try again.")
        #expect(AgentControlFeedback.success(.started, name: "Rune").text == "Started Rune")
        #expect(AgentControlFeedback.success(.stopped, name: "Nova").text == "Stopped Nova")
    }

    @Test func liveActivityUpdatesTheRowAndLingers() async {
        let core = TestCore(session: sampleSession())
        let store = store(core, agents: [agent(activity: "online")])
        _ = store.handle(name: "agent:activity", payload: .object(["agentId": .string("a1"), "activity": .string("working"), "detail": .string("Replying in #research")]))
        #expect(store.state(of: store.agent("a1")!) == .working)
        #expect(store.busyDetail(for: store.agent("a1")!, at: .now) == "Replying in #research")
        #expect(store.busySince["a1"] != nil)
        _ = store.handle(name: "agent:activity", payload: .object(["agentId": .string("a1"), "activity": .string("online")]))
        #expect(store.state(of: store.agent("a1")!) == .online)
        // Kept 5s so the row does not flicker between turns.
        #expect(store.busyDetail(for: store.agent("a1")!, at: .now) == "Replying in #research")
        _ = store.handle(name: "machine:status", payload: .object(["machineId": .string("m1"), "status": .string("offline")]))
        #expect(store.state(of: store.agent("a1")!) == .computerOffline)
        #expect(store.handle(name: "message:new", payload: .null) == false)
    }

    @Test func sectionsTurnPrivateOn403() async {
        let core = TestCore(session: sampleSession())
        core.server.on("GET agents/a1/activity-log", .json(403, #"{"error":"Forbidden"}"#))
        core.server.on("GET reminders", .json(200, #"{"reminders":[]}"#))
        core.server.on("GET servers/srv-1/agent-usage", .json(200, "{}"))
        let store = AgentsStore(api: core.api, serverId: "srv-1", currentUserId: "u-1", preferences: .inMemory(readOnly: true))
        await store.loadLog("a1")
        await store.loadReminders("a1")
        #expect(store.logs["a1"] == .forbidden)
        #expect(store.isPrivate("a1"))
        #expect(store.reminders["a1"] == .loaded([]))
    }
}

// MARK: Reminder rules (§16.4 4c)

struct ReminderRecurrenceTests {
    @Test func daily() {
        #expect(ReminderRecurrence.parse("daily at 10:00 Asia/Shanghai") == .daily(hour: 10, minute: 0, timeZone: "Asia/Shanghai"))
        #expect(ReminderRecurrence.parse("every day at 07:30 UTC") == .daily(hour: 7, minute: 30, timeZone: "UTC"))
        #expect(ReminderRecurrence.parse("daily at 23:05") == .daily(hour: 23, minute: 5, timeZone: nil))
    }

    @Test func weekly() {
        #expect(ReminderRecurrence.parse("weekly on monday at 09:00 Asia/Shanghai") == .weekly(weekday: 2, hour: 9, minute: 0, timeZone: "Asia/Shanghai"))
        #expect(ReminderRecurrence.parse("every friday at 17:45 America/Los_Angeles") == .weekly(weekday: 6, hour: 17, minute: 45, timeZone: "America/Los_Angeles"))
        #expect(ReminderRecurrence.parse("weekly sun at 08:00") == .weekly(weekday: 1, hour: 8, minute: 0, timeZone: nil))
    }

    @Test func intervals() {
        #expect(ReminderRecurrence.parse("every 30 minutes") == .interval(30, .minute))
        #expect(ReminderRecurrence.parse("every 2 hours") == .interval(2, .hour))
        #expect(ReminderRecurrence.parse("every 3 days") == .interval(3, .day))
        #expect(ReminderRecurrence.parse("every minute") == .interval(1, .minute))
        #expect(ReminderRecurrence.parse("every 2h") == .interval(2, .hour))
    }

    @Test func timeZones() {
        #expect(ReminderRecurrence.parse("daily at 10:00 america/new_york") == .daily(hour: 10, minute: 0, timeZone: "America/New_York"))
        #expect(ReminderRecurrence.parse("daily at 10:00 GMT") == .daily(hour: 10, minute: 0, timeZone: "UTC"))
        #expect(ReminderRecurrence.parse("daily at 10:00 Mars/Olympus") == nil)
        let shanghai = TimeZone(identifier: "Asia/Shanghai")!
        let locale = Locale(identifier: "en_GB")
        // Same zone as the device: no zone suffix.
        #expect(ReminderRecurrence.daily(hour: 10, minute: 0, timeZone: "Asia/Shanghai").text(locale: locale, deviceTimeZone: shanghai) == "Daily at 10:00")
        // Another zone: its short name is added.
        let text = ReminderRecurrence.daily(hour: 10, minute: 0, timeZone: "America/Los_Angeles").text(locale: locale, deviceTimeZone: shanghai)
        #expect(text.hasPrefix("Daily at 10:00 "))
        #expect(text.count > "Daily at 10:00 ".count)
    }

    @Test func caseAndSpacingDoNotMatter() {
        #expect(ReminderRecurrence.parse("DAILY AT 10:00 ASIA/SHANGHAI") == .daily(hour: 10, minute: 0, timeZone: "Asia/Shanghai"))
        #expect(ReminderRecurrence.parse("  Every   Monday at 09:00  ") == .weekly(weekday: 2, hour: 9, minute: 0, timeZone: nil))
        #expect(ReminderRecurrence.parse("Every 30 Minutes") == .interval(30, .minute))
    }

    @Test func unknownRulesAreNotParsed() {
        #expect(ReminderRecurrence.parse("monthly on day 1 at 09:00 Asia/Shanghai") == nil)
        #expect(ReminderRecurrence.parse("every monday, wednesday at 09:00") == nil)
        #expect(ReminderRecurrence.parse("0 9 * * 1-5") == nil)
        #expect(ReminderRecurrence.parse("every 30 seconds") == nil)
        #expect(ReminderRecurrence.parse("daily at 25:00") == nil)
        #expect(ReminderRecurrence.parse("every 0 minutes") == nil)
        #expect(ReminderRecurrence.parse("") == nil)
        #expect(ReminderRecurrence.parse(nil) == nil)
    }

    @Test func intervalTextIsSingularForOne() {
        #expect(ReminderRecurrence.interval(30, .minute).text() == "Every 30 minutes")
        #expect(ReminderRecurrence.interval(1, .hour).text(locale: Locale(identifier: "en_US")).contains("hour"))
        let weekly = ReminderRecurrence.weekly(weekday: 2, hour: 9, minute: 0, timeZone: nil).text(locale: Locale(identifier: "en_GB"), deviceTimeZone: TimeZone(identifier: "UTC")!)
        #expect(weekly == "Every Monday at 09:00")
    }

    @Test func reminderChannelComesFromThePermalink() throws {
        let json = ##"{"reminders":[{"reminderId":"r1","title":"Daily report","fireAt":"2026-11-28T02:00:00Z","status":"scheduled","msgRef":"#research","msgPermalink":"https://app.raft.chat/s/xin/channel/c-123/m/9","recurrence":{"description":"daily at 10:00 Asia/Shanghai"}}]}"##
        let list = try ListEnvelope<AgentReminder>.decode(Data(json.utf8), keys: ["reminders"], path: "reminders", traceId: nil)
        #expect(list.count == 1)
        #expect(list[0].id == "r1")
        #expect(list[0].channelId == "c-123")
        #expect(list[0].channelName == "research")
        #expect(list[0].recurrence == "daily at 10:00 Asia/Shanghai")
        #expect(list[0].fireDate != nil)
    }
}

// MARK: Avatar to agent page (§16.15)

@MainActor
struct AgentEntryTests {
    private func dm(_ id: String) -> AppRoute {
        .conversation(ConversationRef(channelId: id, title: "Nova", kind: .directMessage))
    }

    @Test func messageFromTheAgentsOwnDMGoesBack() {
        let peers = ["dm-nova": "a-nova", "dm-ruby": "a-ruby"]
        let lookup: (String) -> String? = { peers[$0] }
        #expect(AgentControlRunner.returnsToDirectMessage(path: [dm("dm-nova"), .agent("a-nova")], agentId: "a-nova", peerOf: lookup))
        // Another agent's DM, a channel, or the Agents page: a new DM is pushed.
        #expect(!AgentControlRunner.returnsToDirectMessage(path: [dm("dm-ruby"), .agent("a-nova")], agentId: "a-nova", peerOf: lookup))
        #expect(!AgentControlRunner.returnsToDirectMessage(path: [.conversation(ConversationRef(channelId: "c1", title: "all", kind: .channel)), .agent("a-nova")], agentId: "a-nova", peerOf: lookup))
        #expect(!AgentControlRunner.returnsToDirectMessage(path: [.agent("a-nova")], agentId: "a-nova", peerOf: lookup))
        #expect(!AgentControlRunner.returnsToDirectMessage(path: [dm("dm-nova"), .agent("a-nova"), .agentLog("a-nova")], agentId: "a-nova", peerOf: lookup))
    }
}

// MARK: Live agent status indicator parity

@MainActor
struct AgentStatusRealtimeTests {
    private func makeAgent(
        id: String = "a1",
        name: String = "da-feiyu",
        status: String? = "active",
        activity: String? = "online",
        machineId: String? = "m1"
    ) -> AgentProfile {
        AgentProfile(
            id: id,
            name: name,
            displayName: name,
            activity: activity,
            status: status,
            machineId: machineId
        )
    }

    @Test func presenceFromAgentStateCoversAllStates() {
        #expect(Presence(state: .working) == .busy)
        #expect(Presence(state: .thinking) == .busy)
        #expect(Presence(state: .online) == .online)
        #expect(Presence(state: .error) == .error)
        #expect(Presence(state: .stopped) == .offline)
        #expect(Presence(state: .computerOffline) == .offline)
        #expect(Presence(state: .offline) == .offline)
        #expect(Presence(state: .removed) == .offline)
    }

    @Test func directoryStoreUpdatesPresenceFromActivityCoarseStateAndMachineStatus() {
        let directory = DirectoryStore(api: nil, serverId: "srv-1")
        directory.debugSeed(agents: [makeAgent(id: "a1", activity: "online", machineId: "m1")], members: [])
        #expect(directory.presence(forAgent: "a1") == .online)
        #expect(directory.persona(type: "agent", id: "a1", name: nil).presence == .online)

        // Detailed agent:activity transitions online -> working -> online immediately.
        directory.handle(
            name: SocketEventName.agentActivity,
            payload: .object([
                "agentId": "a1",
                "activity": "working",
                "detail": "Running command…",
                "serverSeq": 10
            ])
        )
        #expect(directory.presence(forAgent: "a1") == .busy)
        #expect(directory.persona(type: "agent", id: "a1", name: nil).presence == .busy)

        // Stale serverSeq is ignored.
        directory.handle(
            name: SocketEventName.agentActivity,
            payload: .object(["agentId": "a1", "activity": "online", "serverSeq": 9])
        )
        #expect(directory.presence(forAgent: "a1") == .busy)

        // Coarse agent:activity_state transitions working -> online when not subscribed.
        directory.handle(
            name: SocketEventName.agentActivityState,
            payload: .object([
                "agentId": "a1",
                "state": "online",
                "activity": "online",
                "serverSeq": 11
            ]),
            isSubscribed: { _ in false }
        )
        #expect(directory.presence(forAgent: "a1") == .online)

        // Duplicate coarse event while subscribed is ignored.
        directory.handle(
            name: SocketEventName.agentActivityState,
            payload: .object([
                "agentId": "a1",
                "state": "busy",
                "activity": "working",
                "serverSeq": 11
            ]),
            isSubscribed: { $0 == "a1" }
        )
        #expect(directory.presence(forAgent: "a1") == .online)

        // Error state maps to .error.
        directory.handle(
            name: SocketEventName.agentActivityState,
            payload: .object(["agentId": "a1", "state": "error", "activity": "error", "serverSeq": 12])
        )
        #expect(directory.presence(forAgent: "a1") == .error)

        // Machine offline overrides to .offline; machine online restores derived state.
        directory.handle(
            name: SocketEventName.machineStatus,
            payload: .object(["machineId": "m1", "status": "offline"])
        )
        #expect(directory.presence(forAgent: "a1") == .offline)

        directory.handle(
            name: SocketEventName.agentActivity,
            payload: .object(["agentId": "a1", "activity": "online", "serverSeq": 13])
        )
        directory.handle(
            name: SocketEventName.machineStatus,
            payload: .object(["machineId": "m1", "status": "online"])
        )
        #expect(directory.presence(forAgent: "a1") == .online)
    }

    @Test func agentsStoreHandlesCoarseActivityStateAndNumericTimestamps() {
        let store = AgentsStore(api: nil, serverId: "srv-1", currentUserId: "u-1", preferences: .inMemory(readOnly: false))
        let fixedNow = Date(timeIntervalSince1970: 1_764_000_050)
        store.now = { fixedNow }
        store.debugSeed(
            agents: [makeAgent(id: "a1", activity: "online", machineId: "m1")],
            machines: [AgentMachine(id: "m1", name: "Mac", status: "online")]
        )

        // Coarse agent:activity_state with Unix ms timestamp transitions online -> working.
        let msTimestamp: Double = 1_764_000_010_000
        store.handle(
            name: SocketEventName.agentActivityState,
            payload: .object([
                "agentId": "a1",
                "state": "busy",
                "activity": "working",
                "timestamp": .number(msTimestamp),
                "serverSeq": 20
            ])
        )
        #expect(store.agent("a1").map(store.state(of:)) == .working)
        #expect(store.busySince["a1"] == Date(timeIntervalSince1970: 1_764_000_010))

        // Detailed event adds detail and higher seq.
        store.handle(
            name: SocketEventName.agentActivity,
            payload: .object([
                "agentId": "a1",
                "activity": "working",
                "detail": "Running command…",
                "serverSeq": 21
            ])
        )
        #expect(store.agent("a1")?.activityDetail == "Running command…")

        // Coarse online clears stale working detail.
        store.handle(
            name: SocketEventName.agentActivityState,
            payload: .object([
                "agentId": "a1",
                "state": "online",
                "activity": "online",
                "serverSeq": 22
            ])
        )
        #expect(store.agent("a1").map(store.state(of:)) == .online)
        #expect(store.agent("a1")?.activityDetail == nil)
    }

    @Test func workspaceRoutesActivityEventsAndRefCountsSubscriptions() async {
        let core = TestCore(session: sampleSession())
        let realtime = FakeRealtime()
        let workspace = Workspace(
            serverId: "srv-1",
            currentUserId: "u-1",
            api: core.api,
            preferences: .inMemory(readOnly: false),
            realtime: realtime
        )
        let agent = makeAgent(id: "a1", activity: "online", machineId: "m1")
        workspace.directory.debugSeed(agents: [agent], members: [])
        workspace.agents.debugSeed(
            agents: [agent],
            machines: [AgentMachine(id: "m1", name: "Mac", status: "online")]
        )

        // Reference-counted subscriptions avoid unsubscribing overlapping agents.
        let releaseA = workspace.acquireAgentActivity(["a1", "a2"])
        #expect(workspace.isAgentActivitySubscribed("a1"))
        #expect(workspace.isAgentActivitySubscribed("a2"))
        #expect(await eventually { realtime.agentSubscribes == [["a1", "a2"]] })

        let releaseB = workspace.acquireAgentActivity(["a1"])
        releaseA()
        #expect(workspace.isAgentActivitySubscribed("a1"))
        #expect(!workspace.isAgentActivitySubscribed("a2"))
        #expect(await eventually { realtime.agentUnsubscribes == [["a2"]] })

        // Workspace routes agent:activity to BOTH directory and agents stores.
        await workspace.handle(.other(name: SocketEventName.agentActivity, args: [
            .object(["agentId": "a1", "activity": "working", "detail": "Thinking", "serverSeq": 5])
        ]))
        #expect(workspace.directory.presence(forAgent: "a1") == .busy)
        #expect(workspace.agents.agent("a1").map(workspace.agents.state(of:)) == .working)

        // Workspace routes agent:activity_state to both stores when seq advances.
        await workspace.handle(.other(name: SocketEventName.agentActivityState, args: [
            .object(["agentId": "a1", "state": "online", "activity": "online", "serverSeq": 6])
        ]))
        #expect(workspace.directory.presence(forAgent: "a1") == .online)
        #expect(workspace.agents.agent("a1").map(workspace.agents.state(of:)) == .online)

        // Releasing last holder unsubscribes a1.
        releaseB()
        #expect(!workspace.isAgentActivitySubscribed("a1"))
        #expect(await eventually { realtime.agentUnsubscribes == [["a2"], ["a1"]] })
    }
}
