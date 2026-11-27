import Foundation
import ListViewKit
import Litext

/// Whether a conversation's stream is the ListViewKit list with Litext bodies (`LVKChatList`).
///
/// Build 8 (XIN 6055): on for every channel (`kind == .channel`) in Release and Debug. DMs,
/// threads and tasks keep the SwiftUI stream.
///
/// Debug only: launch with `RAFT_LVK=0` to turn it off (the kill switch, to compare with the
/// SwiftUI stream). Release reads no environment.
enum LVKSwitch {
    static let defaultOn = true

    static let isOn: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.environment["RAFT_LVK"] == "0" ? false : defaultOn
        #else
        return defaultOn
        #endif
    }()

    /// The stream that uses the new list: every channel.
    static func applies(kind: ConversationKind) -> Bool {
        isOn && kind == .channel
    }
}
