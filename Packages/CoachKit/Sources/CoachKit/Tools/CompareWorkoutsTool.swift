// CompareWorkoutsTool.swift
//
// WP-107: the `compareWorkouts` coach tool -- the most recent workouts of
// one type side by side, each with the average of every measurement each
// device recorded. "Analyze my last 4 runs' technique" is one call sized for
// the on-device model, where `getWorkoutDetail` would take one call per
// workout and more context than it holds. Read by the app
// (`CoachWorkoutQueries.compare`); plain text the trace UI shows (D7).

import Foundation
import FoundationModels

/// Answers "how has my running form changed?" across several workouts.
@MainActor
public struct CompareWorkoutsTool: Tool, Sendable {
    @Generable
    public nonisolated struct Arguments: Sendable {
        @Guide(description: "The type of workout to compare, as the workout summary names it (for example Running, Walking, Cycling).")
        public var type: String

        @Guide(description: "How many of the most recent workouts of that type to compare, 1 to 6.")
        public var count: Int

        public init(type: String, count: Int) {
            self.type = type
            self.count = count
        }
    }

    public typealias Output = String

    /// Most workouts one answer compares: six fit the on-device context.
    nonisolated public static let maxCount = 6

    public nonisolated var name: String { "compareWorkouts" }

    public nonisolated var description: String {
        "Compares the user's most recent workouts of one type side by side: each one's figures and the average of every "
            + "measurement each device recorded (pace, heart rate, cadence, stride length, ground contact time, vertical "
            + "oscillation, power...). Use it for technique, form, running dynamics or progress across workouts."
    }

    /// The workout list's own keys: excluding workouts silences it too.
    public static let coveredKeys = GetWorkoutsTool.coveredKeys

    public static let excludedMessage = GetWorkoutsTool.excludedMessage

    private let answer: @MainActor @Sendable (String, Int) async throws -> String

    public init(answer: @escaping @MainActor @Sendable (String, Int) async throws -> String) {
        self.answer = answer
    }

    public nonisolated func call(arguments: Arguments) async throws -> String {
        try await answer(nonBlank(arguments.type) ?? "", Clamping.window(arguments.count, maximum: Self.maxCount))
    }

    public static func live(
        store: KnowledgeStore,
        compare: @escaping @MainActor @Sendable (String, Int) async throws -> String
    ) -> CompareWorkoutsTool {
        CompareWorkoutsTool { type, count in
            try await store.gatedAnswer(coveredKeys: coveredKeys, excludedMessage: excludedMessage) {
                try await compare(type, count)
            }
        }
    }
}
