import Foundation
import Observation

// MARK: - Realtime Activity Event

/// A live `agent:activity` or `agent:activity_state` socket payload forwarded by `Workspace`.
struct DMActivityEvent: Sendable, Equatable {
    var agentId: String
    var activity: String?
    var detail: String?
    var detailKind: String?
    var activityKind: String?
    var timestamp: Date?
    var serverSeq: Int64?
    var isHeartbeat: Bool = false
    /// `true` for 5s-throttled `agent:activity_state` coarse events (carry no `detail`/`detailKind`).
    var isCoarseState: Bool = false
}

// MARK: - Phase & Step Model

/// Lifecycle state of the DM top capsule live activity session.
enum DMActivityPhase: Sendable, Equatable {
    /// Agent is online / offline / stopped; capsule row 2 shows the runtime name.
    case idle
    /// Agent is actively thinking or working.
    case working
    /// Agent transitioned to `online` while the floating recent-steps card was expanded;
    /// stays held until the user collapses the card.
    case doneOpen
    /// Agent encountered an error.
    case error
}

/// One step recorded in local memory for the current DM activity run (up to 6 kept).
struct DMActivityStep: Identifiable, Sendable, Equatable {
    var id: UUID = UUID()
    /// Canonical key for deduplicating repeated events for the same action.
    var key: String
    /// In-progress phrase (e.g. "Running command…" / "运行命令…").
    var activeLabel: String
    /// Completed historical phrase (e.g. "Running command" / "运行命令").
    var completedLabel: String
    /// SF Symbol name for the capsule and sticker icon tile.
    var symbol: String
    var startedAt: Date
    var endedAt: Date?
    var isError: Bool = false
}

// MARK: - Server Phrase → Localized Copy & SF Symbol Mapping (§6)

/// Resolved display presentation for a server activity action.
struct DMActivityPresentation: Sendable, Equatable {
    var key: String
    var activeLabel: String
    var completedLabel: String
    var symbol: String
    /// `true` for generic lifecycle / status-only payloads ("Working…", "Done", "Message received",
    /// empty `working`, `model_response_started`, etc.). Status-only events may show the fallback
    /// "Working…" text on the capsule before the first concrete action arrives, but must NEVER be
    /// appended to the timeline `steps` or overwrite an active concrete step.
    var isStatusOnly: Bool = false
}

enum DMActivityMapper {
    private static let transientEndDetailKinds: Set<String> = [
        "tool_end",
        "tool_finished",
        "thinking_end",
        "compaction_finished",
        "review_finished",
    ]

    private static let transientEndPhrases: Set<String> = [
        "tool finished",
        "thinking finished",
        "工具完成",
    ]

    private static let newRunDetailKinds: Set<String> = [
        "model_request_started",
        "message_received",
    ]

    private static let newRunPhrases: Set<String> = [
        "message received",
        "已收到消息",
    ]

    private static let statusOnlyDetailKinds: Set<String> = [
        "model_request_started",
        "message_received",
        "model_response_started",
        "response_started",
        "response_completed",
        "freshness_hold",
        "runtime_progress",
        "turn_started",
        "turn_end",
        "turn_finished",
        "turn_completed",
        "working",
        "busy",
        "idle",
        "online",
        "done",
        "completed",
        "finished",
        "ready",
        "status",
    ]

    private static let statusOnlyPhrases: Set<String> = [
        "working",
        "busy",
        "running",
        "processing",
        "active",
        "online",
        "idle",
        "done",
        "finished",
        "completed",
        "complete",
        "ready",
        "message received",
        "responding",
        "in progress",
        "tool finished",
        "thinking finished",
        "工作中",
        "处理中",
        "已完成",
        "完成",
        "处理完成",
        "在线",
        "空闲",
        "已收到消息",
        "回复中",
        "进行中",
        "工具完成",
    ]

