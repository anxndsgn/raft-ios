#if DEBUG
import SwiftUI

/// Action cards' preview screens (acard design §14): launch with `RAFT_PREVIEW=acard-…` (and
/// `RAFT_PREVIEW_LANG=zh-Hans` for Chinese). The cards sit at the end of a conversation as an
/// agent would post them; their sheets run the app's own stores and center, with the server
/// stood in for here (`ActionCardFixtures`): creating, adding and marking a card executed answer
/// after a short wait, and nothing leaves the device.
///
/// Streams: `acard-agent` (A1, its sheet `-sheet`, `-env`), `acard-agent-offline` (A2b),
/// `acard-model` (batch 2: a suggested model and reasoning effort on the card; its form `-sheet`,
/// `-changed` with another model picked, `-picker` the model picker, `-custom` the picker with an
/// ID typed), `acard-agent-suggested`, `acard-agent-unsupported`, `acard-agent-cloud` (A1b, `-cloud-sheet`),
/// `acard-channel` (C1, `-sheet`, `-invalid` C2b, `-picker` C2c), `acard-members` (M1, `-sheet`,
/// `-nothing` M2b), `acard-done` (A3 C3 M3 M3b S5), `acard-states` (S1 S2 S3 S3b U1),
/// `acard-blocked` (own request, joint copy), `acard-member` / `acard-guest` (roles),
/// `acard-archived`, `acard-outside` (not a member), `acard-dm`, `acard-thread`, `acard-task`,
/// `acard-reconfirm`, `acard-errors` (E1, E2, E2b).
@MainActor
enum ActionCardPreviewGallery {
    static let serverId = "s-design"
    static let me = "u-maya"

    /// The screen shown, when it is one of these.
    static var screen: String? {
        guard let screen = PreviewGallery.screen, screen.hasPrefix("acard") else { return nil }
        return screen
    }

    /// The card whose sheet opens once the conversation is on screen.
    private(set) static var sheetMessageId: String?

    static func install(_ screen: String, model: AppModel, workspace: Workspace) {
        model.preferences.readOnly = false
        let role: String = switch screen {
        case "acard-member", "acard-outside": "member"
        case "acard-guest": "guest"
        default: "owner"
        }
        workspace.taskStore.serverRole = role
        workspace.agents.serverRole = role
        workspace.agents.debugSeed(agents: Array(workspace.directory.agents.values), machines: machines)
        CreateAgentStore.debugRoutes = routes()

        let base = screen.replacingOccurrences(of: "-sheet", with: "")
        let channel = ConversationRef(channelId: "c-mobile", title: "ship-mobile", kind: .channel)
        switch base {
        case "acard-dm":
            let ref = ConversationRef(channelId: "d-builder", title: "Builder", kind: .directMessage)
            seed(workspace, ref, dmMessages)
            model.homePath = [.conversation(ref)]
        case "acard-thread":
            let ref = threadRef(workspace)
            var opener = intro
            opener[1]["threadSummary"] = ["threadChannelId": "t-acard", "replyCount": 2, "unreadCount": 0]
            seed(workspace, channel, opener)
            model.homePath = [.conversation(channel), .thread(ref)]
        case "acard-task":
            let ref = ConversationRef(channelId: "k-avatar", title: "ship-mobile", kind: .task, subtitle: t("#13 Fix avatar loading", "#13 修复头像加载"))
            seed(workspace, ref, taskMessages)
            model.homePath = [.conversation(ref)]
        case "acard-archived":
            workspace.channelList.upsert(decode(Channel.self, ["id": "c-old", "name": "ios-2023", "type": "channel", "joined": true, "archivedAt": iso(60 * 24 * 30), "lastMessageAt": iso(60), "maxReadSeq": 100]))
            let ref = ConversationRef(channelId: "c-old", title: "ios-2023", kind: .channel)
            seed(workspace, ref, intro.map { relocated($0, to: "c-old") } + [relocated(memberCard("x-archived", minutes: 4), to: "c-old")])
            model.homePath = [.conversation(ref)]
        case "acard-outside":
            workspace.channelList.upsert(decode(Channel.self, ["id": "c-crit", "name": "design-crit", "type": "channel", "joined": false, "lastMessageAt": iso(60), "maxReadSeq": 100]))
            let ref = ConversationRef(channelId: "c-crit", title: "design-crit", kind: .channel)
            seed(workspace, ref, intro.map { relocated($0, to: "c-crit") } + [relocated(channelCard("x-outside", minutes: 4), to: "c-crit")])
            model.homePath = [.conversation(ref)]
        default:
            seed(workspace, channel, intro + cards(for: base))
            model.homePath = [.conversation(channel)]
        }
        sheetMessageId = opensSheet(screen)
    }

