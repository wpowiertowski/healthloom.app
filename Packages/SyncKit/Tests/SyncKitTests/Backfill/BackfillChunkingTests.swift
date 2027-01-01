// BackfillChunkingTests.swift
//
// WP-15 (implementation-plan.md) "Tests:" line, first two items verbatim:
//   "chunk boundaries exact (no gap/overlap between chunks); kill-resume
//   from checkpoint."

#if canImport(HealthKit)
import CoreModel
import Foundation
import GoogleHealthClient
import HealthKit
import SwiftData
import Testing
@testable import SyncKit

/// Stop-completion flag (round-9 item 14): test-side completion
/// observation must not mutate a captured `var` from a `Task`
/// (Swift 6 concurrent-mutation error under strict flags).
actor StopFlag {
    private var done = false
    func set() { done = true }
    func get() -> Bool { done }
}

@Suite struct BackfillChunkingTests {
    static let fixedNow = BackfillTestFixtures.date("2026-07-10T12:00:00Z")

    /// `.year1`'s 365-day span isn't an exact multiple of the default 30-day
    /// chunk size (365 / 30 = 12 remainder 5), so this horizon deliberately
    /// exercises the "final, shorter chunk clipped to the horizon" boundary
    /// case, not just a run of uniform 30-day chunks.
    static func makeCoordinator(
        types: [GoogleDataType] = [.steps],
        client: MockGoogleReconcileClient,
        writer: HealthKitWriter = HealthKitWriter(store: MockHealthStore()),
        container: ModelContainer,
        clock: TestSyncClock,
        horizonStore: any BackfillHorizonRecordStore = InMemoryBackfillHorizonRecordStore(),
        busyProbe: any BackfillBusyProbe = AlwaysAvailableBusyProbe(),
        configuration: BackfillConfiguration = BackfillTestFixtures.thirtyDayChunks,
        horizon: BackfillHorizon = .year1
    ) -> BackfillCoordinator {
        BackfillCoordinator(
            types: types,
            client: client,
            writer: writer,
            modelContainer: container,
            clock: clock,
            conflictFilter: IdentityConflictFilter(),
            horizonStore: horizonStore,
            busyProbe: busyProbe,
            configuration: configuration,
            horizon: horizon
        )
    }

    // MARK: - Chunk boundaries exact

    @Test func chunkBoundariesHaveNoGapOrOverlapAndTheFinalChunkClipsExactlyToTheHorizon() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        let clock = TestSyncClock(Self.fixedNow)
        let mock = MockGoogleReconcileClient()
        mock.setPage(type: .steps, pageToken: nil, page: Page(points: [], nextPageToken: nil))
        let coordinator = Self.makeCoordinator(client: mock, container: container, clock: clock)

        var windows: [ClosedRange<Date>] = []
        chunkLoop: while true {
            let outcome = await coordinator.runNextChunk(for: .steps)
            switch outcome {
            case .processedChunk(let window, _):
                windows.append(window)
            case .alreadyDone:
                break chunkLoop
            default:
                Issue.record("unexpected outcome: \(outcome)")
                return
            }
        }

        #expect(!windows.isEmpty)
        let horizonDate = Self.fixedNow.addingTimeInterval(-365 * 24 * 3600)
        let chunkDuration: TimeInterval = 30 * 24 * 3600

        // Walk starts at "now" (never-synced .steps -> min(lastSyncedAt ??
        // now, now) == now) and the very first chunk's upper bound is
        // exactly that.
        #expect(windows.first?.upperBound == Self.fixedNow)

        // No gap, no overlap: each chunk's lower bound is exactly the next
        // chunk's upper bound.
        for i in 0..<(windows.count - 1) {
            #expect(windows[i].lowerBound == windows[i + 1].upperBound)
        }

        // Every chunk but the last is exactly `chunkDuration` wide.
        for window in windows.dropLast() {
            #expect(window.upperBound.timeIntervalSince(window.lowerBound) == chunkDuration)
        }

        // The final chunk is clipped exactly to the horizon (365 d isn't a
        // multiple of 30 d, so this is strictly shorter than a full chunk --
        // the boundary-math case this test exists to catch).
        #expect(windows.last?.lowerBound == horizonDate)
        let lastDuration = windows.last!.upperBound.timeIntervalSince(windows.last!.lowerBound)
        #expect(lastDuration < chunkDuration)
        #expect(lastDuration == (365 * 24 * 3600).truncatingRemainder(dividingBy: chunkDuration))