    /// Returns `true` for transient end markers (`tool_end`, `thinking_end`, `Tool finished`, etc.)
    /// that must be ignored without altering the active step or timeline.
    static func isTransientToolEnd(detail: String?, detailKind: String?) -> Bool {
        if let kind = detailKind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           transientEndDetailKinds.contains(kind) {
            return true
        }
        if let raw = detail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            let clean = stripTrailingEllipsis(raw)
            if transientEndPhrases.contains(raw) || transientEndPhrases.contains(clean) {
                return true
            }
        }
        return false
    }

    /// Returns `true` for turn/message-received signals (`model_request_started`, `message_received`).
    static func isNewRunSignal(detail: String?, detailKind: String?) -> Bool {
        if let kind = detailKind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           newRunDetailKinds.contains(kind) {
            return true
        }
        if let raw = detail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            let clean = stripTrailingEllipsis(raw)
            if newRunPhrases.contains(clean) {
                return true
            }
        }
        return false
    }

    /// Maps server `(activity, detail, detailKind)` into localized in-progress / completed copy + SF Symbol.
    static func resolve(
        activity: String?,
        detail: String?,
        detailKind: String?
    ) -> DMActivityPresentation {
        let normActivity = activity?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let normKind = detailKind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let trimmedDetail = detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lowerDetail = trimmedDetail.lowercased()

        // Error state
        if normActivity == "error" || normActivity == "failed" {
            let label = L10n.t("ios_dm_activity_error", "Error")
            return DMActivityPresentation(
                key: "error",
                activeLabel: label,
                completedLabel: label,
                symbol: "exclamationmark.triangle"
            )
        }

        // Priority 1: Specific detailKind values from §6
        switch normKind {
        case "starting", "runtime_starting":
            return DMActivityPresentation(
                key: "starting",
                activeLabel: L10n.t("ios_dm_activity_starting_active", "Starting…"),
                completedLabel: L10n.t("ios_dm_activity_starting_done", "Starting"),
                symbol: "bolt.fill"
            )
        case "compacting_context":
            return DMActivityPresentation(
                key: "compacting_context",
                activeLabel: L10n.t("ios_dm_activity_compacting_active", "Compacting context…"),
                completedLabel: L10n.t("ios_dm_activity_compacting_done", "Compacting context"),
                symbol: "arrow.trianglehead.2.clockwise"
            )
        case "reviewing_changes":
            return DMActivityPresentation(
                key: "reviewing_changes",
                activeLabel: L10n.t("ios_dm_activity_reviewing_active", "Reviewing changes…"),
                completedLabel: L10n.t("ios_dm_activity_reviewing_done", "Reviewing changes"),
                symbol: "checkmark.seal"
            )
        case "thinking_started":
            return thinkingPresentation()
        default:
            break
        }

        // Priority 2: Known server `detail` phrases from §6
        if !trimmedDetail.isEmpty {
            let cleanPhrase = stripTrailingEllipsis(lowerDetail)

            // Status/lifecycle words must never become timeline action steps.
            if statusOnlyPhrases.contains(cleanPhrase) {
                return workingFallbackPresentation()
            }

            switch cleanPhrase {
            case "thinking":
                return thinkingPresentation()
            case "starting":
                return DMActivityPresentation(
                    key: "starting",
                    activeLabel: L10n.t("ios_dm_activity_starting_active", "Starting…"),
                    completedLabel: L10n.t("ios_dm_activity_starting_done", "Starting"),
                    symbol: "bolt.fill"
                )
            case "compacting context":
                return DMActivityPresentation(
                    key: "compacting_context",
                    activeLabel: L10n.t("ios_dm_activity_compacting_active", "Compacting context…"),
                    completedLabel: L10n.t("ios_dm_activity_compacting_done", "Compacting context"),
                    symbol: "arrow.trianglehead.2.clockwise"
                )
            case "reading file":
                return DMActivityPresentation(
                    key: "reading_file",
                    activeLabel: L10n.t("ios_dm_activity_reading_file_active", "Reading file…"),
                    completedLabel: L10n.t("ios_dm_activity_reading_file_done", "Reading file"),
                    symbol: "doc.text"
                )
            case "editing file":
                return DMActivityPresentation(
                    key: "editing_file",
                    activeLabel: L10n.t("ios_dm_activity_editing_file_active", "Editing file…"),
                    completedLabel: L10n.t("ios_dm_activity_editing_file_done", "Editing file"),
                    symbol: "pencil"
                )
            case "writing file":
                return DMActivityPresentation(
                    key: "writing_file",
                    activeLabel: L10n.t("ios_dm_activity_writing_file_active", "Writing file…"),
                    completedLabel: L10n.t("ios_dm_activity_writing_file_done", "Writing file"),
                    symbol: "pencil"
                )
            case "running command":
                return DMActivityPresentation(
                    key: "running_command",
                    activeLabel: L10n.t("ios_dm_activity_running_command_active", "Running command…"),
                    completedLabel: L10n.t("ios_dm_activity_running_command_done", "Running command"),
                    symbol: "terminal"
                )
            case "searching files":
                return DMActivityPresentation(
                    key: "searching_files",
                    activeLabel: L10n.t("ios_dm_activity_searching_files_active", "Searching files…"),
                    completedLabel: L10n.t("ios_dm_activity_searching_files_done", "Searching files"),
                    symbol: "magnifyingglass"
                )
            case "searching code":
                return DMActivityPresentation(
                    key: "searching_code",
                    activeLabel: L10n.t("ios_dm_activity_searching_code_active", "Searching code…"),
                    completedLabel: L10n.t("ios_dm_activity_searching_code_done", "Searching code"),
                    symbol: "magnifyingglass"
                )
            case "fetching web":
                return DMActivityPresentation(
                    key: "fetching_web",
                    activeLabel: L10n.t("ios_dm_activity_fetching_web_active", "Fetching web…"),
                    completedLabel: L10n.t("ios_dm_activity_fetching_web_done", "Fetching web"),
                    symbol: "globe"
                )
            case "searching web":
                return DMActivityPresentation(
                    key: "searching_web",
                    activeLabel: L10n.t("ios_dm_activity_searching_web_active", "Searching web…"),
                    completedLabel: L10n.t("ios_dm_activity_searching_web_done", "Searching web"),
                    symbol: "globe"
                )
            case "sending message":
                return DMActivityPresentation(
                    key: "sending_message",
                    activeLabel: L10n.t("ios_dm_activity_sending_message_active", "Sending message…"),
                    completedLabel: L10n.t("ios_dm_activity_sending_message_done", "Sending message"),
                    symbol: "bubble.left"
                )
            case "checking messages":
                return DMActivityPresentation(
                    key: "checking_messages",
                    activeLabel: L10n.t("ios_dm_activity_checking_messages_active", "Checking messages…"),
                    completedLabel: L10n.t("ios_dm_activity_checking_messages_done", "Checking messages"),
                    symbol: "bubble.left.and.bubble.right"
                )
            case "reading history":
                return DMActivityPresentation(
                    key: "reading_history",
                    activeLabel: L10n.t("ios_dm_activity_reading_history_active", "Reading history…"),
                    completedLabel: L10n.t("ios_dm_activity_reading_history_done", "Reading history"),
                    symbol: "bubble.left.and.bubble.right"
                )
            case "searching messages":
                return DMActivityPresentation(
                    key: "searching_messages",
                    activeLabel: L10n.t("ios_dm_activity_searching_messages_active", "Searching messages…"),
                    completedLabel: L10n.t("ios_dm_activity_searching_messages_done", "Searching messages"),
                    symbol: "bubble.left.and.bubble.right"
                )
            case "waiting for messages":
                return DMActivityPresentation(
                    key: "waiting_messages",
                    activeLabel: L10n.t("ios_dm_activity_waiting_messages_active", "Waiting for messages…"),
                    completedLabel: L10n.t("ios_dm_activity_waiting_messages_done", "Waiting for messages"),
                    symbol: "clock"
                )
            case "listing tasks":
                return DMActivityPresentation(
                    key: "listing_tasks",
                    activeLabel: L10n.t("ios_dm_activity_listing_tasks_active", "Listing tasks…"),
                    completedLabel: L10n.t("ios_dm_activity_listing_tasks_done", "Listing tasks"),
                    symbol: "checklist"
                )
            case "creating tasks":
                return DMActivityPresentation(
                    key: "creating_tasks",
                    activeLabel: L10n.t("ios_dm_activity_creating_tasks_active", "Creating tasks…"),
                    completedLabel: L10n.t("ios_dm_activity_creating_tasks_done", "Creating tasks"),
                    symbol: "checklist"
                )
            case "claiming tasks":
                return DMActivityPresentation(
                    key: "claiming_tasks",
                    activeLabel: L10n.t("ios_dm_activity_claiming_tasks_active", "Claiming tasks…"),
                    completedLabel: L10n.t("ios_dm_activity_claiming_tasks_done", "Claiming tasks"),
                    symbol: "checklist"
                )
            case "updating task status":
                return DMActivityPresentation(
                    key: "updating_task_status",
                    activeLabel: L10n.t("ios_dm_activity_updating_task_status_active", "Updating task status…"),
                    completedLabel: L10n.t("ios_dm_activity_updating_task_status_done", "Updating task status"),
                    symbol: "checklist"
                )
            case "updating tasks":
                return DMActivityPresentation(
                    key: "updating_tasks",
                    activeLabel: L10n.t("ios_dm_activity_updating_tasks_active", "Updating tasks…"),
                    completedLabel: L10n.t("ios_dm_activity_updating_tasks_done", "Updating tasks"),
                    symbol: "checklist"
                )
            case "uploading file":
                return DMActivityPresentation(
                    key: "uploading_file",
                    activeLabel: L10n.t("ios_dm_activity_uploading_file_active", "Uploading file…"),
                    completedLabel: L10n.t("ios_dm_activity_uploading_file_done", "Uploading file"),
                    symbol: "arrow.up.doc"
                )
            case "scheduling reminder":
                return DMActivityPresentation(
                    key: "scheduling_reminder",
                    activeLabel: L10n.t("ios_dm_activity_scheduling_reminder_active", "Scheduling reminder…"),
                    completedLabel: L10n.t("ios_dm_activity_scheduling_reminder_done", "Scheduling reminder"),
                    symbol: "bell"
                )
            case "collaborating":
                return DMActivityPresentation(
                    key: "collaborating",
                    activeLabel: L10n.t("ios_dm_activity_collaborating_active", "Collaborating…"),
                    completedLabel: L10n.t("ios_dm_activity_collaborating_done", "Collaborating"),
                    symbol: "person.2"
                )
            case "starting sub-agent":
                return DMActivityPresentation(
                    key: "starting_subagent",
                    activeLabel: L10n.t("ios_dm_activity_starting_subagent_active", "Starting sub-agent…"),
                    completedLabel: L10n.t("ios_dm_activity_starting_subagent_done", "Starting sub-agent"),
                    symbol: "person.2"
                )
            case "viewing server info":
                return DMActivityPresentation(
                    key: "viewing_server_info",
                    activeLabel: L10n.t("ios_dm_activity_viewing_server_active", "Viewing server info…"),
                    completedLabel: L10n.t("ios_dm_activity_viewing_server_done", "Viewing server info"),
                    symbol: "server.rack"
                )
            case "reviewing changes":
                return DMActivityPresentation(
                    key: "reviewing_changes",
                    activeLabel: L10n.t("ios_dm_activity_reviewing_active", "Reviewing changes…"),
                    completedLabel: L10n.t("ios_dm_activity_reviewing_done", "Reviewing changes"),
                    symbol: "checkmark.seal"
                )
            default:
                break
            }

            // Custom / MCP tool: "Using <tool>…"
            if lowerDetail.hasPrefix("using ") {
                let rawTool = String(trimmedDetail.dropFirst("Using ".count))
                let toolName = stripTrailingEllipsis(rawTool).trimmingCharacters(in: .whitespacesAndNewlines)
                if !toolName.isEmpty {
                    return DMActivityPresentation(
                        key: "using:\(toolName.lowercased())",
                        activeLabel: L10n.f("ios_dm_activity_using_tool_active", "Using %1$@…", toolName),
                        completedLabel: L10n.f("ios_dm_activity_using_tool_done", "Using %1$@", toolName),
                        symbol: "wrench.adjustable"
                    )
                }
            }

            // Transient non-action phrasing from status/lifecycle detailKinds
            if statusOnlyDetailKinds.contains(normKind), normKind != "runtime_progress" {
                return workingFallbackPresentation()
            }

            // Other custom detail phrase (e.g. external agent reporting custom text)
            let doneText = stripTrailingEllipsis(trimmedDetail)
            return DMActivityPresentation(
                key: "custom:\(doneText.lowercased())",
                activeLabel: trimmedDetail,
                completedLabel: doneText.isEmpty ? trimmedDetail : doneText,
                symbol: normKind == "tool_started" ? "wrench.adjustable" : "sparkles"
            )
        }

        // Priority 3: Activity-level & detailKind fallbacks when `detail` is empty
        if statusOnlyDetailKinds.contains(normKind) {
            return workingFallbackPresentation()
        }
        if normKind == "running_command" {
            return DMActivityPresentation(
                key: "running_command",
                activeLabel: L10n.t("ios_dm_activity_running_command_active", "Running command…"),
                completedLabel: L10n.t("ios_dm_activity_running_command_done", "Running command"),
                symbol: "terminal"
            )
        }
        if normKind == "checking_messages" {
            return DMActivityPresentation(
                key: "checking_messages",
                activeLabel: L10n.t("ios_dm_activity_checking_messages_active", "Checking messages…"),
                completedLabel: L10n.t("ios_dm_activity_checking_messages_done", "Checking messages"),
                symbol: "bubble.left.and.bubble.right"
            )
        }
        if normActivity == "thinking" {
            return thinkingPresentation()
        }
        if normActivity == "compacting" {
            return DMActivityPresentation(
                key: "compacting_context",
                activeLabel: L10n.t("ios_dm_activity_compacting_active", "Compacting context…"),
                completedLabel: L10n.t("ios_dm_activity_compacting_done", "Compacting context"),
                symbol: "arrow.trianglehead.2.clockwise"
            )
        }
        return workingFallbackPresentation()
    }

    static func thinkingPresentation() -> DMActivityPresentation {
        DMActivityPresentation(
            key: "thinking",
            activeLabel: L10n.t("ios_dm_activity_thinking_active", "Thinking…"),
            completedLabel: L10n.t("ios_dm_activity_thinking_done", "Thinking"),
            symbol: "ellipsis.bubble"
        )
    }

    static func workingFallbackPresentation() -> DMActivityPresentation {
        DMActivityPresentation(
            key: "working",
            activeLabel: L10n.t("ios_dm_activity_working_active", "Working…"),
            completedLabel: L10n.t("ios_dm_activity_working_active", "Working…"),
            symbol: "sparkles",
            isStatusOnly: true
        )
    }

    static func stripTrailingEllipsis(_ text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while result.hasSuffix("…") || result.hasSuffix(".") {
            if result.hasSuffix("…") {
                result.removeLast()
            } else if result.hasSuffix("...") {
                result.removeLast(3)
            } else {
                break
            }
            result = result.trimmingCharacters(in: .whitespaces)
        }
        return result
    }
}