    /// The card a screen opens the sheet of.
    private static func opensSheet(_ screen: String) -> String? {
        switch screen {
        case "acard-agent-sheet", "acard-agent-env", "acard-agent-offline", "acard-agent-suggested", "acard-agent-unsupported":
            return "x-agent"
        case "acard-model-sheet", "acard-model-changed", "acard-model-picker", "acard-model-custom": return "x-agent"
        case "acard-agent-cloud-sheet": return "x-agent-cloud"
        case "acard-channel-sheet", "acard-channel-invalid", "acard-channel-picker": return "x-channel"
        case "acard-members-sheet", "acard-members-nothing": return "x-members"
        default: return nil
        }
    }

    /// The state a screen's form opens in, once loaded; the picker to open over it.
    static func prepare(_ store: CreateAgentStore) -> CreateAgentOptionPickerRequest? {
        switch screen {
        case "acard-model-changed":
            store.setFieldValue(.string("claude-sonnet-4-6"), for: RuntimeFormEngine.modelKey)
            return nil
        case "acard-model-picker", "acard-model-custom":
            return CreateAgentOptionPickerRequest(mode: .runtimeField(
                fieldKey: RuntimeFormEngine.modelKey,
                sourceId: "claude.models",
                title: L10n.t("ios_agent_create_model", "Model"),
                isModelField: true
            ))
        default:
            return nil
        }
    }

    /// The model picker's search as `acard-model-custom` opens it.
    static var modelQuery: String { screen == "acard-model-custom" ? "claude-opus-5-preview" : "" }

    // MARK: Conversations

    private static func seed(_ workspace: Workspace, _ ref: ConversationRef, _ messages: [[String: Any]]) {
        let store = workspace.conversation(for: ref)
        let stamped = messages.enumerated().map { index, value -> [String: Any] in
            var value = value
            value["seq"] = index + 1
            if value["channelId"] == nil { value["channelId"] = ref.channelId }
            return value
        }
        store.debugSeed(phase: .loaded, messages: decode([Message].self, stamped))
    }

    /// The talk before a card: Maya asks Ruby.
    private static var intro: [[String: Any]] {
        [
            message("x-1", user: "u-leo", name: "Leo Park", minutes: 95, t("Code freeze for 2.4 is at noon. Reviews for the iOS repo are piling up.", "2.4 中午封版，iOS 仓库的评审在堆积。")),
            message("x-2", user: me, name: "Maya Chen", minutes: 70, t("@Ruby can you set things up so reviews stop waiting on us?", "@Ruby 能不能安排一下，别让评审一直等我们？")),
        ]
    }

