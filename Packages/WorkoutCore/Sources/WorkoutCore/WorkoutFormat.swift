// WorkoutFormat.swift
//
// How the watch app writes its figures.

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
        guard let reading else { return "--" }
        return reading.formatted(.number.precision(.fractionLength(0)).locale(locale))
    }
}
