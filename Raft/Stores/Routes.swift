import Foundation

enum ConversationKind: String, Hashable, Sendable {
    case channel
    case directMessage
    case thread
    /// A task's own conversation (`channels.type = "task"`): a flat stream under its channel,
    /// opened from Activity read-only (tasks are not part of this app yet).
    case task
}

/// Opens a channel or DM conversation.
struct ConversationRef: Hashable, Sendable {
    var channelId: String
    var title: String
    var kind: ConversationKind
    /// Scroll to (and load around) this message.
    var focusMessageId: String?
    /// Read point known when opening (the list's `maxReadSeq`): the "new" divider starts after it.
    var lastReadSeq: Int64?
    /// Under the title (a task conversation: "#1 Fix the login").
    var subtitle: String?
}

/// Opens a thread: the parent message's replies (a thread is its own channel).
struct ThreadRef: Hashable, Sendable {
    var parentChannelId: String
    var parentMessageId: String
    /// Nil until the thread exists (no reply yet).
    var threadChannelId: String?
    /// Title of the parent conversation.
    var title: String
    var focusMessageId: String?
    /// The parent when the opener holds it (from a conversation); loaded otherwise.
    var parent: Message?
}

/// Navigation destinations under a tab's `NavigationStack`.
enum AppRoute: Hashable, Sendable {
    case conversation(ConversationRef)
    case thread(ThreadRef)
    /// The server picker, pushed from Home's switcher.
    case servers
    /// Saved messages (Home's Saved chip).
    case saved
    /// Browse channels (Home's last Channels row): join or preview the server's channels.
    case browseChannels
    /// Channel info (the chat title), by channel id.
    case channelInfo(String)
    /// A channel's full member list (Channel info › Members), by channel id.
    case channelMembers(String)
    /// A person's profile (§19.2), by user id; `name` stands in while the profile loads (and
    /// for someone no longer on the server).
    case memberProfile(String, name: String? = nil)
    /// Message search (Home's search button, 29).
    case messageSearch
    /// A task's page (42): head + its conversation.
    case task(TaskRef)
    /// A task's history (42g).
    case taskHistory(TaskRef)
    /// A channel's task list (41), by channel id.
    case channelTasks(String)
    /// An agent's page (51), by agent id.
    case agent(String)
    /// An agent's full activity log & sub-agents (§24 Scheme A), by agent id.
    case agentLog(String)
    /// An agent's sub-agent detail page (§24 D5).
    case agentSubagent(agentId: String, runId: String)
    /// An agent's read-only workspace browser (§24 D3).
    case agentWorkspace(String)
    /// A read-only workspace file preview (§24 D3).
    case agentWorkspaceFile(agentId: String, path: String, fileName: String)
    /// An agent's read-only joined channels & agent DMs (§24 D4).
    case agentChats(String)
    /// An agent's app access & audit logs (§24 C1–C4).
    case agentAppAccess(String)
    /// An agent's built-in Raft scopes (§24 C5).
    case agentBuiltinScopes(String)
    /// Settings › Archived Agents (§24 B3).
    case archivedAgents
    /// An agent's token usage (82, §19.3), by agent id.
    case agentUsage(String)
    /// An agent's scheduled reminders (See all, 51g), by agent id.
    case agentReminders(String)
    /// A computer's detail page (§22.3), by machine id.
    case computer(String)
    /// Settings › Accounts.
    case accounts
    /// Settings › Tab bar (53).
    case tabBarSettings
    /// An Artifact viewer page (§17.8).
    case artifactViewer(ArtifactViewerRequest)
    /// A channel or DM's Artifacts list (§17.6).
    case channelArtifacts(channelId: String, title: String)
}
