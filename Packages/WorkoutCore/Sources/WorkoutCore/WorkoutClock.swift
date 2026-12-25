// WorkoutClock.swift
//
// A workout's elapsed time without its pauses. A value over dates, not a
// ticking counter: the screen asks for the time at the moment it draws, so
// a dimmed or suspended screen can't make it drift.

import Foundation

nonisolated public struct WorkoutClock: Equatable, Sendable {
    /// The stretches a pause has ended, in order.
    private var stretches: [DateInterval] = []
    private var runningSince: Date?

    /// A clock running since `start`.
    init(startedAt start: Date) {
        runningSince = start
    }

    public var isPaused: Bool { runningSince == nil }

    /// Elapsed time at `date`; never negative, so a frame drawn for a moment
    /// just before the start or resume shows no time running backwards. A
    /// date before a pause, or several, gives the time it was then: a
    /// sensor's reading can arrive late, and a swim's laps come all together.
    public func elapsed(at date: Date) -> TimeInterval {
        let running = runningSince.map { max(date.timeIntervalSince($0), 0) } ?? 0
        return stretches.reduce(running) { total, stretch in
            total + min(max(date.timeIntervalSince(stretch.start), 0), stretch.duration)
        }
    }

    /// No effect while already paused.
    mutating func pause(at date: Date) {
        guard let start = runningSince else { return }
        stretches.append(DateInterval(start: start, end: max(date, start)))
        runningSince = nil
    }

    /// No effect while already running: a second "running" report must not
    /// restart the current stretch.
    mutating func resume(at date: Date) {
        guard isPaused else { return }
        runningSince = date
    }
}
