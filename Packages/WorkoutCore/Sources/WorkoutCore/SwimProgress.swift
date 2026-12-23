// SwimProgress.swift
//
// WP-159: laps, pace and the predicted finish of a pool swim. A lap is one
// length of the pool, as HealthKit counts them. Everything is worked out from
// the wall: between laps the watch doesn't know where in the pool you are.

import Foundation

nonisolated public struct SwimProgress: Equatable, Sendable {
    public enum Finish: Equatable, Sendable {
        /// Workout time at which the target will be reached.
        case predicted(TimeInterval)
        /// Workout time at which it was.
        case reached(TimeInterval)
    }

    public let swim: PoolSwim
    /// Workout time at each wall, in order.
    private var walls: [TimeInterval] = []
    /// Swimming time of the last lap, without a rest before it.
    public private(set) var lastLap: TimeInterval?

    init(_ swim: PoolSwim) {
        self.swim = swim
    }

    /// A finished swim, its walls at these workout times.
    public init(_ swim: PoolSwim, walls: [TimeInterval]) {
        self.swim = swim
        self.walls = walls
    }

    public var laps: Int { walls.count }

    /// Metres swum, to the last wall.
    public var distance: Double { Double(laps) * swim.poolLength }

    /// Metres per second to the last wall, rests included: that is the pace a
    /// finish time follows from. Nil before the first.
    public var averageSpeed: Double? {
        guard let last = walls.last, last > 0 else { return nil }
        return distance / last
    }

    /// Metres left to the target; nil without one.
    public var remaining: Double? {
        swim.target.map { max($0 - distance, 0) }
    }

    /// When the target is, or was, reached; nil without a target or a pace.
    /// A swim ends at a wall, so it is the first one at or past the target.
    /// Late for the next wall -- resting, say -- the finish moves back with
    /// every second, rather than stand still and jump at the next lap.
    public func finish(at elapsed: TimeInterval) -> Finish? {
        guard let targetLaps = swim.targetLaps else { return nil }
        if laps >= targetLaps { return .reached(walls[targetLaps - 1]) }
        guard let last = walls.last, let averageSpeed else { return nil }
        let lap = swim.poolLength / averageSpeed
        return .predicted(last + Double(targetLaps - laps) * lap + max(elapsed - last - lap, 0))
    }

    /// Takes every wall so far, the last reached after `duration` of
    /// swimming. A count that didn't grow changes nothing.
    mutating func update(walls: [TimeInterval], lastLap duration: TimeInterval) {
        guard walls.count > laps else { return }
        self.walls = walls
        lastLap = duration
    }
}
