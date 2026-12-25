// GPSFigures.swift
//
// WP-164: a workout's distance and top speed as the watch worked them out
// from GPS. HealthKit has no distance for surfing sports, so they are saved
// as metadata on the workout, where the iPhone app and the coach read them;
// Apple's Fitness app doesn't show them.

import Foundation

nonisolated public struct GPSFigures: Equatable, Hashable, Sendable {
    /// Metres.
    public let distance: Double
    /// Metres per second; nil when no fix gave a speed.
    public let topSpeed: Double?

    public init(distance: Double, topSpeed: Double?) {
        self.distance = distance
        self.topSpeed = topSpeed
    }

    private static let distanceKey = "app.healthloom.gps.distance"
    private static let topSpeedKey = "app.healthloom.gps.topSpeed"

    /// HealthKit metadata for the workout.
    public var workoutMetadata: [String: Double] {
        var metadata = [Self.distanceKey: distance]
        metadata[Self.topSpeedKey] = topSpeed
        return metadata
    }

    /// Nil for a workout with none.
    public init?(workoutMetadata metadata: [String: Any]?) {
        guard let distance = metadata?[Self.distanceKey] as? Double, distance > 0 else { return nil }
        self.init(distance: distance, topSpeed: metadata?[Self.topSpeedKey] as? Double)
    }
}
