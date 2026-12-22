// HealthLoomWatchApp.swift
//
// WP-155 (architecture.md D19): the Apple Watch companion. It records a
// workout into Apple Health, where the iPhone app reads it like any other
// Apple Watch workout. Its logic is WorkoutCore's `WorkoutModel`; this
// target holds the screens and the HealthKit recorder.

import SwiftUI
import WorkoutCore

@main
struct HealthLoomWatchApp: App {
    @State private var model = WorkoutModel { HealthKitWorkoutRecorder() }

    var body: some Scene {
        WindowGroup {
            WorkoutRootView(model: model)
        }
    }
}
