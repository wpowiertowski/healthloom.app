// WatchConflictResolverTests.swift
//
// WP-12b (implementation-plan.md) "Tests:" line + test-plan.md §2.3, the
// impure half (WatchCoverageIndexTests.swift covers the pure truth table):
// `WatchConflictResolver` installed in a real `SyncEngine`'s conflict-filter
// seam, driven end-to-end with `MockGoogleReconcileClient` +
// `MockHealthStore` + `MockWorkoutBuilderFactory` + `TestSyncClock` +
// injected coverage windows (the simulator cannot fake an Apple Watch
// source -- `StubWatchCoverageProvider` below is exactly the injection
// point test-plan.md §2.3 prescribes). Covers: session deferral with the
// LocalSample link, stream suppression + cumulative split pro-rating
// through the pipeline, retroactive cleanup (samples and workouts,
// including idempotency), toggle-OFF identity, coverage-read-failure
// degradation, Fitbit-only workout import + dedupe, and the suppressed
// count reaching the sync log.

#if canImport(HealthKit)
import CoreModel
import Foundation
import GoogleHealthClient
import HealthKit
import SwiftData
import Testing
@testable import SyncKit

// MARK: - Injection stubs

/// Same `@unchecked Sendable` + `nonisolated(unsafe)` shape as
/// `MockGoogleReconcileClient` (SyncEngine/MockGoogleReconcileClient.swift),
/// for the same strict-conformance-isolation reasons.
final class StubWatchCoverageProvider: WatchCoverageProviding, @unchecked Sendable {
    struct StubError: Error {}

    nonisolated(unsafe) var windows: [WatchCoverageWindow] = []
    nonisolated(unsafe) var shouldThrow = false
    nonisolated(unsafe) private(set) var callCount = 0

    init() {}

    nonisolated func watchWorkoutWindows(start: Date, end: Date) async throws -> [WatchCoverageWindow] {
        callCount += 1
        if shouldThrow { throw StubError() }
        return windows
    }
}

nonisolated struct StubWatchPriorityPreference: WatchPriorityPreferenceReading {
    var enabled: Bool
    nonisolated func isWatchPriorityEnabled() -> Bool { enabled }
}

@Suite struct WatchConflictResolverTests {
    /// Same virtual "now" as `SyncEngineTests` -- the first-sync window
    /// (initialWindow 7 d + lookback 72 h) then reaches back to
    /// 2026-06-30T12:00:00Z, comfortably containing every 2026-07-09
    /// scenario timestamp below.
    static let fixedNow = TypeMapperFixtures.date("2026-07-10T12:00:00Z")

    static func at(_ time: String) -> Date { TypeMapperFixtures.date("2026-07-09T\(time)Z") }

    static let watchWorkoutUUID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!

    /// One watch workout 10:00-10:40 -- the scenario every defer/suppress
    /// test below is framed around. Padded coverage: 09:55-10:45.
    static func morningRunWindow() -> WatchCoverageWindow {
        WatchCoverageWindow(workoutUUID: watchWorkoutUUID, start: at("10:00:00"), end: at("10:40:00"))
    }

    struct Harness {
        let container: ModelContainer
        let clock: TestSyncClock
        let mock: MockGoogleReconcileClient
        let store: MockHealthStore
        let builderFactory: MockWorkoutBuilderFactory
        let coverage: StubWatchCoverageProvider
        let engine: SyncEngine
    }

    static func makeHarness(
        windows: [WatchCoverageWindow],
        preferenceEnabled: Bool = true,
        coverageThrows: Bool = false,
        runRecorder: (any SyncRunRecording)? = nil
    ) throws -> Harness {
        let container = try CoreModel.makeContainer(inMemory: true)
        let clock = TestSyncClock(fixedNow)
        let mock = MockGoogleReconcileClient()
        let store = MockHealthStore()
        let builderFactory = MockWorkoutBuilderFactory()
        let writer = HealthKitWriter(store: store, workoutBuilderFactory: builderFactory)
        let coverage = StubWatchCoverageProvider()
        coverage.windows = windows
        coverage.shouldThrow = coverageThrows
        let resolver = WatchConflictResolver(
            coverageProvider: coverage,
            writer: writer,
            preference: StubWatchPriorityPreference(enabled: preferenceEnabled)
        )
        let engine = SyncEngine(
            client: mock,
            writer: writer,
            modelContainer: container,
            clock: clock,
            conflictFilter: resolver,
            runRecorder: runRecorder
        )
        return Harness(
            container: container, clock: clock, mock: mock, store: store,
            builderFactory: builderFactory, coverage: coverage, engine: engine
        )
    }

    static func localSamples(_ container: ModelContainer) throws -> [LocalSample] {
        let context = ModelContext(container)
        return try context.fetch(FetchDescriptor<LocalSample>())
    }

    // MARK: - Drain frees the run entry (round-7 item 14)

    @Test func drainsFreeTheRunEntry() async throws {
        // The drains' stated purpose is end-of-run cleanup, but they
        // only nilled the index — leaving a permanent shell per type
        // (26 entries × 2 resolvers for app lifetime). After both
        // drains the entry must be gone. Order pinned too: links drain
        // first at every call site, so the recorded link survives;
        // draining count first would drop it (nil entry → [:]).
        let coverage = StubWatchCoverageProvider()
        coverage.windows = [Self.morningRunWindow()]
        let resolver = WatchConflictResolver(
            coverageProvider: coverage,
            writer: HealthKitWriter(store: MockHealthStore()),
            preference: StubWatchPriorityPreference(enabled: true)
        )
        let point = TypeMapperFixtures.exercisePoint(
            id: "fitbit-run-1", start: Self.at("10:02:00"), end: Self.at("10:43:00")
        )
        try await resolver.beginRun(type: .exercise, windowStart: Self.at("10:00:00"), windowEnd: Self.at("11:00:00"))
        #expect(await resolver.trackedRunCount() == 1)
        _ = await resolver.resolve(TypeMapper.map(point), for: point)
        let links = await resolver.drainDeferredSessionLinks(for: .exercise)
        #expect(links.count == 1)
        _ = await resolver.drainSuppressedCount(for: .exercise)
        #expect(await resolver.trackedRunCount() == 0)
    }

    // MARK: - Session deferral (D13.2)

    /// A rower's own app saved this row straight to Apple Health (no watch).
    static func hydrowRowWindow() -> WatchCoverageWindow {
        WatchCoverageWindow(
            workoutUUID: watchWorkoutUUID, start: at("10:00:00"), end: at("10:40:00"), source: .otherApp
        )
    }

    // catches: a Fitbit session written as a second HKWorkout on top of a
    // workout another app (Hydrow) already saved to Apple Health -- the
    // resolver only deferred to Apple Watch workouts (WP-55).
    @Test func sessionOverlappingAnotherAppsWorkoutDefersToIt() async throws {
        let harness = try Self.makeHarness(windows: [Self.hydrowRowWindow()])
        let point = TypeMapperFixtures.exercisePoint(
            id: "fitbit-row-1", start: Self.at("10:01:00"), end: Self.at("10:39:00")
        )
        harness.mock.setPage(type: .exercise, pageToken: nil, page: Page(points: [point], nextPageToken: nil))

        let outcome = await harness.engine.sync(type: .exercise)

        #expect(outcome.status == .ok)
        #expect(outcome.suppressedCount == 1)
        #expect(harness.builderFactory.requestedActivityTypes.isEmpty)
        let samples = try Self.localSamples(harness.container)
        #expect(samples.map(\.externalID) == ["fitbit-row-1"])
        #expect(samples.first?.linkedWatchWorkoutUUID == Self.watchWorkoutUUID)
    }

