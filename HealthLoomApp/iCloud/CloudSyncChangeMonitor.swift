// CloudSyncChangeMonitor.swift
//
// WP-49 (architecture.md D17): tells `CloudSyncEngine` when app-owned data
// changed locally, so a change reaches iCloud within seconds instead of at
// the next foreground sync. Structural rather than per-caller: it watches
// where the synced data lives -- `UserDefaults` (sync settings, insight
// preferences) -- so a new toggle or a new writer is covered without
// remembering to call anything. (WP-91: chat saves no longer count; coach
// turns don't sync.)
//
// Thin adapter over one notification; the decisions (did the synced
// fields really change? is a sync already running? debounce) live in the
// engine and are tested there. Never installed under `-UITest*`
// (HealthLoomApp), the same rule the launch sync follows, so UI tests
// never touch CloudKit.

import Foundation

@MainActor
final class CloudSyncChangeMonitor {
    private let engine: CloudSyncEngine
    private var observers: [NSObjectProtocol] = []

    init(engine: CloudSyncEngine) {
        self.engine = engine
    }

    /// Idempotent: the app calls it on every activation.
    func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        // Fires for every defaults write in the process, the engine's own
        // watermarks included; the engine compares the synced fields
        // before requesting anything.
        // Deferred to its own main-actor turn (WP-69), never run inside the
        // code that wrote the default: a write during a SwiftUI render
        // (TodayView's history init did one) ran this handler mid-render,
        // its reads registered as the rendering view's dependencies, its
        // reload invalidated them, and the render looped until the watchdog
        // killed the app.
        observers.append(center.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.engine.noteLocalPreferencesChange() }
        })
    }
}

/// Runs a waiting change-triggered sync when the app goes to the
/// background, holding background time (`BackgroundTime`) so iOS lets it
/// finish. Thin UIKit adapter; the sync itself is the engine's.
@MainActor
enum CloudSyncBackgroundFlush {
    static func run(_ engine: CloudSyncEngine) {
        // Out of time: the assertion ends; the change stays local and
        // syncs at the next activation.
        let lease = BackgroundTime.system.begin("cloud-sync-flush") {}
        Task {
            await engine.flushPendingSync()
            lease.end()
        }
    }
}
