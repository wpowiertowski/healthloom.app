// WorkoutPlan.swift
//
// What to record: the sport, and what it needs to know before it starts.

import CoreModel
import Foundation

nonisolated public enum WorkoutPlan: Equatable, Sendable {
    case running
    case strength
    case poolSwim(PoolSwim)
    case kiteFoil

    public var sport: WorkoutSport {
        switch self {
        case .running: .running
        case .strength: .strength
        case .poolSwim: .poolSwimming
        case .kiteFoil: .kiteFoil
        }
    }

    /// Whether it takes place outdoors, and is followed by GPS.
    public var usesGPS: Bool {
        switch self {
        case .running, .kiteFoil: true
        case .strength, .poolSwim: false
        }
    }

    /// Whether its raw motion can be recorded, to study jumps with.
    public var hasMotionTrace: Bool {
        switch self {
        case .kiteFoil: true
        case .running, .strength, .poolSwim: false
        }
    }
}

/// A pool swim, chosen before the start (WP-159). The pool's length can't be
/// guessed: laps, distance and pace are all counted in it.
nonisolated public struct PoolSwim: Equatable, Sendable {
    /// Metres.
    public let poolLength: Double
    /// Metres; nil to swim without one.
    public let target: Double?

    public init(poolLength: Double, target: Double?) {
        self.poolLength = poolLength
        self.target = target
    }

    /// Lengths it takes to reach the target. A pool of a third of 100, or one
    /// in yards, adds up to a hair under its target in floating point: that
    /// is rounding, not a length still to swim.
    var targetLaps: Int? {
        target.map { max(Int((($0 - 0.01) / poolLength).rounded(.up)), 1) }
    }

    /// Pool lengths to choose from, in the unit. A third of 100 is written
    /// out so that three of them make it.
    public static func poolLengths(in unit: PoolDistanceUnit) -> [Double] {
        switch unit {
        case .meters: [15, 50.0 / 3, 18, 20, 22, 25, 30, 100.0 / 3, 50]
        case .yards: [15, 18, 20, 25, 100.0 / 3, 50]
        }
    }

    /// Target distances to choose from, in the unit.
    public static let targets: [Double] = Array(stride(from: 100, through: 5000, by: 100))
}
