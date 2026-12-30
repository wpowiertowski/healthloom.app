// HealthKitWorkoutRecorder.swift
//
// The live `WorkoutRecorder`: one `HKWorkoutSession` and its live builder.
// Thin on purpose -- every decision about what a report means is
// `WorkoutModel`'s, which WorkoutCore tests without HealthKit.

import CoreModel
import Foundation
import HealthKit
import os
import WorkoutCore

final class HealthKitWorkoutRecorder: WorkoutRecorder {
    private struct Recording {
        let plan: WorkoutPlan
        let session: HKWorkoutSession
        let builder: HKLiveWorkoutBuilder
    }

    private static let log = Logger(subsystem: "app.healthloom", category: "watch-workout")

    private let store = HKHealthStore()
    private let events: AsyncStream<WorkoutEvent>
    private let relay: WorkoutEventRelay
    private let motion: MotionSensors
    private let jumps: JumpSensor
    private let route: RouteRecorder
    private var recording: Recording?

    init() {
        let (events, continuation) = AsyncStream.makeStream(of: WorkoutEvent.self)
        self.events = events
        let periods = SharedRunningPeriods()
        relay = WorkoutEventRelay(continuation: continuation, periods: periods)
        route = RouteRecorder(periods: periods, continuation: continuation)
        motion = MotionSensors(continuation: continuation)
        jumps = JumpSensor(continuation: continuation)
    }

