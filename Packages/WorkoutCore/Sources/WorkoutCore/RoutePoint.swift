// RoutePoint.swift
//
// Which GPS fixes belong on a workout's route.

import Foundation

nonisolated public struct RoutePoint: Equatable, Sendable {
    /// Apple's limit for a route ("Creating a workout route").
    static let worstAccuracy: Double = 50

    public let date: Date
    /// Metres; negative when the position isn't valid.
    public let horizontalAccuracy: Double

    public init(date: Date, horizontalAccuracy: Double) {
        self.date = date
        self.horizontalAccuracy = horizontalAccuracy
    }

    /// Whether it was taken while the workout ran. Judged by the fix's own
    /// time, not its arrival: fixes can wait while the app is suspended and
    /// come in a batch, after the pause or resume that followed them. This
    /// also drops the last known fix that location services open with, which
    /// can be from before the workout and a drive away.
    public func belongs(to periods: RunningPeriods) -> Bool {
        periods.contains(date) && (0...Self.worstAccuracy).contains(horizontalAccuracy)
    }
}