// MARK: - Formatting Helpers

enum DMActivityFormat {
    /// Elapsed seconds for the active top step: "3s", "1m".
    static func elapsed(from start: Date, to now: Date) -> String {
        let seconds = max(0, Int(floor(now.timeIntervalSince(start))))
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        return "\(minutes / 60)h"
    }

    /// Relative time for historical completed steps: "8s 前" / "8s ago", "1m 前" / "1m ago".
    static func relative(from date: Date, to now: Date) -> String {
        let seconds = max(1, Int(floor(now.timeIntervalSince(date))))
        if seconds < 60 {
            return L10n.f("ios_dm_activity_seconds_ago", "%1$ds ago", seconds)
        }
        let minutes = seconds / 60
        if minutes < 60 {
            return L10n.f("ios_dm_activity_minutes_ago", "%1$dm ago", minutes)
        }
        return L10n.f("ios_dm_activity_hours_ago", "%1$dh ago", minutes / 60)
    }

    static var justNow: String {
        L10n.t("ios_dm_activity_just_now", "Just now")
    }

    static func doneBadge(stepCount: Int) -> String {
        let count = max(1, stepCount)
        return L10n.f("ios_dm_activity_done_steps", "Done · %1$d steps", count)
    }
}

// MARK: - Local In-Memory Activity Session Tracker

