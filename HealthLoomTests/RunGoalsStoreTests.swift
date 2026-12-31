// RunGoalsStoreTests.swift (WP-156)

import CoreModel
import Foundation
import SyncKit
import Testing
@testable import HealthLoom

@MainActor
@Suite struct RunGoalsStoreTests {
    private final class Wipe { var hasStarted = false }

    // catches: goals gone after a relaunch, or cleared goals coming back.
    @Test func goalsOutliveTheApp() throws {
        let file = temporaryKeptFile()
        defer { file.delete() }
        func store() -> RunGoalsStore { RunGoalsStore(file: file, isWiping: { false }) }
        let goals = RunGoals(pace: .init(320, 340), cadence: nil)
        store().set(goals)
        #expect(store().goals == goals)
        store().set(nil)
        #expect(store().goals == nil)
    }

    // catches: a reply that outlives "Disconnect & wipe" writing goals back,
    // or the wipe unable to clear them.
    @Test func aWipeClearsGoalsForGood() throws {
        let file = temporaryKeptFile()
        defer { file.delete() }
        let wipe = Wipe()
        let store = RunGoalsStore(file: file, isWiping: { wipe.hasStarted })
        let goals = RunGoals(pace: nil, cadence: .init(165, 175))
        store.set(goals)
        wipe.hasStarted = true
        store.set(nil)
        store.set(goals)
        store.suggest(.set(try #require(goals)))
        store.acceptSuggestion()
        #expect(store.goals == nil)
        #expect(RunGoalsStore(file: file).goals == nil)
    }

    // catches: goals, the sets of a strength session (WP-158) or the jumps of a kite session (WP-174), lost between
    // HealthKit's workout and the entry the coach and the Activities tab read.
    @Test func anActivityCarriesWhatTheWatchSaved() {
        let goals = RunGoals(pace: nil, cadence: .init(165, 175))
        let jumps = KiteJumps([KiteJump(start: 60, height: 4, airTime: 3, distance: 20)])
        let workout = WorkoutSummary(
            uuid: UUID(), activityName: "Run", family: .onFoot, start: .now - 900, end: .now, sourceName: "HealthLoom",
            externalID: nil, isAppleWatch: true, runGoals: goals, strengthSets: StrengthSets(sets: [4, 3]), topSpeed: 12, kiteJumps: jumps, isWalk: false, isHealthLoomRecording: false
        )
        let entries = ActivityConsolidator.consolidate(workouts: [workout], supplements: [], removed: RemovedActivities(), foldsByCoverage: true)
        #expect(entries.map(\.runGoals) == [goals])
        #expect(entries.map(\.strengthSets) == [StrengthSets(sets: [4, 3])])
        #expect(entries.map(\.topSpeed) == [12])
        #expect(entries.map(\.kiteJumps) == [jumps])
    }
}
