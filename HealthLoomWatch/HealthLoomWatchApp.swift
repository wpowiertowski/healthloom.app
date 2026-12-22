// HealthLoomWatchApp.swift
//
// WP-155 (architecture.md D19): the Apple Watch companion. It records a
// workout into Apple Health, where the iPhone app reads it like any other
// Apple Watch workout. Its logic is WorkoutCore's `WorkoutModel`; this
// target holds the screens and the adapters: HealthKit, GPS, motion sensors.

import CoreModel
import SwiftUI
import WorkoutCore

@main
struct HealthLoomWatchApp: App {
    /// The region's units: the ones chosen on the iPhone don't reach the
    /// watch until WP-156 brings its connection to the phone.
    @State private var model = WorkoutModel(units: .regionDefault(for: .autoupdatingCurrent)) {
        HealthKitWorkoutRecorder()
    }

    var body: some Scene {
        WindowGroup {
            WorkoutRootView(model: model)
        }
    }
}
