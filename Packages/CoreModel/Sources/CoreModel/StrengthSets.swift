// StrengthSets.swift
//
// WP-158: the exercises of a strength session and the sets of each, counted
// on the watch. HealthKit has no field for either, so they are saved as
// metadata on the workout, where the iPhone app and the coach read them;
// Apple's Fitness app doesn't show them.

import Foundation

nonisolated public struct StrengthSets: Equatable, Hashable, Sendable {
    /// Sets of each exercise, in order; at least one each.
    public let sets: [Int]

    /// Nil with no exercises, or with one that has no sets.
    public init?(sets: [Int]) {
        guard !sets.isEmpty, sets.allSatisfy({ $0 > 0 }) else { return nil }
        self.sets = sets
    }

    public var exercises: Int { sets.count }
    public var totalSets: Int { sets.reduce(0, +) }

    /// "2 (4, 3 sets)": two exercises, four sets of the first.
    public var summary: String {
        "\(exercises) (\(sets.map(String.init).joined(separator: ", ")) set\(sets == [1] ? "" : "s"))"
    }

    private static let key = "app.healthloom.strength.sets"

    /// HealthKit metadata for the workout: "4,3".
    public var workoutMetadata: [String: String] {
        [Self.key: sets.map(String.init).joined(separator: ",")]
    }

    /// Nil for a workout with none, or with something else under the key.
    public init?(workoutMetadata metadata: [String: Any]?) {
        guard let text = metadata?[Self.key] as? String else { return nil }
        let sets = text.split(separator: ",", omittingEmptySubsequences: false).map { Int($0) }
        guard !sets.contains(nil) else { return nil }
        self.init(sets: sets.compactMap(\.self))
    }
}
