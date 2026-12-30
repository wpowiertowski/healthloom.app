// JumpSensor.swift
//
// WP-174: feeds the watch's motion to `JumpDetector` during a kite session.
// Without the sensors, or permission for them, no jump is counted.

import CoreMotion
import Foundation
import os
import Synchronization
import WorkoutCore

final class JumpSensor {
    nonisolated private static let log = Logger(subsystem: "app.healthloom", category: "watch-workout")
    /// Readings a second. A recorded session gave the same jumps at 100.
    private static let rate = 50.0

    /// Not `CMBatchedSensorManager`, made for this at 200 a second: it went quiet on an
    /// Ultra 2 and stayed so (2026-12-28).
    private let manager = CMMotionManager()
    private let queue = OperationQueue()
    private let continuation: AsyncStream<WorkoutEvent>.Continuation

    init(continuation: AsyncStream<WorkoutEvent>.Continuation) {
        self.continuation = continuation
        // The detector takes readings in order.
        queue.maxConcurrentOperationCount = 1
    }

    func start() {
        guard manager.isDeviceMotionAvailable else { return }
        manager.deviceMotionUpdateInterval = 1 / Self.rate
        manager.startDeviceMotionUpdates(to: queue, withHandler: Self.handler(continuation))
    }

    func stop() { manager.stopDeviceMotionUpdates() }

    /// Built in a nonisolated function, as in `MotionSensors`: Core Motion
    /// calls it on its own queue.
    nonisolated private static func handler(_ continuation: AsyncStream<WorkoutEvent>.Continuation) -> CMDeviceMotionHandler {
        let detector = MotionJumps()
        return { motion, error in
            if let error { log.error("motion: \(error, privacy: .private)") }
            guard let motion else { return }
            // Its time counts from the watch's start, as `systemUptime` does.
            let clockStart = Date.now - ProcessInfo.processInfo.systemUptime
            for jump in detector.add(motion) {
                continuation.yield(.reading(.jump(DatedJump(jump, clockStart: clockStart)), at: .now))
            }
        }
    }
}

/// The detector, for a handler that has to be Sendable.
nonisolated private final class MotionJumps: Sendable {
    private let detector = Mutex(JumpDetector())

    func add(_ motion: CMDeviceMotion) -> [JumpCandidate] {
        // Core Motion gives accelerations the way gravity's is given, as what
        // pulls: lifted, the watch reads more of gravity's direction. So the
        // part along gravity is the acceleration upwards.
        let (user, gravity) = (motion.userAcceleration, motion.gravity)
        let upward = (user.x * gravity.x + user.y * gravity.y + user.z * gravity.z) * 9.81
        return detector.withLock { $0.add(at: motion.timestamp, upward: upward) }
    }
}
