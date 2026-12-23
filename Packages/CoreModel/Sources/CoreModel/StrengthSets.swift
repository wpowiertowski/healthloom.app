// StrengthSets.swift
//
// WP-158: the sets of a strength session and the reps in each, counted on the
// watch. HealthKit has no field for either, so they are saved as metadata on
// the workout, where the iPhone app and the coach read them; Apple's Fitness
// app doesn't show them.

import Foundation

nonisolated public struct StrengthSets: Equatable, Hashable, Sendable {
    /// Reps per set, in order. A set nobody counted reps for has 0.
    public let reps: [Int]

    /// Nil with no sets.
    public init?(reps: [Int]) {
        guard !reps.isEmpty else { return nil }
        self.reps = reps
    }

    public var totalReps: Int { reps.reduce(0, +) }

    /// "3 (8, 8, 6 reps)"; just "3" when no reps were counted.
    public var summary: String {
        guard totalReps > 0 else { return "\(reps.count)" }
        return "\(reps.count) (\(reps.map(String.init).joined(separator: ", ")) rep\(reps == [1] ? "" : "s"))"
    }

    private static let key = "app.healthloom.strength.reps"

    /// HealthKit metadata for the workout: "8,8,6".
    public var workoutMetadata: [String: String] {
        [Self.key: reps.map(String.init).joined(separator: ",")]
    }

    /// Nil for a workout with none, or with something else under the key.
    public init?(workoutMetadata metadata: [String: Any]?) {
        guard let text = metadata?[Self.key] as? String else { return nil }
        let reps = text.split(separator: ",", omittingEmptySubsequences: false).map { Int($0) }
        guard reps.allSatisfy({ $0.map { $0 >= 0 } ?? false }) else { return nil }
        self.init(reps: reps.compactMap(\.self))
    }
}
