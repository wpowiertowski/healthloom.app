// WorkoutClock.swift
//
// A workout's elapsed time without its pauses. A value over dates, not a
// ticking counter: the screen asks for the time at the moment it draws, so
// a dimmed or suspended screen can't make it drift.

import Foundation

nonisolated public struct WorkoutClock: Equatable, Sendable {
    private var accumulated: TimeInterval = 0
    private var runningSince: Date?

    /// A clock running since `start`.
    init(startedAt start: Date) {
        runningSince = start
    }

    public var isPaused: Bool { runningSince == nil }

    /// Elapsed time at `date`; never negative, so a frame drawn for a moment
    /// just before the start or resume shows no time running backwards.
    public func elapsed(at date: Date) -> TimeInterval {
        guard let runningSince else { return accumulated }
        return accumulated + max(date.timeIntervalSince(runningSince), 0)
    }

    /// No effect while already paused.
    mutating func pause(at date: Date) {
        accumulated = elapsed(at: date)
        runningSince = nil
    }

    /// No effect while already running: a second "running" report must not
    /// restart the current stretch.
    mutating func resume(at date: Date) {
        guard isPaused else { return }
        runningSince = date
    }
}
