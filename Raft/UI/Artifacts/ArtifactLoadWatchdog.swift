import Foundation
import UIKit

/// Background-aware 15-second load watchdog for the embedded Artifact WebView.
/// Pauses elapsed-time accumulation while the app is resigned/backgrounded and resumes
/// with the remaining budget when the app becomes active again.
@MainActor
final class ArtifactLoadWatchdog {
    let timeout: TimeInterval

    private(set) var accumulatedForeground: TimeInterval = 0
    private(set) var foregroundStartedAt: Date?
    private(set) var isRunning: Bool = false
    private(set) var isBackgrounded: Bool = false

    private let notificationCenter: NotificationCenter
    private let now: () -> Date
    private var onTimeout: (@MainActor () -> Void)?

    nonisolated(unsafe) private var timerTask: Task<Void, Never>?
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    init(
        timeout: TimeInterval = 15.0,
        notificationCenter: NotificationCenter = .default,
        now: @escaping () -> Date = Date.init
    ) {
        self.timeout = max(0, timeout)
        self.notificationCenter = notificationCenter
        self.now = now
        installLifecycleObservers()
    }

    deinit {
        timerTask?.cancel()
        for observer in observers {
            notificationCenter.removeObserver(observer)
        }
    }

    /// Starts (or restarts) the watchdog countdown.
    func start(
        initiallyBackgrounded: Bool? = nil,
        onTimeout: @escaping @MainActor () -> Void
    ) {
        cancel()

        self.onTimeout = onTimeout
        self.accumulatedForeground = 0
        self.isRunning = true

        let backgrounded = initiallyBackgrounded ?? (UIApplication.shared.applicationState == .background)
        self.isBackgrounded = backgrounded

        if backgrounded {
            self.foregroundStartedAt = nil
        } else {
            let currentNow = now()
            self.foregroundStartedAt = currentNow
            scheduleTimer(for: remainingTime(now: currentNow))
        }
    }

    /// Marks the load as succeeded and stops the watchdog.
    func succeed() {
        stopAndReset()
    }

    /// Cancels the watchdog without firing the timeout handler.
    func cancel() {
        stopAndReset()
    }

    /// Pure calculation of remaining foreground time before timeout at `now`.
    func remainingTime(now: Date = Date()) -> TimeInterval {
        var elapsed = accumulatedForeground
        if let started = foregroundStartedAt, !isBackgrounded {
            elapsed += max(0, now.timeIntervalSince(started))
        }
        return max(0, timeout - elapsed)
    }

    /// Pauses foreground accumulation (called on `willResignActive` / `didEnterBackground`).
    func pauseForBackground(now currentNow: Date? = nil) {
        guard isRunning, !isBackgrounded else { return }
        let timestamp = currentNow ?? now()
        if let started = foregroundStartedAt {
            accumulatedForeground += max(0, timestamp.timeIntervalSince(started))
        }
        foregroundStartedAt = nil
        isBackgrounded = true
        timerTask?.cancel()
        timerTask = nil
    }

    /// Resumes foreground accumulation (called on `willEnterForeground` / `didBecomeActive`).
    func resumeFromBackground(now currentNow: Date? = nil) {
        guard isRunning, isBackgrounded else { return }
        let timestamp = currentNow ?? now()
        isBackgrounded = false

        let remaining = remainingTime(now: timestamp)
        if remaining <= 0 {
            fireTimeout()
            return
        }

        foregroundStartedAt = timestamp
        scheduleTimer(for: remaining)
    }

    // MARK: - Private

    private func installLifecycleObservers() {
        let pauseNames: [Notification.Name] = [
            UIApplication.willResignActiveNotification,
            UIApplication.didEnterBackgroundNotification,
        ]
        for name in pauseNames {
            let token = notificationCenter.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.pauseForBackground()
                }
            }
            observers.append(token)
        }

        let resumeNames: [Notification.Name] = [
            UIApplication.willEnterForegroundNotification,
            UIApplication.didBecomeActiveNotification,
        ]
        for name in resumeNames {
            let token = notificationCenter.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.resumeFromBackground()
                }
            }
            observers.append(token)
        }
    }

    private func scheduleTimer(for duration: TimeInterval) {
        timerTask?.cancel()
        timerTask = Task { @MainActor [weak self] in
            if duration > 0 {
                try? await Task.sleep(for: .seconds(duration))
            }
            guard !Task.isCancelled, let self else { return }
            self.fireTimeout()
        }
    }

    private func fireTimeout() {
        guard isRunning, !isBackgrounded else { return }
        let handler = onTimeout
        stopAndReset()
        handler?()
    }

    private func stopAndReset() {
        timerTask?.cancel()
        timerTask = nil
        isRunning = false
        isBackgrounded = false
        foregroundStartedAt = nil
        accumulatedForeground = 0
        onTimeout = nil
    }
}
