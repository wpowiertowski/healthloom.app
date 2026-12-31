// OutsideName.swift
// CoachKit
//
// WP-183: names Google or another app chose (a workout's, a device's), on
// their way to a model.

nonisolated public enum OutsideName {
    /// The name as one short line: it can't pass for lines of the text
    /// around it.
    public static func line(_ name: String) -> String {
        let line = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > 80 ? line.prefix(79) + "\u{2026}" : line
    }
}
