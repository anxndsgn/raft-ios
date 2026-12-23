#if DEBUG
import Foundation

/// "Needs your answer" (batch 2 item 2) with prepared data. Taps work, and the question can be
/// answered: its answer goes to `QuestionCardFixtures.answer` on this device. Nothing reaches a
/// server.
///
/// - `b2-ask-activity`: Activity with "4 to answer" on top and tags on three rows. The count row
///   filters; the fourth (a DM done long ago) then gets a row of its own.
/// - `b2-ask-filter`: the same, filtered.
/// - `b2-ask-chat`: #ship-mobile: the tag on a task chip and on a thread preview, and the open
///   question itself. Answering it takes one off the count; Undo puts it back.
@MainActor
enum Batch2AskPreviewGallery {
    static let activity = "b2-ask-activity"
    static let filter = "b2-ask-filter"
    static let chat = "b2-ask-chat"

    static func handles(_ screen: String?) -> Bool {
        guard let screen else { return false }
        return [activity, filter, chat].contains(screen)
    }

    static func install(_ screen: String, model: AppModel, workspace: Workspace) {
        seedChat(workspace)
        workspace.activity.debugSeed(phase: .loaded, items: decode([InboxItem].self, inbox))
        workspace.toAnswer.debugSeed(waiting, filtering: screen == filter)
        if screen == chat {
            model.homePath = [.conversation(ConversationRef(channelId: "c-mobile", title: "ship-mobile", kind: .channel))]
        } else {
            model.tab = .activity
        }
    }

    // MARK: What waits

    private static let questionId = QuestionCardFixtures.prefix + "b2-ask"

    private static var waiting: [ToAnswerItem] {
        let mobile = ToAnswerItem.Parent(id: "c-mobile", type: "channel", name: "ship-mobile")
        let ruby = ToAnswerItem.Requester(type: "agent", id: "a-ruby", name: "Ruby")
        let atlas = ToAnswerItem.Requester(type: "agent", id: "a-atlas", name: "Atlas")
        return [
            ToAnswerItem(
                messageId: questionId, conversation: .init(id: "c-mobile", type: "channel", name: "ship-mobile"),
                requester: ruby, text: rollout, createdAt: iso(6)
            ),
            ToAnswerItem(
                messageId: "b2-thread-q", conversation: .init(id: "t-notes", type: "thread", name: "", parent: mobile, parentMessageId: "b2-m2"),
                requester: atlas, text: t("Post the notes to #announcements?", "把说明发到 #announcements 吗？"), createdAt: iso(12)
            ),
            ToAnswerItem(
                messageId: "b2-task-q", conversation: .init(id: "k-avatar", type: "task", name: "", parent: mobile),
                requester: ruby, text: t("Which iPad models should I test?", "要测哪些型号的 iPad？"), createdAt: iso(40)
            ),
            ToAnswerItem(
                messageId: "b2-dm-q", conversation: .init(id: "d-nova", type: "dm", name: "dm-nova"),
                requester: .init(type: "agent", id: "a-nova", name: "Nova"),
                text: t("Keep the old build for a week?", "旧版本再保留一周吗？"), createdAt: iso(60 * 50)
            ),
        ]
    }

    private static var rollout: String { t("How should 2.4 roll out?", "2.4 怎么发布？") }

    private static var inbox: [[String: Any]] {
        [
            [
                "kind": "channel", "channelId": "c-mobile", "channelName": "ship-mobile", "channelType": "channel",
                "lastMessagePreview": rollout, "lastMessageSenderName": "Ruby", "lastMessageSenderType": "agent",
                "lastMessageSenderId": "a-ruby", "lastMessageAt": iso(6), "unreadCount": 1, "hasMention": true,
            ],
            [
                "kind": "thread", "threadChannelId": "t-notes", "parentMessageId": "b2-m2", "parentChannelId": "c-mobile",
                "parentChannelName": "ship-mobile", "parentChannelType": "channel",
                "parentMessagePreview": t("Release notes for 2.4 are drafted.", "2.4 的更新说明写好了。"),
                "latestActivityPreview": t("Post the notes to #announcements?", "把说明发到 #announcements 吗？"),
                "latestActivitySenderName": "Atlas", "latestActivitySenderType": "agent", "latestActivitySenderId": "a-atlas",
                "latestActivityAt": iso(12), "unreadCount": 0, "hasMention": false, "isFollowing": true,
            ],
            [
                "kind": "dm", "channelId": "d-builder", "channelType": "dm",
                "lastMessagePreview": t("PR #486 is ready for review.", "PR #486 可以评审了。"),
                "lastMessageSenderName": "Builder", "lastMessageSenderType": "agent", "lastMessageSenderId": "a-builder",
                "lastMessageAt": iso(24), "unreadCount": 2, "hasMention": false,
            ],
            [
                "kind": "task", "threadChannelId": "k-avatar", "parentChannelId": "c-mobile", "parentChannelName": "ship-mobile",
                "parentChannelType": "channel", "taskNumber": 13, "taskTitle": avatars, "taskStatus": "in_progress",
                "latestActivityPreview": t("Which iPad models should I test?", "要测哪些型号的 iPad？"),
                "latestActivitySenderName": "Ruby", "latestActivitySenderType": "agent", "latestActivitySenderId": "a-ruby",
                "latestActivityAt": iso(40), "unreadCount": 0, "hasMention": false,
            ],
            [
                "kind": "channel", "channelId": "c-release", "channelName": "release", "channelType": "channel",
                "lastMessagePreview": t("Code freeze is at noon.", "中午封版。"), "lastMessageSenderName": "Leo Park",
                "lastMessageSenderType": "user", "lastMessageSenderId": "u-leo", "lastMessageAt": iso(60 * 26),
                "unreadCount": 0, "hasMention": false,
            ],
        ]
    }