    private static func cards(for screen: String) -> [[String: Any]] {
        switch screen {
        case "acard-agent", "acard-agent-env": return [agentCard("x-agent", minutes: 6)]
        case "acard-model", "acard-model-changed", "acard-model-picker", "acard-model-custom":
            return [agentCard("x-agent", minutes: 6, model: "claude-opus-4-6", effort: "high")]
        case "acard-agent-offline": return [agentCard("x-agent", minutes: 6, computer: ("requiredComputer", "m-air"))]
        case "acard-agent-suggested": return [agentCard("x-agent", minutes: 6, computer: ("suggestedComputer", "m-mini"), runtime: "codex", env: [:])]
        case "acard-agent-unsupported": return [agentCard("x-agent", minutes: 6, computer: ("suggestedComputer", "m-studio"), runtime: "gemini", env: [:])]
        case "acard-agent-cloud": return [cloudCard("x-agent-cloud", minutes: 6)]
        case "acard-channel", "acard-channel-picker": return [channelCard("x-channel", minutes: 6)]
        case "acard-channel-invalid": return [channelCard("x-channel", minutes: 6, name: "iOS Release Notes!")]
        case "acard-members": return [memberCard("x-members", minutes: 6)]
        case "acard-members-nothing": return [memberCard("x-members", minutes: 6, humans: ["u-leo"], agents: ["a-ruby"])]
        case "acard-done": return doneCards
        case "acard-states": return endedCards
        case "acard-blocked":
            return [
                agentCard("x-own", minutes: 20, extra: ["requesterUserId": me]),
                channelCard("x-joint", minutes: 6, extra: ["sourceServerId": "s-labs"]),
            ]
        case "acard-member":
            return [agentCard("x-agent", minutes: 20), channelCard("x-channel", minutes: 6)]
        case "acard-guest":
            return [memberCard("x-members", minutes: 6)]
        case "acard-reconfirm":
            return [memberCard("x-reconfirm", minutes: 6, state: "reconfirm_required")]
        case "acard-errors":
            return [
                memberCard("x-fails-stale", minutes: 30),
                channelCard("x-fails-unsupported", minutes: 20, name: "ios-reviews"),
                agentCard("x-fails-after-create", minutes: 6, computer: ("suggestedComputer", "m-studio"), env: [:], name: "review-bot"),
            ]
        default: return [agentCard("x-agent", minutes: 26), channelCard("x-channel", minutes: 16), memberCard("x-members", minutes: 6)]
        }
    }

    private static var doneCards: [[String: Any]] {
        [
            agentCard("x-done-agent", minutes: 50, state: "executed", extra: done(by: me, minutes: 48, result: ["kind": "agent", "id": "a-spark", "name": "spark-coder"])),
            channelCard("x-done-channel", minutes: 40, state: "executed", name: "release", extra: done(by: me, minutes: 38, result: ["kind": "channel", "id": "c-release", "name": "release"])),
            memberCard("x-done-members", minutes: 30, state: "executed", extra: done(by: me, minutes: 28, result: [
                "kind": "channel-members", "channelId": "c-design", "channelName": "design", "addedHumanIds": ["u-rae", "u-noor"], "addedAgentIds": ["a-cindy"],
            ])),
            memberCard("x-done-already", minutes: 20, state: "executed", humans: ["u-leo", "u-maya"], agents: ["a-ruby"], extra: done(by: me, minutes: 18, result: [
                "kind": "channel-members", "channelId": "c-design", "channelName": "design", "addedHumanIds": [], "addedAgentIds": [],
            ])),
            channelCard("x-done-other", minutes: 10, state: "executed", name: "ios-reviews", extra: done(by: "u-leo", name: "Leo Park", minutes: 8, result: ["kind": "channel", "id": "c-reviews", "name": "ios-reviews"])),
        ]
    }

    private static var endedCards: [[String: Any]] {
        [
            fallbackCard("x-unknown", minutes: 60),
            channelCard("x-closed", minutes: 50, state: "closed"),
            memberCard("x-expired", minutes: 40, state: "expired"),
            agentCard("x-frozen", minutes: 30, state: "frozen"),
            memberCard("x-reconfirm", minutes: 6, state: "reconfirm_required"),
        ]
    }

    private static var dmMessages: [[String: Any]] {
        [
            message("x-d1", user: me, name: "Maya Chen", minutes: 30, t("Can you get Rae into #design? She’s joining the crits.", "能把 Rae 拉进 #design 吗？她要参加设计评审。")),
            memberCard("x-members", minutes: 6, humans: ["u-rae"], agents: [], from: ("a-builder", "Builder")),
        ]
    }

    private static var taskMessages: [[String: Any]] {
        [
            message("x-k1", user: "u-leo", name: "Leo Park", minutes: 40, t("Avatars load blank on iPad after switching servers.", "切换服务器后 iPad 上头像显示空白。")),
            message("x-k2", user: me, name: "Maya Chen", minutes: 20, t("@Ruby can we get a dedicated agent to chase this?", "@Ruby 能不能专门安排一个 Agent 跟这个问题？")),
            agentCard("x-agent", minutes: 6, computer: ("suggestedComputer", "m-studio"), env: [:], name: "avatar-fixer"),
        ]
    }

