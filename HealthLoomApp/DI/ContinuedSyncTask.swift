// ContinuedSyncTask.swift
//
// WP-89: Sync Now under iOS's continued-processing task
// (`BGContinuedProcessingTask`, iOS 26). UIKit's background assertion gave
// a run about half a minute after the user left the app; a first heart-rate
// sync runs for minutes, so switching apps cut it off. A continued task is
// for exactly this -- work the user started that should finish -- and
// keeps the app running in the background for as long as the run reports
// progress, shown in a system banner the user can also stop it from.
//
// Thin adapter, no unit-test seam: `BGTaskScheduler` can't be driven in a
// test host (the simulator refuses every submission). `ForegroundSync`
// sees only `BackgroundTime`/`BackgroundLease`, which its tests record.
//
// Lifecycle of one lease:
// 1. UIKit's assertion starts at once (the bridge): the task arrives a
//    moment after submission, and not at all if iOS refuses it (the app
//    isn't in the foreground, the system is under load -- `.fail`, so a
//    refused run isn't queued to start minutes later). Refused, the run
//    keeps the pre-WP-89 behaviour.
// 2. A unique identifier under `identifierPrefix` (Info.plist lists the
//    wildcard) is registered -- continued tasks are exempt from the
//    register-at-launch rule, and one identifier can be registered only
//    once -- and the request submitted.
// 3. The task arrives: progress moves to it and the bridge ends, so only
//    the task's expiry (iOS, or the user stopping it in the banner) can
//    cancel the run. If the run already ended, the task completes at once.
// 4. `end` completes the task (or ends the bridge).

import BackgroundTasks
import os

@MainActor
final class ContinuedSyncTask {
    /// Matches project.yml's `BGTaskSchedulerPermittedIdentifiers` entry
    /// `app.healthloom.sync-now.*`; it must start with the bundle ID.
    nonisolated static let identifierPrefix = "app.healthloom.sync-now"
    static let title = "Syncing Google Health"
    static let startingSubtitle = "Starting…"
    /// The task's progress units: fine enough that every committed span
    /// moves the count (WP-89 review F4) -- at 100, a span of a first
    /// heart-rate sync was under one unit, and a run that doesn't visibly
    /// progress risks iOS expiring it as stalled.
    static let progressUnits: Int64 = 10_000

    nonisolated private static let logger = Logger(subsystem: "app.healthloom", category: "ContinuedSync")

    private let expired: @MainActor @Sendable () -> Void
    private var bridge: BackgroundLease?
    private var task: BGContinuedProcessingTask?
    private var latest: BackgroundProgress?
    private var ended = false

    private init(expired: @escaping @MainActor @Sendable () -> Void) {
        self.expired = expired
    }

    /// `BackgroundTime.continuedSync`'s body.
    static func begin(name: String, expired: @escaping @MainActor @Sendable () -> Void) -> BackgroundLease {
        let lease = ContinuedSyncTask(expired: expired)
        lease.start(name: name)
        return BackgroundLease(end: { lease.end() }, report: { lease.report($0) })
    }

    private func start(name: String) {
        bridge = BackgroundTime.system.begin(name) { [weak self] in
            // The bridge ran out before iOS handed over a task (or iOS
            // refused it): the run must stop, as before WP-89.
            guard let self, self.task == nil else { return }
            self.bridge = nil
            self.expired()
        }
        let identifier = "\(Self.identifierPrefix).\(UUID().uuidString)"
        guard Self.register(identifier, for: self) else {
            Self.logger.error("Continued sync identifier not permitted; using UIKit time only")
            return
        }
        let request = BGContinuedProcessingTaskRequest(
            identifier: identifier, title: Self.title, subtitle: Self.startingSubtitle
        )
        request.strategy = .fail
        Task {
            do {
                try await BGTaskScheduler.shared.submitTaskRequest(request)
            } catch {
                // A scheduling error code only -- no health data or tokens.
                Self.logger.notice("Continued sync refused: \(String(describing: error), privacy: .public); using UIKit time only")
            }
        }
    }

    /// Registers the handler on the main queue, so it can take the lease
    /// over on the main actor directly. Written in a `nonisolated` function
    /// so the closure has no ambient isolation to inherit (see
    /// `HealthLoomBackgroundSync.registerLaunchHandler`).
    nonisolated private static func register(_ identifier: String, for lease: ContinuedSyncTask) -> Bool {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            guard let continued = task as? BGContinuedProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let box = ContinuedTaskBox(task: continued)
            MainActor.assumeIsolated {
                lease.attach(box.task)
            }
        }
    }

    private func attach(_ task: BGContinuedProcessingTask) {
        guard !ended else {
            task.setTaskCompleted(success: true)
            return
        }
        self.task = task
        task.progress.totalUnitCount = Self.progressUnits
        task.expirationHandler = Self.expirationHandler(for: self)
        if let latest { apply(latest, to: task) }
        bridge?.end()
        bridge = nil
    }

    /// The task's expiration handler, formed outside the main actor (review
    /// F9): iOS may call it on any queue, and a closure formed in a
    /// main-actor method would inherit that isolation -- the same reason
    /// `register` is `nonisolated`. It only hops to the main actor.
    nonisolated private static func expirationHandler(for lease: ContinuedSyncTask) -> @Sendable () -> Void {
        { [weak lease] in
            Task { @MainActor in lease?.taskExpired() }
        }
    }

    /// iOS took the time back, or the user stopped the run in the banner.
    private func taskExpired() {
        guard let task else { return }
        self.task = nil
        expired()
        task.setTaskCompleted(success: false)
    }

    private func report(_ progress: BackgroundProgress) {
        latest = progress
        if let task { apply(progress, to: task) }
    }

    private func apply(_ progress: BackgroundProgress, to task: BGContinuedProcessingTask) {
        let fraction = min(max(progress.fraction, 0), 1)
        task.progress.completedUnitCount = Int64((fraction * Double(Self.progressUnits)).rounded(.down))
        task.updateTitle(Self.title, subtitle: progress.detail)
    }

    private func end() {
        guard !ended else { return }
        ended = true
        bridge?.end()
        bridge = nil
        task?.setTaskCompleted(success: true)
        task = nil
    }
}

/// `BGTask` predates Swift concurrency and isn't `Sendable`, but the
/// scheduler hands each launch handler sole ownership of its task -- the
/// contract `BackgroundTaskBox` (HealthLoomApp.swift) documents. The box
/// carries it from the main-queue handler onto the main actor.
nonisolated private struct ContinuedTaskBox: @unchecked Sendable {
    let task: BGContinuedProcessingTask
}
