// BackfillRoundRobinTests.swift
//
// WP-15 (implementation-plan.md) "Tests:" line: "round-robin fairness
// (virtual clock)." Step 1: "process types round-robin so one huge type
// doesn't starve others."

#if canImport(HealthKit)
import CoreModel
import Foundation
import GoogleHealthClient
import HealthKit
import SwiftData
import Testing
@testable import SyncKit

@Suite struct BackfillRoundRobinTests {
    static let fixedNow = BackfillTestFixtures.date("2026-07-10T12:00:00Z")

    /// `.steps` (a "huge" type, `.year1` needs 13 chunks) and `.weight` (a
    /// "small" type, `.days30` needs exactly 1) share one coordinator and
    /// one horizon -- but the coordinator's `horizon` is global (WP-15's
    /// single horizon picker applying to every type), so both types walk to
    /// the *same* `.year1` horizon here; `.weight`'s "small" property in
    /// this test instead comes from giving it a `lastSyncedAt` already very
    /// close to the horizon (so it only needs 1 chunk to catch up), while
    /// `.steps` starts completely unsynced (13 chunks needed) -- exercising
    /// "one huge type" via chunk *count*, not via a different horizon.
    @Test func noTypeIsStarvedWhileAnotherFinishesRoundRobinAdvancesBothEveryRound() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        let clock = TestSyncClock(Self.fixedNow)
        let mock = MockGoogleReconcileClient()
        mock.setPage(type: .steps, pageToken: nil, page: Page(points: [], nextPageToken: nil))
        mock.setPage(type: .weight, pageToken: nil, page: Page(points: [], nextPageToken: nil))

        // Seed .weight's SyncState so its walk-start is only one chunk away
        // from the (shared) horizon.
        let horizonDate = Self.fixedNow.addingTimeInterval(-365 * 24 * 3600)
        let seedContext = ModelContext(container)
        seedContext.insert(SyncState(
            dataType: GoogleDataType.weight.rawValue,
            lastSyncedAt: horizonDate.addingTimeInterval(20 * 24 * 3600)
        ))
        try seedContext.save()

        let coordinator = BackfillCoordinator(
            types: [.steps, .weight],
            client: mock,
            writer: HealthKitWriter(store: MockHealthStore()),
            modelContainer: container,
            clock: clock,
            horizonStore: InMemoryBackfillHorizonRecordStore(),
            configuration: BackfillTestFixtures.thirtyDayChunks,
            horizon: .year1
        )

        // Round 1: both types must get a turn -- .weight must not be
        // starved by .steps needing many more chunks, and .steps must not
        // be blocked behind .weight finishing first.
        let round1 = await coordinator.runRound()
        guard case .processedChunk = round1[.steps] else {
            Issue.record(".steps should have processed a chunk in round 1, got \(String(describing: round1[.steps]))")
            return
        }
        guard case .processedChunk = round1[.weight] else {
            Issue.record(".weight should have processed a chunk in round 1, got \(String(describing: round1[.weight]))")
            return
        }

        // .weight finishes after its one chunk; keep running rounds and
        // confirm .weight reports (legitimately) done every round from here
        // on -- never re-processed, never blocking -- while .steps keeps
        // making steady forward progress, one chunk per round, until it too
        // finishes. This is round-robin fairness made concrete: neither
        // type's outcome ever depends on the other's remaining workload.
        var stepsChunksProcessed = 1
        var rounds = 1
        while true {
            let round = await coordinator.runRound()
            rounds += 1
            #expect(round[.weight] == .alreadyDone, "round \(rounds): .weight should stay done, not be touched again")
            switch round[.steps] {
            case .processedChunk:
                stepsChunksProcessed += 1
            case .alreadyDone:
                break
            default:
                Issue.record("round \(rounds): unexpected .steps outcome \(String(describing: round[.steps]))")
                return
            }
            if round[.steps] == .alreadyDone { break }
            if rounds > 20 {
                Issue.record("round-robin did not converge within 20 rounds")
                return
            }
        }

