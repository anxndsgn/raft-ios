#if DEBUG
import Foundation

/// Prepared `#if DEBUG` preview screens for Agent Advanced (`RAFT_PREVIEW=adv-*`).
/// Seeds `AgentsStore` and `AgentAdvancedStore` locally so zero network calls are made.
@MainActor
enum AgentAdvancedPreviewGallery {
    static let cindyId = "a-cindy"
    static let archivedAgentId = "a-legacy"

    /// A description saved before the 300-character limit (§24.3 A1′ §5): 400+ characters.
    static let legacyLongDescription = String(
        repeating: "Release engineering & QA agent for the iOS app. Audits PRs, triages Linear issues, and drafts release checklists. ",
        count: 4
    ).trimmingCharacters(in: .whitespaces)

    static let allScreens: [String] = [
        "adv-01",
        "adv-02",
        "adv-03",
        "adv-04",
        "adv-05",
        "adv-06",
        "adv-07",
        "adv-08",
        "adv-08-dirty",
        "adv-09",
        "adv-10",
        "adv-edit-profile-name",
        "adv-edit-profile-desc",
        "adv-edit-profile-legacy",
        "adv-edit-profile-legacy-edited",
        "adv-edit-avatar",
        "adv-edit-runtime",
        "adv-edit-runtime-empty",
        "adv-archive",
        "adv-subagent",
        "adv-ws-file",
    ]

