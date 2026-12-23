// RunGoals.swift
//
// WP-156: the pace and cadence the coach sets for a run. Set on the iPhone,
// shown against the live figures on the watch, saved with the workout, and
// read back by the coach. One definition of the goal, its limits and its
// wording for both apps.

import Foundation

nonisolated public struct RunGoals: Codable, Equatable, Hashable, Sendable {
    /// Two ends, always in order.
    public struct Band: Codable, Equatable, Hashable, Sendable {
        public let lower: Double
        public let upper: Double

        public init(_ one: Double, _ other: Double) {
            lower = min(one, other)
            upper = max(one, other)
        }

        /// Where `value` falls on a track whose middle third is the band:
        /// 0...1, held at the ends. A band with no width is drawn as if a
        /// hundredth of its value wide, so being near it still shows.
        public func position(of value: Double) -> Double {
            let width = max(upper - lower, upper / 100)
            let middle = (lower + upper) / 2
            return min(max(0.5 + (value - middle) / (3 * width), 0), 1)
        }
    }

    /// Seconds per kilometre, whatever unit it is shown in.
    public let pace: Band?
    /// Steps per minute.
    public let cadence: Band?

    /// Limits a goal must lie within: outside them it is a slip (a typo, a
    /// model's guess), not a goal. They can't catch a wrong unit: a mile pace
    /// read as a kilometre one is still a pace.
    public static let paceLimits = 150.0...900
    public static let cadenceLimits = 120.0...220

    /// Nil with neither goal, or one outside its limits.
    public init?(pace: Band?, cadence: Band?) {
        guard pace != nil || cadence != nil else { return nil }
        if let pace, !Self.paceLimits.contains(pace.lower) || !Self.paceLimits.contains(pace.upper) { return nil }
        if let cadence, !Self.cadenceLimits.contains(cadence.lower) || !Self.cadenceLimits.contains(cadence.upper) { return nil }
        self.pace = pace
        self.cadence = cadence
    }
}

// MARK: - Wording

nonisolated extension RunGoals {
    /// "5:20–5:40", in minutes per kilometre or mile.
    public func paceRange(unit: DistanceUnit, locale: Locale = .current) -> String? {
        pace.map { Self.range(Self.time($0.lower, unit, locale), Self.time($0.upper, unit, locale)) }
    }

    /// "165–175".
    public func cadenceRange(locale: Locale = .current) -> String? {
        cadence.map { band in
            func whole(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0)).locale(locale)) }
            return Self.range(whole(band.lower), whole(band.upper))
        }
    }

    /// "pace 5:20–5:40 /km, cadence 165–175 steps/min": the coach's words.
    public func summary(unit: DistanceUnit, locale: Locale = .current) -> String {
        parts(unit: unit, locale: locale).joined(separator: ", ")
    }

    /// Each goal in words, pace first.
    public func parts(unit: DistanceUnit, locale: Locale = .current) -> [String] {
        [
            paceRange(unit: unit, locale: locale).map { "pace \($0) /\(unit.symbol)" },
            cadenceRange(locale: locale).map { "cadence \($0) steps/min" },
        ].compactMap(\.self)
    }

    private static func time(_ secondsPerKilometer: Double, _ unit: DistanceUnit, _ locale: Locale) -> String {
        Duration.seconds((secondsPerKilometer * unit.meters / 1000).rounded())
            .formatted(.time(pattern: .minuteSecond).locale(locale))
    }

    private static func range(_ lower: String, _ upper: String) -> String {
        lower == upper ? lower : "\(lower)\u{2013}\(upper)"
    }
}

// MARK: - Saved with a workout

nonisolated extension RunGoals {
    private enum Key {
        static let fastestPace = "app.healthloom.goal.pace.fastest"
        static let slowestPace = "app.healthloom.goal.pace.slowest"
        static let lowestCadence = "app.healthloom.goal.cadence.lowest"
        static let highestCadence = "app.healthloom.goal.cadence.highest"
    }

    /// HealthKit metadata for the workout run against these goals.
    public var workoutMetadata: [String: Double] {
        var metadata: [String: Double] = [:]
        metadata[Key.fastestPace] = pace?.lower
        metadata[Key.slowestPace] = pace?.upper
        metadata[Key.lowestCadence] = cadence?.lower
        metadata[Key.highestCadence] = cadence?.upper
        return metadata
    }

    /// The goals a workout was run against; nil when it had none.
    public init?(workoutMetadata metadata: [String: Any]?) {
        func band(_ one: String, _ other: String) -> Band? {
            guard let one = metadata?[one] as? Double, let other = metadata?[other] as? Double else { return nil }
            return Band(one, other)
        }
        self.init(pace: band(Key.fastestPace, Key.slowestPace), cadence: band(Key.lowestCadence, Key.highestCadence))
    }
}