    // catches: another app's workout suppressing Fitbit heart rate -- Hydrow
    // saves no continuous heart rate, so suppressing it would leave a hole
    // in Apple Health for the whole row (WP-55: other apps win sessions,
    // never streams).
    @Test func heartRateDuringAnotherAppsWorkoutStillImports() async throws {
        let harness = try Self.makeHarness(windows: [Self.hydrowRowWindow()])
        let point = TypeMapperFixtures.heartRatePoint(
            id: "hr-rowing-1", start: Self.at("10:15:00"), end: Self.at("10:15:00"), bpm: 135
        )
        harness.mock.setPage(type: .heartRate, pageToken: nil, page: Page(points: [point], nextPageToken: nil))

        let outcome = await harness.engine.sync(type: .heartRate)

        #expect(outcome.status == .ok)
        #expect(outcome.suppressedCount == 0)
        #expect(harness.store.savedBatches.flatMap { $0 }.count == 1)
    }

    @Test func overlappingExerciseSessionDefersToLocalSampleWithWatchLink() async throws {
        let harness = try Self.makeHarness(windows: [Self.morningRunWindow()])
        // Fitbit auto-detected the same run, slightly offset: 10:02-10:43.
        let point = TypeMapperFixtures.exercisePoint(
            id: "fitbit-run-1", start: Self.at("10:02:00"), end: Self.at("10:43:00")
        )
        harness.mock.setPage(type: .exercise, pageToken: nil, page: Page(points: [point], nextPageToken: nil))

        let outcome = await harness.engine.sync(type: .exercise)

        #expect(outcome.status == .ok)
        #expect(outcome.suppressedCount == 1)
        #expect(outcome.itemCount == 1) // counted as a localOnly upsert
        // Never reached the workout builder -- D13.2's "must never reach
        // saveWorkout at all".
        #expect(harness.builderFactory.requestedActivityTypes.isEmpty)

        let samples = try Self.localSamples(harness.container)
        #expect(samples.count == 1)
        #expect(samples.first?.externalID == "fitbit-run-1")
        #expect(samples.first?.dataType == GoogleDataType.exercise.rawValue)
        #expect(samples.first?.linkedWatchWorkoutUUID == Self.watchWorkoutUUID)
    }

    @available(*, deprecated, message: "constructs a test-only fake HKWorkout via a deprecated initializer, see MockWorkoutBuilder.swift")
    @Test func fitbitOnlyWorkoutWithNoCoverageImportsFullyAndDedupes() async throws {
        let harness = try Self.makeHarness(windows: []) // watch-off day
        let point = TypeMapperFixtures.exercisePoint(
            id: "fitbit-solo-1", start: Self.at("07:00:00"), end: Self.at("07:45:00")
        )
        harness.mock.setPage(type: .exercise, pageToken: nil, page: Page(points: [point], nextPageToken: nil))
        // Make the finished workout land in the mock store (the real
        // builder's finishWorkout saves to the store itself) so run 2's
        // existence diff can find it -- see MockWorkoutBuilder.swift.
        harness.builderFactory.builder.storeToSeedOnFinish = harness.store
        seedFinishResult(harness, point: point)

        let first = await harness.engine.sync(type: .exercise)
        #expect(first.status == .ok)
        #expect(first.itemCount == 1)
        #expect(first.suppressedCount == 0)
        #expect(harness.builderFactory.requestedActivityTypes.count == 1)
        #expect(try Self.localSamples(harness.container).isEmpty)

        harness.clock.set(Self.fixedNow.addingTimeInterval(3600))
        let second = await harness.engine.sync(type: .exercise)
        #expect(second.status == .ok)
        #expect(second.itemCount == 0) // already present -- dedupe by external ID
        #expect(harness.builderFactory.requestedActivityTypes.count == 1) // builder not touched again
    }

    /// The deprecated `HKWorkout` initializer is test-fixture-only -- see
    /// MockWorkoutBuilder.swift's `makeFakeHKWorkoutForTesting` doc comment
    /// for why the annotation silences the -warnings-as-errors diagnostic.
    @available(*, deprecated, message: "uses the test-only deprecated HKWorkout fixture initializer")
    private func seedFinishResult(_ harness: Harness, point: GoogleDataPoint) {
        harness.builderFactory.builder.finishResult = makeFakeHKWorkoutForTesting(
            activityType: .running,
            start: point.start,
            end: point.end,
            metadata: [
                HKMetadataKeyExternalUUID: point.id,
                MappedMetadata.externalIDKey: point.id,
            ]
        )
    }

    // MARK: - Health settings with a workout type turned off

    /// A Fitbit-only pool swim: nothing in Apple Health covers 14:00.
    static func uncoveredSwim(id: String = "fitbit-swim-1") -> GoogleDataPoint {
        TypeMapperFixtures.exercisePoint(
            id: id, start: at("14:00:00"), end: at("14:45:00"),
            wireActivityType: "SWIMMING_POOL", distanceMeters: 1500
        )
    }

    // catches: the reported bug end to end -- swimming distance turned off
    // in Health settings made the swim's workout save fail ("Not
    // authorized"), the run errored every time, and the deferred run's
    // link was dropped with it, so Activities listed the Google run again
    // next to the Apple Watch run.
    @Test func deniedAttachmentTypeNeitherFailsTheRunNorDropsDeferredLinks() async throws {
        let harness = try Self.makeHarness(windows: [Self.morningRunWindow()])
        let swimDistance = try #require(HKObjectType.quantityType(forIdentifier: .distanceSwimming))
        harness.store.sharingStatuses[swimDistance.identifier] = .sharingDenied
        harness.builderFactory.builder.authorizingStore = harness.store
        let deferred = TypeMapperFixtures.exercisePoint(
            id: "fitbit-run-1", start: Self.at("10:02:00"), end: Self.at("10:43:00")
        )
        harness.mock.setPage(type: .exercise, pageToken: nil, page: Page(points: [deferred], nextPageToken: "p2"))
        harness.mock.setPage(type: .exercise, pageToken: "p2", page: Page(points: [Self.uncoveredSwim()], nextPageToken: nil))

        let outcome = await harness.engine.sync(type: .exercise)

        #expect(outcome.status == .ok)
        #expect(outcome.suppressedCount == 1)
        #expect(outcome.itemCount == 2)
        #expect(harness.builderFactory.requestedActivityTypes == [.swimming])
        #expect(harness.builderFactory.builder.calls.last == .finishWorkout)
        let samples = try Self.localSamples(harness.container)
        #expect(samples.map(\.externalID) == ["fitbit-run-1"])
        #expect(samples.first?.linkedWatchWorkoutUUID == Self.watchWorkoutUUID)
    }

