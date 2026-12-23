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
    @State private var model: WorkoutModel
    private let phone: PhoneLink

    init() {
        // The region's units and no goals, until the iPhone has said.
        let model = WorkoutModel(
            settings: WatchSettings(units: .regionDefault(for: .autoupdatingCurrent), goals: nil)
        ) {
            HealthKitWorkoutRecorder()
        }
        _model = State(initialValue: model)
        phone = PhoneLink { model.receive($0) }
        phone.start()
    }

    var body: some Scene {
        WindowGroup {
            WorkoutRootView(model: model)
        }
    }
}
