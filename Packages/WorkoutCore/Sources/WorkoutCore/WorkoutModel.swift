// WorkoutModel.swift
//
// One workout from choosing a sport to its summary. The phase carries what
// that phase knows, so a screen can't read a heart rate with no workout
// running, or a summary before one is saved.

import CoreModel
import Foundation
import Observation

@Observable
public final class WorkoutModel {
    public enum Phase: Equatable {
        case choosing
        case starting(WorkoutSport)
        case active(LiveWorkout)
        /// With the workout as it stood when it ended.
        case saving(LiveWorkout)
        /// With the units the workout was in.
        case finished(WorkoutSummary, UnitPreferences)
        case failed(WorkoutFailure)
    }

    public private(set) var phase: Phase = .choosing

    /// What the iPhone last sent. A run keeps what it started with: goals
    /// that changed under a runner, or splits that changed length, would
    /// make its figures mean two things.
    public private(set) var settings: WatchSettings
    private let makeRecorder: () -> any WorkoutRecorder
    @ObservationIgnored private var recorder: (any WorkoutRecorder)?

    /// `makeRecorder` is called once per workout.
    public init(settings: WatchSettings, makeRecorder: @escaping () -> any WorkoutRecorder) {
        self.settings = settings
        self.makeRecorder = makeRecorder
    }

    /// Takes what the iPhone sent, for the next workout.
    public func receive(_ settings: WatchSettings) {
        self.settings = settings
    }

    /// Records one workout; returns once it is saved or has failed. No effect
    /// unless a sport is being chosen, so a second tap can't start a second
    /// workout.
    public func run(_ plan: WorkoutPlan) async {
        guard phase == .choosing else { return }
        phase = .starting(plan.sport)
        let settings = settings
        // Only a run has goals.
        let goals = plan == .running ? settings.goals : nil
        let recorder = makeRecorder()
        self.recorder = recorder
        defer { self.recorder = nil }
        do throws(WorkoutFailure) {
            let events = try await recorder.start(plan, goals: goals)
            // If the stream ends without a stop, save what was recorded.
            var end: Date?
            for await event in events {
                if case .stopped(let date) = event {
                    end = date
                    break
                }
                apply(event, plan: plan, units: settings.units, goals: goals)
            }
            // Over before it was running: there is no workout to save.
            guard let live = phase.workout else {
                recorder.discard()
                throw .couldNotStart
            }
            phase = .saving(live)
            phase = .finished(try await recorder.save(endedAt: end ?? .now, sets: live.setLog?.sets, gps: live.track?.figures), settings.units)
        } catch {
            phase = .failed(error)
        }
    }

    public func pause() {
        guard case .active(let live) = phase, !live.clock.isPaused else { return }
        recorder?.pause()
    }

    public func resume() {
        guard case .active(let live) = phase, live.clock.isPaused else { return }
        recorder?.resume()
    }

    /// Ends and saves the workout. The phase moves on at once, so a second
    /// tap can't stop it twice.
    public func end() {
        guard case .active(let live) = phase else { return }
        phase = .saving(live)
        recorder?.stop()
    }

    // MARK: - Strength: sets and exercises, counted by tapping

    public func countSet(at date: Date = .now) {
        guard case .active(let live) = phase else { return }
        log { $0.countSet(at: live.clock.elapsed(at: date)) }
    }
    public func uncountSet() { log { $0.uncountSet() } }
    public func nextExercise() { log { $0.nextExercise() } }
    public func previousExercise() { log { $0.previousExercise() } }

    private func log(_ change: (inout SetLog) -> Void) {
        guard case .active(var live) = phase, var setLog = live.setLog else { return }
        change(&setLog)
        live.setLog = setLog
        phase = .active(live)
    }

    /// Back to choosing a sport, from a summary or a failure.
    public func done() {
        switch phase {
        case .finished, .failed: phase = .choosing
        case .choosing, .starting, .active, .saving: break
        }
    }

    private func apply(_ event: WorkoutEvent, plan: WorkoutPlan, units: UnitPreferences, goals: RunGoals?) {
        switch (event, phase) {
        case (.running(let date), .starting):
            phase = .active(LiveWorkout(plan, startedAt: date, units: units, goals: goals))
        case (.running(let date), .active(var live)):
            live.resume(at: date)
            phase = .active(live)
        case (.paused(let date), .active(var live)):
            live.pause(at: date)
            phase = .active(live)
        case (.reading(let reading, let date), .active(var live)):
            live.take(reading, at: date)
            phase = .active(live)
        default:
            // A report that arrives while the workout is being saved.
            break
        }
    }
}

private extension WorkoutModel.Phase {
    /// The workout under way or just ended.
    var workout: LiveWorkout? {
        switch self {
        case .active(let live), .saving(let live): live
        case .choosing, .starting, .finished, .failed: nil
        }
    }
}