        // .year1 (365d) / 30d chunks = 13 chunks (12 full + 1 partial, per
        // BackfillChunkingTests' own boundary-math test).
        #expect(stepsChunksProcessed == 13)
        // Exactly one *extra* round beyond the 13 chunks -- the final round
        // is the one that discovers `.steps` has reached `.alreadyDone`
        // (the chunk before it was the 13th and last one actually pulled).
        // 14, not more: confirms "one chunk per type per round" -- no round
        // was skipped/wasted and no chunk was ever pulled twice.
        #expect(rounds == 14)
    }

    // MARK: - WP-129: failing rounds back off

    /// Records each wait and returns at once, until `parkAfter` waits: then
    /// it parks (cancellably), so the test can stop the loop there.
    actor ParkingSleeper: BackoffSleeper {
        private(set) var waits: [Double] = []
        private let parkAfter: Int
        init(parkAfter: Int) { self.parkAfter = parkAfter }
        /// Parks that ended by cancellation, not by running out.
        private(set) var cancelledParks = 0
        func sleep(seconds: Double) async throws {
            waits.append(seconds)
            guard waits.count >= parkAfter else { return }
            do {
                try await Task.sleep(for: .seconds(60))
            } catch {
                cancelledParks += 1
                throw error
            }
        }
    }

    // catches: a failure that lasts (offline, the Google grant gone)
    // retried every two seconds for as long as the app lives.
    @Test func roundsThatOnlyFailWaitLongerEachTime() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        let mock = MockGoogleReconcileClient()
        mock.setScript(type: .steps, pageToken: nil, results: [.failure(.transport("URLError"))])
        let sleeper = ParkingSleeper(parkAfter: 5)
        let coordinator = BackfillCoordinator(
            types: [.steps],
            client: mock,
            writer: HealthKitWriter(store: MockHealthStore()),
            modelContainer: container,
            clock: TestSyncClock(Self.fixedNow),
            sleeper: sleeper,
            horizonStore: InMemoryBackfillHorizonRecordStore(),
            configuration: BackfillConfiguration(interChunkDelay: 2, maxRetryDelay: 20),
            horizon: .days90
        )
        await coordinator.start()
        let started = Date.now
        while await sleeper.waits.count < 5 {
            await Task.yield()
            if Date.now.timeIntervalSince(started) > 10 {
                Issue.record("the loop never reached its fifth wait")
                break
            }
        }
        await coordinator.stop()
        #expect(await sleeper.waits == [4, 8, 16, 20, 20])
        // `stop()` ended the wait itself (the wipe awaits `stop()`): it
        // didn't sit out the parked minute.
        #expect(await sleeper.cancelledParks == 1)
    }

    // catches: a walk that is importing slowed down by an earlier failure,
    // or by one type failing beside another that imports.
    @Test func aRoundThatImportsWaitsTheInterChunkDelay() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        let mock = MockGoogleReconcileClient()
        // Steps fails twice, then imports; weight always fails.
        let empty = Page(points: [], nextPageToken: nil)
        mock.setScript(type: .steps, pageToken: nil, results: [
            .failure(.transport("URLError")), .failure(.transport("URLError")), .success(empty),
        ])
        mock.setScript(type: .weight, pageToken: nil, results: [.failure(.transport("URLError"))])
        let sleeper = ParkingSleeper(parkAfter: 4)
        let coordinator = BackfillCoordinator(
            types: [.steps, .weight],
            client: mock,
            writer: HealthKitWriter(store: MockHealthStore()),
            modelContainer: container,
            clock: TestSyncClock(Self.fixedNow),
            sleeper: sleeper,
            horizonStore: InMemoryBackfillHorizonRecordStore(),
            configuration: BackfillConfiguration(interChunkDelay: 2, maxRetryDelay: 120),
            horizon: .year1
        )
        await coordinator.start()
        let started = Date.now
        while await sleeper.waits.count < 4 {
            await Task.yield()
            if Date.now.timeIntervalSince(started) > 10 {
                Issue.record("the loop never reached its fourth wait")
                break
            }
        }
        await coordinator.stop()
        #expect(await sleeper.waits == [4, 8, 2, 2])
        // The same for a plain inter-chunk wait.
        #expect(await sleeper.cancelledParks == 1)
    }

    // catches: Resume, a horizon change or opening the screen ignored for
    // as long as the loop's wait lasts -- `start()` does nothing while the
    // loop lives, and it lives through a wait of up to two minutes.
    @Test func retryNowEndsABackoffWaitAndStartsCountingAfresh() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        let mock = MockGoogleReconcileClient()
        mock.setScript(type: .steps, pageToken: nil, results: [.failure(.transport("URLError"))])
        // Parks from its first wait: every wait here ends only by cancellation.
        let sleeper = ParkingSleeper(parkAfter: 1)
        let coordinator = BackfillCoordinator(
            types: [.steps],
            client: mock,
            writer: HealthKitWriter(store: MockHealthStore()),
            modelContainer: container,
            clock: TestSyncClock(Self.fixedNow),
            sleeper: sleeper,
            horizonStore: InMemoryBackfillHorizonRecordStore(),
            configuration: BackfillConfiguration(interChunkDelay: 2, maxRetryDelay: 120),
            horizon: .days90
        )
        func settle(_ what: String, waits: Int) async {
            let started = Date.now
            while await sleeper.waits.count < waits {
                await Task.yield()
                if Date.now.timeIntervalSince(started) > 10 {
                    Issue.record("watchdog: \(what)")
                    return
                }
            }
        }
        await coordinator.start()
        await settle("the first wait", waits: 1)
        #expect(mock.callCount(type: .steps, pageToken: nil) == 1)

        await coordinator.retryNow()
        await settle("the round after retryNow", waits: 2)
        #expect(mock.callCount(type: .steps, pageToken: nil) == 2)

        await coordinator.resume()
        await settle("the round after resume", waits: 3)
        await coordinator.setHorizon(.year1)
        await settle("the round after a horizon change", waits: 4)

        await coordinator.stop()
        // Each woken loop counted afresh: one failed round, so 4 s again.
        #expect(await sleeper.waits == [4, 4, 4, 4])
    }

    // catches: rounds that only waited on an incremental sync growing the
    // wait, or a round that tried and failed (or was stopped) not growing it.
    @Test func onlyRoundsThatTriedAndGotNowhereCount() {
        let window = Self.fixedNow.addingTimeInterval(-3600)...Self.fixedNow
        func after(_ outcomes: BackfillChunkOutcome...) -> Int {
            let types: [GoogleDataType] = [.steps, .weight, .sleep]
            return BackfillCoordinator.roundsWithoutProgress(
                after: Dictionary(uniqueKeysWithValues: zip(types, outcomes)), was: 3
            )
        }
        #expect(after(.suspendedBusy, .alreadyDone) == 3)
        #expect(after(.suspendedBusy, .suspendedDisabled, .suspendedNeedsPermission) == 3)
        #expect(after(.failed("x"), .suspendedBusy) == 4)
        #expect(after(.suspendedCancelled, .alreadyDone) == 4)
        #expect(after(.failed("x"), .processedChunk(window: window, itemCount: 0)) == 0)
    }

    // catches: a delay under the inter-chunk throttle, or one past its cap
    // after many failing rounds.
    @Test func theDelayDoublesFromTheInterChunkDelayUpToItsCap() {
        let configuration = BackfillConfiguration(interChunkDelay: 2, maxRetryDelay: 120)
        #expect((0...7).map(configuration.delay(afterRoundsWithoutProgress:)) == [2, 4, 8, 16, 32, 64, 120, 120])
        #expect(configuration.delay(afterRoundsWithoutProgress: 10_000) == 120)
        #expect(BackfillConfiguration(interChunkDelay: 5, maxRetryDelay: 1).delay(afterRoundsWithoutProgress: 3) == 5)
    }
}
#endif
