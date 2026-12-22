// HealthKitWorkoutRecorder.swift
//
// The live `WorkoutRecorder`: one `HKWorkoutSession` and its live builder.
// Thin on purpose -- every decision about what a report means is
// `WorkoutModel`'s, which WorkoutCore tests without HealthKit.

import Foundation
import HealthKit
import os
import WorkoutCore

final class HealthKitWorkoutRecorder: WorkoutRecorder {
    private struct Recording {
        let sport: WorkoutSport
        let session: HKWorkoutSession
        let builder: HKLiveWorkoutBuilder
    }

    private static let log = Logger(subsystem: "app.healthloom", category: "watch-workout")
    /// The live builder saves the watch's own readings with the workout, so
    /// the workout is the only type HealthLoom writes.
    private static let shareTypes: Set<HKSampleType> = [.workoutType()]
    /// Distance isn't shown yet (WP-157). It is asked for so that a run is
    /// saved with it; whether the live builder needs that is to be confirmed
    /// on a watch (test-plan.md §7).
    private static let readTypes: Set<HKObjectType> = [
        HKQuantityType(.heartRate),
        HKQuantityType(.activeEnergyBurned),
        HKQuantityType(.distanceWalkingRunning),
    ]

    private let store = HKHealthStore()
    private let events: AsyncStream<WorkoutEvent>
    private let relay: WorkoutEventRelay
    private var recording: Recording?

    init() {
        let (events, continuation) = AsyncStream.makeStream(of: WorkoutEvent.self)
        self.events = events
        relay = WorkoutEventRelay(continuation: continuation)
    }

    func start(_ sport: WorkoutSport) async throws(WorkoutFailure) -> AsyncStream<WorkoutEvent> {
        do {
            try await store.requestAuthorization(toShare: Self.shareTypes, read: Self.readTypes)
        } catch {
            Self.log.error("authorization request failed: \(error, privacy: .private)")
            throw .couldNotStart
        }
        guard store.authorizationStatus(for: .workoutType()) == .sharingAuthorized else {
            throw .healthAccessDenied
        }

        let configuration = sport.configuration
        let session: HKWorkoutSession
        do {
            session = try HKWorkoutSession(healthStore: store, configuration: configuration)
        } catch {
            Self.log.error("no workout session: \(error, privacy: .private)")
            throw .couldNotStart
        }
        let builder = session.associatedWorkoutBuilder()
        builder.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: configuration)
        session.delegate = relay
        builder.delegate = relay

        let start = Date.now
        session.startActivity(with: start)
        do {
            try await builder.beginCollection(at: start)
        } catch {
            Self.log.error("collection didn't begin: \(error, privacy: .private)")
            Self.discard(session, builder)
            throw .couldNotStart
        }
        recording = Recording(sport: sport, session: session, builder: builder)
        return events
    }

    func pause() { recording?.session.pause() }
    func resume() { recording?.session.resume() }
    func stop() { recording?.session.stopActivity(with: .now) }

    func discard() {
        guard let recording else { return }
        self.recording = nil
        Self.discard(recording.session, recording.builder)
    }

    private static func discard(_ session: HKWorkoutSession, _ builder: HKLiveWorkoutBuilder) {
        session.end()
        builder.discardWorkout()
    }

    func save(endedAt end: Date) async throws(WorkoutFailure) -> WorkoutSummary {
        guard let recording else { throw .notSaved }
        self.recording = nil
        // Last, and on failure too: until the session ends the watch keeps
        // its sensors on, and no other workout can start.
        defer { recording.session.end() }
        let builder = recording.builder
        do {
            try await builder.endCollection(at: end)
            try await builder.finishWorkout()
        } catch {
            Self.log.error("workout not saved: \(error, privacy: .private)")
            throw .notSaved
        }
        return WorkoutSummary(
            sport: recording.sport,
            duration: builder.elapsedTime(at: end),
            averageHeartRate: builder.statistics(for: HKQuantityType(.heartRate))?
                .averageQuantity()?.doubleValue(for: .beatsPerMinute),
            activeEnergy: builder.statistics(for: HKQuantityType(.activeEnergyBurned))?
                .sumQuantity()?.doubleValue(for: .kilocalorie())
        )
    }
}

/// HealthKit's callbacks, which arrive off the main actor, as stream events.
nonisolated private final class WorkoutEventRelay: NSObject, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate, Sendable {
    private let continuation: AsyncStream<WorkoutEvent>.Continuation
    private static let log = Logger(subsystem: "app.healthloom", category: "watch-workout")

    init(continuation: AsyncStream<WorkoutEvent>.Continuation) {
        self.continuation = continuation
    }

    func workoutSession(
        _ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
        from fromState: HKWorkoutSessionState, date: Date
    ) {
        switch toState {
        case .running: continuation.yield(.running(at: date))
        case .paused: continuation.yield(.paused(at: date))
        // `.ended` without `.stopped`: the system ended it.
        case .stopped, .ended:
            continuation.yield(.stopped(at: date))
            continuation.finish()
        case .notStarted, .prepared: break
        @unknown default: break
        }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: any Error) {
        // Only logged. HealthKit calls this before the state change an error
        // causes, and that report carries when the workout really ended --
        // which can be long before a suspended app hears of it.
        Self.log.error("workout session failed: \(error, privacy: .private)")
        // A session refused before it ran may never change state, which
        // would leave the app on "Starting": end the reports here.
        if workoutSession.startDate == nil { continuation.finish() }
    }

    func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        let heartRate = HKQuantityType(.heartRate)
        if collectedTypes.contains(heartRate),
           let latest = workoutBuilder.statistics(for: heartRate)?.mostRecentQuantity() {
            continuation.yield(.heartRate(latest.doubleValue(for: .beatsPerMinute)))
        }
        let energy = HKQuantityType(.activeEnergyBurned)
        if collectedTypes.contains(energy),
           let total = workoutBuilder.statistics(for: energy)?.sumQuantity() {
            continuation.yield(.activeEnergy(total.doubleValue(for: .kilocalorie())))
        }
    }

    func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}
}

private extension WorkoutSport {
    var configuration: HKWorkoutConfiguration {
        let configuration = HKWorkoutConfiguration()
        switch self {
        case .running:
            configuration.activityType = .running
            configuration.locationType = .outdoor
        case .strength:
            configuration.activityType = .traditionalStrengthTraining
            configuration.locationType = .indoor
        }
        return configuration
    }
}

nonisolated private extension HKUnit {
    static var beatsPerMinute: HKUnit { .count().unitDivided(by: .minute()) }
}