    // catches: workouts turned off in Health settings failing every
    // exercise run at the first session nothing covers, instead of keeping
    // that session in HealthLoom.
    @Test func workoutsTurnedOffKeepTheSessionLocalInsteadOfFailingTheRun() async throws {
        let harness = try Self.makeHarness(windows: [])
        harness.store.sharingStatuses[HKObjectType.workoutType().identifier] = .sharingDenied
        harness.builderFactory.builder.authorizingStore = harness.store
        harness.mock.setPage(type: .exercise, pageToken: nil, page: Page(points: [Self.uncoveredSwim()], nextPageToken: nil))

        let outcome = await harness.engine.sync(type: .exercise)

        #expect(outcome.status == .ok)
        #expect(outcome.itemCount == 1)
        #expect(harness.builderFactory.requestedActivityTypes.isEmpty)
        let samples = try Self.localSamples(harness.container)
        #expect(samples.map(\.externalID) == ["fitbit-swim-1"])
        #expect(samples.first?.linkedWatchWorkoutUUID == nil)
    }

    // catches: workouts never asked about kept local like a denial --
    // the cursor moved past the session, and once the launch catch-up
    // allowed workouts it never reached Apple Health.
    @Test func neverAskedWorkoutsHoldTheRunForPermission() async throws {
        let harness = try Self.makeHarness(windows: [])
        harness.store.sharingStatuses[HKObjectType.workoutType().identifier] = .notDetermined
        harness.builderFactory.builder.authorizingStore = harness.store
        harness.mock.setPage(type: .exercise, pageToken: nil, page: Page(points: [Self.uncoveredSwim()], nextPageToken: nil))

        let outcome = await harness.engine.sync(type: .exercise)

        #expect(outcome.status == .needsPermission)
        #expect(harness.builderFactory.requestedActivityTypes.isEmpty)
        #expect(try Self.localSamples(harness.container).isEmpty)
        let key = GoogleDataType.exercise.rawValue
        let state = try ModelContext(harness.container)
            .fetch(FetchDescriptor<SyncState>(predicate: #Predicate { $0.dataType == key })).first
        #expect(state?.lastSyncedAt == nil, "the cursor holds so the window re-pulls once allowed")
    }

    // catches: a failed run dropping the links of the rows it still
    // commits (round-10 item 14 persists the completed pages' rows) -- the
    // deferred session stayed unlinked and was listed twice in Activities
    // for as long as the type kept failing.
    @Test func failedRunStillLinksTheRowsItCommits() async throws {
        let harness = try Self.makeHarness(windows: [Self.morningRunWindow()])
        let deferred = TypeMapperFixtures.exercisePoint(
            id: "fitbit-run-1", start: Self.at("10:02:00"), end: Self.at("10:43:00")
        )
        harness.mock.setPage(type: .exercise, pageToken: nil, page: Page(points: [deferred], nextPageToken: "p2"))
        harness.mock.setScript(type: .exercise, pageToken: "p2", results: [.failure(.server(status: 500))])

        let outcome = await harness.engine.sync(type: .exercise)

        #expect(outcome.status == .error)
        let samples = try Self.localSamples(harness.container)
        #expect(samples.map(\.externalID) == ["fitbit-run-1"])
        #expect(samples.first?.linkedWatchWorkoutUUID == Self.watchWorkoutUUID)
    }

    // MARK: - Stream suppression + split (D13.3)

    @Test func heartRateInsideCoverageIsSuppressedAndCounted() async throws {
        let harness = try Self.makeHarness(windows: [Self.morningRunWindow()])
        let point = TypeMapperFixtures.heartRatePoint(
            id: "hr-covered-1", start: Self.at("10:15:00"), end: Self.at("10:15:00"), bpm: 152
        )
        harness.mock.setPage(type: .heartRate, pageToken: nil, page: Page(points: [point], nextPageToken: nil))

        let outcome = await harness.engine.sync(type: .heartRate)

        #expect(outcome.status == .ok)
        #expect(outcome.suppressedCount == 1)
        #expect(outcome.itemCount == 1) // suppressed -> .skip, still one processed point
        #expect(harness.store.savedBatches.isEmpty)
    }

    @Test func stepsOutsideCoverageImportUntouched() async throws {
        let harness = try Self.makeHarness(windows: [Self.morningRunWindow()])
        let point = TypeMapperFixtures.stepsPoint(
            id: "steps-baseline-1", start: Self.at("06:00:00"), end: Self.at("07:00:00"), count: 700
        )
        harness.mock.setPage(type: .steps, pageToken: nil, page: Page(points: [point], nextPageToken: nil))

        let outcome = await harness.engine.sync(type: .steps)

        #expect(outcome.status == .ok)
        #expect(outcome.suppressedCount == 0)
        #expect(harness.store.savedBatches.first?.count == 1)
    }

    @Test func cumulativeStepsStraddlingCoverageAreSplitWithProRatedValue() async throws {
        // Coverage padded span: 09:55-10:45. Steps interval 09:00-10:00
        // (600 steps) overlaps it from 09:55 ⇒ kept slice 09:00-09:55
        // (55/60 of the hour) with 550 steps.
        let harness = try Self.makeHarness(windows: [Self.morningRunWindow()])
        let point = TypeMapperFixtures.stepsPoint(
            id: "steps-straddle-1", start: Self.at("09:00:00"), end: Self.at("10:00:00"), count: 600
        )
        harness.mock.setPage(type: .steps, pageToken: nil, page: Page(points: [point], nextPageToken: nil))

        let outcome = await harness.engine.sync(type: .steps)

        #expect(outcome.status == .ok)
        #expect(outcome.suppressedCount == 1) // partially deferred counts
        #expect(outcome.itemCount == 1) // one point, however many part samples
        let batch = try #require(harness.store.savedBatches.first)
        let sample = try #require(batch.first as? HKQuantitySample)
        #expect(batch.count == 1)
        #expect(sample.startDate == Self.at("09:00:00"))
        #expect(sample.endDate == Self.at("09:55:00"))
        #expect(abs(sample.quantity.doubleValue(for: .count()) - 550) < 0.0001)
        // The split part keeps the original point's external-ID stamp (D4).
        #expect(sample.metadata?[HKMetadataKeyExternalUUID] as? String == "steps-straddle-1")
    }

    @Test func instantaneousHeartRateIntervalStraddlingCoverageIsDroppedWhole() async throws {
        // HR interval sample 09:50-10:05 crosses the padded edge (09:55) --
        // instantaneous types are dropped at edges, never split.
        let harness = try Self.makeHarness(windows: [Self.morningRunWindow()])
        let point = TypeMapperFixtures.heartRatePoint(
            id: "hr-straddle-1", start: Self.at("09:50:00"), end: Self.at("10:05:00"), bpm: 120
        )
        harness.mock.setPage(type: .heartRate, pageToken: nil, page: Page(points: [point], nextPageToken: nil))

        let outcome = await harness.engine.sync(type: .heartRate)

        #expect(outcome.suppressedCount == 1)
        #expect(harness.store.savedBatches.isEmpty)
    }

    @Test func nonCoveredTypesPassThroughEvenInsideCoverage() async throws {
        // Weight measured mid-workout: weight is not a watch-covered stream
        // type (D13.3 names exactly four) -- imports untouched.
        let harness = try Self.makeHarness(windows: [Self.morningRunWindow()])
        let point = TypeMapperFixtures.weightPoint(
            id: "weight-mid-run", start: Self.at("10:10:00"), end: Self.at("10:10:00")
        )
        harness.mock.setPage(type: .weight, pageToken: nil, page: Page(points: [point], nextPageToken: nil))

        let outcome = await harness.engine.sync(type: .weight)

        #expect(outcome.suppressedCount == 0)
        #expect(harness.store.savedBatches.first?.count == 1)
    }

    // MARK: - Retroactive cleanup (D13.4)

    @Test func lateArrivingWatchWorkoutTriggersCleanupOfConflictingSamplesAndIsIdempotent() async throws {
        // Run 1: no coverage yet (watch away from phone) -- Fitbit steps
        // inside the future workout window import normally.
        let harness = try Self.makeHarness(windows: [])
        let point = TypeMapperFixtures.stepsPoint(
            id: "steps-conflict-1", start: Self.at("10:05:00"), end: Self.at("10:20:00"), count: 900
        )
        harness.mock.setPage(type: .steps, pageToken: nil, page: Page(points: [point], nextPageToken: nil))
        let stepsType = HKObjectType.quantityType(forIdentifier: .stepCount)!

        let first = await harness.engine.sync(type: .steps)
        #expect(first.status == .ok)
        #expect(harness.store.sampleCount(ofType: stepsType) == 1)

        // Run 2: the watch workout has now landed in HealthKit; the same
        // lookback window is re-pulled (cursor moved only 1 h). Cleanup must
        // delete the now-conflicting written sample, and the re-pulled point
        // must be suppressed, not re-written.
        harness.coverage.windows = [Self.morningRunWindow()]
        harness.clock.set(Self.fixedNow.addingTimeInterval(3600))
        let second = await harness.engine.sync(type: .steps)

        #expect(second.status == .ok)
        #expect(second.suppressedCount == 1)
        #expect(harness.store.sampleCount(ofType: stepsType) == 0)
        #expect(harness.store.deleteObjectsCalls.count == 1)
        #expect(harness.store.deleteObjectsCalls.first?.externalIDs == ["steps-conflict-1"])

        // Run 3: nothing left to clean -- cleanup is idempotent (no further
        // delete call), and the point stays suppressed.
        harness.clock.set(Self.fixedNow.addingTimeInterval(2 * 3600))
        let third = await harness.engine.sync(type: .steps)
        #expect(third.status == .ok)
        #expect(harness.store.deleteObjectsCalls.count == 1)
        #expect(harness.store.sampleCount(ofType: stepsType) == 0)
    }

    // MARK: - WP-131: a split point's parts go together

    /// The ID the client derives for a point with no API name.
    static func derivedStepsID(start: Date, end: Date) -> String {
        "steps/\(Int64(start.timeIntervalSince1970 * 1000))-\(Int64(end.timeIntervalSince1970 * 1000))"
    }

    // catches: a second watch workout arriving later deleting one part of a
    // split point while the part left behind keeps the point "known" -- the
    // steps the new coverage left of the deleted part are never written back.
    @Test func aLaterWorkoutOverOnePartResplitsTheWholePoint() async throws {
        // Coverage padded: 09:55-10:45. Steps 09:00-11:30 (1500) split into
        // 09:00-09:55 and 10:45-11:30.
        let harness = try Self.makeHarness(windows: [Self.morningRunWindow()])
        let start = Self.at("09:00:00"), end = Self.at("11:30:00")
        let point = TypeMapperFixtures.stepsPoint(id: Self.derivedStepsID(start: start, end: end), start: start, end: end, count: 1500)
        harness.mock.setPage(type: .steps, pageToken: nil, page: Page(points: [point], nextPageToken: nil))
        let stepsType = HKObjectType.quantityType(forIdentifier: .stepCount)!

        let first = await harness.engine.sync(type: .steps)
        #expect(first.status == .ok)
        #expect(harness.store.sampleCount(ofType: stepsType) == 2)

        // A second watch workout 11:00-11:10 lands (padded 10:55-11:15),
        // inside the second part.
        harness.coverage.windows = [
            Self.morningRunWindow(),
            WatchCoverageWindow(workoutUUID: UUID(), start: Self.at("11:00:00"), end: Self.at("11:10:00")),
        ]
        harness.clock.set(Self.fixedNow.addingTimeInterval(3600))
        let second = await harness.engine.sync(type: .steps)

        #expect(second.status == .ok)
        let written = harness.store.savedBatches.last ?? []
        let intervals = written.compactMap { $0 as? HKQuantitySample }
            .map { DateInterval(start: $0.startDate, end: $0.endDate) }
            .sorted { $0.start < $1.start }
        #expect(intervals == [
            DateInterval(start: Self.at("09:00:00"), end: Self.at("09:55:00")),
            DateInterval(start: Self.at("10:45:00"), end: Self.at("10:55:00")),
            DateInterval(start: Self.at("11:15:00"), end: Self.at("11:30:00")),
        ])
        #expect(harness.store.sampleCount(ofType: stepsType) == 3)
    }