/// Tracks live realtime `agent:activity` events for one Agent DM strictly in local memory
/// (never fetches `/activity-log`). Enforces monotonic `serverSeq`, ignores `tool_end`,
/// applies 650ms minimum dwell coalescing, 400ms idle fallback delay, `done-open` hold on
/// completion while expanded, 6-step cap, and guest degraded fallback.
@MainActor
@Observable
final class DMActivityTracker {
    static let maxSteps = 6
    static let minDwellDuration: Duration = .milliseconds(650)
    static let minDwellSeconds: TimeInterval = 0.65
    static let idleFallbackDuration: Duration = .milliseconds(400)

    let agentId: String
    /// True for workspace guests (`role == "guest"`) or external viewers without detailed activity access.
    var isGuest: Bool {
        didSet {
            if isGuest && isExpanded {
                isExpanded = false
                if phase == .doneOpen { resetToIdle() }
            }
        }
    }

    private(set) var phase: DMActivityPhase = .idle
    private(set) var isExpanded = false
    /// The step currently displayed on capsule row 2 (throttled by the 650ms dwell window).
    private(set) var displayedStep: DMActivityStep?
    /// Latest steps for the current run, reverse-chronological (index 0 = newest/active), capped at 6.
    private(set) var steps: [DMActivityStep] = []
    /// Total distinct steps recorded during the current run (used for "已完成 · N 步").
    private(set) var totalStepCount = 0
    /// Highest `serverSeq` accepted so far.
    @ObservationIgnored private(set) var lastServerSeq: Int64?

