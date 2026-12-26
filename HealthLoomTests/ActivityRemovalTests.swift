// ActivityRemovalTests.swift
//
// WP-168: what deleting an activity takes with it and remembers. The Apple
// Health calls themselves are thin and were checked on paired simulators.

import CoreModel
import Foundation
import SyncKit
import Testing
@testable import HealthLoom

@MainActor
@Suite struct ActivityRemovalTests {
    private typealias Fixtures = ActivityConsolidatorTests

    private static func entries(
        _ workouts: [WorkoutSummary], _ sessions: [LocalSample] = [], removed: RemovedActivities = RemovedActivities()
    ) -> [ActivityEntry] {
        ActivityConsolidator.consolidate(
            workouts: workouts, supplements: sessions.map(FitbitActivitySupplement.init(sample:)),
            removed: removed, foldsByCoverage: true
        )
    }

    private static var recording: WorkoutSummary {
        var workout = Fixtures.watchWorkout()
        workout.isHealthLoomRecording = true
        return workout
    }

    // catches: offering to delete another app's workout, which Apple Health
    // refuses, or not offering it for one of HealthLoom's own.
    @Test func whoSavedItDecidesWhatRemovingDoes() throws {
        #expect(try #require(Self.entries([Self.recording]).first).removal == .deletesRecording(Fixtures.watchUUID))
        #expect(try #require(Self.entries([Fixtures.fitbitImportedWorkout()]).first).removal == .deletesImport(sessionID: "fitbit-import-1"))
        #expect(try #require(Self.entries([Fixtures.watchWorkout()]).first).removal == nil)
        #expect(try #require(Self.entries([], [Fixtures.deferredSession(linkedTo: nil)]).first).removal == .deletesSession)
    }

    // catches: a folded copy of the Fitbit session, not the one shown under
    // the workout, turning up as an activity once the workout is gone.
    @Test func removingAWorkoutTakesEveryCopyOfItsSession() throws {
        let sessions = [Fixtures.deferredSession(externalID: "a"), Fixtures.deferredSession(externalID: "b")]
        let other = Fixtures.watchWorkout(uuid: UUID(), start: Fixtures.at(18), end: Fixtures.at(19))
        let entry = try #require(Self.entries([Self.recording], sessions).first)
        #expect(entry.removedActivity.sessionIDs == ["a", "b"])
        let left = Self.entries([other], sessions, removed: RemovedActivities([entry.removedActivity]))
        #expect(left.map(\.id) == [other.uuid.uuidString])
    }

    // catches: copies of a session whose workout can't be read coming back
    // one by one as each is deleted.
    @Test func removingAStandaloneSessionTakesItsCopies() throws {
        let sessions = [Fixtures.deferredSession(externalID: "a"), Fixtures.deferredSession(externalID: "b")]
        let entry = try #require(Self.entries([], sessions).first)
        #expect(Self.entries([], sessions, removed: RemovedActivities([entry.removedActivity])).isEmpty)
    }

    // catches: a watch workout started by mistake and stopped after a minute
    // taking the Fitbit's 45-minute run with it, for good.
    @Test func aFalseStartDoesNotTakeTheRealRun() throws {
        var falseStart = Fixtures.watchWorkout(start: Fixtures.at(10), end: Fixtures.at(10.02))
        falseStart.isHealthLoomRecording = true
        let run = Fixtures.deferredSession(start: Fixtures.at(10), end: Fixtures.at(10.75))
        let entry = try #require(Self.entries([falseStart], [run]).first)
        #expect(entry.supplement != nil)
        #expect(entry.removedActivity.sessionIDs.isEmpty)
        #expect(Self.entries([], [run], removed: RemovedActivities([entry.removedActivity])).map(\.id) == ["fitbit-run-1"])
    }

    // catches: deleting one of two recordings of a run taking the Google
    // figures off the one that stays.
    @Test func theRecordingThatStaysKeepsTheSession() throws {
        let other = Fixtures.watchWorkout(uuid: UUID())
        let session = Fixtures.deferredSession()
        let removed = RemovedActivities([try #require(Self.entries([Self.recording], [session]).first).removedActivity])
        let entry = try #require(Self.entries([other], [session], removed: removed).first)
        #expect(entry.supplement?.externalID == "fitbit-run-1")
    }

    @MainActor private final class Calls {
        var recordings: [UUID] = []
        var imports: [String] = []
        var sessions: [Set<String>] = []
    }

    private struct Refused: Error {}

    private static func remover(
        _ calls: Calls, _ removed: UserDefaultsRemovedActivities, refuses: Bool = false, losesSessions: Bool = false
    ) -> ActivityRemover {
        ActivityRemover(
            deleteRecording: { uuid in
                if refuses { throw Refused() }
                calls.recordings.append(uuid)
            },
            deleteImport: { sessionID, _, _ in
                if refuses { throw Refused() }
                calls.imports.append(sessionID)
            },
            deleteStoredSessions: {
                if losesSessions { throw Refused() }
                calls.sessions.append($0)
            },
            removed: removed
        )
    }

    private static func withStore(_ body: (UserDefaultsRemovedActivities) async throws -> Void) async throws {
        let suite = "removal-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try await body(UserDefaultsRemovedActivities(defaults: defaults))
    }

    // catches: a deleted workout not remembered, so the next sync brings it
    // back, its stored Google session left behind, or a copy that arrives
    // later not recognised.
    @Test func whatIsDeletedIsRemembered() async throws {
        try await Self.withStore { store in
            let calls = Calls()
            let recording = try #require(Self.entries([Self.recording], [Fixtures.deferredSession()]).first)
            let imported = try #require(Self.entries([Fixtures.fitbitImportedWorkout()]).first)
            try await Self.remover(calls, store).remove(recording)
            try await Self.remover(calls, store).remove(imported)
            #expect(calls.recordings == [Fixtures.watchUUID])
            #expect(calls.imports == ["fitbit-import-1"])
            #expect(calls.sessions == [["fitbit-run-1"], ["fitbit-import-1"]])
            #expect(store.removedActivities().all == [recording.removedActivity, imported.removedActivity])
            #expect(store.removedActivities().all.map(\.tookOverSessions) == [true, false])
        }
    }

    // catches: a workout gone from HealthLoom but still in Apple Health after
    // a refused delete, or its session lost anyway.
    @Test func aRefusedDeleteChangesNothing() async throws {
        try await Self.withStore { store in
            let calls = Calls()
            for workout in [Self.recording, Fixtures.fitbitImportedWorkout()] {
                let entry = try #require(Self.entries([workout]).first)
                await #expect(throws: Refused.self) { try await Self.remover(calls, store, refuses: true).remove(entry) }
            }
            #expect(store.removedActivities().all.isEmpty)
            #expect(calls.sessions.isEmpty)
        }
    }

    // catches: a failure after the delete bringing the session back as an
    // activity, and calling the delete refused.
    @Test func aFailureAfterTheDeleteKeepsItRemoved() async throws {
        try await Self.withStore { store in
            let entry = try #require(Self.entries([Self.recording], [Fixtures.deferredSession()]).first)
            try await Self.remover(Calls(), store, losesSessions: true).remove(entry)
            #expect(Self.entries([], [Fixtures.deferredSession()], removed: store.removedActivities()).isEmpty)
        }
    }
}