    // catches: parts deleted that nothing writes back -- a point from
    // before the window isn't returned again, nor is one whose ID doesn't
    // give its interval; a point running past the window's end would be
    // re-split across parts this run can't see -- and a whole sample's ID
    // mistaken for a part's. The point starting exactly at the window's
    // start is returned (`>= since`), so its parts go together.
    @Test func cleanupTakesSiblingPartsOnlyOfAPointTheWindowHoldsWhole() {
        let windowStart = Self.at("08:00:00"), windowEnd = Self.at("12:00:00")
        func record(_ id: String) -> AppWrittenSampleRecord {
            AppWrittenSampleRecord(externalID: id, start: Self.at("09:00:00"), end: Self.at("09:10:00"))
        }
        let inside = Self.derivedStepsID(start: Self.at("09:00:00"), end: Self.at("11:30:00"))
        let atTheStart = Self.derivedStepsID(start: windowStart, end: Self.at("09:30:00"))
        let before = Self.derivedStepsID(start: Self.at("07:30:00"), end: Self.at("09:30:00"))
        let pastTheEnd = Self.derivedStepsID(start: Self.at("11:00:00"), end: Self.at("12:30:00"))
        let records = [
            "\(inside)#split-0", "\(inside)#split-1",
            "\(atTheStart)#split-0", "\(atTheStart)#split-1",
            "\(before)#split-0", "\(before)#split-1",
            "\(pastTheEnd)#split-0", "\(pastTheEnd)#split-1",
            "named-point#split-0", "named-point#split-1",
            Self.derivedStepsID(start: Self.at("10:00:00"), end: Self.at("10:01:00")),
        ].map(record)
        let conflicting = records.filter { $0.externalID.hasSuffix("#split-1") }

        let deleteIDs = WatchConflictResolver.cleanupDeleteIDs(
            conflicting: conflicting, among: records, windowStart: windowStart, windowEnd: windowEnd
        )
        #expect(deleteIDs == [
            "\(inside)#split-0", "\(inside)#split-1",
            "\(atTheStart)#split-0", "\(atTheStart)#split-1",
            "\(before)#split-1", "\(pastTheEnd)#split-1", "named-point#split-1",
        ])
    }

    // catches: the duplicates already written before WP-55 staying put --
    // an imported Fitbit row overlapping a Hydrow workout must be deleted
    // on the next run and re-linked as a supplement, same as a late watch
    // workout.
    @available(*, deprecated, message: "constructs a test-only fake HKWorkout via a deprecated initializer, see MockWorkoutBuilder.swift")
    @Test func anotherAppsWorkoutCleansUpAnAlreadyImportedDuplicate() async throws {
        let harness = try Self.makeHarness(windows: [])
        let point = TypeMapperFixtures.exercisePoint(
            id: "fitbit-row-2", start: Self.at("10:01:00"), end: Self.at("10:39:00")
        )
        harness.mock.setPage(type: .exercise, pageToken: nil, page: Page(points: [point], nextPageToken: nil))
        harness.builderFactory.builder.storeToSeedOnFinish = harness.store
        seedFinishResult(harness, point: point)
        _ = await harness.engine.sync(type: .exercise)
        #expect(harness.store.sampleCount(ofType: .workoutType()) == 1)

        harness.coverage.windows = [Self.hydrowRowWindow()]
        harness.clock.set(Self.fixedNow.addingTimeInterval(3600))
        let second = await harness.engine.sync(type: .exercise)

        #expect(second.status == .ok)
        #expect(harness.store.sampleCount(ofType: .workoutType()) == 0)
        let samples = try Self.localSamples(harness.container)
        #expect(samples.first?.linkedWatchWorkoutUUID == Self.watchWorkoutUUID)
    }

    @available(*, deprecated, message: "constructs a test-only fake HKWorkout via a deprecated initializer, see MockWorkoutBuilder.swift")
    @Test func lateArrivingWatchWorkoutTriggersCleanupOfConflictingImportedWorkout() async throws {
        // Run 1: Fitbit session imported as a real HKWorkout (no coverage).
        let harness = try Self.makeHarness(windows: [])
        let point = TypeMapperFixtures.exercisePoint(
            id: "fitbit-run-2", start: Self.at("10:02:00"), end: Self.at("10:43:00")
        )
        harness.mock.setPage(type: .exercise, pageToken: nil, page: Page(points: [point], nextPageToken: nil))
        harness.builderFactory.builder.storeToSeedOnFinish = harness.store
        seedFinishResult(harness, point: point)

        let first = await harness.engine.sync(type: .exercise)
        #expect(first.status == .ok)
        #expect(harness.store.sampleCount(ofType: .workoutType()) == 1)

        // Run 2: watch workout lands -> imported workout now conflicts ->
        // deleted, and the re-pulled session defers to LocalSample with the
        // watch link (the reversed-order variant of the deferral test).
        harness.coverage.windows = [Self.morningRunWindow()]
        harness.clock.set(Self.fixedNow.addingTimeInterval(3600))
        let second = await harness.engine.sync(type: .exercise)

        #expect(second.status == .ok)
        #expect(second.suppressedCount == 1)
        #expect(harness.store.sampleCount(ofType: .workoutType()) == 0)
        let samples = try Self.localSamples(harness.container)
        #expect(samples.count == 1)
        #expect(samples.first?.linkedWatchWorkoutUUID == Self.watchWorkoutUUID)
        // The sweep also covered the workout's attached distance/energy
        // sample types (role-suffixed UUIDs -- see the resolver's
        // cleanup, round-8 item 2).
        let sweptTypes = Set(harness.store.deleteObjectsCalls.map(\.objectType.identifier))
        #expect(sweptTypes.contains(HKObjectType.workoutType().identifier))
        #expect(sweptTypes.contains(HKQuantityTypeIdentifier.distanceWalkingRunning.rawValue))
        #expect(sweptTypes.contains(HKQuantityTypeIdentifier.activeEnergyBurned.rawValue))
    }

    @available(*, deprecated, message: "constructs a test-only fake HKWorkout via a deprecated initializer, see MockWorkoutBuilder.swift")
    @Test func cleanupRemovesWorkoutAttachmentsWithSuffixedUUIDs() async throws {
        // Round-8 item 2: the workout's distance/energy attachments
        // (role-suffixed UUIDs post-round-7) must go with it — deleting
        // only the base ID orphaned them forever (double-count vs the
        // watch). Attachments seeded directly (what `saveWorkout` wrote
        // to a real store); the conflicting run must remove all three.
        let harness = try Self.makeHarness(windows: [])
        let point = TypeMapperFixtures.exercisePoint(
            id: "fitbit-run-3", start: Self.at("10:02:00"), end: Self.at("10:43:00")
        )
        harness.mock.setPage(type: .exercise, pageToken: nil, page: Page(points: [point], nextPageToken: nil))
        harness.builderFactory.builder.storeToSeedOnFinish = harness.store
        seedFinishResult(harness, point: point)
        let first = await harness.engine.sync(type: .exercise)
        #expect(first.status == .ok)
        #expect(harness.store.sampleCount(ofType: .workoutType()) == 1)
        // Attachments as the real store holds them (suffixed stamps).
        let distanceType = try #require(HKObjectType.quantityType(forIdentifier: .distanceWalkingRunning))
        let energyType = try #require(HKObjectType.quantityType(forIdentifier: .activeEnergyBurned))
        func attachment(type: HKQuantityType, uuid: String) -> HKQuantitySample {
            let unit: HKUnit = type.identifier == HKQuantityTypeIdentifier.activeEnergyBurned.rawValue ? .kilocalorie() : .meter()
            return HKQuantitySample(
                type: type,
                quantity: HKQuantity(unit: unit, doubleValue: 10),
                start: Self.at("10:02:00"),
                end: Self.at("10:43:00"),
                metadata: [HKMetadataKeyExternalUUID: uuid]
            )
        }
        harness.store.seed(attachment(type: distanceType, uuid: "fitbit-run-3#distance"), isAppWritten: true)
        harness.store.seed(attachment(type: energyType, uuid: "fitbit-run-3#energy"), isAppWritten: true)
        #expect(harness.store.sampleCount(ofType: distanceType) == 1)
        // Run 2: watch workout lands -> everything conflicting goes,
        // workout AND attachments.
        harness.coverage.windows = [Self.morningRunWindow()]
        harness.clock.set(Self.fixedNow.addingTimeInterval(3600))
        let second = await harness.engine.sync(type: .exercise)
        #expect(second.status == .ok)
        #expect(harness.store.sampleCount(ofType: .workoutType()) == 0)
        #expect(harness.store.sampleCount(ofType: distanceType) == 0)
        #expect(harness.store.sampleCount(ofType: energyType) == 0)
    }

    // catches: the cleanup sweeping a distance bucket the app can't
    // write -- HealthKit refuses that delete (code 4), so the exercise run
    // reported needsPermission and held its cursor on every run.
    @available(*, deprecated, message: "constructs a test-only fake HKWorkout via a deprecated initializer, see MockWorkoutBuilder.swift")
    @Test func cleanupSkipsADistanceBucketTheAppCannotWrite() async throws {
        let harness = try Self.makeHarness(windows: [])
        let point = TypeMapperFixtures.exercisePoint(
            id: "fitbit-run-4", start: Self.at("10:02:00"), end: Self.at("10:43:00")
        )
        harness.mock.setPage(type: .exercise, pageToken: nil, page: Page(points: [point], nextPageToken: nil))
        harness.builderFactory.builder.storeToSeedOnFinish = harness.store
        seedFinishResult(harness, point: point)
        let first = await harness.engine.sync(type: .exercise)
        #expect(first.status == .ok)
        #expect(harness.store.sampleCount(ofType: .workoutType()) == 1)

        let swimDistance = try #require(HKObjectType.quantityType(forIdentifier: .distanceSwimming))
        harness.store.sharingStatuses[swimDistance.identifier] = .sharingDenied
        harness.coverage.windows = [Self.morningRunWindow()]
        harness.clock.set(Self.fixedNow.addingTimeInterval(3600))
        let second = await harness.engine.sync(type: .exercise)

        #expect(second.status == .ok)
        #expect(harness.store.sampleCount(ofType: .workoutType()) == 0)
        let sweptTypes = Set(harness.store.deleteObjectsCalls.map(\.objectType.identifier))
        #expect(!sweptTypes.contains(swimDistance.identifier))
        #expect(sweptTypes.contains(HKQuantityTypeIdentifier.distanceWalkingRunning.rawValue))
    }

    // catches: the cleanup deleting a HealthLoom workout whose own
    // distance sample sits in a bucket the app can no longer write -- the
    // attachment is found only through its workout, so it was stranded
    // for good, double-counting against the watch.
    @available(*, deprecated, message: "constructs a test-only fake HKWorkout via a deprecated initializer, see MockWorkoutBuilder.swift")
    @Test func cleanupKeepsAWorkoutWhoseAttachmentItCannotDelete() async throws {
        let harness = try Self.makeHarness(windows: [])
        let point = TypeMapperFixtures.exercisePoint(
            id: "fitbit-run-6", start: Self.at("10:02:00"), end: Self.at("10:43:00")
        )
        harness.mock.setPage(type: .exercise, pageToken: nil, page: Page(points: [point], nextPageToken: nil))
        harness.builderFactory.builder.storeToSeedOnFinish = harness.store
        seedFinishResult(harness, point: point)
        let first = await harness.engine.sync(type: .exercise)
        #expect(first.status == .ok)
        let distanceType = try #require(HKObjectType.quantityType(forIdentifier: .distanceWalkingRunning))
        let attachmentID = MappedMetadata.suffixedUUID(base: "fitbit-run-6", role: MappedMetadata.workoutDistanceRole)
        harness.store.seed(
            HKQuantitySample(
                type: distanceType,
                quantity: HKQuantity(unit: .meter(), doubleValue: 8000),
                start: Self.at("10:02:00"),
                end: Self.at("10:43:00"),
                metadata: [HKMetadataKeyExternalUUID: attachmentID]
            ),
            isAppWritten: true
        )

        harness.store.sharingStatuses[distanceType.identifier] = .sharingDenied
        harness.coverage.windows = [Self.morningRunWindow()]
        harness.clock.set(Self.fixedNow.addingTimeInterval(3600))
        let second = await harness.engine.sync(type: .exercise)

        #expect(second.status == .ok)
        #expect(harness.store.sampleCount(ofType: .workoutType()) == 1, "kept until its distance can go with it")
        #expect(harness.store.sampleCount(ofType: distanceType) == 1)
        #expect(harness.store.deleteObjectsCalls.isEmpty)

        // Distance writable again: the next run removes both together.
        harness.store.sharingStatuses[distanceType.identifier] = nil
        harness.clock.set(Self.fixedNow.addingTimeInterval(2 * 3600))
        let third = await harness.engine.sync(type: .exercise)
        #expect(third.status == .ok)
        #expect(harness.store.sampleCount(ofType: .workoutType()) == 0)
        #expect(harness.store.sampleCount(ofType: distanceType) == 0)
    }

    // catches: an unreadable bucket the app can't write treated as empty
    // -- the workout deleted, and its attachment there (if any) stranded
    // for good. The sweep waits instead, and the run still succeeds.
    @available(*, deprecated, message: "constructs a test-only fake HKWorkout via a deprecated initializer, see MockWorkoutBuilder.swift")
    @Test func cleanupWaitsWhenAnUnwritableBucketCannotBeRead() async throws {
        let harness = try Self.makeHarness(windows: [])
        let point = TypeMapperFixtures.exercisePoint(
            id: "fitbit-run-7", start: Self.at("10:02:00"), end: Self.at("10:43:00")
        )
        harness.mock.setPage(type: .exercise, pageToken: nil, page: Page(points: [point], nextPageToken: nil))
        harness.builderFactory.builder.storeToSeedOnFinish = harness.store
        seedFinishResult(harness, point: point)
        let first = await harness.engine.sync(type: .exercise)
        #expect(first.status == .ok)

        let cycling = try #require(HKObjectType.quantityType(forIdentifier: .distanceCycling))
        harness.store.sharingStatuses[cycling.identifier] = .sharingDenied
        harness.store.appWrittenSampleRecordsErrorsByType[cycling.identifier] = .notAuthorized
        harness.coverage.windows = [Self.morningRunWindow()]
        harness.clock.set(Self.fixedNow.addingTimeInterval(3600))
        let second = await harness.engine.sync(type: .exercise)

        #expect(second.status == .ok)
        #expect(harness.store.sampleCount(ofType: .workoutType()) == 1)
        #expect(harness.store.deleteObjectsCalls.isEmpty)
    }

    // catches: the cleanup deleting a HealthLoom workout (or only its
    // attachments) after workouts were turned off -- the refused delete
    // held every exercise run as needsPermission.
    @available(*, deprecated, message: "constructs a test-only fake HKWorkout via a deprecated initializer, see MockWorkoutBuilder.swift")
    @Test func workoutsTurnedOffSkipTheCleanupInsteadOfHoldingTheRun() async throws {
        let harness = try Self.makeHarness(windows: [])
        let point = TypeMapperFixtures.exercisePoint(
            id: "fitbit-run-5", start: Self.at("10:02:00"), end: Self.at("10:43:00")
        )
        harness.mock.setPage(type: .exercise, pageToken: nil, page: Page(points: [point], nextPageToken: nil))
        harness.builderFactory.builder.storeToSeedOnFinish = harness.store
        seedFinishResult(harness, point: point)
        let first = await harness.engine.sync(type: .exercise)
        #expect(first.status == .ok)

        harness.store.sharingStatuses[HKObjectType.workoutType().identifier] = .sharingDenied
        harness.coverage.windows = [Self.morningRunWindow()]
        harness.clock.set(Self.fixedNow.addingTimeInterval(3600))
        let second = await harness.engine.sync(type: .exercise)

        #expect(second.status == .ok)
        #expect(harness.store.deleteObjectsCalls.isEmpty)
        #expect(harness.store.sampleCount(ofType: .workoutType()) == 1)
    }

    // catches: the stream cleanup deleting in a type the app can no
    // longer write -- the refused delete failed the resolver's run, which
    // held the type as needsPermission on every run. Driven through the
    // resolver directly: SyncEngine no longer pulls a type the user
    // turned off (`refusesEveryPulledPoint`), but the resolver is shared
    // with Backfill and must not rely on its caller's check.
    @Test func streamCleanupSkipsATypeTheAppCannotWrite() async throws {
        let harness = try Self.makeHarness(windows: [])
        let point = TypeMapperFixtures.stepsPoint(
            id: "steps-conflict-2", start: Self.at("10:05:00"), end: Self.at("10:20:00"), count: 900
        )
        harness.mock.setPage(type: .steps, pageToken: nil, page: Page(points: [point], nextPageToken: nil))
        let stepsType = try #require(HKObjectType.quantityType(forIdentifier: .stepCount))
        let first = await harness.engine.sync(type: .steps)
        #expect(first.status == .ok)

        harness.store.sharingStatuses[stepsType.identifier] = .sharingDenied
        harness.coverage.windows = [Self.morningRunWindow()]
        let resolver = WatchConflictResolver(
            coverageProvider: harness.coverage,
            writer: HealthKitWriter(store: harness.store),
            preference: StubWatchPriorityPreference(enabled: true)
        )
        try await resolver.beginRun(type: .steps, windowStart: Self.at("09:00:00"), windowEnd: Self.at("12:00:00"))

        #expect(harness.store.deleteObjectsCalls.isEmpty)
        #expect(harness.store.sampleCount(ofType: stepsType) == 1)
    }

    // MARK: - Toggle OFF (D13.5) + degradation

    @Test func preferenceOffMakesResolverIdentityEvenWithCoverage() async throws {
        let harness = try Self.makeHarness(windows: [Self.morningRunWindow()], preferenceEnabled: false)
        let steps = TypeMapperFixtures.stepsPoint(
            id: "steps-off-1", start: Self.at("10:05:00"), end: Self.at("10:20:00"), count: 500
        )
        harness.mock.setPage(type: .steps, pageToken: nil, page: Page(points: [steps], nextPageToken: nil))

        let outcome = await harness.engine.sync(type: .steps)

        #expect(outcome.status == .ok)
        #expect(outcome.suppressedCount == 0)
        #expect(harness.store.savedBatches.first?.count == 1)
        #expect(harness.coverage.callCount == 0) // OFF short-circuits before any coverage read
        #expect(harness.store.deleteObjectsCalls.isEmpty) // and before any cleanup
    }

    @Test func coverageReadFailureDegradesToIdentityInsteadOfFailingTheRun() async throws {
        // e.g. HealthKit read authorization not granted yet (onboarding's
        // first sync) -- the run must succeed and import normally; the next
        // readable run's retroactive cleanup self-corrects (D13.4).
        let harness = try Self.makeHarness(windows: [Self.morningRunWindow()], coverageThrows: true)
        let steps = TypeMapperFixtures.stepsPoint(
            id: "steps-degrade-1", start: Self.at("10:05:00"), end: Self.at("10:20:00"), count: 500
        )
        harness.mock.setPage(type: .steps, pageToken: nil, page: Page(points: [steps], nextPageToken: nil))

        let outcome = await harness.engine.sync(type: .steps)

        #expect(outcome.status == .ok)
        #expect(outcome.suppressedCount == 0)
        #expect(harness.store.savedBatches.first?.count == 1)
    }

    // MARK: - Bookkeeping reaches the sync log (test-plan.md §2.3)

    @Test func suppressedCountReachesTheSyncLogEntryAndExport() async throws {
        let logStore = SyncLogStore(persistence: NullSyncLogPersistence())
        let recorder = SyncEngineLogRecorder(store: logStore, clock: TestSyncClock(Self.fixedNow))
        let harness = try Self.makeHarness(windows: [Self.morningRunWindow()], runRecorder: recorder)
        let point = TypeMapperFixtures.heartRatePoint(
            id: "hr-logged-1", start: Self.at("10:15:00"), end: Self.at("10:15:00"), bpm: 149
        )
        harness.mock.setPage(type: .heartRate, pageToken: nil, page: Page(points: [point], nextPageToken: nil))

        _ = await harness.engine.sync(type: .heartRate)

        let entry = try #require(await logStore.recentEntries().first)
        #expect(entry.suppressedCount == 1)
        let export = SyncLogTextExporter.export([entry], generatedAt: Self.fixedNow)
        let deferred = try #require(entry.deferredText)
        #expect(export.contains(deferred))
    }

    // catches: skipped points hidden inside the item count -- a run that
    // wrote nothing read "ok, 244 items" (Fitbit HRV) with no way to tell.
    @Test func skippedCountReachesTheSyncLogEntryAndExport() async throws {
        let logStore = SyncLogStore(persistence: NullSyncLogPersistence())
        let recorder = SyncEngineLogRecorder(store: logStore, clock: TestSyncClock(Self.fixedNow))
        let harness = try Self.makeHarness(windows: [], runRecorder: recorder)
        let implausible = TypeMapperFixtures.heartRatePoint(
            id: "hr-skipped-1", start: Self.at("10:15:00"), end: Self.at("10:15:00"), bpm: 0
        )
        let fine = TypeMapperFixtures.heartRatePoint(
            id: "hr-written-1", start: Self.at("10:16:00"), end: Self.at("10:16:00"), bpm: 70
        )
        harness.mock.setPage(type: .heartRate, pageToken: nil, page: Page(points: [implausible, fine], nextPageToken: nil))

        let outcome = await harness.engine.sync(type: .heartRate)

        #expect(outcome.itemCount == 2)
        #expect(outcome.skippedCount == 1)
        let entry = try #require(await logStore.recentEntries().first)
        #expect(entry.skippedCount == 1)
        let skipped = try #require(entry.skippedText)
        #expect(SyncLogTextExporter.export([entry], generatedAt: Self.fixedNow).contains(skipped))
    }

    // catches (WP-112): a still minute written to Apple Health (the owner's
    // "0 cm" entries), counted as skipped (the log's "skipped" means bad
    // data), or counted as an item at all (review F1: every run re-pulls 72 h
    // of still minutes, and the log's "N items" grew by thousands each run).
    // Also catches the feed's newest point not recorded when it is a still
    // minute (review F2: the Data tab's "Latest" and Today's zero rows read
    // it, since still minutes leave no sample).
    @Test func aStillMinuteIsNeitherWrittenNorCountedButMarksTheFeedFresh() async throws {
        let logStore = SyncLogStore(persistence: NullSyncLogPersistence())
        let recorder = SyncEngineLogRecorder(store: logStore, clock: TestSyncClock(Self.fixedNow))
        let harness = try Self.makeHarness(windows: [], runRecorder: recorder)
        let walking = TypeMapperFixtures.stepsPoint(
            id: "steps-walking-1", start: Self.at("10:16:00"), end: Self.at("10:17:00"), count: 96
        )
        let still = TypeMapperFixtures.stepsPoint(
            id: "steps-still-1", start: Self.at("10:17:00"), end: Self.at("10:18:00"), count: 0
        )
        let page = Page(points: [walking, still], nextPageToken: nil)
        harness.mock.setPage(type: .steps, pageToken: nil, page: page)

        let first = await harness.engine.sync(type: .steps)

        #expect(first.status == .ok)
        #expect(first.itemCount == 1)
        #expect(first.skippedCount == 0)
        let written = harness.store.savedBatches.flatMap { $0 }.compactMap { $0 as? HKQuantitySample }
        #expect(written.count == 1)
        #expect(written.first?.quantity.doubleValue(for: .count()) == 96)
        let entry = try #require(await logStore.recentEntries().first)
        #expect(entry.skippedText == nil)
        let key = GoogleDataType.steps.filterName
        let state = try ModelContext(harness.container)
            .fetch(FetchDescriptor<SyncState>(predicate: #Predicate { $0.dataType == key })).first
        #expect(state?.latestPointEnd == Self.at("10:18:00"))

        // The same page again: the walking minute is known, the still one
        // is nothing -- the re-pull counts 0.
        let second = await harness.engine.sync(type: .steps)
        #expect(second.itemCount == 0)
    }

    // catches (WP-113 review F2): a short Fitbit walk inside a watch
    // workout still stored as that workout's linked supplement (D13.2's
    // deferral). It is dropped before conflict resolution: no session, no
    // link, nothing suppressed or counted -- the watch workout's row loses
    // the short walk's Fitbit figures, as "dropped altogether" means.
    @Test func aShortFitbitWalkInsideAWatchWorkoutIsNotDeferredEither() async throws {
        let harness = try Self.makeHarness(windows: [Self.morningRunWindow()])
        let shortWalk = TypeMapperFixtures.exercisePoint(
            id: "walk-short-in-watch-1", start: Self.at("10:05:00"), end: Self.at("10:11:00"), wireActivityType: "WALKING"
        )
        harness.mock.setPage(type: .exercise, pageToken: nil, page: Page(points: [shortWalk], nextPageToken: nil))

        let outcome = await harness.engine.sync(type: .exercise)

        #expect(outcome.status == .ok)
        #expect(outcome.itemCount == 0)
        #expect(outcome.suppressedCount == 0)
        #expect(harness.builderFactory.requestedActivityTypes.isEmpty)
        #expect(try Self.localSamples(harness.container).isEmpty)
    }

    // catches (WP-113): a short Fitbit walk reaching Apple Health as a
    // workout through the real pipeline, or counted as a skip.
    @Test func aShortFitbitWalkIsNeverWrittenAsAWorkout() async throws {
        let harness = try Self.makeHarness(windows: [])
        let shortWalk = TypeMapperFixtures.exercisePoint(
            id: "walk-short-1", start: Self.at("10:00:00"), end: Self.at("10:06:00"), wireActivityType: "WALKING"
        )
        harness.mock.setPage(type: .exercise, pageToken: nil, page: Page(points: [shortWalk], nextPageToken: nil))

        let outcome = await harness.engine.sync(type: .exercise)

        #expect(outcome.status == .ok)
        #expect(outcome.skippedCount == 0)
        #expect(harness.builderFactory.requestedActivityTypes.isEmpty)
        #expect(try Self.localSamples(harness.container).isEmpty)
    }

    // catches (WP-112 review F8): the feed's freshness moving backwards --
    // a run whose newest point is older than the stored one (Google
    // retracting points, a page cap) overwrote it, and "Latest" aged.
    @Test func theFeedsNewestPointNeverMovesBackwards() async throws {
        let harness = try Self.makeHarness(windows: [])
        let later = TypeMapperFixtures.stepsPoint(
            id: "steps-later-1", start: Self.at("10:17:00"), end: Self.at("10:18:00"), count: 12
        )
        harness.mock.setPage(type: .steps, pageToken: nil, page: Page(points: [later], nextPageToken: nil))
        _ = await harness.engine.sync(type: .steps)

        let earlier = TypeMapperFixtures.stepsPoint(
            id: "steps-earlier-1", start: Self.at("09:00:00"), end: Self.at("09:01:00"), count: 0
        )
        harness.mock.setPage(type: .steps, pageToken: nil, page: Page(points: [earlier], nextPageToken: nil))
        _ = await harness.engine.sync(type: .steps)

        let key = GoogleDataType.steps.filterName
        let state = try ModelContext(harness.container)
            .fetch(FetchDescriptor<SyncState>(predicate: #Predicate { $0.dataType == key })).first
        #expect(state?.latestPointEnd == Self.at("10:18:00"))
    }

    // catches (WP-112): the feed's newest point recorded past the run's own
    // time -- a day-keyed point can end at tomorrow's midnight, and "Latest"
    // would then read as later than now.
    @Test func theFeedsNewestPointIsCappedAtTheRunsTime() async throws {
        let harness = try Self.makeHarness(windows: [])
        let pastNow = TypeMapperFixtures.stepsPoint(
            id: "steps-future-1", start: Self.fixedNow.addingTimeInterval(-60), end: Self.fixedNow.addingTimeInterval(3600), count: 10
        )
        harness.mock.setPage(type: .steps, pageToken: nil, page: Page(points: [pastNow], nextPageToken: nil))

        _ = await harness.engine.sync(type: .steps)

        let key = GoogleDataType.steps.filterName
        let state = try ModelContext(harness.container)
            .fetch(FetchDescriptor<SyncState>(predicate: #Predicate { $0.dataType == key })).first
        #expect(state?.latestPointEnd == Self.fixedNow)
    }

    // MARK: - Concurrent types share one resolver without sharing runs

    @Test func secondTypeBeginRunDoesNotWipeFirstTypesInFlightRun() async throws {
        // Two types syncing concurrently on one pipeline: the second
        // type's beginRun must not reset the first's coverage index (the
        // pre-fix shared slot set activeIndex = nil mid-run, so every
        // remaining steps point resolved with no coverage and double-wrote
        // watch-covered data).
        let coverage = StubWatchCoverageProvider()
        coverage.windows = [Self.morningRunWindow()]
        let writer = HealthKitWriter(
            store: MockHealthStore(), workoutBuilderFactory: MockWorkoutBuilderFactory())
        let resolver = WatchConflictResolver(coverageProvider: coverage, writer: writer)
        let windowStart = Self.at("09:00:00")
        let windowEnd = Self.at("11:00:00")

        try await resolver.beginRun(type: .steps, windowStart: windowStart, windowEnd: windowEnd)
        // The interleaving SyncEngine's awaits allow: heartRate's run
        // starts while steps is still in flight.
        try await resolver.beginRun(type: .heartRate, windowStart: windowStart, windowEnd: windowEnd)

        // A steps point fully inside padded coverage (09:55-10:45) still
        // suppresses -- identity resolution here would mean the index died.
        let point = TypeMapperFixtures.stepsPoint(
            id: "steps-covered-1", start: Self.at("10:05:00"), end: Self.at("10:10:00"))
        let resolved = await resolver.resolve(TypeMapper.map(point), for: point)
        guard case .skip = resolved else {
            Issue.record("expected a suppressed (skipped) point, got \(resolved)")
            return
        }
        #expect(await resolver.drainSuppressedCount(for: .steps) == 1)
        #expect(await resolver.drainSuppressedCount(for: .heartRate) == 0)
    }
}
#endif
