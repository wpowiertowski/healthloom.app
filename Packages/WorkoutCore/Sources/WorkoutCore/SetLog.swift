// SetLog.swift
//
// WP-158: sets and exercises as they are tapped. The wearer counts reps in
// their head and taps after each set; moving on to another exercise starts
// its sets at zero.

import CoreModel
import Foundation

nonisolated public struct SetLog: Equatable, Sendable {
    /// Workout time at which each set was finished, by exercise. The last is
    /// the exercise being done, so there is always one.
    private var exercises: [[TimeInterval]] = [[]]

    init() {}

    /// The exercise being done, counted from 1.
    public var exercise: Int { exercises.count }
    /// Sets of it finished so far.
    public var setCount: Int { exercises[exercises.count - 1].count }
    /// Sets of every exercise so far.
    public var totalSets: Int { exercises.reduce(0) { $0 + $1.count } }

    /// Time since the last set, of whichever exercise; nil before the first.
    /// `elapsed` is workout time, so a pause isn't counted.
    public func sinceLastSet(at elapsed: TimeInterval) -> TimeInterval? {
        exercises.last { !$0.isEmpty }?.last.map { max(elapsed - $0, 0) }
    }

    /// The sets as they are saved. An exercise without any is left out: a
    /// second tap on Exercise by mistake, or the last one never started.
    public var sets: StrengthSets? {
        StrengthSets(sets: exercises.map(\.count).filter { $0 > 0 })
    }

    mutating func countSet(at elapsed: TimeInterval) {
        exercises[exercises.count - 1].append(elapsed)
    }

    /// Takes back one set; none to take back changes nothing.
    mutating func uncountSet() {
        _ = exercises[exercises.count - 1].popLast()
    }

    mutating func nextExercise() { exercises.append([]) }

    /// Goes back to the exercise before, with its sets and any counted since;
    /// from the first, changes nothing.
    mutating func previousExercise() {
        guard exercises.count > 1 else { return }
        let sets = exercises.removeLast()
        exercises[exercises.count - 1] += sets
    }
}
