// WorkoutPace.swift
//
// The one rule for an average pace, on the live screen and in the summary.

import Foundation

nonisolated enum WorkoutPace {
    /// Below this, in metres, an average is mostly GPS settling, not running.
    static let minimumDistance: Double = 50

    /// Metres per second; nil without enough distance to say.
    static func averageSpeed(distance: Double?, duration: TimeInterval) -> Double? {
        guard let distance, distance >= minimumDistance, duration > 0 else { return nil }
        return distance / duration
    }
}
