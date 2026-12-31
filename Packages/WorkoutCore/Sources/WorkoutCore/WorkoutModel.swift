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
        /// Ended by the wearer, who now says whether to keep it. The clock
        /// stands still.
        case ended(LiveWorkout)
        /// With the workout as it stood when it ended.
        case saving(LiveWorkout)
        case discarding(WorkoutSport)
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
    private let untilSavedUnasked: @Sendable () async throws -> Void
    @ObservationIgnored private var recorder: (any WorkoutRecorder)?

    /// What moves a workout along, in the order it happened.
    private enum Signal {
        case event(WorkoutEvent)
        /// No more reports: the session is over.
        case eventsOver
        /// The phase says how.
        case answered
    }
    /// The workout under way.
    @ObservationIgnored private var signals: AsyncStream<Signal>.Continuation?
    /// Saves an ended workout nobody answers about.
    @ObservationIgnored private var unasked: Task<Void, any Error>?

    /// How long an ended workout waits for an answer before it is saved: a
    /// forgotten question must not cost the workout.
    public static let saveUnaskedAfter: Duration = .seconds(300)

    /// `makeRecorder` is called once per workout; `untilSavedUnasked` returns
    /// when `saveUnaskedAfter` has passed.
    public init(
        settings: WatchSettings,
        untilSavedUnasked: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: WorkoutModel.saveUnaskedAfter) },
        makeRecorder: @escaping () -> any WorkoutRecorder
    ) {
        self.settings = settings
        self.untilSavedUnasked = untilSavedUnasked
        self.makeRecorder = makeRecorder
    }

    /// Takes what the iPhone sent, for the next workout.
    public func receive(_ settings: WatchSettings) {
        self.settings = settings
    }

    /// Records one workout; returns once it is saved, discarded or has failed. No effect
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
        let (stream, signals) = AsyncStream.makeStream(of: Signal.self)
        self.signals = signals
        var reports: Task<Void, Never>?
        defer {
            reports?.cancel()
            unasked?.cancel()
            unasked = nil
            self.recorder = nil
            self.signals = nil
        }
        do throws(WorkoutFailure) {
            let events = try await recorder.start(plan, goals: goals)
            reports = Task {
                for await event in events { signals.yield(.event(event)) }
                signals.yield(.eventsOver)
            }
            var end: Date?
            // A workout is saved once it has stopped, and, if the wearer
            // ended it, they want it. If the session goes away first (another
            // app started a workout) there is no more time to answer.
            waiting: for await signal in stream {
                switch signal {
                case .event(.stopped(let date)):
                    end = date
                    if case .ended = phase { continue }
                    break waiting
                case .event(let event):
                    apply(event, plan: plan, units: settings.units, goals: goals)
                case .eventsOver:
                    break waiting
                case .answered:
                    // Discarding needs no stop to wait for.
                    if case .discarding = phase { break waiting }
                    if end != nil { break waiting }
                }
            }
            if case .discarding = phase {
                recorder.discard()
                phase = .choosing
                return
            }
            // Over before it was running: there is no workout to save.
            guard let live = phase.workout else {
                recorder.discard()
                throw .couldNotStart
            }
            phase = .saving(live)
            let summary = try await recorder.save(
                endedAt: end ?? .now, sets: live.setLog?.sets, gps: live.track?.figures, jumps: live.jumps?.saved
            )
            phase = .finished(summary, settings.units)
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

    /// Ends the workout, to be saved or discarded. The phase moves on at
    /// once, so a second tap can't stop it twice.
    public func end(at date: Date = .now) {
        guard case .active(var live) = phase else { return }
        live.pause(at: date)
        phase = .ended(live)
        recorder?.stop()
        unasked = Task { [weak self, untilSavedUnasked] in
            try await untilSavedUnasked()
            try Task.checkCancellation()
            self?.save()
        }
    }

    /// The first answer counts: it changes the phase.
    public func save() {
        guard case .ended(let live) = phase else { return }
        phase = .saving(live)
        signals?.yield(.answered)
    }

    public func discard() {
        guard case .ended(let live) = phase else { return }
        phase = .discarding(live.sport)
        signals?.yield(.answered)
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
        case .choosing, .starting, .active, .ended, .saving, .discarding: break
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
        case (.pauseOrResumeRequested, .active(let live)):
            live.clock.isPaused ? resume() : pause()
        case (.reading(let reading, let date), .active(var live)):
            live.take(reading, at: date)
            phase = .active(live)
        default:
            // A report that arrives once the workout has ended.
            break
        }
    }
}

private extension WorkoutModel.Phase {
    /// The workout under way, or ended and not yet saved.
    var workout: LiveWorkout? {
        switch self {
        case .active(let live), .ended(let live), .saving(let live): live
        case .choosing, .starting, .discarding, .finished, .failed: nil
        }
    }
}
