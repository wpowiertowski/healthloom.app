// RunGoalsStore.swift
//
// WP-156: the run goals the coach set, on this iPhone. The coach's tool
// writes them, the Coach tab shows them, and `WatchLink` sends them to the
// watch. Device-local: they are not in iCloud's settings record.

import CoreModel
import Foundation
import Observation

@MainActor
@Observable
final class RunGoalsStore {
    static let defaultsKey = "coach.runGoals"

    private let defaults: UserDefaults
    private let isWiping: @MainActor () -> Bool
    private(set) var goals: RunGoals?

    init(defaults: UserDefaults = .standard, isWiping: @escaping @MainActor () -> Bool = { WipeQuiesce.isLatched }) {
        self.defaults = defaults
        self.isWiping = isWiping
        goals = defaults.data(forKey: Self.defaultsKey).flatMap { try? JSONDecoder().decode(RunGoals.self, from: $0) }
    }

    /// Clearing always works. New goals are refused once a wipe has started:
    /// a reply still running would write them back after everything is
    /// deleted, and the next launch would send them to the watch.
    func set(_ goals: RunGoals?) {
        guard goals == nil || !isWiping() else { return }
        self.goals = goals
        defaults.set(goals.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.defaultsKey)
    }
}
