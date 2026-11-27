import Foundation
import ListViewKit
import Litext

/// The ListViewKit + Litext spike (#all only): whether the channel's stream is the UIKit list.
///
/// Debug: launch with `RAFT_LVK=1` to turn it on (`RAFT_LVK=0` forces it off). Release keeps the
/// SwiftUI stream. To flip the default later, change `defaultOn` (and drop the `#if DEBUG`).
enum LVKSwitch {
    static let defaultOn = false

    static let isOn: Bool = {
        #if DEBUG
        switch ProcessInfo.processInfo.environment["RAFT_LVK"] {
        case "1": return true
        case "0": return false
        default: return defaultOn
        }
        #else
        return false
        #endif
    }()

    /// Debug: `RAFT_LVK_CHANNELS=1` puts every channel on the new list (to page older history in
    /// a bigger channel); DMs, threads and tasks keep the SwiftUI stream.
    static let allChannels: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.environment["RAFT_LVK_CHANNELS"] == "1"
        #else
        return false
        #endif
    }()

    /// The stream that uses the new list: the `#all` channel (every channel with `allChannels`).
    static func applies(kind: ConversationKind, title: String) -> Bool {
        isOn && kind == .channel && (allChannels || title.lowercased() == "all")
    }
}
