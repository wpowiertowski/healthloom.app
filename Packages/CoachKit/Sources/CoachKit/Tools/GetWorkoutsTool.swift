// GetWorkoutsTool.swift
//
// WP-24 (implementation-plan.md): the `getWorkouts` coach tool. Since WP-77
// it lists each workout -- numbered, newest first, with its time, source and
// headline figures -- read by the app (`CoachWorkoutQueries.list`: HealthKit
// and the consolidated Activities view live there, not in this package).
// The numbers are what `getWorkoutDetail` takes. Since WP-107 it can list
// one type only ("my runs"), and the app caps the list so it fits the
// on-device model. Output is plain text the trace UI shows (D7). See
// GetStepsTool.swift for the isolation pattern shared by all the tools.

import Foundation
import FoundationModels

/// The app's per-workout reads, as the text the model reads. Numbering is
/// the list's own: 1 is the most recent workout in the last
/// `GetWorkoutsTool.windowDays` days, whatever window a call lists, so a
/// number from any `getWorkouts` answer means the same workout to
/// `getWorkoutDetail`.
public struct CoachWorkoutQueries: Sendable {
    /// The workouts in the last `days` days (already clamped), only those of
    /// `type` when one is given.
    public let list: @MainActor @Sendable (_ days: Int, _ type: String?) async throws -> String
    /// One workout by number: its overview, or one measurement's
    /// breakdown when `measurement` names one.
    public let detail: @MainActor @Sendable (_ number: Int, _ measurement: String?) async throws -> String
    /// The `count` most recent workouts of `type` (count already clamped),
    /// side by side (WP-107).
    public let compare: @MainActor @Sendable (_ type: String, _ count: Int) async throws -> String

    public init(
        list: @escaping @MainActor @Sendable (_ days: Int, _ type: String?) async throws -> String,
        detail: @escaping @MainActor @Sendable (_ number: Int, _ measurement: String?) async throws -> String,
        compare: @escaping @MainActor @Sendable (_ type: String, _ count: Int) async throws -> String
    ) {
        self.list = list
        self.detail = detail
        self.compare = compare
    }
}

/// Answers "what workouts have I done?" one workout per line.
@MainActor
public struct GetWorkoutsTool: Tool, Sendable {
    /// The day window and an optional type (WP-107).
    public typealias Arguments = WorkoutListArguments

    public typealias Output = String

    /// How far back workouts are listed and numbered.
    nonisolated public static let windowDays = KnowledgeStore.workoutsWindowDays

    public nonisolated var name: String { "getWorkouts" }

    public nonisolated var description: String {
        "Lists the user's recent workouts, newest first and numbered, with each one's time, source and headline figures. "
            + "When the user asks about one type of workout (runs, walks, rides), pass that type to list only those. "
            + "Pass a number to getWorkoutDetail for everything recorded during that workout; "
            + "to compare technique or progress across several workouts of one type, use compareWorkouts."
    }

    /// Profile keys whose exclusion silences this tool (D7/D8 -- see
    /// `KnowledgeStore.isAnyExcludedFromAI`). Adding a derivation key under
    /// this topic without extending this list silently bypasses exclusion
    /// for the new field -- update both together. `getWorkoutDetail` is
    /// silenced by the same keys.
    public static let coveredKeys = [KnowledgeDerivation.workoutsFieldKey]

    public static let excludedMessage = CoachTools.excludedMessage(forTopic: "Workout")

    private let answer: @MainActor @Sendable (Int, String?) async throws -> String

    public init(answer: @escaping @MainActor @Sendable (Int, String?) async throws -> String) {
        self.answer = answer
    }

    public nonisolated func call(arguments: Arguments) async throws -> String {
        try await answer(Clamping.window(arguments.days, maximum: Self.windowDays), nonBlank(arguments.type))
    }

    /// Live path via the shared gated-answer helper (exclusion refusal +
    /// fetch-error propagation in one place).
    public static func live(
        store: KnowledgeStore,
        list: @escaping @MainActor @Sendable (Int, String?) async throws -> String
    ) -> GetWorkoutsTool {
        GetWorkoutsTool { days, type in
            try await store.gatedAnswer(coveredKeys: coveredKeys, excludedMessage: excludedMessage) {
                try await list(days, type)
            }
        }
    }
}
