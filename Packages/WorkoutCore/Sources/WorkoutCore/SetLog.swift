// SetLog.swift
//
// WP-158: sets and reps as they are tapped. Reps count up in the current set;
// finishing it logs them, starts the next at zero and starts the rest.

import CoreModel
import Foundation

nonisolated public struct SetLog: Equatable, Sendable {
    /// Reps in the set being done.
    public private(set) var reps = 0
    private var finished: [Int] = []
    /// Workout time at which the last set was finished.
    private var restStart: TimeInterval?

    init() {}

    /// Sets finished so far.
    public var setCount: Int { finished.count }
    /// Reps in every set so far, this one too.
    public var totalReps: Int { finished.reduce(reps, +) }

    /// Time since the last set, until the first rep of the next; nil when
    /// not resting. `elapsed` is workout time, so a pause isn't rest.
    public func rest(at elapsed: TimeInterval) -> TimeInterval? {
        guard let restStart, reps == 0 else { return nil }
        return max(elapsed - restStart, 0)
    }

    /// The sets as they are saved: a set still being counted is one, since
    /// people end the workout after their last rep, not after a tap on Sets.
    public var sets: StrengthSets? {
        StrengthSets(reps: reps > 0 ? finished + [reps] : finished)
    }

    mutating func countRep() { reps += 1 }

    mutating func finishSet(at elapsed: TimeInterval) {
        finished.append(reps)
        reps = 0
        restStart = elapsed
    }

    /// Takes back one rep; none to take back changes nothing.
    mutating func uncountRep() { reps = max(reps - 1, 0) }

    /// Takes back the last set: its reps are the current ones again, with any
    /// counted since.
    mutating func reopenSet() {
        guard let last = finished.popLast() else { return }
        reps += last
        restStart = nil
    }
}
