// WorkoutModel.swift
//
// One workout from choosing a sport to its summary. The phase carries what
// that phase knows, so a screen can't read a heart rate with no workout
// running, or a summary before one is saved.

import Foundation
import Observation

/// A workout in progress.
nonisolated public struct LiveWorkout: Equatable, Sendable {
    public let sport: WorkoutSport
    public internal(set) var clock: WorkoutClock
    /// The latest reading, in beats per minute; nil until the first.
    public internal(set) var heartRate: Double?
    /// Kilocalories so far; nil until the first reading.
    public internal(set) var activeEnergy: Double?
}

@Observable
public final class WorkoutModel {
    public enum Phase: Equatable {
        case choosing
        case starting(WorkoutSport)
        case active(LiveWorkout)
        case saving(WorkoutSport)
        case finished(WorkoutSummary)
        case failed(WorkoutFailure)
    }

    public private(set) var phase: Phase = .choosing

    private let makeRecorder: () -> any WorkoutRecorder
    @ObservationIgnored private var recorder: (any WorkoutRecorder)?

    /// `makeRecorder` is called once per workout.
    public init(makeRecorder: @escaping () -> any WorkoutRecorder) {
        self.makeRecorder = makeRecorder
    }

    /// Records one workout; returns once it is saved or has failed. No effect
    /// unless a sport is being chosen, so a second tap can't start a second
    /// workout.
    public func run(_ sport: WorkoutSport) async {
        guard phase == .choosing else { return }
        phase = .starting(sport)
        let recorder = makeRecorder()
        self.recorder = recorder
        defer { self.recorder = nil }
        do throws(WorkoutFailure) {
            let events = try await recorder.start(sport)
            // If the stream ends without a stop, save what was recorded.
            var end: Date?
            for await event in events {
                if case .stopped(let date) = event {
                    end = date
                    break
                }
                apply(event, sport: sport)
            }
            // Over before it was running: there is no workout to save.
            if case .starting = phase {
                recorder.discard()
                throw .couldNotStart
            }
            phase = .saving(sport)
            phase = .finished(try await recorder.save(endedAt: end ?? .now))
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
        phase = .saving(live.sport)
        recorder?.stop()
    }

    /// Back to choosing a sport, from a summary or a failure.
    public func done() {
        switch phase {
        case .finished, .failed: phase = .choosing
        case .choosing, .starting, .active, .saving: break
        }
    }

    private func apply(_ event: WorkoutEvent, sport: WorkoutSport) {
        switch (event, phase) {
        case (.running(let date), .starting):
            phase = .active(LiveWorkout(sport: sport, clock: WorkoutClock(startedAt: date)))
        case (.running(let date), .active(var live)):
            live.clock.resume(at: date)
            phase = .active(live)
        case (.paused(let date), .active(var live)):
            live.clock.pause(at: date)
            phase = .active(live)
        case (.heartRate(let rate), .active(var live)):
            live.heartRate = rate
            phase = .active(live)
        case (.activeEnergy(let kilocalories), .active(var live)):
            live.activeEnergy = kilocalories
            phase = .active(live)
        default:
            // A report that arrives while the workout is being saved.
            break
        }
    }
}
