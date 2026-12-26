// WatchPermissions.swift
//
// WP-169: the watch app's questions -- Apple Health, location, motion -- all
// asked when it first opens, so none of them holds up a workout. The system
// keeps each answer, for good or until it's changed in Settings, and nothing
// here asks about one that's answered. Starting a workout asks again only
// what still has no answer.

import CoreLocation
import Foundation
import HealthKit
import os

enum WatchPermissions {
    private static let log = Logger(subsystem: "app.healthloom", category: "watch-workout")
    private static let hasAskedKey = "com.healthloom.watch.hasAskedForSensors"
    private static var hasAskedThisLaunch = false

    static func askAtFirstLaunch(defaults: UserDefaults = .standard) async {
        // Once per launch: a question takes the app off screen, its answer
        // brings it back, and one closed without an answer stays closed.
        guard !hasAskedThisLaunch else { return }
        hasAskedThisLaunch = true
        // By HealthKit's own word at each launch, not once: a later version
        // may record something new. Nothing is asked on a guess.
        let store = HKHealthStore()
        let status = try? await store.statusForAuthorizationRequest(
            toShare: WatchHealthRequest.share, read: WatchHealthRequest.read
        )
        if status == .shouldRequest { try? await askHealth(store) }
        // Once ever: "Allow Once" leaves location unanswered again, and must
        // not bring the question back at every launch, only at a workout.
        guard !defaults.bool(forKey: hasAskedKey) else { return }
        await askLocation(CLLocationManager())
        await MotionSensors.requestAccess()
        // Last, so closing the app halfway doesn't lose the rest.
        defaults.set(true, forKey: hasAskedKey)
    }

    /// No question if every type has been answered, on either device.
    static func askHealth(_ store: HKHealthStore) async throws {
        do {
            try await store.requestAuthorization(toShare: WatchHealthRequest.share, read: WatchHealthRequest.read)
        } catch {
            log.error("authorization request failed: \(error, privacy: .private)")
            throw error
        }
    }

    /// Asks if the wearer hasn't answered, and gives them time to.
    static func askLocation(_ manager: CLLocationManager) async {
        guard manager.authorizationStatus == .notDetermined else { return }
        manager.requestWhenInUseAuthorization()
        await wait(upTo: permissionLimit) { manager.authorizationStatus != .notDetermined }
    }
}