    func start(_ plan: WorkoutPlan, goals: RunGoals?) async throws(WorkoutFailure) -> AsyncStream<WorkoutEvent> {
        // Asked when the app first opened; again only for want of an answer.
        do { try await WatchPermissions.askHealth(store) } catch { throw .couldNotStart }
        guard store.authorizationStatus(for: .workoutType()) == .sharingAuthorized else {
            throw .healthAccessDenied
        }
        // Before the clock starts: on a first run the questions would
        // otherwise cover it, one after the other.
        if plan.usesGPS { await route.requestAccess() }
        if plan.usesMotion { await MotionSensors.requestAccess() }

        let configuration = plan.configuration
        let session: HKWorkoutSession
        do {
            session = try HKWorkoutSession(healthStore: store, configuration: configuration)
        } catch {
            Self.log.error("no workout session: \(error, privacy: .private)")
            throw .couldNotStart
        }
        let builder = session.associatedWorkoutBuilder()
        let dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: configuration)
        if plan == .running {
            // Asked for by name: the header doesn't say which running
            // figures a configuration turns on by default.
            // Only those still off: turning one on again would replace the
            // filter the system set for it.
            for identifier in [HKQuantityTypeIdentifier.runningSpeed, .runningPower, .runningStrideLength] {
                let type = HKQuantityType(identifier)
                guard !dataSource.typesToCollect.contains(type) else { continue }
                dataSource.enableCollection(for: type, predicate: nil)
            }
        }
        builder.dataSource = dataSource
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
        recording = Recording(plan: plan, session: session, builder: builder)
        if plan == .running { motion.start(at: start) }
        if plan == .kiteFoil { jumps.start() }
        if plan.usesGPS { route.start(plan, store: store) }
        if let goals {
            // Not waited for: the run is under way, and its goals are extra.
            Task {
                do {
                    try await builder.addMetadata(goals.workoutMetadata)
                } catch {
                    Self.log.error("goals not saved with the run: \(error, privacy: .private)")
                }
            }
        }
        return events
    }

    func pause() { recording?.session.pause() }
    func resume() { recording?.session.resume() }

    /// The session stays open for the answer to "save or discard"; the
    /// sensors of its own that feed it don't.
    func stop() {
        recording?.session.stopActivity(with: .now)
        motion.stop()
        jumps.stop()
        route.stop()
    }

    func discard() {
        guard let recording else { return }
        self.recording = nil
        motion.stop()
        jumps.stop()
        route.discard()
        Self.discard(recording.session, recording.builder)
    }

    private static func discard(_ session: HKWorkoutSession, _ builder: HKLiveWorkoutBuilder) {
        session.end()
        builder.discardWorkout()
    }

    func save(endedAt end: Date, sets: StrengthSets?, gps: GPSFigures?, jumps: KiteJumps?) async throws(WorkoutFailure) -> WorkoutSummary {
        guard let recording else { throw .notSaved }
        self.recording = nil
        motion.stop()
        self.jumps.stop()
        // Last, and on failure too: until the session ends the watch keeps
        // its sensors on, and no other workout can start.
        defer { recording.session.end() }
        let builder = recording.builder
        route.stop()
        var savedSets: StrengthSets?
        var savedGPS: GPSFigures?
        var savedJumps: KiteJumps?
        do {
            try await builder.endCollection(at: end)
            if let sets {
                // A failure leaves the builder's metadata as it was, and the
                // workout is still worth saving. The summary shows only what
                // was saved.
                do {
                    try await builder.addMetadata(sets.workoutMetadata)
                    savedSets = sets
                } catch {
                    Self.log.error("sets not saved with the workout: \(error, privacy: .private)")
                }
            }
            if let gps {
                do {
                    try await builder.addMetadata(gps.workoutMetadata)
                    savedGPS = gps
                } catch {
                    Self.log.error("distance not saved with the workout: \(error, privacy: .private)")
                }
            }
            if let jumps {
                do {
                    try await builder.addMetadata(jumps.workoutMetadata)
                    savedJumps = jumps
                } catch {
                    Self.log.error("jumps not saved with the workout: \(error, privacy: .private)")
                }
            }
            if let workout = try await builder.finishWorkout() {
                await route.save(with: workout)
            } else {
                // Saved, but the watch is locked and HealthKit won't hand the
                // workout over, so there is nothing to attach a route to.
                Self.log.error("watch locked: the workout is saved without its route")
                route.discard()
            }
        } catch {
            Self.log.error("workout not saved: \(error, privacy: .private)")
            route.discard()
            throw .notSaved
        }
        let distance: Double?
        var progress: SwimProgress?
        switch recording.plan {
        case .running:
            distance = builder.statistics(for: HKQuantityType(.distanceWalkingRunning))?
                .sumQuantity()?.doubleValue(for: .meter())
        case .strength:
            distance = nil
        case .kiteFoil:
            distance = savedGPS?.distance
        case .poolSwim(let swim):
            // Laps swum before the end: later ones, reported while HealthKit
            // finishes, aren't saved with the workout. The distance and pace
            // are theirs, as they were during the swim.
            let laps = builder.poolLaps.filter { $0.end <= end }
            progress = SwimProgress(swim, walls: laps.map { builder.elapsedTime(at: $0.end) })
            distance = nil
        }
        return WorkoutSummary(
            sport: recording.plan.sport,
            duration: builder.elapsedTime(at: end),
            averageHeartRate: builder.statistics(for: HKQuantityType(.heartRate))?
                .averageQuantity()?.doubleValue(for: .beatsPerMinute),
            activeEnergy: builder.statistics(for: HKQuantityType(.activeEnergyBurned))?
                .sumQuantity()?.doubleValue(for: .kilocalorie()),
            distance: distance,
            sets: savedSets,
            topSpeed: savedGPS?.topSpeed,
            swim: progress,
            jumps: savedJumps
        )
    }
}

