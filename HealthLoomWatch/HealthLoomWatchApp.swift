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
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // The region's units and no goals, until the iPhone has said.
        let model = WorkoutModel(
            settings: WatchSettings(units: .regionDefault(for: .autoupdatingCurrent), goals: nil)
        ) {
            HealthKitWorkoutRecorder()
        }
        _model = State(initialValue: model)
        phone = PhoneLink { model.receive($0) }
        // Before a workout can start a recording of its own.
        MotionTraceFolder.finishInterrupted()
        phone.start()
    }

    var body: some Scene {
        WindowGroup {
            WorkoutRootView(model: model)
                // Not before it's on screen: the iPhone's settings can wake
                // the app in the background, where no question can be seen.
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active { Task { await WatchPermissions.askAtFirstLaunch() } }
                }
        }
    }
}
