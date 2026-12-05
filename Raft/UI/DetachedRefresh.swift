import Foundation

/// Pull to refresh: runs `operation` in a task of its own and waits for it.
///
/// SwiftUI cancels a `.refreshable` action's task when the view's body runs again and hands the
/// scroll view a new action (`PlatformRefreshControlProxy`). A reload usually makes the body run
/// again itself (it writes a loading phase, or a first step finishes before the next starts), so
/// a reload run in the pull's own task was cancelled within milliseconds (`-999`), the store took
/// it as a quiet cancellation and nothing reloaded. Run here, cancelling the pull does not reach
/// the reload; the spinner stays until it finishes.
@MainActor
func detachedRefresh(_ operation: @escaping @MainActor () async -> Void) async {
    await Task { await operation() }.value
}
