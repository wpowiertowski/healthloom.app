// RunningPeriods.swift
//
// When a workout was running and when it was paused, by the dates its session
// reported.

import Foundation

nonisolated public struct RunningPeriods: Equatable, Sendable {
    private var finished: [DateInterval] = []
    private var runningSince: Date?

    public init() {}

    /// Started or resumed. No effect while already running.
    public mutating func run(from date: Date) {
        if runningSince == nil { runningSince = date }
    }

    /// Paused or ended. No effect while not running.
    public mutating func stop(at date: Date) {
        guard let start = runningSince else { return }
        finished.append(DateInterval(start: start, end: max(date, start)))
        runningSince = nil
    }

    func contains(_ date: Date) -> Bool {
        if let runningSince, date >= runningSince { return true }
        return finished.contains { $0.contains(date) }
    }
}
