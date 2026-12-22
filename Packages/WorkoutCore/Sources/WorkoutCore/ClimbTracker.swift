// ClimbTracker.swift
//
// Metres climbed, from the barometer's altitude. Air pressure wavers by a
// metre or so on flat ground, and adding up every rise would turn a flat run
// into a hill. So the altitude is averaged first (`RollingReading`), and a
// climb begins only once it has risen by `threshold`. From there every metre
// counts, to the top, until the altitude falls by as much again: starting
// over after each counted rise would lose the top of every hill. Average and
// threshold are to be checked on a real watch (test-plan.md §7).

import Foundation

nonisolated struct ClimbTracker: Equatable, Sendable {
    static let threshold: Double = 2

    private enum Slope: Equatable {
        /// Not climbing; the lowest altitude so far, which a climb is
        /// measured from. Nil until the first reading.
        case level(low: Double?)
        /// Climbing; the highest altitude so far.
        case climbing(high: Double)
    }

    private(set) var climbed: Double = 0
    private var altitude = RollingReading()
    private var slope = Slope.level(low: nil)

    init() {}

    mutating func update(altitude reading: Double, at date: Date) {
        altitude.add(reading, at: date)
        guard let now = altitude.value(at: date) else { return }
        switch slope {
        case .level(let low?) where now - low >= Self.threshold:
            climbed += now - low
            slope = .climbing(high: now)
        case .level(let low):
            slope = .level(low: min(low ?? now, now))
        case .climbing(let high) where high - now >= Self.threshold:
            slope = .level(low: now)
        case .climbing(let high):
            climbed += max(now - high, 0)
            slope = .climbing(high: max(high, now))
        }
    }

    /// Forgets the altitude, not the climb: a pause's change of height (a
    /// lift, a walk to a bench) isn't part of the workout. What follows is a
    /// new climb with its own threshold, even on a hill: carrying the old one
    /// on would count every waver of the pressure after each stop.
    mutating func rebase() {
        altitude = RollingReading()
        slope = .level(low: nil)
    }
}
