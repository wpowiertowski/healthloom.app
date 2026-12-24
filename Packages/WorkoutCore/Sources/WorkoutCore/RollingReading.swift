// RollingReading.swift
//
// A sensor's "now": the average of its last few seconds. One reading alone
// jumps too much to run by, and a reading with no successor goes out of
// date -- standing still must not leave the last pace on the screen.

import Foundation

nonisolated public struct RollingReading: Equatable, Sendable {
    /// Seconds a reading counts for.
    let window: TimeInterval

    struct Sample: Equatable, Sendable {
        let date: Date
        let value: Double
    }
    private(set) var samples: [Sample] = []

    init(window: TimeInterval = 10) {
        self.window = window
    }

    mutating func add(_ value: Double, at date: Date) {
        samples.append(Sample(date: date, value: value))
        samples.removeAll { $0.date <= date - window }
    }

    /// The average over the window ending at `date`; nil with no reading in it.
    public func value(at date: Date) -> Double? {
        let recent = samples.filter { $0.date > date - window }
        guard !recent.isEmpty else { return nil }
        return recent.reduce(0) { $0 + $1.value } / Double(recent.count)
    }
}
