// WorkoutFormat.swift
//
// How the watch app writes its figures.

import CoreModel
import Foundation

nonisolated public enum WorkoutFormat {
    /// "0:05", "12:34", "1:02:03". Whole seconds, rounded down, as a
    /// stopwatch shows them.
    public static func elapsed(_ seconds: TimeInterval, locale: Locale = .current) -> String {
        let whole = max(seconds.rounded(.down), 0)
        let pattern: Duration.TimeFormatStyle.Pattern = whole >= 3600 ? .hourMinuteSecond : .minuteSecond
        return Duration.seconds(whole).formatted(.time(pattern: pattern).locale(locale))
    }

    /// A reading as a whole number (beats per minute, kilocalories), or a
    /// dash before the first one.
    public static func whole(_ reading: Double?, locale: Locale = .current) -> String {
        guard let reading else { return noReading }
        return number(reading, fractionDigits: 0, locale: locale)
    }

    /// Distance in the user's unit, two decimals, rounded down: "5.00" means
    /// the five kilometres are run.
    public static func distance(meters: Double?, unit: DistanceUnit, locale: Locale = .current) -> String {
        guard let meters else { return noReading }
        // The nudge keeps an exact 4.35 from landing on 4.34999.
        let hundredths = (meters / unit.meters * 100 + 1e-6).rounded(.down)
        return number(hundredths / 100, fractionDigits: 2, locale: locale)
    }

    /// Two decimals, for a stride length.
    public static func hundredths(_ reading: Double?, locale: Locale = .current) -> String {
        guard let reading else { return noReading }
        return number(reading, fractionDigits: 2, locale: locale)
    }

    /// One decimal, for a jump's seconds in the air.
    public static func tenths(_ reading: Double?, locale: Locale = .current) -> String {
        guard let reading else { return noReading }
        return number(reading, fractionDigits: 1, locale: locale)
    }

    /// A jump's height, in metres or feet.
    public static func jump(meters: Double?, unit: DistanceUnit, locale: Locale = .current) -> String {
        guard let meters else { return noReading }
        return unit.jump(meters: meters, locale: locale)
    }

    /// Time per kilometre or mile, "5:31". A dash before there is a speed,
    /// and when standing: slower than `slowestSpeed` isn't a pace.
    public static func pace(metersPerSecond speed: Double?, unit: DistanceUnit, locale: Locale = .current) -> String {
        guard let speed, speed >= slowestSpeed else { return noReading }
        // Rounded, unlike elapsed time: a pace is a measurement.
        return elapsed((unit.meters / speed).rounded(), locale: locale)
    }

    /// Speed in the user's unit, "24.3".
    public static func speed(metersPerSecond speed: Double?, unit: DistanceUnit, locale: Locale = .current) -> String {
        guard let speed else { return noReading }
        return number(speed * 3600 / unit.meters, fractionDigits: 1, locale: locale)
    }

    /// Time per 100 metres or yards, "1:52".
    public static func swimPace(metersPerSecond speed: Double?, unit: PoolDistanceUnit, locale: Locale = .current) -> String {
        guard let speed, speed > 0 else { return noReading }
        return elapsed((100 * unit.meters / speed).rounded(), locale: locale)
    }

    /// A pool distance in whole metres or yards, "1,450"; a pool's length to a
    /// tenth where it isn't whole, "33.3".
    public static func poolDistance(meters: Double?, unit: PoolDistanceUnit, locale: Locale = .current) -> String {
        guard let meters else { return noReading }
        let value = meters / unit.meters
        let isWhole = abs(value - value.rounded()) < 0.05 || value >= 100
        return number(value, fractionDigits: isWhole ? 0 : 1, locale: locale)
    }

    /// Metres per second; about 33 minutes per kilometre.
    static let slowestSpeed = 0.5
    /// Shown where there is no reading.
    public static let noReading = "--"

    /// What VoiceOver says for a figure: words for the dash, and no unit then.
    public static func spoken(_ value: String, unit: String?) -> String {
        guard value != noReading else { return "No reading" }
        return [value, unit].compactMap(\.self).joined(separator: " ")
    }

    private static func number(_ value: Double, fractionDigits: Int, locale: Locale) -> String {
        value.formatted(.number.precision(.fractionLength(fractionDigits)).locale(locale))
    }
}
