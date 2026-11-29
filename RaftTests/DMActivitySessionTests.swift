import Foundation
import Testing
@testable import Raft

@MainActor
struct DMActivitySessionTests {
    // MARK: - Deterministic Clock & Sleep Controller

    @MainActor
    private final class TestClock: Sendable {
        var current: Date
        private var waiters: [(id: UUID, duration: Duration, continuation: CheckedContinuation<Void, Error>)] = []

        init(start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
            self.current = start
        }

        func advance(by seconds: TimeInterval) {
            current = current.addingTimeInterval(seconds)
        }

        func sleep(_ duration: Duration) async throws {
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    waiters.append((id: id, duration: duration, continuation: continuation))
                }
            } onCancel: {
                Task { @MainActor in
                    self.cancelWaiter(id: id)
                }
            }
        }

        private func cancelWaiter(id: UUID) {
            guard let idx = waiters.firstIndex(where: { $0.id == id }) else { return }
            let item = waiters.remove(at: idx)
            item.continuation.resume(throwing: CancellationError())
        }

        var pendingCount: Int { waiters.count }
        var lastDuration: Duration? { waiters.last?.duration }

        func waitForPending(_ count: Int = 1) async {
            for _ in 0..<50 {
                if waiters.count >= count { return }
                await Task.yield()
                try? await Task.sleep(for: .milliseconds(2))
            }
        }

        func resumeNext() async {
            guard !waiters.isEmpty else { return }
            let item = waiters.removeFirst()
            item.continuation.resume()
            for _ in 0..<5 {
                await Task.yield()
            }
        }
    }

    private func makeTracker(
        agentId: String = "agent-1",
        isGuest: Bool = false,
        clock: TestClock
    ) -> DMActivityTracker {
        DMActivityTracker(
            agentId: agentId,
            isGuest: isGuest,
            now: { clock.current },
            sleep: { duration in try await clock.sleep(duration) }
        )
    }

    private func makeEvent(
        agentId: String = "agent-1",
        activity: String? = "working",
        detail: String? = nil,
        detailKind: String? = nil,
        serverSeq: Int64? = nil,
        isHeartbeat: Bool = false,
        isCoarseState: Bool = false
    ) -> DMActivityEvent {
        DMActivityEvent(
            agentId: agentId,
            activity: activity,
            detail: detail,
            detailKind: detailKind,
            activityKind: nil,
            timestamp: nil,
            serverSeq: serverSeq,
            isHeartbeat: isHeartbeat,
            isCoarseState: isCoarseState
        )
    }

    // MARK: - Monotonic serverSeq & Filtering

    @Test func rejectsStaleAndDuplicateServerSeq() {
        let clock = TestClock()
        let tracker = makeTracker(clock: clock)

        tracker.receive(makeEvent(detail: "Reading file", serverSeq: 10))
        #expect(tracker.phase == .working)
        #expect(tracker.displayedStep?.key == "reading_file")
        #expect(tracker.lastServerSeq == 10)

        clock.advance(by: 1.0)
        // Duplicate seq 10 -> ignored
        tracker.receive(makeEvent(detail: "Editing file", serverSeq: 10))
        #expect(tracker.displayedStep?.key == "reading_file")
        #expect(tracker.steps.count == 1)

        // Older seq 9 -> ignored
        tracker.receive(makeEvent(detail: "Running command", serverSeq: 9))
        #expect(tracker.displayedStep?.key == "reading_file")
        #expect(tracker.steps.count == 1)

        // Newer seq 11 -> accepted
        tracker.receive(makeEvent(detail: "Running command", serverSeq: 11))
        #expect(tracker.displayedStep?.key == "running_command")
        #expect(tracker.steps.count == 2)
        #expect(tracker.lastServerSeq == 11)
    }

    @Test func ignoresEventsForOtherAgents() {
        let clock = TestClock()
        let tracker = makeTracker(agentId: "agent-1", clock: clock)

        tracker.receive(makeEvent(agentId: "agent-2", detail: "Reading file", serverSeq: 1))
        #expect(tracker.phase == .idle)
        #expect(tracker.steps.isEmpty)
    }

    @Test func ignoresTransientToolEndEvents() {
        let clock = TestClock()
        let tracker = makeTracker(clock: clock)

        tracker.receive(makeEvent(detail: "Reading file", serverSeq: 1))
        clock.advance(by: 1.0)

        tracker.receive(makeEvent(detail: "Tool finished", detailKind: "tool_end", serverSeq: 2))
        tracker.receive(makeEvent(detail: "Tool finished", detailKind: nil, serverSeq: 3))

        #expect(tracker.phase == .working)
        #expect(tracker.displayedStep?.key == "reading_file")
        #expect(tracker.steps.count == 1)
    }

    // MARK: - 650ms Dwell Coalescing

    @Test func coalescesRapidStepsWithin650msDwellWindow() async {
        let clock = TestClock()
        let tracker = makeTracker(clock: clock)

        tracker.receive(makeEvent(detail: "Reading file", serverSeq: 1))
        #expect(tracker.displayedStep?.key == "reading_file")
        #expect(tracker.steps.count == 1)

        // Arrive 100ms, 250ms, 400ms later -> all within 650ms window
        clock.advance(by: 0.1)
        tracker.receive(makeEvent(detail: "Searching files", serverSeq: 2))
        clock.advance(by: 0.15)
        tracker.receive(makeEvent(detail: "Editing file", serverSeq: 3))
        clock.advance(by: 0.15)
        tracker.receive(makeEvent(detail: "Running command", serverSeq: 4))

        // Still showing initial step until dwell timer fires
        #expect(tracker.displayedStep?.key == "reading_file")
        #expect(tracker.steps.count == 1)

        // Let dwell task start and wait
        await clock.waitForPending(1)
        #expect(clock.pendingCount == 1)

        // Advance past dwell window and resume timer
        clock.advance(by: 0.3)
        await clock.resumeNext()

        // Only the latest incoming action ("running_command") is committed; intermediate ones coalesced
        #expect(tracker.displayedStep?.key == "running_command")
        #expect(tracker.steps.map(\.key) == ["running_command", "reading_file"])
        #expect(tracker.steps[1].endedAt != nil)
        #expect(tracker.steps[0].endedAt == nil)
    }

    // MARK: - 400ms Idle Fallback Delay

    @Test func delaysIdleFallback400msAndCancelsIfWorkResumes() async {
        let clock = TestClock()
        let tracker = makeTracker(clock: clock)

        tracker.receive(makeEvent(detail: "Reading file", serverSeq: 1))
        #expect(tracker.phase == .working)

        // Online arrives while collapsed -> does not immediately drop to idle
        clock.advance(by: 1.0)
        tracker.receive(makeEvent(activity: "online", serverSeq: 2))
        await clock.waitForPending(1)

        #expect(tracker.phase == .working)
        #expect(clock.pendingCount == 1)
        #expect(clock.lastDuration == .milliseconds(400))

        // New working event arrives before 400ms elapses -> cancels idle fallback
        clock.advance(by: 0.2)
        tracker.receive(makeEvent(activity: "working", detail: "Editing file", serverSeq: 3))
        await Task.yield()

        #expect(tracker.phase == .working)
        #expect(tracker.displayedStep?.key == "editing_file")

        // Now send online again and let 400ms elapse -> returns to idle and clears steps
        clock.advance(by: 1.0)
        tracker.receive(makeEvent(activity: "online", serverSeq: 4))
        await clock.waitForPending(1)
        #expect(tracker.phase == .working)

        clock.advance(by: 0.45)
        await clock.resumeNext()

        #expect(tracker.phase == .idle)
        #expect(tracker.displayedStep == nil)
        #expect(tracker.steps.isEmpty)
    }

    // MARK: - Expanded-on-Completion Hold (done-open)

    @Test func holdsDoneOpenWhenAgentCompletesWhileCardIsExpanded() {
        let clock = TestClock()
        let tracker = makeTracker(clock: clock)

        tracker.receive(makeEvent(detail: "Reading file", serverSeq: 1))
        clock.advance(by: 1.0)
        tracker.receive(makeEvent(detail: "Editing file", serverSeq: 2))
        #expect(tracker.canExpand)

        tracker.expand()
        #expect(tracker.isExpanded)

        // Agent finishes while card is expanded -> MUST stay open in `.doneOpen`
        clock.advance(by: 2.0)
        tracker.receive(makeEvent(activity: "online", serverSeq: 3))

        #expect(tracker.phase == .doneOpen)
        #expect(tracker.isExpanded)
        #expect(tracker.steps.count == 2)
        #expect(tracker.steps[0].endedAt != nil)
        #expect(tracker.totalStepCount == 2)

        // Collapsing clears to idle
        tracker.collapse()
        #expect(!tracker.isExpanded)
        #expect(tracker.phase == .idle)
        #expect(tracker.steps.isEmpty)
        #expect(tracker.displayedStep == nil)
    }

    // MARK: - 6-Step Cap Reverse Chronological

    @Test func capsStepsAtSixReverseChronologicalWhileTrackingTotalCount() {
        let clock = TestClock()
        let tracker = makeTracker(clock: clock)

        let details = [
            "Reading file",
            "Searching files",
            "Searching code",
            "Editing file",
            "Running command",
            "Checking messages",
            "Uploading file",
            "Sending message",
        ]

        for (index, detail) in details.enumerated() {
            clock.advance(by: 1.0)
            tracker.receive(makeEvent(detail: detail, serverSeq: Int64(index + 1)))
        }

        #expect(tracker.steps.count == DMActivityTracker.maxSteps)
        #expect(tracker.totalStepCount == details.count)
        // Newest step is index 0
        #expect(tracker.steps[0].key == "sending_message")
        #expect(tracker.steps[1].key == "uploading_file")
        #expect(tracker.steps[5].key == "searching_code")
    }

    // MARK: - Error State & Recovery

    @Test func handlesErrorStateExpansionAndRecovery() {
        let clock = TestClock()
        let tracker = makeTracker(clock: clock)

        tracker.receive(makeEvent(detail: "Running command", serverSeq: 1))
        clock.advance(by: 1.0)
        tracker.receive(makeEvent(activity: "error", serverSeq: 2))

        #expect(tracker.phase == .error)
        #expect(tracker.canExpand)
        #expect(tracker.steps.first?.isError == true)
        #expect(tracker.steps.count == 2)

        tracker.expand()
        #expect(tracker.isExpanded)

        // Agent recovers to online -> collapses and resets to idle
        clock.advance(by: 1.0)
        tracker.receive(makeEvent(activity: "online", serverSeq: 3))
        #expect(tracker.phase == .idle)
        #expect(!tracker.isExpanded)
        #expect(tracker.steps.isEmpty)
    }

    // MARK: - Mid-Run Entry Seeding

    @Test func seedsMidRunWorkingStateOnEntry() throws {
        let clock = TestClock()
        let tracker = makeTracker(clock: clock)
        let json = """
        {
          "id": "agent-1",
          "name": "cindy",
          "displayName": "Cindy",
          "activity": "working",
          "activityDetail": "Running command",
          "activityDetailKind": "tool_start"
        }
        """
        let agent = try RaftJSON.decode(AgentProfile.self, from: Data(json.utf8))
        tracker.seedIfNeeded(agent: agent, state: .working)

        #expect(tracker.phase == .working)
        #expect(tracker.steps.count == 1)
        #expect(tracker.displayedStep?.key == "running_command")
        #expect(tracker.canExpand)
    }

    // MARK: - Guest Degraded Fallback

    @Test func guestCannotExpandAndUsesTypingFallback() async {
        let clock = TestClock()
        let tracker = makeTracker(isGuest: true, clock: clock)

        tracker.setGuestTyping(true)
        #expect(tracker.phase == .working)
        #expect(!tracker.canExpand)

        tracker.expand()
        #expect(!tracker.isExpanded)

        tracker.setGuestTyping(false)
        await clock.waitForPending(1)
        clock.advance(by: 0.45)
        await clock.resumeNext()
        #expect(tracker.phase == .idle)
    }

    @Test func switchingToGuestCollapsesExpandedCard() {
        let clock = TestClock()
        let tracker = makeTracker(isGuest: false, clock: clock)

        tracker.receive(makeEvent(detail: "Reading file", serverSeq: 1))
        tracker.expand()
        #expect(tracker.isExpanded)

        tracker.isGuest = true
        #expect(!tracker.isExpanded)
        #expect(!tracker.canExpand)
    }

    // MARK: - Heartbeat & Coarse State

    @Test func ignoresHeartbeatsAndCoarseUpdatesWhenDetailedWorking() {
        let clock = TestClock()
        let tracker = makeTracker(clock: clock)

        tracker.receive(makeEvent(detail: "Running command", serverSeq: 1))
        clock.advance(by: 2.0)

        tracker.receive(makeEvent(activity: "working", detail: "Thinking", serverSeq: 2, isHeartbeat: true))
        #expect(tracker.displayedStep?.key == "running_command")
        #expect(tracker.steps.count == 1)

        tracker.receive(makeEvent(activity: "working", isCoarseState: true))
        #expect(tracker.displayedStep?.key == "running_command")
        #expect(tracker.steps.count == 1)
    }

    // MARK: - §6 Phrase & Symbol Mapping

    @Test func mapsAllDocumentedPhrasesToExpectedSymbolsAndKeys() {
        let cases: [(activity: String?, detail: String?, detailKind: String?, key: String, symbol: String)] = [
            ("thinking", nil, "thinking_started", "thinking", "ellipsis.bubble"),
            ("working", nil, "starting", "starting", "bolt.fill"),
            ("working", nil, "runtime_starting", "starting", "bolt.fill"),
            ("working", nil, "compacting_context", "compacting_context", "arrow.trianglehead.2.clockwise"),
            ("working", nil, "reviewing_changes", "reviewing_changes", "checkmark.seal"),
            ("working", "Reading file…", nil, "reading_file", "doc.text"),
            ("working", "Editing file…", nil, "editing_file", "pencil"),
            ("working", "Writing file…", nil, "writing_file", "pencil"),
            ("working", "Running command…", nil, "running_command", "terminal"),
            ("working", "Searching files…", nil, "searching_files", "magnifyingglass"),
            ("working", "Searching code…", nil, "searching_code", "magnifyingglass"),
            ("working", "Fetching web…", nil, "fetching_web", "globe"),
            ("working", "Searching web…", nil, "searching_web", "globe"),
            ("working", "Sending message…", nil, "sending_message", "bubble.left"),
            ("working", "Checking messages…", nil, "checking_messages", "bubble.left.and.bubble.right"),
            ("working", "Reading history…", nil, "reading_history", "bubble.left.and.bubble.right"),
            ("working", "Searching messages…", nil, "searching_messages", "bubble.left.and.bubble.right"),
            ("working", "Waiting for messages…", nil, "waiting_messages", "clock"),
            ("working", "Listing tasks…", nil, "listing_tasks", "checklist"),
            ("working", "Creating tasks…", nil, "creating_tasks", "checklist"),
            ("working", "Claiming tasks…", nil, "claiming_tasks", "checklist"),
            ("working", "Updating task status…", nil, "updating_task_status", "checklist"),
            ("working", "Updating tasks…", nil, "updating_tasks", "checklist"),
            ("working", "Uploading file…", nil, "uploading_file", "arrow.up.doc"),
            ("working", "Scheduling reminder…", nil, "scheduling_reminder", "bell"),
            ("working", "Collaborating…", nil, "collaborating", "person.2"),
            ("working", "Starting sub-agent…", nil, "starting_subagent", "person.2"),
            ("working", "Viewing server info…", nil, "viewing_server_info", "server.rack"),
            ("working", "Using Linear…", nil, "using:linear", "wrench.adjustable"),
            ("working", nil, nil, "working", "sparkles"),
            ("error", nil, nil, "error", "exclamationmark.triangle"),
        ]

        for item in cases {
            let resolved = DMActivityMapper.resolve(
                activity: item.activity,
                detail: item.detail,
                detailKind: item.detailKind
            )
            #expect(resolved.key == item.key, "Mismatch key for \(String(describing: item.detail ?? item.detailKind ?? item.activity))")
            #expect(resolved.symbol == item.symbol, "Mismatch symbol for \(String(describing: item.detail ?? item.detailKind ?? item.activity))")
            #expect(!resolved.activeLabel.isEmpty)
            #expect(!resolved.completedLabel.isEmpty)
        }
    }

    @Test func formatsElapsedTimes() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        #expect(DMActivityFormat.elapsed(from: t0, to: t0) == "0s")
        #expect(DMActivityFormat.elapsed(from: t0, to: t0.addingTimeInterval(3.9)) == "3s")
        #expect(DMActivityFormat.elapsed(from: t0, to: t0.addingTimeInterval(65)) == "1m")
        #expect(DMActivityFormat.elapsed(from: t0, to: t0.addingTimeInterval(3600)) == "1h")
    }

    // MARK: - Live Directory Presence Sync While Done-Open

    @Test func workspaceTurnsDirectoryPresenceGreenImmediatelyWhenEnteringDoneOpen() async throws {
        let core = TestCore(session: sampleSession())
        let workspace = Workspace(
            serverId: "srv-1",
            currentUserId: "u-1",
            api: core.api,
            preferences: .inMemory(readOnly: false),
            realtime: FakeRealtime()
        )
        let json = """
        {
          "id": "a-cindy",
          "name": "cindy",
          "displayName": "Cindy",
          "status": "active",
          "activity": "online"
        }
        """
        let agent = try RaftJSON.decode(AgentProfile.self, from: Data(json.utf8))
        workspace.directory.debugSeed(agents: [agent], members: [])

        let clock = TestClock()
        let tracker = makeTracker(agentId: "a-cindy", clock: clock)
        let listenerId = workspace.addAgentActivityListener(agentId: "a-cindy") { event in
            tracker.receive(event)
        }
        defer { workspace.removeAgentActivityListener(listenerId) }

        // Agent starts working -> yellow dot in directory & working phase in tracker.
        await workspace.handle(.other(name: SocketEventName.agentActivity, args: [
            .object(["agentId": "a-cindy", "activity": "working", "detail": "Running command", "serverSeq": 10])
        ]))
        #expect(tracker.phase == .working)
        #expect(workspace.directory.presence(forAgent: "a-cindy") == .busy)
        #expect(workspace.directory.persona(type: "agent", id: "a-cindy", name: "Cindy").presence == .busy)

        // User expands the floating card.
        tracker.expand()
        #expect(tracker.isExpanded)

        // Agent completes (`online`) while card stays expanded -> tracker holds `doneOpen`,
        // and directory presence / message list avatar dot turns green (`.online`) immediately.
        clock.advance(by: 1.5)
        await workspace.handle(.other(name: SocketEventName.agentActivity, args: [
            .object(["agentId": "a-cindy", "activity": "online", "serverSeq": 11])
        ]))
        #expect(tracker.phase == .doneOpen)
        #expect(tracker.isExpanded)
        #expect(workspace.directory.presence(forAgent: "a-cindy") == .online)
        #expect(workspace.directory.persona(type: "agent", id: "a-cindy", name: "Cindy").presence == .online)

        // Also verify `"idle"` completion while expanded turns directory presence `.online` immediately.
        tracker.collapse()
        clock.advance(by: 1.0)
        await workspace.handle(.other(name: SocketEventName.agentActivity, args: [
            .object(["agentId": "a-cindy", "activity": "working", "detail": "Editing file", "serverSeq": 12])
        ]))
        tracker.expand()
        clock.advance(by: 1.0)
        await workspace.handle(.other(name: SocketEventName.agentActivity, args: [
            .object(["agentId": "a-cindy", "activity": "idle", "serverSeq": 13])
        ]))
        #expect(tracker.phase == .doneOpen)
        #expect(tracker.isExpanded)
        #expect(workspace.directory.presence(forAgent: "a-cindy") == .online)
        #expect(workspace.directory.persona(type: "agent", id: "a-cindy", name: "Cindy").presence == .online)
    }

    // MARK: - Status-Only Filtering & Run Boundaries

    @Test func excludesStatusOnlyEventsFromTimelineAndReplacesFallbackImmediately() {
        let clock = TestClock()
        let tracker = makeTracker(clock: clock)

        // Start run with status-only events: capsule shows Working… fallback, timeline stays empty.
        tracker.receive(makeEvent(activity: "working", detail: "Message received", detailKind: "model_request_started", serverSeq: 1))
        #expect(tracker.phase == .working)
        #expect(tracker.steps.isEmpty)
        #expect(tracker.displayedStep == nil)
        #expect(!tracker.canExpand)

        clock.advance(by: 0.1)
        tracker.receive(makeEvent(activity: "working", detail: nil, detailKind: "model_response_started", serverSeq: 2))
        tracker.receive(makeEvent(activity: "working", detail: "Working", serverSeq: 3))
        tracker.receive(makeEvent(activity: "working", detail: "Done", serverSeq: 4))
        #expect(tracker.steps.isEmpty)
        #expect(tracker.displayedStep == nil)

        // First real action arrives immediately (<650ms) and replaces fallback without pushing Working/Done into steps.
        clock.advance(by: 0.1)
        tracker.receive(makeEvent(activity: "thinking", detail: nil, detailKind: "thinking_started", serverSeq: 5))
        #expect(tracker.steps.map(\.key) == ["thinking"])
        #expect(tracker.displayedStep?.key == "thinking")
        #expect(tracker.canExpand)

        // Mid-run status noise and transient end markers do not enter timeline or overwrite current step.
        clock.advance(by: 1.0)
        tracker.receive(makeEvent(activity: "working", detail: nil, detailKind: "thinking_end", serverSeq: 6))
        tracker.receive(makeEvent(activity: "working", detail: nil, detailKind: "model_response_started", serverSeq: 7))
        tracker.receive(makeEvent(activity: "working", detail: "Working…", serverSeq: 8))
        tracker.receive(makeEvent(activity: "working", detail: "Done", serverSeq: 9))
        tracker.receive(makeEvent(activity: "working", detail: "工作中", serverSeq: 10))
        tracker.receive(makeEvent(activity: "working", detail: "已完成", serverSeq: 11))
        #expect(tracker.steps.map(\.key) == ["thinking"])
        #expect(tracker.totalStepCount == 1)

        // Real tool step arrives; subsequent status noise + repeated same tool merges cleanly into 1 step.
        clock.advance(by: 1.0)
        tracker.receive(makeEvent(activity: "working", detail: "Running command…", detailKind: "running_command", serverSeq: 12))
        clock.advance(by: 0.8)
        tracker.receive(makeEvent(activity: "working", detail: "Tool finished", detailKind: "tool_end", serverSeq: 13))
        tracker.receive(makeEvent(activity: "working", detail: nil, detailKind: "model_response_started", serverSeq: 14))
        clock.advance(by: 0.8)
        tracker.receive(makeEvent(activity: "working", detail: "Running command…", detailKind: "running_command", serverSeq: 15))
        #expect(tracker.steps.map(\.key) == ["running_command", "thinking"])
        #expect(tracker.totalStepCount == 2)

        // Expand and finish -> top step is the last real action ("running_command"), never "Done".
        tracker.expand()
        clock.advance(by: 1.0)
        tracker.receive(makeEvent(activity: "working", detail: nil, detailKind: "model_response_started", serverSeq: 16))
        tracker.receive(makeEvent(activity: "online", serverSeq: 17))
        #expect(tracker.phase == .doneOpen)
        #expect(tracker.isExpanded)
        #expect(tracker.steps.map(\.key) == ["running_command", "thinking"])
        #expect(tracker.totalStepCount == 2)
    }

    @Test func truncatesPreviousRunOnNewRunSignalOrUserSendDuringIdleFallback() async {
        let clock = TestClock()
        let tracker = makeTracker(clock: clock)

        // Previous run completes while collapsed (enters 400ms idle fallback).
        tracker.receive(makeEvent(activity: "working", detail: "Sending message…", serverSeq: 1))
        clock.advance(by: 1.0)
        tracker.receive(makeEvent(activity: "online", serverSeq: 2))
        await clock.waitForPending(1)

        // New run starts within 400ms via model_request_started -> previous run's Sending message is cleared.
        clock.advance(by: 0.15)
        tracker.receive(makeEvent(activity: "working", detail: "Message received", detailKind: "model_request_started", serverSeq: 3))
        #expect(tracker.phase == .working)
        #expect(tracker.steps.isEmpty)
        #expect(tracker.totalStepCount == 0)

        clock.advance(by: 0.2)
        tracker.receive(makeEvent(activity: "working", detail: "Reading file…", serverSeq: 4))
        #expect(tracker.steps.map(\.key) == ["reading_file"])
        #expect(tracker.totalStepCount == 1)

        // Another run completes while collapsed; user sends a new message within 400ms -> resets immediately.
        clock.advance(by: 1.0)
        tracker.receive(makeEvent(activity: "online", serverSeq: 5))
        await clock.waitForPending(1)
        tracker.noteUserSentMessage()
        #expect(tracker.phase == .idle)
        #expect(tracker.steps.isEmpty)
        #expect(tracker.totalStepCount == 0)
    }

    @Test func clearsStaleWorkingRunWhenReappearingAsOnlineAndSeedsStatusOnlyCleanly() throws {
        let clock = TestClock()
        let tracker = makeTracker(clock: clock)

        // Mid-run seeding with empty working detail keeps steps empty (no fake Working/Done row).
        let json = """
        {
          "id": "agent-1",
          "name": "cindy",
          "displayName": "Cindy",
          "activity": "working",
          "activityDetail": "",
          "activityDetailKind": "model_response_started"
        }
        """
        let agent = try RaftJSON.decode(AgentProfile.self, from: Data(json.utf8))
        tracker.seedIfNeeded(agent: agent, state: .working)
        #expect(tracker.phase == .working)
        #expect(tracker.steps.isEmpty)
        #expect(!tracker.canExpand)

        // Real step arrives, then user leaves DM and returns after agent finished.
        tracker.receive(makeEvent(activity: "working", detail: "Running command…", serverSeq: 1))
        #expect(tracker.steps.map(\.key) == ["running_command"])

        tracker.syncStateOnAppear(.online)
        #expect(tracker.phase == .idle)
        #expect(tracker.steps.isEmpty)
    }

    @Test func revertsPendingTransientStepWhenReturningToCurrentActionWithinDwellWindow() async {
        let clock = TestClock()
        let tracker = makeTracker(clock: clock)

        tracker.receive(makeEvent(detail: "Reading file…", serverSeq: 1))
        clock.advance(by: 0.15)
        tracker.receive(makeEvent(detail: "Searching code…", serverSeq: 2))
        await clock.waitForPending(1)

        // Immediately reverts back to Reading file before 650ms expires -> drops Searching code.
        clock.advance(by: 0.15)
        tracker.receive(makeEvent(detail: "Reading file…", serverSeq: 3))
        clock.advance(by: 0.5)
        await clock.resumeNext()

        #expect(tracker.steps.map(\.key) == ["reading_file"])
        #expect(tracker.totalStepCount == 1)
    }
}