    private static func threadRef(_ workspace: Workspace) -> ThreadRef {
        let parent = decode(Message.self, message("x-2", user: me, name: "Maya Chen", minutes: 12,
                                                  t("@Ruby can you set things up so reviews stop waiting on us?", "@Ruby 能不能安排一下，别让评审一直等我们？"),
                                                  channelId: "c-mobile", thread: ["threadChannelId": "t-acard", "replyCount": 2, "unreadCount": 0]))
        let ref = ThreadRef(parentChannelId: "c-mobile", parentMessageId: "x-2", threadChannelId: "t-acard", title: "ship-mobile", parent: parent)
        // Held where the workspace looks for a card's message (a thread's replies are a conversation).
        let replies = workspace.conversation(for: ConversationRef(channelId: "t-acard", title: "ship-mobile", kind: .thread))
        let messages = [
            message("x-t1", agent: "a-ruby", name: "Ruby", minutes: 10, t("A channel just for reviews would help. Here’s one to create:", "单独建一个评审频道会好些，可以创建这个：")),
            channelCard("x-channel", minutes: 6),
        ].enumerated().map { index, value -> [String: Any] in
            var value = value
            value["seq"] = index + 1
            value["channelId"] = "t-acard"
            return value
        }
        replies.debugSeed(phase: .loaded, messages: decode([Message].self, messages))
        workspace.thread(for: ref).debugSeed(parent: parent, replies: replies, following: true)
        return ref
    }

    // MARK: Cards

    private typealias Sender = (id: String, name: String)
    private static let ruby: Sender = ("a-ruby", "Ruby")

    private static func agentCard(
        _ id: String, minutes: Double, state: String = "prepared", computer: (String, String)? = ("requiredComputer", "m-studio"),
        runtime: String = "claude", env: [String: String]? = nil, name: String = "spark-coder",
        model: String? = nil, effort: String? = nil, extra: [String: Any] = [:]
    ) -> [String: Any] {
        var action: [String: Any] = [
            "type": "agent:create",
            "name": name,
            "description": t("Reviews iOS pull requests and runs the UI test suite before merge.", "审查 iOS 的 PR，合并前跑一遍 UI 测试。"),
            "suggestedRuntime": runtime,
            "draftHint": t("Maya asked for a dedicated reviewer for the iOS repo. It has to run on mac-studio, where the simulators and signing certificates live.",
                           "Maya 想要一个专门审查 iOS 仓库的 Agent。它需要在 mac-studio 上运行，模拟器和签名证书都在那台电脑上。"),
            "suggestedEnvVars": env ?? [
                "HTTP_PROXY": "http://127.0.0.1:7890",
                "GIT_AUTHOR_NAME": name,
                "CLAUDE_CONFIG_DIR": "/Users/maya/.claude-review",
            ],
        ]
        if let computer { action[computer.0] = computer.1 }
        if let model { action["suggestedModel"] = model }
        if let effort { action["suggestedEffort"] = effort }
        return card(id, minutes: minutes, state: state, action: action, title: t("Create Agent \(name)", "创建 Agent \(name)"), extra: extra)
    }

    private static func cloudCard(_ id: String, minutes: Double) -> [String: Any] {
        card(id, minutes: minutes, action: [
            "type": "agent:create",
            "name": "triage-bot",
            "description": t("Sorts new crash reports and files tasks for the worst ones.", "整理新的崩溃报告，为最严重的几个建任务。"),
            "hosting": "antiproton",
            "model": "claude-sonnet-4-6",
            "draftHint": t("No computer needs to stay on for this one.", "这个不需要一直开着的电脑。"),
        ], title: t("Create Agent triage-bot", "创建 Agent triage-bot"))
    }

    private static func channelCard(
        _ id: String, minutes: Double, state: String = "prepared", name: String = "ios-reviews", extra: [String: Any] = [:]
    ) -> [String: Any] {
        card(id, minutes: minutes, state: state, action: [
            "type": "channel:create",
            "name": name,
            "visibility": "private",
            "description": t("Pull request reviews for the iOS app.", "iOS App 的 PR 评审。"),
            "initialHumans": ["u-leo", "u-rae"],
            "initialAgents": ["a-ruby", "a-cindy"],
            "draftHint": t("Reviews get lost in #ship-mobile. A private channel keeps them in one place.", "评审消息在 #ship-mobile 里容易被淹没，单独一个私有频道更好找。"),
        ], title: t("Create channel #\(name)", "创建频道 #\(name)"), extra: extra)
    }

