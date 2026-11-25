#if DEBUG
import SwiftUI

/// WP4's preview screens (tasks in the chat): `44` #ship-mobile with task chips, a system line
/// and two hand-off cards; `43b` lifts Leo's message into the long-press menu; `43c` opens the New
/// task sheet from it (the sheet itself is WP2's).
@MainActor
enum TaskPreviewGalleryWP4 {
    static let screens: Set<String> = ["44", "43b", "43c"]
    static let channelId = "c-mobile"
    static let sourceMessageId = "k3"

    static func install(_ screen: String, model: AppModel, workspace: Workspace) {
        workspace.taskStore.debugSeed(tasks: tasks, allLoaded: false)
        let ref = ConversationRef(channelId: channelId, title: "ship-mobile", kind: .channel)
        workspace.conversation(for: ref).debugSeed(phase: .loaded, messages: decode([Message].self, messages))
        model.homePath = [.conversation(ref)]
    }

    /// 43c: the sheet opens once the chat is on screen.
    static var opensSheet: Bool { PreviewGallery.screen == "43c" }

    /// The message 43b / 43c create a task from.
    static var sourceMessage: Message? {
        decode([Message].self, messages).first { $0.id == sourceMessageId }
    }

    private static var tasks: [TaskItem] {
        decode([TaskItem].self, [
            task("t9", 9, "Ship build 318", "done"),
            task("t11", 11, "Crash when opening a deep link from a notification", "todo"),
            task("t12", 12, "Restore crash fix", "in_progress"),
            task("t13", 13, "Fix avatar loading", "todo"),
            task("t14", 14, "Polish task row spacing on iPad", "in_progress"),
            task("t3", 3, "Release notes for 2.4", "in_review", channel: "c-release"),
        ])
    }

    private static func task(_ id: String, _ number: Int, _ title: String, _ status: String, channel: String = channelId) -> [String: Any] {
        ["id": id, "taskNumber": number, "channelId": channel, "title": title, "status": status, "revision": 1, "createdAt": iso(120)]
    }

    private static var messages: [[String: Any]] {
        [
            message("k1", 1, user: "u-leo", name: "Leo Park", minutes: 40, "Morning! Quick status: #12 is with Ruby, and #9 shipped in build 318. Notes are in #release:#3."),
            message("k2", 2, agent: "a-ruby", name: "Ruby", minutes: 30, "Restore crash fix is in review. I’ll post the TestFlight build here once it’s green."),
            message("k3", 3, user: "u-leo", name: "Leo Park", minutes: 25, "Avatars load blank on iPad after switching servers\nHappens about 1 in 5 times, mostly on cellular. Anyone seen this?"),
            system("k4", 4, minutes: 20, "📋 1 new task created: #13 “Fix avatar loading”"),
            system("k5", 5, minutes: 16, "📌 Leo Park assigned #14 “Polish task row spacing on iPad” to Maya Chen", metadata: [
                "kind": "task-assignment", "taskNumber": 14,
                "actor": ["type": "user", "id": "u-leo", "displayName": "Leo Park"],
                "assignee": ["type": "user", "id": "u-maya", "displayName": "Maya Chen"],
                "previousAssignee": NSNull(),
                "reason": "You built the new row layout. Can you take this before Friday’s build?",
            ]),
            system("k6", 6, minutes: 14, "📌 Atlas assigned #11 to Ruby", metadata: [
                "kind": "task-assignment", "taskNumber": 11,
                "actor": ["type": "agent", "id": "a-atlas", "displayName": "Atlas"],
                "assignee": ["type": "agent", "id": "a-ruby", "displayName": "Ruby"],
                "previousAssignee": NSNull(),
            ]),
            message("k7", 7, user: "u-maya", name: "Maya Chen", minutes: 10, "Is #99 still a thing? Old tickets: #07."),
        ]
    }

    private static func message(_ id: String, _ seq: Int, agent: String? = nil, user: String? = nil, name: String, minutes: Double, _ content: String) -> [String: Any] {
        [
            "id": id, "seq": seq, "channelId": channelId, "senderType": agent == nil ? "user" : "agent", "senderId": agent ?? user ?? "",
            "senderName": name, "content": content, "createdAt": iso(minutes),
            "mentions": [], "reactions": [], "attachments": [],
        ]
    }

    private static func system(_ id: String, _ seq: Int, minutes: Double, _ content: String, metadata: [String: Any]? = nil) -> [String: Any] {
        var value: [String: Any] = [
            "id": id, "seq": seq, "channelId": channelId, "senderType": "system", "senderId": "system",
            "messageType": "system", "content": content, "createdAt": iso(minutes),
        ]
        if let metadata { value["actionMetadata"] = metadata }
        return value
    }

    private static func iso(_ minutesAgo: Double) -> String {
        ISO8601DateFormatter().string(from: Date().addingTimeInterval(-minutesAgo * 60))
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ object: Any) -> T {
        do {
            return try RaftJSON.decode(T.self, from: JSONSerialization.data(withJSONObject: object))
        } catch {
            fatalError("Preview fixture \(T.self) does not decode: \(error)")
        }
    }
}
#endif
