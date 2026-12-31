// RunGoalsStore.swift
//
// WP-156: the run goals, on this iPhone. The coach suggests them, the user
// accepts them in the Coach tab (WP-183), and `WatchLink` sends them to the
// watch. Device-local: they are not in iCloud's settings record, nor in
// backups (`KeptFile`, WP-181).

import CoachKit
import CoreModel
import Foundation
import Observation

@MainActor
@Observable
final class RunGoalsStore {
    /// Where they were before WP-181.
    static let retiredDefaultsKey = "coach.runGoals"

    private let file: KeptFile?
    private let isWiping: @MainActor () -> Bool
    private(set) var goals: RunGoals?
    /// The coach's, waiting for the user's answer. In memory: a relaunch
    /// declines it.
    private(set) var suggestion: RunGoalsChange?

    /// `file` nil keeps them in memory only, for UI tests.
    init(file: KeptFile? = .runGoals, isWiping: @escaping @MainActor () -> Bool = { WipeQuiesce.isLatched }) {
        self.file = file
        self.isWiping = isWiping
        goals = file?.read(RunGoals.self)
    }

    /// Clearing always works. New goals are refused once a wipe has started:
    /// a reply still running would write them back after everything is
    /// deleted, and the next launch would send them to the watch.
    func set(_ goals: RunGoals?) {
        guard goals == nil || !isWiping() else { return }
        self.goals = goals
        suggestion = nil
        if let goals { try? file?.write(goals) } else { file?.delete() }
    }

    func suggest(_ change: RunGoalsChange?) {
        suggestion = change
    }

    func acceptSuggestion() {
        switch suggestion {
        case .set(let goals): set(goals)
        case .clear: set(nil)
        case nil: break
        }
    }

    func declineSuggestion() {
        suggestion = nil
    }
}