    private static func memberCard(
        _ id: String, minutes: Double, state: String = "prepared", channel: String = "c-design",
        humans: [String] = ["u-rae", "u-noor"], agents: [String] = ["a-cindy"], from sender: Sender = ruby, extra: [String: Any] = [:]
    ) -> [String: Any] {
        card(id, minutes: minutes, state: state, action: [
            "type": "channel:add_member",
            "channel": channel,
            "humans": humans,
            "agents": agents,
            "draftHint": t("Rae and Noor join the design crits this week; Cindy exports the assets.", "Rae 和 Noor 这周开始参加设计评审，Cindy 负责导出切图。"),
        ], title: t("Add members to #design", "向 #design 添加成员"), from: sender, extra: extra)
    }

    /// A type this app does not draw: its presentation, read-only (U1).
    private static func fallbackCard(_ id: String, minutes: Double) -> [String: Any] {
        card(id, minutes: minutes, action: [
            "type": "channel:invite_external",
            "email": "remy@studio.example",
            "channel": "c-design",
        ], title: t("Invite remy@studio.example to #design", "邀请 remy@studio.example 加入 #design"), items: [
            ["key": t("Email", "邮箱"), "value": "remy@studio.example"],
            ["key": t("Channel", "频道"), "value": "#design"],
        ])
    }

    private static func card(
        _ id: String, minutes: Double, state: String = "prepared", action: [String: Any], title: String,
        items: [[String: Any]] = [], from sender: Sender = ruby, extra: [String: Any] = [:]
    ) -> [String: Any] {
        var metadata: [String: Any] = [
            "kind": "action-card",
            "state": state,
            "confirmationVersion": 1,
            "sourceServerId": serverId,
            "requesterAgentId": sender.id,
            "action": action,
            "presentation": ["title": title, "displayItems": items],
            "updatedAt": iso(minutes),
        ]
        if state == "prepared" || state == "reconfirm_required" { metadata["expiresAt"] = iso(-60 * 24 * 30) }
        for (key, value) in extra { metadata[key] = value }
        var value = message(id, agent: sender.id, name: sender.name, minutes: minutes, t("\(sender.name) prepared an action: \(title)", "\(sender.name) 准备了一个操作：\(title)"))
        value["actionMetadata"] = metadata
        return value
    }

    private static func done(by userId: String, name: String? = nil, minutes: Double, result: [String: Any]) -> [String: Any] {
        var value: [String: Any] = ["executedAt": iso(minutes), "executedByUserId": userId, "result": result]
        if let name { value["executedByUserName"] = name }
        return value
    }

    private static func message(
        _ id: String, agent: String? = nil, user: String? = nil, name: String, minutes: Double, _ content: String,
        channelId: String? = nil, thread: [String: Any]? = nil
    ) -> [String: Any] {
        var value: [String: Any] = [
            "id": id, "senderType": agent == nil ? "user" : "agent", "senderId": agent ?? user ?? "",
            "senderName": name, "content": content, "createdAt": iso(minutes),
            "mentions": [], "reactions": [], "attachments": [],
        ]
        if let channelId { value["channelId"] = channelId }
        if let thread { value["threadSummary"] = thread }
        return value
    }

    private static func relocated(_ message: [String: Any], to channelId: String) -> [String: Any] {
        var value = message
        value["channelId"] = channelId
        if var metadata = value["actionMetadata"] as? [String: Any], var action = metadata["action"] as? [String: Any], action["channel"] != nil {
            action["channel"] = channelId
            metadata["action"] = action
            value["actionMetadata"] = metadata
        }
        return value
    }

    // MARK: Computers and the create routes

    static let machines = [
        AgentMachine(id: "m-studio", name: "mac-studio", hostname: "mac-studio.local", status: "online", ownerUserId: me),
        AgentMachine(id: "m-mini", name: "build-mini", hostname: "build-mini.local", status: "online", ownerUserId: "u-leo"),
        AgentMachine(id: "m-air", name: "maya-air", hostname: "maya-air.local", status: "offline", ownerUserId: me),
    ]

