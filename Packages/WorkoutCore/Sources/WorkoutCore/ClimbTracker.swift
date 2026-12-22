// ClimbTracker.swift
//
// Metres climbed, from the barometer's altitude. Air pressure wavers by a
// metre or so on flat ground, and adding up every rise would turn a flat run
// into a hill. So the altitude is averaged first (`RollingReading`), and a
// rise counts once it passes `threshold`. Both are to be checked against a
// real watch on a flat run (test-plan.md §7).

import Foundation

nonisolated struct ClimbTracker: Equatable, Sendable {
    static let threshold: Double = 2

    private(set) var climbed: Double = 0
    private var altitude = RollingReading()
    /// The altitude rises are measured from: the lowest since the last
    /// counted rise.
    private var base: Double?

    init() {}

    mutating func update(altitude reading: Double, at date: Date) {
        altitude.add(reading, at: date)
        guard let now = altitude.value(at: date) else { return }
        guard let base else {
            self.base = now
            return
        }
        if now < base {
            self.base = now
        } else if now - base >= Self.threshold {
            climbed += now - base
            self.base = now
        }
    }

    /// Forgets the altitude, not the climb: a pause's change of height (a
    /// lift, a walk to a bench) isn't part of the workout.
    mutating func rebase() {
        altitude = RollingReading()
        base = nil
    }
}
