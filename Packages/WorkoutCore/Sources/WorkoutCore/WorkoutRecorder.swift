// WorkoutRecorder.swift
//
// The seam to HealthKit, GPS and the motion sensors (AGENTS.md §2: seams at I/O boundaries only). One
// recorder records one workout. It reports what the system says happened;
// `WorkoutModel` never assumes a request took effect, because the system can
// also stop a workout.

import CoreModel
import Foundation

public protocol WorkoutRecorder: AnyObject {
    /// Asks for Apple Health access if needed (for a sport followed by GPS,
    /// location too, and for one that uses the motion sensors, motion), starts the workout, and returns its reports. The stream ends when the session does, stopped or not.
    /// `goals` are saved with the workout.
    func start(_ plan: WorkoutPlan, goals: RunGoals?) async throws(WorkoutFailure) -> AsyncStream<WorkoutEvent>
    func pause()
    func resume()
    /// Stops the workout and its sensors; `.stopped` follows on the stream.
    func stop()
    /// Saves the stopped workout to Apple Health, with its sets, its GPS
    /// figures and its jumps if it has any.
    func save(endedAt end: Date, sets: StrengthSets?, gps: GPSFigures?, jumps: KiteJumps?) async throws(WorkoutFailure) -> WorkoutSummary
    /// Ends the session and saves nothing.
    func discard()
}

nonisolated public enum WorkoutEvent: Equatable, Sendable {
    /// The workout started or resumed.
    case running(at: Date)
    case paused(at: Date)
    /// The wearer pressed the watch's two buttons together. The system leaves
    /// it to the app to pause or resume.
    case pauseOrResumeRequested
    case reading(WorkoutReading, at: Date)
    /// The workout is over, whoever ended it.
    case stopped(at: Date)
}

/// One figure from the watch's sensors, in its canonical unit.
nonisolated public enum WorkoutReading: Equatable, Sendable {
    /// Beats per minute.
    case heartRate(Double)
    /// Beats per minute, over the workout so far.
    case averageHeartRate(Double)
    /// The wearer's heart rate zone, counted from 1.
    case heartRateZone(Int)
    /// Kilocalories so far.
    case activeEnergy(Double)
    /// Metres so far.
    case distance(Double)
    /// Metres per second.
    case speed(Double)
    /// Steps per minute.
    case cadence(Double)
    /// Metres.
    case strideLength(Double)
    /// Watts.
    case power(Double)
    /// Metres above wherever the sensor started.
    case altitude(Double)
    /// Swimming strokes so far.
    case strokes(Double)
    /// Every pool length so far, in order.
    case laps([SwimLap])
    /// Where the wearer is and how fast they move.
    case fix(GPSFix)
    /// What the motion sensors take for a kite jump, some seconds after it.
    case jump(DatedJump)
}

/// One length of the pool.
nonisolated public struct SwimLap: Equatable, Sendable {
    public let end: Date
    /// Swimming time, without a rest before it.
    public let duration: TimeInterval

    public init(end: Date, duration: TimeInterval) {
        self.end = end
        self.duration = duration
    }
}

/// A finished workout's figures, as saved.
nonisolated public struct WorkoutSummary: Equatable, Sendable {
    public let sport: WorkoutSport
    public let duration: TimeInterval
    /// Beats per minute; nil when the watch read none.
    public let averageHeartRate: Double?
    /// Kilocalories; nil when the watch recorded none.
    public let activeEnergy: Double?
    /// Metres; nil when the watch recorded none, as for strength.
    public let distance: Double?
    /// Sets of each exercise of a strength session; nil with none counted.
    public let sets: StrengthSets?
    /// Metres per second, from GPS; nil for a sport it isn't measured in.
    public let topSpeed: Double?
    /// The pool swim, whose laps, distance and pace are these; nil otherwise.
    public let swim: SwimProgress?
    /// A kite session's jumps; nil with none.
    public let jumps: KiteJumps?

    /// Metres per second; nil when the workout was too short to say. A
    /// swim's is to its last wall, as it was on the live screen.
    public var averageSpeed: Double? {
        swim.map(\.averageSpeed) ?? WorkoutPace.averageSpeed(distance: distance, duration: duration)
    }

    public init(
        sport: WorkoutSport, duration: TimeInterval, averageHeartRate: Double?, activeEnergy: Double?, distance: Double?,
        sets: StrengthSets? = nil, topSpeed: Double? = nil, swim: SwimProgress? = nil, jumps: KiteJumps? = nil
    ) {
        self.sport = sport
        self.duration = duration
        self.averageHeartRate = averageHeartRate
        self.activeEnergy = activeEnergy
        self.distance = swim?.distance ?? distance
        self.sets = sets
        self.topSpeed = topSpeed
        self.swim = swim
        self.jumps = jumps
    }
}

/// Why a workout didn't start or wasn't saved. It carries no system error
/// text: the recorder logs that privately.
nonisolated public enum WorkoutFailure: Error, Equatable, Sendable {
    case healthAccessDenied
    case couldNotStart
    case notSaved

    public var message: String {
        switch self {
        case .healthAccessDenied:
            "HealthLoom can't save workouts. On your iPhone, open Health, tap your picture, then Apps, and allow HealthLoom to write workouts."
        case .couldNotStart:
            "The workout didn't start. Try again."
        case .notSaved:
            "This workout couldn't be saved to Apple Health."
        }
    }
}