    private static func routes() -> CreateAgentDebugRoutes {
        let claude = RuntimeSelectionOption(runtimeId: "claude", displayName: "Claude Code", recommended: true)
        let codex = RuntimeSelectionOption(runtimeId: "codex", displayName: "Codex")
        let gemini = RuntimeSelectionOption(runtimeId: "gemini", displayName: "Gemini CLI", capabilityStatus: "not_installed", availableForNew: false, canSelectInThisContext: false)
        return CreateAgentDebugRoutes(
            cloudAvailable: true,
            hostedModels: HostedRuntimeModelsView(
                models: [HostedRuntimeModel(id: "claude-sonnet-4-6", label: "Claude Sonnet 4.6"), HostedRuntimeModel(id: "gpt-5", label: "GPT-5")],
                defaultModel: "gpt-5"
            ),
            catalogs: [
                "m-studio": RuntimeSelectionCatalog(machineId: "m-studio", options: [claude, codex, gemini]),
                "m-mini": RuntimeSelectionCatalog(machineId: "m-mini", options: [codex, claude]),
                "m-air": RuntimeSelectionCatalog(machineId: "m-air", options: [claude, codex]),
            ],
            forms: ["claude": form("claude"), "codex": form("codex")],
            sources: sources("claude", providers: [("anthropic", "Anthropic")], models: ["anthropic": [("claude-sonnet-4-6", "Claude Sonnet 4.6"), ("claude-opus-4-6", "Claude Opus 4.6"), ("claude-haiku-4-5", "Claude Haiku 4.5")]], custom: true)
                .merging(sources("codex", providers: [("openai", "OpenAI")], models: ["openai": [("gpt-5-codex", "GPT-5 Codex"), ("gpt-5", "GPT-5")]])) { first, _ in first },
            create: { request in
                if let failure = ActionCardFixtures.failure(for: request.actionCardMessageId, step: .create) { throw failure }
                return AgentProfile(
                    id: "a-new-\(request.name)",
                    name: request.name,
                    avatarUrl: request.avatarUrl,
                    runtime: request.runtime ?? "antiproton",
                    activity: "online",
                    description: request.description,
                    machineId: request.machineId
                )
            }
        )
    }

    private static func form(_ runtime: String) -> RuntimeFormDefinition {
        let loc: [String: RuntimeFormFieldLocalization] = [
            "provider": RuntimeFormFieldLocalization(label: t("Provider", "提供方")),
            "model": RuntimeFormFieldLocalization(label: t("Model", "模型")),
            "fastMode": RuntimeFormFieldLocalization(label: t("Fast mode", "快速模式")),
            "reasoningEffort": RuntimeFormFieldLocalization(label: t("Reasoning effort", "推理强度")),
            "envVars": RuntimeFormFieldLocalization(label: t("Environment variables", "环境变量")),
        ]
        return RuntimeFormDefinition(
            protocolVersion: 3,
            runtimeId: runtime,
            revision: "acard-1",
            dataSchema: RuntimeFormDataSchema(
                required: ["provider", "model"],
                properties: [
                    "provider": RuntimeFormProperty(type: "string", title: "Provider", optionSource: "\(runtime).providers"),
                    "model": RuntimeFormProperty(type: "string", title: "Model", optionSource: "\(runtime).models"),
                    "fastMode": RuntimeFormProperty(type: "boolean", title: "Fast mode", defaultValue: .bool(false)),
                    "reasoningEffort": RuntimeFormProperty(type: "string", title: "Reasoning effort", optionSource: "\(runtime).efforts"),
                    "envVars": RuntimeFormProperty(type: "object", title: "Environment variables", additionalPropertiesType: "string"),
                ]
            ),
            uiSchema: RuntimeFormUISchema(
                order: ["provider", "model", "fastMode", "reasoningEffort", "envVars"],
                layout: RuntimeFormLayout(advanced: ["/reasoningEffort", "/envVars"]),
                localization: loc
            ),
            optionSources: [
                "\(runtime).providers": RuntimeFormOptionSourceRef(sourceId: "\(runtime).providers", kind: "select", pointer: "/provider"),
                "\(runtime).models": RuntimeFormOptionSourceRef(sourceId: "\(runtime).models", kind: "dependent_select", pointer: "/model", dependsOn: "/provider"),
                "\(runtime).efforts": RuntimeFormOptionSourceRef(sourceId: "\(runtime).efforts", kind: "select", pointer: "/reasoningEffort"),
            ]
        )
    }

