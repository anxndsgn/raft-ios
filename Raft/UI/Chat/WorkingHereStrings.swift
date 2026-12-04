import Foundation

/// Every user-facing string of the channel's "working here" capsule and list sheet
/// (`.airbuild/design/working-here/channel-working-copy.md`; keys `ios_channel_working_*`, plus
/// reused `common_close`, `ios_dm_activity_*` and `ios_agent_open_details_hint`).
enum WorkingHereStrings {
    // MARK: Capsule

    /// Nobody typing: "3 Agents working here" / "3 个 Agent 正在这里工作" (plural in en).
    static func capsuleCount(_ count: Int) -> String {
        L10n.f("ios_channel_working_capsule_count", "%1$d Agents working here", count)
    }

    /// One typing: "Cindy is typing…".
    static func typingOne(name: String) -> String {
        L10n.f("ios_channel_working_capsule_typing_one", "%1$@ is typing…", name)
    }

    /// Two or more typing: "Cindy & 1 more typing…" / "Cindy 等 2 个正在输入…". The number is
    /// the others typing in English but everyone typing in Chinese (`typingManyCount`).
    static func typingMany(name: String, typingCount: Int, language: String = L10n.languageCode) -> String {
        L10n.f(
            "ios_channel_working_capsule_typing_many",
            "%1$@ & %2$d more typing…",
            name,
            typingManyCount(typingCount: typingCount, language: language)
        )
    }

    /// The `%2$d` of `typing_many` for `language`: zh counts everyone typing, en the others.
    static func typingManyCount(typingCount: Int, language: String) -> Int {
        language.lowercased().hasPrefix("zh") ? typingCount : typingCount - 1
    }

    /// The suffix for busy agents not typing: "2 others working" / "另外 2 个在工作" (plural in en).
    static func others(_ count: Int) -> String {
        L10n.f("ios_channel_working_capsule_others", "%1$d others working", count)
    }

    /// Typing part and the others suffix: "%1$@ · %2$@".
    static var joinTemplate: String {
        L10n.t("ios_channel_working_capsule_join", "%1$@ · %2$@")
    }

    /// The capsule's VoiceOver hint.
    static var capsuleHint: String {
        L10n.t("ios_channel_working_capsule_hint_a11y", "Shows Agents working here")
    }

    // MARK: Sheet

    static var sheetTitle: String {
        L10n.t("ios_channel_working_title", "Working here")
    }

    /// The title for VoiceOver: "Working here, 3"; the bare title when nobody is left.
    static func headerLabel(count: Int) -> String {
        count > 0 ? L10n.f("ios_channel_working_header_a11y", "Working here, %1$d", count) : sheetTitle
    }

    static var close: String {
        L10n.t("common_close", "Close")
    }

    /// The row's action while it types in the channel.
    static var actionTyping: String {
        L10n.t("ios_channel_working_typing", "Typing…")
    }

    /// The row's action with no detail from the agent.
    static var actionThinking: String {
        L10n.t("ios_dm_activity_thinking_active", "Thinking…")
    }

    static var actionWorking: String {
        L10n.t("ios_dm_activity_working_active", "Working…")
    }

    /// A row that just finished (shown 2s, then removed).
    static var done: String {
        L10n.t("ios_dm_activity_done", "Done")
    }

    static var emptyTitle: String {
        L10n.t("ios_channel_working_empty_title", "All done")
    }

    static var emptyDetail: String {
        L10n.t("ios_channel_working_empty_detail", "No Agents are working in this channel right now.")
    }

    /// A row for VoiceOver: "Luke, Running command, working for 2 minutes, 14 seconds" (the
    /// action without its trailing ellipsis).
    static func rowLabel(name: String, action: String, elapsed: String) -> String {
        L10n.f(
            "ios_channel_working_row_a11y",
            "%1$@, %2$@, working for %3$@",
            name,
            DMActivityMapper.stripTrailingEllipsis(action),
            elapsed
        )
    }

    /// A finished row for VoiceOver: "Luke, done".
    static func rowDoneLabel(name: String) -> String {
        L10n.f("ios_dm_activity_capsule_done_a11y", "%1$@, done", name)
    }

    static var rowHint: String {
        L10n.t("ios_agent_open_details_hint", "Opens agent details")
    }
}
