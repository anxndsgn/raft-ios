import Foundation
import Testing
@testable import Raft

// The reminder in a DM with an agent that will not answer (batch 2, item 6).

@MainActor
struct DMAgentReminderTests {
    private func agent(status: String = "active", activity: String = "online", stuck: AgentStuck? = nil, runtime: String = "claude") -> AgentProfile {
        AgentProfile(id: "a1", name: "Nova", runtime: runtime, activity: activity, status: status, creatorType: "user", creatorId: "u-9", toolStuck: stuck)
    }

    private func reminder(_ agent: AgentProfile, machineOnline: Bool? = true, role: String? = "member", starting: Bool = false, restarting: Bool = false) -> DMAgentReminder? {
        DMAgentReminder.resolve(
            agent: agent,
            state: AgentState.derive(agent, machineOnline: machineOnline),
            starting: starting,
            restarting: restarting,
            role: role,
            currentUserId: "u-1",
            readOnly: false
        )
    }

    @Test func statesAndPermissions() {
        #expect(reminder(agent()) == nil)
        #expect(reminder(agent(activity: "working")) == nil)
        #expect(reminder(agent(status: "stopped", activity: "offline")) == .stopped(canStart: true))
        #expect(reminder(agent(status: "stopped", activity: "offline"), role: "guest") == .stopped(canStart: false))
        #expect(reminder(agent(status: "stopped", activity: "offline"), starting: true) == .starting)
        #expect(reminder(agent(status: "stopped", activity: "offline"), machineOnline: false) == .computerOffline)
        #expect(reminder(agent(stuck: AgentStuck(since: nil))) == .stuck(since: nil, canRestart: true))
        #expect(reminder(agent(stuck: AgentStuck(since: nil)), role: "guest") == .stuck(since: nil, canRestart: false))
        #expect(reminder(agent(stuck: AgentStuck(since: nil)), restarting: true) == .restarting)
        #expect(reminder(agent(activity: "offline", runtime: "external")) == nil)
        #expect(DMAgentReminder.computerOffline.action == nil)
        #expect(DMAgentReminder.stopped(canStart: false).action == nil)
        #expect(DMAgentReminder.stuck(since: nil, canRestart: true).action == .restart)
    }

    @Test func howLongIsSaidOnlyWhenTheServerSaysSince() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func text(_ since: Date?) -> String { DMAgentReminder.stuck(since: since, canRestart: false).text(name: "Nova", now: now) }
        #expect(text(now.addingTimeInterval(-12 * 60)).contains("12"))
        #expect(text(now.addingTimeInterval(-59 * 60)).contains("59"))
        #expect(text(now.addingTimeInterval(-150 * 60)).contains("2"))
        #expect(text(now.addingTimeInterval(-20)) == text(nil))
        #expect(!text(nil).contains("0"))
    }

    @Test func toolStuckIsReadAndCleared() {
        #expect(AgentStuck(nil) == nil)
        #expect(AgentStuck(JSONValue.null) == nil)
        #expect(AgentStuck(JSONValue.parse(Data("false".utf8))) == nil)
        #expect(AgentStuck(JSONValue.parse(Data(#"{"tool":"bash"}"#.utf8)))?.since == nil)
        #expect(AgentStuck(JSONValue.parse(Data(#"{"since":1766480400000}"#.utf8)))?.since == Date(timeIntervalSince1970: 1_766_480_400))

        var stuck = agent(activity: "working", stuck: AgentStuck(since: nil))
        stuck.absorbStuck(JSONValue.parse(Data(#"{"isHeartbeat":true}"#.utf8)) ?? .null, coarse: false)
        #expect(stuck.stuck != nil)
        stuck.absorbStuck(JSONValue.parse(Data(#"{"activity":"working"}"#.utf8)) ?? .null, coarse: true)
        #expect(stuck.stuck != nil)
        stuck.absorbStuck(JSONValue.parse(Data(#"{"activity":"working"}"#.utf8)) ?? .null, coarse: false)
        #expect(stuck.stuck == nil)

        // A stalled runtime that came back, told by the coarse event alone.
        var stalled = agent(activity: "working")
        stalled.activityDetailKind = "runtime_stalled"
        #expect(stalled.stuck != nil)
        stalled.activity = "online"
        stalled.absorbStuck(JSONValue.parse(Data(#"{"activity":"online"}"#.utf8)) ?? .null, coarse: true)
        #expect(stalled.stuck == nil)
    }
}
