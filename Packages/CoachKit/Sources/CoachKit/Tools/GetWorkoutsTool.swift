// GetWorkoutsTool.swift
//
// WP-24 (implementation-plan.md): the `getWorkouts` coach tool. Since WP-77
// it lists each workout -- numbered, newest first, with its time, source and
// headline figures -- read by the app (`CoachWorkoutQueries.list`: HealthKit
// and the consolidated Activities view live there, not in this package).
// The numbers are what `getWorkoutDetail` takes. Since WP-108 it takes a
// type and a count, not a day window: with a type, each workout carries
// its measurement averages, so "my last 4 runs' technique" is one call the
// on-device model gets right. Output is plain text the trace UI shows (D7).
// See GetStepsTool.swift for the isolation pattern shared by all the tools.

import Foundation
import FoundationModels

/// The app's per-workout reads, as the text the model reads, over the last
/// `GetWorkoutsTool.windowDays` days. Numbers count within a type when one
/// is given (WP-108: 1 is the most recent run), else across every workout
/// -- so "Run 1" and "workout 1" mean the same to both tools.
public struct CoachWorkoutQueries: Sendable {
    /// The `count` most recent workouts (already clamped), only those of
    /// `type` when one is given -- each with its measurement averages then.
    public let list: @MainActor @Sendable (_ type: String?, _ count: Int) async throws -> String
    /// One workout by number (within `type` when given): its overview, or
    /// one measurement's breakdown when `measurement` names one.
    public let detail: @MainActor @Sendable (_ type: String?, _ number: Int, _ measurement: String?) async throws -> String

    public init(
        list: @escaping @MainActor @Sendable (_ type: String?, _ count: Int) async throws -> String,
        detail: @escaping @MainActor @Sendable (_ type: String?, _ number: Int, _ measurement: String?) async throws -> String
    ) {
        self.list = list
        self.detail = detail
    }
}

/// Answers "what workouts have I done?" one workout per line.
@MainActor
public struct GetWorkoutsTool: Tool, Sendable {
    /// A type and a count (WP-108).
    public typealias Arguments = WorkoutListArguments

    public typealias Output = String

    /// How far back workouts are listed and numbered.
    nonisolated public static let windowDays = KnowledgeStore.workoutsWindowDays

    /// Most workouts one list shows: 105 in a month is more text than the
    /// on-device model holds (WP-107).
    nonisolated public static let maxListed = 12

    /// Most workouts of one type listed with their measurement averages --
    /// six fit the on-device context (WP-107 review F4).
    nonisolated static let maxWithMeasurements = 6

    /// `count` clamped to what a list of `type` (a named type, or nil for
    /// every type) holds.
    nonisolated static func clampedCount(_ count: Int, type: String?) -> Int {
        Clamping.window(count, maximum: type == nil ? maxListed : maxWithMeasurements)
    }

    public nonisolated var name: String { "getWorkouts" }

    public nonisolated var description: String {
        "Lists the user's most recent workouts, newest first and numbered. With a type (runs, walks, rides), it lists "
            + "only that type, numbered within it (1 is the most recent run), each with the average of every measurement "
            + "each device recorded -- heart rate, pace, cadence, stride length, ground contact time, vertical oscillation, "
            + "power -- for technique, form and progress. For one workout in full, pass getWorkoutDetail its number and the "
            + "type you listed with (none if you listed every type)."
    }

    /// Profile keys whose exclusion silences this tool (D7/D8 -- see
    /// `KnowledgeStore.isAnyExcludedFromAI`). Adding a derivation key under
    /// this topic without extending this list silently bypasses exclusion
    /// for the new field -- update both together. `getWorkoutDetail` is
    /// silenced by the same keys.
    public static let coveredKeys = [KnowledgeDerivation.workoutsFieldKey]

    public static let excludedMessage = CoachTools.excludedMessage(forTopic: "Workout")

    private let answer: @MainActor @Sendable (String?, Int) async throws -> String

    public init(answer: @escaping @MainActor @Sendable (String?, Int) async throws -> String) {
        self.answer = answer
    }

    public nonisolated func call(arguments: Arguments) async throws -> String {
        let type = WorkoutType.named(arguments.type)
        return try await answer(type, Self.clampedCount(arguments.count, type: type))
    }

    /// Live path via the shared gated-answer helper (exclusion refusal +
    /// fetch-error propagation in one place).
    public static func live(
        store: KnowledgeStore,
        list: @escaping @MainActor @Sendable (String?, Int) async throws -> String
    ) -> GetWorkoutsTool {
        GetWorkoutsTool { type, count in
            try await store.gatedAnswer(coveredKeys: coveredKeys, excludedMessage: excludedMessage) {
                CoachTools.asData(try await list(type, count))
            }
        }
    }
}
