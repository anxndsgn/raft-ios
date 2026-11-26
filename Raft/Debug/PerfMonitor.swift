#if RAFT_PERF
import os
import QuartzCore
import SwiftUI

/// Scroll benchmark instrumentation, compiled only with `RAFT_PERF` (a measurement build:
/// `-configuration Release SWIFT_ACTIVE_COMPILATION_CONDITIONS=RAFT_PERF`); never in a shipped
/// build. A display link measures main-thread frame delivery while the chat stream scrolls
/// (scroll phase not idle); body counters say how much SwiftUI work each frame did. One
/// cumulative line is logged (subsystem `raft.perf`) each time a scroll comes to rest, and the
/// totals reset when a conversation opens.
@MainActor
final class PerfMonitor: NSObject {
    static let shared = PerfMonitor()

    private let log = Logger(subsystem: "raft.perf", category: "scroll")
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var scrolling = false

    private var frames = 0
    private var dropped = 0
    private var hitchFrames = 0
    private var hitchTime: CFTimeInterval = 0
    private var scrollTime: CFTimeInterval = 0
    private var longest: CFTimeInterval = 0
    private var counts: [String: Int] = [:]
    private var scrollCounts: [String: Int] = [:]
    private var session = 0

    /// A conversation opened: totals start again.
    func reset(_ label: String) {
        frames = 0; dropped = 0; hitchFrames = 0; hitchTime = 0; scrollTime = 0; longest = 0
        counts = [:]; scrollCounts = [:]
        session += 1
        startLink()
        log.notice("PERF reset \(label, privacy: .public) session=\(self.session)")
    }

    func setScrolling(_ value: Bool) {
        guard value != scrolling else { return }
        scrolling = value
        if !value { report() }
    }

    /// One body evaluation of `name`.
    static func count(_ name: String) {
        shared.bump(name)
    }

    private func bump(_ name: String) {
        counts[name, default: 0] += 1
        if scrolling { scrollCounts[name, default: 0] += 1 }
    }

    private func startLink() {
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        let expected = max(link.targetTimestamp - link.timestamp, 1.0 / 120)
        defer { lastTimestamp = now }
        guard lastTimestamp > 0, scrolling else { return }
        let interval = now - lastTimestamp
        // A gap longer than a second is the app suspended, not a hitch.
        guard interval < 1 else { return }
        frames += 1
        scrollTime += interval
        longest = max(longest, interval)
        let late = interval - expected
        if late > expected * 0.5 {
            hitchFrames += 1
            hitchTime += late
            dropped += max(Int((interval / expected).rounded()) - 1, 1)
        }
    }

    private func report() {
        guard scrollTime > 0 else { return }
        let ratio = hitchTime * 1000 / scrollTime
        let bodies = scrollCounts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        let perFrame = scrollCounts.sorted { $0.key < $1.key }
            .map { "\($0.key)/f=\(String(format: "%.2f", Double($0.value) / Double(max(frames, 1))))" }
            .joined(separator: " ")
        log.notice("PERF session=\(self.session) scroll_s=\(String(format: "%.2f", self.scrollTime), privacy: .public) frames=\(self.frames) hitch_frames=\(self.hitchFrames) dropped=\(self.dropped) hitch_ms=\(String(format: "%.1f", self.hitchTime * 1000), privacy: .public) hitch_ratio_ms_per_s=\(String(format: "%.2f", ratio), privacy: .public) longest_ms=\(String(format: "%.1f", self.longest * 1000), privacy: .public) \(bodies, privacy: .public) \(perFrame, privacy: .public)")
    }
}
#endif
