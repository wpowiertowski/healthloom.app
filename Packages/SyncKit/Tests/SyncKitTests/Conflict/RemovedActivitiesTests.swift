// RemovedActivitiesTests.swift
//
// WP-168: what belongs to an activity the user removed, the stored list, and
// the filter that keeps its Google session from being imported again.

#if canImport(HealthKit)
import CoreModel
import Foundation
import GoogleHealthClient
import Testing
@testable import SyncKit

@Suite struct RemovedActivitiesTests {
    static let run = UUID()
    static func at(_ minutes: Double) -> Date { Date(timeIntervalSince1970: 1_780_000_000 + minutes * 60) }

    static let recording = RemovedActivity(
        workoutUUID: run, sessionIDs: ["folded"], start: at(0), end: at(40), tookOverSessions: true
    )

    static let imported = RemovedActivity(
        workoutUUID: UUID(), sessionIDs: ["imported"], start: at(100), end: at(130), tookOverSessions: false
    )

    // catches: a removed workout still listed, or an import written again
    // under a new HealthKit ID coming back.
    @Test func aRemovedWorkoutIsKnownByItsIDAndItsSession() {
        let removed = RemovedActivities([Self.recording, Self.imported])
        #expect(removed.containsWorkout(Self.run, externalID: nil))
        #expect(removed.containsWorkout(UUID(), externalID: "imported"))
        #expect(!removed.containsWorkout(UUID(), externalID: "other"))
        #expect(!removed.containsWorkout(UUID(), externalID: nil))
    }

    // catches: the Fitbit's copy of a deleted watch run, synced later, coming
    // back as a workout of its own -- or a different session going with it.
    @Test func aSessionGoesWithTheWorkoutThatTookItOver() {
        let removed = RemovedActivities([Self.recording, Self.imported])
        func contains(_ id: String, linked: UUID? = nil, from: Double, to: Double, folds: Bool = true) -> Bool {
            removed.containsSession(id, linkedWorkoutUUID: linked, start: Self.at(from), end: Self.at(to), foldsByCoverage: folds)
        }
        #expect(contains("folded", from: 500, to: 510, folds: false))
        #expect(contains("late", linked: Self.run, from: 2, to: 41, folds: false))
        #expect(contains("late", from: 2, to: 41))
        #expect(!contains("late", from: 2, to: 41, folds: false))
        #expect(!contains("late", from: 60, to: 90))
        // One that recorded more than the workout, or a neighbour, is a
        // workout of its own, whatever it's linked to.
        #expect(!contains("longer", linked: Self.run, from: 0, to: 85))
        #expect(!contains("neighbour", from: 41, to: 48))
        // Another workout's.
        #expect(!contains("late", linked: UUID(), from: 2, to: 41))
        // An import took over nothing: another recording of that time stays.
        #expect(!contains("other", from: 100, to: 130))
    }

    // catches: the list lost between launches, or one deletion replacing the last.
    @Test func theListIsStored() throws {
        let suite = "removed-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let stored = UserDefaultsRemovedActivities(defaults: defaults)
        stored.add(Self.imported)
        stored.add(Self.recording)
        #expect(UserDefaultsRemovedActivities(defaults: defaults).removedActivities().all == [Self.imported, Self.recording])
    }

    private struct Fixed: RemovedActivitiesReading {
        let activities: RemovedActivities
        nonisolated func removedActivities() -> RemovedActivities { activities }
    }

    // catches: a deleted Google session written back to Apple Health by the
    // next sync or a history walk, or every session dropped.
    @Test(arguments: [("session", 0), ("another", 1)])
    func aDeletedSessionIsNotImportedAgain(deleted: String, expected: Int) async throws {
        let harness = try WatchConflictResolverTests.makeHarness(windows: [])
        let point = TypeMapperFixtures.exercisePoint(
            id: "session", start: WatchConflictResolverTests.at("10:02:00"), end: WatchConflictResolverTests.at("10:43:00")
        )
        let removed = RemovedActivity(
            workoutUUID: nil, sessionIDs: [deleted], start: point.start, end: point.end, tookOverSessions: false
        )
        harness.mock.setPage(type: .exercise, pageToken: nil, page: Page(points: [point], nextPageToken: nil))
        let engine = SyncEngine(
            client: harness.mock,
            writer: HealthKitWriter(store: harness.store, workoutBuilderFactory: harness.builderFactory),
            modelContainer: harness.container, clock: harness.clock,
            conflictFilter: RemovedActivityFilter(
                after: IdentityConflictFilter(), removed: Fixed(activities: RemovedActivities([removed])),
                watchPriority: AlwaysOnWatchPriorityPreference()
            )
        )
        let outcome = await engine.sync(type: .exercise)
        #expect(outcome.itemCount == expected)
        #expect(harness.builderFactory.requestedActivityTypes.count == expected)
        #expect(try WatchConflictResolverTests.localSamples(harness.container).isEmpty)
    }

    // catches: a session that belongs to a workout still in Apple Health lost
    // with the removed copy of that workout, or the watch-priority filter's
    // links and count swallowed.
    @Test func aSessionOfAWorkoutStillThereStaysWithIt() async throws {
        let coverage = StubWatchCoverageProvider()
        coverage.windows = [WatchConflictResolverTests.morningRunWindow()]
        let filter = RemovedActivityFilter(
            after: WatchConflictResolver(
                coverageProvider: coverage, writer: HealthKitWriter(store: MockHealthStore()),
                preference: AlwaysOnWatchPriorityPreference()
            ),
            removed: Fixed(activities: RemovedActivities([RemovedActivity(
                workoutUUID: UUID(), sessionIDs: ["session"], start: WatchConflictResolverTests.at("10:02:00"),
                end: WatchConflictResolverTests.at("10:43:00"), tookOverSessions: true
            )])), watchPriority: AlwaysOnWatchPriorityPreference()
        )
        let point = TypeMapperFixtures.exercisePoint(
            id: "session", start: WatchConflictResolverTests.at("10:02:00"), end: WatchConflictResolverTests.at("10:43:00")
        )
        try await filter.beginRun(type: .exercise, windowStart: point.start, windowEnd: point.end)
        _ = await filter.resolve(TypeMapper.map(point), for: point)
        #expect(await filter.drainDeferredSessionLinks(for: .exercise) == ["session": WatchConflictResolverTests.watchWorkoutUUID])
        #expect(await filter.drainSuppressedCount(for: .exercise) == 1)
    }
}
#endif
