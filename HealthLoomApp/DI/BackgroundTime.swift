// BackgroundTime.swift
//
// WP-71: the UIKit background-task assertion, one adapter for its two
// users -- the iCloud flush when the app backgrounds, and a Sync Now run
// the user leaves mid-way (without it, the types in flight were cut off
// and waited for the next sync). Thin: iOS decides how long the time
// lasts; callers pass what to stop when it runs out.
//
// WP-89: a lease can also report progress. UIKit's assertion has nowhere to
// show it; Sync Now's lease (`continuedSync`, ContinuedSyncTask.swift)
// hands it to the system's continued-processing banner.

import UIKit

/// How far a run under a lease has come, for whatever the system shows
/// while the app is in the background.
struct BackgroundProgress: Equatable, Sendable {
    /// `0 ... 1`.
    let fraction: Double
    /// One line naming what is running now.
    let detail: String
}

/// A held stretch of background time. `end` is safe to call more than once.
struct BackgroundLease: Sendable {
    let end: @MainActor @Sendable () -> Void
    var report: @MainActor @Sendable (BackgroundProgress) -> Void = { _ in }
}

/// Asks iOS to keep the app running for a while after it leaves the
/// screen. `begin` returns the lease; `expired` runs if time runs out
/// first, and the lease is ended right after it.
struct BackgroundTime {
    let begin: @MainActor (_ name: String, _ expired: @escaping @MainActor @Sendable () -> Void) -> BackgroundLease

    /// UIKit's assertion: about half a minute once the app leaves the
    /// screen. Reports go nowhere.
    static let system = BackgroundTime { name, expired in
        let token = BackgroundTaskToken()
        token.id = UIApplication.shared.beginBackgroundTask(withName: name) {
            MainActor.assumeIsolated {
                expired()
                token.end()
            }
        }
        return BackgroundLease(end: { token.end() })
    }

    /// Sync Now's lease (WP-89): iOS's continued-processing task, which
    /// keeps a user-started run going in the background for as long as it
    /// makes progress, and shows that progress. `system` covers the moment
    /// before iOS hands the task over, and the whole run if it won't.
    static let continuedSync = BackgroundTime { name, expired in
        ContinuedSyncTask.begin(name: name, expired: expired)
    }
}

/// Holds the assertion's identifier so both the expiration handler and
/// the completion can end it exactly once.
@MainActor
private final class BackgroundTaskToken {
    var id: UIBackgroundTaskIdentifier = .invalid

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
