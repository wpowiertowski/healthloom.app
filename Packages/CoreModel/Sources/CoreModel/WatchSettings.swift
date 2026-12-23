// WatchSettings.swift
//
// WP-156: what the iPhone tells the watch app. Sent whole each time as
// WatchConnectivity's application context, which keeps only the latest and
// hands it over when the watch next wakes, so there is nothing to merge.

import Foundation

nonisolated public struct WatchSettings: Codable, Equatable, Sendable {
    public var units: UnitPreferences
    /// Nil when the coach has set none.
    public var goals: RunGoals?

    public init(units: UnitPreferences, goals: RunGoals?) {
        self.units = units
        self.goals = goals
    }

    private static let key = "settings"

    public func applicationContext() throws -> [String: Data] {
        [Self.key: try JSONEncoder().encode(self)]
    }

    /// Nil when there is none yet, or it is from a version this one can't
    /// read: the watch then keeps what it has.
    public init?(applicationContext: [String: Any]) {
        guard let data = applicationContext[Self.key] as? Data,
              let settings = try? JSONDecoder().decode(Self.self, from: data)
        else { return nil }
        self = settings
    }
}
