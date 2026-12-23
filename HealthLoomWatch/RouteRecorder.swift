// RouteRecorder.swift
//
// WP-161: a run's route, from the watch's GPS. A route is an extra, so
// nothing about it may cost or hold up the run: with no permission, no signal
// or a failure, the run is recorded without one.
//
// That is why it has a route builder of its own, finished once the workout is
// saved, and not the workout builder's (`seriesBuilder(for:)`), which HealthKit
// suggests: when that one fails, the workout builder refuses to save the
// workout as well (seen on watchOS 27.2, progress.md WP-161).

import CoreLocation
import HealthKit
import os
import Synchronization
import WorkoutCore

final class RouteRecorder: NSObject, CLLocationManagerDelegate {
    private static let log = Logger(subsystem: "app.healthloom", category: "watch-workout")
    /// How long saving waits for the route, once the workout is saved.
    private static let saveLimit: Duration = .seconds(5)

    private let manager = CLLocationManager()
    private let periods: SharedRunningPeriods
    private var builder: HKWorkoutRouteBuilder?
    /// The last batch on its way to HealthKit; each waits for the one before.
    private var insertion: Task<Void, Never>?
    private var gps = GPS.waiting

    private enum GPS {
        /// Not started: a yes to the location question still can.
        case waiting
        case on
        /// Over for this run, whatever the permission does.
        case finished
    }

    init(periods: SharedRunningPeriods) {
        self.periods = periods
        super.init()
        manager.delegate = self
        manager.activityType = .fitness
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    /// Asks for location if the wearer hasn't been asked, and gives them time
    /// to answer. A later yes still starts the route.
    func requestAccess() async {
        guard manager.authorizationStatus == .notDetermined else { return }
        manager.requestWhenInUseAuthorization()
        await wait(upTo: permissionLimit) { manager.authorizationStatus != .notDetermined }
    }

    func start(store: HKHealthStore) {
        builder = HKWorkoutRouteBuilder(healthStore: store, device: .local())
        if hasAccess { takeFixes() }
    }

    /// Stops the GPS; what was taken can still be saved.
    func stop() {
        gps = .finished
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
    }

    /// Adds the route to the saved workout.
    func save(with workout: HKWorkout) async {
        stop()
        guard let builder, insertion != nil else { return } // not one fix
        self.builder = nil
        var isDone = false
        Task { [insertion] in
            await insertion?.value
            do {
                try await builder.finishRoute(with: workout, metadata: nil)
            } catch {
                Self.log.error("route not saved: \(error, privacy: .private)")
            }
            isDone = true
        }
        if await !wait(upTo: Self.saveLimit, until: { isDone }) {
            Self.log.error("the route is taking long to save")
        }
    }

    func discard() {
        stop()
        builder?.discard()
        builder = nil
    }

    private var hasAccess: Bool {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways: true
        case .notDetermined, .denied, .restricted: false
        @unknown default: false
        }
    }

    private func takeFixes() {
        // Without it the fixes may stop when the wrist goes down. Needs the
        // `location` background mode in Info.plist: Core Location ends an
        // app that sets this without it.
        manager.allowsBackgroundLocationUpdates = true
        manager.startUpdatingLocation()
        gps = .on
    }

    // MARK: - CLLocationManagerDelegate (on the main thread, where the manager was made)

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if builder != nil, gps == .waiting, hasAccess { takeFixes() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // Also after the GPS is off, until the route is saved: a suspended
        // app can hear of the end before the fixes that led up to it. Their
        // own time decides.
        guard let builder else { return }
        let running = periods.value
        let fixes = locations.filter {
            RoutePoint(date: $0.timestamp, horizontalAccuracy: $0.horizontalAccuracy).belongs(to: running)
        }
        guard !fixes.isEmpty else { return }
        insertion = Task { [previous = insertion] in
            await previous?.value
            do {
                try await builder.insertRouteData(fixes)
            } catch {
                // HealthKit takes nothing more after an error, so the GPS
                // has no more to do. What was added is still saved.
                Self.log.error("route data not added: \(error, privacy: .private)")
                stop()
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        // Often "no position yet"; updates go on.
        Self.log.error("location: \(error, privacy: .private)")
    }
}

/// The session's running periods, written on HealthKit's queue as they are
/// reported and read on the main actor as fixes arrive.
nonisolated final class SharedRunningPeriods: Sendable {
    private let periods = Mutex(RunningPeriods())

    var value: RunningPeriods { periods.withLock { $0 } }
    func run(from date: Date) { periods.withLock { $0.run(from: date) } }
    func stop(at date: Date) { periods.withLock { $0.stop(at: date) } }
}
