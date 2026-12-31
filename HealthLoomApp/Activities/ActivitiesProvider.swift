// ActivitiesProvider.swift
//
// WP-12b (implementation-plan.md) step 5: the one HealthKit-touching piece
// of the Activities view -- reads recent workouts (all sources, so watch
// workouts recorded by any app are first-class, architecture.md D13.1's
// "any app" posture carried into the UI) and reduces them to the pure
// `WorkoutSummary` shape `ActivityConsolidator` (ActivitiesModels.swift)
// consumes. Same completion-handler bridging as SyncKit's `HealthKitStore`/
// `HealthKitWatchCoverageProvider`, for the same reasons.
//
// Error/empty posture: any query failure (including HealthKit read
// authorization never granted -- reads never reveal denial, WP-06's rule)
// returns `[]`; the view then renders whatever `LocalSample` sessions exist
// standalone, so the screen degrades to "Fitbit activities only" rather
// than erroring.

import CoreModel
import CoachKit
import Foundation
import HealthKit
import SyncKit

@MainActor
final class ActivitiesProvider {
    private let healthStore: HKHealthStore

    init(healthStore: HKHealthStore = HKHealthStore()) {
        self.healthStore = healthStore
    }

    /// How far back the Activities list reaches, in days: the coach's
    /// workout window, since the coach reads this list
    /// (`CoachWorkoutReader`) and says "in the last N days" (WP-139 review
    /// F6).
    static let windowDays = GetWorkoutsTool.windowDays

    /// WP-139: where the Activities list starts -- the start of the day
    /// `windowDays` back. The HealthKit workouts and the Fitbit sessions
    /// both read from it (`recentWorkouts(since:)`,
    /// `ActivitiesView.exerciseSessions(since:)`): the sessions used to have
    /// no window, so past 30 days the list showed Fitbit sessions with no
    /// Apple workout to fold into, even where the watch had recorded the
    /// same activity. A day boundary, not `now - 30 days`: the view builds
    /// its query per view value, and this keeps that query's date (and the
    /// workouts' `.task(id:)`) the same all day instead of moving it on
    /// every render.
    static func windowStart(now: Date, calendar: Calendar = .current) -> Date {
        let back = calendar.date(byAdding: .day, value: -windowDays, to: now) ?? now
        return calendar.startOfDay(for: back)
    }

    /// Workouts overlapping `since` to `now`, newest first -- the same
    /// overlap rule as `ActivitiesView.exerciseSessions(since:)`.
    func recentWorkouts(since start: Date, now: Date = Date()) async -> [WorkoutSummary] {
        guard HKHealthStore.isHealthDataAvailable() else { return [] }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: now, options: [])

        let samples: [HKSample]
        do {
            samples = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[HKSample], Error>) in
                let query = HKSampleQuery(
                    sampleType: .workoutType(),
                    predicate: predicate,
                    limit: HKObjectQueryNoLimit,
                    sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)]
                ) { _, samples, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: samples ?? [])
                    }
                }
                healthStore.execute(query)
            }
        } catch {
            return [] // degrade -- see this file's header
        }

        return samples.compactMap { sample in
            guard let workout = sample as? HKWorkout else { return nil }
            // The writer's key and the resolver's watch rule, not copies
            // (WP-58): the Activities tab must classify a workout exactly
            // as the conflict resolver does.
            let externalID = MappedMetadata.externalID(in: workout.metadata)
            let isAppleWatch = ProductTypeWorkoutSourceClassifier().isAppleWatchWorkout(workout)
            let gps = GPSFigures(workoutMetadata: workout.metadata)
            let kind = Self.kind(workout.workoutActivityType, isOwn: Self.isOwn(workout))
            return WorkoutSummary(
                uuid: workout.uuid,
                activityName: kind.name,
                family: kind.family,
                start: workout.startDate,
                end: workout.endDate,
                sourceName: workout.sourceRevision.source.name,
                externalID: externalID,
                isAppleWatch: isAppleWatch,
                distanceMeters: gps?.distance ?? Self.distanceMeters(workout),
                averageHeartRate: workout.statistics(for: HKQuantityType(.heartRate))?
                    .averageQuantity()?
                    .doubleValue(for: .count().unitDivided(by: .minute())),
                swimLocation: Self.swimLocation(workout),
                runGoals: RunGoals(workoutMetadata: workout.metadata),
                strengthSets: StrengthSets(workoutMetadata: workout.metadata),
                topSpeed: gps?.topSpeed,
                kiteJumps: KiteJumps(workoutMetadata: workout.metadata),
                isWalk: workout.workoutActivityType == .walking,
                isHealthLoomRecording: externalID == nil && Self.isOwn(workout)
            )
        }
    }

    /// Display name and family for the activity types this app itself maps
    /// (TypeMapper's WP-12 table) plus a generic default -- deliberately not
    /// an exhaustive ~80-case `HKWorkoutActivityType` catalog. Name and
    /// family come from ONE switch so they can't disagree.
    private static func kind(_ type: HKWorkoutActivityType, isOwn: Bool) -> (name: String, family: ActivityFamily) {
        switch type {
        case .running: return ("Run", .onFoot)
        case .walking: return ("Walk", .onFoot)
        case .hiking: return ("Hike", .onFoot)
        case .swimming: return ("Swim", .water)
        // HealthKit has one type for every surfing sport; HealthLoom's watch
        // app records only these two (WP-164).
        case .surfingSports: return (isOwn ? "Kite / Foil" : "Surfing", .surfing)
        case .cycling: return ("Ride", .endurance)
        case .rowing: return ("Rowing", .endurance)
        case .elliptical: return ("Elliptical", .endurance)
        case .stairClimbing: return ("Stair Climbing", .endurance)
        case .traditionalStrengthTraining: return ("Strength Training", .training)
        case .yoga: return ("Yoga", .training)
        case .highIntensityIntervalTraining: return ("HIIT", .training)
        case .coreTraining: return ("Core Training", .training)
        default: return ("Workout", .training)
        }
    }

    /// Recorded by HealthLoom's watch app, whose bundle ID extends this app's.
    private static func isOwn(_ workout: HKWorkout) -> Bool {
        guard let ownID = Bundle.main.bundleIdentifier else { return false }
        return workout.sourceRevision.source.bundleIdentifier.hasPrefix(ownID)
    }

    /// The workout's own recorded distance, whichever distance type it
    /// logged (a run logs walking+running, a swim swimming, ...). Nil when
    /// it recorded none -- the badge is omitted, never shown as 0.
    private static func distanceMeters(_ workout: HKWorkout) -> Double? {
        let types: [HKQuantityTypeIdentifier] = [
            .distanceWalkingRunning, .distanceSwimming, .distanceCycling, .distanceRowing,
        ]
        for identifier in types {
            if let sum = workout.statistics(for: HKQuantityType(identifier))?.sumQuantity() {
                return sum.doubleValue(for: .meter())
            }
        }
        return nil
    }

    private static func swimLocation(_ workout: HKWorkout) -> SwimLocation? {
        guard let raw = workout.metadata?[HKMetadataKeySwimmingLocationType] as? NSNumber,
              let location = HKWorkoutSwimmingLocationType(rawValue: raw.intValue) else { return nil }
        switch location {
        case .pool: return .pool
        case .openWater: return .openWater
        case .unknown: return nil
        @unknown default: return nil
        }
    }
}