    static func install(_ screen: String, on model: AppModel, workspace: Workspace) {
        let now = Date()
        let isoFormatter = ISO8601DateFormatter()
        func ago(_ seconds: TimeInterval) -> String {
            isoFormatter.string(from: now.addingTimeInterval(-seconds))
        }
        func ahead(_ seconds: TimeInterval) -> String {
            isoFormatter.string(from: now.addingTimeInterval(seconds))
        }

        // Preview runs with OfflineProtocol + isSeeded, so interactive management UI can be shown safely.
        model.preferences.readOnly = false
        let isMemberReadOnly = (screen == "adv-10")
        workspace.agents.serverRole = isMemberReadOnly ? "member" : "owner"

        let machines: [AgentMachine] = [
            AgentMachine(
                id: "m-studio",
                name: "Mac Studio",
                status: "online",
                ownerUserId: "u-maya",
                ownerName: "Maya Chen"
            ),
            AgentMachine(
                id: "m-mbp",
                name: "Maya MBP",
                status: "online",
                ownerUserId: "u-maya",
                ownerName: "Maya Chen"
            ),
            AgentMachine(
                id: "m-ci",
                name: "ci-linux-01",
                status: "offline",
                lastHeartbeat: ago(3 * 3600),
                ownerUserId: "u-leo",
                ownerName: "Leo Park"
            ),
        ]

        let cindyCreatorId = isMemberReadOnly ? "u-leo" : workspace.currentUserId
        let cindyCreatorName = isMemberReadOnly ? "Leo Park" : "Maya Chen"

        let agents: [AgentProfile] = [
            AgentProfile(
                id: cindyId,
                name: "cindy",
                displayName: "Cindy",
                avatarUrl: "pixel:robot",
                runtime: "claude",
                activity: "working",
                status: "active",
                activityDetail: "Auditing SwiftUI navigation paths",
                description: screen.hasPrefix("adv-edit-profile-legacy")
                    ? legacyLongDescription
                    : "Release engineering & QA agent for the iOS app. Audits PRs, triages Linear issues, and drafts release checklists.",
                model: "claude-sonnet-4-5",
                machineId: "m-studio",
                computerName: "Mac Studio",
                runtimeMachineName: "Mac Studio",
                creatorType: "user",
                creatorId: cindyCreatorId,
                creatorName: cindyCreatorName,
                serverRole: "admin",
                executionMode: "computer",
                workspacePath: "~/.slock/agents/a-cindy/"
            ),
            AgentProfile(
                id: "a-nova",
                name: "nova",
                displayName: "Nova",
                avatarUrl: "pixel:tv",
                runtime: "claude",
                activity: "working",
                status: "active",
                activityDetail: "Summarizing #design-review",
                description: "Design research assistant for #design-review.",
                model: "claude-opus-4-5",
                machineId: "m-studio",
                computerName: "Mac Studio",
                runtimeMachineName: "Mac Studio",
                creatorType: "user",
                creatorId: "u-maya",
                creatorName: "Maya Chen",
                serverRole: "member",
                executionMode: "computer"
            ),
            AgentProfile(
                id: "a-atlas",
                name: "atlas",
                displayName: "Atlas",
                avatarUrl: "pixel:fox",
                runtime: "codex",
                activity: "online",
                status: "active",
                description: "Keeps the docs site and API reference in sync.",
                model: "gpt-5-codex",
                machineId: "m-mbp",
                computerName: "Maya MBP",
                runtimeMachineName: "Maya MBP",
                creatorType: "user",
                creatorId: "u-leo",
                creatorName: "Leo Park",
                serverRole: "member",
                executionMode: "computer"
            ),
            AgentProfile(
                id: "a-rune",
                name: "rune",
                displayName: "Rune",
                avatarUrl: "pixel:owl",
                runtime: "claude",
                activity: "offline",
                status: "stopped",
                description: "Runs weekly dependency audits on demand.",
                model: "claude-opus-4-5",
                machineId: "m-mbp",
                computerName: "Maya MBP",
                runtimeMachineName: "Maya MBP",
                creatorType: "user",
                creatorId: "u-maya",
                creatorName: "Maya Chen",
                serverRole: "member",
                executionMode: "computer"
            ),
            AgentProfile(
                id: "a-builder",
                name: "builder",
                displayName: "Builder",
                avatarUrl: "pixel:terminal",
                runtime: "claude",
                activity: "offline",
                status: "active",
                activityDetailKind: "machine_disconnected",
                description: "Nightly CI build triage on ci-linux-01.",
                model: "claude-sonnet-4-5",
                machineId: "m-ci",
                computerName: "ci-linux-01",
                runtimeMachineName: "ci-linux-01",
                creatorType: "user",
                creatorId: "u-leo",
                creatorName: "Leo Park",
                serverRole: "member",
                executionMode: "computer"
            ),
            AgentProfile(
                id: "a-sentry",
                name: "sentry-bot",
                displayName: "Sentry Bot",
                avatarUrl: "pixel:boxbot",
                runtime: "external",
                activity: "online",
                status: "active",
                description: "External crash-reporting webhook bot.",
                creatorType: "user",
                creatorId: "u-maya",
                creatorName: "Maya Chen",
                lastSeenAt: ago(180),
                external: true,
                serverRole: "member",
                executionMode: "external"
            ),
            AgentProfile(
                id: "a-cloud",
                name: "cloud-triage",
                displayName: "Cloud Triage",
                avatarUrl: "pixel:penguin",
                runtime: "claude",
                activity: "online",
                status: "active",
                description: "Managed cloud agent for inbound support routing.",
                model: "claude-sonnet-4-5",
                creatorType: "user",
                creatorId: "u-maya",
                creatorName: "Maya Chen",
                serverRole: "member",
                executionMode: "cloud"
            ),
            AgentProfile(
                id: archivedAgentId,
                name: "legacy-bot",
                displayName: "Legacy Bot",
                avatarUrl: "pixel:cat",
                runtime: "claude",
                activity: "offline",
                status: "stopped",
                deletedAt: ago(3 * 86400),
                description: "Previous release automation helper.",
                model: "claude-sonnet-4-5",
                machineId: "m-studio",
                computerName: "Mac Studio",
                runtimeMachineName: "Mac Studio",
                creatorType: "user",
                creatorId: "u-maya",
                creatorName: "Maya Chen",
                serverRole: "member",
                executionMode: "computer",
                workspacePath: "~/.slock/agents/a-legacy/"
            ),
        ]

        // Cindy activity log: newest-first, with 1 running + 2 completed sub-agents with explicit lineage.
        let cindyLog: [AgentLogEntry] = [
            AgentLogEntry(
                id: "c-log-1",
                timestamp: now.addingTimeInterval(-15),
                kind: "slock_action",
                title: "Replying in #release"
            ),
            // Running sub-agent 1
            AgentLogEntry(
                id: "c-sub1-t2",
                timestamp: now.addingTimeInterval(-25),
                kind: "tool_start",
                toolName: "Read",
                toolTarget: "Raft/UI/RootView.swift",
                subagent: AgentLogSubagentMeta(
                    parentToolUseId: "call-sub-1",
                    subagentType: "Explore",
                    model: "claude-sonnet-4-5",
                    taskId: "task-audit-nav-01"
                )
            ),
            AgentLogEntry(
                id: "c-sub1-t1",
                timestamp: now.addingTimeInterval(-60),
                kind: "tool_start",
                toolName: "Grep",
                toolTarget: "navigationDestination",
                subagent: AgentLogSubagentMeta(
                    parentToolUseId: "call-sub-1",
                    subagentType: "Explore",
                    model: "claude-sonnet-4-5",
                    taskId: "task-audit-nav-01"
                )
            ),
            AgentLogEntry(
                id: "c-sub1-start",
                timestamp: now.addingTimeInterval(-90),
                kind: "status",
                subagent: AgentLogSubagentMeta(
                    parentToolUseId: "call-sub-1",
                    subagentType: "Explore",
                    model: "claude-sonnet-4-5",
                    taskId: "task-audit-nav-01",
                    phase: "started"
                ),
                detailKind: "subagent_activity"
            ),
            AgentLogEntry(
                id: "c-sp-1",
                timestamp: now.addingTimeInterval(-95),
                kind: "tool_start",
                toolName: "Agent",
                toolTarget: "Audit SwiftUI navigation paths",
                callId: "call-sub-1",
                spawnTitle: "Audit SwiftUI navigation paths"
            ),
            AgentLogEntry(
                id: "c-log-2",
                timestamp: now.addingTimeInterval(-160),
                kind: "thinking",
                text: "Checking remaining Agent Advanced routes before publishing the checklist"
            ),
            // Completed sub-agent 2
            AgentLogEntry(
                id: "c-sub2-end",
                timestamp: now.addingTimeInterval(-280),
                kind: "status",
                subagent: AgentLogSubagentMeta(
                    parentToolUseId: "call-sub-2",
                    subagentType: "general",
                    model: "claude-haiku-4-5",
                    taskId: "task-l10n-02",
                    phase: "ended",
                    outcome: "done"
                ),
                detailKind: "subagent_activity"
            ),
            AgentLogEntry(
                id: "c-sub2-t1",
                timestamp: now.addingTimeInterval(-350),
                kind: "tool_start",
                toolName: "Grep",
                toolTarget: "ios_agent_section_",
                subagent: AgentLogSubagentMeta(
                    parentToolUseId: "call-sub-2",
                    subagentType: "general",
                    model: "claude-haiku-4-5",
                    taskId: "task-l10n-02"
                )
            ),
            AgentLogEntry(
                id: "c-sub2-start",
                timestamp: now.addingTimeInterval(-415),
                kind: "status",
                subagent: AgentLogSubagentMeta(
                    parentToolUseId: "call-sub-2",
                    subagentType: "general",
                    model: "claude-haiku-4-5",
                    taskId: "task-l10n-02",
                    phase: "started"
                ),
                detailKind: "subagent_activity"
            ),
            AgentLogEntry(
                id: "c-sp-2",
                timestamp: now.addingTimeInterval(-420),
                kind: "tool_start",
                toolName: "Agent",
                toolTarget: "Verify localization keys in Localizable.xcstrings",
                callId: "call-sub-2",
                spawnTitle: "Verify localization keys in Localizable.xcstrings"
            ),
            AgentLogEntry(
                id: "c-log-3",
                timestamp: now.addingTimeInterval(-600),
                kind: "compaction_finished",
                summary: "118K → 34K tokens"
            ),
            // Completed sub-agent 3
            AgentLogEntry(
                id: "c-sub3-end",
                timestamp: now.addingTimeInterval(-840),
                kind: "status",
                subagent: AgentLogSubagentMeta(
                    parentToolUseId: "call-sub-3",
                    subagentType: "general",
                    model: "claude-sonnet-4-5",
                    taskId: "task-ci-03",
                    phase: "ended",
                    outcome: "done"
                ),
                detailKind: "subagent_activity"
            ),
            AgentLogEntry(
                id: "c-sub3-t2",
                timestamp: now.addingTimeInterval(-900),
                kind: "tool_start",
                toolName: "Bash",
                toolTarget: "git diff --stat origin/main",
                subagent: AgentLogSubagentMeta(
                    parentToolUseId: "call-sub-3",
                    subagentType: "general",
                    model: "claude-sonnet-4-5",
                    taskId: "task-ci-03"
                )
            ),
            AgentLogEntry(
                id: "c-sub3-t1",
                timestamp: now.addingTimeInterval(-940),
                kind: "tool_start",
                toolName: "Read",
                toolTarget: "RaftTests/AgentAdvancedTests.swift",
                subagent: AgentLogSubagentMeta(
                    parentToolUseId: "call-sub-3",
                    subagentType: "general",
                    model: "claude-sonnet-4-5",
                    taskId: "task-ci-03"
                )
            ),
            AgentLogEntry(
                id: "c-sub3-start",
                timestamp: now.addingTimeInterval(-955),
                kind: "status",
                subagent: AgentLogSubagentMeta(
                    parentToolUseId: "call-sub-3",
                    subagentType: "general",
                    model: "claude-sonnet-4-5",
                    taskId: "task-ci-03",
                    phase: "started"
                ),
                detailKind: "subagent_activity"
            ),
            AgentLogEntry(
                id: "c-sp-3",
                timestamp: now.addingTimeInterval(-960),
                kind: "tool_start",
                toolName: "Agent",
                toolTarget: "Summarize CI test matrix",
                callId: "call-sub-3",
                spawnTitle: "Summarize CI test matrix"
            ),
            AgentLogEntry(
                id: "c-log-4",
                timestamp: now.addingTimeInterval(-1800),
                kind: "text",
                text: "Posted the TestFlight 2.5 readiness summary in #release."
            ),
        ]

        let usageMap: [String: AgentUsageSummary] = [
            cindyId: AgentUsageSummary(
                reported: true,
                turns: 42,
                tokens: 1_240_000,
                contextUsed: 118_000,
                contextWindow: 200_000
            ),
            "a-nova": AgentUsageSummary(
                reported: true,
                turns: 19,
                tokens: 540_000,
                contextUsed: 64_000,
                contextWindow: 200_000
            ),
            "a-atlas": AgentUsageSummary(reported: true, turns: 6, tokens: 120_000),
        ]

        let remindersMap: [String: [AgentReminder]] = [
            cindyId: [
                AgentReminder(
                    id: "rem-cindy-1",
                    title: "Post daily TestFlight triage digest",
                    fireAt: ahead(4 * 3600),
                    msgRef: "#release",
                    recurrence: "daily at 17:00 America/Los_Angeles"
                ),
            ],
        ]

        workspace.agents.debugSeed(
            agents: agents,
            machines: machines,
            busySince: [
                cindyId: now.addingTimeInterval(-95),
                "a-nova": now.addingTimeInterval(-240),
            ],
            logs: [cindyId: cindyLog],
            usage: usageMap,
            reminders: remindersMap,
            forbidden: isMemberReadOnly ? [cindyId] : []
        )

        // App Access rows: 1 pending ("Linear") + 2 authorized ("GitHub", "Notion")
        let appAccessRows: [AgentAppAccessRow] = [
            AgentAppAccessRow(
                id: "req-linear-1",
                type: .pending,
                agentId: cindyId,
                clientId: "app-linear",
                clientName: "Linear",
                clientHomepageUrl: "https://linear.app",
                scopes: ["agent:read", "agent:event:write", "agent:action_request:write"],
                createdAt: ago(600)
            ),
            AgentAppAccessRow(
                id: "grant-github-1",
                type: .active,
                agentId: cindyId,
                clientId: "app-github",
                clientName: "GitHub",
                clientHomepageUrl: "https://github.com",
                scopes: ["openid", "agent:read", "agent:event:write"],
                createdAt: ago(7 * 86400)
            ),
            AgentAppAccessRow(
                id: "grant-notion-1",
                type: .active,
                agentId: cindyId,
                clientId: "app-notion",
                clientName: "Notion",
                clientHomepageUrl: "https://notion.so",
                scopes: ["openid", "agent:read", "agent:notification:write"],
                createdAt: ago(14 * 86400)
            ),
        ]

        // App Logs: Delivered (green), Queued (amber), Failed (red)
        let evDelivered = AgentAppEventSummary(
            id: "ev-gh-1",
            appClientId: "app-github",
            appName: "GitHub",
            kind: "pull_request.merged",
            summary: "Merged PR #482 into main",
            status: .delivered,
            createdAt: ago(240),
            deliveredAt: ago(238),
            payloadBytes: 412
        )
        let evQueued = AgentAppEventSummary(
            id: "ev-notion-2",
            appClientId: "app-notion",
            appName: "Notion",
            kind: "page.updated",
            summary: "Syncing Q4 design spec updates",
            status: .queued,
            createdAt: ago(1080),
            payloadBytes: 288
        )
        let evFailed = AgentAppEventSummary(
            id: "ev-linear-3",
            appClientId: "app-linear",
            appName: "Linear",
            kind: "issue.webhook",
            summary: "Webhook delivery failed (504)",
            status: .failed,
            createdAt: ago(3600),
            payloadBytes: 196
        )

        let appEventsState = AgentAppEventsState(
            phase: .loaded,
            events: [evDelivered, evQueued, evFailed],
            nextCursor: nil,
            knownApps: [
                .init(clientId: "app-github", name: "GitHub"),
                .init(clientId: "app-notion", name: "Notion"),
                .init(clientId: "app-linear", name: "Linear"),
            ],
            details: [
                evDelivered.id: AgentAppEventDetail(
                    summary: evDelivered,
                    payload: .object(["pr": .number(482), "branch": .string("main"), "status": .string("merged")])
                ),
                evQueued.id: AgentAppEventDetail(
                    summary: evQueued,
                    payload: .object(["page": .string("Q4 Design Spec"), "retry": .number(1)])
                ),
                evFailed.id: AgentAppEventDetail(
                    summary: evFailed,
                    payload: .object(["error": .string("gateway_timeout"), "status": .number(504)])
                ),
            ]
        )

        // Built-in Scopes: custom mode with 10 of 14 enabled (4 disabled)
        let customScopesState = AgentBuiltinScopesState(
            agentId: cindyId,
            granted: [
                AgentBuiltinScopeKey.inboxReceive.rawValue,
                AgentBuiltinScopeKey.serverRead.rawValue,
                AgentBuiltinScopeKey.channelRead.rawValue,
                AgentBuiltinScopeKey.channelJoin.rawValue,
                AgentBuiltinScopeKey.messageRead.rawValue,
                AgentBuiltinScopeKey.messageSend.rawValue,
                AgentBuiltinScopeKey.attachmentUpload.rawValue,
                AgentBuiltinScopeKey.attachmentView.rawValue,
                AgentBuiltinScopeKey.taskRead.rawValue,
                AgentBuiltinScopeKey.knowledgeRead.rawValue,
            ],
            mode: .custom,
            revision: 4,
            updatedAt: ago(5400)
        )

        // Skills: 3 installed skills in ready (.ok) state
        let cindySkills = AgentSkillsResponse(
            builtin: [
                AgentSkill(
                    name: "code-review",
                    displayName: "Code review",
                    description: "Reviews pull requests for regressions, concurrency issues, and accessibility gaps.",
                    userInvocable: false,
                    sourcePath: "builtin/code-review"
                ),
            ],
            global: [
                AgentSkill(
                    name: "release-notes",
                    displayName: "Release notes",
                    description: "Drafts concise changelogs from merged pull requests and TestFlight builds.",
                    userInvocable: true,
                    sourcePath: "/Users/xin/.claude/skills"
                ),
                AgentSkill(
                    name: "testflight-publish",
                    displayName: "TestFlight publish",
                    description: "Uploads a signed build and publishes it to every beta group.",
                    userInvocable: true,
                    sourcePath: "/Users/xin/.claude/skills"
                ),
                AgentSkill(
                    name: "design-handoff",
                    displayName: "Design handoff",
                    description: "Turns a design spec into a checklist of screens to capture.",
                    userInvocable: false,
                    sourcePath: "/Users/xin/Library/Application Support/Slock/agents/shared/skills"
                ),
            ],
            workspace: [
                AgentSkill(
                    name: "linear-triage",
                    displayName: "Linear triage",
                    description: "Labels and prioritizes incoming bug reports against current sprint milestones.",
                    userInvocable: true,
                    sourcePath: "skills/linear-triage.md"
                ),
            ],
            state: .ok
        )

        // Workspace files: MEMORY.md, skills/ folder, README.md, notes.md
        let workspaceRootNodes: [AgentWorkspaceNode] = [
            AgentWorkspaceNode(
                name: "skills",
                path: "skills",
                isDirectory: true,
                modifiedAt: ago(3600)
            ),
            AgentWorkspaceNode(
                name: "MEMORY.md",
                path: "MEMORY.md",
                isDirectory: false,
                size: 4_820,
                modifiedAt: ago(1800)
            ),
            AgentWorkspaceNode(
                name: "README.md",
                path: "README.md",
                isDirectory: false,
                size: 2_310,
                modifiedAt: ago(86400)
            ),
            AgentWorkspaceNode(
                name: "notes.md",
                path: "notes.md",
                isDirectory: false,
                size: 1_540,
                modifiedAt: ago(7200)
            ),
        ]
        let workspaceSkillsNodes: [AgentWorkspaceNode] = [
            AgentWorkspaceNode(
                name: "linear-triage.md",
                path: "skills/linear-triage.md",
                isDirectory: false,
                size: 1_920,
                modifiedAt: ago(3600)
            ),
        ]

        // Joined channels (3) & Peer DMs (2)
        let joinedChannels: [AgentJoinedChannel] = [
            AgentJoinedChannel(
                id: "ch-general",
                name: "general",
                description: "Team-wide updates and daily coordination.",
                type: "channel",
                isPrivate: false,
                activityMuted: false
            ),
            AgentJoinedChannel(
                id: "ch-design-review",
                name: "design-review",
                description: "iOS visual QA, specs, and interaction critiques.",
                type: "channel",
                isPrivate: false,
                activityMuted: false
            ),
            AgentJoinedChannel(
                id: "ch-release",
                name: "release",
                description: "TestFlight promotion and release checklists.",
                type: "channel",
                isPrivate: true,
                activityMuted: true
            ),
        ]
        let peerDMs: [AgentPeerDM] = [
            AgentPeerDM(
                id: "dm-nova",
                peerId: "a-nova",
                peerName: "nova",
                peerDisplayName: "Nova",
                peerAvatarUrl: "pixel:tv",
                lastMessageAt: ago(480),
                lastMessagePreview: "Shared the updated design-review checklist for Agent Advanced."
            ),
            AgentPeerDM(
                id: "dm-atlas",
                peerId: "a-atlas",
                peerName: "atlas",
                peerDisplayName: "Atlas",
                peerAvatarUrl: "pixel:fox",
                lastMessageAt: ago(3900),
                lastMessagePreview: "Synced the API error code table for scope_not_approved."
            ),
        ]

        // Archived agent summary & detail
        let archivedSummary = ArchivedAgentSummary(
            agentId: archivedAgentId,
            name: "legacy-bot",
            displayName: "Legacy Bot",
            avatarUrl: "pixel:cat",
            archivedAt: ago(3 * 86400),
            workspaceState: .onComputer,
            pendingOp: nil,
            machineName: "Mac Studio"
        )
        let archivedDetail = AgentArchiveDetail(
            agentId: archivedAgentId,
            archivedAt: ago(3 * 86400),
            archivedByUserId: "u-maya",
            machineId: "m-studio",
            machineName: "Mac Studio",
            workspaceState: .onComputer,
            pendingOp: nil,
            waitingForComputer: false
        )

        // Runtime Form v3 fixture for Cindy (Edit Runtime Config preview)
        let modelOptionSource = RuntimeFormOptionSource(
            sourceId: "models",
            kind: "select",
            status: "live",
            options: [
                RuntimeFormOptionChoice(value: "claude-sonnet-4-5", label: "Claude Sonnet 4.5", description: "Balanced speed and reasoning"),
                RuntimeFormOptionChoice(value: "claude-opus-4-5", label: "Claude Opus 4.5", description: "Deepest reasoning for complex tasks"),
                RuntimeFormOptionChoice(value: "claude-haiku-4-5", label: "Claude Haiku 4.5", description: "Fastest responses for quick triage"),
            ],
            defaultValue: "claude-sonnet-4-5",
            customValueAllowed: true
        )
        let effortOptionSource = RuntimeFormOptionSource(
            sourceId: "effort",
            kind: "select",
            status: "live",
            options: [
                RuntimeFormOptionChoice(value: "low", label: "Low"),
                RuntimeFormOptionChoice(value: "medium", label: "Medium"),
                RuntimeFormOptionChoice(value: "high", label: "High"),
            ],
            defaultValue: "high"
        )
        let cindyRuntimeForm = AgentEditRuntimeForm(
            definition: RuntimeFormDefinition(
                protocolVersion: 3,
                runtimeId: "claude",
                schemaVersion: "3.0",
                revision: "rev-2026-12",
                dataSchema: RuntimeFormDataSchema(
                    type: "object",
                    required: ["model"],
                    properties: [
                        "model": RuntimeFormProperty(
                            type: "string",
                            title: "Model",
                            optionSource: "models",
                            defaultValue: .string("claude-sonnet-4-5")
                        ),
                        "reasoningEffort": RuntimeFormProperty(
                            type: "string",
                            title: "Reasoning effort",
                            optionSource: "effort",
                            defaultValue: .string("high")
                        ),
                        "extendedThinking": RuntimeFormProperty(
                            type: "boolean",
                            title: "Extended thinking",
                            defaultValue: .bool(true)
                        ),
                        "env": RuntimeFormProperty(
                            type: "object",
                            title: "Environment variables",
                            additionalPropertiesType: "string"
                        ),
                    ]
                ),
                uiSchema: RuntimeFormUISchema(
                    order: ["model", "reasoningEffort", "extendedThinking", "env"],
                    layout: RuntimeFormLayout(advanced: ["env"]),
                    localization: [
                        "model": RuntimeFormFieldLocalization(
                            label: "Model",
                            hint: "Applies on the next session restart."
                        ),
                        "reasoningEffort": RuntimeFormFieldLocalization(
                            label: "Reasoning effort",
                            hint: "Controls thinking budget for multi-step coding."
                        ),
                        "extendedThinking": RuntimeFormFieldLocalization(
                            label: "Extended thinking",
                            hint: "Keep chain-of-thought enabled for PR audits."
                        ),
                        "env": RuntimeFormFieldLocalization(
                            label: "Environment variables",
                            hint: "Injected into the local agent runtime."
                        ),
                    ]
                )
            ),
            values: [
                "model": .string("claude-sonnet-4-5"),
                "reasoningEffort": .string("high"),
                "extendedThinking": .bool(true),
                "env": screen == "adv-edit-runtime-empty" ? .object([:]) : .object([
                    "RAFT_QA_MODE": .string("strict"),
                    "RELEASE_WEBHOOK_URL": .string("https://hooks.example.com/services/T024BE7LD/B08QXRAFTO/release-alerts"),
                ]),
            ]
        )

        workspace.agentAdvanced.debugSeed(
            runtimeForms: [cindyId: cindyRuntimeForm],
            optionSources: [
                cindyId: [
                    "models": modelOptionSource,
                    "effort": effortOptionSource,
                ],
            ],
            archivedAgents: [archivedSummary],
            archiveDetails: [archivedAgentId: archivedDetail],
            appAccess: [cindyId: appAccessRows],
            grantableApps: [
                cindyId: [
                    AgentGrantableApp(
                        clientId: "app-slack",
                        name: "Slack Bridge",
                        description: "Forwards release alerts to Slack channels.",
                        scopes: ["agent:read", "agent:notification:write"]
                    ),
                ],
            ],
            appEvents: [cindyId: appEventsState],
            builtinScopes: [cindyId: customScopesState],
            skills: [cindyId: cindySkills],
            workspaceDirs: [
                cindyId: [
                    "": workspaceRootNodes,
                    "skills": workspaceSkillsNodes,
                ],
                archivedAgentId: [
                    "": workspaceRootNodes,
                ],
            ],
            workspaceFiles: [
                cindyId: [
                    "MEMORY.md": AgentWorkspaceFileContent(
                        path: "MEMORY.md",
                        content: """
                        # Cindy Memory

                        Release engineering notes for **Rafto iOS** (`com.xinan.raft`).

                        ## Release Rules
                        - Always verify Scheme A native push drill-down on both `iphone-duo` and standard 393pt iPhone.
                        - Track TestFlight regressions in `#release` before promoting to Public Beta.
                          - Note the build number in the thread.
                        - Never expose `agent_context_view_v0` or `worker_v1` in production builds.

                        ## Steps
                        1. Bump the build number.
                        2. Upload dSYMs to AirFeedback, then publish to **both** beta groups.

                        ## Checklist
                        ```yaml
                        build: 23
                        dsym: Raft.app.dSYM
                        groups: [Internal, Public Beta]
                        ```
                        """,
                        binary: false,
                        size: 4_820,
                        mimeType: "text/markdown",
                        modifiedAt: ago(1800)
                    ),
                ],
            ],
            joinedChannels: [cindyId: joinedChannels],
            peerDMs: [cindyId: peerDMs]
        )

        let runningSubagentRunId = AgentSubagentLineageBuilder.build(from: cindyLog).runs.first?.id ?? "call-sub-1"

        // Grouping mode & navigation route
        model.tab = .agents
        switch screen {
        case "adv-01":
            workspace.agentAdvanced.setGroupMode(.status)
            model.agentsPath = []
        case "adv-02":
            workspace.agentAdvanced.setGroupMode(.computer)
            model.agentsPath = []
        case "adv-03", "adv-edit-profile-name", "adv-edit-profile-desc", "adv-edit-profile-legacy", "adv-edit-profile-legacy-edited", "adv-edit-avatar", "adv-edit-runtime", "adv-edit-runtime-empty", "adv-archive":
            workspace.agentAdvanced.setGroupMode(.status)
            model.agentsPath = [.agent(cindyId)]
        case "adv-04":
            workspace.agentAdvanced.setGroupMode(.status)
            model.agentsPath = [.agent(cindyId), .agentLog(cindyId)]
        case "adv-subagent":
            workspace.agentAdvanced.setGroupMode(.status)
            model.agentsPath = [.agent(cindyId), .agentLog(cindyId), .agentSubagent(agentId: cindyId, runId: runningSubagentRunId)]
        case "adv-05":
            workspace.agentAdvanced.setGroupMode(.status)
            model.agentsPath = [.agent(cindyId), .agentWorkspace(cindyId)]
        case "adv-ws-file":
            workspace.agentAdvanced.setGroupMode(.status)
            model.agentsPath = [.agent(cindyId), .agentWorkspace(cindyId), .agentWorkspaceFile(agentId: cindyId, path: "MEMORY.md", fileName: "MEMORY.md")]
        case "adv-06":
            workspace.agentAdvanced.setGroupMode(.status)
            model.agentsPath = [.agent(cindyId), .agentChats(cindyId)]
        case "adv-07":
            workspace.agentAdvanced.setGroupMode(.status)
            model.agentsPath = [.agent(cindyId), .agentAppAccess(cindyId)]
        case "adv-08", "adv-08-dirty":
            workspace.agentAdvanced.setGroupMode(.status)
            model.agentsPath = [.agent(cindyId), .agentBuiltinScopes(cindyId)]
        case "adv-09":
            workspace.agentAdvanced.setGroupMode(.status)
            model.agentsPath = [.agent(archivedAgentId)]
        case "adv-10":
            workspace.agentAdvanced.setGroupMode(.status)
            model.agentsPath = [.agent(cindyId)]
        default:
            workspace.agentAdvanced.setGroupMode(.status)
            model.agentsPath = []
        }
    }
}
#endif
