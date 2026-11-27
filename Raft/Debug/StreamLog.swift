import Foundation
import os
import UIKit

/// The chat stream's scroll decisions, logged when the app runs with `RAFT_STREAM_LOG=1` in its
/// environment (`simulator launch … --env RAFT_STREAM_LOG=1`): the geometry, the corrections and
/// who made them, the keyboard, the scroll view's real offset. Off, it costs one Bool test.
enum StreamLog {
#if DEBUG
    static let enabled = ProcessInfo.processInfo.environment["RAFT_STREAM_LOG"] == "1"
    /// Debug: milliseconds after the stream joins the window when its scroll view is put past
    /// its content (`RAFT_INJECT_PAST_END=<ms>`), the state a device push left it in (XIN 5902 A).
    static let injectPastEnd = ProcessInfo.processInfo.environment["RAFT_INJECT_PAST_END"].flatMap(Int.init)
    /// Debug (`RAFT_INJECT_MUTE=1`, with the injection): the stream's own corrections stand
    /// aside after it, as on the device where none acted; only the viewport guard is left.
    static let injectMutes = ProcessInfo.processInfo.environment["RAFT_INJECT_MUTE"] == "1"
    nonisolated(unsafe) static var muted = false
    /// Debug (`RAFT_KEYBOARD_FOLLOW=0`): `KeyboardScrollFollower` only strips, to see build 6 with
    /// `RAFT_KEYBOARD_STRIP=1` (the device's unanimated keyboard step) in the simulator.
    static let keyboardFollowOff = ProcessInfo.processInfo.environment["RAFT_KEYBOARD_FOLLOW"] == "0"
#else
    /// Release builds never log the stream (no environment read).
    static let enabled = false
    static let injectPastEnd: Int? = nil
    static let injectMutes = false
    static let muted = false
    static let keyboardFollowOff = false
#endif
    private static let log = Logger(subsystem: "com.xinan.raft", category: "stream")
    private static let start = CACurrentMediaTime()

    static func note(_ message: @autoclosure () -> String) {
        guard enabled else { return }
        let t = CACurrentMediaTime() - start
        let text = message()
        log.notice("[stream \(String(format: "%.3f", t), privacy: .public)] \(text, privacy: .public)")
    }

    /// The scroll view as UIKit has it (what is on screen), not SwiftUI's reading.
    static func describe(_ scrollView: UIScrollView?) -> String {
        guard let scrollView else { return "sv=nil" }
        let o = scrollView.contentOffset.y, h = scrollView.contentSize.height
        let inset = scrollView.adjustedContentInset
        return String(format: "sv(off=%.1f size=%.1f bounds=%.1f inT=%.1f inB=%.1f)", o, h, scrollView.bounds.height, inset.top, inset.bottom)
    }
}

/// Logs the scroll view's offset (model and on screen) on every frame it changes while
/// `StreamLog` is on: what the list really does frame by frame.
@MainActor
final class StreamFrameSampler: NSObject {
    static let shared = StreamFrameSampler()
    private weak var scrollView: UIScrollView?
    private var link: CADisplayLink?
    private var last = ""

    /// Debug builds only; a no-op in Release.
    func watch(_ scrollView: UIScrollView) {
        #if DEBUG
        guard StreamLog.enabled else { return }
        self.scrollView = scrollView
        if link == nil {
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
        #endif
    }

    #if DEBUG
    @objc private func tick() {
        guard let scrollView, scrollView.window != nil else { return }
        let shown = scrollView.layer.presentation()?.bounds.origin.y ?? scrollView.contentOffset.y
        let line = String(format: "frame off=%.1f shown=%.1f size=%.1f bounds=%.1f inB=%.1f kb=%.1f", scrollView.contentOffset.y, shown, scrollView.contentSize.height, scrollView.bounds.height, scrollView.adjustedContentInset.bottom, KeyboardScrollFollower.keyboardShownTop(near: scrollView) ?? -1)
        guard line != last else { return }
        last = line
        StreamLog.note(line)
    }
    #endif
}