    @ObservationIgnored private var lastDisplayedAt: Date?
    @ObservationIgnored private var pendingPresentation: (presentation: DMActivityPresentation, timestamp: Date)?
    @ObservationIgnored private var dwellTask: Task<Void, Never>?
    @ObservationIgnored private var idleFallbackTask: Task<Void, Never>?
    @ObservationIgnored private var hasSeenDetailedEvent = false
    @ObservationIgnored private var seededInitialState = false

    @ObservationIgnored var now: () -> Date
    @ObservationIgnored var sleep: @Sendable (Duration) async throws -> Void

    init(
        agentId: String,
        isGuest: Bool = false,
        now: @escaping () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.agentId = agentId
        self.isGuest = isGuest
        self.now = now
        self.sleep = sleep
    }

    deinit {
        dwellTask?.cancel()
        idleFallbackTask?.cancel()
    }

    /// Whether tapping the capsule should toggle the floating recent-steps card (rather than navigating to Agent detail).
    var canExpand: Bool {
        guard !isGuest else { return false }
        switch phase {
        case .working, .doneOpen, .error:
            return !steps.isEmpty
        case .idle:
            return false
        }
    }

    /// Cancels internal timers when leaving the DM view.
    func stop() {
        dwellTask?.cancel()
        dwellTask = nil
        idleFallbackTask?.cancel()
        idleFallbackTask = nil
        pendingPresentation = nil
    }

