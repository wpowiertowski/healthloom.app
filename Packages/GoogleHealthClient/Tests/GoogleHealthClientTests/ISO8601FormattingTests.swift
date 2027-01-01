// ISO8601FormattingTests.swift
//
// WP-184: the fast reader must give the formatters' dates to the last bit.
// The point IDs are made from them, so a date that is off by a rounding
// error writes points to Apple Health a second time.

import Foundation
import Testing
@testable import GoogleHealthClient

@Suite("ISO 8601 dates")
struct ISO8601FormattingTests {
    /// `string` read by both, compared bit for bit.
    private static func expectSame(_ string: String) {
        let fast = ISO8601Formatting.utcDate(from: string)
        let formatter = ISO8601Formatting.formatterDate(from: string)
        #expect(fast != nil, "\(string) isn't read by the fast path")
        #expect(
            fast?.timeIntervalSinceReferenceDate.bitPattern == formatter?.timeIntervalSinceReferenceDate.bitPattern,
            "\(string)"
        )
    }

    // catches: a date that prints the same but isn't -- 1 in 9 IDs changed
    // with `Date.ISO8601FormatStyle` for timestamps with milliseconds.
    @Test("every millisecond of a second is the formatters' date")
    func milliseconds() {
        for millisecond in 0..<1000 {
            Self.expectSame(String(format: "2026-07-01T23:59:58.%03dZ", millisecond))
        }
    }

    // catches: rounding where the formatters cut off, or a digit count read wrong.
    @Test("1 to 9 digits of fraction", arguments: [
        "1", "9", "05", "99", "999", "0009", "1235", "9999", "12345", "999999", "123456", "1234567", "12345678", "123456789", "999999999",
    ])
    func fractions(_ digits: String) {
        Self.expectSame("2026-07-01T00:00:00.\(digits)Z")
        Self.expectSame("2026-07-01T00:00:00.\(digits)-08:00")
    }

    // catches: a calendar mistake -- leap years (2000 is one, 2100 isn't),
    // month lengths, the offset's sign, dates that cross 1970. Only the
    // first and last day of each month: the formatters are slow, and a long
    // run of them starves the suites that wait on each other.
    @Test("month ends, with changing times, fractions and offsets", arguments: [1970, 1972, 1999, 2000, 2026, 2028, 2099, 2100])
    func days(year: Int) {
        let offsets = ["Z", "+00:00", "-00:00", "+02:00", "-08:00", "+05:45", "-03:30"]
        let leap = [1972, 2000, 2028].contains(year)
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        var step = 0
        for (index, length) in lengths.enumerated() {
            for day in [1, length] {
                step += 1
                let fraction = step % 2 == 0 ? "" : String(format: ".%06d", step * 7919 % 1_000_000)
                let time = String(
                    format: "%04d-%02d-%02dT%02d:%02d:%02d", year, index + 1, day, step % 24, step * 7 % 60, step * 13 % 60
                )
                Self.expectSame(time + fraction + offsets[step % offsets.count])
            }
        }
    }

    // catches: the fast path deciding about a string only the formatters
    // know -- it would accept or refuse something they don't.
    @Test("anything unusual is left to the formatters", arguments: [
        "", "Z", "2026-07-01", "2026-07-01T00:00:00", "2026-07-01T00:00Z", "2026-07-01 00:00:00Z", "2026-07-01t00:00:00Z",
        "2026-07-01T00:00:00z", "2026-07-01T00:00:00.Z", "2026-07-01T00:00:00,5Z", "2026-07-01T00:00:00.1234567890Z",
        "2026-07-01T00:00:00Zx", " 2026-07-01T00:00:00Z", "2026-7-1T00:00:00Z", "2026-07-01T24:00:00Z", "2026-07-01T00:60:00Z",
        "2026-07-01T00:00:60Z", "2026-02-29T00:00:00Z", "2100-02-29T00:00:00Z", "2026-04-31T00:00:00Z", "2026-13-01T00:00:00Z",
        "2026-00-10T00:00:00Z", "2026-01-00T00:00:00Z", "2026-07-01T00:00:00+0200", "2026-07-01T00:00:00+02",
        "2026-07-01T00:00:00+02:", "2026-07-01T00:00:00+02:60", "2026-07-01T00:00:00+24:00", "2026-07-01T00:00:00+02:00x",
        "1969-12-31T23:59:59Z", "2101-01-01T00:00:00Z", "２026-07-01T00:00:00Z",
    ])
    func unusual(_ string: String) {
        #expect(ISO8601Formatting.utcDate(from: string) == nil)
        #expect(ISO8601Formatting.date(from: string) == ISO8601Formatting.formatterDate(from: string))
    }

    // catches: slices of the response's bridged strings read past their end.
    @Test("a bridged string reads the same")
    func bridged() throws {
        let object = try JSONSerialization.jsonObject(with: Data(#"{"time": "2026-07-01T00:00:00.123Z"}"#.utf8))
        let string = try #require((object as? [String: Any])?["time"] as? String)
        Self.expectSame(string)
    }
}
