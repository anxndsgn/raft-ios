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

    /// The stream that uses the new list: the `#all` channel only.
    static func applies(kind: ConversationKind, title: String) -> Bool {
        isOn && kind == .channel && title.lowercased() == "all"
    }
}
