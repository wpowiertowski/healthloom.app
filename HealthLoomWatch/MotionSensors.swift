// MotionSensors.swift
//
// The two run figures HealthKit has no live reading for: cadence, from the
// pedometer, and altitude, from the barometer. On a watch or simulator
// without them the figures stay dashes.

import CoreMotion
import Foundation
import os
import WorkoutCore

final class MotionSensors {
    nonisolated private static let log = Logger(subsystem: "app.healthloom", category: "watch-workout")

    private let pedometer = CMPedometer()
    private let altimeter = CMAltimeter()
    private let queue = OperationQueue()
    private let continuation: AsyncStream<WorkoutEvent>.Continuation

    init(continuation: AsyncStream<WorkoutEvent>.Continuation) {
        self.continuation = continuation
    }

    /// Asks for motion access if the wearer hasn't been asked, and gives them
    /// time to answer. There is no request call: the first query asks.
    static func requestAccess() async {
        guard CMPedometer.isCadenceAvailable(), CMPedometer.authorizationStatus() == .notDetermined else { return }
        let pedometer = CMPedometer()
        pedometer.queryPedometerData(from: .now, to: .now, withHandler: ignore())
        await wait(upTo: permissionLimit) { CMPedometer.authorizationStatus() != .notDetermined }
        // Gone before the answer, it might take the question with it.
        withExtendedLifetime(pedometer) {}
    }

    func start(at date: Date) {
        if CMPedometer.isCadenceAvailable() {
            pedometer.startUpdates(from: date, withHandler: Self.cadenceHandler(continuation))
        }
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: queue, withHandler: Self.altitudeHandler(continuation))
        }
    }

    func stop() {
        pedometer.stopUpdates()
        altimeter.stopRelativeAltitudeUpdates()
    }

    // Built in nonisolated functions: Core Motion calls them on its own
    // queue, and a closure written in a main-actor method would trap there.

    nonisolated private static func ignore() -> CMPedometerHandler { { _, _ in } }

    nonisolated private static func cadenceHandler(
        _ continuation: AsyncStream<WorkoutEvent>.Continuation
    ) -> CMPedometerHandler {
        { data, error in
            if let error { log.error("pedometer: \(error, privacy: .private)") }
            guard let stepsPerSecond = data?.currentCadence?.doubleValue else { return }
            // Steps per minute, as the coach reports it.
            continuation.yield(.reading(.cadence(stepsPerSecond * 60), at: .now))
        }
    }

    nonisolated private static func altitudeHandler(
        _ continuation: AsyncStream<WorkoutEvent>.Continuation
    ) -> CMAltitudeHandler {
        { data, error in
            if let error { log.error("altimeter: \(error, privacy: .private)") }
            guard let altitude = data?.relativeAltitude.doubleValue else { return }
            continuation.yield(.reading(.altitude(altitude), at: .now))
        }
    }
}
