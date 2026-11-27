import Foundation
import ListViewKit
import Litext

/// Whether a conversation's stream is the ListViewKit list with Litext bodies (`LVKChatList`).
///
/// Build 8 (XIN 6055): on for every channel. Build 9 (XIN 6061): every conversation — channels,
/// DMs, tasks' conversations (opened from Activity), threads (`ThreadView`) and the task page's
/// discussion (`ChatView` with its `TaskPageContext`) — in Release and Debug.
///
/// Debug only: launch with `RAFT_LVK=0` to turn it off (the kill switch, to compare with the
/// SwiftUI stream, which stays for it). Release reads no environment.
enum LVKSwitch {
    static let defaultOn = true

    static let isOn: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.environment["RAFT_LVK"] == "0" ? false : defaultOn
        #else
        return defaultOn
        #endif
    }()

    /// Where a stream is shown.
    enum Surface: Equatable {
        /// A conversation's own page (`ChatView`): a channel, a DM, a task's conversation.
        case conversation(ConversationKind)
        /// A thread's page (`ThreadView`): its parent over its replies.
        case thread
        /// The task page's discussion under its head (`ChatView` with a `TaskPageContext`).
        case taskPage
    }

    /// The streams that use the new list: all of them.
    static func applies(_ surface: Surface) -> Bool {
        applies(surface, on: isOn)
    }

    static func applies(_ surface: Surface, on: Bool) -> Bool {
        guard on else { return false }
        switch surface {
        case .conversation, .thread, .taskPage:
            return true
        }
    }
}
