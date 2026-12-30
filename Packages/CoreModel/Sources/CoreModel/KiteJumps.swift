// KiteJumps.swift
//
// WP-174: the jumps of a kite session, as the watch worked them out from its
// motion sensors. HealthKit has no field for them, so they are saved as
// metadata on the workout, where the iPhone app and the coach read them;
// Apple's Fitness app doesn't show them.

import Foundation

nonisolated public struct KiteJump: Equatable, Hashable, Sendable {
    /// Seconds from the workout's start to the take-off, pauses included.
    public let start: TimeInterval
    /// Metres the wrist rose above the water it took off from.
    public let height: Double
    /// Seconds in the air.
    public let airTime: TimeInterval
    /// Metres from take-off to landing; nil without GPS.
    public let distance: Double?

    public init(start: TimeInterval, height: Double, airTime: TimeInterval, distance: Double?) {
        self.start = start
        self.height = height
        self.airTime = airTime
        self.distance = distance
    }
}

nonisolated public struct KiteJumps: Equatable, Hashable, Sendable {
    /// In order; at least one.
    public let jumps: [KiteJump]

    /// Nil with none.
    public init?(_ jumps: [KiteJump]) {
        guard !jumps.isEmpty else { return nil }
        self.jumps = jumps
    }

    public var count: Int { jumps.count }
    /// Metres.
    public var highest: Double { jumps.map(\.height).max() ?? 0 }
    /// Seconds.
    public var longestAirTime: TimeInterval { jumps.map(\.airTime).max() ?? 0 }

    private static let key = "app.healthloom.kite.jumps"

    /// HealthKit metadata for the workout, a jump as
    /// "start:height:air time:distance": "485.7:4.1:3.5:22,511.5:3.2:2.6:".
    /// Always with a point: another device's locale must read it.
    public var workoutMetadata: [String: String] {
        let texts = jumps.map { jump in
            [Self.text(jump.start), Self.text(jump.height), Self.text(jump.airTime), jump.distance.map(Self.text) ?? ""]
                .joined(separator: ":")
        }
        return [Self.key: texts.joined(separator: ",")]
    }

    /// Tenths: finer than any of them is known.
    private static func text(_ value: Double) -> String { "\((value * 10).rounded() / 10)" }

    /// Nil for a workout with none, or with something else under the key.
    public init?(workoutMetadata metadata: [String: Any]?) {
        guard let text = metadata?[Self.key] as? String else { return nil }
        let jumps = text.split(separator: ",", omittingEmptySubsequences: false).map(Self.jump)
        guard !jumps.contains(nil) else { return nil }
        self.init(jumps.compactMap(\.self))
    }

    private static func jump(_ text: Substring) -> KiteJump? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 4, let start = Double(parts[0]), let height = Double(parts[1]), let airTime = Double(parts[2]),
              parts[3].isEmpty || Double(parts[3]) != nil
        else { return nil }
        return KiteJump(start: start, height: height, airTime: airTime, distance: Double(parts[3]))
    }
}
