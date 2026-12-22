// SplitTracker.swift
//
// A run's splits, one per kilometre or mile, from its distance so far. Times
// are workout time, so a pause doesn't lengthen a split.

import Foundation

nonisolated public struct SplitTracker: Equatable, Sendable {
    /// Metres in one split.
    private let length: Double
    private var distance: Double = 0
    private var elapsed: TimeInterval = 0
    private var splitStart: TimeInterval = 0
    private var completed = 0
    /// The last finished split's time; nil during the first.
    public private(set) var last: TimeInterval?

    init(length: Double) {
        self.length = length
    }

    /// The split being run, counted from 1.
    public var number: Int { completed + 1 }

    /// Time in the current split, at `elapsed` workout time.
    func current(at elapsed: TimeInterval) -> TimeInterval {
        max(elapsed - splitStart, 0)
    }

    /// Takes the distance so far at `elapsed` workout time. Distance arrives
    /// every few seconds, so the moment a split was crossed is worked out
    /// between two reports. A total that didn't grow changes nothing.
    mutating func update(distance total: Double, at now: TimeInterval) {
        guard total > distance else { return }
        while total >= Double(completed + 1) * length {
            let boundary = Double(completed + 1) * length
            let crossed = elapsed + (boundary - distance) / (total - distance) * (now - elapsed)
            last = crossed - splitStart
            splitStart = crossed
            completed += 1
        }
        distance = total
        elapsed = now
    }
}