    // MARK: The conversation

    private static var avatars: String { t("Fix avatar loading on iPad", "修复 iPad 上的头像加载") }

    private static func seedChat(_ workspace: Workspace) {
        let store = workspace.conversation(for: ConversationRef(channelId: "c-mobile", title: "ship-mobile", kind: .channel))
        let summary: [String: Any] = [
            "threadChannelId": "t-notes", "parentMessageId": "b2-m2", "replyCount": 3,
            "latestReplies": [
                [
                    "messageId": "b2-r1", "preview": t("Draft is ready, 6 fixes and 2 features.", "草稿好了，6 个修复、2 个新功能。"),
                    "senderId": "a-atlas", "senderType": "agent", "senderName": "Atlas", "createdAt": iso(14),
                ],
                [
                    "messageId": "b2-thread-q", "preview": t("Post the notes to #announcements?", "把说明发到 #announcements 吗？"),
                    "senderId": "a-atlas", "senderType": "agent", "senderName": "Atlas", "createdAt": iso(12),
                ],
            ],
        ]
        var opener = message("b2-m2", 2, agent: true, id: "a-atlas", name: "Atlas", minutes: 32, t("Release notes for 2.4 are drafted.", "2.4 的更新说明写好了。"))
        opener["threadSummary"] = ["threadChannelId": "t-notes", "replyCount": 3, "unreadCount": 0] as [String: Any]
        let messages = [
            message("b2-m1", 1, agent: false, id: "u-leo", name: "Leo Park", minutes: 44, t("Avatars load blank on iPad after switching servers.", "切换服务器后 iPad 上头像显示空白。")),
            opener,
            question,
        ]
        store.debugSeed(
            phase: .loaded,
            messages: decode([Message].self, messages),
            threads: decode([String: ThreadSummary].self, ["b2-m2": summary])
        )
        let task = TaskItem(
            id: "b2-task", number: 13, channelId: "c-mobile", channelName: "ship-mobile", title: avatars, status: .inProgress,
            createdAt: .now, sourceMessageId: "b2-m1", conversationChannelId: "k-avatar"
        )
        workspace.taskStore.debugSeed(tasks: [task], allLoaded: false)
    }

    private static var question: [String: Any] {
        let options = [
            ["value": "now", "label": t("Ship now", "现在发布")],
            ["value": "staged", "label": t("Start with 10% of the testers", "先给 10% 的测试用户")],
            ["value": "wait", "label": t("Wait until tomorrow", "等到明天")],
        ]
        let ask: [String: Any] = ["id": "rollout", "kind": "single", "text": rollout, "required": true, "options": options]
        let action: [String: Any] = [
            "type": "question:ask", "to": "@maya",
            "addressee": ["kind": "user", "userId": "u-maya", "handle": "maya"],
            "questions": [ask],
        ]
        var value = message(questionId, 3, agent: true, id: "a-ruby", name: "Ruby", minutes: 6, "@maya, Ruby asked you a question: \(rollout)")
        value["messageType"] = "chat"
        value["actionMetadata"] = [
            "kind": "action-card", "state": "prepared", "sourceServerId": "s-design", "requesterAgentId": "a-ruby",
            "answererCanClose": true, "presentation": ["card": ["forms": ["answers": ["placement": "inline"]]]], "action": action,
        ] as [String: Any]
        return value
    }

    // MARK: Helpers

    private static func message(_ id: String, _ seq: Int, agent: Bool, id senderId: String, name: String, minutes: Double, _ content: String) -> [String: Any] {
        [
            "id": id, "seq": seq, "channelId": "c-mobile", "senderType": agent ? "agent" : "user", "senderId": senderId, "senderName": name,
            "content": content, "createdAt": iso(minutes),
            "mentions": [String](), "reactions": [String](), "attachments": [String](),
        ]
    }

    private static func t(_ en: String, _ zh: String) -> String { ActionCardPreviewGallery.t(en, zh) }

    private static func iso(_ minutesAgo: Double) -> String { ActionCardPreviewGallery.iso(minutesAgo) }

    private static func decode<T: Decodable>(_ type: T.Type, _ object: Any) -> T {
        do {
            return try RaftJSON.decode(T.self, from: JSONSerialization.data(withJSONObject: object))
        } catch {
            fatalError("Batch 2 fixture \(T.self) does not decode: \(error)")
        }
    }
}
#endif