    // MARK: - Mid-Run Entry Seeding

    /// Seeds the tracker once when entering a DM if the Agent is already working or in error.
    func seedIfNeeded(agent: AgentProfile?, state: AgentState) {
        guard !seededInitialState, !hasSeenDetailedEvent else { return }
        guard let agent else { return }
        let current = now()
        switch state {
        case .working, .thinking:
            seededInitialState = true
            let activity = state == .thinking ? "thinking" : (agent.activity ?? "working")
            let presentation = DMActivityMapper.resolve(
                activity: activity,
                detail: agent.activityDetail,
                detailKind: agent.activityDetailKind
            )
            phase = .working
            if presentation.isStatusOnly {
                steps = []
                totalStepCount = 0
                displayedStep = nil
                lastDisplayedAt = nil
            } else {
                let started = agent.activityUpdatedAt.flatMap { RaftDate.parse($0) } ?? current
                let step = DMActivityStep(
                    key: presentation.key,
                    activeLabel: presentation.activeLabel,
                    completedLabel: presentation.completedLabel,
                    symbol: presentation.symbol,
                    startedAt: started
                )
                steps = [step]
                totalStepCount = 1
                displayedStep = step
                lastDisplayedAt = current
            }
        case .error:
            seededInitialState = true
            let presentation = DMActivityMapper.resolve(activity: "error", detail: nil, detailKind: nil)
            let step = DMActivityStep(
                key: presentation.key,
                activeLabel: presentation.activeLabel,
                completedLabel: presentation.completedLabel,
                symbol: presentation.symbol,
                startedAt: current,
                endedAt: current,
                isError: true
            )
            phase = .error
            steps = [step]
            totalStepCount = 1
            displayedStep = step
            lastDisplayedAt = current
        case .online, .stopped, .computerOffline, .offline, .removed:
            break
        }
    }

    /// Reconciles local state when re-entering an Agent DM after detaching (e.g. if the
    /// previous run finished while the user was away so stale steps never bleed into the next run).
    func syncStateOnAppear(_ state: AgentState) {
        switch state {
        case .online, .stopped, .computerOffline, .offline, .removed:
            if phase == .working || phase == .error {
                stop()
                isExpanded = false
                resetToIdle()
            }
        case .working, .thinking, .error:
            break
        }
    }

    /// Marks the boundary of a new user prompt in this Agent DM so any completed, errored, or
    /// pending-idle run is cleared immediately and never bleeds into the new run's timeline.
    func noteUserSentMessage() {
        if phase == .doneOpen || phase == .error || idleFallbackTask != nil {
            stop()
            isExpanded = false
            resetToIdle()
        }
    }

    /// Updates typing fallback for guests (who do not receive `agent:activity` from the server,
    /// only `agent:typing` in the DM room). Never expands a card.
    func setGuestTyping(_ isTyping: Bool) {
        guard isGuest else { return }
        if isTyping {
            idleFallbackTask?.cancel()
            idleFallbackTask = nil
            if phase == .idle {
                phase = .working
                steps = []
                totalStepCount = 0
                displayedStep = nil
                lastDisplayedAt = now()
            }
        } else if phase == .working, !hasSeenDetailedEvent {
            handleOnlineEvent(at: now())
        }
    }

    // MARK: - Incoming Realtime Events

    func receive(_ event: DMActivityEvent) {
        guard event.agentId == agentId else { return }

        // Ignore coarse `agent:activity_state` if we already have detailed events and seq is missing.
        if event.isCoarseState, event.serverSeq == nil, hasSeenDetailedEvent {
            return
        }

        // Strict monotonic `serverSeq` check (§4): reject stale or duplicate sequences.
        if let seq = event.serverSeq {
            if let last = lastServerSeq, seq <= last {
                return
            }
            lastServerSeq = seq
        }

        if !event.isCoarseState {
            hasSeenDetailedEvent = true
        }

        // Ignore transient `tool_end` / `Tool finished` (§4).
        if DMActivityMapper.isTransientToolEnd(detail: event.detail, detailKind: event.detailKind) {
            return
        }

        let mapped = AgentRuntimeStatus.map(event.activity)
        let eventTime = event.timestamp ?? now()

        switch mapped {
        case .working, .thinking:
            handleBusyEvent(event, mapped: mapped!, at: eventTime)
        case .online, .idle:
            handleOnlineEvent(at: eventTime)
        case .error:
            handleErrorEvent(at: eventTime)
        case .offline, .disconnected:
            handleOfflineEvent()
        case nil:
            // If an event has detail/detailKind without an activity string while already working, treat as working.
            if !event.isCoarseState, phase == .working, (event.detail != nil || event.detailKind != nil) {
                handleBusyEvent(event, mapped: .working, at: eventTime)
            }
        }
    }

