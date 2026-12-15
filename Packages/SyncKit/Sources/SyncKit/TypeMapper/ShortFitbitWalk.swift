// ShortFitbitWalk.swift
//
// WP-113: a Fitbit walk shorter than 10 minutes is dropped altogether --
// never written to Apple Health as a workout, never listed in Activities,
// never given to the coach. Its steps and distance still count in the day's
// totals: those are separate per-minute streams, not part of the workout.
//
// > Decided (owner, 2026-12-15): walks only (a short run, ride or strength
// > session stays); Apple Health and the app; new syncs only -- a short walk
// > already in Apple Health stays there, and the app hides it.
//
// One rule, used where a Fitbit session is mapped (`TypeMapper`), where the
// Activities list and the coach's workout tools consolidate
// (`ActivityConsolidator`), where the coach's health context counts
// workouts (`KnowledgeDerivation.workoutsField`), and where readiness reads
// yesterday's workout energy. "Fitbit" is the Google Health feed: the
// mapper drops a short walk from any of its sources.

import Foundation

nonisolated public enum ShortFitbitWalk {
    /// A Fitbit walk shorter than this is dropped.
    public static let minimumDuration: TimeInterval = 10 * 60

    /// Whether a session of `activityType` from `start` to `end` is a walk
    /// too short to keep.
    static func isDropped(_ activityType: MappedWorkoutActivityType, start: Date, end: Date) -> Bool {
        isDropped(walking: activityType == .walking, start: start, end: end)
    }

    /// The same for a workout read back from Apple Health, whose type is
    /// HealthKit's (`HKWorkoutActivityType.walking`).
    public static func isDropped(walking: Bool, start: Date, end: Date) -> Bool {
        walking && end.timeIntervalSince(start) < minimumDuration
    }

    /// A workout read back from Apple Health that HealthLoom imported (it
    /// carries HealthLoom's `externalID`) as a short walk before this rule:
    /// hidden everywhere the app reads workouts. A watch's or another app's
    /// short walk has no `externalID` and is never touched.
    public static func isDroppedImport(externalID: String?, walking: Bool, start: Date, end: Date) -> Bool {
        externalID != nil && isDropped(walking: walking, start: start, end: end)
    }

    /// The same for a stored session's Google `Exercise.ExerciseType` value.
    public static func isDropped(googleExerciseType: String?, start: Date, end: Date) -> Bool {
        isDropped(TypeMapper.workoutActivityType(forGoogleExerciseType: googleExerciseType), start: start, end: end)
    }
}
