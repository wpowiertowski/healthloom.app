// LiveWorkout.swift
//
// A workout in progress: its clock and what the sensors have said so far.
// Every figure is optional, because a sensor may not have reported yet or
// may not exist on this watch; the screen shows a dash, never a zero.

import Foundation

nonisolated public struct LiveWorkout: Equatable, Sendable {
    /// A heart rate older than this isn't live: the watch has lost the
    /// wrist. Longer than `RollingReading`'s window, because the sensor can
    /// go several seconds between readings.
    static let heartRateLifetime: TimeInterval = 30

    private struct DatedValue: Equatable {
        let value: Double
        let date: Date
    }

    public let sport: WorkoutSport
    public private(set) var clock: WorkoutClock
    private var latestHeartRate: DatedValue?
    public private(set) var averageHeartRate: Double?
    private var latestZone: Int?
    /// Kilocalories so far.
    public private(set) var activeEnergy: Double?
    /// Metres so far.
    public private(set) var distance: Double?
    /// Workout time of the last distance report.
    private var distanceElapsed: TimeInterval = 0
    public private(set) var speed = RollingReading()
    public private(set) var cadence = RollingReading()
    public private(set) var strideLength = RollingReading()
    public private(set) var power = RollingReading()
    public private(set) var splits: SplitTracker
    /// Nil until the barometer has reported.
    private var climb: ClimbTracker?

    init(sport: WorkoutSport, startedAt start: Date, splitLength: Double) {
        self.sport = sport
        clock = WorkoutClock(startedAt: start)
        splits = SplitTracker(length: splitLength)
    }

    /// Metres climbed so far.
    public var climbed: Double? { climb?.climbed }

    /// Beats per minute; nil before a reading and once the last is too old.
    public func heartRate(at date: Date) -> Double? {
        guard let latestHeartRate, date.timeIntervalSince(latestHeartRate.date) < Self.heartRateLifetime else { return nil }
        return latestHeartRate.value
    }

    /// Counted from 1. HealthKit reports only a change of zone, so it lives
    /// as long as the heart rate it goes with.
    public func heartRateZone(at date: Date) -> Int? {
        heartRate(at: date) == nil ? nil : latestZone
    }

    /// Metres per second over the whole workout, as of the last distance
    /// report: against the time now, it would slow down between reports.
    public var averageSpeed: Double? {
        WorkoutPace.averageSpeed(distance: distance, duration: distanceElapsed)
    }

    /// Time in the current split.
    public func currentSplit(at date: Date) -> TimeInterval {
        splits.current(at: clock.elapsed(at: date))
    }

    mutating func pause(at date: Date) {
        clock.pause(at: date)
    }

    mutating func resume(at date: Date) {
        clock.resume(at: date)
        climb?.rebase()
    }

    mutating func take(_ reading: WorkoutReading, at date: Date) {
        switch reading {
        case .heartRate(let value): latestHeartRate = DatedValue(value: value, date: date)
        case .averageHeartRate(let value): averageHeartRate = value
        case .heartRateZone(let value): latestZone = value
        case .activeEnergy(let value): activeEnergy = value
        case .distance(let total):
            distance = total
            distanceElapsed = clock.elapsed(at: date)
            splits.update(distance: total, at: distanceElapsed)
        case .speed(let value): speed.add(value, at: date)
        case .cadence(let value): cadence.add(value, at: date)
        case .strideLength(let value): strideLength.add(value, at: date)
        case .power(let value): power.add(value, at: date)
        case .altitude(let value):
            // The barometer keeps reporting through a pause.
            guard !clock.isPaused else { return }
            var climb = climb ?? ClimbTracker()
            climb.update(altitude: value, at: date)
            self.climb = climb
        }
    }
}
