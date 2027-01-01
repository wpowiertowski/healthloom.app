// ISO8601Formatting.swift
//
// Shared RFC 3339 / ISO 8601 date (de)serialization for the Health API's
// times. A fast reader for the shapes the API sends (WP-184), and two
// formatters for any other string: with and without fractional seconds.

import Foundation

public nonisolated enum ISO8601Formatting {
    // `nonisolated(unsafe)`: each formatter is configured once at first
    // access and never mutated afterward; only its (read-only, thread-safe
    // in practice) `string(from:)`/`date(from:)` methods are called after
    // that.
    nonisolated(unsafe) private static let basic: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    nonisolated(unsafe) private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func string(from date: Date) -> String {
        basic.string(from: date)
    }

    /// WP-184: a heart-rate day is tens of thousands of timestamps, and the
    /// formatters take 150-450 µs for each. `utcDate` reads the shapes the
    /// API sends; the formatters keep deciding about every other string.
    public static func date(from string: String) -> Date? {
        utcDate(from: string) ?? formatterDate(from: string)
    }

    static func formatterDate(from string: String) -> Date? {
        basic.date(from: string) ?? fractional.date(from: string)
    }

    /// `yyyy-MM-ddTHH:mm:ss`, 1 to 9 digits of fraction or none, then `Z` or
    /// `±HH:mm` up to 18:59, in the years 1970 to 2100; nil for anything
    /// else, impossible dates included.
    ///
    /// The result is the formatters' to the last bit: whole milliseconds
    /// since 1970, the rest cut off, divided once. A point's ID is made from
    /// its times (`GoogleHealthDataClient.pointID`), so a date that differs
    /// by a rounding error gets some points a second ID, and writes them to
    /// Apple Health twice. `Date.ISO8601FormatStyle` differs that way.
    static func utcDate(from string: String) -> Date? {
        var string = string
        return string.withUTF8 { bytes in
            /// The number in `count` digits at `start`, or nil.
            func number(_ start: Int, _ count: Int) -> Int? {
                guard start + count <= bytes.count else { return nil }
                var value = 0
                for index in start..<(start + count) {
                    let digit = bytes[index] &- UInt8(ascii: "0")
                    guard digit <= 9 else { return nil }
                    value = value * 10 + Int(digit)
                }
                return value
            }
            func has(_ character: Unicode.Scalar, at index: Int) -> Bool {
                index < bytes.count && bytes[index] == UInt8(ascii: character)
            }

            guard let year = number(0, 4), has("-", at: 4), let month = number(5, 2), has("-", at: 7),
                  let day = number(8, 2), has("T", at: 10), let hour = number(11, 2), has(":", at: 13),
                  let minute = number(14, 2), has(":", at: 16), let second = number(17, 2),
                  (1970...2100).contains(year), (1...12).contains(month),
                  day >= 1, day <= daysInMonth(month, year: year), hour <= 23, minute <= 59, second <= 59
            else { return nil }

            var index = 19
            var milliseconds = 0
            if has(".", at: index) {
                index += 1
                let first = index
                while index < bytes.count, let digit = number(index, 1) {
                    if index - first < 3 { milliseconds = milliseconds * 10 + digit }
                    index += 1
                }
                let digits = index - first
                guard (1...9).contains(digits) else { return nil }
                for _ in min(digits, 3)..<3 { milliseconds *= 10 }
            }

            var offset = 0
            if has("Z", at: index) {
                index += 1
            } else if has("+", at: index) || has("-", at: index) {
                guard let hours = number(index + 1, 2), has(":", at: index + 3), let minutes = number(index + 4, 2),
                      hours <= 18, minutes <= 59
                else { return nil }
                offset = (hours * 60 + minutes) * (has("-", at: index) ? -60 : 60)
                index += 6
            } else {
                return nil
            }
            guard index == bytes.count else { return nil }

            let seconds = (daysSince1970(year: year, month: month, day: day) * 24 + hour) * 3600 + minute * 60 + second - offset
            return Date(timeIntervalSince1970: Double(seconds * 1000 + milliseconds) / 1000)
        }
    }

    private static func isLeap(_ year: Int) -> Bool {
        year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
    }

    private static func daysInMonth(_ month: Int, year: Int) -> Int {
        switch month {
        case 2: isLeap(year) ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    private static func daysSince1970(year: Int, month: Int, day: Int) -> Int {
        let before = year - 1
        let leapDays = before / 4 - before / 100 + before / 400 - 477 // 477 up to the end of 1969
        let daysBeforeMonth = [0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334][month - 1]
        return (year - 1970) * 365 + leapDays + daysBeforeMonth + (month > 2 && isLeap(year) ? 1 : 0) + day - 1
    }
}
