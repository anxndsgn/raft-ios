import Foundation

/// What opens a task page (42). The live server has no `GET tasks/:id`, so a task is found by
/// its channel and number (`GET tasks/channel/:id/number/:n`); the rest is what the opener
/// already knows, so the page can draw its title and skip lookups.
struct TaskRef: Hashable, Sendable {
    var channelId: String
    var number: Int
    var taskId: String?
    /// The task's own conversation, when known (Activity rows carry it).
    var conversationChannelId: String?
    /// For the title before the task loads ("#ship-mobile").
    var channelName: String?

    init(channelId: String, number: Int, taskId: String? = nil, conversationChannelId: String? = nil, channelName: String? = nil) {
        self.channelId = channelId
        self.number = number
        self.taskId = taskId
        self.conversationChannelId = conversationChannelId
        self.channelName = channelName
    }

    init(_ task: TaskItem) {
        self.init(
            channelId: task.channelId,
            number: task.number,
            taskId: task.id,
            conversationChannelId: task.conversationChannelId,
            channelName: task.channelName
        )
    }

    /// The `"channelId#n"` key of `TaskStore`'s ref cache.
    var refKey: String { TaskItem.refKey(channelId: channelId, number: number) }
}

extension AppModel {
    /// Pushes the task page on the current tab's stack.
    func openTask(_ ref: TaskRef) {
        push(.task(ref))
    }

    func openTask(_ task: TaskItem) {
        openTask(TaskRef(task))
    }
}
