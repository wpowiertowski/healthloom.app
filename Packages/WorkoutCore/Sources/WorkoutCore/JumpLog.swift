// JumpLog.swift
//
// WP-174: the jumps of a kite session so far. The motion sensors propose
// (`JumpDetector`); GPS says whether the rider was riding, and how far they
// flew. Its altitude has no say: it is measured from sea level, so waves are
// in it, and it wanders by metres.

import CoreModel
import Foundation

nonisolated public struct JumpLog: Equatable, Sendable {
    /// Metres per second at the take-off: none at the first, for playing in
    /// the shallows, full marks from the second.
    static let ridingSpeed = (none: 2.0, full: 5.0)
    /// Fixes come every second; past this, there was none at that moment.
    private static let longestGap: TimeInterval = 3
    /// Longer than a jump and the time it takes to be told of it.
    private static let fixLifetime: TimeInterval = 30

    public private(set) var jumps: [KiteJump] = []
    private var fixes: [GPSFix] = []

    init() {}

    public var count: Int { jumps.count }
    public var last: KiteJump? { jumps.last }
    /// Metres.
    public var highest: Double? { jumps.map(\.height).max() }

    mutating func add(_ fix: GPSFix) {
        fixes.removeAll { fix.date.timeIntervalSince($0.date) > Self.fixLifetime }
        fixes.append(fix)
    }

    /// Counts it if the rider was riding. Without a speed the motion has to do.
    mutating func add(_ candidate: DatedJump, workoutStart: Date) {
        let speed = fixes.last { $0.date <= candidate.takeOff && $0.speed != nil && candidate.takeOff.timeIntervalSince($0.date) <= Self.longestGap }?.speed
        let riding = speed.map { JumpDetector.ramp($0, from: Self.ridingSpeed.none, to: Self.ridingSpeed.full) } ?? 1
        guard candidate.score * riding >= JumpDetector.threshold else { return }
        jumps.append(KiteJump(
            start: candidate.takeOff.timeIntervalSince(workoutStart), height: candidate.height, airTime: candidate.airTime,
            distance: distance(from: candidate.takeOff, to: candidate.landing)
        ))
    }

    /// Metres in a straight line; nil without fixes around both ends, or with a wrong one among them.
    private func distance(from takeOff: Date, to landing: Date) -> Double? {
        guard let start = position(at: takeOff), let end = position(at: landing) else { return nil }
        return start.distance(to: end)
    }

    private func position(at date: Date) -> GPSFix? {
        guard let after = fixes.firstIndex(where: { $0.date >= date }) else { return nil }
        guard after > 0 else { return fixes[after].date == date ? fixes[after] : nil }
        let (first, second) = (fixes[after - 1], fixes[after])
        let gap = second.date.timeIntervalSince(first.date)
        guard gap <= Self.longestGap, first.canReach(second) else { return nil }
        return first.position(towards: second, fraction: date.timeIntervalSince(first.date) / gap)
    }

    /// What is saved with the workout; nil with none.
    var saved: KiteJumps? { KiteJumps(jumps) }
}

/// A jump the motion sensors propose, by date.
nonisolated public struct DatedJump: Equatable, Sendable {
    public let takeOff: Date
    public let landing: Date
    /// Metres.
    public let height: Double
    /// 0...1.
    public let score: Double

    public var airTime: TimeInterval { landing.timeIntervalSince(takeOff) }

    /// `clockStart` is when the sensors' clock was at 0.
    public init(_ candidate: JumpCandidate, clockStart: Date) {
        takeOff = clockStart + candidate.takeOff
        landing = clockStart + candidate.landing
        height = candidate.height
        score = candidate.score
    }
}