    private static func sources(_ runtime: String, providers: [(String, String)], models: [String: [(String, String)]], custom: Bool = false) -> [String: RuntimeFormOptionSource] {
        let choices = { (list: [(String, String)]) in list.map { RuntimeFormOptionChoice(value: $0.0, label: $0.1) } }
        return [
            "\(runtime).providers": RuntimeFormOptionSource(sourceId: "\(runtime).providers", kind: "select", options: choices(providers), defaultValue: providers.first?.0),
            "\(runtime).models": RuntimeFormOptionSource(
                sourceId: "\(runtime).models",
                kind: "dependent_select",
                customValueAllowed: custom,
                optionsByValue: models.mapValues(choices),
                defaultValueByValue: models.compactMapValues { $0.first?.0 }
            ),
            "\(runtime).efforts": RuntimeFormOptionSource(
                sourceId: "\(runtime).efforts",
                kind: "select",
                options: choices([("low", t("Low", "低")), ("medium", t("Medium", "中")), ("high", t("High", "高"))]),
                defaultValue: "medium"
            ),
        ]
    }

    // MARK: Helpers

    static func t(_ en: String, _ zh: String) -> String {
        L10n.languageCode.hasPrefix("zh") ? zh : en
    }

    static func iso(_ minutesAgo: Double) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date().addingTimeInterval(-minutesAgo * 60))
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ object: Any) -> T {
        do {
            let data = try JSONSerialization.data(withJSONObject: object)
            return try RaftJSON.decode(T.self, from: data)
        } catch {
            fatalError("Action card fixture \(T.self) does not decode: \(error)")
        }
    }
}

/// The server's half of the action card screens (`RAFT_PREVIEW=acard-…`, DEBUG only): the
/// center's writes answer here after a short wait, as the routes would. Card ids ending in
/// `-fails-stale` refuse the first create with 409 `CONFIRMATION_VERSION_MISMATCH` (E1),
/// `-fails-unsupported` with 404 `unsupported_capability` (E2), `-fails-after-create` refuse
/// mark-executed with 404 `unsupported_capability` (E2b).
@MainActor
enum ActionCardFixtures {
    enum Step { case create, markExecuted }

    /// Cards that refused once already (E1 succeeds on the second try).
    private static var refusedOnce: Set<String> = []