    // MARK: - User Interactions

    func toggleExpanded() {
        if isExpanded {
            collapse()
        } else if canExpand {
            isExpanded = true
        }
    }

    func expand() {
        guard canExpand else { return }
        isExpanded = true
    }

    func collapse() {
        guard isExpanded else { return }
        isExpanded = false
        if phase == .doneOpen {
            resetToIdle()
        }
    }

    // MARK: - State Machine Handlers

    private func handleBusyEvent(_ event: DMActivityEvent, mapped: AgentRuntimeStatus, at eventTime: Date) {
        let wasPendingIdleFallback = idleFallbackTask != nil
        // Cancel any pending 400ms idle fallback — agent is working.
        idleFallbackTask?.cancel()
        idleFallbackTask = nil

        // If the previous run already sent `online` (pending 400ms idle fallback) and a brand-new
        // turn explicitly starts (`model_request_started` / `message_received`), truncate the
        // previous run so its steps never leak into the new run.
        if wasPendingIdleFallback, DMActivityMapper.isNewRunSignal(detail: event.detail, detailKind: event.detailKind) {
            dwellTask?.cancel()
            dwellTask = nil
            pendingPresentation = nil
            steps = []
            totalStepCount = 0
            displayedStep = nil
            lastDisplayedAt = nil
        }

        // Coarse state update while already working: keep existing state and detailed step.
        if event.isCoarseState, phase == .working {
            return
        }

        // Heartbeat while already working: do not duplicate or reset timers.
        if event.isHeartbeat, phase == .working {
            return
        }

        let presentation = DMActivityMapper.resolve(
            activity: mapped.rawValue,
            detail: event.detail,
            detailKind: event.detailKind
        )

        // Starting a fresh run from idle, doneOpen, or error.
        if phase != .working {
            dwellTask?.cancel()
            dwellTask = nil
            pendingPresentation = nil
            let current = now()
            phase = .working
            if presentation.isStatusOnly {
                steps = []
                totalStepCount = 0
                displayedStep = nil
                lastDisplayedAt = nil
                if isExpanded {
                    isExpanded = false
                }
            } else {
                let step = DMActivityStep(
                    key: presentation.key,
                    activeLabel: presentation.activeLabel,
                    completedLabel: presentation.completedLabel,
                    symbol: presentation.symbol,
                    startedAt: current
                )
                steps = [step]
                totalStepCount = 1
                displayedStep = step
                lastDisplayedAt = current
            }
            return
        }

        // Status-only events ("Working…", "Done", empty working, model_response_started, etc.)
        // never enter the timeline and never overwrite an active concrete step.
        if presentation.isStatusOnly {
            return
        }

        // First concrete action after starting on status-only "Working…": replace immediately
        // without waiting out a dwell timer and without pushing "Working…" into history.
        if displayedStep == nil {
            dwellTask?.cancel()
            dwellTask = nil
            pendingPresentation = nil
            let current = now()
            let step = DMActivityStep(
                key: presentation.key,
                activeLabel: presentation.activeLabel,
                completedLabel: presentation.completedLabel,
                symbol: presentation.symbol,
                startedAt: current
            )
            steps = [step]
            totalStepCount = 1
            displayedStep = step
            lastDisplayedAt = current
            return
        }

        // Already working: if incoming action matches the currently displayed step, drop any
        // transient pending step and stay on the current step without duplicating.
        if let current = displayedStep,
           current.key == presentation.key,
           current.activeLabel == presentation.activeLabel {
            dwellTask?.cancel()
            dwellTask = nil
            pendingPresentation = nil
            return
        }
        if let pending = pendingPresentation,
           pending.presentation.key == presentation.key,
           pending.presentation.activeLabel == presentation.activeLabel {
            return
        }

        let currentNow = now()
        let elapsed = lastDisplayedAt.map { currentNow.timeIntervalSince($0) } ?? Self.minDwellSeconds
        if elapsed >= Self.minDwellSeconds {
            dwellTask?.cancel()
            dwellTask = nil
            pendingPresentation = nil
            commitWorkingStep(presentation, at: currentNow)
        } else {
            // Within 650ms dwell window: coalesce to keep ONLY the latest incoming action.
            pendingPresentation = (presentation, currentNow)
            if dwellTask == nil {
                let remaining = max(0, Self.minDwellSeconds - elapsed)
                let delay = Duration.milliseconds(Int((remaining * 1000).rounded(.up)))
                dwellTask = Task { [weak self] in
                    guard let self else { return }
                    do {
                        try await self.sleep(delay)
                    } catch {
                        return
                    }
                    guard !Task.isCancelled else { return }
                    self.flushPendingDwellStep()
                }
            }
        }
    }

