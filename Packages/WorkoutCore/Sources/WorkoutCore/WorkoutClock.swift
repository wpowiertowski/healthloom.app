// WorkoutClock.swift
//
// A workout's elapsed time without its pauses. A value over dates, not a
// ticking counter: the screen asks for the time at the moment it draws, so
// a dimmed or suspended screen can't make it drift.

import Foundation

nonisolated public struct WorkoutClock: Equatable, Sendable {
    /// Time up to the last pause.
    private var accumulated: TimeInterval = 0
    private var runningSince: Date?
    /// The stretch the last pause ended.
    private var lastStretch: DateInterval?

    /// A clock running since `start`.
    init(startedAt start: Date) {
        runningSince = start
    }

    public var isPaused: Bool { runningSince == nil }

    /// Elapsed time at `date`; never negative, so a frame drawn for a moment
    /// just before the start or resume shows no time running backwards. A
    /// date before the last pause gives the time it was then: a sensor's
    /// reading can arrive after the pause that followed it.
    public func elapsed(at date: Date) -> TimeInterval {
        if let runningSince, date >= runningSince {
            return accumulated + date.timeIntervalSince(runningSince)
        }
        guard let lastStretch else { return accumulated }
        let before = lastStretch.end.timeIntervalSince(date)
        return accumulated - min(max(before, 0), lastStretch.duration)
    }

    /// No effect while already paused.
    mutating func pause(at date: Date) {
        guard let start = runningSince else { return }
        let end = max(date, start)
        accumulated += end.timeIntervalSince(start)
        lastStretch = DateInterval(start: start, end: end)
        runningSince = nil
    }

    /// No effect while already running: a second "running" report must not
    /// restart the current stretch.
    mutating func resume(at date: Date) {
        guard isPaused else { return }
        runningSince = date
    }
}