/// HealthKit's callbacks, which arrive off the main actor, as stream events.
nonisolated private final class WorkoutEventRelay: NSObject, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate, Sendable {
    private let continuation: AsyncStream<WorkoutEvent>.Continuation
    private let periods: SharedRunningPeriods
    private static let log = Logger(subsystem: "app.healthloom", category: "watch-workout")

    init(continuation: AsyncStream<WorkoutEvent>.Continuation, periods: SharedRunningPeriods) {
        self.continuation = continuation
        self.periods = periods
    }

    func workoutSession(
        _ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
        from fromState: HKWorkoutSessionState, date: Date
    ) {
        switch toState {
        case .running:
            periods.run(from: date)
            continuation.yield(.running(at: date))
        case .paused:
            periods.stop(at: date)
            continuation.yield(.paused(at: date))
        case .stopped:
            periods.stop(at: date)
            continuation.yield(.stopped(at: date))
        case .ended:
            // Without a stop before it, the system ended the workout.
            if fromState != .stopped {
                periods.stop(at: date)
                continuation.yield(.stopped(at: date))
            }
            continuation.finish()
        case .notStarted, .prepared: break
        @unknown default: break
        }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didGenerate event: HKWorkoutEvent) {
        if event.type == .pauseOrResumeRequest { continuation.yield(.pauseOrResumeRequested) }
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
        for case let type as HKQuantityType in collectedTypes {
            guard let statistics = workoutBuilder.statistics(for: type) else { continue }
            let latest = statistics.mostRecentQuantity()
            let total = statistics.sumQuantity()
            switch type {
            case HKQuantityType(.heartRate):
                report(latest, in: .beatsPerMinute) { .heartRate($0) }
                report(statistics.averageQuantity(), in: .beatsPerMinute) { .averageHeartRate($0) }
            case HKQuantityType(.activeEnergyBurned):
                report(total, in: .kilocalorie()) { .activeEnergy($0) }
            case HKQuantityType(.distanceWalkingRunning):
                // Dated by its last sample, which can be seconds old: splits
                // are timed from it.
                report(total, in: .meter(), at: statistics.mostRecentQuantityDateInterval()?.end ?? .now) { .distance($0) }
            case HKQuantityType(.swimmingStrokeCount):
                // Dated the same way: they count towards the lap they were
                // swum in.
                report(total, in: .count(), at: statistics.mostRecentQuantityDateInterval()?.end ?? .now) { .strokes($0) }
            case HKQuantityType(.runningSpeed):
                report(latest, in: .meter().unitDivided(by: .second())) { .speed($0) }
            case HKQuantityType(.runningPower):
                report(latest, in: .watt()) { .power($0) }
            case HKQuantityType(.runningStrideLength):
                report(latest, in: .meter()) { .strideLength($0) }
            default:
                break
            }
        }
    }

    func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didUpdateWorkoutZone zoneUpdate: HKLiveWorkoutZoneUpdate) {
        guard let zone = zoneUpdate.currentZoneDuration?.zone,
              zoneUpdate.zoneGroup?.configuration.quantityType == HKQuantityType(.heartRate)
        else { return }
        // HealthKit counts zones from 0; everyone else, Apple's Workout app
        // included, from 1.
        continuation.yield(.reading(.heartRateZone(zone.index + 1), at: .now))
    }

    private func report(
        _ quantity: HKQuantity?, in unit: HKUnit, at date: Date = .now, as reading: (Double) -> WorkoutReading
    ) {
        guard let quantity else { return }
        continuation.yield(.reading(reading(quantity.doubleValue(for: unit)), at: date))
    }

    func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {
        // The builder hands over every event so far, not the new one.
        let laps = workoutBuilder.poolLaps
        guard let last = laps.last else { return }
        continuation.yield(.reading(.laps(laps), at: last.end))
    }
}

private extension WorkoutPlan {
    var configuration: HKWorkoutConfiguration {
        let configuration = HKWorkoutConfiguration()
        switch self {
        case .running:
            configuration.activityType = .running
            configuration.locationType = .outdoor
        case .strength:
            configuration.activityType = .traditionalStrengthTraining
            configuration.locationType = .indoor
        case .poolSwim(let swim):
            configuration.activityType = .swimming
            configuration.locationType = .indoor
            configuration.swimmingLocationType = .pool
            configuration.lapLength = HKQuantity(unit: .meter(), doubleValue: swim.poolLength)
        case .kiteFoil:
            configuration.activityType = .surfingSports
            configuration.locationType = .outdoor
        }
        return configuration
    }
}

nonisolated private extension HKLiveWorkoutBuilder {
    /// The pool lengths the watch has counted, in order.
    var poolLaps: [SwimLap] {
        workoutEvents.filter { $0.type == .lap }
            .map { SwimLap(end: $0.dateInterval.end, duration: $0.dateInterval.duration) }
            .sorted { $0.end < $1.end }
    }
}

nonisolated private extension HKUnit {
    static var beatsPerMinute: HKUnit { .count().unitDivided(by: .minute()) }
}
