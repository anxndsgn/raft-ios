#if DEBUG
import Foundation

/// The agents of shots 50–51 (`RAFT_AGENT_FIXTURES=1`): Nova and Ruby working, Atlas, Builder
/// and Pico online, Cindy on an offline computer, Rune stopped. No requests are made for the
/// Agents page; Start / Stop / Interrupt answer from here after a short wait (never the server).
@MainActor
enum AgentFixtures {
    static var enabled: Bool { ProcessInfo.processInfo.environment["RAFT_AGENT_FIXTURES"] == "1" }

    private static var signalling: Set<ObjectIdentifier> = []

    static func seedIfEnabled(_ store: AgentsStore, currentUserId: String) {
        guard enabled else { return }
        seed(store, currentUserId: currentUserId)
        // Seeded agents keep signalling, so the busy lines stay up past 90s.
        let key = ObjectIdentifier(store)
        if !signalling.contains(key) {
            signalling.insert(key)
            Task { @MainActor [weak store] in
                while let store, store.isSeeded {
                    try? await Task.sleep(for: .seconds(30))
                    store.debugTouchSignals()
                }
            }
        }
    }

    static func seed(_ store: AgentsStore, currentUserId: String, now: Date = .now) {
        let iso = ISO8601DateFormatter()
        func ago(_ seconds: TimeInterval) -> String { iso.string(from: now.addingTimeInterval(-seconds)) }
        func ahead(_ seconds: TimeInterval) -> String { iso.string(from: now.addingTimeInterval(seconds)) }
        let machines = [
            AgentMachine(id: "m-studio", name: "mac-studio", status: "online", ownerUserId: currentUserId, ownerName: "Maya"),
            AgentMachine(id: "m-maya", name: "maya-mbp", status: "online", ownerUserId: "u-maya", ownerName: "Maya"),
            AgentMachine(id: "m-ci", name: "ci-linux-01", status: "offline", lastHeartbeat: ago(3 * 3600), ownerUserId: "u-maya", ownerName: "Maya"),
        ]
        let agents = [
            AgentProfile(
                id: "a-nova", name: "nova", displayName: "Nova", avatarUrl: "pixel:tv", runtime: "claude", activity: "working", status: "active",
                activityDetail: "Replying in #research",
                description: "Research assistant for the product team. Reads papers, summarizes threads and keeps #research tidy. Ask it for a digest any time; it also drafts the weekly notes.",
                model: "claude-opus-4-5", machineId: "m-studio", computerName: "mac-studio", creatorType: "user", creatorId: currentUserId
            ),
            AgentProfile(
                id: "a-ruby", name: "ruby", displayName: "Ruby", avatarUrl: "pixel:boxbot", runtime: "claude", activity: "working", status: "active",
                activityDetail: "Editing SessionStore.swift · #12", model: "claude-sonnet-4-5", machineId: "m-maya", computerName: "maya-mbp",
                creatorType: "user", creatorId: "u-maya"
            ),
            AgentProfile(id: "a-atlas", name: "atlas", displayName: "Atlas", avatarUrl: "pixel:fox", runtime: "codex", activity: "online", status: "active",
                         description: "Keeps the docs site in sync with the code.", model: "gpt-5-codex", machineId: "m-studio", computerName: "mac-studio", creatorType: "user", creatorId: currentUserId),
            AgentProfile(id: "a-builder", name: "builder", displayName: "Builder", avatarUrl: "pixel:terminal", runtime: "claude", activity: "online", status: "active",
                         model: "claude-opus-4-5", machineId: "m-studio", computerName: "mac-studio", creatorType: "user", creatorId: "u-maya"),
            AgentProfile(id: "a-pico", name: "pico", displayName: "Pico", avatarUrl: "pixel:penguin", runtime: "codex", activity: "online", status: "active",
                         model: "gpt-5-codex", machineId: "m-maya", computerName: "maya-mbp", creatorType: "user", creatorId: "u-maya"),
            AgentProfile(id: "a-cindy", name: "cindy", displayName: "Cindy", avatarUrl: "pixel:robot", runtime: "claude", activity: "offline", status: "active",
                         activityDetailKind: "machine_disconnected", description: "Runs the nightly CI triage.", model: "claude-sonnet-4-5",
                         machineId: "m-ci", computerName: "ci-linux-01", creatorType: "user", creatorId: currentUserId),
            AgentProfile(id: "a-rune", name: "rune", displayName: "Rune", avatarUrl: "pixel:owl", runtime: "claude", activity: "offline", status: "stopped",
                         model: "claude-opus-4-5", machineId: "m-maya", computerName: "maya-mbp", creatorType: "user", creatorId: currentUserId),
        ]
        let novaLog: [AgentLogEntry] = [
            AgentLogEntry(id: "n1", timestamp: now.addingTimeInterval(-20), kind: "slock_action", title: "Replying in #research"),
            AgentLogEntry(id: "n2", timestamp: now.addingTimeInterval(-70), kind: "tool_start", toolName: "Read", toolTarget: "docs/research/2026-q4-plan.md"),
            AgentLogEntry(id: "n3", timestamp: now.addingTimeInterval(-130), kind: "thinking", text: "Comparing the three summaries before replying"),
            AgentLogEntry(id: "n4", timestamp: now.addingTimeInterval(-400), kind: "tool_start", toolName: "Bash", toolTarget: "rg \"retention\" notes/"),
            AgentLogEntry(id: "n5", timestamp: now.addingTimeInterval(-900), kind: "compaction_finished", summary: "124K → 38K tokens"),
            AgentLogEntry(id: "n6", timestamp: now.addingTimeInterval(-3000), kind: "status", detail: "Interrupted by Maya Chen", detailKind: "turn_interrupted"),
            AgentLogEntry(id: "n7", timestamp: now.addingTimeInterval(-3600), kind: "text", text: "Posted the weekly digest to #research."),
        ]
        let rubyLog: [AgentLogEntry] = [
            AgentLogEntry(id: "r1", timestamp: now.addingTimeInterval(-40), kind: "tool_start", toolName: "Edit", toolTarget: "Raft/Stores/SessionStore.swift"),
            AgentLogEntry(id: "r2", timestamp: now.addingTimeInterval(-300), kind: "tool_start", toolName: "Grep", toolTarget: "selectedServerId"),
        ]
        let usage: [String: AgentUsageSummary] = [
            "a-nova": AgentUsageSummary(reported: true, turns: 38, tokens: 1_400_000, contextUsed: 124_000, contextWindow: 200_000),
            "a-atlas": AgentUsageSummary(reported: true, turns: 0, tokens: 0),
            "a-builder": AgentUsageSummary(reported: true, turns: 12, tokens: 320_000, contextUsed: 178_000, contextWindow: 200_000),
            "a-pico": AgentUsageSummary(reported: false, turns: 0, tokens: 0),
            "a-cindy": AgentUsageSummary(reported: true, turns: 4, tokens: 86_000),
            "a-rune": AgentUsageSummary(reported: true, turns: 0, tokens: 0),
        ]
        let reminders: [String: [AgentReminder]] = [
            "a-nova": [
                AgentReminder(id: "rem1", title: "每日 10:00 数据日报：汇总昨天的留存和新增", fireAt: ahead(9 * 3600), msgRef: "#research", msgPermalink: "https://app.raft.chat/s/xin/channel/c-research", recurrence: "daily at 10:00 Asia/Shanghai"),
                AgentReminder(id: "rem2", title: "Check in on the Q4 plan review", fireAt: ahead(19 * 60)),
                AgentReminder(id: "rem3", title: "Weekly notes for the product sync", fireAt: ahead(3 * 86400), msgRef: "#bookmark-gallery", msgPermalink: "https://app.raft.chat/s/xin/channel/c-gallery", recurrence: "weekly on monday at 09:00 America/Los_Angeles"),
                AgentReminder(id: "rem4", title: "Ping the release channel", fireAt: ahead(5 * 86400), recurrence: "every 2 hours"),
                AgentReminder(id: "rem5", title: "Monthly usage report", fireAt: ahead(12 * 86400), recurrence: "monthly on day 1 at 09:00 Asia/Shanghai"),
            ],
            "a-ruby": [], "a-atlas": [], "a-cindy": [], "a-rune": [],
        ]
        store.debugSeed(
            agents: agents,
            machines: machines,
            busySince: ["a-nova": now.addingTimeInterval(-120), "a-ruby": now.addingTimeInterval(-14 * 60)],
            logs: ["a-nova": novaLog, "a-ruby": rubyLog, "a-atlas": [], "a-cindy": [], "a-rune": []],
            usage: usage,
            reminders: reminders,
            forbidden: ["a-builder", "a-pico"]
        )
        store.debugControl = { action, agentId in
            try await Task.sleep(for: .milliseconds(600))
            switch action {
            case .start: return .started
            case .stop: return .stopped
            case .interrupt: return .interrupt(agentId == "a-ruby" ? .restarted : .interrupted)
            }
        }
    }
}
#endif
