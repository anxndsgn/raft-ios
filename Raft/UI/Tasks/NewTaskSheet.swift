import SwiftUI

/// Where the New task sheet was opened from (43 / 43c): the channel picker is free from the Tasks
/// tab, locked to the channel from a channel list or a message.
enum NewTaskOrigin: Hashable, Identifiable {
    case tasksTab
    case channel(String)
    /// "Create task from message" (43b): the title is prefilled and `sourceMessageId` is sent.
    case message(Message, channelId: String)

    var id: String {
        switch self {
        case .tasksTab: "tasks"
        case .channel(let channelId): "channel.\(channelId)"
        case .message(let message, let channelId): "message.\(channelId).\(message.id)"
        }
    }

    /// The channel the task goes to when it is fixed by the origin.
    var lockedChannelId: String? {
        switch self {
        case .tasksTab: nil
        case .channel(let channelId): channelId
        case .message(_, let channelId): channelId
        }
    }
}

/// The New task sheet (43). `onCreated` gets the created task; the presenter closes the sheet and
/// opens or announces it. WP1 stub with the final initializer; WP2 fills it.
struct NewTaskSheet: View {
    let origin: NewTaskOrigin
    var onCreated: (TaskItem) -> Void

    var body: some View {
        Text(verbatim: "TODO: New task (WP2)")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .presentationDetents([.medium, .large])
    }
}