    private func flushPendingDwellStep() {
        dwellTask = nil
        guard phase == .working, let pending = pendingPresentation else {
            pendingPresentation = nil
            return
        }
        pendingPresentation = nil
        let commitTime = now()
        if let current = displayedStep,
           current.key == pending.presentation.key,
           current.activeLabel == pending.presentation.activeLabel {
            return
        }
        commitWorkingStep(pending.presentation, at: commitTime)
    }

    private func commitWorkingStep(_ presentation: DMActivityPresentation, at commitTime: Date) {
        if !steps.isEmpty, steps[0].endedAt == nil {
            steps[0].endedAt = commitTime
        }
        let step = DMActivityStep(
            key: presentation.key,
            activeLabel: presentation.activeLabel,
            completedLabel: presentation.completedLabel,
            symbol: presentation.symbol,
            startedAt: commitTime
        )
        steps.insert(step, at: 0)
        if steps.count > Self.maxSteps {
            steps = Array(steps.prefix(Self.maxSteps))
        }
        totalStepCount += 1
        displayedStep = step
        lastDisplayedAt = commitTime
    }

    private func handleOnlineEvent(at eventTime: Date) {
        dwellTask?.cancel()
        dwellTask = nil
        pendingPresentation = nil

        switch phase {
        case .idle:
            return
        case .doneOpen:
            return
        case .error:
            // Agent recovered from error back to online.
            if isExpanded {
                isExpanded = false
            }
            resetToIdle()
            return
        case .working:
            if isExpanded {
                // Expanded-on-completion hold (`done-open`): do NOT auto-collapse!
                idleFallbackTask?.cancel()
                idleFallbackTask = nil
                transitionToDoneOpen(at: now())
                return
            }
            // Collapsed: delay 400ms before returning capsule row 2 to runtime name (§4).
            guard idleFallbackTask == nil else { return }
            idleFallbackTask = Task { [weak self] in
                guard let self else { return }
                do {
                    try await self.sleep(Self.idleFallbackDuration)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                self.idleFallbackTask = nil
                guard self.phase == .working else { return }
                if self.isExpanded {
                    self.transitionToDoneOpen(at: self.now())
                } else {
                    self.resetToIdle()
                }
            }
        }
    }

    private func transitionToDoneOpen(at finishTime: Date) {
        guard !steps.isEmpty else {
            isExpanded = false
            resetToIdle()
            return
        }
        if steps[0].endedAt == nil {
            steps[0].endedAt = finishTime
        }
        phase = .doneOpen
        displayedStep = steps.first
        lastDisplayedAt = finishTime
    }

    private func handleErrorEvent(at eventTime: Date) {
        dwellTask?.cancel()
        dwellTask = nil
        pendingPresentation = nil
        idleFallbackTask?.cancel()
        idleFallbackTask = nil

        let current = now()
        if phase == .error, steps.first?.isError == true {
            return
        }
        if !steps.isEmpty, steps[0].endedAt == nil {
            steps[0].endedAt = current
        }
        let presentation = DMActivityMapper.resolve(activity: "error", detail: nil, detailKind: nil)
        let errorStep = DMActivityStep(
            key: presentation.key,
            activeLabel: presentation.activeLabel,
            completedLabel: presentation.completedLabel,
            symbol: presentation.symbol,
            startedAt: current,
            endedAt: current,
            isError: true
        )
        steps.insert(errorStep, at: 0)
        if steps.count > Self.maxSteps {
            steps = Array(steps.prefix(Self.maxSteps))
        }
        totalStepCount = max(totalStepCount + 1, steps.count)
        phase = .error
        displayedStep = errorStep
        lastDisplayedAt = current
    }

    private func handleOfflineEvent() {
        dwellTask?.cancel()
        dwellTask = nil
        pendingPresentation = nil
        idleFallbackTask?.cancel()
        idleFallbackTask = nil
        isExpanded = false
        resetToIdle()
    }

    private func resetToIdle() {
        phase = .idle
        displayedStep = nil
        steps = []
        totalStepCount = 0
        lastDisplayedAt = nil
    }

    #if DEBUG
    func debugApply(
        phase: DMActivityPhase,
        steps: [DMActivityStep],
        totalStepCount: Int? = nil,
        isExpanded: Bool = false,
        isGuest: Bool = false
    ) {
        stop()
        seededInitialState = true
        hasSeenDetailedEvent = true
        self.isGuest = isGuest
        self.phase = phase
        self.steps = Array(steps.prefix(Self.maxSteps))
        self.totalStepCount = totalStepCount ?? self.steps.count
        self.displayedStep = self.steps.first
        self.isExpanded = isGuest ? false : isExpanded
        self.lastDisplayedAt = now()
    }
    #endif
}