        // Exactly ceil(365/30) = 13 chunks (12 full + 1 partial).
        #expect(windows.count == 13)
    }

    // catches: a chunk in flight saving its cursor over a history restart,
    // so the walk goes on from the middle and the newer stretch is never
    // walked again (WP-130).
    @Test func aRestartDuringAChunkStartsTheWalkAgainAtThePresent() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        let clock = TestSyncClock(Self.fixedNow)
        let mock = MockGoogleReconcileClient()
        mock.setPage(type: .steps, pageToken: nil, page: Page(points: [], nextPageToken: nil))
        let coordinator = Self.makeCoordinator(client: mock, container: container, clock: clock)

        // One chunk lands: the cursor is 30 days back.
        guard case .processedChunk(let first, _) = await coordinator.runNextChunk(for: .steps) else {
            Issue.record("the first chunk didn't process")
            return
        }
        #expect(try BackfillTestFixtures.syncState(container, type: .steps)?.backfillCursor == first.lowerBound)

        // The second is held at its request while the history restarts.
        let gate = AsyncGate()
        mock.gate = gate
        let second = Task { await coordinator.runNextChunk(for: .steps) }
        await gate.waitUntilEntered()
        await coordinator.restartHistory(for: .steps)
        mock.gate = nil
        await gate.open()
        guard case .processedChunk = await second.value else {
            Issue.record("the held chunk didn't process")
            return
        }
        // Until the next chunk applies it, the type reads as not begun.
        #expect(await coordinator.status(for: .steps).reachedDate == nil)

        // The walk begins again at the present.
        guard case .processedChunk(let again, _) = await coordinator.runNextChunk(for: .steps) else {
            Issue.record("the restarted walk didn't process")
            return
        }
        #expect(again.upperBound == Self.fixedNow)
        #expect(try BackfillTestFixtures.syncState(container, type: .steps)?.backfillCursor == again.lowerBound)
    }

    // catches: a restart during the walk's last chunk recorded as a
    // completed history, so the restarted walk never runs.
    @Test func aRestartDuringTheLastChunkIsNotACompletion() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        let clock = TestSyncClock(Self.fixedNow)
        let mock = MockGoogleReconcileClient()
        mock.setPage(type: .steps, pageToken: nil, page: Page(points: [], nextPageToken: nil))
        let coordinator = Self.makeCoordinator(client: mock, container: container, clock: clock)
        await coordinator.setHorizon(.days30)

        let gate = AsyncGate()
        mock.gate = gate
        let only = Task { await coordinator.runNextChunk(for: .steps) }
        await gate.waitUntilEntered()
        await coordinator.restartHistory(for: .steps)
        mock.gate = nil
        await gate.open()
        _ = await only.value

        #expect(await coordinator.completedHorizon(for: .steps) == nil)
        #expect(await coordinator.isFullyDone() == false)
        guard case .processedChunk(let again, _) = await coordinator.runNextChunk(for: .steps) else {
            Issue.record("the restarted walk didn't run")
            return
        }
        #expect(again.upperBound == Self.fixedNow)
    }

    // catches: a restart undone by an incremental sync of the same type in
    // flight -- the sync has the type's row in hand from before, and its
    // next save writes the old cursor back (the HRV migrations run beside
    // the sync on open).
    @Test func aRestartDuringAnIncrementalSyncHolds() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        let clock = TestSyncClock(Self.fixedNow)
        let mock = MockGoogleReconcileClient()
        mock.setPage(type: .steps, pageToken: nil, page: Page(points: [], nextPageToken: nil))
        let engine = SyncEngine(
            client: mock, writer: HealthKitWriter(store: MockHealthStore()), modelContainer: container, clock: clock
        )
        let coordinator = Self.makeCoordinator(client: mock, container: container, clock: clock, busyProbe: engine)

        guard case .processedChunk = await coordinator.runNextChunk(for: .steps) else {
            Issue.record("the first chunk didn't process")
            return
        }
        // The sync is held at its first request, the row already fetched.
        let gate = AsyncGate()
        mock.gate = gate
        let sync = Task { await engine.sync(type: .steps) }
        await gate.waitUntilEntered()
        await coordinator.restartHistory(for: .steps)
        mock.gate = nil
        await gate.open()
        #expect(await sync.value.status == .ok)

        guard case .processedChunk(let again, _) = await coordinator.runNextChunk(for: .steps) else {
            Issue.record("the restarted walk didn't process")
            return
        }
        // From the sync's cursor (now), not from the old backfill cursor.
        #expect(again.upperBound == Self.fixedNow)
    }

    /// Holds a chunk inside its failure path: the drain the catch awaits
    /// after its rollback and refetch, before it saves the error status.
    final class GatedDrainFilter: ConflictFiltering, @unchecked Sendable {
        nonisolated(unsafe) var gate: AsyncGate?
        func resolve(_ mapped: MappedObject, for point: GoogleDataPoint) async -> MappedObject { mapped }
        func drainDeferredSessionLinks(for type: GoogleDataType) async -> [String: UUID] {
            if let gate { await gate.enter() }
            return [:]
        }
        func drainSuppressedCount(for type: GoogleDataType) async -> Int { 0 }
    }

    // catches: a restart undone by the failure path of a chunk in flight.
    // The catch refetches the row, then awaits, then saves an error status:
    // a restart that wrote the cursor during that await was written over.
    @Test func aRestartDuringAChunksFailurePathHolds() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        let mock = MockGoogleReconcileClient()
        let empty = Page(points: [], nextPageToken: nil)
        mock.setScript(type: .steps, pageToken: nil, results: [.success(empty), .failure(.rateLimited), .success(empty)])
        let filter = GatedDrainFilter()
        let coordinator = BackfillCoordinator(
            types: [.steps], client: mock, writer: HealthKitWriter(store: MockHealthStore()),
            modelContainer: container, clock: TestSyncClock(Self.fixedNow), conflictFilter: filter,
            horizonStore: InMemoryBackfillHorizonRecordStore(), horizon: .year1
        )

        guard case .processedChunk = await coordinator.runNextChunk(for: .steps) else {
            Issue.record("the first chunk didn't process")
            return
        }
        // Held in the catch's drain, the row already refetched.
        let gate = AsyncGate()
        filter.gate = gate
        let failing = Task { await coordinator.runNextChunk(for: .steps) }
        await gate.waitUntilEntered()
        await coordinator.restartHistory(for: .steps)
        filter.gate = nil
        await gate.open()
        guard case .failed = await failing.value else {
            Issue.record("the held chunk didn't fail")
            return
        }

        guard case .processedChunk(let again, _) = await coordinator.runNextChunk(for: .steps) else {
            Issue.record("the restarted walk didn't process")
            return
        }
        #expect(again.upperBound == Self.fixedNow)
    }

    // catches: the store the app ships dropping the mark -- every restart
    // lost while the migration that asked for it marks itself done -- or
    // one type's mark read as another's.
    @Test func theDefaultsStoreKeepsARestartMarkPerType() throws {
        let suiteName = "healthloom.tests.backfill.restart.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = UserDefaultsBackfillHorizonRecordStore(defaults: defaults)

        #expect(store.isRestartPending(for: .heartRateVariability) == false)
        store.setRestartPending(true, for: .heartRateVariability)
        // A second store over the same defaults: the relaunch.
        let relaunched = UserDefaultsBackfillHorizonRecordStore(defaults: defaults)
        #expect(relaunched.isRestartPending(for: .heartRateVariability))
        #expect(relaunched.isRestartPending(for: .steps) == false)
        relaunched.setRestartPending(false, for: .heartRateVariability)
        #expect(store.isRestartPending(for: .heartRateVariability) == false)
    }

    // catches: the mark dropped when the app is killed before a chunk
    // applies it, or applied twice.
    @Test func aPendingRestartSurvivesARelaunchAndIsAppliedOnce() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        let clock = TestSyncClock(Self.fixedNow)
        let mock = MockGoogleReconcileClient()
        mock.setPage(type: .steps, pageToken: nil, page: Page(points: [], nextPageToken: nil))
        let horizonStore = InMemoryBackfillHorizonRecordStore()
        let before = Self.makeCoordinator(client: mock, container: container, clock: clock, horizonStore: horizonStore)
        guard case .processedChunk = await before.runNextChunk(for: .steps) else {
            Issue.record("the first chunk didn't process")
            return
        }
        await before.restartHistory(for: .steps)

        // A new coordinator over the same stores: the relaunch.
        let after = Self.makeCoordinator(client: mock, container: container, clock: clock, horizonStore: horizonStore)
        guard case .processedChunk(let first, _) = await after.runNextChunk(for: .steps),
              case .processedChunk(let second, _) = await after.runNextChunk(for: .steps)
        else {
            Issue.record("the restarted walk didn't process")
            return
        }
        #expect(first.upperBound == Self.fixedNow)
        #expect(second.upperBound == first.lowerBound)
        #expect(horizonStore.isRestartPending(for: .steps) == false)
    }

    @Test func everyChunkRequestSendsTheExactWindowToTheReconcileClient() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        let clock = TestSyncClock(Self.fixedNow)
        let mock = MockGoogleReconcileClient()
        mock.setPage(type: .steps, pageToken: nil, page: Page(points: [], nextPageToken: nil))
        let coordinator = Self.makeCoordinator(client: mock, container: container, clock: clock, horizon: .days90)

        _ = await coordinator.runNextChunk(for: .steps) // chunk 1: now-30d ... now
        _ = await coordinator.runNextChunk(for: .steps) // chunk 2: now-60d ... now-30d
        _ = await coordinator.runNextChunk(for: .steps) // chunk 3 (final, clipped): now-90d ... now-60d

        #expect(mock.calls.count == 3)
        let day: TimeInterval = 24 * 3600
        #expect(mock.calls[0].since == Self.fixedNow.addingTimeInterval(-30 * day))
        #expect(mock.calls[0].until == Self.fixedNow)
        #expect(mock.calls[1].since == Self.fixedNow.addingTimeInterval(-60 * day))
        #expect(mock.calls[1].until == Self.fixedNow.addingTimeInterval(-30 * day))
        #expect(mock.calls[2].since == Self.fixedNow.addingTimeInterval(-90 * day))
        #expect(mock.calls[2].until == Self.fixedNow.addingTimeInterval(-60 * day))

        // .days90 (90d) is an exact multiple of the 30d chunk size, so the
        // third chunk should exactly reach the horizon and report done.
        let fourth = await coordinator.runNextChunk(for: .steps)
        #expect(fourth == .alreadyDone)
    }

    // MARK: - Kill-resume from checkpoint

    @Test func killAndReconstructResumesFromTheCheckpointNotFromScratch() async throws {
        // One shared, persistent-for-the-test container + horizon store --
        // standing in for "the on-disk SwiftData store and UserDefaults
        // survive the app being killed", exactly as `SyncEngineTests`' own
        // shared-in-memory-container pattern stands in for real persistence.
        let container = try CoreModel.makeContainer(inMemory: true)
        let horizonStore = InMemoryBackfillHorizonRecordStore()
        let clock = TestSyncClock(Self.fixedNow)
        let mock = MockGoogleReconcileClient()
        mock.setPage(type: .steps, pageToken: nil, page: Page(points: [], nextPageToken: nil))

        var coordinator: BackfillCoordinator? = Self.makeCoordinator(
            client: mock, container: container, clock: clock, horizonStore: horizonStore, horizon: .year1
        )

        // Run three chunks, then "kill" -- discard the coordinator entirely
        // without ever calling stop()/pause() on it, simulating a hard
        // process kill mid-backfill.
        _ = await coordinator!.runNextChunk(for: .steps)
        _ = await coordinator!.runNextChunk(for: .steps)
        let thirdOutcome = await coordinator!.runNextChunk(for: .steps)
        guard case .processedChunk(let thirdWindow, _) = thirdOutcome else {
            Issue.record("expected the third chunk to process"); return
        }
        coordinator = nil // "kill": the only reference is dropped.

        let checkpointAfterKill = try BackfillTestFixtures.syncState(container, type: .steps)?.backfillCursor
        #expect(checkpointAfterKill == thirdWindow.lowerBound)

        // Reconstruct a brand-new `BackfillCoordinator` from the persisted
        // `SyncState` (same container) + persisted horizon-completion record
        // (same horizon store) -- nothing else carried over from the killed
        // instance.
        let resumed = Self.makeCoordinator(
            client: mock, container: container, clock: clock, horizonStore: horizonStore, horizon: .year1
        )
        let fourthOutcome = await resumed.runNextChunk(for: .steps)
        guard case .processedChunk(let fourthWindow, _) = fourthOutcome else {
            Issue.record("expected resumption to process a fourth chunk, got \(fourthOutcome)"); return
        }

        // Resumes from exactly the checkpoint -- the fourth chunk's upper
        // bound is the third chunk's lower bound, *not* a restart from
        // `now` (which would instead re-request `[now-30d, now]`, identical
        // to the very first chunk).
        #expect(fourthWindow.upperBound == thirdWindow.lowerBound)
        #expect(fourthWindow.upperBound != Self.fixedNow)
        #expect(mock.calls.count == 4)
    }

    // MARK: - No-progress loop exit (round-7 item 9)

    /// Mutable disabled-set behind the coordinator's per-chunk provider.
    final class MutableDisabledTypes: @unchecked Sendable {
        private let lock = NSLock()
        private var disabled: Set<GoogleDataType>
        init(disabled: Set<GoogleDataType>) { self.disabled = disabled }
        func get() -> Set<GoogleDataType> { lock.withLock { disabled } }
        func set(_ value: Set<GoogleDataType>) { lock.withLock { disabled = value } }
    }

    @Test func allDisabledRoundSuspendsEveryType() async throws {
        // The deterministic half: an all-disabled round reports
        // `.suspendedDisabled` per type with zero client calls and
        // zero writes (no timing involved).
        let container = try CoreModel.makeContainer(inMemory: true)
        let clock = TestSyncClock(Self.fixedNow)
        let mock = MockGoogleReconcileClient()
        let coordinator = BackfillCoordinator(
            types: [.steps],
            client: mock,
            writer: HealthKitWriter(store: MockHealthStore()),
            modelContainer: container,
            clock: clock,
            disabledTypes: { [.steps] },
            horizonStore: InMemoryBackfillHorizonRecordStore(),
            horizon: .days90
        )
        #expect(await coordinator.runRound() == [.steps: .suspendedDisabled])
        #expect(mock.calls.isEmpty)
    }

    @Test func doubleStopThenStartLaunchesASingleLoop() async throws {
        // Round-8 item 9: stop#1 publishes the retiring loop; stop#2
        // (nil handle) must preserve it — otherwise a start() arriving
        // mid-drain sails past into a second concurrent walk over the
        // same cursor. Round-9 item 14 reconciliation: stop#2 now
        // SUSPENDS on the in-flight drain (stop returns only when no
        // loop is running), so the second stop runs CONCURRENTLY here
        // — a sequential `await stop()` while parked would deadlock
        // the test body before `gate.open()` by design, not by bug.
        // The pins are unchanged: publication preserved, start
        // suspends mid-drain (single loop after), everything drains
        // orderly. Every phase is watchdog-bounded (fail loud, never
        // hang the suite).
        let container = try CoreModel.makeContainer(inMemory: true)
        let clock = TestSyncClock(Self.fixedNow)
        let mock = MockGoogleReconcileClient()
        mock.setPage(type: .steps, pageToken: nil, page: Page(points: [], nextPageToken: nil))
        let gate = AsyncGate()
        mock.gate = gate
        let coordinator = BackfillCoordinator(
            types: [.steps],
            client: mock,
            writer: HealthKitWriter(store: MockHealthStore()),
            modelContainer: container,
            clock: clock,
            // Hermetic horizon store (round-8 item 9 follow-up): the
            // default is UserDefaults-backed and persists across runs
            // on the host — a completed horizon recorded here (or by
            // any earlier run on this machine) would flip this test's
            // first branch to `.alreadyDone` and hang it at the gate.
            // Never share mutable host state between test runs.
            horizonStore: InMemoryBackfillHorizonRecordStore(),
            horizon: .days90
        )
        // Watchdog: poll `condition` until true or timeout; records
        // (never hangs) on timeout. Returns whether it succeeded.
        func settle(_ what: String, _ condition: () async -> Bool) async -> Bool {
            let start = Date.now
            while await condition() == false {
                await Task.yield()
                if Date.now.timeIntervalSince(start) > 10 {
                    Issue.record("watchdog: \(what)")
                    return false
                }
            }
            return true
        }
        await coordinator.start()
        await gate.waitUntilEntered()
        let stopFirst = Task { await coordinator.stop() }
        guard await settle("stop#1 nils the handle", { !(await coordinator.isLoopRunning) }) else { return }
        // Concurrent (see header): stop#2 must WAIT here, not return.
        let secondDone = StopFlag()
        let stopSecond = Task {
            await coordinator.stop()
            await secondDone.set()
        }
        var startReturned = false
        let restart = Task {
            await coordinator.start()
            startReturned = true
        }
        // Verdict phase: give both tasks generous time to run their
        // calls, then pin SUSPENSION (a start launch here is the
        // round-8 bug — the publication was erased; a stop#2 return
        // here is the round-9 bug — the drain was skipped).
        try await Task.sleep(for: .milliseconds(500))
        #expect(!startReturned)
        #expect(await secondDone.get() == false)
        await gate.open()
        // Drain phase: every join bounded by the same watchdog.
        await stopFirst.value
        await stopSecond.value
        guard await settle("restart launches after drain", { startReturned }) else { return }
        await restart.value
        guard await settle("restarted loop drains", { !(await coordinator.isLoopRunning) }) else { return }
        #expect(mock.callCount(type: .steps, pageToken: nil) >= 2)
        await coordinator.stop()
        #expect(!(await coordinator.isLoopRunning))
    }

    @Test func failedChunkLeavesNoResolverResidue() async throws {
        // Round-8 item 12: a chunk failing AFTER beginRun created its
        // run entry must still drain (converging on SyncEngine's catch
        // shape) — pre-fix the coverage slot + run entry leaked until
        // some later run's beginRun reset them.
        let container = try CoreModel.makeContainer(inMemory: true)
        let clock = TestSyncClock(Self.fixedNow)
        let mock = MockGoogleReconcileClient()
        mock.setScript(type: .steps, pageToken: nil, results: [.failure(.server(status: 500))])
        let resolver = WatchConflictResolver(
            coverageProvider: StubWatchCoverageProvider(),
            writer: HealthKitWriter(store: MockHealthStore())
        )
        let coordinator = BackfillCoordinator(
            types: [.steps],
            client: mock,
            writer: HealthKitWriter(store: MockHealthStore()),
            modelContainer: container,
            clock: clock,
            conflictFilter: resolver,
            horizonStore: InMemoryBackfillHorizonRecordStore(),
            horizon: .days90
        )
        let outcome = await coordinator.runNextChunk(for: .steps)
        guard case .failed = outcome else {
            Issue.record("expected failed, got \(outcome)")
            return
        }
        #expect(await resolver.trackedRunCount() == 0)
    }

    @Test func failedChunkLinksCommittedRowsButNotTheThrowingPagesSurvivors() async throws {
        // Page 1 completes with a deferred session: the catch commits its
        // row (round-10 item 14), so its link -- resolved in this same walk
        // -- must be committed with it. Page 2 defers a session whose row
        // PRE-EXISTED, then throws: that row isn't re-upserted, so its link
        // must not land on the survivor (round-9 item 7 -- the upsert never
        // resets `linkedWatchWorkoutUUID`, so a stale link went permanent).
        // catches: a failed chunk leaving its committed deferred rows
        // unlinked (listed twice in Activities while the type kept
        // failing), AND a throwing page's link stamped on a survivor.
        struct RefusedSave: Error {}
        let container = try CoreModel.makeContainer(inMemory: true)
        let clock = TestSyncClock(Self.fixedNow)
        let survivor = LocalSample(
            externalID: "flip-link-2",
            dataType: GoogleDataType.exercise.rawValue,
            payloadJSON: Data(),
            start: BackfillTestFixtures.date("2026-07-09T10:05:00Z"),
            end: BackfillTestFixtures.date("2026-07-09T10:38:00Z"),
            source: "flip"
        )
        let seed = ModelContext(container)
        seed.insert(survivor)
        try seed.save()
        let mock = MockGoogleReconcileClient()
        let committed = TypeMapperFixtures.exercisePoint(
            id: "flip-link-1",
            start: BackfillTestFixtures.date("2026-07-09T10:02:00Z"),
            end: BackfillTestFixtures.date("2026-07-09T10:43:00Z")
        )
        let uncommitted = TypeMapperFixtures.exercisePoint(
            id: "flip-link-2",
            start: BackfillTestFixtures.date("2026-07-09T10:05:00Z"),
            end: BackfillTestFixtures.date("2026-07-09T10:38:00Z")
        )
        // Nothing covers 08:00: a workout save, which the builder refuses.
        let refused = TypeMapperFixtures.exercisePoint(
            id: "flip-solo",
            start: BackfillTestFixtures.date("2026-07-09T08:00:00Z"),
            end: BackfillTestFixtures.date("2026-07-09T08:45:00Z")
        )
        mock.setPage(type: .exercise, pageToken: nil, page: Page(points: [committed], nextPageToken: "flip-p2"))
        mock.setPage(type: .exercise, pageToken: "flip-p2", page: Page(points: [uncommitted, refused], nextPageToken: nil))
        let builder = MockWorkoutBuilder()
        builder.finishError = RefusedSave()
        let writer = HealthKitWriter(store: MockHealthStore(), workoutBuilderFactory: MockWorkoutBuilderFactory(builder: builder))
        let coverage = StubWatchCoverageProvider()
        coverage.windows = [WatchConflictResolverTests.morningRunWindow()]
        let resolver = WatchConflictResolver(
            coverageProvider: coverage,
            writer: writer,
            preference: StubWatchPriorityPreference(enabled: true)
        )
        let coordinator = BackfillCoordinator(
            types: [.exercise],
            client: mock,
            writer: writer,
            modelContainer: container,
            clock: clock,
            conflictFilter: resolver,
            horizonStore: InMemoryBackfillHorizonRecordStore(),
            horizon: .days90
        )
        let outcome = await coordinator.runNextChunk(for: .exercise)
        guard case .failed = outcome else {
            Issue.record("expected failed, got \(outcome)")
            return
        }
        let rows = try ModelContext(container).fetch(FetchDescriptor<LocalSample>())
        #expect(Set(rows.map(\.externalID)) == ["flip-link-1", "flip-link-2"])
        let linked = try #require(rows.first { $0.externalID == "flip-link-1" })
        #expect(linked.linkedWatchWorkoutUUID == WatchConflictResolverTests.watchWorkoutUUID)
        let untouched = try #require(rows.first { $0.externalID == "flip-link-2" })
        #expect(untouched.linkedWatchWorkoutUUID == nil)
        #expect(await resolver.trackedRunCount() == 0)
    }

    @Test func midWalkFailureKeepsCompletedPagesRows() async throws {
        // Round-10 item 14: 4 single-point local-only pages, then a
        // failing 5th. Pages 1-4 rows persist (upserted on the failure
        // path ahead of the error-row save, cursor unmoved) — the old
        // shape counted them and persisted none. The chunk outcome
        // carries no count, so the rows themselves are the assertion.
        let container = try CoreModel.makeContainer(inMemory: true)
        let clock = TestSyncClock(Self.fixedNow)
        let mock = MockGoogleReconcileClient()
        for i in 0..<4 {
            let point = GoogleDataPoint(
                id: "am-\(i)",
                dataType: .activeMinutes,
                start: BackfillTestFixtures.date("2026-07-09T00:00:0\(i)Z"),
                end: BackfillTestFixtures.date("2026-07-09T00:00:1\(i)Z"),
                source: DataSource(
                    platform: "IOS",
                    deviceDisplayName: "Apple Watch",
                    recordingMethod: "AUTOMATICALLY_RECORDED"
                ),
                values: [:]
            )
            mock.setScript(
                type: .activeMinutes,
                pageToken: i == 0 ? nil : "p\(i)",
                results: [.success(Page(points: [point], nextPageToken: "p\(i + 1)"))]
            )
        }
        mock.setScript(
            type: .activeMinutes,
            pageToken: "p4",
            results: [.failure(.server(status: 500))]
        )
        let coordinator = BackfillCoordinator(
            types: [.activeMinutes],
            client: mock,
            writer: HealthKitWriter(store: MockHealthStore()),
            modelContainer: container,
            clock: clock,
            horizonStore: InMemoryBackfillHorizonRecordStore(),
            horizon: .days90
        )
        let outcome = await coordinator.runNextChunk(for: .activeMinutes)
        guard case .failed = outcome else {
            Issue.record("expected failed, got \(outcome)")
            return
        }
        let rows = try ModelContext(container).fetch(FetchDescriptor<LocalSample>())
        #expect(rows.count == 4)
        #expect(Set(rows.map(\.externalID)) == ["am-0", "am-1", "am-2", "am-3"])
    }

    @Test func quiescedStartLaunchesNothing() async throws {
        // Round-10 item 1: a latched wipe stops new loops until
        // relaunch (view re-appears, resume paths) — `start()` is a
        // no-op and no fetch fires.
        let container = try CoreModel.makeContainer(inMemory: true)
        let clock = TestSyncClock(Self.fixedNow)
        let mock = MockGoogleReconcileClient()
        let coordinator = BackfillCoordinator(
            types: [.steps],
            client: mock,
            writer: HealthKitWriter(store: MockHealthStore()),
            modelContainer: container,
            clock: clock,
            horizonStore: InMemoryBackfillHorizonRecordStore(),
            horizon: .days90,
            isQuiesced: { true }
        )
        await coordinator.start()
        #expect(!(await coordinator.isLoopRunning))
        #expect(mock.callCount(type: .steps, pageToken: nil) == 0)
    }

    @Test func stopWaitsForDrainOnAllPaths() async throws {
        // Round-9 item 14: stop#1 publishes the draining loop; stop#2
        // (nil handle) must ALSO wait for it — not return while the
        // retired walk still drains (postcondition broken for
        // stop-then-wipe callers). Pre-fix stop#2 returned immediately.
        let container = try CoreModel.makeContainer(inMemory: true)
        let clock = TestSyncClock(Self.fixedNow)
        let mock = MockGoogleReconcileClient()
        mock.setPage(type: .steps, pageToken: nil, page: Page(points: [], nextPageToken: nil))
        let gate = AsyncGate()
        mock.gate = gate
        let coordinator = BackfillCoordinator(
            types: [.steps],
            client: mock,
            writer: HealthKitWriter(store: MockHealthStore()),
            modelContainer: container,
            clock: clock,
            horizonStore: InMemoryBackfillHorizonRecordStore(),
            horizon: .days90
        )
        await coordinator.start()
        await gate.waitUntilEntered()
        let stopFirst = Task { await coordinator.stop() }
        let start = Date.now
        while await coordinator.isLoopRunning {
            await Task.yield()
            if Date.now.timeIntervalSince(start) > 10 {
                Issue.record("stop#1 never nilled the handle")
                break
            }
        }
        let secondDone = StopFlag()
        let stopSecond = Task {
            await coordinator.stop()
            await secondDone.set()
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(await secondDone.get() == false)
        await gate.open()
        await stopFirst.value
        await stopSecond.value
        #expect(!(await coordinator.isLoopRunning))
    }

    @Test func allDisabledLoopExitsAndRestartsOnReenable() async throws {
        // Round-7 item 9: an all-disabled loop EXITS (no 2s-delay spin
        // for process lifetime) and restarts when the type is
        // re-enabled (the view polls `isLoopRunning` for exactly this).
        let container = try CoreModel.makeContainer(inMemory: true)
        let clock = TestSyncClock(Self.fixedNow)
        let mock = MockGoogleReconcileClient()
        mock.setPage(type: .steps, pageToken: nil, page: Page(points: [], nextPageToken: nil))
        let gate = MutableDisabledTypes(disabled: [.steps])
        let coordinator = BackfillCoordinator(
            types: [.steps],
            client: mock,
            writer: HealthKitWriter(store: MockHealthStore()),
            modelContainer: container,
            clock: clock,
            disabledTypes: { gate.get() },
            horizonStore: InMemoryBackfillHorizonRecordStore(),
            horizon: .days90
        )
        await coordinator.start()
        let start = Date.now
        while await coordinator.isLoopRunning {
            await Task.yield()
            if Date.now.timeIntervalSince(start) > 10 {
                Issue.record("disabled loop never exited")
                break
            }
        }
        #expect(!(await coordinator.isLoopRunning))
        // Re-enable: the type runs again (restart path the view drives).
        gate.set([])
        let outcome = await coordinator.runNextChunk(for: .steps)
        guard case .processedChunk = outcome else {
            Issue.record("expected re-enabled type to process, got \(outcome)")
            return
        }
    }
}

