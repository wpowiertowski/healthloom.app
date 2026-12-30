// LiveWorkout.swift
//
// A workout in progress: its clock and what the sensors have said so far.
// Every figure is optional, because a sensor may not have reported yet or
// may not exist on this watch; the screen shows a dash, never a zero.

import CoreModel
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
    /// The units its figures and splits are in.
    public let units: UnitPreferences
    public let goals: RunGoals?
    /// Sets and exercises; nil for a sport that has none.
    public internal(set) var setLog: SetLog?
    /// Laps and the way to the target; nil out of the pool.
    public private(set) var swim: SwimProgress?
    /// Distance and speed from GPS; nil for a sport that doesn't use them.
    public private(set) var track: GPSTrack?
    /// Nil for a sport without jumps.
    public private(set) var jumps: JumpLog?
    private var strokes: Double?
    /// Strokes by the last wall: those since belong to a lap not yet counted.
    private var strokesAtWall: Double?
    private var lastWall: Date?
    private let startedAt: Date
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

    init(_ plan: WorkoutPlan, startedAt start: Date, units: UnitPreferences, goals: RunGoals? = nil) {
        sport = plan.sport
        self.units = units
        self.goals = goals
        switch plan {
        case .running: break
        case .strength: setLog = SetLog()
        case .poolSwim(let swim): self.swim = SwimProgress(swim)
        case .kiteFoil:
            track = GPSTrack()
            jumps = JumpLog()
        }
        startedAt = start
        clock = WorkoutClock(startedAt: start)
        splits = SplitTracker(length: units.distance.meters)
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

    /// Where the current pace falls on its goal's track, 0 (fast) to 1
    /// (slow), the middle third being the goal; nil without a goal or a pace.
    public func pacePosition(at date: Date) -> Double? {
        guard let band = goals?.pace, let speed = speed.value(at: date), speed >= WorkoutFormat.slowestSpeed else { return nil }
        return band.position(of: 1000 / speed)
    }

    /// The same for cadence, 0 (low) to 1 (high).
    public func cadencePosition(at date: Date) -> Double? {
        guard let band = goals?.cadence, let cadence = cadence.value(at: date) else { return nil }
        return band.position(of: cadence)
    }

    /// Its figures so far, as a summary: what the wearer judges it by before
    /// it is saved.
    public func summary(at date: Date) -> WorkoutSummary {
        WorkoutSummary(
            sport: sport, duration: clock.elapsed(at: date), averageHeartRate: averageHeartRate, activeEnergy: activeEnergy,
            distance: distance, sets: setLog?.sets, topSpeed: track?.topSpeed, swim: swim,
            jumps: jumps?.saved
        )
    }

    /// Time since the last set; nil before the first.
    public func sinceLastSet(at date: Date) -> TimeInterval? {
        setLog?.sinceLastSet(at: clock.elapsed(at: date))
    }

    /// When the swim's target is, or was, reached.
    public func swimFinish(at date: Date) -> SwimProgress.Finish? {
        swim?.finish(at: clock.elapsed(at: date))
    }

    /// Strokes per lap over the swim; nil before the first lap.
    public var strokesPerLap: Double? {
        guard let strokesAtWall, let laps = swim?.laps, laps > 0 else { return nil }
        return strokesAtWall / Double(laps)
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
        case .strokes(let total):
            strokes = total
            // The last lap's own, reported after it.
            if let lastWall, date <= lastWall { strokesAtWall = total }
        case .laps(let laps):
            guard let last = laps.last, laps.count > swim?.laps ?? 0 else { return }
            swim?.update(walls: laps.map { clock.elapsed(at: $0.end) }, lastLap: last.duration)
            strokesAtWall = strokes
            lastWall = last.end
        case .fix(let fix):
            guard var track else { return }
            track.add(fix) { [clock] since in
                // Less workout time than time between them: a pause.
                clock.elapsed(at: fix.date) - clock.elapsed(at: since) < fix.date.timeIntervalSince(since) - 0.01
            }
            self.track = track
            jumps?.add(fix)
            distance = track.distance
            distanceElapsed = clock.elapsed(at: fix.date)
        case .jump(let jump):
            // The sensors keep going through a pause.
            guard clock.elapsed(at: jump.landing) - clock.elapsed(at: jump.takeOff) > jump.airTime - 0.01 else { return }
            let startedAt = startedAt
            jumps?.add(jump, workoutStart: startedAt)
        case .altitude(let value):
            // The barometer keeps reporting through a pause.
            guard !clock.isPaused else { return }
            var climb = climb ?? ClimbTracker()
            climb.update(altitude: value, at: date)
            self.climb = climb
        }
    }
}
