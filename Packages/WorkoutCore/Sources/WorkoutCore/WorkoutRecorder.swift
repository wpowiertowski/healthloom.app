// WorkoutRecorder.swift
//
// The seam to HealthKit, GPS and the motion sensors (AGENTS.md §2: seams at I/O boundaries only). One
// recorder records one workout. It reports what the system says happened;
// `WorkoutModel` never assumes a request took effect, because the wearer can
// also pause with the watch's buttons and the system can stop a workout.

import CoreModel
import Foundation

public protocol WorkoutRecorder: AnyObject {
    /// Asks for Apple Health access if needed (for a run, location and motion
    /// too), starts the workout, and returns its reports. The stream ends after `.stopped`.
    /// `goals` are saved with the workout.
    func start(_ sport: WorkoutSport, goals: RunGoals?) async throws(WorkoutFailure) -> AsyncStream<WorkoutEvent>
    func pause()
    func resume()
    /// Stops the workout; `.stopped` follows on the stream.
    func stop()
    /// Saves the stopped workout to Apple Health, with its sets if it has any.
    func save(endedAt end: Date, sets: StrengthSets?) async throws(WorkoutFailure) -> WorkoutSummary
    /// Ends the session and saves nothing: the workout never got going.
    func discard()
}

nonisolated public enum WorkoutEvent: Equatable, Sendable {
    /// The workout started or resumed.
    case running(at: Date)
    case paused(at: Date)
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

    /// Metres per second; nil when the workout was too short to say.
    public var averageSpeed: Double? {
        WorkoutPace.averageSpeed(distance: distance, duration: duration)
    }

    public init(
        sport: WorkoutSport, duration: TimeInterval, averageHeartRate: Double?, activeEnergy: Double?, distance: Double?,
        sets: StrengthSets? = nil
    ) {
        self.sport = sport
        self.duration = duration
        self.averageHeartRate = averageHeartRate
        self.activeEnergy = activeEnergy
        self.distance = distance
        self.sets = sets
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