// MARK: - Needs permission (WP-88)

extension BackfillChunkingTests {
    // catches: backfill reporting a never-asked Health type as a red
    // "HealthKit: not authorized" error that retrying can't fix, or
    // advancing the cursor past the refused window.
    @Test func authorizationRefusalSuspendsForPermissionAndHoldsTheCursor() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        let store = MockHealthStore()
        store.existingExternalIDsError = .notAuthorized
        let mock = MockGoogleReconcileClient()
        mock.setPage(type: .steps, pageToken: nil, page: Page(points: [], nextPageToken: nil))
        let coordinator = Self.makeCoordinator(
            client: mock,
            writer: HealthKitWriter(store: store),
            container: container,
            clock: TestSyncClock(Self.fixedNow)
        )
        let outcome = await coordinator.runNextChunk(for: .steps)
        #expect(outcome == .suspendedNeedsPermission)
        let state = try #require(try BackfillTestFixtures.syncState(container, type: .steps))
        #expect(state.backfillStatus == SyncStatus.needsPermission.rawValue)
        #expect(state.backfillError == nil)
        #expect(state.backfillCursor == nil, "the cursor never moved off its unstarted value")
        let status = await coordinator.status(for: .steps)
        #expect(status.issue == .needsPermission)
        #expect(status.lastError == nil)
        #expect(!status.isComplete)
    }

    // catches: backfill pulling a chunk of a type the user turned off --
    // nothing it pulls can be written, every round.
    @Test func typeTurnedOffIsNotPulledByBackfill() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        let store = MockHealthStore()
        let stepsType = try #require(HKObjectType.quantityType(forIdentifier: .stepCount))
        store.sharingStatuses[stepsType.identifier] = .sharingDenied
        let mock = MockGoogleReconcileClient()
        let coordinator = Self.makeCoordinator(
            client: mock,
            writer: HealthKitWriter(store: store),
            container: container,
            clock: TestSyncClock(Self.fixedNow)
        )
        let outcome = await coordinator.runNextChunk(for: .steps)
        #expect(outcome == .suspendedNeedsPermission)
        #expect(mock.calls.isEmpty)
    }

    // catches: a locked device during a chunk painted as a red backfill
    // error ("HealthKit: device locked") instead of a stop, unlike the
    // same stop in SyncEngine.
    @Test func lockedDeviceStopsTheChunkWithoutAnErrorRow() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        let store = MockHealthStore()
        store.existingExternalIDsError = .protectedDataUnavailable
        let mock = MockGoogleReconcileClient()
        mock.setPage(type: .steps, pageToken: nil, page: Page(points: [], nextPageToken: nil))
        let coordinator = Self.makeCoordinator(
            client: mock,
            writer: HealthKitWriter(store: store),
            container: container,
            clock: TestSyncClock(Self.fixedNow)
        )
        let outcome = await coordinator.runNextChunk(for: .steps)
        #expect(outcome == .suspendedCancelled)
        let state = try #require(try BackfillTestFixtures.syncState(container, type: .steps))
        #expect(state.backfillStatus == SyncStatus.cancelled.rawValue)
        #expect(state.backfillError == nil)
        #expect(await coordinator.status(for: .steps).issue == nil)
    }

    // catches: a status read that drops the error message, shows a stale
    // message after a clean chunk, or reads needsPermission as healthy.
    @Test func rowIssueFollowsThePersistedBackfillStatus() {
        let state = SyncState(dataType: GoogleDataType.steps.rawValue)
        state.backfillStatus = SyncStatus.error.rawValue
        state.backfillError = "Google 500"
        #expect(BackfillCoordinator.issue(for: state) == .error("Google 500"))
        state.backfillStatus = SyncStatus.needsPermission.rawValue
        state.backfillError = nil
        #expect(BackfillCoordinator.issue(for: state) == .needsPermission)
        state.backfillStatus = SyncStatus.ok.rawValue
        state.backfillError = "Google 500"
        #expect(BackfillCoordinator.issue(for: state) == nil)
        #expect(BackfillCoordinator.issue(for: nil) == nil)
    }

    // catches: a loop that spins every 2 s for process lifetime retrying
    // a type HealthKit won't accept until the user acts.
    @Test func permissionBlockedLoopExits() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        let store = MockHealthStore()
        store.existingExternalIDsError = .notAuthorized
        let mock = MockGoogleReconcileClient()
        mock.setPage(type: .steps, pageToken: nil, page: Page(points: [], nextPageToken: nil))
        let coordinator = Self.makeCoordinator(
            client: mock,
            writer: HealthKitWriter(store: store),
            container: container,
            clock: TestSyncClock(Self.fixedNow)
        )
        await coordinator.start()
        let start = Date.now
        while await coordinator.isLoopRunning {
            await Task.yield()
            if Date.now.timeIntervalSince(start) > 10 {
                Issue.record("permission-blocked loop never exited")
                break
            }
        }
        #expect(!(await coordinator.isLoopRunning))
    }
}
#endif

// MARK: - Restart (WP-62)

extension BackfillChunkingTests {
    // catches: a restart that leaves the completed record (or a mid-walk
    // cursor) in place, so a type whose mapping changed never re-imports
    // its history -- HRV's past nights would stay out of Apple Health.
    @Test func restartingHistoryWalksTheTypeAgain() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        let mock = MockGoogleReconcileClient()
        let coordinator = Self.makeCoordinator(
            client: mock, container: container, clock: TestSyncClock(Self.fixedNow), horizon: .days30
        )
        var outcome = await coordinator.runNextChunk(for: .steps)
        while case .processedChunk = outcome {
            outcome = await coordinator.runNextChunk(for: .steps)
        }
        #expect(outcome == .alreadyDone)
        let callsBefore = mock.calls.count

        await coordinator.restartHistory(for: .steps)

        guard case .processedChunk = await coordinator.runNextChunk(for: .steps) else {
            Issue.record("expected the history walk to start again"); return
        }
        #expect(mock.calls.count > callsBefore)
    }
}