    static func install(on center: ActionCardCenter, workspace: Workspace) {
        guard ActionCardPreviewGallery.screen != nil else { return }
        let delay = Duration.milliseconds(700)
        center.writes = ActionCardWrites(
            markExecuted: { [weak workspace] messageId, outcome, _ in
                guard let workspace else { throw StoreError.notReady }
                try await Task.sleep(for: delay)
                if let failure = failure(for: messageId, step: .markExecuted) { throw failure }
                guard let held = workspace.heldMessage(id: messageId), var object = held.actionMetadata?.objectValue else { return nil }
                let now = ActionCardPreviewGallery.iso(0)
                object["state"] = "executed"
                object["executedAt"] = .string(now)
                object["executedByUserId"] = .string(workspace.currentUserId)
                object["updatedAt"] = .string(now)
                object.removeValue(forKey: "expiresAt")
                object["result"] = (try? RaftJSON.decode(JSONValue.self, from: RaftJSON.encoder.encode(outcome))) ?? .null
                let metadata = JSONValue.object(object)
                workspace.applyActionMetadata(messageId: messageId, metadata: metadata)
                return ActionCard(metadata: metadata)
            },
            reconfirm: { [weak workspace] messageId in
                guard let workspace else { throw StoreError.notReady }
                try await Task.sleep(for: delay)
                guard let held = workspace.heldMessage(id: messageId), var object = held.actionMetadata?.objectValue else { return nil }
                object["state"] = "prepared"
                object["confirmationVersion"] = .number(Double((held.actionCard?.confirmationVersion ?? 1) + 1))
                object["expiresAt"] = .string(ActionCardPreviewGallery.iso(-60 * 24 * 30))
                object["updatedAt"] = .string(ActionCardPreviewGallery.iso(0))
                let metadata = JSONValue.object(object)
                workspace.applyActionMetadata(messageId: messageId, metadata: metadata)
                return ActionCard(metadata: metadata)
            },
            refetch: { [weak workspace] message in
                guard let workspace, let held = workspace.heldMessage(id: message.id), var object = held.actionMetadata?.objectValue else { return nil }
                // E1: the card a stale request met, as the server holds it now (a newer version).
                if message.id.hasSuffix("-fails-stale") {
                    object["confirmationVersion"] = .number(Double((held.actionCard?.confirmationVersion ?? 1) + 1))
                    object["updatedAt"] = .string(ActionCardPreviewGallery.iso(0))
                    workspace.applyActionMetadata(messageId: message.id, metadata: .object(object))
                }
                return workspace.heldMessage(id: message.id)?.actionCard
            },
            createChannel: { [weak workspace] request in
                guard let workspace else { throw StoreError.notReady }
                try await Task.sleep(for: delay)
                if let failure = failure(for: request.actionCardMessageId, step: .create) { throw failure }
                if workspace.channelList.channels.contains(where: { $0.name.lowercased() == request.name.lowercased() }) {
                    throw APIError.http(status: 409, body: ServerErrorBody(error: "A channel named #\(request.name) already exists."), traceId: nil)
                }
                let object: [String: Any] = [
                    "id": "c-new-\(request.name)", "name": request.name, "type": request.visibility == "private" ? "private" : "channel",
                    "description": request.description ?? "", "joined": true, "lastMessageAt": ActionCardPreviewGallery.iso(0), "maxReadSeq": 0,
                ]
                let channel = try RaftJSON.decode(Channel.self, from: JSONSerialization.data(withJSONObject: object))
                workspace.channelList.upsert(channel)
                return channel
            },
            addMembers: { channelId, request in
                try await Task.sleep(for: delay)
                if let failure = failure(for: request.actionCardMessageId, step: .create) { throw failure }
                let inChannel = Set(roster(channelId).map(\.id))
                return ChannelMemberBatchResult(
                    addedUserIds: request.userIds.filter { !inChannel.contains($0) },
                    addedAgentIds: request.agentIds.filter { !inChannel.contains($0) },
                    alreadyUserIds: request.userIds.filter { inChannel.contains($0) },
                    alreadyAgentIds: request.agentIds.filter { inChannel.contains($0) }
                )
            },
            channelMembers: { channelId in
                try await Task.sleep(for: .milliseconds(250))
                return roster(channelId)
            }
        )
        if let id = ActionCardPreviewGallery.sheetMessageId {
            Task { @MainActor [weak workspace, weak center] in
                try? await Task.sleep(for: .milliseconds(900))
                guard let workspace, let center, let message = workspace.heldMessage(id: id) else { return }
                center.open(message)
            }
        }
    }

    /// The refusal a fixture card's request meets at `step`.
    static func failure(for messageId: String?, step: Step) -> APIError? {
        guard let messageId else { return nil }
        switch step {
        case .create:
            if messageId.hasSuffix("-fails-stale"), refusedOnce.insert(messageId).inserted {
                return APIError.http(status: 409, body: ServerErrorBody(error: "Action card confirmation version mismatch", code: "CONFIRMATION_VERSION_MISMATCH"), traceId: nil)
            }
            if messageId.hasSuffix("-fails-unsupported") {
                return APIError.http(status: 404, body: ServerErrorBody(error: "This Server has no such route.", code: "unsupported_capability"), traceId: nil)
            }
        case .markExecuted:
            if messageId.hasSuffix("-fails-after-create") {
                return APIError.http(status: 404, body: ServerErrorBody(error: "This Server has no such route.", code: "unsupported_capability"), traceId: nil)
            }
        }
        return nil
    }

    /// Who is in a channel here: #design has Maya, Leo and Ruby; others everyone.
    private static func roster(_ channelId: String) -> [ChannelMember] {
        let people: [(String, String, String)] = [("u-maya", "maya", "Maya Chen"), ("u-leo", "leo", "Leo Park")]
        let agents: [(String, String, String)] = [("a-ruby", "ruby", "Ruby")]
        return people.map { ChannelMember(id: $0.0, kind: .human, name: $0.1, displayName: $0.2) }
            + agents.map { ChannelMember(id: $0.0, kind: .agent, name: $0.1, displayName: $0.2) }
    }
}
#endif
